module main

fn kinds(rows []DiffRow) []string {
	return rows.map('${it.kind}:${it.a_no}:${it.b_no}')
}

fn test_changed_lines_pair_up_and_the_rest_stand_alone() {
	a := ['<A>', '<X>1</X>', '<Y>2</Y>', '</A>']
	b := ['<A>', '<X>1</X>', '<Y>3</Y>', '<Z/>', '</A>']
	rows := align_rows(a, b)
	assert kinds(rows) == ['same:1:1', 'same:2:2', 'changed:3:3', 'added:0:4', 'same:4:5']
	assert rows[2].a == '<Y>2</Y>'
	assert rows[2].b == '<Y>3</Y>'
}

fn test_removed_lines_stand_on_the_left() {
	rows := align_rows(['a', 'x', 'y', 'b'], ['a', 'b'])
	assert kinds(rows) == ['same:1:1', 'removed:2:0', 'removed:3:0', 'same:4:2']
}

fn test_same_content_is_all_same_rows() {
	rows := align_rows(['a', 'b'], ['a', 'b'])
	assert rows.all(it.kind == .same)
}

fn test_long_unchanged_runs_fold_around_the_changes() {
	a := ['1', '2', '3', '4', '5', '6', '7', '8', '9', '10']
	mut b := a.clone()
	b[8] = 'nine'
	folded := fold_rows(align_rows(a, b), 2)
	assert kinds(folded) == ['fold:6:0', 'same:7:7', 'same:8:8', 'changed:9:9', 'same:10:10']
}

fn test_position_comments_are_not_content() {
	assert content_lines('<!-- f.arxml:1:1 -->\n<A/>\n  <!-- x -->\n', false) == ['<A/>']
}

fn test_uuids_are_left_out_when_asked() {
	s := '<A UUID="1-2" X="y">\n<B UUID="3"/>'
	assert content_lines(s, true) == ['<A X="y">', '<B/>']
	assert content_lines(s, false) == ['<A UUID="1-2" X="y">', '<B UUID="3"/>']
}
