package config

import "testing"

func TestAnyTLSMultiplexRawConfigDefaults(t *testing.T) {
	raw, err := UnmarshalRawConfig([]byte("mode: rule\n"))
	if err != nil {
		t.Fatal(err)
	}
	if !raw.AnyTLSMultiplex {
		t.Fatal("anytls-multiplex should default to true")
	}
	if raw.AnyTLSMultiplexMaxStreams != 16 {
		t.Fatalf("anytls-multiplex-max-streams = %d, want 16", raw.AnyTLSMultiplexMaxStreams)
	}

	raw, err = UnmarshalRawConfig([]byte("anytls-multiplex: false\nanytls-multiplex-max-streams: 24\n"))
	if err != nil {
		t.Fatal(err)
	}
	if raw.AnyTLSMultiplex {
		t.Fatal("explicit anytls-multiplex: false was not honored")
	}
	if raw.AnyTLSMultiplexMaxStreams != 24 {
		t.Fatalf("anytls-multiplex-max-streams = %d, want 24", raw.AnyTLSMultiplexMaxStreams)
	}
}
