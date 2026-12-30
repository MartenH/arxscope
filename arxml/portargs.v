module arxml

// A server whose runnable serves several ports tells its callers apart by port-defined
// argument values: the RTE adds a fixed value per P-port to every call through it (ComM's
// user, Dlt's session id, NvM's block id, ...). Several
// clients on one such port are one caller to the server: their requests merge (one ComM
// user: one client's NO_COM request overrides another's FULL_COM). Usually the port was meant
// for one client, and a by-name connection step gave it more. Not an RTE error by itself.
pub struct SharedArgPort {
pub:
	provider   string   // context path . port name
	values     []string // the port's argument values
	requesters []string // context chain . port name, one per connector
	connectors []Ref
}

pub struct PortArgCheck {
pub:
	ports  int // P-ports with port-defined argument values
	shared []SharedArgPort
}

// requester_name is the requester end of an assembly connector. AUTOSAR gives it one
// CONTEXT-COMPONENT-REF; where a file has a chain of them, the name has all.
fn (m &Model) requester_name(c Ref, rctx Ref, rport Ref) string {
	if iref := m.child(c, 'REQUESTER-IREF') {
		mut chain := []string{}
		for k in m.kids(iref, 'CONTEXT-COMPONENT-REF') {
			chain << m.doc(k).text_content(k.node).trim_space().all_after_last('/')
		}
		if chain.len > 0 {
			return '${chain.join('/')}.${m.short_name(rport)}'
		}
	}
	return '${m.path(rctx)}.${m.short_name(rport)}'
}

pub fn (m &Model) check_port_args(opt CheckOptions) PortArgCheck {
	// port path -> its argument values
	mut args := map[string][]string{}
	for o in m.elements('PORT-API-OPTION') {
		vals := m.child(o, 'PORT-ARG-VALUES') or { continue }
		port := m.target(o, 'PORT-REF') or { continue }
		if m.doc(port).name(port.node) != 'P-PORT-PROTOTYPE' {
			continue
		}
		mut vs := []string{}
		for v in m.kids(vals, 'PORT-DEFINED-ARGUMENT-VALUE') {
			if vv := m.child(v, 'VALUE') {
				vs << m.doc(vv).text_content(vv.node).trim_space()
			}
		}
		args[m.path(port)] = vs
	}
	mut by_provider := map[string]SharedArgPort{}
	mut order := []string{}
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
					continue // the same connector split across files
				}
				seen[cp] = true
				pctx, pport, rctx, rport := m.connector_ends(c, opt) or { continue }
				vs := args[m.path(pport)] or { continue }
				key := '${m.path(pctx)}.${m.short_name(pport)}'
				if key !in by_provider {
					order << key
					by_provider[key] = SharedArgPort{
						provider: key
						values:   vs
					}
				}
				mut x := by_provider[key]
				by_provider[key] = SharedArgPort{
					...x
					requesters: arrays_add(x.requesters, m.requester_name(c, rctx, rport))
					connectors: arrays_add_ref(x.connectors, c)
				}
			}
		}
	}
	mut shared := []SharedArgPort{}
	for k in order {
		x := by_provider[k]
		if x.connectors.len > 1 {
			shared << x
		}
	}
	return PortArgCheck{
		ports:  args.len
		shared: shared
	}
}

fn arrays_add(a []string, s string) []string {
	mut out := a.clone()
	out << s
	return out
}

fn arrays_add_ref(a []Ref, r Ref) []Ref {
	mut out := a.clone()
	out << r
	return out
}
