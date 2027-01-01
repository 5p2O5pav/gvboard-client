package anytls

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"os"
	"sync"
	"time"

	"github.com/metacubex/mihomo/transport/anytls/pipe"

	M "github.com/metacubex/sing/common/metadata"
	"github.com/metacubex/sing/common/uot"
)

const (
	uotMaxQueuedBytes = 128 << 10
	uotMaxQueuedItems = 256
)

type uotPacket struct {
	data []byte
	addr net.Addr
	cost int64
}

type extraBufferAccount interface {
	ReserveBuffer(int64) bool
	ReleaseBuffer(int64)
}

// UOTPacketConn implements net.PacketConn over one AnyTLS stream. It keeps a
// bounded queue of complete datagrams; queue pressure drops only the incoming
// datagram instead of tearing down the UDP-over-TCP stream.
type UOTPacketConn struct {
	conn        net.Conn
	destination M.Socksaddr
	isConnect   bool

	q *packetQueue

	writeMu        sync.Mutex
	requestWritten bool

	readDeadline  pipe.PipeDeadline
	writeDeadline pipe.PipeDeadline

	closeOnce sync.Once
	die       chan struct{}
}

func newUOTPacketConn(conn net.Conn, destination M.Socksaddr) *UOTPacketConn {
	var account extraBufferAccount
	if a, ok := conn.(extraBufferAccount); ok {
		account = a
	}
	u := &UOTPacketConn{
		conn:          conn,
		destination:   destination,
		q:             newPacketQueue(uotMaxQueuedBytes, uotMaxQueuedItems, account),
		readDeadline:  pipe.MakePipeDeadline(),
		writeDeadline: pipe.MakePipeDeadline(),
		die:           make(chan struct{}),
	}
	go u.readLoop()
	return u
}

func (u *UOTPacketConn) readLoop() {
	for {
		var destination M.Socksaddr
		var err error
		if u.isConnect {
			destination = u.destination
		} else {
			destination, err = uot.AddrParser.ReadAddrPort(u.conn)
			if err != nil {
				u.q.finish(err)
				return
			}
		}
		var lengthBuf [2]byte
		if _, err = io.ReadFull(u.conn, lengthBuf[:]); err != nil {
			u.q.finish(err)
			return
		}
		length := int(binary.BigEndian.Uint16(lengthBuf[:]))
		payload := make([]byte, length)
		if _, err = io.ReadFull(u.conn, payload); err != nil {
			u.q.finish(err)
			return
		}
		if !u.q.push(uotPacket{data: payload, addr: destination.UDPAddr()}) {
			// Datagram queue is full: drop this whole datagram.
			continue
		}
	}
}

func (u *UOTPacketConn) ReadFrom(p []byte) (int, net.Addr, error) {
	if len(p) == 0 {
		return 0, nil, nil
	}
	packet, ok, err := u.q.pop(u.readDeadline.Wait())
	if !ok {
		return 0, nil, err
	}
	if len(p) < len(packet.data) {
		return 0, nil, io.ErrShortBuffer
	}
	n := copy(p, packet.data)
	return n, packet.addr, nil
}

func (u *UOTPacketConn) WriteTo(p []byte, addr net.Addr) (int, error) {
	if len(p) > 0xFFFF {
		return 0, errors.New("anytls: UDP datagram too large")
	}
	select {
	case <-u.writeDeadline.Wait():
		return 0, os.ErrDeadlineExceeded
	default:
	}
	select {
	case <-u.die:
		return 0, net.ErrClosed
	default:
	}

	u.writeMu.Lock()
	defer u.writeMu.Unlock()

	var buf bytes.Buffer
	if !u.requestWritten {
		// The request header is only considered written when the first packet
		// is actually accepted by the session queue.
		if err := uot.WriteRequest(&buf, uot.Request{Destination: u.destination, IsConnect: u.isConnect}); err != nil {
			return 0, err
		}
	}
	if !u.isConnect {
		destination := M.SocksaddrFromNet(addr)
		if err := uot.AddrParser.WriteAddrPort(&buf, destination); err != nil {
			return 0, err
		}
	}
	var lengthBuf [2]byte
	binary.BigEndian.PutUint16(lengthBuf[:], uint16(len(p)))
	buf.Write(lengthBuf[:])
	buf.Write(p)

	data := buf.Bytes()
	accepted := false
	var err error
	if writer, ok := u.conn.(interface {
		TryWriteDatagram([]byte) (bool, error)
	}); ok {
		accepted, err = writer.TryWriteDatagram(data)
	} else {
		_, err = u.conn.Write(data)
		accepted = err == nil
	}
	if err != nil {
		return 0, err
	}
	if accepted {
		u.requestWritten = true
	}
	// A dropped datagram is reported as sent, matching UDP best-effort
	// semantics while keeping the stream alive.
	return len(p), nil
}

func (u *UOTPacketConn) Close() error {
	var err error
	u.closeOnce.Do(func() {
		close(u.die)
		err = u.conn.Close()
		u.q.abort(net.ErrClosed)
	})
	return err
}

func (u *UOTPacketConn) LocalAddr() net.Addr {
	return u.conn.LocalAddr()
}

func (u *UOTPacketConn) RemoteAddr() net.Addr {
	return u.conn.RemoteAddr()
}

func (u *UOTPacketConn) SetDeadline(t time.Time) error {
	u.SetWriteDeadline(t)
	return u.SetReadDeadline(t)
}

func (u *UOTPacketConn) SetReadDeadline(t time.Time) error {
	u.readDeadline.Set(t)
	return nil
}

func (u *UOTPacketConn) SetWriteDeadline(t time.Time) error {
	u.writeDeadline.Set(t)
	return nil
}

type packetQueue struct {
	mu       sync.Mutex
	items    []uotPacket
	bytes    int64
	notify   chan struct{}
	closed   bool
	err      error
	maxBytes int64
	maxItems int
	account  extraBufferAccount
}

func newPacketQueue(maxBytes int64, maxItems int, account extraBufferAccount) *packetQueue {
	return &packetQueue{
		notify:   make(chan struct{}),
		maxBytes: maxBytes,
		maxItems: maxItems,
		account:  account,
	}
}

func (q *packetQueue) signalLocked() {
	close(q.notify)
	q.notify = make(chan struct{})
}

func (q *packetQueue) push(item uotPacket) bool {
	size := int64(len(item.data))
	q.mu.Lock()
	if q.closed || len(q.items) >= q.maxItems || q.bytes+size > q.maxBytes {
		q.mu.Unlock()
		return false
	}
	q.mu.Unlock()

	if q.account != nil && !q.account.ReserveBuffer(size) {
		return false
	}

	q.mu.Lock()
	if q.closed || len(q.items) >= q.maxItems || q.bytes+size > q.maxBytes {
		q.mu.Unlock()
		if q.account != nil {
			q.account.ReleaseBuffer(size)
		}
		return false
	}
	item.cost = size
	q.items = append(q.items, item)
	q.bytes += size
	q.signalLocked()
	q.mu.Unlock()
	return true
}

func (q *packetQueue) pop(deadline <-chan struct{}) (uotPacket, bool, error) {
	for {
		q.mu.Lock()
		if len(q.items) > 0 {
			item := q.items[0]
			copy(q.items, q.items[1:])
			q.items[len(q.items)-1] = uotPacket{}
			q.items = q.items[:len(q.items)-1]
			q.bytes -= int64(len(item.data))
			q.mu.Unlock()
			if q.account != nil && item.cost > 0 {
				q.account.ReleaseBuffer(item.cost)
			}
			return item, true, nil
		}
		if q.closed {
			err := q.err
			q.mu.Unlock()
			if err == nil {
				err = net.ErrClosed
			}
			return uotPacket{}, false, err
		}
		wait := q.notify
		q.mu.Unlock()
		select {
		case <-wait:
		case <-deadline:
			return uotPacket{}, false, os.ErrDeadlineExceeded
		}
	}
}

func (q *packetQueue) finish(err error) {
	q.mu.Lock()
	if q.closed {
		q.mu.Unlock()
		return
	}
	q.closed = true
	q.err = err
	q.signalLocked()
	var release int64
	for i := range q.items {
		release += q.items[i].cost
		q.items[i].cost = 0
	}
	q.mu.Unlock()
	if q.account != nil && release > 0 {
		q.account.ReleaseBuffer(release)
	}
}

func (q *packetQueue) abort(err error) {
	q.mu.Lock()
	q.closed = true
	q.err = err
	var release int64
	for i := range q.items {
		release += q.items[i].cost
	}
	q.items = nil
	q.bytes = 0
	q.signalLocked()
	q.mu.Unlock()
	if q.account != nil && release > 0 {
		q.account.ReleaseBuffer(release)
	}
}
