package outbound

import (
	"testing"

	C "github.com/metacubex/mihomo/constant"
)

type noTCPHandshakeAdapter struct {
	*Base
}

func (a *noTCPHandshakeAdapter) SupportsTCPHandshake() bool {
	return false
}

func TestAutoCloseProxyAdapterForwardsTCPHandshakeSupport(t *testing.T) {
	base := NewBase(BaseOption{Name: "node", Type: C.Vmess})
	if !base.SupportsTCPHandshake() {
		t.Fatal("default vmess should support TCP handshake")
	}

	wrapped := NewAutoCloseProxyAdapter(&noTCPHandshakeAdapter{Base: base})
	support, ok := wrapped.(interface{ SupportsTCPHandshake() bool })
	if !ok {
		t.Fatal("autoCloseProxyAdapter should expose SupportsTCPHandshake")
	}
	if support.SupportsTCPHandshake() {
		t.Fatal("autoCloseProxyAdapter should forward the wrapped proxy's answer")
	}

	mux := &SingMux{ProxyAdapter: &noTCPHandshakeAdapter{Base: base}}
	if mux.SupportsTCPHandshake() {
		t.Fatal("SingMux should forward the wrapped proxy's answer")
	}
}
