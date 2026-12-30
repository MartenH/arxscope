module main

import arxml
import flatxml
import os

fn test_the_problems_panel_lists_a_uuid_on_several_elements() {
	mut app := &App{}
	app.m = arxml.Model.new()
	d := flatxml.parse_string('<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
<UNIT UUID="u1"><SHORT-NAME>A</SHORT-NAME></UNIT>
<UNIT UUID="u1"><SHORT-NAME>B</SHORT-NAME></UNIT>
<UNIT UUID="u1"><SHORT-NAME>C</SHORT-NAME></UNIT>
</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')!
	app.m.add(d)
	app.run_checks()
	g := app.groups.filter(it.title.starts_with('UUIDs that more than one element carries'))
	assert g.len == 1
	assert g[0].total == 1
	assert g[0].problems[0].text == '/P/A and /P/B and 1 more'
	assert g[0].problems[0].detail.starts_with('UUID u1 on 3 elements:\n/P/A  at ')
	assert app.m.path(g[0].problems[0].ref) == '/P/A'
}

fn test_the_connections_file_is_read_and_a_wrong_one_is_said() {
	file := os.join_path(os.vtmp_dir(), 'arxscope_connections_${os.getpid()}.toml')
	defer {
		os.rm(file) or {}
	}
	mut app := &App{}
	assert app.connections() == arxml.CheckOptions{}
	os.write_file(file, 'service_connector = "Tool:Connector"')!
	set_buf(mut app.connections_buf, file)
	assert app.connections().service_connector == 'Tool:Connector'
	assert app.connections_err == ''
	os.write_file(file, 'other = "x"')!
	assert app.connections() == arxml.CheckOptions{}
	assert app.connections_err.contains('unknown setting `other`')
}
