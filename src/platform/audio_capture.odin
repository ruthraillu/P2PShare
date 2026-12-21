package platform

import "core:strings"
import win "core:sys/windows"

Audio_Filter_Mode :: enum {
	Plain_Desktop,
	Single_Process,
	Exclude_Processes,
	Include_Processes,
}

Process_Node :: struct {
	pid:           u32,
	parent_pid:    u32,
	exe_lower:     string,
	creation_time: u64,
}

@(private)
process_born :: proc(pid: u32) -> u64 {
	if pid == 0 { return 0 }
	h := win.OpenProcess(win.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if h == nil { return 0 }
	defer win.CloseHandle(h)

	born, exit, kernel, user: win.FILETIME
	if !win.GetProcessTimes(h, &born, &exit, &kernel, &user) {
		return 0
	}
	return (u64(born.dwHighDateTime) << 32) | u64(born.dwLowDateTime)
}

process_snapshot :: proc(allocator := context.allocator) -> map[u32]Process_Node {
	tree := make(map[u32]Process_Node, 256, allocator)
	snap := win.CreateToolhelp32Snapshot(win.TH32CS_SNAPPROCESS, 0)
	if snap == win.INVALID_HANDLE_VALUE || snap == nil {
		return tree
	}
	defer win.CloseHandle(snap)

	entry := win.PROCESSENTRY32W{dwSize = size_of(win.PROCESSENTRY32W)}
	if !win.Process32FirstW(snap, &entry) {
		return tree
	}
	for {
		pid := u32(entry.th32ProcessID)
		end := 0
		for end < len(entry.szExeFile) && entry.szExeFile[end] != 0 {
			end += 1
		}
		exe_u8, _ := win.utf16_to_utf8(entry.szExeFile[:end], context.temp_allocator)
		tree[pid] = Process_Node{
			pid           = pid,
			parent_pid    = u32(entry.th32ParentProcessID),
			exe_lower     = strings.to_lower(exe_u8, allocator),
			creation_time = process_born(pid),
		}
		if !win.Process32NextW(snap, &entry) {
			break
		}
	}
	return tree
}

destroy_process_snapshot :: proc(tree: ^map[u32]Process_Node, allocator := context.allocator) {
	for _, n in tree^ { delete(n.exe_lower, allocator) }
	delete(tree^)
	tree^ = nil
}

@(private)
is_ancestor :: proc(tree: ^map[u32]Process_Node, pid, ancestor_pid: u32) -> bool {
	if pid == ancestor_pid { return false }
	cur_pid := pid
	for depth := 0; depth < 64; depth += 1 {
		node, ok := tree[cur_pid]
		if !ok || node.parent_pid == 0 || node.parent_pid == cur_pid {
			return false
		}
		parent_node, pok := tree[node.parent_pid]
		if !pok { return false }
		// Reject PID reuse where parent was created strictly after child.
		if node.creation_time != 0 && parent_node.creation_time > node.creation_time {
			return false
		}
		if parent_node.pid == ancestor_pid {
			return true
		}
		cur_pid = parent_node.pid
	}
	return false
}

// Match primary_pid + any extra_processes (e.g. RiotClientServices.exe), excluding self_pid and
// deduplicating child processes whose ancestor is already selected to prevent echo/double-capture.
select_included_pids :: proc(
	tree: ^map[u32]Process_Node,
	primary_pid: u32,
	extra_processes: []string,
	self_pid: u32,
	allocator := context.allocator,
) -> [dynamic]u32 {
	extra_lower := make([dynamic]string, context.temp_allocator)
	for e in extra_processes {
		t := strings.trim_space(e)
		if len(t) > 0 {
			append(&extra_lower, strings.to_lower(t, context.temp_allocator))
		}
	}

	candidates := make([dynamic]u32, context.temp_allocator)
	for pid, node in tree {
		matched := (primary_pid != 0 && pid == primary_pid)
		if !matched {
			for ex in extra_lower {
				if node.exe_lower == ex {
					matched = true
					break
				}
			}
		}
		if !matched || pid == self_pid || is_ancestor(tree, pid, self_pid) || is_ancestor(tree, self_pid, pid) {
			continue
		}
		append(&candidates, pid)
	}

	selected := make([dynamic]u32, allocator)
	for pid in candidates {
		has_selected_ancestor := false
		for other in candidates {
			if other != pid && is_ancestor(tree, pid, other) {
				has_selected_ancestor = true
				break
			}
		}
		if !has_selected_ancestor {
			append(&selected, pid)
		}
	}
	return selected
}

@(private)
subtree_matches_excluded :: proc(tree: ^map[u32]Process_Node, pid: u32, excluded_lower: []string) -> bool {
	cur_pid := pid
	for depth := 0; depth < 64; depth += 1 {
		node, ok := tree[cur_pid]
		if !ok { break }
		for ex in excluded_lower {
			if node.exe_lower == ex { return true }
		}
		if node.parent_pid == 0 || node.parent_pid == cur_pid { break }
		parent_node, pok := tree[node.parent_pid]
		if !pok { break }
		if node.creation_time != 0 && parent_node.creation_time > node.creation_time { break }
		cur_pid = parent_node.pid
	}
	return false
}

// Filter active audio session PIDs to exclude self and any process subtree in excluded_names.
select_excluded_pids :: proc(
	tree: ^map[u32]Process_Node,
	active_pids: []u32,
	excluded_names: []string,
	self_pid: u32,
	allocator := context.allocator,
) -> [dynamic]u32 {
	excl_lower := make([dynamic]string, context.temp_allocator)
	for e in excluded_names {
		t := strings.trim_space(e)
		if len(t) > 0 {
			append(&excl_lower, strings.to_lower(t, context.temp_allocator))
		}
	}

	candidates := make([dynamic]u32, context.temp_allocator)
	for pid in active_pids {
		if pid == 0 || pid == self_pid { continue }
		if is_ancestor(tree, pid, self_pid) || is_ancestor(tree, self_pid, pid) { continue }
		if subtree_matches_excluded(tree, pid, excl_lower[:]) { continue }
		append(&candidates, pid)
	}

	selected := make([dynamic]u32, allocator)
	for pid in candidates {
		has_selected_ancestor := false
		for other in candidates {
			if other != pid && is_ancestor(tree, pid, other) {
				has_selected_ancestor = true
				break
			}
		}
		if !has_selected_ancestor {
			append(&selected, pid)
		}
	}
	return selected
}
