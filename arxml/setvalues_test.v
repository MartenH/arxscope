module arxml

import os

const set_xml = '<?xml version="1.0" encoding="UTF-8"?>
<AUTOSAR xmlns="http://autosar.org/schema/r4.0">
  <AR-PACKAGES>
    <AR-PACKAGE>
      <SHORT-NAME>Cfg</SHORT-NAME>
      <ELEMENTS>
        <ECUC-MODULE-CONFIGURATION-VALUES>
          <SHORT-NAME>Mod</SHORT-NAME>
          <CONTAINERS>
            <ECUC-CONTAINER-VALUE UUID="u1">
              <SHORT-NAME>Act</SHORT-NAME>
              <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/Defs/Mod/Act</DEFINITION-REF>
              <PARAMETER-VALUES>
                <!-- the call -->
                <ECUC-TEXTUAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-FUNCTION-NAME-DEF">/Defs/Mod/Act/Fn</DEFINITION-REF>
                  <VALUE>A_Init(NULL_PTR)</VALUE>
                </ECUC-TEXTUAL-PARAM-VALUE>
                <ECUC-NUMERICAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">/Defs/Mod/Act/Index</DEFINITION-REF>
                  <VALUE>3</VALUE>
                </ECUC-NUMERICAL-PARAM-VALUE>
                <ECUC-NUMERICAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">/Defs/Mod/Act/Twice</DEFINITION-REF>
                  <VALUE>1</VALUE>
                </ECUC-NUMERICAL-PARAM-VALUE>
                <ECUC-NUMERICAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">/Defs/Mod/Act/Twice</DEFINITION-REF>
                  <VALUE>2</VALUE>
                </ECUC-NUMERICAL-PARAM-VALUE>
              </PARAMETER-VALUES>
              <REFERENCE-VALUES>
                <ECUC-REFERENCE-VALUE>
                  <DEFINITION-REF DEST="ECUC-REFERENCE-DEF">/Defs/Mod/Act/Next</DEFINITION-REF>
                  <VALUE-REF DEST="ECUC-CONTAINER-VALUE">/Cfg/Mod/B</VALUE-REF>
                </ECUC-REFERENCE-VALUE>
              </REFERENCE-VALUES>
            </ECUC-CONTAINER-VALUE>
            <ECUC-CONTAINER-VALUE UUID="u2">
              <SHORT-NAME>B</SHORT-NAME>
              <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/Defs/Mod/B</DEFINITION-REF>
            </ECUC-CONTAINER-VALUE>
            <ECUC-CONTAINER-VALUE UUID="u3">
              <SHORT-NAME>C</SHORT-NAME>
              <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/Defs/Mod/C</DEFINITION-REF>
            </ECUC-CONTAINER-VALUE>
          </CONTAINERS>
        </ECUC-MODULE-CONFIGURATION-VALUES>
      </ELEMENTS>
    </AR-PACKAGE>
  </AR-PACKAGES>
</AUTOSAR>
'

fn set_dir() string {
	return os.join_path(os.temp_dir(), 'arxscope_setvalues_test_${os.getpid()}')
}

fn testsuite_end() {
	os.rmdir_all(set_dir()) or {}
}

// set_model writes set_xml to a fresh file and loads it
fn set_model(name string) (Model, string) {
	dir := set_dir()
	os.mkdir_all(dir) or { panic(err) }
	path := os.join_path(dir, name)
	os.write_file(path, set_xml) or { panic(err) }
	mut m := Model.new()
	m.load(path) or { panic(err) }
	return m, path
}

fn test_line_format_round_trips() {
	for v in ['A_Init(&cfg[0])', 'say "hi"\\now', 'tab\there\nnew', 'ü€', ''] {
		line := format_value_edit('/P/C/D', v)
		got := parse_value_edits(line, 't') or { panic(err) }
		assert got.len == 1
		assert got[0].path == '/P/C/D'
		assert got[0].value == v, line
	}
}

fn test_parse_skips_comments_and_reports_bad_lines() {
	got := parse_value_edits('# made by arxscope_ui\n\n/P/C/D = "x"\n', 't') or { panic(err) }
	assert got.len == 1 && got[0].line == 3
	if _ := parse_value_edits('/P/C/D = x', 't') {
		assert false, 'unquoted text accepted'
	}
	if _ := parse_value_edits('P/C/D = "x"', 't') {
		assert false, 'relative path accepted'
	}
}

fn test_set_writes_only_the_changed_values() {
	m, path := set_model('a.arxml')
	edits := parse_value_edits('/Cfg/Mod/Act/Fn = "A_Init(&A_Config[0])"
/Cfg/Mod/Act/Index = "3"
/Cfg/Mod/Act/Next = "/Cfg/Mod/C"
', 't') or { panic(err) }
	changes := m.plan_value_edits(edits, 't') or { panic(err) }
	assert changes.len == 3
	assert changes.filter(!it.unchanged()).len == 2 // Index already is 3
	written := m.write_value_changes(changes) or { panic(err) }
	assert written == [path]
	got := os.read_file(path) or { panic(err) }
	want := set_xml.replace('A_Init(NULL_PTR)', 'A_Init(&amp;A_Config[0])').replace('/Cfg/Mod/B</VALUE-REF>',
		'/Cfg/Mod/C</VALUE-REF>')
	assert got == want // comments, indentation and UUIDs as they were
	// applied again: nothing to change
	mut m2 := Model.new()
	m2.load(path) or { panic(err) }
	again := m2.plan_value_edits(edits, 't') or { panic(err) }
	assert again.all(it.unchanged())
}

fn test_later_line_for_a_path_wins() {
	m, _ := set_model('b.arxml')
	edits := parse_value_edits('/Cfg/Mod/Act/Fn = "X()"\n/Cfg/Mod/Act/Fn = "Y()"\n', 't') or {
		panic(err)
	}
	changes := m.plan_value_edits(edits, 't') or { panic(err) }
	assert changes.len == 1 && changes[0].edit.value == 'Y()'
}

fn test_plan_refuses_and_names_every_bad_line() {
	m, _ := set_model('c.arxml')
	edits := parse_value_edits('/Cfg/Mod/Act/Fn = "ok()"
/Cfg/Mod/Nope/Fn = "x"
/Cfg/Mod/Act/Missing = "x"
/Cfg/Mod/Act/Twice = "5"
/Cfg/Mod/Act/Next = "/Cfg/Mod/Gone"
/Cfg/Mod/Act/Next = "/Cfg/Mod"
', 't') or { panic(err) }
	if _ := m.plan_value_edits(edits, 't') {
		assert false, 'bad lines accepted'
	} else {
		msg := err.msg()
		assert msg.contains('t:2:') && msg.contains('no container')
		assert msg.contains('t:3:') && msg.contains('no value of definition Missing')
		assert msg.contains('t:4:') && msg.contains('2 values of definition Twice')
		// the later Next line replaces the earlier one: only it is checked
		assert !msg.contains('t:5:')
		assert msg.contains('t:6:') && msg.contains('DEST="ECUC-CONTAINER-VALUE"')
		assert !msg.contains('t:1:')
	}
}

fn test_value_path_names_a_value_as_edits_do() {
	m, _ := set_model('d.arxml')
	act := m.find('/Cfg/Mod/Act') or { panic('no Act') }
	d := m.doc(act)
	params := d.child_named(act.node, 'PARAMETER-VALUES')
	mut first := u32(0)
	for c in d.children(params) {
		if d.is_element(c) {
			first = c
			break
		}
	}
	assert m.value_path(Ref{ doc: act.doc, node: first }) == '/Cfg/Mod/Act/Fn'
	assert m.value_path(act) == ''
}
