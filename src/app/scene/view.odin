package scene

import cameras "src:camera"
import "src:framebuffer"
import "src:logs"
import meshes "src:mesh"
import "src:post"
import "src:render"
import "src:texture"
import "src:tiled"

MAX_FRAME_DT :: 0.25

// The built-in OBJ scene: one mesh and its texture.
Builtin :: struct {
	mesh: ^meshes.Mesh,
	tex:  ^texture.Texture,
}

// What is drawn: a glTF scene through its Frame, or the built-in mesh.
Scene :: struct {
	using frame: render.Frame,
	builtin:     Maybe(Builtin), // nil = the glTF scene
	authored:    Maybe(cameras.Camera), // the file's own camera, if it has one
	anim_count:  int,
}

scene_of :: proc(
	assets: ^Assets,
	renderer: ^tiled.Renderer,
	soft_shadows: bool,
	builtin: Maybe(Builtin),
) -> Scene {
	scene := Scene {
		builtin  = builtin,
		authored = assets.authored,
	}
	if builtin == nil {
		scene.frame = {
			submeshes     = &assets.submeshes,
			white         = &assets.white,
			lights        = assets.lights[:],
			renderer      = renderer,
			environment   = &assets.environment if assets.has_environment else nil,
			openness      = &assets.openness,
			soft_shadows  = soft_shadows,
			variant_index = assets.variant_index,
		}
	} else {
		scene.renderer = renderer
	}
	return scene
}

// Camera for the current render aspect: the file's own camera when it has one,
// else the whole model framed and centered with margin.
camera_for_aspect :: proc(scene: ^Scene, aspect: f32) -> cameras.Camera {
	if authored, ok := scene.authored.?; ok {
		return authored
	}
	if builtin, ok := scene.builtin.?; ok {
		return render.frame_mesh(builtin.mesh, aspect)
	}
	return render.frame_gltf(scene.submeshes, aspect)
}

@(private = "file")
render_scene :: proc(scene: ^Scene, fb: ^framebuffer.Framebuffer, camera: cameras.Camera) -> bool {
	if builtin, ok := scene.builtin.?; ok {
		return render.obj_frame(fb, builtin.mesh, builtin.tex, scene.renderer, camera)
	}
	anim_count, ok := render.gltf_frame(fb, scene.frame, camera)
	scene.anim_count = anim_count
	return ok
}

// Why a loop stopped early, by stage. The zero value means it did not.
Step :: enum u8 {
	None,
	Resize,
	Supersample,
	Render,
	Antialias,
	Texture,
	Refine,
}

@(private = "file")
STEP_MESSAGES: [Step]string = #partial {
	.Resize      = "framebuffer resize failed",
	.Supersample = "supersampling failed",
	.Render      = "render failed",
	.Antialias   = "anti-aliasing failed: out of memory",
	.Texture     = "texture creation failed",
	.Refine      = "refining failed",
}

Failure :: struct {
	step:  Step,
	cause: framebuffer.Error,
}

report :: proc(failure: Failure) {
	if failure.step == .None {
		return
	}
	if failure.cause != .None {
		logs.error(.Render, "%s: %v", STEP_MESSAGES[failure.step], failure.cause)
	} else {
		logs.error(.Render, "%s", STEP_MESSAGES[failure.step])
	}
}

// Draws one frame into `frame`: through `samples` when supersampling, else
// tonemapped and optionally anti-aliased, which replaces frame.color. Returns
// why it failed, for the caller to report once it can be seen.
draw :: proc(
	scene: ^Scene,
	frame, samples: ^framebuffer.Framebuffer,
	camera: cameras.Camera,
	supersample, antialias: bool,
) -> Failure {
	if supersample {
		fit_err := framebuffer.fit_samples(samples, frame.width, frame.height)
		if fit_err != .None {
			return {.Supersample, fit_err}
		}
	}
	if !render_scene(scene, samples if supersample else frame, camera) {
		return {.Render, .None}
	}
	return present(scene.renderer, frame, samples, supersample, antialias)
}

// Turns a rendered HDR frame into display pixels in frame.color: resolved from
// `samples` when supersampled, else tonemapped and optionally anti-aliased.
present :: proc(
	renderer: ^tiled.Renderer,
	frame, samples: ^framebuffer.Framebuffer,
	supersample, antialias: bool,
	bloom := false,
) -> Failure {
	if bloom {
		post.bloom(samples if supersample else frame, &renderer.post, &renderer.state.executor)
	}
	if supersample {
		post.supersample(samples, frame.color, &renderer.state.executor)
	} else {
		post.tonemap(frame, &renderer.state.executor)
	}
	if antialias && !supersample {
		pixels, ok := post.antialias(frame, &renderer.post, &renderer.state.executor)
		if !ok {
			return {.Antialias, .None}
		}
		frame.color = pixels
	}
	return {}
}
