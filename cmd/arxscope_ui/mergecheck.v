module main

// Merge check: the loaded files as one merged model, by arxmodel, in a process of its own (mergeworker.v).
// With the AUTOSAR schema the files declare (a directory the user has: the schema is not ours to
// ship), merged by its rules: a value two files give differently, an ordered list split over
// files, a role over its most or under its fewest, a reference to the wrong kind. Without one,
// by arxmodel's built-in identity rules, which only resolve references. What it finds goes to
// the Problems panel as one more group; the model is dropped afterwards.
import arxmodel
import os
import time
import imgui

// MergeOutcome is what the merge thread hands back: the findings, with every string its own
// (the model they came from is freed), and what it took.
struct MergeOutcome {
	findings []arxmodel.Finding
	files    int
	elements int
	nodes    int
	refs     int
	took     time.Duration
	rules    string // what the files were merged by
	err      string
}

// default_schema_dir is arxmodel's: ARXMODEL_SCHEMA_DIR, else schema_dir in its config file.
// ui.cfg's, read after, wins.
fn default_schema_dir() string {
	dir, _ := arxmodel.configured_schema_dir() or { return '' }
	return dir
}

fn (mut app App) start_merge_check() {
	if app.merge_running || app.loaded_files.len == 0 {
		return
	}
	refs_from := app.refs_buf.str().split(';').map(it.trim_space()).filter(it.len > 0)
	schema_dir := os.expand_tilde_to_home(app.schema_buf.str().trim_space())
	named := os.expand_tilde_to_home(app.policy_buf.str().trim_space())
	policy := if named == '' { 'spec' } else { named }
	app.save_settings()
	app.merge_running = true
	app.merge_note = 'merging ${app.loaded_files.len} files ...'
	app.log('merge check: ${app.loaded_files.len} files, policy ${policy}${if refs_from.len > 0 {
		', resolving against ' + refs_from.join('; ')
	} else {
		''
	}}')
	app.merge_done = chan MergeOutcome{cap: 1}
	app.merge_progress = chan string{cap: 16}
	app.merge_stop_tick = chan bool{cap: 1}
	app.merge_phase = 'starting'
	app.merge_clock = time.new_stopwatch()
	app.merge_last_frame = time.now()
	app.merge_longest_gap = time.Duration(0)
	spawn merge_check_process(app.loaded_files.clone(), refs_from, schema_dir, policy,
		app.merge_done, app.merge_progress)
	spawn merge_ticker(app.merge_stop_tick)
}

// merge_ticker wakes the UI four times a second while a merge check runs, so its phase and time
// move (the UI otherwise draws only on events).
fn merge_ticker(stop chan bool) {
	for {
		select {
			_ := <-stop {
				return
			}
			250 * time.millisecond {
				wake_ui()
			}
		}
	}
}

// phase tells the UI what the merge thread is doing; never blocks it.
fn phase(progress chan string, what string) {
	select {
		progress <- what {
		}
		else {
		}
	}
	wake_ui()
}

// merge_check builds the merged model and checks it, off the UI thread; the outcome goes to done.
// schema_dir: where the declared AUTOSAR schema is ('' for the built-in identity rules); policy:
// `spec` (arxmodel's default) or a policy file.
fn merge_check(files []string, refs_from []string, schema_dir string, policy string, done chan MergeOutcome, progress chan string) {
	sw := time.new_stopwatch()
	p := arxmodel.named_policy(policy) or {
		done <- MergeOutcome{
			err: err.msg()
		}
		wake_ui()
		return
	}
	phase(progress, 'loading ${files.len} files')
	mut m := arxmodel.load(files, arxmodel.LoadOptions{}) or {
		done <- MergeOutcome{
			err: err.msg()
		}
		wake_ui()
		return
	}
	outcome := checked(mut m, refs_from, schema_dir, p, sw, progress) or {
		MergeOutcome{
			err: err.msg()
		}
	}
	m.free()
	done <- outcome
	wake_ui()
}

// checked merges and checks m: by the schema in schema_dir, or by the built-in identity rules;
// the policy's settings, severities and filters.
fn checked(mut m arxmodel.Model, refs_from []string, schema_dir string, policy arxmodel.Policy, sw time.StopWatch, progress chan string) !MergeOutcome {
	opts := arxmodel.CheckOptions{
		refs_from: refs_from
	}
	mut rules := 'built-in identity rules (no schema: references only)'
	mut c := arxmodel.Checked{}
	if schema_dir != '' {
		phase(progress, 'compiling the schema')
		sc := arxmodel.compile_schemas(m, schema_dir, arxmodel.SchemaOptions{ policy: policy })
		gov := arxmodel.governing_use(sc) or {
			// why each declared schema could not be used
			why := sc.uses.filter(it.error != '').map('${it.name}: ${it.error}')
			return error('${err.msg()}${if why.len > 0 { ' (' + why.join('; ') + ')' } else { '' }}')
		}
		rules = '${gov.name} from ${schema_dir}'
		phase(progress, 'merging and checking by ${gov.name}')
		c = arxmodel.check(m, &sc, opts)!
	} else {
		phase(progress, 'merging and checking by the built-in rules')
		flat := arxmodel.identity_flat(arxmodel.builtin_identity(), [m])
		c = arxmodel.check_with(m, flat, 'built-in identity rules', policy.settings(), policy,
			opts)!
	}
	// a finding's strings may point into the files (an attribute's value), which free() unmaps
	phase(progress, 'collecting ${c.findings.len} findings')
	return MergeOutcome{
		findings: c.findings.map(own_finding(it))
		files:    m.files.len
		elements: c.elements
		nodes:    c.view.len()
		refs:     c.refs.checked
		took:     sw.elapsed()
		rules:    '${rules}, policy ${policy.source}'
	}
}

fn own_finding(f arxmodel.Finding) arxmodel.Finding {
	return arxmodel.Finding{
		layer:       f.layer
		kind:        f.kind.clone()
		what:        f.what.clone()
		in_conflict: f.in_conflict
		severity:    f.severity
		path:        f.path.clone()
		message:     f.message.clone()
		at:          f.at.map(it.clone())
		base:        f.base.clone()
		dest:        f.dest.clone()
		filter:      f.filter
		reason:      f.reason.clone()
		was:         f.was
	}
}

// poll_merge_check takes the outcome when the thread has finished; called every frame.
fn (mut app App) poll_merge_check() {
	if !app.merge_running {
		return
	}
	now := time.now()
	gap := now - app.merge_last_frame
	if gap > app.merge_longest_gap {
		app.merge_longest_gap = gap
	}
	app.merge_last_frame = now
	for {
		select {
			p := <-app.merge_progress {
				app.merge_phase = p
				app.log('merge check: ${p} (${app.merge_clock.elapsed().seconds():.1f} s)')
			}
			else {
				break
			}
		}
	}
	select {
		o := <-app.merge_done {
			app.merge_running = false
			app.merge_stop_tick <- true
			app.take_merge_outcome(o)
			app.log('merge check: the UI waited at most ${app.merge_longest_gap.milliseconds()} ms for a frame meanwhile')
		}
		else {
		}
	}
}

fn (mut app App) take_merge_outcome(o MergeOutcome) {
	if o.err != '' {
		app.merge_note = 'merge check failed: ${o.err}'
		app.log(app.merge_note)
		return
	}
	errors := o.findings.filter(it.severity == .error).len
	warnings := o.findings.filter(it.severity == .warning).len
	app.merge_note = 'merged by ${o.rules}: ${errors} errors, ${warnings} warnings in ${o.took.milliseconds()} ms'
	app.log('merge check by ${o.rules}: ${o.files} files, ${o.elements} elements merged into ${o.nodes} nodes, ${o.refs} references; ${errors} errors, ${warnings} warnings: ${o.took.milliseconds()} ms')
	app.merge_group = app.merge_findings_group(o.findings)
	app.has_merge_group = true
}

// merge_findings_group is the findings as a group: by severity, then by layer and kind.
fn (app &App) merge_findings_group(findings []arxmodel.Finding) Group {
	mut children := []Group{}
	for sev in [arxmodel.Severity.error, .warning] {
		mut by_kind := map[string][]arxmodel.Finding{}
		for f in findings {
			if f.severity == sev {
				by_kind['${f.layer}.${f.kind}'] << f
			}
		}
		mut kinds := by_kind.keys()
		kinds.sort()
		mut sub := []Group{}
		for k in kinds {
			fs := by_kind[k]
			g := if k in ['reference.external', 'reference.unresolved'] {
				app.by_missing(k, fs)
			} else {
				group(k, fs.len, fs[..imin(max_rows, fs.len)].map(app.merge_problem(it)))
			}
			sub << Group{
				...g
				tone: sev_tone(sev)
			}
		}
		n := findings.filter(it.severity == sev).len
		children << Group{
			tone:     sev_tone(sev)
			title:    '${sev}s'
			total:    n
			children: sub
		}
	}
	return Group{
		title:    'Merged model (arxmodel)'
		total:    findings.len
		children: children
	}
}

// by_missing groups references that resolve nowhere by what is missing: the first element of
// their target that is not there. A module whose definitions are not loaded, or a component
// left out, is then one row with its count, not one per reference into it.
fn (app &App) by_missing(title string, fs []arxmodel.Finding) Group {
	mut by := map[string][]arxmodel.Finding{}
	for f in fs {
		by[missing_root(f.message) or { '(target not named)' }] << f
	}
	mut roots := by.keys()
	roots.sort_with_compare(fn [by] (a &string, b &string) int {
		d := by[*b].len - by[*a].len
		return if d != 0 { d } else { compare_strings(a, b) }
	})
	mut children := []Group{}
	for root in roots[..imin(max_rows, roots.len)] {
		rs := by[root]
		children << group('${root}: ${rs.len} reference${if rs.len == 1 { '' } else { 's' }}',
			rs.len, rs[..imin(max_rows, rs.len)].map(app.merge_problem(it)))
	}
	return Group{
		title:    '${title}, by what is missing (${roots.len} element${if roots.len == 1 {
			''
		} else {
			's'
		}})'
		total:    fs.len
		children: children
	}
}

// missing_root is the first element of an unresolved reference's target that is not there, read
// from arxmodel's message: the target (between backticks), and the deepest part of it that
// exists (a package that holds no such element, or an element with no such child), or none
// (no file has its top-level package).
fn missing_root(message string) ?string {
	target := message.find_between('`', '`')
	if target == '' || !target.starts_with('/') {
		return none
	}
	up := if message.contains('; the package ') {
		message.all_after('; the package ').all_before(' holds no such element')
	} else if message.contains('; no file loaded has ') {
		''
	} else if message.contains(' with no such element') {
		message.all_after_last('; ').all_before(' is a ')
	} else {
		return none
	}
	if !target.starts_with(up + '/') {
		return none
	}
	return up + '/' + target[up.len + 1..].all_before('/')
}

fn sev_tone(s arxmodel.Severity) Tone {
	return if s == .error { Tone.danger } else { Tone.attention }
}

// merge_problem is a finding as a row: its message and path; the element it is about, where the
// path names one this model has (the part before `#`, below which arxmodel names merged
// elements by their keys); every position it involves above the XML.
fn (app &App) merge_problem(f arxmodel.Finding) Problem {
	text := '${f.path}: ${f.message}'
	detail := '${f.severity}: ${f.layer}.${f.kind}${if f.in_conflict {
		' (in conflict)'
	} else {
		''
	}}\n${f.message}\n${f.path}\n' + f.at.map('  ${it}').join('\n')
	element := f.path.all_before('#')
	if r := app.m.find(element) {
		return Problem{
			text:    text
			ref:     r
			has_ref: true
			detail:  detail
		}
	}
	return Problem{
		text:   text
		detail: detail
	}
}

// merge_check_bar is the Merge check button, what references resolve against, and the outcome.
fn (mut app App) merge_check_bar() {
	if app.merge_running {
		spin := '|/-\\'[int(app.merge_clock.elapsed().milliseconds() / 250) % 4]
		app.text_tone(.accent, '${spin.ascii_str()} Merge check: ${app.merge_phase} ... ${app.merge_clock.elapsed().seconds():.0f} s')
	} else if app.primary_button('Merge check') && app.loaded {
		app.start_merge_check()
	}
	imgui.same_line()
	imgui.text_disabled('AUTOSAR schema dir')
	imgui.same_line()
	imgui.set_next_item_width(300)
	imgui.input_text('##schema_dir', mut app.schema_buf)
	imgui.same_line()
	imgui.text_disabled('resolve against')
	imgui.same_line()
	imgui.set_next_item_width(420)
	imgui.input_text('##refs_from', mut app.refs_buf)
	imgui.same_line()
	imgui.text_disabled('policy file')
	imgui.same_line()
	imgui.set_next_item_width(300)
	imgui.input_text('##policy', mut app.policy_buf)
	if !app.merge_running && app.merge_note != '' {
		imgui.same_line()
		app.text_tone(if app.merge_note.starts_with('merge check failed') {
			Tone.danger
		} else {
			Tone.muted
		}, app.merge_note)
	}
}
