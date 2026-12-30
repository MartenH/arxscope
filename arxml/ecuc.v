module arxml

// Checks on ECUC values (a BSW configuration): valid to a tool, and usually a mistake
//   duplicates  a parameter value set twice, identically, in one container
//   untasked    an event-to-task mapping of a timing or background event with no task: the
//               runnable never runs
pub struct EcucFinding {
pub:
	container string // the container's path
	text      string
	at        Ref // the value, or the mapping container
}

pub struct EcucCheck {
pub:
	duplicates []EcucFinding
	untasked   []EcucFinding
}

// definition_name is the last segment of a value's or container's DEFINITION-REF.
fn (m &Model) definition_name(r Ref) string {
	return m.child_text(r, 'DEFINITION-REF').all_after_last('/')
}

const task_events = ['TIMING-EVENT', 'BACKGROUND-EVENT', 'BSW-TIMING-EVENT', 'BSW-BACKGROUND-EVENT']

pub fn (m &Model) check_ecuc() EcucCheck {
	mut dup := []EcucFinding{}
	mut untasked := []EcucFinding{}
	for c in m.elements('ECUC-CONTAINER-VALUE') {
		cname := m.short_name(c)
		mut seen := map[string]bool{}
		for w in m.kids(c, 'PARAMETER-VALUES') {
			for kind in ['ECUC-NUMERICAL-PARAM-VALUE', 'ECUC-TEXTUAL-PARAM-VALUE'] {
				for v in m.kids(w, kind) {
					def := m.child_text(v, 'DEFINITION-REF')
					value := m.child_text(v, 'VALUE')
					key := '${def}\n${value}'
					if key in seen {
						dup << EcucFinding{
							container: m.path(c)
							text:      '${cname}/${def.all_after_last('/')} = ${value}'
							at:        v
						}
					}
					seen[key] = true
				}
			}
		}
		cdef := m.definition_name(c)
		event_ref, task_ref := match cdef {
			'RteBswEventToTaskMapping' { 'RteBswEventRef', 'RteBswMappedToTaskRef' }
			'RteEventToTaskMapping' { 'RteEventRef', 'RteMappedToTaskRef' }
			else { '', '' }
		}
		if event_ref == '' {
			continue
		}
		mut event := ''
		mut has_task := false
		for w in m.kids(c, 'REFERENCE-VALUES') {
			for v in m.kids(w, 'ECUC-REFERENCE-VALUE') {
				name := m.definition_name(v)
				target := m.child_text(v, 'VALUE-REF')
				if name == task_ref && target != '' {
					has_task = true
				} else if name == event_ref && target != '' {
					event = target
				}
			}
		}
		if has_task || event == '' {
			continue
		}
		e := m.find(event) or { continue } // unresolved: the reference check reports it
		ekind := m.doc(e).name(e.node)
		if ekind in task_events {
			untasked << EcucFinding{
				container: m.path(c)
				text:      '${cname}  ${ekind} ${event.all_after_last('/')}'
				at:        c
			}
		}
	}
	return EcucCheck{
		duplicates: dup
		untasked:   untasked
	}
}
