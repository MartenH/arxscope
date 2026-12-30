module arxml

import flatxml
import strings

// write_xml writes node i of d as XML, indented by depth (-1: no indentation or newlines), from
// the raw source spans: text and values are already escaped there, so nothing is decoded or
// re-encoded. flatxml's own writers keep the source's layout; this one re-indents, so two
// fragments compare line by line whatever their files' layout.
pub fn write_xml(d &flatxml.Doc, i u32, mut sb strings.Builder, depth int) {
	pretty := depth >= 0
	if pretty {
		sb.write_string('  '.repeat(depth))
	}
	if d.is_text(i) {
		write_text(d, i, mut sb)
		return
	}
	sb.write_u8(`<`)
	sb.write_string(d.name(i))
	lo, hi := d.attr_range(i)
	for a := lo; a < hi; a++ {
		raw := d.attr_raw(a)
		q := if raw.contains('"') { `'` } else { `"` }
		sb.write_u8(` `)
		sb.write_string(d.attr_name(a))
		sb.write_u8(`=`)
		sb.write_u8(q)
		sb.write_string(raw)
		sb.write_u8(q)
	}
	children := d.children(i)
	if children.len == 0 && d.text_len[i] == 0 {
		sb.write_string('/>')
	} else if children.len == 0 {
		sb.write_u8(`>`)
		write_text(d, i, mut sb)
		sb.write_string('</${d.name(i)}>')
	} else if pretty && !children.any(d.is_text(it)) {
		sb.write_string('>\n')
		for c in children {
			write_xml(d, c, mut sb, depth + 1)
		}
		sb.write_string('  '.repeat(depth))
		sb.write_string('</${d.name(i)}>')
	} else {
		// mixed content: whitespace is content here, so no indentation inside
		sb.write_u8(`>`)
		for c in children {
			write_xml(d, c, mut sb, -1)
		}
		sb.write_string('</${d.name(i)}>')
	}
	if pretty {
		sb.write_u8(`\n`)
	}
}

fn write_text(d &flatxml.Doc, i u32, mut sb strings.Builder) {
	if d.is_cdata(i) {
		sb.write_string('<![CDATA[')
		sb.write_string(d.text_raw(i))
		sb.write_string(']]>')
	} else {
		sb.write_string(d.text_raw(i))
	}
}
