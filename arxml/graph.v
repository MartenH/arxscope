module arxml

// The connection graph: every connection between atomic components, the way the RTE sees
// it. Compositions are flattened: an assembly connector that names a port of a composition
// prototype is followed through the delegation connectors inwards, down to the ports of
// atomic components. Ports no connection reaches are listed with why: a data mapping to a
// signal, a mark that it is unconnected on purpose, or nothing.
//
// Prototypes are named by their path in the composition type that declares them, so a
// composition type instantiated more than once appears as one. Pass-through connectors are not
// followed.

// Link is one row of the graph. For status `connected` both ends are atomic ports. For
// `open` one end is a composition port that delegates nowhere inside. The others have one end:
// `mapped` (a data mapping gives it a signal), `terminated` (CheckOptions.unconnected),
// `unfed` (a required port nothing feeds), `unused` (a provided port nothing connects), and
// `dangling` (a connector with an end that does not resolve; only the connector is named).
pub struct Link {
pub:
	status    string
	provider  string // prototype path and port name
	requester string
	iface     string // interface path, as the requester's port (or the single port) references it
	connector string // the assembly connector, or empty
}

struct PortCache {
mut:
	by_type map[string][]Port
}

struct GraphEnd {
	proto Ref
	port  Ref
	open  bool // a composition port that delegates nowhere inside
}

fn (m &Model) leaf_ends(proto Ref, port Ref, delegations map[string][]InnerEnd, depth int) []GraphEnd {
	typ := m.target(proto, 'TYPE-TREF') or { return [GraphEnd{proto, port, false}] }
	if m.doc(typ).name(typ.node) != 'COMPOSITION-SW-COMPONENT-TYPE' {
		return [GraphEnd{proto, port, false}]
	}
	inner := delegations[m.end_key(typ, port)] or { []InnerEnd{} }
	if inner.len == 0 || depth > 32 {
		return [GraphEnd{proto, port, true}]
	}
	mut out := []GraphEnd{}
	for e in inner {
		out << m.leaf_ends(e.proto, e.port, delegations, depth + 1)
	}
	return out
}

// connection_graph lists the connections of the instantiated compositions, sorted.
pub fn (m &Model) connection_graph(opt CheckOptions) []Link {
	all_comps := m.component_types().filter(m.doc(it).name(it.node) == 'COMPOSITION-SW-COMPONENT-TYPE')
	comps := m.instantiated_compositions(all_comps)
	delegations := m.delegations_of(comps)
	mut ports_cache := PortCache{}
	mut links := []Link{}
	mut connected := map[string]bool{}
	mut protos := map[string]Ref{}
	for comp in comps {
		for f in m.fragments_of(comp) {
			if list := m.child(f, 'COMPONENTS') {
				for proto in m.identifiables_under(list) {
					protos[m.path(proto)] = proto
				}
			}
			conns := m.child(f, 'CONNECTORS') or { continue }
			for c in m.identifiables_under(conns) {
				if m.doc(c).name(c.node) != 'ASSEMBLY-SW-CONNECTOR' {
					continue
				}
				pc, pp, rc, rp := m.connector_ends(c, opt) or {
					links << Link{
						status:    'dangling'
						connector: m.path(c)
					}
					continue
				}
				for p in m.leaf_ends(pc, pp, delegations, 0) {
					for r in m.leaf_ends(rc, rp, delegations, 0) {
						if !p.open {
							connected[m.end_key(p.proto, p.port)] = true
						}
						if !r.open {
							connected[m.end_key(r.proto, r.port)] = true
						}
						links << Link{
							status:    if p.open || r.open { 'open' } else { 'connected' }
							provider:  m.graph_port(p.proto, p.port)
							requester: m.graph_port(r.proto, r.port)
							iface:     m.graph_iface(r.proto, r.port, mut ports_cache)
							connector: m.path(c)
						}
					}
				}
			}
		}
	}
	mapped := m.leaf_keys(m.signal_mapped_ports().keys(), delegations)
	mut terminated := map[string]bool{}
	if opt.unconnected != '' {
		for comp in comps {
			for k in m.leaf_keys(m.ports_left_open(comp, opt.unconnected), delegations).keys() {
				terminated[k] = true
			}
		}
	}
	for _, proto in protos {
		typ := m.target(proto, 'TYPE-TREF') or { continue }
		if m.doc(typ).name(typ.node) == 'COMPOSITION-SW-COMPONENT-TYPE' {
			continue
		}
		for p in m.ports_of(typ) {
			key := m.end_key(proto, p.port)
			if key in connected {
				continue
			}
			status := if key in mapped {
				'mapped'
			} else if key in terminated {
				'terminated'
			} else if p.requires() {
				'unfed'
			} else {
				'unused'
			}
			name := m.graph_port(proto, p.port)
			links << Link{
				status:    status
				provider:  if p.provides() { name } else { '' }
				requester: if p.provides() { '' } else { name }
				iface:     p.iface
			}
		}
	}
	links.sort_with_compare(fn (a &Link, b &Link) int {
		ka := '${a.provider}\t${a.requester}\t${a.status}\t${a.connector}'
		kb := '${b.provider}\t${b.requester}\t${b.status}\t${b.connector}'
		return if ka < kb {
			-1
		} else if ka > kb {
			1
		} else {
			0
		}
	})
	return links
}

fn (m &Model) graph_port(proto Ref, port Ref) string {
	return '${m.path(proto)}.${m.short_name(port)}'
}

// graph_iface is the interface path of a port of a prototype's type.
fn (m &Model) graph_iface(proto Ref, port Ref, mut cache PortCache) string {
	typ := m.target(proto, 'TYPE-TREF') or { return '' }
	tp := m.path(typ)
	if tp !in cache.by_type {
		cache.by_type[tp] = m.ports_of(typ)
	}
	pp := m.path(port)
	for p in cache.by_type[tp] {
		if m.path(p.port) == pp {
			return p.iface
		}
	}
	return ''
}

// leaf_keys follows end keys (prototype|port) down the delegations to atomic ports.
fn (m &Model) leaf_keys(keys []string, delegations map[string][]InnerEnd) map[string]bool {
	mut out := map[string]bool{}
	for k in keys {
		i := k.index('|') or { continue }
		proto := m.find(k[..i]) or { continue }
		port := m.find(k[i + 1..]) or { continue }
		for e in m.leaf_ends(proto, port, delegations, 0) {
			if !e.open {
				out[m.end_key(e.proto, e.port)] = true
			}
		}
	}
	return out
}

const graph_page = $embed_file('graph.html')

// graph_html is a self-contained web page that shows the connection graph: pick a component,
// see who provides to it and who it provides to, click a connection for its ports.
pub fn (m &Model) graph_html(links []Link) string {
	mut rows := []string{cap: links.len}
	for l in links {
		cells := [l.status, l.provider, l.requester, l.iface, l.connector].map(json_text)
		rows << '[' + cells.join(',') + ']'
	}
	return graph_page.to_string().replace('/*DATA*/[]', '[' + rows.join(',\n') + ']')
}

fn json_text(s string) string {
	return '"' + s.replace('\\', '\\\\').replace('"', '\\"').replace('<', '\\u003c') + '"'
}
