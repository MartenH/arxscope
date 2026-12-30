module arxml

import flatxml

// Data types are compared, like interface copies, by short name: two components' copies of
// an interface point at their own copies of the types. That is only sound when every type of
// one short name is the same type. For implementation data types it is more than a modelling
// question: the RTE generates one C typedef per short name.
pub struct TypeConflict {
pub:
	kind        string // IMPLEMENTATION-DATA-TYPE, APPLICATION-PRIMITIVE-DATA-TYPE, ...
	name        string
	defs        []Ref        // every definition of this short name and kind
	differences []FactChange // first definition (old) against the first that differs (new)
	other       Ref          // that definition
}

pub struct TypeCheck {
pub:
	shared    int            // RTE-emitted implementation data type names defined more than once
	conflicts []TypeConflict // different layout: size, encoding, array size, struct members
	// same layout, different enum literals: harmless in C, the RTE writes the literals per
	// component (Rte_<SWC>_Type.h) from that component's own compu method
	enum_only []TypeConflict
}

// without_enums is a C shape with its enum literals left out: the typedef alone.
fn without_enums(s string) string {
	if !s.contains(' enum{') {
		return s
	}
	mut out := []u8{cap: s.len}
	mut depth := 0
	mut i := 0
	for i < s.len {
		// compared in place: s[i..] would copy the rest of s at every byte
		if depth == 0 && s[i] == ` ` && i + 6 <= s.len
			&& unsafe { C.memcmp(s.str + i, c' enum{', 6) } == 0 {
			depth = 1
			i += 6
			continue
		}
		if depth > 0 {
			if s[i] == `{` {
				depth++
			} else if s[i] == `}` {
				depth--
			}
			i++
			continue
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

// The C shape of an implementation data type: what the RTE's typedef, and the enum defines
// of its compu method, come out as. Two spellings of one type (a TYPE_REFERENCE to uint16, or
// a VALUE on a base type uint16_BaseType of 16 bits) have the same shape.
fn (m &Model) kids(r Ref, name string) []Ref {
	d := m.docs[r.doc]
	mut out := []Ref{}
	mut c := d.first_child(r.node)
	for c != flatxml.no_node {
		if d.is_element(c) && d.name(c) == name {
			out << Ref{
				doc:  r.doc
				node: c
			}
		}
		c = d.next_sibling(c)
	}
	return out
}

fn (m &Model) child_text(r Ref, name string) string {
	c := m.child(r, name) or { return '' }
	return m.docs[c.doc].text_content(c.node).trim_space()
}

// props is the (first) SW-DATA-DEF-PROPS-CONDITIONAL of a type or element.
fn (m &Model) props(r Ref) ?Ref {
	p := m.child(r, 'SW-DATA-DEF-PROPS')?
	v := m.child(p, 'SW-DATA-DEF-PROPS-VARIANTS')?
	return m.child(v, 'SW-DATA-DEF-PROPS-CONDITIONAL')
}

fn (m &Model) enum_shape(props Ref) string {
	cm := m.target(props, 'COMPU-METHOD-REF') or { return '' }
	if m.child_text(cm, 'CATEGORY') !in ['TEXTTABLE', 'SCALE_LINEAR_AND_TEXTTABLE', 'BITFIELD_TEXTTABLE'] {
		return ''
	}
	mut vals := []string{}
	for side in ['COMPU-INTERNAL-TO-PHYS', 'COMPU-PHYS-TO-INTERNAL'] {
		s := m.child(cm, side) or { continue }
		scales := m.child(s, 'COMPU-SCALES') or { continue }
		for sc in m.kids(scales, 'COMPU-SCALE') {
			mut name := m.child_text(sc, 'SYMBOL')
			if name == '' {
				if cc := m.child(sc, 'COMPU-CONST') {
					name = m.child_text(cc, 'VT')
				}
			}
			if name != '' {
				vals << '${name}=${m.child_text(sc, 'LOWER-LIMIT')}'
			}
		}
		break
	}
	vals.sort()
	return ' enum{${vals.join(',')}}'
}

// type_ref_shape is the C shape (c_shape: `uint8`, `uint8[1]`, `struct{...}`) of the
// implementation data type r's TYPE-TREF points at; '' when r has none, its target is not
// loaded, or the target is not an implementation data type.
pub fn (m &Model) type_ref_shape(r Ref) string {
	t := m.target(r, 'TYPE-TREF') or { return '' }
	if m.doc(t).name(t.node) != 'IMPLEMENTATION-DATA-TYPE' {
		return ''
	}
	return m.c_shape(t, 0)
}

fn (m &Model) c_shape(r Ref, depth int) string {
	if depth > 16 {
		return '<too deep>'
	}
	props := m.props(r) or { Ref{} }
	has_props := props != Ref{}
	cat := m.child_text(r, 'CATEGORY')
	enums := if has_props { m.enum_shape(props) } else { '' }
	match cat {
		'TYPE_REFERENCE' {
			if has_props {
				if t := m.target(props, 'IMPLEMENTATION-DATA-TYPE-REF') {
					inner := m.c_shape(t, depth + 1)
					// the outer type's own compu method replaces the inner one's enums
					return if enums != '' { inner.all_before(' enum{') + enums } else { inner }
				}
			}
			return 'unresolved reference'
		}
		'VALUE' {
			if has_props {
				if b := m.target(props, 'BASE-TYPE-REF') {
					// the typedef is the native declaration when there is one (boolean_BaseType
					// of 1 or 8 bits both become `boolean`)
					native := m.child_text(b, 'NATIVE-DECLARATION')
					if native != '' {
						return '${native}${enums}'
					}
					return '${platform_name(m.child_text(b, 'BASE-TYPE-SIZE'), m.child_text(b, 'BASE-TYPE-ENCODING'))}${enums}'
				}
			}
			return 'value without base type'
		}
		'ARRAY' {
			subs := m.child(r, 'SUB-ELEMENTS') or { return 'array without element' }
			es := m.kids(subs, 'IMPLEMENTATION-DATA-TYPE-ELEMENT')
			if es.len == 0 {
				return 'array without element'
			}
			return '${m.c_shape(es[0], depth + 1)}[${m.child_text(es[0], 'ARRAY-SIZE')}]'
		}
		'STRUCTURE', 'UNION' {
			subs := m.child(r, 'SUB-ELEMENTS') or { return '${cat.to_lower()}{}' }
			mut ms := []string{}
			for e in m.kids(subs, 'IMPLEMENTATION-DATA-TYPE-ELEMENT') {
				ms << '${m.short_name(e)}:${m.c_shape(e, depth + 1)}'
			}
			return '${cat.to_lower()}{${ms.join('; ')}}'
		}
		'DATA_REFERENCE' {
			return 'pointer'
		}
		else {
			return 'category ${cat}'
		}
	}
}

pub fn (m &Model) check_same_named_types() TypeCheck {
	mut shared := 0
	mut conflicts := []TypeConflict{}
	mut enum_only := []TypeConflict{}
	mut by_name := map[string][]Ref{}
	mut seen := map[string]bool{}
	mut order := []string{}
	for r in m.elements('IMPLEMENTATION-DATA-TYPE') {
		p := m.path(r)
		if p in seen {
			continue // the same path split across files is one definition
		}
		seen[p] = true
		// only the RTE's own types become typedefs from the model; the others (boolean, uint8,
		// Std_ReturnType, ...) come from their header
		emitter := m.child_text(r, 'TYPE-EMITTER')
		if emitter != '' && emitter != 'RTE' {
			continue
		}
		n := m.short_name(r)
		if n !in by_name {
			order << n
		}
		by_name[n] << r
	}
	for n in order {
		defs := by_name[n]
		if defs.len < 2 {
			continue
		}
		shared++
		first := m.c_shape(defs[0], 0)
		mut enum_diff := ?TypeConflict(none)
		mut layout := false
		for d in defs[1..] {
			s := m.c_shape(d, 0)
			if s == first {
				continue
			}
			x := TypeConflict{
				kind:        'IMPLEMENTATION-DATA-TYPE'
				name:        n
				defs:        defs
				differences: [FactChange{
					key: 'C shape'
					old: first
					new: s
				}]
				other:       d
			}
			if without_enums(s) != without_enums(first) {
				conflicts << x
				layout = true
				break
			}
			if enum_diff == none {
				enum_diff = x
			}
		}
		if !layout {
			if x := enum_diff {
				enum_only << x
			}
		}
	}
	return TypeCheck{
		shared:    shared
		conflicts: conflicts
		enum_only: enum_only
	}
}

// platform_name is the AUTOSAR platform type a base type without native declaration stands
// for: uint8..uint64, sint8..sint64, float32/64, boolean. Others keep size and encoding.
fn platform_name(size string, encoding string) string {
	return match encoding {
		'', 'NONE' { 'uint${size}' }
		'2C' { 'sint${size}' }
		'IEEE754' { 'float${size}' }
		'BOOLEAN' { 'boolean' }
		else { '${size}bit ${encoding}' }
	}
}

// shape_diff shows two C shapes by what only one of them has: enum literals, struct members.
pub fn shape_diff(a string, b string) string {
	split := fn (s string) []string {
		return s.replace_each(['{', ',', '}', ',', ';', ',']).split(',').map(it.trim_space()).filter(it != '')
	}
	sa, sb := split(a), split(b)
	only_a := sa.filter(it !in sb)
	only_b := sb.filter(it !in sa)
	if only_a.len + only_b.len == 0 || a.len + b.len < 120 {
		return '${a}  vs  ${b}'
	}
	return 'first only: ${only_a.join(', ')}  |  other only: ${only_b.join(', ')}'
}
