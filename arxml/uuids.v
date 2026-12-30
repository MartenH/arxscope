module arxml

// Duplicated UUIDs: one UUID on elements at different paths, which a tool that
// follows UUIDs takes for one element.
//
// A UUID names one element for good, whatever it is renamed to, so two elements at different
// paths cannot share one: a copy kept its original's (a cloned component, an exported twin of
// a package).
//
// An element that several files give is one element: the first copy in load order that has a UUID
// gives it.
//
// ECUC values and definitions are left out: a container made from a pre-configuration keeps that
// one's UUID, and a vendor's module definition the UUIDs of the standard one it refines.
pub struct UuidFinding {
pub:
	uuid string
	at   []Ref // the elements that carry it, one per path, in load order
}

// UuidAt is an element and the hash of its UUID: what check_uuids sorts, 16 bytes an element.
struct UuidAt {
	hash u64
	at   Ref
}

// uuid is r's UUID attribute, '' when it has none.
pub fn (m &Model) uuid(r Ref) string {
	id := m.names[r.doc].uuid
	if id == no_id {
		return ''
	}
	return m.docs[r.doc].attr_by_id(r.node, id) or { '' }
}

// uuid_holder is the copy of first's element whose UUID counts: the first that has one.
fn (m &Model) uuid_holder(first Ref) Ref {
	if m.uuid(first).len > 0 {
		return first
	}
	for c in m.later[pack(first)] or { return first } {
		if m.uuid(c).len > 0 {
			return c
		}
	}
	return first
}

// check_uuids lists every UUID that elements at two or more paths carry, in the order of the
// first of them.
pub fn (m &Model) check_uuids() []UuidFinding {
	mut all := []UuidAt{cap: m.paths}
	mut skip := []bool{}
	for di, d in m.docs {
		sn := m.names[di].short_name
		if sn == no_id {
			continue
		}
		skip.clear()
		for id in 0 .. d.tab.len() {
			skip << d.tab.name(u32(id)).starts_with('ECUC-')
		}
		// the identifiable elements, as identifiables_of finds them: a SHORT-NAME first child
		n := u32(d.tag.len)
		for j := u32(2); j < n; j++ {
			if d.tag[j] != sn || j != d.parent[j] + 1 {
				continue
			}
			r := Ref{
				doc:  u32(di)
				node: d.parent[j]
			}
			if skip[d.tag[r.node]] || m.is_later_fragment(r) {
				continue
			}
			holder := m.uuid_holder(r)
			u := m.uuid(holder)
			if u.len > 0 {
				all << UuidAt{
					hash: fnv_extend(fnv_offset, u.str, u.len)
					at:   holder
				}
			}
		}
	}
	all.sort_with_compare(fn (a &UuidAt, b &UuidAt) int {
		if a.hash != b.hash {
			return if a.hash < b.hash { -1 } else { 1 }
		}
		pa, pb := pack(a.at), pack(b.at)
		return if pa < pb {
			-1
		} else if pa > pb {
			1
		} else {
			0
		}
	})
	mut out := []UuidFinding{}
	mut i := 0
	for i < all.len {
		mut j := i + 1
		for j < all.len && all[j].hash == all[i].hash {
			j++
		}
		if j - i > 1 {
			m.add_uuid_findings(all[i..j], mut out)
		}
		i = j
	}
	out.sort_with_compare(fn (a &UuidFinding, b &UuidFinding) int {
		pa, pb := pack(a.at[0]), pack(b.at[0])
		return if pa < pb {
			-1
		} else if pa > pb {
			1
		} else {
			0
		}
	})
	return out
}

// add_uuid_findings turns a run of elements whose UUIDs hash alike into findings: one, unless
// two different UUIDs share the hash.
fn (m &Model) add_uuid_findings(run []UuidAt, mut out []UuidFinding) {
	u := m.uuid(run[0].at)
	if run.all(m.uuid(it.at) == u) {
		out << UuidFinding{
			uuid: u
			at:   run.map(it.at)
		}
		return
	}
	mut by := map[string][]Ref{}
	mut order := []string{}
	for x in run {
		v := m.uuid(x.at)
		if v !in by {
			order << v
		}
		by[v] << x.at
	}
	for v in order {
		if by[v].len > 1 {
			out << UuidFinding{
				uuid: v
				at:   by[v]
			}
		}
	}
}
