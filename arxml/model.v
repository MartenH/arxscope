// arxml — AUTOSAR paths and references over flatxml documents.
//
// An AUTOSAR element is identifiable when it has a SHORT-NAME, and its path is the SHORT-NAMEs
// of its identifiable ancestors and itself: /Pkg/Sub/Name. An element without one (ELEMENTS,
// CONTAINERS, ...) is not on the path. A reference is a `*-REF` (or `*-TREF`) element with a
// DEST attribute whose text is a path.
//
// A Model holds any number of documents and one path index over all of them, so a reference in
// one file resolves to an element in another. An element may be split across files (an
// AR-PACKAGE usually is; the AUTOSAR schema allows it for many others, such as a composition
// whose connectors live in a file of their own): the index holds a path's first fragment in
// load order, which `find` answers, and a side table its later ones, which `find_all` adds. The index keeps no path strings: a slot is the 64-bit FNV-1a hash of the path and
// the (document, node) it names, 16 bytes. The hash of /A/B extends the hash of /A by `/B`,
// so building the index is one forward walk per document. A hit is confirmed by comparing the
// path against the element's SHORT-NAME chain, so a hash collision costs a comparison, never a
// wrong answer.
//
// SHORT-NAME is the first child of every identifiable element in the AUTOSAR schema, and the
// index relies on that: an element is identifiable when its first child node is a SHORT-NAME.
// A SHORT-NAME anywhere else is not indexed, and `Model.misplaced_short_names` counts them
// rather than dropping them in silence.
module arxml

import flatxml

// Ref names an element in a Model: a document and a node in it.
pub struct Ref {
pub:
	doc  u32
	node u32
}

pub fn (r Ref) str() string {
	return '${r.doc}:${r.node}'
}

// DocNames are the name ids one document uses for the elements this module looks for.
struct DocNames {
	short_name u32 // SHORT-NAME, or no_id when the document has none
	ar_package u32
	dest       u32
	base       u32
	uuid       u32
	is_ref     []bool // name id -> the name ends in -REF or -TREF
}

const no_id = u32(0xFFFF_FFFF)

@[heap]
pub struct Model {
pub mut:
	docs []&flatxml.Doc
	// identifiable elements whose path an earlier one (in load order) already has: the later
	// fragments of an element split across files, or duplicates. AR-PACKAGEs are not listed.
	fragments             []Ref
	misplaced_short_names int
mut:
	names []DocNames
	keys  []u64 // path hash, 0 for an empty slot
	vals  []u64 // doc << 32 | node
	shift u64   // 64 - log2(keys.len)
	count int   // slots in use: one per path
	paths int   // distinct paths
	// the later fragments of a path, keyed by its first fragment (doc << 32 | node), in load
	// order; kept out of the hash table so a path in hundreds of files is not a probe cluster
	later map[u64][]Ref
	// every later fragment (or duplicate), packed: is_later_fragment asks this instead of
	// finding the element's path again
	later_set map[u64]bool
	// paths built so far: per document (allocated on its first path), node -> 1 + its index in
	// path_tab, 0 when not built. The checks ask for the same paths over and over.
	path_at  [][]u32
	path_tab []string
}

pub fn Model.new() Model {
	return Model{
		keys:  []u64{len: 1024}
		vals:  []u64{len: 1024}
		shift: 64 - 10
	}
}

// free releases every document (unmapping its file) and the index. Strings taken from the
// model without a clone() point into the documents and must not be used afterwards.
pub fn (mut m Model) free() {
	for mut d in m.docs {
		d.free()
	}
	unsafe {
		m.docs.free()
		m.names.free()
		m.keys.free()
		m.vals.free()
		m.fragments.free()
		m.later.free()
		m.later_set.free()
		m.path_at.free()
		m.path_tab.free()
	}
	m.count = 0
	m.paths = 0
}

// load parses the file at path and adds it to the model.
pub fn (mut m Model) load(path string) !u32 {
	d := flatxml.parse_file(path)!
	return m.add(d)
}

// add indexes a parsed document and returns its number in the model.
pub fn (mut m Model) add(d &flatxml.Doc) u32 {
	di := u32(m.docs.len)
	m.docs << d
	m.names << doc_names(d)
	m.index_doc(di)
	return di
}

fn doc_names(d &flatxml.Doc) DocNames {
	mut is_ref := []bool{len: d.tab.len()}
	for id in 0 .. d.tab.len() {
		name := d.tab.name(u32(id))
		is_ref[id] = name.ends_with('-REF') || name.ends_with('-TREF')
	}
	return DocNames{
		short_name: d.name_id('SHORT-NAME') or { no_id }
		ar_package: d.name_id('AR-PACKAGE') or { no_id }
		dest:       d.name_id('DEST') or { no_id }
		base:       d.name_id('BASE') or { no_id }
		uuid:       d.name_id('UUID') or { no_id }
		is_ref:     is_ref
	}
}

// identifiable_count is how many distinct paths the index holds.
pub fn (m &Model) identifiable_count() int {
	return m.paths
}

// index_bytes is the memory the path index uses.
pub fn (m &Model) index_bytes() i64 {
	return i64(m.keys.len) * 16
}

pub fn (m &Model) doc(r Ref) &flatxml.Doc {
	return m.docs[r.doc]
}

// --- paths ---------------------------------------------------------------------------------

const fnv_offset = u64(0xcbf2_9ce4_8422_2325)
const fnv_prime = u64(0x0000_0100_0000_01b3)

@[inline]
fn fnv_extend(h u64, p &u8, len int) u64 {
	mut x := h
	for k in 0 .. len {
		x = (x ^ u64(unsafe { p[k] })) * fnv_prime
	}
	return x
}

@[inline]
fn fnv_slash(h u64) u64 {
	return (h ^ u64(`/`)) * fnv_prime
}

// IdNode is an identifiable element of one document, with the position in the same list of its
// nearest identifiable ancestor (-1 for none) and its SHORT-NAME node.
struct IdNode {
	node   u32
	parent int
	sn     u32
}

struct OpenId {
	end u32 // the identifiable element's subtree ends here
	idx int // ... and this is its position in the list
}

// identifiables_of lists document di's identifiable elements in document order: the one walk
// that decides which elements are identifiable, for the index and for diff. It also counts the
// SHORT-NAMEs that are not a first child, and so name nothing.
@[direct_array_access]
fn (m &Model) identifiables_of(di u32) ([]IdNode, int) {
	d := m.docs[di]
	sn := m.names[di].short_name
	mut out := []IdNode{}
	if sn == no_id {
		return out, 0
	}
	mut misplaced := 0
	mut open := []OpenId{cap: 64}
	n := u32(d.tag.len)
	for j := u32(2); j < n; j++ {
		if d.tag[j] != sn {
			continue
		}
		i := d.parent[j]
		if j != i + 1 {
			misplaced++
			continue
		}
		for open.len > 0 && open.last().end <= i {
			open.pop()
		}
		out << IdNode{
			node:   i
			parent: if open.len > 0 { open.last().idx } else { -1 }
			sn:     j
		}
		open << OpenId{
			end: d.end[i]
			idx: out.len - 1
		}
	}
	return out, misplaced
}

// sn_span is the text of SHORT-NAME node j without surrounding whitespace.
// trimmed is s without surrounding whitespace, as trim_space has it, but a view of s, not a copy.
@[inline]
fn trimmed(s string) string {
	mut lo := 0
	mut hi := s.len
	for lo < hi && trim_space_byte(s[lo]) {
		lo++
	}
	for hi > lo && trim_space_byte(s[hi - 1]) {
		hi--
	}
	return if lo == 0 && hi == s.len { s } else { unsafe { tos(s.str + lo, hi - lo) } }
}

// trim_space_byte is a byte trim_space strips: space, \t \n \v \f \r.
@[inline]
fn trim_space_byte(c u8) bool {
	return c == ` ` || (c >= `\t` && c <= `\r`)
}

fn sn_span(d &flatxml.Doc, j u32) (&u8, int) {
	mut p := unsafe { d.src + d.text_off[j] }
	mut n := int(d.text_len[j])
	for n > 0 && is_space(unsafe { p[0] }) {
		p = unsafe { p + 1 }
		n--
	}
	for n > 0 && is_space(unsafe { p[n - 1] }) {
		n--
	}
	return p, n
}

@[inline]
fn is_space(c u8) bool {
	return c == ` ` || c == `\n` || c == `\t` || c == `\r`
}

// index_doc hashes every identifiable path of document di, each extending its parent's hash.
fn (mut m Model) index_doc(di u32) {
	ids, misplaced := m.identifiables_of(di)
	m.misplaced_short_names += misplaced
	d := m.docs[di]
	pkg := m.names[di].ar_package
	mut hashes := []u64{len: ids.len}
	for k, e in ids {
		parent_hash := if e.parent >= 0 { hashes[e.parent] } else { fnv_offset }
		p, n := sn_span(d, e.sn)
		h := fnv_extend(fnv_slash(parent_hash), p, n)
		hashes[k] = h
		r := Ref{
			doc:  di
			node: e.node
		}
		if first := m.find_hashed(h, r) {
			// a later fragment of the same path
			m.later[pack(first)] << r
			m.later_set[pack(r)] = true
			if !(d.tag[e.node] == pkg && m.docs[first.doc].name(first.node) == 'AR-PACKAGE') {
				m.fragments << r
			}
		} else {
			m.paths++
			m.insert(h, r)
		}
	}
}

@[inline]
fn pack(r Ref) u64 {
	return (u64(r.doc) << 32) | u64(r.node)
}

@[inline]
fn (m &Model) slot(h u64) u64 {
	// Fibonacci hashing: the high bits of the product, which every bit of h feeds
	return (h * 0x9E37_79B9_7F4A_7C15) >> m.shift
}

@[inline]
fn key_of(h u64) u64 {
	return if h == 0 { u64(1) } else { h }
}

fn (mut m Model) insert(h u64, r Ref) {
	if (m.count + 1) * 2 > m.keys.len {
		m.grow()
	}
	k := key_of(h)
	mask := u64(m.keys.len - 1)
	mut s := m.slot(k)
	for m.keys[s] != 0 {
		s = (s + 1) & mask
	}
	m.keys[s] = k
	m.vals[s] = pack(r)
	m.count++
}

fn (mut m Model) grow() {
	old_keys := m.keys
	old_vals := m.vals
	m.keys = []u64{len: old_keys.len * 2}
	m.vals = []u64{len: old_keys.len * 2}
	m.shift--
	mask := u64(m.keys.len - 1)
	for i, k in old_keys {
		if k == 0 {
			continue
		}
		mut s := m.slot(k)
		for m.keys[s] != 0 {
			s = (s + 1) & mask
		}
		m.keys[s] = k
		m.vals[s] = old_vals[i]
	}
}

// find_hashed is the indexed element with the same path as r, which hashes to h.
fn (m &Model) find_hashed(h u64, r Ref) ?Ref {
	k := key_of(h)
	mask := u64(m.keys.len - 1)
	mut s := m.slot(k)
	for m.keys[s] != 0 {
		if m.keys[s] == k {
			c := unpack(m.vals[s])
			if m.same_path(c, r) {
				return c
			}
		}
		s = (s + 1) & mask
	}
	return none
}

@[inline]
fn unpack(v u64) Ref {
	return Ref{
		doc:  u32(v >> 32)
		node: u32(v)
	}
}

// find is the element at an absolute path such as /AUTOSAR/EcucDefs/ComM: of an element split
// across files, the first fragment in load order.
pub fn (m &Model) find(path string) ?Ref {
	if path.len < 2 || path[0] != `/` {
		return none
	}
	k := key_of(fnv_extend(fnv_offset, path.str, path.len))
	mask := u64(m.keys.len - 1)
	mut s := m.slot(k)
	for m.keys[s] != 0 {
		if m.keys[s] == k {
			c := unpack(m.vals[s])
			if m.has_path(c, path) {
				return c
			}
		}
		s = (s + 1) & mask
	}
	return none
}

// find_all is every fragment at an absolute path, in load order.
pub fn (m &Model) find_all(path string) []Ref {
	first := m.find(path) or { return []Ref{} }
	return m.with_later(first)
}

fn (m &Model) with_later(first Ref) []Ref {
	mut out := [first]
	if more := m.later[pack(first)] {
		out << more
	}
	return out
}

// fragments_of is every fragment of r's path, r included, in load order.
pub fn (m &Model) fragments_of(r Ref) []Ref {
	if !m.is_identifiable(r) {
		return [r]
	}
	return m.find_all(m.path(r))
}

// is_later_fragment reports whether r's path has an earlier fragment in load order.
pub fn (m &Model) is_later_fragment(r Ref) bool {
	return pack(r) in m.later_set
}

// short_name_node is the SHORT-NAME child of r, or no_node when r is not identifiable.
@[inline]
fn (m &Model) short_name_node(r Ref) u32 {
	d := m.docs[r.doc]
	j := r.node + 1
	if int(j) < d.tag.len && d.parent[j] == r.node && d.tag[j] == m.names[r.doc].short_name {
		return j
	}
	return flatxml.no_node
}

pub fn (m &Model) is_identifiable(r Ref) bool {
	return m.short_name_node(r) != flatxml.no_node
}

// short_name is r's SHORT-NAME without surrounding whitespace, or '' when it has none.
// Zero-copy.
pub fn (m &Model) short_name(r Ref) string {
	j := m.short_name_node(r)
	if j == flatxml.no_node {
		return ''
	}
	p, n := sn_span(m.docs[r.doc], j)
	return unsafe { tos(p, n) }
}

// parent_identifiable is the nearest identifiable ancestor of r.
pub fn (m &Model) parent_identifiable(r Ref) ?Ref {
	p := m.parent_node(r)
	if p == flatxml.no_node {
		return none
	}
	return Ref{
		doc:  r.doc
		node: p
	}
}

// parent_node is the node of r's nearest identifiable ancestor, or no_node. (The root element,
// node 1, counts too, as in identifiables_of: AUTOSAR's has no SHORT-NAME, other roots may.)
fn (m &Model) parent_node(r Ref) u32 {
	d := m.docs[r.doc]
	mut i := d.parent[r.node]
	for i > 0 {
		if m.is_identifiable(Ref{ doc: r.doc, node: i }) {
			return i
		}
		i = d.parent[i]
	}
	return flatxml.no_node
}

// path is r's absolute path, or '' when r is not identifiable. Built once per element, from its
// parent's: the model is read by one thread at a time, so the cache is filled here.
pub fn (m &Model) path(r Ref) string {
	if !m.is_identifiable(r) {
		return ''
	}
	return unsafe { (&Model(m)).cached_path(r) }
}

fn (mut m Model) cached_path(r Ref) string {
	for m.path_at.len < m.docs.len {
		m.path_at << []u32{}
	}
	if m.path_at[r.doc].len == 0 {
		m.path_at[r.doc] = []u32{len: m.docs[r.doc].len()}
	}
	k := m.path_at[r.doc][r.node]
	if k != 0 {
		return m.path_tab[k - 1]
	}
	up := if p := m.parent_identifiable(r) { m.cached_path(p) } else { '' }
	s := up + '/' + m.short_name(r)
	m.path_tab << s
	m.path_at[r.doc][r.node] = u32(m.path_tab.len)
	return s
}

// has_path compares path with r's SHORT-NAME chain from the end, without building r's path.
fn (m &Model) has_path(r Ref, path string) bool {
	mut end := path.len
	mut cur := r
	for {
		name := m.short_name(cur)
		start := end - name.len
		if start < 1 || path[start - 1] != `/`
			|| unsafe { C.memcmp(path.str + start, name.str, name.len) } != 0 {
			return false
		}
		end = start - 1
		p := m.parent_node(cur)
		if p == flatxml.no_node || end == 0 {
			return p == flatxml.no_node && end == 0
		}
		cur = Ref{
			doc:  cur.doc
			node: p
		}
	}
	return false
}

// same_path compares the SHORT-NAME chains of a and b.
fn (m &Model) same_path(a Ref, b Ref) bool {
	mut x := a
	mut y := b
	for {
		if m.short_name(x) != m.short_name(y) {
			return false
		}
		px := m.parent_node(x)
		py := m.parent_node(y)
		if px == flatxml.no_node || py == flatxml.no_node {
			return px == py
		}
		x = Ref{
			doc:  x.doc
			node: px
		}
		y = Ref{
			doc:  y.doc
			node: py
		}
	}
	return false
}

// --- references ----------------------------------------------------------------------------

pub enum RefStatus {
	resolved
	not_found // an absolute path the model does not have
	relative  // a relative path (resolved through REFERENCE-BASEs, which this does not read)
	empty
}

// is_reference reports whether node i of document di is a reference: a *-REF or *-TREF
// element with a DEST attribute.
pub fn (m &Model) is_reference(r Ref) bool {
	d := m.docs[r.doc]
	names := m.names[r.doc]
	t := d.tag[r.node]
	if t <= flatxml.doc_tag || !names.is_ref[t] || names.dest == no_id {
		return false
	}
	lo, hi := d.attr_range(r.node)
	for a := lo; a < hi; a++ {
		if d.attr_tag[a] == names.dest {
			return true
		}
	}
	return false
}

// references lists the reference elements of document di, in document order.
@[direct_array_access]
pub fn (m &Model) references(di u32) []Ref {
	d := m.docs[di]
	names := m.names[di]
	mut out := []Ref{}
	if names.dest == no_id {
		return out
	}
	for i in 2 .. d.tag.len {
		t := d.tag[i]
		if t > flatxml.doc_tag && names.is_ref[t] && m.is_reference(Ref{ doc: di, node: u32(i) }) {
			out << Ref{ doc: di, node: u32(i) }
		}
	}
	return out
}

// lookup follows the reference element r: its target and how that went.
pub fn (m &Model) lookup(r Ref) (Ref, RefStatus) {
	target := trimmed(m.docs[r.doc].text(r.node)) // a view: trim_space would copy it
	if target.len == 0 {
		return r, .empty
	}
	if target[0] != `/` {
		return r, .relative
	}
	if t := m.find(target) {
		return t, .resolved
	}
	return r, .not_found
}

// resolve is lookup with the failure explained.
pub fn (m &Model) resolve(r Ref) !Ref {
	t, status := m.lookup(r)
	if status == .resolved {
		return t
	}
	d := m.docs[r.doc]
	target := d.text(r.node).trim_space()
	if status == .empty {
		return error('${m.pos(r)}: ${d.name(r.node)} is empty')
	}
	if status == .relative {
		base := d.attr(r.node, 'BASE') or { '' }
		via := if base == '' { 'the default reference base' } else { 'BASE="${base}"' }
		return error('${m.pos(r)}: ${d.name(r.node)} -> ${target} is relative (${via}); REFERENCE-BASES are not read')
	}
	return error('${m.pos(r)}: ${d.name(r.node)} -> ${target} not found')
}

// dest is the DEST attribute of a reference element.
pub fn (m &Model) dest(r Ref) string {
	d := m.docs[r.doc]
	return d.attr_by_id(r.node, m.names[r.doc].dest) or { '' }
}

// pos is `file:line:col` of r.
pub fn (m &Model) pos(r Ref) string {
	return m.docs[r.doc].pos(r.node)
}

// --- navigation ----------------------------------------------------------------------------

// child is the first child element of r with that name.
pub fn (m &Model) child(r Ref, name string) ?Ref {
	c := m.docs[r.doc].child_named(r.node, name)
	if c == flatxml.no_node {
		return none
	}
	return Ref{ doc: r.doc, node: c }
}

// identifiables_under lists the identifiable elements nearest below r (r's path children),
// looking through containers such as ELEMENTS and SUB-CONTAINERS. Within r's document only:
// a package's content in other files is found by path.
pub fn (m &Model) identifiables_under(r Ref) []Ref {
	d := m.docs[r.doc]
	mut out := []Ref{}
	mut i := r.node + 1
	for i < d.end[r.node] {
		c := Ref{ doc: r.doc, node: i }
		if d.is_element(i) && m.is_identifiable(c) {
			out << c
			i = d.end[i] // its own identifiables are its children, not r's
		} else {
			i++
		}
	}
	return out
}
