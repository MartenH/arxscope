module arxml

import flatxml

// uuid_model is a model of the given documents, each the content of one AR-PACKAGE named P.
fn uuid_model(elements []string) Model {
	mut m := Model.new()
	for e in elements {
		d := flatxml.parse_string('<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>${e}</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>') or {
			panic(err)
		}
		m.add(d)
	}
	return m
}

// uuid_findings is each finding as `uuid: path path`.
fn uuid_findings(m &Model) []string {
	return m.check_uuids().map('${it.uuid}: ${it.at.map(m.path(it)).join(' ')}')
}

fn test_a_uuid_on_two_paths_is_a_finding_and_on_one_split_element_is_not() {
	m := uuid_model([
		'<UNIT UUID="u1"><SHORT-NAME>A</SHORT-NAME></UNIT>
		 <UNIT UUID="u1"><SHORT-NAME>B</SHORT-NAME></UNIT>
		 <UNIT UUID="u2"><SHORT-NAME>C</SHORT-NAME></UNIT>
		 <UNIT UUID=""><SHORT-NAME>D</SHORT-NAME></UNIT>
		 <UNIT UUID=""><SHORT-NAME>E</SHORT-NAME></UNIT>',
		// C again, as a second file gives it: one element
		'<UNIT UUID="u2"><SHORT-NAME>C</SHORT-NAME></UNIT>
		 <UNIT UUID="u1"><SHORT-NAME>F</SHORT-NAME></UNIT>',
	])
	assert uuid_findings(m) == ['u1: /P/A /P/B /P/F']
}

fn test_the_first_copy_of_an_element_gives_its_uuid() {
	m := uuid_model([
		'<UNIT UUID="u1"><SHORT-NAME>A</SHORT-NAME></UNIT>
		 <UNIT><SHORT-NAME>B</SHORT-NAME></UNIT>',
		// a later copy of A with B's UUID does not count; B's first copy has none, so its
		// second gives it
		'<UNIT UUID="u2"><SHORT-NAME>A</SHORT-NAME></UNIT>
		 <UNIT UUID="u2"><SHORT-NAME>B</SHORT-NAME></UNIT>
		 <UNIT UUID="u1"><SHORT-NAME>C</SHORT-NAME></UNIT>',
	])
	assert uuid_findings(m) == ['u1: /P/A /P/C']
}

fn test_a_sub_element_keeps_the_first_copy_s_uuid() {
	record := fn (uuid string) string {
		return '<IMPLEMENTATION-DATA-TYPE UUID="t"><SHORT-NAME>T</SHORT-NAME><SUB-ELEMENTS>
<IMPLEMENTATION-DATA-TYPE-ELEMENT UUID="${uuid}"><SHORT-NAME>e</SHORT-NAME></IMPLEMENTATION-DATA-TYPE-ELEMENT>
</SUB-ELEMENTS></IMPLEMENTATION-DATA-TYPE>'
	}
	m := uuid_model([record('u1'), record('u2') + '<UNIT UUID="u2"><SHORT-NAME>X</SHORT-NAME></UNIT>'])
	assert uuid_findings(m) == []
}

fn test_ecuc_values_and_definitions_are_not_looked_at() {
	m := uuid_model([
		'<ECUC-MODULE-CONFIGURATION-VALUES UUID="u1"><SHORT-NAME>Com</SHORT-NAME><CONTAINERS>
<ECUC-CONTAINER-VALUE UUID="u2"><SHORT-NAME>A</SHORT-NAME></ECUC-CONTAINER-VALUE>
<ECUC-CONTAINER-VALUE UUID="u2"><SHORT-NAME>B</SHORT-NAME></ECUC-CONTAINER-VALUE>
</CONTAINERS></ECUC-MODULE-CONFIGURATION-VALUES>
<ECUC-MODULE-DEF UUID="u1"><SHORT-NAME>ComDef</SHORT-NAME></ECUC-MODULE-DEF>',
	])
	assert uuid_findings(m) == []
}
