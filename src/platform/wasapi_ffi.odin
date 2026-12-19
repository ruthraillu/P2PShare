package platform

import "core:c"
import "core:strings"

foreign import wasapi_shim {
	"../../vendor/lib/wasapi_shim.lib",
	"system:ole32.lib",
	"system:mmdevapi.lib",
}

Wasapi_Player_Handle  :: distinct rawptr
Wasapi_Capture_Handle :: distinct rawptr

@(default_calling_convention = "c")
foreign wasapi_shim {
	ps_wasapi_play_open        :: proc(err: [^]u8, cap: c.int) -> Wasapi_Player_Handle ---
	ps_wasapi_play_write       :: proc(p: Wasapi_Player_Handle, stereo_48k: [^]f32, frames: c.int) -> c.int ---
	ps_wasapi_play_close       :: proc(p: Wasapi_Player_Handle) ---

	ps_wasapi_cap_open_desktop :: proc(err: [^]u8, cap: c.int) -> Wasapi_Capture_Handle ---
	ps_wasapi_cap_open_process :: proc(pid: c.uint32_t, include_tree: c.int, err: [^]u8, cap: c.int) -> Wasapi_Capture_Handle ---
	ps_wasapi_cap_read         :: proc(cap_handle: Wasapi_Capture_Handle, out_stereo_48k: [^]f32, max_frames: c.int, silent: ^c.int, qpc: ^c.int64_t) -> c.int ---
	ps_wasapi_cap_close        :: proc(cap_handle: Wasapi_Capture_Handle) ---

	ps_wasapi_active_audio_pids :: proc(out_pids: [^]c.uint32_t, cap: c.int) -> c.int ---
}

wasapi_play_open :: proc() -> (h: Wasapi_Player_Handle, err_msg: string, ok: bool) {
	buf: [256]u8
	h = ps_wasapi_play_open(&buf[0], c.int(len(buf)))
	if h == nil {
		return nil, strings.clone(string(cstring(&buf[0])), context.temp_allocator), false
	}
	return h, "", true
}

wasapi_cap_open_desktop :: proc() -> (h: Wasapi_Capture_Handle, err_msg: string, ok: bool) {
	buf: [256]u8
	h = ps_wasapi_cap_open_desktop(&buf[0], c.int(len(buf)))
	if h == nil {
		return nil, strings.clone(string(cstring(&buf[0])), context.temp_allocator), false
	}
	return h, "", true
}

wasapi_cap_open_process :: proc(pid: u32, include_tree := true) -> (h: Wasapi_Capture_Handle, err_msg: string, ok: bool) {
	buf: [256]u8
	h = ps_wasapi_cap_open_process(c.uint32_t(pid), include_tree ? 1 : 0, &buf[0], c.int(len(buf)))
	if h == nil {
		return nil, strings.clone(string(cstring(&buf[0])), context.temp_allocator), false
	}
	return h, "", true
}

active_audio_pids :: proc(allocator := context.temp_allocator) -> []u32 {
	buf: [128]c.uint32_t
	n := ps_wasapi_active_audio_pids(&buf[0], c.int(len(buf)))
	if n <= 0 { return nil }
	out := make([]u32, int(n), allocator)
	for i := 0; i < int(n); i += 1 {
		out[i] = u32(buf[i])
	}
	return out
}
