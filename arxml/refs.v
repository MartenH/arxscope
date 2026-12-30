module arxml

// WrongKind is a reference whose DEST names another element kind than its target's.
pub struct WrongKind {
pub:
	ref    Ref
	target Ref
}

pub struct RefCheck {
pub:
	total    int
	resolved int
	// of the resolved: targets of the kind DEST names, DEST naming another element kind, and
	// no DEST; the rest name no element kind in these files (an abstract base type)
	dest_match int
	wrong_kind []WrongKind
	no_dest    int
	not_found  []Ref
	empty      []Ref
	relative   map[string]int // by BASE (REFERENCE-BASES are not read)
}

// check_references looks up every reference in the model.
// names_hold reports whether dest is an element name some document has, gathering the names
// into distinct on the first question.
fn (m &Model) names_hold(dest string, mut distinct map[string]bool) bool {
	if distinct.len == 0 {
		for d in m.docs {
			for id in 2 .. d.tab.len() {
				distinct[d.tab.name(u32(id))] = true
			}
		}
	}
	return dest in distinct
}

pub fn (m &Model) check_references() RefCheck {
	// an abstract base type (ECUC-DEFINITION-ELEMENT, ...) is never an element name; a DEST
	// that is one names another element kind than the target's. The element names, gathered
	// from every document's table, are only wanted for a DEST that matches no holder, which is
	// rare: gathered then, once.
	mut distinct := map[string]bool{}
	mut total := 0
	mut resolved := 0
	mut dest_match := 0
	mut wrong_kind := []WrongKind{}
	mut no_dest := 0
	mut not_found := []Ref{}
	mut empty := []Ref{}
	mut relative := map[string]int{}
	for di in 0 .. m.docs.len {
		for r in m.references(u32(di)) {
			total++
			t, status := m.lookup(r)
			match status {
				.resolved {
					resolved++
					dest := m.dest(r)
					if dest == '' {
						no_dest++
					} else if m.doc(t).name(t.node) == dest
						|| m.find_all(m.path(t)).any(m.doc(it).name(it.node) == dest) {
						// the first fragment's kind, or (rarely) a later fragment's
						dest_match++
					} else if m.names_hold(dest, mut distinct) {
						wrong_kind << WrongKind{
							ref:    r
							target: t
						}
					}
				}
				.not_found {
					not_found << r
				}
				.relative {
					base := m.doc(r).attr(r.node, 'BASE') or { '(default)' }
					relative[base]++
				}
				.empty {
					empty << r
				}
			}
		}
	}
	return RefCheck{
		total:      total
		resolved:   resolved
		dest_match: dest_match
		wrong_kind: wrong_kind
		no_dest:    no_dest
		not_found:  not_found
		empty:      empty
		relative:   relative
	}
}
