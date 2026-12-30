module arxml

import os
import strings

const values_a = '<?xml version="1.0" encoding="UTF-8"?>
<AUTOSAR xmlns="http://autosar.org/schema/r4.0">
  <AR-PACKAGES>
    <AR-PACKAGE>
      <SHORT-NAME>Cfg</SHORT-NAME>
      <ELEMENTS>
        <ECUC-MODULE-CONFIGURATION-VALUES>
          <SHORT-NAME>Can</SHORT-NAME>
          <DEFINITION-REF DEST="ECUC-MODULE-DEF">/Defs/Can</DEFINITION-REF>
          <CONTAINERS>
            <ECUC-CONTAINER-VALUE>
              <SHORT-NAME>Ctrl_0</SHORT-NAME>
              <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/Defs/Can/Controller</DEFINITION-REF>
              <PARAMETER-VALUES>
                <ECUC-TEXTUAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-ENUMERATION-PARAM-DEF">/Defs/Can/Controller/Processing</DEFINITION-REF>
                  <VALUE>INTERRUPT</VALUE>
                </ECUC-TEXTUAL-PARAM-VALUE>
                <ECUC-TEXTUAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-STRING-PARAM-DEF">/Defs/Can/Controller/Note</DEFINITION-REF>
                  <VALUE>say "hi"</VALUE>
                </ECUC-TEXTUAL-PARAM-VALUE>
              </PARAMETER-VALUES>
              <REFERENCE-VALUES>
                <ECUC-REFERENCE-VALUE>
                  <DEFINITION-REF DEST="ECUC-REFERENCE-DEF">/Defs/Can/Controller/Counter</DEFINITION-REF>
                  <VALUE-REF DEST="ECUC-CONTAINER-VALUE">/Cfg/Os/Timer</VALUE-REF>
                </ECUC-REFERENCE-VALUE>
                <ECUC-INSTANCE-REFERENCE-VALUE>
                  <DEFINITION-REF DEST="ECUC-INSTANCE-REFERENCE-DEF">/Defs/Can/Controller/Port</DEFINITION-REF>
                  <VALUE-IREF>
                    <CONTEXT-ELEMENT-REF DEST="ROOT-SW-COMPOSITION-PROTOTYPE">/Sys/Root</CONTEXT-ELEMENT-REF>
                    <TARGET-REF DEST="R-PORT-PROTOTYPE">/Swc/A/In</TARGET-REF>
                  </VALUE-IREF>
                </ECUC-INSTANCE-REFERENCE-VALUE>
              </REFERENCE-VALUES>
              <SUB-CONTAINERS>
                <ECUC-CONTAINER-VALUE>
                  <SHORT-NAME>Baud</SHORT-NAME>
                  <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/Defs/Can/Controller/Baudrate</DEFINITION-REF>
                  <PARAMETER-VALUES>
                    <ECUC-NUMERICAL-PARAM-VALUE>
                      <DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">/Defs/Can/Controller/Baudrate/Kbps</DEFINITION-REF>
                      <VALUE>500</VALUE>
                    </ECUC-NUMERICAL-PARAM-VALUE>
                  </PARAMETER-VALUES>
                </ECUC-CONTAINER-VALUE>
              </SUB-CONTAINERS>
            </ECUC-CONTAINER-VALUE>
          </CONTAINERS>
        </ECUC-MODULE-CONFIGURATION-VALUES>
      </ELEMENTS>
    </AR-PACKAGE>
  </AR-PACKAGES>
</AUTOSAR>
'

// a second fragment of the module and of Ctrl_0, as a file of lower priority has them: it gives
// Processing again, differently, and a value the first does not give
const values_b = '<?xml version="1.0" encoding="UTF-8"?>
<AUTOSAR xmlns="http://autosar.org/schema/r4.0">
  <AR-PACKAGES>
    <AR-PACKAGE>
      <SHORT-NAME>Cfg</SHORT-NAME>
      <ELEMENTS>
        <ECUC-MODULE-CONFIGURATION-VALUES>
          <SHORT-NAME>Can</SHORT-NAME>
          <DEFINITION-REF DEST="ECUC-MODULE-DEF">/Defs/Can</DEFINITION-REF>
          <CONTAINERS>
            <ECUC-CONTAINER-VALUE>
              <SHORT-NAME>Ctrl_0</SHORT-NAME>
              <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/Defs/Can/Controller</DEFINITION-REF>
              <PARAMETER-VALUES>
                <ECUC-TEXTUAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-ENUMERATION-PARAM-DEF">/Defs/Can/Controller/Processing</DEFINITION-REF>
                  <VALUE>POLLING</VALUE>
                </ECUC-TEXTUAL-PARAM-VALUE>
                <ECUC-NUMERICAL-PARAM-VALUE>
                  <DEFINITION-REF DEST="ECUC-BOOLEAN-PARAM-DEF">/Defs/Can/Controller/Wakeup</DEFINITION-REF>
                  <VALUE>false</VALUE>
                </ECUC-NUMERICAL-PARAM-VALUE>
              </PARAMETER-VALUES>
            </ECUC-CONTAINER-VALUE>
          </CONTAINERS>
        </ECUC-MODULE-CONFIGURATION-VALUES>
      </ELEMENTS>
    </AR-PACKAGE>
  </AR-PACKAGES>
</AUTOSAR>
'

fn values_lines(opt EcucValueOptions) []string {
	dir := os.join_path(os.temp_dir(), 'arxscope_ecucvalues_test_${os.getpid()}')
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	mut m := Model.new()
	for name, text in {
		'a.arxml': values_a
		'b.arxml': values_b
	} {
		path := os.join_path(dir, name)
		os.write_file(path, text) or { panic(err) }
		m.load(path) or { panic(err) }
	}
	mut sb := strings.new_builder(1024)
	mut vals := m.ecuc_values(opt)
	for {
		v := vals.next() or { break }
		v.write(mut sb)
	}
	return sb.str().split_into_lines()
}

fn test_every_entry_with_its_definition() {
	assert values_lines() == [
		'module\t/Defs/Can\t/Cfg/Can',
		'container\t/Defs/Can/Controller\t/Cfg/Can/Ctrl_0',
		'param\t/Defs/Can/Controller/Processing\t/Cfg/Can/Ctrl_0/Processing = "INTERRUPT"',
		'param\t/Defs/Can/Controller/Note\t/Cfg/Can/Ctrl_0/Note = "say \\"hi\\""',
		'ref\t/Defs/Can/Controller/Counter\t/Cfg/Can/Ctrl_0/Counter = "/Cfg/Os/Timer"',
		'iref\t/Defs/Can/Controller/Port\t/Cfg/Can/Ctrl_0/Port = "/Swc/A/In"',
		'container\t/Defs/Can/Controller/Baudrate\t/Cfg/Can/Ctrl_0/Baud',
		'param\t/Defs/Can/Controller/Baudrate/Kbps\t/Cfg/Can/Ctrl_0/Baud/Kbps = "500"',
		// the second file: its module and container already listed, Processing given by the first
		'param\t/Defs/Can/Controller/Wakeup\t/Cfg/Can/Ctrl_0/Wakeup = "false"',
	]
}

fn test_all_lists_what_a_later_file_gives_again() {
	got := values_lines(all: true)
	assert got.filter(it.contains('/Processing = ')) == [
		'param\t/Defs/Can/Controller/Processing\t/Cfg/Can/Ctrl_0/Processing = "INTERRUPT"',
		'param\t/Defs/Can/Controller/Processing\t/Cfg/Can/Ctrl_0/Processing = "POLLING"',
	]
	assert got.len == values_lines().len + 1
}

fn test_a_value_line_is_an_edit_line() {
	line := values_lines().filter(it.contains('/Note = '))[0]
	edits := parse_value_edits(line.all_after_last('\t'), 't') or { panic(err) }
	assert edits[0].path == '/Cfg/Can/Ctrl_0/Note'
	assert edits[0].value == 'say "hi"'
}
