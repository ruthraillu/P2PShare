package platform

import win "core:sys/windows"
import sdl3 "vendor:sdl3"

Window_Resize_Hook :: struct {
	hwnd:         win.HWND,
	orig_wndproc: win.WNDPROC,
	installed:    bool,
	in_size_move: bool,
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
MAX_RESIZE_HOOKS :: 16

@(private)
g_resize_hooks: [MAX_RESIZE_HOOKS]^Window_Resize_Hook

@(private)
find_resize_hook :: proc "system" (hwnd: win.HWND) -> ^Window_Resize_Hook {
	for h in g_resize_hooks {
		if h != nil && h.hwnd == hwnd {
			return h
		}
	}
	return nil
}

install_resize_hook :: proc(hook: ^Window_Resize_Hook, window: ^sdl3.Window) -> bool {
	if hook == nil || window == nil { return false }
	if hook.installed { uninstall_resize_hook(hook) }

	props := sdl3.GetWindowProperties(window)
	hwnd := win.HWND(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd == nil { return false }

	slot := -1
	for i := 0; i < MAX_RESIZE_HOOKS; i += 1 {
		if g_resize_hooks[i] == nil {
			slot = i
			break
		}
	}
	if slot < 0 { return false }

	hook.hwnd = hwnd
	hook.in_size_move = false
	g_resize_hooks[slot] = hook

	prev := win.SetWindowLongPtrW(hwnd, win.GWLP_WNDPROC, win.LONG_PTR(uintptr(rawptr(resize_hook_wndproc))))
	if prev == 0 {
		g_resize_hooks[slot] = nil
		hook.hwnd = nil
		return false
	}
	hook.orig_wndproc = win.WNDPROC(rawptr(uintptr(prev)))
	hook.installed = true
	return true
}

uninstall_resize_hook :: proc "system" (hook: ^Window_Resize_Hook) {
	if hook == nil || !hook.installed { return }
	if hook.hwnd != nil && hook.orig_wndproc != nil {
		_ = win.SetWindowLongPtrW(hook.hwnd, win.GWLP_WNDPROC, win.LONG_PTR(uintptr(rawptr(hook.orig_wndproc))))
	}
	for i := 0; i < MAX_RESIZE_HOOKS; i += 1 {
		if g_resize_hooks[i] == hook {
			g_resize_hooks[i] = nil
		}
	}
	hook.installed = false
	hook.in_size_move = false
	hook.hwnd = nil
	hook.orig_wndproc = nil
}

@(private)
resize_hook_wndproc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	hook := find_resize_hook(hwnd)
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
		uninstall_resize_hook(hook)
		return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
	}

	return win.CallWindowProcW(orig, hwnd, msg, wparam, lparam)
}
