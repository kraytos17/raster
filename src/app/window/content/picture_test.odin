package content

import "core:testing"
import "src:asset"
import environments "src:environment"
import "src:framebuffer"
import "src:images"
import "src:texture"

@(private = "file")
destroy_image :: proc(image: ^Image) {
	switch &value in image {
	case texture.Texture:
		texture.destroy(&value)
	case Sky:
		environments.destroy_ibl(&value.environment)
	}
}

@(private = "file")
write_png :: proc(t: ^testing.T, dir, name: string, width, height: int) -> string {
	fb, err := framebuffer.init(width, height)
	testing.expect_value(t, err, framebuffer.Error.None)
	defer framebuffer.destroy(&fb)
	for &pixel in fb.color {
		pixel = 0xFF808080
	}
	png, ok := framebuffer.encode_png(&fb, width, height)
	testing.expect(t, ok, "png")
	defer delete(png)
	return write_file(t, dir, name, png[:])
}

@(test)
test_image_extensions_are_recognised :: proc(t: ^testing.T) {
	for path in ([]string{"a.hdr", "a.png", "a.jpg", "a.jpeg", "a.webp", "d/a.b.tga"}) {
		testing.expectf(t, is_image(path), "%s is an image", path)
	}
	for path in ([]string{"a.glb", "a.gltf", "png", "a.png.txt", "a.gif", ""}) {
		testing.expectf(t, !is_image(path), "%s is not", path)
	}
}

@(test)
test_images_are_pictures_or_panoramas_by_shape_or_request :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer remove_dir(dir)
	// Upper-case extensions count.
	wide := write_png(t, dir, "wide.PNG", 16, 8)
	square := write_png(t, dir, "square.png", 8, 8)

	Case :: struct {
		path:   string,
		kind:   Request_Kind,
		is_sky: bool,
	}
	cases := []Case {
		{wide, .Image, true},
		{wide, .Picture, false},
		{square, .Image, false},
		{square, .Panorama, true},
	}
	for c in cases {
		image, err := image_load({kind = c.kind, path = c.path, exposure = 1})
		defer destroy_image(&image)
		testing.expect_value(t, err, asset.Error.None)
		_, is_sky := image.(Sky)
		testing.expectf(t, is_sky == c.is_sky, "%s as %v", c.path, c.kind)
		if picture, ok := image.(texture.Texture); ok {
			testing.expect(t, len(picture.levels) > 0, "picture loaded")
		}
	}
}

@(test)
test_oversized_pictures_are_halved_to_fit :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer remove_dir(dir)
	pixels := make([]u32, 4098 * 2)
	defer delete(pixels)
	bytes, err := images.serialize_tga({width = 4098, height = 2, pixels = pixels})
	testing.expect_value(t, err, asset.Error.None)
	defer delete(bytes)
	path := write_file(t, dir, "big.tga", bytes)

	image, load_err := image_load({kind = .Picture, path = path})
	defer destroy_image(&image)
	testing.expect_value(t, load_err, asset.Error.None)
	picture, is_picture := image.(texture.Texture)
	testing.expect(t, is_picture && len(picture.levels) > 0, "a picture")
	if is_picture && len(picture.levels) > 0 {
		top := picture.levels[0]
		testing.expect_value(t, [2]int{top.width, top.height}, [2]int{2049, 1})
	}
}

@(test)
test_unreadable_images_are_errors :: proc(t: ^testing.T) {
	dir := make_dir(t)
	defer remove_dir(dir)
	garbage := []byte{'n', 'o', 't', ' ', 'a', 'n', ' ', 'i', 'm', 'a', 'g', 'e'}
	for name in ([]string{"bad.png", "bad.jpg", "bad.tga", "bad.hdr", "bad.webp"}) {
		path := write_file(t, dir, name, garbage)
		image, err := image_load({kind = .Image, path = path, exposure = 1})
		defer destroy_image(&image)
		testing.expectf(t, err != .None, "%s is rejected", name)
	}
	for name in ([]string{"absent.png", "absent.tga", "absent.hdr"}) {
		image, err := image_load({kind = .Image, path = name, exposure = 1})
		defer destroy_image(&image)
		testing.expectf(t, err == .FileNotFound, "%s: got %v", name, err)
	}
}
