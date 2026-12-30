module arxml

// What a connector carries is matched by name: the RTE connects a requester's data element,
// operation, parameter or trigger to the provider's of the same short name. When the
// provider's interface lacks one, or the two interfaces are of different kinds, a tool may
// keep the connector without an error, and the RTE has that part as unconnected
// (RTE_E_UNCONNECTED, an init value, a constant mode). This finds those connectors: such a part
// is easily missed, unlike a missing connector, which feeds/unconnected report.
pub struct DroppedPart {
pub:
	connector Ref
	provider  string // context path . port name
	requester string
	reason    string
}

const element_lists = {
	'SENDER-RECEIVER-INTERFACE': 'DATA-ELEMENTS'
	'NV-DATA-INTERFACE':         'NV-DATAS'
	'CLIENT-SERVER-INTERFACE':   'OPERATIONS'
	'PARAMETER-INTERFACE':       'PARAMETERS'
	'TRIGGER-INTERFACE':         'TRIGGERS'
}

struct IfaceShape {
	kind  string
	elems map[string]string // element short name -> signature (C/S: argument directions, in order)
}

fn (m &Model) port_iface(port Ref) ?Ref {
	tref := match m.doc(port).name(port.node) {
		'P-PORT-PROTOTYPE' { 'PROVIDED-INTERFACE-TREF' }
		'R-PORT-PROTOTYPE' { 'REQUIRED-INTERFACE-TREF' }
		'PR-PORT-PROTOTYPE' { 'PROVIDED-REQUIRED-INTERFACE-TREF' }
		else { return none }
	}
	return m.target(port, tref)
}

fn (m &Model) iface_shape(port Ref) ?IfaceShape {
	iface := m.port_iface(port)?
	kind := m.doc(iface).name(iface.node)
	mut elems := map[string]string{}
	if list := element_lists[kind] {
		if l := m.child(iface, list) {
			for e in m.identifiables_under(l) {
				if m.parent_identifiable(e) or { Ref{} } != iface {
					continue // arguments of an operation are identifiable too
				}
				mut sig := ''
				if kind == 'CLIENT-SERVER-INTERFACE' {
					if args := m.child(e, 'ARGUMENTS') {
						// by position and direction, as a C call: Get(OUT state) and
						// Get(OUT value) are the same operation
						sig = m.identifiables_under(args).map(m.child_text(it, 'DIRECTION')).join(',')
					}
				}
				elems[m.short_name(e)] = sig
			}
		}
	}
	return IfaceShape{
		kind:  kind
		elems: elems
	}
}

// compat_reason is why what `req` needs is not all in `prov`, or '' when it is.
fn compat_reason(req IfaceShape, prov IfaceShape) string {
	if req.kind == 'MODE-SWITCH-INTERFACE' && prov.kind == 'MODE-SWITCH-INTERFACE' {
		return '' // check_mode_connections
	}
	if req.kind != prov.kind {
		return 'interface kinds differ: requires ${req.kind}, provided ${prov.kind}'
	}
	mut missing := []string{}
	mut args := []string{}
	for name, sig in req.elems {
		psig := prov.elems[name] or {
			missing << name
			continue
		}
		if psig != sig {
			args << '${name}(${sig}) vs (${psig})'
		}
	}
	mut why := []string{}
	if missing.len > 0 {
		missing.sort()
		why << 'provider lacks ${missing.join(', ')}'
	}
	if args.len > 0 {
		args.sort()
		why << 'arguments differ: ${args.join('; ')}'
	}
	return why.join('; ')
}

pub fn (m &Model) check_connector_compat(opt CheckOptions) ([]DroppedPart, int) {
	mut out := []DroppedPart{}
	mut compared := 0
	all_comps := m.component_types().filter(m.doc(it).name(it.node) == 'COMPOSITION-SW-COMPONENT-TYPE')
	for comp in m.instantiated_compositions(all_comps) {
		for f in m.fragments_of(comp) {
			conns := m.child(f, 'CONNECTORS') or { continue }
			for c in m.identifiables_under(conns) {
				kind := m.doc(c).name(c.node)
				mut pctx, mut pport, mut rctx, mut rport := Ref{}, Ref{}, Ref{}, Ref{}
				if kind == 'ASSEMBLY-SW-CONNECTOR' {
					pctx, pport, rctx, rport = m.connector_ends(c, opt) or { continue }
				} else if kind == 'DELEGATION-SW-CONNECTOR' {
					outer := m.target(c, 'OUTER-PORT-REF') or { continue }
					inner := m.child(c, 'INNER-PORT-IREF') or { continue }
					x := m.child(inner, 'R-PORT-IN-COMPOSITION-INSTANCE-REF') or {
						// a provided port: the inner one provides what the outer one offers up
						px := m.child(inner, 'P-PORT-IN-COMPOSITION-INSTANCE-REF') or { continue }
						pctx = m.target(px, 'CONTEXT-COMPONENT-REF') or { continue }
						pport = m.target(px, 'TARGET-P-PORT-REF') or { continue }
						rctx, rport = comp, outer
						Ref{}
					}
					if x != Ref{} {
						// a required port: the outer one brings what the inner one needs
						rctx = m.target(x, 'CONTEXT-COMPONENT-REF') or { continue }
						rport = m.target(x, 'TARGET-R-PORT-REF') or { continue }
						pctx, pport = comp, outer
					}
				} else {
					continue
				}
				p := m.iface_shape(pport) or { continue }
				r := m.iface_shape(rport) or { continue }
				compared++
				why := compat_reason(r, p)
				if why != '' {
					out << DroppedPart{
						connector: c
						provider:  '${m.path(pctx)}.${m.short_name(pport)}'
						requester: '${m.path(rctx)}.${m.short_name(rport)}'
						reason:    why
					}
				}
			}
		}
	}
	return out, compared
}

// A client-server connection whose operations' arguments differ in C shape between the two
// interface copies (an array on one side, a scalar on the other): the two are connected, and
// code generated for one side's type may not compile for the other's.
// Arguments are compared by position, implementation data types by C shape without enum
// literals; application data types are not compared.
pub fn (m &Model) arg_shapes(port Ref) map[string][]string {
	mut out := map[string][]string{}
	iface := m.port_iface(port) or { return out }
	if m.doc(iface).name(iface.node) != 'CLIENT-SERVER-INTERFACE' {
		return out
	}
	ops := m.child(iface, 'OPERATIONS') or { return out }
	for op in m.kids(ops, 'CLIENT-SERVER-OPERATION') {
		mut shapes := []string{}
		if args := m.child(op, 'ARGUMENTS') {
			for a in m.kids(args, 'ARGUMENT-DATA-PROTOTYPE') {
				t := m.target(a, 'TYPE-TREF') or {
					shapes << '?'
					continue
				}
				shapes << if m.doc(t).name(t.node) == 'IMPLEMENTATION-DATA-TYPE' {
					without_enums(m.c_shape(t, 0))
				} else {
					'?'
				}
			}
		}
		out[m.short_name(op)] = shapes
	}
	return out
}

pub fn (m &Model) check_cs_argument_types(opt CheckOptions) []DroppedPart {
	mut out := []DroppedPart{}
	mut seen := map[string]bool{}
	all_comps := m.component_types().filter(m.doc(it).name(it.node) == 'COMPOSITION-SW-COMPONENT-TYPE')
	for comp in m.instantiated_compositions(all_comps) {
		for f in m.fragments_of(comp) {
			conns := m.child(f, 'CONNECTORS') or { continue }
			for c in m.identifiables_under(conns) {
				if m.doc(c).name(c.node) != 'ASSEMBLY-SW-CONNECTOR' {
					continue
				}
				cp := m.path(c)
				if cp in seen {
					continue
				}
				seen[cp] = true
				pctx, pport, rctx, rport := m.connector_ends(c, opt) or { continue }
				p := m.arg_shapes(pport)
				r := m.arg_shapes(rport)
				mut why := []string{}
				for op, rs in r {
					ps := p[op] or { continue }
					if ps.len != rs.len {
						continue // missing or extra arguments: the compat check's
					}
					for i in 0 .. rs.len {
						if rs[i] != '?' && ps[i] != '?' && rs[i] != ps[i] {
							why << '${op} argument ${i + 1}: requires ${rs[i]}, provided ${ps[i]}'
						}
					}
				}
				if why.len > 0 {
					why.sort()
					out << DroppedPart{
						connector: c
						provider:  '${m.path(pctx)}.${m.short_name(pport)}'
						requester: '${m.path(rctx)}.${m.short_name(rport)}'
						reason:    why.join('; ')
					}
				}
			}
		}
	}
	return out
}
