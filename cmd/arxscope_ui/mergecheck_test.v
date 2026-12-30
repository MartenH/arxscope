module main

import arxml
import arxmodel
import os

const test_autosar_ns = 'http://autosar.org/schema/r4.0'

fn arxml_doc(body string) string {
	return '<?xml version="1.0" encoding="UTF-8"?>\n<AUTOSAR xmlns="${test_autosar_ns}" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="${test_autosar_ns} AUTOSAR_00054.xsd"><AR-PACKAGES>${body}</AR-PACKAGES></AUTOSAR>\n'
}

fn data_type(category string, more string) string {
	return '<AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS><APPLICATION-PRIMITIVE-DATA-TYPE><SHORT-NAME>T</SHORT-NAME><CATEGORY>${category}</CATEGORY>${more}</APPLICATION-PRIMITIVE-DATA-TYPE></ELEMENTS></AR-PACKAGE>'
}

// write_docs writes the documents to a directory of their own; the paths, in order.
fn write_docs(name string, bodies []string) ![]string {
	dir := os.join_path(os.vtmp_dir(), 'arxscope_mergecheck_${name}_${os.getpid()}')
	os.mkdir_all(dir)!
	mut out := []string{}
	for k, b in bodies {
		p := os.join_path(dir, '${['a', 'b', 'c'][k]}.arxml')
		os.write_file(p, arxml_doc(b))!
		out << p
	}
	return out
}

fn run(paths []string, schema_dir string) MergeOutcome {
	return run_by(paths, schema_dir, 'spec')
}

fn run_by(paths []string, schema_dir string, policy string) MergeOutcome {
	done := chan MergeOutcome{cap: 1}
	progress := chan string{cap: 16}
	merge_check(paths, [], schema_dir, policy, done, progress)
	o := <-done
	// the phases came in order, the first the loading
	mut phases := []string{}
	for {
		select {
			p := <-progress {
				phases << p
			}
			else {
				break
			}
		}
	}
	assert phases.len >= 2 && phases[0].starts_with('loading ${paths.len} file'), phases.str()
	return o
}

fn app_of(paths []string) !&App {
	mut app := &App{}
	app.m = arxml.Model.new()
	for p in paths {
		app.m.load(p)!
	}
	return app
}

// without a schema, the built-in identity rules: references are resolved in the merged model
fn test_without_a_schema_references_are_checked() {
	paths := write_docs('refs', [
		data_type('VALUE', '<SW-DATA-DEF-PROPS><SW-DATA-DEF-PROPS-VARIANTS><SW-DATA-DEF-PROPS-CONDITIONAL><COMPU-METHOD-REF DEST="COMPU-METHOD">/P/Missing</COMPU-METHOD-REF></SW-DATA-DEF-PROPS-CONDITIONAL></SW-DATA-DEF-PROPS-VARIANTS></SW-DATA-DEF-PROPS>'),
	])!
	defer {
		os.rmdir_all(os.dir(paths[0])) or {}
	}
	o := run(paths, '')
	assert o.err == ''
	assert o.rules.starts_with('built-in identity rules')
	refs := o.findings.filter(it.layer == .reference && it.path.starts_with('/P/T'))
	assert refs.len == 1, o.findings.map(it.str()).join('\n')
	assert refs[0].message.contains('/P/Missing')

	// as a Problems group: by severity, then layer and kind; the row opens the element
	app := app_of(paths)!
	g := app.merge_findings_group(o.findings)
	assert g.total == o.findings.len
	mut kinds := []Group{}
	for sev in g.children {
		kinds << sev.children.filter(it.title.starts_with('reference.${refs[0].kind}'))
	}
	assert kinds.len == 1
	// grouped by what is missing: /P/Missing, one reference
	assert kinds[0].children.len == 1
	assert kinds[0].children[0].title == '/P/Missing: 1 reference'
	row := kinds[0].children[0].problems[0]
	assert row.has_ref && app.m.path(row.ref) == '/P/T'
	assert row.detail.contains('a.arxml')
}

// a policy file: a special-data reference to nothing is a warning, not an error
fn test_a_policy_file_gives_its_severities() {
	paths := write_docs('policy', [
		data_type('VALUE', '<SW-DATA-DEF-PROPS><SW-DATA-DEF-PROPS-VARIANTS><SW-DATA-DEF-PROPS-CONDITIONAL><COMPU-METHOD-REF DEST="COMPU-METHOD">/P/T/Missing</COMPU-METHOD-REF></SW-DATA-DEF-PROPS-CONDITIONAL></SW-DATA-DEF-PROPS-VARIANTS></SW-DATA-DEF-PROPS>').replace('<CATEGORY>',
			'<ADMIN-DATA><SDGS><SDG><SDX-REF DEST="COMPU-METHOD">/P/T/Gone</SDX-REF></SDG></SDGS></ADMIN-DATA><CATEGORY>'),
	])!
	defer {
		os.rmdir_all(os.dir(paths[0])) or {}
	}
	sdx := fn (o MergeOutcome) []arxmodel.Finding {
		return o.findings.filter(it.layer == .reference && it.message.contains('/P/T/Gone'))
	}
	spec := run_by(paths, '', 'spec')
	assert spec.err == ''
	assert sdx(spec).len == 1 && sdx(spec)[0].severity == .error, spec.findings.map(it.str()).join('\n')
	file := os.join_path(os.dir(paths[0]), 'my.policy.toml')
	os.write_file(file, os.read_file(@VMODROOT + '/arxmodel/policy.toml')! + '\n[[filter]]\nmatch = "reference.unresolved:SDX-REF"\nseverity = "warning"\nreason = "special data"\n')!
	o := run_by(paths, '', file)
	assert o.err == '', o.err
	assert o.rules.contains('my.policy.toml'), o.rules
	assert sdx(o).len == 1 && sdx(o)[0].severity == .warning, o.findings.map(it.str()).join('\n')
	// the COMPU-METHOD-REF keeps its error
	assert o.findings.any(it.message.contains('/P/T/Missing') && it.severity == .error)
	if _ := arxmodel.named_policy('/no/such.policy.toml') {
		assert false
	}
}

// a schema directory without the declared schema says why, and checks nothing
fn test_a_schema_dir_without_the_schema_is_an_error() {
	paths := write_docs('noschema', [data_type('VALUE', '')])!
	defer {
		os.rmdir_all(os.dir(paths[0])) or {}
	}
	o := run(paths, os.dir(paths[0]))
	assert o.err.contains('AUTOSAR_00054.xsd'), o.err
	assert o.findings.len == 0
}

// with the AUTOSAR schema (ARXMODEL_SCHEMA_DIR; it is not ours to ship, so without it this is
// skipped): two files giving one value differently is what only a merged model sees
fn test_with_the_schema_a_value_two_files_give_differently() {
	schema_dir := os.getenv('ARXMODEL_SCHEMA_DIR')
	if schema_dir == '' {
		eprintln('skipped: ARXMODEL_SCHEMA_DIR is not set')
		return
	}
	paths := write_docs('schema', [data_type('VALUE', ''), data_type('BOOLEAN', '')])!
	defer {
		os.rmdir_all(os.dir(paths[0])) or {}
	}
	o := run(paths, schema_dir)
	assert o.err == ''
	assert o.rules.contains('AUTOSAR_')
	differs := o.findings.filter(it.layer == .merge && it.kind == 'value_differs')
	assert differs.len == 1, o.findings.map(it.str()).join('\n')
	assert differs[0].path.starts_with('/P/T'), differs[0].path
	assert differs[0].at.len == 2
}

fn test_the_missing_element_is_read_from_the_message() {
	assert missing_root('nothing at `/Lib/ModA/General/Flag` (PARAM-DEF); the package /Lib holds no such element in the files loaded')? == '/Lib/ModA'
	assert missing_root('nothing at `/Types/Comp/Port` (P-PORT-PROTOTYPE); /Types/Comp is a COMPONENT-TYPE with no such element')? == '/Types/Comp/Port'
	assert missing_root('nothing at `/Elsewhere/X/Y` (THING); no file loaded has /Elsewhere')? == '/Elsewhere'
	if _ := missing_root('a reference with no path (THING)') {
		assert false
	}
}

fn finding_to(target string, up string) arxmodel.Finding {
	return arxmodel.Finding{
		layer:    .reference
		kind:     'external'
		severity: .warning
		path:     '/App/C#REF'
		message:  'nothing at `${target}` (THING); the package ${up} holds no such element in the files loaded'
	}
}

// many references into one missing module are one row with their count, most first
fn test_references_are_grouped_by_what_is_missing() {
	mut fs := []arxmodel.Finding{}
	for k in 0 .. 5 {
		fs << finding_to('/Lib/ModA/C${k}', '/Lib')
	}
	fs << finding_to('/Lib/ModB/X', '/Lib')
	app := &App{}
	g := app.by_missing('reference.external', fs)
	assert g.total == 6
	assert g.title == 'reference.external, by what is missing (2 elements)'
	assert g.children.map(it.title) == ['/Lib/ModA: 5 references', '/Lib/ModB: 1 reference']
	assert g.children[0].problems.len == 5
}

// what the merge worker writes reads back as it was: errors and warnings, escapes and positions
fn test_the_worker_file_reads_back() {
	o := MergeOutcome{
		files:    2
		elements: 10
		nodes:    8
		refs:     3
		rules:    'AUTOSAR_x.xsd from /a\tb'
		findings: [
			arxmodel.Finding{
				layer:       .merge
				kind:        'value_differs'
				what:        'CATEGORY'
				in_conflict: true
				severity:    .error
				path:        '/P/T#CATEGORY'
				message:     'differs: "a\\b"\n\tnext'
				at:          ['a.arxml:1:2', 'b.arxml:3:4']
				dest:        'X'
				filter:      2
				reason:      'r'
				was:         .warning
			},
			arxmodel.Finding{
				layer:    .reference
				kind:     'external'
				severity: .ignore
				path:     '/Q'
			},
			arxmodel.Finding{
				layer:    .reference
				kind:     'unresolved'
				severity: .warning
				path:     '/R'
			},
		]
	}
	back := parse_outcome(outcome_text(o))!
	assert back.files == 2 && back.elements == 10 && back.nodes == 8 && back.refs == 3
	assert back.rules == o.rules
	assert back.findings.len == 2 // the ignored one is not written
	assert back.findings[0] == o.findings[0]
	assert back.findings[1] == o.findings[2]
}
