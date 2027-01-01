package session

import (
	"crypto/md5"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"runtime/debug"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/transport/anytls/padding"
	"github.com/metacubex/mihomo/transport/anytls/util"
)

const (
	maxFrameDataLen          = 0xFFFF
	streamPaddingBudgetBytes = 64 << 10
)

var (
	errTooManyStreams = errors.New("anytls: too many streams")
	errSynAckTimeout  = errors.New("anytls: waiting for SYNACK timed out")
)

type outboundItem struct {
	cmd           byte
	sid           uint32
	data          []byte
	stream        *Stream
	cost          int64
	buffered      bool
	control       bool
	closeAfter    bool
	streamPadding bool
}

type inboundChunk struct {
	data []byte
	cost int64
}

type Session struct {
	conn     net.Conn
	isClient bool

	limits  Limits
	account *bufferAccount

	outQ              *queue[outboundItem]
	enqueueMu         sync.Mutex
	outSpace          chan struct{}
	outWaiters        atomic.Int32
	buffering         bool
	closingAfterFlush bool

	// The following fields are owned by the single writer goroutine.
	sendPadding         bool
	pktCounter          uint32
	streamPaddingBudget int64

	streamId atomic.Uint32

	streamsMu  sync.Mutex
	streams    map[uint32]*Stream
	draining   map[*Stream]struct{}
	everOpened bool
	onIdle     func()

	peerVersion atomic.Uint32

	dieOnce sync.Once
	die     chan struct{}
	errMu   sync.RWMutex
	err     error

	dieHook func()

	// pool metadata, protected by the owning client
	seq       uint64
	idleSince time.Time
	pooled    bool

	padding         *atomic.Pointer[padding.PaddingFactory]
	onPaddingUpdate func([]byte)

	// client
	clientMetadata string

	// server
	onNewStream func(stream *Stream)

	synAckTimeout time.Duration
}

func NewClientSession(conn net.Conn, _padding *atomic.Pointer[padding.PaddingFactory], clientMetadata string) *Session {
	limits := Limits{}.normalized()
	return newClientSession(conn, _padding, clientMetadata, limits, newGlobalBudget(limits.GlobalBufferBytes))
}

func newClientSession(conn net.Conn, _padding *atomic.Pointer[padding.PaddingFactory], clientMetadata string, limits Limits, global *globalBudget) *Session {
	limits = limits.normalized()
	if global == nil {
		global = newGlobalBudget(limits.GlobalBufferBytes)
	}
	s := &Session{
		conn:                conn,
		isClient:            true,
		sendPadding:         true,
		buffering:           true,
		streamPaddingBudget: streamPaddingBudgetBytes,
		padding:             _padding,
		clientMetadata:      clientMetadata,
		limits:              limits,
		account:             newBufferAccount(limits, global),
		outQ:                newQueue[outboundItem](),
		outSpace:            make(chan struct{}),
		streams:             make(map[uint32]*Stream),
		draining:            make(map[*Stream]struct{}),
		die:                 make(chan struct{}),
		synAckTimeout:       3 * time.Second,
	}
	return s
}

func NewServerSession(conn net.Conn, onNewStream func(stream *Stream), _padding *atomic.Pointer[padding.PaddingFactory]) *Session {
	limits := Limits{}.normalized()
	return newServerSession(conn, onNewStream, _padding, limits, newGlobalBudget(limits.GlobalBufferBytes))
}

func newServerSession(conn net.Conn, onNewStream func(stream *Stream), _padding *atomic.Pointer[padding.PaddingFactory], limits Limits, global *globalBudget) *Session {
	limits = limits.normalized()
	if global == nil {
		global = newGlobalBudget(limits.GlobalBufferBytes)
	}
	s := &Session{
		conn:          conn,
		onNewStream:   onNewStream,
		padding:       _padding,
		limits:        limits,
		account:       newBufferAccount(limits, global),
		outQ:          newQueue[outboundItem](),
		outSpace:      make(chan struct{}),
		streams:       make(map[uint32]*Stream),
		draining:      make(map[*Stream]struct{}),
		die:           make(chan struct{}),
		synAckTimeout: 3 * time.Second,
	}
	return s
}

func (s *Session) Run() {
	go s.writeLoop()
	if !s.isClient {
		if err := s.recvLoop(); err != nil {
			s.closeWithError(err)
		} else {
			s.closeWithError(io.EOF)
		}
		return
	}

	settings := util.StringMap{
		"v":              "2",
		"client":         s.clientMetadata,
		"padding-md5":    s.padding.Load().Md5,
		"server-padding": "1",
	}
	if err := s.enqueueControl(cmdSettings, 0, settings.ToBytes()); err != nil {
		s.closeWithError(err)
		return
	}
	go func() {
		if err := s.recvLoop(); err != nil {
			s.closeWithError(err)
		} else {
			s.closeWithError(io.EOF)
		}
	}()
}

// IsClosed does a safe check to see if we have shutdown
func (s *Session) IsClosed() bool {
	select {
	case <-s.die:
		return true
	default:
		return false
	}
}

func (s *Session) sessionErr() error {
	s.errMu.RLock()
	err := s.err
	s.errMu.RUnlock()
	if err == nil {
		return io.ErrClosedPipe
	}
	return err
}

// Close closes the session and all streams. It is safe to call multiple times.
func (s *Session) Close() error {
	if s.IsClosed() {
		return io.ErrClosedPipe
	}
	s.closeWithError(io.ErrClosedPipe)
	return nil
}

func (s *Session) closeWithError(err error) {
	if err == nil {
		err = io.ErrClosedPipe
	}
	s.dieOnce.Do(func() {
		s.errMu.Lock()
		s.err = err
		s.errMu.Unlock()

		close(s.die)
		_ = s.conn.SetDeadline(time.Now())
		_ = s.conn.Close()

		// Prevent producers from enqueueing anything after the queue is aborted.
		s.enqueueMu.Lock()
		items := s.outQ.abort(err)
		s.enqueueMu.Unlock()
		s.releaseOutbound(items)

		s.streamsMu.Lock()
		active := make([]*Stream, 0, len(s.streams))
		for _, st := range s.streams {
			active = append(active, st)
		}
		draining := make([]*Stream, 0, len(s.draining))
		for st := range s.draining {
			draining = append(draining, st)
		}
		s.streams = make(map[uint32]*Stream)
		s.draining = make(map[*Stream]struct{})
		hook := s.dieHook
		s.dieHook = nil
		s.streamsMu.Unlock()

		for _, st := range active {
			st.abortFromSession(err)
		}
		for _, st := range draining {
			st.abortFromSession(err)
		}
		if hook != nil {
			hook()
		}
	})
}

// OpenStream is used to create a new stream for CLIENT.
func (s *Session) OpenStream() (*Stream, error) {
	if s.IsClosed() {
		return nil, s.sessionErr()
	}

	sid := s.streamId.Add(1)
	st := newStream(sid, s)
	if err := s.registerStream(st); err != nil {
		return nil, err
	}

	if err := s.enqueueOpenSyn(sid); err != nil {
		if errors.Is(err, errOutboundQueueFull) || errors.Is(err, errSessionClosed) {
			s.closeWithError(err)
		} else {
			s.abortStream(st, err, false, true)
		}
		return nil, err
	}

	// The destination address PSH is written by the caller after OpenStream
	// returns and is what flushes the buffered SYN. Waiting here would
	// deadlock, so a per-stream timer enforces SYNACK without blocking.
	if sid >= 2 && byte(s.peerVersion.Load()) >= 2 {
		st.startSynAckTimer(s.synAckTimeout)
	}
	return st, nil
}

func (s *Session) onSynAckTimeout(st *Stream) {
	s.abortStream(st, errSynAckTimeout, true, true)
}

func (s *Session) registerStream(st *Stream) error {
	s.streamsMu.Lock()
	defer s.streamsMu.Unlock()
	if s.IsClosed() {
		return s.sessionErr()
	}
	if _, exists := s.streams[st.id]; exists {
		return errors.New("anytls: duplicate stream id")
	}
	if len(s.streams) >= s.limits.MaxStreamsPerSession {
		return errTooManyStreams
	}
	s.streams[st.id] = st
	s.everOpened = true
	return nil
}

// maybeIdleLocked returns the idle callback once the session has neither
// active nor draining streams. s.streamsMu must be held.
func (s *Session) maybeIdleLocked() func() {
	if s.everOpened && len(s.streams) == 0 && len(s.draining) == 0 && !s.IsClosed() {
		return s.onIdle
	}
	return nil
}

// detachStream removes a stream from the active map and reports whether this
// transition made the session idle.
func (s *Session) detachStream(sid uint32) (*Stream, func()) {
	s.streamsMu.Lock()
	st := s.streams[sid]
	if st == nil {
		s.streamsMu.Unlock()
		return nil, nil
	}
	delete(s.streams, sid)
	idle := s.maybeIdleLocked()
	s.streamsMu.Unlock()
	return st, idle
}

func (s *Session) detachStreamPtr(st *Stream) func() {
	s.streamsMu.Lock()
	if s.streams[st.id] != st {
		s.streamsMu.Unlock()
		return nil
	}
	delete(s.streams, st.id)
	idle := s.maybeIdleLocked()
	s.streamsMu.Unlock()
	return idle
}

func (s *Session) hasOpenStreams() bool {
	s.streamsMu.Lock()
	open := len(s.streams) > 0 || len(s.draining) > 0
	s.streamsMu.Unlock()
	return open
}

func (s *Session) activeStreamCount() int {
	s.streamsMu.Lock()
	active := len(s.streams)
	s.streamsMu.Unlock()
	return active
}

func (s *Session) lookupStream(sid uint32) *Stream {
	s.streamsMu.Lock()
	st := s.streams[sid]
	s.streamsMu.Unlock()
	return st
}

func (s *Session) addDraining(st *Stream) bool {
	s.streamsMu.Lock()
	added := !s.IsClosed()
	if added {
		s.draining[st] = struct{}{}
	}
	s.streamsMu.Unlock()
	return added
}

func (s *Session) removeDraining(st *Stream) func() {
	s.streamsMu.Lock()
	_, present := s.draining[st]
	if present {
		delete(s.draining, st)
	}
	var idle func()
	if present {
		idle = s.maybeIdleLocked()
	}
	s.streamsMu.Unlock()
	return idle
}

func (s *Session) enqueueOpenSyn(sid uint32) error {
	s.enqueueMu.Lock()
	if s.IsClosed() {
		s.enqueueMu.Unlock()
		return s.sessionErr()
	}
	err := s.enqueueLocked(outboundItem{
		cmd:      cmdSYN,
		sid:      sid,
		buffered: s.buffering,
	}, nil, true)
	// Proxy Write (the destination address) follows OpenStream and must flush
	// the buffered settings/SYN frames.
	s.buffering = false
	s.enqueueMu.Unlock()
	return err
}

func (s *Session) enqueueControl(cmd byte, sid uint32, data []byte) error {
	s.enqueueMu.Lock()
	if s.IsClosed() {
		s.enqueueMu.Unlock()
		return s.sessionErr()
	}
	err := s.enqueueLocked(outboundItem{
		cmd:      cmd,
		sid:      sid,
		data:     data,
		buffered: s.buffering,
	}, nil, true)
	s.enqueueMu.Unlock()
	return err
}

func (s *Session) enqueueFIN(sid uint32) error {
	return s.enqueueControl(cmdFIN, sid, nil)
}

// closeAfterFlush queues a barrier behind all previously accepted frames.
// The session is closed by the writer after those frames (including FIN) have
// been written. It is used by disable-reuse so the last response is not lost.
func (s *Session) closeAfterFlush() {
	s.enqueueMu.Lock()
	if s.IsClosed() || s.closingAfterFlush {
		s.enqueueMu.Unlock()
		return
	}
	s.closingAfterFlush = true
	err := s.enqueueLocked(outboundItem{closeAfter: true}, nil, true)
	s.enqueueMu.Unlock()
	if err != nil {
		s.closeWithError(err)
	}
}

// enqueueLocked reserves accounting, copies data and pushes one frame item.
// s.enqueueMu must be held.
func (s *Session) enqueueLocked(item outboundItem, st *Stream, control bool) error {
	size := int64(len(item.data))
	var err error
	if control {
		err = s.account.reserveControl(size)
	} else {
		err = s.account.reserve(st, size, true)
	}
	if err != nil {
		return err
	}
	if len(item.data) > 0 {
		cp := make([]byte, len(item.data))
		copy(cp, item.data)
		item.data = cp
	} else {
		item.data = nil
	}
	item.stream = st
	item.cost = size
	item.control = control
	if !s.outQ.push(item) {
		if control {
			s.account.releaseControl(size)
		} else {
			s.account.release(st, size, true)
		}
		return errSessionClosed
	}
	return nil
}

func (s *Session) signalOutboundSpace() {
	// Always synchronize with enqueueMu. A waiter registers itself while
	// holding enqueueMu after a failed reserve; skipping the lock when the
	// counter is still zero could lose that waiter's wakeup.
	s.enqueueMu.Lock()
	if s.outWaiters.Load() > 0 {
		close(s.outSpace)
		s.outSpace = make(chan struct{})
	}
	s.enqueueMu.Unlock()
}

// maxWriteChunk keeps a single queued chunk within all configured buffer
// limits and the wire frame size so a large Write can always make progress
// through backpressure instead of becoming an un-admittable item.
func (s *Session) maxWriteChunk() int {
	n := int64(maxFrameDataLen)
	if s.limits.MaxStreamQueueBytes > 0 && s.limits.MaxStreamQueueBytes < n {
		n = s.limits.MaxStreamQueueBytes
	}
	if s.limits.MaxOutboundQueueBytes > 0 && s.limits.MaxOutboundQueueBytes < n {
		n = s.limits.MaxOutboundQueueBytes
	}
	if s.limits.MaxSessionBufferedBytes > 0 && s.limits.MaxSessionBufferedBytes < n {
		n = s.limits.MaxSessionBufferedBytes
	}
	if n < 1 {
		return 1
	}
	return int(n)
}

func (s *Session) enqueueStreamDataWait(st *Stream, data []byte, streamPadding bool) (<-chan struct{}, error) {
	s.enqueueMu.Lock()
	if s.IsClosed() {
		s.enqueueMu.Unlock()
		return nil, s.sessionErr()
	}
	err := s.enqueueLocked(outboundItem{
		cmd:           cmdPSH,
		sid:           st.id,
		data:          data,
		streamPadding: streamPadding,
	}, st, false)
	var wait <-chan struct{}
	if err == errOutboundQueueFull || err == errStreamQueueLimit {
		s.outWaiters.Add(1)
		wait = s.outSpace
	}
	s.enqueueMu.Unlock()
	return wait, err
}

func (s *Session) waitOutboundSpace(wait <-chan struct{}, st *Stream, deadline <-chan struct{}) error {
	var err error
	select {
	case <-wait:
	case <-st.die:
		err = st.closeError()
	case <-s.die:
		err = s.sessionErr()
	case <-deadline:
		err = os.ErrDeadlineExceeded
	}
	s.enqueueMu.Lock()
	if s.outWaiters.Load() > 0 {
		s.outWaiters.Add(-1)
	}
	s.enqueueMu.Unlock()
	return err
}

func (s *Session) releaseOutbound(items []outboundItem) {
	for _, item := range items {
		s.releaseOutboundItem(item)
	}
}

func (s *Session) releaseOutboundItem(item outboundItem) {
	if item.control {
		s.account.releaseControl(item.cost)
	} else {
		s.account.release(item.stream, item.cost, true)
	}
	s.signalOutboundSpace()
}

func (s *Session) releaseInbound(st *Stream, items []inboundChunk) {
	for _, item := range items {
		s.account.release(st, item.cost, false)
	}
}

func (s *Session) purgeStreamItems(st *Stream) {
	s.enqueueMu.Lock()
	items := s.outQ.remove(func(item outboundItem) bool {
		return item.stream == st
	})
	s.enqueueMu.Unlock()
	s.releaseOutbound(items)
}

// abortStream terminates one stream. It never closes the session. If sendFIN
// is set, a FIN frame is queued after dropping any unsent data for this stream.
func (s *Session) abortStream(st *Stream, err error, sendFIN, discardOutbound bool) {
	if err == nil {
		err = io.ErrClosedPipe
	}
	wasActive, wasRemote := st.abort(err, discardOutbound)
	if !wasActive && !wasRemote {
		return
	}
	var idle func()
	if wasActive {
		idle = s.detachStreamPtr(st)
	}
	if discardOutbound {
		s.purgeStreamItems(st)
	}
	if sendFIN && wasActive && !s.IsClosed() {
		if err := s.enqueueFIN(st.id); err != nil {
			s.closeWithError(err)
		}
	}
	if wasRemote {
		if drainIdle := s.removeDraining(st); drainIdle != nil {
			idle = drainIdle
		}
	}
	if idle != nil {
		idle()
	}
}

func (s *Session) remoteFinishStream(st *Stream) {
	if !st.beginRemoteFinish() {
		return
	}
	if !s.addDraining(st) {
		_ = s.detachStreamPtr(st)
		st.abortFromSession(s.sessionErr())
		return
	}
	// Keep the stream in draining until its reader consumes the queued data
	// and observes EOF (or the stream is aborted). Otherwise disable-reuse
	// could close the session and discard buffered response bytes.
	_ = s.detachStreamPtr(st)
	st.finishRemoteQueue()
	s.purgeStreamItems(st)
}

func (s *Session) streamReadDrained(st *Stream) {
	if idle := s.removeDraining(st); idle != nil {
		idle()
	}
}

// evictGlobalBudget releases budget held by the stream with the largest
// queued backlog whenever another stream needs memory. The victim is closed
// as an ordinary stream-level error; the rest of its session stays alive.
func (s *Session) evictGlobalBudget(exclude *Stream) bool {
	if s.account == nil || s.account.global == nil {
		return false
	}
	victim := s.account.global.chooseVictim(exclude)
	if victim == nil {
		return false
	}
	victim.sess.abortStream(victim, errGlobalBudget, true, true)
	return true
}

func (s *Session) writeLoop() {
	var pending []outboundItem
	releasePending := func() {
		for _, item := range pending {
			s.releaseOutboundItem(item)
		}
		pending = nil
	}
	defer releasePending()

	for {
		item, ok, _ := s.outQ.pop(nil)
		if !ok {
			return
		}
		if item.stream != nil && item.stream.shouldDiscardOutbound() {
			s.releaseOutboundItem(item)
			continue
		}
		if item.closeAfter {
			var err error
			if len(pending) > 0 {
				raw := make([]byte, 0, len(pending)*headerOverHeadSize)
				for _, p := range pending {
					raw = appendFrameBytes(raw, p.cmd, p.sid, p.data)
				}
				err = s.writePadded(raw)
				for _, p := range pending {
					s.releaseOutboundItem(p)
				}
				pending = nil
			}
			s.releaseOutboundItem(item)
			if err != nil {
				s.closeWithError(err)
			} else {
				s.closeWithError(io.ErrClosedPipe)
			}
			return
		}
		if item.buffered {
			pending = append(pending, item)
			continue
		}

		raw := make([]byte, 0, len(item.data)+headerOverHeadSize*(len(pending)+1))
		for _, p := range pending {
			raw = appendFrameBytes(raw, p.cmd, p.sid, p.data)
		}
		raw = appendFrameBytes(raw, item.cmd, item.sid, item.data)
		var err error
		if item.streamPadding {
			err = s.writeStreamPadding(raw)
		} else {
			err = s.writePadded(raw)
		}

		for _, p := range pending {
			s.releaseOutboundItem(p)
		}
		s.releaseOutboundItem(item)
		pending = pending[:0]

		if err != nil {
			s.closeWithError(err)
			return
		}
	}
}

func appendFrameBytes(dst []byte, cmd byte, sid uint32, data []byte) []byte {
	if cmd == cmdPSH && len(data) > maxFrameDataLen {
		for written := 0; written < len(data); {
			chunk := len(data) - written
			if chunk > maxFrameDataLen {
				chunk = maxFrameDataLen
			}
			dst = append(dst, cmd)
			dst = binary.BigEndian.AppendUint32(dst, sid)
			dst = binary.BigEndian.AppendUint16(dst, uint16(chunk))
			dst = append(dst, data[written:written+chunk]...)
			written += chunk
		}
		return dst
	}
	dst = append(dst, cmd)
	dst = binary.BigEndian.AppendUint32(dst, sid)
	dst = binary.BigEndian.AppendUint16(dst, uint16(len(data)))
	dst = append(dst, data...)
	return dst
}

var defaultStreamPaddingFactory = padding.NewPaddingFactory(padding.DefaultPaddingScheme)

func validTriggerPaddingSizes(sizes []int) bool {
	if len(sizes) == 0 {
		return false
	}
	for _, size := range sizes {
		if size == padding.CheckMark {
			continue
		}
		if size <= headerOverHeadSize || size >= 8192 {
			return false
		}
	}
	return true
}

func (s *Session) streamTriggerPaddingSizes() []int {
	if f := s.padding.Load(); f != nil {
		if sizes := f.GenerateRecordPayloadSizes(2); validTriggerPaddingSizes(sizes) {
			return sizes
		}
	}
	if defaultStreamPaddingFactory != nil {
		if sizes := defaultStreamPaddingFactory.GenerateRecordPayloadSizes(2); validTriggerPaddingSizes(sizes) {
			return sizes
		}
	}
	return nil
}

func estimatePaddingWaste(total int, sizes []int) (int64, bool) {
	remain := total
	var waste int64
	for _, l := range sizes {
		if l == padding.CheckMark {
			if remain == 0 {
				break
			}
			continue
		}
		if l <= headerOverHeadSize || l >= 8192 {
			return 0, false
		}
		if remain > l {
			remain -= l
		} else if remain > 0 {
			if pad := l - remain - headerOverHeadSize; pad > 0 {
				waste += int64(pad + headerOverHeadSize)
			}
			remain = 0
		} else {
			waste += int64(l + headerOverHeadSize)
		}
	}
	return waste, true
}

func buildPaddingRecords(b []byte, sizes []int) ([][]byte, int64, bool) {
	remain := b
	records := make([][]byte, 0, len(sizes))
	var waste int64
	for _, l := range sizes {
		if l == padding.CheckMark {
			if len(remain) == 0 {
				break
			}
			continue
		}
		if l <= headerOverHeadSize || l >= 8192 {
			return nil, 0, false
		}
		if len(remain) > l {
			records = append(records, remain[:l])
			remain = remain[l:]
		} else if len(remain) > 0 {
			paddingLen := l - len(remain) - headerOverHeadSize
			if paddingLen > 0 {
				p := make([]byte, headerOverHeadSize+paddingLen)
				p[0] = cmdWaste
				binary.BigEndian.PutUint32(p[1:5], 0)
				binary.BigEndian.PutUint16(p[5:7], uint16(paddingLen))
				rec := make([]byte, 0, len(remain)+len(p))
				rec = append(rec, remain...)
				rec = append(rec, p...)
				records = append(records, rec)
				waste += int64(len(p))
			} else {
				records = append(records, remain)
			}
			remain = nil
		} else {
			p := make([]byte, headerOverHeadSize+l)
			p[0] = cmdWaste
			binary.BigEndian.PutUint32(p[1:5], 0)
			binary.BigEndian.PutUint16(p[5:7], uint16(l))
			records = append(records, p)
			waste += int64(len(p))
		}
	}
	if len(remain) > 0 {
		records = append(records, remain)
	}
	return records, waste, true
}

// writeStreamPadding applies a per-stream trigger padding without touching the
// session-global packet counter or disabling the initial session padding.
func (s *Session) writeStreamPadding(b []byte) error {
	if !s.isClient || s.streamPaddingBudget <= 0 {
		_, err := s.conn.Write(b)
		return err
	}
	sizes := s.streamTriggerPaddingSizes()
	if len(sizes) == 0 {
		_, err := s.conn.Write(b)
		return err
	}
	waste, valid := estimatePaddingWaste(len(b), sizes)
	records, builtWaste, built := buildPaddingRecords(b, sizes)
	if !valid || !built || len(records) == 0 || waste != builtWaste || waste > s.streamPaddingBudget {
		_, err := s.conn.Write(b)
		return err
	}
	for _, record := range records {
		if _, err := s.conn.Write(record); err != nil {
			return err
		}
	}
	s.streamPaddingBudget -= waste
	return nil
}

// writePadded applies the original padding state machine. It is only called
// from the single writer goroutine, so packet numbering always matches the
// actual wire order even with concurrent OpenStream calls.
func (s *Session) writePadded(b []byte) error {
	if !s.sendPadding {
		_, err := s.conn.Write(b)
		return err
	}

	s.pktCounter++
	pkt := s.pktCounter
	paddingF := s.padding.Load()
	if pkt >= paddingF.Stop {
		s.sendPadding = false
		_, err := s.conn.Write(b)
		return err
	}

	pktSizes := paddingF.GenerateRecordPayloadSizes(pkt)
	for _, l := range pktSizes {
		remainPayloadLen := len(b)
		if l == padding.CheckMark {
			if remainPayloadLen == 0 {
				break
			}
			continue
		}
		if remainPayloadLen > l {
			if _, err := s.conn.Write(b[:l]); err != nil {
				return err
			}
			b = b[l:]
		} else if remainPayloadLen > 0 {
			paddingLen := l - remainPayloadLen - headerOverHeadSize
			if paddingLen > 0 {
				p := make([]byte, headerOverHeadSize+paddingLen)
				p[0] = cmdWaste
				binary.BigEndian.PutUint32(p[1:5], 0)
				binary.BigEndian.PutUint16(p[5:7], uint16(paddingLen))
				b = append(b, p...)
			}
			if _, err := s.conn.Write(b); err != nil {
				return err
			}
			b = nil
		} else {
			p := make([]byte, headerOverHeadSize+l)
			p[0] = cmdWaste
			binary.BigEndian.PutUint32(p[1:5], 0)
			binary.BigEndian.PutUint16(p[5:7], uint16(l))
			if _, err := s.conn.Write(p); err != nil {
				return err
			}
			b = nil
		}
	}
	if len(b) > 0 {
		_, err := s.conn.Write(b)
		return err
	}
	return nil
}

func discardN(r io.Reader, n int) error {
	if n <= 0 {
		return nil
	}
	_, err := io.CopyN(io.Discard, r, int64(n))
	return err
}

func (s *Session) recvLoop() error {
	defer func() {
		if r := recover(); r != nil {
			log.Errorln("[BUG] %v %s", r, string(debug.Stack()))
		}
	}()

	var receivedSettingsFromClient bool
	var hdr rawHeader

	for {
		if s.IsClosed() {
			return s.sessionErr()
		}
		if _, err := io.ReadFull(s.conn, hdr[:]); err != nil {
			return err
		}
		sid := hdr.StreamID()
		length := int(hdr.Length())
		switch hdr.Cmd() {
		case cmdPSH:
			if length == 0 {
				continue
			}
			st := s.lookupStream(sid)
			if st == nil {
				if err := discardN(s.conn, length); err != nil {
					return err
				}
				continue
			}
			res, err := st.reserveInbound(int64(length))
			if errors.Is(err, errGlobalBudget) && s.evictGlobalBudget(st) {
				res, err = st.reserveInbound(int64(length))
			}
			if err != nil {
				// Read and discard the frame so the session stays framed.
				if derr := discardN(s.conn, length); derr != nil {
					return derr
				}
				if err == errStreamClosed {
					continue
				}
				s.abortStream(st, err, true, true)
				continue
			}
			data := make([]byte, length)
			if _, err := io.ReadFull(s.conn, data); err != nil {
				res.cancel()
				return err
			}
			res.push(data)

		case cmdSYN: // server only
			if err := discardN(s.conn, length); err != nil {
				return err
			}
			if s.isClient {
				continue
			}
			if !receivedSettingsFromClient {
				if err := s.enqueueControl(cmdAlert, 0, []byte("client did not send its settings")); err != nil {
					return err
				}
				return nil
			}
			st := newStream(sid, s)
			if err := s.registerStream(st); err != nil {
				if errors.Is(err, errTooManyStreams) && byte(s.peerVersion.Load()) >= 2 {
					if qerr := s.enqueueControl(cmdSYNACK, sid, []byte(err.Error())); qerr != nil {
						return qerr
					}
				}
				continue
			}
			go func(st *Stream) {
				if s.onNewStream != nil {
					s.onNewStream(st)
				} else {
					_ = st.Close()
				}
			}(st)

		case cmdSYNACK: // client only
			var body []byte
			if length > 0 {
				body = make([]byte, length)
				if _, err := io.ReadFull(s.conn, body); err != nil {
					return err
				}
			}
			st := s.lookupStream(sid)
			if st == nil {
				continue
			}
			if len(body) > 0 {
				s.abortStream(st, fmt.Errorf("remote: %s", string(body)), false, true)
				continue
			}
			st.synAckSuccess()

		case cmdFIN:
			if err := discardN(s.conn, length); err != nil {
				return err
			}
			st := s.lookupStream(sid)
			if st != nil {
				s.remoteFinishStream(st)
			}

		case cmdWaste:
			if err := discardN(s.conn, length); err != nil {
				return err
			}

		case cmdSettings:
			if length == 0 {
				continue
			}
			body := make([]byte, length)
			if _, err := io.ReadFull(s.conn, body); err != nil {
				return err
			}
			if !s.isClient {
				receivedSettingsFromClient = true
				m := util.StringMapFromBytes(body)
				paddingF := s.padding.Load()
				if m["padding-md5"] != paddingF.Md5 {
					if err := s.enqueueControl(cmdUpdatePaddingScheme, 0, paddingF.RawScheme); err != nil {
						return err
					}
				}
				if v, err := strconv.Atoi(m["v"]); err == nil && v >= 2 {
					s.peerVersion.Store(uint32(v))
					if err := s.enqueueControl(cmdServerSettings, 0, util.StringMap{"v": "2"}.ToBytes()); err != nil {
						return err
					}
				}
			}

		case cmdAlert:
			var body []byte
			if length > 0 {
				body = make([]byte, length)
				if _, err := io.ReadFull(s.conn, body); err != nil {
					return err
				}
			}
			if s.isClient {
				log.Errorln("[Alert from server] %s", string(body))
			}
			return errors.New("anytls: alert: " + string(body))

		case cmdUpdatePaddingScheme:
			if length > 0 {
				rawScheme := make([]byte, length)
				if _, err := io.ReadFull(s.conn, rawScheme); err != nil {
					return err
				}
				if s.isClient {
					if padding.UpdatePaddingScheme(rawScheme, s.padding) {
						if s.onPaddingUpdate != nil {
							s.onPaddingUpdate(append([]byte(nil), rawScheme...))
						}
						log.Debugln("[Update padding succeed] %x\n", md5.Sum(rawScheme))
					} else {
						log.Warnln("[Update padding failed] %x\n", md5.Sum(rawScheme))
					}
				}
			}

		case cmdHeartRequest:
			if err := discardN(s.conn, length); err != nil {
				return err
			}
			if err := s.enqueueControl(cmdHeartResponse, sid, nil); err != nil {
				return err
			}

		case cmdHeartResponse:
			if err := discardN(s.conn, length); err != nil {
				return err
			}

		case cmdServerSettings:
			if length > 0 {
				body := make([]byte, length)
				if _, err := io.ReadFull(s.conn, body); err != nil {
					return err
				}
				if s.isClient {
					m := util.StringMapFromBytes(body)
					if v, err := strconv.Atoi(m["v"]); err == nil {
						s.peerVersion.Store(uint32(v))
					}
				}
			}

		default:
			if err := discardN(s.conn, length); err != nil {
				return err
			}
		}
	}
}
