package api

import (
	"net/http"
	"sync"
	"time"
)

// Manifest is a numbered snapshot of the repository's current branch and head.
type Manifest struct {
	Seq      int64  `json:"seq"`
	Head     string `json:"head"`
	Branch   string `json:"branch"`
	SealedAt string `json:"sealed_at"`
}

// manifestRing keeps a capped, newest-first in-memory history of manifest seals.
type manifestRing struct {
	mu      sync.Mutex
	seq     int64
	entries []Manifest
	limit   int
}

func newManifestRing(limit int) *manifestRing {
	if limit <= 0 {
		limit = 64
	}
	return &manifestRing{limit: limit}
}

// seal records a new manifest entry with the next sequence number and returns it.
func (m *manifestRing) seal(head, branch, ts string) Manifest {
	m.mu.Lock()
	defer m.mu.Unlock()
	next := m.seq + 1
	entry := Manifest{Seq: next, Head: head, Branch: branch, SealedAt: ts}
	m.entries = append([]Manifest{entry}, m.entries...)
	if len(m.entries) > m.limit {
		m.entries = m.entries[:m.limit]
	}
	m.seq = next
	return entry
}

// list returns a defensive copy of the current manifest history.
func (m *manifestRing) list() []Manifest {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]Manifest, len(m.entries))
	copy(out, m.entries)
	return out
}

// sealManifest snapshots the current branch and head into a numbered manifest.
func (s *Server) sealManifest(w http.ResponseWriter, _ *http.Request) {
	head, branch := "", ""
	if br, err := s.repo.CurrentBranch(); err == nil {
		branch = br
	}
	if h, err := s.repo.ResolveHEAD(); err == nil {
		head = h
	}
	entry := s.manifests.seal(head, branch, time.Now().In(s.loc).Format("2006-01-02 15:04:05"))
	s.created(w, entry)
}

// listManifests returns the most recent manifest seals.
func (s *Server) listManifests(w http.ResponseWriter, _ *http.Request) {
	s.ok(w, map[string]any{"entries": s.manifests.list()})
}
