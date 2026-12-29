package dialer

import (
	"context"
	"time"
)

// TCPHandshake dials address over TCP, completes the TCP handshake and closes
// the connection immediately. It does not authenticate or proxy any traffic.
// The returned duration is the time spent on the handshake.
func TCPHandshake(ctx context.Context, address string, options ...Option) (time.Duration, error) {
	start := time.Now()
	conn, err := DialContext(ctx, "tcp", address, options...)
	if err != nil {
		return 0, err
	}
	_ = conn.Close()
	return time.Since(start), nil
}
