// arxscope — parse ARXML with flatxml, index it, and report.
//
//   arxscope stats <file|dir>...        parse, index and resolve every reference; timings and counts
//   arxscope get <path> <file|dir>...   print the element at an AUTOSAR path
//   arxscope kinds <file|dir>...        how many identifiable elements of each kind
//   arxscope list <KIND> <file|dir>...  every identifiable element of one kind
//   arxscope values <file|dir>...       every ECUC value with its definition (arxml/ecucvalues.v)
//   arxscope ports <file|dir>...        are all required ports connected, and to a matching interface
//   arxscope diff <A> <B>               what changed from A to B, element by element
//   arxscope merge [-o out] <file|dir>... all inputs as one document, conflicts reported
//   arxscope set <EDITS> <file|dir>...  set ECUC values from `path = "text"` lines (arxml/setvalues.v)
//   arxscope dump <file>                one line per element and text run, for diffing against
//                                       another parser (tools/check_vs_expat.py)
module main

import arxml
import flatxml
import x.json2
import os
import strings
import time
import v.vmod

const version = vmod.decode(@VMOD_FILE) or { panic(err) }.version

const usage = 'usage:
  arxscope stats [-n N] <file|dir>...   parse, index, resolve references; -n lists up to N problems (10)
  arxscope get <path> <file|dir>...     print the element at an AUTOSAR path, e.g. /AUTOSAR/EcucDefs/ComM;
                                        each fragment of one split across files
  arxscope kinds [-n N] <file|dir>...   the N most common kinds of identifiable element (40)
  arxscope list <KIND> <file|dir>...    path and position of every identifiable element of a kind
  arxscope values [--all] <file|dir>...
                                        every ECUC module configuration, container and value, one a
                                        line: kind, definition, path, tab separated; the path of a value
                                        as `arxscope set` takes it, with ` = "text"`. A value from the
                                        first file that gives it;
                                        --all: from every file
  arxscope ports [-n N] [--unused] [--connections FILE] [--skip-harmless]
                 [--by-name-unconnected] <file|dir>...
                                        required ports without a provider, with several, or with a
                                        provider whose interface copy differs; by composition
                                        connectors and by port + interface name
                                        --connections F: how a tool writes connections AUTOSAR has
                                        no element for (arxml/connections.v)
                                        --unused: also the provided ports nothing connects
                                        --skip-harmless: not the interface differences that do not
                                        change the connection (calibration access, a default
                                        against absent, types of the same C shape)
                                        --by-name-unconnected: the ports without a provider by
                                        name, also when the model has compositions
                                        --write-baseline F: findings as stable keys, one per line;
                                        --baseline F: exit 1 on findings not in F (a CI
                                        gate); --json F: all findings as JSON
                                        --graph: instead, every connection between atomic components,
                                        compositions flattened, one a line: status (connected, open,
                                        mapped, terminated, unfed, unused, dangling), provider,
                                        requester, interface, connector; tab separated, sorted
                                        --graph-html F: the same as a web page F to open in a
                                        browser: pick a component, follow its connections
  arxscope diff [-i ATTR,..] [-x ELEM,..] [--all] <A> <B>
                                        added, removed and changed elements from A to B (each a
                                        file, dir or @list); -i/-x ignore attributes/elements
  arxscope merge [-o OUT] [-i ATTR,..] <file|dir>...
                                        write all inputs as one document (stdout or OUT): fragments
                                        of an element merge; where they disagree the first file wins;
                                        conflicts go to stderr; -i: attributes that may differ
  arxscope set [--dry-run] <EDITS> <file|dir>...
                                        set ECUC parameter and reference values from lines
                                        `path = "text"` (container path/definition name; for a
                                        reference the target path), as arxscope_ui records them; all
                                        or nothing; each changed file written back in place
  arxscope dump <file>                  canonical element/text stream, for tools/check_vs_expat.py
  arxscope version                      the version (also --version)

A <file|dir> argument may also be @list: a file with one path per line, which skips the walk.
Where copies of an element differ the first file counts, so list files highest priority first.
Directories are listed and files parsed on several threads; -j N sets how many. Hidden
directories and files (.git, .history, ...) are skipped, and symbolic links to directories.'

fn main() {
	// -j N may come anywhere
	mut argv := []string{}
	mut jobs := 0
	mut k := 1
	for k < os.args.len {
		if os.args[k] == '-j' {
			jobs = count_arg('-j', value_after(os.args, k))
			if jobs < 1 {
				jobs = 1
			}
			k += 2
			continue
		}
		argv << os.args[k]
		k++
	}
	opt := if jobs > 0 {
		arxml.LoadOptions{
			jobs: jobs
		}
	} else {
		arxml.LoadOptions{}
	}
	if argv.len == 1 && argv[0] in ['version', '--version'] {
		println('arxscope ${version}')
		return
	}
	if argv.len < 2 {
		eprintln(usage)
		exit(2)
	}
	args := argv[1..].clone()
	match argv[0] {
		'stats' { stats(args, opt) }
		'get' { get(args, opt) }
		'kinds' { kinds(args, opt) }
		'list' { list_kind(args, opt) }
		'values' { values_cmd(args, opt) }
		'ports' {
			if !ports(args, opt) {
				exit(1)
			}
		}
		'diff' { diff_cmd(args, opt) }
		'merge' { merge_cmd(args, opt) }
		'set' { set_cmd(args, opt) }
		'dump' { dump_events(args[0]) }
		else {
			eprintln(usage)
			exit(2)
		}
	}
}

// arxml_files expands directories into the .arxml files below them, sorted, and @list into
// the paths listed in that file; files stay as given.
fn arxml_files(paths []string, opt arxml.LoadOptions) []string {
	mut out := []string{}
	for p in paths {
		if p.starts_with('@') {
			lines := os.read_lines(p[1..]) or {
				eprintln(err)
				exit(1)
			}
			out << lines.map(it.trim_space()).filter(it.len > 0)
		} else {
			out << arxml.find_files([p], opt)
		}
	}
	return out
}

fn load_all(files []string, opt arxml.LoadOptions) (arxml.Model, time.Duration, time.Duration) {
	mut m := arxml.Model.new()
	mut sw := time.new_stopwatch()
	docs := arxml.parse_files(files, opt) or {
		eprintln(err)
		exit(1)
	}
	parse_t := sw.elapsed()
	sw.restart()
	for d in docs {
		m.add(d)
	}
	return m, parse_t, sw.elapsed()
}

fn stats(args []string, opt arxml.LoadOptions) {
	limit, paths := option_n(args, 10)
	files := arxml_files(paths, opt)
	if files.len == 0 {
		eprintln('no .arxml files in ${paths}')
		exit(1)
	}
	m, parse_t, index_t := load_all(files, opt)

	mut bytes := i64(0)
	mut nodes := i64(0)
	mut text_nodes := i64(0)
	mut attrs := i64(0)
	mut distinct := map[string]bool{}
	mut node_used := i64(0)
	mut node_reserved := i64(0)
	for d in m.docs {
		bytes += d.src_len
		nodes += d.len() - 1
		text_nodes += d.text_node_count()
		attrs += d.attr_tag.len
		for id in 2 .. d.tab.len() {
			distinct[d.tab.name(u32(id))] = true
		}
		used, reserved := d.node_bytes()
		node_used += used
		node_reserved += reserved
	}

	mut sw := time.new_stopwatch()
	rc := m.check_references()
	resolved := rc.resolved
	wrong_kind := rc.wrong_kind
	not_found := rc.not_found
	empty := rc.empty
	relative := rc.relative
	refs_t := sw.elapsed()

	println('files        ${files.len}, ${mb(bytes)}')
	println('parse        ${ms(parse_t)}  ${rate(bytes, parse_t)}')
	println('nodes        ${nodes} (${text_nodes} text), ${attrs} attributes, ${distinct.len} distinct names')
	println('node memory  ${mb(node_used)} (${f1(f64(node_used) / f64(nodes + 1))} B per node with its attributes), ${mb(node_reserved)} allocated')
	println('index        ${ms(index_t)}  ${m.identifiable_count()} paths in ${mb(m.index_bytes())}, ${m.fragments.len} more fragments of a path, ${m.misplaced_short_names} misplaced SHORT-NAMEs')
	mut n_relative := 0
	for _, n in relative {
		n_relative += n
	}
	println('references   ${ms(refs_t)}  ${rc.total}: ${resolved} resolved, ${not_found.len} not found, ${n_relative} relative, ${empty.len} empty')
	if resolved > 0 {
		base := resolved - rc.dest_match - wrong_kind.len - rc.no_dest
		println('             ${rc.dest_match} of ${resolved} resolved targets are the kind DEST names, ${wrong_kind.len} another element kind, ${base} where DEST is no element kind in these files (a base type), ${rc.no_dest} without a DEST')
	}
	mut lines := map[u32]flatxml.LineIndex{}
	if limit > 0 && wrong_kind.len > 0 {
		println('DEST names another element kind than the target (fine only if it is a base of it)${more(wrong_kind.len, limit)}:')
		for x in wrong_kind[..imin(limit, wrong_kind.len)] {
			r, t := x.ref, x.target
			println('  ${pos(mut lines, m, r)}  ${m.doc(r).name(r.node)} DEST=${m.dest(r)}, but ${m.doc(r).text(r.node).trim_space()} is ${m.doc(t).name(t.node)}')
		}
	}
	if limit > 0 && not_found.len > 0 {
		println('not found${more(not_found.len, limit)}:')
		for r in not_found[..imin(limit, not_found.len)] {
			d := m.doc(r)
			println('  ${pos(mut lines, m, r)}  ${d.name(r.node)} -> ${d.text(r.node).trim_space()} (${m.dest(r)})')
		}
	}
	if limit > 0 && empty.len > 0 {
		println('empty${more(empty.len, limit)}:')
		for r in empty[..imin(limit, empty.len)] {
			println('  ${pos(mut lines, m, r)}  ${m.doc(r).name(r.node)}')
		}
	}
	if limit > 0 && relative.len > 0 {
		println('relative, by BASE (REFERENCE-BASES are not read):')
		for base, n in relative {
			println('  ${base}  ${n}')
		}
	}
	ec := m.check_ecuc()
	println('ecuc         ${ec.untasked.len} timing or background events mapped to no task, ${ec.duplicates.len} values set twice in a container')
	if limit > 0 {
		for x in ec.untasked[..imin(limit, ec.untasked.len)] {
			println('  untasked   ${pos(mut lines, m, x.at)}  ${x.container}  ${x.text}')
		}
		for x in ec.duplicates[..imin(limit, ec.duplicates.len)] {
			println('  duplicate  ${pos(mut lines, m, x.at)}  ${x.container}  ${x.text}')
		}
	}
	uu := m.check_uuids()
	mut uu_elements := 0
	for x in uu {
		uu_elements += x.at.len
	}
	println('uuids        ${uu.len} UUIDs on more than one element (${uu_elements} elements; ECUC values and definitions not looked at)')
	if limit > 0 {
		for x in uu[..imin(limit, uu.len)] {
			println('  uuid       ${x.uuid}')
			for r in x.at {
				println('             ${pos(mut lines, m, r)}  ${m.path(r)}')
			}
		}
	}
	if limit > 0 && m.fragments.len > 0 {
		println('paths in several places, split across files or duplicated${more(m.fragments.len, limit)}:')
		for r in m.fragments[..imin(limit, m.fragments.len)] {
			path := m.path(r)
			first := m.find(path) or { r }
			println('  ${pos(mut lines, m, r)}  ${path} (first at ${pos(mut lines, m, first)})')
		}
	}
}

// option_n takes a leading `-n N` off args: how many items a listing shows.
fn option_n(args []string, default_n int) (int, []string) {
	if args.len >= 2 && args[0] == '-n' {
		return count_arg('-n', args[1]), args[2..].clone()
	}
	return default_n, args.clone()
}

fn count_arg(flag string, s string) int {
	n := s.int()
	if n < 0 || (n == 0 && s != '0') {
		eprintln('${flag} wants a count, not `${s}`')
		exit(2)
	}
	return n
}

// value_after is the argument after a flag, or a usage error.
fn value_after(args []string, k int) string {
	if k + 1 >= args.len {
		eprintln('${args[k]} wants a value\n${usage}')
		exit(2)
	}
	return args[k + 1]
}

fn kinds(args []string, opt arxml.LoadOptions) {
	limit, paths := option_n(args, 40)
	m, _, _ := load_all(arxml_files(paths, opt), opt)
	mut count := map[string]int{}
	for di, d in m.docs {
		for i in 2 .. d.len() {
			r := arxml.Ref{
				doc:  u32(di)
				node: u32(i)
			}
			if d.is_element(r.node) && m.is_identifiable(r) {
				count[d.name(r.node)]++
			}
		}
	}
	mut keys := count.keys()
	keys.sort_with_compare(fn [count] (a &string, b &string) int {
		return count[*b] - count[*a]
	})
	println('${count.len} kinds of identifiable element in ${m.docs.len} files')
	for k in keys[..imin(limit, keys.len)] {
		println('${count[k]:8}  ${k}')
	}
}

fn list_kind(args []string, opt arxml.LoadOptions) {
	if args.len < 2 {
		eprintln(usage)
		exit(2)
	}
	kind := args[0]
	m, _, _ := load_all(arxml_files(args[1..], opt), opt)
	mut lines := map[u32]flatxml.LineIndex{}
	for di, d in m.docs {
		id := d.name_id(kind) or { continue }
		for i in 2 .. d.len() {
			r := arxml.Ref{
				doc:  u32(di)
				node: u32(i)
			}
			if d.tag[i] == id && m.is_identifiable(r) {
				println('${m.path(r)}  ${pos(mut lines, m, r)}')
			}
		}
	}
}

// values_cmd prints every ECUC entry with its definition, written out in 64 KiB pieces so the
// listing of a whole ECU is never held at once.
fn values_cmd(args []string, opt arxml.LoadOptions) {
	all := '--all' in args
	files := arxml_files(args.filter(it != '--all'), opt)
	if files.len == 0 {
		eprintln('no .arxml files in ${args}')
		exit(1)
	}
	m, _, _ := load_all(files, opt)
	mut out := os.stdout()
	mut sb := strings.new_builder(1 << 17)
	mut vals := m.ecuc_values(all: all)
	for {
		v := vals.next() or { break }
		v.write(mut sb)
		if sb.len >= 1 << 16 {
			out.write_string(sb.str()) or { exit(1) }
		}
	}
	out.write_string(sb.str()) or { exit(1) }
}

fn ports(args []string, opt arxml.LoadOptions) bool {
	mut limit := 20
	mut show_unused := false
	mut copt := arxml.CheckOptions{}
	mut skip_harmless := false
	mut name_unconnected := false
	mut graph := false
	mut graph_html := ''
	mut baseline := ''
	mut write_baseline := ''
	mut json_out := ''
	mut gate := Gate{}
	mut paths := []string{}
	mut k := 0
	for k < args.len {
		if args[k] == '-n' {
			limit = count_arg('-n', value_after(args, k))
			k += 2
			continue
		}
		if args[k] == '--unused' {
			show_unused = true
		} else if args[k] == '--skip-harmless' {
			skip_harmless = true
		} else if args[k] == '--by-name-unconnected' {
			name_unconnected = true
		} else if args[k] == '--connections' {
			copt = arxml.load_connections(value_after(args, k)) or {
				eprintln(err)
				exit(1)
			}
			k += 2
			continue
		} else if args[k] == '--graph' {
			graph = true
		} else if args[k] == '--graph-html' {
			graph_html = value_after(args, k)
			k += 2
			continue
		} else if args[k] in ['--baseline', '--write-baseline', '--json'] {
			v := value_after(args, k)
			match args[k] {
				'--baseline' { baseline = v }
				'--write-baseline' { write_baseline = v }
				else { json_out = v }
			}
			k += 2
			continue
		} else {
			paths << args[k]
		}
		k++
	}
	mut total := time.new_stopwatch()
	files := arxml_files(paths, opt)
	m, parse_t, index_t := load_all(files, opt)
	if graph_html != '' {
		os.write_file(graph_html, m.graph_html(m.connection_graph(copt))) or {
			eprintln('${graph_html}: ${err}')
			return false
		}
		return true
	}
	if graph {
		for l in m.connection_graph(copt) {
			println([l.status, l.provider, l.requester, l.iface, l.connector].join('\t'))
		}
		return true
	}
	mut bytes := i64(0)
	mut nodes := i64(0)
	for d in m.docs {
		bytes += d.src_len
		nodes += d.len() - 1
	}
	println('read           ${files.len} files, ${f64(bytes) / (1 << 20):.1f} MiB, ${nodes} nodes: parse ${ms(parse_t)}, index ${ms(index_t)}')
	checks := time.new_stopwatch()
	defer {
		println('time           checks ${ms(checks.elapsed())}, total ${ms(total.elapsed())}')
	}
	mut lines := map[u32]flatxml.LineIndex{}

	c := m.check_compositions(copt)
	for inst in c.unconnected {
		who := if inst.prototype == inst.composition {
			'${m.path(inst.composition)} (outer port)'
		} else {
			m.path(inst.prototype)
		}
		gate.add('unconnected', '${who}.${m.short_name(inst.port.port)}', inst.port.iface_kind)
	}
	for d in c.dangling {
		gate.add('dangling', d.text, m.pos(d.at))
	}
	skipped := if c.skipped > 0 {
		' (${c.skipped} composition types not instantiated from the root, not checked)'
	} else {
		''
	}
	println('by connectors  ${c.compositions} compositions, ${c.prototypes} component prototypes, ${c.connectors} connectors${skipped}')
	if c.compositions > 0 {
		println('  unconnected  ${c.unconnected.len} required ports no connector names')
		println('    of which   ${c.inward} composition ports delegated inwards, but to no mapped port')
		println('  unused       ${c.unused.len} provided ports no connector names')
		println('  dangling     ${c.dangling.len} connector ends or prototype types that do not resolve')
		println('  mapped       ${c.mapped} composition ports connected to bus signals (delegated to a data-mapped port)')
		if c.terminated > 0 {
			println('  terminated   ${c.terminated} ports marked unconnected on purpose (${copt.unconnected})')
		}
		for inst in c.unconnected[..imin(limit, c.unconnected.len)] {
			who := if inst.prototype == inst.composition {
				'${m.short_name(inst.composition)} (outer port)'
			} else {
				'${m.path(inst.prototype)}'
			}
			println('    unconnected  ${who}.${m.short_name(inst.port.port)}  ${inst.port.iface_kind}  ${pos(mut lines, m, inst.port.port)}')
		}
		for d in c.dangling[..imin(limit, c.dangling.len)] {
			println('    dangling     ${d.text}  ${pos(mut lines, m, d.at)}')
		}
		if show_unused {
			for inst in c.unused[..imin(limit, c.unused.len)] {
				println('    unused       ${m.path(inst.prototype)}.${m.short_name(inst.port.port)}  ${pos(mut lines, m, inst.port.port)}')
			}
		}
		fc := m.check_feeds(copt)
		for inst in fc.unfed {
			gate.add('unfed', '${m.path(inst.prototype)}.${m.short_name(inst.port.port)}', inst.port.iface_kind)
		}
		println('feeds          ${fc.ports} required ports of atomic components, after flattening the compositions')
		println('  unfed        ${fc.unfed.len} ports nothing feeds (no connector, no data mapping, not marked unconnected on purpose)')
		println('    of which   ${fc.open} delegated from a composition port that nothing feeds')
		println('  orphans      ${fc.orphans} required ports of compositions that delegate nowhere inside (dead, harmless)')
		for inst in fc.unfed[..imin(limit, fc.unfed.len)] {
			println('    unfed        ${m.path(inst.prototype)}.${m.short_name(inst.port.port)}  ${inst.port.iface_kind}  ${pos(mut lines, m, inst.port.port)}')
		}
		mm := m.check_mode_connections(copt)
		for x in mm {
			gate.add('mode', '${x.requester} <- ${x.provider}', x.reason)
		}
		println('  mode         ${mm.len} mode connections whose interfaces disagree')
		for x in mm[..imin(limit, mm.len)] {
			println('    mode         ${x.requester} <- ${x.provider}: ${x.reason}  ${pos(mut lines, m, x.connector)}')
		}
		dp, compared := m.check_connector_compat(copt)
		for x in dp {
			gate.add('dropped', '${x.requester} <- ${x.provider}', x.reason)
		}
		println('  dropped      ${dp.len} of ${compared} connectors (assembly, service, delegation) whose ends do not match by name: that part may be left unconnected without an error')
		for x in dp[..imin(limit, dp.len)] {
			println('    dropped      ${x.requester} <- ${x.provider}: ${x.reason}  ${pos(mut lines, m, x.connector)}')
		}
		at := m.check_cs_argument_types(copt)
		println('  arg types    ${at.len} client-server connections whose argument types differ in C shape (code generated for one of the types may not compile for the other)')
		for x in at {
			gate.add('arg types', '${x.requester} <- ${x.provider}', x.reason)
		}
		for x in at[..imin(limit, at.len)] {
			println('    arg types    ${x.requester} <- ${x.provider}: ${x.reason}  ${pos(mut lines, m, x.connector)}')
		}
		pa := m.check_port_args(copt)
		for x in pa.shared {
			gate.add('shared arg', x.provider, x.requesters.join(', '))
		}
		println('  shared arg   ${pa.shared.len} of ${pa.ports} server ports with port-defined argument values connected to more than one client (the server sees them as one caller)')
		for x in pa.shared[..imin(limit, pa.shared.len)] {
			println('    shared arg   ${x.provider} (${x.values.join(', ')}) <- ${x.requesters.len}: ${x.requesters.join(', ')}  ${pos(mut lines, m, x.connectors[0])}')
		}
	}

	n := m.check_ports_by_name(skip_harmless: skip_harmless)
	mut by_status := map[arxml.PortStatus][]arxml.PortResult{}
	for r in n.results {
		by_status[r.status] << r
	}
	if c.compositions == 0 {
		gate.add_by_name(m, n)
	}
	unconnected := by_status[.unconnected] or { [] }
	mut iface_kinds := map[string]int{}
	for r in unconnected {
		iface_kinds[r.port.iface_kind.to_lower().replace('-interface', '')]++
	}
	println('by name        ${n.components} component types, ${n.ports.len} ports, ${n.results.len} required; port name + interface short name')
	println('  connected    ${(by_status[.connected] or { [] }).len}')
	println("  mismatch     ${(by_status[.mismatch] or { [] }).len} provider interface differs from the requirer's copy")
	println('  ambiguous    ${(by_status[.ambiguous] or { [] }).len} providers in several components')
	// Which ports a name match would connect is a guess; with connectors in the model (by
	// connectors, feeds) it only lists service ports, whose names differ on the two sides.
	if name_unconnected || c.compositions == 0 {
		println('  unconnected  ${unconnected.len} ${iface_kinds}')
		println('  unused       ${n.unused.len} provided ports nothing requires')
	}
	if skip_harmless {
		println('  harmless     ${n.harmless} differences skipped (calibration access, defaults vs absent, DONT-INVALIDATE policies, empty wrappers, types of the same C shape)')
	}
	si := m.check_split_interfaces()
	println('interfaces     ${si.len} defined in several files that disagree: merged, an interface no file says')
	se := m.check_split_elements()
	for x in arrays_concat(si, se) {
		gate.add('split', x.path, x.merged)
	}
	mut se_kinds := map[string]int{}
	for x in se {
		se_kinds[x.kind.to_lower()]++
	}
	println('  elements     ${se.len} types, compu methods, mode groups, constants defined in several files that disagree: which copy counts is up to the tool ${se_kinds}')
	for x in arrays_concat(si[..imin(limit, si.len)], se[..imin(limit, se.len)]) {
		owners := x.fragments.map(os.file_name(m.doc(it).path)).join(', ')
		println('  split        ${x.path}: ${x.merged}  [${owners}]  ${pos(mut lines, m, x.fragments[1])}')
	}
	il := m.check_init_literals()
	missing := il.filter(it.missing)
	println('init values    ${missing.len} enum literals no copy of the compu method defines, ${il.len - missing.len} only some copies define (an error when a copy without it counts)')
	for x in il {
		who := if x.constant != '' { x.constant } else { x.port }
		gate.add(if x.missing { 'init literal missing' } else { 'init literal fragile' }, '${who} = ${x.literal}',
			x.compu)
	}
	for x in arrays_init(missing, il.filter(!it.missing))[..imin(limit, il.len)] {
		what := if x.missing { 'missing' } else { 'fragile' }
		lacking := x.lacking.map(m.doc(it).path.all_after_last('/')).join(', ')
		who := if x.constant != '' {
			'${x.constant} (${x.ports.len} ports, e.g. ${x.port})'
		} else {
			x.port
		}
		println('  ${what:-12} ${who} = ${x.literal}  (${x.compu}; not in ${lacking})  ${pos(mut lines, m, x.at)}')
	}
	tc := m.check_same_named_types()
	for x in tc.conflicts {
		gate.add('type conflict', '${x.kind} ${x.name}', '${x.defs.len} definitions')
	}
	ok := gate.finish(baseline, write_baseline, json_out, limit)
	println('types          ${tc.shared} implementation data types the RTE emits, defined more than once under one name')
	println('  conflicts    ${tc.conflicts.len} of them with a different layout (one typedef per name: some components get the wrong one)')
	println('  enums        ${tc.enum_only.len} with the same layout but other enum literals (harmless: the RTE writes literals per component)')
	for x in tc.conflicts[..imin(limit, tc.conflicts.len)] {
		println('    conflict     ${x.kind} ${x.name} (${x.defs.len} definitions)')
		for f in x.differences[..imin(5, x.differences.len)] {
			println('      ${arxml.shape_diff(f.old or { '' }, f.new or { '' })}')
		}
		println('      first at ${pos(mut lines, m, x.defs[0])}')
		println('      other at ${pos(mut lines, m, x.other)}')
	}
	if limit == 0 {
		return ok
	}
	for r in by_status[.mismatch] or { [] } {
		q := r.providers[0]
		println('  mismatch     ${m.port_name(r.port)} <- ${m.port_name(q)}')
		for f in r.differences[..imin(limit, r.differences.len)] {
			req := f.old or { '(absent)' }
			prov := f.new or { '(absent)' }
			println('      ${f.key}: requires ${req}, provided ${prov}')
		}
		ra := m.find(r.port.iface) or { r.port.port }
		rb := m.find(q.iface) or { q.port }
		println('      interfaces at ${pos(mut lines, m, ra)} and ${pos(mut lines, m, rb)}')
	}
	for r in by_status[.ambiguous] or { [] } {
		println('  ambiguous    ${m.port_name(r.port)} <- ${r.providers.map(m.port_name(it)).join(', ')}')
	}
	if limit > 0 && unconnected.len > 0 && (name_unconnected || c.compositions == 0) {
		// by component type (by path: two types may share a short name), each port with its
		// interface's short name when that differs from the port's, as the match needs both
		mut order := []string{}
		mut by_comp := map[string][]arxml.PortResult{}
		mut short_count := map[string]int{}
		for r in unconnected {
			comp := m.path(r.port.component)
			if comp !in by_comp {
				order << comp
				short_count[m.short_name(r.port.component)]++
			}
			by_comp[comp] << r
		}
		println('  unconnected, by component${more(order.len, limit)}:')
		for comp in order[..imin(limit, order.len)] {
			rs := by_comp[comp]
			short := m.short_name(rs[0].port.component)
			label := if short_count[short] > 1 { comp } else { short }
			names := rs.map(fn [m] (r arxml.PortResult) string {
				name := m.short_name(r.port.port)
				iface := r.port.iface.all_after_last('/')
				return if iface == name { name } else { '${name} (${iface})' }
			})
			shown := names[..imin(limit, names.len)].join(', ')
			rest := if names.len > limit { ' and ${names.len - limit} more' } else { '' }
			println('    ${label} (${rs.len}): ${shown}${rest}  ${pos(mut lines, m, rs[0].port.port)}')
		}
	}
	if show_unused && n.unused.len > 0 && (name_unconnected || c.compositions == 0) {
		println('  unused${more(n.unused.len, limit)}:')
		for p in n.unused[..imin(limit, n.unused.len)] {
			println('    ${m.port_name(p)}  ${p.iface.all_after_last('/')}  ${pos(mut lines, m, p.port)}')
		}
	}
	return ok
}

fn diff_cmd(args []string, opt arxml.LoadOptions) {
	mut opt_i := []string{}
	mut opt_x := []string{}
	mut all := false
	mut sides := []string{}
	mut k := 0
	for k < args.len {
		match args[k] {
			'-i' {
				opt_i << value_after(args, k).split(',')
				k++
			}
			'-x' {
				opt_x << value_after(args, k).split(',')
				k++
			}
			'--all' {
				all = true
			}
			else {
				sides << args[k]
			}
		}
		k++
	}
	if sides.len != 2 {
		eprintln(usage)
		exit(2)
	}
	a, _, _ := load_all(arxml_files([sides[0]], opt), opt)
	b, _, _ := load_all(arxml_files([sides[1]], opt), opt)
	changes := arxml.diff(a, b, arxml.DiffOptions{
		ignore_attrs: opt_i
		ignore_elems: opt_x
		all:          all
	})
	mut la := map[u32]flatxml.LineIndex{}
	mut lb := map[u32]flatxml.LineIndex{}
	mut counts := map[arxml.ChangeKind]int{}
	for c in changes {
		counts[c.kind]++
		match c.kind {
			.added {
				inside := if c.below > 0 { ' (and ${c.below} inside)' } else { '' }
				println('+ ${c.path}  ${c.tag}${inside}  ${pos(mut lb, b, c.b)}')
			}
			.removed {
				inside := if c.below > 0 { ' (and ${c.below} inside)' } else { '' }
				println('- ${c.path}  ${c.tag}${inside}  ${pos(mut la, a, c.a)}')
			}
			.changed {
				kind := if c.old_tag != '' { '${c.old_tag} -> ${c.tag}' } else { c.tag }
				println('~ ${c.path}  ${kind}  ${pos(mut lb, b, c.b)}')
				print_fact_changes(c)
			}
		}
	}
	println('${counts[.added]} added, ${counts[.removed]} removed, ${counts[.changed]} changed')
}

fn merge_cmd(args []string, opt arxml.LoadOptions) {
	mut out_path := ''
	mut opt_i := []string{}
	mut inputs := []string{}
	mut k := 0
	for k < args.len {
		match args[k] {
			'-o' {
				out_path = value_after(args, k)
				k++
			}
			'-i' {
				opt_i << value_after(args, k).split(',')
				k++
			}
			else {
				inputs << args[k]
			}
		}
		k++
	}
	mut files := arxml_files(inputs, opt)
	if out_path != '' && os.exists(out_path) {
		// a previous run's output in an input directory is not an input
		out_real := os.real_path(out_path)
		files = files.filter(os.real_path(it) != out_real)
	}
	if files.len == 0 {
		eprintln(usage)
		exit(2)
	}
	m, _, _ := load_all(files, opt)
	mut sb := strings.new_builder(1 << 20)
	res := m.merge(arxml.MergeOptions{ ignore_attrs: opt_i }, mut sb)
	if out_path == '' {
		print(sb.str())
	} else {
		os.write_file(out_path, sb.str()) or {
			eprintln(err)
			exit(1)
		}
	}
	mut lines := map[u32]flatxml.LineIndex{}
	for c in res.conflicts {
		times := if c.count > 1 { ' (and ${c.count - 1} more fragments)' } else { '' }
		eprintln('conflict  ${c.path}: ${c.what} ${clip(c.kept_value)} (${pos(mut lines, m, c.kept)}) vs ${clip(c.other_value)} (${pos(mut lines, m, c.other)})${times}')
	}
	eprintln('merged ${files.len} files: ${res.elements} elements, ${res.conflicts.len} conflicts')
}

// print_fact_changes prints an element's changed facts. An item only one side has is one
// line with its values (its definition and DEST, already in the key, left out); changes to an
// item both sides have are listed fact by fact.
fn print_fact_changes(c arxml.ElementChange) {
	facts := c.facts
	mut k := 0
	for k < facts.len {
		item := arxml.item_of(facts[k].key)
		mut end := k + 1
		for end < facts.len && item != '' && arxml.item_of(facts[end].key) == item {
			end++
		}
		group := facts[k..end]
		added := item != '' && item in c.items_added
		removed := item != '' && item in c.items_removed
		if added || removed {
			mut parts := []string{}
			mut def := ''
			for f in group {
				sub := f.key[item.len..].trim_left('/')
				v := if added { f.new or { '' } } else { f.old or { '' } }
				if sub.ends_with('@DEST') {
					continue
				}
				if sub == 'DEFINITION-REF' {
					def = v
					continue
				}
				parts << if sub == '' || sub == 'VALUE' || sub == 'VALUE-REF' {
					v
				} else {
					'${sub}=${v}'
				}
			}
			if parts.len == 0 && def != '' {
				parts << 'DEFINITION-REF=${def}'
			}
			println('    ${if added { '+' } else { '-' }} ${item} = ${clip(parts.join('; '))}')
		} else {
			for f in group {
				old := f.old or { '' }
				new := f.new or { '' }
				if f.old == none {
					println('    + ${f.key} = ${clip(new)}')
				} else if f.new == none {
					println('    - ${f.key} = ${clip(old)}')
				} else {
					println('    ${f.key}: ${clip(old)} -> ${clip(new)}')
				}
			}
		}
		k = end
	}
}

fn clip(s string) string {
	t := s.replace('\n', ' ')
	return if t.len > 120 { t[..117] + '...' } else { t }
}

fn get(args []string, opt arxml.LoadOptions) {
	if args.len < 2 {
		eprintln(usage)
		exit(2)
	}
	path := args[0]
	m, _, _ := load_all(arxml_files(args[1..], opt), opt)
	frags := m.find_all(path)
	if frags.len == 0 {
		eprintln('${path}: not found in ${m.docs.len} files')
		exit(1)
	}
	// an element split across files: every fragment, in load order
	mut sb := strings.new_builder(4096)
	for k, r in frags {
		of := if frags.len > 1 { ' (fragment ${k + 1} of ${frags.len})' } else { '' }
		sb.writeln('<!-- ${m.pos(r)}${of} -->')
		arxml.write_xml(m.doc(r), r.node, mut sb, 0)
	}
	print(sb.str())
}

// dump_events writes `E depth name attr=value...` per element and `T depth text` per run of text, the
// text decoded, trimmed, and empty runs left out; depth is the containing element's. The
// format is tools/check_vs_expat.py's.
fn dump_events(path string) {
	d := flatxml.parse_file(path) or {
		eprintln(err)
		exit(1)
	}
	mut out := os.stdout()
	mut sb := strings.new_builder(1 << 20)
	mut depth := []int{len: d.len()}
	mut run := strings.new_builder(256)
	mut run_parent := u32(0)
	for k in 1 .. d.len() {
		i := u32(k)
		p := d.parent[i]
		depth[k] = depth[p] + 1
		if d.is_text(i) {
			if run.len > 0 && run_parent != p {
				flush_run(mut sb, mut run, depth[run_parent])
			}
			run.write_string(d.text(i))
			run_parent = p
			continue
		}
		if run.len > 0 {
			flush_run(mut sb, mut run, depth[run_parent])
		}
		sb.write_string('E ${depth[k]} ${d.name(i)}')
		lo, hi := d.attr_range(i)
		for a := lo; a < hi; a++ {
			sb.write_string(' ${d.attr_name(a)}=${esc(d.attr_value(a))}')
		}
		sb.write_u8(`\n`)
		if d.text_len[i] != 0 {
			run.write_string(d.text(i))
			flush_run(mut sb, mut run, depth[k])
		}
		if sb.len > 1 << 20 {
			out.write_string(sb.str()) or {}
		}
	}
	if run.len > 0 {
		flush_run(mut sb, mut run, depth[run_parent])
	}
	out.write_string(sb.str()) or {}
}

fn flush_run(mut sb strings.Builder, mut run strings.Builder, depth int) {
	t := run.str().trim(' \t\n\r')
	if t.len > 0 {
		sb.write_string('T ${depth} ${esc(t)}\n')
	}
}

fn esc(s string) string {
	return s.replace('\\', '\\\\').replace('\n', '\\n').replace('\t', '\\t').replace('\r', '\\r')
}

fn pos(mut lines map[u32]flatxml.LineIndex, m &arxml.Model, r arxml.Ref) string {
	d := m.doc(r)
	if r.doc !in lines {
		lines[r.doc] = d.line_index()
	}
	line, col := lines[r.doc].line_col(d.src_off[r.node])
	return '${d.path}:${line}:${col}'
}

fn more(n int, limit int) string {
	return if n > limit { ' (first ${limit} of ${n})' } else { '' }
}

fn imin(a int, b int) int {
	return if a < b { a } else { b }
}

fn mb(b i64) string {
	return '${f1(f64(b) / (1024 * 1024))} MB'
}

fn ms(d time.Duration) string {
	return '${f1(f64(d.microseconds()) / 1000)} ms'
}

fn rate(b i64, d time.Duration) string {
	s := f64(d.microseconds()) / 1e6
	if s <= 0 {
		return ''
	}
	return '(${f1(f64(b) / (1024 * 1024) / s)} MB/s)'
}

fn f1(x f64) string {
	return '${x:.1f}'
}

fn arrays_concat(a []arxml.SplitInterface, b []arxml.SplitInterface) []arxml.SplitInterface {
	mut out := a.clone()
	out << b
	return out
}

// A CI gate: every finding of `ports` under a stable key (kind and model path,
// never a file position), compared with a baseline from an earlier, accepted build.
// --write-baseline FILE  the keys, one per line (sorted)
// --baseline FILE        fail (exit 1) when a key is not in it: what this change broke
// --json FILE            the findings for CI: [{kind, key, detail}]
struct Finding {
	kind   string
	key    string
	detail string
}

struct Gate {
mut:
	found []Finding
}

fn (mut g Gate) add(kind string, key string, detail string) {
	g.found << Finding{
		kind:   kind
		key:    key
		detail: detail
	}
}

// add_by_name adds what the match by name finds. Only for a model without compositions: with
// connectors they decide what is connected, and their findings are the ones that count.
fn (mut g Gate) add_by_name(m &arxml.Model, n arxml.NameCheck) {
	for r in n.results {
		if r.status == .connected {
			continue
		}
		detail := if r.providers.len == 0 {
			r.port.iface_kind
		} else {
			r.providers.map(m.port_name(it)).join(', ')
		}
		g.add('by name ${r.status}', m.path(r.port.port), detail)
	}
}

fn (g Gate) keys() []string {
	mut ks := g.found.map('${it.kind}: ${it.key}')
	ks.sort()
	mut out := []string{}
	for k in ks {
		if out.len == 0 || out.last() != k {
			out << k
		}
	}
	return out
}

fn (g Gate) finish(baseline string, write_baseline string, json_out string, limit int) bool {
	keys := g.keys()
	if write_baseline != '' {
		os.write_file(write_baseline, keys.join('\n') + '\n') or {
			eprintln('cannot write ${write_baseline}: ${err}')
			return false
		}
		println('baseline       ${keys.len} findings written to ${write_baseline}')
	}
	if json_out != '' {
		os.write_file(json_out, json2.encode(g.found, prettify: true)) or {
			eprintln('cannot write ${json_out}: ${err}')
			return false
		}
	}
	if baseline == '' {
		return true
	}
	old := os.read_lines(baseline) or {
		eprintln('cannot read baseline ${baseline}: ${err}')
		return false
	}
	mut was := map[string]bool{}
	for k in old {
		if k.trim_space() != '' {
			was[k] = true
		}
	}
	mut now := map[string]bool{}
	for k in keys {
		now[k] = true
	}
	new_keys := keys.filter(it !in was)
	fixed := old.filter(it.trim_space() != '' && it !in now)
	verdict := if new_keys.len == 0 { 'PASS' } else { 'FAIL' }
	println('gate           ${verdict}: ${new_keys.len} new, ${fixed.len} fixed since ${baseline} (${keys.len} now, ${was.len} then)')
	for k in new_keys[..imin(limit, new_keys.len)] {
		detail := g.found.filter('${it.kind}: ${it.key}' == k)[0].detail
		println('  new          ${k}  -- ${detail}')
	}
	for k in fixed[..imin(limit, fixed.len)] {
		println('  fixed        ${k}')
	}
	return new_keys.len == 0
}

fn arrays_init(a []arxml.InitLiteral, b []arxml.InitLiteral) []arxml.InitLiteral {
	mut out := a.clone()
	out << b
	return out
}

// set_cmd applies an edits file (arxml/setvalues.v): every line, or none
fn set_cmd(args []string, opt arxml.LoadOptions) {
	mut rest := args.clone()
	dry := rest.len > 0 && rest[0] == '--dry-run'
	if dry {
		rest = rest[1..].clone()
	}
	if rest.len < 2 {
		eprintln(usage)
		exit(2)
	}
	src := rest[0]
	text := os.read_file(src) or {
		eprintln(err)
		exit(1)
	}
	edits := arxml.parse_value_edits(text, src) or {
		eprintln(err)
		exit(1)
	}
	m, _, _ := load_all(arxml_files(rest[1..], opt), opt)
	changes := m.plan_value_edits(edits, src) or {
		eprintln(err)
		eprintln('nothing written')
		exit(1)
	}
	mut n := 0
	for c in changes {
		if c.unchanged() {
			continue
		}
		println('${c.edit.path}: "${c.old}" -> "${c.edit.value}"')
		n++
	}
	println('${n} of ${changes.len} values change')
	if dry || n == 0 {
		return
	}
	written := m.write_value_changes(changes) or {
		eprintln(err)
		exit(1)
	}
	for f in written {
		println('wrote ${f}')
	}
}
