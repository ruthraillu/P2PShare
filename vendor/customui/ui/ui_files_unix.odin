#+build !windows
package ui

import "core:os"
import "core:strings"
import "core:time"

@(private)
_fb_get_cwd :: proc(allocator := context.temp_allocator) -> string {
	cwd, err := os.get_working_directory(allocator)
	if err != nil || len(cwd) == 0 { return "." }
	return cwd
}

fs_list_dir :: proc(user: rawptr, path: string, out: ^[dynamic]File_Entry, hidden: bool) -> bool {
	_ = user
	dir := len(path) > 0 ? path : "."
	f, err := os.open(dir)
	if err != nil { return false }
	defer os.close(f)
	infos, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return false }
	for fi in infos {
		if len(fi.name) == 0 || fi.name == "." || fi.name == ".." { continue }
		if !hidden && fi.name[0] == '.' { continue }
		is_dir := fi.type == .Directory
		mod_s := time.to_unix_seconds(fi.modification_time)
		append(out, File_Entry{
			name     = strings.clone(fi.name),
			is_dir   = is_dir,
			size     = is_dir ? 0 : u64(max(fi.size, 0)),
			modified = mod_s,
		})
	}
	return true
}

@(private)
_fb_populate_volumes :: proc(state: ^File_Browser_State) {
	append(&state.places, File_Place{
		label     = strings.clone("/"),
		path      = strings.clone("/"),
		icon      = ICON_HARD_DRIVE,
		is_volume = true,
	})
}
