module arxml

import os

// The Windows listing. Its dirent has no d_type, so the POSIX listing (listdir_nix.v) does not
// compile here; each entry is asked instead, without following links, as the POSIX one asks when
// d_type is unknown. An unreadable directory lists as empty, as opendir failing does there. Paths
// are joined with the platform's separator, as the POSIX listing's `/` is there: a path found
// below a directory reads like one the caller builds with os.join_path.
fn list_dir(dir string, opt LoadOptions) Listing {
	mut out := Listing{}
	names := os.ls(dir) or { return out }
	for name in names {
		if skipped_name(name, opt) {
			continue
		}
		path := os.join_path(dir, name)
		out.keep(name, path, os.is_dir(path) && !os.is_link(path), opt)
	}
	return out
}
