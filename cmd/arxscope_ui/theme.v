// The look: GitHub's colours (Primer, dark and light) over Dear ImGui's own theme, with roomier
// sizes, and a few accents where colour says something (primary buttons green, errors red,
// warnings amber, counts blue).
module main

import imgui

// Palette is one of Primer's: what the slots are made of, and the accents.
struct Palette {
	canvas     u32 // the page
	inset      u32 // the darkest: menu bar, tab strips, inputs
	subtle     u32 // raised: popups, table headers
	border     u32
	muted_line u32 // lighter lines: table rows, scrollbar track
	fg         u32
	fg_muted   u32
	accent     u32 // links, checks, focus
	accent_em  u32 // selected things
	success    u32 // primary buttons
	success_hi u32
	danger     u32
	attention  u32
	done       u32 // purple
	btn        u32
	btn_hover  u32
	tab_line   u32 // the selected tab's underline: GitHub's orange
	frame_line u32 // the outline of inputs and buttons
}

const github_dark = Palette{
	canvas:     0x0d1117
	inset:      0x010409
	subtle:     0x161b22
	border:     0x30363d
	muted_line: 0x21262d
	fg:         0xe6edf3
	fg_muted:   0x848d97
	accent:     0x4493f8
	accent_em:  0x1f6feb
	success:    0x238636
	success_hi: 0x2ea043
	danger:     0xf85149
	attention:  0xd29922
	done:       0xab7df8
	btn:        0x21262d
	btn_hover:  0x30363d
	tab_line:   0xf78166
	frame_line: 0x3d444d
}

const github_light = Palette{
	canvas:     0xffffff
	inset:      0xf6f8fa
	subtle:     0xf6f8fa
	border:     0xd0d7de
	muted_line: 0xeaeef2
	fg:         0x1f2328
	fg_muted:   0x656d76
	accent:     0x0969da
	accent_em:  0x0969da
	success:    0x1f883d
	success_hi: 0x1a7f37
	danger:     0xd1242f
	attention:  0x9a6700
	done:       0x8250df
	btn:        0xf6f8fa
	btn_hover:  0xeef1f4
	tab_line:   0xfd8c73
	frame_line: 0xd1d9e0
}

fn palette(dark bool) Palette {
	return if dark { github_dark } else { github_light }
}

fn set_col(c imgui.Col, rgb u32, alpha f32) {
	mut st := imgui.style()
	st.Colors[int(c)] = C.ImVec4_c{
		x: f32((rgb >> 16) & 0xff) / 255
		y: f32((rgb >> 8) & 0xff) / 255
		z: f32(rgb & 0xff) / 255
		w: alpha
	}
}

// style_sizes loosens Dear ImGui's tight defaults for a desktop app, at the monitor's scale
fn style_sizes(scale f32) {
	mut st := imgui.style()
	st.WindowPadding = imgui.vec2(10 * scale, 8 * scale).c()
	st.FramePadding = imgui.vec2(10 * scale, 7 * scale).c()
	st.ItemSpacing = imgui.vec2(10 * scale, 8 * scale).c()
	st.ItemInnerSpacing = imgui.vec2(8 * scale, 6 * scale).c()
	st.CellPadding = imgui.vec2(8 * scale, 4 * scale).c()
	st.IndentSpacing = 20 * scale
	st.ScrollbarSize = 14 * scale
	st.GrabMinSize = 12 * scale
	st.WindowRounding = 5 * scale
	st.FrameRounding = 4 * scale
	st.PopupRounding = 4 * scale
	st.TabRounding = 4 * scale
	st.GrabRounding = 3 * scale
	st.ScrollbarRounding = 4 * scale
	st.WindowBorderSize = 1
	st.FrameBorderSize = 0
}

// apply_theme is Dear ImGui's dark or light colours with GitHub's over them
fn apply_theme(dark bool) {
	if dark {
		imgui.style_colors_dark()
	} else {
		imgui.style_colors_light()
	}
	p := palette(dark)
	set_col(.text, p.fg, 1)
	set_col(.text_disabled, p.fg_muted, 1)
	set_col(.window_bg, p.canvas, 1)
	set_col(.child_bg, 0, 0)
	set_col(.popup_bg, p.subtle, 1)
	set_col(.border, p.border, 1)
	set_col(.border_shadow, 0, 0)
	set_col(.frame_bg, p.inset, 1)
	set_col(.frame_bg_hovered, p.subtle, 1)
	set_col(.frame_bg_active, p.subtle, 1)
	set_col(.title_bg, p.inset, 1)
	set_col(.title_bg_active, p.subtle, 1)
	set_col(.title_bg_collapsed, p.inset, 1)
	set_col(.menu_bar_bg, p.inset, 1)
	set_col(.scrollbar_bg, 0, 0)
	set_col(.scrollbar_grab, p.border, 1)
	set_col(.scrollbar_grab_hovered, p.fg_muted, 0.6)
	set_col(.scrollbar_grab_active, p.fg_muted, 0.9)
	set_col(.check_mark, 0xffffff, 1)
	set_col(.checkbox_selected_bg, p.accent_em, 1)
	set_col(.slider_grab, p.accent, 1)
	set_col(.slider_grab_active, p.accent_em, 1)
	set_col(.button, p.btn, 1)
	set_col(.button_hovered, p.btn_hover, 1)
	// also what toggle_button draws an "on" button in (the View bar): GitHub's selected blue
	set_col(.button_active, p.accent_em, 0.55)
	set_col(.header, p.accent_em, 0.28)
	set_col(.header_hovered, p.fg_muted, 0.14)
	set_col(.header_active, p.accent_em, 0.4)
	set_col(.separator, p.border, 1)
	set_col(.separator_hovered, p.accent, 1)
	set_col(.separator_active, p.accent, 1)
	set_col(.resize_grip, 0, 0)
	set_col(.resize_grip_hovered, p.accent, 0.6)
	set_col(.resize_grip_active, p.accent, 1)
	set_col(.input_text_cursor, p.fg, 1)
	set_col(.tab_hovered, p.subtle, 1)
	set_col(.tab, p.inset, 1)
	set_col(.tab_selected, p.canvas, 1)
	set_col(.tab_selected_overline, p.tab_line, 1)
	set_col(.tab_dimmed, p.inset, 1)
	set_col(.tab_dimmed_selected, p.canvas, 1)
	set_col(.tab_dimmed_selected_overline, p.tab_line, 0.35)
	set_col(.docking_preview, p.accent, 0.35)
	set_col(.docking_empty_bg, p.inset, 1)
	set_col(.plot_lines, p.accent, 1)
	set_col(.plot_lines_hovered, p.tab_line, 1)
	set_col(.plot_histogram, p.success_hi, 1)
	set_col(.plot_histogram_hovered, p.success, 1)
	set_col(.table_header_bg, p.subtle, 1)
	set_col(.table_border_strong, p.border, 1)
	set_col(.table_border_light, p.muted_line, 1)
	set_col(.table_row_bg, 0, 0)
	set_col(.table_row_bg_alt, p.fg_muted, 0.05)
	set_col(.text_link, p.accent, 1)
	set_col(.text_selected_bg, p.accent_em, 0.4)
	set_col(.tree_lines, p.border, 1)
	set_col(.drag_drop_target, p.accent, 1)
	set_col(.nav_cursor, p.accent, 1)
	set_col(.modal_window_dim_bg, 0x010409, 0.6)
}

// frame_style_push outlines every frame, as GitHub outlines its inputs and buttons: a text box
// on the page would otherwise be a dark patch on a dark page. The style has no frame border,
// so it is pushed for each frame (frame_style_pop before the frame ends), with the outline
// colour (Border) a step lighter than the panel lines.
fn (app &App) frame_style_push() {
	imgui.push_style_var(.frame_border_size, 1)
	imgui.push_style_color_u32(.border, abgr(palette(app.dark).frame_line))
}

fn frame_style_pop() {
	imgui.pop_style_color()
	imgui.pop_style_var()
}

// abgr is 0xRRGGBB as an ImU32 (0xAABBGGRR), opaque.
fn abgr(rgb u32) u32 {
	return 0xff000000 | (rgb & 0xff) << 16 | (rgb & 0xff00) | (rgb >> 16) & 0xff
}

// primary_button is a button in the palette's green, as GitHub's main action on a page.
fn (app &App) primary_button(label string) bool {
	p := palette(app.dark)
	imgui.push_style_color_u32(.button, abgr(p.success))
	imgui.push_style_color_u32(.button_hovered, abgr(p.success_hi))
	imgui.push_style_color_u32(.button_active, abgr(p.success))
	imgui.push_style_color_u32(.text, abgr(0xffffff))
	clicked := imgui.button(label)
	imgui.pop_style_color(count: 4)
	return clicked
}

// Tone is what a text's colour says.
enum Tone {
	plain
	accent
	danger
	attention
	success
	done
	muted
}

fn (app &App) tone(t Tone) u32 {
	p := palette(app.dark)
	return match t {
		.plain { p.fg }
		.accent { p.accent }
		.danger { p.danger }
		.attention { p.attention }
		.success { p.success_hi }
		.done { p.done }
		.muted { p.fg_muted }
	}
}

// push_tone colours the text of what is drawn until pop_tone.
fn (app &App) push_tone(t Tone) {
	imgui.push_style_color_u32(.text, abgr(app.tone(t)))
}

fn pop_tone() {
	imgui.pop_style_color()
}

// text_tone is a line of text in a tone.
fn (app &App) text_tone(t Tone, s string) {
	c := app.tone(t)
	text_rgb(u8(c >> 16), u8(c >> 8), u8(c), s)
}
