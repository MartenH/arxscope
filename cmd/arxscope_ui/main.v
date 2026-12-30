// arxscope_ui — the GUI edition of arxscope: load ARXML, browse identifiable elements by kind, and
// read each one's XML. Dear ImGui through v-imgui (see README). The console edition is
// cmd/arxscope; both use arxml and flatxml.
//
//   arxscope_ui [--connections FILE] [--policy FILE] [--skip-harmless] [--merge-check]
//               [file|dir|@list|glob]...
//
// Loads these at start (otherwise type a path, then Enter). The flags fill in the Problems
// panel: --connections and --skip-harmless mean what they mean to `arxscope ports`, --policy is what
// the merge check goes by, and --merge-check runs one after each load.
//
// As any v-imgui app: VIMGUI_MAX_FRAMES=N stops after N frames, and VIMGUI_SCREENSHOT=x.ppm
// then saves the last one (WSLg cannot capture the GL window). ARXSCOPE_FONT names the font file,
// ARXSCOPE_FONT_SIZE its size in pixels (16).
module main

import arxml
import flatxml
import os
import strings
import time
import imgui

// rows a list shows: the filter narrows the rest (imgui draws every row it is given)
const max_rows = 2000
// XML longer than this is cut: a whole package can be megabytes
const max_xml = 256 * 1024

struct KindRow {
	name  string
	count int
}

struct App {
mut:
	m      arxml.Model = arxml.Model.new()
	loaded bool
	// the next frame loads the path; the frame before it shows that it is loading
	pending      bool
	dark         bool             = true
	path         imgui.TextBuffer = imgui.TextBuffer.new('')
	path_history PathHistory // what the path box was given, for Up and Down
	host         &imgui.App = unsafe { nil }
	status       string     = 'A file or directory of .arxml, @list or a glob (several: separate with ;), then Enter'

	kinds         []KindRow
	kind_filter   imgui.TextBuffer = imgui.TextBuffer.new('')
	kind_rows     []int // indexes into kinds that pass the filter
	selected_kind int = -1

	// every identifiable element of the selected kind, one per path
	refs           []arxml.Ref
	paths          []string
	element_filter imgui.TextBuffer = imgui.TextBuffer.new('')
	element_rows   []int // indexes into refs that pass the filter, at most max_rows
	element_total  int   // how many pass
	selected       int = -1

	title      string
	title_path string // the element the XML panel shows, if one
	xml        string
	xml_lines  int

	// the Problems panel (problems.v); the frame after pending_checks runs the checks
	connections_buf  imgui.TextBuffer = imgui.TextBuffer.new('') // the connections file; kept in ui.cfg
	connections_err  string
	skip_harmless    bool
	pending_checks   bool
	groups           []Group
	problems_note    string = 'Load files to check them.'
	selected_problem string
	// the files loaded, and the merge check of them (mergecheck.v)
	loaded_files  []string
	refs_buf      imgui.TextBuffer = imgui.TextBuffer.new('')
	policy_buf    imgui.TextBuffer = imgui.TextBuffer.new('') // the merge policy file; kept in ui.cfg
	settings      string // the file save_settings writes; '': none
	schema_buf    imgui.TextBuffer = imgui.TextBuffer.new('') // the AUTOSAR schema directory; kept in ui.cfg
	merge_running bool
	merge_done    chan MergeOutcome
	// its progress: the phase the thread last sent, a ticker to redraw, and how long the UI
	// went without a frame (the collector stops every thread while it marks)
	merge_progress    chan string
	merge_stop_tick   chan bool
	merge_phase       string
	merge_clock       time.StopWatch
	merge_last_frame  time.Time
	merge_longest_gap time.Duration
	merge_on_load     bool // --merge-check: start one after each load
	merge_note        string
	merge_group       Group
	has_merge_group   bool
	// every identifiable element once, for Packages and Search (packages.v, search.v)
	all_refs      []arxml.Ref
	all_paths     []string
	all_kinds     []string
	all_layers    []u8      // the layer of each (views.v)
	pkgs          []PkgNode // [0] is the root
	package_count int
	search_buf    imgui.TextBuffer = imgui.TextBuffer.new('')
	// the Files panel (files.v)
	file_rows     []FileRow
	file_shown    []int
	file_filter   imgui.TextBuffer = imgui.TextBuffer.new('')
	file_bytes    i64
	selected_file int = -1
	search_rows   []int
	search_total  int

	// the element shown, Back and Forward, and its links (nav.v)
	backrefs   map[u64][]arxml.Ref
	cur        arxml.Ref
	has_cur    bool
	back       []arxml.Ref
	fwd        []arxml.Ref
	files      []Link
	out_links  []Link
	in_links   []Link
	in_total   int
	same_links []Link
	links_h    f32 = 130 // the links pane above the XML

	// the Compare panel (compare.v)
	cmp_a         arxml.Ref
	cmp_b         arxml.Ref
	has_a         bool
	has_b         bool
	cmp_a_title   string = '(compare A on an element)'
	cmp_b_title   string = '(compare B on an element)'
	cmp_a_text    string
	cmp_b_text    string
	cmp_a_lines   int
	cmp_b_lines   int
	cmp_rows      []DiffRow
	cmp_note      string
	cmp_view      int = 1 // compare_views: Diff, Structure, Texts
	cmp_changes   []arxml.ElementChange
	diff_y        f32 // the diff panes' shared vertical scroll
	diff_seen_a   f32
	diff_seen_b   f32
	cmp_only_diff bool
	cmp_no_uuid   bool             = true
	cmp_no_admin  bool             = true
	cmp_ref_names bool             = true
	cmp_one_sided bool             = true // Structure: also fields only one side has
	cmp_filter    imgui.TextBuffer = imgui.TextBuffer.new('')
	cmp_shapes    map[string]string // Structure: element path -> its TYPE-TREF's C types
	log_lines     []string
	log_text      string

	// views (views.v)
	view         []bool = []bool{len: layer_count, init: true}
	layer_cache  map[u64]u8
	layer_counts []int

	// the Tree panel's filter (tree.v): drawn nodes that match (1) or have a match below (2)
	tree_filter imgui.TextBuffer = imgui.TextBuffer.new('')
	tree_keep   map[u64]u8
	tree_key    string // the element and filter tree_keep was made for
	tree_gen    int    // per filter: fresh node ids, so the nodes to a match open
	// per reference target: the one-line summary the Tree shows next to the reference
	tree_summary map[u64]string
	// value edits (edit.v): the open edit, its result, the edits file it is recorded in
	edit_has   bool
	edit_focus bool // the field takes the keyboard on the next frame
	edit_fresh bool // not yet active: its text is selected when it is
	edit_row   arxml.Ref
	edit_path  string
	edit_buf   imgui.TextBuffer = imgui.TextBuffer.new('')
	edit_msg   string
	edit_err   bool
	edits_buf  imgui.TextBuffer = imgui.TextBuffer.new('')
	reselect   string // after a reload: the element to show again
	// set by tests (imgui.testing): told the name of an item just drawn, to find it on screen
	on_item fn (name string) = unsafe { nil }

	font_scale f32 = 1.0
	lines      []flatxml.LineIndex // per document, for pos
}

// font sizes the View menu offers, as scales of the loaded 16 px font
const font_sizes = [['Small', '0.8'], ['Medium', '0.9'], ['Normal', '1.0'], ['Large', '1.15'],
	['Larger (125% displays)', '1.25'], ['Largest', '1.5']]

// settings_file keeps what the View menu sets (imgui.ini keeps the layout)
fn settings_file() string {
	return os.join_path(os.config_dir() or { os.home_dir() }, 'arxscope', 'ui.cfg')
}

// load_settings reads app.settings; a setting it lacks keeps its value.
fn (mut app App) load_settings() {
	text := os.read_file(app.settings) or { return }
	for line in text.split_into_lines() {
		k, v := line.split_once('=') or { continue }
		match k.trim_space() {
			'font_scale' { app.font_scale = v.trim_space().f32() }
			'dark' { app.dark = v.trim_space() == 'true' }
			'schema_dir' {
				// saved empty: not chosen here, so arxmodel's setting stays
				if v.trim_space() != '' {
					set_buf(mut app.schema_buf, v.trim_space())
				}
			}
			'connections' { set_buf(mut app.connections_buf, v.trim_space()) }
			'policy' { set_buf(mut app.policy_buf, v.trim_space()) }
			'resolve_against' { set_buf(mut app.refs_buf, v.trim_space()) }
			'edits_file' { set_buf(mut app.edits_buf, v.trim_space()) }
			else {}
		}
	}
	if app.font_scale < 0.5 || app.font_scale > 2 {
		app.font_scale = 1.0
	}
}

// save_settings writes app.settings; with none (the tests) nothing is kept. The schema directory
// is kept only when it is not arxmodel's setting, so a change of that still counts.
fn (app &App) save_settings() {
	if app.settings == '' {
		return
	}
	schema_dir := app.schema_buf.str().trim_space()
	own_schema := if schema_dir == default_schema_dir() { '' } else { schema_dir }
	os.mkdir_all(os.dir(app.settings)) or { return }
	os.write_file(app.settings, 'font_scale=${app.font_scale}\ndark=${app.dark}\nschema_dir=${own_schema}\nconnections=${app.connections_buf.str().trim_space()}\npolicy=${app.policy_buf.str().trim_space()}\nresolve_against=${app.refs_buf.str().trim_space()}\nedits_file=${app.edits_buf.str().trim_space()}\n') or {}
}

fn main() {
	if os.args.len > 1 && os.args[1] == worker_flag {
		merge_worker(os.args[2..]) // no window: merge, write the findings, exit
	}
	mut app := &App{
		settings: settings_file()
	}
	set_buf(mut app.schema_buf, default_schema_dir())
	mut inputs := []string{}
	mut connections, mut policy := '', ''
	mut k := 1
	for k < os.args.len {
		arg := os.args[k]
		k++
		match arg {
			'--connections', '--policy' {
				if k == os.args.len {
					eprintln('arxscope_ui: ${arg} takes a file')
					exit(2)
				}
				if arg == '--policy' {
					policy = os.args[k]
				} else {
					connections = os.args[k]
				}
				k++
			}
			'--skip-harmless' {
				app.skip_harmless = true
			}
			'--merge-check' {
				app.merge_on_load = true
			}
			else {
				inputs << arg
			}
		}
	}
	if inputs.len > 0 {
		app.set_path(inputs.join('; '))
		app.pending = true
	}
	mut host := imgui.App.new(
		title:       'arxscope'
		width:       1600
		height:      950
		docking:     true
		font_path:   ui_font()
		font_size:   ui_font_size()
		mono_family: ''
		ini_path:    'imgui.ini'
	) or {
		eprintln('arxscope_ui: ${err.msg()}')
		exit(1)
	}
	app.host = host
	app.load_settings()
	// the command line wins over what ui.cfg keeps
	if connections != '' {
		set_buf(mut app.connections_buf, connections)
	}
	if policy != '' {
		set_buf(mut app.policy_buf, policy)
	}
	imgui.style().FontScaleMain = app.font_scale
	style_sizes(host.scale)
	apply_theme(app.dark)
	for host.begin_frame() {
		host_begin()
		app.frame_style_push()
		app.menu()
		app.toolbar()
		imgui.dock_space(dock_id())
		dock_layout()
		app.kinds_panel()
		app.packages_panel()
		app.search_panel()
		app.files_panel()
		app.elements_panel()
		app.xml_panel()
		app.compare_panel()
		app.tree_panel()
		app.log_panel()
		app.problems_panel() // after Log: a fresh layout shows the tab drawn last
		frame_style_pop()
		host_end()
		host.end_frame()
		app.poll_merge_check()
		if app.pending {
			app.pending = false
			app.load()
			imgui.wake()
		} else if app.pending_checks {
			app.pending_checks = false
			app.run_checks()
			if app.merge_on_load {
				app.start_merge_check() // after the checks, as a click on Merge check would be
			}
			imgui.wake()
		}
	}
	host.shutdown()
}

// ui_font is the UI's font file: ARXSCOPE_FONT if set, else the first system monospace found,
// so counts and XML line up ('': Dear ImGui's own font)
fn ui_font() string {
	mut candidates := []string{}
	env := os.getenv('ARXSCOPE_FONT')
	if env != '' {
		candidates << env
	}
	candidates << [
		// DejaVu first: hinted, so its strokes land on whole pixels; the variable Ubuntu and Noto
		// monospaces render thin and grey at UI sizes
		'/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
		'/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf',
		'C:/Windows/Fonts/consola.ttf',
	]
	for f in candidates {
		if os.exists(f) {
			return f
		}
	}
	return ''
}

fn ui_font_size() f32 {
	sz := os.getenv('ARXSCOPE_FONT_SIZE').int()
	return if sz > 0 { f32(sz) } else { f32(16) }
}

// dock_layout is Kinds | Elements | XML above Problems, the first time (imgui.ini keeps what
// the user makes of it; View > Reset layout comes back here)
fn dock_layout() {
	root := dock_root()
	if root == 0 {
		return
	}
	bottom, top := dock_split(root, .down, 0.32)
	left, rest := dock_split(top, .left, 0.22)
	right, middle := dock_split(rest, .right, 0.58)
	dock_window('Kinds', left)
	dock_window('Packages', left)
	dock_window('Search', left)
	dock_window('Files', left)
	dock_window('Elements', middle)
	dock_window('XML', right)
	dock_window('Compare', right)
	dock_window('Tree', right)
	dock_window('Problems', bottom)
	dock_window('Log', bottom)
	dock_finish(root)
}

fn (mut app App) set_path(s string) {
	set_buf(mut app.path, s)
}

// set_buf puts s in a text field's buffer.
fn set_buf(mut buf imgui.TextBuffer, s string) {
	buf.set(s)
}

fn (mut app App) menu() {
	if !menu_bar_begin() {
		return
	}
	if imgui.begin_menu('File') {
		if imgui.menu_item('Load') && !app.pending {
			app.start_load()
		}
		app.edits_file_menu()
		imgui.separator()
		if imgui.menu_item('Quit') {
			app.host.close()
		}
		imgui.end_menu()
	}
	if imgui.begin_menu('View') {
		// menu_item_check returns the item's state, not a click: act when it changes
		if menu_check('Dark theme', app.dark) != app.dark {
			app.dark = !app.dark
			apply_theme(app.dark)
			app.save_settings()
		}
		if imgui.begin_menu('Font size') {
			for fs in font_sizes {
				scale := fs[1].f32()
				on := app.font_scale == scale
				if menu_check(fs[0], on) && !on {
					app.font_scale = scale
					imgui.style().FontScaleMain = scale
					app.save_settings()
				}
			}
			imgui.end_menu()
		}
		if imgui.menu_item('Reset layout') {
			dock_reset()
		}
		imgui.end_menu()
	}
	menu_bar_end()
}

fn (mut app App) start_checks() {
	app.pending_checks = true
	app.problems_note = 'Checking ...'
	imgui.wake()
}

fn (mut app App) start_load() {
	app.pending = true
	app.status = 'Loading ...'
	imgui.wake()
}

// toolbar is the path box, Load and the status line, between the menu bar and the panels
fn (mut app App) toolbar() {
	indent_y(6)
	indent_x(8)
	imgui.set_next_item_width(imgui.content_region_avail().x - 90)
	// Enter loads, and Up/Down recall earlier paths
	enter := path_input('##path', mut app.path, mut app.path_history)
	imgui.same_line()
	if (app.primary_button('Load') || enter) && !app.pending {
		app.start_load()
	}
	indent_x(8)
	imgui.text_disabled(app.status)
	if app.loaded {
		app.view_bar()
	}
	indent_y(4)
}

fn (mut app App) load() {
	inputs := app.path.str().split(';').map(it.trim_space()).filter(it.len > 0)
	if inputs.len == 0 {
		app.status = 'No path.'
		return
	}
	mut sw := time.new_stopwatch()
	files := input_files(inputs) or {
		app.status = err.msg()
		return
	}
	if files.len == 0 {
		app.status = 'No .arxml files in ${inputs.join(', ')}.'
		return
	}
	app.log('load: ${files.len} files from ${inputs.join('; ')}')
	mut step := time.new_stopwatch()
	docs := arxml.parse_files(files, arxml.LoadOptions{}) or {
		app.status = err.msg()
		app.log('load failed: ${err.msg()}')
		return
	}
	app.log('parsed ${files.len} files: ${step.elapsed().milliseconds()} ms')
	step.restart()
	if app.loaded {
		app.m.free()
	}
	app.m = arxml.Model.new()
	app.tree_key = ''
	app.tree_summary = map[u64]string{}
	app.edit_has = false // its value is a node of the model just freed
	mut bytes := i64(0)
	for d in docs {
		app.m.add(d)
		bytes += d.src_len
	}
	app.log('path index (${app.m.identifiable_count()} paths, ${f64(bytes) / (1024 * 1024):.1f} MB): ${step.elapsed().milliseconds()} ms')
	app.loaded = true
	app.loaded_files = files
	app.groups = []
	app.has_merge_group = false
	app.merge_note = ''
	app.selected_problem = ''
	app.timed('line index', fn (mut app App) {
		app.lines = app.m.docs.map(it.line_index())
	})
	app.timed('element index, layers and packages', fn (mut app App) {
		app.build_index()
	})
	app.timed('files', fn (mut app App) {
		app.selected_file = -1
		app.build_files()
	})
	app.timed('kinds', fn (mut app App) {
		app.count_kinds()
	})
	app.timed('reference index', fn (mut app App) {
		app.build_backrefs()
	})
	app.back = []
	app.fwd = []
	app.clear_links()
	app.has_a = false
	app.has_b = false
	app.refresh_compare()
	app.search()
	app.select_kind(-1)
	if app.reselect != '' {
		if r := app.m.find(app.reselect) {
			app.go_to(r)
		}
		app.reselect = ''
	}
	app.start_checks()
	app.status = '${files.len} files, ${f64(bytes) / (1024 * 1024):.1f} MB, ${app.m.identifiable_count()} identifiable elements of ${app.kinds.len} kinds; loaded in ${sw.elapsed().milliseconds()} ms'
	app.log('loaded: ${sw.elapsed().milliseconds()} ms in all')
}

// input_files is what the shell and the CLI would make of inputs: `~` is home, `@list` the paths
// in that file (one per line, as given), and a path with `*`, `?`
// or `[` a glob whose matches are .arxml files and directories; directories are expanded into
// the .arxml files below them.
fn input_files(inputs []string) ![]string {
	mut out := []string{}
	for input in inputs {
		p := os.expand_tilde_to_home(input)
		if p.starts_with('@') {
			lines := os.read_lines(os.expand_tilde_to_home(p[1..]))!
			out << lines.map(it.trim_space()).filter(it.len > 0)
		} else if p.contains_any('*?[') {
			matches := os.glob(p)!.filter(os.is_dir(it) || it.ends_with('.arxml'))
			if matches.len == 0 {
				return error('${input}: matches nothing')
			}
			out << arxml.find_files(matches, arxml.LoadOptions{})
		} else {
			out << arxml.find_files([p], arxml.LoadOptions{})
		}
	}
	return out
}

// count_kinds counts the identifiable elements in view by kind (one per path)
fn (mut app App) count_kinds() {
	mut count := map[string]int{}
	for k, kind in app.all_kinds {
		if app.in_view(app.all_layers[k]) {
			count[kind]++
		}
	}
	mut names := count.keys()
	names.sort_with_compare(fn [count] (a &string, b &string) int {
		if count[*a] != count[*b] {
			return count[*b] - count[*a]
		}
		return compare_strings(a, b)
	})
	app.kinds = names.map(KindRow{
		name:  it
		count: count[it]
	})
	app.filter_kinds()
}

fn (mut app App) filter_kinds() {
	f := app.kind_filter.str().trim_space().to_upper()
	app.kind_rows = []
	for k, row in app.kinds {
		if f.len == 0 || row.name.contains(f) {
			app.kind_rows << k
		}
	}
}

fn (mut app App) select_kind(k int) {
	app.selected_kind = k
	app.selected = -1
	app.title = ''
	app.title_path = ''
	app.xml = ''
	app.clear_links()
	app.refs = []
	app.paths = []
	if k >= 0 && k < app.kinds.len {
		for r in app.m.elements(app.kinds[k].name) {
			// one row per path: the later fragments of a split element are shown with the first
			if app.m.is_identifiable(r) && !app.m.is_later_fragment(r) && app.in_view(app.layer_of(r)) {
				app.refs << r
				app.paths << app.m.path(r)
			}
		}
	}
	app.filter_elements()
}

fn (mut app App) filter_elements() {
	f := app.element_filter.str().trim_space().to_lower()
	app.element_rows = []
	app.element_total = 0
	for k, p in app.paths {
		if f.len == 0 || p.to_lower().contains(f) {
			app.element_total++
			if app.element_rows.len < max_rows {
				app.element_rows << k
			}
		}
	}
}

fn (mut app App) select_element(k int) {
	app.selected = k
	app.go_to(app.refs[k])
}

// xml_of is r as XML, after its position: every fragment of an identifiable element; for
// anything else (a reference, say) the element around it, when that is small, and the path of
// the identifiable element it is in.
fn (app &App) xml_of(r arxml.Ref) string {
	m := &app.m
	mut sb := strings.new_builder(4096)
	if m.is_identifiable(r) {
		frags := m.fragments_of(r)
		for i, f in frags {
			of := if frags.len > 1 { ' (fragment ${i + 1} of ${frags.len})' } else { '' }
			sb.writeln('<!-- ${app.pos(f)}${of} -->')
			arxml.write_xml(m.doc(f), f.node, mut sb, 0)
			if sb.len > max_xml {
				break
			}
		}
		return sb.str()
	}
	d := m.doc(r)
	p := d.parent[r.node]
	around := if p > 1 && !m.is_identifiable(arxml.Ref{ doc: r.doc, node: p })
		&& d.end[p] - p < 200 {
		p
	} else {
		r.node
	}
	sb.writeln('<!-- in ${owner(m, r)} -->')
	sb.writeln('<!-- ${app.pos(r)} -->')
	arxml.write_xml(d, around, mut sb, 0)
	return sb.str()
}

// pos is `file:line:col` of r, from the line index (Model.pos counts lines from the file's start)
fn (app &App) pos(r arxml.Ref) string {
	d := app.m.doc(r)
	if int(r.doc) >= app.lines.len {
		return d.pos(r.node)
	}
	line, col := app.lines[r.doc].line_col(d.src_off[r.node])
	return '${d.path}:${line}:${col}'
}

fn (mut app App) set_xml(s string) {
	app.xml = if s.len > max_xml {
		s[..max_xml] + '\n... (cut at ${max_xml / 1024} KB; `arxscope get` prints all of it)'
	} else {
		s
	}
	app.xml_lines = app.xml.count('\n') + 1
}

fn (mut app App) kinds_panel() {
	if imgui.begin('Kinds') {
		imgui.set_next_item_width(-1)
		if imgui.input_text('##kind_filter', mut app.kind_filter) {
			app.filter_kinds()
		}
		imgui.text_disabled('${app.kind_rows.len} of ${app.kinds.len} kinds')
		child_fill('kinds')
		for k in app.kind_rows {
			row := app.kinds[k]
			if imgui.selectable('${row.count:7}  ${row.name}##k${k}',
				selected: k == app.selected_kind
			) {
				app.select_kind(k)
			}
		}
		child_end()
	}
	imgui.end()
}

fn (mut app App) elements_panel() {
	if imgui.begin('Elements') {
		imgui.set_next_item_width(-1)
		if imgui.input_text('##element_filter', mut app.element_filter) {
			app.filter_elements()
		}
		if app.selected_kind < 0 {
			imgui.text_disabled('Select a kind.')
		} else {
			kind := app.kinds[app.selected_kind].name
			imgui.text_disabled(if app.element_rows.len < app.element_total {
				'${app.element_rows.len} of ${app.element_total} ${kind}; filter to see the rest'
			} else {
				'${app.element_total} ${kind}'
			})
		}
		child_fill('elements')
		for k in app.element_rows {
			if imgui.selectable('${app.paths[k]}##e${k}', selected: k == app.selected) {
				app.select_element(k)
			}
			imgui.set_item_tooltip(app.paths[k])
		}
		child_end()
	}
	imgui.end()
}

fn (mut app App) xml_panel() {
	if imgui.begin('XML') {
		app.xml_header()
		child_fill('xml')
		if app.xml.len > 0 {
			console_text('##xml', app.xml, app.xml_lines)
		}
		child_end()
	}
	imgui.end()
}
