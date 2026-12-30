module arxml

import os
import toml

// CheckOptions names what a tool writes about connections beyond the AUTOSAR standard, which has
// no element for it: the GIDs of admin-data groups (SDG) whose SDX-REFs name a port as a chain of
// component prototypes and the port at its end. Empty: the standard alone. A connections file
// gives them, so no tool's names are in this module:
//
//   # tool.connections.toml
//   service_connector = "Tool:FarEnd"
//   unconnected       = "Tool:LeftOpen"
//
// An unknown setting, or a value that is not a string with text, is refused by name.
@[params]
pub struct CheckOptions {
pub:
	// On an ASSEMBLY-SW-CONNECTOR that lacks one of its two ends: the group names that end, often
	// at a prototype several compositions below the connector. In AUTOSAR both ends are direct
	// children of the connector's composition, and such a connector is dangling.
	service_connector string
	// On a composition: the group names a port that is unconnected on purpose.
	unconnected string
}

// load_connections reads the connections file at path.
pub fn load_connections(path string) !CheckOptions {
	text := os.read_file(path) or { return error('${path}: ${err.msg()}') }
	return parse_connections(text, path)
}

// parse_connections reads a connections file's text; path is what messages name.
pub fn parse_connections(text string, path string) !CheckOptions {
	doc := toml.parse_text(text) or { return error('${path}: ${err.msg()}') }
	mut service_connector, mut unconnected := '', ''
	for k, v in doc.to_any().as_map() {
		if k !in ['service_connector', 'unconnected'] {
			return error('${path}: unknown setting `${k}`')
		}
		if v !is string || v.string() == '' {
			return error('${path}: `${k}` takes a string')
		}
		if k == 'service_connector' {
			service_connector = v.string()
		} else {
			unconnected = v.string()
		}
	}
	return CheckOptions{
		service_connector: service_connector
		unconnected:       unconnected
	}
}
