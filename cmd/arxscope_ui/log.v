// The Log panel: what the UI did and how long it took (loading, indexing, checks, compares),
// newest last.
module main

import time
import imgui

const max_log = 500

fn (mut app App) log(msg string) {
	line := '${time.now().hhmmss()}  ${msg}'
	eprintln(line) // the terminal that started the UI follows it too
	app.log_lines << line
	if app.log_lines.len > max_log {
		app.log_lines.delete(0)
	}
	app.log_text = app.log_lines.join('\n')
}

// timed runs f and logs how long it took
fn (mut app App) timed(what string, f fn (mut app App)) {
	mut sw := time.new_stopwatch()
	f(mut app)
	app.log('${what}: ${sw.elapsed().milliseconds()} ms')
}

fn (mut app App) log_panel() {
	if imgui.begin('Log') {
		if imgui.button('clear') {
			app.log_lines = []
			app.log_text = ''
		}
		imgui.same_line()
		if imgui.button('copy') {
			imgui.set_clipboard_text(app.log_text)
		}
		imgui.separator()
		child_fill('log')
		if app.log_text.len > 0 {
			console_text('##log', app.log_text, app.log_lines.len)
		}
		child_end()
	}
	imgui.end()
}
