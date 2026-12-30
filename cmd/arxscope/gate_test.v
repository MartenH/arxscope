module main

import arxml
import flatxml

const by_name_model = '<AUTOSAR><AR-PACKAGES><AR-PACKAGE><SHORT-NAME>P</SHORT-NAME><ELEMENTS>
<SENDER-RECEIVER-INTERFACE><SHORT-NAME>Level</SHORT-NAME></SENDER-RECEIVER-INTERFACE>
<APPLICATION-SW-COMPONENT-TYPE><SHORT-NAME>User</SHORT-NAME><PORTS><R-PORT-PROTOTYPE><SHORT-NAME>Level</SHORT-NAME>
<REQUIRED-INTERFACE-TREF DEST="SENDER-RECEIVER-INTERFACE">/P/Level</REQUIRED-INTERFACE-TREF></R-PORT-PROTOTYPE></PORTS></APPLICATION-SW-COMPONENT-TYPE>
</ELEMENTS></AR-PACKAGE></AR-PACKAGES></AUTOSAR>'

// A model without compositions has only the match by name: a baseline that left it out passed
// whatever was missing.
fn test_the_gate_has_what_the_match_by_name_finds() {
	mut m := arxml.Model.new()
	m.add(flatxml.parse_string(by_name_model)!)
	mut gate := Gate{}
	gate.add_by_name(m, m.check_ports_by_name())
	assert gate.keys() == ['by name unconnected: /P/User/Level']
}
