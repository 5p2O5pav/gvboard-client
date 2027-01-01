package session

import (
	"bytes"
	"encoding/binary"
	"io"
	"net"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/transport/anytls/padding"
)

type recordingConn struct {
	net.Conn
	mu     sync.Mutex
	writes [][]byte
}

func (c *recordingConn) Write(p []byte) (int, error) {
	n, err := len(p), error(nil)
	if c.Conn != nil {
		n, err = c.Conn.Write(p)
	}
	if n > 0 {
		c.mu.Lock()
		c.writes = append(c.writes, append([]byte(nil), p[:n]...))
		c.mu.Unlock()
	}
	return n, err
}

func (c *recordingConn) snapshot() []byte {
	c.mu.Lock()
	defer c.mu.Unlock()
	var out []byte
	for _, w := range c.writes {
		out = append(out, w...)
	}
	return out
}

type frameCounts struct {
	pshData map[uint32][]byte
	waste   int
}

func parseCapturedFrames(t *testing.T, raw []byte) frameCounts {
	t.Helper()
	out := frameCounts{pshData: make(map[uint32][]byte)}
	for len(raw) > 0 {
		if len(raw) < headerOverHeadSize {
			t.Fatalf("truncated frame header: %d bytes left", len(raw))
		}
		cmd := raw[0]
		sid := binary.BigEndian.Uint32(raw[1:5])
		length := int(binary.BigEndian.Uint16(raw[5:7]))
		raw = raw[headerOverHeadSize:]
		if len(raw) < length {
			t.Fatalf("truncated frame body: need %d, have %d", length, len(raw))
		}
		body := raw[:length]
		raw = raw[length:]
		switch cmd {
		case cmdWaste:
			out.waste++
		case cmdPSH:
			out.pshData[sid] = append(out.pshData[sid], body...)
		}
	}
	return out
}

func TestWriteStreamPaddingTriggerAndBudget(t *testing.T) {
	payload := appendFrameBytes(nil, cmdPSH, 1, bytes.Repeat([]byte("x"), 100))

	p := newTestPadding()
	conn := &recordingConn{}
	s := &Session{
		conn:                conn,
		isClient:            true,
		padding:             p,
		sendPadding:         false,
		streamPaddingBudget: streamPaddingBudgetBytes,
	}
	before := s.streamPaddingBudget
	if err := s.writeStreamPadding(payload); err != nil {
		t.Fatal(err)
	}
	if s.streamPaddingBudget >= before {
		t.Fatal("trigger padding did not consume the session budget")
	}
	if s.pktCounter != 0 || s.sendPadding {
		t.Fatalf("trigger padding changed session-global state: pkt=%d sendPadding=%v", s.pktCounter, s.sendPadding)
	}
	frames := parseCapturedFrames(t, conn.snapshot())
	if frames.waste == 0 {
		t.Fatal("expected cmdWaste frames from trigger padding")
	}
	if got := frames.pshData[1]; !bytes.Equal(got, bytes.Repeat([]byte("x"), 100)) {
		t.Fatalf("payload changed by trigger padding: %d bytes", len(got))
	}

	// Exhausted budget must fall back to an unpadded raw write.
	conn2 := &recordingConn{}
	s2 := &Session{conn: conn2, isClient: true, padding: p, streamPaddingBudget: 0}
	if err := s2.writeStreamPadding(payload); err != nil {
		t.Fatal(err)
	}
	if got := conn2.snapshot(); !bytes.Equal(got, payload) {
		t.Fatalf("zero-budget trigger padding changed payload: got %d bytes, want %d", len(got), len(payload))
	}
}

func TestWriteStreamPaddingFallsBackToDefaultEntry(t *testing.T) {
	var p atomic.Pointer[padding.PaddingFactory]
	custom := []byte("stop=1\n0=30-30\n1=100-400")
	if !padding.UpdatePaddingScheme(custom, &p) {
		t.Fatal("failed to set custom scheme")
	}
	conn := &recordingConn{}
	s := &Session{
		conn:                conn,
		isClient:            true,
		padding:             &p,
		streamPaddingBudget: streamPaddingBudgetBytes,
	}
	payload := appendFrameBytes(nil, cmdPSH, 3, []byte("clienthello"))
	if err := s.writeStreamPadding(payload); err != nil {
		t.Fatal(err)
	}
	frames := parseCapturedFrames(t, conn.snapshot())
	if frames.waste == 0 {
		t.Fatal("expected fallback to default scheme entry 2 padding")
	}
	if got := frames.pshData[3]; string(got) != "clienthello" {
		t.Fatalf("fallback padding changed payload: %q", got)
	}
}

func TestNewStreamFirstApplicationWriteTriggersPadding(t *testing.T) {
	custom := []byte("stop=1\n0=30-30\n1=100-400\n2=400-500,c,500-1000")
	var p atomic.Pointer[padding.PaddingFactory]
	if !padding.UpdatePaddingScheme(custom, &p) {
		t.Fatal("failed to set custom scheme")
	}

	clientConn, serverConn := net.Pipe()
	recorder := &recordingConn{Conn: clientConn}
	received := make(chan string, 1)
	server := newServerSession(serverConn, func(st *Stream) {
		go func() {
			_ = st.HandshakeSuccess()
			data, _ := io.ReadAll(st)
			received <- string(data)
		}()
	}, &p, testLimits(), nil)
	go server.Run()
	defer server.Close()

	client := newClientSession(recorder, &p, "", testLimits(), nil)
	client.Run()
	defer client.Close()

	st, err := client.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := st.Write([]byte("target-address")); err != nil {
		t.Fatal(err)
	}
	st.EnableFirstWritePadding()
	if _, err := st.Write([]byte("inner-clienthello")); err != nil {
		t.Fatal(err)
	}
	if err := st.Close(); err != nil {
		t.Fatal(err)
	}

	select {
	case got := <-received:
		if got != "target-addressinner-clienthello" {
			// The session test server does not strip the destination prefix;
			// just ensure both writes arrived intact.
			if !bytes.Contains([]byte(got), []byte("target-address")) || !bytes.Contains([]byte(got), []byte("inner-clienthello")) {
				t.Fatalf("unexpected stream data: %q", got)
			}
		}
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for stream data")
	}

	raw := recorder.snapshot()
	if !bytes.Contains(raw, []byte("server-padding=1")) {
		t.Fatal("client settings did not advertise server-padding capability")
	}
	frames := parseCapturedFrames(t, raw)
	if frames.waste == 0 {
		t.Fatal("first application write did not trigger per-stream padding")
	}
}
