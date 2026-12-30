module arxml

import flatxml

// Facts describe an element's content as `key = value` lines, where the key is the path of
// element names from the element down to a leaf (or `@attribute`), so two elements compare by
// content regardless of order, indentation or which file they are in. A child is keyed by
// what identifies it among its siblings:
//
//   ELEMENTS/X[name]               an identifiable child, by SHORT-NAME
//   VALUES/ECUC-...-VALUE[Def]     an ECUC value, by the last segment of its DEFINITION-REF,
//   ...-VALUE[Def=/Cfg/A]          and by its value when several share that definition (the
//                                  values of a multi-valued parameter or reference are a set)
//   ...-CONDITIONAL{1a2b3c4d}      a list item (see is_list_item), by a signature of its
//                                  content: lists are sets, so reordering one is no change
//   ADMIN-DATA                     anything else, by name; `#2` for a second that is the same
//
// An element with mixed content is one leaf holding all its text. merge.v matches children
// the same way, so `diff <inputs> <merged>` compares like with like.
pub struct FactOptions {
pub:
	// include identifiable descendants; diff compares those under their own paths instead
	nested bool
	// compare references by their target's last path segment: two SWCs' own copies of an
	// interface point at their own copies of the types, which differ only by package
	ref_names bool
	// attributes and elements (with everything below them) to leave out
	ignore_attrs []string
	ignore_elems []string
	// key a list item that is alone among its siblings (the usual single *-CONDITIONAL) by its
	// name, not by a hash of its content, so a difference inside it shows field by field
	lone_items_plain bool
}

pub struct Fact {
pub:
	key   string
	value string
}

// facts lists the content of r in document order, starting with r's own attributes (`@UUID`).
pub fn (m &Model) facts(r Ref, opt FactOptions) []Fact {
	mut out := []Fact{}
	m.add_attr_facts(r, '', opt, mut out)
	m.add_facts(r, '', opt, mut out)
	return out
}

// fact_map is facts keyed by key. Keys are unique: a key that would repeat gets a `#n`.
pub fn (m &Model) fact_map(r Ref, opt FactOptions) map[string]string {
	mut out := map[string]string{}
	for f in m.facts(r, opt) {
		out[f.key] = f.value
	}
	return out
}

// is_list_item reports whether a child named `name` of an element named `parent` is an item of
// a list, which AUTOSAR tools treat as a set: a *-CONDITIONAL wrapper (a list entry that may
// carry a variation point), the item of a plural container (DOC-REVISIONS/DOC-REVISION), or an
// element repeated among its siblings. Identifiable children and ECUC values have keys of their
// own and are never list items here.
fn is_list_item(parent string, name string, repeated bool) bool {
	return repeated || name.ends_with('-CONDITIONAL') || parent == '${name}S'
}

fn join_key(prefix string, key string) string {
	if prefix == '' {
		return key
	}
	if key == '' {
		return prefix
	}
	return if key.starts_with('@') { prefix + key } else { '${prefix}/${key}' }
}

fn (m &Model) add_attr_facts(r Ref, key string, opt FactOptions, mut out []Fact) {
	d := m.docs[r.doc]
	lo, hi := d.attr_range(r.node)
	for a := lo; a < hi; a++ {
		an := d.attr_name(a)
		if an !in opt.ignore_attrs {
			out << Fact{
				key:   '${key}@${an}'
				value: d.attr_value(a)
			}
		}
	}
}

// child_facts is a child's content relative to itself: `@attr`, '' for its own text, and
// paths below it.
fn (m &Model) child_facts(cr Ref, opt FactOptions) []Fact {
	mut out := []Fact{}
	m.add_attr_facts(cr, '', opt, mut out)
	d := m.docs[cr.doc]
	if d.first_child(cr.node) == flatxml.no_node || d.has_text_children(cr.node) {
		mut v := d.text_content(cr.node).trim_space()
		if opt.ref_names && m.is_reference(cr) {
			v = v.all_after_last('/')
		}
		out << Fact{
			key:   ''
			value: v
		}
	} else {
		m.add_facts(cr, '', opt, mut out)
	}
	return out
}

// signature is a short hash of facts, independent of their order.
fn signature(facts []Fact) string {
	mut lines := facts.map('${it.key}=${it.value}')
	lines.sort()
	all := lines.join('\n')
	h := fnv_extend(fnv_offset, all.str, all.len)
	return '${u32(h ^ (h >> 32)):08x}'
}

fn (m &Model) add_facts(r Ref, prefix string, opt FactOptions, mut out []Fact) {
	d := m.docs[r.doc]
	sn := m.names[r.doc].short_name
	parent := d.name(r.node)
	// the children that count; how often each name occurs, and each ECUC definition
	mut kids := []Ref{}
	mut defs := []string{} // per kid: the ECUC definition's last segment, or ''
	mut count := map[string]int{}
	mut c := d.first_child(r.node)
	for c != flatxml.no_node {
		cr := Ref{
			doc:  r.doc
			node: c
		}
		c = d.next_sibling(c)
		if !d.is_element(cr.node) || d.tag[cr.node] == sn {
			continue
		}
		name := d.name(cr.node)
		if name in opt.ignore_elems || (!opt.nested && m.is_identifiable(cr)) {
			continue
		}
		mut def_name := ''
		if !m.is_identifiable(cr) {
			if def := m.child(cr, 'DEFINITION-REF') {
				def_name = d.text(def.node).trim_space().all_after_last('/')
				count['${name}[${def_name}]']++
			}
		}
		kids << cr
		defs << def_name
		count[name]++
	}
	mut seen := map[string]int{}
	for k, cr in kids {
		name := d.name(cr.node)
		mut seg := name
		mut body := []Fact{}
		mut have_body := false
		if m.is_identifiable(cr) {
			seg += '[${m.short_name(cr)}]'
		} else if defs[k] != '' {
			seg += '[${defs[k]}'
			if count['${name}[${defs[k]}]'] > 1 {
				if v := m.ecuc_value(cr, opt) {
					seg += '=${v}'
				}
			}
			seg += ']'
		} else if is_list_item(parent, name, count[name] > 1)
			&& !(opt.lone_items_plain && count[name] == 1) {
			body = m.child_facts(cr, opt)
			have_body = true
			// a plain value is its own name; anything with structure, a hash of it
			ident := if body.len == 1 && body[0].key == '' {
				body[0].value
			} else {
				signature(body)
			}
			seg += '{${ident}}'
		}
		seen[seg]++
		if seen[seg] > 1 {
			seg += '#${seen[seg]}'
		}
		key := join_key(prefix, seg)
		if !have_body {
			body = m.child_facts(cr, opt)
		}
		for f in body {
			out << Fact{
				key:   join_key(key, f.key)
				value: f.value
			}
		}
	}
}

// ecuc_value is the text of r's VALUE or VALUE-REF child: what tells apart the values of a
// multi-valued ECUC parameter or reference.
fn (m &Model) ecuc_value(r Ref, opt FactOptions) ?string {
	for name in ['VALUE', 'VALUE-REF'] {
		if v := m.child(r, name) {
			t := m.docs[r.doc].text_content(v.node).trim_space()
			return if opt.ref_names && name == 'VALUE-REF' { t.all_after_last('/') } else { t }
		}
	}
	return none
}
