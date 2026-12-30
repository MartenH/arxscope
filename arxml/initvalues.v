module arxml

import flatxml

// Init values written as enum literals (TEXT-VALUE-SPECIFICATION, the VT of an application
// value) are resolved by the RTE through the compu method of the data element's type. When
// that compu method path has several copies (a component's and one derived from the bus
// description, at the same path with other literal spellings), one of them counts; if it lacks
// the literal, the init value has no meaning and generating the RTE fails. Checked against every copy:
//   missing  no copy defines the literal: fails whichever copy counts
//   fragile  some copies lack it: fails when one of those counts
pub struct InitLiteral {
pub:
	port     string   // first port path . data element
	ports    []string // every port that uses it (the RTE reports a constant once)
	constant string   // the constant it comes from ('' for a value in the com spec)
	literal  string
	compu    string // compu method path
	missing  bool   // in no copy (else: in some)
	lacking  []Ref  // the copies without the literal
	at       Ref    // the com spec
}

fn (m &Model) ref_text(r Ref, name string) string {
	return m.child_text(r, name)
}

// compu_of is the compu method path of a type or type element, following type references.
fn (m &Model) compu_of(ty Ref, depth int) string {
	if depth > 16 {
		return ''
	}
	p := m.props(ty) or { return '' }
	c := m.ref_text(p, 'COMPU-METHOD-REF')
	if c != '' {
		return c
	}
	if t := m.target(p, 'IMPLEMENTATION-DATA-TYPE-REF') {
		return m.compu_of(t, depth + 1)
	}
	return ''
}

// referenced is the type behind a TYPE_REFERENCE (or the type itself).
fn (m &Model) referenced(ty Ref, depth int) Ref {
	if depth > 16 || m.child_text(ty, 'CATEGORY') != 'TYPE_REFERENCE' {
		return ty
	}
	p := m.props(ty) or { return ty }
	t := m.target(p, 'IMPLEMENTATION-DATA-TYPE-REF') or { return ty }
	return m.referenced(t, depth + 1)
}

// member_types are a record's field types in order.
fn (m &Model) member_types(ty Ref) []Ref {
	t := m.referenced(ty, 0)
	if subs := m.child(t, 'SUB-ELEMENTS') {
		return m.kids(subs, 'IMPLEMENTATION-DATA-TYPE-ELEMENT')
	}
	if els := m.child(t, 'ELEMENTS') {
		mut out := []Ref{}
		for e in m.kids(els, 'APPLICATION-RECORD-ELEMENT') {
			out << m.target(e, 'TYPE-TREF') or { Ref{} }
		}
		return out
	}
	return []
}

fn (m &Model) array_element_type(ty Ref) ?Ref {
	t := m.referenced(ty, 0)
	if subs := m.child(t, 'SUB-ELEMENTS') {
		es := m.kids(subs, 'IMPLEMENTATION-DATA-TYPE-ELEMENT')
		if es.len > 0 {
			return es[0]
		}
	}
	e := m.child(t, 'ELEMENT')?
	return m.target(e, 'TYPE-TREF')
}

// value_spec is the one value specification inside a VALUE-SPEC/INIT-VALUE/field wrapper.
fn (m &Model) value_spec(wrapper Ref) ?Ref {
	d := m.doc(wrapper)
	mut c := d.first_child(wrapper.node)
	for c != flatxml.no_node {
		if d.is_element(c) && (d.name(c).ends_with('-SPECIFICATION') || d.name(c) == 'CONSTANT-REFERENCE') {
			return Ref{
				doc:  wrapper.doc
				node: c
			}
		}
		c = d.next_sibling(c)
	}
	return none
}

struct LiteralUse {
	literal  string
	compu    string
	constant string
}

fn (m &Model) literal_uses(vs Ref, ty Ref, constant string, depth int, mut out []LiteralUse) {
	if depth > 16 || ty == Ref{} {
		return
	}
	match m.doc(vs).name(vs.node) {
		'CONSTANT-REFERENCE' {
			cst := m.target(vs, 'CONSTANT-REF') or { return }
			w := m.child(cst, 'VALUE-SPEC') or { return }
			inner := m.value_spec(w) or { return }
			m.literal_uses(inner, ty, m.path(cst), depth + 1, mut out)
		}
		'TEXT-VALUE-SPECIFICATION' {
			lit := m.child_text(vs, 'VALUE')
			c := m.compu_of(ty, 0)
			if lit != '' && c != '' && !is_number(lit) {
				out << LiteralUse{lit, c, constant}
			}
		}
		'APPLICATION-VALUE-SPECIFICATION' {
			c := m.compu_of(ty, 0)
			if c == '' {
				return
			}
			cont := m.child(vs, 'SW-VALUE-CONT') or { return }
			phys := m.child(cont, 'SW-VALUES-PHYS') or { return }
			for vt in m.kids(phys, 'VT') {
				lit := m.doc(vt).text_content(vt.node).trim_space()
				if lit != '' {
					out << LiteralUse{lit, c, constant}
				}
			}
		}
		'RECORD-VALUE-SPECIFICATION' {
			fields := m.child(vs, 'FIELDS') or { return }
			members := m.member_types(ty)
			d := m.doc(fields)
			mut i := 0
			mut c := d.first_child(fields.node)
			for c != flatxml.no_node {
				if d.is_element(c) {
					if i < members.len {
						m.literal_uses(Ref{ doc: fields.doc, node: c }, members[i], constant,
							depth + 1, mut out)
					}
					i++
				}
				c = d.next_sibling(c)
			}
		}
		'ARRAY-VALUE-SPECIFICATION' {
			els := m.child(vs, 'ELEMENTS') or { return }
			et := m.array_element_type(ty) or { return }
			d := m.doc(els)
			mut c := d.first_child(els.node)
			for c != flatxml.no_node {
				if d.is_element(c) {
					m.literal_uses(Ref{ doc: els.doc, node: c }, et, constant, depth + 1, mut out)
				}
				c = d.next_sibling(c)
			}
		}
		else {}
	}
}

// compu_literals are the literals (VT, SYMBOL) one copy of a compu method defines.
fn (m &Model) compu_literals(cm Ref) map[string]bool {
	mut out := map[string]bool{}
	for side in ['COMPU-INTERNAL-TO-PHYS', 'COMPU-PHYS-TO-INTERNAL'] {
		s := m.child(cm, side) or { continue }
		scales := m.child(s, 'COMPU-SCALES') or { continue }
		for sc in m.kids(scales, 'COMPU-SCALE') {
			// the RTE takes a scale's SYMBOL, its SHORT-LABEL or the VT as the literal's name
			for name in ['SYMBOL', 'SHORT-LABEL'] {
				sym := m.child_text(sc, name)
				if sym != '' {
					out[sym] = true
				}
			}
			if cc := m.child(sc, 'COMPU-CONST') {
				vt := m.child_text(cc, 'VT')
				if vt != '' {
					out[vt] = true
				}
			}
		}
	}
	return out
}

pub fn (m &Model) check_init_literals() []InitLiteral {
	mut out := []InitLiteral{}
	mut group := map[string]int{} // constant (or port) | literal | compu -> index in out
	mut literals := map[string][]map[string]bool{} // compu path -> literals per copy
	mut copies := map[string][]Ref{}
	mut seen := map[string]bool{}
	for kind in ['R-PORT-PROTOTYPE', 'P-PORT-PROTOTYPE', 'PR-PORT-PROTOTYPE'] {
		for port in m.elements(kind) {
			for specs in ['REQUIRED-COM-SPECS', 'PROVIDED-COM-SPECS'] {
				list := m.child(port, specs) or { continue }
				d := m.doc(list)
				mut c := d.first_child(list.node)
				for c != flatxml.no_node {
					spec := Ref{
						doc:  list.doc
						node: c
					}
					c = d.next_sibling(spec.node)
					if !d.is_element(spec.node) {
						continue
					}
					iv := m.child(spec, 'INIT-VALUE') or { continue }
					vs := m.value_spec(iv) or { continue }
					de := m.target(spec, 'DATA-ELEMENT-REF') or { continue }
					ty := m.target(de, 'TYPE-TREF') or { continue }
					mut uses := []LiteralUse{}
					m.literal_uses(vs, ty, '', 0, mut uses)
					for u in uses {
						key := '${m.path(port)}|${m.short_name(de)}|${u.literal}|${u.compu}'
						if key in seen {
							continue
						}
						seen[key] = true
						if u.compu !in literals {
							frags := m.find_all(u.compu)
							copies[u.compu] = frags
							literals[u.compu] = frags.map(m.compu_literals(it))
						}
						sets := literals[u.compu]
						if sets.len == 0 {
							continue // the compu method does not resolve: dangling, reported elsewhere
						}
						// a copy without scales (no CATEGORY, or a TEXTTABLE with no entries) is a stub
						// another file keeps for its references; a LINEAR copy without literals is a
						// real one, which resolves no literal
						mut lacking := []Ref{}
						mut real := 0
						for i, s in sets {
							cm := copies[u.compu][i]
							if s.len == 0 && (m.child_text(cm, 'CATEGORY') == '' || !m.has_scales(cm)) {
								continue
							}
							real++
							if u.literal !in s {
								lacking << cm
							}
						}
						with_literals := real
						here := '${m.path(port)}.${m.short_name(de)}'
						gk := '${if u.constant != '' { u.constant } else { here }}|${u.literal}|${u.compu}'
						if gi := group[gk] {
							x := out[gi]
							mut ps := x.ports.clone()
							ps << here
							out[gi] = InitLiteral{
								...x
								ports: ps
							}
							continue
						}
						if lacking.len > 0 {
							group[gk] = out.len
							out << InitLiteral{
								port:     here
								ports:    [here]
								constant: u.constant
								literal:  u.literal
								compu:    u.compu
								missing:  lacking.len == with_literals
								lacking:  lacking
								at:       spec
							}
						}
					}
				}
			}
		}
	}
	out.sort(a.port < b.port)
	return out
}

fn (m &Model) has_scales(cm Ref) bool {
	for side in ['COMPU-INTERNAL-TO-PHYS', 'COMPU-PHYS-TO-INTERNAL'] {
		sd := m.child(cm, side) or { continue }
		scales := m.child(sd, 'COMPU-SCALES') or { continue }
		if m.kids(scales, 'COMPU-SCALE').len > 0 {
			return true
		}
	}
	return false
}
