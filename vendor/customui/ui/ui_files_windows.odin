package ui

import "core:fmt"
import "core:strings"
import win "core:sys/windows"

foreign import _fb_kernel32 "system:Kernel32.lib"

@(private)
@(default_calling_convention = "system")
foreign _fb_kernel32 {
	GetLogicalDrives :: proc() -> u32 ---
}

@(private)
_fb_get_cwd :: proc(allocator := context.temp_allocator) -> string {
	buf: [1024]u16
	n := win.GetCurrentDirectoryW(u32(len(buf)), &buf[0])
	if n == 0 || int(n) >= len(buf) { return "." }
	s, err := win.utf16_to_utf8(buf[:n], allocator)
	if err != nil || len(s) == 0 { return "." }
	return s
}

fs_list_dir :: proc(user: rawptr, path: string, out: ^[dynamic]File_Entry, hidden: bool) -> bool {
	_ = user
	dir := len(path) > 0 ? path : "."
	pat: string
	if _fb_is_sep(dir[len(dir) - 1]) {
		pat = fmt.tprintf("%s*", dir)
	} else {
		pat = fmt.tprintf("%s\\*", dir)
	}
	wpat := win.utf8_to_wstring(pat, context.temp_allocator)
	fd: win.WIN32_FIND_DATAW
	h := win.FindFirstFileW(wpat, &fd)
	if h == win.INVALID_HANDLE_VALUE {
		return false
	}
	defer win.FindClose(h)

	for {
		name_len := 0
		for name_len < len(fd.cFileName) && fd.cFileName[name_len] != 0 {
			name_len += 1
		}
		name_utf8, err := win.utf16_to_utf8(fd.cFileName[:name_len], context.temp_allocator)
		if err == nil && len(name_utf8) > 0 && name_utf8 != "." && name_utf8 != ".." {
			is_hid := (fd.dwFileAttributes & win.FILE_ATTRIBUTE_HIDDEN) != 0 || name_utf8[0] == '.'
			if hidden || !is_hid {
				is_dir := (fd.dwFileAttributes & win.FILE_ATTRIBUTE_DIRECTORY) != 0
				sz := is_dir ? u64(0) : (u64(fd.nFileSizeHigh) << 32) | u64(fd.nFileSizeLow)
				ft := (u64(fd.ftLastWriteTime.dwHighDateTime) << 32) | u64(fd.ftLastWriteTime.dwLowDateTime)
				mod_s := ft > 116444736000000000 ? i64(ft / 10000000) - 11644473600 : 0
				append(out, File_Entry{
					name     = strings.clone(name_utf8),
					is_dir   = is_dir,
					size     = sz,
					modified = mod_s,
				})
			}
		}
		if !win.FindNextFileW(h, &fd) { break }
	}
	return true
}

@(private)
_fb_populate_volumes :: proc(state: ^File_Browser_State) {
	mask := GetLogicalDrives()
	for i: u32 = 0; i < 26; i += 1 {
		if (mask & (1 << i)) != 0 {
			ch := u8('A' + i)
			drv := fmt.tprintf("%c:\\", ch)
			lbl := fmt.tprintf("Drive (%c:)", ch)
			append(&state.places, File_Place{
				label     = strings.clone(lbl),
				path      = strings.clone(drv),
				icon      = ICON_HARD_DRIVE,
				is_volume = true,
			})
		}
	}
}
