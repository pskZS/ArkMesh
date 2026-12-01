package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"net/netip"
	"net/url"
	"os"
	"runtime"
	"strings"
	"sync"
	"time"

	"tailscale.com/envknob"
	"tailscale.com/ipn"
	"tailscale.com/logtail"
	"tailscale.com/net/dnscache"
	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

const controlLogKeep = 120

const (
	maxPingPeers = 3
	pingTimeout  = 6 * time.Second
)

// controlParams 保存最近一次 controlUp 的参数，供 TUN 重挂时复用。
type controlParams struct {
	controlURL string
	authKey    string
	hostname   string
	stateDir   string
	exitNode   string
}

// controlTunRequest 表示启动前已可用的 VPN fd。
type controlTunRequest struct {
	fd  int
	mtu int
}

type controlRun struct {
	generation uint64
	ctx        context.Context
}

// trafficSnapshot 保存累计字节数和采样间隔内的平均速率（字节/秒）。
type trafficSnapshot struct {
	uploadBytes   uint64
	downloadBytes uint64
	uploadBps     uint64
	downloadBps   uint64
}

// trafficSampler 串行化状态采样；TUN 字节计数由原子变量保护。
type trafficSampler struct {
	mu  sync.Mutex
	now func() time.Time

	tun           *ohosTun
	sampledAt     time.Time
	uploadBytes   uint64
	downloadBytes uint64
}

func newTrafficSampler(now func() time.Time) *trafficSampler {
	return &trafficSampler{now: now}
}

// sample 在设备切换、计数回退或时钟无效时返回零速率，且不推进基线。
func (s *trafficSampler) sample(tunDev *ohosTun) trafficSnapshot {
	s.mu.Lock()
	defer s.mu.Unlock()

	if tunDev == nil {
		s.tun = nil
		s.sampledAt = time.Time{}
		s.uploadBytes = 0
		s.downloadBytes = 0
		return trafficSnapshot{}
	}

	current := trafficSnapshot{
		// Read: 设备 -> 隧道；Write: 隧道 -> 设备。
		uploadBytes:   tunDev.outBytes.Load(),
		downloadBytes: tunDev.inBytes.Load(),
	}
	now := s.now()
	if s.tun != tunDev || current.uploadBytes < s.uploadBytes || current.downloadBytes < s.downloadBytes {
		s.tun = tunDev
		s.sampledAt = now
		s.uploadBytes = current.uploadBytes
		s.downloadBytes = current.downloadBytes
		return current
	}

	elapsed := now.Sub(s.sampledAt)
	if elapsed <= 0 {
		return current
	}
	current.uploadBps = sampledBytesPerSecond(current.uploadBytes-s.uploadBytes, elapsed)
	current.downloadBps = sampledBytesPerSecond(current.downloadBytes-s.downloadBytes, elapsed)
	s.sampledAt = now
	s.uploadBytes = current.uploadBytes
	s.downloadBytes = current.downloadBytes
	return current
}

func sampledBytesPerSecond(delta uint64, elapsed time.Duration) uint64 {
	if elapsed <= 0 {
		return 0
	}
	rate := float64(delta) / elapsed.Seconds()
	if rate >= float64(^uint64(0)) {
		return ^uint64(0)
	}
	return uint64(rate)
}

// beginControlRunLocked 作废旧任务并创建新的可取消上下文；调用方必须持有 ctlMu。
func beginControlRunLocked() controlRun {
	if ctlCancel != nil {
		ctlCancel()
	}
	ctlRunGen++
	ctx, cancel := context.WithCancel(context.Background())
	ctlCancel = cancel
	return controlRun{generation: ctlRunGen, ctx: ctx}
}

var (
	ctlMu      sync.Mutex
	ctlSrv     *tsnet.Server
	ctlState   = "idle"
	ctlErr     string
	ctlStarted time.Time
	ctlLogs    []string
	ctlParams  controlParams
	ctlTunFD   = -1
	ctlTun     *ohosTun
	ctlTraffic = newTrafficSampler(time.Now)

	// 异步任务只能写回自己的运行代次，过期任务不得发布控制面或 TUN。
	ctlRunGen   uint64
	ctlCancel   context.CancelFunc
	ctlAttachWG sync.WaitGroup

	ctlPings    []pingOutcome
	ctlPingBusy bool

	// ctlPathPings 单独保存 disco ping 的路径结果，不混入数据面判定。
	ctlPathPings []pingOutcome
)

func coreLog(format string, args ...any) {
	line := fmt.Sprintf(format, args...)
	log.Printf("[core] %s", line)

	ctlMu.Lock()
	ctlLogs = append(ctlLogs, line)
	if len(ctlLogs) > controlLogKeep {
		ctlLogs = ctlLogs[len(ctlLogs)-controlLogKeep:]
	}
	ctlMu.Unlock()
}

// controlUp 异步启动 tsnet；exitNode 非空时选择出口节点，空串表示仅连接 tailnet。
func controlUp(controlURL, authKey, hostname, stateDir, exitNode string) error {
	return controlUpInternal(controlParams{
		controlURL: controlURL,
		authKey:    authKey,
		hostname:   hostname,
		stateDir:   stateDir,
		exitNode:   exitNode,
	}, nil)
}

// controlUpWithTun 在首次 Up 前挂入预建 VPN fd，跳过无 TUN 注册和重建。
func controlUpWithTun(controlURL, authKey, hostname, stateDir, exitNode string, fd, mtu int) error {
	return controlUpInternal(controlParams{
		controlURL: controlURL,
		authKey:    authKey,
		hostname:   hostname,
		stateDir:   stateDir,
		exitNode:   exitNode,
	}, &controlTunRequest{fd: fd, mtu: mtu})
}

// beginControlUp 校验参数并初始化两代启动路径共用的控制面状态。
func beginControlUp(p controlParams, tunReq *controlTunRequest) (controlRun, error) {
	if p.exitNode != "" {
		if _, err := netip.ParseAddr(p.exitNode); err != nil {
			return controlRun{}, fmt.Errorf("出口节点地址 %q 无效: %w", p.exitNode, err)
		}
	}
	if tunReq != nil && tunReq.fd < 0 {
		return controlRun{}, fmt.Errorf("无效的 VPN fd=%d", tunReq.fd)
	}

	ctlMu.Lock()
	if ctlState == "starting" || ctlState == "up" || ctlState == "reattaching" {
		state := ctlState
		ctlMu.Unlock()
		return controlRun{}, fmt.Errorf("控制面已在运行 (state=%s)", state)
	}
	ctlState = "starting"
	ctlErr = ""
	ctlStarted = time.Now()
	ctlLogs = nil
	run := beginControlRunLocked()
	ctlParams = p
	ctlTunFD = -1
	if tunReq != nil {
		ctlTunFD = tunReq.fd
	}
	ctlTun = nil
	ctlPings = nil
	ctlPathPings = nil
	ctlMu.Unlock()
	return run, nil
}

func controlUpInternal(p controlParams, tunReq *controlTunRequest) error {
	run, err := beginControlUp(p, tunReq)
	if err != nil {
		return err
	}

	coreLog("启动 tsnet: control=%s host=%s dir=%s authKey=%s exitNode=%s",
		maskURL(p.controlURL), p.hostname, p.stateDir, maskSecret(p.authKey), orNone(p.exitNode))
	coreLog("GOMAXPROCS=%d NumCPU=%d GODEBUG=%q",
		runtime.GOMAXPROCS(0), runtime.NumCPU(), os.Getenv("GODEBUG"))

	logInterfaceTable()
	prepareDNSAndLogs(p.stateDir)

	netns.SetEnabled(false)
	coreLog("netns 已禁用: 不再对 socket 设 SO_BINDTODEVICE")
	go func() {
		ctlHost := controlHost(p.controlURL)
		for _, line := range diagnoseDialPath(ctlHost, "443") {
			coreLog("拨号诊断 %s", line)
		}
		for _, line := range probeNoiseUpgrade(ctlHost) {
			coreLog("升级诊断 %s", line)
		}
		coreLog("Noise 诊断 %s", noiseHandshakeProbe(ctlHost))
	}()

	var tdev *ohosTun
	if tunReq != nil {
		tdev, err = newControlTun(tunReq.fd, "tun0", tunReq.mtu)
		if err != nil {
			wrapped := fmt.Errorf("tun: %w", err)
			coreLog("包装预建 VPN fd 失败: %v", err)
			ctlMu.Lock()
			if ctlRunGen == run.generation {
				ctlSrv = nil
				ctlState = "failed"
				ctlErr = wrapped.Error()
				ctlTunFD = -1
				ctlTun = nil
			}
			ctlMu.Unlock()
			return wrapped
		}
		coreLog("预建 VPN fd 已包装成 tun.Device, 首次 Up 直接使用 TUN")

		ctlMu.Lock()
		active := ctlRunGen == run.generation
		if active {
			ctlTun = tdev
		}
		ctlMu.Unlock()
		if !active {
			_ = tdev.Close()
			return nil
		}
	}

	srv := newControlServer(p, tdev)

	ctlMu.Lock()
	active := ctlRunGen == run.generation && (tdev == nil || ctlTun == tdev)
	if active {
		ctlSrv = srv
	}
	ctlMu.Unlock()
	if !active {
		if tdev != nil {
			_ = tdev.Close()
		}
		return nil
	}

	go bringUp(run, srv, p.exitNode)
	return nil
}

func newControlServer(p controlParams, tdev *ohosTun) *tsnet.Server {
	srv := &tsnet.Server{
		Dir:        p.stateDir,
		ControlURL: p.controlURL,
		AuthKey:    p.authKey,
		Hostname:   p.hostname,
		Logf:       func(format string, args ...any) { coreLog("tsnet: "+format, args...) },
		UserLogf:   func(format string, args ...any) { coreLog("user: "+format, args...) },
	}
	// srv.Tun 仅在 tdev 非 nil 时设置，避免接口持有类型化 nil。
	if tdev != nil {
		srv.Tun = tdev
	}
	return srv
}

// bringUp 在后台运行 srv.Up 并写回 ctlState/ctlErr。
func bringUp(run controlRun, srv *tsnet.Server, exitNode string) {
	timeout := 90 * time.Second
	if srv.AuthKey == "" {
		timeout = 5 * time.Minute
	}
	ctx, cancel := context.WithTimeout(run.ctx, timeout)
	defer cancel()

	st, err := controlServerUp(srv, ctx)
	if err != nil {
		coreLog("Up 失败: %v", err)
		failControlRun(run, srv, err)
		return
	}

	if exitNode != "" {
		if err := applyExitNode(run.ctx, srv, exitNode); err != nil {
			coreLog("设置出口节点 %s 失败: %v", exitNode, err)
			failControlRun(run, srv, fmt.Errorf("出口节点 %s 设置失败: %v", exitNode, err))
			return
		}
	}

	ips := make([]string, 0, len(st.TailscaleIPs))
	for _, ip := range st.TailscaleIPs {
		ips = append(ips, ip.String())
	}
	coreLog("已连接: state=%s ips=%v magicDNS=%s peers=%d exitNode=%s",
		st.BackendState, ips, st.MagicDNSSuffix, len(st.Peer), orNone(exitNode))
	for _, h := range st.Health {
		coreLog("健康告警: %s", h)
	}

	ctlMu.Lock()
	if ctlRunGen == run.generation && ctlSrv == srv {
		ctlState = "up"
	}
	ctlMu.Unlock()
}

// failControlRun 写回失败状态；仅当前代次可清理 server/TUN，带 TUN 时同时关闭。
func failControlRun(run controlRun, srv *tsnet.Server, cause error) {
	var closeSrv *tsnet.Server
	var closeTun *ohosTun
	ctlMu.Lock()
	if ctlRunGen == run.generation && ctlSrv == srv {
		ctlState = "failed"
		ctlErr = cause.Error()
		if ctlTun != nil {
			closeSrv = ctlSrv
			closeTun = ctlTun
			ctlSrv = nil
			ctlTun = nil
			ctlTunFD = -1
		}
	}
	ctlMu.Unlock()

	if closeSrv != nil {
		if err := closeControlServer(closeSrv); err != nil {
			coreLog("失败后关闭 tsnet 返回错误(继续): %v", err)
		}
	}
	if closeTun != nil {
		_ = closeTun.Close()
	}
}

// applyExitNode 通过 LocalAPI 将出口节点 IP 写入当前 profile。
func applyExitNode(parent context.Context, srv *tsnet.Server, ip string) error {
	addr, err := netip.ParseAddr(ip)
	if err != nil {
		return fmt.Errorf("地址无效: %w", err)
	}
	ctx, cancel := context.WithTimeout(parent, 20*time.Second)
	defer cancel()
	lc, err := srv.LocalClient()
	if err != nil {
		return err
	}
	prefs, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{
		Prefs:         ipn.Prefs{ExitNodeIP: addr},
		ExitNodeIPSet: true,
	})
	if err != nil {
		return err
	}
	coreLog("出口节点已写入 prefs: want=%s -> exitID=%q exitIP=%v lanAccess=%v",
		ip, prefs.ExitNodeID, prefs.ExitNodeIP, prefs.ExitNodeAllowLANAccess)
	return nil
}

// orNone 让日志里的空串不至于看起来像漏打了参数。
func orNone(s string) string {
	if s == "" {
		return "(无)"
	}
	return s
}

func firstV4(addrs []netip.Addr) (netip.Addr, bool) {
	for _, a := range addrs {
		if a.Is4() {
			return a, true
		}
	}
	return netip.Addr{}, false
}

func isPeerHostRoute(route netip.Prefix, addrs []netip.Addr) bool {
	for _, addr := range addrs {
		if route == netip.PrefixFrom(addr, addr.BitLen()) {
			return true
		}
	}
	return false
}

var (
	closeControlServer = func(srv *tsnet.Server) error { return srv.Close() }
	newControlTun      = newOHOSTun
	controlServerUp    = (*tsnet.Server).Up
)

func controlAttachTun(fd, mtu int) error {
	if fd < 0 {
		return fmt.Errorf("无效的 VPN fd=%d", fd)
	}

	ctlMu.Lock()
	p := ctlParams
	old := ctlSrv
	state := ctlState
	if p.controlURL == "" {
		ctlMu.Unlock()
		return fmt.Errorf("控制面从未启动过, 先调 ArkMeshControlUp")
	}
	if state != "up" && state != "starting" && state != "reattaching" {
		ctlMu.Unlock()
		return fmt.Errorf("控制面状态为 %q, 无法挂接 TUN", state)
	}
	run := beginControlRunLocked()
	// 先摘掉 ctlSrv，避免并发状态查询访问正在关闭的 server。
	ctlSrv = nil
	ctlState = "reattaching"
	ctlErr = ""
	ctlStarted = time.Now()
	ctlTunFD = fd
	ctlTun = nil
	ctlPings = nil
	ctlPathPings = nil
	ctlMu.Unlock()

	ctlAttachWG.Add(1)
	go func() {
		defer ctlAttachWG.Done()
		runControlAttachTun(run, fd, mtu, p, old)
	}()

	return nil
}

func runControlAttachTun(run controlRun, fd, mtu int, p controlParams, old *tsnet.Server) {
	if old != nil {
		coreLog("挂接 TUN fd=%d mtu=%d: 关闭旧的无 TUN tsnet", fd, mtu)
		if err := closeControlServer(old); err != nil {
			coreLog("旧 tsnet 关闭返回错误(继续): %v", err)
		}
	}

	// 旧 server 关闭后代次已变化时，不得再创建或发布 TUN。
	ctlMu.Lock()
	active := ctlRunGen == run.generation
	ctlMu.Unlock()
	if !active {
		return
	}

	// 必须在旧 server 关闭后创建 tun.Device，避免继承已关闭设备。
	tdev, err := newControlTun(fd, "tun0", mtu)
	if err != nil {
		coreLog("包装 VPN fd 失败: %v", err)
		ctlMu.Lock()
		if ctlRunGen == run.generation {
			ctlState = "failed"
			ctlErr = "tun: " + err.Error()
			ctlTunFD = -1
			ctlTun = nil
		}
		ctlMu.Unlock()
		return
	}
	coreLog("VPN fd 已包装成 tun.Device, 带 TUN 重启 tsnet")

	ctlMu.Lock()
	if ctlRunGen != run.generation {
		ctlMu.Unlock()
		_ = tdev.Close()
		return
	}
	ctlTun = tdev
	ctlMu.Unlock()

	srv := newControlServer(p, tdev)

	// 发布前再次核对运行代次和 TUN 对象。
	ctlMu.Lock()
	if ctlRunGen != run.generation || ctlTun != tdev {
		ctlMu.Unlock()
		_ = tdev.Close()
		return
	}
	ctlSrv = srv
	ctlMu.Unlock()

	bringUp(run, srv, p.exitNode)
}

func controlStatusJSON() string {
	ctlMu.Lock()
	srv := ctlSrv
	state := ctlState
	errMsg := ctlErr
	started := ctlStarted
	logs := append([]string(nil), ctlLogs...)
	tunFD := ctlTunFD
	tunDev := ctlTun
	pings := append([]pingOutcome(nil), ctlPings...)
	pathPings := append([]pingOutcome(nil), ctlPathPings...)
	pingBusy := ctlPingBusy
	exitWant := ctlParams.exitNode
	ctlMu.Unlock()

	traffic := ctlTraffic.sample(tunDev)
	out := controlStatus{
		State:         state,
		Error:         errMsg,
		Logs:          logs,
		TunFD:         tunFD,
		UploadBytes:   traffic.uploadBytes,
		DownloadBytes: traffic.downloadBytes,
		UploadBps:     traffic.uploadBps,
		DownloadBps:   traffic.downloadBps,
		PingBusy:      pingBusy,
		Pings:         pings,
		PathPings:     pathPings,
		ExitWant:      exitWant,
	}

	if state == "up" && tunDev == nil {
		out.State = "registered"
	}
	if tunDev != nil {
		out.TunStats = tunDev.stats()
	}
	if !started.IsZero() {
		out.ElapsedMS = time.Since(started).Milliseconds()
	}

	if srv != nil && (state == "up" || state == "starting") {
		// 状态查询限时 2 秒，避免阻塞扩展进程心跳；starting 阶段查询失败不写回 UI。
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		if lc, err := srv.LocalClient(); err == nil {
			if st, err := lc.Status(ctx); err == nil {
				out.Backend = st.BackendState
				out.AuthURL = st.AuthURL
				out.MagicDNS = st.MagicDNSSuffix
				out.Health = st.Health
				out.Peers = len(st.Peer)
				routeSeen := make(map[string]bool)
				var latestHandshake time.Time
				for _, p := range st.Peer {
					if p.LastHandshake.After(latestHandshake) {
						latestHandshake = p.LastHandshake
					}
					if p.Online {
						out.Online++
					}
					for _, ip := range p.TailscaleIPs {
						out.PeerList = append(out.PeerList, peerBrief{
							IP:     ip.String(),
							Name:   p.HostName,
							Online: p.Online,
						})
					}
					for _, route := range p.AllowedIPs.All() {
						if route.Bits() == 0 || routeSeen[route.String()] || isPeerHostRoute(route, p.TailscaleIPs) {
							continue
						}
						routeSeen[route.String()] = true
						out.Routes = append(out.Routes, route.String())
					}
					// ExitNodes 仅收录 IPv4 候选，Active 表示当前选中的出口节点。
					if p.ExitNodeOption {
						if v4, ok := firstV4(p.TailscaleIPs); ok {
							out.ExitNodes = append(out.ExitNodes, exitNodeOpt{
								IP:     v4.String(),
								Name:   p.HostName,
								Online: p.Online,
								Active: p.ExitNode,
							})
							if p.ExitNode {
								out.ExitNode = v4.String()
							}
						}
					}
				}
				if !latestHandshake.IsZero() {
					out.LastHandshakeMS = latestHandshake.UnixMilli()
				}
				if st.Self != nil {
					out.HostName = st.Self.HostName
					out.DNSName = st.Self.DNSName
					for _, ip := range st.Self.TailscaleIPs {
						out.NodeIPs = append(out.NodeIPs, ip.String())
					}
				}
			} else if state == "up" {
				out.Error = "Status: " + err.Error()
			}
		} else if state == "up" {
			out.Error = "LocalClient: " + err.Error()
		}
	}

	out.FailKind = classifyFailure(state, errMsg, out.Backend, logs)

	b, err := json.Marshal(&out)
	if err != nil {
		return `{"state":"error","error":"marshal 失败"}`
	}
	return string(b)
}

// pingType 把 ArkTS 传进来的字符串翻成 tailcfg.PingType, 认不出的一律按 TSMP。
func pingType(typ string) tailcfg.PingType {
	switch typ {
	case "disco":
		return tailcfg.PingDisco
	case "ICMP":
		return tailcfg.PingICMP
	default:
		return tailcfg.PingTSMP
	}
}

// pingOne 向单个 peer 发一次隧道内 ping。
func pingOne(srv *tsnet.Server, ip netip.Addr, pt tailcfg.PingType, timeout time.Duration) pingOutcome {
	out := pingOutcome{Target: ip.String(), Type: string(pt)}

	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	lc, err := srv.LocalClient()
	if err != nil {
		out.Error = "LocalClient: " + err.Error()
		return out
	}
	res, err := lc.Ping(ctx, ip, pt)
	if err != nil {
		out.Error = err.Error()
		return out
	}
	if res == nil {
		out.Error = "空响应"
		return out
	}

	out.NodeName = res.NodeName
	out.LatencyMS = int64(res.LatencySeconds * 1000)
	// TSMP 响应不包含端点或 DERP 区域信息。
	switch {
	case res.Err != "":
		out.Error = res.Err
	case res.Endpoint != "":
		out.OK = true
		out.Via = "direct " + res.Endpoint
	case res.DERPRegionID != 0:
		out.OK = true
		out.Via = "derp " + res.DERPRegionCode
	default:
		out.OK = true
	}
	return out
}

// controlPingPeers 后台 ping 最多 maxPingPeers 个在线 peer，结果写入 ctlPings。
func controlPingPeers(typ string) error {
	pt := pingType(typ)

	ctlMu.Lock()
	srv := ctlSrv
	state := ctlState
	if state != "up" || srv == nil {
		ctlMu.Unlock()
		return fmt.Errorf("控制面状态为 %q, 无法 ping", state)
	}
	if ctlPingBusy {
		ctlMu.Unlock()
		return fmt.Errorf("上一轮 ping 还在跑")
	}
	ctlPingBusy = true
	ctlPings = nil
	ctlPathPings = nil
	ctlMu.Unlock()

	go func() {
		defer func() {
			ctlMu.Lock()
			ctlPingBusy = false
			ctlMu.Unlock()
		}()

		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		lc, err := srv.LocalClient()
		if err != nil {
			recordPing(pingOutcome{Type: string(pt), Error: "LocalClient: " + err.Error()})
			return
		}
		st, err := lc.Status(ctx)
		if err != nil {
			recordPing(pingOutcome{Type: string(pt), Error: "Status: " + err.Error()})
			return
		}

		n := 0
		for _, p := range st.Peer {
			if n >= maxPingPeers {
				break
			}
			if !p.Online || len(p.TailscaleIPs) == 0 {
				continue
			}
			n++
			out := pingOne(srv, p.TailscaleIPs[0], pt, pingTimeout)
			out.NodeName = p.HostName
			recordPing(out)
		}
		if n == 0 {
			recordPing(pingOutcome{Type: string(pt), Error: "没有在线 peer 可 ping"})
		}

		// TSMP 判定后异步探测 disco 路径，结果单独写入 ctlPathPings。
		if pt == tailcfg.PingTSMP {
			go probePaths(srv)
		}
	}()

	return nil
}

// probePaths 并发探测在线 peer 的 disco 路径，结果写入 ctlPathPings。
func probePaths(srv *tsnet.Server) {
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	lc, err := srv.LocalClient()
	if err != nil {
		recordPathPing(pingOutcome{Type: "disco", Error: "LocalClient: " + err.Error()})
		return
	}
	st, err := lc.Status(ctx)
	if err != nil {
		recordPathPing(pingOutcome{Type: "disco", Error: "Status: " + err.Error()})
		return
	}

	ctlMu.Lock()
	ctlPathPings = nil
	ctlMu.Unlock()

	const maxPathPeers = 8
	var wg sync.WaitGroup
	n := 0
	for _, p := range st.Peer {
		if n >= maxPathPeers {
			break
		}
		if !p.Online || len(p.TailscaleIPs) == 0 {
			continue
		}
		n++
		wg.Add(1)
		go func(ip netip.Addr, name string) {
			defer wg.Done()
			out := pingOne(srv, ip, tailcfg.PingDisco, pingTimeout)
			out.NodeName = name
			recordPathPing(out)
		}(p.TailscaleIPs[0], p.HostName)
	}
	wg.Wait()
	if n == 0 {
		recordPathPing(pingOutcome{Type: "disco", Error: "没有在线 peer 可探路径"})
	}
}

func recordPathPing(out pingOutcome) {
	coreLog("path %s(%s): ok=%v %dms node=%s via=%s err=%s",
		out.Target, out.Type, out.OK, out.LatencyMS, out.NodeName, out.Via, out.Error)
	ctlMu.Lock()
	ctlPathPings = append(ctlPathPings, out)
	ctlMu.Unlock()
}

func recordPing(out pingOutcome) {
	coreLog("ping %s(%s): ok=%v %dms node=%s via=%s err=%s",
		out.Target, out.Type, out.OK, out.LatencyMS, out.NodeName, out.Via, out.Error)
	ctlMu.Lock()
	ctlPings = append(ctlPings, out)
	ctlMu.Unlock()
}

// controlDnsProbe 注入 MagicDNS 查询；name 为空时自动选择本机和在线 peer。
func controlDnsProbe(name string, timeout time.Duration) string {
	ctlMu.Lock()
	tun := ctlTun
	state := ctlState
	srv := ctlSrv
	ctlMu.Unlock()

	if tun == nil || state != "up" || srv == nil {
		return fmt.Sprintf("ERR 隧道未就绪(state=%s), 无法探针", state)
	}
	if timeout <= 0 {
		timeout = 3 * time.Second
	}

	// 状态查询限时 4 秒，用于选择探针目标。
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	lc, err := srv.LocalClient()
	if err != nil {
		return "ERR LocalClient: " + err.Error()
	}
	st, err := lc.Status(ctx)
	if err != nil {
		return "ERR Status: " + err.Error()
	}

	// 源地址必须是本机在 tailnet 中的 IPv4 地址。
	var selfV4 netip.Addr
	var selfDNS string
	if st.Self != nil {
		selfDNS = st.Self.DNSName
		for _, ip := range st.Self.TailscaleIPs {
			if ip.Is4() {
				selfV4 = ip
				break
			}
		}
	}
	if !selfV4.IsValid() {
		return "ERR 本机没有 tailnet IPv4 地址, 探针无法构造源地址"
	}

	targets := []string{}
	if name != "" {
		targets = append(targets, name)
	} else {
		if selfDNS != "" {
			targets = append(targets, selfDNS)
		}
		for _, p := range st.Peer {
			if p.Online && p.DNSName != "" {
				targets = append(targets, p.DNSName)
				break
			}
		}
	}
	if len(targets) == 0 {
		return "ERR 没有可探测的名字(本机 DNSName 为空且无在线 peer)"
	}

	lines := []string{fmt.Sprintf("源=%s MagicDNS=%s", selfV4, magicDNSAddr)}
	for _, tgt := range targets {
		res := tun.runDNSProbe(selfV4, tgt, timeout)
		lines = append(lines, formatDNSProbe(tgt, res))
	}
	out := strings.Join(lines, " | ")
	coreLog("DNS 探针: %s", out)
	return out
}

// formatDNSProbe 把一条探针结果压成人能直接看懂的一行。
func formatDNSProbe(name string, r dnsProbeResult) string {
	if r.Err != "" {
		return fmt.Sprintf("%s -> %s", name, r.Err)
	}
	switch {
	case r.Rcode == 0 && len(r.Addrs) > 0:
		return fmt.Sprintf("%s -> OK %s", name, strings.Join(r.Addrs, ","))
	case r.Rcode == 0:
		return fmt.Sprintf("%s -> NOERROR 但无地址(an=%d)", name, r.AN)
	case r.Rcode == 3:
		return fmt.Sprintf("%s -> NXDOMAIN(名字不在 netmap, 多半是 ACL/未注册)", name)
	default:
		return fmt.Sprintf("%s -> rcode=%d an=%d", name, r.Rcode, r.AN)
	}
}

func controlDown() {
	ctlMu.Lock()
	// 先作废旧代次并取消 Up，再释放对象，防止旧任务重新发布资源。
	ctlRunGen++
	if ctlCancel != nil {
		ctlCancel()
		ctlCancel = nil
	}
	srv := ctlSrv
	tun := ctlTun
	ctlSrv = nil
	ctlState = "idle"
	ctlErr = ""
	ctlTunFD = -1
	ctlTun = nil
	ctlPings = nil
	ctlPathPings = nil
	ctlMu.Unlock()
	if srv != nil {
		coreLog("关闭 tsnet")
		_ = closeControlServer(srv)
	}
	if tun != nil {
		_ = tun.Close()
	}
}

// prepareDNSAndLogs 配置系统 DNS、关闭 logtail，并固定 Noise 443 与日志目录。
func prepareDNSAndLogs(stateDir string) {
	dnscache.Get().Forward = &net.Resolver{PreferGo: false}
	dnscache.SetDebugLoggingEnabled(true)
	logtail.Disable()
	envknob.Setenv("TS_FORCE_NOISE_443", "1")
	envknob.Setenv("TS_DEBUG_NOISE_DIAL", "1")
	envknob.Setenv("TS_LOGS_DIR", stateDir)
	coreLog("DNS 解析器已切换为系统解析器, logtail 已关闭, Noise 只走 443")
}

// controlHost 从控制面 URL 里取主机名, 用于拨号诊断
func controlHost(controlURL string) string {
	u, err := url.Parse(controlURL)
	if err != nil || u.Hostname() == "" {
		return controlURL
	}
	return u.Hostname()
}

// logInterfaceTable 注册 OHOS 接口枚举器并记录接口信息。
func logInterfaceTable() {
	registerInterfaceGetter()
	list, err := ohosInterfaceList()
	if err != nil {
		coreLog("接口枚举失败: %v", err)
		return
	}
	coreLog("本机接口 %d 个:", len(list))
	for i, ni := range list {
		if i >= 8 {
			break
		}
		addrs, _ := ni.Addrs()
		coreLog("  %s idx=%d mtu=%d flags=%v addrs=%v",
			ni.Name, ni.Index, ni.MTU, ni.Flags, addrs)
	}
}

// maskSecret 保证密钥不会出现在日志/回传里
func maskSecret(s string) string {
	if s == "" {
		return "(空)"
	}
	if len(s) <= 8 {
		return "***"
	}
	return s[:4] + "***" + s[len(s)-4:]
}

// maskURL 去除 URL 的 userinfo，避免凭据进入日志。
func maskURL(raw string) string {
	i := strings.Index(raw, "://")
	if i < 0 {
		return raw
	}
	rest := raw[i+3:]
	authority := rest
	if cut := strings.IndexAny(authority, "/?#"); cut >= 0 {
		authority = authority[:cut]
	}
	at := strings.LastIndex(authority, "@")
	if at < 0 {
		return raw
	}
	return raw[:i+3] + "***@" + rest[at+1:]
}

func containsAny(lower string, needles ...string) bool {
	for _, n := range needles {
		if strings.Contains(lower, n) {
			return true
		}
	}
	return false
}

// classifyFailure 根据错误和日志将失败归类，供 UI 选择提示。
func classifyFailure(state, errText, backend string, logs []string) string {
	if state != "failed" {
		return ""
	}
	switch {
	case backend == "NeedsLogin":
		return "needs_login"
	case strings.HasPrefix(errText, "tun: "):
		return "tun"
	case strings.Contains(errText, "出口节点"):
		return "exit_node"
	}
	if kind := failureKindOf(errText); kind != "" && kind != "timeout" {
		return kind
	}
	// 无错误线索时从最近 25 行日志中识别失败原因。
	for i := len(logs) - 1; i >= 0 && i >= len(logs)-25; i-- {
		if kind := failureKindOf(logs[i]); kind != "" && kind != "timeout" {
			return kind
		}
	}
	if failureKindOf(errText) == "timeout" {
		return "timeout"
	}
	return "unknown"
}

// failureKindOf 识别失败类型；认证类优先于网络类。
func failureKindOf(text string) string {
	lower := strings.ToLower(text)
	switch {
	case containsAny(lower, "authkey", "auth key", "preauth", "node key", "unauthorized",
		"invalid key", "key expired", "auth expired", "expired key",
		"401 unauthorized", "403 forbidden", "status 401", "status 403"):
		return "auth_rejected"
	case containsAny(lower, "not found", "status 404", "404 page"):
		return "wrong_endpoint"
	case containsAny(lower, "no such host", "server misbehaving", "nodename nor servname",
		"dns", "resolve"):
		return "dns"
	case containsAny(lower, "x509", "certificate", "tls", "ssl"):
		return "tls"
	case containsAny(lower, "connection refused", "network is unreachable", "no route to host",
		"connection reset", "broken pipe", "i/o timeout", "no such device or address"):
		return "unreachable"
	case containsAny(lower, "deadline exceeded", "timeout"):
		return "timeout"
	}
	return ""
}
