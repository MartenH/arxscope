module arxml

import os

// The POSIX listing: readdir's d_type says whether an entry is a directory without a stat per
// entry, which is what makes the walk fast on a slow filesystem (files.v). Windows' dirent has
// no d_type; listdir_windows.v is that platform's.

#include <dirent.h>

@[typedef]
struct C.DIR {}

struct C.dirent {
	d_type u8
	d_name [256]char
}

fn C.opendir(name &char) &C.DIR
fn C.readdir(d &C.DIR) &C.dirent
fn C.closedir(d &C.DIR) i32

fn list_dir(dir string, opt LoadOptions) Listing {
	mut out := Listing{}
	d := C.opendir(&char(dir.str))
	if isnil(d) {
		return out
	}
	for {
		e := C.readdir(d)
		if isnil(e) {
			break
		}
		name := unsafe { cstring_to_vstring(&char(&e.d_name[0])) }
		if skipped_name(name, opt) {
			continue
		}
		path := '${dir}/${name}'
		mut is_dir := e.d_type == u8(C.DT_DIR)
		if e.d_type == u8(C.DT_UNKNOWN) {
			// the filesystem does not say: ask, without following links
			is_dir = os.is_dir(path) && !os.is_link(path)
		}
		out.keep(name, path, is_dir, opt)
	}
	C.closedir(d)
	return out
}
