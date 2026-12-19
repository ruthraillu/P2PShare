package platform

import "core:strings"
import "../config"

GROUP_ID_PREFIX :: u64(0x8000_0000_0000_0000)
MAX_GROUPS      :: 64

group_source_id :: proc(index: int) -> u64 {
	return GROUP_ID_PREFIX + u64(index)
}

group_index_from_id :: proc(id: u64) -> (int, bool) {
	if id < GROUP_ID_PREFIX { return 0, false }
	off := id - GROUP_ID_PREFIX
	if off >= MAX_GROUPS { return 0, false }
	return int(off), true
}

Window_Entry :: struct {
	source:    Capture_Source,
	exe:       string,
	minimized: bool,
}

collect_window_entries :: proc(raw: []Capture_Source, allocator := context.allocator) -> [dynamic]Window_Entry {
	out := make([dynamic]Window_Entry, allocator)
	for s in raw {
		if s.kind != .Window { continue }
		exe, _ := process_executable_name(s.process_id, allocator)
		append(&out, Window_Entry{
			source    = Capture_Source{s.id, s.kind, strings.clone(s.title, allocator), s.width, s.height, s.process_id},
			exe       = exe,
			minimized = is_window_minimized(s.id),
		})
	}
	return out
}

destroy_window_entries :: proc(entries: ^[dynamic]Window_Entry, allocator := context.allocator) {
	for e in entries^ {
		delete(e.source.title, allocator)
		delete(e.exe, allocator)
	}
	delete(entries^)
	entries^ = nil
}

process_priority_rank :: proc(group: ^config.Share_Group, exe: string) -> (int, bool) {
	if group == nil || len(exe) == 0 { return 0, false }
	for p, i in group.processes {
		if strings.equal_fold(p, exe) {
			return i, true
		}
	}
	return 0, false
}

find_group_for_exe :: proc(groups: []config.Share_Group, exe: string) -> (int, bool) {
	if len(exe) == 0 { return -1, false }
	for &g, gi in groups {
		if _, ok := process_priority_rank(&g, exe); ok {
			return gi, true
		}
	}
	return -1, false
}

find_group_for_source :: proc(groups: []config.Share_Group, src: Capture_Source) -> (int, bool) {
	if src.kind != .Window || src.process_id == 0 { return -1, false }
	exe, ok := process_executable_name(src.process_id, context.temp_allocator)
	if !ok || len(exe) == 0 { return -1, false }
	return find_group_for_exe(groups, exe)
}

// Lower tuple compares better: earlier process priority -> non-minimized -> usable size -> larger area.
pick_best_window :: proc(group: ^config.Share_Group, windows: []Window_Entry) -> (int, bool) {
	best_idx := -1
	best_rank := max(int)
	best_min := true
	best_unusable := true
	best_area := u64(0)

	for w, idx in windows {
		rank, ok := process_priority_rank(group, w.exe)
		if !ok { continue }
		area := u64(w.source.width) * u64(w.source.height)
		unusable := !usable_capture_size(w.source.width, w.source.height)

		better := false
		if best_idx < 0 {
			better = true
		} else if rank != best_rank {
			better = rank < best_rank
		} else if w.minimized != best_min {
			better = !w.minimized
		} else if unusable != best_unusable {
			better = !unusable
		} else if area > best_area {
			better = true
		}

		if better {
			best_idx = idx
			best_rank = rank
			best_min = w.minimized
			best_unusable = unusable
			best_area = area
		}
	}
	return best_idx, best_idx >= 0
}

should_switch_group_window :: proc(group: ^config.Share_Group, current_id: u64, has_current: bool, current_exe: string, current_alive: bool, best: Window_Entry) -> bool {
	if !has_current || !current_alive {
		return true
	}
	if current_id == best.source.id {
		return false
	}
	// Don't pre-empt a live window for a spawning/minimized/placeholder window (< 64x64).
	if best.minimized || !usable_capture_size(best.source.width, best.source.height) {
		return false
	}
	cur_rank, cur_ok := process_priority_rank(group, current_exe)
	if !cur_ok { return true }
	best_rank, best_ok := process_priority_rank(group, best.exe)
	if !best_ok { return false }
	return best_rank < cur_rank
}

Group_Tick_Action :: enum {
	Unchanged,
	Switch_Window,
	Enter_Standby,
}

Active_Group_State :: struct {
	group_index:      int,
	has_current:      bool,
	current_id:       u64,
	current_exe:      string,
	current_pid:      u32,
	in_standby:       bool,
}

tick_share_group :: proc(state: ^Active_Group_State, group: ^config.Share_Group, windows: []Window_Entry, allocator := context.allocator) -> (action: Group_Tick_Action, target: Window_Entry) {
	current_alive := false
	if state.has_current {
		for w in windows {
			if w.source.id == state.current_id {
				current_alive = true
				break
			}
		}
	}

	best_idx, has_best := pick_best_window(group, windows)
	if !has_best {
		if state.has_current && !current_alive {
			state.has_current = false
			state.current_id = 0
			state.current_pid = 0
			delete(state.current_exe, allocator)
			state.current_exe = ""
			state.in_standby = true
			return .Enter_Standby, {}
		}
		if !state.has_current && !state.in_standby {
			state.in_standby = true
			return .Enter_Standby, {}
		}
		return .Unchanged, {}
	}

	best := windows[best_idx]
	if should_switch_group_window(group, state.current_id, state.has_current, state.current_exe, current_alive, best) {
		state.has_current = true
		state.current_id = best.source.id
		state.current_pid = best.source.process_id
		delete(state.current_exe, allocator)
		state.current_exe = strings.clone(best.exe, allocator)
		state.in_standby = false
		return .Switch_Window, best
	}
	return .Unchanged, {}
}

active_group_destroy :: proc(state: ^Active_Group_State, allocator := context.allocator) {
	delete(state.current_exe, allocator)
	state^ = {}
}
