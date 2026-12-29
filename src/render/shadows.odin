package render

import "core:time"
import "src:gltf"
import "src:logs"
import "src:shadow"
import "src:tiled"
import "src:vmath"

// Renders the shadow map of a glTF scene, which stays valid until a submesh
// moves.
gltf_shadows :: proc(
	renderer: ^tiled.Renderer,
	submeshes: ^[dynamic]gltf.Submesh,
	lights: []gltf.Light,
	soft: bool,
	variant_index := -1,
) -> bool {
	start := time.tick_now()
	sun, _ := tiled.authored_sun(lights)
	sun_toward := -sun.direction
	ok: bool
	if soft {
		casters := tiled.submesh_casters(submeshes, variant_index)
		ok = tiled.soft_shadow_map(&renderer.state, sun_toward, casters, sun.size)
	} else {
		ok = tiled.shadow_map_draws(
			&renderer.state,
			shadow.light_view_projection(sun_toward),
			tiled.submesh_casters(submeshes, variant_index),
		)
	}
	if ok {
		log_shadows(submeshes[:], soft, sun_toward, start)
	}
	return ok
}

// At Trace if anything is animated, as it is then drawn for every frame.
@(private = "file")
log_shadows :: proc(submeshes: []gltf.Submesh, soft: bool, sun: vmath.Vec3, start: time.Tick) {
	level := logs.Level.Debug
	search: for sub in submeshes {
		for part in sub.parts {
			if part.rig.has_anim {
				level = .Trace
				break search
			}
		}
	}

	FORMAT :: "shadow map drawn for %d meshes, %s, sun toward %.2f %.2f %.2f, %.1f ms"
	kind := "soft" if soft else "hard"
	ms := time.duration_milliseconds(time.tick_since(start))
	if level == .Trace {
		logs.trace(.Shadow, FORMAT, len(submeshes), kind, sun.x, sun.y, sun.z, ms)
	} else {
		logs.debug(.Shadow, FORMAT, len(submeshes), kind, sun.x, sun.y, sun.z, ms)
	}
}
