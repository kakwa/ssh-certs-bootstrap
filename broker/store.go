package main

import (
	"container/list"
	"sync"
	"time"
)

// item is one stored blob.
type item struct {
	key       string
	data      []byte
	expiresAt time.Time
}

// Store is an in-memory blob store with a per-entry TTL and FIFO eviction.
// It is deliberately not persistent: blobs are short-lived exchange artifacts
// (host public key / signed certificate) that die with the process or after
// the TTL, whichever comes first.
type Store struct {
	mu         sync.Mutex
	ttl        time.Duration
	maxEntries int
	entries    map[string]*list.Element // key -> list element
	order      *list.List               // insertion order, oldest first
}

// NewStore creates a store whose entries expire after ttl and which keeps at
// most maxEntries blobs (evicting the oldest first, FIFO).
func NewStore(ttl time.Duration, maxEntries int) *Store {
	return &Store{
		ttl:        ttl,
		maxEntries: maxEntries,
		entries:    make(map[string]*list.Element),
		order:      list.New(),
	}
}

// Put stores data under key, replacing any previous value and refreshing the
// TTL. When the store is at capacity the oldest entries are evicted (FIFO),
// so Put never fails due to memory pressure.
func (s *Store) Put(key string, data []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()

	it := &item{key: key, data: data, expiresAt: time.Now().Add(s.ttl)}
	if el, ok := s.entries[key]; ok {
		el.Value = it
		s.order.MoveToBack(el)
		return
	}

	s.entries[key] = s.order.PushBack(it)

	for s.order.Len() > s.maxEntries {
		oldest := s.order.Front()
		if oldest == nil {
			break
		}
		s.order.Remove(oldest)
		delete(s.entries, oldest.Value.(*item).key)
	}
}

// Get returns the blob stored under key, or nil if it is absent or expired.
func (s *Store) Get(key string) []byte {
	s.mu.Lock()
	defer s.mu.Unlock()

	el, ok := s.entries[key]
	if !ok {
		return nil
	}
	it := el.Value.(*item)
	if time.Now().After(it.expiresAt) {
		s.order.Remove(el)
		delete(s.entries, it.key)
		return nil
	}
	return it.data
}
