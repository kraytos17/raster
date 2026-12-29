package backdrop

// The floor under a scene and how much it is denied the sky.

import "core:math"
import "src:gltf"
import meshes "src:mesh"
import "src:vmath"

@(private)
CONTACT_SIZE :: 192

// The floor under a scene: where it is and how much of the sky each point of it
// is denied by the geometry standing on it.
Ground :: struct {
	center:  vmath.Vec3, // of the scene bounds
	radius:  f32, // of the sphere around the bounds
	height:  f32, // world y of the floor
	contact: []f32, // CONTACT_SIZE squared, 0 open to 1 covered
	span:    f32, // world width the contact grid covers
}

bounds :: proc(submeshes: []gltf.Submesh) -> (mins, maxs: vmath.Vec3) {
	box := meshes.EMPTY_BOUNDS
	for sub in submeshes {
		meshes.grow(&box, sub.mesh.positions[:])
	}
	return box.min, box.max
}

ground_init :: proc(submeshes: []gltf.Submesh, allocator := context.allocator) -> Ground {
	mins, maxs := bounds(submeshes)
	extent := maxs - mins
	ground := Ground {
		center  = (mins + maxs) * 0.5,
		radius  = max(vmath.length(extent) * 0.5, 1e-4),
		height  = mins.y,
		contact = make([]f32, CONTACT_SIZE * CONTACT_SIZE, allocator),
	}

	ground.span = max(extent.x, extent.z) * 1.6 + ground.radius * 0.2
	// Look up from the floor: each cell keeps the lowest surface above it.
	falloff := ground.radius * 0.16
	scale := f32(CONTACT_SIZE) / ground.span
	origin := vmath.Vec2(ground.center.xz) - ground.span * 0.5
	for sub in submeshes {
		mesh := sub.mesh
		for i := 0; i + 2 < len(mesh.indices); i += 3 {
			corners: [3]vmath.Vec3
			cells: [3]vmath.Vec2
			for k in 0 ..< 3 {
				corners[k] = mesh.positions[mesh.indices[i + k]]
				cells[k] = (vmath.Vec2(corners[k].xz) - origin) * scale
			}

			occlusion := proc(height, falloff: f32) -> f32 {
				return math.exp(-max(height, 0) / falloff)
			}

			low := min(corners[0].y, corners[1].y, corners[2].y)
			if occlusion(low - ground.height, falloff) < 0.02 {
				continue
			}

			a, b, c := cells[0], cells[1], cells[2]
			area := (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
			x0 := clamp(int(min(a.x, b.x, c.x)), 0, CONTACT_SIZE - 1)
			x1 := clamp(int(max(a.x, b.x, c.x)), 0, CONTACT_SIZE - 1)
			y0 := clamp(int(min(a.y, b.y, c.y)), 0, CONTACT_SIZE - 1)
			y1 := clamp(int(max(a.y, b.y, c.y)), 0, CONTACT_SIZE - 1)
			for y in y0 ..= y1 {
				for x in x0 ..= x1 {
					p := vmath.Vec2{f32(x) + 0.5, f32(y) + 0.5}
					height := low
					// A triangle smaller than a cell covers it at its lowest.
					if (x1 > x0 || y1 > y0) && abs(area) > 1e-6 {
						u := ((b.x - p.x) * (c.y - p.y) - (b.y - p.y) * (c.x - p.x)) / area
						v := ((c.x - p.x) * (a.y - p.y) - (c.y - p.y) * (a.x - p.x)) / area
						w := 1 - u - v
						if min(u, v, w) < 0 {
							continue
						}
						height = u * corners[0].y + v * corners[1].y + w * corners[2].y
					}

					cell := &ground.contact[y * CONTACT_SIZE + x]
					cell^ = max(cell^, occlusion(height - ground.height, falloff))
				}
			}
		}
	}

	// Three box blurs each way come close to a Gaussian.
	line: [CONTACT_SIZE]f32
	BLUR :: 5
	for _ in 0 ..< 3 {
		for axis in 0 ..< 2 {
			step, stride := 1, CONTACT_SIZE
			if axis == 1 {
				step, stride = CONTACT_SIZE, 1
			}
			for row in 0 ..< CONTACT_SIZE {
				for i in 0 ..< CONTACT_SIZE {
					line[i] = ground.contact[row * stride + i * step]
				}
				for i in 0 ..< CONTACT_SIZE {
					sum: f32
					for k in -BLUR ..= BLUR {
						sum += line[clamp(i + k, 0, CONTACT_SIZE - 1)]
					}
					ground.contact[row * stride + i * step] = sum / (2 * BLUR + 1)
				}
			}
		}
	}
	return ground
}

ground_destroy :: proc(ground: ^Ground, allocator := context.allocator) {
	delete(ground.contact, allocator)
	ground^ = {}
}

@(private)
contact_at :: proc(ground: ^Ground, x, z: f32) -> f32 {
	scale := f32(CONTACT_SIZE) / ground.span
	gx := (x - (ground.center.x - ground.span * 0.5)) * scale - 0.5
	gy := (z - (ground.center.z - ground.span * 0.5)) * scale - 0.5
	// Written so that the NaN of an overflowing scene falls outside too.
	if !(gx >= 0 && gy >= 0 && gx < CONTACT_SIZE - 1 && gy < CONTACT_SIZE - 1) {
		return 0
	}

	ix, iy := int(gx), int(gy)
	fx, fy := gx - f32(ix), gy - f32(iy)
	row := iy * CONTACT_SIZE + ix
	top := math.lerp(ground.contact[row], ground.contact[row + 1], fx)
	bottom := math.lerp(
		ground.contact[row + CONTACT_SIZE],
		ground.contact[row + CONTACT_SIZE + 1],
		fx,
	)
	return math.lerp(top, bottom, fy)
}
