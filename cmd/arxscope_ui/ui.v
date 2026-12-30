// What arxscope_ui draws in several places, over v-imgui (Dear ImGui): the window that holds the
// menu bar, the toolbar and the dock space; the default dock layout; dim and coloured text;
// child panes; read-only text the mouse can select; the path box with its history; a toggle
// button and a splitter. Everything else calls imgui directly.
module main

import imgui

// the menu bar's vertical padding: a taller bar, easier to hit (the toolbar sits below it)
const menu_pad_y = f32(16)

// host_begin opens the window that covers the work area and holds the menu bar, the toolbar
// and the dock space; host_end closes it
fn host_begin() {
	vp := C.igGetMainViewport()
	imgui.set_next_window_pos(vp.work_pos())
	imgui.set_next_window_size(vp.work_size())
	imgui.set_next_window_viewport(vp.ID)
	imgui.push_style_var(.window_rounding, 0)
	imgui.push_style_var(.window_border_size, 0)
	imgui.push_style_var_vec2(.window_padding, imgui.vec2(0, 0))
	// the menu bar's height is FontSize + 2 * FramePadding.y, fixed when the window begins
	imgui.push_style_var_vec2(.frame_padding, imgui.vec2(imgui.style().FramePadding.x, menu_pad_y))
	imgui.begin('##host',
		flags: .menu_bar | .no_docking | .no_title_bar | .no_collapse | .no_resize | .no_move | .no_bring_to_front_on_focus | .no_nav_focus
	)
	imgui.pop_style_var(count: 4)
}

fn host_end() {
	imgui.end()
}

// menu_bar_begin is the host's menu bar, its items as tall as the bar
fn menu_bar_begin() bool {
	imgui.push_style_var_vec2(.frame_padding, imgui.vec2(imgui.style().FramePadding.x, menu_pad_y))
	if imgui.begin_menu_bar() {
		return true
	}
	imgui.pop_style_var()
	return false
}

fn menu_bar_end() {
	imgui.end_menu_bar()
	imgui.pop_style_var()
}

// menu_check is a menu item with a check mark; the state after this frame's click
fn menu_check(label string, on bool) bool {
	mut b := on
	imgui.menu_item_toggle(label, &b)
	return b
}

// dock_id is the dock space's id: the panels dock into it
fn dock_id() u32 {
	return imgui.get_id('##dockspace')
}

// dock_root clears the dock space for a layout and returns its id; 0 when it already has a
// layout (imgui.ini keeps what the user made of it)
fn dock_root() u32 {
	id := dock_id()
	node := C.igDockBuilderGetNode(id)
	if node != unsafe { nil } && C.ImGuiDockNode_IsSplitNode(node) {
		return 0
	}
	C.igDockBuilderRemoveNode(id)
	C.igDockBuilderAddNode(id, .dock_space)
	C.igDockBuilderSetNodeSize(id, C.igGetMainViewport().work_size().c())
	return id
}

// dock_split splits node: the part on side dir gets ratio of it; (that part, the rest)
fn dock_split(node u32, dir imgui.Dir, ratio f32) (u32, u32) {
	mut rest := u32(0)
	part := C.igDockBuilderSplitNode(node, dir, ratio, unsafe { nil }, &rest)
	return part, rest
}

fn dock_window(name string, node u32) {
	C.igDockBuilderDockWindow(&char(name.str), node)
}

fn dock_finish(root u32) {
	C.igDockBuilderFinish(root)
}

// dock_reset drops the layout; the next frame builds the default one again
fn dock_reset() {
	C.igDockBuilderRemoveNode(dock_id())
}

// text_rgb is a line of text in an 0-255 colour
fn text_rgb(r u8, g u8, b u8, s string) {
	imgui.text_colored(imgui.vec4(f32(r) / 255, f32(g) / 255, f32(b) / 255, 1), s)
}

// child_fill is a borderless pane filling the rest of the window; child_end closes it
fn child_fill(id string) {
	imgui.begin_child(id)
}

// child_wh is a bordered pane of w x h (0: the rest on that axis)
fn child_wh(id string, w f32, h f32) {
	imgui.begin_child(id, size: imgui.vec2(w, h), child_flags: .borders)
}

// child_begin is a bordered pane of the full width and h high (0: the rest)
fn child_begin(id string, h f32) {
	imgui.begin_child(id, size: imgui.vec2(0, h), child_flags: .borders)
}

// child_hscroll is a bordered pane of w x h that scrolls sideways too
fn child_hscroll(id string, w f32, h f32) {
	imgui.begin_child(id,
		size:         imgui.vec2(w, h)
		child_flags:  .borders
		window_flags: .horizontal_scrollbar
	)
}

fn child_end() {
	imgui.end_child()
}

// scroll_table is a bordered table that scrolls both ways, its columns resizable and of fixed
// width (content wider than the pane gets a scrollbar instead of being cut)
fn scroll_table(id string, cols int) bool {
	return imgui.begin_table(id, cols,
		flags: imgui.table_flags_borders | .scroll_x | .scroll_y | .resizable
	)
}

// fixed_column is a table column w pixels wide (w <= 0: stretched)
fn fixed_column(name string, w f32) {
	if w > 0 {
		imgui.table_setup_column(name, flags: .width_fixed, width: w)
	} else {
		imgui.table_setup_column(name, flags: .width_stretch)
	}
}

// console_text is read-only text the mouse can select and copy, nlines high, without a frame:
// the pane it is in does the scrolling
fn console_text(id string, text string, nlines int) {
	imgui.push_style_color(.frame_bg, imgui.vec4(0, 0, 0, 0))
	h := imgui.text_line_height() * f32(nlines + 1) + imgui.style().FramePadding.y * 2
	mut buf := imgui.TextBuffer.new(text)
	imgui.input_text_multiline(id, mut buf, flags: .read_only, size: imgui.vec2(-1, h))
	imgui.pop_style_color()
}

// PathHistory is what the path box was given, for Up and Down
struct PathHistory {
mut:
	lines []string
	pos   int = -1 // -1: a new line; else the line shown
}

// path_input is the path box: Enter returns true (and keeps the box focused), Up and Down
// recall what was entered before
fn path_input(label string, mut buf imgui.TextBuffer, mut h PathHistory) bool {
	recall := fn [mut h] (mut data C.ImGuiInputTextCallbackData) i32 {
		if !data.EventFlag.has(.callback_history) || h.lines.len == 0 {
			return 0
		}
		prev := h.pos
		if data.EventKey == .up_arrow {
			if h.pos == -1 {
				h.pos = h.lines.len - 1
			} else if h.pos > 0 {
				h.pos--
			}
		} else if data.EventKey == .down_arrow && h.pos != -1 {
			h.pos++
			if h.pos >= h.lines.len {
				h.pos = -1
			}
		}
		if prev != h.pos {
			data.delete_chars(0, int(data.BufTextLen))
			data.insert_chars(0, if h.pos == -1 { '' } else { h.lines[h.pos] })
		}
		return 0
	}
	enter := imgui.input_text(label, mut buf,
		flags:    .enter_returns_true | .callback_history
		callback: recall
	)
	if enter {
		s := buf.str()
		if s != '' && (h.lines.len == 0 || h.lines.last() != s) {
			h.lines << s
		}
		h.pos = -1
		imgui.set_keyboard_focus_here(offset: -1)
	}
	return enter
}

// toggle_button is a button drawn in the active colour while on (w 0: as wide as its label)
fn toggle_button(label string, on bool, w f32) bool {
	if on {
		imgui.push_style_color(.button, imgui.style_color(.button_active))
	}
	clicked := imgui.button(label, size: imgui.vec2(w, 0))
	if on {
		imgui.pop_style_color()
	}
	return clicked
}

// checkbox_state is a checkbox; its state after this frame's click. Its box is the frame
// height, which the roomy padding makes chunky, so its vertical padding is cut for it.
fn checkbox_state(label string, on bool) bool {
	mut b := on
	pad := imgui.style().FramePadding
	imgui.push_style_var_vec2(.frame_padding, imgui.vec2(pad.x, pad.y * 0.4))
	imgui.checkbox(label, &b)
	imgui.pop_style_var()
	return b
}

// combo_index is a drop-down of items; the index chosen (current when none was)
fn combo_index(label string, items []string, current int) int {
	mut sel := current
	preview := if current >= 0 && current < items.len { items[current] } else { '' }
	if imgui.begin_combo(label, preview) {
		for i, it in items {
			if imgui.selectable(it, selected: i == current) {
				sel = i
			}
			if i == current {
				imgui.set_item_default_focus()
			}
		}
		imgui.end_combo()
	}
	return sel
}

// indent_x moves the cursor right by w on its line; indent_y down by h
fn indent_x(w f32) {
	imgui.set_cursor_pos_x(imgui.cursor_pos_x() + w)
}

fn indent_y(h f32) {
	imgui.set_cursor_pos_y(imgui.cursor_pos_y() + h)
}

// splitter_h is a divider to drag between two stacked panes: the new height of the pane above
// it, kept within [min_h, max_h] (max_h is raised to min_h: neither pane is squeezed out)
fn splitter_h(id string, h f32, min_h f32, max_h f32) f32 {
	hi := if max_h < min_h { min_h } else { max_h }
	imgui.push_style_color(.button, imgui.vec4(0, 0, 0, 0))
	imgui.push_style_color(.button_hovered, imgui.style_color(.separator_hovered))
	imgui.push_style_color(.button_active, imgui.style_color(.separator_active))
	mut span := imgui.content_region_avail().x
	if span < 1 {
		span = 1
	}
	imgui.button(id, size: imgui.vec2(span, 6))
	imgui.pop_style_color(count: 3)
	if imgui.is_item_hovered() || imgui.is_item_active() {
		imgui.set_mouse_cursor(.resize_ns)
	}
	mut pos := h
	if imgui.is_item_active() {
		pos += imgui.io().MouseDelta.y
	}
	if pos < min_h {
		pos = min_h
	}
	if pos > hi {
		pos = hi
	}
	return pos
}
