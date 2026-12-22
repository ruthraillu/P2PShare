package ops

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:time"
import net "../net"

MAX_DIAGNOSTIC_RUNS :: 10

Diag_Run_Info :: struct {
	id:          string,
	jsonl_path:  string,
	lz4_path:    string,
	size_bytes:  i64,
	mod_time_ns: i64,
}

Diag_Logger :: struct {
	mu:        sync.Mutex,
	allocator: runtime.Allocator,
	enabled:   bool,
	data_dir:  string,
	run_id:    string,
	run_dir:   string,
	log_path:  string,
}

diagnostics_dir :: proc(data_dir: string, allocator := context.allocator) -> string {
	res, err := filepath.join({data_dir, "diagnostics"}, allocator)
	if err != nil { return strings.clone("diagnostics", allocator) }
	return res
}

sanitize_label :: proc(s: string, fallback: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(s), context.temp_allocator)
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '-' || ch == '_' || ch == '.' {
			strings.write_byte(&b, ch)
		} else {
			strings.write_byte(&b, '-')
		}
	}
	trimmed := strings.trim(strings.to_string(b), "-.")
	if len(trimmed) == 0 {
		return strings.clone(fallback, allocator)
	}
	if len(trimmed) > 48 { trimmed = trimmed[:48] }
	return strings.clone(trimmed, allocator)
}

device_label :: proc(allocator := context.allocator) -> string {
	if env := os.get_env("COMPUTERNAME", context.temp_allocator); len(env) > 0 {
		return sanitize_label(env, "windows-pc", allocator)
	}
	return strings.clone("windows-pc", allocator)
}

diag_logger_init :: proc(dl: ^Diag_Logger, data_dir: string, enabled: bool, allocator := context.allocator) {
	dl^ = {}
	dl.allocator = allocator
	dl.enabled = enabled
	dl.data_dir = strings.clone(data_dir, allocator)

	now := time.now()
	y, m, d := time.date(now)
	hh, mm, ss := time.clock_from_time(now)
	pid := u32(win.GetCurrentProcessId())
	host := device_label(context.temp_allocator)
	dl.run_id = fmt.aprintf("%s_%04d-%02d-%02d-%02d-%02d-%02d-%08d", host, y, int(m), d, hh, mm, ss, pid, allocator = allocator)

	root := diagnostics_dir(data_dir, context.temp_allocator)
	rdir, _ := filepath.join({root, dl.run_id}, allocator)
	dl.run_dir = rdir
	lpath, _ := filepath.join({rdir, "run.jsonl"}, allocator)
	dl.log_path = lpath

	if enabled {
		_ = os.make_directory_all(dl.run_dir)
		prune_old_runs(data_dir)
	}
}

diag_logger_destroy :: proc(dl: ^Diag_Logger) {
	if dl == nil { return }
	sync.mutex_lock(&dl.mu)
	delete(dl.data_dir, dl.allocator)
	delete(dl.run_id, dl.allocator)
	delete(dl.run_dir, dl.allocator)
	delete(dl.log_path, dl.allocator)
	sync.mutex_unlock(&dl.mu)
	dl^ = {}
}

diag_logger_set_enabled :: proc(dl: ^Diag_Logger, enabled: bool) {
	if dl == nil { return }
	sync.mutex_lock(&dl.mu)
	dl.enabled = enabled
	if enabled && len(dl.run_dir) > 0 {
		_ = os.make_directory_all(dl.run_dir)
	}
	sync.mutex_unlock(&dl.mu)
}

@(private)
escape_json_string :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(0, len(s) + 8, allocator)
	hex := "0123456789abcdef"
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		switch ch {
		case '\\':
			strings.write_string(&b, `\\`)
		case '"':
			strings.write_string(&b, `\"`)
		case '\n':
			strings.write_string(&b, `\n`)
		case '\r':
			strings.write_string(&b, `\r`)
		case '\t':
			strings.write_string(&b, `\t`)
		case:
			if ch < 0x20 {
				strings.write_string(&b, `\u00`)
				strings.write_byte(&b, hex[ch >> 4])
				strings.write_byte(&b, hex[ch & 0x0f])
			} else {
				strings.write_byte(&b, ch)
			}
		}
	}
	return strings.to_string(b)
}

diag_log_event :: proc(dl: ^Diag_Logger, event: string, detail: string = "") {
	if dl == nil { return }
	sync.mutex_lock(&dl.mu)
	defer sync.mutex_unlock(&dl.mu)
	if !dl.enabled || len(dl.log_path) == 0 { return }

	_ = os.make_directory_all(dl.run_dir)
	ns := time.to_unix_nanoseconds(time.now())
	escaped_ev := escape_json_string(event, context.temp_allocator)
	escaped_dt := escape_json_string(detail, context.temp_allocator)
	line := fmt.tprintf(`{{"ts_ns":%d,"event":"%s","detail":"%s"}}` + "\n", ns, escaped_ev, escaped_dt)

	f, ferr := os.open(dl.log_path, {.Write, .Create, .Append}, {.Read_User, .Write_User})
	if ferr != nil { return }
	defer os.close(f)
	_, _ = os.write_string(f, line)
}

@(private)
prune_old_runs :: proc(data_dir: string) {
	runs := list_recent_runs(data_dir, context.temp_allocator)
	if len(runs) <= MAX_DIAGNOSTIC_RUNS { return }
	root := diagnostics_dir(data_dir, context.temp_allocator)
	for i := MAX_DIAGNOSTIC_RUNS; i < len(runs); i += 1 {
		rdir, _ := filepath.join({root, runs[i].id}, context.temp_allocator)
		_ = os.remove_all(rdir)
	}
}

list_recent_runs :: proc(data_dir: string, allocator := context.allocator) -> [dynamic]Diag_Run_Info {
	out := make([dynamic]Diag_Run_Info, allocator)
	root := diagnostics_dir(data_dir, context.temp_allocator)
	infos, err := os.read_all_directory_by_path(root, context.temp_allocator)
	if err != nil { return out }

	for info in infos {
		if info.type != .Directory || len(info.name) == 0 { continue }
		jpath, _ := filepath.join({root, info.name, "run.jsonl"}, allocator)
		lpath, _ := filepath.join({root, info.name, "run.jsonl.lz4"}, allocator)
		sz := i64(0)
		mtime_ns := i64(0)
		if st, serr := os.stat(jpath, context.temp_allocator); serr == nil {
			sz = st.size
			mtime_ns = time.to_unix_nanoseconds(st.modification_time)
		} else if st2, serr2 := os.stat(lpath, context.temp_allocator); serr2 == nil {
			sz = st2.size
			mtime_ns = time.to_unix_nanoseconds(st2.modification_time)
		} else {
			delete(jpath, allocator)
			delete(lpath, allocator)
			continue
		}
		append(&out, Diag_Run_Info{
			id          = strings.clone(info.name, allocator),
			jsonl_path  = jpath,
			lz4_path    = lpath,
			size_bytes  = sz,
			mod_time_ns = mtime_ns,
		})
	}

	slice.sort_by(out[:], proc(a, b: Diag_Run_Info) -> bool {
		if a.mod_time_ns != b.mod_time_ns {
			return a.mod_time_ns > b.mod_time_ns
		}
		return a.id > b.id
	})
	return out
}

destroy_run_infos :: proc(runs: ^[dynamic]Diag_Run_Info, allocator := context.allocator) {
	for r in runs^ {
		delete(r.id, allocator)
		delete(r.jsonl_path, allocator)
		delete(r.lz4_path, allocator)
	}
	delete(runs^)
	runs^ = nil
}

read_run_jsonl :: proc(run_dir: string, allocator := context.allocator) -> ([]u8, bool) {
	jpath, _ := filepath.join({run_dir, "run.jsonl"}, context.temp_allocator)
	if raw, err := os.read_entire_file(jpath, allocator); err == nil {
		return raw, true
	}
	lpath, _ := filepath.join({run_dir, "run.jsonl.lz4"}, context.temp_allocator)
	if comp, err := os.read_entire_file(lpath, context.temp_allocator); err == nil {
		return lz4_decompress_frame(comp, 128 * 1024 * 1024, allocator)
	}
	return nil, false
}

export_run_jsonl :: proc(data_dir, run_id, dest_path: string) -> bool {
	if len(run_id) == 0 || !is_safe_archive_rel_path(run_id) || len(dest_path) == 0 {
		return false
	}
	root := diagnostics_dir(data_dir, context.temp_allocator)
	rdir, _ := filepath.join({root, run_id}, context.temp_allocator)
	raw, ok := read_run_jsonl(rdir, context.temp_allocator)
	if !ok { return false }
	parent := filepath.dir(dest_path)
	if len(parent) > 0 { _ = os.make_directory_all(parent) }
	return os.write_entire_file(dest_path, raw) == nil
}

DROPFILES_WIN32 :: struct {
	pFiles: win.DWORD,
	pt:     win.POINT,
	fNC:    win.BOOL,
	fWide:  win.BOOL,
}

GMEM_MOVEABLE :: 0x0002
GMEM_ZEROINIT :: 0x0040

copy_file_to_clipboard :: proc(path: string) -> bool {
	if len(path) == 0 { return false }
	abs_p, aerr := filepath.abs(path, context.temp_allocator)
	use_path := aerr == nil ? abs_p : path
	wpath := win.utf8_to_utf16(use_path, context.temp_allocator)
	if len(wpath) == 0 { return false }

	// DROPFILES header + UTF-16 path + two terminating UTF-16 zero code units.
	total_bytes := size_of(DROPFILES_WIN32) + (len(wpath) + 2) * size_of(u16)
	hmem := win.GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, win.SIZE_T(total_bytes))
	if hmem == nil { return false }

	ptr := win.GlobalLock(win.HGLOBAL(hmem))
	if ptr == nil {
		_ = win.GlobalFree(hmem)
		return false
	}
	df := (^DROPFILES_WIN32)(ptr)
	df.pFiles = size_of(DROPFILES_WIN32)
	df.fWide = true
	dst_chars := ([^]u16)(uintptr(ptr) + uintptr(size_of(DROPFILES_WIN32)))
	mem.copy(dst_chars, raw_data(wpath), len(wpath) * size_of(u16))
	dst_chars[len(wpath)] = 0
	dst_chars[len(wpath) + 1] = 0
	_ = win.GlobalUnlock(win.HGLOBAL(hmem))

	if !win.OpenClipboard(nil) {
		_ = win.GlobalFree(hmem)
		return false
	}
	defer _ = win.CloseClipboard()
	_ = win.EmptyClipboard()
	if win.SetClipboardData(win.CF_HDROP, win.HANDLE(hmem)) == nil {
		_ = win.GlobalFree(hmem)
		return false
	}
	// Clipboard now owns hmem; do not free it.
	return true
}

valid_dns_label :: proc(label: string) -> bool {
	if len(label) == 0 || len(label) > 63 { return false }
	if label[0] == '-' || label[len(label) - 1] == '-' { return false }
	for i := 0; i < len(label); i += 1 {
		b := label[i]
		ok := (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b == '-'
		if !ok { return false }
	}
	return true
}

validate_remote_upload_url :: proc(raw: string) -> bool {
	trimmed := strings.trim_space(raw)
	if len(trimmed) > 256 { return false }
	if !strings.has_prefix(trimmed, "https://") { return false }
	rest := trimmed[len("https://"):]
	if len(rest) == 0 { return false }
	slash := strings.index_byte(rest, '/')
	authority := slash >= 0 ? rest[:slash] : rest
	path := slash >= 0 ? rest[slash:] : ""
	if len(path) > 128 || strings.contains_any(path, "?#") { return false }
	if len(authority) == 0 || strings.contains_any(authority, "@:?#") {
		return false
	}
	lower := strings.to_lower(authority, context.temp_allocator)
	if strings.has_suffix(lower, ".trycloudflare.com") {
		prefix := lower[:len(lower) - len(".trycloudflare.com")]
		return valid_dns_label(prefix)
	}
	if strings.has_suffix(lower, ".lhr.life") {
		prefix := lower[:len(lower) - len(".lhr.life")]
		dot := strings.index_byte(prefix, '.')
		if dot < 0 {
			return prefix != "admin" && valid_dns_label(prefix)
		}
		first := prefix[:dot]
		second := prefix[dot + 1:]
		if strings.index_byte(second, '.') >= 0 { return false }
		return first != "admin" && valid_dns_label(first) && valid_dns_label(second)
	}
	if strings.has_suffix(lower, ".workers.dev") {
		prefix := lower[:len(lower) - len(".workers.dev")]
		dot := strings.index_byte(prefix, '.')
		if dot <= 0 { return false }
		first := prefix[:dot]
		second := prefix[dot + 1:]
		if strings.index_byte(second, '.') >= 0 { return false }
		return valid_dns_label(first) && valid_dns_label(second)
	}
	return false
}

valid_remote_token :: proc(token: string) -> bool {
	if len(token) < 16 || len(token) > 128 { return false }
	for i := 0; i < len(token); i += 1 {
		b := token[i]
		ok := (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '-' || b == '_'
		if !ok { return false }
	}
	return true
}

upload_remote_diagnostics :: proc(
	data_dir: string,
	upload_url: string,
	upload_token: string,
	count: int,
	peer_name: string,
) -> (uploaded: int, ok: bool) {
	if !validate_remote_upload_url(upload_url) || !valid_remote_token(upload_token) {
		return 0, false
	}

	runs := list_recent_runs(data_dir, context.temp_allocator)
	if len(runs) == 0 { return 0, true }
	limit := min(clamp(count, 1, 10), len(runs))
	root := diagnostics_dir(data_dir, context.temp_allocator)

	dev := device_label(context.temp_allocator)
	p_hdr := sanitize_label(peer_name, "peer", context.temp_allocator)
	auth := fmt.tprintf("Bearer %s", upload_token)

	for i := 0; i < limit; i += 1 {
		run := runs[i]
		rdir, _ := filepath.join({root, run.id}, context.temp_allocator)
		raw, rok := read_run_jsonl(rdir, context.temp_allocator)
		if !rok { continue }
		lz4_bytes, cok := lz4_compress_frame(raw, context.temp_allocator)
		if !cok { continue }

		hdrs := []net.Http_Header{
			{"Authorization", auth},
			{"Content-Type", "application/octet-stream"},
			{"X-P2P-Device", dev},
			{"X-P2P-Run-Id", run.id},
			{"X-P2P-Peer-Name", p_hdr},
		}

		sent := false
		backoff := []int{250, 750, 1500}
		for attempt := 0; attempt < 3; attempt += 1 {
			resp, hok := net.http_request("POST", upload_url, hdrs, lz4_bytes, 30_000, false, context.temp_allocator)
			status := resp.status_code
			delete(resp.body, context.temp_allocator)
			if hok && status >= 200 && status < 300 {
				sent = true
				break
			}
			// Retry transient Cloudflare quick-tunnel 530 / DNS propagation delays.
			if attempt < 2 && (!hok || status == 530 || status == 502 || status == 503 || status == 504) {
				time.sleep(time.Duration(backoff[attempt]) * time.Millisecond)
				continue
			}
			break
		}
		if sent { uploaded += 1 }
	}
	return uploaded, uploaded > 0 || limit == 0
}
