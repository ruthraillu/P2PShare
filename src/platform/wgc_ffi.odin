package platform

import "core:c"
import "core:strings"
import "vendor:directx/d3d11"

foreign import wgc_shim {
	"../../vendor/lib/wgc_shim.lib",
	"system:runtimeobject.lib",
	"system:d3d11.lib",
	"system:dxgi.lib",
	"system:ole32.lib",
	"system:dwmapi.lib",
	"system:gdi32.lib",
}

Wgc_Handle :: distinct rawptr

@(default_calling_convention = "c")
foreign wgc_shim {
	ps_wgc_open_monitor :: proc(device: ^d3d11.IDevice, monitor: rawptr, show_cursor: c.int, err: [^]u8, cap: c.int) -> Wgc_Handle ---
	ps_wgc_open_window  :: proc(device: ^d3d11.IDevice, hwnd: rawptr, show_cursor: c.int, err: [^]u8, cap: c.int) -> Wgc_Handle ---
	ps_wgc_set_cursor   :: proc(s: Wgc_Handle, show_cursor: c.int) -> c.int ---
	ps_wgc_poll_frame           :: proc(s: Wgc_Handle, out_tex: ^(^d3d11.ITexture2D), out_w, out_h: ^c.int, out_qpc: ^c.int64_t, closed: ^c.int) -> c.int ---
	ps_wgc_is_paused            :: proc(s: Wgc_Handle) -> c.int ---
	ps_wgc_is_fullscreen_fallback :: proc(s: Wgc_Handle) -> c.int ---
	ps_wgc_is_dxgi              :: proc(s: Wgc_Handle) -> c.int ---
	ps_wgc_close                :: proc(s: Wgc_Handle) ---
}

Wgc_Capture :: struct {
	handle: Wgc_Handle,
}

wgc_open_source :: proc(host: ^D3D11_Host, src: Capture_Source, show_cursor: bool) -> (cap: Wgc_Capture, err_msg: string, ok: bool) {
	if host == nil || host.device == nil {
		return {}, "Missing D3D11 host device", false
	}
	err_buf: [512]u8
	cursor := c.int(show_cursor ? 1 : 0)
	h: Wgc_Handle
	if src.kind == .Monitor {
		h = ps_wgc_open_monitor(host.device, rawptr(uintptr(src.id)), cursor, &err_buf[0], c.int(len(err_buf)))
	} else {
		h = ps_wgc_open_window(host.device, rawptr(uintptr(src.id)), cursor, &err_buf[0], c.int(len(err_buf)))
	}
	if h == nil {
		return {}, strings.clone(string(cstring(&err_buf[0])), context.temp_allocator), false
	}
	return Wgc_Capture{h}, "", true
}

wgc_set_cursor :: proc(cap: ^Wgc_Capture, show_cursor: bool) {
	if cap != nil && cap.handle != nil {
		_ = ps_wgc_set_cursor(cap.handle, show_cursor ? 1 : 0)
	}
}

Wgc_Frame :: struct {
	texture: ^d3d11.ITexture2D, // caller must call texture->Release() when done
	width:   u32,
	height:  u32,
	qpc:     i64,
}

wgc_poll_frame :: proc(cap: ^Wgc_Capture) -> (frame: Wgc_Frame, has_frame: bool, target_closed: bool, ok: bool) {
	if cap == nil || cap.handle == nil {
		return {}, false, false, false
	}
	tex: ^d3d11.ITexture2D
	w, h, closed: c.int
	qpc: c.int64_t
	rc := ps_wgc_poll_frame(cap.handle, &tex, &w, &h, &qpc, &closed)
	if closed != 0 {
		return {}, false, true, false
	}
	if rc < 0 {
		return {}, false, false, false
	}
	if rc == 0 || tex == nil {
		return {}, false, false, true
	}
	return Wgc_Frame{
		texture = tex,
		width   = u32(w),
		height  = u32(h),
		qpc     = i64(qpc),
	}, true, false, true
}

wgc_is_paused :: proc(cap: ^Wgc_Capture) -> bool {
	if cap == nil || cap.handle == nil { return false }
	return ps_wgc_is_paused(cap.handle) != 0
}

wgc_is_fullscreen_fallback :: proc(cap: ^Wgc_Capture) -> bool {
	if cap == nil || cap.handle == nil { return false }
	return ps_wgc_is_fullscreen_fallback(cap.handle) != 0
}

wgc_is_dxgi :: proc(cap: ^Wgc_Capture) -> bool {
	if cap == nil || cap.handle == nil { return false }
	return ps_wgc_is_dxgi(cap.handle) != 0
}

wgc_close :: proc(cap: ^Wgc_Capture) {
	if cap != nil && cap.handle != nil {
		ps_wgc_close(cap.handle)
		cap.handle = nil
	}
}
