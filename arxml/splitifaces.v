module arxml

import flatxml

// One interface path defined in several files is one interface. Where the files' copies
// disagree, a tool that merges them by union makes an interface no file says: one copy naming
// an operation's argument `arg` while another says `state` gives an operation with two arguments,
// and code generation fails on it much later, for every client of the interface.
pub struct SplitInterface {
pub:
	path      string
	kind      string
	fragments []Ref
	merged    string // what the merged interface has that some fragment does not
}

// fragment_shape is one fragment's elements and, for operations, argument names and
// directions in order: what that file says, before any merge.
fn (m &Model) fragment_shape(iface Ref, kind string) map[string]string {
	mut out := map[string]string{}
	list := element_lists[kind] or { return out }
	l := m.child(iface, list) or { return out }
	for e in m.identifiables_under(l) {
		if m.parent_identifiable(e) or { Ref{} } != iface {
			continue
		}
		mut sig := ''
		if args := m.child(e, 'ARGUMENTS') {
			sig = m.identifiables_under(args).map('${m.short_name(it)}:${m.child_text(it, 'DIRECTION')}').join(',')
		}
		out[m.short_name(e)] = sig
	}
	return out
}

pub fn (m &Model) check_split_interfaces() []SplitInterface {
	mut out := []SplitInterface{}
	mut seen := map[string]bool{}
	for kind, _ in element_lists {
		for r in m.elements(kind) {
			p := m.path(r)
			if p in seen {
				continue
			}
			seen[p] = true
			frags := m.find_all(p)
			if frags.len < 2 {
				continue
			}
			// a fragment without elements (a stub some file keeps for its references) adds nothing
			shapes := frags.map(m.fragment_shape(it, kind)).filter(it.len > 0)
			if shapes.len < 2 {
				continue
			}
			// what the merge holds: every element of any fragment, an operation's arguments
			// as the union of the fragments' argument names
			mut extra := []string{}
			mut names := map[string]bool{}
			for s in shapes {
				for n, _ in s {
					names[n] = true
				}
			}
			for n, _ in names {
				mut sigs := map[string]bool{}
				mut missing := 0
				for s in shapes {
					if sig := s[n] {
						sigs[sig] = true
					} else {
						missing++
					}
				}
				if missing > 0 {
					extra << '${n} only in ${shapes.len - missing} of ${shapes.len} files'
				}
				if sigs.len > 1 {
					mut args := map[string]bool{}
					for sig, _ in sigs {
						for a in sig.split(',') {
							if a != '' {
								args[a] = true
							}
						}
					}
					mut al := args.keys()
					al.sort()
					extra << '${n}(${al.join(', ')}) merged from ${sigs.keys().join(' | ')}'
				}
			}
			if extra.len > 0 {
				extra.sort()
				out << SplitInterface{
					path:      p
					kind:      kind
					fragments: frags
					merged:    extra.join('; ')
				}
			}
		}
	}
	out.sort(a.path < b.path)
	return out
}

// Other elements than interfaces, defined in several files that disagree. AUTOSAR does not let
// these be split, so which copy counts is up to the tool, and a component written against
// another copy gets that one. Compared as the RTE uses them: C shape and enum literals, scales,
// modes, values, limits; not admin data, descriptions or units.
const split_kinds = ['IMPLEMENTATION-DATA-TYPE', 'APPLICATION-PRIMITIVE-DATA-TYPE',
	'APPLICATION-RECORD-DATA-TYPE', 'APPLICATION-ARRAY-DATA-TYPE', 'COMPU-METHOD', 'DATA-CONSTR',
	'MODE-DECLARATION-GROUP', 'CONSTANT-SPECIFICATION']

fn (m &Model) scales_shape(cm Ref) string {
	mut out := []string{}
	for side in ['COMPU-INTERNAL-TO-PHYS', 'COMPU-PHYS-TO-INTERNAL'] {
		s := m.child(cm, side) or { continue }
		scales := m.child(s, 'COMPU-SCALES') or { continue }
		for sc in m.kids(scales, 'COMPU-SCALE') {
			mut v := m.child_text(sc, 'SYMBOL')
			if cc := m.child(sc, 'COMPU-CONST') {
				v += '"${m.child_text(cc, 'VT')}"'
			}
			v += '[${norm_number(m.child_text(sc, 'LOWER-LIMIT'))}..${norm_number(m.child_text(sc, 'UPPER-LIMIT'))}]'
			if co := m.child(sc, 'COMPU-RATIONAL-COEFFS') {
				v += ' ${m.leaf_values(co).map(norm_number(it)).join(',')}'
			}
			out << v
		}
		break
	}
	out.sort()
	return out.join(', ')
}

// split_shape is what one fragment says about an element, '' for a fragment that says
// nothing (a stub another file keeps for its references).
fn (m &Model) split_shape(r Ref, kind string) string {
	cat := m.child_text(r, 'CATEGORY')
	match kind {
		'IMPLEMENTATION-DATA-TYPE' {
			if cat == '' {
				return ''
			}
			sh := m.c_shape(r, 0)
			// a copy without its base type or element says nothing about the layout
			if sh in ['value without base type', 'unresolved reference', 'array without element']
				|| sh.starts_with('category ') {
				return '' // no layout: a stub, or an AUTOSAR 3 category
			}
			return sh.replace(' enum{}', '')
		}
		'APPLICATION-PRIMITIVE-DATA-TYPE', 'APPLICATION-ARRAY-DATA-TYPE' {
			if cat == '' {
				return ''
			}
			mut s := cat
			if p := m.props(r) {
				s += ' compu=${m.child_text(p, 'COMPU-METHOD-REF')} constr=${m.child_text(p, 'DATA-CONSTR-REF')}'
			}
			if e := m.child(r, 'ELEMENT') {
				s += ' element=${m.child_text(e, 'TYPE-TREF')}[${m.child_text(e, 'MAX-NUMBER-OF-ELEMENTS')}]'
			}
			return s
		}
		'APPLICATION-RECORD-DATA-TYPE' {
			els := m.child(r, 'ELEMENTS') or { return '' }
			return m.kids(els, 'APPLICATION-RECORD-ELEMENT').map('${m.short_name(it)}:${m.child_text(it, 'TYPE-TREF')}').join(', ')
		}
		'COMPU-METHOD' {
			mut sc := m.scales_shape(r)
			mut c := cat
			if c == 'TEXTTABLE' {
				// a texttable's identity coefficients, written or not, are the same table; one
				// without a literal says nothing
				sc = sc.split(', ').map(it.all_before(' ')).join(', ')
				if !sc.contains('"') && sc.all_before('[').trim_space() == '' {
					return ''
				}
			}
			if c == 'SCALE_LINEAR' && !sc.contains(', ') {
				c = 'LINEAR' // one scale: the same as LINEAR
			}
			return if c == '' || sc == '' { '' } else { '${c} ${sc}' }
		}
		'DATA-CONSTR' {
			rules := m.child(r, 'DATA-CONSTR-RULES') or { return '' }
			mut out := []string{}
			for rule in m.kids(rules, 'DATA-CONSTR-RULE') {
				for side in ['INTERNAL-CONSTRS', 'PHYS-CONSTRS'] {
					c := m.child(rule, side) or { continue }
					out << '${side.all_before('-').to_lower()} ${norm_number(m.child_text(c, 'LOWER-LIMIT'))}..${norm_number(m.child_text(c, 'UPPER-LIMIT'))}'
				}
			}
			return out.join(', ')
		}
		'MODE-DECLARATION-GROUP' {
			md := m.child(r, 'MODE-DECLARATIONS') or { return '' }
			mut modes := m.kids(md, 'MODE-DECLARATION').map(m.short_name(it))
			modes.sort()
			init := m.child_text(r, 'INITIAL-MODE-REF').all_after_last('/')
			return if init == '' {
				modes.join(', ')
			} else {
				'${modes.join(', ')}; initial ${init}'
			}
		}
		'CONSTANT-SPECIFICATION' {
			vs := m.child(r, 'VALUE-SPEC') or { return '' }
			return m.leaf_values(vs).map(norm_number(it)).join(' ')
		}
		else {
			return ''
		}
	}
}

pub fn (m &Model) check_split_elements() []SplitInterface {
	mut out := []SplitInterface{}
	mut seen := map[string]bool{}
	for kind in split_kinds {
		for r in m.elements(kind) {
			p := m.path(r)
			if p in seen {
				continue
			}
			seen[p] = true
			frags := m.find_all(p)
			if frags.len < 2 {
				continue
			}
			mut distinct := []string{}
			for f in frags {
				s := m.split_shape(f, kind)
				if s != '' && !distinct.any(split_equal(kind, it, s)) {
					distinct << s
				}
			}
			if distinct.len > 1 {
				out << SplitInterface{
					path:      p
					kind:      kind
					fragments: frags
					merged:    '${distinct.len} different copies: ${shape_diff(distinct[0], distinct[1])}'
				}
			}
		}
	}
	out.sort(a.path < b.path)
	return out
}

// leaf_values are a value specification's values in order, without labels: what the RTE
// initialises with.
fn (m &Model) leaf_values(r Ref) []string {
	d := m.doc(r)
	mut out := []string{}
	mut c := d.first_child(r.node)
	for c != flatxml.no_node {
		if d.is_element(c) {
			n := d.name(c)
			if n in ['VALUE', 'VT', 'V'] {
				out << d.text_content(c).trim_space()
			} else if n != 'SHORT-LABEL' {
				out << m.leaf_values(Ref{
					doc:  r.doc
					node: c
				})
			}
		}
		c = d.next_sibling(c)
	}
	return out
}

// norm_number writes a number one way (0.0 and 0, 1E2 and 100); anything else as it is.
fn norm_number(s string) string {
	t := s.trim_space()
	if t == '' || !(t[0].is_digit() || t[0] == `-` || t[0] == `+` || t[0] == `.`) || t.to_upper().contains('INF') {
		return t
	}
	f := t.f64()
	if f == 0 && t.trim_left('+-0.').len > 0 && !t.to_upper().contains('E') {
		return t // not a number after all
	}
	return if f == f64(i64(f)) && f < 1e15 && f > -1e15 { i64(f).str() } else { f.str() }
}

fn is_number(s string) bool {
	return s.len > 0 && (s[0].is_digit() || s[0] == `-`)
}

// split_equal: two copies say the same. A constant written as an enum literal in one and a
// number in the other cannot be told apart without its type: counted as the same. A mode
// group or implementation type without the other's initial mode or enum literals adds none.
fn split_equal(kind string, a string, b string) bool {
	if a == b {
		return true
	}
	match kind {
		'CONSTANT-SPECIFICATION' {
			x, y := a.split(' '), b.split(' ')
			if x.len != y.len {
				return false
			}
			for i in 0 .. x.len {
				if x[i] != y[i] && is_number(x[i]) == is_number(y[i]) {
					return false
				}
			}
			return true
		}
		'MODE-DECLARATION-GROUP' {
			return a.all_before('; initial') == b.all_before('; initial')
		}
		'DATA-CONSTR' {
			// -INF..INF limits nothing
			na, nb := bounded_limits(a), bounded_limits(b)
			return na == nb || na == '' || nb == ''
		}
		'APPLICATION-PRIMITIVE-DATA-TYPE', 'APPLICATION-ARRAY-DATA-TYPE' {
			// a field one copy leaves empty (no compu method, no constraint) is unspecified there
			x, y := a.split(' '), b.split(' ')
			if x.len != y.len {
				return false
			}
			for i in 0 .. x.len {
				if x[i] != y[i] && !x[i].ends_with('=') && !y[i].ends_with('=') {
					return false
				}
			}
			return true
		}
		'IMPLEMENTATION-DATA-TYPE' {
			// enum literals only in some copies: the typedef is the same (see check_same_named_types)
			return without_enums(a) == without_enums(b) && (!a.contains(' enum{') || !b.contains(' enum{'))
		}
		else {
			return false
		}
	}
}

// bounded_limits drops the -INF..INF ranges of a DATA-CONSTR shape.
fn bounded_limits(x string) string {
	return x.split(', ').filter(!it.ends_with(' -INF..INF')).join(', ')
}
