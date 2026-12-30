module arxml

import flatxml
import strings

// Merge writes every document of a model as one: the roots are fragments of one root, and
// fragments of the same element merge recursively, as an AUTOSAR tool merges an element split
// across files. Children match by what identifies them:
//
//   an identifiable element    by SHORT-NAME
//   an ECUC value              by its definition, when the definition is loaded and allows one
//                              value (so two values are a conflict); otherwise by content, so
//                              the values of a multi-valued parameter or reference are a set.
//                              Values that differ between fragments of a parameter whose
//                              definition is not loaded are all kept, and reported.
//   a list item (is_list_item) by its content: identical items are written once, different
//                              ones all
//   anything else              by name: a single element, whose values must agree
//
// Where fragments disagree (a different value, attribute, or element kind) the first fragment
// in load order wins and the disagreement is reported. Comments are not carried over. Without
// the schema this cannot know which roles AUTOSAR lets split, so it merges any role.
pub struct MergeOptions {
pub:
	// attributes whose differences are not conflicts: the first value is kept quietly
	ignore_attrs []string
}

pub struct Conflict {
pub:
	// where: the AUTOSAR path of the nearest identifiable element, then the element inside it,
	// e.g. `/T/Implementations/CanNm SW-VERSION`; `(root)` for the root element
	path        string
	what        string // 'value', 'attribute UUID', 'element kind', 'content'
	kept        Ref    // the fragment whose content was written
	other       Ref    // the first fragment that disagreed this way
	kept_value  string
	other_value string
	count       int // fragments that disagreed this way
}

pub struct MergeResult {
pub:
	conflicts []Conflict
	elements  int // elements written
}

struct MergeState {
	opt MergeOptions
mut:
	conflicts []Conflict
	seen      map[string]int // path|what|other value -> index in conflicts
	elements  int
	upper     map[string]Upper // ECUC definition path -> how many values it allows
}

enum Upper {
	one
	many
	unknown // the definition is not loaded
}

// upper_of is how many values the ECUC definition at `def` allows, from its UPPER-MULTIPLICITY
// (1 when absent, as in the AUTOSAR schema) and UPPER-MULTIPLICITY-INFINITE.
fn (m &Model) upper_of(def string, mut st MergeState) Upper {
	if u := st.upper[def] {
		return u
	}
	mut u := Upper.unknown
	if r := m.find(def) {
		u = .one
		if inf := m.child(r, 'UPPER-MULTIPLICITY-INFINITE') {
			if m.doc(inf).text(inf.node).trim_space() == 'true' {
				u = .many
			}
		}
		if up := m.child(r, 'UPPER-MULTIPLICITY') {
			if m.doc(up).text(up.node).trim_space().int() > 1 {
				u = .many
			}
		}
	}
	st.upper[def] = u
	return u
}

// conflict records a disagreement once per place, kind and value, counting repeats.
fn (mut st MergeState) conflict(c Conflict) {
	key := '${c.path}|${c.what}|${c.other_value}'
	if k := st.seen[key] {
		old := st.conflicts[k]
		st.conflicts[k] = Conflict{
			...old
			count: old.count + 1
		}
		return
	}
	st.seen[key] = st.conflicts.len
	st.conflicts << Conflict{
		...c
		count: 1
	}
}

// Where merge_group is: the AUTOSAR path of the nearest identifiable element, and the element
// names from there.
struct Place {
	ident string
	rel   string
}

fn (p Place) str() string {
	ident := if p.ident == '' { '(root)' } else { p.ident }
	return if p.rel == '' { ident } else { '${ident} ${p.rel}' }
}

// merge writes the model as one document to sb.
pub fn (m &Model) merge(opt MergeOptions, mut sb strings.Builder) MergeResult {
	mut st := MergeState{
		opt: opt
	}
	sb.write_string('<?xml version="1.0" encoding="UTF-8"?>\n')
	mut roots := []Ref{}
	for di in 0 .. m.docs.len {
		roots << Ref{
			doc:  u32(di)
			node: 1
		}
	}
	if roots.len > 0 {
		m.merge_group(roots, Place{}, true, 0, mut st, mut sb)
	}
	return MergeResult{
		conflicts: st.conflicts
		elements:  st.elements
	}
}

// merge_group writes the fragments of one element as one. Fragments of another element kind
// than the first are reported and left out.
fn (m &Model) merge_group(group []Ref, parent Place, is_root bool, depth int, mut st MergeState, mut sb strings.Builder) {
	first := group[0]
	tag := m.doc(first).name(first.node)
	mut frags := [first]
	for r in group[1..] {
		other := m.doc(r).name(r.node)
		if other == tag {
			frags << r
		} else {
			st.conflict(Conflict{
				path:        m.place_of(first, parent, is_root).str()
				what:        'element kind'
				kept:        first
				other:       r
				kept_value:  tag
				other_value: other
			})
		}
	}
	if frags.len == 1 {
		m.write_subtree(first, depth, mut st, mut sb)
		return
	}
	place := m.place_of(first, parent, is_root)
	label := place.str()
	st.elements++
	indent := '  '.repeat(depth)
	sb.write_string(indent)
	sb.write_u8(`<`)
	sb.write_string(tag)
	m.merge_attrs(frags, label, mut st, mut sb)

	// content: the first fragment that has any decides its shape (an empty fragment adds
	// nothing). Text, or mixed content, is written as that fragment has it, and a fragment whose
	// text differs, or that has child elements instead, is a conflict. Child elements are merged
	// from every fragment that has them, and a fragment with only text instead is a conflict.
	full := frags.filter(m.has_element_children(it) || m.doc(it).text_len[it.node] != 0
		|| m.doc(it).has_text_children(it.node))
	if full.len == 0 {
		m.write_leaf(first, mut sb)
		return
	}
	shape := full[0]
	if m.is_leafish(shape) {
		kept := m.doc(shape).text_content(shape.node).trim_space()
		for r in full[1..] {
			leaf := m.is_leafish(r)
			other := if leaf { m.doc(r).text_content(r.node).trim_space() } else { '(elements)' }
			if other != kept {
				st.conflict(Conflict{
					path:        label
					what:        if leaf { 'value' } else { 'content' }
					kept:        shape
					other:       r
					kept_value:  kept
					other_value: other
				})
			}
		}
		m.write_leaf(shape, mut sb)
		return
	}
	for r in full[1..] {
		if m.is_leafish(r) {
			st.conflict(Conflict{
				path:        label
				what:        'content'
				kept:        shape
				other:       r
				kept_value:  '(elements)'
				other_value: m.doc(r).text_content(r.node).trim_space()
			})
		}
	}
	frags = full.filter(!m.is_leafish(it))
	sb.write_string('>\n')
	groups := m.child_groups(frags, mut st)
	m.report_unknown_values(groups, place, mut st)
	for g in groups {
		m.merge_group(g, place, false, depth + 1, mut st, mut sb)
	}
	sb.write_string(indent)
	sb.write_string('</${tag}>\n')
}

// write_subtree writes an element only one fragment has, as it is.
fn (m &Model) write_subtree(r Ref, depth int, mut st MergeState, mut sb strings.Builder) {
	d := m.doc(r)
	st.elements++
	indent := '  '.repeat(depth)
	sb.write_string(indent)
	sb.write_u8(`<`)
	sb.write_string(d.name(r.node))
	write_raw_attrs(d, r.node, mut sb)
	if !m.has_element_children(r) || d.has_text_children(r.node) {
		m.write_leaf(r, mut sb)
		return
	}
	sb.write_string('>\n')
	mut c := d.first_child(r.node)
	for c != flatxml.no_node {
		m.write_subtree(Ref{ doc: r.doc, node: c }, depth + 1, mut st, mut sb)
		c = d.next_sibling(c)
	}
	sb.write_string(indent)
	sb.write_string('</${d.name(r.node)}>\n')
}

// child_groups lists the children of all fragments, grouped by merge key, in first-seen order.
// Children of one fragment never share a group: an item written twice in one file stays twice.
fn (m &Model) child_groups(frags []Ref, mut st MergeState) [][]Ref {
	// which element names repeat among the children of any fragment
	mut repeated := map[string]bool{}
	for f in frags {
		d := m.doc(f)
		mut n := map[string]int{}
		mut c := d.first_child(f.node)
		for c != flatxml.no_node {
			if d.is_element(c) {
				name := d.name(c)
				n[name]++
				if n[name] > 1 {
					repeated[name] = true
				}
			}
			c = d.next_sibling(c)
		}
	}
	parent := m.doc(frags[0]).name(frags[0].node)
	mut groups := [][]Ref{}
	mut index := map[string]int{}
	for f in frags {
		d := m.doc(f)
		mut repeat := map[string]int{}
		mut c := d.first_child(f.node)
		for c != flatxml.no_node {
			if d.is_element(c) {
				cr := Ref{
					doc:  f.doc
					node: c
				}
				name := d.name(c)
				// an identifiable child of another kind under the same name still meets its
				// namesake, so the kind conflict is reported
				mut base := ''
				if m.is_identifiable(cr) {
					base = 'id ${m.short_name(cr)}'
				} else if def := m.child(cr, 'DEFINITION-REF') {
					def_path := d.text(def.node).trim_space()
					base = if m.upper_of(def_path, mut st) == .one {
						'one ${name} ${def_path}'
					} else {
						'item ${m.content_key(cr)}'
					}
				} else if is_list_item(parent, name, name in repeated) {
					base = 'item ${m.content_key(cr)}'
				} else {
					base = 'one ${name}'
				}
				repeat[base]++
				group_key := '${base} #${repeat[base]}'
				if k := index[group_key] {
					groups[k] << cr
				} else {
					index[group_key] = groups.len
					groups << [cr]
				}
			}
			c = d.next_sibling(c)
		}
	}
	return groups
}

// report_unknown_values reports ECUC values of one definition that is not loaded, when they
// differ between fragments: all are kept, which is right for a multi-valued parameter and a
// conflict for a single-valued one, and only the definition can tell.
fn (m &Model) report_unknown_values(groups [][]Ref, place Place, mut st MergeState) {
	mut by_def := map[string][]Ref{}
	for g in groups {
		r := g[0]
		def := m.child(r, 'DEFINITION-REF') or { continue }
		if m.is_identifiable(r) {
			continue
		}
		def_path := m.doc(def).text(def.node).trim_space()
		if m.upper_of(def_path, mut st) == .unknown {
			by_def[def_path] << r
		}
	}
	for def_path, items in by_def {
		if items.len < 2 || items.all(it.doc == items[0].doc) {
			continue
		}
		other := items.filter(it.doc != items[0].doc)[0]
		name := m.doc(items[0]).name(items[0].node)
		st.conflict(Conflict{
			path:        '${place} ${name}[${def_path.all_after_last('/')}]'
			what:        'values (definition not loaded, so all are kept)'
			kept:        items[0]
			other:       other
			kept_value:  m.value_text(items[0])
			other_value: m.value_text(other)
		})
	}
}

fn (m &Model) value_text(r Ref) string {
	for name in ['VALUE', 'VALUE-REF'] {
		if v := m.child(r, name) {
			return m.doc(v).text_content(v.node).trim_space()
		}
	}
	return m.doc(r).text_content(r.node).trim_space()
}

// content_key is a list item's identity: its name and a signature of all of its content, as
// facts.v keys list items, so diff and merge agree on which items are the same.
fn (m &Model) content_key(r Ref) string {
	body := m.child_facts(r, FactOptions{
		nested: true
	})
	ident := if body.len == 1 && body[0].key == '' { body[0].value } else { signature(body) }
	return '${m.doc(r).name(r.node)}{${ident}}'
}

// is_leafish reports whether r is written as text: it has no child elements, or mixed content.
fn (m &Model) is_leafish(r Ref) bool {
	return !m.has_element_children(r) || m.doc(r).has_text_children(r.node)
}

fn (m &Model) has_element_children(r Ref) bool {
	d := m.doc(r)
	mut c := d.first_child(r.node)
	for c != flatxml.no_node {
		if d.is_element(c) {
			return true
		}
		c = d.next_sibling(c)
	}
	return false
}

// place_of is where r is, below parent.
fn (m &Model) place_of(r Ref, parent Place, is_root bool) Place {
	if is_root {
		return Place{}
	}
	if m.is_identifiable(r) {
		return Place{
			ident: '${parent.ident}/${m.short_name(r)}'
		}
	}
	name := m.doc(r).name(r.node)
	return Place{
		ident: parent.ident
		rel:   if parent.rel == '' { name } else { '${parent.rel}/${name}' }
	}
}

// merge_attrs writes the attributes of the first fragment, then any the others add, reporting
// values that differ.
fn (m &Model) merge_attrs(frags []Ref, label string, mut st MergeState, mut sb strings.Builder) {
	mut seen := map[string]int{} // attribute name -> index in values
	mut values := []string{}
	mut owners := []Ref{}
	for r in frags {
		d := m.doc(r)
		lo, hi := d.attr_range(r.node)
		for a := lo; a < hi; a++ {
			name := d.attr_name(a)
			value := d.attr_value(a)
			if k := seen[name] {
				if values[k] != value && name !in st.opt.ignore_attrs {
					st.conflict(Conflict{
						path:        label
						what:        'attribute ${name}'
						kept:        owners[k]
						other:       r
						kept_value:  values[k]
						other_value: value
					})
				}
				continue
			}
			seen[name] = values.len
			values << value
			owners << r
			write_raw_attr(d, a, mut sb)
		}
	}
}

fn write_raw_attrs(d &flatxml.Doc, i u32, mut sb strings.Builder) {
	lo, hi := d.attr_range(i)
	for a := lo; a < hi; a++ {
		write_raw_attr(d, a, mut sb)
	}
}

// write_raw_attr writes ` name="value"` with the value as the source has it, in the quote the
// value does not contain.
fn write_raw_attr(d &flatxml.Doc, a u32, mut sb strings.Builder) {
	raw := d.attr_raw(a)
	q := if raw.contains('"') { `'` } else { `"` }
	sb.write_u8(` `)
	sb.write_string(d.attr_name(a))
	sb.write_u8(`=`)
	sb.write_u8(q)
	sb.write_string(raw)
	sb.write_u8(q)
}

// write_leaf finishes a start tag whose attributes are written: the element's own text, or its
// mixed content, as the source has it; `/>` when it has none.
fn (m &Model) write_leaf(r Ref, mut sb strings.Builder) {
	d := m.doc(r)
	if d.first_child(r.node) == flatxml.no_node && d.text_len[r.node] == 0 {
		sb.write_string('/>\n')
		return
	}
	sb.write_u8(`>`)
	write_raw_content(d, r.node, mut sb)
	sb.write_string('</${d.name(r.node)}>\n')
}

// write_raw_content writes what is inside element i, unindented: text from the source spans,
// so entities stay as written, and CDATA as CDATA.
fn write_raw_content(d &flatxml.Doc, i u32, mut sb strings.Builder) {
	if d.text_len[i] != 0 {
		write_raw_text(d, i, mut sb)
		return
	}
	mut c := d.first_child(i)
	for c != flatxml.no_node {
		if d.is_text(c) {
			write_raw_text(d, c, mut sb)
		} else {
			sb.write_u8(`<`)
			sb.write_string(d.name(c))
			write_raw_attrs(d, c, mut sb)
			if d.first_child(c) == flatxml.no_node && d.text_len[c] == 0 {
				sb.write_string('/>')
			} else {
				sb.write_u8(`>`)
				write_raw_content(d, c, mut sb)
				sb.write_string('</${d.name(c)}>')
			}
		}
		c = d.next_sibling(c)
	}
}

fn write_raw_text(d &flatxml.Doc, i u32, mut sb strings.Builder) {
	if d.is_cdata(i) {
		sb.write_string('<![CDATA[')
		sb.write_string(d.text_raw(i))
		sb.write_string(']]>')
	} else {
		sb.write_string(d.text_raw(i))
	}
}
