package scene

import "core:testing"

@(test)
test_resolve_variant_arg :: proc(t: ^testing.T) {
	names := []string{"Alpha", "Beta"}

	index, result := resolve_variant("", names)
	testing.expect_value(t, index, -1)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	index, result = resolve_variant("0", names)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	index, result = resolve_variant("1", names)
	testing.expect_value(t, index, 1)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	_, result = resolve_variant("2", names)
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)

	_, result = resolve_variant("-1", names)
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)

	index, result = resolve_variant("Beta", names)
	testing.expect_value(t, index, 1)
	testing.expect_value(t, result, Variant_Resolve.Ok)

	_, result = resolve_variant("Nope", names)
	testing.expect_value(t, result, Variant_Resolve.Unknown_Name)

	_, result = resolve_variant("0", nil)
	testing.expect_value(t, result, Variant_Resolve.Index_Out_Of_Range)
}
