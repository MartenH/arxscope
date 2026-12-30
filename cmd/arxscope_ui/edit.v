// Value edits in the Tree panel. A right click on the value of an ECUC parameter or reference
// makes its cell a field, focused, its text selected: Enter applies; Esc, or a click anywhere
// else, cancels. An edit that was refused or not written stays open, its reason shown, until
// Enter or Esc: the reason may need a click elsewhere to fix. One line above the tree says what an edit does and what the last one did; the
// edits file is named in File > Record edits to.
// Applying checks the edit the way `arxscope set` does
// (arxml/setvalues.v), appends its line `path = "text"` to the edits file, writes the changed
// file back in place and reloads. The edits file is the record: `arxscope set <file> <inputs>`
// replays it, giving the same files. An edit that changes nothing, or that the check refuses,
// is not recorded; a refused edit stays open to be corrected.
module main

import arxml
import os
import imgui

const edits_header = '# Value edits recorded by arxscope_ui. Replay: arxscope set <this file> <the same inputs>\n'

// item names the item just drawn to a test's on_item (nothing when none is set)
fn (app &App) item(name string) {
	if app.on_item != unsafe { nil } {
		app.on_item(name)
	}
}

// tree_edit_start makes the cell of the value r (an ECUC parameter or reference value) a field
fn (mut app App) tree_edit_start(r arxml.Ref) {
	path := app.m.value_path(r)
	if path == '' {
		return
	}
	d := app.m.doc(r)
	v := app.tree_value_ref(r)
	app.edit_row = r
	app.edit_path = path
	app.edit_has = true
	app.edit_focus = true
	app.edit_fresh = true
	app.edit_err = false
	app.edit_msg = ''
	set_buf(mut app.edit_buf, d.text(v.node).trim_space())
}

// tree_edit_cell is the value's cell while it is edited: a field as wide as the cell and as
// high as its row, focused when the edit opens; Enter applies, Esc cancels, and so does a click
// elsewhere unless the edit failed
fn (mut app App) tree_edit_cell() {
	if app.edit_focus {
		imgui.set_keyboard_focus_here()
		app.edit_focus = false
	}
	imgui.set_next_item_width(-1)
	imgui.push_style_var_vec2(.frame_padding, imgui.vec2(imgui.style().FramePadding.x, 0))
	// the id names the value: a field on another row is another field, with its own text
	// the text is selected when the edit opens, to be typed over; not when the field takes the
	// keyboard again after a failure, where the next key corrects what was typed
	flags := if app.edit_fresh {
		imgui.InputTextFlags.enter_returns_true | .auto_select_all
	} else {
		imgui.InputTextFlags.enter_returns_true
	}
	enter := imgui.input_text('##edit_${app.edit_row.doc}_${app.edit_row.node}', mut app.edit_buf,
		flags: flags
	)
	if imgui.is_item_active() {
		app.edit_fresh = false
	}
	imgui.pop_style_var()
	app.item('edit value')
	if enter {
		app.tree_edit_apply()
	} else if imgui.is_item_deactivated() && (!app.edit_err || !imgui.is_mouse_clicked(.left)) {
		// a failed edit is not ended by the click that goes to fix its cause; Esc ends it (Esc
		// is the field's own key, so it is told apart from a click rather than asked for)
		app.tree_edit_cancel()
	}
}

fn (mut app App) tree_edit_cancel() {
	app.edit_has = false
	app.edit_err = false
	app.edit_msg = ''
}

// tree_edit_line is the line above the tree: how to edit, the open edit's keys and record, or
// what the last edit did. Always one line, so the tree does not move; hover shows it whole.
fn (mut app App) tree_edit_line() {
	record := app.edits_buf.str().trim_space()
	msg := if app.edit_msg != '' {
		app.edit_msg
	} else if app.edit_has && record == '' {
		'Enter applies, Esc cancels. Name the edits file first: File > Record edits to.'
	} else if app.edit_has {
		'Enter applies, Esc cancels. Recorded in ${os.abs_path(os.expand_tilde_to_home(record))}.'
	} else {
		'Right-click a value to edit it.'
	}
	if app.edit_err {
		diff_text(msg, removed_rgb, true)
	} else {
		imgui.text_disabled(msg)
	}
	app.item('edit line')
	if imgui.is_item_hovered() && imgui.calc_text_size(msg).x > imgui.content_region_avail().x {
		imgui.set_tooltip(msg)
	}
}

// edits_file_menu is File > Record edits to: the edits file each applied edit is appended to
fn (mut app App) edits_file_menu() {
	open := imgui.begin_menu('Record edits to')
	app.item('record edits to')
	if open {
		imgui.text_disabled('Each applied value edit is appended here; `arxscope set` replays it.')
		imgui.set_next_item_width(imgui.calc_text_size('M').x * 60)
		if imgui.input_text('##edits_file', mut app.edits_buf) {
			app.save_settings()
		}
		app.item('record to')
		named := app.edits_buf.str().trim_space()
		if named != '' && !os.is_abs_path(os.expand_tilde_to_home(named)) {
			imgui.text_disabled('Relative: ${os.abs_path(named)}')
		}
		imgui.end_menu()
	}
}

// tree_edit_apply checks the open edit, records it, writes the file and reloads
fn (mut app App) tree_edit_apply() {
	named := os.expand_tilde_to_home(app.edits_buf.str().trim_space())
	if named == '' {
		app.tree_edit_fail('Name the edits file first: File > Record edits to.')
		return
	}
	// a relative name is relative to where arxscope_ui was started: say where that is
	record := os.abs_path(named)
	value := app.edit_buf.str()
	edit := arxml.ValueEdit{
		path:  app.edit_path
		value: value
	}
	changes := app.m.plan_value_edits([edit], 'edit') or {
		app.tree_edit_fail(err.msg().all_after(': ').trim_space())
		return
	}
	c := changes[0]
	if c.unchanged() {
		app.edit_has = false
		app.edit_err = false
		app.edit_msg = 'Unchanged: ${last_seg(app.edit_path)} already is "${value}". Nothing recorded.'
		return
	}
	// record first: a file written without its line in the record could not be replayed
	line := arxml.format_value_edit(app.edit_path, value)
	app.tree_edit_record(record, line) or {
		app.tree_edit_fail('Not recorded, nothing written: ${err.msg()}')
		return
	}
	written := app.m.write_value_changes(changes) or {
		app.tree_edit_fail('Recorded in ${record}, but writing failed: ${err.msg()}')
		return
	}
	app.log('edit: ${line} (was "${c.old}"); wrote ${written.join(', ')}')
	app.edit_has = false
	app.edit_err = false
	app.edit_msg = 'Set ${last_seg(app.edit_path)} = "${value}" (was "${c.old}"), recorded in ${record}.'
	app.reselect = if app.has_cur { app.m.path(app.cur) } else { '' }
	app.start_load()
}

// tree_edit_fail says why the edit was not applied, and gives the field the keyboard again
fn (mut app App) tree_edit_fail(msg string) {
	app.edit_err = true
	app.edit_msg = msg
	app.edit_focus = true
}

// tree_edit_record appends line to the edits file, which it starts with a header when new
fn (app &App) tree_edit_record(path string, line string) ! {
	dir := os.dir(path)
	if dir != '' && !os.is_dir(dir) {
		return error('no directory ${dir}')
	}
	mut f := os.open_append(path)!
	defer {
		f.close()
	}
	if os.file_size(path) == 0 {
		f.write_string(edits_header)!
	}
	f.write_string(line + '\n')!
}
