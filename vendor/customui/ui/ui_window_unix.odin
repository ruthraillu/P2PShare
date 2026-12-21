#+build !windows
package ui

import sdl3 "vendor:sdl3"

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
