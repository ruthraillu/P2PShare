package ui

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import sdl3 "vendor:sdl3"
import "clay"

// ============================================================================
// File Browser (Local Disk & Virtual FS, Striped Rows, Custom Columns)
// ============================================================================

File_Entry :: struct {
	name:     string, // owned by File_Browser_State (or caller if custom list_fn)
	is_dir:   bool,
	size:     u64,    // bytes (0 for directories)
	modified: i64,    // Unix seconds UTC (0 = unknown)
	user_u64: u64,    // optional app metadata tag for custom columns
}

File_Column_Kind :: enum {
	Name,
	Modified,
	Size,
	Extension,
	Custom,
}

File_Column_Align :: enum {
	Left,
	Right,
}

File_Column :: struct {
	title:     string,
	kind:      File_Column_Kind,
	width:     f32,               // 0 = flex grow, >0 = fixed logical px
	align:     File_Column_Align,
	sortable:  bool,
	custom_id: int,               // passed to format_cell / compare_cell for .Custom
}

File_Place :: struct {
	label:     string,
	path:      string,
	icon:      rune,
	is_volume: bool,
}

File_List_Proc :: #type proc(user: rawptr, path: string, out: ^[dynamic]File_Entry, hidden: bool) -> bool
File_Format_Cell_Proc :: #type proc(user: rawptr, entry: ^File_Entry, col: File_Column, buf: []u8) -> string
File_Compare_Cell_Proc :: #type proc(user: rawptr, a, b: ^File_Entry, col: File_Column) -> int

FB_MAX_TREE_DEPTH :: 16
FB_MAX_TREE_ROWS  :: 8192

File_Tree_Row :: struct {
	entry:     File_Entry, // owns entry.name
	full_path: string,     // owned full path
	depth:     int,
	expanded:  bool,
}

File_Browser_Options :: struct {
	width:             f32,                    // 0 = SizingGrow(), >0 = fixed logical px
	height:            f32,                    // default 380 logical px
	filter:            string,                 // glob patterns e.g. "*.odin;*.md" (folders always show)
	folders_only:      bool,                   // hide files, show only directories
	hidden:            bool,                   // show dotfiles / Windows hidden files
	no_places:         bool,                   // hide places/drives sidebar
	places:            []File_Place,           // custom sidebar places (empty = OS defaults + drives)
	striped:           bool,                   // alternating subtle row shading
	tree_view:         bool,                   // Directory Opus-style inline expandable folders
	remember_expanded: bool,                   // preserve expanded folder paths when changing directory
	column_dividers:   bool,                   // draw 1px vertical hairlines between metadata columns
	font_id:           u16,                    // 0 = FONT_ID_TEXT, or FONT_ID_MONO for all text in widget
	columns:           []File_Column,          // empty = default Name | Date modified | Size
	user_data:         rawptr,                 // passed to list_fn / format_cell / compare_cell
	list_fn:           File_List_Proc,         // nil = local filesystem
	format_cell:       File_Format_Cell_Proc,  // formats .Custom columns
	compare_cell:      File_Compare_Cell_Proc, // optional sort comparator for .Custom columns
}

File_Browser_Result :: struct {
	picked:    string, // frame-allocated full path when file double-clicked / Enter pressed
	selected:  string, // frame-allocated full path of currently selected entry (empty if none)
	navigated: bool,   // true on frames where current directory changed
	had_error: bool,   // true if current directory failed to read
	tree_view: bool,   // active tree-view toggle state (toolbar + option)
}

File_Browser_State :: struct {
	path_buf:       [1024]u8,
	path_len:       int,
	loaded_buf:     [1024]u8,
	loaded_len:     int,
	loaded_hidden:  bool,

	entries:        [dynamic]File_Entry,
	order:          [dynamic]int,
	places:         [dynamic]File_Place,
	places_init:    bool,

	tree_mode:         bool,
	last_opt_tree:     bool,
	tree_dirty:        bool,
	tree_rows:         [dynamic]File_Tree_Row,
	expanded_paths:    [dynamic]string,
	selected_path_buf: [1024]u8,
	selected_path_len: int,

	sort_col:       int,
	sort_desc:      bool,
	order_dirty:    bool,
	last_filter:    [128]u8,
	last_filter_n:  int,
	last_glob:      [128]u8,
	last_glob_n:    int,
	last_folders_only: bool,

	selected_idx:   int, // index into entries (flat) or tree_rows (tree mode); -1 = none
	list_scroll_y:  f32,
	list_target_y:  f32,
	places_scroll:  Scroll_Area_State,
	path_bar_state: Path_Bar_State,
	filter_edit:    Line_Edit_State,

	hist:           [16][1024]u8,
	hist_len:       [16]int,
	hist_count:     int,
	hist_pos:       int,

	had_error:      bool,
	initialized:    bool,
	need_reload:    bool,
}

DEFAULT_FILE_COLUMNS := [3]File_Column{
	{title = "Name",          kind = .Name,     width = 0,   align = .Left,  sortable = true},
	{title = "Date modified", kind = .Modified, width = 148, align = .Left,  sortable = true},
	{title = "Size",          kind = .Size,     width = 84,  align = .Right, sortable = true},
}

file_browser_path :: proc(state: ^File_Browser_State) -> string {
	return string(state.path_buf[:state.path_len])
}

file_browser_set_path :: proc(state: ^File_Browser_State, path: string) {
	n := min(len(path), len(state.path_buf))
	if n > 0 {
		copy(state.path_buf[:n], path[:n])
	}
	state.path_len = n
	state.selected_path_len = 0
	state.need_reload = true
	state.tree_dirty = true
}

@(private)
_fb_free_tree_rows :: proc(state: ^File_Browser_State) {
	for r in state.tree_rows {
		delete(r.entry.name)
		delete(r.full_path)
	}
	clear(&state.tree_rows)
}

file_browser_clear_expanded :: proc(state: ^File_Browser_State) {
	for ep in state.expanded_paths {
		delete(ep)
	}
	clear(&state.expanded_paths)
	state.tree_dirty = true
}

file_browser_state_destroy :: proc(state: ^File_Browser_State) {
	_fb_free_tree_rows(state)
	delete(state.tree_rows)
	for ep in state.expanded_paths {
		delete(ep)
	}
	delete(state.expanded_paths)
	for e in state.entries {
		delete(e.name)
	}
	delete(state.entries)
	delete(state.order)
	for pl in state.places {
		delete(pl.label)
		delete(pl.path)
	}
	delete(state.places)
	state^ = {}
}

@(private)
_fb_canon_path :: proc(path: string, allocator := context.temp_allocator) -> string {
	if len(path) == 0 { return "" }
	n := len(path)
	for n > 1 && _fb_is_sep(path[n - 1]) {
		if n == 3 && path[1] == ':' { break }
		n -= 1
	}
	buf := make([]u8, n, allocator)
	for i := 0; i < n; i += 1 {
		c := path[i]
		if _fb_is_sep(c) {
			c = '/'
		} else {
			when ODIN_OS == .Windows {
				c = _fb_ascii_lower(c)
			}
		}
		buf[i] = c
	}
	return string(buf)
}

@(private)
_fb_join_alloc :: proc(dir, name: string) -> string {
	if len(dir) == 0 { return strings.clone(name) }
	if len(name) == 0 { return strings.clone(dir) }
	if _fb_is_sep(dir[len(dir) - 1]) {
		return fmt.aprintf("%s%s", dir, name)
	}
	sep := strings.contains_rune(dir, '\\') ? "\\" : (strings.contains_rune(dir, '/') ? "/" : (ODIN_OS == .Windows ? "\\" : "/"))
	return fmt.aprintf("%s%s%s", dir, sep, name)
}

@(private)
_fb_is_expanded :: proc(state: ^File_Browser_State, path: string) -> bool {
	if len(state.expanded_paths) == 0 || len(path) == 0 { return false }
	cp := _fb_canon_path(path, context.temp_allocator)
	for ep in state.expanded_paths {
		if ep == cp { return true }
	}
	return false
}

file_browser_set_expanded :: proc(state: ^File_Browser_State, path: string, expand: bool) {
	if state == nil || len(path) == 0 { return }
	cp := _fb_canon_path(path, context.temp_allocator)
	if len(cp) == 0 { return }
	for ep, i in state.expanded_paths {
		if ep == cp {
			if !expand {
				delete(ep)
				unordered_remove(&state.expanded_paths, i)
				state.tree_dirty = true
			}
			return
		}
	}
	if expand {
		append(&state.expanded_paths, strings.clone(cp))
		state.tree_dirty = true
	}
}

@(private)
_fb_set_selected_path :: proc(state: ^File_Browser_State, path: string) {
	n := min(len(path), len(state.selected_path_buf))
	if n > 0 {
		copy(state.selected_path_buf[:n], path[:n])
	}
	state.selected_path_len = n
}

// ============================================================================
// Path, Glob & Formatting Helpers
// ============================================================================

@(private)
_fb_is_sep :: proc(c: u8) -> bool {
	return c == '/' || c == '\\'
}

@(private)
_fb_ascii_lower :: proc(c: u8) -> u8 {
	return (c >= 'A' && c <= 'Z') ? (c + 32) : c
}

@(private)
_fb_path_join :: proc(ctx: ^Context, dir, name: string) -> string {
	if len(dir) == 0 { return frame_fmt(ctx, "%s", name) }
	if len(name) == 0 { return frame_fmt(ctx, "%s", dir) }
	has_trail := _fb_is_sep(dir[len(dir) - 1])
	if has_trail {
		return frame_fmt(ctx, "%s%s", dir, name)
	}
	sep := strings.contains_rune(dir, '\\') ? "\\" : (strings.contains_rune(dir, '/') ? "/" : (ODIN_OS == .Windows ? "\\" : "/"))
	return frame_fmt(ctx, "%s%s%s", dir, sep, name)
}

@(private)
_fb_path_up :: proc(path: string, out_buf: []u8) -> (out: string, ok: bool) {
	n := len(path)
	for n > 1 && _fb_is_sep(path[n - 1]) {
		// Keep root "C:\" or "/"
		if n == 3 && path[1] == ':' { break }
		n -= 1
	}
	k := n
	for k > 0 && !_fb_is_sep(path[k - 1]) {
		k -= 1
	}
	if k == 0 { return "", false }
	end := k
	if k == 1 || (k == 3 && path[1] == ':') {
		if k >= n { return "", false }
		end = k
	} else {
		end = k - 1
	}
	cn := min(end, len(out_buf))
	copy(out_buf[:cn], path[:cn])
	return string(out_buf[:cn]), true
}

@(private)
_fb_path_below :: proc(path, base: string) -> bool {
	if len(base) == 0 || len(path) < len(base) { return false }
	bn := len(base)
	for bn > 1 && _fb_is_sep(base[bn - 1]) {
		if bn == 3 && base[1] == ':' { break }
		bn -= 1
	}
	if len(path) < bn { return false }
	for i := 0; i < bn; i += 1 {
		a := _fb_is_sep(path[i]) ? '/' : _fb_ascii_lower(path[i])
		b := _fb_is_sep(base[i]) ? '/' : _fb_ascii_lower(base[i])
		if a != b { return false }
	}
	if len(path) == bn { return true }
	if _fb_is_sep(base[bn - 1]) { return true }
	return _fb_is_sep(path[bn])
}

@(private)
_fb_glob_single :: proc(pat, s: string) -> bool {
	pi, si := 0, 0
	star_p, star_s := -1, 0
	for si < len(s) {
		if pi < len(pat) && pat[pi] == '*' {
			star_p = pi
			star_s = si
			pi += 1
		} else if pi < len(pat) && (pat[pi] == '?' || _fb_ascii_lower(pat[pi]) == _fb_ascii_lower(s[si])) {
			pi += 1
			si += 1
		} else if star_p >= 0 {
			pi = star_p + 1
			star_s += 1
			si = star_s
		} else {
			return false
		}
	}
	for pi < len(pat) && pat[pi] == '*' {
		pi += 1
	}
	return pi == len(pat)
}

@(private)
_fb_glob_match :: proc(patterns, name: string) -> bool {
	if len(patterns) == 0 { return true }
	rest := patterns
	for len(rest) > 0 {
		idx := strings.index_any(rest, ";,")
		part := strings.trim_space(idx >= 0 ? rest[:idx] : rest)
		if len(part) > 0 && _fb_glob_single(part, name) {
			return true
		}
		if idx < 0 { break }
		rest = rest[idx + 1:]
	}
	return false
}

@(private)
_fb_extension :: proc(name: string) -> string {
	dot := strings.last_index_byte(name, '.')
	if dot <= 0 || dot >= len(name) - 1 { return "" }
	return name[dot + 1:]
}

@(private)
_fb_icon_for_entry :: proc(e: ^File_Entry) -> rune {
	if e.is_dir { return ICON_FOLDER }
	ext := _fb_extension(e.name)
	if len(ext) == 0 { return ICON_FILE }
	el := strings.to_lower(ext, context.temp_allocator)
	switch el {
	case "png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "ico":
		return ICON_IMAGE
	case "odin", "c", "h", "cpp", "hpp", "rs", "go", "js", "ts", "py", "json", "toml", "yaml", "yml", "hlsl", "glsl", "bat", "sh":
		return ICON_CODE
	case "txt", "md", "pdf", "log", "csv":
		return ICON_FILE_TEXT
	case "zip", "gz", "tar", "7z", "rar":
		return ICON_ARCHIVE
	case "mp3", "wav", "flac", "ogg", "m4a":
		return ICON_MUSIC
	case "mp4", "mkv", "mov", "avi", "webm":
		return ICON_VIDEO
	}
	return ICON_FILE
}

@(private)
_fb_format_size :: proc(ctx: ^Context, e: ^File_Entry) -> string {
	if e.is_dir { return "-" }
	sz := f64(e.size)
	if sz < 1024.0 {
		return frame_fmt(ctx, "%d B", e.size)
	}
	if sz < 1024.0 * 1024.0 {
		return frame_fmt(ctx, "%.1f KB", sz / 1024.0)
	}
	if sz < 1024.0 * 1024.0 * 1024.0 {
		return frame_fmt(ctx, "%.1f MB", sz / (1024.0 * 1024.0))
	}
	return frame_fmt(ctx, "%.2f GB", sz / (1024.0 * 1024.0 * 1024.0))
}

@(private)
_fb_format_date :: proc(ctx: ^Context, unix_s: i64) -> string {
	if unix_s <= 0 { return "" }
	t := time.unix(unix_s, 0)
	y, mon, d := time.date(t)
	h, mn, _ := time.clock_from_time(t)
	months := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	mi := clamp(int(mon) - 1, 0, 11)
	return frame_fmt(ctx, "%s %d, %d %02d:%02d", months[mi], d, y, h, mn)
}

@(private)
_fb_nat_cmp :: proc(a, b: string) -> int {
	ia, ib := 0, 0
	for ia < len(a) && ib < len(b) {
		ca, cb := a[ia], b[ib]
		if ca >= '0' && ca <= '9' && cb >= '0' && cb <= '9' {
			for ia < len(a) && a[ia] == '0' { ia += 1 }
			for ib < len(b) && b[ib] == '0' { ib += 1 }
			sa, sb := ia, ib
			for ia < len(a) && a[ia] >= '0' && a[ia] <= '9' { ia += 1 }
			for ib < len(b) && b[ib] >= '0' && b[ib] <= '9' { ib += 1 }
			la, lb := ia - sa, ib - sb
			if la != lb { return la < lb ? -1 : 1 }
			for k := 0; k < la; k += 1 {
				if a[sa + k] != b[sb + k] {
					return a[sa + k] < b[sb + k] ? -1 : 1
				}
			}
		} else {
			la := _fb_ascii_lower(ca)
			lb := _fb_ascii_lower(cb)
			if la != lb { return la < lb ? -1 : 1 }
			ia += 1
			ib += 1
		}
	}
	if ia < len(a) { return 1 }
	if ib < len(b) { return -1 }
	return 0
}

// ============================================================================
// OS Local Disk Listing & Default Places
// ============================================================================

@(private)
_fb_populate_default_places :: proc(state: ^File_Browser_State) {
	for pl in state.places {
		delete(pl.label)
		delete(pl.path)
	}
	clear(&state.places)
	state.places_init = true

	home := os.get_env("USERPROFILE", context.temp_allocator)
	if len(home) == 0 {
		home = os.get_env("HOME", context.temp_allocator)
	}
	if len(home) > 0 {
		append(&state.places, File_Place{
			label = strings.clone("Home"),
			path  = strings.clone(home),
			icon  = ICON_HOME,
		})
		sep := ODIN_OS == .Windows ? "\\" : "/"
		std_subs := [?][2]string{
			{"Desktop",   "Desktop"},
			{"Documents", "Documents"},
			{"Downloads", "Downloads"},
		}
		for sub in std_subs {
			p := fmt.tprintf("%s%s%s", home, sep, sub[1])
			if os.is_dir(p) {
				ic := sub[0] == "Downloads" ? ICON_DOWNLOAD : ICON_FOLDER
				append(&state.places, File_Place{
					label = strings.clone(sub[0]),
					path  = strings.clone(p),
					icon  = ic,
				})
			}
		}
	}

	_fb_populate_volumes(state)
}

// ============================================================================
// Internal Load, History & Sort
// ============================================================================

@(private)
_fb_push_history :: proc(state: ^File_Browser_State, path: string) {
	if state.hist_count > 0 && state.hist_pos >= 0 && state.hist_pos < state.hist_count {
		cur := string(state.hist[state.hist_pos][:state.hist_len[state.hist_pos]])
		if cur == path { return }
	}
	next_pos := state.hist_count == 0 ? 0 : state.hist_pos + 1
	if next_pos >= len(state.hist) {
		for i := 0; i < len(state.hist) - 1; i += 1 {
			state.hist[i] = state.hist[i + 1]
			state.hist_len[i] = state.hist_len[i + 1]
		}
		next_pos = len(state.hist) - 1
	}
	n := min(len(path), len(state.hist[next_pos]))
	copy(state.hist[next_pos][:n], path[:n])
	state.hist_len[next_pos] = n
	state.hist_pos = next_pos
	state.hist_count = next_pos + 1
}

@(private)
_fb_navigate :: proc(state: ^File_Browser_State, target: string, record_hist: bool = true, remember_expanded: bool = false) {
	n := min(len(target), len(state.path_buf))
	copy(state.path_buf[:n], target[:n])
	state.path_len = n
	state.need_reload = true
	state.tree_dirty = true
	state.list_scroll_y = 0
	state.list_target_y = 0
	state.selected_idx = -1
	state.selected_path_len = 0
	if !remember_expanded {
		file_browser_clear_expanded(state)
	}
	if record_hist {
		_fb_push_history(state, string(state.path_buf[:n]))
	}
}

@(private)
_fb_load :: proc(state: ^File_Browser_State, opts: File_Browser_Options) {
	for e in state.entries {
		delete(e.name)
	}
	clear(&state.entries)

	cur := file_browser_path(state)
	prev_loaded := string(state.loaded_buf[:state.loaded_len])
	path_changed := len(prev_loaded) > 0 && _fb_canon_path(cur, context.temp_allocator) != _fb_canon_path(prev_loaded, context.temp_allocator)
	if path_changed && !opts.remember_expanded {
		file_browser_clear_expanded(state)
	}

	ok: bool
	if opts.list_fn != nil {
		ok = opts.list_fn(opts.user_data, cur, &state.entries, opts.hidden)
	} else {
		ok = fs_list_dir(opts.user_data, cur, &state.entries, opts.hidden)
	}
	state.had_error = !ok
	n := min(len(cur), len(state.loaded_buf))
	copy(state.loaded_buf[:n], cur[:n])
	state.loaded_len = n
	state.loaded_hidden = opts.hidden
	state.need_reload = false
	state.order_dirty = true
	state.tree_dirty = true
	state.selected_idx = -1
	if path_changed {
		state.selected_path_len = 0
	}
}

@(private)
_FB_Sort_Ctx :: struct {
	entries: []File_Entry,
	col:     File_Column,
	desc:    bool,
	opts:    File_Browser_Options,
}

@(private)
_fb_sort_less :: proc(ia, ib: int) -> bool {
	sc := (^_FB_Sort_Ctx)(context.user_ptr)
	a := &sc.entries[ia]
	b := &sc.entries[ib]
	if a.is_dir != b.is_dir {
		return a.is_dir
	}
	cmp := 0
	switch sc.col.kind {
	case .Name:
		cmp = _fb_nat_cmp(a.name, b.name)
	case .Modified:
		if a.modified < b.modified { cmp = -1 } else if a.modified > b.modified { cmp = 1 }
	case .Size:
		if a.size < b.size { cmp = -1 } else if a.size > b.size { cmp = 1 }
	case .Extension:
		cmp = _fb_nat_cmp(_fb_extension(a.name), _fb_extension(b.name))
	case .Custom:
		if sc.opts.compare_cell != nil {
			cmp = sc.opts.compare_cell(sc.opts.user_data, a, b, sc.col)
		}
	}
	if cmp == 0 {
		cmp = _fb_nat_cmp(a.name, b.name)
	}
	return sc.desc ? (cmp > 0) : (cmp < 0)
}

@(private)
_fb_filter_and_sort :: proc(entries: []File_Entry, order: ^[dynamic]int, cols: []File_Column, sort_col: int, sort_desc: bool, opts: File_Browser_Options, ql: string) {
	clear(order)
	for &e, idx in entries {
		if opts.folders_only && !e.is_dir { continue }
		if !e.is_dir && len(opts.filter) > 0 && !_fb_glob_match(opts.filter, e.name) { continue }
		if len(ql) > 0 {
			nl := strings.to_lower(e.name, context.temp_allocator)
			if !strings.contains(nl, ql) { continue }
		}
		append(order, idx)
	}
	if len(order) > 1 && len(cols) > 0 {
		ci := clamp(sort_col, 0, len(cols) - 1)
		sc := _FB_Sort_Ctx{
			entries = entries,
			col     = cols[ci],
			desc    = sort_desc,
			opts    = opts,
		}
		prev_user := context.user_ptr
		context.user_ptr = &sc
		slice.sort_by(order[:], _fb_sort_less)
		context.user_ptr = prev_user
	}
}

@(private)
_fb_rebuild_order :: proc(state: ^File_Browser_State, cols: []File_Column, opts: File_Browser_Options) {
	query := strings.trim_space(line_edit_str(&state.filter_edit))
	ql := strings.to_lower(query, context.temp_allocator)
	_fb_filter_and_sort(state.entries[:], &state.order, cols, state.sort_col, state.sort_desc, opts, ql)

	qn := min(len(query), len(state.last_filter))
	copy(state.last_filter[:qn], query[:qn])
	state.last_filter_n = qn
	gn := min(len(opts.filter), len(state.last_glob))
	copy(state.last_glob[:gn], opts.filter[:gn])
	state.last_glob_n = gn
	state.last_folders_only = opts.folders_only
	state.order_dirty = false
	state.tree_dirty = true
}

@(private)
_fb_append_tree_children :: proc(
	state: ^File_Browser_State,
	dir_path: string,
	depth: int,
	cols: []File_Column,
	opts: File_Browser_Options,
	ql: string,
) {
	if depth > FB_MAX_TREE_DEPTH || len(state.tree_rows) >= FB_MAX_TREE_ROWS { return }
	child_entries: [dynamic]File_Entry
	defer {
		for ce in child_entries {
			delete(ce.name)
		}
		delete(child_entries)
	}
	ok: bool
	if opts.list_fn != nil {
		ok = opts.list_fn(opts.user_data, dir_path, &child_entries, opts.hidden)
	} else {
		ok = fs_list_dir(opts.user_data, dir_path, &child_entries, opts.hidden)
	}
	if !ok || len(child_entries) == 0 { return }

	child_order: [dynamic]int
	defer delete(child_order)
	_fb_filter_and_sort(child_entries[:], &child_order, cols, state.sort_col, state.sort_desc, opts, ql)

	for ci in child_order {
		if len(state.tree_rows) >= FB_MAX_TREE_ROWS { break }
		ce := child_entries[ci]
		full := _fb_join_alloc(dir_path, ce.name)
		is_exp := ce.is_dir && _fb_is_expanded(state, full)
		ce_copy := ce
		ce_copy.name = strings.clone(ce.name)
		append(&state.tree_rows, File_Tree_Row{
			entry     = ce_copy,
			full_path = full,
			depth     = depth,
			expanded  = is_exp,
		})
		if is_exp {
			_fb_append_tree_children(state, full, depth + 1, cols, opts, ql)
		}
	}
}

@(private)
_fb_rebuild_tree :: proc(state: ^File_Browser_State, cols: []File_Column, opts: File_Browser_Options) {
	_fb_free_tree_rows(state)
	cur_path := file_browser_path(state)
	query := strings.trim_space(line_edit_str(&state.filter_edit))
	ql := strings.to_lower(query, context.temp_allocator)

	for eidx in state.order {
		if len(state.tree_rows) >= FB_MAX_TREE_ROWS { break }
		e := state.entries[eidx]
		full := _fb_join_alloc(cur_path, e.name)
		is_exp := e.is_dir && _fb_is_expanded(state, full)
		e_copy := e
		e_copy.name = strings.clone(e.name)
		append(&state.tree_rows, File_Tree_Row{
			entry     = e_copy,
			full_path = full,
			depth     = 0,
			expanded  = is_exp,
		})
		if is_exp {
			_fb_append_tree_children(state, full, 1, cols, opts, ql)
		}
	}

	if state.selected_path_len > 0 {
		sel_cp := _fb_canon_path(string(state.selected_path_buf[:state.selected_path_len]), context.temp_allocator)
		found := -1
		for &r, ri in state.tree_rows {
			if _fb_canon_path(r.full_path, context.temp_allocator) == sel_cp {
				found = ri
				break
			}
		}
		state.selected_idx = found
	} else if state.selected_idx >= len(state.tree_rows) {
		state.selected_idx = -1
	}
	state.tree_dirty = false
}

// ============================================================================
// Main Widget: file_browser
// ============================================================================

file_browser :: proc(
	ctx: ^Context,
	id: string,
	state: ^File_Browser_State,
	opts: File_Browser_Options = {},
) -> (res: File_Browser_Result) {
	key, _ := key_from_string(id)
	list_key, _ := key_from_string("##fb_list", u32(key))
	sb_key, _ := key_from_string("##fb_sb", u32(key))

	if !state.initialized {
		state.initialized = true
		state.selected_idx = -1
		state.tree_mode = opts.tree_view
		state.last_opt_tree = opts.tree_view
		if state.path_len == 0 {
			cwd := _fb_get_cwd(context.temp_allocator)
			if len(cwd) == 0 { cwd = "." }
			n := min(len(cwd), len(state.path_buf))
			copy(state.path_buf[:n], cwd[:n])
			state.path_len = n
		}
		_fb_push_history(state, file_browser_path(state))
		state.need_reload = true
	} else if opts.tree_view != state.last_opt_tree {
		state.tree_mode = opts.tree_view
		state.last_opt_tree = opts.tree_view
		state.tree_dirty = true
		state.selected_idx = -1
		state.selected_path_len = 0
	}

	if !opts.no_places && len(opts.places) == 0 && !state.places_init {
		_fb_populate_default_places(state)
	}

	cols := len(opts.columns) > 0 ? opts.columns : DEFAULT_FILE_COLUMNS[:]
	if state.sort_col >= len(cols) {
		state.sort_col = 0
		state.sort_desc = false
		state.order_dirty = true
	}

	cur_path := file_browser_path(state)
	loaded_path := string(state.loaded_buf[:state.loaded_len])
	if state.need_reload || cur_path != loaded_path || state.loaded_hidden != opts.hidden {
		_fb_load(state, opts)
		res.navigated = true
	}

	cur_query := strings.trim_space(line_edit_str(&state.filter_edit))
	if state.order_dirty ||
		cur_query != string(state.last_filter[:state.last_filter_n]) ||
		opts.filter != string(state.last_glob[:state.last_glob_n]) ||
		opts.folders_only != state.last_folders_only {
		_fb_rebuild_order(state, cols, opts)
	}

	if state.tree_mode && state.tree_dirty {
		_fb_rebuild_tree(state, cols, opts)
	}

	row_count := state.tree_mode ? len(state.tree_rows) : len(state.order)

	m := metrics(ctx)
	p := palette(ctx)
	total_h := math.round((opts.height > 0 ? opts.height : 380.0) * m.scale)
	w_sz := opts.width > 0 ? clay.SizingFixed(math.round(opts.width * m.scale)) : clay.SizingGrow()

	// Keyboard shortcuts when the list is focused (or hovered) and no text field owns focus
	list_sig := signal_from_key(ctx, list_key, focusable = true, clickable = false)
	list_box := get_box(ctx, list_key)
	list_focused := ctx.focused_key == list_key && ctx.text_edit_key == 0

	go_back := false
	go_fwd := false
	go_up := false
	do_reload := false
	activate_sel := false

	if ctx.text_edit_key == 0 && (list_focused || (.Mouse_Over in list_sig.flags)) {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			alt := (.LALT in ev.mod) || (.RALT in ev.mod)
			if ev.key == sdl3.K_F5 {
				do_reload = true
			} else if alt && ev.key == sdl3.K_LEFT {
				go_back = true
			} else if alt && ev.key == sdl3.K_RIGHT {
				go_fwd = true
			} else if list_focused {
				switch ev.key {
				case sdl3.K_BACKSPACE:
					go_up = true
				case sdl3.K_RETURN, sdl3.K_KP_ENTER:
					if !ev.repeat { activate_sel = true }
				case sdl3.K_DOWN:
					if row_count > 0 {
						if state.tree_mode {
							next_pos := clamp(state.selected_idx + 1, 0, row_count - 1)
							state.selected_idx = next_pos
							_fb_set_selected_path(state, state.tree_rows[next_pos].full_path)
						} else {
							pos := -1
							for oi, idx in state.order {
								if idx == state.selected_idx { pos = oi; break }
							}
							next_pos := clamp(pos + 1, 0, row_count - 1)
							state.selected_idx = state.order[next_pos]
						}
					}
				case sdl3.K_UP:
					if row_count > 0 {
						if state.tree_mode {
							cur_pos := state.selected_idx < 0 ? row_count : state.selected_idx
							next_pos := clamp(cur_pos - 1, 0, row_count - 1)
							state.selected_idx = next_pos
							_fb_set_selected_path(state, state.tree_rows[next_pos].full_path)
						} else {
							pos := row_count
							for oi, idx in state.order {
								if idx == state.selected_idx { pos = oi; break }
							}
							next_pos := clamp(pos - 1, 0, row_count - 1)
							state.selected_idx = state.order[next_pos]
						}
					}
				case sdl3.K_RIGHT:
					if state.tree_mode && state.selected_idx >= 0 && state.selected_idx < len(state.tree_rows) {
						sr := &state.tree_rows[state.selected_idx]
						if sr.entry.is_dir {
							if !sr.expanded {
								file_browser_set_expanded(state, sr.full_path, true)
							} else if state.selected_idx + 1 < len(state.tree_rows) && state.tree_rows[state.selected_idx + 1].depth > sr.depth {
								state.selected_idx += 1
								_fb_set_selected_path(state, state.tree_rows[state.selected_idx].full_path)
							}
						}
					}
				case sdl3.K_LEFT:
					if state.tree_mode && state.selected_idx >= 0 && state.selected_idx < len(state.tree_rows) {
						sr := &state.tree_rows[state.selected_idx]
						if sr.entry.is_dir && sr.expanded {
							file_browser_set_expanded(state, sr.full_path, false)
						} else if sr.depth > 0 {
							target_d := sr.depth - 1
							for ri := state.selected_idx - 1; ri >= 0; ri -= 1 {
								if state.tree_rows[ri].depth == target_d {
									state.selected_idx = ri
									_fb_set_selected_path(state, state.tree_rows[ri].full_path)
									break
								}
							}
						}
					}
				case sdl3.K_HOME:
					if row_count > 0 {
						if state.tree_mode {
							state.selected_idx = 0
							_fb_set_selected_path(state, state.tree_rows[0].full_path)
						} else {
							state.selected_idx = state.order[0]
						}
					}
				case sdl3.K_END:
					if row_count > 0 {
						if state.tree_mode {
							state.selected_idx = row_count - 1
							_fb_set_selected_path(state, state.tree_rows[row_count - 1].full_path)
						} else {
							state.selected_idx = state.order[row_count - 1]
						}
					}
				}
			}
		}
	}

	nav_target := ""
	nav_record := true
	cur_path = file_browser_path(state)

	// Parse path bar segments
	segs_buf: [32]string
	seg_n := 0
	root_len := 0
	if len(cur_path) > 0 && _fb_is_sep(cur_path[0]) {
		root_len = 1
	} else if len(cur_path) >= 2 && cur_path[1] == ':' {
		root_len = (len(cur_path) >= 3 && _fb_is_sep(cur_path[2])) ? 3 : 2
	}
	if root_len > 0 {
		segs_buf[seg_n] = cur_path[:root_len]
		seg_n += 1
	}
	rest := cur_path[root_len:]
	for len(rest) > 0 && seg_n < len(segs_buf) {
		for len(rest) > 0 && _fb_is_sep(rest[0]) {
			rest = rest[1:]
		}
		if len(rest) == 0 { break }
		idx := strings.index_any(rest, "/\\")
		part := idx >= 0 ? rest[:idx] : rest
		if len(part) > 0 {
			segs_buf[seg_n] = part
			seg_n += 1
		}
		if idx < 0 { break }
		rest = rest[idx + 1:]
	}
	if seg_n == 0 {
		segs_buf[0] = cur_path
		seg_n = 1
	}

	row_h := math.round(28 * m.scale)
	head_h := math.round(30 * m.scale)
	view_h := (list_box != nil && rect_height(list_box.rect) > 10) ? rect_height(list_box.rect) : max(total_h - math.round(90 * m.scale), 120)
	content_h := f32(row_count) * row_h
	max_scroll := max(content_h - view_h, 0)

	if list_box != nil && rect_width(list_box.clipped_rect) > 1 {
		register_wheel_capture_rect(ctx, list_box.clipped_rect)
	}
	if list_sig.scroll_delta.y != 0 && max_scroll > 0 {
		step_mult := (ctx.scroll_config.wheel_step > 0 ? ctx.scroll_config.wheel_step : 36.0) / 36.0
		state.list_target_y = clamp(state.list_target_y - list_sig.scroll_delta.y * row_h * 2.5 * step_mult, 0, max_scroll)
	}
	state.list_target_y = clamp(state.list_target_y, 0, max_scroll)
	step_scroll_value(ctx, &state.list_scroll_y, state.list_target_y, ctx.scroll_config.smooth, ctx.scroll_config.smooth_rate > 0 ? ctx.scroll_config.smooth_rate : 22.0, 0.5)
	state.list_scroll_y = clamp(state.list_scroll_y, 0, max_scroll)

	bw := u16(math.round(m.border_width))
	pad_sm := u16(max(math.round(6 * m.scale), 4))
	stripe_bg := p.is_dark ? color_lerp(p.bg_1, p.bg_2, 0.52) : color_lerp(p.bg_1, p.bg_2, 0.65)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = w_sz, height = clay.SizingFixed(total_h)},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_1,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_lg),
		border          = {color = p.border_default, width = clay.BorderOutside(bw)},
	}) {
		// Toolbar
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				padding         = {left = pad_sm, right = pad_sm, top = pad_sm, bottom = pad_sm},
				childGap        = u16(max(math.round(4 * m.scale), 3)),
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
			border = {color = p.border_subtle, width = {bottom = bw}},
		}) {
			push_disabled(ctx, state.hist_pos <= 0)
			if clicked(icon_button(ctx, frame_fmt(ctx, "##fb_back_%d", u32(key)), ICON_ARROW_LEFT, .Ghost, 28, "<")) {
				go_back = true
			}
			pop_disabled(ctx)

			push_disabled(ctx, state.hist_pos >= state.hist_count - 1)
			if clicked(icon_button(ctx, frame_fmt(ctx, "##fb_fwd_%d", u32(key)), ICON_ARROW_RIGHT, .Ghost, 28, ">")) {
				go_fwd = true
			}
			pop_disabled(ctx)

			if clicked(icon_button(ctx, frame_fmt(ctx, "##fb_up_%d", u32(key)), ICON_ARROW_UP, .Ghost, 28, "^")) {
				go_up = true
			}

			pb_res := path_bar(ctx, frame_fmt(ctx, "##fb_pb_%d", u32(key)), &state.path_bar_state, segs_buf[:seg_n], {
				icon      = ICON_FOLDER,
				edit_text = cur_path,
				font_id   = opts.font_id,
			})
			if pb_res.clicked >= 0 && pb_res.clicked < seg_n {
				sep := strings.contains_rune(cur_path, '\\') ? "\\" : (strings.contains_rune(cur_path, '/') ? "/" : (ODIN_OS == .Windows ? "\\" : "/"))
				acc := segs_buf[0]
				for si := 1; si <= pb_res.clicked; si += 1 {
					if len(acc) > 0 && _fb_is_sep(acc[len(acc) - 1]) {
						acc = frame_fmt(ctx, "%s%s", acc, segs_buf[si])
					} else {
						acc = frame_fmt(ctx, "%s%s%s", acc, sep, segs_buf[si])
					}
				}
				nav_target = acc
			}
			if len(pb_res.submitted) > 0 {
				clean := strings.trim_space(pb_res.submitted)
				if len(clean) > 0 {
					nav_target = clean
				}
			}

			if clay.UI()({
				layout = {sizing = {width = clay.SizingFixed(math.round(156 * m.scale)), height = clay.SizingFit()}},
			}) {
				_, _ = search_field(ctx, frame_fmt(ctx, "##fb_flt_%d", u32(key)), &state.filter_edit, "Filter...", opts.font_id)
			}

			tree_sig := icon_button(ctx, frame_fmt(ctx, "##fb_tree_%d", u32(key)), ICON_LIST_TREE, state.tree_mode ? .Primary : .Ghost, 28, "T")
			if hovering(tree_sig) {
				tooltip(ctx, tree_sig.key, state.tree_mode ? "Tree View: ON (click for flat list)" : "Toggle inline Tree View")
			}
			if clicked(tree_sig) {
				state.tree_mode = !state.tree_mode
				state.tree_dirty = true
				state.selected_idx = -1
				state.selected_path_len = 0
			}

			if clicked(icon_button(ctx, frame_fmt(ctx, "##fb_rel_%d", u32(key)), ICON_REFRESH_CW, .Ghost, 28, "R")) {
				do_reload = true
			}
		}

		// Main body: optional Places sidebar + File table
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				layoutDirection = .LeftToRight,
			},
		}) {
			// Places / Drives sidebar
			if !opts.no_places {
				places := len(opts.places) > 0 ? opts.places : state.places[:]
				best_pl := -1
				best_len := 0
				for pl, pi in places {
					if len(pl.path) > best_len && _fb_path_below(cur_path, pl.path) {
						best_pl = pi
						best_len = len(pl.path)
					}
				}

				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingFixed(math.round(164 * m.scale)), height = clay.SizingGrow()},
						padding         = {left = pad_sm, right = 2, top = pad_sm, bottom = pad_sm},
						layoutDirection = .TopToBottom,
					},
					border = {color = p.border_subtle, width = {right = bw}},
				}) {
					if scroll_area(ctx, frame_fmt(ctx, "##fb_pl_sc_%d", u32(key)), &state.places_scroll, 0) {
						shown_places_hdr := false
						shown_drives_hdr := false
						for pl, pi in places {
							if !pl.is_volume && !shown_places_hdr {
								section_label(ctx, "PLACES", opts.font_id)
								shown_places_hdr = true
							} else if pl.is_volume && !shown_drives_hdr {
								if shown_places_hdr {
									hairline(ctx, 2)
								}
								section_label(ctx, ODIN_OS == .Windows ? "DRIVES" : "VOLUMES", opts.font_id)
								shown_drives_hdr = true
							}
							pk, _ := key_from_string("##fb_pl", u32(key) * 29 + u32(pi + 1))
							psig := signal_from_key(ctx, pk, focusable = false)
							pb := get_box(ctx, pk)
							phot := pb != nil ? pb.hot_t : 0
							here := pi == best_pl
							if clicked(psig) {
								nav_target = pl.path
							}
							pl_ic := pl.icon != 0 ? pl.icon : (pl.is_volume ? ICON_HARD_DRIVE : ICON_FOLDER)
							if clay.UI(clay_id(pk))({
								layout = {
									sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(26 * m.scale))},
									padding         = {left = u16(max(math.round(7 * m.scale), 4)), right = u16(max(math.round(6 * m.scale), 4))},
									childGap        = u16(max(math.round(7 * m.scale), 4)),
									childAlignment  = {y = .Center},
									layoutDirection = .LeftToRight,
								},
								backgroundColor = here ? p.selection_bg : color_alpha(p.bg_control_hover, phot),
								cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
							}) {
								icon(ctx, pl_ic, m.font_size_sm, here ? p.text_primary : p.text_secondary, "")
								clay.TextDynamic(pl.label, clay.TextElementConfig{
									textColor = here ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, phot),
									fontId    = opts.font_id,
									fontSize  = m.font_size_xs,
									wrapMode  = .None,
								})
							}
						}
					}
				}
			}

			// Right pane: column header + virtualized rows + scrollbar
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
					layoutDirection = .TopToBottom,
				},
			}) {
				sb_col_w := math.round(12 * m.scale)
				col_gap := opts.column_dividers ? u16(0) : u16(max(math.round(10 * m.scale), 6))
				row_px := u16(max(math.round(10 * m.scale), 6))
				cell_px := u16(max(math.round(8 * m.scale), 5))
				indent_w := math.round(16 * m.scale)
				chev_w := math.round(16 * m.scale)

				// Column Header
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(head_h)},
						padding         = {left = opts.column_dividers ? 0 : row_px, right = opts.column_dividers ? u16(sb_col_w) : u16(int(row_px) + int(sb_col_w))},
						childGap        = col_gap,
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
					backgroundColor = p.bg_2,
					border          = {color = p.border_subtle, width = {bottom = bw}},
				}) {
					for col, ci in cols {
						hk, _ := key_from_string("##fb_hdr", u32(key) * 31 + u32(ci + 1))
						hsig := signal_from_key(ctx, hk, focusable = false, clickable = col.sortable)
						hb := get_box(ctx, hk)
						hhot := hb != nil ? hb.hot_t : 0
						if col.sortable && clicked(hsig) {
							if state.sort_col == ci {
								state.sort_desc = !state.sort_desc
							} else {
								state.sort_col = ci
								state.sort_desc = false
							}
							state.order_dirty = true
						}
						is_sorted := state.sort_col == ci
						cw := col.width > 0 ? clay.SizingFixed(math.round(col.width * m.scale)) : clay.SizingGrow()
						hdr_pad := opts.column_dividers ? clay.Padding{left = ci == 0 ? row_px : cell_px, right = ci == len(cols) - 1 ? row_px : cell_px} : clay.Padding{}
						hdr_brd := (opts.column_dividers && ci > 0) ? clay.BorderElementConfig{color = p.border_subtle, width = {left = bw}} : clay.BorderElementConfig{}
						if clay.UI(clay_id(hk))({
							layout = {
								sizing          = {width = cw, height = clay.SizingGrow()},
								padding         = hdr_pad,
								childGap        = u16(max(math.round(4 * m.scale), 2)),
								childAlignment  = {x = col.align == .Right ? .Right : .Left, y = .Center},
								layoutDirection = .LeftToRight,
							},
							border = hdr_brd,
						}) {
							clay.TextDynamic(col.title, clay.TextElementConfig{
								textColor = (is_sorted || hhot > 0.2) ? p.text_primary : p.text_secondary,
								fontId    = opts.font_id,
								fontSize  = m.font_size_xs,
								wrapMode  = .None,
							})
							if is_sorted && col.sortable {
								icon(ctx, state.sort_desc ? ICON_ARROW_DOWN : ICON_ARROW_UP, m.font_size_xs, p.text_primary, state.sort_desc ? "v" : "^")
							}
						}
					}
				}

				// Rows + Scrollbar
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
						layoutDirection = .LeftToRight,
					},
				}) {
					if clay.UI(clay_id(list_key))({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
							layoutDirection = .TopToBottom,
						},
						clip = {vertical = true, childOffset = {0, -state.list_scroll_y}},
					}) {
						if state.had_error {
							if clay.UI()({
								layout = {
									sizing         = {width = clay.SizingGrow(), height = clay.SizingGrow()},
									childAlignment = {x = .Center, y = .Center},
								},
							}) {
								clay.Text("Could not open folder", clay.TextElementConfig{textColor = p.danger, fontId = opts.font_id, fontSize = m.font_size_sm})
							}
						} else if row_count == 0 {
							if clay.UI()({
								layout = {
									sizing         = {width = clay.SizingGrow(), height = clay.SizingGrow()},
									childAlignment = {x = .Center, y = .Center},
								},
							}) {
								empty_msg := len(cur_query) > 0 ? "No matching items" : "Folder is empty"
								clay.TextDynamic(empty_msg, clay.TextElementConfig{textColor = p.text_muted, fontId = opts.font_id, fontSize = m.font_size_sm})
							}
						} else {
							first_vis := max(int(math.floor(state.list_scroll_y / row_h)) - 1, 0)
							vis_count := int(math.ceil(view_h / row_h)) + 3
							last_vis := min(first_vis + vis_count, row_count)

							top_spacer := f32(first_vis) * row_h
							bot_spacer := f32(row_count - last_vis) * row_h
							if top_spacer > 0.5 {
								if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(top_spacer)}}}) {}
							}

							for oi := first_vis; oi < last_vis; oi += 1 {
								entry: ^File_Entry
								row_depth := 0
								row_expanded := false
								row_full := ""
								rk: Key
								is_sel := false
								sel_val := -1
								chev_key: Key

								if state.tree_mode {
									tr := &state.tree_rows[oi]
									entry = &tr.entry
									row_depth = tr.depth
									row_expanded = tr.expanded
									row_full = tr.full_path
									rk, _ = key_from_string(row_full, u32(key) * 37 + 1)
									chev_key, _ = key_from_string(row_full, u32(key) * 41 + 2)
									sel_val = oi
									is_sel = state.selected_idx == oi
								} else {
									eidx := state.order[oi]
									entry = &state.entries[eidx]
									rk, _ = key_from_string("##fb_row", u32(key) * 37 + u32(eidx + 1))
									sel_val = eidx
									is_sel = state.selected_idx == eidx
								}

								chev_clicked := false
								if state.tree_mode && entry.is_dir {
									csig := signal_from_key(ctx, chev_key, focusable = false)
									if clicked(csig) {
										file_browser_set_expanded(state, row_full, !row_expanded)
										chev_clicked = true
									}
								}

								rsig := signal_from_key(ctx, rk, focusable = false)
								rb := get_box(ctx, rk)
								rhot := rb != nil ? rb.hot_t : 0

								if !chev_clicked {
									if pressed(rsig) {
										state.selected_idx = sel_val
										if state.tree_mode {
											_fb_set_selected_path(state, row_full)
										}
										ctx.focused_key = list_key
										is_sel = true
									}
									if double_clicked(rsig) {
										state.selected_idx = sel_val
										if state.tree_mode {
											_fb_set_selected_path(state, row_full)
										}
										activate_sel = true
									}
								}

								base_bg := (opts.striped && (oi % 2 == 1)) ? stripe_bg : [4]f32{}
								row_bg := is_sel ? p.selection_bg : (rhot > 0.01 ? color_lerp(base_bg, p.bg_control_hover, rhot) : base_bg)

								if clay.UI(clay_id(rk))({
									layout = {
										sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
										padding         = {left = opts.column_dividers ? 0 : row_px, right = opts.column_dividers ? 0 : row_px},
										childGap        = col_gap,
										childAlignment  = {y = .Center},
										layoutDirection = .LeftToRight,
									},
									backgroundColor = row_bg,
								}) {
									for col, ci in cols {
										cw := col.width > 0 ? clay.SizingFixed(math.round(col.width * m.scale)) : clay.SizingGrow()
										cell_pad := opts.column_dividers ? clay.Padding{left = ci == 0 ? row_px : cell_px, right = ci == len(cols) - 1 ? row_px : cell_px} : clay.Padding{}
										cell_brd := (opts.column_dividers && ci > 0) ? clay.BorderElementConfig{color = p.border_subtle, width = {left = bw}} : clay.BorderElementConfig{}
										if clay.UI()({
											layout = {
												sizing          = {width = cw, height = clay.SizingGrow()},
												padding         = cell_pad,
												childGap        = u16(max(math.round(7 * m.scale), 4)),
												childAlignment  = {x = col.align == .Right ? .Right : .Left, y = .Center},
												layoutDirection = .LeftToRight,
											},
											border = cell_brd,
										}) {
											switch col.kind {
											case .Name:
												if state.tree_mode {
													for d := 0; d < row_depth; d += 1 {
														if clay.UI()({
															layout = {sizing = {width = clay.SizingFixed(indent_w), height = clay.SizingGrow()}},
															border = {color = p.border_subtle, width = {left = bw}},
														}) {}
													}
													if entry.is_dir {
														cb := get_box(ctx, chev_key)
														chot := cb != nil ? cb.hot_t : 0
														if clay.UI(clay_id(chev_key))({
															layout = {
																sizing         = {width = clay.SizingFixed(chev_w), height = clay.SizingFixed(chev_w)},
																childAlignment = {x = .Center, y = .Center},
															},
															backgroundColor = color_alpha(p.bg_control_hover, chot),
															cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
														}) {
															icon(ctx, row_expanded ? ICON_CHEVRON_DOWN : ICON_CHEVRON_RIGHT, u16(max(math.round(12 * m.scale), 10)), is_sel ? p.text_primary : color_lerp(p.text_muted, p.text_primary, chot), row_expanded ? "v" : ">")
														}
													} else {
														if clay.UI()({layout = {sizing = {width = clay.SizingFixed(chev_w), height = clay.SizingFixed(1)}}}) {}
													}
												}
												ic := (state.tree_mode && entry.is_dir && row_expanded) ? ICON_FOLDER_OPEN : _fb_icon_for_entry(entry)
												ic_col := is_sel ? p.text_primary : (entry.is_dir ? p.accent : p.text_secondary)
												icon(ctx, ic, m.font_size_sm, ic_col, "")
												clay.TextDynamic(entry.name, clay.TextElementConfig{
													textColor = is_sel ? p.selection_fg : p.text_primary,
													fontId    = opts.font_id,
													fontSize  = m.font_size_sm,
													wrapMode  = .None,
												})
											case .Modified:
												clay.TextDynamic(_fb_format_date(ctx, entry.modified), clay.TextElementConfig{
													textColor = is_sel ? p.selection_fg : p.text_muted,
													fontId    = FONT_ID_MONO,
													fontSize  = m.font_size_xs,
													wrapMode  = .None,
												})
											case .Size:
												clay.TextDynamic(_fb_format_size(ctx, entry), clay.TextElementConfig{
													textColor = is_sel ? p.selection_fg : p.text_muted,
													fontId    = FONT_ID_MONO,
													fontSize  = m.font_size_xs,
													wrapMode  = .None,
												})
											case .Extension:
												ext_s := entry.is_dir ? "DIR" : strings.to_upper(_fb_extension(entry.name), context.temp_allocator)
												clay.TextDynamic(len(ext_s) > 0 ? frame_fmt(ctx, "%s", ext_s) : "-", clay.TextElementConfig{
													textColor = is_sel ? p.selection_fg : p.text_muted,
													fontId    = FONT_ID_MONO,
													fontSize  = m.font_size_xs,
													wrapMode  = .None,
												})
											case .Custom:
												cell_txt := ""
												if opts.format_cell != nil {
													cell_buf: [128]u8
													raw := opts.format_cell(opts.user_data, entry, col, cell_buf[:])
													if len(raw) > 0 {
														cell_txt = frame_fmt(ctx, "%s", raw)
													}
												}
												clay.TextDynamic(cell_txt, clay.TextElementConfig{
													textColor = is_sel ? p.selection_fg : p.text_secondary,
													fontId    = FONT_ID_MONO,
													fontSize  = m.font_size_xs,
													wrapMode  = .None,
												})
											}
										}
									}
								}
							}

							if bot_spacer > 0.5 {
								if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(bot_spacer)}}}) {}
							}
						}
					}

					// Stable scrollbar column
					if max_scroll > 0.5 {
						sb_box := get_box(ctx, sb_key)
						sb_sig := signal_from_key(ctx, sb_key, focusable = false)
						if (pressed(sb_sig) || dragging(sb_sig)) && rect_height(sb_sig.rect) > 10 {
							t := clamp((ctx.input.pointer_pos.y - sb_sig.rect.y0) / rect_height(sb_sig.rect), 0, 1)
							state.list_target_y = t * max_scroll
							state.list_scroll_y = state.list_target_y
						}
						sb_hot := sb_box != nil ? max(sb_box.hot_t, sb_box.active_t) : 0
						sb_extra := alloc_extra(ctx, Draw_Extra{
							kind    = .Scrollbar_Body,
							t0      = (4.0 + sb_hot * 3.0) * m.scale,
							t1      = content_h > 0 ? view_h / content_h : 1.0,
							t2      = clamp(state.list_scroll_y / max_scroll, 0, 1),
							color_a = color_lerp(p.scrollbar, p.scrollbar_hover, sb_hot),
						})
						if clay.UI(clay_id(sb_key))({
							layout = {sizing = {width = clay.SizingFixed(sb_col_w), height = clay.SizingFixed(view_h)}},
							custom = {customData = sb_extra},
						}) {}
					} else {
						if clay.UI()({layout = {sizing = {width = clay.SizingFixed(sb_col_w), height = clay.SizingFixed(0)}}}) {}
					}
				}
			}
		}
	}

	// Apply post-frame actions
	if state.tree_mode {
		if state.selected_idx >= 0 && state.selected_idx < len(state.tree_rows) {
			sel_r := &state.tree_rows[state.selected_idx]
			full := frame_fmt(ctx, "%s", sel_r.full_path)
			res.selected = full
			if activate_sel {
				if sel_r.entry.is_dir {
					nav_target = full
				} else {
					res.picked = full
				}
			}
		}
	} else if state.selected_idx >= 0 && state.selected_idx < len(state.entries) {
		sel_e := &state.entries[state.selected_idx]
		full := _fb_path_join(ctx, cur_path, sel_e.name)
		res.selected = full
		if activate_sel {
			if sel_e.is_dir {
				nav_target = full
			} else {
				res.picked = full
			}
		}
	}

	if go_back && state.hist_pos > 0 {
		state.hist_pos -= 1
		nav_target = string(state.hist[state.hist_pos][:state.hist_len[state.hist_pos]])
		nav_record = false
	} else if go_fwd && state.hist_pos < state.hist_count - 1 {
		state.hist_pos += 1
		nav_target = string(state.hist[state.hist_pos][:state.hist_len[state.hist_pos]])
		nav_record = false
	} else if go_up {
		up_buf: [1024]u8
		if up_p, ok := _fb_path_up(cur_path, up_buf[:]); ok {
			nav_target = frame_fmt(ctx, "%s", up_p)
		}
	}

	if len(nav_target) > 0 {
		_fb_navigate(state, nav_target, nav_record, opts.remember_expanded)
		res.navigated = true
	} else if do_reload {
		state.need_reload = true
		state.tree_dirty = true
		if !opts.no_places && len(opts.places) == 0 {
			_fb_populate_default_places(state)
		}
	}

	res.had_error = state.had_error
	res.tree_view = state.tree_mode
	return res
}
