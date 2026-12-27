package lod

import "core:math"
import "core:testing"
import "src:camera"
import meshes "src:mesh"
import "src:vmath"

// A unit sphere of rows by 2 * rows quads.
@(private = "file")
sphere :: proc(rows: int) -> (mesh: meshes.Mesh) {
	columns := 2 * rows
	for row in 0 ..= rows {
		for column in 0 ..= columns {
			polar := math.PI * f32(row) / f32(rows)
			around := math.TAU * f32(column % columns) / f32(columns)
			n := vmath.Vec3 {
				math.sin(polar) * math.cos(around),
				math.cos(polar),
				math.sin(polar) * math.sin(around),
			}
			append(&mesh.positions, n)
			append(&mesh.normals, n)
			append(&mesh.uvs, vmath.Vec2{f32(column) / f32(columns), f32(row) / f32(rows)})
			if row < rows && column < columns {
				a := u32(row * (columns + 1) + column)
				b := a + u32(columns) + 1
				append(&mesh.indices, a, a + 1, b, a + 1, b + 1, b)
			}
		}
	}
	return mesh
}

@(test)
test_levels_get_coarser_and_stay_on_the_surface :: proc(t: ^testing.T) {
	dense, sparse := sphere(80), sphere(8)
	defer meshes.destroy(&dense)
	defer meshes.destroy(&sparse)
	chains := build({&dense, &sparse})
	defer delete(chains)
	defer for &chain in chains {
		destroy(&chain)
	}
	testing.expect_value(t, len(chains[1].levels), 0)
	testing.expect(t, len(chains[0].levels) >= 2, "a dense mesh has levels")

	count, error := len(dense.indices), f32(0)
	for level, i in chains[0].levels {
		testing.expectf(t, len(level.indices) < count, "level %d is smaller", i)
		testing.expect_value(t, len(level.indices) % 3, 0)
		testing.expectf(t, level.error > error, "level %d: error %v", i, level.error)
		count, error = len(level.indices), level.error
		for corner := 0; corner < len(level.indices); corner += 3 {
			// A chord strays most in its middle.
			middle: vmath.Vec3
			for index in level.indices[corner:corner + 3] {
				testing.expect(t, int(index) < len(dense.positions), "index in range")
				middle += dense.positions[index] / 3
			}
			testing.expectf(t, vmath.length(middle) > 0.9, "level %d dents the sphere", i)
		}
	}
}

@(test)
test_selection_follows_the_distance :: proc(t: ^testing.T) {
	levels := [?]Level{{error = 0.001}, {error = 0.01}, {error = 0.1}}
	chain := Chain {
		radius = 1,
	}
	append(&chain.levels, ..levels[:])
	defer delete(chain.levels)
	// A pixel is 1/500 of the distance from the sphere.
	cam := camera.Camera {
		fov_y = 2 * math.atan(f32(1)),
	}
	Case :: struct {
		distance: f32,
		level:    int, // -1 = the full mesh
	}
	for c in ([]Case{{0.5, -1}, {1.1, -1}, {3, 0}, {12, 1}, {200, 2}}) {
		cam.position = {0, 0, c.distance}
		got := select(&chain, cam, 1000, 0.5)
		want := &chain.levels[c.level] if c.level >= 0 else nil
		testing.expectf(t, got == want, "at %v: %v", c.distance, got)
	}
}
