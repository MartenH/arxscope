module arxml

// Port connectivity, two ways.
//
// By connectors (`check_compositions`), the AUTOSAR way: in each composition, a port of a
// component prototype is connected when an assembly or delegation connector names it, and the
// composition's own ports when a delegation or pass-through connector does.
//
// By name (`check_ports_by_name`), the way an integration that generates its compositions
// wires them: a required port connects to the provided port of another component type with the
// same port name and the same interface short name. Each component usually carries its own
// copy of an interface, so the check also compares the two copies: the provider's must have
// every element the requirer's has, with the same type and properties (references compared by
// their target's short name, documentation ignored).

pub enum PortDirection {
	provided
	required
	both // a PR-PORT-PROTOTYPE
}

pub struct Port {
pub:
	component  Ref // the component type that declares it
	port       Ref
	dir        PortDirection
	iface      string // interface path, as the port references it
	iface_kind string // DEST of that reference: SENDER-RECEIVER-INTERFACE, ...
}

pub fn (p Port) requires() bool {
	return p.dir != .provided
}

pub fn (p Port) provides() bool {
	return p.dir != .required
}

// elements lists every element named `name` in the model, in load order.
pub fn (m &Model) elements(name string) []Ref {
	mut out := []Ref{}
	for di, d in m.docs {
		id := d.name_id(name) or { continue }
		for i in 2 .. d.len() {
			if d.tag[i] == id {
				out << Ref{
					doc:  u32(di)
					node: u32(i)
				}
			}
		}
	}
	return out
}

// component_types lists every *-SW-COMPONENT-TYPE, compositions included: one per path, the
// first fragment of one split across files.
pub fn (m &Model) component_types() []Ref {
	mut out := []Ref{}
	for di, d in m.docs {
		mut is_type := []bool{len: d.tab.len()}
		for id in 0 .. d.tab.len() {
			name := d.tab.name(u32(id))
			is_type[id] = name.ends_with('-SW-COMPONENT-TYPE')
		}
		for i in 2 .. d.len() {
			r := Ref{
				doc:  u32(di)
				node: u32(i)
			}
			if is_type[d.tag[i]] && m.is_identifiable(r) && !m.is_later_fragment(r) {
				out << r
			}
		}
	}
	return out
}

// ports_of lists the ports a component type declares, in all its fragments.
pub fn (m &Model) ports_of(c Ref) []Port {
	mut out := []Port{}
	mut seen := map[string]bool{}
	for f in m.fragments_of(c) {
		list := m.child(f, 'PORTS') or { continue }
		d := m.doc(f)
		for p in m.identifiables_under(list) {
			dir, tref := match d.name(p.node) {
				'P-PORT-PROTOTYPE' { PortDirection.provided, 'PROVIDED-INTERFACE-TREF' }
				'R-PORT-PROTOTYPE' { PortDirection.required, 'REQUIRED-INTERFACE-TREF' }
				'PR-PORT-PROTOTYPE' { PortDirection.both, 'PROVIDED-REQUIRED-INTERFACE-TREF' }
				else { continue }
			}
			name := m.short_name(p)
			if name in seen {
				continue
			}
			t := m.child(p, tref) or { continue }
			seen[name] = true
			out << Port{
				component:  c
				port:       p
				dir:        dir
				iface:      d.text(t.node).trim_space()
				iface_kind: m.dest(t)
			}
		}
	}
	return out
}

pub fn (m &Model) port_name(p Port) string {
	return '${m.short_name(p.component)}.${m.short_name(p.port)}'
}

// --- by name ---------------------------------------------------------------------------------

pub enum PortStatus {
	connected
	unconnected // no provider
	ambiguous   // providers in more than one component type
	mismatch    // one provider, whose interface copy differs from the requirer's
}

pub struct PortResult {
pub:
	port        Port
	status      PortStatus
	providers   []Port
	differences []FactChange // mismatch: key, requirer's value (old), provider's (new)
}

pub struct NameCheck {
pub:
	harmless   int // differences skipped as harmless (NameOptions.skip_harmless)
	components int
	ports      []Port
	results    []PortResult // one per required port, in load order
	unused     []Port       // provided ports no required port matches
}

// Interface copies are compared on what affects the connection, not on documentation.
const iface_compare = FactOptions{
	nested:           true
	ref_names:        true
	ignore_attrs:     ['UUID', 'T', 'S']
	ignore_elems:     ['ADMIN-DATA', 'DESC', 'INTRODUCTION', 'ANNOTATIONS', 'LONG-NAME']
	lone_items_plain: true
}

fn match_key(m &Model, p Port) string {
	return '${m.short_name(p.port)}|${p.iface.all_after_last('/')}'
}

@[params]
pub struct NameOptions {
pub:
	// Skip differences that do not change the connection: calibration access, a default
	// against absent (IS-SERVICE false, SW-IMPL-POLICY STANDARD, SERVER-ARGUMENT-IMPL-POLICY
	// USE-ARGUMENT-TYPE), an invalidation policy that never invalidates against none, an empty
	// wrapper against none, and two data types of the same C shape (an application type by the
	// implementation type a DATA-TYPE-MAP maps it to; enum literals aside, which the RTE writes
	// per component).
	skip_harmless bool
}

pub fn (m &Model) check_ports_by_name(opt NameOptions) NameCheck {
	types := m.component_types().filter(m.doc(it).name(it.node) != 'COMPOSITION-SW-COMPONENT-TYPE')
	mut ports := []Port{}
	for c in types {
		ports << m.ports_of(c)
	}
	mut providers := map[string][]Port{}
	mut requirers := map[string][]Ref{} // match key -> components with such a required port
	for p in ports {
		if p.provides() {
			providers[match_key(m, p)] << p
		}
		if p.requires() {
			requirers[match_key(m, p)] << p.component
		}
	}
	mut facts := map[string]map[string]string{} // interface path -> its facts, computed once
	mut results := []PortResult{}
	shapes := if opt.skip_harmless { m.type_shapes() } else { map[string]string{} }
	mut n_harmless := 0
	for p in ports {
		if !p.requires() {
			continue
		}
		key := match_key(m, p)
		others := (providers[key] or { []Port{} }).filter(it.component != p.component)
		mut owners := map[string]bool{}
		for o in others {
			owners[m.path(o.component)] = true
		}
		if others.len == 0 {
			results << PortResult{
				port:   p
				status: .unconnected
			}
			continue
		}
		if owners.len > 1 {
			results << PortResult{
				port:      p
				status:    .ambiguous
				providers: others
			}
			continue
		}
		q := others[0]
		if p.iface !in facts {
			facts[p.iface] = m.iface_facts(p.iface)
		}
		if q.iface !in facts {
			facts[q.iface] = m.iface_facts(q.iface)
		}
		all := required_differences(facts[p.iface], facts[q.iface])
		diffs := if opt.skip_harmless {
			all.filter(!harmless(it, all, shapes))
		} else {
			all
		}
		n_harmless += all.len - diffs.len
		results << PortResult{
			port:        p
			status:      if diffs.len == 0 { PortStatus.connected } else { PortStatus.mismatch }
			providers:   others
			differences: diffs
		}
	}
	// a provided port is used when another component requires it: by-name matching never
	// connects a component to itself
	mut unused := []Port{}
	for p in ports {
		if p.dir != .provided {
			continue
		}
		users := requirers[match_key(m, p)] or { []Ref{} }
		if !users.any(it != p.component) {
			unused << p
		}
	}
	return NameCheck{
		harmless:   n_harmless
		components: types.len
		ports:      ports
		results:    results
		unused:     unused
	}
}

// type_shapes is the C shape (without enum literals) of every implementation data type, and of
// every application data type a DATA-TYPE-MAP maps to one, by short name: interface facts name
// types by short name. Two type names with the same shape are the same type to the RTE.
fn (m &Model) type_shapes() map[string]string {
	mut out := map[string]string{}
	for r in m.elements('IMPLEMENTATION-DATA-TYPE') {
		n := m.short_name(r)
		if n !in out {
			out[n] = without_enums(m.c_shape(r, 0))
		}
	}
	for r in m.elements('DATA-TYPE-MAP') {
		a := m.target(r, 'APPLICATION-DATA-TYPE-REF') or { continue }
		i := m.target(r, 'IMPLEMENTATION-DATA-TYPE-REF') or { continue }
		an := m.short_name(a)
		if an !in out {
			out[an] = without_enums(m.c_shape(i, 0))
		}
	}
	return out
}

fn same_shape(a ?string, b ?string, shapes map[string]string) bool {
	sa := shapes[a or { return false }] or { return false }
	sb := shapes[b or { return false }] or { return false }
	return sa == sb
}

// harmless tells a difference that does not change the connection (see NameOptions).
fn harmless(f FactChange, all []FactChange, shapes map[string]string) bool {
	leaf := f.key.all_after_last('/')
	if leaf == 'SW-CALIBRATION-ACCESS' {
		return true
	}
	// an invalidation policy that never invalidates (DONT-INVALIDATE) is the same as none
	// key: INVALIDATION-POLICYS/INVALIDATION-POLICY[{hash}]/...; the policy is the item
	if i := f.key.index('INVALIDATION-POLICYS/') {
		start := i + 'INVALIDATION-POLICYS/'.len
		if j := f.key[start..].index('/') {
			policy := f.key[..start + j]
			for g in all {
				if g.key == '${policy}/HANDLE-INVALID' {
					return (g.old or { 'DONT-INVALIDATE' }) == 'DONT-INVALIDATE'
						&& (g.new or { 'DONT-INVALIDATE' }) == 'DONT-INVALIDATE'
				}
			}
		}
	}
	// absent is the AUTOSAR default
	for d in [['IS-SERVICE', 'false'], ['SW-IMPL-POLICY', 'STANDARD'],
		['SERVER-ARGUMENT-IMPL-POLICY', 'USE-ARGUMENT-TYPE']] {
		if leaf == d[0] && (f.old or { d[1] }) == d[1] && (f.new or { d[1] }) == d[1] {
			return true
		}
	}
	// an empty wrapper (SW-DATA-DEF-PROPS-VARIANTS left with nothing in it) against none: what
	// is inside is compared on its own keys
	if (f.old or { '' }) == '' && (f.new or { '' }) == '' {
		return true
	}
	if leaf == 'TYPE-TREF' {
		return same_shape(f.old, f.new, shapes)
	}
	if leaf == 'TYPE-TREF@DEST' {
		// the DEST differs for an application type against an implementation type of the same shape
		base := f.key.all_before_last('@')
		for g in all {
			if g.key == base {
				return same_shape(g.old, g.new, shapes)
			}
		}
	}
	return false
}

fn (m &Model) iface_facts(path string) map[string]string {
	r := m.find(path) or {
		return {
			'<interface>': 'not found: ${path}'
		}
	}
	return m.fact_map(r, iface_compare)
}

// required_differences lists what the requirer's interface has that the provider's lacks or
// has otherwise. A provider may offer more.
fn required_differences(req map[string]string, prov map[string]string) []FactChange {
	mut out := []FactChange{}
	for k, v in req {
		if pv := prov[k] {
			if pv != v {
				out << FactChange{
					key: k
					old: v
					new: pv
				}
			}
		} else {
			out << FactChange{
				key: k
				old: v
			}
		}
	}
	return out
}

// --- by connectors ---------------------------------------------------------------------------

// PortInstance is a port in a composition: of one of its component prototypes, or (prototype
// == composition) of the composition itself.
pub struct PortInstance {
pub:
	composition Ref
	prototype   Ref
	port        Port
}

pub struct CompositionCheck {
pub:
	compositions int
	skipped      int // composition types a SYSTEM's root composition does not instantiate
	terminated   int // ports marked as deliberately unconnected (CheckOptions.unconnected)
	mapped       int // ports a SYSTEM data mapping maps to a signal (connected to the bus)
	inward       int // of the unconnected: composition prototype ports delegated inwards, but not to a mapped port
	prototypes   int
	connectors   int
	unconnected  []PortInstance // required ports no connector names
	unused       []PortInstance // provided ports no connector names
	dangling     []Dangling
}

// Dangling is a connector end, or a prototype's type, that does not resolve.
pub struct Dangling {
pub:
	at   Ref
	text string // the path of the connector or prototype, and what is missing
}

// dangling is what is missing at r: in a connector or a prototype, or that itself.
fn (m &Model) dangling(r Ref, what string) Dangling {
	mut owner := r
	if !m.is_identifiable(r) {
		owner = m.parent_identifiable(r) or { r }
	}
	return Dangling{
		at:   r
		text: '${m.path(owner)}: ${what}'
	}
}

// end_key names a connector end, or a port of a prototype, by paths: (prototype or composition,
// port). Paths, not nodes, so the ends of a composition split across files, or defined twice,
// meet the ports they name.
fn (m &Model) end_key(context Ref, port Ref) string {
	return '${m.path(context)}|${m.path(port)}'
}

// target resolves the reference child `name` of r.
fn (m &Model) target(r Ref, name string) ?Ref {
	c := m.child(r, name)?
	t, status := m.lookup(c)
	if status != .resolved {
		return none
	}
	return t
}

pub fn (m &Model) check_compositions(opt CheckOptions) CompositionCheck {
	mut unconnected := []PortInstance{}
	mut unused := []PortInstance{}
	mut dangling := []Dangling{}
	mut n_comp := 0
	mut n_proto := 0
	mut n_conn := 0
	all_comps := m.component_types().filter(m.doc(it).name(it.node) == 'COMPOSITION-SW-COMPONENT-TYPE')
	comps := m.instantiated_compositions(all_comps)
	// First every end every connector names, in every fragment of every composition. One map
	// for all: an end is keyed by paths, and a prototype's path names its composition. A
	// service connector (CheckOptions) sits in the top-level composition but names a requester
	// prototype in a nested one.
	mut wired := map[string]bool{}
	for comp in comps {
		for f in m.fragments_of(comp) {
			conns := m.child(f, 'CONNECTORS') or { continue }
			for c in m.identifiables_under(conns) {
				n_conn++
				m.mark_connector(comp, c, opt, mut wired, mut dangling)
			}
		}
	}
	mut terminated := map[string]bool{}
	if opt.unconnected != '' {
		for comp in comps {
			for k in m.ports_left_open(comp, opt.unconnected) {
				terminated[k] = true
			}
		}
	}
	mapped := m.signal_mapped_ports()
	delegations := m.delegations_of(comps)
	mut n_term := 0
	mut n_mapped := 0
	mut n_inward := 0
	for comp in comps {
		n_comp++
		frags := m.fragments_of(comp)
		// then every port of every prototype, and of the composition itself
		mut protos := map[string]Ref{}
		for f in frags {
			list := m.child(f, 'COMPONENTS') or { continue }
			for proto in m.identifiables_under(list) {
				pp := m.path(proto)
				if pp !in protos {
					protos[pp] = proto
				}
			}
		}
		for _, proto in protos {
			n_proto++
			typ := m.target(proto, 'TYPE-TREF') or {
				dangling << m.dangling(proto, 'TYPE-TREF does not resolve')
				continue
			}
			typ_is_comp := m.doc(typ).name(typ.node) == 'COMPOSITION-SW-COMPONENT-TYPE'
			for p in m.ports_of(typ) {
				key := m.end_key(proto, p.port)
				if key in wired {
					continue
				}
				if key in terminated {
					n_term++
					continue
				}
				if key in mapped {
					n_mapped++
					continue
				}
				// A port of a composition prototype that nothing at this level connects is
				// still connected to the bus when the composition delegates it inwards to a
				// port a data mapping maps to a signal. Otherwise it is open: whatever is
				// delegated to it inside goes nowhere.
				if typ_is_comp {
					outer := m.end_key(typ, p.port)
					if outer in delegations {
						if m.reaches_mapping(outer, delegations, mapped, 0) {
							n_mapped++
							continue
						}
						n_inward++
					}
				}
				inst := PortInstance{
					composition: comp
					prototype:   proto
					port:        p
				}
				if p.requires() {
					unconnected << inst
				} else {
					unused << inst
				}
			}
		}
		for p in m.ports_of(comp) {
			if m.end_key(comp, p.port) in wired {
				continue
			}
			inst := PortInstance{
				composition: comp
				prototype:   comp
				port:        p
			}
			if p.requires() {
				unconnected << inst
			} else {
				unused << inst
			}
		}
	}
	return CompositionCheck{
		compositions: n_comp
		skipped:      all_comps.len - comps.len
		terminated:   n_term
		mapped:       n_mapped
		inward:       n_inward
		prototypes:   n_proto
		connectors:   n_conn
		unconnected:  unconnected
		unused:       unused
		dangling:     dangling
	}
}

// instantiated_compositions narrows `all` to the compositions a SYSTEM's root software
// composition (ROOT-SOFTWARE-COMPOSITIONS, SOFTWARE-COMPOSITION-TREF) instantiates, itself
// included, down through prototypes typed by compositions. A model without a root keeps all:
// a component library is checked as a whole.
fn (m &Model) instantiated_compositions(all []Ref) []Ref {
	mut queue := []Ref{}
	for r in m.elements('SOFTWARE-COMPOSITION-TREF') {
		t, status := m.lookup(r)
		if status == .resolved {
			queue << t
		}
	}
	if queue.len == 0 {
		return all
	}
	mut seen := map[string]bool{}
	for queue.len > 0 {
		comp := queue.pop()
		cp := m.path(comp)
		if cp in seen {
			continue
		}
		seen[cp] = true
		for f in m.fragments_of(comp) {
			list := m.child(f, 'COMPONENTS') or { continue }
			for proto in m.identifiables_under(list) {
				typ := m.target(proto, 'TYPE-TREF') or { continue }
				if m.doc(typ).name(typ.node) == 'COMPOSITION-SW-COMPONENT-TYPE' {
					queue << typ
				}
			}
		}
	}
	return all.filter(m.path(it) in seen)
}

fn (m &Model) mark_connector(comp Ref, c Ref, opt CheckOptions, mut wired map[string]bool, mut dangling []Dangling) {
	kind := m.doc(c).name(c.node)
	match kind {
		'ASSEMBLY-SW-CONNECTOR' {
			for e in [['PROVIDER-IREF', 'TARGET-P-PORT-REF'], ['REQUESTER-IREF', 'TARGET-R-PORT-REF']] {
				iref := m.child(c, e[0]) or {
					// a service connector (CheckOptions) is one-sided: its admin data
					// names the other end
					if opt.service_connector != '' {
						if sdg := m.service_connector_sdg(c, opt.service_connector) {
							m.mark_service_end(sdg, opt.service_connector, mut wired, mut dangling)
							continue
						}
					}
					dangling << m.dangling(c, '${kind} has no ${e[0]}')
					continue
				}
				m.mark_end(iref, e[1], mut wired, mut dangling)
			}
		}
		'DELEGATION-SW-CONNECTOR' {
			if inner := m.child(c, 'INNER-PORT-IREF') {
				for e in [['R-PORT-IN-COMPOSITION-INSTANCE-REF', 'TARGET-R-PORT-REF'],
					['P-PORT-IN-COMPOSITION-INSTANCE-REF', 'TARGET-P-PORT-REF'],
					['PR-PORT-IN-COMPOSITION-INSTANCE-REF', 'TARGET-PR-PORT-REF']] {
					if x := m.child(inner, e[0]) {
						m.mark_end(x, e[1], mut wired, mut dangling)
					}
				}
			} else {
				dangling << m.dangling(c, '${kind} has no INNER-PORT-IREF')
			}
			m.mark_outer(comp, c, 'OUTER-PORT-REF', mut wired, mut dangling)
		}
		'PASS-THROUGH-SW-CONNECTOR' {
			m.mark_outer(comp, c, 'PROVIDED-OUTER-PORT-REF', mut wired, mut dangling)
			m.mark_outer(comp, c, 'REQUIRED-OUTER-PORT-REF', mut wired, mut dangling)
		}
		else {}
	}
}

// service_connector_sdg is the SDG with this GID in a connector's ADMIN-DATA, if any.
fn (m &Model) service_connector_sdg(c Ref, gid string) ?Ref {
	admin := m.child(c, 'ADMIN-DATA')?
	sdgs := m.child(admin, 'SDGS')?
	d := m.doc(c)
	for s in d.children(sdgs.node) {
		if d.name(s) == 'SDG' && (d.attr(s, 'GID') or { '' }) == gid {
			return Ref{
				doc:  c.doc
				node: s
			}
		}
	}
	return none
}

// service_end is the end a service connector's SDG names: its SDX-REFs are the composition, the
// component prototypes from there down to the application component, and its port. `provides`
// tells which side it is (a P- or PR-PORT-PROTOTYPE).
pub fn (m &Model) service_end(sdg Ref) ?(Ref, Ref, bool) {
	d := m.doc(sdg)
	mut ctx := Ref{}
	mut port := Ref{}
	mut have_ctx := false
	mut have_port := false
	mut provides := false
	for x in d.children(sdg.node) {
		if d.name(x) != 'SDX-REF' {
			continue
		}
		r := Ref{
			doc:  sdg.doc
			node: x
		}
		dest := m.dest(r)
		if dest != 'SW-COMPONENT-PROTOTYPE' && !dest.ends_with('-PORT-PROTOTYPE') {
			continue
		}
		t, status := m.lookup(r)
		if status != .resolved {
			return none
		}
		if dest == 'SW-COMPONENT-PROTOTYPE' {
			ctx, have_ctx = t, true
		} else {
			port, have_port = t, true
			provides = dest != 'R-PORT-PROTOTYPE'
		}
	}
	if !have_ctx || !have_port {
		return none
	}
	return ctx, port, provides
}

fn (m &Model) mark_service_end(sdg Ref, gid string, mut wired map[string]bool, mut dangling []Dangling) {
	ctx, port, _ := m.service_end(sdg) or {
		dangling << m.dangling(sdg, '${gid} end does not resolve')
		return
	}
	wired[m.end_key(ctx, port)] = true
}

// signal_mapped_ports lists the (prototype, port) ends the SYSTEMs' DATA-MAPPINGS map to signals
// (SENDER-RECEIVER-TO-SIGNAL(-GROUP)-MAPPING, CLIENT-SERVER-TO-SIGNAL-MAPPING, ...): every
// instance reference there with a CONTEXT-PORT-REF, at its innermost CONTEXT-COMPONENT-REF.
fn (m &Model) signal_mapped_ports() map[string]bool {
	mut out := map[string]bool{}
	for dm in m.elements('DATA-MAPPINGS') {
		d := m.doc(dm)
		for i := dm.node + 1; i < d.end[dm.node]; i++ {
			if !d.is_element(i) || d.name(i) != 'CONTEXT-PORT-REF' {
				continue
			}
			iref := d.parent[i]
			mut ctx := Ref{}
			mut have_ctx := false
			for c in d.children(iref) {
				if d.name(c) == 'CONTEXT-COMPONENT-REF' {
					t, status := m.lookup(Ref{ doc: dm.doc, node: c })
					if status == .resolved {
						ctx, have_ctx = t, true
					}
				}
			}
			port, status := m.lookup(Ref{ doc: dm.doc, node: i })
			if have_ctx && status == .resolved {
				out[m.end_key(ctx, port)] = true
			}
		}
	}
	return out
}

// InnerEnd is where a delegation connector leads from a composition's own port: an inner
// prototype and its port.
struct InnerEnd {
	proto Ref
	port  Ref
}

// delegations_of maps each composition's own port (end_key(composition, port)) to the inner ends
// its delegation connectors name.
fn (m &Model) delegations_of(comps []Ref) map[string][]InnerEnd {
	mut out := map[string][]InnerEnd{}
	for comp in comps {
		for f in m.fragments_of(comp) {
			conns := m.child(f, 'CONNECTORS') or { continue }
			for c in m.identifiables_under(conns) {
				if m.doc(c).name(c.node) != 'DELEGATION-SW-CONNECTOR' {
					continue
				}
				outer := m.target(c, 'OUTER-PORT-REF') or { continue }
				inner := m.child(c, 'INNER-PORT-IREF') or { continue }
				for e in [['R-PORT-IN-COMPOSITION-INSTANCE-REF', 'TARGET-R-PORT-REF'],
					['P-PORT-IN-COMPOSITION-INSTANCE-REF', 'TARGET-P-PORT-REF'],
					['PR-PORT-IN-COMPOSITION-INSTANCE-REF', 'TARGET-PR-PORT-REF']] {
					x := m.child(inner, e[0]) or { continue }
					proto := m.target(x, 'CONTEXT-COMPONENT-REF') or { continue }
					port := m.target(x, e[1]) or { continue }
					out[m.end_key(comp, outer)] << InnerEnd{proto, port}
				}
			}
		}
	}
	return out
}

// reaches_mapping follows delegations inwards from a composition's own port and reports whether
// one of the ports they reach is mapped to a signal.
fn (m &Model) reaches_mapping(outer string, delegations map[string][]InnerEnd, mapped map[string]bool, depth int) bool {
	if depth > 32 {
		return false
	}
	for e in delegations[outer] or { return false } {
		if m.end_key(e.proto, e.port) in mapped {
			return true
		}
		typ := m.target(e.proto, 'TYPE-TREF') or { continue }
		if m.doc(typ).name(typ.node) == 'COMPOSITION-SW-COMPONENT-TYPE'
			&& m.reaches_mapping(m.end_key(typ, e.port), delegations, mapped, depth + 1) {
			return true
		}
	}
	return false
}

// ports_left_open lists the (prototype, port) ends a composition's admin-data groups with this
// GID mark as deliberately unconnected.
fn (m &Model) ports_left_open(comp Ref, gid string) []string {
	mut out := []string{}
	for f in m.fragments_of(comp) {
		admin := m.child(f, 'ADMIN-DATA') or { continue }
		sdgs := m.child(admin, 'SDGS') or { continue }
		d := m.doc(f)
		for s in d.children(sdgs.node) {
			if d.name(s) != 'SDG' || (d.attr(s, 'GID') or { '' }) != gid {
				continue
			}
			ctx, port, _ := m.service_end(Ref{ doc: f.doc, node: s }) or { continue }
			out << m.end_key(ctx, port)
		}
	}
	return out
}

fn (m &Model) mark_end(iref Ref, port_name string, mut wired map[string]bool, mut dangling []Dangling) {
	end := m.doc(iref).name(iref.node) // says which end: a connector may lack both
	ctx := m.target(iref, 'CONTEXT-COMPONENT-REF') or {
		dangling << m.dangling(iref, '${end}: CONTEXT-COMPONENT-REF does not resolve')
		return
	}
	port := m.target(iref, port_name) or {
		dangling << m.dangling(iref, '${end}: ${port_name} does not resolve')
		return
	}
	wired[m.end_key(ctx, port)] = true
}

fn (m &Model) mark_outer(comp Ref, conn Ref, name string, mut wired map[string]bool, mut dangling []Dangling) {
	port := m.target(conn, name) or {
		dangling << m.dangling(conn, '${name} does not resolve')
		return
	}
	wired[m.end_key(comp, port)] = true
}

// --- mode connections ------------------------------------------------------------------------

// ModeMismatch is an assembly connection (one-sided service connectors too, by opt) between mode
// ports whose interfaces disagree: the RTE connects a mode port only when the mode group
// prototypes have the same short name and their mode declaration groups the same modes.
pub struct ModeMismatch {
pub:
	connector Ref
	provider  string // prototype path . port name
	requester string
	reason    string
}

struct ModeShape {
	group_name string   // MODE-GROUP short name
	modes      []string // MODE-DECLARATIONS short names, sorted
	initial    string   // INITIAL-MODE-REF target short name
}

// mode_shape reads the mode group of the MODE-SWITCH-INTERFACE a port is typed by.
fn (m &Model) mode_shape(port Ref) ?ModeShape {
	d := m.doc(port)
	tref := match d.name(port.node) {
		'P-PORT-PROTOTYPE' { 'PROVIDED-INTERFACE-TREF' }
		'R-PORT-PROTOTYPE' { 'REQUIRED-INTERFACE-TREF' }
		'PR-PORT-PROTOTYPE' { 'PROVIDED-REQUIRED-INTERFACE-TREF' }
		else { return none }
	}
	iface := m.target(port, tref)?
	if m.doc(iface).name(iface.node) != 'MODE-SWITCH-INTERFACE' {
		return none
	}
	mg := m.child(iface, 'MODE-GROUP')?
	group := m.target(mg, 'TYPE-TREF')?
	mut modes := []string{}
	if decls := m.child(group, 'MODE-DECLARATIONS') {
		for md in m.identifiables_under(decls) {
			modes << m.short_name(md)
		}
	}
	modes.sort()
	initial := if init := m.target(group, 'INITIAL-MODE-REF') { m.short_name(init) } else { '' }
	return ModeShape{
		group_name: m.short_name(mg)
		modes:      modes
		initial:    initial
	}
}

// connector_ends is the provider and requester (context prototype, port) of an assembly
// connector; the end a one-sided one lacks is read from its service connector's admin data
// (opt.service_connector).
fn (m &Model) connector_ends(c Ref, opt CheckOptions) ?(Ref, Ref, Ref, Ref) {
	mut ends := [][]Ref{len: 2}
	for k, e in [['PROVIDER-IREF', 'TARGET-P-PORT-REF'], ['REQUESTER-IREF', 'TARGET-R-PORT-REF']] {
		if iref := m.child(c, e[0]) {
			ends[k] = [m.target(iref, 'CONTEXT-COMPONENT-REF')?, m.target(iref, e[1])?]
		}
	}
	if opt.service_connector != '' && (ends[0].len == 0 || ends[1].len == 0) {
		sdg := m.service_connector_sdg(c, opt.service_connector)?
		ctx, port, provides := m.service_end(sdg)?
		ends[if provides { 0 } else { 1 }] = [ctx, port]
	}
	if ends[0].len == 0 || ends[1].len == 0 {
		return none
	}
	return ends[0][0], ends[0][1], ends[1][0], ends[1][1]
}

// check_mode_connections compares the mode interfaces at both ends of every assembly connector
// of the instantiated compositions.
pub fn (m &Model) check_mode_connections(opt CheckOptions) []ModeMismatch {
	mut out := []ModeMismatch{}
	all_comps := m.component_types().filter(m.doc(it).name(it.node) == 'COMPOSITION-SW-COMPONENT-TYPE')
	for comp in m.instantiated_compositions(all_comps) {
		for f in m.fragments_of(comp) {
			conns := m.child(f, 'CONNECTORS') or { continue }
			for c in m.identifiables_under(conns) {
				if m.doc(c).name(c.node) != 'ASSEMBLY-SW-CONNECTOR' {
					continue
				}
				pctx, pport, rctx, rport := m.connector_ends(c, opt) or { continue }
				p := m.mode_shape(pport) or { continue }
				r := m.mode_shape(rport) or { continue }
				mut why := []string{}
				if p.group_name != r.group_name {
					why << 'mode group prototype ${r.group_name}, provider has ${p.group_name}'
				}
				if p.modes != r.modes {
					missing := r.modes.filter(it !in p.modes)
					extra := p.modes.filter(it !in r.modes)
					why << 'modes differ (provider lacks ${missing}, has more ${extra})'
				}
				if p.initial != r.initial {
					why << 'initial mode ${r.initial}, provider has ${p.initial}'
				}
				if why.len > 0 {
					out << ModeMismatch{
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
