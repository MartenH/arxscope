// baseline_encoding_xml — the same job as `arxscope stats` with vlib's encoding.xml, for comparison.
//
//   baseline_encoding_xml <file>
//
// Parse into encoding.xml's DOM, index every identifiable element by path, and resolve every
// reference: the straightforward way with vlib, a DOM and a map from path to element.
module main

import encoding.xml
import os
import time

fn lname(n xml.XMLNode) string {
	return n.name.all_after_last(':')
}

fn child(n xml.XMLNode, name string) ?xml.XMLNode {
	for c in n.children {
		if c is xml.XMLNode {
			if lname(c) == name {
				return c
			}
		}
	}
	return none
}

fn el_text(n xml.XMLNode) string {
	mut s := ''
	for c in n.children {
		if c is string {
			s += c
		}
	}
	return s.trim_space()
}

struct Reader {
mut:
	by_path map[string]xml.XMLNode
	refs    []xml.XMLNode
}

fn (mut r Reader) index_node(n xml.XMLNode, parent string) {
	mut path := parent
	if sn := child(n, 'SHORT-NAME') {
		path = '${parent}/${el_text(sn)}'
		r.by_path[path] = n
	}
	t := lname(n)
	if (t.ends_with('-REF') || t.ends_with('-TREF')) && 'DEST' in n.attributes {
		r.refs << n
	}
	for c in n.children {
		if c is xml.XMLNode {
			r.index_node(c, path)
		}
	}
}

fn main() {
	if os.args.len != 2 {
		eprintln('usage: baseline_encoding_xml <file>')
		exit(2)
	}
	mut sw := time.new_stopwatch()
	text := os.read_file(os.args[1]) or { panic(err) }
	read_t := sw.elapsed()
	sw.restart()
	doc := xml.XMLDocument.from_string(text) or { panic(err) }
	parse_t := sw.elapsed()
	sw.restart()
	mut r := Reader{}
	r.index_node(doc.root, '')
	index_t := sw.elapsed()
	sw.restart()
	mut resolved := 0
	for ref in r.refs {
		if el_text(ref) in r.by_path {
			resolved++
		}
	}
	refs_t := sw.elapsed()
	println('read ${read_t.milliseconds()} ms, parse ${parse_t.milliseconds()} ms, index ${index_t.milliseconds()} ms (${r.by_path.len} paths), refs ${refs_t.milliseconds()} ms (${resolved} of ${r.refs.len} resolved)')
}
