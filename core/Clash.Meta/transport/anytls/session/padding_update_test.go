package session

import (
	"net"
	"testing"
	"time"

	"github.com/metacubex/mihomo/transport/anytls/padding"
)

func TestClientPaddingUpdateHook(t *testing.T) {
	clientPadding := newTestPadding()
	serverPadding := newTestPadding()
	custom := []byte("stop=4\n0=31-31\n1=120-200")
	if !padding.UpdatePaddingScheme(custom, serverPadding) {
		t.Fatal("failed to set server padding scheme")
	}

	clientConn, serverConn := net.Pipe()
	serverSess := newServerSession(serverConn, func(*Stream) {}, serverPadding, testLimits(), nil)
	clientSess := newClientSession(clientConn, clientPadding, "", testLimits(), nil)
	updates := make(chan []byte, 1)
	clientSess.onPaddingUpdate = func(raw []byte) {
		updates <- raw
	}

	go serverSess.Run()
	clientSess.Run()
	defer clientSess.Close()
	defer serverSess.Close()

	// Opening a stream flushes the buffered settings frame to the server.
	st, err := clientSess.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	if _, err := st.Write([]byte{1}); err != nil {
		t.Fatal(err)
	}

	select {
	case got := <-updates:
		if string(got) != string(custom) {
			t.Fatalf("update hook scheme = %q, want %q", got, custom)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for padding update hook")
	}

	want := padding.NewPaddingFactory(custom)
	if got := clientPadding.Load(); got == nil || got.Md5 != want.Md5 {
		t.Fatalf("client padding was not updated to %s", want.Md5)
	}
}
