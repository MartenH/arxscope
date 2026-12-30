// ECUC values with their definitions: everything an ECU configuration sets, each entry keyed by
// the definition it sets as well as by where it is. A rule written against a module definition,
// such as `/AUTOSAR/EcucDefs/Can/CanConfigSet/CanController/CanControllerId` (every CAN
// controller's), finds its values without knowing what the containers are called. One entry per module configuration,
// container, and parameter or reference value, in load order, document order within a file:
//
//   module     /Defs/Can                                /Cfg/Can
//   container  /Defs/Can/CanGeneral                     /Cfg/Can/CanGeneral
//   param      /Defs/Can/CanGeneral/CanDevErrorDetect   /Cfg/Can/CanGeneral/CanDevErrorDetect = "true"
//
// A value is named as `arxscope set` takes it: its container's path, `/`, the last name of its
// definition, then ` = ` and its text as a TOML basic string; a reference's text is its target's
// path, an instance reference's its TARGET-REF. A module configuration or container split across
// files is listed once, from its first fragment. A value is listed from the first file that gives
// it: where a later fragment of the container gives values of a definition an earlier one already
// does, the later ones are left out, so give the files highest priority
// first. With `all`, every file's are listed.
module arxml

import flatxml
import strings

pub enum EcucKind {
	module
	container
	param
	ref
	iref
}

const ecuc_tags = ['ECUC-MODULE-CONFIGURATION-VALUES', 'ECUC-CONTAINER-VALUE',
	'ECUC-NUMERICAL-PARAM-VALUE', 'ECUC-TEXTUAL-PARAM-VALUE', 'ECUC-REFERENCE-VALUE',
	'ECUC-INSTANCE-REFERENCE-VALUE']
const ecuc_kinds = [EcucKind.module, .container, .param, .param, .ref, .iref]

pub struct EcucValue {
pub:
	kind       EcucKind
	definition string // the DEFINITION-REF
	// a module configuration or container: its path; a value: its container's path, `/`, the
	// definition's last name
	path  string
	value string // a value's text, a reference's target path; empty for the others
	at    Ref
}

// write appends the entry as one line: kind, definition and path, tab separated; a value's path
// followed by ` = ` and its text as a TOML basic string.
pub fn (v EcucValue) write(mut sb strings.Builder) {
	sb.write_string(v.kind.str())
	sb.write_u8(`\t`)
	sb.write_string(v.definition)
	sb.write_u8(`\t`)
	sb.write_string(v.path)
	if v.kind != .module && v.kind != .container {
		sb.write_string(' = ')
		write_basic_string(mut sb, v.value)
	}
	sb.write_u8(`\n`)
}

@[params]
pub struct EcucValueOptions {
pub:
	all bool // the values of every fragment, not only of the first that gives them
}

// EcucValues gives a model's ECUC entries one at a time (next), keeping no list of them.
pub struct EcucValues {
	m   &Model
	all bool
mut:
	doc   int
	node  int = 2
	ids   []u32 // per ecuc_tags, its name id in the current file (max_u32: not in the file)
	cdoc  int = -1
	cnode u32
	cpath string // the path of the container cnode in file cdoc: a container's values are adjacent
	// the fragments of that container that come before it in load order
	earlier []Ref
}

pub fn (m &Model) ecuc_values(opt EcucValueOptions) EcucValues {
	return EcucValues{
		m:   m
		all: opt.all
	}
}

// gives_value reports whether container fragment c has a parameter or reference value of def.
fn (m &Model) gives_value(c Ref, def string) bool {
	for w in ['PARAMETER-VALUES', 'REFERENCE-VALUES'] {
		for vs in m.kids(c, w) {
			mut k := m.docs[vs.doc].first_child(vs.node)
			for k != flatxml.no_node {
				r := Ref{
					doc:  vs.doc
					node: k
				}
				if m.docs[vs.doc].is_element(k) && m.child_text(r, 'DEFINITION-REF') == def {
					return true
				}
				k = m.docs[vs.doc].next_sibling(k)
			}
		}
	}
	return false
}

pub fn (mut e EcucValues) next() ?EcucValue {
	for e.doc < e.m.docs.len {
		d := e.m.docs[e.doc]
		if e.node == 2 {
			e.ids = ecuc_tags.map(d.name_id(it) or { max_u32 })
		}
		for e.node < d.len() {
			i := u32(e.node)
			e.node++
			k := e.ids.index(d.tag[i])
			if k < 0 {
				continue
			}
			r := Ref{
				doc:  u32(e.doc)
				node: i
			}
			kind := ecuc_kinds[k]
			if kind == .module || kind == .container {
				if e.m.is_later_fragment(r) {
					continue
				}
				return EcucValue{
					kind:       kind
					definition: e.m.child_text(r, 'DEFINITION-REF')
					path:       e.m.path(r)
					at:         r
				}
			}
			// a value's container: value -> PARAMETER-VALUES or REFERENCE-VALUES -> container
			c := d.parent[d.parent[i]]
			if c == max_u32 || d.tag[c] != e.ids[1] {
				continue
			}
			if e.cdoc != e.doc || e.cnode != c {
				cr := Ref{
					doc:  u32(e.doc)
					node: c
				}
				e.cdoc = e.doc
				e.cnode = c
				e.cpath = e.m.path(cr)
				e.earlier = if !e.all && e.m.is_later_fragment(cr) {
					e.m.find_all(e.cpath).filter(it.doc < cr.doc
						|| (it.doc == cr.doc && it.node < cr.node))
				} else {
					[]Ref{}
				}
			}
			def := e.m.child_text(r, 'DEFINITION-REF')
			if e.earlier.any(e.m.gives_value(it, def)) {
				continue
			}
			value := match kind {
				.ref {
					e.m.child_text(r, 'VALUE-REF')
				}
				.iref {
					if iref := e.m.child(r, 'VALUE-IREF') {
						e.m.child_text(iref, 'TARGET-REF')
					} else {
						''
					}
				}
				else {
					e.m.child_text(r, 'VALUE')
				}
			}
			return EcucValue{
				kind:       kind
				definition: def
				path:       e.cpath + '/' + def.all_after_last('/')
				value:      value
				at:         r
			}
		}
		e.doc++
		e.node = 2
	}
	return none
}
