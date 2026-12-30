// The element index the Packages and Search tabs share, and the Packages panel: the AR-PACKAGE
// tree, merged over all files (a package split across files is one node). Each node lists its
// sub-packages, then its elements with their kind; elements nested in another element (a port
// in its component) are under Kinds and Search, not here.
module main

import arxml
import imgui

struct PkgNode {
	name string
mut:
	children []int // indexes into App.pkgs, sorted by name
	elems    []int // indexes into App.all_refs, sorted by path
	total    int   // elements in this package and below
}

// build_index lists every identifiable element once (the first fragment of a split one) with
// its path and kind, and the package tree over them
fn (mut app App) build_index() {
	app.pkgs = [PkgNode{
		name: ''
	}]
	app.all_refs = []
	app.all_paths = []
	app.all_kinds = []
	app.all_layers = []
	app.layer_cache = map[u64]u8{}
	app.layer_counts = []int{len: layer_count}
	mut by_path := map[string]int{}
	by_path[''] = 0
	for di, d in app.m.docs {
		for i in 2 .. d.len() {
			r := arxml.Ref{
				doc:  u32(di)
				node: u32(i)
			}
			if !d.is_element(r.node) || !app.m.is_identifiable(r) {
				continue
			}
			if app.m.is_later_fragment(r) {
				continue
			}
			p := app.m.path(r)
			kind := d.name(r.node)
			if kind == 'AR-PACKAGE' {
				app.package_node(p, mut by_path)
			}
			app.all_refs << r
			app.all_paths << p
			app.all_kinds << kind
			layer := app.layer_of(r)
			app.all_layers << layer
			if layer != layer_package {
				app.layer_counts[layer]++
			}
		}
	}
	for k, p in app.all_paths {
		if app.all_kinds[k] == 'AR-PACKAGE' {
			continue
		}
		if n := by_path[p.all_before_last('/')] {
			app.pkgs[n].elems << k
		}
	}
	for mut n in app.pkgs {
		n.children.sort_with_compare(fn [app] (a &int, b &int) int {
			return compare_strings(app.pkgs[*a].name, app.pkgs[*b].name)
		})
		n.elems.sort_with_compare(fn [app] (a &int, b &int) int {
			return compare_strings(app.all_paths[*a], app.all_paths[*b])
		})
	}
	app.count_package(0)
	app.package_count = by_path.len - 1
}

// package_node is the node for path, made with its parents if new
fn (mut app App) package_node(path string, mut by_path map[string]int) int {
	if n := by_path[path] {
		return n
	}
	parent := app.package_node(path.all_before_last('/'), mut by_path)
	n := app.pkgs.len
	app.pkgs << PkgNode{
		name: path.all_after_last('/')
	}
	app.pkgs[parent].children << n
	by_path[path] = n
	return n
}

// count_package is how many elements in view a package holds, its sub-packages included
fn (mut app App) count_package(n int) int {
	mut total := app.pkgs[n].elems.filter(app.in_view(app.all_layers[it])).len
	for c in app.pkgs[n].children {
		total += app.count_package(c)
	}
	app.pkgs[n].total = total
	return total
}

fn (mut app App) packages_panel() {
	if imgui.begin('Packages') {
		if app.pkgs.len == 0 {
			imgui.text_disabled('Load files to see their packages.')
		} else {
			imgui.text_disabled('${app.package_count} packages; ${app.pkgs[0].total} elements directly in one${if app.view_all() {
				''
			} else {
				' in view'
			}}')
			child_fill('packages')
			for c in app.pkgs[0].children {
				if app.pkgs[c].total > 0 {
					app.package_tree(c)
				}
			}
			child_end()
		}
	}
	imgui.end()
}

fn (mut app App) package_tree(n int) {
	node := app.pkgs[n]
	if !imgui.tree_node('${node.name}  (${node.total})##p${n}') {
		return
	}
	for c in node.children {
		if app.pkgs[c].total > 0 {
			app.package_tree(c)
		}
	}
	mut i := 0
	for k in node.elems {
		if !app.in_view(app.all_layers[k]) {
			continue
		}
		i++
		if i > max_rows {
			imgui.text_disabled('... ${node.elems.filter(app.in_view(app.all_layers[it])).len - max_rows} more; Search or Kinds shows them')
			break
		}
		app.element_row(k, app.all_paths[k].all_after_last('/'), 'pe')
	}
	imgui.tree_pop()
}

// element_row is one clickable element of the index, its kind after it
fn (mut app App) element_row(k int, label string, id string) {
	if imgui.selectable('${label}##${id}${k}', selected: app.all_paths[k] == app.title_path) {
		app.go_to(app.all_refs[k])
	}
	imgui.same_line()
	imgui.text_disabled(app.all_kinds[k])
}
