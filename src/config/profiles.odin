package config

import "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:unicode/utf8"

MAX_HISTORY_USERS   :: 32
MAX_HISTORY_NAMES   :: 64
MAX_HISTORY_AVATARS :: 12

Profile_History_Record :: struct {
	id:      string           `json:"id"`,
	names:   [dynamic]string  `json:"names"`,
	avatars: [dynamic]string  `json:"avatars"`,
}

Profile_History :: struct {
	users: [dynamic]Profile_History_Record,
	dirty: bool,
}

Saved_Peer_Volume :: struct {
	volume: f32  `json:"volume"`,
	muted:  bool `json:"muted"`,
}

peer_volumes_path_for_data :: proc(data_dir: string, allocator := context.allocator) -> string {
	dir, _ := filepath.join({data_dir, "profile"}, context.temp_allocator)
	p, _ := filepath.join({dir, "volumes.json"}, allocator)
	return p
}

load_peer_volumes :: proc(path: string, out: ^map[string]Saved_Peer_Volume, allocator := context.allocator) {
	if len(path) == 0 || out == nil { return }
	raw, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil || len(raw) == 0 { return }
	parsed: map[string]Saved_Peer_Volume
	if json.unmarshal(raw, &parsed, allocator = context.temp_allocator) != nil { return }
	for k, v in parsed {
		if len(k) == 0 { continue }
		clamped := Saved_Peer_Volume{
			volume = clamp(v.volume, 0.0, 200.0),
			muted  = v.muted,
		}
		if existing, ok := out[k]; ok {
			_ = existing
			out[k] = clamped
		} else {
			out[strings.clone(k, allocator)] = clamped
		}
	}
}

save_peer_volumes :: proc(path: string, vols: map[string]Saved_Peer_Volume) -> bool {
	if len(path) == 0 { return false }
	parent := filepath.dir(path)
	if len(parent) > 0 && parent != "." {
		_ = os.make_directory_all(parent)
	}
	encoded, err := json.marshal(vols, allocator = context.temp_allocator)
	if err != nil { return false }
	return os.write_entire_file(path, encoded) == nil
}

is_valid_peer_id :: proc(id: string) -> bool {
	if len(id) != 64 { return false }
	for i := 0; i < len(id); i += 1 {
		c := id[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

validate_nickname :: proc(raw: string) -> (trimmed: string, ok: bool) {
	t := strings.trim_space(raw)
	if len(t) == 0 { return "", false }
	cnt := 0
	for r in t {
		if r < 0x20 || r == 0x7F { return "", false }
		cnt += 1
		if cnt > 32 { return "", false }
	}
	return t, true
}

nickname_path :: proc(data_dir, peer_id: string, allocator := context.temp_allocator) -> (string, bool) {
	if len(data_dir) == 0 || !is_valid_peer_id(peer_id) {
		return "", false
	}
	lower_id := strings.to_lower(peer_id, context.temp_allocator)
	fname := strings.concatenate({lower_id, ".txt"}, context.temp_allocator)
	p, err := filepath.join({data_dir, "profile", "nicknames", fname}, allocator)
	if err != nil { return "", false }
	return p, true
}

read_nickname :: proc(data_dir, peer_id: string, allocator := context.allocator) -> (string, bool) {
	p, pok := nickname_path(data_dir, peer_id, context.temp_allocator)
	if !pok { return "", false }
	raw, err := os.read_entire_file(p, context.temp_allocator)
	if err != nil { return "", false }
	valid, vok := validate_nickname(string(raw))
	if !vok { return "", false }
	return strings.clone(valid, allocator), true
}

write_nickname :: proc(data_dir, peer_id, nickname: string) -> bool {
	p, pok := nickname_path(data_dir, peer_id, context.temp_allocator)
	if !pok { return false }
	trimmed := strings.trim_space(nickname)
	if len(trimmed) == 0 {
		if !os.exists(p) { return true }
		return os.remove(p) == nil
	}
	valid, vok := validate_nickname(trimmed)
	if !vok { return false }
	parent := filepath.dir(p)
	if len(parent) > 0 && parent != "." {
		if os.make_directory_all(parent) != nil { return false }
	}
	return os.write_entire_file(p, transmute([]u8)valid) == nil
}

load_all_nicknames :: proc(data_dir: string, out: ^map[string]string, allocator := context.allocator) {
	if out == nil || len(data_dir) == 0 { return }
	dir, derr := filepath.join({data_dir, "profile", "nicknames"}, context.temp_allocator)
	if derr != nil { return }
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil { return }

	for info in infos {
		if info.type != .Regular || !strings.has_suffix(info.name, ".txt") { continue }
		stem := info.name[:len(info.name)-4]
		if !is_valid_peer_id(stem) { continue }
		fpath, ferr := filepath.join({dir, info.name}, context.temp_allocator)
		if ferr != nil { continue }
		raw, rerr := os.read_entire_file(fpath, context.temp_allocator)
		if rerr != nil { continue }
		valid, vok := validate_nickname(string(raw))
		if !vok { continue }

		key_lower := strings.to_lower(stem, context.temp_allocator)
		if existing_v, exists := out[key_lower]; exists {
			delete(existing_v, allocator)
			out[key_lower] = strings.clone(valid, allocator)
		} else {
			k := strings.clone(key_lower, allocator)
			out[k] = strings.clone(valid, allocator)
		}
	}
}

profile_history_path_for_data :: proc(data_dir: string, allocator := context.allocator) -> string {
	p, err := filepath.join({data_dir, "profile", "history.json"}, allocator)
	if err != nil { return strings.clone("", allocator) }
	return p
}

@(private)
destroy_history_record :: proc(r: ^Profile_History_Record, allocator := context.allocator) {
	delete(r.id, allocator)
	for n in r.names { delete(n, allocator) }
	delete(r.names)
	for a in r.avatars { delete(a, allocator) }
	delete(r.avatars)
	r^ = {}
}

profile_history_destroy :: proc(h: ^Profile_History, allocator := context.allocator) {
	if h == nil { return }
	for &r in h.users {
		destroy_history_record(&r, allocator)
	}
	delete(h.users)
	h^ = {}
}

@(private)
history_truncate_runes :: proc(s: string, max_runes: int) -> string {
	cnt := 0
	off := 0
	for off < len(s) {
		_, w := utf8.decode_rune_in_string(s[off:])
		if w <= 0 { break }
		cnt += 1
		if cnt > max_runes {
			return s[:off]
		}
		off += w
	}
	return s
}

profile_history_load :: proc(path: string, allocator := context.allocator) -> Profile_History {
	h := Profile_History{
		users = make([dynamic]Profile_History_Record, allocator),
	}
	if len(path) == 0 { return h }
	bytes, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil { return h }

	trimmed := strings.trim_left_space(string(bytes))
	if strings.has_prefix(trimmed, "[") {
		_ = os.remove(path)
		return h
	}

	History_Manifest_User :: struct {
		id:      string   `json:"id"`,
		names:   []string `json:"names"`,
		avatars: []string `json:"avatars"`,
	}
	History_Manifest :: struct {
		version: u32                     `json:"version"`,
		users:   []History_Manifest_User `json:"users"`,
	}

	m: History_Manifest
	if json.unmarshal(bytes, &m, .JSON, context.temp_allocator) != nil {
		return h
	}
	if m.version != 2 {
		return h
	}

	user_cap := min(len(m.users), MAX_HISTORY_USERS)
	for ui := 0; ui < user_cap; ui += 1 {
		src_u := m.users[ui]
		if len(src_u.id) == 0 { continue }
		rec := Profile_History_Record{
			id      = strings.to_lower(src_u.id, allocator),
			names   = make([dynamic]string, allocator),
			avatars = make([dynamic]string, allocator),
		}
		for n in src_u.names {
			if len(rec.names) >= MAX_HISTORY_NAMES { break }
			if len(n) == 0 || len(n) > 512 { continue }
			append(&rec.names, strings.clone(n, allocator))
		}
		for a in src_u.avatars {
			if len(rec.avatars) >= MAX_HISTORY_AVATARS { break }
			if !is_valid_peer_id(a) { continue }
			append(&rec.avatars, strings.to_lower(a, allocator))
		}
		append(&h.users, rec)
	}
	return h
}

profile_history_observe :: proc(h: ^Profile_History, peer_id, name: string, allocator := context.allocator) -> bool {
	if h == nil || len(peer_id) == 0 { return false }
	if h.users == nil {
		h.users = make([dynamic]Profile_History_Record, allocator)
	}
	clean_name := strings.trim_space(name)
	if len(clean_name) == 0 { return false }
	capped := history_truncate_runes(clean_name, 128)
	norm_id := strings.to_lower(peer_id, context.temp_allocator)

	idx := -1
	for &r, i in h.users {
		if strings.equal_fold(r.id, norm_id) {
			idx = i
			break
		}
	}

	changed := false
	if idx < 0 {
		if len(h.users) >= MAX_HISTORY_USERS {
			destroy_history_record(&h.users[0], allocator)
			ordered_remove(&h.users, 0)
		}
		append(&h.users, Profile_History_Record{
			id      = strings.clone(norm_id, allocator),
			names   = make([dynamic]string, allocator),
			avatars = make([dynamic]string, allocator),
		})
		idx = len(h.users) - 1
		changed = true
	}

	r := &h.users[idx]
	if len(r.names) == 0 || r.names[0] != capped {
		for ni := len(r.names) - 1; ni >= 0; ni -= 1 {
			if r.names[ni] == capped {
				delete(r.names[ni], allocator)
				ordered_remove(&r.names, ni)
			}
		}
		inject_at(&r.names, 0, strings.clone(capped, allocator))
		for len(r.names) > MAX_HISTORY_NAMES {
			last := len(r.names) - 1
			delete(r.names[last], allocator)
			pop(&r.names)
		}
		changed = true
	}

	if changed {
		h.dirty = true
	}
	return changed
}

profile_history_previous_names :: proc(
	h: ^Profile_History,
	peer_id, current_name: string,
	allocator := context.temp_allocator,
) -> []string {
	if h == nil || len(peer_id) == 0 { return nil }
	out := make([dynamic]string, allocator)
	for &r in h.users {
		if !strings.equal_fold(r.id, peer_id) { continue }
		for n in r.names {
			if n == current_name { continue }
			append(&out, n)
		}
		break
	}
	return out[:]
}

profile_history_save :: proc(h: ^Profile_History, path: string) -> bool {
	if h == nil || len(path) == 0 { return false }
	parent := filepath.dir(path)
	if len(parent) > 0 && parent != "." {
		if os.make_directory_all(parent) != nil { return false }
	}

	History_Save_User :: struct {
		id:      string   `json:"id"`,
		names:   []string `json:"names"`,
		avatars: []string `json:"avatars"`,
	}
	History_Save_Manifest :: struct {
		version: u32                 `json:"version"`,
		users:   []History_Save_User `json:"users"`,
	}

	save_users := make([]History_Save_User, len(h.users), context.temp_allocator)
	for &r, i in h.users {
		save_users[i] = History_Save_User{
			id      = r.id,
			names   = r.names[:],
			avatars = r.avatars[:],
		}
	}
	manifest := History_Save_Manifest{
		version = 2,
		users   = save_users,
	}

	raw, err := json.marshal(manifest, {pretty = true}, context.temp_allocator)
	if err != nil { return false }
	if os.write_entire_file(path, raw) != nil { return false }
	h.dirty = false
	return true
}
