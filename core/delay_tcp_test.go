package core

import (
	"net"
	"sync"
	"testing"
	"time"

	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

type tcpTestProxy struct {
	constant.Proxy
	addr string
}

func (p *tcpTestProxy) Addr() string { return p.addr }

func TestHandleTestTcpDelayMeasuresHandshake(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	var accept sync.WaitGroup
	accept.Add(1)
	go func() {
		defer accept.Done()
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			_ = conn.Close()
		}
	}()
	t.Cleanup(func() {
		_ = listener.Close()
		accept.Wait()
	})

	proxy := &tcpTestProxy{Proxy: namedProxy("tcp-node"), addr: listener.Addr().String()}
	tunnel.UpdateProxies(map[string]constant.Proxy{"tcp-node": proxy}, nil)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	result := handleTestTcpDelay(&TestTcpDelayParams{
		ProxyName: "tcp-node",
		Timeout:   2000,
	})
	if result == nil {
		t.Fatal("handleTestTcpDelay returned nil with free slots")
	}
	if result.Value <= 0 {
		t.Fatalf("value = %d, want a positive TCP handshake delay", result.Value)
	}
	if result.Name != "tcp-node" {
		t.Fatalf("name = %q, want tcp-node", result.Name)
	}
}

func TestHandleTestTcpDelayReportsRefusedPort(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	addr := listener.Addr().String()
	_ = listener.Close()

	proxy := &tcpTestProxy{Proxy: namedProxy("tcp-refused"), addr: addr}
	tunnel.UpdateProxies(map[string]constant.Proxy{"tcp-refused": proxy}, nil)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	result := handleTestTcpDelay(&TestTcpDelayParams{
		ProxyName: "tcp-refused",
		Timeout:   2000,
	})
	if result == nil {
		t.Fatal("handleTestTcpDelay returned nil with free slots")
	}
	if result.Value != delayFailed {
		t.Fatalf("value = %d, want %d for a refused port", result.Value, delayFailed)
	}
}

func TestHandleTestTcpDelayHandlesMissingProxyAndAddress(t *testing.T) {
	t.Run("missing proxy", func(t *testing.T) {
		result := handleTestTcpDelay(&TestTcpDelayParams{ProxyName: "missing", Timeout: 1})
		if result == nil || result.Value != delayFailed {
			t.Fatalf("result = %+v, want delayFailed", result)
		}
	})

	t.Run("empty address", func(t *testing.T) {
		proxy := &tcpTestProxy{Proxy: namedProxy("no-addr")}
		tunnel.UpdateProxies(map[string]constant.Proxy{"no-addr": proxy}, nil)
		t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

		result := handleTestTcpDelay(&TestTcpDelayParams{ProxyName: "no-addr", Timeout: 1})
		if result == nil || result.Value != delayFailed {
			t.Fatalf("result = %+v, want delayFailed", result)
		}
	})
}

func TestHandleTestTcpDelayHonoursSlotTimeout(t *testing.T) {
	for i := 0; i < delayTestConcurrency; i++ {
		delayTestSlots <- struct{}{}
	}
	t.Cleanup(func() {
		for i := 0; i < delayTestConcurrency; i++ {
			<-delayTestSlots
		}
	})

	proxy := &tcpTestProxy{Proxy: namedProxy("tcp-busy"), addr: "127.0.0.1:1"}
	tunnel.UpdateProxies(map[string]constant.Proxy{"tcp-busy": proxy}, nil)
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	start := time.Now()
	result := handleTestTcpDelay(&TestTcpDelayParams{ProxyName: "tcp-busy", Timeout: 50})
	if result != nil {
		t.Fatalf("result = %+v, want nil when no slot arrives before the timeout", result)
	}
	if elapsed := time.Since(start); elapsed < 40*time.Millisecond {
		t.Fatalf("returned after %v, want it to wait out the timeout", elapsed)
	}
}
