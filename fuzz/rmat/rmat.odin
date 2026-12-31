package rmat

import common "../common"
import "base:runtime"
import "core:fmt"
import "core:os"
import environments "src:environment"
import materials "src:material"

@(export, link_name = "LLVMFuzzerInitialize")
initialize :: proc "c" (argc: ^i32, argv: ^[^]cstring) -> i32 {
	return common.initialize(argc, argv)
}

@(export, link_name = "LLVMFuzzerTestOneInput")
test_one :: proc "c" (data: [^]u8, size: uint) -> i32 {
	return common.test_one(data, size, target)
}

@(init)
setup_fixtures :: proc "contextless" () {
	context = runtime.default_context()
	dir := common.temp_dir()
	levels := [5]string {
		dir,
		parent(dir),
		parent(parent(dir)),
		parent(parent(parent(dir))),
		parent(parent(parent(parent(dir)))),
	}

	png, png_err := os.read_entire_file("assets/textures/checker.png", context.temp_allocator)
	tga, tga_err := os.read_entire_file("assets/textures/pbr_base.tga", context.temp_allocator)
	if png_err == nil && tga_err == nil {
		hdr := "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 2 +X 2\n"
		hdr_bytes := make([dynamic]byte, 0, len(hdr) + 16)
		defer delete(hdr_bytes)
		append(&hdr_bytes, ..transmute([]byte)hdr)
		for _ in 0 ..< 4 {
			append(&hdr_bytes, 128, 64, 32, 136)
		}

		ibl := "irradiance a.hdr\nspecular_mip a.hdr\n"
		for level in levels {
			_ = os.write_entire_file(fmt.tprintf("%s/a.png", level), png)
			_ = os.write_entire_file(fmt.tprintf("%s/a.tga", level), tga)
			_ = os.write_entire_file_from_bytes(fmt.tprintf("%s/a.hdr", level), hdr_bytes[:])
			_ = os.write_entire_file(fmt.tprintf("%s/a.ibl", level), transmute([]byte)ibl)
		}
	}
}

@(private = "file")
parent :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' {
			return path[:i]
		}
	}
	return path
}

target :: proc(data: []byte) {
	if len(data) == 0 {
		return
	}

	dir := common.temp_dir()
	if data[0] & 1 == 0 {
		material, err := materials.load_buffer(string(data[1:]), dir)
		if err != .None {
			return
		}

		defer materials.destroy(&material)
		check_f32(material.factors.metallic, 0, 1)
		check_f32(material.factors.perceptual_roughness, 0, 1)
		check_f32(material.tiling, 0, 1e30)
	} else {
		env, err := environments.load_buffer(string(data[1:]), dir)
		if err != .None {
			return
		}
		defer environments.destroy_ibl(&env)
	}
}

check_f32 :: proc(value, lo, hi: f32) {
	common.require(value == value, "factor is not NaN")
	common.require(value >= lo && value <= hi, "factor in range")
}
