// Views: the loaded model is one model (references resolve across all of it), and a view
// chooses which layers of it the panels show: the BSW configuration, the module definitions,
// the software components, the ECU extract, communication, diagnostics. An element's layer is
// that of its top-level element (the one directly in a package), by kind, so a port is in its
// component's layer and a container in its module configuration's. Kinds, Elements, Packages,
// Search and Problems follow the view.
module main

import arxml
import imgui

const layer_names = ['BSW config', 'Definitions', 'Components', 'Extract', 'Communication',
	'Diagnostics', 'Other']
const layer_tips = [
	'Module configurations: ECUC-MODULE-CONFIGURATION-VALUES, ECUC-VALUE-COLLECTION',
	'Module definitions (BSWMD): ECUC-MODULE-DEF, BSW-MODULE-DESCRIPTION, BSW-IMPLEMENTATION',
	'SW-Cs and compositions, port interfaces, data types, compu methods, constants, implementations',
	'The system and ECU extract: SYSTEM, FLAT-MAP, ECU extract mappings',
	'Clusters, frames, PDUs, signals, ECU instances',
	'The diagnostic description: DIAGNOSTIC-*',
	'Anything else',
]
const layer_count = 7
const layer_other = u8(6)
// an AR-PACKAGE has no layer: the views keep the packages that hold what they show
const layer_package = u8(255)

// kind_layer is the layer of a top-level element of that kind
fn kind_layer(kind string) u8 {
	if kind in ['ECUC-MODULE-CONFIGURATION-VALUES', 'ECUC-VALUE-COLLECTION'] {
		return 0
	}
	if kind in ['ECUC-MODULE-DEF', 'ECUC-DEFINITION-COLLECTION', 'BSW-MODULE-DESCRIPTION',
		'BSW-IMPLEMENTATION', 'BSW-MODULE-ENTRY', 'BSW-ENTRY-RELATIONSHIP-SET'] {
		return 1
	}
	if kind.ends_with('-SW-COMPONENT-TYPE') || kind.ends_with('-INTERFACE')
		|| kind.ends_with('-DATA-TYPE') || kind in ['SW-BASE-TYPE', 'COMPU-METHOD', 'DATA-CONSTR',
		'UNIT', 'PHYSICAL-DIMENSION', 'MODE-DECLARATION-GROUP', 'DATA-TYPE-MAPPING-SET',
		'SWC-IMPLEMENTATION', 'CONSTANT-SPECIFICATION', 'SW-ADDR-METHOD', 'PORT-INTERFACE-MAPPING-SET',
		'SWC-BSW-MAPPING', 'SW-RECORD-LAYOUT', 'APPLICATION-PARTITION', 'BLUEPRINT-MAPPING-SET',
		'PORT-PROTOTYPE-BLUEPRINT'] {
		return 2
	}
	if kind in ['SYSTEM', 'FLAT-MAP', 'ECU-EXTRACT', 'SYSTEM-MAPPING', 'ROOT-SW-COMPOSITION-PROTOTYPE'] {
		return 3
	}
	if kind.ends_with('-CLUSTER') || kind.ends_with('-FRAME') || kind.ends_with('-PDU')
		|| kind.starts_with('I-SIGNAL') || kind.starts_with('SYSTEM-SIGNAL') || kind in [
		'ECU-INSTANCE',
		'GATEWAY',
		'NM-CONFIG',
		'CAN-TP-CONFIG',
		'J-1939-TP-CONFIG',
		'LIN-TP-CONFIG',
		'ETHERNET-FRAME',
		'SOCKET-CONNECTION-BUNDLE',
		'COUPLING-ELEMENT',
		'SECURE-COMMUNICATION-PROPS-SET',
		'DATA-TRANSFORMATION-SET',
		'END-TO-END-PROTECTION-SET',
	] {
		return 4
	}
	if kind.starts_with('DIAGNOSTIC-') || kind.starts_with('DIAG-') {
		return 5
	}
	return layer_other
}

// layer_of is r's layer (r: any element of the model), cached by its top-level element
fn (mut app App) layer_of(r arxml.Ref) u8 {
	mut t := r
	if !app.m.is_identifiable(t) {
		t = app.m.parent_identifiable(t) or { return layer_other }
	}
	if app.m.doc(t).name(t.node) == 'AR-PACKAGE' {
		return layer_package
	}
	key := key_of(t)
	if l := app.layer_cache[key] {
		return l
	}
	mut top := t
	for {
		p := app.m.parent_identifiable(top) or { break }
		if app.m.doc(p).name(p.node) == 'AR-PACKAGE' {
			break
		}
		top = p
	}
	l := kind_layer(app.m.doc(top).name(top.node))
	app.layer_cache[key] = l
	return l
}

fn (app &App) in_view(layer u8) bool {
	return layer == layer_package || app.view[layer]
}

fn (app &App) view_all() bool {
	return app.view.all(it)
}

// view_bar is a button per layer with its element count; with all layers on, a click shows
// only that one; after that, a click adds or removes a layer
fn (mut app App) view_bar() {
	indent_x(8)
	imgui.text_disabled('View')
	mut changed := false
	for l in 0 .. layer_count {
		if app.layer_counts.len == layer_count && app.layer_counts[l] == 0 {
			continue
		}
		imgui.same_line()
		n := if app.layer_counts.len == layer_count { ' ${app.layer_counts[l]}' } else { '' }
		if toggle_button('${layer_names[l]}${n}##view${l}', app.view[l] && !app.view_all(),
			0) {
			if app.view_all() {
				for k in 0 .. layer_count {
					app.view[k] = k == l
				}
			} else {
				app.view[l] = !app.view[l]
				if !app.view.any(it) {
					app.view = []bool{len: layer_count, init: true}
				}
			}
			changed = true
		}
		imgui.set_item_tooltip(layer_tips[l])
	}
	imgui.same_line()
	if toggle_button('All##viewall', app.view_all(), 0) && !app.view_all() {
		app.view = []bool{len: layer_count, init: true}
		changed = true
	}
	if changed {
		app.view_changed()
	}
}

// view_changed brings the panels in line with the view
fn (mut app App) view_changed() {
	kind := if app.selected_kind >= 0 && app.selected_kind < app.kinds.len {
		app.kinds[app.selected_kind].name
	} else {
		''
	}
	app.count_kinds()
	app.select_kind(app.kinds.map(it.name).index(kind))
	app.count_package(0)
	app.search()
	mut shown := []string{}
	for l in 0 .. layer_count {
		if app.view[l] {
			shown << layer_names[l]
		}
	}
	app.log('view: ${if app.view_all() { 'all' } else { shown.join(', ') }}')
}

// group_in_view is how many of g's kept problems the view shows
fn (mut app App) group_in_view(g Group) int {
	mut n := 0
	for c in g.children {
		n += app.group_in_view(c)
	}
	for p in g.problems {
		if !p.has_ref || app.in_view(app.layer_of(p.ref)) {
			n++
		}
	}
	return n
}
