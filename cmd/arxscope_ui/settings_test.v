module main

import os

fn test_settings_are_kept_only_in_the_file_the_app_names() {
	dir := os.join_path(os.vtmp_dir(), 'arxscope_settings_${os.getpid()}')
	defer {
		os.rmdir_all(dir) or {}
	}
	file := os.join_path(dir, 'ui.cfg')
	mut app := &App{
		settings: file
	}
	app.font_scale = 0.8
	set_buf(mut app.policy_buf, 'my.policy.toml')
	app.save_settings()

	mut next := &App{
		settings: file
	}
	set_buf(mut next.schema_buf, '/configured/schema')
	next.load_settings()
	assert next.font_scale == 0.8
	assert next.policy_buf.str() == 'my.policy.toml'
	// the first app had no schema directory: the configured one stays
	assert next.schema_buf.str() == '/configured/schema'

	// an app that names no file (every other test) writes none, the user's own least of all
	before := os.read_file(settings_file()) or { 'none' }
	mut plain := &App{}
	plain.font_scale = 1.5
	plain.save_settings()
	assert os.read_file(settings_file()) or { 'none' } == before
}

fn test_the_configured_schema_directory_is_not_kept_as_the_users_choice() {
	dir := os.join_path(os.vtmp_dir(), 'arxscope_schema_setting_${os.getpid()}')
	was := os.getenv_opt('ARXMODEL_SCHEMA_DIR')
	defer {
		os.rmdir_all(dir) or {}
		if v := was {
			os.setenv('ARXMODEL_SCHEMA_DIR', v, true)
		} else {
			os.unsetenv('ARXMODEL_SCHEMA_DIR')
		}
	}
	os.setenv('ARXMODEL_SCHEMA_DIR', '/old/schema', true)
	mut app := &App{
		settings: os.join_path(dir, 'ui.cfg')
	}
	set_buf(mut app.schema_buf, default_schema_dir())
	app.save_settings()
	// arxmodel's setting changes: the field follows it
	os.setenv('ARXMODEL_SCHEMA_DIR', '/new/schema', true)
	set_buf(mut app.schema_buf, default_schema_dir())
	app.load_settings()
	assert app.schema_buf.str() == '/new/schema'
	// one chosen in the field stays
	set_buf(mut app.schema_buf, '/chosen/schema')
	app.save_settings()
	set_buf(mut app.schema_buf, default_schema_dir())
	app.load_settings()
	assert app.schema_buf.str() == '/chosen/schema'
}
