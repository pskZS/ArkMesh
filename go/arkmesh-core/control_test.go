package main

import "testing"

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
