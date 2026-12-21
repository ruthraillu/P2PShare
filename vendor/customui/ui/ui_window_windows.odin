package ui

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:sync"
import win "core:sys/windows"
import sdl3 "vendor:sdl3"

foreign import user32_ext "system:user32.lib"
@(default_calling_convention = "system")
foreign user32_ext {
	SetWindowDisplayAffinity :: proc(hWnd: win.HWND, dwAffinity: win.DWORD) -> win.BOOL ---
}

@(private)
WDA_EXCLUDEFROMCAPTURE :: win.DWORD(0x00000011)

@(private)
DWMWA_USE_IMMERSIVE_DARK_MODE :: win.DWORD(20)
@(private)
DWMWA_WINDOW_CORNER_PREFERENCE :: win.DWORD(33)
@(private)
DWMWA_BORDER_COLOR :: win.DWORD(34)
@(private)
DWMWA_CAPTION_COLOR :: win.DWORD(35)
@(private)
DWMWA_TEXT_COLOR :: win.DWORD(36)

@(private)
g_window_bg_brush: win.HBRUSH

@(private)
colorref_from_srgb :: proc(c: [4]f32) -> win.COLORREF {
	r := u32(math.round(clamp(c.r, 0, 1) * 255.0))
	g := u32(math.round(clamp(c.g, 0, 1) * 255.0))
	b := u32(math.round(clamp(c.b, 0, 1) * 255.0))
	return win.COLORREF(r | (g << 8) | (b << 16))
}

sync_window_theme :: proc(window: ^sdl3.Window, p: UI_Palette, flush: bool = false, shape: Shape_Preset = .Round) {
	_ = flush
	if window == nil { return }
	props := sdl3.GetWindowProperties(window)
	hwnd := win.HWND(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd == nil { return }

	dark := win.BOOL(p.is_dark)
	_ = win.DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, size_of(dark))

	corner := win.DWM_WINDOW_CORNER_PREFERENCE.ROUND
	switch shape {
	case .Square:         corner = .DONOTROUND
	case .Slightly_Round: corner = .ROUNDSMALL
	case .Round:          corner = .ROUND
	}
	_ = win.DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner, size_of(corner))

	brd := colorref_from_srgb(p.border_subtle)
	_ = win.DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &brd, size_of(brd))

	cap := colorref_from_srgb(p.bg_0)
	_ = win.DwmSetWindowAttribute(hwnd, DWMWA_CAPTION_COLOR, &cap, size_of(cap))

	txt := colorref_from_srgb(p.text_primary)
	_ = win.DwmSetWindowAttribute(hwnd, DWMWA_TEXT_COLOR, &txt, size_of(txt))

	// Only free our own previously created brush; never delete SDL3's original class brush.
	brush := win.CreateSolidBrush(colorref_from_srgb(p.bg_0))
	if brush != nil {
		_ = win.SetClassLongPtrW(hwnd, win.GCLP_HBRBACKGROUND, win.LONG_PTR(uintptr(brush)))
		if g_window_bg_brush != nil {
			_ = win.DeleteObject(win.HGDIOBJ(g_window_bg_brush))
		}
		g_window_bg_brush = brush
	}
}

paint_window_background :: proc(window: ^sdl3.Window, color: [4]f32) {
	if window == nil { return }
	props := sdl3.GetWindowProperties(window)
	hwnd := win.HWND(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd == nil { return }

	hdc := win.GetDC(hwnd)
	if hdc == nil { return }
	defer _ = win.ReleaseDC(hwnd, hdc)

	rc: win.RECT
	if !bool(win.GetClientRect(hwnd, &rc)) { return }

	br := win.CreateSolidBrush(colorref_from_srgb(color))
	if br == nil { return }
	defer _ = win.DeleteObject(win.HGDIOBJ(br))

	_ = win.FillRect(hdc, &rc, br)
}

@(private)
EYEDROP_GRID :: 11
@(private)
EYEDROP_HALF :: EYEDROP_GRID / 2
@(private)
EYEDROP_ZOOM :: 10
@(private)
LOUPE_PAD :: 4
@(private)
LOUPE_GRID_PX :: EYEDROP_GRID * EYEDROP_ZOOM
@(private)
LOUPE_FOOTER_H :: 26
@(private)
LOUPE_W :: LOUPE_PAD * 2 + LOUPE_GRID_PX
@(private)
LOUPE_H :: LOUPE_PAD * 2 + LOUPE_GRID_PX + LOUPE_FOOTER_H

@(private)
g_ed_classes_ok: bool
@(private)
g_ed_catch_hwnd: win.HWND
@(private)
g_ed_loupe_hwnd: win.HWND
@(private)
g_ed_mem_dc: win.HDC
@(private)
g_ed_dib: win.HBITMAP
@(private)
g_ed_old_bmp: win.HGDIOBJ
@(private)
g_ed_bits: [^]u32
@(private)
g_ed_bmi: win.BITMAPINFO
@(private)
g_ed_font: win.HFONT
@(private)
g_ed_cross_cursor: win.HCURSOR
@(private)
g_ed_wait_release: bool
@(private)
g_ed_pending: Eyedropper_Event
@(private)
g_ed_last_hex: u32
@(private)
g_ed_last_pt: win.POINT

@(private)
colorref_from_hex :: proc(hex: u32) -> win.COLORREF {
	r := (hex >> 16) & 0xFF
	g := (hex >> 8) & 0xFF
	b := hex & 0xFF
	return win.COLORREF(r | (g << 8) | (b << 16))
}

@(private)
eyedrop_catch_wndproc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	context = runtime.default_context()
	switch msg {
	case win.WM_SETCURSOR:
		if g_ed_cross_cursor != nil {
			_ = win.SetCursor(g_ed_cross_cursor)
			return 1
		}
	case win.WM_LBUTTONDOWN:
		if !g_ed_wait_release {
			g_ed_pending = .Picked
		}
		return 0
	case win.WM_RBUTTONDOWN:
		g_ed_pending = .Cancelled
		return 0
	case win.WM_KEYDOWN:
		if wparam == win.VK_ESCAPE {
			g_ed_pending = .Cancelled
		}
		return 0
	case win.WM_ERASEBKGND:
		return 1
	}
	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

@(private)
eyedrop_loupe_wndproc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	context = runtime.default_context()
	switch msg {
	case win.WM_ERASEBKGND:
		return 1
	case win.WM_PAINT:
		ps: win.PAINTSTRUCT
		hdc := win.BeginPaint(hwnd, &ps)
		if hdc != nil {
			bg_br := win.CreateSolidBrush(colorref_from_hex(0x0D0D0F))
			brd_br := win.CreateSolidBrush(colorref_from_hex(0x434346))
			rc := win.RECT{0, 0, LOUPE_W, LOUPE_H}
			if bg_br != nil {
				_ = win.FillRect(hdc, &rc, bg_br)
				_ = win.DeleteObject(win.HGDIOBJ(bg_br))
			}

			if g_ed_bits != nil {
				_ = win.StretchDIBits(
					hdc,
					LOUPE_PAD, LOUPE_PAD, LOUPE_GRID_PX, LOUPE_GRID_PX,
					0, 0, EYEDROP_GRID, EYEDROP_GRID,
					g_ed_bits, &g_ed_bmi, win.DIB_RGB_COLORS, win.SRCCOPY,
				)
			}

			// Two-tone center pixel reticle so it stays legible over both dark and light pixels.
			cx0 := i32(LOUPE_PAD + EYEDROP_HALF * EYEDROP_ZOOM)
			cy0 := i32(LOUPE_PAD + EYEDROP_HALF * EYEDROP_ZOOM)
			w_br := win.CreateSolidBrush(colorref_from_hex(0xFFFFFF))
			k_br := win.CreateSolidBrush(colorref_from_hex(0x0D0D0F))
			if w_br != nil {
				r_out := win.RECT{cx0 - 1, cy0 - 1, cx0 + EYEDROP_ZOOM + 1, cy0 + EYEDROP_ZOOM + 1}
				_ = win.FrameRect(hdc, &r_out, w_br)
				_ = win.DeleteObject(win.HGDIOBJ(w_br))
			}
			if k_br != nil {
				r_in := win.RECT{cx0, cy0, cx0 + EYEDROP_ZOOM, cy0 + EYEDROP_ZOOM}
				_ = win.FrameRect(hdc, &r_in, k_br)
				_ = win.DeleteObject(win.HGDIOBJ(k_br))
			}

			// Footer color swatch + #RRGGBB readout
			fy := i32(LOUPE_PAD + LOUPE_GRID_PX + 5)
			sw_rc := win.RECT{LOUPE_PAD + 2, fy, LOUPE_PAD + 18, fy + 16}
			sw_br := win.CreateSolidBrush(colorref_from_hex(g_ed_last_hex))
			if sw_br != nil {
				_ = win.FillRect(hdc, &sw_rc, sw_br)
				_ = win.DeleteObject(win.HGDIOBJ(sw_br))
			}
			if brd_br != nil {
				_ = win.FrameRect(hdc, &sw_rc, brd_br)
				_ = win.FrameRect(hdc, &rc, brd_br)
				_ = win.DeleteObject(win.HGDIOBJ(brd_br))
			}

			if g_ed_font != nil {
				old_f := win.SelectObject(hdc, win.HGDIOBJ(g_ed_font))
				_ = win.SetBkMode(hdc, .TRANSPARENT)
				_ = win.SetTextColor(hdc, colorref_from_hex(0xF4F4F5))
				buf: [16]u8
				hex_str := fmt.bprintf(buf[:], "#%06X", g_ed_last_hex & 0xFFFFFF)
				wbuf: [16]u16
				txt_w := win.utf8_to_wstring_buf(wbuf[:], hex_str)
				trc := win.RECT{LOUPE_PAD + 24, fy - 1, LOUPE_W - LOUPE_PAD, fy + 17}
				flags := win.DrawTextFormat(win.UINT(win.DrawTextFormat.DT_VCENTER) | win.UINT(win.DrawTextFormat.DT_SINGLELINE))
				_ = win.DrawTextW(hdc, txt_w, i32(len(hex_str)), &trc, flags)
				_ = win.SelectObject(hdc, old_f)
			}
			_ = win.EndPaint(hwnd, &ps)
		}
		return 0
	}
	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

@(private)
eyedrop_ensure_classes :: proc() -> bool {
	if g_ed_classes_ok { return true }
	hinst := win.HINSTANCE(win.GetModuleHandleW(nil))
	g_ed_cross_cursor = win.LoadCursorW(nil, win.LPCWSTR(win._IDC_CROSS))

	c_name := win.utf8_to_wstring("CustomUI_EyedropCatch")
	c_wc := win.WNDCLASSEXW{
		cbSize        = size_of(win.WNDCLASSEXW),
		lpfnWndProc   = eyedrop_catch_wndproc,
		hInstance     = hinst,
		hCursor       = g_ed_cross_cursor,
		lpszClassName = c_name,
	}
	if win.RegisterClassExW(&c_wc) == 0 {
		// Class may already be registered; proceed if GetClassInfoExW succeeds.
		existing: win.WNDCLASSEXW
		existing.cbSize = size_of(win.WNDCLASSEXW)
		if !bool(win.GetClassInfoExW(hinst, c_name, &existing)) {
			return false
		}
	}

	l_name := win.utf8_to_wstring("CustomUI_EyedropLoupe")
	l_wc := win.WNDCLASSEXW{
		cbSize        = size_of(win.WNDCLASSEXW),
		lpfnWndProc   = eyedrop_loupe_wndproc,
		hInstance     = hinst,
		lpszClassName = l_name,
	}
	if win.RegisterClassExW(&l_wc) == 0 {
		existing: win.WNDCLASSEXW
		existing.cbSize = size_of(win.WNDCLASSEXW)
		if !bool(win.GetClassInfoExW(hinst, l_name, &existing)) {
			return false
		}
	}

	g_ed_classes_ok = true
	return true
}

@(private)
eyedrop_sample_and_place :: proc() {
	pt: win.POINT
	if !bool(win.GetCursorPos(&pt)) { return }
	g_ed_last_pt = pt

	screen_dc := win.GetDC(nil)
	if screen_dc != nil {
		if g_ed_mem_dc != nil && g_ed_bits != nil {
			_ = win.BitBlt(
				g_ed_mem_dc, 0, 0, EYEDROP_GRID, EYEDROP_GRID,
				screen_dc, pt.x - EYEDROP_HALF, pt.y - EYEDROP_HALF,
				win.SRCCOPY,
			)
			g_ed_last_hex = g_ed_bits[EYEDROP_HALF * EYEDROP_GRID + EYEDROP_HALF] & 0x00FFFFFF
		}
		_ = win.ReleaseDC(nil, screen_dc)
	}

	if g_ed_loupe_hwnd != nil {
		lx := pt.x + 22
		ly := pt.y + 22
		mon := win.MonitorFromPoint(pt, .MONITOR_DEFAULTTONEAREST)
		if mon != nil {
			mi := win.MONITORINFO{cbSize = size_of(win.MONITORINFO)}
			if bool(win.GetMonitorInfoW(mon, &mi)) {
				if lx + LOUPE_W > mi.rcMonitor.right { lx = pt.x - 22 - LOUPE_W }
				if ly + LOUPE_H > mi.rcMonitor.bottom { ly = pt.y - 22 - LOUPE_H }
				lx = clamp(lx, mi.rcMonitor.left, max(mi.rcMonitor.right - LOUPE_W, mi.rcMonitor.left))
				ly = clamp(ly, mi.rcMonitor.top, max(mi.rcMonitor.bottom - LOUPE_H, mi.rcMonitor.top))
			}
		}
		_ = win.SetWindowPos(g_ed_loupe_hwnd, win.HWND_TOPMOST, lx, ly, LOUPE_W, LOUPE_H, win.SWP_NOACTIVATE)
		_ = win.InvalidateRect(g_ed_loupe_hwnd, nil, false)
	}
}

eyedropper_start :: proc() -> bool {
	eyedropper_stop()
	if !eyedrop_ensure_classes() { return false }

	screen_dc := win.GetDC(nil)
	if screen_dc == nil { return false }
	g_ed_mem_dc = win.CreateCompatibleDC(screen_dc)
	g_ed_bmi = win.BITMAPINFO{
		bmiHeader = {
			biSize        = size_of(win.BITMAPINFOHEADER),
			biWidth       = EYEDROP_GRID,
			biHeight      = -EYEDROP_GRID, // top-down DIB so row 0 matches top of captured rect
			biPlanes      = 1,
			biBitCount    = 32,
			biCompression = win.BI_RGB,
		},
	}
	bits_ptr: win.PVOID
	if g_ed_mem_dc != nil {
		g_ed_dib = win.CreateDIBSection(g_ed_mem_dc, &g_ed_bmi, win.DIB_RGB_COLORS, &bits_ptr, nil, 0)
	}
	_ = win.ReleaseDC(nil, screen_dc)

	if g_ed_mem_dc == nil || g_ed_dib == nil || bits_ptr == nil {
		eyedropper_stop()
		return false
	}
	g_ed_old_bmp = win.SelectObject(g_ed_mem_dc, win.HGDIOBJ(g_ed_dib))
	g_ed_bits = ([^]u32)(bits_ptr)

	g_ed_font = win.CreateFontW(
		-13, 0, 0, 0, 600,
		0, 0, 0,
		win.DEFAULT_CHARSET, 0, 0, win.CLEARTYPE_QUALITY, 0,
		win.utf8_to_wstring("Consolas"),
	)

	hinst := win.HINSTANCE(win.GetModuleHandleW(nil))
	vx := win.GetSystemMetrics(win.SM_XVIRTUALSCREEN)
	vy := win.GetSystemMetrics(win.SM_YVIRTUALSCREEN)
	vw := max(win.GetSystemMetrics(win.SM_CXVIRTUALSCREEN), 1)
	vh := max(win.GetSystemMetrics(win.SM_CYVIRTUALSCREEN), 1)

	// Nearly transparent topmost click-catcher excludes itself from capture so BitBlt sees underlying pixels.
	g_ed_catch_hwnd = win.CreateWindowExW(
		win.WS_EX_TOPMOST | win.WS_EX_TOOLWINDOW | win.WS_EX_LAYERED | win.WS_EX_NOACTIVATE,
		win.utf8_to_wstring("CustomUI_EyedropCatch"),
		win.utf8_to_wstring(""),
		win.WS_POPUP,
		vx, vy, vw, vh,
		nil, nil, hinst, nil,
	)
	if g_ed_catch_hwnd == nil {
		eyedropper_stop()
		return false
	}
	_ = win.SetLayeredWindowAttributes(g_ed_catch_hwnd, 0, 1, win.LWA_ALPHA)
	_ = SetWindowDisplayAffinity(g_ed_catch_hwnd, WDA_EXCLUDEFROMCAPTURE)

	g_ed_loupe_hwnd = win.CreateWindowExW(
		win.WS_EX_TOPMOST | win.WS_EX_TOOLWINDOW | win.WS_EX_TRANSPARENT | win.WS_EX_NOACTIVATE,
		win.utf8_to_wstring("CustomUI_EyedropLoupe"),
		win.utf8_to_wstring(""),
		win.WS_POPUP,
		0, 0, LOUPE_W, LOUPE_H,
		nil, nil, hinst, nil,
	)
	if g_ed_loupe_hwnd != nil {
		_ = SetWindowDisplayAffinity(g_ed_loupe_hwnd, WDA_EXCLUDEFROMCAPTURE)
	}

	g_ed_pending = .Active
	g_ed_wait_release = (u16(win.GetAsyncKeyState(win.VK_LBUTTON)) & 0x8000) != 0
	eyedrop_sample_and_place()

	_ = win.ShowWindow(g_ed_catch_hwnd, win.SW_SHOWNOACTIVATE)
	if g_ed_loupe_hwnd != nil {
		_ = win.ShowWindow(g_ed_loupe_hwnd, win.SW_SHOWNOACTIVATE)
	}
	return true
}

eyedropper_poll :: proc() -> (Eyedropper_Event, u32) {
	if g_ed_catch_hwnd == nil {
		return .Cancelled, 0
	}
	if g_ed_wait_release {
		g_ed_wait_release = (u16(win.GetAsyncKeyState(win.VK_LBUTTON)) & 0x8000) != 0
	}
	if (u16(win.GetAsyncKeyState(win.VK_ESCAPE)) & 0x8000) != 0 {
		g_ed_pending = .Cancelled
	}

	eyedrop_sample_and_place()

	if g_ed_pending == .Picked {
		hex := g_ed_last_hex
		eyedropper_stop()
		return .Picked, hex
	}
	if g_ed_pending == .Cancelled {
		eyedropper_stop()
		return .Cancelled, 0
	}
	return .Active, g_ed_last_hex
}

eyedropper_stop :: proc() {
	if g_ed_loupe_hwnd != nil {
		_ = win.DestroyWindow(g_ed_loupe_hwnd)
		g_ed_loupe_hwnd = nil
	}
	if g_ed_catch_hwnd != nil {
		_ = win.DestroyWindow(g_ed_catch_hwnd)
		g_ed_catch_hwnd = nil
	}
	if g_ed_font != nil {
		_ = win.DeleteObject(win.HGDIOBJ(g_ed_font))
		g_ed_font = nil
	}
	if g_ed_mem_dc != nil {
		if g_ed_old_bmp != nil {
			_ = win.SelectObject(g_ed_mem_dc, g_ed_old_bmp)
			g_ed_old_bmp = nil
		}
		if g_ed_dib != nil {
			_ = win.DeleteObject(win.HGDIOBJ(g_ed_dib))
			g_ed_dib = nil
		}
		_ = win.DeleteDC(g_ed_mem_dc)
		g_ed_mem_dc = nil
	}
	g_ed_bits = nil
	g_ed_pending = .Active
	g_ed_wait_release = false
}

Live_Resize_Proc :: #type proc(userdata: rawptr, dt: f32, now_s: f64)

// Must remain at a stable address until uninstall_live_resize returns.
Live_Resize_Hook :: struct {
	hwnd:               win.HWND,
	orig_wndproc:       win.WNDPROC,
	installed:          bool,
	in_size_move:       bool,
	window:             ^sdl3.Window,
	wid:                sdl3.WindowID,
	ctx:                ^Context,
	on_redraw:          Live_Resize_Proc,
	userdata:           rawptr,
	event_ctx:          runtime.Context,
	main_tid:           int,
	in_render:          bool,
	skip_next_expose:   bool,
	expose_frame_index: u64,
	last_watch_ticks:   u64,
	watch_installed:    bool,
}

@(private)
WVR_ALIGNTOP :: win.LRESULT(0x0010)
@(private)
WVR_ALIGNLEFT :: win.LRESULT(0x0020)
@(private)
WVR_ALIGNBOTTOM :: win.LRESULT(0x0040)
@(private)
WVR_ALIGNRIGHT :: win.LRESULT(0x0080)
@(private)
WVR_REDRAW :: win.LRESULT(0x0300)

@(private)
NCCALCSIZE_PARAMS :: struct {
	rgrc:  [3]win.RECT,
	lppos: ^win.WINDOWPOS,
}

@(private)
MAX_LIVE_RESIZE_HOOKS :: 16

@(private)
g_live_resize_hooks: [MAX_LIVE_RESIZE_HOOKS]^Live_Resize_Hook

@(private)
find_live_resize_hook :: proc "system" (hwnd: win.HWND) -> ^Live_Resize_Hook {
	for h in g_live_resize_hooks {
		if h != nil && h.hwnd == hwnd {
			return h
		}
	}
	return nil
}

@(private)
uninstall_live_resize_wndproc :: proc "system" (hook: ^Live_Resize_Hook) {
	if hook == nil || !hook.installed { return }
	if hook.hwnd != nil && hook.orig_wndproc != nil {
		_ = win.SetWindowLongPtrW(hook.hwnd, win.GWLP_WNDPROC, win.LONG_PTR(uintptr(rawptr(hook.orig_wndproc))))
	}
	for i := 0; i < MAX_LIVE_RESIZE_HOOKS; i += 1 {
		if g_live_resize_hooks[i] == hook {
			g_live_resize_hooks[i] = nil
		}
	}
	hook.installed = false
	hook.in_size_move = false
	hook.hwnd = nil
	hook.orig_wndproc = nil
}

@(private)
live_resize_wndproc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	hook := find_live_resize_hook(hwnd)
	if hook == nil {
		return win.DefWindowProcW(hwnd, msg, wparam, lparam)
	}
	orig := hook.orig_wndproc

	if msg == win.WM_ERASEBKGND {
		return 1
	}

	if msg == win.WM_ENTERSIZEMOVE {
		hook.in_size_move = true
		return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
	}

	if msg == win.WM_EXITSIZEMOVE {
		hook.in_size_move = false
		return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
	}

	if msg == win.WM_WINDOWPOSCHANGING && lparam != 0 {
		res := win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
		// Phase-lock live resize transactions immediately after a DWM vblank so win32k
		// never updates HWND.top right before composition scans out the old surface.
		if hook.in_size_move && !bool(win.IsIconic(hwnd)) {
			wp := (^win.WINDOWPOS)(uintptr(lparam))
			if (wp.flags & win.SWP_NOSIZE) == 0 {
				cur_r: win.RECT
				if bool(win.GetWindowRect(hwnd, &cur_r)) {
					cur_w := cur_r.right - cur_r.left
					cur_h := cur_r.bottom - cur_r.top
					if wp.cx != cur_w || wp.cy != cur_h {
						_ = win.DwmFlush()
					}
				}
			}
		}
		return res
	}

	if msg == win.WM_NCCALCSIZE && wparam != 0 && lparam != 0 {
		res := win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
		if res == 0 {
			p := (^NCCALCSIZE_PARAMS)(uintptr(lparam))
			new_w := p.rgrc[0].right - p.rgrc[0].left
			new_h := p.rgrc[0].bottom - p.rgrc[0].top
			old_w := p.rgrc[2].right - p.rgrc[2].left
			old_h := p.rgrc[2].bottom - p.rgrc[2].top
			if new_w != old_w || new_h != old_h {
				top_moved := p.rgrc[0].top != p.rgrc[2].top && p.rgrc[0].bottom == p.rgrc[2].bottom
				left_moved := p.rgrc[0].left != p.rgrc[2].left && p.rgrc[0].right == p.rgrc[2].right
				if top_moved || left_moved {
					return (top_moved ? WVR_ALIGNBOTTOM : WVR_ALIGNTOP) | (left_moved ? WVR_ALIGNRIGHT : WVR_ALIGNLEFT)
				}
				return WVR_REDRAW
			}
		}
		return res
	}

	if msg == win.WM_NCDESTROY {
		uninstall_live_resize_wndproc(hook)
		return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
	}

	return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
}

@(private)
live_resize_event_watch :: proc "c" (userdata: rawptr, event: ^sdl3.Event) -> bool {
	if userdata == nil || event == nil { return true }
	hook := (^Live_Resize_Hook)(userdata)
	if !hook.watch_installed || hook.in_render || hook.ctx == nil || hook.window == nil || hook.on_redraw == nil {
		return true
	}
	et := event.type
	if et != .WINDOW_RESIZED && et != .WINDOW_PIXEL_SIZE_CHANGED && et != .WINDOW_EXPOSED {
		return true
	}
	if event.window.windowID != hook.wid {
		return true
	}
	context = hook.event_ctx
	if sync.current_thread_id() != hook.main_tid {
		return true
	}
	if hook.ctx.in_live_resize {
		return true
	}

	pw, ph: i32
	if !sdl3.GetWindowSizeInPixels(hook.window, &pw, &ph) || pw <= 0 || ph <= 0 {
		return true
	}

	cur_w := i32(hook.ctx.window_w)
	cur_h := i32(hook.ctx.window_h)
	if et == .WINDOW_EXPOSED {
		if hook.skip_next_expose && hook.ctx.frame_index == hook.expose_frame_index && pw == cur_w && ph == cur_h {
			hook.skip_next_expose = false
			return true
		}
		hook.skip_next_expose = false
	} else if pw == cur_w && ph == cur_h {
		return true
	}

	freq := f64(sdl3.GetPerformanceFrequency())
	now_ticks := sdl3.GetPerformanceCounter()
	dt: f32 = 1.0 / 60.0
	if freq > 0 && hook.last_watch_ticks > 0 && now_ticks > hook.last_watch_ticks {
		dt = clamp(f32(f64(now_ticks - hook.last_watch_ticks) / freq), 1.0 / 500.0, 0.05)
	}
	hook.last_watch_ticks = now_ticks
	now_s := freq > 0 ? f64(now_ticks) / freq : 0.0

	hook.in_render = true
	hook.ctx.in_live_resize = true
	defer {
		hook.ctx.in_live_resize = false
		hook.in_render = false
	}

	update_window_metrics(hook.ctx, hook.window)
	hook.on_redraw(hook.userdata, dt, now_s)
	if et != .WINDOW_EXPOSED {
		hook.skip_next_expose = true
		hook.expose_frame_index = hook.ctx.frame_index
	}
	return true
}

install_live_resize :: proc(hook: ^Live_Resize_Hook, window: ^sdl3.Window, ctx: ^Context, on_redraw: Live_Resize_Proc, userdata: rawptr) -> bool {
	if hook == nil || window == nil || ctx == nil || on_redraw == nil { return false }
	if hook.installed || hook.watch_installed {
		uninstall_live_resize(hook)
	}

	props := sdl3.GetWindowProperties(window)
	hwnd := win.HWND(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd == nil { return false }

	slot := -1
	for i := 0; i < MAX_LIVE_RESIZE_HOOKS; i += 1 {
		if g_live_resize_hooks[i] == nil {
			slot = i
			break
		}
	}
	if slot < 0 { return false }

	hook^ = Live_Resize_Hook{
		hwnd      = hwnd,
		window    = window,
		wid       = sdl3.GetWindowID(window),
		ctx       = ctx,
		on_redraw = on_redraw,
		userdata  = userdata,
		event_ctx = context,
		main_tid  = sync.current_thread_id(),
	}
	g_live_resize_hooks[slot] = hook

	prev := win.SetWindowLongPtrW(hwnd, win.GWLP_WNDPROC, win.LONG_PTR(uintptr(rawptr(live_resize_wndproc))))
	if prev == 0 {
		g_live_resize_hooks[slot] = nil
		hook^ = {}
		return false
	}
	hook.orig_wndproc = win.WNDPROC(rawptr(uintptr(prev)))
	hook.installed = true

	if !sdl3.AddEventWatch(live_resize_event_watch, hook) {
		uninstall_live_resize(hook)
		return false
	}
	hook.watch_installed = true
	return true
}

uninstall_live_resize :: proc(hook: ^Live_Resize_Hook) {
	if hook == nil { return }
	if hook.watch_installed {
		hook.watch_installed = false
		sdl3.RemoveEventWatch(live_resize_event_watch, hook)
	}
	uninstall_live_resize_wndproc(hook)
	hook.window = nil
	hook.wid = 0
	hook.ctx = nil
	hook.on_redraw = nil
	hook.userdata = nil
	hook.in_render = false
	hook.skip_next_expose = false
}
