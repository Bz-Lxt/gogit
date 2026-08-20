package git

import "sort"

// ChangeState describes how a single path changed between two tree snapshots.
const (
	ChangeAdded    = "added"
	ChangeRemoved  = "removed"
	ChangeModified = "modified"
)

// Change is one entry of a commit's name-status diff versus its first parent,
// mirroring `git diff --name-status` output (A / D / M).
type Change struct {
	Path  string `json:"path"`
	State string `json:"state"`
}

// Changes reports the paths a commit touched relative to its first parent.
//
// A commit with no parents (a root commit) reports every tracked path as added.
// The walk only descends into the first parent, which is enough to describe the
// delta a single commit introduces on top of its immediate predecessor.
func (r *Repo) Changes(oid string) ([]Change, error) {
	c, err := r.ReadCommit(oid)
	if err != nil {
		return nil, err
	}
	cur, err := r.FlattenMap(c.Tree)
	if err != nil {
		return nil, err
	}
	if len(c.Parents) == 0 {
		out := make([]Change, 0, len(cur))
		for p := range cur {
			out = append(out, Change{Path: p, State: ChangeAdded})
		}
		sortChanges(out)
		return out, nil
	}
	parent, err := r.ReadCommit(c.Parents[0])
	if err != nil {
		return nil, err
	}
	prev, err := r.FlattenMap(parent.Tree)
	if err != nil {
		return nil, err
	}
	// Index the parent entries by pointer so a missing key reads as a nil
	// sentinel rather than collapsing absent and zero-value entries.
	prevPtr := make(map[string]*FlatEntry, len(prev))
	for _, e := range prev {
		e := e
		prevPtr[e.Path] = &e
	}
	out := make([]Change, 0, len(cur)+len(prev))
	for p, curE := range cur {
		prevE, ok := prevPtr[p]
		switch {
		case !ok:
			out = append(out, Change{Path: p, State: ChangeAdded})
		case prevE.OID != curE.OID:
			out = append(out, Change{Path: p, State: ChangeModified})
		}
	}
	for p, prevE := range prevPtr {
		if _, ok := cur[p]; !ok {
			_ = prevE
			out = append(out, Change{Path: p, State: ChangeRemoved})
		}
	}
	sortChanges(out)
	return out, nil
}

func sortChanges(out []Change) {
	sort.Slice(out, func(i, j int) bool {
		return out[i].Path < out[j].Path
	})
}
