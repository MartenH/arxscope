// The Tree panel: the element the XML panel shows, as a tree, the way a configuration
// editor shows it. ECUC containers are nodes named by their short name, with their
// definition; parameters are rows `definition = value`; references are rows whose target is
// a click away, and that open to show the target's content in place, with a one-line summary
// of it next to the link. Sibling containers with an `...Index` parameter (an action list's
// items) are drawn in index order, which is not always file order.
// Anything else: identifiable children are nodes, simple elements rows
// `TAG = text`. List wrappers (CONTAINERS, SUB-CONTAINERS, PARAMETER-VALUES, ...) are left out,
// their content shown in their place. A closed node draws nothing below it, so a module of
// thousands of containers stays quick.
module main

import arxml
import flatxml
import imgui

// wrappers whose children are shown in their place
const tree_flatten = ['CONTAINERS', 'SUB-CONTAINERS', 'PARAMETER-VALUES', 'REFERENCE-VALUES', 'ELEMENTS',
	'AR-PACKAGES']
// shown elsewhere: in the node's label, its definition column, or its annotation tag
const tree_skip = ['SHORT-NAME', 'ANNOTATIONS']

// tree_keep bits
const tree_match = u8(1) // the row itself matches the filter
const tree_below = u8(2) // a row below it does

fn (mut app App) tree_panel() {
	if imgui.begin('Tree') {
		imgui.set_next_item_width(-1)
		imgui.input_text('##tree_filter', mut app.tree_filter)
		imgui.set_item_tooltip('Words in a row (name, value, definition), any case, any order')
		app.tree_edit_line()
		if !app.has_cur {
			imgui.text_disabled('Select an element.')
		} else {
			words := tree_words(app.tree_filter.str())
			filtering := words.len > 0
			frags := app.m.fragments_of(app.cur)
			if filtering {
				app.tree_mark_all(frags, words)
			}
			imgui.text(app.title)
			if filtering {
				imgui.text_disabled('${app.tree_keep.len} rows match or lead to a match')
			}
			imgui.separator()
			if filtering && app.tree_keep.len == 0 {
				imgui.text_disabled('No row has all of these.')
			} else if scroll_table('tree', 3) {
				cw := imgui.calc_text_size('M').x
				fixed_column('Name', cw * 45)
				fixed_column('Value', cw * 45)
				fixed_column('Definition / kind', cw * 45)
				imgui.table_setup_scroll_freeze(0, 1)
				imgui.table_headers_row()
				for f in frags {
					app.tree_element(f, true, filtering)
				}
				imgui.end_table()
			}
		}
	}
	imgui.end()
}

fn tree_words(s string) []string {
	return s.to_lower().fields()
}

fn tree_id(r arxml.Ref) u64 {
	return (u64(r.doc) << 32) | u64(r.node)
}

// tree_mark_all fills tree_keep for the element's fragments, when the element or filter changed
fn (mut app App) tree_mark_all(frags []arxml.Ref, words []string) {
	key := '${app.cur.doc}_${app.cur.node}|${words.join(' ')}'
	if key == app.tree_key {
		return
	}
	app.tree_key = key
	app.tree_keep = map[u64]u8{}
	app.tree_gen++
	for f in frags {
		app.tree_mark(f, words)
	}
}

// tree_mark records r in tree_keep if it or a row below it matches; whether either does
fn (mut app App) tree_mark(r arxml.Ref, words []string) bool {
	text := app.tree_row_text(r)
	mut bits := if words.all(text.contains(it)) { tree_match } else { u8(0) }
	if !is_param_row(app.m.doc(r).name(r.node)) {
		for c in app.tree_kids(r) {
			if app.tree_mark(c, words) {
				bits |= tree_below
			}
		}
	}
	if bits != 0 {
		app.tree_keep[tree_id(r)] = bits
	}
	return bits != 0
}

// tree_row_text is what r's row shows, lower case: name, value and definition / kind
fn (mut app App) tree_row_text(r arxml.Ref) string {
	m := &app.m
	d := m.doc(r)
	name := d.name(r.node)
	label := if is_param_row(name) {
		d.text(d.child_named(r.node, 'DEFINITION-REF')).all_after_last('/')
	} else if m.is_identifiable(r) {
		m.short_name(r)
	} else {
		name
	}
	mut kind := name
	if is_ecuc(name) && m.is_identifiable(r) {
		def := d.child_named(r.node, 'DEFINITION-REF')
		if def != 0 {
			kind = d.text(def).all_after_last('/')
		}
	}
	v := app.tree_value_ref(r)
	sum := if t := app.tree_ref_target(r) { app.tree_summary_of(t) } else { app.tree_via(r) }
	return '${label} ${d.text(v.node).trim_space()} ${kind} ${sum}${app.tree_annotation(r)}'.to_lower()
}

fn is_param_row(name string) bool {
	return name.ends_with('-PARAM-VALUE') || name == 'ECUC-REFERENCE-VALUE'
		|| name == 'ECUC-INSTANCE-REFERENCE-VALUE'
}

// tree_kids is the element children of r the tree draws, wrappers flattened
fn (app &App) tree_kids(r arxml.Ref) []arxml.Ref {
	mut out := []arxml.Ref{}
	app.tree_kids_into(r, r, mut out)
	app.tree_sort_by_index(mut out)
	return out
}

// tree_sort_by_index puts the containers in out that have an `...Index` parameter in index
// order, in the slots they hold; the other rows stay where they are
fn (app &App) tree_sort_by_index(mut out []arxml.Ref) {
	mut slots := []int{}
	mut keyed := []TreeKeyed{}
	for i, r in out {
		if k := app.tree_index(r) {
			slots << i
			keyed << TreeKeyed{
				key: k
				pos: i
				r:   r
			}
		}
	}
	if keyed.len < 2 {
		return
	}
	keyed.sort_with_compare(fn (a &TreeKeyed, b &TreeKeyed) int {
		if a.key != b.key {
			return if a.key < b.key { -1 } else { 1 }
		}
		return a.pos - b.pos
	})
	for j, i in slots {
		out[i] = keyed[j].r
	}
}

struct TreeKeyed {
	key i64
	pos int
	r   arxml.Ref
}

// tree_index is the value of r's `...Index` numerical parameter, if r is an ECUC container
// with one
fn (app &App) tree_index(r arxml.Ref) ?i64 {
	d := app.m.doc(r)
	if d.name(r.node) != 'ECUC-CONTAINER-VALUE' {
		return none
	}
	params := d.child_named(r.node, 'PARAMETER-VALUES')
	if params == 0 {
		return none
	}
	for p in d.children(params) {
		if d.is_element(p) && d.name(p) == 'ECUC-NUMERICAL-PARAM-VALUE'
			&& d.text(d.child_named(p, 'DEFINITION-REF')).trim_space().ends_with('Index') {
			v := d.text(d.child_named(p, 'VALUE')).trim_space()
			if v != '' && v.is_int() {
				return v.i64()
			}
		}
	}
	return none
}

fn (app &App) tree_kids_into(owner arxml.Ref, r arxml.Ref, mut out []arxml.Ref) {
	d := app.m.doc(r)
	for c in d.children(r.node) {
		if !d.is_element(c) {
			continue
		}
		name := d.name(c)
		cr := arxml.Ref{
			doc:  r.doc
			node: c
		}
		if name in tree_flatten {
			app.tree_kids_into(owner, cr, mut out)
		} else if name !in tree_skip && !(name == 'DEFINITION-REF' && is_ecuc(d.name(owner.node))) {
			out << cr
		}
	}
}

// tree_children draws the element children of r; filtering, only those tree_keep holds
fn (mut app App) tree_children(r arxml.Ref, filtering bool) {
	for c in app.tree_kids(r) {
		app.tree_element(c, false, filtering)
	}
}

fn is_ecuc(name string) bool {
	return name.starts_with('ECUC-')
}

// last segment of a path, copied (document text has no terminating NUL)
fn last_seg(p string) string {
	return p.all_after_last('/').clone()
}

// tree_element draws r: a node, or a row when it has no element children to open
// filtering: draw r only if tree_keep holds it. While a filter is set, node ids carry
// tree_gen, so each filter starts from fresh open states: the nodes to a match open.
fn (mut app App) tree_element(r arxml.Ref, open bool, filtering bool) {
	m := &app.m
	d := m.doc(r)
	name := d.name(r.node)
	bits := app.tree_keep[tree_id(r)] or { u8(0) }
	if filtering && bits == 0 {
		return
	}
	active := app.tree_key != '' && app.tree_filter.str().trim_space() != ''
	id := if active { '##t${app.tree_gen}_${r.doc}_${r.node}' } else { '##t${r.doc}_${r.node}' }
	note := app.tree_annotation(r)
	// an ECUC parameter or reference value: one row, definition = value; a reference that
	// resolves opens to show its target's content
	if is_param_row(name) {
		def := last_seg(d.text(d.child_named(r.node, 'DEFINITION-REF')))
		target := app.tree_ref_target(r)
		imgui.table_next_row()
		imgui.table_set_column_index(0)
		mut opened := false
		if t := target {
			opened = imgui.tree_node('${def}${id}')
			imgui.set_item_tooltip('open: the content of ${last_seg(app.m.short_name(t))} here')
		} else {
			imgui.text(def)
		}
		imgui.table_set_column_index(1)
		if app.edit_has && app.edit_row == r {
			app.tree_edit_cell()
		} else {
			app.tree_value(r)
			if app.on_item != unsafe { nil } {
				app.item('value ${app.m.value_path(r)}')
			}
			if imgui.is_item_clicked(mouse_button: .right) {
				app.tree_edit_start(r)
			}
		}
		imgui.table_set_column_index(2)
		sum := if t := target { app.tree_summary_of(t) } else { '' }
		if sum != '' {
			imgui.text_disabled('→ ${sum}${note}')
		} else {
			imgui.text_disabled('${name.all_before('-VALUE').to_lower()}${note}')
		}
		if opened {
			if t := target {
				for f in app.m.fragments_of(t) {
					app.tree_children(f, false)
				}
			}
			imgui.tree_pop()
		}
		return
	}
	mut has_kids := false
	for c in d.children(r.node) {
		if d.is_element(c) && d.name(c) !in tree_skip {
			has_kids = true
			break
		}
	}
	identifiable := m.is_identifiable(r)
	label := if identifiable { m.short_name(r).clone() } else { name.clone() }
	if !has_kids {
		imgui.table_next_row()
		imgui.table_set_column_index(0)
		imgui.text(label)
		imgui.table_set_column_index(1)
		app.tree_value(r)
		imgui.table_set_column_index(2)
		imgui.text_disabled('${if identifiable { name } else { '' }}${note}')
		return
	}
	kind := if is_ecuc(name) && identifiable {
		def := d.child_named(r.node, 'DEFINITION-REF')
		if def != 0 { last_seg(d.text(def)) } else { name.clone() }
	} else if identifiable {
		name.clone()
	} else {
		''
	}
	imgui.table_next_row()
	imgui.table_set_column_index(0)
	opened := if (open && !active) || (active && bits & tree_below != 0) {
		imgui.tree_node_ex('${label}${id}', flags: .default_open)
	} else {
		imgui.tree_node('${label}${id}')
	}
	via := app.tree_via(r)
	if via != '' {
		imgui.table_set_column_index(1)
		imgui.text_disabled('→ ${via}')
	}
	imgui.table_set_column_index(2)
	imgui.text_disabled('${kind}${note}')
	if opened {
		// a matching node shows all it holds
		app.tree_children(r, filtering && bits & tree_match == 0)
		imgui.tree_pop()
	}
}

// tree_value_ref is the element holding r's value: r, a VALUE child, or an instance
// reference's target reference
fn (app &App) tree_value_ref(r arxml.Ref) arxml.Ref {
	m := &app.m
	d := m.doc(r)
	mut v := r
	if !m.is_reference(r) && d.text(r.node) == '' {
		for name in ['VALUE', 'VALUE-REF', 'VALUE-IREF'] {
			c := d.child_named(r.node, name)
			if c != 0 {
				v = arxml.Ref{
					doc:  r.doc
					node: c
				}
				break
			}
		}
	}
	if d.name(v.node) == 'VALUE-IREF' {
		// an instance reference: its target, the last *-REF in it
		mut last := v
		for c in d.children(v.node) {
			if d.is_element(c) && m.is_reference(arxml.Ref{ doc: v.doc, node: c }) {
				last = arxml.Ref{
					doc:  v.doc
					node: c
				}
			}
		}
		v = last
	}
	return v
}

// tree_value is r's value: its text, a VALUE child's, or a reference's target as a link
fn (mut app App) tree_value(r arxml.Ref) {
	m := &app.m
	d := m.doc(r)
	v := app.tree_value_ref(r)
	text := d.text(v.node).trim_space().clone()
	if v == r && text == '' && !m.is_reference(r) {
		imgui.text_disabled('(not set)')
		return
	}
	if m.is_reference(v) {
		t, status := m.lookup(v)
		if status == .resolved {
			if imgui.selectable('${text}##v${v.doc}_${v.node}', selected: false) {
				app.go_to(app.first_identifiable(t) or { t })
			}
			imgui.set_item_tooltip('go to ${text}')
		} else {
			diff_text('${text}  (${status})', removed_rgb, true)
		}
		return
	}
	imgui.text(if text == '' { '(empty)' } else { text })
}

// tree_ref_target is the element an ECUC reference row points at, when it resolves
fn (app &App) tree_ref_target(r arxml.Ref) ?arxml.Ref {
	name := app.m.doc(r).name(r.node)
	if name != 'ECUC-REFERENCE-VALUE' && name != 'ECUC-INSTANCE-REFERENCE-VALUE' {
		return none
	}
	v := app.tree_value_ref(r)
	if !app.m.is_reference(v) {
		return none
	}
	t, status := app.m.lookup(v)
	if status != .resolved {
		return none
	}
	return app.first_identifiable(t) or { t }
}

// tree_summary_of is one line about an ECUC container a reference points at, `definition =
// value` of the first value found below it (document order, its own values before its
// sub-containers'): a textual one (function name, string, enum), else a reference's
// target, else a number. An action in a mode manager's list gives the function it calls or what it switches.
// Not an ECUC container, or nothing below it: ''.
fn (mut app App) tree_summary_of(t arxml.Ref) string {
	key := tree_id(t)
	if s := app.tree_summary[key] {
		return s
	}
	mut s := ''
	if app.m.doc(t).name(t.node) == 'ECUC-CONTAINER-VALUE' {
		frags := app.m.fragments_of(t)
		outer: for kind in ['ECUC-TEXTUAL-PARAM-VALUE', 'ECUC-REFERENCE-VALUE',
			'ECUC-NUMERICAL-PARAM-VALUE'] {
			for f in frags {
				d := app.m.doc(f)
				p := tree_first(d, f.node, kind)
				if p != 0 {
					pr := arxml.Ref{
						doc:  f.doc
						node: p
					}
					def := last_seg(d.text(d.child_named(p, 'DEFINITION-REF')))
					v := app.tree_value_ref(pr)
					text := d.text(v.node).trim_space()
					val := if kind == 'ECUC-REFERENCE-VALUE' {
						last_seg(text)
					} else {
						text.clone()
					}
					s = '${def} = ${val}'
					break outer
				}
			}
		}
	}
	app.tree_summary[key] = s
	return s
}

// tree_via is, for an ECUC container with exactly one reference of its own, the value of
// that reference's summary (no definition), so a closed action list item reads as the call
// it makes. Else ''.
fn (mut app App) tree_via(r arxml.Ref) string {
	d := app.m.doc(r)
	if d.name(r.node) != 'ECUC-CONTAINER-VALUE' {
		return ''
	}
	refs := d.child_named(r.node, 'REFERENCE-VALUES')
	if refs == 0 {
		return ''
	}
	mut only := arxml.Ref{}
	mut n := 0
	for c in d.children(refs) {
		if d.is_element(c) {
			n++
			only = arxml.Ref{
				doc:  r.doc
				node: c
			}
		}
	}
	if n != 1 {
		return ''
	}
	t := app.tree_ref_target(only) or { return '' }
	return app.tree_summary_of(t).all_after(' = ')
}

// tree_first is the first element named kind below node, in document order (0: none)
fn tree_first(d &flatxml.Doc, node u32, kind string) u32 {
	for c in d.children(node) {
		if !d.is_element(c) {
			continue
		}
		if d.name(c) == kind {
			return c
		}
		x := tree_first(d, c, kind)
		if x != 0 {
			return x
		}
	}
	return 0
}

// tree_annotation is the element's annotation origins
fn (app &App) tree_annotation(r arxml.Ref) string {
	d := app.m.doc(r)
	anns := d.child_named(r.node, 'ANNOTATIONS')
	if anns == 0 {
		return ''
	}
	mut origins := []string{}
	for a in d.children(anns) {
		if d.is_element(a) {
			o := d.child_named(a, 'ANNOTATION-ORIGIN')
			if o != 0 {
				origins << d.text(o).trim_space().clone()
			}
		}
	}
	return if origins.len > 0 { '  [${origins.join(', ')}]' } else { '' }
}
