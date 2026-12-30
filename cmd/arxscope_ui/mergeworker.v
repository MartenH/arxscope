module main

// The merge check in a process of its own: this binary started again with --merge-worker, which
// merges and checks and writes the findings to a file. In the UI's process the merge shared a
// heap with the loaded model, and every collection the merge set off marked that too; on its
// own it runs at the speed of `arxmodel check`, and its memory is gone when it ends.
//
//   arxscope_ui --merge-worker OUT LIST SCHEMA_DIR|- POLICY [REFS_FROM]...
//
// POLICY: `spec` (arxmodel's default) or a policy file.
//
// Its standard output is the phases, one a line (`phase<TAB>what`); OUT is a header line
// (`H` files elements nodes references rules) and then a finding a line, its fields tab-separated
// and escaped (\\ \t \n), `at` joined by \x1f. Only errors and warnings are written: the panel
// shows nothing else.
import arxmodel
import os
import time
import imgui

const worker_flag = '--merge-worker'
const worker_env = 'ARXSCOPE_MERGE_WORKER' // set in the worker, which has no window to wake

// wake_ui redraws the UI from another thread; nothing in the worker.
fn wake_ui() {
	if os.getenv(worker_env) == '' {
		imgui.wake()
	}
}

// merge_worker is the worker's main: it exits.
fn merge_worker(args []string) {
	os.setenv(worker_env, '1', true)
	if args.len < 4 {
		eprintln('usage: arxscope_ui ${worker_flag} OUT LIST SCHEMA_DIR|- POLICY [REFS_FROM]...')
		exit(2)
	}
	out, list := args[0], args[1]
	schema_dir := if args[2] == '-' { '' } else { args[2] }
	files := os.read_lines(list) or {
		eprintln('${list}: ${err.msg()}')
		exit(2)
	}
	grow_heap(files)
	progress := chan string{cap: 64}
	done := chan MergeOutcome{cap: 1}
	spawn merge_check(files.filter(it.len > 0), args[4..], schema_dir, args[3], done, progress)
	for {
		select {
			p := <-progress {
				println('phase\t${p}')
				flush_stdout()
			}
			o := <-done {
				for {
					select {
						p := <-progress {
							println('phase\t${p}')
						}
						else {
							break
						}
					}
				}
				if o.err != '' {
					eprintln(o.err)
					exit(1)
				}
				os.write_file(out, outcome_text(o)) or {
					eprintln('${out}: ${err.msg()}')
					exit(1)
				}
				exit(0)
			}
		}
	}
}

#include "@VMODROOT/cmd/arxscope_ui/gc_expand.h"

fn C.GC_expand_hp(bytes uint) int

// grow_heap gives the worker, which lives for one merge, the heap the merge will grow to, at
// once: about 3 times the files' bytes, at most half the memory available. Grown step by
// step, the collector marks the whole heap at every step, and on a large model that was a third
// of the check's time.
fn grow_heap(files []string) {
	mut bytes := u64(0)
	for f in files {
		bytes += os.file_size(f)
	}
	mut want := bytes * 3
	if avail := mem_available() {
		want = if want > avail / 2 { avail / 2 } else { want }
	}
	if want > 0 {
		C.GC_expand_hp(uint(want))
	}
}

// mem_available is MemAvailable from /proc/meminfo, in bytes (Linux).
fn mem_available() ?u64 {
	text := os.read_file('/proc/meminfo') or { return none }
	for line in text.split_into_lines() {
		if line.starts_with('MemAvailable:') {
			return line.all_after(':').trim_space().all_before(' ').u64() * 1024
		}
	}
	return none
}

fn esc(s string) string {
	return s.replace_each(['\\', '\\\\', '\t', '\\t', '\n', '\\n'])
}

fn unesc(s string) string {
	if !s.contains('\\') {
		return s
	}
	mut b := []u8{cap: s.len}
	mut i := 0
	for i < s.len {
		if s[i] == `\\` && i + 1 < s.len {
			b << match s[i + 1] {
				`t` { u8(`\t`) }
				`n` { u8(`\n`) }
				else { s[i + 1] }
			}
			i += 2
			continue
		}
		b << s[i]
		i++
	}
	return b.bytestr()
}

// outcome_text is an outcome as the worker writes it.
fn outcome_text(o MergeOutcome) string {
	mut sb := []string{cap: o.findings.len + 1}
	sb << ['H', o.files.str(), o.elements.str(), o.nodes.str(), o.refs.str(), esc(o.rules)].join('\t')
	for f in o.findings {
		if f.severity != .error && f.severity != .warning {
			continue
		}
		sb << [int(f.layer).str(), esc(f.kind), esc(f.what), if f.in_conflict { '1' } else { '0' },
			int(f.severity).str(), esc(f.path), esc(f.message), f.at.map(esc(it)).join('\x1f'),
			esc(f.base), esc(f.dest), f.filter.str(), esc(f.reason), int(f.was).str()].join('\t')
	}
	return sb.join('\n') + '\n'
}

// parse_outcome reads what outcome_text wrote.
fn parse_outcome(text string) !MergeOutcome {
	lines := text.split_into_lines()
	if lines.len == 0 || !lines[0].starts_with('H\t') {
		return error('the merge worker wrote no header')
	}
	h := lines[0].split('\t')
	if h.len != 6 {
		return error('the merge worker wrote a header of ${h.len} fields')
	}
	mut findings := []arxmodel.Finding{cap: lines.len - 1}
	for k, line in lines[1..] {
		x := line.split('\t')
		if x.len != 13 {
			return error('finding ${k + 1}: ${x.len} fields, not 13')
		}
		findings << arxmodel.Finding{
			layer:       unsafe { arxmodel.Layer(x[0].int()) }
			kind:        unesc(x[1])
			what:        unesc(x[2])
			in_conflict: x[3] == '1'
			severity:    unsafe { arxmodel.Severity(x[4].int()) }
			path:        unesc(x[5])
			message:     unesc(x[6])
			at:          if x[7] == '' { []string{} } else { x[7].split('\x1f').map(unesc(it)) }
			base:        unesc(x[8])
			dest:        unesc(x[9])
			filter:      x[10].int()
			reason:      unesc(x[11])
			was:         unsafe { arxmodel.Severity(x[12].int()) }
		}
	}
	return MergeOutcome{
		findings: findings
		files:    h[1].int()
		elements: h[2].int()
		nodes:    h[3].int()
		refs:     h[4].int()
		rules:    unesc(h[5])
	}
}

// merge_check_process runs the merge check in a worker process; its phases go to progress as
// they come, the outcome to done.
fn merge_check_process(files []string, refs_from []string, schema_dir string, policy string, done chan MergeOutcome, progress chan string) {
	sw := time.new_stopwatch()
	tmp := os.join_path(os.vtmp_dir(), 'arxscope_merge_${os.getpid()}_${time.now().unix_milli()}')
	list, out := tmp + '.list', tmp + '.out'
	defer {
		os.rm(list) or {}
		os.rm(out) or {}
	}
	os.write_file(list, files.join('\n') + '\n') or {
		done <- MergeOutcome{
			err: '${list}: ${err.msg()}'
		}
		wake_ui()
		return
	}
	mut p := os.new_process(os.executable())
	mut args := [worker_flag, out, list, if schema_dir == '' { '-' } else { schema_dir }, policy]
	args << refs_from
	p.set_args(args)
	p.set_redirect_stdio()
	p.run()
	mut pending := ''
	mut errors := ''
	for {
		alive := p.is_alive()
		got := p.stdout_read()
		errors += p.stderr_read()
		pending += got
		for pending.contains('\n') {
			line := pending.all_before('\n')
			pending = pending.all_after('\n')
			if line.starts_with('phase\t') {
				phase(progress, line[6..])
			}
		}
		if !alive && got == '' {
			break
		}
		if got == '' {
			time.sleep(50 * time.millisecond)
		}
	}
	p.wait()
	errors += p.stderr_read()
	code := p.code
	p.close()
	if code != 0 {
		done <- MergeOutcome{
			err: if errors.trim_space() != '' {
				errors.trim_space()
			} else {
				'the merge worker exited with ${code}'
			}
		}
		wake_ui()
		return
	}
	text := os.read_file(out) or {
		done <- MergeOutcome{
			err: '${out}: ${err.msg()}'
		}
		wake_ui()
		return
	}
	o := parse_outcome(text) or {
		done <- MergeOutcome{
			err: err.msg()
		}
		wake_ui()
		return
	}
	done <- MergeOutcome{
		...o
		took: sw.elapsed()
	}
	wake_ui()
}
