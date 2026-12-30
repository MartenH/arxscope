module arxml

// A diff compares two models element by element, by AUTOSAR path: an identifiable element is
// added, removed, or changed in its own content (its facts, nested identifiables excluded,
// since those are compared under their own paths). Order, indentation and file boundaries do
// not count: moving an element to another file, or reordering ECUC values, is no change.
pub enum ChangeKind {
	added
	removed
	changed
}

pub struct FactChange {
pub:
	key string
	old ?string // none: the fact is new
	new ?string // none: the fact is gone
}

pub struct ElementChange {
pub:
	path    string
	kind    ChangeKind
	a       Ref // the element in the first model (removed, changed)
	b       Ref // ... in the second (added, changed)
	tag     string
	old_tag string // changed: the element name in the first model, when it differs
	facts   []FactChange
	below   int // added/removed: identifiable elements inside it, not listed on their own
	// changed: keyed items (item_of) only the second model has, and only the first: the facts
	// under these are a whole item added or removed, not a field of one that both have
	items_added   []string
	items_removed []string
}

// item_of is the keyed item a fact belongs to: its key up to the end of the last `[...]` or
// `{...}` segment (with a `#n` after it), e.g. PARAMETER-VALUES/ECUC-NUMERICAL-PARAM-VALUE[X]
// for .../VALUE and for ...[X]@UUID; '' when the key has no keyed segment.
pub fn item_of(key string) string {
	mut b := -1
	for i, c in key {
		if c == `]` || c == `}` {
			b = i
		}
	}
	if b < 0 {
		return ''
	}
	mut e := b + 1
	for e < key.len && key[e] != `/` && key[e] != `@` {
		e++
	}
	return key[..e]
}

fn item_set(facts []Fact) map[string]bool {
	mut out := map[string]bool{}
	for f in facts {
		it := item_of(f.key)
		if it != '' {
			out[it] = true
		}
	}
	return out
}

pub struct DiffOptions {
pub:
	ignore_attrs []string // e.g. UUID, which tools regenerate
	ignore_elems []string // e.g. ADMIN-DATA
	all          bool     // list elements inside an added or removed one too
	// compare references by their target's last path segment (FactOptions.ref_names): two
	// copies of an interface in different packages point at their own copies of the types
	ref_names bool
}

// identifiable_paths is every identifiable element of m by path, with every fragment of a path
// that occurs more than once (an AR-PACKAGE split across files) in load order.
pub fn (m &Model) identifiable_paths() map[string][]Ref {
	mut out := map[string][]Ref{}
	for di in 0 .. m.docs.len {
		ids, _ := m.identifiables_of(u32(di))
		d := m.docs[di]
		mut paths := []string{len: ids.len}
		for k, e in ids {
			parent := if e.parent >= 0 { paths[e.parent] } else { '' }
			p, n := sn_span(d, e.sn)
			path := '${parent}/${unsafe { tos(p, n) }}'
			paths[k] = path
			out[path] << Ref{
				doc:  u32(di)
				node: e.node
			}
		}
	}
	return out
}

// diff lists what changed from a to b, sorted by path.
pub fn diff(a &Model, b &Model, opt DiffOptions) []ElementChange {
	return diff_paths(a.identifiable_paths(), b.identifiable_paths(), a, b, opt)
}

// diff_elements lists what changed from element a to element b of one model (two copies of
// an interface, say, at different paths): both subtrees by path relative to their root ('' for
// the root itself), compared as diff compares two models.
pub fn (m &Model) diff_elements(a Ref, b Ref, opt DiffOptions) []ElementChange {
	return diff_paths(m.subtree_paths(a), m.subtree_paths(b), m, m, opt)
}

// subtree_paths is r and the identifiable elements below it, in every fragment of r, by path
// relative to r.
fn (m &Model) subtree_paths(r Ref) map[string][]Ref {
	mut out := map[string][]Ref{}
	for f in m.fragments_of(r) {
		out[''] << f
		m.add_subtree(f, '', mut out)
	}
	return out
}

fn (m &Model) add_subtree(r Ref, rel string, mut out map[string][]Ref) {
	for c in m.identifiables_under(r) {
		p := '${rel}/${m.short_name(c)}'
		out[p] << c
		m.add_subtree(c, p, mut out)
	}
}

fn diff_paths(pa map[string][]Ref, pb map[string][]Ref, a &Model, b &Model, opt DiffOptions) []ElementChange {
	fopt := FactOptions{
		ignore_attrs: opt.ignore_attrs
		ignore_elems: opt.ignore_elems
		ref_names:    opt.ref_names
	}
	mut out := []ElementChange{}
	out << one_sided(pa, pb, a, .removed, opt.all)
	out << one_sided(pb, pa, b, .added, opt.all)
	for p, fa in pa {
		fb := pb[p] or { continue }
		ra := fa[0]
		rb := fb[0]
		ta := a.doc(ra).name(ra.node)
		tb := b.doc(rb).name(rb.node)
		facts_a := a.merged_facts(fa, fopt)
		facts_b := b.merged_facts(fb, fopt)
		facts := compare_facts(facts_a, facts_b)
		if ta != tb || facts.len > 0 {
			items_a := item_set(facts_a)
			items_b := item_set(facts_b)
			out << ElementChange{
				path:          p
				kind:          .changed
				a:             ra
				b:             rb
				tag:           tb
				old_tag:       if ta != tb { ta } else { '' }
				facts:         facts
				items_added:   items_b.keys().filter(it !in items_a)
				items_removed: items_a.keys().filter(it !in items_b)
			}
		}
	}
	out.sort_with_compare(fn (x &ElementChange, y &ElementChange) int {
		return if x.path < y.path {
			-1
		} else if x.path > y.path {
			1
		} else {
			0
		}
	})
	return out
}

// one_sided lists the paths of `have` that `other` lacks: added or removed elements. Unless
// `all`, an element inside another such element is counted in that one's `below` instead.
fn one_sided(have map[string][]Ref, other map[string][]Ref, m &Model, kind ChangeKind, all bool) []ElementChange {
	mut only := map[string]bool{}
	for p, _ in have {
		if p !in other {
			only[p] = true
		}
	}
	mut below := map[string]int{}
	mut out := []ElementChange{}
	for p, _ in only {
		mut top := p
		for {
			parent := top.all_before_last('/')
			if parent == '' || parent !in only {
				break
			}
			top = parent
		}
		if top != p && !all {
			below[top]++
		}
	}
	for p, _ in only {
		parent := p.all_before_last('/')
		if !all && parent != '' && parent in only {
			continue
		}
		r := have[p][0]
		out << ElementChange{
			path:  p
			kind:  kind
			a:     if kind == .removed { r } else { Ref{} }
			b:     if kind == .added { r } else { Ref{} }
			tag:   m.doc(r).name(r.node)
			below: below[p]
		}
	}
	return out
}

// merged_facts is the facts of all fragments of one path. A key whose fragments disagree holds
// their values sorted and joined with ` | `.
fn (m &Model) merged_facts(rs []Ref, opt FactOptions) []Fact {
	if rs.len == 1 {
		return m.facts(rs[0], opt)
	}
	mut vals := map[string][]string{}
	mut order := []string{}
	for r in rs {
		for f in m.facts(r, opt) {
			if f.key !in vals {
				order << f.key
			}
			if f.value !in vals[f.key] {
				vals[f.key] << f.value
			}
		}
	}
	return order.map(Fact{
		key:   it
		value: vals[it].sorted().join(' | ')
	})
}

// compare_facts lists the facts that differ, in b's order with a's leftovers after.
fn compare_facts(fa []Fact, fb []Fact) []FactChange {
	mut ma := map[string]string{}
	for f in fa {
		ma[f.key] = f.value
	}
	mut mb := map[string]bool{}
	mut out := []FactChange{}
	for f in fb {
		mb[f.key] = true
		if old := ma[f.key] {
			if old != f.value {
				out << FactChange{
					key: f.key
					old: old
					new: f.value
				}
			}
		} else {
			out << FactChange{
				key: f.key
				new: f.value
			}
		}
	}
	for f in fa {
		if f.key !in mb {
			out << FactChange{
				key: f.key
				old: f.value
			}
		}
	}
	return out
}
