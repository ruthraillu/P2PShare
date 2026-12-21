package ui

import sdl3 "vendor:sdl3"

DEFAULT_ATLAS_SIZE :: 1024

Texture_Handle :: distinct u32

TEXTURE_INVALID :: Texture_Handle(0)
TEXTURE_ATLAS   :: Texture_Handle(1)

Rect2D_Inst :: struct {
	dst:          [4]f32,    // x0, y0, x1, y1 (screen px)
	src:          [4]f32,    // u0, v0, u1, v1 (atlas/texture texels)
	colors:       [4][4]f32, // linear RGBA: TL, BL, TR, BR
	corner_radii: [4]f32,    // TL, TR, BL, BR radii (px)
	style_params: [4]f32,    // x=border_thickness, y=edge_softness, z=tex_mode, w=shear
}

Scissor_Rect :: struct {
	x0, y0, x1, y1: i32,
}

Renderer_Backend :: struct {
	impl:                  rawptr,
	init:                  proc(b: ^Renderer_Backend, window: ^sdl3.Window, width, height: i32, atlas_size: i32) -> bool,
	shutdown:              proc(b: ^Renderer_Backend),
	resize:                proc(b: ^Renderer_Backend, width, height: i32),
	update_texture_region: proc(b: ^Renderer_Backend, tex: Texture_Handle, x, y, w, h: i32, pixels: []u8, stride: i32),
	get_texture_size:      proc(b: ^Renderer_Backend, tex: Texture_Handle) -> (i32, i32, bool),
	begin_frame:           proc(b: ^Renderer_Backend, clear_linear: [4]f32),
	draw_instances:        proc(b: ^Renderer_Backend, instances: []Rect2D_Inst, scissor: Scissor_Rect, tex: Texture_Handle = TEXTURE_ATLAS),
	end_frame:             proc(b: ^Renderer_Backend, vsync: bool),
	read_backbuffer:       proc(b: ^Renderer_Backend, out_rgba: ^[dynamic]u8, width, height: ^i32) -> bool,
}

backend_init_standalone :: proc(window: ^sdl3.Window, atlas_size: i32 = DEFAULT_ATLAS_SIZE) -> (Renderer_Backend, bool) {
	when ODIN_OS == .Windows {
		return d3d11_init_standalone(window, atlas_size)
	} else {
		return {}, false
	}
}

backend_init_shared_window :: proc(parent: ^Renderer_Backend, window: ^sdl3.Window) -> (Renderer_Backend, bool) {
	when ODIN_OS == .Windows {
		return d3d11_init_shared_window(parent, window)
	} else {
		return {}, false
	}
}

backend_destroy :: proc(b: ^Renderer_Backend) {
	if b != nil && b.shutdown != nil {
		b->shutdown()
	}
}

backend_create_rgba_texture :: proc(b: ^Renderer_Backend, width, height: i32, rgba: []u8) -> Texture_Handle {
	when ODIN_OS == .Windows {
		return d3d11_create_rgba_texture(b, width, height, rgba)
	} else {
		return TEXTURE_INVALID
	}
}

backend_destroy_texture :: proc(b: ^Renderer_Backend, handle: Texture_Handle) {
	when ODIN_OS == .Windows {
		d3d11_destroy_texture(b, handle)
	}
}

backend_wait_gpu_idle :: proc(b: ^Renderer_Backend) {
	when ODIN_OS == .Windows {
		d3d11_wait_gpu_idle(b)
	}
}
