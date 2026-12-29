package main

import (
	"context"
	"net"
	"time"

	"github.com/metacubex/mihomo/component/dialer"
)

func Listen(network, address string) (net.Listener, error) {
	lc := net.ListenConfig{}

	var lastErr error
	for i := 0; i < 5; i++ {
		l, err := lc.Listen(context.Background(), network, address)
		if err == nil {
			return l, nil
		}

		lastErr = err
		time.Sleep(time.Millisecond * 200)
	}
	return nil, lastErr
}

func ListenPacket(network, address string) (net.PacketConn, error) {
	var lastErr error
	for i := 0; i < 5; i++ {
		l, err := net.ListenPacket(network, address)
		if err == nil {
			return l, nil
		}

		lastErr = err
		time.Sleep(time.Millisecond * 200)
	}
	return nil, lastErr
}

func TCPing(addr string) bool {
	for i := 0; i < 10; i++ {
		ctx, cancel := context.WithTimeout(context.Background(), dialer.DefaultTCPTimeout)
		_, err := dialer.TCPHandshake(ctx, addr)
		cancel()
		if err == nil {
			return true
		}
		time.Sleep(time.Millisecond * 500)
	}

	return false
}
