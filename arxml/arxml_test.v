module arxml

import flatxml
import os
import strings

const testdata = os.join_path(os.dir(@FILE), '..', 'testdata')

fn load_fixtures() Model {
	mut m := Model.new()
	for f in ['defs.arxml', 'config.arxml', 'config_more.arxml'] {
		m.load(os.join_path(testdata, f)) or { panic(err) }
	}
	return m
}

fn find_or_panic(m &Model, path string) Ref {
	return m.find(path) or { panic('not found: ${path}') }
}

fn from_string(mut m Model, s string) u32 {
	d := flatxml.parse_string(s) or { panic(err) }
	return m.add(d)
}

fn test_paths_round_trip_for_every_identifiable() {
	m := load_fixtures()
	mut seen := 0
	for di, d in m.docs {
		for i in 1 .. d.len() {
			r := Ref{
				doc:  u32(di)
				node: u32(i)
			}
			if !m.is_identifiable(r) {
				continue
			}
			seen++
			p := m.path(r)
			f := m.find(p) or { panic('${p} does not find itself') }
			// a split package finds its first part; anything else finds itself
			if d.name(r.node) != 'AR-PACKAGE' {
				assert f == r, p
			}
		}
	}
	// AUTOSAR, EcucDefs, Com, ComConfigSet, ComChannel, ComChannelId, Nm, NmConfigSet, NmChannel,
	// NmPassive, NmComChannelRef (11); Demo, Com, ComConfigSet, ComChannel_0, ComChannel_1, Nm,
	// NmConfigSet, NmChannel_A, NmChannel_B (9); Demo again, EcuC, EcucPduCollection (3)
	assert seen == 23
	assert m.identifiable_count() == 22 // the second /Demo is the same package
	assert m.fragments.len == 0
	assert m.misplaced_short_names == 0
}

fn test_a_package_split_across_files_is_one_package() {
	m := load_fixtures()
	assert find_or_panic(m, '/Demo').doc == 1
	assert find_or_panic(m, '/Demo/Com').doc == 1
	assert find_or_panic(m, '/Demo/EcuC').doc == 2
	assert m.path(find_or_panic(m, '/Demo/EcuC/EcucPduCollection')) == '/Demo/EcuC/EcucPduCollection'
}

fn test_find_needs_the_exact_path() {
	m := load_fixtures()
	for p in ['/Demo/Com/ComConfig', '/Demo/Co', 'Demo/Com', '/Demo/Com/', '//Demo/Com', '/', '',
		'/ComConfigSet', '/Demo/ComConfigSet', '/AUTOSAR/Com'] {
		if r := m.find(p) {
			panic('${p} found ${m.path(r)}')
		}
	}
}

fn test_has_path_checks_every_segment() {
	m := load_fixtures()
	r := find_or_panic(m, '/Demo/Com/ComConfigSet')
	assert m.has_path(r, '/Demo/Com/ComConfigSet')
	assert !m.has_path(r, '/Dem/oCom/ComConfigSet') // same bytes but one, slash moved
	assert !m.has_path(r, '/X/Demo/Com/ComConfigSet') // an extra leading segment
	assert !m.has_path(r, 'Demo/Com/ComConfigSet')
	assert !m.has_path(r, '/Com/ComConfigSet')
}

fn test_references_resolve_across_files() {
	m := load_fixtures()
	mut counts := map[RefStatus]int{}
	mut total := 0
	for di in 0 .. m.docs.len {
		for r in m.references(u32(di)) {
			_, status := m.lookup(r)
			counts[status]++
			total++
		}
	}
	// defs: 1 resolved. config: 14 resolved, ComChannel_9 not found. config_more: VALUE-REF
	// resolved, three EcuC definitions not loaded, one relative trace reference.
	assert total == 21
	assert counts[RefStatus.resolved] == 16
	assert counts[RefStatus.not_found] == 4
	assert counts[RefStatus.relative] == 1
}

// What a code generator asks of a model: from a channel, follow its reference, take
// the target's parent, and count the parent's channels.
fn test_follow_a_reference_and_walk_up() {
	m := load_fixtures()
	ch := find_or_panic(m, '/Demo/Nm/NmConfigSet/NmChannel_A')
	values := m.child(ch, 'REFERENCE-VALUES') or { panic('no REFERENCE-VALUES') }
	value := m.child(values, 'ECUC-REFERENCE-VALUE') or { panic('no ECUC-REFERENCE-VALUE') }
	ref := m.child(value, 'VALUE-REF') or { panic('no VALUE-REF') }
	assert m.is_reference(ref)
	assert m.dest(ref) == 'ECUC-CONTAINER-VALUE'
	target := m.resolve(ref) or { panic(err) }
	assert m.path(target) == '/Demo/Com/ComConfigSet/ComChannel_1'
	set := m.parent_identifiable(target) or { panic('no parent') }
	assert m.short_name(set) == 'ComConfigSet'
	assert m.identifiables_under(set).map(m.short_name(it)) == ['ComChannel_0', 'ComChannel_1']
	// and the definition each value names
	def := m.resolve(m.child(target, 'DEFINITION-REF') or { panic('no DEFINITION-REF') }) or {
		panic(err)
	}
	assert m.doc(def).name(def.node) == 'ECUC-PARAM-CONF-CONTAINER-DEF'
	assert m.doc(def).path.ends_with('defs.arxml')
}

fn test_resolve_explains_failures() {
	m := load_fixtures()
	b := find_or_panic(m, '/Demo/Nm/NmConfigSet/NmChannel_B')
	mut msgs := []string{}
	for r in m.references(b.doc) {
		if r.node > b.node && r.node < m.doc(b).end[b.node] {
			m.resolve(r) or { msgs << err.msg() }
		}
	}
	assert msgs.len == 1
	assert msgs[0].contains('config.arxml:')
	assert msgs[0].ends_with('VALUE-REF -> /Demo/Com/ComConfigSet/ComChannel_9 not found')
	pkg := find_or_panic(m, '/Demo/EcuC/EcucPduCollection')
	trace := m.child(pkg, 'RELATED-TRACE-ITEM-REF') or { panic('no trace ref') }
	m.resolve(trace) or {
		assert err.msg().contains('ECUC_Demo_00001 is relative (BASE="ArTrace")')
		return
	}
	panic('a relative reference resolved')
}

fn test_fragments_are_all_indexed_and_the_first_is_found() {
	mut m := Model.new()
	from_string(mut m, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
		<X><SHORT-NAME>x</SHORT-NAME></X></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	from_string(mut m, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
		<Y><SHORT-NAME>x</SHORT-NAME></Y><Z><SHORT-NAME>z</SHORT-NAME></Z></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	assert m.fragments.len == 1
	assert m.doc(m.fragments[0]).name(m.fragments[0].node) == 'Y'
	assert m.find_all('/P/x').map(it.doc) == [u32(0), 1]
	assert m.identifiable_count() == 3 // /P, /P/x, /P/z
	x := find_or_panic(m, '/P/x')
	assert x.doc == 0
	assert m.doc(x).name(x.node) == 'X'
	assert find_or_panic(m, '/P/z').doc == 1
}

fn test_a_short_name_that_is_not_first_is_counted_not_indexed() {
	mut m := Model.new()
	from_string(mut m, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
		<X><DESC/><SHORT-NAME>late</SHORT-NAME></X></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	assert m.misplaced_short_names == 1
	if _ := m.find('/P/late') {
		panic('a misplaced SHORT-NAME was indexed')
	}
	assert m.identifiable_count() == 1
}

fn test_many_identifiables_grow_the_index() {
	mut s := '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>'
	for k in 0 .. 5000 {
		s += '<E><SHORT-NAME>e${k}</SHORT-NAME><SUB><F><SHORT-NAME>f</SHORT-NAME></F></SUB></E>'
	}
	s += '</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'
	mut m := Model.new()
	from_string(mut m, s)
	assert m.identifiable_count() == 1 + 5000 * 2
	for k in 0 .. 5000 {
		f := find_or_panic(m, '/P/e${k}/f')
		assert m.path(f) == '/P/e${k}/f'
	}
}

// --- ports and diff ----------------------------------------------------------------------

fn load_dir(dir string) Model {
	mut m := Model.new()
	mut files := os.walk_ext(dir, '.arxml')
	files.sort()
	for f in files {
		m.load(f) or { panic(err) }
	}
	return m
}

// short_names lists the ports' names. (V3 at ea5156d compiles an array literal holding a string
// that is the name of a type alias as an int array: `x == ['Speed']` fails in C, because
// term.termios, which this module's imports pull in, has `type Speed = i32`. So the expected
// names below are bound to a variable first.)
fn short_names(m &Model, ports []Port) []string {
	mut out := []string{}
	for p in ports {
		out << m.short_name(p.port)
	}
	return out
}

fn ports_model() Model {
	mut m := Model.new()
	m.load(os.join_path(testdata, 'ports.arxml')) or { panic(err) }
	return m
}

fn test_ports_of_reads_direction_and_interface() {
	m := ports_model()
	b := m.find('/SwcB/SwcB') or { panic('no SwcB') }
	ports := m.ports_of(b)
	want := ['Speed', 'Temp', 'Missing', 'Dup']
	assert short_names(m, ports) == want
	assert ports.all(it.dir == .required)
	assert ports[0].iface == '/SwcB/Speed'
	assert ports[0].iface_kind == 'SENDER-RECEIVER-INTERFACE'
	assert ports[3].iface_kind == 'CLIENT-SERVER-INTERFACE'
}

fn test_ports_by_name() {
	m := ports_model()
	c := m.check_ports_by_name()
	assert c.components == 4 // the composition is not a provider or requirer by name
	assert c.ports.len == 9
	mut by := map[string]PortResult{}
	for r in c.results {
		by[m.port_name(r.port)] = r
	}
	assert by.len == 4
	// the provider's extra data element and different DESC do not matter
	assert by['SwcB.Speed'].status == .connected
	assert m.port_name(by['SwcB.Speed'].providers[0]) == 'SwcA.Speed'
	temp := by['SwcB.Temp']
	assert temp.status == .mismatch
	assert temp.differences.len == 1
	assert temp.differences[0].key == 'DATA-ELEMENTS/VARIABLE-DATA-PROTOTYPE[Temp]/TYPE-TREF'
	assert (temp.differences[0].old or { '' }) == 'u8'
	assert (temp.differences[0].new or { '' }) == 's16'
	assert by['SwcB.Missing'].status == .unconnected
	dup := by['SwcB.Dup']
	assert dup.status == .ambiguous
	assert dup.providers.map(m.port_name(it)) == ['SwcC.Dup', 'SwcD.Dup']
	assert c.unused.map(m.port_name(it)) == ['SwcA.Unused']
}

fn test_ports_by_connectors() {
	m := ports_model()
	c := m.check_compositions()
	assert c.compositions == 1
	assert c.prototypes == 2
	assert c.connectors == 3
	assert c.unconnected.map('${m.short_name(it.prototype)}.${m.short_name(it.port.port)}') == [
		'b.Temp',
		'b.Missing',
		'b.Dup',
	]
	// a.Temp is delegated to the outer port, so only a.Unused is left over
	assert c.unused.map('${m.short_name(it.prototype)}.${m.short_name(it.port.port)}') == [
		'a.Unused',
	]
	assert c.dangling.len == 1
	assert c.dangling[0].text == '/Top/Top/ghost: PROVIDER-IREF: CONTEXT-COMPONENT-REF does not resolve'
}

fn test_an_undelegated_outer_port_is_reported() {
	mut m := ports_model()
	from_string(mut m, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>Lone</SHORT-NAME><ELEMENTS>
		<COMPOSITION-SW-COMPONENT-TYPE><SHORT-NAME>Lone</SHORT-NAME><PORTS>
		<R-PORT-PROTOTYPE><SHORT-NAME>In</SHORT-NAME>
		<REQUIRED-INTERFACE-TREF DEST="SENDER-RECEIVER-INTERFACE">/SwcB/Speed</REQUIRED-INTERFACE-TREF>
		</R-PORT-PROTOTYPE></PORTS></COMPOSITION-SW-COMPONENT-TYPE>
		</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	c := m.check_compositions()
	assert c.compositions == 2
	lone := c.unconnected.filter(m.short_name(it.composition) == 'Lone')
	assert lone.len == 1
	assert lone[0].prototype == lone[0].composition
	assert m.short_name(lone[0].port.port) == 'In'
}

fn diff_fixture(opt DiffOptions) map[string]ElementChange {
	a := load_dir(os.join_path(testdata, 'diff', 'a'))
	b := load_dir(os.join_path(testdata, 'diff', 'b'))
	mut out := map[string]ElementChange{}
	for c in diff(a, b, opt) {
		out[c.path] = c
	}
	return out
}

fn fact_lines(c ElementChange) []string {
	return c.facts.map(fn (f FactChange) string {
		old := f.old or { '<none>' }
		new := f.new or { '<none>' }
		return '${f.key}: ${old} -> ${new}'
	})
}

fn test_diff_by_path() {
	d := diff_fixture(DiffOptions{})
	assert d.keys().sorted() == ['/Cfg', '/Cfg/Mod', '/Cfg/Mod/C1', '/Cfg/Mod/C2', '/Cfg/Mod/C3']
	assert d['/Cfg/Mod/C2'].kind == .removed
	assert d['/Cfg/Mod/C3'].kind == .added
	assert d['/Cfg/Mod/C3'].below == 1 // C3a is counted, not listed
	assert d['/Cfg/Mod/C3'].tag == 'ECUC-CONTAINER-VALUE'
	// reordering Y and X is no change; X's value, New and Gone are
	c1 := fact_lines(d['/Cfg/Mod/C1'])
	assert c1 == [
		'PARAMETER-VALUES/ECUC-NUMERICAL-PARAM-VALUE[X]/VALUE: 1 -> 3',
		'PARAMETER-VALUES/ECUC-NUMERICAL-PARAM-VALUE[New]/DEFINITION-REF@DEST: <none> -> ECUC-INTEGER-PARAM-DEF',
		'PARAMETER-VALUES/ECUC-NUMERICAL-PARAM-VALUE[New]/DEFINITION-REF: <none> -> /Defs/Mod/C/New',
		'PARAMETER-VALUES/ECUC-NUMERICAL-PARAM-VALUE[New]/VALUE: <none> -> 7',
		'PARAMETER-VALUES/ECUC-TEXTUAL-PARAM-VALUE[Gone]/DEFINITION-REF@DEST: ECUC-STRING-PARAM-DEF -> <none>',
		'PARAMETER-VALUES/ECUC-TEXTUAL-PARAM-VALUE[Gone]/DEFINITION-REF: /Defs/Mod/C/Gone -> <none>',
		'PARAMETER-VALUES/ECUC-TEXTUAL-PARAM-VALUE[Gone]/VALUE: bye -> <none>',
	]
	// an attribute on the element itself, and on a later fragment of a split package
	assert fact_lines(d['/Cfg/Mod']) == ['@UUID: <none> -> mod-1']
	assert fact_lines(d['/Cfg']) == ['@UUID: <none> -> pkg-cfg']
}

fn test_diff_ignores_attributes_and_lists_all_when_asked() {
	d := diff_fixture(DiffOptions{
		ignore_attrs: ['UUID']
		all:          true
	})
	assert d.keys().sorted() == ['/Cfg/Mod/C1', '/Cfg/Mod/C2', '/Cfg/Mod/C3', '/Cfg/Mod/C3/C3a']
}

fn test_diff_of_a_model_with_itself_is_empty() {
	a := load_dir(testdata)
	assert diff(a, a, DiffOptions{}).len == 0
}

fn test_diff_reports_a_changed_element_kind() {
	mut a := Model.new()
	from_string(mut a, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
		<X><SHORT-NAME>e</SHORT-NAME></X></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	mut b := Model.new()
	from_string(mut b, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
		<Y><SHORT-NAME>e</SHORT-NAME></Y></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	d := diff(a, b, DiffOptions{})
	assert d.len == 1
	assert d[0].kind == .changed
	assert d[0].old_tag == 'X'
	assert d[0].tag == 'Y'
}

fn test_facts_key_list_items_by_content() {
	mut m := Model.new()
	from_string(mut m, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
		<X><SHORT-NAME>e</SHORT-NAME><L><V>a</V><V>b</V><V>c</V></L><M a="1"/><T>x<B>y</B>z</T></X>
		</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	x := m.find('/P/e') or { panic('no /P/e') }
	assert m.facts(x, FactOptions{}).map('${it.key}=${it.value}') == [
		'L/V{a}=a', // a list is a set: reordering it is no change
		'L/V{b}=b',
		'L/V{c}=c',
		'M@a=1',
		'M=',
		'T=xyz', // mixed content is one leaf
	]
}

// --- regressions from review ---------------------------------------------------------------

const multi_ref = '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>Cfg</SHORT-NAME><ELEMENTS>
	<ECUC-MODULE-CONFIGURATION-VALUES><SHORT-NAME>Mod</SHORT-NAME><CONTAINERS>
	<ECUC-CONTAINER-VALUE><SHORT-NAME>C1</SHORT-NAME><REFERENCE-VALUES>
	<ECUC-REFERENCE-VALUE><DEFINITION-REF DEST="ECUC-REFERENCE-DEF">/D/R</DEFINITION-REF>
	<VALUE-REF DEST="ECUC-CONTAINER-VALUE">/Cfg/A</VALUE-REF></ECUC-REFERENCE-VALUE>
	<ECUC-REFERENCE-VALUE><DEFINITION-REF DEST="ECUC-REFERENCE-DEF">/D/R</DEFINITION-REF>
	<VALUE-REF DEST="ECUC-CONTAINER-VALUE">/Cfg/B</VALUE-REF></ECUC-REFERENCE-VALUE>
	</REFERENCE-VALUES></ECUC-CONTAINER-VALUE></CONTAINERS></ECUC-MODULE-CONFIGURATION-VALUES>
	</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'

fn model_of(docs ...string) Model {
	mut m := Model.new()
	for s in docs {
		from_string(mut m, s)
	}
	return m
}

fn test_values_of_a_multi_valued_reference_are_a_set() {
	a := model_of(multi_ref)
	assert diff(a, a, DiffOptions{}).len == 0
	swapped := multi_ref.replace('/Cfg/A<', '/Cfg/X<').replace('/Cfg/B<', '/Cfg/A<').replace('/Cfg/X<',
		'/Cfg/B<')
	assert diff(a, model_of(swapped), DiffOptions{}).len == 0
	changed := diff(a, model_of(multi_ref.replace('/Cfg/B<', '/Cfg/C<')), DiffOptions{})
	assert changed.len == 1
	keys := changed[0].facts.map(it.key)
	assert 'REFERENCE-VALUES/ECUC-REFERENCE-VALUE[R=/Cfg/B]/VALUE-REF' in keys
	assert 'REFERENCE-VALUES/ECUC-REFERENCE-VALUE[R=/Cfg/C]/VALUE-REF' in keys
	assert !keys.any(it.contains('/Cfg/A'))
}

fn test_short_name_whitespace_is_not_part_of_the_path() {
	m := model_of('<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>
		Pkg
	</SHORT-NAME><ELEMENTS><X><SHORT-NAME> Foo </SHORT-NAME></X>
	<Y><SHORT-NAME>y</SHORT-NAME><T-REF DEST="X">/Pkg/Foo</T-REF></Y></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	foo := m.find('/Pkg/Foo') or { panic('not found') }
	assert m.short_name(foo) == 'Foo'
	assert m.path(foo) == '/Pkg/Foo'
	y := m.find('/Pkg/y') or { panic('no y') }
	ref := m.child(y, 'T-REF') or { panic('no ref') }
	assert m.resolve(ref) or { panic(err) } == foo
}

fn test_a_root_with_a_short_name_is_on_the_path() {
	m := model_of('<ROOT><SHORT-NAME>R</SHORT-NAME><E><SHORT-NAME>e</SHORT-NAME></E></ROOT>')
	e := m.find('/R/e') or { panic('not found') }
	assert m.path(e) == '/R/e'
	assert (m.find('/R') or { panic('no root') }).node == 1
}

const top_components = '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>Top</SHORT-NAME><ELEMENTS>
	<COMPOSITION-SW-COMPONENT-TYPE><SHORT-NAME>Top</SHORT-NAME><COMPONENTS>
	<SW-COMPONENT-PROTOTYPE><SHORT-NAME>a</SHORT-NAME><TYPE-TREF DEST="APPLICATION-SW-COMPONENT-TYPE">/SwcA/SwcA</TYPE-TREF></SW-COMPONENT-PROTOTYPE>
	<SW-COMPONENT-PROTOTYPE><SHORT-NAME>b</SHORT-NAME><TYPE-TREF DEST="APPLICATION-SW-COMPONENT-TYPE">/SwcB/SwcB</TYPE-TREF></SW-COMPONENT-PROTOTYPE>
	</COMPONENTS></COMPOSITION-SW-COMPONENT-TYPE></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'

const top_connectors = '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>Top</SHORT-NAME><ELEMENTS>
	<COMPOSITION-SW-COMPONENT-TYPE><SHORT-NAME>Top</SHORT-NAME><CONNECTORS>
	<ASSEMBLY-SW-CONNECTOR><SHORT-NAME>speed</SHORT-NAME>
	<PROVIDER-IREF><CONTEXT-COMPONENT-REF DEST="SW-COMPONENT-PROTOTYPE">/Top/Top/a</CONTEXT-COMPONENT-REF>
	<TARGET-P-PORT-REF DEST="P-PORT-PROTOTYPE">/SwcA/SwcA/Speed</TARGET-P-PORT-REF></PROVIDER-IREF>
	<REQUESTER-IREF><CONTEXT-COMPONENT-REF DEST="SW-COMPONENT-PROTOTYPE">/Top/Top/b</CONTEXT-COMPONENT-REF>
	<TARGET-R-PORT-REF DEST="R-PORT-PROTOTYPE">/SwcB/SwcB/Speed</TARGET-R-PORT-REF></REQUESTER-IREF>
	</ASSEMBLY-SW-CONNECTOR></CONNECTORS></COMPOSITION-SW-COMPONENT-TYPE></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'

fn swc_types_only() string {
	s := os.read_file(os.join_path(testdata, 'ports.arxml')) or { panic(err) }
	// the component types without the composition
	return s.all_before('<AR-PACKAGE>\n      <SHORT-NAME>Top</SHORT-NAME>') + '</AR-PACKAGES></AUTOSAR>'
}

fn wired_names(m &Model, c CompositionCheck) []string {
	mut out := []string{}
	for inst in c.unconnected {
		out << '${m.short_name(inst.prototype)}.${m.short_name(inst.port.port)}'
	}
	return out
}

// A composition split across files: its components in one, its connectors in another.
fn test_a_composition_split_across_files_is_checked_as_one() {
	m := model_of(swc_types_only(), top_components, top_connectors)
	c := m.check_compositions()
	assert c.compositions == 1
	assert c.prototypes == 2
	assert c.connectors == 1
	want := ['b.Temp', 'b.Missing', 'b.Dup']
	assert wired_names(m, c) == want
	assert c.dangling.len == 0
}

fn test_a_composition_loaded_twice_is_one_composition() {
	m := model_of(swc_types_only(), top_components, top_connectors, top_components, top_connectors)
	c := m.check_compositions()
	assert c.compositions == 1
	assert c.prototypes == 2
	want := ['b.Temp', 'b.Missing', 'b.Dup']
	assert wired_names(m, c) == want
}

// --- merge ---------------------------------------------------------------------------------

fn merged(m &Model, opt MergeOptions) (Model, MergeResult) {
	mut sb := strings.new_builder(4096)
	res := m.merge(opt, mut sb)
	out := model_of(sb.str())
	return out, res
}

fn test_merge_of_the_fixtures_round_trips() {
	m := load_fixtures()
	out, res := merged(m, MergeOptions{})
	assert res.conflicts.len == 0
	// the merged document holds every element of every input, unchanged
	assert diff(m, out, DiffOptions{}).len == 0
	assert out.docs.len == 1
	assert out.identifiable_count() == m.identifiable_count()
}

const pkg_open = '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>'
const pkg_close = '</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'

fn container(values string) string {
	return '${pkg_open}<ECUC-MODULE-CONFIGURATION-VALUES><SHORT-NAME>M</SHORT-NAME><CONTAINERS>
		<ECUC-CONTAINER-VALUE><SHORT-NAME>C</SHORT-NAME><PARAMETER-VALUES>${values}</PARAMETER-VALUES>
		</ECUC-CONTAINER-VALUE></CONTAINERS></ECUC-MODULE-CONFIGURATION-VALUES>${pkg_close}'
}

fn num(def string, v string) string {
	return '<ECUC-NUMERICAL-PARAM-VALUE><DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">${def}</DEFINITION-REF><VALUE>${v}</VALUE></ECUC-NUMERICAL-PARAM-VALUE>'
}

const ecuc_defs = '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>D</SHORT-NAME><ELEMENTS>
	<ECUC-INTEGER-PARAM-DEF><SHORT-NAME>One</SHORT-NAME></ECUC-INTEGER-PARAM-DEF>
	<ECUC-INTEGER-PARAM-DEF><SHORT-NAME>Many</SHORT-NAME><UPPER-MULTIPLICITY-INFINITE>true</UPPER-MULTIPLICITY-INFINITE></ECUC-INTEGER-PARAM-DEF>
	</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'

fn values_in(m &Model, def string) []string {
	c := m.find('/P/M/C') or { panic('no /P/M/C') }
	mut out := []string{}
	for f in m.facts(c, FactOptions{}) {
		if f.key.contains('[${def}') && f.key.ends_with('/VALUE') {
			out << f.value
		}
	}
	return out
}

fn test_merge_a_single_valued_parameter_keeps_the_first_and_reports() {
	m := model_of(ecuc_defs, container(num('/D/One', '1')), container(num('/D/One', '2')))
	out, res := merged(m, MergeOptions{})
	assert res.conflicts.len == 1
	assert res.conflicts[0].what == 'value'
	assert res.conflicts[0].path == '/P/M/C PARAMETER-VALUES/ECUC-NUMERICAL-PARAM-VALUE/VALUE'
	assert res.conflicts[0].kept_value == '1'
	assert res.conflicts[0].other_value == '2'
	assert values_in(out, 'One') == ['1']
}

fn test_merge_a_multi_valued_parameter_is_a_set() {
	m := model_of(ecuc_defs, container(num('/D/Many', '1') + num('/D/Many', '2')), container(num('/D/Many',
		'2') + num('/D/Many', '3')))
	out, res := merged(m, MergeOptions{})
	assert res.conflicts.len == 0
	assert values_in(out, 'Many').sorted() == ['1', '2', '3']
}

fn test_merge_values_of_an_unknown_definition_are_kept_and_reported() {
	m := model_of(container(num('/D/Gone', '1')), container(num('/D/Gone', '2')))
	out, res := merged(m, MergeOptions{})
	assert res.conflicts.len == 1
	assert res.conflicts[0].what.starts_with('values (definition not loaded')
	assert values_in(out, 'Gone').sorted() == ['1', '2']
}

fn test_merge_lists_are_unions() {
	coll := fn (refs []string) string {
		mut items := ''
		for r in refs {
			items += '<ECUC-MODULE-CONFIGURATION-VALUES-REF-CONDITIONAL><ECUC-MODULE-CONFIGURATION-VALUES-REF DEST="ECUC-MODULE-CONFIGURATION-VALUES">${r}</ECUC-MODULE-CONFIGURATION-VALUES-REF></ECUC-MODULE-CONFIGURATION-VALUES-REF-CONDITIONAL>'
		}
		return '${pkg_open}<ECUC-VALUE-COLLECTION><SHORT-NAME>V</SHORT-NAME><ECUC-VALUES>${items}</ECUC-VALUES></ECUC-VALUE-COLLECTION>${pkg_close}'
	}
	m := model_of(coll(['/A', '/B', '/C']), coll(['/D']), coll(['/B', '/E']))
	out, res := merged(m, MergeOptions{})
	assert res.conflicts.len == 0
	v := out.find('/P/V') or { panic('no /P/V') }
	got := out.facts(v, FactOptions{}).filter(!it.key.contains('@')).map(it.value)
	assert got == ['/A', '/B', '/C', '/D', '/E']
	assert diff(m, out, DiffOptions{}).len == 0
}

fn test_merge_reports_kinds_and_attributes_and_ignores_on_request() {
	a := '${pkg_open}<X UUID="1" K="a"><SHORT-NAME>e</SHORT-NAME></X>${pkg_close}'
	b := '${pkg_open}<X UUID="2" K="a"><SHORT-NAME>e</SHORT-NAME></X><Y><SHORT-NAME>f</SHORT-NAME></Y>${pkg_close}'
	c := '${pkg_open}<Z><SHORT-NAME>e</SHORT-NAME></Z>${pkg_close}'
	m := model_of(a, b, c)
	out, res := merged(m, MergeOptions{})
	whats := res.conflicts.map(it.what)
	assert whats == ['element kind', 'attribute UUID']
	e := out.find('/P/e') or { panic('no /P/e') }
	assert out.doc(e).name(e.node) == 'X'
	assert out.doc(e).attr(e.node, 'UUID') or { '' } == '1'
	assert (out.find('/P/f') or { panic('no /P/f') }).doc == 0
	_, quiet := merged(m, MergeOptions{ ignore_attrs: ['UUID'] })
	assert quiet.conflicts.map(it.what) == ['element kind']
}

fn test_merge_keeps_an_item_one_file_repeats() {
	m := model_of(container(num('/D/Gone', '1') + num('/D/Gone', '1')))
	out, res := merged(m, MergeOptions{})
	assert res.conflicts.len == 0
	assert values_in(out, 'Gone') == ['1', '1']
}

// --- finding and loading files --------------------------------------------------------------

fn test_find_files_lists_arxml_below_a_dir_sorted_and_skips_vcs() {
	root := os.join_path(os.temp_dir(), 'arxscope_find_${os.getpid()}')
	defer {
		os.rmdir_all(root) or {}
	}
	for d in ['a/b', '.hg/store', 'c'] {
		os.mkdir_all(os.join_path(root, d)) or { panic(err) }
	}
	for f in ['z.arxml', 'a/b/y.ARXML', 'a/x.arxml', '.hg/store/h.arxml', 'c/notes.xml'] {
		os.write_file(os.join_path(root, f), '<AUTOSAR/>') or { panic(err) }
	}
	for jobs in [1, 4] {
		found := find_files([root, '/given/as/is.arxml'], LoadOptions{ jobs: jobs })
		assert found == [
			os.join_path(root, 'a/b/y.ARXML'),
			os.join_path(root, 'a/x.arxml'),
			os.join_path(root, 'z.arxml'),
			'/given/as/is.arxml',
		]
	}
}

fn test_load_files_keeps_the_given_order_and_reports_every_failure() {
	files := ['defs.arxml', 'config.arxml', 'config_more.arxml'].map(os.join_path(testdata,
		it))
	mut m := Model.new()
	m.load_files(files, LoadOptions{ jobs: 3 }) or { panic(err) }
	assert m.docs.map(it.path) == files
	bad := os.join_path(os.temp_dir(), 'arxscope_bad_${os.getpid()}.arxml')
	os.write_file(bad, '<AUTOSAR><A></AUTOSAR>') or { panic(err) }
	defer {
		os.rm(bad) or {}
	}
	mut m2 := Model.new()
	m2.load_files([files[0], bad, '/no/such/file.arxml'], LoadOptions{ jobs: 2 }) or {
		assert err.msg().contains('does not match <A>')
		assert err.msg().contains('/no/such/file.arxml')
		assert m2.docs.len == 0
		return
	}
	panic('a broken file loaded')
}

// --- regressions from the second review ----------------------------------------------------

fn test_merge_text_first_then_elements_keeps_the_text_and_reports() {
	a := '${pkg_open}<X><SHORT-NAME>e</SHORT-NAME><DESC>hello</DESC></X>${pkg_close}'
	b := '${pkg_open}<X><SHORT-NAME>e</SHORT-NAME><DESC><L-2>x</L-2></DESC></X>${pkg_close}'
	c := '${pkg_open}<X><SHORT-NAME>e</SHORT-NAME><DESC/></X>${pkg_close}'
	m := model_of(c, a, b) // the empty DESC first adds nothing
	out, res := merged(m, MergeOptions{})
	assert res.conflicts.len == 1
	assert res.conflicts[0].what == 'content'
	assert res.conflicts[0].kept_value == 'hello'
	e := out.find('/P/e') or { panic('no /P/e') }
	assert out.facts(e, FactOptions{}).map('${it.key}=${it.value}') == ['DESC=hello']
}

fn test_merge_does_not_fuse_list_items_with_the_same_text() {
	item := fn (r string) string {
		return '${pkg_open}<V><SHORT-NAME>v</SHORT-NAME><L><X-CONDITIONAL>${r}</X-CONDITIONAL></L></V>${pkg_close}'
	}
	m := model_of(item('<A-REF DEST="P">/p/a</A-REF>'), item('<B-REF DEST="Q">/p/a</B-REF>'))
	out, res := merged(m, MergeOptions{})
	assert res.conflicts.len == 0
	v := out.find('/P/v') or { panic('no /P/v') }
	keys := out.facts(v, FactOptions{}).map(it.key).filter(!it.contains('@'))
	assert keys.len == 2
	assert keys.any(it.contains('/A-REF'))
	assert keys.any(it.contains('/B-REF'))
	assert diff(m, out, DiffOptions{}).len == 0
}

fn test_find_files_skips_hidden_unless_asked_and_survives_zero_jobs() {
	root := os.join_path(os.temp_dir(), 'arxscope_hidden_${os.getpid()}')
	defer {
		os.rmdir_all(root) or {}
	}
	os.mkdir_all(os.join_path(root, '.history')) or { panic(err) }
	os.write_file(os.join_path(root, '.history', 'old.arxml'), '<AUTOSAR/>') or { panic(err) }
	os.write_file(os.join_path(root, 'new.arxml'), '<AUTOSAR/>') or { panic(err) }
	assert find_files([root], LoadOptions{ jobs: 0 }) == [os.join_path(root, 'new.arxml')]
	assert find_files([root], LoadOptions{ hidden: true }).len == 2
	assert find_files([root], LoadOptions{ skip_dirs: ['.history'], hidden: true }).len == 1
}

fn test_a_path_in_many_files_is_one_index_entry() {
	mut docs := []string{}
	for k in 0 .. 300 {
		docs << '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>Common</SHORT-NAME><ELEMENTS><X><SHORT-NAME>x${k}</SHORT-NAME></X></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'
	}
	m := model_of(...docs)
	assert m.identifiable_count() == 301
	all := m.find_all('/Common')
	assert all.len == 300
	assert all.map(it.doc) == []u32{len: 300, init: u32(index)}
	assert m.fragments.len == 0 // packages are not listed
	assert (m.find('/Common/x299') or { panic('x299') }).doc == 299
}

fn test_ports_of_takes_the_fragment_that_has_the_interface() {
	no_tref := '${pkg_open}<APPLICATION-SW-COMPONENT-TYPE><SHORT-NAME>S</SHORT-NAME><PORTS>
		<R-PORT-PROTOTYPE><SHORT-NAME>In</SHORT-NAME></R-PORT-PROTOTYPE></PORTS></APPLICATION-SW-COMPONENT-TYPE>${pkg_close}'
	with_tref := '${pkg_open}<APPLICATION-SW-COMPONENT-TYPE><SHORT-NAME>S</SHORT-NAME><PORTS>
		<R-PORT-PROTOTYPE><SHORT-NAME>In</SHORT-NAME><REQUIRED-INTERFACE-TREF DEST="SENDER-RECEIVER-INTERFACE">/P/I</REQUIRED-INTERFACE-TREF></R-PORT-PROTOTYPE>
		</PORTS></APPLICATION-SW-COMPONENT-TYPE>${pkg_close}'
	m := model_of(no_tref, with_tref)
	s := m.find('/P/S') or { panic('no /P/S') }
	ports := m.ports_of(s)
	assert ports.len == 1
	assert ports[0].iface == '/P/I'
}

// --- regressions from the third review -----------------------------------------------------

fn test_diff_tells_a_new_item_from_a_new_field_of_an_item() {
	v := fn (extra string) string {
		return '${pkg_open}<C><SHORT-NAME>c</SHORT-NAME><VS><V><DEFINITION-REF DEST="D">/D/X</DEFINITION-REF><VALUE>1</VALUE>${extra}</V></VS><L><S DEST="A">/a/b</S><S DEST="A">/a/c</S></L></C>${pkg_close}'
	}
	a := model_of(v(''))
	b := model_of(v('<IS-AUTO-VALUE>true</IS-AUTO-VALUE>').replace('</L>', '<S DEST="A">/a/d</S></L>'))
	d := diff(a, b, DiffOptions{})
	assert d.len == 1
	assert d[0].items_added.len == 1 // the new S, not V[X], which both sides have
	assert d[0].items_added[0].starts_with('L/S{')
	assert d[0].items_removed.len == 0
	assert item_of('L/S{1a2b}@DEST') == 'L/S{1a2b}'
	assert item_of('P/V[X]#2/VALUE') == 'P/V[X]#2'
	assert item_of('ADMIN-DATA/SDG') == ''
}

fn test_a_model_can_be_freed_and_loaded_again() {
	for _ in 0 .. 3 {
		mut m := load_fixtures()
		assert m.identifiable_count() == 22
		m.free()
		assert m.docs.len == 0
	}
}

// tool_connections is how testdata/service.arxml writes what AUTOSAR has no element for
const tool_connections = CheckOptions{
	service_connector: 'Tool:FarEnd'
	unconnected:       'Tool:LeftOpen'
}

fn service_model() Model {
	mut m := Model.new()
	m.load(os.join_path(testdata, 'service.arxml')) or { panic(err) }
	return m
}

fn instance_names(m &Model, list []PortInstance) []string {
	mut out := []string{}
	for it in list {
		out << '${m.path(it.prototype)}.${m.short_name(it.port.port)}'
	}
	return out
}

fn test_service_connectors_reach_nested_prototypes_and_only_the_root_is_checked() {
	m := service_model()
	c := m.check_compositions(tool_connections)
	assert c.compositions == 3 // Top, Inner, Bus; Library is not instantiated from the root
	assert c.skipped == 1
	assert c.dangling.len == 0 // one-sided service connectors, either way round, are not dangling
	// bus.Speed and bus.Nowhere both delegate inwards to sensor.Speed, which has a data
	// mapping, so both count as mapped
	want_unconnected := ['/T/Inner/forgotten.Mode']
	assert instance_names(m, c.unconnected) == want_unconnected
	want_unused := ['/T/Top/bsw.Spare']
	assert instance_names(m, c.unused) == want_unused
	assert c.terminated == 1 // sensor.Unused
	assert c.mapped == 2
}

fn test_service_end_reads_the_admin_data() {
	m := service_model()
	conn := m.find('/T/Top/bsw_Switch_app_Mode') or { panic('no connector') }
	sdg := m.service_connector_sdg(conn, tool_connections.service_connector) or {
		panic('no service connector SDG')
	}
	ctx, port, provides := m.service_end(sdg) or { panic('end does not resolve') }
	assert m.path(ctx) == '/T/Inner/app'
	assert m.path(port) == '/T/App/Mode'
	assert !provides
}

fn test_mode_connections_need_the_same_group_prototype_name_and_modes() {
	m := service_model()
	mm := m.check_mode_connections(tool_connections)
	// app: same prototype name, an equal mode group at another path: fine
	assert mm.len == 1
	assert mm[0].requester == '/T/Inner/retyped.Mode'
	assert mm[0].provider == '/T/Top/bsw.Switch'
	assert mm[0].reason.contains('mode group prototype Mdgp_Partition, provider has Mdgp')
}

fn test_one_sided_service_connectors_are_dangling_by_the_standard() {
	m := service_model()
	c := m.check_compositions()
	// AUTOSAR: an assembly connector needs both ends; a tool's service connectors only count
	// when a connections file names them
	assert c.dangling.len == 3
	assert c.dangling.filter(it.text.contains('has no REQUESTER-IREF')).len == 2
	assert c.dangling.filter(it.text.contains('has no PROVIDER-IREF')).len == 1
	want := ['/T/Inner/app.Mode', '/T/Inner/retyped.Mode', '/T/Inner/forgotten.Mode']
	assert instance_names(m, c.unconnected).filter(it.contains('.Mode')) == want
	assert c.terminated == 0
	assert m.check_mode_connections().len == 0
}

fn test_each_connections_setting_counts_alone() {
	m := service_model()
	sc := m.check_compositions(service_connector: tool_connections.service_connector)
	assert sc.dangling.len == 0
	assert sc.terminated == 0
	un := m.check_compositions(unconnected: tool_connections.unconnected)
	assert un.dangling.len == 3
	assert un.terminated == 1
	// another tool's names match nothing
	other := m.check_compositions(service_connector: 'Other:Connector', unconnected: 'Other:Port')
	assert other.dangling.len == 3
	assert other.terminated == 0
}

fn test_a_connections_file_gives_the_options_and_refuses_what_it_does_not_know() {
	text := 'service_connector = "Tool:FarEnd"\nunconnected = "Tool:LeftOpen"\n'
	assert parse_connections(text, 'f.toml')! == tool_connections
	assert parse_connections('', 'f.toml')! == CheckOptions{}
	for bad, want in {
		'left_open = "x"':        'f.toml: unknown setting `left_open`'
		'unconnected = 3':        'f.toml: `unconnected` takes a string'
		'service_connector = ""': 'f.toml: `service_connector` takes a string'
	} {
		parse_connections(bad, 'f.toml') or {
			assert err.msg() == want
			continue
		}
		assert false, bad
	}
}

fn test_feeds_follow_service_connectors_mappings_and_ports_left_open_to_atomic_ports() {
	m := service_model()
	f := m.check_feeds(tool_connections)
	// bsw.Data: reversed service connector; sensor.Speed: data mapping; sensor.Unused: left open
	assert instance_names(m, f.unfed) == ['/T/Inner/forgotten.Mode']
	assert f.open == 0
	assert f.orphans == 0 // Bus delegates both its ports inwards
	plain := m.check_feeds()
	names := instance_names(m, plain.unfed)
	assert '/T/Bus/sensor.Unused' in names // that it is left open is a tool's admin data
	assert '/T/Bus/sensor.Speed' !in names // the data mapping is AUTOSAR
}

fn test_harmless_differences_are_calibration_service_default_and_mapped_types() {
	maps := {
		'Flag_T':  'boolean'
		'boolean': 'boolean'
	}
	cal := FactChange{
		key: 'P/SW-CALIBRATION-ACCESS'
		old: 'READ-WRITE'
	}
	svc := FactChange{
		key: 'IS-SERVICE'
		old: 'false'
	}
	mapped := FactChange{
		key: 'P/TYPE-TREF'
		old: 'Flag_T'
		new: 'boolean'
	}
	dest := FactChange{
		key: 'P/TYPE-TREF@DEST'
		old: 'APPLICATION-PRIMITIVE-DATA-TYPE'
		new: 'IMPLEMENTATION-DATA-TYPE'
	}
	other := FactChange{
		key: 'P/TYPE-TREF'
		old: 'Config_T'
		new: 'OtherConfig_T'
	}
	assert harmless(cal, [cal], maps)
	assert harmless(svc, [svc], maps)
	assert harmless(mapped, [mapped, dest], maps)
	assert harmless(dest, [mapped, dest], maps)
	assert !harmless(other, [other], maps)
	assert !harmless(FactChange{ key: 'IS-SERVICE', old: 'true' }, [], maps)
}

fn test_c_shapes_compare_the_typedef_not_the_spelling() {
	assert platform_name('32', '') == 'uint32'
	assert platform_name('16', '2C') == 'sint16'
	assert platform_name('1', 'BOOLEAN') == 'boolean'
	assert without_enums('uint8 enum{A=0,B=1}') == 'uint8'
	assert without_enums('structure{a:uint8 enum{X=1}; b:uint16}') == 'structure{a:uint8; b:uint16}'
}

fn test_connectors_match_elements_by_name_or_drop_them() {
	sr := fn (names ...string) IfaceShape {
		mut e := map[string]string{}
		for n in names {
			e[n] = ''
		}
		return IfaceShape{
			kind:  'SENDER-RECEIVER-INTERFACE'
			elems: e
		}
	}
	assert compat_reason(sr('a'), sr('a', 'b')) == '' // a provider may offer more
	assert compat_reason(sr('a', 'c'), sr('a')) == 'provider lacks c'
	cs := IfaceShape{
		kind:  'CLIENT-SERVER-INTERFACE'
		elems: {
			'Op': 'IN,OUT'
		}
	}
	cs2 := IfaceShape{
		kind:  'CLIENT-SERVER-INTERFACE'
		elems: {
			'Op': 'IN'
		}
	}
	assert compat_reason(cs, cs2) == 'arguments differ: Op(IN,OUT) vs (IN)'
	assert compat_reason(sr('a'), cs).starts_with('interface kinds differ')
}

fn test_an_invalidation_policy_that_never_invalidates_is_harmless() {
	p := 'INVALIDATION-POLICYS/INVALIDATION-POLICY'
	dont := [FactChange{
		key: '${p}/DATA-ELEMENT-REF'
		old: 'Speed'
	}, FactChange{
		key: '${p}/HANDLE-INVALID'
		old: 'DONT-INVALIDATE'
	}]
	assert dont.all(harmless(it, dont, map[string]string{}))
	keep := [FactChange{
		key: '${p}/DATA-ELEMENT-REF'
		old: 'Speed'
	}, FactChange{
		key: '${p}/HANDLE-INVALID'
		old: 'KEEP'
	}]
	assert !keep.any(harmless(it, keep, map[string]string{}))
}

fn test_a_port_with_port_defined_arguments_has_one_client() {
	mut m := Model.new()
	from_string(mut m, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
		<CLIENT-SERVER-INTERFACE><SHORT-NAME>Req</SHORT-NAME><OPERATIONS>
		<CLIENT-SERVER-OPERATION><SHORT-NAME>GetState</SHORT-NAME></CLIENT-SERVER-OPERATION>
		</OPERATIONS></CLIENT-SERVER-INTERFACE>
		<SERVICE-SW-COMPONENT-TYPE><SHORT-NAME>Srv</SHORT-NAME><PORTS>
		<P-PORT-PROTOTYPE><SHORT-NAME>UR_A</SHORT-NAME><PROVIDED-INTERFACE-TREF DEST="CLIENT-SERVER-INTERFACE">/P/Req</PROVIDED-INTERFACE-TREF></P-PORT-PROTOTYPE>
		<P-PORT-PROTOTYPE><SHORT-NAME>UR_B</SHORT-NAME><PROVIDED-INTERFACE-TREF DEST="CLIENT-SERVER-INTERFACE">/P/Req</PROVIDED-INTERFACE-TREF></P-PORT-PROTOTYPE>
		<P-PORT-PROTOTYPE><SHORT-NAME>All</SHORT-NAME><PROVIDED-INTERFACE-TREF DEST="CLIENT-SERVER-INTERFACE">/P/Req</PROVIDED-INTERFACE-TREF></P-PORT-PROTOTYPE>
		</PORTS><INTERNAL-BEHAVIORS><SWC-INTERNAL-BEHAVIOR><SHORT-NAME>Ib</SHORT-NAME><PORT-API-OPTIONS>
		<PORT-API-OPTION><PORT-ARG-VALUES><PORT-DEFINED-ARGUMENT-VALUE><VALUE><NUMERICAL-VALUE-SPECIFICATION><VALUE>74</VALUE></NUMERICAL-VALUE-SPECIFICATION></VALUE></PORT-DEFINED-ARGUMENT-VALUE></PORT-ARG-VALUES>
		<PORT-REF DEST="P-PORT-PROTOTYPE">/P/Srv/UR_A</PORT-REF></PORT-API-OPTION>
		<PORT-API-OPTION><PORT-ARG-VALUES><PORT-DEFINED-ARGUMENT-VALUE><VALUE><NUMERICAL-VALUE-SPECIFICATION><VALUE>75</VALUE></NUMERICAL-VALUE-SPECIFICATION></VALUE></PORT-DEFINED-ARGUMENT-VALUE></PORT-ARG-VALUES>
		<PORT-REF DEST="P-PORT-PROTOTYPE">/P/Srv/UR_B</PORT-REF></PORT-API-OPTION>
		<PORT-API-OPTION><PORT-REF DEST="P-PORT-PROTOTYPE">/P/Srv/All</PORT-REF></PORT-API-OPTION>
		</PORT-API-OPTIONS></SWC-INTERNAL-BEHAVIOR></INTERNAL-BEHAVIORS></SERVICE-SW-COMPONENT-TYPE>
		<APPLICATION-SW-COMPONENT-TYPE><SHORT-NAME>App</SHORT-NAME><PORTS>
		<R-PORT-PROTOTYPE><SHORT-NAME>A</SHORT-NAME><REQUIRED-INTERFACE-TREF DEST="CLIENT-SERVER-INTERFACE">/P/Req</REQUIRED-INTERFACE-TREF></R-PORT-PROTOTYPE>
		<R-PORT-PROTOTYPE><SHORT-NAME>B</SHORT-NAME><REQUIRED-INTERFACE-TREF DEST="CLIENT-SERVER-INTERFACE">/P/Req</REQUIRED-INTERFACE-TREF></R-PORT-PROTOTYPE>
		<R-PORT-PROTOTYPE><SHORT-NAME>All</SHORT-NAME><REQUIRED-INTERFACE-TREF DEST="CLIENT-SERVER-INTERFACE">/P/Req</REQUIRED-INTERFACE-TREF></R-PORT-PROTOTYPE>
		</PORTS></APPLICATION-SW-COMPONENT-TYPE>
		<COMPOSITION-SW-COMPONENT-TYPE><SHORT-NAME>Top</SHORT-NAME><COMPONENTS>
		<SW-COMPONENT-PROTOTYPE><SHORT-NAME>srv</SHORT-NAME><TYPE-TREF DEST="SERVICE-SW-COMPONENT-TYPE">/P/Srv</TYPE-TREF></SW-COMPONENT-PROTOTYPE>
		<SW-COMPONENT-PROTOTYPE><SHORT-NAME>c1</SHORT-NAME><TYPE-TREF DEST="APPLICATION-SW-COMPONENT-TYPE">/P/App</TYPE-TREF></SW-COMPONENT-PROTOTYPE>
		<SW-COMPONENT-PROTOTYPE><SHORT-NAME>c2</SHORT-NAME><TYPE-TREF DEST="APPLICATION-SW-COMPONENT-TYPE">/P/App</TYPE-TREF></SW-COMPONENT-PROTOTYPE>
		</COMPONENTS><CONNECTORS>' + conn('c1A', 'UR_A', 'c1', 'A') + conn('c2A', 'UR_A', 'c2', 'A') +
		conn('c1B', 'UR_B', 'c1', 'B') + conn('c1All', 'All', 'c1', 'All') + conn('c2All', 'All', 'c2', 'All') +
		'</CONNECTORS></COMPOSITION-SW-COMPONENT-TYPE>
		</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	pa := m.check_port_args(CheckOptions{})
	assert pa.ports == 2
	// UR_B has one client, All has two but no argument values
	assert pa.shared.len == 1
	assert pa.shared[0].provider == '/P/Top/srv.UR_A'
	assert pa.shared[0].values == ['74']
	assert pa.shared[0].requesters == ['c1.A', 'c2.A']
}

fn conn(name string, pport string, rctx string, rport string) string {
	return '<ASSEMBLY-SW-CONNECTOR><SHORT-NAME>${name}</SHORT-NAME>
		<PROVIDER-IREF><CONTEXT-COMPONENT-REF DEST="SW-COMPONENT-PROTOTYPE">/P/Top/srv</CONTEXT-COMPONENT-REF>
		<TARGET-P-PORT-REF DEST="P-PORT-PROTOTYPE">/P/Srv/${pport}</TARGET-P-PORT-REF></PROVIDER-IREF>
		<REQUESTER-IREF><CONTEXT-COMPONENT-REF DEST="SW-COMPONENT-PROTOTYPE">/P/Top/${rctx}</CONTEXT-COMPONENT-REF>
		<TARGET-R-PORT-REF DEST="R-PORT-PROTOTYPE">/P/App/${rport}</TARGET-R-PORT-REF></REQUESTER-IREF></ASSEMBLY-SW-CONNECTOR>'
}

fn test_an_interface_split_across_files_that_disagree_is_reported() {
	mut m := Model.new()
	iface := fn (arg string) string {
		return '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>PortInterfaces</SHORT-NAME><ELEMENTS>
		<CLIENT-SERVER-INTERFACE><SHORT-NAME>UserRequest</SHORT-NAME><OPERATIONS>
		<CLIENT-SERVER-OPERATION><SHORT-NAME>GetState</SHORT-NAME><ARGUMENTS>
		<ARGUMENT-DATA-PROTOTYPE><SHORT-NAME>${arg}</SHORT-NAME><DIRECTION>OUT</DIRECTION></ARGUMENT-DATA-PROTOTYPE>
		</ARGUMENTS></CLIENT-SERVER-OPERATION></OPERATIONS></CLIENT-SERVER-INTERFACE>
		<CLIENT-SERVER-INTERFACE><SHORT-NAME>Stub</SHORT-NAME></CLIENT-SERVER-INTERFACE>
		</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'
	}
	from_string(mut m, iface('state'))
	from_string(mut m, iface('state'))
	assert m.check_split_interfaces().len == 0 // same copy twice, and an empty stub
	from_string(mut m, iface('arg'))
	si := m.check_split_interfaces()
	assert si.len == 1
	assert si[0].path == '/PortInterfaces/UserRequest'
	assert si[0].merged.starts_with('GetState(arg:OUT, state:OUT) merged from ')
}

fn test_elements_split_across_files_compare_what_the_rte_uses() {
	mut m := Model.new()
	doc := fn (literals string, init string, limit string) string {
		return '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>T</SHORT-NAME><ELEMENTS>
		<COMPU-METHOD><SHORT-NAME>Mode_T</SHORT-NAME><CATEGORY>TEXTTABLE</CATEGORY><COMPU-INTERNAL-TO-PHYS><COMPU-SCALES>${literals}</COMPU-SCALES></COMPU-INTERNAL-TO-PHYS></COMPU-METHOD>
		<CONSTANT-SPECIFICATION><SHORT-NAME>C_Mode_IV</SHORT-NAME><VALUE-SPEC><TEXT-VALUE-SPECIFICATION><SHORT-LABEL>L${init}</SHORT-LABEL><VALUE>${init}</VALUE></TEXT-VALUE-SPECIFICATION></VALUE-SPEC></CONSTANT-SPECIFICATION>
		<DATA-CONSTR><SHORT-NAME>DC</SHORT-NAME><DATA-CONSTR-RULES><DATA-CONSTR-RULE><INTERNAL-CONSTRS><LOWER-LIMIT>0${limit}</LOWER-LIMIT><UPPER-LIMIT>15</UPPER-LIMIT></INTERNAL-CONSTRS></DATA-CONSTR-RULE></DATA-CONSTR-RULES></DATA-CONSTR>
		</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'
	}
	scale := fn (sym string, v int) string {
		return '<COMPU-SCALE><SYMBOL>${sym}</SYMBOL><LOWER-LIMIT>${v}</LOWER-LIMIT><UPPER-LIMIT>${v}</UPPER-LIMIT></COMPU-SCALE>'
	}
	both := scale('Off', 0) + scale('On', 1)
	from_string(mut m, doc(both, 'Off', '.0'))
	// the same: other label, a number for the literal, 0 for 0.0
	from_string(mut m, doc(both, '0', ''))
	assert m.check_split_elements().len == 0
	// a copy without the literal On, and a constant with another literal
	from_string(mut m, doc(scale('Off', 0), 'On', ''))
	got := m.check_split_elements().map(it.path)
	assert got == ['/T/C_Mode_IV', '/T/Mode_T']
}

fn test_init_literals_are_checked_against_every_copy_of_the_compu_method() {
	mut m := Model.new()
	compu := fn (body string) string {
		return '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>S</SHORT-NAME><ELEMENTS>
		<COMPU-METHOD><SHORT-NAME>CM</SHORT-NAME>${body}</COMPU-METHOD></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'
	}
	texttable := fn (vts []string) string {
		mut sc := ''
		for i, v in vts {
			sc += '<COMPU-SCALE><LOWER-LIMIT>${i}</LOWER-LIMIT><UPPER-LIMIT>${i}</UPPER-LIMIT><COMPU-CONST><VT>${v}</VT></COMPU-CONST></COMPU-SCALE>'
		}
		return '<CATEGORY>TEXTTABLE</CATEGORY><COMPU-INTERNAL-TO-PHYS><COMPU-SCALES>${sc}</COMPU-SCALES></COMPU-INTERNAL-TO-PHYS>'
	}
	from_string(mut m, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
		<IMPLEMENTATION-DATA-TYPE><SHORT-NAME>T</SHORT-NAME><CATEGORY>VALUE</CATEGORY><SW-DATA-DEF-PROPS><SW-DATA-DEF-PROPS-VARIANTS><SW-DATA-DEF-PROPS-CONDITIONAL>
		<COMPU-METHOD-REF DEST="COMPU-METHOD">/S/CM</COMPU-METHOD-REF></SW-DATA-DEF-PROPS-CONDITIONAL></SW-DATA-DEF-PROPS-VARIANTS></SW-DATA-DEF-PROPS></IMPLEMENTATION-DATA-TYPE>
		<SENDER-RECEIVER-INTERFACE><SHORT-NAME>I</SHORT-NAME><DATA-ELEMENTS><VARIABLE-DATA-PROTOTYPE><SHORT-NAME>e</SHORT-NAME>
		<TYPE-TREF DEST="IMPLEMENTATION-DATA-TYPE">/P/T</TYPE-TREF></VARIABLE-DATA-PROTOTYPE></DATA-ELEMENTS></SENDER-RECEIVER-INTERFACE>
		<CONSTANT-SPECIFICATION><SHORT-NAME>C_IV</SHORT-NAME><VALUE-SPEC><TEXT-VALUE-SPECIFICATION><VALUE>NotAvailable</VALUE></TEXT-VALUE-SPECIFICATION></VALUE-SPEC></CONSTANT-SPECIFICATION>
		<APPLICATION-SW-COMPONENT-TYPE><SHORT-NAME>A</SHORT-NAME><PORTS><R-PORT-PROTOTYPE><SHORT-NAME>r</SHORT-NAME>
		<REQUIRED-COM-SPECS><NONQUEUED-RECEIVER-COM-SPEC><DATA-ELEMENT-REF DEST="VARIABLE-DATA-PROTOTYPE">/P/I/e</DATA-ELEMENT-REF>
		<INIT-VALUE><CONSTANT-REFERENCE><CONSTANT-REF DEST="CONSTANT-SPECIFICATION">/P/C_IV</CONSTANT-REF></CONSTANT-REFERENCE></INIT-VALUE>
		</NONQUEUED-RECEIVER-COM-SPEC></REQUIRED-COM-SPECS><REQUIRED-INTERFACE-TREF DEST="SENDER-RECEIVER-INTERFACE">/P/I</REQUIRED-INTERFACE-TREF>
		</R-PORT-PROTOTYPE></PORTS></APPLICATION-SW-COMPONENT-TYPE></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	from_string(mut m, compu(texttable(['Ok', 'NotAvailable'])))
	from_string(mut m, compu('<CATEGORY>TEXTTABLE</CATEGORY>')) // a stub: no scales
	assert m.check_init_literals().len == 0
	// another copy, with other spellings
	from_string(mut m, compu(texttable(['State_Ok', 'State_NotAvailable'])))
	got := m.check_init_literals()
	assert got.len == 1
	assert got[0].constant == '/P/C_IV' && got[0].literal == 'NotAvailable' && !got[0].missing
	assert got[0].ports == ['/P/A/r.e']
}

fn test_client_server_argument_types_are_compared_by_c_shape() {
	mut m := Model.new()
	iface := fn (pkg string, ty string) string {
		return '<AR-PACKAGE><SHORT-NAME>${pkg}</SHORT-NAME><ELEMENTS><CLIENT-SERVER-INTERFACE><SHORT-NAME>R</SHORT-NAME><OPERATIONS>
		<CLIENT-SERVER-OPERATION><SHORT-NAME>Start</SHORT-NAME><ARGUMENTS><ARGUMENT-DATA-PROTOTYPE><SHORT-NAME>In</SHORT-NAME>
		<TYPE-TREF DEST="IMPLEMENTATION-DATA-TYPE">/T/${ty}</TYPE-TREF><DIRECTION>IN</DIRECTION></ARGUMENT-DATA-PROTOTYPE></ARGUMENTS>
		</CLIENT-SERVER-OPERATION></OPERATIONS></CLIENT-SERVER-INTERFACE></ELEMENTS></AR-PACKAGE>'
	}
	from_string(mut m, '<AUTOSAR><AR-PACKAGES>
		<AR-PACKAGE><SHORT-NAME>T</SHORT-NAME><ELEMENTS>
		<SW-BASE-TYPE><SHORT-NAME>u8</SHORT-NAME><BASE-TYPE-SIZE>8</BASE-TYPE-SIZE></SW-BASE-TYPE>
		<IMPLEMENTATION-DATA-TYPE><SHORT-NAME>Scalar</SHORT-NAME><CATEGORY>VALUE</CATEGORY><SW-DATA-DEF-PROPS><SW-DATA-DEF-PROPS-VARIANTS><SW-DATA-DEF-PROPS-CONDITIONAL>
		<BASE-TYPE-REF DEST="SW-BASE-TYPE">/T/u8</BASE-TYPE-REF></SW-DATA-DEF-PROPS-CONDITIONAL></SW-DATA-DEF-PROPS-VARIANTS></SW-DATA-DEF-PROPS></IMPLEMENTATION-DATA-TYPE>
		<IMPLEMENTATION-DATA-TYPE><SHORT-NAME>Array</SHORT-NAME><CATEGORY>ARRAY</CATEGORY><SUB-ELEMENTS><IMPLEMENTATION-DATA-TYPE-ELEMENT>
		<SHORT-NAME>e</SHORT-NAME><CATEGORY>TYPE_REFERENCE</CATEGORY><ARRAY-SIZE>1</ARRAY-SIZE><SW-DATA-DEF-PROPS><SW-DATA-DEF-PROPS-VARIANTS><SW-DATA-DEF-PROPS-CONDITIONAL>
		<IMPLEMENTATION-DATA-TYPE-REF DEST="IMPLEMENTATION-DATA-TYPE">/T/Scalar</IMPLEMENTATION-DATA-TYPE-REF></SW-DATA-DEF-PROPS-CONDITIONAL></SW-DATA-DEF-PROPS-VARIANTS></SW-DATA-DEF-PROPS>
		</IMPLEMENTATION-DATA-TYPE-ELEMENT></SUB-ELEMENTS></IMPLEMENTATION-DATA-TYPE></ELEMENTS></AR-PACKAGE>' +
		iface('Client', 'Array') + iface('Server', 'Scalar') + '
		<AR-PACKAGE><SHORT-NAME>C</SHORT-NAME><ELEMENTS>
		<APPLICATION-SW-COMPONENT-TYPE><SHORT-NAME>Cl</SHORT-NAME><PORTS><R-PORT-PROTOTYPE><SHORT-NAME>r</SHORT-NAME>
		<REQUIRED-INTERFACE-TREF DEST="CLIENT-SERVER-INTERFACE">/Client/R</REQUIRED-INTERFACE-TREF></R-PORT-PROTOTYPE></PORTS></APPLICATION-SW-COMPONENT-TYPE>
		<APPLICATION-SW-COMPONENT-TYPE><SHORT-NAME>Sv</SHORT-NAME><PORTS><P-PORT-PROTOTYPE><SHORT-NAME>p</SHORT-NAME>
		<PROVIDED-INTERFACE-TREF DEST="CLIENT-SERVER-INTERFACE">/Server/R</PROVIDED-INTERFACE-TREF></P-PORT-PROTOTYPE></PORTS></APPLICATION-SW-COMPONENT-TYPE>
		<COMPOSITION-SW-COMPONENT-TYPE><SHORT-NAME>Top</SHORT-NAME><COMPONENTS>
		<SW-COMPONENT-PROTOTYPE><SHORT-NAME>cl</SHORT-NAME><TYPE-TREF DEST="APPLICATION-SW-COMPONENT-TYPE">/C/Cl</TYPE-TREF></SW-COMPONENT-PROTOTYPE>
		<SW-COMPONENT-PROTOTYPE><SHORT-NAME>sv</SHORT-NAME><TYPE-TREF DEST="APPLICATION-SW-COMPONENT-TYPE">/C/Sv</TYPE-TREF></SW-COMPONENT-PROTOTYPE>
		</COMPONENTS><CONNECTORS><ASSEMBLY-SW-CONNECTOR><SHORT-NAME>k</SHORT-NAME>
		<PROVIDER-IREF><CONTEXT-COMPONENT-REF DEST="SW-COMPONENT-PROTOTYPE">/C/Top/sv</CONTEXT-COMPONENT-REF><TARGET-P-PORT-REF DEST="P-PORT-PROTOTYPE">/C/Sv/p</TARGET-P-PORT-REF></PROVIDER-IREF>
		<REQUESTER-IREF><CONTEXT-COMPONENT-REF DEST="SW-COMPONENT-PROTOTYPE">/C/Top/cl</CONTEXT-COMPONENT-REF><TARGET-R-PORT-REF DEST="R-PORT-PROTOTYPE">/C/Cl/r</TARGET-R-PORT-REF></REQUESTER-IREF>
		</ASSEMBLY-SW-CONNECTOR></CONNECTORS></COMPOSITION-SW-COMPONENT-TYPE></ELEMENTS></AR-PACKAGE>
		</AR-PACKAGES></AUTOSAR>')
	at := m.check_cs_argument_types(CheckOptions{})
	assert at.len == 1
	assert at[0].reason == 'Start argument 1: requires uint8[1], provided uint8'
}

const two_copies = '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>T</SHORT-NAME><AR-PACKAGES>
	<AR-PACKAGE><SHORT-NAME>R23</SHORT-NAME><ELEMENTS>
	<IMPLEMENTATION-DATA-TYPE UUID="u1"><SHORT-NAME>Ts</SHORT-NAME><CATEGORY>STRUCTURE</CATEGORY><SUB-ELEMENTS>
	<IMPLEMENTATION-DATA-TYPE-ELEMENT><SHORT-NAME>ns</SHORT-NAME><CATEGORY>VALUE</CATEGORY></IMPLEMENTATION-DATA-TYPE-ELEMENT>
	<IMPLEMENTATION-DATA-TYPE-ELEMENT><SHORT-NAME>s</SHORT-NAME><CATEGORY>VALUE</CATEGORY></IMPLEMENTATION-DATA-TYPE-ELEMENT>
	</SUB-ELEMENTS></IMPLEMENTATION-DATA-TYPE></ELEMENTS></AR-PACKAGE>
	<AR-PACKAGE><SHORT-NAME>R21</SHORT-NAME><ELEMENTS>
	<IMPLEMENTATION-DATA-TYPE UUID="u2"><SHORT-NAME>Ts</SHORT-NAME><CATEGORY>STRUCTURE</CATEGORY><SUB-ELEMENTS>
	<IMPLEMENTATION-DATA-TYPE-ELEMENT><SHORT-NAME>status</SHORT-NAME><CATEGORY>VALUE</CATEGORY></IMPLEMENTATION-DATA-TYPE-ELEMENT>
	<IMPLEMENTATION-DATA-TYPE-ELEMENT><SHORT-NAME>s</SHORT-NAME><CATEGORY>TYPE_REFERENCE</CATEGORY></IMPLEMENTATION-DATA-TYPE-ELEMENT>
	<IMPLEMENTATION-DATA-TYPE-ELEMENT><SHORT-NAME>ns</SHORT-NAME><CATEGORY>VALUE</CATEGORY></IMPLEMENTATION-DATA-TYPE-ELEMENT>
	</SUB-ELEMENTS></IMPLEMENTATION-DATA-TYPE></ELEMENTS></AR-PACKAGE>
	</AR-PACKAGES></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'

fn test_diff_elements_compares_two_copies_by_relative_path() {
	m := model_of(two_copies)
	a := m.find('/T/R23/Ts') or { panic('a') }
	b := m.find('/T/R21/Ts') or { panic('b') }
	mut d := map[string]ElementChange{}
	for c in m.diff_elements(a, b, DiffOptions{ ignore_attrs: ['UUID'] }) {
		d[c.path] = c
	}
	// ns moved (order is no change), status is new, s changed its category
	assert d.keys().sorted() == ['/s', '/status']
	assert d['/status'].kind == .added
	assert fact_lines(d['/s']) == ['CATEGORY: VALUE -> TYPE_REFERENCE']
	assert m.diff_elements(a, a, DiffOptions{}).len == 0
}

const shapes_doc = '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
	<SW-BASE-TYPE><SHORT-NAME>u8</SHORT-NAME><BASE-TYPE-SIZE>8</BASE-TYPE-SIZE><NATIVE-DECLARATION>uint8</NATIVE-DECLARATION></SW-BASE-TYPE>
	<IMPLEMENTATION-DATA-TYPE><SHORT-NAME>uint8</SHORT-NAME><CATEGORY>VALUE</CATEGORY><SW-DATA-DEF-PROPS><SW-DATA-DEF-PROPS-VARIANTS><SW-DATA-DEF-PROPS-CONDITIONAL>
	<BASE-TYPE-REF DEST="SW-BASE-TYPE">/P/u8</BASE-TYPE-REF></SW-DATA-DEF-PROPS-CONDITIONAL></SW-DATA-DEF-PROPS-VARIANTS></SW-DATA-DEF-PROPS></IMPLEMENTATION-DATA-TYPE>
	<IMPLEMENTATION-DATA-TYPE><SHORT-NAME>Data1</SHORT-NAME><CATEGORY>ARRAY</CATEGORY><SUB-ELEMENTS><IMPLEMENTATION-DATA-TYPE-ELEMENT>
	<SHORT-NAME>E</SHORT-NAME><CATEGORY>TYPE_REFERENCE</CATEGORY><ARRAY-SIZE>1</ARRAY-SIZE><SW-DATA-DEF-PROPS><SW-DATA-DEF-PROPS-VARIANTS><SW-DATA-DEF-PROPS-CONDITIONAL>
	<IMPLEMENTATION-DATA-TYPE-REF DEST="IMPLEMENTATION-DATA-TYPE">/P/uint8</IMPLEMENTATION-DATA-TYPE-REF></SW-DATA-DEF-PROPS-CONDITIONAL></SW-DATA-DEF-PROPS-VARIANTS></SW-DATA-DEF-PROPS>
	</IMPLEMENTATION-DATA-TYPE-ELEMENT></SUB-ELEMENTS></IMPLEMENTATION-DATA-TYPE>
	<CLIENT-SERVER-INTERFACE><SHORT-NAME>I</SHORT-NAME><OPERATIONS><CLIENT-SERVER-OPERATION><SHORT-NAME>Op</SHORT-NAME><ARGUMENTS>
	<ARGUMENT-DATA-PROTOTYPE><SHORT-NAME>a</SHORT-NAME><TYPE-TREF DEST="IMPLEMENTATION-DATA-TYPE">/P/uint8</TYPE-TREF></ARGUMENT-DATA-PROTOTYPE>
	<ARGUMENT-DATA-PROTOTYPE><SHORT-NAME>b</SHORT-NAME><TYPE-TREF DEST="IMPLEMENTATION-DATA-TYPE">/P/Data1</TYPE-TREF></ARGUMENT-DATA-PROTOTYPE>
	<ARGUMENT-DATA-PROTOTYPE><SHORT-NAME>c</SHORT-NAME><TYPE-TREF DEST="IMPLEMENTATION-DATA-TYPE">/P/Gone</TYPE-TREF></ARGUMENT-DATA-PROTOTYPE>
	</ARGUMENTS></CLIENT-SERVER-OPERATION></OPERATIONS></CLIENT-SERVER-INTERFACE>
	</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'

fn test_type_ref_shape_is_the_c_shape_of_the_referenced_type() {
	m := model_of(shapes_doc)
	shape := fn [m] (p string) string {
		return m.type_ref_shape(m.find(p) or { panic(p) })
	}
	assert shape('/P/I/Op/a') == 'uint8'
	assert shape('/P/I/Op/b') == 'uint8[1]'
	assert shape('/P/I/Op/c') == '' // not loaded
}

fn test_check_ecuc_duplicates_and_untasked_mappings() {
	mut m := Model.new()
	from_string(mut m, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>B</SHORT-NAME><ELEMENTS>
<BSW-MODULE-DESCRIPTION><SHORT-NAME>M</SHORT-NAME><INTERNAL-BEHAVIORS><BSW-INTERNAL-BEHAVIOR><SHORT-NAME>IB</SHORT-NAME><EVENTS>
<BSW-TIMING-EVENT><SHORT-NAME>T</SHORT-NAME></BSW-TIMING-EVENT>
<BSW-OPERATION-INVOKED-EVENT><SHORT-NAME>O</SHORT-NAME></BSW-OPERATION-INVOKED-EVENT>
</EVENTS></BSW-INTERNAL-BEHAVIOR></INTERNAL-BEHAVIORS></BSW-MODULE-DESCRIPTION></ELEMENTS></AR-PACKAGE>
<AR-PACKAGE><SHORT-NAME>E</SHORT-NAME><ELEMENTS><ECUC-MODULE-CONFIGURATION-VALUES><SHORT-NAME>Dcm</SHORT-NAME><CONTAINERS>
<ECUC-CONTAINER-VALUE><SHORT-NAME>X</SHORT-NAME><DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/D/DcmDspData</DEFINITION-REF><PARAMETER-VALUES>
<ECUC-TEXTUAL-PARAM-VALUE><DEFINITION-REF DEST="ECUC-FUNCTION-NAME-DEF">/D/DcmDspData/WriteFnc</DEFINITION-REF><VALUE>My_Write</VALUE></ECUC-TEXTUAL-PARAM-VALUE>
<ECUC-TEXTUAL-PARAM-VALUE><DEFINITION-REF DEST="ECUC-ENUMERATION-PARAM-DEF">/D/DcmDspData/Name</DEFINITION-REF><VALUE>Name_X</VALUE></ECUC-TEXTUAL-PARAM-VALUE>
<ECUC-NUMERICAL-PARAM-VALUE><DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">/D/DcmDspData/Size</DEFINITION-REF><VALUE>8</VALUE></ECUC-NUMERICAL-PARAM-VALUE>
<ECUC-NUMERICAL-PARAM-VALUE><DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">/D/DcmDspData/Size</DEFINITION-REF><VALUE>8</VALUE></ECUC-NUMERICAL-PARAM-VALUE>
<ECUC-NUMERICAL-PARAM-VALUE><DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">/D/DcmDspData/Pos</DEFINITION-REF><VALUE>1</VALUE></ECUC-NUMERICAL-PARAM-VALUE>
<ECUC-NUMERICAL-PARAM-VALUE><DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">/D/DcmDspData/Pos</DEFINITION-REF><VALUE>2</VALUE></ECUC-NUMERICAL-PARAM-VALUE>
</PARAMETER-VALUES></ECUC-CONTAINER-VALUE>
<ECUC-CONTAINER-VALUE><SHORT-NAME>MapT</SHORT-NAME><DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/R/Rte/RteBswEventToTaskMapping</DEFINITION-REF><REFERENCE-VALUES>
<ECUC-REFERENCE-VALUE><DEFINITION-REF DEST="ECUC-FOREIGN-REFERENCE-DEF">/R/Rte/RteBswEventToTaskMapping/RteBswEventRef</DEFINITION-REF><VALUE-REF DEST="BSW-TIMING-EVENT">/B/M/IB/T</VALUE-REF></ECUC-REFERENCE-VALUE>
</REFERENCE-VALUES></ECUC-CONTAINER-VALUE>
<ECUC-CONTAINER-VALUE><SHORT-NAME>MapO</SHORT-NAME><DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/R/Rte/RteBswEventToTaskMapping</DEFINITION-REF><REFERENCE-VALUES>
<ECUC-REFERENCE-VALUE><DEFINITION-REF DEST="ECUC-FOREIGN-REFERENCE-DEF">/R/Rte/RteBswEventToTaskMapping/RteBswEventRef</DEFINITION-REF><VALUE-REF DEST="BSW-OPERATION-INVOKED-EVENT">/B/M/IB/O</VALUE-REF></ECUC-REFERENCE-VALUE>
</REFERENCE-VALUES></ECUC-CONTAINER-VALUE>
<ECUC-CONTAINER-VALUE><SHORT-NAME>MapTask</SHORT-NAME><DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/R/Rte/RteBswEventToTaskMapping</DEFINITION-REF><REFERENCE-VALUES>
<ECUC-REFERENCE-VALUE><DEFINITION-REF DEST="ECUC-FOREIGN-REFERENCE-DEF">/R/Rte/RteBswEventToTaskMapping/RteBswEventRef</DEFINITION-REF><VALUE-REF DEST="BSW-TIMING-EVENT">/B/M/IB/T</VALUE-REF></ECUC-REFERENCE-VALUE>
<ECUC-REFERENCE-VALUE><DEFINITION-REF DEST="ECUC-REFERENCE-DEF">/R/Rte/RteBswEventToTaskMapping/RteBswMappedToTaskRef</DEFINITION-REF><VALUE-REF DEST="ECUC-CONTAINER-VALUE">/E/Os/Task</VALUE-REF></ECUC-REFERENCE-VALUE>
</REFERENCE-VALUES></ECUC-CONTAINER-VALUE>
</CONTAINERS></ECUC-MODULE-CONFIGURATION-VALUES></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	c := m.check_ecuc()
	assert c.duplicates.map(it.text) == ['X/Size = 8']
	assert c.untasked.len == 1
	assert c.untasked[0].container == '/E/Dcm/MapT'
	assert c.untasked[0].text.contains('BSW-TIMING-EVENT T')
}

fn test_connection_graph_flattens_compositions_and_lists_the_ports_nothing_reaches() {
	m := service_model()
	rows := m.connection_graph(tool_connections).map('${it.status} ${it.provider} ${it.requester}')
	assert rows == [
		'mapped  /T/Bus/sensor.Speed',
		'terminated  /T/Bus/sensor.Unused',
		'unfed  /T/Inner/forgotten.Mode',
		'unused /T/Top/bsw.Spare ',
		'connected /T/Top/bsw.Switch /T/Inner/app.Mode',
		'connected /T/Top/bsw.Switch /T/Inner/retyped.Mode',
		'connected /T/Top/server.Data /T/Top/bsw.Data',
	]
	// without a connections file the one-sided service connectors are dangling and the port left open is not known
	plain := m.connection_graph().map(it.status)
	assert plain.filter(it == 'dangling').len == 3
	assert 'terminated' !in plain
}

fn test_a_connector_with_both_ends_broken_is_two_findings() {
	mut m := Model.new()
	from_string(mut m, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
<COMPOSITION-SW-COMPONENT-TYPE><SHORT-NAME>Top</SHORT-NAME><CONNECTORS><ASSEMBLY-SW-CONNECTOR><SHORT-NAME>c</SHORT-NAME>
<PROVIDER-IREF><CONTEXT-COMPONENT-REF DEST="SW-COMPONENT-PROTOTYPE">/P/Top/x</CONTEXT-COMPONENT-REF></PROVIDER-IREF>
<REQUESTER-IREF><CONTEXT-COMPONENT-REF DEST="SW-COMPONENT-PROTOTYPE">/P/Top/y</CONTEXT-COMPONENT-REF></REQUESTER-IREF>
</ASSEMBLY-SW-CONNECTOR></CONNECTORS></COMPOSITION-SW-COMPONENT-TYPE></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')
	assert m.check_compositions().dangling.map(it.text) == [
		'/P/Top/c: PROVIDER-IREF: CONTEXT-COMPONENT-REF does not resolve',
		'/P/Top/c: REQUESTER-IREF: CONTEXT-COMPONENT-REF does not resolve',
	]
}
