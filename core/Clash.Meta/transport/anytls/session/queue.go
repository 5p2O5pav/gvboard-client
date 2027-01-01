package session

import (
	"os"
	"sync"
)

// queue is an unbounded-in-capacity FIFO. Capacity and byte accounting are
// enforced by bufferAccount before push. The queue itself only provides
// wakeups, platform-independent pop with optional deadline, graceful finish
// (drain queued items then return an error) and abort (discard immediately).
type queue[T any] struct {
	mu     sync.Mutex
	items  []T
	notify chan struct{}
	closed bool
	err    error
}

func newQueue[T any]() *queue[T] {
	return &queue[T]{notify: make(chan struct{})}
}

func (q *queue[T]) signalLocked() {
	close(q.notify)
	q.notify = make(chan struct{})
}

func (q *queue[T]) push(item T) bool {
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.closed {
		return false
	}
	q.items = append(q.items, item)
	q.signalLocked()
	return true
}

// pop waits for an item. A nil deadline channel disables the timeout.
func (q *queue[T]) pop(deadline <-chan struct{}) (item T, ok bool, err error) {
	var zero T
	for {
		q.mu.Lock()
		if len(q.items) > 0 {
			item = q.items[0]
			copy(q.items, q.items[1:])
			q.items[len(q.items)-1] = zero
			q.items = q.items[:len(q.items)-1]
			q.mu.Unlock()
			return item, true, nil
		}
		if q.closed {
			err = q.err
			q.mu.Unlock()
			if err == nil {
				err = errStreamClosed
			}
			return zero, false, err
		}
		wait := q.notify
		q.mu.Unlock()

		select {
		case <-wait:
		case <-deadline:
			return zero, false, os.ErrDeadlineExceeded
		}
	}
}

// finish stops new pushes and lets pop drain queued items before returning err.
func (q *queue[T]) finish(err error) {
	q.mu.Lock()
	q.closed = true
	q.err = err
	q.signalLocked()
	q.mu.Unlock()
}

// abort discards all queued items and wakes waiters.
func (q *queue[T]) abort(err error) []T {
	q.mu.Lock()
	q.closed = true
	q.err = err
	items := q.items
	q.items = nil
	q.signalLocked()
	q.mu.Unlock()
	return items
}

// remove drops matching queued items without closing the queue.
func (q *queue[T]) remove(match func(T) bool) []T {
	q.mu.Lock()
	defer q.mu.Unlock()
	if len(q.items) == 0 {
		return nil
	}
	var removed []T
	kept := q.items[:0]
	for _, item := range q.items {
		if match(item) {
			removed = append(removed, item)
		} else {
			kept = append(kept, item)
		}
	}
	var zero T
	for i := len(kept); i < len(q.items); i++ {
		q.items[i] = zero
	}
	q.items = kept
	if len(kept) == 0 {
		q.items = nil
	}
	return removed
}

func (q *queue[T]) isEmpty() bool {
	q.mu.Lock()
	defer q.mu.Unlock()
	return len(q.items) == 0
}
