package provider

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/common/utils"
	C "github.com/metacubex/mihomo/constant"
)

type testProxyAdapter struct {
	*outbound.Base
	dial func(ctx context.Context, metadata *C.Metadata) (C.Conn, error)
	info *C.ProxyInfo
}

func (p *testProxyAdapter) DialContext(ctx context.Context, metadata *C.Metadata) (C.Conn, error) {
	if p.dial != nil {
		return p.dial(ctx, metadata)
	}
	return nil, errors.New("dial failed")
}

func (p *testProxyAdapter) ProxyInfo() C.ProxyInfo {
	if p.info != nil {
		return *p.info
	}
	return p.Base.ProxyInfo()
}

type testNode struct {
	proxy *adapter.Proxy
	calls atomic.Int32
}

func openProbeTarget(t *testing.T) string {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			_ = conn.Close()
		}
	}()
	return listener.Addr().String()
}

func closedProbeTarget(t *testing.T) string {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	address := listener.Addr().String()
	_ = listener.Close()
	return address
}

func newFallbackTestNodes(t *testing.T) (string, func(name string, adapterType C.AdapterType, addr string, succeeds bool) *testNode) {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	t.Cleanup(server.Close)
	testURL := server.URL + "/generate_204"
	serverAddr := server.Listener.Addr().String()

	return testURL, func(name string, adapterType C.AdapterType, addr string, succeeds bool) *testNode {
		node := &testNode{}
		base := outbound.NewBase(outbound.BaseOption{Name: name, Type: adapterType, Addr: addr})
		adapterImpl := &testProxyAdapter{Base: base}
		adapterImpl.dial = func(ctx context.Context, _ *C.Metadata) (C.Conn, error) {
			node.calls.Add(1)
			if !succeeds {
				return nil, errors.New("node failed")
			}
			conn, err := (&net.Dialer{}).DialContext(ctx, "tcp", serverAddr)
			if err != nil {
				return nil, err
			}
			return outbound.NewConn(conn, adapterImpl), nil
		}
		node.proxy = adapter.NewProxy(adapterImpl)
		return node
	}
}

func runFallbackCheck(t *testing.T, testURL string, nodes []*testNode) *HealthCheck {
	t.Helper()
	expectedStatus, err := utils.NewUnsignedRanges[uint16]("204")
	if err != nil {
		t.Fatalf("parse expected status: %v", err)
	}
	proxies := make([]C.Proxy, len(nodes))
	for i, node := range nodes {
		proxies[i] = node.proxy
	}
	hc := NewHealthCheck(proxies, testURL, 2000, 10, true, expectedStatus)
	hc.EnableFallbackProbe()
	t.Cleanup(hc.close)
	hc.check()
	return hc
}

func TestFallbackProbeIgnoresHandshakesWhenFirstIsAlive(t *testing.T) {
	testURL, node := newFallbackTestNodes(t)
	first := node("first", C.Shadowsocks, closedProbeTarget(t), true)
	second := node("second", C.Shadowsocks, closedProbeTarget(t), true)
	third := node("third", C.Shadowsocks, closedProbeTarget(t), true)

	runFallbackCheck(t, testURL, []*testNode{first, second, third})

	if !first.proxy.AliveForTestUrl(testURL) {
		t.Fatal("first node should be alive")
	}
	if got := first.calls.Load(); got != 1 {
		t.Fatalf("first URLTest calls = %d, want 1", got)
	}
	for _, n := range []*testNode{second, third} {
		if got := n.calls.Load(); got != 0 {
			t.Fatalf("%s URLTest calls = %d, want 0", n.proxy.Name(), got)
		}
		if !n.proxy.AliveForTestUrl(testURL) {
			t.Fatalf("%s should stay alive: handshake results must be ignored when first is alive", n.proxy.Name())
		}
	}
}

func TestFallbackProbeSkipsFailedTCPHandshake(t *testing.T) {
	testURL, node := newFallbackTestNodes(t)
	first := node("first", C.Shadowsocks, openProbeTarget(t), false)
	second := node("second", C.Shadowsocks, closedProbeTarget(t), true)
	third := node("third", C.Shadowsocks, openProbeTarget(t), true)
	fourth := node("fourth", C.Shadowsocks, openProbeTarget(t), true)

	runFallbackCheck(t, testURL, []*testNode{first, second, third, fourth})

	if first.proxy.AliveForTestUrl(testURL) {
		t.Fatal("first node should be dead after a failed URLTest")
	}
	if got := first.calls.Load(); got != 1 {
		t.Fatalf("first URLTest calls = %d, want 1", got)
	}
	if second.proxy.AliveForTestUrl(testURL) {
		t.Fatal("second node should be marked dead after a failed TCP handshake")
	}
	if got := second.calls.Load(); got != 0 {
		t.Fatalf("second URLTest calls = %d, want 0 (skipped)", got)
	}
	if history := second.proxy.DelayHistoryForTestUrl(testURL); len(history) == 0 {
		t.Fatal("skipped node should have a failed history entry")
	}
	if !third.proxy.AliveForTestUrl(testURL) {
		t.Fatal("third node should be alive")
	}
	if got := third.calls.Load(); got != 1 {
		t.Fatalf("third URLTest calls = %d, want 1", got)
	}
	if got := fourth.calls.Load(); got != 0 {
		t.Fatalf("fourth URLTest calls = %d, want 0 after third became current", got)
	}
	if !fourth.proxy.AliveForTestUrl(testURL) {
		t.Fatal("fourth node should keep its previous state")
	}
}

func TestFallbackProbeDoesNotPrefilterUnsupportedNodes(t *testing.T) {
	for _, tc := range []struct {
		name        string
		adapterType C.AdapterType
		interface_  string
		dialerProxy string
	}{
		{name: "udp protocol", adapterType: C.Hysteria2},
		{name: "custom interface", adapterType: C.Shadowsocks, interface_: "utun-test"},
		{name: "dialer proxy", adapterType: C.Shadowsocks, dialerProxy: "front"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			testURL, node := newFallbackTestNodes(t)
			first := node("first", C.Shadowsocks, openProbeTarget(t), false)
			second := node("second", tc.adapterType, closedProbeTarget(t), true)
			base := second.proxy.Adapter().(*testProxyAdapter)
			if tc.interface_ != "" {
				base.Base = outbound.NewBase(outbound.BaseOption{
					Name:      "second",
					Type:      tc.adapterType,
					Addr:      base.Addr(),
					Interface: tc.interface_,
				})
			}
			if tc.dialerProxy != "" {
				info := base.Base.ProxyInfo()
				info.DialerProxy = tc.dialerProxy
				base.info = &info
			}

			runFallbackCheck(t, testURL, []*testNode{first, second})

			if got := second.calls.Load(); got != 1 {
				t.Fatalf("second URLTest calls = %d, want 1", got)
			}
			if !second.proxy.AliveForTestUrl(testURL) {
				t.Fatal("second node should be alive after URLTest")
			}
		})
	}
}
