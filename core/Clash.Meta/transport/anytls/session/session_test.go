package session

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/transport/anytls/padding"
)

func newTestPadding() *atomic.Pointer[padding.PaddingFactory] {
	var p atomic.Pointer[padding.PaddingFactory]
	padding.UpdatePaddingScheme(padding.DefaultPaddingScheme, &p)
	return &p
}

func waitFor(t *testing.T, timeout time.Duration, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for %s", what)
}

func testLimits() Limits {
	return Limits{
		MaxStreamsPerSession:    16,
		MaxStreamQueueBytes:     4 << 10,
		MaxSessionBufferedBytes: 64 << 10,
		MaxOutboundQueueBytes:   64 << 10,
		MaxQueueItems:           64,
		GlobalBufferBytes:       256 << 10,
	}
}

func TestSlowStreamIsolation(t *testing.T) {
	p := newTestPadding()
	clientConn, serverConn := net.Pipe()
	limits := testLimits()
	limits.MaxStreamQueueBytes = 1024
	limits.MaxSessionBufferedBytes = 16 << 10
	limits.MaxOutboundQueueBytes = 8 << 10

	var serverWG sync.WaitGroup
	serverSess := newServerSession(serverConn, func(st *Stream) {
		serverWG.Add(1)
		go func() {
			defer serverWG.Done()
			var marker [1]byte
			if _, err := io.ReadFull(st, marker[:]); err != nil {
				_ = st.Close()
				return
			}
			switch marker[0] {
			case 'S':
				_ = st.HandshakeSuccess()
				chunk := make([]byte, 1024)
				for i := 0; i < 128; i++ {
					if _, err := st.Write(chunk); err != nil {
						break
					}
				}
				_ = st.Close()
			case 'E':
				_ = st.HandshakeSuccess()
				buf := make([]byte, 4096)
				for {
					n, err := st.Read(buf)
					if n > 0 {
						if _, werr := st.Write(buf[:n]); werr != nil {
							break
						}
					}
					if err != nil {
						break
					}
				}
				_ = st.Close()
			default:
				_ = st.Close()
			}
		}()
	}, p, limits, nil)
	go serverSess.Run()

	clientSess := newClientSession(clientConn, p, "", limits, nil)
	clientSess.synAckTimeout = 200 * time.Millisecond
	clientSess.Run()
	defer clientSess.Close()

	slow, err := clientSess.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := slow.Write([]byte{'S'}); err != nil {
		t.Fatal(err)
	}

	// The slow stream is intentionally not read. The server keeps writing
	// until the client's bounded stream queue overflows.
	// The slow stream may deliver data that was already queued before the
	// overflow; keep reading until the stream is eventually closed.
	_ = slow.SetReadDeadline(time.Now().Add(3 * time.Second))
	var slowErr error
	buf := make([]byte, 512)
	for {
		_, slowErr = slow.Read(buf)
		if slowErr != nil {
			break
		}
	}
	if errors.Is(slowErr, os.ErrDeadlineExceeded) {
		t.Fatalf("slow stream was not closed after queue overflow, err = %v", slowErr)
	}
	if clientSess.IsClosed() {
		t.Fatal("slow stream overflow closed the whole session")
	}

	echo, err := clientSess.OpenStream()
	if err != nil {
		t.Fatalf("open echo stream after overflow: %v", err)
	}
	payload := []byte("hello-after-overflow")
	if _, err := echo.Write(append([]byte{'E'}, payload...)); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len(payload))
	if _, err := io.ReadFull(echo, got); err != nil {
		t.Fatalf("read echo stream: %v", err)
	}
	if string(got) != string(payload) {
		t.Fatalf("unexpected echo: %q", got)
	}
	_ = echo.Close()

	waitFor(t, 3*time.Second, "client buffer accounting to return to zero", func() bool {
		return clientSess.account.totalUsed() == 0
	})
}

func TestSYNACKTimeoutOnlyClosesStream(t *testing.T) {
	p := newTestPadding()
	clientConn, serverConn := net.Pipe()
	limits := testLimits()

	serverSess := newServerSession(serverConn, func(st *Stream) {
		go func() {
			var marker [1]byte
			_, _ = io.ReadFull(st, marker[:])
			switch marker[0] {
			case '1':
				_ = st.HandshakeSuccess()
				_, _ = st.Write([]byte{'A'})
				_, _ = io.Copy(io.Discard, st)
			case '2':
				// Intentionally never send SYNACK.
				_, _ = io.Copy(io.Discard, st)
			case '3':
				_ = st.HandshakeSuccess()
				_, _ = st.Write(marker[:])
				_, _ = io.Copy(io.Discard, st)
			}
			_ = st.Close()
		}()
	}, p, limits, nil)
	go serverSess.Run()
	defer serverSess.Close()

	clientSess := newClientSession(clientConn, p, "", limits, nil)
	clientSess.synAckTimeout = 60 * time.Millisecond
	clientSess.Run()
	defer clientSess.Close()

	first, err := clientSess.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := first.Write([]byte{'1'}); err != nil {
		t.Fatal(err)
	}
	var ack [1]byte
	if _, err := io.ReadFull(first, ack[:]); err != nil {
		t.Fatal(err)
	}
	waitFor(t, 2*time.Second, "server settings", func() bool {
		return clientSess.peerVersion.Load() >= 2
	})
	_ = first.Close()

	second, err := clientSess.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := second.Write([]byte{'2'}); err != nil {
		t.Fatal(err)
	}
	waitFor(t, 2*time.Second, "second stream SYNACK timeout", func() bool {
		_ = second.SetWriteDeadline(time.Now().Add(20 * time.Millisecond))
		_, err := second.Write([]byte{'x'})
		return err != nil
	})
	if clientSess.IsClosed() {
		t.Fatal("SYNACK timeout closed the whole session")
	}

	third, err := clientSess.OpenStream()
	if err != nil {
		t.Fatalf("open stream after SYNACK timeout: %v", err)
	}
	if _, err := third.Write([]byte{'3'}); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 1)
	if _, err := io.ReadFull(third, got); err != nil {
		t.Fatalf("third stream failed: %v", err)
	}
	if got[0] != '3' {
		t.Fatalf("unexpected third stream response: %q", got)
	}
	_ = third.Close()
	if clientSess.IsClosed() {
		t.Fatal("session closed unexpectedly")
	}
}

type blockingConn struct {
	closed   chan struct{}
	closeOne sync.Once
}

func newBlockingConn() *blockingConn {
	return &blockingConn{closed: make(chan struct{})}
}

func (c *blockingConn) Read([]byte) (int, error) {
	<-c.closed
	return 0, io.EOF
}

func (c *blockingConn) Write([]byte) (int, error) {
	<-c.closed
	return 0, net.ErrClosed
}

func (c *blockingConn) Close() error {
	c.closeOne.Do(func() { close(c.closed) })
	return nil
}

func (c *blockingConn) LocalAddr() net.Addr              { return dummyAddr("local") }
func (c *blockingConn) RemoteAddr() net.Addr             { return dummyAddr("remote") }
func (c *blockingConn) SetDeadline(time.Time) error      { return nil }
func (c *blockingConn) SetReadDeadline(time.Time) error  { return nil }
func (c *blockingConn) SetWriteDeadline(time.Time) error { return nil }

type dummyAddr string

func (a dummyAddr) Network() string { return "test" }
func (a dummyAddr) String() string  { return string(a) }

func TestOutboundQueueBackpressureAndMemoryRelease(t *testing.T) {
	p := newTestPadding()
	limits := testLimits()
	limits.MaxOutboundQueueBytes = 400
	limits.MaxSessionBufferedBytes = 2 << 10
	limits.MaxStreamQueueBytes = 2 << 10

	sess := newClientSession(newBlockingConn(), p, "", limits, nil)
	sess.Run()
	defer sess.Close()

	st, err := sess.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	chunk := make([]byte, 128)
	blocked := false
	for i := 0; i < 32; i++ {
		_ = st.SetWriteDeadline(time.Now().Add(30 * time.Millisecond))
		if _, err := st.Write(chunk); err != nil {
			if !errors.Is(err, os.ErrDeadlineExceeded) {
				t.Fatalf("write %d failed with unexpected error: %v", i, err)
			}
			blocked = true
			break
		}
	}
	if !blocked {
		t.Fatal("expected outbound queue backpressure")
	}
	if sess.IsClosed() {
		t.Fatal("outbound queue pressure closed the session instead of applying backpressure")
	}
	if used := sess.account.totalUsed(); used > limits.MaxSessionBufferedBytes {
		t.Fatalf("buffer accounting exceeded limit: %d", used)
	}

	_ = sess.Close()
	waitFor(t, 2*time.Second, "session buffers to be released", func() bool {
		return sess.account.totalUsed() == 0
	})
}

func TestIdleSessionPoolOnlyPoolsIdleSessionsOnce(t *testing.T) {
	p := newTestPadding()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	var dials atomic.Int32
	dialOut := func(context.Context) (net.Conn, error) {
		dials.Add(1)
		clientConn, serverConn := net.Pipe()
		server := newServerSession(serverConn, func(st *Stream) {
			go func() {
				_ = st.HandshakeSuccess()
				buf := make([]byte, 64)
				for {
					n, err := st.Read(buf)
					if n > 0 {
						if _, werr := st.Write(buf[:n]); werr != nil {
							break
						}
					}
					if err != nil {
						break
					}
				}
				_ = st.Close()
			}()
		}, p, testLimits(), nil)
		go server.Run()
		return clientConn, nil
	}

	client := NewClient(ctx, dialOut, p, "", 30*time.Second, 30*time.Second, 0, false, false, 0, testLimits())
	defer client.Close()

	openEcho := func(payload string) net.Conn {
		st, err := client.CreateStream(ctx)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := st.Write([]byte(payload)); err != nil {
			t.Fatal(err)
		}
		got := make([]byte, len(payload))
		if _, err := io.ReadFull(st, got); err != nil {
			t.Fatal(err)
		}
		if string(got) != payload {
			t.Fatalf("echo = %q, want %q", got, payload)
		}
		return st
	}

	st1 := openEcho("one")
	client.idleSessionLock.Lock()
	pooledWhileActive := client.idleSession.Len()
	client.idleSessionLock.Unlock()
	if pooledWhileActive != 0 {
		t.Fatalf("active session was pooled: %d", pooledWhileActive)
	}

	st2 := openEcho("two")
	if got := dials.Load(); got != 2 {
		t.Fatalf("expected two sessions while two streams active, got %d", got)
	}

	_ = st1.Close()
	waitFor(t, 2*time.Second, "first session to enter idle pool", func() bool {
		client.idleSessionLock.Lock()
		defer client.idleSessionLock.Unlock()
		return client.idleSession.Len() == 1
	})

	st3 := openEcho("three")
	if got := dials.Load(); got != 2 {
		t.Fatalf("idle session was not reused, dials = %d", got)
	}

	_ = st2.Close()
	_ = st3.Close()
	waitFor(t, 2*time.Second, "both sessions to enter idle pool", func() bool {
		client.idleSessionLock.Lock()
		defer client.idleSessionLock.Unlock()
		return client.idleSession.Len() == 2
	})

	if client.idleSession.Len() > 2 {
		t.Fatalf("duplicate idle pool entries: %d", client.idleSession.Len())
	}
}

func TestGlobalBudgetEvictsSlowStreamAcrossSessions(t *testing.T) {
	p := newTestPadding()
	limits := testLimits()
	limits.MaxStreamQueueBytes = 2 << 10
	limits.MaxSessionBufferedBytes = 4 << 10
	limits.MaxOutboundQueueBytes = 4 << 10
	limits.GlobalBufferBytes = 800
	global := newGlobalBudget(limits.GlobalBufferBytes)

	sessA := newClientSession(newBlockingConn(), p, "", limits, global)
	sessA.Run()
	defer sessA.Close()
	streamA, err := sessA.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	chunk := make([]byte, 200)
	for i := 0; i < 3; i++ {
		if _, err := streamA.Write(chunk); err != nil {
			t.Fatalf("stream A write %d: %v", i, err)
		}
	}

	sessB := newClientSession(newBlockingConn(), p, "", limits, global)
	sessB.Run()
	defer sessB.Close()
	streamB, err := sessB.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := streamB.Write(chunk); err != nil {
		t.Fatalf("stream B should evict the slow stream and succeed: %v", err)
	}
	if !streamA.isClosed() {
		t.Fatal("slow stream A was not evicted")
	}
	if streamB.isClosed() || sessB.IsClosed() {
		t.Fatal("healthy session/stream was affected by global budget pressure")
	}

	_ = sessA.Close()
	_ = sessB.Close()
	waitFor(t, 2*time.Second, "global budget release", func() bool {
		return global.used.Load() == 0
	})
}

func TestCloseFlushesQueuedOutboundData(t *testing.T) {
	p := newTestPadding()
	clientConn, serverConn := net.Pipe()
	received := make(chan int, 1)
	serverSess := newServerSession(serverConn, func(st *Stream) {
		go func() {
			defer st.Close()
			data, _ := io.ReadAll(st)
			received <- len(data)
		}()
	}, p, testLimits(), nil)
	go serverSess.Run()
	defer serverSess.Close()

	clientSess := newClientSession(clientConn, p, "", testLimits(), nil)
	clientSess.Run()
	defer clientSess.Close()

	st, err := clientSess.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	payload := make([]byte, 4096)
	for i := range payload {
		payload[i] = byte(i)
	}
	if _, err := st.Write(payload); err != nil {
		t.Fatal(err)
	}
	// Close immediately after Write must still flush the accepted bytes
	// before FIN rather than discarding them.
	if err := st.Close(); err != nil {
		t.Fatal(err)
	}
	select {
	case n := <-received:
		if n != len(payload) {
			t.Fatalf("server received %d bytes, want %d", n, len(payload))
		}
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for flushed data")
	}
}

func TestDisableReuseFlushesLastWriteBeforeClosing(t *testing.T) {
	p := newTestPadding()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	received := make(chan int, 1)
	dialOut := func(context.Context) (net.Conn, error) {
		clientConn, serverConn := net.Pipe()
		server := newServerSession(serverConn, func(st *Stream) {
			go func() {
				defer st.Close()
				data, _ := io.ReadAll(st)
				received <- len(data)
			}()
		}, p, testLimits(), nil)
		go server.Run()
		return clientConn, nil
	}

	client := NewClient(ctx, dialOut, p, "", 30*time.Second, 30*time.Second, 0, true, false, 0, testLimits())
	defer client.Close()

	conn, err := client.CreateStream(ctx)
	if err != nil {
		t.Fatal(err)
	}
	payload := make([]byte, 2048)
	if _, err := conn.Write(payload); err != nil {
		t.Fatal(err)
	}
	if err := conn.Close(); err != nil {
		t.Fatal(err)
	}

	select {
	case n := <-received:
		if n != len(payload) {
			t.Fatalf("received %d bytes, want %d", n, len(payload))
		}
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for disable-reuse flush")
	}
}

func TestLargeWriteIsChunkedAndBackpressured(t *testing.T) {
	p := newTestPadding()
	clientConn, serverConn := net.Pipe()
	limits := testLimits() // 4 KiB per-stream limit, forces many chunks
	serverLimits := testLimits()
	serverLimits.MaxStreamQueueBytes = 2 << 20
	serverLimits.MaxSessionBufferedBytes = 4 << 20
	serverLimits.MaxQueueItems = 1024
	received := make(chan []byte, 1)
	serverSess := newServerSession(serverConn, func(st *Stream) {
		go func() {
			defer st.Close()
			data, _ := io.ReadAll(st)
			received <- data
		}()
	}, p, serverLimits, nil)
	go serverSess.Run()
	defer serverSess.Close()

	clientSess := newClientSession(clientConn, p, "", limits, nil)
	clientSess.Run()
	defer clientSess.Close()

	st, err := clientSess.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	payload := make([]byte, 512*1024)
	for i := range payload {
		payload[i] = byte(i * 31)
	}
	if _, err := st.Write(payload); err != nil {
		t.Fatalf("large write failed: %v", err)
	}
	if err := st.Close(); err != nil {
		t.Fatal(err)
	}
	select {
	case got := <-received:
		if len(got) != len(payload) {
			t.Fatalf("received %d bytes, want %d", len(got), len(payload))
		}
		for i := range payload {
			if got[i] != payload[i] {
				t.Fatalf("payload mismatch at %d", i)
			}
		}
	case <-time.After(10 * time.Second):
		t.Fatal("timed out waiting for large write")
	}
}

func TestDisableReuseRemoteFinPreservesBufferedResponse(t *testing.T) {
	cases := []struct {
		name    string
		payload []byte
	}{
		{name: "with data", payload: []byte("response-data-after-remote-fin")},
		{name: "empty response"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			p := newTestPadding()
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()

			clientConn, serverConn := net.Pipe()
			serverSess := newServerSession(serverConn, func(st *Stream) {
				go func() {
					_ = st.HandshakeSuccess()
					if len(tc.payload) > 0 {
						_, _ = st.Write(tc.payload)
					}
					_ = st.Close()
				}()
			}, p, testLimits(), nil)
			go serverSess.Run()
			defer serverSess.Close()

			client := NewClient(ctx, func(context.Context) (net.Conn, error) {
				return clientConn, nil
			}, p, "", 30*time.Second, 30*time.Second, 0, true, false, 0, testLimits())
			defer client.Close()

			conn, err := client.CreateStream(ctx)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := conn.Write([]byte("request")); err != nil {
				t.Fatal(err)
			}

			client.sessionsLock.Lock()
			var sess *Session
			for _, candidate := range client.sessions {
				sess = candidate
			}
			client.sessionsLock.Unlock()
			if sess == nil {
				t.Fatal("session not found")
			}
			waitFor(t, 2*time.Second, "remote FIN to enter draining", func() bool {
				sess.streamsMu.Lock()
				defer sess.streamsMu.Unlock()
				return len(sess.draining) == 1
			})
			// Leave the response queued so disable-reuse would close the
			// session before the reader consumes it if draining were ignored.
			time.Sleep(100 * time.Millisecond)

			_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
			got, err := io.ReadAll(conn)
			if err != nil {
				t.Fatalf("read response: %v", err)
			}
			if !bytes.Equal(got, tc.payload) {
				t.Fatalf("got %q, want %q", got, tc.payload)
			}
			waitFor(t, 2*time.Second, "disable-reuse session to close after drain", func() bool {
				return sess.IsClosed()
			})
		})
	}
}

func TestOutboundSpaceSignalWaitsForEnqueueLock(t *testing.T) {
	p := newTestPadding()
	sess := newClientSession(newBlockingConn(), p, "", testLimits(), nil)
	defer sess.Close()

	sess.enqueueMu.Lock()
	done := make(chan struct{})
	go func() {
		sess.signalOutboundSpace()
		close(done)
	}()
	select {
	case <-done:
		sess.enqueueMu.Unlock()
		t.Fatal("outbound space signal bypassed the enqueue lock")
	case <-time.After(20 * time.Millisecond):
	}
	sess.enqueueMu.Unlock()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("outbound space signal did not finish after unlocking")
	}
}

func newEchoDialOut(
	t *testing.T,
	p *atomic.Pointer[padding.PaddingFactory],
	limits Limits,
	dials *atomic.Int32,
) (func(context.Context) (net.Conn, error), func()) {
	t.Helper()
	var mu sync.Mutex
	var servers []*Session
	dialOut := func(context.Context) (net.Conn, error) {
		dials.Add(1)
		clientConn, serverConn := net.Pipe()
		server := newServerSession(serverConn, func(st *Stream) {
			go func() {
				defer st.Close()
				_ = st.HandshakeSuccess()
				buf := make([]byte, 1024)
				for {
					n, err := st.Read(buf)
					if n > 0 {
						if _, werr := st.Write(buf[:n]); werr != nil {
							return
						}
					}
					if err != nil {
						return
					}
				}
			}()
		}, p, limits, nil)
		mu.Lock()
		servers = append(servers, server)
		mu.Unlock()
		go server.Run()
		return clientConn, nil
	}
	cleanup := func() {
		mu.Lock()
		for _, server := range servers {
			_ = server.Close()
		}
		mu.Unlock()
	}
	return dialOut, cleanup
}

func openMultiplexEcho(t *testing.T, client *Client, ctx context.Context, payload string) net.Conn {
	t.Helper()
	conn, err := client.CreateStream(ctx)
	if err != nil {
		t.Fatal(err)
	}
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := conn.Write([]byte(payload)); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len(payload))
	if _, err := io.ReadFull(conn, got); err != nil {
		t.Fatalf("read echo: %v", err)
	}
	if string(got) != payload {
		t.Fatalf("echo = %q, want %q", got, payload)
	}
	_ = conn.SetDeadline(time.Time{})
	return conn
}

func TestMultiplexReusesActiveSessionUntilSoftCap(t *testing.T) {
	p := newTestPadding()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	var dials atomic.Int32
	dialOut, closeServers := newEchoDialOut(t, p, testLimits(), &dials)
	defer closeServers()
	client := NewClient(ctx, dialOut, p, "", 30*time.Second, 30*time.Second, 0, false, true, 2, testLimits())
	defer client.Close()

	st1 := openMultiplexEcho(t, client, ctx, "one")
	if got := dials.Load(); got != 1 {
		t.Fatalf("first stream dials = %d, want 1", got)
	}
	st2 := openMultiplexEcho(t, client, ctx, "two")
	if got := dials.Load(); got != 1 {
		t.Fatalf("second stream should reuse active session, dials = %d", got)
	}
	st3 := openMultiplexEcho(t, client, ctx, "three")
	if got := dials.Load(); got != 2 {
		t.Fatalf("third stream should create a session at soft cap, dials = %d", got)
	}

	_ = st1.Close()
	st4 := openMultiplexEcho(t, client, ctx, "four")
	if got := dials.Load(); got != 2 {
		t.Fatalf("stream after freeing a slot should reuse a session, dials = %d", got)
	}
	for _, conn := range []net.Conn{st2, st3, st4} {
		_ = conn.Close()
	}
}

func TestMultiplexDisabledAndDisableReuseUseSeparateSessions(t *testing.T) {
	cases := []struct {
		name         string
		disableReuse bool
		multiplex    bool
	}{
		{name: "multiplex disabled", disableReuse: false, multiplex: false},
		{name: "disable reuse", disableReuse: true, multiplex: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			p := newTestPadding()
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()

			var dials atomic.Int32
			dialOut, closeServers := newEchoDialOut(t, p, testLimits(), &dials)
			defer closeServers()
			client := NewClient(ctx, dialOut, p, "", 30*time.Second, 30*time.Second, 0, tc.disableReuse, tc.multiplex, 16, testLimits())
			defer client.Close()

			st1 := openMultiplexEcho(t, client, ctx, "one")
			st2 := openMultiplexEcho(t, client, ctx, "two")
			if got := dials.Load(); got != 2 {
				t.Fatalf("expected two separate sessions, dials = %d", got)
			}
			_ = st1.Close()
			_ = st2.Close()
		})
	}
}

func TestMultiplexMaxStreamsDefaults(t *testing.T) {
	p := newTestPadding()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	noDial := func(context.Context) (net.Conn, error) {
		t.Fatal("unexpected dial")
		return nil, io.ErrClosedPipe
	}

	client := NewClient(ctx, noDial, p, "", 30*time.Second, 30*time.Second, 0, false, true, 0, testLimits())
	defer client.Close()
	if !client.multiplex || client.multiplexMaxStreams != DefaultMultiplexMaxStreams {
		t.Fatalf("multiplex=%v maxStreams=%d, want true/%d", client.multiplex, client.multiplexMaxStreams, DefaultMultiplexMaxStreams)
	}

	limits := testLimits()
	limits.MaxStreamsPerSession = 8
	clamped := NewClient(ctx, noDial, p, "", 30*time.Second, 30*time.Second, 0, false, true, 64, limits)
	defer clamped.Close()
	if clamped.multiplexMaxStreams != 8 {
		t.Fatalf("clamped max streams = %d, want 8", clamped.multiplexMaxStreams)
	}

	disabled := NewClient(ctx, noDial, p, "", 30*time.Second, 30*time.Second, 0, true, true, 16, testLimits())
	defer disabled.Close()
	if disabled.multiplex {
		t.Fatal("disable-reuse should disable multiplexing")
	}
}
