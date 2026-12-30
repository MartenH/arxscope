// gen_arxml — write a synthetic ECUC configuration of about a given size, for benchmarks.
//
//   gen_arxml <out.arxml> <megabytes>
//
// The file has the shape of a real one (2-space indentation, ECUC values under AR-PACKAGEs of
// 1000 channels, DEFINITION-REFs into a module definition at the top, a DESC with entities on
// every 8th channel) and every reference in it resolves: each channel's VALUE-REF names an
// earlier channel. Deterministic: the same size gives the same bytes.
module main

import os
import strings

const per_package = 1000
const def_base = '/AUTOSAR/EcucDefs/Gen'
const header = '<?xml version="1.0" encoding="UTF-8"?>
<!-- Synthetic ECUC configuration written by arxscope cmd/gen_arxml. Not real data. -->
<AUTOSAR xmlns="http://autosar.org/schema/r4.0" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://autosar.org/schema/r4.0 AUTOSAR_4-3-0.xsd">
  <AR-PACKAGES>
    <AR-PACKAGE UUID="GEN:AUTOSAR">
      <SHORT-NAME>AUTOSAR</SHORT-NAME>
      <AR-PACKAGES>
        <AR-PACKAGE UUID="GEN:ECUCDEFS">
          <SHORT-NAME>EcucDefs</SHORT-NAME>
          <ELEMENTS>
            <ECUC-MODULE-DEF UUID="GEN:MOD">
              <SHORT-NAME>Gen</SHORT-NAME>
              <CONTAINERS>
                <ECUC-PARAM-CONF-CONTAINER-DEF UUID="GEN:SET">
                  <SHORT-NAME>GenConfigSet</SHORT-NAME>
                  <SUB-CONTAINERS>
                    <ECUC-PARAM-CONF-CONTAINER-DEF UUID="GEN:CH">
                      <SHORT-NAME>GenChannel</SHORT-NAME>
                      <PARAMETERS>
                        <ECUC-INTEGER-PARAM-DEF UUID="GEN:CH:ID">
                          <SHORT-NAME>GenChannelId</SHORT-NAME>
                        </ECUC-INTEGER-PARAM-DEF>
                        <ECUC-BOOLEAN-PARAM-DEF UUID="GEN:CH:PASSIVE">
                          <SHORT-NAME>GenPassive</SHORT-NAME>
                        </ECUC-BOOLEAN-PARAM-DEF>
                        <ECUC-FLOAT-PARAM-DEF UUID="GEN:CH:TIMEOUT">
                          <SHORT-NAME>GenTimeout</SHORT-NAME>
                        </ECUC-FLOAT-PARAM-DEF>
                      </PARAMETERS>
                      <REFERENCES>
                        <ECUC-REFERENCE-DEF UUID="GEN:CH:PEER">
                          <SHORT-NAME>GenPeerRef</SHORT-NAME>
                          <DESTINATION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">/AUTOSAR/EcucDefs/Gen/GenConfigSet/GenChannel</DESTINATION-REF>
                        </ECUC-REFERENCE-DEF>
                      </REFERENCES>
                      <SUB-CONTAINERS>
                        <ECUC-PARAM-CONF-CONTAINER-DEF UUID="GEN:PDU">
                          <SHORT-NAME>GenPdu</SHORT-NAME>
                          <PARAMETERS>
                            <ECUC-INTEGER-PARAM-DEF UUID="GEN:PDU:LEN">
                              <SHORT-NAME>GenPduLength</SHORT-NAME>
                            </ECUC-INTEGER-PARAM-DEF>
                          </PARAMETERS>
                        </ECUC-PARAM-CONF-CONTAINER-DEF>
                      </SUB-CONTAINERS>
                    </ECUC-PARAM-CONF-CONTAINER-DEF>
                  </SUB-CONTAINERS>
                </ECUC-PARAM-CONF-CONTAINER-DEF>
              </CONTAINERS>
            </ECUC-MODULE-DEF>
          </ELEMENTS>
        </AR-PACKAGE>
      </AR-PACKAGES>
    </AR-PACKAGE>
'
const footer = '  </AR-PACKAGES>
</AUTOSAR>
'

fn main() {
	if os.args.len != 3 {
		eprintln('usage: gen_arxml <out.arxml> <megabytes>')
		exit(2)
	}
	target := os.args[2].i64() * 1024 * 1024
	mut f := os.create(os.args[1]) or {
		eprintln(err)
		exit(1)
	}
	mut sb := strings.new_builder(1 << 21)
	mut written := i64(0)
	sb.write_string(header)
	mut k := 0
	for written + sb.len < target || k % per_package != 0 {
		if k % per_package == 0 {
			open_package(mut sb, k / per_package)
		}
		channel(mut sb, k)
		k++
		if k % per_package == 0 {
			close_package(mut sb)
		}
		if sb.len > 1 << 20 {
			written += sb.len
			f.write_string(sb.str()) or { panic(err) }
		}
	}
	sb.write_string(footer)
	written += sb.len
	f.write_string(sb.str()) or { panic(err) }
	f.close()
	println('${os.args[1]}: ${written} bytes, ${k} channels in ${k / per_package} packages')
}

fn pkg_name(p int) string {
	return 'Cfg_${p:04}'
}

fn channel_path(k int) string {
	return '/${pkg_name(k / per_package)}/Gen/GenConfigSet/GenChannel_${k:06}'
}

fn open_package(mut sb strings.Builder, p int) {
	sb.write_string('    <AR-PACKAGE UUID="GEN:PKG:${p}">
      <SHORT-NAME>${pkg_name(p)}</SHORT-NAME>
      <ELEMENTS>
        <ECUC-MODULE-CONFIGURATION-VALUES>
          <SHORT-NAME>Gen</SHORT-NAME>
          <DEFINITION-REF DEST="ECUC-MODULE-DEF">${def_base}</DEFINITION-REF>
          <CONTAINERS>
            <ECUC-CONTAINER-VALUE>
              <SHORT-NAME>GenConfigSet</SHORT-NAME>
              <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">${def_base}/GenConfigSet</DEFINITION-REF>
              <SUB-CONTAINERS>
')
}

fn close_package(mut sb strings.Builder) {
	sb.write_string('              </SUB-CONTAINERS>
            </ECUC-CONTAINER-VALUE>
          </CONTAINERS>
        </ECUC-MODULE-CONFIGURATION-VALUES>
      </ELEMENTS>
    </AR-PACKAGE>
')
}

fn param(mut sb strings.Builder, kind string, def string, value string) {
	sb.write_string('                    <ECUC-NUMERICAL-PARAM-VALUE>
                      <DEFINITION-REF DEST="${kind}">${def_base}/GenConfigSet/GenChannel/${def}</DEFINITION-REF>
                      <VALUE>${value}</VALUE>
                    </ECUC-NUMERICAL-PARAM-VALUE>
')
}

fn channel(mut sb strings.Builder, k int) {
	peer := if k == 0 { 0 } else { (k * 7919) % k }
	sb.write_string('                <ECUC-CONTAINER-VALUE UUID="GEN:CH:${k}">
                  <SHORT-NAME>GenChannel_${k:06}</SHORT-NAME>
                  <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">${def_base}/GenConfigSet/GenChannel</DEFINITION-REF>
')
	if k % 8 == 0 {
		sb.write_string('                  <DESC>
                    <L-2 L="EN">Channel ${k} &lt;synthetic&gt; &amp; generated, see &quot;gen_arxml&quot;.</L-2>
                  </DESC>
')
	}
	sb.write_string('                  <PARAMETER-VALUES>
')
	param(mut sb, 'ECUC-INTEGER-PARAM-DEF', 'GenChannelId', '${k % 256}')
	param(mut sb, 'ECUC-BOOLEAN-PARAM-DEF', 'GenPassive', if k % 3 == 0 { 'true' } else { 'false' })
	param(mut sb, 'ECUC-FLOAT-PARAM-DEF', 'GenTimeout', '0.0${k % 97 + 1}')
	sb.write_string('                  </PARAMETER-VALUES>
                  <REFERENCE-VALUES>
                    <ECUC-REFERENCE-VALUE>
                      <DEFINITION-REF DEST="ECUC-REFERENCE-DEF">${def_base}/GenConfigSet/GenChannel/GenPeerRef</DEFINITION-REF>
                      <VALUE-REF DEST="ECUC-CONTAINER-VALUE">${channel_path(peer)}</VALUE-REF>
                    </ECUC-REFERENCE-VALUE>
                  </REFERENCE-VALUES>
                  <SUB-CONTAINERS>
')
	for p in 0 .. 2 {
		sb.write_string('                    <ECUC-CONTAINER-VALUE>
                      <SHORT-NAME>GenPdu_${k:06}_${p}</SHORT-NAME>
                      <DEFINITION-REF DEST="ECUC-PARAM-CONF-CONTAINER-DEF">${def_base}/GenConfigSet/GenChannel/GenPdu</DEFINITION-REF>
                      <PARAMETER-VALUES>
                        <ECUC-NUMERICAL-PARAM-VALUE>
                          <DEFINITION-REF DEST="ECUC-INTEGER-PARAM-DEF">${def_base}/GenConfigSet/GenChannel/GenPdu/GenPduLength</DEFINITION-REF>
                          <VALUE>${8 * (p + 1)}</VALUE>
                        </ECUC-NUMERICAL-PARAM-VALUE>
                      </PARAMETER-VALUES>
                    </ECUC-CONTAINER-VALUE>
')
	}
	sb.write_string('                  </SUB-CONTAINERS>
                </ECUC-CONTAINER-VALUE>
')
}
