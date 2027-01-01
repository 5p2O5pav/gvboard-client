package session

import (
	"errors"
	"sync"
	"sync/atomic"
)

const (
	DefaultMaxStreamsPerSession = 256
	DefaultMaxStreamQueueBytes  = 128 << 10
	DefaultMaxSessionBuffer     = 4 << 20
	DefaultMaxOutboundQueue     = 2 << 20
	DefaultMaxQueueItems        = 256
	DefaultGlobalBufferBytes    = 128 << 20
	DefaultMultiplexMaxStreams  = 16
)

// Limits bounds the memory and stream resources used by an AnyTLS session.
// Zero values are replaced with the defaults.
type Limits struct {
	MaxStreamsPerSession    int
	MaxStreamQueueBytes     int64
	MaxSessionBufferedBytes int64
	MaxOutboundQueueBytes   int64
	MaxQueueItems           int
	GlobalBufferBytes       int64
}

func (l Limits) normalized() Limits {
	if l.MaxStreamsPerSession <= 0 {
		l.MaxStreamsPerSession = DefaultMaxStreamsPerSession
	}
	if l.MaxStreamQueueBytes <= 0 {
		l.MaxStreamQueueBytes = DefaultMaxStreamQueueBytes
	}
	if l.MaxSessionBufferedBytes <= 0 {
		l.MaxSessionBufferedBytes = DefaultMaxSessionBuffer
	}
	if l.MaxOutboundQueueBytes <= 0 {
		l.MaxOutboundQueueBytes = DefaultMaxOutboundQueue
	}
	if l.MaxQueueItems <= 0 {
		l.MaxQueueItems = DefaultMaxQueueItems
	}
	if l.GlobalBufferBytes <= 0 {
		l.GlobalBufferBytes = DefaultGlobalBufferBytes
	}
	return l
}

var (
	errStreamQueueLimit  = errors.New("anytls: stream buffer limit exceeded")
	errSessionBuffer     = errors.New("anytls: session buffer limit exceeded")
	errOutboundQueueFull = errors.New("anytls: session outbound queue is full")
	errGlobalBudget      = errors.New("anytls: global buffer budget exhausted")
	errSessionClosed     = errors.New("anytls: session closed")
	errStreamClosed      = errors.New("anytls: stream closed")
)

// globalBudget is shared by all sessions belonging to one AnyTLS client
// instance. Reserving and releasing is lock-free so read loops never wait on
// another session.
type globalBudget struct {
	limit int64
	used  atomic.Int64

	mu       sync.Mutex
	donors   map[*Stream]int64
	evicting map[*Stream]bool
}

func newGlobalBudget(limit int64) *globalBudget {
	if limit <= 0 {
		limit = DefaultGlobalBufferBytes
	}
	return &globalBudget{
		limit:    limit,
		donors:   make(map[*Stream]int64),
		evicting: make(map[*Stream]bool),
	}
}

func (b *globalBudget) tryReserve(n int64) bool {
	if b == nil {
		return true
	}
	for {
		cur := b.used.Load()
		if n > b.limit-cur {
			return false
		}
		if b.used.CompareAndSwap(cur, cur+n) {
			return true
		}
	}
}

func (b *globalBudget) release(n int64) {
	if b == nil || n == 0 {
		return
	}
	b.used.Add(-n)
}

func (b *globalBudget) addDonor(st *Stream, n int64) {
	if b == nil || st == nil || n == 0 {
		return
	}
	b.mu.Lock()
	b.donors[st] += n
	b.mu.Unlock()
}

func (b *globalBudget) removeDonor(st *Stream, n int64) {
	if b == nil || st == nil || n == 0 {
		return
	}
	b.mu.Lock()
	left := b.donors[st] - n
	if left <= 0 {
		delete(b.donors, st)
		delete(b.evicting, st)
	} else {
		b.donors[st] = left
	}
	b.mu.Unlock()
}

// chooseVictim picks the stream holding the largest amount of queued data so
// global budget pressure evicts a slow stream rather than a healthy session.
func (b *globalBudget) chooseVictim(exclude *Stream) *Stream {
	if b == nil {
		return nil
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	var victim *Stream
	var max int64
	for st, n := range b.donors {
		if st == exclude || b.evicting[st] || n <= 0 {
			continue
		}
		if n > max {
			max = n
			victim = st
		}
	}
	if victim != nil {
		b.evicting[victim] = true
	}
	return victim
}

// bufferAccount enforces stream, session, outbound queue and global limits.
// Every owned buffer is reserved before it is queued and released exactly once
// when it is consumed, written or discarded.
type bufferAccount struct {
	mu       sync.Mutex
	limits   Limits
	global   *globalBudget
	total    int64
	out      int64
	outItem  int
	ctrlItem int
}

func newBufferAccount(limits Limits, global *globalBudget) *bufferAccount {
	return &bufferAccount{limits: limits.normalized(), global: global}
}

func (a *bufferAccount) reserve(st *Stream, size int64, outbound bool) error {
	if size < 0 {
		size = 0
	}
	a.mu.Lock()

	if st != nil {
		if st.queuedItems+1 > a.limits.MaxQueueItems || st.queuedBytes+size > a.limits.MaxStreamQueueBytes {
			a.mu.Unlock()
			return errStreamQueueLimit
		}
	}
	if outbound {
		if a.outItem+1 > a.limits.MaxQueueItems || a.out+size > a.limits.MaxOutboundQueueBytes {
			a.mu.Unlock()
			return errOutboundQueueFull
		}
	}
	if a.total+size > a.limits.MaxSessionBufferedBytes {
		a.mu.Unlock()
		return errSessionBuffer
	}
	if !a.global.tryReserve(size) {
		a.mu.Unlock()
		return errGlobalBudget
	}

	if st != nil {
		st.queuedBytes += size
		st.queuedItems++
	}
	a.total += size
	if outbound {
		a.out += size
		a.outItem++
	}
	a.mu.Unlock()
	a.global.addDonor(st, size)
	return nil
}

func (a *bufferAccount) reserveControl(size int64) error {
	if size < 0 {
		size = 0
	}
	a.mu.Lock()
	if a.ctrlItem+1 > a.limits.MaxQueueItems*4 {
		a.mu.Unlock()
		return errOutboundQueueFull
	}
	if a.total+size > a.limits.MaxSessionBufferedBytes {
		a.mu.Unlock()
		return errSessionBuffer
	}
	if !a.global.tryReserve(size) {
		a.mu.Unlock()
		return errGlobalBudget
	}
	a.total += size
	a.ctrlItem++
	a.mu.Unlock()
	return nil
}

func (a *bufferAccount) releaseControl(size int64) {
	if size < 0 {
		size = 0
	}
	a.mu.Lock()
	a.ctrlItem--
	a.total -= size
	a.mu.Unlock()
	a.global.release(size)
}

func (a *bufferAccount) release(st *Stream, size int64, outbound bool) {
	if size < 0 {
		size = 0
	}
	a.mu.Lock()
	if st != nil {
		st.queuedBytes -= size
		st.queuedItems--
	}
	a.total -= size
	if outbound {
		a.out -= size
		a.outItem--
	}
	a.mu.Unlock()
	a.global.release(size)
	if st != nil {
		a.global.removeDonor(st, size)
	}
}

func (a *bufferAccount) totalUsed() int64 {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.total
}
