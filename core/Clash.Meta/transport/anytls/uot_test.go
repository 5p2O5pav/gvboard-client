package anytls

import (
	"bytes"
	"encoding/binary"
	"io"
	"net"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/transport/anytls/padding"
	"github.com/metacubex/mihomo/transport/anytls/session"

	M "github.com/metacubex/sing/common/metadata"
	"github.com/metacubex/sing/common/uot"
)

func TestUOTPacketConnRoundTrip(t *testing.T) {
	var p atomic.Pointer[padding.PaddingFactory]
	padding.UpdatePaddingScheme(padding.DefaultPaddingScheme, &p)

	clientConn, serverConn := net.Pipe()
	serverSess := session.NewServerSession(serverConn, func(st *session.Stream) {
		go func() {
			defer st.Close()
			if _, err := M.SocksaddrSerializer.ReadAddrPort(st); err != nil {
				return
			}
			if err := st.HandshakeSuccess(); err != nil {
				return
			}
			if _, err := uot.ReadRequest(st); err != nil {
				return
			}
			for {
				destination, err := uot.AddrParser.ReadAddrPort(st)
				if err != nil {
					return
				}
				var lengthBuf [2]byte
				if _, err := io.ReadFull(st, lengthBuf[:]); err != nil {
					return
				}
				length := int(binary.BigEndian.Uint16(lengthBuf[:]))
				payload := make([]byte, length)
				if _, err := io.ReadFull(st, payload); err != nil {
					return
				}
				var out bytes.Buffer
				if err := uot.AddrParser.WriteAddrPort(&out, destination); err != nil {
					return
				}
				binary.BigEndian.PutUint16(lengthBuf[:], uint16(length))
				out.Write(lengthBuf[:])
				out.Write(payload)
				if _, err := st.Write(out.Bytes()); err != nil {
					return
				}
			}
		}()
	}, &p)
	go serverSess.Run()
	defer serverSess.Close()

	clientSess := session.NewClientSession(clientConn, &p, "")
	clientSess.Run()
	defer clientSess.Close()

	stream, err := clientSess.OpenStream()
	if err != nil {
		t.Fatal(err)
	}
	if err := M.SocksaddrSerializer.WriteAddrPort(stream, uot.RequestDestination(2)); err != nil {
		t.Fatal(err)
	}
	pc := newUOTPacketConn(stream, M.ParseSocksaddrHostPort("example.com", 53))
	defer pc.Close()

	addr := &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 5353}
	for _, payload := range [][]byte{[]byte("ping"), bytes.Repeat([]byte{'x'}, 2048)} {
		if _, err := pc.WriteTo(payload, addr); err != nil {
			t.Fatal(err)
		}
		_ = pc.SetReadDeadline(time.Now().Add(3 * time.Second))
		buf := make([]byte, 4096)
		n, from, err := pc.ReadFrom(buf)
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(buf[:n], payload) {
			t.Fatalf("payload mismatch: got %d bytes", n)
		}
		udpFrom, ok := from.(*net.UDPAddr)
		if !ok || !udpFrom.IP.Equal(addr.IP) || udpFrom.Port != addr.Port {
			t.Fatalf("unexpected source address: %v", from)
		}
	}
}
