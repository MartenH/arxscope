module main

// The Problems panel: what `arxscope stats` and `arxscope ports` report, as a tree of groups.
// Clicking a problem shows the element it is about.
import arxml
import os
import time
import imgui

struct Problem {
	text    string
	ref     arxml.Ref
	has_ref bool
	detail  string // shown above the XML: differences, positions
}

struct Group {
	tone     Tone // the title's colour: errors red, warnings amber
	title    string
	total    int       // problems in the group; at most max_rows are kept
	problems []Problem // a group has problems or children
	children []Group
}

fn (app &App) problem(text string, r arxml.Ref) Problem {
	return Problem{
		text:    text
		ref:     r
		has_ref: true
	}
}

fn group(title string, total int, problems []Problem) Group {
	return Group{
		title:    title
		total:    total
		problems: problems
	}
}

// run_checks runs every check and replaces the groups.
fn (mut app App) run_checks() {
	m := &app.m
	mut sw := time.new_stopwatch()
	mut groups := []Group{}

	rc := m.check_references()
	groups << app.unresolved(rc.not_found)
	groups << group('References that are empty', rc.empty.len, rc.empty[..imin(max_rows, rc.empty.len)].map(app.problem('${m.doc(it).name(it.node)} in ${owner(m, it)}', it)))
	groups << group('DEST names another element kind than the target', rc.wrong_kind.len,
		rc.wrong_kind[..imin(max_rows, rc.wrong_kind.len)].map(app.problem('${m.doc(it.ref).name(it.ref.node)} DEST=${m.dest(it.ref)}, but ${m.doc(it.ref).text(it.ref.node).trim_space()} is ${m.doc(it.target).name(it.target.node)}',
			it.ref)))

	copt := app.connections()
	c := m.check_compositions(copt)
	mut at := []arxml.DroppedPart{}
	if c.compositions > 0 {
		groups << group('Required ports no connector names', c.unconnected.len, c.unconnected[..imin(max_rows,
			c.unconnected.len)].map(app.problem('${instance_name(m, it)}  ${it.port.iface_kind}',
			it.port.port)))
		fc := m.check_feeds(copt)
		groups << group('Ports nothing feeds (after flattening the compositions)', fc.unfed.len,
			fc.unfed[..imin(max_rows, fc.unfed.len)].map(app.problem('${instance_name(m, it)}  ${it.port.iface_kind}',
				it.port.port)))
		groups << group('Connector ends or prototype types that do not resolve', c.dangling.len,
			c.dangling[..imin(max_rows, c.dangling.len)].map(app.problem(it.text, it.at)))
		dp, _ := m.check_connector_compat(copt)
		groups << group('Connectors whose ends do not match by name (that part may be left unconnected)', dp.len,
			dp[..imin(max_rows, dp.len)].map(app.problem('${it.requester} <- ${it.provider}: ${it.reason}',
				it.connector)))
		mm := m.check_mode_connections(copt)
		groups << group('Mode connections whose interfaces disagree', mm.len, mm[..imin(max_rows,
			mm.len)].map(app.problem('${it.requester} <- ${it.provider}: ${it.reason}',
			it.connector)))
		at = m.check_cs_argument_types(copt)
		groups << group('Client-server connections whose argument types differ in C shape (may not compile)',
			at.len, at[..imin(max_rows, at.len)].map(app.problem('${it.requester} <- ${it.provider}: ${it.reason}',
				it.connector)))
		pa := m.check_port_args(copt)
		groups << group('Server ports with port-defined argument values and several clients (one caller to the server)',
			pa.shared.len, pa.shared[..imin(max_rows, pa.shared.len)].map(Problem{
				text:    '${it.provider} (${it.values.join(', ')}) <- ${it.requesters.len}'
				ref:     it.connectors[0]
				has_ref: true
				detail:  it.requesters.join('\n')
			}))
	}

	n := m.check_ports_by_name(skip_harmless: app.skip_harmless)
	mut mismatch := []Problem{}
	mut ambiguous := []Problem{}
	mut unconnected := []Problem{}
	mut n_mismatch, mut n_ambiguous, mut n_unconnected := 0, 0, 0
	for r in n.results {
		match r.status {
			.mismatch {
				n_mismatch++
				if mismatch.len < max_rows {
					mismatch << app.mismatch(r)
				}
			}
			.ambiguous {
				n_ambiguous++
				if ambiguous.len < max_rows {
					ambiguous << app.problem('${m.port_name(r.port)} <- ${r.providers.map(m.port_name(it)).join(', ')}',
						r.port.port)
				}
			}
			.unconnected {
				n_unconnected++
				if unconnected.len < max_rows {
					unconnected << app.problem('${m.port_name(r.port)}  ${r.port.iface_kind}',
						r.port.port)
				}
			}
			.connected {}
		}
	}
	groups << group("Provider's interface copy differs from the requirer's (by name)", n_mismatch,
		mismatch)
	groups << group('Required ports with providers in several components (by name)', n_ambiguous,
		ambiguous)
	// which ports a name match would connect is a guess; with connectors in the model, the
	// CLI lists these only on request (--by-name-unconnected), and so does this: not at all
	if c.compositions == 0 {
		groups << group('Required ports without a provider (by name)', n_unconnected, unconnected)
	}

	tc := m.check_same_named_types()
	groups << group('Implementation data types defined twice with a different layout',
		tc.conflicts.len, tc.conflicts[..imin(max_rows, tc.conflicts.len)].map(app.type_conflict(it)))
	si := m.check_split_interfaces()
	groups << group('Interfaces defined in several files that disagree (merged, an interface no file says)',
		si.len, si[..imin(max_rows, si.len)].map(app.split(it)))
	se := m.check_split_elements()
	groups << group('Types, compu methods, mode groups, constants defined in several files that disagree (which copy counts is up to the tool)',
		se.len, se[..imin(max_rows, se.len)].map(app.split(it)))
	il := m.check_init_literals()
	missing := il.filter(it.missing)
	fragile := il.filter(!it.missing)
	groups << group('Init values whose enum literal no copy of the compu method defines',
		missing.len, missing[..imin(max_rows, missing.len)].map(app.init_literal(it)))
	ec := m.check_ecuc()
	groups << group('ECUC: timing or background events mapped to no task (the runnable never runs)',
		ec.untasked.len, ec.untasked[..imin(max_rows, ec.untasked.len)].map(app.problem(it.text, it.at)))
	groups << group('ECUC: parameter values set twice, identically, in one container', ec.duplicates.len,
		ec.duplicates[..imin(max_rows, ec.duplicates.len)].map(app.problem(it.text, it.at)))

	// warnings: often deliberate
	groups << group('Init values whose enum literal only some copies of the compu method define',
		fragile.len, fragile[..imin(max_rows, fragile.len)].map(app.init_literal(it)))
	uu := m.check_uuids()
	groups << group('UUIDs that more than one element carries', uu.len,
		uu[..imin(max_rows, uu.len)].map(app.duplicated_uuid(it)))
	if c.compositions > 0 {
		groups << group('Provided ports no connector names', c.unused.len, c.unused[..imin(max_rows,
			c.unused.len)].map(app.problem(instance_name(m, it), it.port.port)))
	} else {
		groups << group('Provided ports nothing requires (by name)', n.unused.len, n.unused[..imin(max_rows,
			n.unused.len)].map(app.problem(m.port_name(it), it.port)))
	}

	app.groups = groups
	mut found := 0
	for g in groups {
		found += g.total
	}
	harmless := if app.skip_harmless { ', ${n.harmless} harmless differences skipped' } else { '' }
	app.problems_note = '${found} problems in ${groups.filter(it.total > 0).len} of ${groups.len} checks${harmless}; checked in ${sw.elapsed().milliseconds()} ms'
	app.log('checks: ${found} problems in ${groups.filter(it.total > 0).len} of ${groups.len} checks: ${sw.elapsed().milliseconds()} ms')
}

// connections is what the connections file says (arxml/connections.v), the standard alone without
// one or when it cannot be read, which the log says.
fn (mut app App) connections() arxml.CheckOptions {
	file := os.expand_tilde_to_home(app.connections_buf.str().trim_space())
	app.connections_err = ''
	if file == '' {
		return arxml.CheckOptions{}
	}
	return arxml.load_connections(file) or {
		app.connections_err = err.msg()
		app.log('warning: connections: ${err.msg()}')
		arxml.CheckOptions{}
	}
}

// unresolved groups references the model has no target for by the package they point into
// (the first two levels of the path): a missing package shows as one big group.
fn (app &App) unresolved(refs []arxml.Ref) Group {
	m := &app.m
	mut by_pkg := map[string][]arxml.Ref{}
	for r in refs {
		target := m.doc(r).text(r.node).trim_space()
		parts := target.split('/')
		pkg := if parts.len > 3 { parts[..3].join('/') } else { target.all_before_last('/') }
		by_pkg[pkg] << r
	}
	mut pkgs := by_pkg.keys()
	pkgs.sort_with_compare(fn [by_pkg] (a &string, b &string) int {
		if by_pkg[*a].len != by_pkg[*b].len {
			return by_pkg[*b].len - by_pkg[*a].len
		}
		return compare_strings(a, b)
	})
	return Group{
		title:    'References whose target is not loaded, by package'
		total:    refs.len
		children: pkgs.map(fn [app, by_pkg] (pkg string) Group {
			rs := by_pkg[pkg]
			return group(pkg, rs.len, rs[..imin(max_rows, rs.len)].map(app.problem('${app.m.doc(it).text(it.node).trim_space()}  (${app.m.dest(it)})',
				it)))
		})
	}
}

fn (app &App) mismatch(r arxml.PortResult) Problem {
	m := &app.m
	q := r.providers[0]
	mut lines := []string{}
	for f in r.differences {
		lines << '${f.key}: requires ${f.old or { '(absent)' }}, provided ${f.new or { '(absent)' }}'
	}
	ra := m.find(r.port.iface) or { r.port.port }
	rb := m.find(q.iface) or { q.port }
	lines << 'interfaces at ${app.pos(ra)} and ${app.pos(rb)}'
	return Problem{
		text:    '${m.port_name(r.port)} <- ${m.port_name(q)}'
		ref:     r.port.port
		has_ref: true
		detail:  lines.join('\n')
	}
}

fn (app &App) type_conflict(x arxml.TypeConflict) Problem {
	mut lines := x.differences.map(arxml.shape_diff(it.old or { '' }, it.new or { '' }))
	lines << 'first at ${app.pos(x.defs[0])}'
	lines << 'other at ${app.pos(x.other)}'
	return Problem{
		text:    '${x.kind} ${x.name} (${x.defs.len} definitions)'
		ref:     x.defs[0]
		has_ref: true
		detail:  lines.join('\n')
	}
}

fn (app &App) split(x arxml.SplitInterface) Problem {
	mut lines := [x.merged]
	for r in x.fragments {
		lines << 'fragment at ${app.pos(r)}'
	}
	return Problem{
		text:    '${x.kind} ${x.path} (${x.fragments.len} files)'
		ref:     x.fragments[0]
		has_ref: true
		detail:  lines.join('\n')
	}
}

// duplicated_uuid is a UUID's elements: the first two in the row, all of them, with where each
// is, above the XML.
fn (app &App) duplicated_uuid(x arxml.UuidFinding) Problem {
	m := &app.m
	mut lines := ['UUID ${x.uuid} on ${x.at.len} elements:']
	for r in x.at {
		lines << '${m.path(r)}  at ${app.pos(r)}'
	}
	more := if x.at.len > 2 { ' and ${x.at.len - 2} more' } else { '' }
	return Problem{
		text:    '${m.path(x.at[0])} and ${m.path(x.at[1])}${more}'
		ref:     x.at[0]
		has_ref: true
		detail:  lines.join('\n')
	}
}

fn (app &App) init_literal(x arxml.InitLiteral) Problem {
	who := if x.constant != '' {
		'${x.constant} (${x.ports.len} ports, e.g. ${x.port})'
	} else {
		x.port
	}
	mut lines := ['compu method ${x.compu}']
	for r in x.lacking {
		lines << 'not in ${app.pos(r)}'
	}
	return Problem{
		text:    '${who} = ${x.literal}'
		ref:     x.at
		has_ref: true
		detail:  lines.join('\n')
	}
}

// instance_name is a port of a component prototype, or of the composition itself
fn instance_name(m &arxml.Model, inst arxml.PortInstance) string {
	who := if inst.prototype == inst.composition {
		'${m.short_name(inst.composition)} (outer port)'
	} else {
		m.path(inst.prototype)
	}
	return '${who}.${m.short_name(inst.port.port)}'
}

// owner is the path of the identifiable element r is inside
fn owner(m &arxml.Model, r arxml.Ref) string {
	p := m.parent_identifiable(r) or { return '?' }
	return m.path(p)
}

fn (mut app App) show_problem(p Problem, key string) {
	app.selected_problem = key
	app.title = p.text
	app.title_path = ''
	mut s := if p.detail.len > 0 { p.detail + '\n\n' } else { '' }
	if p.has_ref {
		s += app.xml_of(p.ref)
	}
	app.set_xml(s)
	// the links are the element the problem is in
	if p.has_ref {
		if e := app.first_identifiable(p.ref) {
			app.set_links(e)
		} else {
			app.clear_links()
		}
	} else {
		app.clear_links()
	}
}

fn (mut app App) problems_panel() {
	if imgui.begin('Problems') {
		skip := checkbox_state('Skip harmless differences (--skip-harmless)', app.skip_harmless)
		if skip != app.skip_harmless && app.loaded {
			app.start_checks()
		}
		app.skip_harmless = skip
		imgui.same_line()
		imgui.text_disabled('connections file')
		imgui.same_line()
		imgui.set_next_item_width(300)
		// Enter checks again
		if imgui.input_text('##connections', mut app.connections_buf, flags: .enter_returns_true) {
			app.save_settings()
			if app.loaded {
				app.start_checks()
			}
		}
		if app.connections_err != '' {
			imgui.same_line()
			app.text_tone(.danger, app.connections_err)
		}
		imgui.same_line()
		imgui.text_disabled(app.problems_note)
		app.merge_check_bar()
		child_fill('problems')
		for gi, g in app.groups {
			app.group_tree(g, '${gi}')
		}
		if app.has_merge_group {
			app.group_tree(app.merge_group, 'merge')
		}
		child_end()
	}
	imgui.end()
}

fn (mut app App) group_tree(g Group, id string) {
	if g.total == 0 {
		app.text_tone(.success, '    ${g.title}: none')
		return
	}
	shown := if !app.view_all() {
		', ${app.group_in_view(g)} of those kept in view'
	} else if g.children.len == 0 && g.problems.len < g.total {
		', ${g.problems.len} shown'
	} else {
		''
	}
	if g.tone != .plain {
		app.push_tone(g.tone)
	}
	open := imgui.tree_node('${g.title} (${g.total}${shown})##g${id}')
	if g.tone != .plain {
		pop_tone()
	}
	if !open {
		return
	}
	for ci, child in g.children {
		app.group_tree(child, '${id}.${ci}')
	}
	for k, p in g.problems {
		if p.has_ref && !app.in_view(app.layer_of(p.ref)) {
			continue
		}
		key := '${id}:${k}'
		if imgui.selectable('${p.text}##p${key}', selected: key == app.selected_problem) {
			app.show_problem(p, key)
		}
	}
	imgui.tree_pop()
}

fn imin(a int, b int) int {
	return if a < b { a } else { b }
}
