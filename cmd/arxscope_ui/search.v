// The Search panel: every identifiable element whose path contains each word typed (any case,
// any order), over all kinds.
module main

import imgui

fn (mut app App) search() {
	words := app.search_buf.str().to_lower().fields()
	app.search_rows = []
	app.search_total = 0
	if words.len == 0 {
		return
	}
	for k, p in app.all_paths {
		if app.in_view(app.all_layers[k]) && words.all(fold_contains(p, it)) {
			app.search_total++
			if app.search_rows.len < max_rows {
				app.search_rows << k
			}
		}
	}
}

// fold_contains reports whether s holds word (already in lower case) ignoring ASCII case, in
// place: the paths are searched as they are, with no lower-case copy of each kept.
fn fold_contains(s string, word string) bool {
	if word.len == 0 {
		return true
	}
	for i := 0; i + word.len <= s.len; i++ {
		mut j := 0
		for j < word.len {
			mut c := s[i + j]
			if c >= `A` && c <= `Z` {
				c += 32
			}
			if c != word[j] {
				break
			}
			j++
		}
		if j == word.len {
			return true
		}
	}
	return false
}

fn (mut app App) search_panel() {
	if imgui.begin('Search') {
		imgui.set_next_item_width(-1)
		if imgui.input_text('##search', mut app.search_buf) {
			app.search()
		}
		if app.all_paths.len == 0 {
			imgui.text_disabled('Load files to search their paths.')
		} else if app.search_total == 0 {
			imgui.text_disabled(if app.search_buf.str().trim_space() == '' {
				'Words in a path, any order: e.g. stbm timestamptype'
			} else {
				'No path has all of these.'
			})
		} else {
			imgui.text_disabled(if app.search_rows.len < app.search_total {
				'${app.search_rows.len} of ${app.search_total}; more words narrow it'
			} else {
				'${app.search_total} elements'
			})
		}
		child_fill('search')
		for k in app.search_rows {
			app.element_row(k, app.all_paths[k], 's')
		}
		child_end()
	}
	imgui.end()
}
