package session

import (
	"errors"
	"io"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/transport/anytls/pipe"
)

// Stream implements net.Conn. Data received from the shared session read loop
// is placed in a bounded per-stream queue and consumed by Read, so a slow local
// consumer never blocks other streams.
type Stream struct {
	id   uint32
	sess *Session

	synState   atomic.Int32
	synTimer   *time.Timer
	synTimerMu sync.Mutex
	die        chan struct{}
	inQ        *queue[inboundChunk]

	readDeadline  pipe.PipeDeadline
	writeDeadline pipe.PipeDeadline

	firstWritePadding atomic.Bool

	stateMu         sync.Mutex
	closed          bool
	aborted         bool
	remoteClosed    bool
	discardOutbound bool
	readErr         error
	writeErr        error
	current         *inboundChunk

	// Guarded by sess.account.mu.
	queuedBytes int64
	queuedItems int

	reportOnce sync.Once
}

func newStream(id uint32, sess *Session) *Stream {
	return &Stream{
		id:            id,
		sess:          sess,
		die:           make(chan struct{}),
		inQ:           newQueue[inboundChunk](),
		readDeadline:  pipe.MakePipeDeadline(),
		writeDeadline: pipe.MakePipeDeadline(),
	}
}

// EnableFirstWritePadding marks the next application Write call for trigger
// padding. The destination address written by Client.CreateProxy is not part
// of that application write.
func (s *Stream) EnableFirstWritePadding() {
	s.firstWritePadding.Store(true)
}

func (s *Stream) startSynAckTimer(timeout time.Duration) {
	timer := time.AfterFunc(timeout, func() {
		if s.synState.CompareAndSwap(0, 2) {
			s.sess.onSynAckTimeout(s)
		}
	})
	s.synTimerMu.Lock()
	s.synTimer = timer
	done := s.synState.Load() != 0
	s.synTimerMu.Unlock()
	if done {
		timer.Stop()
	}
}

func (s *Stream) synAckSuccess() {
	if !s.synState.CompareAndSwap(0, 1) {
		return
	}
	s.synTimerMu.Lock()
	if s.synTimer != nil {
		s.synTimer.Stop()
	}
	s.synTimerMu.Unlock()
}

func (s *Stream) stopSynAckTimer() {
	s.synTimerMu.Lock()
	if s.synTimer != nil {
		s.synTimer.Stop()
		s.synTimer = nil
	}
	s.synTimerMu.Unlock()
}

func (s *Stream) isClosed() bool {
	s.stateMu.Lock()
	closed := s.closed
	s.stateMu.Unlock()
	return closed
}

func (s *Stream) shouldDiscardOutbound() bool {
	s.stateMu.Lock()
	discard := s.discardOutbound
	s.stateMu.Unlock()
	return discard
}

func (s *Stream) closeError() error {
	s.stateMu.Lock()
	err := s.writeErr
	if err == nil {
		err = s.readErr
	}
	s.stateMu.Unlock()
	if err == nil {
		return net.ErrClosed
	}
	return err
}

func (s *Stream) reserveInbound(size int64) (*inboundReservation, error) {
	s.stateMu.Lock()
	defer s.stateMu.Unlock()
	if s.closed {
		return nil, errStreamClosed
	}
	if err := s.sess.account.reserve(s, size, false); err != nil {
		return nil, err
	}
	return &inboundReservation{st: s, cost: size, active: true}, nil
}

type inboundReservation struct {
	st     *Stream
	cost   int64
	active bool
}

func (r *inboundReservation) cancel() {
	if !r.active {
		return
	}
	r.active = false
	r.st.sess.account.release(r.st, r.cost, false)
}

func (r *inboundReservation) push(data []byte) {
	if !r.active {
		return
	}
	r.active = false
	st := r.st
	st.stateMu.Lock()
	if st.closed {
		st.stateMu.Unlock()
		st.sess.account.release(st, r.cost, false)
		return
	}
	if !st.inQ.push(inboundChunk{data: data, cost: r.cost}) {
		st.stateMu.Unlock()
		st.sess.account.release(st, r.cost, false)
		return
	}
	st.stateMu.Unlock()
}

// ReserveBuffer charges additional stream-owned memory (for example the UoT
// datagram queue) against the stream, session and global budgets.
func (s *Stream) ReserveBuffer(size int64) bool {
	s.stateMu.Lock()
	defer s.stateMu.Unlock()
	if s.aborted {
		return false
	}
	return s.sess.account.reserve(s, size, false) == nil
}

// ReleaseBuffer releases memory previously reserved with ReserveBuffer.
func (s *Stream) ReleaseBuffer(size int64) {
	if size <= 0 {
		return
	}
	s.sess.account.release(s, size, false)
}

// Read implements net.Conn.
func (s *Stream) Read(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	for {
		s.stateMu.Lock()
		if s.current != nil {
			n := copy(p, s.current.data)
			s.current.data = s.current.data[n:]
			var done *inboundChunk
			if len(s.current.data) == 0 {
				done = s.current
				s.current = nil
			}
			s.stateMu.Unlock()
			if done != nil {
				s.sess.account.release(s, done.cost, false)
			}
			return n, nil
		}
		if s.aborted {
			err := s.readErr
			s.stateMu.Unlock()
			if err == nil {
				err = io.ErrClosedPipe
			}
			return 0, err
		}
		dl := s.readDeadline.Wait()
		s.stateMu.Unlock()

		item, ok, err := s.inQ.pop(dl)
		if !ok {
			if errors.Is(err, os.ErrDeadlineExceeded) {
				return 0, err
			}
			s.stateMu.Lock()
			if s.aborted && s.readErr != nil {
				err = s.readErr
			} else if err == nil || errors.Is(err, errStreamClosed) {
				if s.readErr != nil {
					err = s.readErr
				} else {
					err = io.EOF
				}
			}
			s.stateMu.Unlock()
			s.sess.streamReadDrained(s)
			return 0, err
		}

		s.stateMu.Lock()
		if s.aborted {
			err := s.readErr
			s.stateMu.Unlock()
			s.sess.account.release(s, item.cost, false)
			if err == nil {
				err = io.ErrClosedPipe
			}
			return 0, err
		}
		n := copy(p, item.data)
		if n < len(item.data) {
			item.data = item.data[n:]
			s.current = &item
			s.stateMu.Unlock()
			return n, nil
		}
		s.stateMu.Unlock()
		s.sess.account.release(s, item.cost, false)
		return n, nil
	}
}

// Write implements net.Conn. Data is split into bounded chunks and copied into
// the shared outbound queue. When the queue or this stream's share is full,
// Write waits for space (or a deadline/close) instead of discarding accepted
// TCP data.
func (s *Stream) Write(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	chunkSize := s.sess.maxWriteChunk()
	written := 0
	evicted := false
	paddingLeft := 0
	if s.firstWritePadding.CompareAndSwap(true, false) {
		paddingLeft = 2
	}
	for written < len(p) {
		select {
		case <-s.writeDeadline.Wait():
			return written, os.ErrDeadlineExceeded
		default:
		}

		chunk := p[written:]
		if len(chunk) > chunkSize {
			chunk = chunk[:chunkSize]
		}
		streamPadding := paddingLeft > 0

		s.stateMu.Lock()
		if s.closed {
			err := s.writeErr
			s.stateMu.Unlock()
			if err == nil {
				err = net.ErrClosed
			}
			return written, err
		}
		wait, err := s.sess.enqueueStreamDataWait(s, chunk, streamPadding)
		s.stateMu.Unlock()
		if err == nil {
			if streamPadding {
				paddingLeft--
			}
			written += len(chunk)
			continue
		}
		if err == errOutboundQueueFull || err == errStreamQueueLimit {
			deadline := s.writeDeadline.Wait()
			if werr := s.sess.waitOutboundSpace(wait, s, deadline); werr != nil {
				return written, werr
			}
			continue
		}
		if errors.Is(err, errGlobalBudget) && !evicted && s.sess.evictGlobalBudget(s) {
			evicted = true
			continue
		}
		if errors.Is(err, errOutboundQueueFull) || errors.Is(err, errSessionClosed) {
			s.sess.closeWithError(err)
		} else {
			s.sess.abortStream(s, err, true, true)
		}
		return written, err
	}
	return written, nil
}

// TryWriteDatagram enqueues one complete UDP-over-TCP datagram without
// waiting. Buffer pressure drops only this datagram and leaves the stream
// open because UDP is lossy.
func (s *Stream) TryWriteDatagram(p []byte) (bool, error) {
	if len(p) == 0 {
		return true, nil
	}
	select {
	case <-s.writeDeadline.Wait():
		return false, os.ErrDeadlineExceeded
	default:
	}

	s.stateMu.Lock()
	if s.closed {
		err := s.writeErr
		s.stateMu.Unlock()
		if err == nil {
			err = net.ErrClosed
		}
		return false, err
	}
	err := s.sess.enqueueStreamData(s, p)
	s.stateMu.Unlock()
	if err == nil {
		return true, nil
	}
	if s.sess.IsClosed() {
		return false, s.sess.sessionErr()
	}
	return false, nil
}

func (s *Session) enqueueStreamData(st *Stream, data []byte) error {
	s.enqueueMu.Lock()
	defer s.enqueueMu.Unlock()
	if s.IsClosed() {
		return s.sessionErr()
	}
	return s.enqueueLocked(outboundItem{
		cmd:      cmdPSH,
		sid:      st.id,
		data:     data,
		buffered: false,
	}, st, false)
}

// Close implements net.Conn.
func (s *Stream) Close() error {
	s.sess.abortStream(s, io.ErrClosedPipe, true, false)
	return nil
}

// abort terminates the stream locally or due to a stream-scoped error.
// It returns whether the stream was still active and whether it was in the
// graceful remote-FIN draining state.
func (s *Stream) abort(err error, discardOutbound bool) (wasActive, wasRemote bool) {
	if err == nil {
		err = io.ErrClosedPipe
	}
	s.stateMu.Lock()
	if s.aborted {
		s.stateMu.Unlock()
		return false, false
	}
	wasRemote = s.remoteClosed
	wasActive = !s.closed
	s.stopSynAckTimer()
	s.aborted = true
	if discardOutbound {
		s.discardOutbound = true
	}
	s.closed = true
	s.readErr = err
	s.writeErr = err
	if wasActive {
		close(s.die)
	}
	items := s.inQ.abort(err)
	current := s.current
	s.current = nil
	s.stateMu.Unlock()

	if current != nil {
		s.sess.account.release(s, current.cost, false)
	}
	s.sess.releaseInbound(s, items)
	return wasActive, wasRemote
}

// beginRemoteFinish marks the stream closed by a remote FIN. The receive
// queue is finished separately after the stream has been registered as
// draining, so a concurrent reader cannot miss that registration.
func (s *Stream) beginRemoteFinish() bool {
	s.stateMu.Lock()
	if s.closed {
		s.stateMu.Unlock()
		return false
	}
	s.stopSynAckTimer()
	s.closed = true
	s.remoteClosed = true
	s.discardOutbound = true
	s.readErr = io.EOF
	s.writeErr = net.ErrClosed
	s.stateMu.Unlock()
	close(s.die)
	return true
}

func (s *Stream) finishRemoteQueue() {
	s.stateMu.Lock()
	if !s.aborted {
		s.inQ.finish(io.EOF)
	}
	s.stateMu.Unlock()
}

func (s *Stream) abortFromSession(err error) {
	if err == nil {
		err = io.ErrClosedPipe
	}
	s.stateMu.Lock()
	if s.aborted {
		s.stateMu.Unlock()
		return
	}
	wasActive := !s.closed
	s.stopSynAckTimer()
	s.aborted = true
	s.discardOutbound = true
	s.closed = true
	s.readErr = err
	s.writeErr = err
	items := s.inQ.abort(err)
	current := s.current
	s.current = nil
	s.stateMu.Unlock()

	if wasActive {
		close(s.die)
	}
	if current != nil {
		s.sess.account.release(s, current.cost, false)
	}
	s.sess.releaseInbound(s, items)
}

func (s *Stream) SetReadDeadline(t time.Time) error {
	if s.isClosed() {
		return net.ErrClosed
	}
	s.readDeadline.Set(t)
	return nil
}

func (s *Stream) SetWriteDeadline(t time.Time) error {
	if s.isClosed() {
		return net.ErrClosed
	}
	s.writeDeadline.Set(t)
	return nil
}

func (s *Stream) SetDeadline(t time.Time) error {
	s.SetWriteDeadline(t)
	return s.SetReadDeadline(t)
}

// LocalAddr satisfies net.Conn interface
func (s *Stream) LocalAddr() net.Addr {
	if ts, ok := s.sess.conn.(interface {
		LocalAddr() net.Addr
	}); ok {
		return ts.LocalAddr()
	}
	return nil
}

// RemoteAddr satisfies net.Conn interface
func (s *Stream) RemoteAddr() net.Addr {
	if ts, ok := s.sess.conn.(interface {
		RemoteAddr() net.Addr
	}); ok {
		return ts.RemoteAddr()
	}
	return nil
}

// HandshakeFailure should be called when Server fail to create outbound proxy
func (s *Stream) HandshakeFailure(err error) error {
	var once bool
	s.reportOnce.Do(func() {
		once = true
	})
	if once && err != nil && byte(s.sess.peerVersion.Load()) >= 2 {
		if qerr := s.sess.enqueueControl(cmdSYNACK, s.id, []byte(err.Error())); qerr != nil {
			return qerr
		}
	}
	return nil
}

// HandshakeSuccess should be called when Server success to create outbound proxy
func (s *Stream) HandshakeSuccess() error {
	var once bool
	s.reportOnce.Do(func() {
		once = true
	})
	if once && byte(s.sess.peerVersion.Load()) >= 2 {
		if err := s.sess.enqueueControl(cmdSYNACK, s.id, nil); err != nil {
			return err
		}
	}
	return nil
}
