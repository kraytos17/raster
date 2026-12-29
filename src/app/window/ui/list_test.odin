package ui

import "core:testing"

@(test)
test_picker_scrolls_to_the_selection_and_its_heading :: proc(t: ^testing.T) {
	list: List
	defer list_destroy(&list)
	for i in 0 ..< 20 {
		append(&list.entries, Entry{name = "x", section = "a" if i < 10 else "b"})
	}
	list_filter(&list)
	list.visible = 5
	// Two headings and twenty entries.
	testing.expect_value(t, len(list.rows), 22)
	list_move(&list, 100)
	list_scroll(&list)
	testing.expect_value(t, list.selected, 21)
	testing.expect_value(t, list.first, 17)
	list_move(&list, -9)
	list_scroll(&list)
	testing.expect_value(t, list.selected, 12)
	testing.expect_value(t, list.first, 11)

	// The wheel may leave it out of view.
	list.first = 3
	list_scroll(&list)
	testing.expect_value(t, list.first, 3)
}
