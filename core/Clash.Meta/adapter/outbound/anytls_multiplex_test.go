package outbound

import "testing"

func TestAnyTLSMultiplexDefaults(t *testing.T) {
	oldEnabled, oldMaxStreams := AnyTLSMultiplexDefaults()
	t.Cleanup(func() {
		SetAnyTLSMultiplexDefaults(oldEnabled, oldMaxStreams)
	})

	SetAnyTLSMultiplexDefaults(false, 24)
	if enabled, maxStreams := AnyTLSMultiplexDefaults(); enabled || maxStreams != 24 {
		t.Fatalf("defaults = %v/%d, want false/24", enabled, maxStreams)
	}

	SetAnyTLSMultiplexDefaults(true, 0)
	if enabled, maxStreams := AnyTLSMultiplexDefaults(); !enabled || maxStreams != DefaultAnyTLSMultiplexMaxStreams {
		t.Fatalf("defaults = %v/%d, want true/%d", enabled, maxStreams, DefaultAnyTLSMultiplexMaxStreams)
	}

	if multiplex, maxStreams := anyTLSMultiplexSettings(AnyTLSOption{}); !multiplex || maxStreams != DefaultAnyTLSMultiplexMaxStreams {
		t.Fatalf("default settings = %v/%d", multiplex, maxStreams)
	}
	SetAnyTLSMultiplexDefaults(false, 24)
	if multiplex, maxStreams := anyTLSMultiplexSettings(AnyTLSOption{}); multiplex || maxStreams != 24 {
		t.Fatalf("global override = %v/%d, want false/24", multiplex, maxStreams)
	}
	if multiplex, maxStreams := anyTLSMultiplexSettings(AnyTLSOption{Multiplex: true}); !multiplex || maxStreams != 24 {
		t.Fatalf("per-proxy enable = %v/%d, want true/24", multiplex, maxStreams)
	}
	if multiplex, maxStreams := anyTLSMultiplexSettings(AnyTLSOption{MultiplexMaxStreams: 8}); multiplex || maxStreams != 8 {
		t.Fatalf("per-proxy cap = %v/%d, want false/8", multiplex, maxStreams)
	}
}
