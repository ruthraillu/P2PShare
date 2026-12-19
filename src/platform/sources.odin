package platform

import "base:runtime"
import "core:fmt"
import "core:strings"
import win "core:sys/windows"
import "../config"

foreign import kernel32_extra "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32_extra {
	QueryFullProcessImageNameW :: proc(
		hProcess: win.HANDLE,
		dwFlags: win.DWORD,
		lpExeName: win.LPWSTR,
		lpdwSize: ^win.DWORD,
	) -> win.BOOL ---

	SetPriorityClass :: proc(
		hProcess: win.HANDLE,
		dwPriorityClass: win.DWORD,
	) -> win.BOOL ---

	GetPriorityClass :: proc(
		hProcess: win.HANDLE,
	) -> win.DWORD ---
}

Source_Kind :: enum {
	Monitor,
	Window,
}

Capture_Source :: struct {
	id:         u64,
	kind:       Source_Kind,
	title:      string,
	width:      u32,
	height:     u32,
	process_id: u32,
}

usable_capture_size :: proc(w, h: u32) -> bool {
	return w >= 64 && h >= 64
}

process_executable_name :: proc(pid: u32, allocator := context.allocator) -> (name: string, ok: bool) {
	if pid == 0 { return "", false }
	handle := win.OpenProcess(win.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if handle == nil { return "", false }
	defer win.CloseHandle(handle)

	buf: [1024]u16
	sz := win.DWORD(len(buf))
	if !QueryFullProcessImageNameW(handle, 0, &buf[0], &sz) || sz == 0 {
		return "", false
	}
	full, err := win.utf16_to_utf8(buf[:sz], context.temp_allocator)
	if err != nil { return "", false }

	idx := strings.last_index_any(full, `\/`)
	leaf := idx >= 0 ? full[idx+1:] : full
	if len(leaf) == 0 { return "", false }
	return strings.clone(leaf, allocator), true
}

is_window_minimized :: proc(id: u64) -> bool {
	if id == 0 { return false }
	hwnd := win.HWND(uintptr(id))
	return bool(win.IsWindow(hwnd)) && bool(win.IsIconic(hwnd))
}

apply_process_priority :: proc(priority: config.Process_Priority) -> bool {
	class: win.DWORD = priority == .Normal ? win.NORMAL_PRIORITY_CLASS : win.ABOVE_NORMAL_PRIORITY_CLASS
	return bool(SetPriorityClass(win.GetCurrentProcess(), class))
}

@(private)
Enum_Ctx :: struct {
	exclude_hwnd: win.HWND,
	sources:      ^[dynamic]Capture_Source,
	allocator:    runtime.Allocator,
}

@(private)
monitor_enum_cb :: proc "system" (monitor: win.HMONITOR, hdc: win.HDC, rect_ptr: win.LPRECT, data: win.LPARAM) -> win.BOOL {
	context = runtime.default_context()
	_ = hdc
	_ = rect_ptr
	ctx := (^Enum_Ctx)(uintptr(data))

	info := win.MONITORINFOEXW{}
	info.cbSize = size_of(win.MONITORINFOEXW)
	if win.GetMonitorInfoW(monitor, cast(win.LPMONITORINFO)&info) {
		r := info.rcMonitor
		dev_len := 0
		for dev_len < len(info.szDevice) && info.szDevice[dev_len] != 0 {
			dev_len += 1
		}
		dev_name, _ := win.utf16_to_utf8(info.szDevice[:dev_len], context.temp_allocator)
		primary := (info.dwFlags & 1) != 0 ? " (primary)" : ""
		append(ctx.sources, Capture_Source{
			id         = u64(uintptr(monitor)),
			kind       = .Monitor,
			title      = fmt.aprintf("Monitor %s%s", dev_name, primary, allocator = ctx.allocator),
			width      = u32(max(r.right - r.left, 0)),
			height     = u32(max(r.bottom - r.top, 0)),
			process_id = 0,
		})
	}
	return true
}

DWMWA_CLOAKED :: 14

@(private)
window_enum_cb :: proc "system" (hwnd: win.HWND, data: win.LPARAM) -> win.BOOL {
	context = runtime.default_context()
	ctx := (^Enum_Ctx)(uintptr(data))
	if hwnd == ctx.exclude_hwnd || !win.IsWindowVisible(hwnd) {
		return true
	}
	text_len := win.GetWindowTextLengthW(hwnd)
	if text_len <= 0 {
		return true
	}
	ex_style := u32(win.GetWindowLongPtrW(hwnd, win.GWL_EXSTYLE))
	if (ex_style & u32(win.WS_EX_TOOLWINDOW)) != 0 {
		return true
	}

	cloaked: u32
	if win.DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked, size_of(cloaked)) >= 0 && cloaked != 0 {
		return true
	}

	buf: [512]u16
	actual := win.GetWindowTextW(hwnd, &buf[0], i32(len(buf)))
	if actual <= 0 { return true }
	rect: win.RECT
	if !win.GetWindowRect(hwnd, &rect) || rect.right <= rect.left || rect.bottom <= rect.top {
		return true
	}

	title, err := win.utf16_to_utf8(buf[:actual], ctx.allocator)
	if err != nil { return true }

	pid: win.DWORD
	win.GetWindowThreadProcessId(hwnd, &pid)

	append(ctx.sources, Capture_Source{
		id         = u64(uintptr(hwnd)),
		kind       = .Window,
		title      = title,
		width      = u32(rect.right - rect.left),
		height     = u32(rect.bottom - rect.top),
		process_id = u32(pid),
	})
	return true
}

enumerate_sources :: proc(exclude_hwnd: rawptr = nil, allocator := context.allocator) -> [dynamic]Capture_Source {
	sources := make([dynamic]Capture_Source, allocator)
	ctx := Enum_Ctx{
		exclude_hwnd = win.HWND(exclude_hwnd),
		sources      = &sources,
		allocator    = allocator,
	}
	_ = win.EnumDisplayMonitors(nil, nil, monitor_enum_cb, win.LPARAM(uintptr(&ctx)))
	_ = win.EnumWindows(window_enum_cb, win.LPARAM(uintptr(&ctx)))
	return sources
}

destroy_sources :: proc(sources: ^[dynamic]Capture_Source, allocator := context.allocator) {
	for s in sources^ { delete(s.title, allocator) }
	delete(sources^)
	sources^ = nil
}
