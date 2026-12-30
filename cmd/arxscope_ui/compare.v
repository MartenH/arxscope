// The Compare panel, three views of two elements (Structure first):
// - Diff: side by side, the way a diff editor shows one: equal lines next to each other, a
//   removed line red on the left, an added one green on the right, a changed one (a removal
//   paired with an addition) on one row; one table, so both sides scroll together.
// - Structure: the XML diff (arxml diff_elements): the elements below each root matched by
//   path relative to it, their content by key, so order, layout and files do not count;
//   one row per added or removed element and per changed field.
// - Texts: the two XML texts side by side, unaligned.
// Position comments (and UUIDs, by default) are left out, so copies in different files
// compare by content.
module main

import arxml
import imgui

// past this many line pairs the diff is not computed (the plain texts still show)
const max_diff_cells = 16_000_000
// unchanged lines kept around a change when only differences are shown
const diff_context = 3
// rows the diff table draws (imgui draws every row it is given)
const max_diff_rows = 20_000

enum RowKind {
	same
	changed // a removed line and an added one, side by side
	removed // only on the left
	added   // only on the right
	fold    // unchanged lines left out
}

struct DiffRow {
	kind RowKind
	a_no int // 1-based line number on the left, 0 for none; for a fold, how many lines
	a    string
	b_no int
	b    string
}

// compare puts a on the left and b on the right
fn (mut app App) compare(a arxml.Ref, b arxml.Ref) {
	app.cmp_a = a
	app.cmp_b = b
	app.has_a = true
	app.has_b = true
	app.refresh_compare()
	imgui.set_window_focus_by_name('Compare')
}

fn (mut app App) compare_side(left bool, r arxml.Ref) {
	if left {
		app.cmp_a = r
		app.has_a = true
	} else {
		app.cmp_b = r
		app.has_b = true
	}
	app.refresh_compare()
}

fn (mut app App) refresh_compare() {
	app.cmp_a_text = if app.has_a { cut_xml(app.xml_of(app.cmp_a)) } else { '' }
	app.cmp_b_text = if app.has_b { cut_xml(app.xml_of(app.cmp_b)) } else { '' }
	app.cmp_a_title = if app.has_a { app.m.path(app.cmp_a) } else { '(compare A on an element)' }
	app.cmp_b_title = if app.has_b { app.m.path(app.cmp_b) } else { '(compare B on an element)' }
	app.cmp_rows = []
	app.cmp_changes = []
	app.cmp_note = ''
	if app.has_a && app.has_b {
		app.cmp_changes = app.m.diff_elements(app.cmp_a, app.cmp_b, arxml.DiffOptions{
			ignore_attrs: if app.cmp_no_uuid { ['UUID'] } else { []string{} }
			ignore_elems: if app.cmp_no_admin { ['ADMIN-DATA', 'DESC'] } else { []string{} }
			ref_names:    app.cmp_ref_names
		})
		// the C types behind a changed TYPE-TREF: the same underneath, or not
		app.cmp_shapes = map[string]string{}
		for c in app.cmp_changes {
			if c.kind == .changed && c.facts.any(it.key == 'TYPE-TREF') {
				sa := app.m.type_ref_shape(c.a)
				sb := app.m.type_ref_shape(c.b)
				app.cmp_shapes[c.path] = if sa == '' || sb == '' || sa.contains('unresolved')
					|| sb.contains('unresolved') {
					'(a type it needs is not loaded)'
				} else if sa == sb {
					'same: ${sa}'
				} else {
					'${sa}  vs  ${sb}'
				}
			}
		}
		app.log('compare ${app.cmp_a_title} with ${app.cmp_b_title}: ${app.cmp_changes.len} elements differ')
		a := content_lines(app.cmp_a_text, app.cmp_no_uuid)
		b := content_lines(app.cmp_b_text, app.cmp_no_uuid)
		if i64(a.len) * i64(b.len) > max_diff_cells {
			app.cmp_note = '${a.len} and ${b.len} lines: too many to diff; plain texts only'
		} else {
			rows := align_rows(a, b)
			changed := rows.filter(it.kind != .same).len
			app.cmp_rows = if app.cmp_only_diff { fold_rows(rows, diff_context) } else { rows }
			app.cmp_note = if changed == 0 {
				'Same content (${a.len} lines)'
			} else {
				'${changed} of ${rows.len} rows differ'
			}
		}
	}
	app.cmp_a_lines = app.cmp_a_text.count('\n') + 1
	app.cmp_b_lines = app.cmp_b_text.count('\n') + 1
}

fn cut_xml(s string) string {
	return if s.len > max_xml { s[..max_xml] + '\n... (cut)' } else { s }
}

// content_lines is the XML without the position comments, and without UUID attributes when
// no_uuid (copies of one element have their own)
fn content_lines(s string, no_uuid bool) []string {
	lines := s.split_into_lines().filter(!it.trim_space().starts_with('<!--'))
	return if no_uuid { lines.map(strip_uuid(it)) } else { lines }
}

fn strip_uuid(line string) string {
	i := line.index(' UUID="') or { return line }
	j := line.index_after('"', i + 7) or { return line }
	return line[..i] + line[j + 1..]
}

// align_rows is a and b as diff rows, from their longest common subsequence: between two equal
// lines, the removed and added lines pair up as changed rows, and what is left over stands
// against an empty side
fn align_rows(a []string, b []string) []DiffRow {
	n := a.len
	m := b.len
	// lcs[i][j] = longest common subsequence of a[i..] and b[j..], row-major in one array
	mut lcs := []u32{len: (n + 1) * (m + 1)}
	for i := n - 1; i >= 0; i-- {
		for j := m - 1; j >= 0; j-- {
			lcs[i * (m + 1) + j] = if a[i] == b[j] {
				lcs[(i + 1) * (m + 1) + j + 1] + 1
			} else if lcs[(i + 1) * (m + 1) + j] >= lcs[i * (m + 1) + j + 1] {
				lcs[(i + 1) * (m + 1) + j]
			} else {
				lcs[i * (m + 1) + j + 1]
			}
		}
	}
	mut rows := []DiffRow{}
	mut dels := []int{} // the run of removed lines (indexes into a) since the last equal one
	mut adds := []int{} // ... and of added ones (into b)
	mut i := 0
	mut j := 0
	for i < n || j < m {
		if i < n && j < m && a[i] == b[j] {
			flush_run(mut rows, a, b, dels, adds)
			dels = []
			adds = []
			rows << DiffRow{
				kind: .same
				a_no: i + 1
				a:    a[i]
				b_no: j + 1
				b:    b[j]
			}
			i++
			j++
		} else if i < n && (j == m || lcs[(i + 1) * (m + 1) + j] >= lcs[i * (m + 1) + j + 1]) {
			dels << i
			i++
		} else {
			adds << j
			j++
		}
	}
	flush_run(mut rows, a, b, dels, adds)
	return rows
}

fn flush_run(mut rows []DiffRow, a []string, b []string, dels []int, adds []int) {
	for k in 0 .. if dels.len > adds.len { dels.len } else { adds.len } {
		if k < dels.len && k < adds.len {
			rows << DiffRow{
				kind: .changed
				a_no: dels[k] + 1
				a:    a[dels[k]]
				b_no: adds[k] + 1
				b:    b[adds[k]]
			}
		} else if k < dels.len {
			rows << DiffRow{
				kind: .removed
				a_no: dels[k] + 1
				a:    a[dels[k]]
			}
		} else {
			rows << DiffRow{
				kind: .added
				b_no: adds[k] + 1
				b:    b[adds[k]]
			}
		}
	}
}

// fold_rows keeps the rows that differ and `context` unchanged rows around each; every longer
// run of unchanged rows becomes one fold row
fn fold_rows(rows []DiffRow, context int) []DiffRow {
	mut keep := []bool{len: rows.len}
	for k, r in rows {
		if r.kind != .same {
			lo := if k - context < 0 { 0 } else { k - context }
			hi := if k + context >= rows.len { rows.len - 1 } else { k + context }
			for x in lo .. hi + 1 {
				keep[x] = true
			}
		}
	}
	mut out := []DiffRow{}
	mut skipped := 0
	for k, r in rows {
		if keep[k] {
			if skipped > 0 {
				out << DiffRow{
					kind: .fold
					a_no: skipped
				}
				skipped = 0
			}
			out << r
		} else {
			skipped++
		}
	}
	if skipped > 0 {
		out << DiffRow{
			kind: .fold
			a_no: skipped
		}
	}
	return out
}

// diff colours: removed red, added green, readable on the dark and the light theme
const removed_rgb = [u8(235), 100, 100]
const added_rgb = [u8(90), 190, 100]

fn diff_text(s string, rgb []u8, colored bool) {
	if colored {
		text_rgb(rgb[0], rgb[1], rgb[2], s)
	} else {
		imgui.text(s)
	}
}

fn (mut app App) diff_table() {
	w := (imgui.content_region_avail().x - 8) / 2
	app.diff_pane('cmp_pane_a', true, w)
	imgui.same_line()
	app.diff_pane('cmp_pane_b', false, w)
}

// diff_pane is one side of the diff, in a pane of its own that scrolls sideways; the two panes
// keep the same vertical scroll (the one scrolled last leads), and every row is one line high
// on both sides, so the rows stay side by side
fn (mut app App) diff_pane(id string, left bool, w f32) {
	child_hscroll(id, w, 0)
	y := imgui.scroll_y()
	seen := if left { app.diff_seen_a } else { app.diff_seen_b }
	if y != seen {
		app.diff_y = y // scrolled here
	} else if y != app.diff_y {
		imgui.set_scroll_y(app.diff_y) // follow the other pane (from the next frame)
	}
	if left {
		app.diff_seen_a = app.diff_y
	} else {
		app.diff_seen_b = app.diff_y
	}
	rgb := if left { removed_rgb } else { added_rgb }
	for k, r in app.cmp_rows {
		if k == max_diff_rows {
			imgui.text_disabled('... ${app.cmp_rows.len - max_diff_rows} more rows; Differences only shows the changes')
			break
		}
		if r.kind == .fold {
			imgui.text_disabled('      ... ${r.a_no} unchanged lines')
			continue
		}
		no := if left { r.a_no } else { r.b_no }
		if no == 0 {
			imgui.text(' ') // the other side's line: a gap here
			continue
		}
		imgui.text_disabled('${no:5} ')
		imgui.same_line()
		marked := r.kind == .changed || (left && r.kind == .removed) || (!left && r.kind == .added)
		diff_text(if left { r.a } else { r.b }, rgb, marked)
	}
	child_end()
}

// opt_str is a copy: fact keys and values point into the documents without a terminating
// NUL, and a label or id goes to Dear ImGui as a C string (it would read on to the end of the
// file)
fn opt_str(s ?string) string {
	return (s or { '' }).clone()
}

// structure_shown is whether field f of change c passes the Structure filters
fn (app &App) structure_shown(c arxml.ElementChange, f arxml.FactChange, filter string) bool {
	if !app.cmp_one_sided && (f.old == none || f.new == none) {
		return false
	}
	return filter == '' || c.path.to_lower().contains(filter) || f.key.to_lower().contains(filter)
}

// structure_table is the XML diff: a row per added or removed element, and per changed field
// under a row for its element; for a TYPE-TREF, the C types behind it
fn (mut app App) structure_table() {
	if app.cmp_changes.len == 0 {
		imgui.text_disabled('No structural difference: same elements, same content (order and layout aside).')
		return
	}
	filter := app.cmp_filter.str().trim_space().to_lower()
	if !scroll_table('cmp_struct', 6) {
		return
	}
	cw := imgui.calc_text_size('M').x
	mut wp, mut wk, mut wa, mut wb, mut wt := 8, 8, 8, 8, 8
	for c in app.cmp_changes {
		wp = if c.path.len + c.tag.len + 3 > wp { c.path.len + c.tag.len + 3 } else { wp }
		for f in c.facts {
			wk = if f.key.len > wk { f.key.len } else { wk }
			wa = if opt_str(f.old).len > wa { opt_str(f.old).len } else { wa }
			wb = if opt_str(f.new).len > wb { opt_str(f.new).len } else { wb }
		}
		wt = if app.cmp_shapes[c.path].len > wt { app.cmp_shapes[c.path].len } else { wt }
	}
	fixed_column('', cw * 9)
	fixed_column('Element', cw * f32(wp) + 16)
	fixed_column('Field', cw * f32(wk) + 16)
	fixed_column('A', cw * f32(wa) + 16)
	fixed_column('B', cw * f32(wb) + 16)
	fixed_column('C type (TYPE-TREF)', cw * f32(wt) + 16)
	imgui.table_setup_scroll_freeze(0, 1)
	imgui.table_headers_row()
	for c in app.cmp_changes {
		element := if c.path == '' { '(the element)' } else { c.path.trim_left('/').clone() }
		tag := c.tag.clone()
		match c.kind {
			.added, .removed {
				if filter != '' && !c.path.to_lower().contains(filter) && !tag.to_lower().contains(filter) {
					continue
				}
				rgb := if c.kind == .added { added_rgb } else { removed_rgb }
				imgui.table_next_row()
				imgui.table_set_column_index(0)
				text_rgb(rgb[0], rgb[1], rgb[2], if c.kind == .added {
					'added'
				} else {
					'removed'
				})
				imgui.table_set_column_index(1)
				inside := if c.below > 0 { ' (+${c.below} inside)' } else { '' }
				text_rgb(rgb[0], rgb[1], rgb[2], '${element}  ${tag}${inside}')
			}
			.changed {
				shown := c.facts.filter(app.structure_shown(c, it, filter))
				if shown.len == 0 && (c.old_tag == '' || filter != '') {
					continue
				}
				imgui.table_next_row()
				imgui.table_set_column_index(0)
				imgui.text('changed')
				imgui.table_set_column_index(1)
				imgui.text('${element}  ${tag}')
				if c.old_tag != '' {
					imgui.table_set_column_index(2)
					imgui.text_disabled('(element kind)')
					imgui.table_set_column_index(3)
					diff_text(c.old_tag.clone(), removed_rgb, true)
					imgui.table_set_column_index(4)
					diff_text(tag, added_rgb, true)
				}
				for f in shown {
					imgui.table_next_row()
					imgui.table_set_column_index(2)
					imgui.text(f.key.clone())
					imgui.table_set_column_index(3)
					if old := f.old {
						diff_text(old.clone(), removed_rgb, true)
					} else {
						imgui.text_disabled('(none)')
					}
					imgui.table_set_column_index(4)
					if new := f.new {
						diff_text(new.clone(), added_rgb, true)
					} else {
						imgui.text_disabled('(none)')
					}
					if f.key == 'TYPE-TREF' {
						imgui.table_set_column_index(5)
						shape := app.cmp_shapes[c.path]
						if shape.starts_with('same: ') {
							diff_text(shape, added_rgb, true)
						} else {
							diff_text(shape, removed_rgb, true)
						}
					}
				}
			}
		}
	}
	imgui.end_table()
}

const compare_views = ['Diff', 'Structure', 'Texts']

fn (mut app App) compare_panel() {
	if imgui.begin('Compare') {
		imgui.set_next_item_width(imgui.calc_text_size('Structure').x + 40)
		app.cmp_view = combo_index('##view', compare_views, app.cmp_view)
		imgui.same_line()
		if checkbox_state('Differences only', app.cmp_only_diff) != app.cmp_only_diff {
			app.cmp_only_diff = !app.cmp_only_diff
			app.refresh_compare()
		}
		imgui.same_line()
		if checkbox_state('Ignore UUIDs', app.cmp_no_uuid) != app.cmp_no_uuid {
			app.cmp_no_uuid = !app.cmp_no_uuid
			app.refresh_compare()
		}
		imgui.same_line()
		if checkbox_state('Ignore ADMIN-DATA, DESC', app.cmp_no_admin) != app.cmp_no_admin {
			app.cmp_no_admin = !app.cmp_no_admin
			app.refresh_compare()
		}
		imgui.same_line()
		if checkbox_state('References by name', app.cmp_ref_names) != app.cmp_ref_names {
			app.cmp_ref_names = !app.cmp_ref_names
			app.refresh_compare()
		}
		imgui.set_item_tooltip("Structure: a reference compares by its target's last name, so copies in different packages match")
		imgui.same_line()
		if imgui.button('swap') {
			app.cmp_a, app.cmp_b = app.cmp_b, app.cmp_a
			app.has_a, app.has_b = app.has_b, app.has_a
			app.refresh_compare()
		}
		imgui.same_line()
		imgui.text_disabled(if app.cmp_view == 1 && app.has_a && app.has_b {
			'${app.cmp_changes.len} elements differ'
		} else {
			app.cmp_note
		})
		if app.cmp_view == 1 {
			if checkbox_state('Fields only one side has', app.cmp_one_sided) != app.cmp_one_sided {
				app.cmp_one_sided = !app.cmp_one_sided
			}
			imgui.set_item_tooltip('Off: hide a field one copy sets and the other leaves out (a default spelled out, say)')
			imgui.same_line()
			imgui.set_next_item_width(260)
			imgui.input_text('filter (element or field)##cmpf', mut app.cmp_filter)
		}
		imgui.text('A  ${app.cmp_a_title}')
		imgui.text('B  ${app.cmp_b_title}')
		imgui.separator()
		if app.cmp_view == 1 && app.has_a && app.has_b {
			app.structure_table()
		} else if app.cmp_view == 0 && app.cmp_rows.len > 0 {
			app.diff_table()
		} else {
			w := (imgui.content_region_avail().x - 8) / 2
			child_wh('cmp_a', w, 0)
			if app.cmp_a_text.len > 0 {
				console_text('##cmp_a', app.cmp_a_text, app.cmp_a_lines)
			}
			child_end()
			imgui.same_line()
			child_wh('cmp_b', w, 0)
			if app.cmp_b_text.len > 0 {
				console_text('##cmp_b', app.cmp_b_text, app.cmp_b_lines)
			}
			child_end()
		}
	}
	imgui.end()
}
