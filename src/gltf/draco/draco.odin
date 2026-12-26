// Draco mesh decoding, through the C wrapper in native/ (scripts/native.sh).
package draco

foreign import lib {"../../../bin/native/libraster_native.a", "system:draco", "system:stdc++"}

Mesh :: struct {}

@(default_calling_convention = "c", link_prefix = "rdraco_")
foreign lib {
	// Nil if `data` is not a triangle mesh. Free the result with `free`.
	decode :: proc(data: [^]byte, size: uint) -> ^Mesh ---
	points :: proc(mesh: ^Mesh) -> u32 ---
	faces :: proc(mesh: ^Mesh) -> u32 ---
	// Writes faces * 3 point indices.
	indices :: proc(mesh: ^Mesh, out: [^]u32) ---
	// Writes points * components values of the glTF component type, packed.
	attribute :: proc(mesh: ^Mesh, unique_id: u32, component_type: i32, components: u32, out: [^]byte) -> b32 ---
	free :: proc(mesh: ^Mesh) ---
}
