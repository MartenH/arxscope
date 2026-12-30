// Value edits: ECUC parameter and reference values set by path, from lines `path = "text"`, the
// form `arxmodel values` prints. A path is the container's path, `/`, and the definition's last
// name (`/Cfg/Mod/Action/Callout/Function = "Mod_Init(NULL_PTR)"`);
// for a reference the text is the target's path. A file of such lines is a replayable record of
// edits: `arxscope set` applies one, and arxscope_ui writes one line per edit before applying it the
// same way, so the files after a replay are the files the GUI made.
//
// Applying is all or nothing: every line must name exactly one value in the loaded files (and a
// reference's target must be loaded, of the kind its DEST names), or nothing is written. A value
// that already has the text is left alone, so a record applies again without changes. Each
// changed file is written back whole, every byte no edit touched kept.
module arxml

import flatxml
import strings

// ValueEdit is one line of an edits file.
pub struct ValueEdit {
pub:
	path  string // the container's path, `/`, the definition's last name
	value string
	line  int // in its file, from 1 (0: not from a file)
}

// ValueChange is a value edit found in the model: the element holding the value, and its text.
pub struct ValueChange {
pub:
	edit ValueEdit
	at   Ref // the VALUE or VALUE-REF element
	old  string
}

// unchanged is whether the value already has the edit's text.
pub fn (c ValueChange) unchanged() bool {
	return c.old == c.edit.value
}

// parse_value_edits reads lines `path = "text"` (the text a TOML basic string); blank lines and
// lines starting with `#` are skipped. A later line for the same path wins when applied.
pub fn parse_value_edits(text string, source string) ![]ValueEdit {
	mut out := []ValueEdit{}
	for i, raw in text.split_into_lines() {
		line := raw.trim_space()
		if line == '' || line.starts_with('#') {
			continue
		}
		eq := line.index(' = ') or {
			return error('${source}:${i + 1}: not `path = "text"`')
		}
		path := line[..eq].trim_space()
		if !path.starts_with('/') {
			return error('${source}:${i + 1}: the path must start with /')
		}
		value := toml_basic_string(line[eq + 3..].trim_space()) or {
			return error('${source}:${i + 1}: ${err.msg()}')
		}
		out << ValueEdit{
			path:  path
			value: value
			line:  i + 1
		}
	}
	return out
}

// format_value_edit is the line for setting path to value.
pub fn format_value_edit(path string, value string) string {
	mut sb := strings.new_builder(path.len + value.len + 8)
	sb.write_string(path)
	sb.write_string(' = ')
	write_basic_string(mut sb, value)
	return sb.str()
}

// write_basic_string appends value as a TOML basic string, quotes included.
fn write_basic_string(mut sb strings.Builder, value string) {
	sb.write_u8(`"`)
	for r in value.runes() {
		match r {
			`"` { sb.write_string('\\"') }
			`\\` { sb.write_string('\\\\') }
			`\n` { sb.write_string('\\n') }
			`\t` { sb.write_string('\\t') }
			`\r` { sb.write_string('\\r') }
			else {
				if r < 0x20 || r == 0x7f {
					sb.write_string('\\u${u32(r):04X}')
				} else {
					sb.write_string(r.str())
				}
			}
		}
	}
	sb.write_u8(`"`)
}

// toml_basic_string decodes s, a TOML basic string with its quotes.
fn toml_basic_string(s string) !string {
	if s.len < 2 || s[0] != `"` || s[s.len - 1] != `"` {
		return error('the text must be a double-quoted string')
	}
	body := s[1..s.len - 1]
	mut sb := strings.new_builder(body.len)
	mut i := 0
	for i < body.len {
		c := body[i]
		if c == `"` {
			return error('a " inside the text must be written \\"')
		}
		if c != `\\` {
			sb.write_u8(c)
			i++
			continue
		}
		if i + 1 >= body.len {
			return error('the text ends in a lone \\')
		}
		e := body[i + 1]
		i += 2
		match e {
			`"` { sb.write_u8(`"`) }
			`\\` { sb.write_u8(`\\`) }
			`n` { sb.write_u8(`\n`) }
			`t` { sb.write_u8(`\t`) }
			`r` { sb.write_u8(`\r`) }
			`b` { sb.write_u8(8) }
			`f` { sb.write_u8(12) }
			`u`, `U` {
				n := if e == `u` { 4 } else { 8 }
				if i + n > body.len {
					return error('\\${e.ascii_str()} needs ${n} hex digits')
				}
				hex := body[i..i + n]
				if !hex.bytes().all(it.is_hex_digit()) {
					return error('\\${e.ascii_str()}${hex}: not hex')
				}
				sb.write_string(rune(u32(('0x' + hex).parse_uint(16, 32) or { 0 })).str())
				i += n
			}
			else {
				return error('unknown escape \\${e.ascii_str()}')
			}
		}
	}
	return sb.str()
}

// plan_value_edits finds each edit's value. A later edit of the same path replaces an earlier
// one. Fails, listing every line at fault, when a line names no value or several, a value of a
// kind this does not set, or a reference target that is not loaded or not of the DEST kind.
pub fn (m &Model) plan_value_edits(edits []ValueEdit, source string) ![]ValueChange {
	mut last := map[string]int{}
	for i, e in edits {
		last[e.path] = i
	}
	mut out := []ValueChange{}
	mut faults := []string{}
	for i, e in edits {
		if last[e.path] != i {
			continue
		}
		c := m.plan_value_edit(e) or {
			faults << '${source}:${e.line}: ${e.path}: ${err.msg()}'
			continue
		}
		out << c
	}
	if faults.len > 0 {
		return error(faults.join('\n'))
	}
	return out
}

fn (m &Model) plan_value_edit(e ValueEdit) !ValueChange {
	container := e.path.all_before_last('/')
	def := e.path.all_after_last('/')
	if def.contains('#') || def.contains('[') || container.contains('#') {
		return error('only ECUC parameter and reference values without variation points are set')
	}
	frags := m.find_all(container)
	if frags.len == 0 {
		return error('no container ${container} in the loaded files')
	}
	mut found := []Ref{}
	for f in frags {
		d := m.doc(f)
		for list in ['PARAMETER-VALUES', 'REFERENCE-VALUES'] {
			l := d.child_named(f.node, list)
			if l == 0 {
				continue
			}
			for p in d.children(l) {
				if d.is_element(p)
					&& d.text(d.child_named(p, 'DEFINITION-REF')).trim_space().all_after_last('/') == def {
					found << Ref{
						doc:  f.doc
						node: p
					}
				}
			}
		}
	}
	if found.len == 0 {
		return error('the container has no value of definition ${def}')
	}
	if found.len > 1 {
		return error('${found.len} values of definition ${def} (${found.map(m.pos(it)).join(', ')}): which one is not said by the path')
	}
	p := found[0]
	d := m.doc(p)
	kind := d.name(p.node)
	vname := match kind {
		'ECUC-NUMERICAL-PARAM-VALUE', 'ECUC-TEXTUAL-PARAM-VALUE' {
			'VALUE'
		}
		'ECUC-REFERENCE-VALUE' {
			'VALUE-REF'
		}
		else {
			return error('a ${kind} is not set by this')
		}
	}
	v := d.child_named(p.node, vname)
	if v == 0 {
		return error('${m.pos(p)}: the value has no ${vname} element to set')
	}
	if vname == 'VALUE-REF' {
		t := m.find(e.value) or { return error('the target ${e.value} is not in the loaded files') }
		dest := d.attr(v, 'DEST') or { '' }
		tk := m.doc(t).name(t.node)
		if dest != '' && dest != tk {
			return error('the target ${e.value} is a ${tk}, the reference a DEST="${dest}"')
		}
	}
	return ValueChange{
		edit: e
		at:   Ref{
			doc:  p.doc
			node: v
		}
		old:  d.text(v).trim_space().clone()
	}
}

// write_value_changes writes the changes that change something, each file once, back to its own
// path; the files written, in load order.
pub fn (m &Model) write_value_changes(changes []ValueChange) ![]string {
	mut edits := map[u32]&flatxml.Edit{}
	for c in changes {
		if c.unchanged() {
			continue
		}
		mut e := edits[c.at.doc] or {
			x := m.docs[c.at.doc].edit()
			edits[c.at.doc] = x
			x
		}
		e.set_text(e.node(c.at.node), c.edit.value)!
	}
	mut keys := edits.keys()
	keys.sort()
	mut written := []string{}
	for k in keys {
		e := edits[k] or { continue }
		e.write_file(m.docs[k].path)!
		written << m.docs[k].path
	}
	return written
}

// value_path is the path an edit names the ECUC parameter or reference value p by: its
// container's path, `/`, the definition's last name ('' when p is not one).
pub fn (m &Model) value_path(p Ref) string {
	d := m.doc(p)
	if d.name(p.node) !in ['ECUC-NUMERICAL-PARAM-VALUE', 'ECUC-TEXTUAL-PARAM-VALUE',
		'ECUC-REFERENCE-VALUE'] {
		return ''
	}
	c := m.parent_identifiable(p) or { return '' }
	def := d.text(d.child_named(p.node, 'DEFINITION-REF')).trim_space().all_after_last('/')
	if def == '' {
		return ''
	}
	return '${m.path(c)}/${def}'
}
