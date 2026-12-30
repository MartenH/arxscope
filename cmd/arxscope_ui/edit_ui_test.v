// The value edit driven as a user would: a right click on a value in the Tree makes its cell
// a field, the new text is typed, Enter applies (Esc, or a click elsewhere, cancels). Dear ImGui runs headless
// (imgui.testing); the file written and the line recorded are checked.
module main

import arxml
import imgui
import imgui.testing
import os

const edit_xml = '<?xml version="1.0" encoding="UTF-8"?>
<AUTOSAR xmlns="http://autosar.org/schema/r4.0">
  <AR-PACKAGES>
    <AR-PACKAGE>
      <SHORT-NAME>Cfg</SHORT-NAME>
      <ELEMENTS>
        <ECUC-MODULE-CONFIGURATION-VALUES>
          <SHORT-NAME>Mod</SHORT-NAME>
          <CONTAINERS>
            <ECUC-CONTAINER-VALUE>
              <SHORT-NAME>Act</SHORT-NAME>
              <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/Defs/Mod/Act</DEFINITION-REF>
              <PARAMETER-VALUES>
                <ECUC-TEXTUAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-FUNCTION-NAME-DEF">/Defs/Mod/Act/Fn</DEFINITION-REF>
                  <VALUE>A_Init(NULL_PTR)</VALUE>
                </ECUC-TEXTUAL-PARAM-VALUE>
                <ECUC-NUMERICAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">/Defs/Mod/Act/Prio</DEFINITION-REF>
                  <VALUE>3</VALUE>
                </ECUC-NUMERICAL-PARAM-VALUE>
              </PARAMETER-VALUES>
            </ECUC-CONTAINER-VALUE>
          </CONTAINERS>
        </ECUC-MODULE-CONFIGURATION-VALUES>
      </ELEMENTS>
    </AR-PACKAGE>
  </AR-PACKAGES>
</AUTOSAR>
'

struct EditFixture {
	dir    string
	path   string
	record string
}

// edit_fixture writes edit_xml to a fresh directory and loads it into an App showing /Cfg/Mod/Act
fn edit_fixture(name string) (EditFixture, &App) {
	dir := os.join_path(os.temp_dir(), 'arxscope_edit_ui_test_${os.getpid()}_${name}')
	os.mkdir_all(dir) or { panic(err) }
	fx := EditFixture{
		dir:    dir
		path:   os.join_path(dir, 'cfg.arxml')
		record: os.join_path(dir, 'edits.txt')
	}
	os.write_file(fx.path, edit_xml) or { panic(err) }
	mut app := &App{}
	app.m.load(fx.path) or { panic(err) }
	app.cur = app.m.find('/Cfg/Mod/Act') or { panic('no Act') }
	app.has_cur = true
	app.title = 'Act'
	set_buf(mut app.edits_buf, fx.record)
	return fx, app
}

const value_path = '/Cfg/Mod/Act/Fn'
const prio_path = '/Cfg/Mod/Act/Prio'

// open_edit draws the Tree and right-clicks the value: its cell becomes the field
fn open_edit(mut app App, mut h testing.Harness, ui testing.UiFn) {
	h.frame(ui)
	h.frame(ui)
	assert h.has_item('value ${value_path}'), h.item_names().str()
	h.click(h.item('value ${value_path}').center(), ui, button: .right)
	h.frame(ui)
	assert app.edit_has
	assert app.edit_path == value_path
	assert app.edit_buf.str() == 'A_Init(NULL_PTR)'
	assert h.has_item('edit value') // the field, in the value's cell
}

fn tree_ui(mut app App) testing.UiFn {
	return fn [mut app] (mut h testing.Harness) {
		imgui.set_next_window_pos(imgui.vec2(0, 0))
		imgui.set_next_window_size(imgui.vec2(1200, 700))
		app.tree_panel()
	}
}

fn test_a_value_edited_in_the_tree_is_written_and_recorded() {
	fx, mut app := edit_fixture('enter')
	defer {
		os.rmdir_all(fx.dir) or {}
	}
	mut h := harness(mut app)
	defer {
		h.free()
	}
	ui := tree_ui(mut app)
	open_edit(mut app, mut h, ui)

	// the field has the keyboard and its text selected: typing replaces it, Enter applies
	h.type_text('A_Init(&A_Config[0])', ui)
	assert app.edit_buf.str() == 'A_Init(&A_Config[0])'
	h.press(imgui.chord(.enter), ui)

	assert !app.edit_err, app.edit_msg
	assert !app.edit_has
	written := os.read_file(fx.path) or { panic(err) }
	assert written == edit_xml.replace('A_Init(NULL_PTR)', 'A_Init(&amp;A_Config[0])')
	lines := (os.read_file(fx.record) or { panic(err) }).split_into_lines()
	assert lines.len == 2 // the header, and the edit
	assert lines[1] == '${value_path} = "A_Init(&A_Config[0])"'
	// and the line replays: arxscope set on the original gives the same bytes
	mut m := arxml.Model.new()
	os.write_file(fx.path, edit_xml) or { panic(err) }
	m.load(fx.path) or { panic(err) }
	edits := arxml.parse_value_edits(lines.join('\n'), fx.record) or { panic(err) }
	changes := m.plan_value_edits(edits, fx.record) or { panic(err) }
	m.write_value_changes(changes) or { panic(err) }
	assert os.read_file(fx.path) or { panic(err) } == written
}

fn test_escape_cancels_the_edit_and_writes_nothing() {
	fx, mut app := edit_fixture('escape')
	defer {
		os.rmdir_all(fx.dir) or {}
	}
	mut h := harness(mut app)
	defer {
		h.free()
	}
	ui := tree_ui(mut app)
	open_edit(mut app, mut h, ui)
	h.type_text('Other()', ui)
	h.press(imgui.chord(.escape), ui)
	assert !app.edit_has
	assert os.read_file(fx.path) or { panic(err) } == edit_xml
	assert !os.exists(fx.record)
}

// harness is a headless Dear ImGui with the app's keyboard navigation, whose on_item records
// where the Tree drew each item
fn harness(mut app App) &testing.Harness {
	mut h := testing.Harness.new(
		display_size: imgui.vec2(1200, 700)
		window:       false
		config_flags: .nav_enable_keyboard
	)
	app.on_item = fn [mut h] (name string) {
		h.record(name)
	}
	return h
}

fn test_a_click_elsewhere_cancels_the_edit_and_writes_nothing() {
	fx, mut app := edit_fixture('click_away')
	defer {
		os.rmdir_all(fx.dir) or {}
	}
	mut h := harness(mut app)
	defer {
		h.free()
	}
	ui := tree_ui(mut app)
	open_edit(mut app, mut h, ui)
	h.type_text('Other()', ui)
	h.click(h.item('edit line').center(), ui)
	h.frame(ui)
	assert !app.edit_has
	assert os.read_file(fx.path) or { panic(err) } == edit_xml
	assert !os.exists(fx.record)
}

fn test_a_right_click_on_another_value_edits_that_value() {
	fx, mut app := edit_fixture('other_value')
	defer {
		os.rmdir_all(fx.dir) or {}
	}
	mut h := harness(mut app)
	defer {
		h.free()
	}
	ui := tree_ui(mut app)
	open_edit(mut app, mut h, ui)
	h.type_text('Other()', ui)
	h.click(h.item('value ${prio_path}').center(), ui, button: .right)
	h.frame(ui)
	assert app.edit_path == prio_path
	assert app.edit_buf.str() == '3'
	h.type_text('7', ui)
	h.press(imgui.chord(.enter), ui)
	assert !app.edit_err, app.edit_msg
	assert os.read_file(fx.path) or { panic(err) } == edit_xml.replace('<VALUE>3</VALUE>', '<VALUE>7</VALUE>')
	lines := (os.read_file(fx.record) or { panic(err) }).split_into_lines()
	assert lines == [edits_header.trim_right('\n'), '${prio_path} = "7"']
}

// menu_tree_ui is the menu bar's File menu above the Tree, as the app draws them
fn menu_tree_ui(mut app App) testing.UiFn {
	return fn [mut app] (mut h testing.Harness) {
		if imgui.begin_main_menu_bar() {
			open := imgui.begin_menu('File')
			app.item('File')
			if open {
				app.edits_file_menu()
				imgui.end_menu()
			}
			imgui.end_main_menu_bar()
		}
		imgui.set_next_window_pos(imgui.vec2(0, 40))
		imgui.set_next_window_size(imgui.vec2(1200, 660))
		app.tree_panel()
	}
}

// A refused edit is corrected the way its reason says: the edits file is named in the File
// menu, a click away from the field, and the edit is still there to apply
fn test_a_refused_edit_stays_open_until_enter_or_escape() {
	fx, mut app := edit_fixture('refused')
	defer {
		os.rmdir_all(fx.dir) or {}
	}
	mut h := harness(mut app)
	defer {
		h.free()
	}
	ui := menu_tree_ui(mut app)
	set_buf(mut app.edits_buf, '') // no edits file named: refused
	open_edit(mut app, mut h, ui)
	h.type_text('B_Init()', ui)
	h.press(imgui.chord(.enter), ui)
	h.frame(ui)
	assert app.edit_err
	assert app.edit_has
	assert app.edit_msg.contains('File > Record edits to')
	assert os.read_file(fx.path) or { panic(err) } == edit_xml
	// the field has the keyboard again, its text not selected: the next key adds to it
	h.type_text('!', ui)
	assert app.edit_buf.str() == 'B_Init()!'
	// File > Record edits to, the file typed there: the edit stays open, its reason shown
	h.click(h.item('File').center(), ui)
	h.mouse_move(h.item('record edits to').center())
	h.run(3, ui)
	h.click(h.item('record to').center(), ui)
	h.type_text(fx.record, ui)
	assert app.edits_buf.str() == fx.record
	assert app.edit_has
	assert app.edit_err
	assert app.edit_buf.str() == 'B_Init()!'
	// back in the field, Enter applies
	h.click(h.item('edit line').center(), ui) // closes the menu
	assert app.edit_has
	h.click(h.item('edit value').center(), ui)
	h.press(imgui.chord(.enter), ui)
	assert !app.edit_err, app.edit_msg
	assert !app.edit_has
	assert os.read_file(fx.path) or { panic(err) } == edit_xml.replace('A_Init(NULL_PTR)', 'B_Init()!')
}

fn test_escape_cancels_a_refused_edit() {
	fx, mut app := edit_fixture('refused_escape')
	defer {
		os.rmdir_all(fx.dir) or {}
	}
	mut h := harness(mut app)
	defer {
		h.free()
	}
	ui := tree_ui(mut app)
	set_buf(mut app.edits_buf, '')
	open_edit(mut app, mut h, ui)
	h.type_text('B_Init()', ui)
	h.press(imgui.chord(.enter), ui)
	h.frame(ui)
	assert app.edit_err && app.edit_has
	h.press(imgui.chord(.escape), ui)
	assert !app.edit_has
	assert os.read_file(fx.path) or { panic(err) } == edit_xml
}
