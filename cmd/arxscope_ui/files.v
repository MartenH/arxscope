// The Files panel: every file loaded, with its size and how many identifiable elements it holds;
// filtered by words in its path. A click shows the file in the XML panel: where it is, and the
// top-level packages it adds to.
module main

import arxml
import os
import imgui

struct FileRow {
	doc   int
	path  string // as loaded
	shown string // home as ~
	lower string
	bytes i64
	elems int // identifiable elements in it, later fragments of split ones included
}

// build_files lists the loaded files, in load order.
fn (mut app App) build_files() {
	home := os.home_dir()
	app.file_rows = []
	app.file_bytes = 0
	for di, d in app.m.docs {
		mut elems := 0
		for i in 2 .. d.len() {
			if d.is_element(u32(i)) && app.m.is_identifiable(arxml.Ref{ doc: u32(di), node: u32(i) }) {
				elems++
			}
		}
		mut shown := d.path
		if shown.starts_with(home + '/') {
			shown = '~' + shown[home.len..]
		}
		app.file_rows << FileRow{
			doc:   di
			path:  d.path
			shown: shown
			lower: shown.to_lower()
			bytes: d.src_len
			elems: elems
		}
		app.file_bytes += d.src_len
	}
	app.filter_files()
}

fn (mut app App) filter_files() {
	words := app.file_filter.str().to_lower().fields()
	app.file_shown = []
	for k, f in app.file_rows {
		if words.all(f.lower.contains(it)) {
			app.file_shown << k
		}
	}
}

// show_file puts a file's summary in the XML panel: its path, size, nodes and elements, and per
// top-level package the elements it adds there.
fn (mut app App) show_file(k int) {
	f := app.file_rows[k]
	d := app.m.docs[f.doc]
	mut tops := map[string]int{}
	for i in 2 .. d.len() {
		r := arxml.Ref{
			doc:  u32(f.doc)
			node: u32(i)
		}
		if d.is_element(r.node) && app.m.is_identifiable(r) && d.name(r.node) != 'AR-PACKAGE' {
			p := app.m.path(r)
			tops['/' + p.all_after('/').all_before('/')]++
		}
	}
	mut names := tops.keys()
	names.sort_with_compare(fn [tops] (a &string, b &string) int {
		return tops[*b] - tops[*a]
	})
	mut s := '${f.path}\n\n${mb(f.bytes)} MB, ${d.len()} nodes, ${f.elems} identifiable elements (packages included)\n\nelements by top-level package:\n'
	for n in names {
		s += '  ${tops[n]:7}  ${n}\n'
	}
	app.title = f.shown
	app.title_path = ''
	app.selected_file = k
	app.set_xml(s)
	app.clear_links()
}

fn mb(bytes i64) string {
	return '${f64(bytes) / (1024 * 1024):.2f}'
}

fn (mut app App) files_panel() {
	if imgui.begin('Files') {
		imgui.set_next_item_width(-1)
		if imgui.input_text('##files', mut app.file_filter) {
			app.filter_files()
		}
		if app.file_rows.len == 0 {
			imgui.text_disabled('Load files to list them.')
		} else {
			imgui.text_disabled('${app.file_shown.len} of ${app.file_rows.len} files, ${mb(app.file_bytes)} MB; words in a path narrow it; size MB, elements, path')
		}
		child_fill('files')
		for k in app.file_shown {
			f := app.file_rows[k]
			if imgui.selectable('${mb(f.bytes):>8} ${f.elems:7}  ${f.shown}##f${k}',
				selected: k == app.selected_file
			) {
				app.show_file(k)
			}
		}
		child_end()
	}
	imgui.end()
}
