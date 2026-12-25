package ops

import "base:runtime"
import "core:crypto/ed25519"
import "core:crypto/sha2"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import win "core:sys/windows"
import "core:time"
import "../config"
import net "../net"

APP_VERSION             :: "0.16.1"
LATEST_MANIFEST_URL     :: "https://github.com/ruthraillu/P2PShare/releases/latest/download/latest.json"
GITHUB_API_LATEST_URL   :: "https://api.github.com/repos/ruthraillu/P2PShare/releases/latest"
RELEASES_BASE_URL       :: "https://github.com/ruthraillu/P2PShare/releases/download"
UPDATE_ZIP_NAME         :: "P2PShare-Windows-x64.zip"
UPDATE_SIG_NAME         :: "P2PShare-Windows-x64.zip.sig"
UPDATE_PUBLIC_KEY_HEX   :: "bb9ccfd7a732935c5a237a1e261d79e5b236b8d09ab9f740e0576985fcf75833"
MAX_UPDATE_ZIP_BYTES    :: u64(256 * 1024 * 1024)

Semver :: struct {
	major: u32,
	minor: u32,
	patch: u32,
}

parse_stable_version :: proc(raw: string) -> (v: Semver, ok: bool) {
	s := strings.trim_space(raw)
	if len(s) == 0 || strings.contains_any(s, "-+") { return {}, false }
	parts := strings.split(s, ".", context.temp_allocator)
	if len(parts) != 3 { return {}, false }
	maj, ok1 := strconv.parse_uint(parts[0], 10)
	min_v, ok2 := strconv.parse_uint(parts[1], 10)
	pat, ok3 := strconv.parse_uint(parts[2], 10)
	if !ok1 || !ok2 || !ok3 { return {}, false }
	return Semver{u32(maj), u32(min_v), u32(pat)}, true
}

semver_gt :: proc(a, b: Semver) -> bool {
	if a.major != b.major { return a.major > b.major }
	if a.minor != b.minor { return a.minor > b.minor }
	return a.patch > b.patch
}

Update_Payload :: struct {
	version: string `json:"version"`,
	size:    u64    `json:"size"`,
	sha256:  string `json:"sha256"`,
}

Update_Phase :: enum {
	Idle,
	Checking,
	Up_To_Date,
	Available,
	Downloading,
	Ready_To_Install,
	Error,
}

Updater_Wake_Proc :: #type proc(userdata: rawptr)

Update_Status_Snapshot :: struct {
	phase:             Update_Phase,
	available_version: string,
	available_size:    u64,
	download_received: u64,
	download_total:    u64,
	last_check_unix:   i64,
	status_text:       string,
	last_error:        string,
}

destroy_update_status_snapshot :: proc(st: ^Update_Status_Snapshot, allocator := context.allocator) {
	delete(st.available_version, allocator)
	delete(st.status_text, allocator)
	delete(st.last_error, allocator)
	st^ = {}
}

Updater :: struct {
	mu:                sync.Mutex,
	allocator:         runtime.Allocator,
	data_dir:          string,
	phase:             Update_Phase,
	has_payload:       bool,
	payload:           Update_Payload,
	staged_dir:        string,
	download_received: u64,
	download_total:    u64,
	last_check_unix:   i64,
	status_text:       string,
	last_error:        string,
	worker_busy:       bool,
	worker_thread:     ^thread.Thread,
	wake_fn:           Updater_Wake_Proc,
	wake_userdata:     rawptr,
}

hex_decode_exact :: proc(hex: string, dst: []u8) -> bool {
	if len(hex) != len(dst) * 2 { return false }
	hex_val :: proc(b: u8) -> (u8, bool) {
		switch b {
		case '0'..='9': return b - '0', true
		case 'a'..='f': return b - 'a' + 10, true
		case 'A'..='F': return b - 'A' + 10, true
		}
		return 0, false
	}
	for i := 0; i < len(dst); i += 1 {
		hi, ok1 := hex_val(hex[i * 2])
		lo, ok2 := hex_val(hex[i * 2 + 1])
		if !ok1 || !ok2 { return false }
		dst[i] = (hi << 4) | lo
	}
	return true
}

is_lowercase_hex_64 :: proc(s: string) -> bool {
	if len(s) != 64 { return false }
	for i := 0; i < len(s); i += 1 {
		b := s[i]
		if !((b >= '0' && b <= '9') || (b >= 'a' && b <= 'f')) { return false }
	}
	return true
}

signed_update_message :: proc(p: Update_Payload, allocator := context.allocator) -> string {
	return fmt.aprintf("P2PShare Windows x64 ZIP update v2\n%s\n%s\n%d\n", p.version, p.sha256, p.size, allocator = allocator)
}

verify_update_payload_signature :: proc(p: Update_Payload, sig_bytes: []u8, pub_key_hex: string = UPDATE_PUBLIC_KEY_HEX) -> bool {
	if _, ok := parse_stable_version(p.version); !ok { return false }
	if p.size == 0 || p.size > MAX_UPDATE_ZIP_BYTES { return false }
	if !is_lowercase_hex_64(p.sha256) || len(sig_bytes) != ed25519.SIGNATURE_SIZE {
		return false
	}

	pub_raw: [ed25519.PUBLIC_KEY_SIZE]u8
	if !hex_decode_exact(pub_key_hex, pub_raw[:]) { return false }
	pk: ed25519.Public_Key
	if !ed25519.public_key_set_bytes(&pk, pub_raw[:]) { return false }
	defer ed25519.public_key_clear(&pk)

	msg := signed_update_message(p, context.temp_allocator)
	return ed25519.verify(&pk, transmute([]u8)msg, sig_bytes)
}

verify_zip_checksum :: proc(zip_bytes: []u8, expected_sha256_hex: string, expected_size: u64) -> bool {
	if u64(len(zip_bytes)) != expected_size { return false }
	expected: [32]u8
	if !hex_decode_exact(expected_sha256_hex, expected[:]) { return false }

	ctx: sha2.Context_256
	digest: [32]u8
	sha2.init_256(&ctx)
	sha2.update(&ctx, zip_bytes)
	sha2.final(&ctx, digest[:])
	return string(digest[:]) == string(expected[:])
}

updater_init :: proc(u: ^Updater, data_dir: string, allocator := context.allocator) {
	u^ = {}
	u.allocator = allocator
	u.data_dir = strings.clone(data_dir, allocator)
	u.phase = .Idle
	u.status_text = strings.clone("Not checked yet", allocator)
}

updater_set_wake :: proc(u: ^Updater, fn: Updater_Wake_Proc, userdata: rawptr) {
	if u == nil { return }
	sync.mutex_lock(&u.mu)
	u.wake_fn = fn
	u.wake_userdata = userdata
	sync.mutex_unlock(&u.mu)
}

@(private)
updater_wake :: proc(u: ^Updater) {
	if u == nil { return }
	sync.mutex_lock(&u.mu)
	fn := u.wake_fn
	ud := u.wake_userdata
	sync.mutex_unlock(&u.mu)
	if fn != nil { fn(ud) }
}

updater_set_preview_available :: proc(u: ^Updater, version: string, size_bytes: u64 = 18_454_937) {
	if u == nil || len(version) == 0 { return }
	sync.mutex_lock(&u.mu)
	delete(u.payload.version, u.allocator)
	delete(u.payload.sha256, u.allocator)
	u.payload = Update_Payload{
		version = strings.clone(version, u.allocator),
		size    = size_bytes,
		sha256  = strings.clone("", u.allocator),
	}
	u.has_payload = true
	u.phase = .Available
	delete(u.status_text, u.allocator)
	u.status_text = fmt.aprintf("Update v%s available", version, allocator = u.allocator)
	delete(u.last_error, u.allocator)
	u.last_error = ""
	sync.mutex_unlock(&u.mu)
	updater_wake(u)
}

updater_destroy :: proc(u: ^Updater) {
	if u == nil { return }
	sync.mutex_lock(&u.mu)
	wt := u.worker_thread
	u.worker_thread = nil
	sync.mutex_unlock(&u.mu)
	if wt != nil {
		thread.join(wt)
		thread.destroy(wt)
	}

	sync.mutex_lock(&u.mu)
	delete(u.data_dir, u.allocator)
	delete(u.payload.version, u.allocator)
	delete(u.payload.sha256, u.allocator)
	delete(u.staged_dir, u.allocator)
	delete(u.status_text, u.allocator)
	delete(u.last_error, u.allocator)
	sync.mutex_unlock(&u.mu)
	u^ = {}
}

updater_snapshot :: proc(u: ^Updater, allocator := context.allocator) -> Update_Status_Snapshot {
	if u == nil { return {} }
	sync.mutex_lock(&u.mu)
	defer sync.mutex_unlock(&u.mu)
	return Update_Status_Snapshot{
		phase             = u.phase,
		available_version = strings.clone(u.payload.version, allocator),
		available_size    = u.has_payload ? u.payload.size : 0,
		download_received = u.download_received,
		download_total    = u.download_total,
		last_check_unix   = u.last_check_unix,
		status_text       = strings.clone(u.status_text, allocator),
		last_error        = strings.clone(u.last_error, allocator),
	}
}

should_auto_check_updates :: proc(data_dir: string) -> bool {
	_ = data_dir
	return true
}

@(private)
parse_github_release_fallback :: proc(body: []u8, allocator := context.allocator) -> (p: Update_Payload, ok: bool) {
	Api_Asset :: struct {
		name:   string `json:"name"`,
		size:   u64    `json:"size"`,
		digest: string `json:"digest"`,
	}
	Api_Release :: struct {
		tag_name:   string      `json:"tag_name"`,
		prerelease: bool        `json:"prerelease"`,
		draft:      bool        `json:"draft"`,
		assets:     []Api_Asset `json:"assets"`,
	}
	rel: Api_Release
	if json.unmarshal(body, &rel, .JSON, context.temp_allocator) != nil {
		return {}, false
	}
	if rel.draft || rel.prerelease { return {}, false }
	ver := strings.trim_prefix(strings.trim_space(rel.tag_name), "v")
	if _, vok := parse_stable_version(ver); !vok { return {}, false }

	has_sig := false
	for a in rel.assets {
		if a.name == UPDATE_SIG_NAME && a.size == 64 {
			has_sig = true
			break
		}
	}
	if !has_sig { return {}, false }

	for a in rel.assets {
		if a.name == UPDATE_ZIP_NAME {
			trimmed := strings.trim_space(a.digest)
			if !strings.has_prefix(trimmed, "sha256:") { return {}, false }
			digest := trimmed[len("sha256:"):]
			if !is_lowercase_hex_64(digest) { return {}, false }
			return Update_Payload{
				version = strings.clone(ver, allocator),
				size    = a.size,
				sha256  = strings.clone(digest, allocator),
			}, true
		}
	}
	return {}, false
}

updater_check_async :: proc(u: ^Updater, auto_triggered: bool = false) {
	_ = auto_triggered
	if u == nil { return }
	sync.mutex_lock(&u.mu)
	if u.worker_busy {
		sync.mutex_unlock(&u.mu)
		return
	}
	prev_t := u.worker_thread
	u.worker_thread = nil
	u.worker_busy = true
	u.phase = .Checking
	delete(u.status_text, u.allocator)
	u.status_text = strings.clone("Checking for updates...", u.allocator)
	delete(u.last_error, u.allocator)
	u.last_error = ""
	sync.mutex_unlock(&u.mu)
	if prev_t != nil {
		thread.join(prev_t)
		thread.destroy(prev_t)
	}

	t := thread.create_and_start_with_data(u, proc(data: rawptr) {
		defer free_all(context.temp_allocator)
		up := (^Updater)(data)

		hdrs := []net.Http_Header{
			{"User-Agent", "P2PShare-Updater/1.0"},
			{"Accept", "application/json"},
		}
		payload: Update_Payload
		got_payload := false
		err_msg := ""

		resp, ok := net.http_request("GET", LATEST_MANIFEST_URL, hdrs, nil, 15_000, true, context.temp_allocator)
		if ok && resp.status_code == 200 {
			if fb, fbok := parse_github_release_fallback(resp.body, up.allocator); fbok {
				payload = fb
				got_payload = true
			} else {
				tmp: Update_Payload
				if json.unmarshal(resp.body, &tmp, .JSON, context.temp_allocator) == nil {
					if _, vok := parse_stable_version(tmp.version); vok && is_lowercase_hex_64(tmp.sha256) && tmp.size > 0 && tmp.size <= MAX_UPDATE_ZIP_BYTES {
						payload = Update_Payload{
							version = strings.clone(tmp.version, up.allocator),
							size    = tmp.size,
							sha256  = strings.clone(tmp.sha256, up.allocator),
						}
						got_payload = true
					}
				}
			}
		}
		delete(resp.body, context.temp_allocator)

		if !got_payload {
			api_resp, aok := net.http_request("GET", GITHUB_API_LATEST_URL, hdrs, nil, 15_000, true, context.temp_allocator)
			if aok && api_resp.status_code == 200 {
				if fb, fbok := parse_github_release_fallback(api_resp.body, up.allocator); fbok {
					payload = fb
					got_payload = true
				} else {
					err_msg = "No valid release manifest found"
				}
			} else {
				err_msg = fmt.tprintf("Update check failed (HTTP %d)", api_resp.status_code)
			}
			delete(api_resp.body, context.temp_allocator)
		}

		sync.mutex_lock(&up.mu)
		up.last_check_unix = time.to_unix_seconds(time.now())
		if !got_payload {
			up.phase = .Error
			delete(up.last_error, up.allocator)
			up.last_error = strings.clone(err_msg, up.allocator)
			delete(up.status_text, up.allocator)
			up.status_text = strings.clone(err_msg, up.allocator)
		} else {
			cur, _ := parse_stable_version(APP_VERSION)
			rem, _ := parse_stable_version(payload.version)
			if semver_gt(rem, cur) {
				delete(up.payload.version, up.allocator)
				delete(up.payload.sha256, up.allocator)
				up.payload = payload
				up.has_payload = true
				up.phase = .Available
				delete(up.status_text, up.allocator)
				up.status_text = fmt.aprintf("Update v%s available", payload.version, allocator = up.allocator)
			} else {
				delete(payload.version, up.allocator)
				delete(payload.sha256, up.allocator)
				up.phase = .Up_To_Date
				delete(up.status_text, up.allocator)
				up.status_text = fmt.aprintf("Up to date (v%s)", APP_VERSION, allocator = up.allocator)
			}
		}
		up.worker_busy = false
		sync.mutex_unlock(&up.mu)
		updater_wake(up)
	})
	sync.mutex_lock(&u.mu)
	if t == nil {
		u.worker_busy = false
	} else {
		u.worker_thread = t
	}
	sync.mutex_unlock(&u.mu)
}

updater_download_async :: proc(u: ^Updater) {
	if u == nil { return }
	sync.mutex_lock(&u.mu)
	if u.worker_busy || !u.has_payload || u.phase != .Available {
		sync.mutex_unlock(&u.mu)
		return
	}
	prev_t := u.worker_thread
	u.worker_thread = nil
	u.worker_busy = true
	u.phase = .Downloading
	u.download_received = 0
	u.download_total = u.payload.size
	delete(u.status_text, u.allocator)
	u.status_text = fmt.aprintf("Downloading v%s...", u.payload.version, allocator = u.allocator)
	delete(u.last_error, u.allocator)
	u.last_error = ""
	sync.mutex_unlock(&u.mu)
	if prev_t != nil {
		thread.join(prev_t)
		thread.destroy(prev_t)
	}
	updater_wake(u)

	t := thread.create_and_start_with_data(u, proc(data: rawptr) {
		defer free_all(context.temp_allocator)
		up := (^Updater)(data)

		sync.mutex_lock(&up.mu)
		payload := Update_Payload{
			version = strings.clone(up.payload.version, context.temp_allocator),
			size    = up.payload.size,
			sha256  = strings.clone(up.payload.sha256, context.temp_allocator),
		}
		ddir := strings.clone(up.data_dir, context.temp_allocator)
		sync.mutex_unlock(&up.mu)

		hdrs := []net.Http_Header{{"User-Agent", "P2PShare-Updater/1.0"}}
		sig_url := fmt.tprintf("%s/v%s/%s", RELEASES_BASE_URL, payload.version, UPDATE_SIG_NAME)
		zip_url := fmt.tprintf("%s/v%s/%s", RELEASES_BASE_URL, payload.version, UPDATE_ZIP_NAME)

		sig_resp, sok := net.http_request("GET", sig_url, hdrs, nil, 15_000, true, context.temp_allocator)
		defer delete(sig_resp.body, context.temp_allocator)
		if !sok || sig_resp.status_code != 200 || !verify_update_payload_signature(payload, sig_resp.body) {
			sync.mutex_lock(&up.mu)
			up.phase = .Error
			delete(up.last_error, up.allocator)
			up.last_error = strings.clone("Update signature verification failed", up.allocator)
			delete(up.status_text, up.allocator)
			up.status_text = strings.clone("Signature verification failed", up.allocator)
			up.worker_busy = false
			sync.mutex_unlock(&up.mu)
			updater_wake(up)
			return
		}

		Download_Progress_Ctx :: struct {
			up:           ^Updater,
			fallback_len: u64,
			last_wake_ns: i64,
		}
		pctx := Download_Progress_Ctx{
			up           = up,
			fallback_len = payload.size,
			last_wake_ns = 0,
		}
		on_dl_progress :: proc(received: u64, total: u64, userdata: rawptr) {
			c := (^Download_Progress_Ctx)(userdata)
			if c == nil || c.up == nil { return }
			eff_total := total > 0 ? total : c.fallback_len
			sync.mutex_lock(&c.up.mu)
			c.up.download_received = received
			c.up.download_total = eff_total
			sync.mutex_unlock(&c.up.mu)
			now_ns := time.to_unix_nanoseconds(time.now())
			if c.last_wake_ns == 0 || (now_ns - c.last_wake_ns) >= 60_000_000 || (eff_total > 0 && received >= eff_total) {
				c.last_wake_ns = now_ns
				updater_wake(c.up)
			}
		}

		zip_resp, zok := net.http_request(
			"GET", zip_url, hdrs, nil, 120_000, true, context.temp_allocator,
			on_dl_progress, &pctx,
		)
		defer delete(zip_resp.body, context.temp_allocator)
		if !zok || zip_resp.status_code != 200 || !verify_zip_checksum(zip_resp.body, payload.sha256, payload.size) {
			sync.mutex_lock(&up.mu)
			up.phase = .Error
			delete(up.last_error, up.allocator)
			up.last_error = strings.clone("Update checksum or download failed", up.allocator)
			delete(up.status_text, up.allocator)
			up.status_text = strings.clone("Update checksum mismatch", up.allocator)
			up.worker_busy = false
			sync.mutex_unlock(&up.mu)
			updater_wake(up)
			return
		}

		sync.mutex_lock(&up.mu)
		up.download_received = payload.size
		up.download_total = payload.size
		delete(up.status_text, up.allocator)
		up.status_text = strings.clone("Extracting update...", up.allocator)
		sync.mutex_unlock(&up.mu)
		updater_wake(up)

		stamp := time.to_unix_nanoseconds(time.now())
		pid := u32(win.GetCurrentProcessId())
		stage_dir, _ := filepath.join({ddir, "updates", fmt.tprintf("stage-%d-%d", pid, stamp)}, context.temp_allocator)
		files_dir, _ := filepath.join({stage_dir, "files"}, context.temp_allocator)
		_ = os.make_directory_all(files_dir)

		cnt, eok := zip_extract_safe(zip_resp.body, files_dir)
		sync.mutex_lock(&up.mu)
		if !eok || cnt == 0 {
			_ = os.remove_all(stage_dir)
			up.phase = .Error
			delete(up.last_error, up.allocator)
			up.last_error = strings.clone("Failed to extract verified update archive", up.allocator)
			delete(up.status_text, up.allocator)
			up.status_text = strings.clone("ZIP extraction failed", up.allocator)
		} else {
			delete(up.staged_dir, up.allocator)
			up.staged_dir = strings.clone(stage_dir, up.allocator)
			up.phase = .Ready_To_Install
			delete(up.status_text, up.allocator)
			up.status_text = fmt.aprintf("Update v%s ready to install", payload.version, allocator = up.allocator)
		}
		up.worker_busy = false
		sync.mutex_unlock(&up.mu)
		updater_wake(up)
	})
	sync.mutex_lock(&u.mu)
	if t == nil {
		u.worker_busy = false
	} else {
		u.worker_thread = t
	}
	sync.mutex_unlock(&u.mu)
}

updater_launch_staged_install :: proc(u: ^Updater) -> bool {
	if u == nil { return false }
	sync.mutex_lock(&u.mu)
	sdir := strings.clone(u.staged_dir, context.temp_allocator)
	ready := u.phase == .Ready_To_Install && len(sdir) > 0
	sync.mutex_unlock(&u.mu)
	if !ready { return false }

	base, base_ok := config.exe_dir(context.temp_allocator)
	if !base_ok { return false }
	src_exe, _ := filepath.join({base, "P2PShare.exe"}, context.temp_allocator)
	helper_exe, _ := filepath.join({sdir, "installer.exe"}, context.temp_allocator)
	raw, err := os.read_entire_file(src_exe, context.temp_allocator)
	if err != nil { return false }
	if os.write_entire_file(helper_exe, raw) != nil { return false }

	pid_str := fmt.tprintf("%d", win.GetCurrentProcessId())
	cmd := fmt.tprintf(`"%s" --apply-p2pshare-update %s "%s"`, helper_exe, pid_str, base)
	wcmd := win.utf8_to_wstring(cmd, context.temp_allocator)

	si := win.STARTUPINFOW{cb = size_of(win.STARTUPINFOW)}
	pi := win.PROCESS_INFORMATION{}
	if !win.CreateProcessW(nil, wcmd, nil, nil, false, win.DETACHED_PROCESS, nil, nil, &si, &pi) {
		return false
	}
	win.CloseHandle(pi.hThread)
	win.CloseHandle(pi.hProcess)
	return true
}

apply_staged_update_cli :: proc(wait_pid: u32, target_dir: string) -> bool {
	if h := win.OpenProcess(win.SYNCHRONIZE, false, wait_pid); h != nil {
		_ = win.WaitForSingleObject(h, 30_000)
		win.CloseHandle(h)
	}
	base, ok := config.exe_dir(context.temp_allocator)
	if !ok { return false }
	files_dir, _ := filepath.join({base, "files"}, context.temp_allocator)

	copy_tree :: proc(src_root, dst_root: string) -> bool {
		infos, err := os.read_all_directory_by_path(src_root, context.temp_allocator)
		if err != nil { return false }
		_ = os.make_directory_all(dst_root)
		for info in infos {
			s, _ := filepath.join({src_root, info.name}, context.temp_allocator)
			d, _ := filepath.join({dst_root, info.name}, context.temp_allocator)
			if info.type == .Directory {
				if !copy_tree(s, d) { return false }
			} else {
				bytes, rerr := os.read_entire_file(s, context.temp_allocator)
				if rerr != nil { return false }
				for attempt := 0; attempt < 20; attempt += 1 {
					if os.write_entire_file(d, bytes) == nil { break }
					time.sleep(100 * time.Millisecond)
				}
			}
		}
		return true
	}

	if !copy_tree(files_dir, target_dir) { return false }
	if marker, merr := filepath.join({base, "installed"}, context.temp_allocator); merr == nil {
		empty: [0]u8
		_ = os.write_entire_file(marker, empty[:])
	}
	new_exe, _ := filepath.join({target_dir, "P2PShare.exe"}, context.temp_allocator)
	wcmd := win.utf8_to_wstring(fmt.tprintf(`"%s"`, new_exe), context.temp_allocator)
	if wcmd != nil {
		si := win.STARTUPINFOW{cb = size_of(win.STARTUPINFOW)}
		pi := win.PROCESS_INFORMATION{}
		if win.CreateProcessW(nil, wcmd, nil, nil, false, win.DETACHED_PROCESS, nil, nil, &si, &pi) {
			win.CloseHandle(pi.hThread)
			win.CloseHandle(pi.hProcess)
		}
	}
	return true
}

@(private)
remove_dir_if_empty :: proc(dir: string) {
	infos, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil { return }
	if len(infos) == 0 {
		_ = os.remove(dir)
	}
}

// Read legacy data/updates/last_check.txt timestamp (0 if absent/invalid).
load_legacy_update_check_time :: proc(data_dir: string) -> i64 {
	if len(data_dir) == 0 { return 0 }
	p, err := filepath.join({data_dir, "updates", "last_check.txt"}, context.temp_allocator)
	if err != nil || !os.exists(p) { return 0 }
	raw, rerr := os.read_entire_file(p, context.temp_allocator)
	if rerr != nil || len(raw) == 0 || len(raw) > 64 { return 0 }
	v, ok := strconv.parse_i64(strings.trim_space(string(raw)))
	if !ok || v < 0 { return 0 }
	return v
}

// Migrates older install layouts (codecs/ + root SDL3.dll/datachannel.dll) into app/
// BEFORE any delay-loaded or FFmpeg DLL is mapped into the process.
// Safe on failure: if a rename/move fails, older paths remain intact and fallback loaders still work.
migrate_runtime_dll_layout :: proc(base_dir: string) {
	if len(base_dir) == 0 { return }
	app_dir, aerr := filepath.join({base_dir, "app"}, context.temp_allocator)
	codecs_dir, cerr := filepath.join({base_dir, "codecs"}, context.temp_allocator)
	if aerr != nil || cerr != nil { return }

	if !os.is_directory(app_dir) && os.is_directory(codecs_dir) {
		_ = os.rename(codecs_dir, app_dir)
	} else if os.is_directory(app_dir) && os.is_directory(codecs_dir) {
		if infos, rerr := os.read_all_directory_by_path(codecs_dir, context.temp_allocator); rerr == nil {
			for info in infos {
				if info.type == .Directory { continue }
				src, serr := filepath.join({codecs_dir, info.name}, context.temp_allocator)
				dst, derr := filepath.join({app_dir, info.name}, context.temp_allocator)
				if serr != nil || derr != nil { continue }
				if !os.exists(dst) {
					_ = os.rename(src, dst)
				}
			}
		}
		if avc, ok_err := filepath.join({app_dir, "avcodec-63.dll"}, context.temp_allocator); ok_err == nil && os.exists(avc) {
			_ = os.remove_all(codecs_dir)
		}
	}

	if os.is_directory(app_dir) {
		for dll in ([?]string{"SDL3.dll", "datachannel.dll"}) {
			root_dll, rerr := filepath.join({base_dir, dll}, context.temp_allocator)
			app_dll, derr := filepath.join({app_dir, dll}, context.temp_allocator)
			if rerr != nil || derr != nil || !os.exists(root_dll) { continue }
			if os.exists(app_dll) {
				_ = os.remove(root_dll)
			} else {
				_ = os.rename(root_dll, app_dll)
			}
		}
	}
}

cleanup_legacy_rust_install :: proc(base_dir, data_dir: string, remove_old_themes: bool) {
	if len(base_dir) > 0 {
		if p, err := filepath.join({base_dir, "START-HERE.txt"}, context.temp_allocator); err == nil && os.exists(p) {
			_ = os.remove(p)
		}
		if egui_lic, err := filepath.join({base_dir, "licenses", "egui-directx11"}, context.temp_allocator); err == nil && os.is_directory(egui_lic) {
			_ = os.remove_all(egui_lic)
		}
		if lic_dir, err := filepath.join({base_dir, "licenses"}, context.temp_allocator); err == nil && os.is_directory(lic_dir) {
			remove_dir_if_empty(lic_dir)
		}
		// Remove legacy codecs/ and root runtime DLLs once app/ has replaced them.
		if app_dir, err := filepath.join({base_dir, "app"}, context.temp_allocator); err == nil && os.is_directory(app_dir) {
			if app_avc, aerr := filepath.join({app_dir, "avcodec-63.dll"}, context.temp_allocator); aerr == nil && os.exists(app_avc) {
				if old_codecs, cerr := filepath.join({base_dir, "codecs"}, context.temp_allocator); cerr == nil && os.is_directory(old_codecs) {
					_ = os.remove_all(old_codecs)
				}
			}
			for dll in ([?]string{"SDL3.dll", "datachannel.dll"}) {
				app_dll, derr := filepath.join({app_dir, dll}, context.temp_allocator)
				root_dll, rerr := filepath.join({base_dir, dll}, context.temp_allocator)
				if derr == nil && rerr == nil && os.exists(app_dll) && os.exists(root_dll) {
					_ = os.remove(root_dll)
				}
			}
		}
	}

	if len(data_dir) > 0 {
		legacy_dirs := [?]string{"legacy", "logs", "firewall"}
		for d in legacy_dirs {
			if p, err := filepath.join({data_dir, d}, context.temp_allocator); err == nil && os.is_directory(p) {
				_ = os.remove_all(p)
			}
		}

		legacy_files := [?]string{
			"firewall-preference.toml",
			"firewall-state.json",
			"hardware-capabilities.json",
			"identity.room.json",
			"identity.room.presence-clock",
			"P2PShare-previous.log",
			"validated-stream-profiles.json",
			"window-state.toml",
		}
		for f in legacy_files {
			if p, err := filepath.join({data_dir, f}, context.temp_allocator); err == nil && os.exists(p) && !os.is_directory(p) {
				_ = os.remove(p)
			}
		}

		if udir, err := filepath.join({data_dir, "updates"}, context.temp_allocator); err == nil && os.is_directory(udir) {
			if lc, lerr := filepath.join({udir, "last_check.txt"}, context.temp_allocator); lerr == nil && os.exists(lc) {
				_ = os.remove(lc)
			}
			if infos, rerr := os.read_all_directory_by_path(udir, context.temp_allocator); rerr == nil {
				for info in infos {
					if info.type != .Directory || !strings.has_prefix(info.name, "stage-") { continue }
					sdir, serr := filepath.join({udir, info.name}, context.temp_allocator)
					if serr != nil { continue }
					marker, merr := filepath.join({sdir, "installed"}, context.temp_allocator)
					if merr == nil && os.exists(marker) {
						_ = os.remove_all(sdir)
					}
				}
			}
			remove_dir_if_empty(udir)
		}
	}

	if remove_old_themes {
		theme_roots := [?]string{base_dir, data_dir}
		for root in theme_roots {
			if len(root) == 0 { continue }
			tdir, err := filepath.join({root, "themes"}, context.temp_allocator)
			if err != nil || !os.is_directory(tdir) { continue }
			if infos, rerr := os.read_all_directory_by_path(tdir, context.temp_allocator); rerr == nil {
				for info in infos {
					if info.type == .Directory { continue }
					if strings.has_suffix(strings.to_lower(info.name, context.temp_allocator), ".toml") {
						if tp, terr := filepath.join({tdir, info.name}, context.temp_allocator); terr == nil {
							_ = os.remove(tp)
						}
					}
				}
			}
			remove_dir_if_empty(tdir)
		}
	}
}
