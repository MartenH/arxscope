module main

import arxml
import os

fn test_files_are_listed_counted_shortened_and_filtered() {
	dir := os.join_path(os.vtmp_dir(), 'arxscope_files_${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'lib', 'Mod'))!
	defer {
		os.rmdir_all(dir) or {}
	}
	a := os.join_path(dir, 'app.arxml')
	b := os.join_path(dir, 'lib', 'Mod', 'Mod_bswmd.arxml')
	os.write_file(a, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>App</SHORT-NAME><ELEMENTS><X><SHORT-NAME>One</SHORT-NAME></X><X><SHORT-NAME>Two</SHORT-NAME></X></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')!
	os.write_file(b, '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>Lib</SHORT-NAME><ELEMENTS><M><SHORT-NAME>Mod</SHORT-NAME></M></ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>')!
	mut app := &App{}
	app.m = arxml.Model.new()
	app.m.load(a)!
	app.m.load(b)!
	app.build_files()
	assert app.file_rows.len == 2
	assert app.file_rows[0].elems == 3 // the package and its two elements
	assert app.file_rows[1].shown.ends_with('/lib/Mod/Mod_bswmd.arxml')
	assert app.file_shown == [0, 1]
	set_buf(mut app.file_filter, 'BSWMD lib')
	app.filter_files()
	assert app.file_shown == [1]
	app.show_file(0)
	assert app.xml.contains(a)
	assert app.xml.contains('2  /App')
}

fn test_search_matches_ignoring_case_in_place() {
	assert fold_contains('/Config/StbM/StbMTimeBase', 'stbm')
	assert fold_contains('/Config/StbM/StbMTimeBase', 'timebase')
	assert fold_contains('/A/B', '')
	assert !fold_contains('/A/B', 'c')
	assert !fold_contains('/A', '/a/b')
}
