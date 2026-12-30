module arxml

import flatxml
import os
import runtime

// On a slow filesystem (a Windows drive under WSL, a network share) finding and reading files
// costs far more than parsing them, and the cost is latency, not bandwidth: so directories are
// listed and files parsed by several threads at once. On
// such a drive the walk of a large build tree is many times faster this way.
pub struct LoadOptions {
pub:
	jobs int = default_jobs() // threads for listing directories and parsing files
	// Hidden directories and files (named .*) are skipped: VCS metadata, and the old copies that
	// editors keep (.history, .vscode). So are directories with these names.
	skip_dirs []string
	hidden    bool // enter hidden directories and read hidden files after all
}

fn default_jobs() int {
	n := runtime.nr_cpus()
	return if n < 1 {
		1
	} else if n > 16 {
		16
	} else {
		n
	}
}

struct Listing {
mut:
	dirs  []string
	files []string
}

// list_dir (listdir_nix.v, listdir_windows.v) lists one directory: its subdirectories, and its
// files whose name ends in .arxml (any case). Symbolic links to directories are not followed, so a
// link cannot make a cycle. The platforms differ only in how they read a directory; what is kept
// is decided here, once.

// skipped_name is an entry not looked at at all: `.` and `..`, and a hidden one unless asked for.
fn skipped_name(name string, opt LoadOptions) bool {
	return name == '.' || name == '..' || (name.starts_with('.') && !opt.hidden)
}

// keep files an entry that is not skipped: a directory to enter, or an ARXML file to read.
fn (mut out Listing) keep(name string, path string, is_dir bool, opt LoadOptions) {
	if is_dir {
		if name !in opt.skip_dirs {
			out.dirs << path
		}
	} else if name.to_lower().ends_with('.arxml') {
		out.files << path
	}
}

fn list_dirs(dirs []string, opt LoadOptions) []Listing {
	return dirs.map(list_dir(it, opt))
}

// find_files expands each directory in paths into the .arxml files below it, sorted; a path
// that is not a directory is kept as given.
pub fn find_files(paths []string, opt LoadOptions) []string {
	jobs := if opt.jobs < 1 { 1 } else { opt.jobs }
	mut out := []string{}
	for p in paths {
		if !os.is_dir(p) {
			out << p
			continue
		}
		mut found := []string{}
		mut level := [p.trim_right('/')]
		for level.len > 0 {
			mut threads := []thread []Listing{}
			for k in 0 .. jobs {
				mut chunk := []string{}
				for i := k; i < level.len; i += jobs {
					chunk << level[i]
				}
				if chunk.len > 0 {
					threads << spawn list_dirs(chunk, opt)
				}
			}
			mut next := []string{}
			for listings in threads.wait() {
				for l in listings {
					found << l.files
					next << l.dirs
				}
			}
			level = next.clone()
		}
		found.sort()
		out << found
	}
	return out
}

struct Parsed {
	index int
	doc   &flatxml.Doc = unsafe { nil }
	err   string
}

fn parse_some(files []string, indexes []int) []Parsed {
	mut out := []Parsed{}
	for i in indexes {
		if d := flatxml.parse_file(files[i]) {
			out << Parsed{
				index: i
				doc:   d
			}
		} else {
			out << Parsed{
				index: i
				err:   err.msg()
			}
		}
	}
	return out
}

// load_files parses files on several threads and adds them in the order given, so document
// numbers, and which fragment of a path comes first, do not depend on the threads. If any file
// fails to parse, none is added and the error lists every failure.
pub fn (mut m Model) load_files(files []string, opt LoadOptions) ! {
	for d in parse_files(files, opt)! {
		m.add(d)
	}
}

// parse_files parses files on several threads, returning the documents in the order given. If
// any file fails, the others are freed and the error lists every failure, sorted.
pub fn parse_files(files []string, opt LoadOptions) ![]&flatxml.Doc {
	mut threads := []thread []Parsed{}
	jobs := if opt.jobs < 1 { 1 } else { opt.jobs }
	for k in 0 .. jobs {
		mut idx := []int{}
		for i := k; i < files.len; i += jobs {
			idx << i
		}
		if idx.len > 0 {
			threads << spawn parse_some(files, idx)
		}
	}
	mut docs := []&flatxml.Doc{len: files.len, init: unsafe { nil }}
	mut errors := []string{}
	for batch in threads.wait() {
		for p in batch {
			if p.err != '' {
				errors << p.err
			} else {
				docs[p.index] = p.doc
			}
		}
	}
	if errors.len > 0 {
		for mut d in docs {
			if !isnil(d) {
				d.free()
			}
		}
		errors.sort()
		return error(errors.join('\n'))
	}
	return docs
}
