package accesskit

import "core:c"
import "core:c/libc"
import "core:mem"
import "core:testing"
import "core:strings"

when ODIN_OS == .Windows {
	foreign import abi_probe "system:odin_accesskit_abi_probe.lib"
} else {
	foreign import abi_probe "system:odin_accesskit_abi_probe"
}
foreign abi_probe {
	accesskit_abi_action_data_make :: proc "c" (tag: c.int) -> Action_Data_ABI ---
	accesskit_abi_rect_round_trip :: proc "c" (value: Rect) -> Rect ---
	accesskit_abi_text_selection_round_trip :: proc "c" (value: Text_Selection) -> Text_Selection ---
}

@(test)
test_odin_c_aggregate_abi_round_trip :: proc(t: ^testing.T) {
	expected_rect := Rect{x0 = 1.25, y0 = -2.5, x1 = 640, y1 = 480.5}
	actual_rect := accesskit_abi_rect_round_trip(expected_rect)
	testing.expect(t,
		actual_rect.x0 == expected_rect.x0 &&
		actual_rect.y0 == expected_rect.y0 &&
		actual_rect.x1 == expected_rect.x1 &&
		actual_rect.y1 == expected_rect.y1,
		"Odin-to-C aggregate argument and C-to-Odin aggregate return must preserve Rect fields")

	expected_selection := Text_Selection{
		anchor = Text_Position{node = 0x0102030405060708, character_index = 17},
		focus = Text_Position{node = 0x1112131415161718, character_index = 29},
	}
	actual_selection := accesskit_abi_text_selection_round_trip(expected_selection)
	testing.expect(t,
		actual_selection.anchor.node == expected_selection.anchor.node &&
		actual_selection.anchor.character_index == expected_selection.anchor.character_index &&
		actual_selection.focus.node == expected_selection.focus.node &&
		actual_selection.focus.character_index == expected_selection.focus.character_index,
		"Odin-to-C aggregate argument and C-to-Odin aggregate return must preserve text selection fields")
}

@(test)
test_node_text_is_owned_by_accesskit_after_setter_returns :: proc(t: ^testing.T) {
	node, ok := node_create(ROLE_BUTTON)
	testing.expect(t, ok, "AccessKit should allocate a node")
	defer node_destroy(&node)

	bytes := [5]u8{'A', 'p', 'p', 'l', 'y'}
	node_set_label(&node, string(bytes[:]))
	bytes[0] = 'X'

	label := accesskit_node_label(node.raw)
	if label == nil {
		testing.expect(t, false, "AccessKit should return the node label")
		return
	}
	defer accesskit_string_free(label)
	testing.expect(
		t,
		libc.strcmp(label, cstring("Apply")) == 0,
		"node text setters should retain their own copy of the supplied bytes",
	)

	node_set_label(&node, "")
	empty_label := accesskit_node_label(node.raw)
	if empty_label == nil {
		testing.expect(t, false, "an explicitly empty label should remain present")
		return
	}
	defer accesskit_string_free(empty_label)
	testing.expect(
		t,
		libc.strcmp(empty_label, cstring("")) == 0,
		"empty text should be passed with a valid zero-length C string slice",
	)
}

@(test)
test_node_action_and_tree_update_transfer_ownership :: proc(t: ^testing.T) {
	root, root_ok := node_create(ROLE_WINDOW)
	button, button_ok := node_create(ROLE_BUTTON)
	testing.expect(t, root_ok && button_ok, "AccessKit should allocate both nodes")
	defer node_destroy(&root)
	defer node_destroy(&button)

	node_push_child(&root, Node_ID(2))
	node_add_action(&button, ACTION_CLICK)
	testing.expect(
		t,
		node_supports_action(&button, ACTION_CLICK),
		"the typed action should reach AccessKit's node",
	)
	node_set_label(&button, "Apply changes")
	node_set_value(&button, "Ready")
	node_set_description(&button, "Applies the current changes")
	node_set_bounds(&button, Rect{12, 24, 112, 56})
	node_set_disabled(&button, true)
	node_set_selected(&button, true)
	node_set_expanded(&button, false)

	tree, tree_ok := tree_info_create(Node_ID(1))
	testing.expect(t, tree_ok, "AccessKit should allocate tree info")
	defer tree_info_destroy(&tree)
	tree_info_set_toolkit_name(&tree, "Odin fixture")
	tree_info_set_toolkit_version(&tree, "0.1")

	update, update_ok := tree_update_create(2, Node_ID(1))
	testing.expect(t, update_ok, "AccessKit should allocate a tree update")
	defer tree_update_destroy(&update)
	testing.expect(t, tree_update_set_tree_info(&update, &tree), "tree info should transfer")
	testing.expect(t, tree.raw == nil, "transferred tree info handle should be cleared")
	debug_text := accesskit_tree_update_debug(update.raw)
	testing.expect(t, debug_text != nil, "transferred tree metadata should remain readable in the update")
	if debug_text != nil {
		testing.expect(t, strings.contains(string(debug_text), "Odin fixture"),
			"the update should retain tree metadata after the source handle is cleared")
		accesskit_string_free(debug_text)
	}

	testing.expect(t, tree_update_push_node(&update, Node_ID(1), &root), "root should transfer")
	testing.expect(t, root.raw == nil, "transferred root handle should be cleared")
	testing.expect(t, tree_update_push_node(&update, Node_ID(2), &button), "button should transfer")
	testing.expect(t, button.raw == nil, "transferred button handle should be cleared")

	// Taking the update is the handoff used by a native adapter. Free it here
	// through the pinned C API to verify the transfer also clears the Odin handle.
	raw_update := tree_update_take(&update)
	testing.expect(t, raw_update != nil, "taking the update should return its C handle")
	testing.expect(t, update.raw == nil, "transferred update handle should be cleared")
	if raw_update != nil { accesskit_tree_update_free(raw_update) }
}

@(test)
test_common_role_values_match_accesskit_0_23_1 :: proc(t: ^testing.T) {
	testing.expect(t, u8(ROLE_LIST_BOX) == 87, "list box role must match pinned AccessKit 0.23.1")
	testing.expect(t, u8(ROLE_LIST_BOX_OPTION) == 10, "list box option role must match pinned AccessKit 0.23.1")
	testing.expect(t, u8(ROLE_STATUS) == 116, "status role must match pinned AccessKit 0.23.1")
}

@(test)
test_node_setter_enum_values_match_accesskit_0_23_1 :: proc(t: ^testing.T) {
	testing.expect(t, u8(LIVE_OFF) == 0, "live off value must match AccessKit 0.23.1")
	testing.expect(t, u8(LIVE_POLITE) == 1, "live polite value must match AccessKit 0.23.1")
	testing.expect(t, u8(LIVE_ASSERTIVE) == 2, "live assertive value must match AccessKit 0.23.1")
	testing.expect(t, u8(TOGGLED_FALSE) == 0, "toggled false value must match AccessKit 0.23.1")
	testing.expect(t, u8(TOGGLED_TRUE) == 1, "toggled true value must match AccessKit 0.23.1")
	testing.expect(t, u8(TOGGLED_MIXED) == 2, "toggled mixed value must match AccessKit 0.23.1")
	testing.expect(t, u8(INVALID_TRUE) == 0, "invalid true value must match AccessKit 0.23.1")
	testing.expect(t, u8(INVALID_GRAMMAR) == 1, "invalid grammar value must match AccessKit 0.23.1")
	testing.expect(t, u8(INVALID_SPELLING) == 2, "invalid spelling value must match AccessKit 0.23.1")
	testing.expect(t, u8(ARIA_CURRENT_FALSE) == 0, "current false value must match AccessKit 0.23.1")
	testing.expect(t, u8(ARIA_CURRENT_TRUE) == 1, "current true value must match AccessKit 0.23.1")
	testing.expect(t, u8(ARIA_CURRENT_PAGE) == 2, "current page value must match AccessKit 0.23.1")
	testing.expect(t, u8(ARIA_CURRENT_STEP) == 3, "current step value must match AccessKit 0.23.1")
	testing.expect(t, u8(ARIA_CURRENT_LOCATION) == 4, "current location value must match AccessKit 0.23.1")
	testing.expect(t, u8(ARIA_CURRENT_DATE) == 5, "current date value must match AccessKit 0.23.1")
	testing.expect(t, u8(ARIA_CURRENT_TIME) == 6, "current time value must match AccessKit 0.23.1")
}

@(test)
test_typed_node_setters_reach_accesskit :: proc(t: ^testing.T) {
	node, ok := node_create(ROLE_TEXT_INPUT)
	testing.expect(t, ok, "AccessKit should allocate a text-input node")
	if !ok { return }
	defer node_destroy(&node)

	character_lengths := [3]u8{2, 3, 4}
	node_set_character_lengths(&node, character_lengths[:])
	node_set_text_selection(&node, Text_Selection{
		anchor = Text_Position{node = 7, character_index = 1},
		focus = Text_Position{node = 7, character_index = 2},
	})
	node_set_live(&node, LIVE_POLITE)
	node_set_live_atomic(&node)
	node_set_required(&node)
	node_set_read_only(&node)
	node_set_invalid(&node, INVALID_GRAMMAR)
	node_set_busy(&node)
	node_set_aria_current(&node, ARIA_CURRENT_PAGE)
	node_set_toggled(&node, TOGGLED_TRUE)
	node_set_position_in_set(&node, 2)
	node_set_size_of_set(&node, 5)
	node_set_min_numeric_value(&node, 0)
	node_set_max_numeric_value(&node, 10)
	node_set_numeric_value(&node, 4)
	node_set_numeric_value_step(&node, 0.5)
	testing.expect(t, node.raw != nil, "typed setters should keep the owned node valid")
}

@(test)
test_action_request_borrow_and_copy_preserves_text_after_source_changes :: proc(t: ^testing.T) {
	text_bytes := [12]u8{'s', 'e', 't', ' ', 'v', 'a', 'l', 'u', 'e', 0, 0, 0}
	text_cstring := cast(cstring)rawptr(&text_bytes[0])
	payload := Action_Data_ABI{tag = 1}
	payload.value[0] = u64(uintptr(rawptr(text_cstring)))
	abi_request := Action_Request_ABI{
		action = u8(ACTION_SET_VALUE),
		target_node = u64(Node_ID(42)),
		data = Optional_Action_Data_ABI{has_value = true, value = payload},
	}
	request := Action_Request{raw = rawptr(&abi_request)}

	view, view_ok := action_request_borrow(&request)
	testing.expect(t, view_ok, "borrowed action request should expose the ABI request")
	testing.expect(t, view.action == ACTION_SET_VALUE, "action kind should be preserved")
	testing.expect(t, view.target_node == Node_ID(42), "target node should be preserved")
	testing.expect(t, view.data_tag == ACTION_DATA_VALUE, "text payload tag should be preserved")

	owned, copy_ok := action_request_copy(view, context.allocator)
	testing.expect(t, copy_ok, "copying a borrowed text payload should succeed")
	defer owned_action_request_destroy(&owned)
	text_bytes[0] = 'X'
	testing.expect(t, owned.text_value == "set value", "owned snapshot must not alias the C payload")
}

failing_allocator_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	calls := cast(^int)allocator_data
	calls^ += 1
	#partial switch mode {
	case .Free, .Free_All: return nil, nil
	}
	return nil, .Out_Of_Memory
}

@(test)
test_failed_action_request_copy_retains_no_borrowed_pointer :: proc(t: ^testing.T) {
	text_bytes := [6]u8{'v', 'a', 'l', 'u', 'e', 0}
	payload := Action_Data_ABI{tag = 1}
	payload.value[0] = u64(uintptr(rawptr(&text_bytes[0])))
	payload.value[1] = 0x5a5a
	abi_request := Action_Request_ABI{
		action = u8(ACTION_SET_VALUE),
		target_node = u64(Node_ID(42)),
		data = Optional_Action_Data_ABI{has_value = true, value = payload},
	}
	request := Action_Request{raw = rawptr(&abi_request)}
	view, view_ok := action_request_borrow(&request)
	testing.expect(t, view_ok && view.text_value != nil)

	calls := 0
	failing := mem.Allocator{procedure = failing_allocator_proc, data = &calls}
	owned, copy_ok := action_request_copy(view, failing)
	testing.expect(t, !copy_ok, "a failed text allocation must report failure")
	testing.expect(t, calls > 0, "the copy must have tried the failing allocator")
	testing.expect(t, owned.payload.value == [4]u64{}, "a failed snapshot must not carry the borrowed text pointer")
	testing.expect(t, owned.text_value == "" && !owned.has_data, "a failed snapshot must be empty")
	testing.expect(t, owned.allocator.procedure == failing.procedure, "a failed snapshot keeps its allocator for destruction")

	// Destroying a failed snapshot, repeatedly, must free nothing and stay safe.
	calls = 0
	owned_action_request_destroy(&owned)
	owned_action_request_destroy(&owned)
	testing.expect(t, calls == 0, "destroying an empty snapshot must not free")

	// The same view still copies with a working allocator, and the copy keeps
	// every payload word except the borrowed pointer.
	copied, copied_ok := action_request_copy(view, context.allocator)
	defer owned_action_request_destroy(&copied)
	testing.expect(t, copied_ok && copied.text_value == "value")
	testing.expect(t, copied.payload.value[0] == 0 && copied.payload.value[1] == 0x5a5a)
}

@(test)
test_all_action_payloads_constructed_by_c_are_preserved :: proc(t: ^testing.T) {
    for tag in c.int(0)..<8 {
        payload := accesskit_abi_action_data_make(tag)
        abi := Action_Request_ABI{action=u8(ACTION_SET_VALUE), target_node=42,
            data=Optional_Action_Data_ABI{has_value=true, value=payload}}
        // Borrow the stack fixture; it is not a C-owned request to destroy.
        request := Action_Request{raw=&abi}
        view, valid := action_request_borrow(&request)
        testing.expect(t, valid && view.has_data && c.int(view.data_tag) == tag)
        owned, copied := action_request_copy(view, context.allocator)
        testing.expect(t, copied)
        switch Action_Data_Tag(tag) {
        case ACTION_DATA_CUSTOM_ACTION:
            testing.expect(t, owned.custom_action == -7)
        case ACTION_DATA_VALUE:
            testing.expect(t, owned.text_value == "copied text" && owned.payload.value[0] == 0)
        case ACTION_DATA_NUMERIC_VALUE:
            testing.expect(t, owned.numeric_value == -6.25, "numeric union payload must be reinterpreted as f64 bits")
        case ACTION_DATA_SCROLL_UNIT, ACTION_DATA_SCROLL_HINT:
            testing.expect(t, owned.payload.value[0] == 1)
        case ACTION_DATA_SCROLL_TO_POINT, ACTION_DATA_SET_SCROLL_OFFSET:
            testing.expect(t, transmute(f64)owned.payload.value[0] == 12.5 && transmute(f64)owned.payload.value[1] == -3.25)
        case ACTION_DATA_SET_TEXT_SELECTION:
            testing.expect(t, owned.payload.value == [4]u64{7,2,9,4})
        }
        owned_action_request_destroy(&owned)
    }
}

// expect_only_payload checks every accessor against one C-constructed payload:
// the matching accessor returns the C value and all others refuse it.
expect_only_payload :: proc(t: ^testing.T, request: $R, tag: Action_Data_Tag) {
	custom, custom_ok := action_request_custom_action(request)
	text, text_ok := action_request_text_value(request)
	number, number_ok := action_request_numeric_value(request)
	unit, unit_ok := action_request_scroll_unit(request)
	hint, hint_ok := action_request_scroll_hint(request)
	target, target_ok := action_request_scroll_target(request)
	offset, offset_ok := action_request_scroll_offset(request)
	selection, selection_ok := action_request_text_selection(request)

	testing.expect_value(t, custom_ok, tag == ACTION_DATA_CUSTOM_ACTION)
	testing.expect_value(t, text_ok, tag == ACTION_DATA_VALUE)
	testing.expect_value(t, number_ok, tag == ACTION_DATA_NUMERIC_VALUE)
	testing.expect_value(t, unit_ok, tag == ACTION_DATA_SCROLL_UNIT)
	testing.expect_value(t, hint_ok, tag == ACTION_DATA_SCROLL_HINT)
	testing.expect_value(t, target_ok, tag == ACTION_DATA_SCROLL_TO_POINT)
	testing.expect_value(t, offset_ok, tag == ACTION_DATA_SET_SCROLL_OFFSET)
	testing.expect_value(t, selection_ok, tag == ACTION_DATA_SET_TEXT_SELECTION)

	testing.expect_value(t, custom, custom_ok ? i32(-7) : 0)
	testing.expect_value(t, text, text_ok ? "copied text" : "")
	testing.expect_value(t, number, number_ok ? -6.25 : 0)
	testing.expect_value(t, unit, unit_ok ? SCROLL_UNIT_PAGE : Scroll_Unit(0))
	testing.expect_value(t, hint, hint_ok ? SCROLL_HINT_BOTTOM_RIGHT : Scroll_Hint(0))
	testing.expect_value(t, target, target_ok ? Point{12.5, -3.25} : Point{})
	testing.expect_value(t, offset, offset_ok ? Point{12.5, -3.25} : Point{})
	testing.expect_value(t, selection, selection_ok ? Text_Selection{{7, 2}, {9, 4}} : Text_Selection{})
}

@(test)
test_typed_payload_accessors_match_c_payloads :: proc(t: ^testing.T) {
	for tag in c.int(0)..<8 {
		abi := Action_Request_ABI{action = u8(ACTION_SET_VALUE), target_node = 42,
			data = Optional_Action_Data_ABI{has_value = true, value = accesskit_abi_action_data_make(tag)}}
		request := Action_Request{raw = &abi}
		view, view_ok := action_request_borrow(&request)
		testing.expect(t, view_ok)
		expect_only_payload(t, view, Action_Data_Tag(tag))
		owned, owned_ok := action_request_copy(view, context.allocator)
		testing.expect(t, owned_ok)
		defer owned_action_request_destroy(&owned)
		expect_only_payload(t, owned, Action_Data_Tag(tag))
	}
	// Tag 0 is a real payload, so a request without data must match nothing.
	NO_PAYLOAD :: Action_Data_Tag(-1)
	expect_only_payload(t, Borrowed_Action_Request{}, NO_PAYLOAD)
	expect_only_payload(t, Owned_Action_Request{}, NO_PAYLOAD)
}

@(test)
test_scroll_enum_accessors_read_one_byte_and_reject_unknown_values :: proc(t: ^testing.T) {
	UNSPECIFIED :: u64(0xdead_beef_cafe_ba00)
	view := Borrowed_Action_Request{has_data = true, data_tag = ACTION_DATA_SCROLL_HINT}
	view.payload.value[0] = UNSPECIFIED | u64(SCROLL_HINT_RIGHT_EDGE)
	hint, hint_ok := action_request_scroll_hint(view)
	testing.expect(t, hint_ok && hint == SCROLL_HINT_RIGHT_EDGE)
	view.payload.value[0] = u64(SCROLL_HINT_RIGHT_EDGE)+1
	_, hint_ok = action_request_scroll_hint(view)
	testing.expect(t, !hint_ok)

	view.data_tag = ACTION_DATA_SCROLL_UNIT
	view.payload.value[0] = UNSPECIFIED | u64(SCROLL_UNIT_PAGE)
	unit, unit_ok := action_request_scroll_unit(view)
	testing.expect(t, unit_ok && unit == SCROLL_UNIT_PAGE)
	view.payload.value[0] = u64(SCROLL_UNIT_PAGE)+1
	_, unit_ok = action_request_scroll_unit(view)
	testing.expect(t, !unit_ok)
}

@(test)
test_scroll_properties_round_trip_and_clear_independently :: proc(t: ^testing.T) {
	Property :: struct {
		get: proc(node: ^Node) -> (f64, bool),
		set: proc(node: ^Node, value: f64),
		clear: proc(node: ^Node),
	}
	properties := [?]Property{
		{node_scroll_x, node_set_scroll_x, node_clear_scroll_x},
		{node_scroll_x_min, node_set_scroll_x_min, node_clear_scroll_x_min},
		{node_scroll_x_max, node_set_scroll_x_max, node_clear_scroll_x_max},
		{node_scroll_y, node_set_scroll_y, node_clear_scroll_y},
		{node_scroll_y_min, node_set_scroll_y_min, node_clear_scroll_y_min},
		{node_scroll_y_max, node_set_scroll_y_max, node_clear_scroll_y_max},
	}
	node, node_ok := node_create(ROLE_SCROLL_VIEW)
	testing.expect(t, node_ok)
	defer node_destroy(&node)
	for property in properties {
		_, present := property.get(&node)
		testing.expect(t, !present, "a new node has no scroll properties")
	}
	// Distinct values catch a wrapper bound to the wrong property.
	for property, i in properties { property.set(&node, f64(i)*10.5-4) }
	for property, i in properties {
		value, present := property.get(&node)
		testing.expect(t, present && value == f64(i)*10.5-4)
	}
	for cleared, i in properties {
		cleared.clear(&node)
		for property, j in properties {
			_, present := property.get(&node)
			testing.expect_value(t, present, j > i)
		}
	}
	empty: Node
	node_set_scroll_x(&empty, 1)
	node_clear_scroll_x(&empty)
	_, present := node_scroll_x(&empty)
	testing.expect(t, !present, "a destroyed or empty node is ignored")
}
