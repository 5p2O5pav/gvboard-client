package dialer

import (
	"context"
	"net"
	"testing"
	"time"
)

func TestTCPHandshakeCompletesHandshake(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	t.Cleanup(func() { _ = listener.Close() })

	accepted := make(chan struct{}, 1)
	go func() {
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		accepted <- struct{}{}
		_ = conn.Close()
	}()

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	delay, err := TCPHandshake(ctx, listener.Addr().String())
	if err != nil {
		t.Fatalf("TCPHandshake: %v", err)
	}
	if delay < 0 {
		t.Fatalf("delay = %v, want non-negative", delay)
	}

	select {
	case <-accepted:
	case <-time.After(2 * time.Second):
		t.Fatal("server did not accept the handshake")
	}
}

func TestTCPHandshakeReportsRefusedPort(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	address := listener.Addr().String()
	_ = listener.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	if _, err := TCPHandshake(ctx, address); err == nil {
		t.Fatal("TCPHandshake succeeded on a refused port")
	}
}

func TestTCPHandshakeHonoursCanceledContext(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := TCPHandshake(ctx, "127.0.0.1:1"); err == nil {
		t.Fatal("TCPHandshake succeeded with a canceled context")
	}
}
