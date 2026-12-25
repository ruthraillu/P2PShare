#+build !windows
package ui

import "core:strings"
import sdl3 "vendor:sdl3"

create_window :: proc(title: string, width, height: i32, flags: sdl3.WindowFlags = {}, custom_border: bool = true) -> ^sdl3.Window {
	_ = custom_border
	title_c := strings.clone_to_cstring(title, context.temp_allocator)
	return sdl3.CreateWindow(title_c, width, height, flags)
}

destroy_window :: proc(window: ^sdl3.Window) {
	if window != nil {
		sdl3.DestroyWindow(window)
	}
}

@(private)
window_client_size :: proc(window: ^sdl3.Window) -> (w, h: i32, ok: bool) {
	if window == nil { return 0, 0, false }
	pw, ph: i32
	if sdl3.GetWindowSizeInPixels(window, &pw, &ph) && pw > 0 && ph > 0 {
		return pw, ph, true
	}
	return 0, 0, false
}

sync_window_theme :: proc(window: ^sdl3.Window, p: UI_Palette, flush: bool = false, shape: Shape_Preset = .Round) {
	_ = window
	_ = p
	_ = flush
	_ = shape
}

paint_window_background :: proc(window: ^sdl3.Window, color: [4]f32) {
	_ = window
	_ = color
}

eyedropper_start :: proc() -> bool {
	return false
}

eyedropper_poll :: proc() -> (Eyedropper_Event, u32) {
	return .Cancelled, 0
}

eyedropper_stop :: proc() {}

Live_Resize_Proc :: #type proc(userdata: rawptr, dt: f32, now_s: f64)
Live_Resize_Hook :: struct {}

install_live_resize :: proc(hook: ^Live_Resize_Hook, window: ^sdl3.Window, ctx: ^Context, on_redraw: Live_Resize_Proc, userdata: rawptr) -> bool {
	_ = hook
	_ = window
	_ = ctx
	_ = on_redraw
	_ = userdata
	return false
}

uninstall_live_resize :: proc(hook: ^Live_Resize_Hook) {
	_ = hook
}
