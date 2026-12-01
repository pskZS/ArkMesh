package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/tailscale/wireguard-go/tun"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tsnet"
)

func TestClassifyFailure(t *testing.T) {
	cases := []struct {
		name    string
		state   string
		errText string
		backend string
		logs    []string
		want    string
	}{
		{"not failed at all", "up", "", "Running", nil, ""},
		{"needs login from backend", "failed", "context deadline exceeded", "NeedsLogin", nil, "needs_login"},
		{"tun wrapper", "failed", "tun: unable to create tun: operation not permitted", "", nil, "tun"},
		{"exit node", "failed", "出口节点 100.64.0.2 设置失败: no such peer in netmap", "Running", nil, "exit_node"},
		{"rejected key", "failed", "failed to get node key: 401 Unauthorized", "", nil, "auth_rejected"},
		{"expired key wins over slow link", "failed", "authkey expired, dial tcp 1.2.3.4:443: i/o timeout", "", nil, "auth_rejected"},
		{"dns", "failed", "control https://hs.example.com: dial tcp: lookup hs.example.com: no such host", "", nil, "dns"},
		{"self signed cert", "failed", "tls: failed to verify certificate: x509: certificate signed by unknown authority", "", nil, "tls"},
		{"refused", "failed", "dial tcp 1.2.3.4:443: connect: connection refused", "", nil, "unreachable"},
		{"wrong endpoint", "failed", "control response: HTTP 404 page not found", "", nil, "wrong_endpoint"},
		{"bare port is not 404", "failed", "dial tcp 100.64.0.4:4040: some opaque thing", "", nil, "unknown"},
		{"timeout alone", "failed", "context deadline exceeded", "Starting", nil, "timeout"},
		{"logs carry the real cause", "failed", "context deadline exceeded", "Starting",
			[]string{"启动 tsnet: control=https://hs.example.com", "拨号诊断 dns=NO_SUCH_HOST hs.example.com"}, "dns"},
		{"later log wins", "failed", "context deadline exceeded", "Starting",
			[]string{"拨号诊断 dns=NO_SUCH_HOST", "upgrade probe: tls handshake x509 invalid"}, "tls"},
		{"opaque", "failed", "tsnet: something we have never seen", "", nil, "unknown"},
	}
	for _, c := range cases {
		got := classifyFailure(c.state, c.errText, c.backend, c.logs)
		if got != c.want {
			t.Errorf("%s: classifyFailure(%q, %q, %v) = %q, want %q",
				c.name, c.errText, c.backend, c.logs, got, c.want)
		}
	}
}

func TestMaskURLStripsCredentials(t *testing.T) {
	got := maskURL("https://user:pass@hs.example.com:443/machine")
	if got != "https://***@hs.example.com:443/machine" {
		t.Errorf("maskURL kept credentials: %s", got)
	}
	plain := "https://hs.example.com"
	if maskURL(plain) != plain {
		t.Errorf("maskURL rewrote a credential-free URL: %s", maskURL(plain))
	}
}

func assertTrafficSnapshot(t *testing.T, got, want trafficSnapshot) {
	t.Helper()
	if got != want {
		t.Fatalf("流量快照=%+v, 期望=%+v", got, want)
	}
}

func TestTrafficSamplerCumulativeBytesAndRates(t *testing.T) {
	base := time.Unix(1700000000, 0)
	now := base
	sampler := newTrafficSampler(func() time.Time { return now })
	tunDev := &ohosTun{}
	tunDev.outBytes.Store(1000)
	tunDev.inBytes.Store(2000)

	// 新 TUN 的第一次采样立即报告生命周期累计值，但没有上一个样本可算速率。
	assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
		uploadBytes: 1000, downloadBytes: 2000,
	})

	now = base.Add(2 * time.Second)
	tunDev.outBytes.Store(3000)
	tunDev.inBytes.Store(5000)
	assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
		uploadBytes: 3000, downloadBytes: 5000,
		uploadBps: 1000, downloadBps: 1500,
	})

	now = base.Add(3 * time.Second)
	assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
		uploadBytes: 3000, downloadBytes: 5000,
	})
}

func TestTrafficSamplerNonPositiveElapsedDoesNotAdvanceBaseline(t *testing.T) {
	for _, tc := range []struct {
		name       string
		invalidNow time.Time
	}{
		{name: "zero elapsed", invalidNow: time.Unix(1700000001, 0)},
		{name: "negative elapsed", invalidNow: time.Unix(1700000000, 0)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			base := time.Unix(1700000000, 0)
			now := base
			sampler := newTrafficSampler(func() time.Time { return now })
			tunDev := &ohosTun{}
			tunDev.outBytes.Store(100)
			tunDev.inBytes.Store(100)
			assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
				uploadBytes: 100, downloadBytes: 100,
			})

			now = base.Add(time.Second)
			tunDev.outBytes.Store(200)
			tunDev.inBytes.Store(300)
			assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
				uploadBytes: 200, downloadBytes: 300,
				uploadBps: 100, downloadBps: 200,
			})

			now = tc.invalidNow
			tunDev.outBytes.Store(300)
			tunDev.inBytes.Store(500)
			assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
				uploadBytes: 300, downloadBytes: 500,
			})

			// 无效采样没有吃掉字节差；恢复后相对最后一个有效样本计算。
			now = base.Add(2 * time.Second)
			tunDev.outBytes.Store(400)
			tunDev.inBytes.Store(700)
			assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
				uploadBytes: 400, downloadBytes: 700,
				uploadBps: 200, downloadBps: 400,
			})
		})
	}
}

func TestTrafficSamplerCounterRollback(t *testing.T) {
	base := time.Unix(1700000000, 0)
	now := base
	sampler := newTrafficSampler(func() time.Time { return now })
	tunDev := &ohosTun{}
	tunDev.outBytes.Store(1000)
	tunDev.inBytes.Store(2000)
	sampler.sample(tunDev)

	now = base.Add(time.Second)
	tunDev.outBytes.Store(2000)
	tunDev.inBytes.Store(4000)
	assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
		uploadBytes: 2000, downloadBytes: 4000,
		uploadBps: 1000, downloadBps: 2000,
	})

	now = base.Add(2 * time.Second)
	tunDev.outBytes.Store(500)
	tunDev.inBytes.Store(700)
	assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
		uploadBytes: 500, downloadBytes: 700,
	})

	now = base.Add(3 * time.Second)
	tunDev.outBytes.Store(700)
	tunDev.inBytes.Store(1100)
	assertTrafficSnapshot(t, sampler.sample(tunDev), trafficSnapshot{
		uploadBytes: 700, downloadBytes: 1100,
		uploadBps: 200, downloadBps: 400,
	})
}

func TestTrafficSamplerNewTunAndDisconnectResetRates(t *testing.T) {
	base := time.Unix(1700000000, 0)
	now := base
	sampler := newTrafficSampler(func() time.Time { return now })
	oldTun := &ohosTun{}
	oldTun.outBytes.Store(100)
	oldTun.inBytes.Store(200)
	sampler.sample(oldTun)

	now = base.Add(time.Second)
	oldTun.outBytes.Store(200)
	oldTun.inBytes.Store(400)
	assertTrafficSnapshot(t, sampler.sample(oldTun), trafficSnapshot{
		uploadBytes: 200, downloadBytes: 400,
		uploadBps: 100, downloadBps: 200,
	})

	now = base.Add(2 * time.Second)
	assertTrafficSnapshot(t, sampler.sample(nil), trafficSnapshot{})

	// 即使断开后又看到同一个对象，也必须重新建立速率基线。
	now = base.Add(3 * time.Second)
	assertTrafficSnapshot(t, sampler.sample(oldTun), trafficSnapshot{
		uploadBytes: 200, downloadBytes: 400,
	})

	newTun := &ohosTun{}
	newTun.outBytes.Store(5000)
	newTun.inBytes.Store(6000)
	now = base.Add(4 * time.Second)
	assertTrafficSnapshot(t, sampler.sample(newTun), trafficSnapshot{
		uploadBytes: 5000, downloadBytes: 6000,
	})

	now = base.Add(5 * time.Second)
	newTun.outBytes.Store(5500)
	newTun.inBytes.Store(7000)
	assertTrafficSnapshot(t, sampler.sample(newTun), trafficSnapshot{
		uploadBytes: 5500, downloadBytes: 7000,
		uploadBps: 500, downloadBps: 1000,
	})
}

func TestControlStatusJSONTrafficFieldsAndDisconnect(t *testing.T) {
	oldTraffic := ctlTraffic
	base := time.Unix(1700000000, 0)
	now := base
	ctlTraffic = newTrafficSampler(func() time.Time { return now })
	tunDev := &ohosTun{}
	tunDev.outBytes.Store(1000)
	tunDev.inBytes.Store(2000)

	ctlMu.Lock()
	ctlSrv = nil
	ctlState = "up"
	ctlErr = ""
	ctlStarted = time.Time{}
	ctlTunFD = 7
	ctlTun = tunDev
	ctlMu.Unlock()
	t.Cleanup(func() {
		ctlMu.Lock()
		ctlState = "idle"
		ctlTunFD = -1
		ctlTun = nil
		ctlMu.Unlock()
		ctlTraffic = oldTraffic
	})

	readStatus := func() controlStatus {
		t.Helper()
		var status controlStatus
		if err := json.Unmarshal([]byte(controlStatusJSON()), &status); err != nil {
			t.Fatalf("解析 controlStatusJSON: %v", err)
		}
		return status
	}

	first := readStatus()
	if first.UploadBytes != 1000 || first.DownloadBytes != 2000 || first.UploadBps != 0 || first.DownloadBps != 0 {
		t.Fatalf("首次状态流量字段错误: %+v", first)
	}
	if first.TunStats == "" {
		t.Fatal("结构化流量字段不应移除 tunStats 诊断字符串")
	}

	now = base.Add(2 * time.Second)
	tunDev.outBytes.Store(3000)
	tunDev.inBytes.Store(6000)
	second := readStatus()
	if second.UploadBytes != 3000 || second.DownloadBytes != 6000 ||
		second.UploadBps != 1000 || second.DownloadBps != 2000 {
		t.Fatalf("第二次状态流量字段错误: %+v", second)
	}

	ctlMu.Lock()
	ctlState = "idle"
	ctlTunFD = -1
	ctlTun = nil
	ctlMu.Unlock()
	disconnected := readStatus()
	if disconnected.UploadBytes != 0 || disconnected.DownloadBytes != 0 ||
		disconnected.UploadBps != 0 || disconnected.DownloadBps != 0 {
		t.Fatalf("断开后仍暴露旧流量或速率: %+v", disconnected)
	}
}

func TestControlUpWithTunRejectsInvalidParamsBeforeStarting(t *testing.T) {
	controlDown()
	t.Cleanup(controlDown)

	ctlMu.Lock()
	generation := ctlRunGen
	ctlMu.Unlock()
	if err := controlUpWithTun("https://hs.example.com", "key", "node", t.TempDir(), "not-an-ip", 7, 1500); err == nil {
		t.Fatal("非法出口节点没有返回错误")
	}
	if err := controlUpWithTun("https://hs.example.com", "key", "node", t.TempDir(), "", -1, 1500); err == nil {
		t.Fatal("非法 VPN fd 没有返回错误")
	}

	ctlMu.Lock()
	state := ctlState
	gotGeneration := ctlRunGen
	tunFD := ctlTunFD
	ctlMu.Unlock()
	if state != "idle" || gotGeneration != generation || tunFD != -1 {
		t.Fatalf("参数校验失败却改变了运行状态: state=%q generation=%d->%d tunFD=%d",
			state, generation, gotGeneration, tunFD)
	}
}

func TestBeginControlUpSharedStateAndCancellation(t *testing.T) {
	for _, tc := range []struct {
		name   string
		tunReq *controlTunRequest
		wantFD int
	}{
		{name: "cold start", wantFD: -1},
		{name: "prebuilt tun", tunReq: &controlTunRequest{fd: 7, mtu: 1500}, wantFD: 7},
	} {
		t.Run(tc.name, func(t *testing.T) {
			controlDown()
			p := controlParams{controlURL: "https://hs.example.com", hostname: "node", stateDir: t.TempDir()}
			run, err := beginControlUp(p, tc.tunReq)
			if err != nil {
				t.Fatalf("beginControlUp: %v", err)
			}
			ctlMu.Lock()
			state := ctlState
			gotParams := ctlParams
			gotFD := ctlTunFD
			ctlMu.Unlock()
			if state != "starting" || gotParams != p || gotFD != tc.wantFD {
				t.Fatalf("共用初始化状态错误: state=%q params=%+v fd=%d", state, gotParams, gotFD)
			}

			controlDown()
			select {
			case <-run.ctx.Done():
			default:
				t.Fatal("controlDown 没有取消当前运行上下文")
			}
			assertControlDownState(t)
		})
	}
}

func TestNewControlServerKeepsColdStartTunNil(t *testing.T) {
	srv := newControlServer(controlParams{controlURL: "https://hs.example.com"}, nil)
	if srv.Tun != nil {
		t.Fatalf("冷启动得到了带类型的 nil TUN: %#v", srv.Tun)
	}
}

func prepareControlWithTunTest(t *testing.T) (controlRun, *tsnet.Server, *ohosTun) {
	t.Helper()
	oldUp := controlServerUp
	oldClose := closeControlServer
	f, err := os.CreateTemp(t.TempDir(), "control-up-tun")
	if err != nil {
		t.Fatalf("创建测试 TUN 文件: %v", err)
	}
	t.Cleanup(func() { _ = f.Close() })
	tdev := &ohosTun{
		file:   f,
		name:   "tun0",
		mtu:    1500,
		events: make(chan tun.Event, 1),
	}
	srv := newControlServer(controlParams{authKey: "key"}, tdev)

	ctlMu.Lock()
	if ctlCancel != nil {
		ctlCancel()
	}
	ctlRunGen++
	ctx, cancel := context.WithCancel(context.Background())
	ctlCancel = cancel
	run := controlRun{generation: ctlRunGen, ctx: ctx}
	ctlSrv = srv
	ctlState = "starting"
	ctlErr = ""
	ctlTunFD = 7
	ctlTun = tdev
	ctlMu.Unlock()

	t.Cleanup(func() {
		ctlMu.Lock()
		if ctlCancel != nil {
			ctlCancel()
		}
		ctlRunGen++
		ctlCancel = nil
		ctlSrv = nil
		ctlState = "idle"
		ctlErr = ""
		ctlParams = controlParams{}
		ctlTunFD = -1
		ctlTun = nil
		ctlMu.Unlock()
		_ = tdev.Close()
		controlServerUp = oldUp
		closeControlServer = oldClose
	})
	return run, srv, tdev
}

func TestBringUpWithTunRunsOnceAndCleansUpOnFailure(t *testing.T) {
	run, srv, tdev := prepareControlWithTunTest(t)
	upCalls := 0
	closeCalls := 0
	controlServerUp = func(got *tsnet.Server, ctx context.Context) (*ipnstate.Status, error) {
		upCalls++
		if got != srv || got.Tun != tdev {
			t.Errorf("Up 前 server 未设置预建 TUN: srv=%p got=%p tun=%p", srv, got, got.Tun)
		}
		return nil, errors.New("测试 Up 失败")
	}
	closeControlServer = func(got *tsnet.Server) error {
		closeCalls++
		if got != srv {
			t.Errorf("关闭了错误的 server: got=%p want=%p", got, srv)
		}
		return nil
	}

	bringUp(run, srv, "")
	if upCalls != 1 {
		t.Fatalf("Up 调用次数=%d, 应为 1", upCalls)
	}
	if closeCalls != 1 {
		t.Fatalf("失败后 server 关闭次数=%d, 应为 1", closeCalls)
	}
	if !tdev.closed.Load() {
		t.Fatal("Up 失败后 TUN 没有关闭")
	}
	ctlMu.Lock()
	state := ctlState
	errText := ctlErr
	gotSrv := ctlSrv
	gotTun := ctlTun
	gotFD := ctlTunFD
	ctlMu.Unlock()
	if state != "failed" || errText != "测试 Up 失败" || gotSrv != nil || gotTun != nil || gotFD != -1 {
		t.Fatalf("失败清理状态错误: state=%q err=%q srv=%p tun=%p fd=%d",
			state, errText, gotSrv, gotTun, gotFD)
	}
}

func prepareControlAttachRaceTest(t *testing.T) *tsnet.Server {
	t.Helper()
	oldClose := closeControlServer
	oldNewTun := newControlTun
	old := &tsnet.Server{}

	ctlMu.Lock()
	if ctlCancel != nil {
		ctlCancel()
	}
	ctlRunGen++
	ctlCancel = nil
	ctlSrv = old
	ctlState = "up"
	ctlErr = ""
	ctlParams = controlParams{
		controlURL: "https://hs.example.com",
		hostname:   "lifecycle-test",
		stateDir:   t.TempDir(),
	}
	ctlTunFD = -1
	ctlTun = nil
	ctlPings = nil
	ctlPathPings = nil
	ctlMu.Unlock()

	t.Cleanup(func() {
		// 等挂接 goroutine 彻底退出后再恢复测试钩子, 避免测试间串扰。
		ctlAttachWG.Wait()
		ctlMu.Lock()
		if ctlCancel != nil {
			ctlCancel()
		}
		ctlRunGen++
		ctlCancel = nil
		ctlSrv = nil
		ctlState = "idle"
		ctlErr = ""
		ctlParams = controlParams{}
		ctlTunFD = -1
		ctlTun = nil
		ctlPings = nil
		ctlPathPings = nil
		ctlMu.Unlock()
		closeControlServer = oldClose
		newControlTun = oldNewTun
	})
	return old
}

func waitControlSignal(t *testing.T, ch <-chan struct{}, what string) {
	t.Helper()
	select {
	case <-ch:
	case <-time.After(2 * time.Second):
		t.Fatalf("等待%s超时", what)
	}
}

func waitControlAttach(t *testing.T) {
	t.Helper()
	done := make(chan struct{})
	go func() {
		ctlAttachWG.Wait()
		close(done)
	}()
	waitControlSignal(t, done, "挂接 goroutine 退出")
}

func assertControlDownState(t *testing.T) {
	t.Helper()
	ctlMu.Lock()
	state := ctlState
	srv := ctlSrv
	tun := ctlTun
	ctlMu.Unlock()
	if state != "idle" || srv != nil || tun != nil {
		t.Fatalf("down 后控制面被旧任务复活: state=%q srv=%p tun=%p", state, srv, tun)
	}
}

func TestControlAttachTunDownDuringOldServerClose(t *testing.T) {
	old := prepareControlAttachRaceTest(t)
	closeStarted := make(chan struct{})
	releaseClose := make(chan struct{})
	var releaseOnce sync.Once
	release := func() { releaseOnce.Do(func() { close(releaseClose) }) }
	t.Cleanup(release)
	newTunCalled := make(chan struct{}, 1)
	closeControlServer = func(srv *tsnet.Server) error {
		if srv != old {
			return nil
		}
		close(closeStarted)
		<-releaseClose
		return nil
	}
	newControlTun = func(fd int, name string, mtu int) (*ohosTun, error) {
		newTunCalled <- struct{}{}
		return nil, errors.New("过期任务不应创建 TUN")
	}

	if err := controlAttachTun(7, 1500); err != nil {
		t.Fatalf("controlAttachTun: %v", err)
	}
	waitControlSignal(t, closeStarted, "旧 server 开始关闭")
	controlDown()
	release()
	waitControlAttach(t)

	select {
	case <-newTunCalled:
		t.Fatal("down 后旧挂接任务仍创建了 TUN")
	default:
	}
	assertControlDownState(t)
}

func TestControlAttachTunDownDuringTunCreate(t *testing.T) {
	prepareControlAttachRaceTest(t)
	closeControlServer = func(srv *tsnet.Server) error { return nil }
	createStarted := make(chan struct{})
	releaseCreate := make(chan struct{})
	var releaseOnce sync.Once
	release := func() { releaseOnce.Do(func() { close(releaseCreate) }) }
	t.Cleanup(release)

	f, err := os.CreateTemp(t.TempDir(), "control-tun")
	if err != nil {
		t.Fatalf("创建测试 TUN 文件: %v", err)
	}
	t.Cleanup(func() { _ = f.Close() })
	tdev := &ohosTun{
		file:   f,
		name:   "tun0",
		mtu:    1500,
		events: make(chan tun.Event, 1),
	}
	newControlTun = func(fd int, name string, mtu int) (*ohosTun, error) {
		close(createStarted)
		<-releaseCreate
		return tdev, nil
	}

	if err := controlAttachTun(7, 1500); err != nil {
		t.Fatalf("controlAttachTun: %v", err)
	}
	waitControlSignal(t, createStarted, "TUN 创建")
	controlDown()
	release()
	waitControlAttach(t)

	if !tdev.closed.Load() {
		t.Fatal("down 期间创建完成的过期 TUN 没有关闭")
	}
	assertControlDownState(t)
}
