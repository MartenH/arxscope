// Navigation: the element the XML panel shows, Back and Forward over the ones shown before, and
// its links: the files its fragments are in, the references it makes, the references made to
// it, and the other elements of its kind with its name (copies), each one a click away.
module main

import arxml
import imgui

struct Link {
	text   string
	tip    string
	target arxml.Ref
	ok     bool // target is an element to go to
}

fn key_of(r arxml.Ref) u64 {
	return u64(r.doc) << 32 | u64(r.node)
}

// build_backrefs indexes every resolved reference by its target (the first fragment)
fn (mut app App) build_backrefs() {
	app.backrefs = map[u64][]arxml.Ref{}
	for di in 0 .. app.m.docs.len {
		for r in app.m.references(u32(di)) {
			t, status := app.m.lookup(r)
			if status == .resolved {
				app.backrefs[key_of(t)] << r
			}
		}
	}
}

// go_to shows the identifiable element r and remembers the one shown before, for Back
fn (mut app App) go_to(r arxml.Ref) {
	if app.has_cur && app.cur == r {
		return
	}
	if app.has_cur {
		app.back << app.cur
	}
	app.fwd = []
	app.show(r)
}

fn (mut app App) go_back() {
	if app.back.len == 0 {
		return
	}
	if app.has_cur {
		app.fwd << app.cur
	}
	app.show(app.back.pop())
}

fn (mut app App) go_forward() {
	if app.fwd.len == 0 {
		return
	}
	if app.has_cur {
		app.back << app.cur
	}
	app.show(app.fwd.pop())
}

// show puts r, an identifiable element, in the XML panel, with its links
fn (mut app App) show(r arxml.Ref) {
	path := app.m.path(r)
	app.selected_problem = ''
	app.title_path = path
	frags := app.m.fragments_of(r)
	app.title = if frags.len > 1 {
		'${path}  (${frags.len} fragments)'
	} else {
		path
	}
	app.set_xml(app.xml_of(r))
	app.set_links(r)
}

// first_identifiable is r if identifiable, else the element it is in; the first fragment
fn (app &App) first_identifiable(r arxml.Ref) ?arxml.Ref {
	mut e := r
	if !app.m.is_identifiable(e) {
		e = app.m.parent_identifiable(e)?
	}
	return app.m.find(app.m.path(e)) or { e }
}

fn (mut app App) set_links(r arxml.Ref) {
	m := &app.m
	app.cur = r
	app.has_cur = true
	app.files = []
	app.out_links = []
	app.in_links = []
	app.same_links = []
	frags := m.fragments_of(r)
	for f in frags {
		app.files << Link{
			text: app.pos(f)
			tip:  'click: copy file:line:col'
		}
		d := m.doc(f)
		for i := f.node + 1; i < d.end[f.node] && app.out_links.len < max_rows; i++ {
			rr := arxml.Ref{
				doc:  f.doc
				node: i
			}
			if !d.is_element(i) || !m.is_reference(rr) {
				continue
			}
			t, status := m.lookup(rr)
			how := if status == .resolved { '' } else { ' (${status})' }
			app.out_links << Link{
				text:   '${d.name(i)}  ${d.text(i).trim_space()}'
				tip:    '${m.dest(rr)} at ${app.pos(rr)}${how}'
				target: t
				ok:     status == .resolved
			}
		}
	}
	for rr in app.backrefs[key_of(r)] {
		if app.in_links.len == max_rows {
			break
		}
		o := app.first_identifiable(rr) or { continue }
		app.in_links << Link{
			text:   '${m.path(o)}  ${m.doc(rr).name(rr.node)}'
			tip:    app.pos(rr)
			target: o
			ok:     true
		}
	}
	app.in_links.sort(a.text < b.text)
	app.in_total = app.backrefs[key_of(r)].len
	kind := m.doc(r).name(r.node)
	name := m.short_name(r)
	for e in m.elements(kind) {
		if e != r && m.short_name(e) == name && !m.is_later_fragment(e) {
			app.same_links << Link{
				text:   m.path(e)
				tip:    app.pos(e)
				target: e
				ok:     true
			}
		}
	}
}

fn (mut app App) clear_links() {
	app.has_cur = false
	app.files = []
	app.out_links = []
	app.in_links = []
	app.in_total = 0
	app.same_links = []
}

// links_section is a closed-by-default list; a row goes to its target, or copies its text
fn (mut app App) links_section(title string, id string, links []Link, total int, copy bool) {
	more := if total > links.len { ', ${links.len} shown' } else { '' }
	if links.len == 0 {
		imgui.text_disabled('    ${title}: none')
		return
	}
	if !imgui.tree_node('${title} (${total}${more})##${id}') {
		return
	}
	for i, l in links {
		if id == 'same' {
			if imgui.button('compare##c${i}') {
				app.compare(app.cur, l.target)
			}
			imgui.same_line()
		}
		if imgui.selectable('${l.text}##${id}${i}', selected: false) {
			if copy {
				imgui.set_clipboard_text(l.text)
				app.status = 'Copied ${l.text}'
			} else if l.ok {
				app.go_to(l.target)
			}
		}
		if !l.ok && !copy {
			imgui.same_line()
			imgui.text_disabled('(not loaded)')
		}
		imgui.set_item_tooltip(l.tip)
	}
	imgui.tree_pop()
}

// xml_header is Back, Forward, the title and what to do with the element, then its links
fn (mut app App) xml_header() {
	if imgui.button('<##back') {
		app.go_back()
	}
	imgui.set_item_tooltip('Back (${app.back.len})')
	imgui.same_line()
	if imgui.button('>##fwd') {
		app.go_forward()
	}
	imgui.set_item_tooltip('Forward (${app.fwd.len})')
	imgui.same_line()
	if app.has_cur {
		if imgui.button('copy path') {
			imgui.set_clipboard_text(app.title_path)
			app.status = 'Copied ${app.title_path}'
		}
		imgui.same_line()
		if imgui.button('compare A') {
			app.compare_side(true, app.cur)
		}
		imgui.set_item_tooltip('Compare: this on the left')
		imgui.same_line()
		if imgui.button('compare B') {
			app.compare_side(false, app.cur)
		}
		imgui.set_item_tooltip('Compare: this on the right')
		imgui.same_line()
	}
	imgui.text(app.title)
	if app.has_cur {
		// the links in a pane of their own above the XML; the divider below it drags
		child_begin('links', app.links_h)
		app.links_section('Files', 'files', app.files, app.files.len, true)
		app.links_section('References', 'out', app.out_links, app.out_links.len, false)
		app.links_section('Referenced by', 'in', app.in_links, app.in_total, false)
		app.links_section('Same name', 'same', app.same_links, app.same_links.len, false)
		child_end()
		app.links_h = splitter_h('##links_split', app.links_h, 40, imgui.content_region_avail().y +
			app.links_h - 60)
	} else {
		imgui.separator()
	}
}
