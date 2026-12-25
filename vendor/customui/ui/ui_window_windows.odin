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
	hwnd:             win.HWND,
	orig_wndproc:     win.WNDPROC,
	installed:        bool,
	in_size_move:     bool,
	window:           ^sdl3.Window,
	ctx:              ^Context,
	on_redraw:        Live_Resize_Proc,
	userdata:         rawptr,
	event_ctx:        runtime.Context,
	main_tid:         int,
	in_render:        bool,
	last_watch_ticks: u64,
}

@(private)
WM_NCUAHDRAWCAPTION :: win.UINT(0x00AE)
@(private)
WM_NCUAHDRAWFRAME :: win.UINT(0x00AF)
@(private)
SIZE_MINIMIZED :: win.WPARAM(1)

@(private)
NCCALCSIZE_PARAMS :: struct {
	rgrc:  [3]win.RECT,
	lppos: ^win.WINDOWPOS,
}

@(private)
MAX_LIVE_RESIZE_HOOKS :: 16

@(private)
Custom_Window_Entry :: struct {
	hwnd:                win.HWND,
	window:              ^sdl3.Window,
	custom_border:       bool,
	composition_enabled: bool,
	owned_hwnd:          bool,
}

@(private)
g_custom_window_class_ok: bool
@(private)
g_creating_custom_border: bool
@(private)
g_custom_windows: [MAX_LIVE_RESIZE_HOOKS]Custom_Window_Entry
@(private)
g_live_resize_hooks: [MAX_LIVE_RESIZE_HOOKS]^Live_Resize_Hook

@(private)
find_custom_window_by_hwnd :: proc "system" (hwnd: win.HWND) -> ^Custom_Window_Entry {
	if hwnd == nil { return nil }
	for i := 0; i < MAX_LIVE_RESIZE_HOOKS; i += 1 {
		if g_custom_windows[i].hwnd == hwnd {
			return &g_custom_windows[i]
		}
	}
	return nil
}

@(private)
find_custom_window_by_sdl :: proc(window: ^sdl3.Window) -> ^Custom_Window_Entry {
	if window == nil { return nil }
	for i := 0; i < MAX_LIVE_RESIZE_HOOKS; i += 1 {
		if g_custom_windows[i].window == window {
			return &g_custom_windows[i]
		}
	}
	return nil
}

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
apply_dwm_custom_frame :: proc "system" (hwnd: win.HWND, entry: ^Custom_Window_Entry) {
	enabled: win.BOOL = false
	_ = win.DwmIsCompositionEnabled(&enabled)
	if entry != nil {
		entry.composition_enabled = bool(enabled)
	}
	if bool(enabled) {
		margins := win.MARGINS{0, 0, 1, 0}
		_ = win.DwmExtendFrameIntoClientArea(hwnd, &margins)
		policy := win.DWORD(win.DWMNCRENDERINGPOLICY.DWMNCRP_ENABLED)
		_ = win.DwmSetWindowAttribute(
			hwnd,
			win.DWORD(win.DWMWINDOWATTRIBUTE.DWMWA_NCRENDERING_POLICY),
			&policy,
			size_of(policy),
		)
	}
}

// Mirrors raddebugger's Win32 custom-border message handling for WS_EX_NOREDIRECTIONBITMAP windows.
@(private)
handle_custom_border_msg :: proc "system" (
	hwnd: win.HWND,
	msg: win.UINT,
	wparam: win.WPARAM,
	lparam: win.LPARAM,
	ctx: ^Context,
) -> (res: win.LRESULT, handled: bool) {
	entry := find_custom_window_by_hwnd(hwnd)
	is_custom := g_creating_custom_border || (entry != nil && entry.custom_border)
	if !is_custom {
		return 0, false
	}

	switch msg {
	case win.WM_ERASEBKGND:
		return 1, true

	case win.WM_NCPAINT:
		if g_creating_custom_border || (entry != nil && !entry.composition_enabled) {
			return 0, true
		}
		return 0, false

	case win.WM_DWMCOMPOSITIONCHANGED:
		apply_dwm_custom_frame(hwnd, entry)
		return 0, true

	case WM_NCUAHDRAWCAPTION, WM_NCUAHDRAWFRAME:
		return 0, true

	case win.WM_NCACTIVATE:
		return win.DefWindowProcW(hwnd, msg, wparam, -1), true

	case win.WM_NCCALCSIZE:
		window_style := u32(win.GetWindowLongPtrW(hwnd, win.GWL_STYLE))
		is_fullscreen := (window_style & u32(win.WS_OVERLAPPEDWINDOW)) == 0
		if !is_fullscreen && lparam != 0 {
			rect: ^win.RECT
			if wparam == 0 {
				rect = (^win.RECT)(uintptr(lparam))
			} else {
				rect = &((^NCCALCSIZE_PARAMS)(uintptr(lparam)).rgrc[0])
			}
			if bool(win.IsZoomed(hwnd)) {
				mon := win.MonitorFromWindow(hwnd, .MONITOR_DEFAULTTONEAREST)
				mi := win.MONITORINFO{cbSize = size_of(win.MONITORINFO)}
				if mon != nil && bool(win.GetMonitorInfoW(mon, &mi)) {
					rect^ = mi.rcWork
					// Leave 1px at the bottom when the taskbar is auto-hidden so hover still reveals it.
					if mi.rcWork == mi.rcMonitor {
						rect.bottom -= 1
					}
				} else {
					dpi := win.GetDpiForWindow(hwnd)
					if dpi == 0 { dpi = 96 }
					frame_x := win.GetSystemMetricsForDpi(win.SM_CXFRAME, dpi)
					frame_y := win.GetSystemMetricsForDpi(win.SM_CYFRAME, dpi)
					padding := win.GetSystemMetricsForDpi(win.SM_CXPADDEDBORDER, dpi)
					rect.left   += frame_x + padding
					rect.right  -= frame_x + padding
					rect.top    += frame_y + padding
					rect.bottom -= frame_y + padding + 1
				}
			} else {
				dpi := win.GetDpiForWindow(hwnd)
				if dpi == 0 { dpi = 96 }
				frame_x := win.GetSystemMetricsForDpi(win.SM_CXFRAME, dpi)
				frame_y := win.GetSystemMetricsForDpi(win.SM_CYFRAME, dpi)
				padding := win.GetSystemMetricsForDpi(win.SM_CXPADDEDBORDER, dpi)
				rect.right  -= frame_x + padding
				rect.left   += frame_x + padding
				rect.bottom -= frame_y + padding
			}
		}
		return 0, true

	case win.WM_NCHITTEST:
		window_style := u32(win.GetWindowLongPtrW(hwnd, win.GWL_STYLE))
		is_fullscreen := (window_style & u32(win.WS_OVERLAPPEDWINDOW)) == 0
		if is_fullscreen {
			return 0, false
		}
		maximized := bool(win.IsZoomed(hwnd))
		if !maximized {
			def_res := win.DefWindowProcW(hwnd, msg, wparam, lparam)
			switch def_res {
			case win.HTNOWHERE, win.HTRIGHT, win.HTLEFT, win.HTTOPLEFT,
			     win.HTTOPRIGHT, win.HTBOTTOMRIGHT, win.HTBOTTOM, win.HTBOTTOMLEFT:
				return def_res, true
			}
		}

		pt := win.POINT{
			x = i32(i16(lparam & 0xFFFF)),
			y = i32(i16((lparam >> 16) & 0xFFFF)),
		}
		_ = win.ScreenToClient(hwnd, &pt)

		if !maximized {
			dpi := win.GetDpiForWindow(hwnd)
			if dpi == 0 { dpi = 96 }
			frame_x := win.GetSystemMetricsForDpi(win.SM_CXFRAME, dpi)
			frame_y := win.GetSystemMetricsForDpi(win.SM_CYFRAME, dpi)
			if pt.y >= 0 && pt.y < frame_y {
				rc: win.RECT
				if bool(win.GetClientRect(hwnd, &rc)) {
					if pt.x < frame_x { return win.HTTOPLEFT, true }
					if pt.x >= (rc.right - rc.left) - frame_x { return win.HTTOPRIGHT, true }
				}
				return win.HTTOP, true
			}
		}
		if ctx != nil {
			drag := ctx.title_bar_drag_rect
			if drag.x1 - drag.x0 > 1.0 &&
			   f32(pt.x) >= drag.x0 && f32(pt.x) < drag.x1 &&
			   f32(pt.y) >= drag.y0 && f32(pt.y) < drag.y1 {
				return win.HTCAPTION, true
			}
		}
		return win.HTCLIENT, true
	}

	return 0, false
}

@(private)
custom_window_base_wndproc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	if res, handled := handle_custom_border_msg(hwnd, msg, wparam, lparam, nil); handled {
		return res
	}
	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

@(private)
ensure_custom_window_class :: proc() -> bool {
	if g_custom_window_class_ok { return true }
	hinst := win.HINSTANCE(win.GetModuleHandleW(nil))
	cls_name := win.utf8_to_wstring("CustomUI_Window")
	wc := win.WNDCLASSEXW{
		cbSize        = size_of(win.WNDCLASSEXW),
		style         = win.CS_HREDRAW | win.CS_VREDRAW,
		lpfnWndProc   = custom_window_base_wndproc,
		hInstance     = hinst,
		hCursor       = win.LoadCursorW(nil, win.LPCWSTR(win._IDC_ARROW)),
		lpszClassName = cls_name,
	}
	if win.RegisterClassExW(&wc) == 0 {
		existing: win.WNDCLASSEXW
		existing.cbSize = size_of(win.WNDCLASSEXW)
		if !bool(win.GetClassInfoExW(hinst, cls_name, &existing)) {
			return false
		}
	}
	g_custom_window_class_ok = true
	return true
}

// Creates a Win32 HWND with WS_EX_NOREDIRECTIONBITMAP (when custom_border=true) and wraps it in SDL3.
create_window :: proc(title: string, width, height: i32, flags: sdl3.WindowFlags = {}, custom_border: bool = true) -> ^sdl3.Window {
	if !custom_border {
		c_buf: [256]u8
		n := min(len(title), len(c_buf) - 1)
		copy(c_buf[:n], title[:n])
		c_buf[n] = 0
		return sdl3.CreateWindow(cstring(&c_buf[0]), width, height, flags)
	}

	if !ensure_custom_window_class() {
		return nil
	}

	slot := -1
	for i := 0; i < MAX_LIVE_RESIZE_HOOKS; i += 1 {
		if g_custom_windows[i].hwnd == nil {
			slot = i
			break
		}
	}
	if slot < 0 {
		return nil
	}

	hinst := win.HINSTANCE(win.GetModuleHandleW(nil))
	title_w := win.utf8_to_wstring(title, context.temp_allocator)
	cls_w := win.utf8_to_wstring("CustomUI_Window", context.temp_allocator)

	style := win.WS_OVERLAPPEDWINDOW | win.WS_SIZEBOX
	if !(.RESIZABLE in flags) {
		style &= ~(win.WS_THICKFRAME | win.WS_MAXIMIZEBOX | win.WS_SIZEBOX)
	}
	ex_style := win.WS_EX_APPWINDOW | win.WS_EX_NOREDIRECTIONBITMAP
	if .ALWAYS_ON_TOP in flags {
		ex_style |= win.WS_EX_TOPMOST
	}
	if .NOT_FOCUSABLE in flags {
		ex_style |= win.WS_EX_NOACTIVATE
	}

	g_creating_custom_border = true
	hwnd := win.CreateWindowExW(
		ex_style,
		cls_w,
		title_w,
		style,
		win.CW_USEDEFAULT,
		win.CW_USEDEFAULT,
		max(width, 1),
		max(height, 1),
		nil,
		nil,
		hinst,
		nil,
	)
	g_creating_custom_border = false
	if hwnd == nil {
		return nil
	}

	g_custom_windows[slot] = Custom_Window_Entry{
		hwnd          = hwnd,
		custom_border = true,
		owned_hwnd    = true,
	}
	apply_dwm_custom_frame(hwnd, &g_custom_windows[slot])

	props := sdl3.CreateProperties()
	defer sdl3.DestroyProperties(props)
	_ = sdl3.SetPointerProperty(props, sdl3.PROP_WINDOW_CREATE_WIN32_HWND_POINTER, rawptr(hwnd))
	if .HIGH_PIXEL_DENSITY in flags {
		_ = sdl3.SetBooleanProperty(props, sdl3.PROP_WINDOW_CREATE_HIGH_PIXEL_DENSITY_BOOLEAN, true)
	}
	window := sdl3.CreateWindowWithProperties(props)
	if window == nil {
		g_custom_windows[slot] = {}
		_ = win.DestroyWindow(hwnd)
		return nil
	}
	g_custom_windows[slot].window = window

	// Re-apply frame bounds after SDL3 attaches so WM_NCCALCSIZE takes effect cleanly.
	_ = win.SetWindowPos(
		hwnd,
		nil,
		0, 0, 0, 0,
		win.SWP_FRAMECHANGED | win.SWP_NOMOVE | win.SWP_NOSIZE | win.SWP_NOZORDER | win.SWP_NOACTIVATE,
	)
	if !(.HIDDEN in flags) {
		_ = sdl3.ShowWindow(window)
	}
	return window
}

destroy_window :: proc(window: ^sdl3.Window) {
	if window == nil { return }
	entry := find_custom_window_by_sdl(window)
	owned_hwnd: win.HWND
	if entry != nil {
		if entry.owned_hwnd {
			owned_hwnd = entry.hwnd
		}
		entry^ = {}
	}
	sdl3.DestroyWindow(window)
	if owned_hwnd != nil && bool(win.IsWindow(owned_hwnd)) {
		_ = win.DestroyWindow(owned_hwnd)
	}
}

@(private)
window_client_size :: proc(window: ^sdl3.Window) -> (w, h: i32, ok: bool) {
	if window == nil { return 0, 0, false }
	props := sdl3.GetWindowProperties(window)
	hwnd := win.HWND(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd != nil {
		rc: win.RECT
		if bool(win.GetClientRect(hwnd, &rc)) {
			cw := rc.right - rc.left
			ch := rc.bottom - rc.top
			if cw > 0 && ch > 0 {
				return cw, ch, true
			}
		}
	}
	pw, ph: i32
	if sdl3.GetWindowSizeInPixels(window, &pw, &ph) && pw > 0 && ph > 0 {
		return pw, ph, true
	}
	return 0, 0, false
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
live_resize_do_redraw :: proc(hook: ^Live_Resize_Hook) {
	if hook == nil || hook.in_render || hook.ctx == nil || hook.window == nil || hook.on_redraw == nil {
		return
	}
	if sync.current_thread_id() != hook.main_tid {
		return
	}
	if hook.ctx.in_live_resize {
		return
	}
	rc: win.RECT
	if !bool(win.GetClientRect(hook.hwnd, &rc)) {
		return
	}
	cw := rc.right - rc.left
	ch := rc.bottom - rc.top
	if cw <= 0 || ch <= 0 {
		return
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

	if res, handled := handle_custom_border_msg(hwnd, msg, wparam, lparam, hook.ctx); handled {
		return res
	}

	if msg == win.WM_ENTERSIZEMOVE {
		hook.in_size_move = true
		return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
	}

	if msg == win.WM_EXITSIZEMOVE {
		hook.in_size_move = false
		return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
	}

	if msg == win.WM_SIZE || msg == win.WM_PAINT {
		if msg == win.WM_SIZE {
			// Let SDL3 update its cached window metrics before we paint the resized frame.
			_ = win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
			if wparam == SIZE_MINIMIZED {
				return 0
			}
		}
		if !hook.in_render && !bool(win.IsIconic(hwnd)) {
			context = hook.event_ctx
			ps: win.PAINTSTRUCT
			_ = win.BeginPaint(hwnd, &ps)
			live_resize_do_redraw(hook)
			_ = win.EndPaint(hwnd, &ps)
			_ = win.DwmFlush()
			return 0
		}
		if msg == win.WM_PAINT {
			ps: win.PAINTSTRUCT
			_ = win.BeginPaint(hwnd, &ps)
			_ = win.EndPaint(hwnd, &ps)
		}
		return 0
	}

	if msg == win.WM_NCDESTROY {
		uninstall_live_resize_wndproc(hook)
		return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
	}

	return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
}

install_live_resize :: proc(hook: ^Live_Resize_Hook, window: ^sdl3.Window, ctx: ^Context, on_redraw: Live_Resize_Proc, userdata: rawptr) -> bool {
	if hook == nil || window == nil || ctx == nil || on_redraw == nil { return false }
	if hook.installed {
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
	return true
}

uninstall_live_resize :: proc(hook: ^Live_Resize_Hook) {
	if hook == nil { return }
	uninstall_live_resize_wndproc(hook)
	hook.window = nil
	hook.ctx = nil
	hook.on_redraw = nil
	hook.userdata = nil
	hook.in_render = false
}
