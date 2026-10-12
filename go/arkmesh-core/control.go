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

type controlStatus struct {
	State     string        `json:"state"`
	Backend   string        `json:"backendState,omitempty"`
	NodeIPs   []string      `json:"nodeIPs,omitempty"`
	HostName  string        `json:"hostName,omitempty"`
	DNSName   string        `json:"dnsName,omitempty"`
	MagicDNS  string        `json:"magicDNSSuffix,omitempty"`
	Peers     int           `json:"peers"`
	Online    int           `json:"peersOnline"`
	PeerList  []peerBrief   `json:"peerList,omitempty"`
	ExitWant  string        `json:"exitNodeWant,omitempty"`
	ExitNode  string        `json:"exitNode,omitempty"`
	ExitNodes []exitNodeOpt `json:"exitNodes,omitempty"`
	TunFD     int           `json:"tunFd"`
	TunStats  string        `json:"tunStats,omitempty"`
	PingBusy  bool          `json:"pingBusy"`
	Pings     []pingOutcome `json:"pings,omitempty"`
	PathPings []pingOutcome `json:"pathPings,omitempty"`
	Health    []string      `json:"health,omitempty"`
	Error     string        `json:"error,omitempty"`
	FailKind  string        `json:"failKind,omitempty"`
	AuthURL   string        `json:"authUrl,omitempty"`
	ElapsedMS int64         `json:"elapsedMs"`
	Logs      []string      `json:"logs,omitempty"`
}

const controlLogKeep = 120

const (
	maxPingPeers = 3
	pingTimeout  = 6 * time.Second
)

type peerBrief struct {
	IP     string `json:"ip"`
	Name   string `json:"name,omitempty"`
	Online bool   `json:"online"`
}

type exitNodeOpt struct {
	IP     string `json:"ip"`
	Name   string `json:"name,omitempty"`
	Online bool   `json:"online"`
	Active bool   `json:"active"`
}

type pingOutcome struct {
	Target    string `json:"target"`
	Type      string `json:"type"`
	OK        bool   `json:"ok"`
	LatencyMS int64  `json:"latencyMs"`
	NodeName  string `json:"nodeName,omitempty"`
	Via       string `json:"via,omitempty"`
	Error     string `json:"error,omitempty"`
}

type controlParams struct {
	controlURL string
	authKey    string
	hostname   string
	stateDir   string
	exitNode   string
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

	ctlPings    []pingOutcome
	ctlPingBusy bool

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

//
func controlUp(controlURL, authKey, hostname, stateDir, exitNode string) error {
	if exitNode != "" {
		if _, err := netip.ParseAddr(exitNode); err != nil {
			return fmt.Errorf("出口节点地址 %q 无效: %w", exitNode, err)
		}
	}

	ctlMu.Lock()
	if ctlState == "starting" || ctlState == "up" || ctlState == "reattaching" {
		ctlMu.Unlock()
		return fmt.Errorf("控制面已在运行 (state=%s)", ctlState)
	}
	ctlState = "starting"
	ctlErr = ""
	ctlStarted = time.Now()
	ctlLogs = nil
	ctlParams = controlParams{
		controlURL: controlURL,
		authKey:    authKey,
		hostname:   hostname,
		stateDir:   stateDir,
		exitNode:   exitNode,
	}
	ctlTunFD = -1
	ctlTun = nil
	ctlPings = nil
	ctlPathPings = nil
	ctlMu.Unlock()

	coreLog("启动 tsnet: control=%s host=%s dir=%s authKey=%s exitNode=%s",
		maskURL(controlURL), hostname, stateDir, maskSecret(authKey), orNone(exitNode))
	coreLog("GOMAXPROCS=%d NumCPU=%d GODEBUG=%q",
		runtime.GOMAXPROCS(0), runtime.NumCPU(), os.Getenv("GODEBUG"))

	logInterfaceTable()
	prepareDNSAndLogs(stateDir)

	netns.SetEnabled(false)
	coreLog("netns 已禁用: 不再对 socket 设 SO_BINDTODEVICE")
	go func() {
		ctlHost := controlHost(controlURL)
		for _, line := range diagnoseDialPath(ctlHost, "443") {
			coreLog("拨号诊断 %s", line)
		}
		for _, line := range probeNoiseUpgrade(ctlHost) {
			coreLog("升级诊断 %s", line)
		}
		coreLog("Noise 诊断 %s", noiseHandshakeProbe(ctlHost))
	}()

	srv := &tsnet.Server{
		Dir:        stateDir,
		ControlURL: controlURL,
		AuthKey:    authKey,
		Hostname:   hostname,
		Logf:       func(format string, args ...any) { coreLog("tsnet: "+format, args...) },
		UserLogf:   func(format string, args ...any) { coreLog("user: "+format, args...) },
	}

	ctlMu.Lock()
	ctlSrv = srv
	ctlMu.Unlock()

	go bringUp(srv, exitNode)

	return nil
}

func bringUp(srv *tsnet.Server, exitNode string) {
	timeout := 90 * time.Second
	if srv.AuthKey == "" {
		timeout = 5 * time.Minute
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	st, err := srv.Up(ctx)
	if err != nil {
		coreLog("Up 失败: %v", err)
		ctlMu.Lock()
		if ctlSrv == srv {
			ctlState = "failed"
			ctlErr = err.Error()
		}
		ctlMu.Unlock()
		return
	}

	if exitNode != "" {
		if err := applyExitNode(srv, exitNode); err != nil {
			coreLog("设置出口节点 %s 失败: %v", exitNode, err)
			ctlMu.Lock()
			if ctlSrv == srv {
				ctlState = "failed"
				ctlErr = fmt.Sprintf("出口节点 %s 设置失败: %v", exitNode, err)
			}
			ctlMu.Unlock()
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
	if ctlSrv == srv {
		ctlState = "up"
	}
	ctlMu.Unlock()
}

//
//
func applyExitNode(srv *tsnet.Server, ip string) error {
	addr, err := netip.ParseAddr(ip)
	if err != nil {
		return fmt.Errorf("地址无效: %w", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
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

//
//
//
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
	ctlSrv = nil
	ctlState = "reattaching"
	ctlErr = ""
	ctlStarted = time.Now()
	ctlTunFD = fd
	ctlTun = nil
	ctlPings = nil
	ctlPathPings = nil
	ctlMu.Unlock()

	go func() {
		if old != nil {
			coreLog("挂接 TUN fd=%d mtu=%d: 关闭旧的无 TUN tsnet", fd, mtu)
			if err := old.Close(); err != nil {
				coreLog("旧 tsnet 关闭返回错误(继续): %v", err)
			}
		}

		tdev, err := newOHOSTun(fd, "tun0", mtu)
		if err != nil {
			coreLog("包装 VPN fd 失败: %v", err)
			ctlMu.Lock()
			ctlState = "failed"
			ctlErr = "tun: " + err.Error()
			ctlTunFD = -1
			ctlTun = nil
			ctlMu.Unlock()
			return
		}
		coreLog("VPN fd 已包装成 tun.Device, 带 TUN 重启 tsnet")

		ctlMu.Lock()
		ctlTun = tdev
		ctlMu.Unlock()

		srv := &tsnet.Server{
			Dir:        p.stateDir,
			ControlURL: p.controlURL,
			AuthKey:    p.authKey,
			Hostname:   p.hostname,
			Tun:        tdev,
			Logf:       func(format string, args ...any) { coreLog("tsnet: "+format, args...) },
			UserLogf:   func(format string, args ...any) { coreLog("user: "+format, args...) },
		}

		ctlMu.Lock()
		ctlSrv = srv
		ctlMu.Unlock()

		bringUp(srv, p.exitNode)
	}()

	return nil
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

	out := controlStatus{
		State:     state,
		Error:     errMsg,
		Logs:      logs,
		TunFD:     tunFD,
		PingBusy:  pingBusy,
		Pings:     pings,
		PathPings: pathPings,
		ExitWant:  exitWant,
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
		//
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		if lc, err := srv.LocalClient(); err == nil {
			if st, err := lc.Status(ctx); err == nil {
				out.Backend = st.BackendState
				out.AuthURL = st.AuthURL
				out.MagicDNS = st.MagicDNSSuffix
				out.Health = st.Health
				out.Peers = len(st.Peer)
				for _, p := range st.Peer {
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
//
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

//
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

		if pt == tailcfg.PingTSMP {
			go probePaths(srv)
		}
	}()

	return nil
}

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

//
//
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
	srv := ctlSrv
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
		_ = srv.Close()
	}
}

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

//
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

//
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
