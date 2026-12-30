module arxml

// What the RTE sees: compositions are flattened away, so what matters is whether every
// required port of every atomic component is fed. A port is fed when
//   - an assembly connector (or a service connector) names it,
//   - a system data mapping maps it to a bus signal,
//   - it is marked unconnected on purpose (CheckOptions.unconnected), or
//   - a delegation connects it to an outer port of its composition that is fed, at some
//     prototype of that composition one level up.
// Ports of compositions are not reported here: they are wiring, not endpoints. A composition
// port that nothing delegates inwards is an orphan, dead but harmless.
pub struct FeedCheck {
pub:
	ports     int            // required ports of atomic component prototypes
	unfed     []PortInstance // of those, ports nothing feeds
	open      int            // of the unfed, ports delegated from a composition port nothing feeds
	orphans   int            // required ports of compositions that delegate nowhere inside
	orphan_of map[string]int // composition path -> orphan count
}

struct OuterEnd {
	comp string // composition path
	port string // port path
}

struct Feeds {
	direct    map[string]bool
	mapped    map[string]bool
	up        map[string][]OuterEnd // inner end -> the outer ports delegated to it
	instances map[string][]string   // composition path -> paths of its prototypes
mut:
	memo map[string]u8 // 1 in progress, 2 fed, 3 not fed
}

fn (mut f Feeds) fed(key string, depth int) bool {
	if key in f.direct || key in f.mapped {
		return true
	}
	match f.memo[key] or { 0 } {
		1 { return false } // a delegation cycle feeds nothing
		2 { return true }
		3 { return false }
		else {}
	}
	if depth > 64 {
		return false
	}
	f.memo[key] = 1
	mut yes := false
	outer: for o in f.up[key] or { []OuterEnd{} } {
		for proto in f.instances[o.comp] or { []string{} } {
			if f.fed('${proto}|${o.port}', depth + 1) {
				yes = true
				break outer
			}
		}
	}
	f.memo[key] = if yes { u8(2) } else { u8(3) }
	return yes
}

pub fn (m &Model) check_feeds(opt CheckOptions) FeedCheck {
	all_comps := m.component_types().filter(m.doc(it).name(it.node) == 'COMPOSITION-SW-COMPONENT-TYPE')
	comps := m.instantiated_compositions(all_comps)
	mut direct := map[string]bool{}
	mut dangling := []Dangling{} // reported by check_compositions
	mut up := map[string][]OuterEnd{}
	mut instances := map[string][]string{}
	mut protos := []PortInstance{} // composition and prototype, port unset
	mut seen := map[string]bool{}
	for comp in comps {
		for fr in m.fragments_of(comp) {
			if conns := m.child(fr, 'CONNECTORS') {
				for c in m.identifiables_under(conns) {
					if m.doc(c).name(c.node) == 'ASSEMBLY-SW-CONNECTOR' {
						m.mark_connector(comp, c, opt, mut direct, mut dangling)
					}
				}
			}
			if list := m.child(fr, 'COMPONENTS') {
				for proto in m.identifiables_under(list) {
					pp := m.path(proto)
					if pp in seen {
						continue
					}
					seen[pp] = true
					typ := m.target(proto, 'TYPE-TREF') or { continue }
					instances[m.path(typ)] << pp
					protos << PortInstance{
						composition: comp
						prototype:   proto
					}
				}
			}
		}
	}
	if opt.unconnected != '' {
		for comp in comps {
			for k in m.ports_left_open(comp, opt.unconnected) {
				direct[k] = true
			}
		}
	}
	delegations := m.delegations_of(comps)
	for outer, inners in delegations {
		i := outer.index('|') or { continue }
		o := OuterEnd{outer[..i], outer[i + 1..]}
		for e in inners {
			up[m.end_key(e.proto, e.port)] << o
		}
	}
	mut f := Feeds{
		direct:    direct
		mapped:    m.signal_mapped_ports()
		up:        up
		instances: instances
	}
	mut n := 0
	mut open := 0
	mut unfed := []PortInstance{}
	for pi in protos {
		typ := m.target(pi.prototype, 'TYPE-TREF') or { continue }
		if m.doc(typ).name(typ.node) == 'COMPOSITION-SW-COMPONENT-TYPE' {
			continue
		}
		for p in m.ports_of(typ) {
			if !p.requires() {
				continue
			}
			n++
			key := m.end_key(pi.prototype, p.port)
			if f.fed(key, 0) {
				continue
			}
			if key in up {
				open++
			}
			unfed << PortInstance{
				composition: pi.composition
				prototype:   pi.prototype
				port:        p
			}
		}
	}
	mut orphans := 0
	mut orphan_of := map[string]int{}
	for comp in comps {
		for p in m.ports_of(comp) {
			if p.requires() && m.end_key(comp, p.port) !in delegations {
				orphans++
				orphan_of[m.path(comp)]++
			}
		}
	}
	return FeedCheck{
		ports:     n
		unfed:     unfed
		open:      open
		orphans:   orphans
		orphan_of: orphan_of
	}
}
