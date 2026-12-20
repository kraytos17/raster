package main

import "core:testing"

@(test)
test_resolve_variant_arg :: proc(t: ^testing.T) {
	names := []string{"Alpha", "Beta"}

	index, result := resolve_variant_arg("", names)
	testing.expect_value(t, index, -1)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	index, result = resolve_variant_arg("0", names)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	index, result = resolve_variant_arg("1", names)
	testing.expect_value(t, index, 1)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	_, result = resolve_variant_arg("2", names)
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)

	_, result = resolve_variant_arg("-1", names)
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)

	index, result = resolve_variant_arg("Beta", names)
	testing.expect_value(t, index, 1)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	_, result = resolve_variant_arg("Nope", names)
	testing.expect_value(t, result, Variant_Resolve.Unknown_Name)

	_, result = resolve_variant_arg("0", nil)
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)
}
