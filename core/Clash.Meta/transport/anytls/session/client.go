package session

import (
	"context"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/transport/anytls/padding"
	"github.com/metacubex/mihomo/transport/anytls/skiplist"
	"github.com/metacubex/mihomo/transport/anytls/util"
)

type Client struct {
	die       context.Context
	dieCancel context.CancelFunc

	dialOut util.DialOutFunc

	sessionCounter atomic.Uint64

	idleSession     *skiplist.SkipList[uint64, *Session]
	idleSessionLock sync.Mutex

	sessions     map[uint64]*Session
	sessionsLock sync.Mutex

	padding           *atomic.Pointer[padding.PaddingFactory]
	paddingUpdateHook func([]byte)

	clientMetadata      string
	idleSessionTimeout  time.Duration
	minIdleSession      int
	disableReuse        bool
	multiplex           bool
	multiplexMaxStreams int

	limits Limits
	global *globalBudget
}

func NewClient(ctx context.Context, dialOut util.DialOutFunc, _padding *atomic.Pointer[padding.PaddingFactory], clientMetadata string, idleSessionCheckInterval, idleSessionTimeout time.Duration, minIdleSession int, disableReuse bool, multiplex bool, multiplexMaxStreams int, limitArgs ...Limits) *Client {
	var limits Limits
	if len(limitArgs) > 0 {
		limits = limitArgs[0]
	}
	limits = limits.normalized()
	if disableReuse {
		multiplex = false
	}
	if multiplexMaxStreams <= 0 {
		multiplexMaxStreams = DefaultMultiplexMaxStreams
	}
	if multiplexMaxStreams > limits.MaxStreamsPerSession {
		multiplexMaxStreams = limits.MaxStreamsPerSession
	}
	if multiplexMaxStreams < 1 {
		multiplexMaxStreams = 1
	}
	c := &Client{
		sessions:            make(map[uint64]*Session),
		dialOut:             dialOut,
		padding:             _padding,
		clientMetadata:      clientMetadata,
		idleSessionTimeout:  idleSessionTimeout,
		minIdleSession:      minIdleSession,
		disableReuse:        disableReuse,
		multiplex:           multiplex,
		multiplexMaxStreams: multiplexMaxStreams,
		limits:              limits,
		global:              newGlobalBudget(limits.GlobalBufferBytes),
	}
	if idleSessionCheckInterval <= time.Second*5 {
		idleSessionCheckInterval = time.Second * 30
	}
	if c.idleSessionTimeout <= time.Second*5 {
		c.idleSessionTimeout = time.Second * 30
	}
	c.die, c.dieCancel = context.WithCancel(ctx)
	c.idleSession = skiplist.NewSkipList[uint64, *Session]()
	if !c.disableReuse {
		util.StartRoutine(c.die, idleSessionCheckInterval, c.idleCleanup)
	}
	return c
}

// SetPaddingUpdateHook registers a callback invoked after the server pushes a
// valid padding scheme update. It must be configured before creating streams.
func (c *Client) SetPaddingUpdateHook(hook func([]byte)) {
	c.paddingUpdateHook = hook
}

func (c *Client) CreateStream(ctx context.Context) (net.Conn, error) {
	const maxAttempts = 3
	var lastErr error
	for attempt := 0; attempt < maxAttempts; attempt++ {
		select {
		case <-c.die.Done():
			return nil, io.ErrClosedPipe
		default:
		}

		var session *Session
		var err error
		if !c.disableReuse {
			if c.multiplex {
				session = c.getActiveSession()
			}
			if session == nil {
				session = c.getIdleSession()
			}
		}
		if session == nil {
			session, err = c.createSession(ctx)
			if session == nil {
				return nil, fmt.Errorf("failed to create session: %w", err)
			}
		}

		stream, err := session.OpenStream()
		if err == nil {
			return stream, nil
		}
		lastErr = err
		// Another caller may have filled or closed the selected session
		// between selection and OpenStream. Try another session instead.
		if errors.Is(err, errTooManyStreams) || session.IsClosed() {
			continue
		}
		return nil, fmt.Errorf("failed to create stream: %w", err)
	}
	if lastErr == nil {
		lastErr = errTooManyStreams
	}
	return nil, fmt.Errorf("failed to create stream: %w", lastErr)
}

// getActiveSession returns the most-loaded non-full active session. Packing
// new streams into existing sessions maximizes TLS connection reuse, while the
// soft cap prevents a single lossy TCP connection from carrying too many
// streams.
func (c *Client) getActiveSession() *Session {
	c.sessionsLock.Lock()
	defer c.sessionsLock.Unlock()
	var best *Session
	bestLoad := 0
	for _, session := range c.sessions {
		if session == nil || session.IsClosed() {
			continue
		}
		load := session.activeStreamCount()
		if load <= 0 || load >= c.multiplexMaxStreams {
			continue
		}
		if load > bestLoad {
			best = session
			bestLoad = load
		}
	}
	return best
}

func (c *Client) getIdleSession() *Session {
	c.idleSessionLock.Lock()
	defer c.idleSessionLock.Unlock()
	if c.idleSession.IsEmpty() {
		return nil
	}
	it := c.idleSession.Iterate()
	idle := it.Value()
	c.idleSession.Remove(it.Key())
	if idle != nil {
		idle.pooled = false
		if idle.IsClosed() {
			return c.getIdleSessionLocked()
		}
	}
	return idle
}

// getIdleSessionLocked skips sessions that were closed between pooling and
// reuse. c.idleSessionLock must be held.
func (c *Client) getIdleSessionLocked() *Session {
	for !c.idleSession.IsEmpty() {
		it := c.idleSession.Iterate()
		idle := it.Value()
		c.idleSession.Remove(it.Key())
		if idle != nil {
			idle.pooled = false
			if idle.IsClosed() {
				continue
			}
			return idle
		}
	}
	return nil
}

func (c *Client) createSession(ctx context.Context) (*Session, error) {
	select {
	case <-c.die.Done():
		return nil, io.ErrClosedPipe
	default:
	}
	underlying, err := c.dialOut(ctx)
	if err != nil {
		return nil, err
	}

	session := newClientSession(underlying, c.padding, c.clientMetadata, c.limits, c.global)
	session.onPaddingUpdate = c.paddingUpdateHook
	session.seq = c.sessionCounter.Add(1)
	session.onIdle = func() { c.sessionIdle(session) }
	session.dieHook = func() { c.removeSession(session) }

	c.sessionsLock.Lock()
	c.sessions[session.seq] = session
	c.sessionsLock.Unlock()

	session.Run()
	return session, nil
}

func (c *Client) sessionIdle(session *Session) {
	if c.disableReuse {
		session.closeAfterFlush()
		return
	}
	select {
	case <-c.die.Done():
		session.Close()
		return
	default:
	}

	c.idleSessionLock.Lock()
	if session.pooled || session.IsClosed() || session.hasOpenStreams() {
		c.idleSessionLock.Unlock()
		return
	}
	session.pooled = true
	session.idleSince = time.Now()
	c.idleSession.Insert(math.MaxUint64-session.seq, session)
	c.idleSessionLock.Unlock()
}

func (c *Client) removeSession(session *Session) {
	c.idleSessionLock.Lock()
	if session.pooled {
		c.idleSession.Remove(math.MaxUint64 - session.seq)
		session.pooled = false
	}
	c.idleSessionLock.Unlock()

	c.sessionsLock.Lock()
	delete(c.sessions, session.seq)
	c.sessionsLock.Unlock()
}

func (c *Client) Close() error {
	c.dieCancel()

	c.idleSessionLock.Lock()
	c.idleSession = skiplist.NewSkipList[uint64, *Session]()
	c.idleSessionLock.Unlock()

	c.sessionsLock.Lock()
	sessionToClose := make([]*Session, 0, len(c.sessions))
	for _, session := range c.sessions {
		sessionToClose = append(sessionToClose, session)
	}
	c.sessions = make(map[uint64]*Session)
	c.sessionsLock.Unlock()

	for _, session := range sessionToClose {
		session.Close()
	}
	return nil
}

func (c *Client) idleCleanup() {
	c.idleCleanupExpTime(time.Now().Add(-c.idleSessionTimeout))
}

func (c *Client) idleCleanupExpTime(expTime time.Time) {
	activeCount := 0

	c.idleSessionLock.Lock()
	sessionToClose := make([]*Session, 0, c.idleSession.Len())

	it := c.idleSession.Iterate()
	for it.IsNotEnd() {
		session := it.Value()
		key := it.Key()
		it.MoveToNext()

		if !session.idleSince.Before(expTime) {
			activeCount++
			continue
		}
		if activeCount < c.minIdleSession {
			session.idleSince = time.Now()
			activeCount++
			continue
		}

		sessionToClose = append(sessionToClose, session)
		session.pooled = false
		c.idleSession.Remove(key)
	}
	c.idleSessionLock.Unlock()

	for _, session := range sessionToClose {
		session.Close()
	}
}
