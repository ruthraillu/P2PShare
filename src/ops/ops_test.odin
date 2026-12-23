package ops

import "core:c"
import "core:crypto/ed25519"
import "core:crypto/sha2"
import "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(test)
test_lz4_frame_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	sample := `{"ts_ns":1,"event":"session_join","detail":"grupo"}` + "\n" +
		`{"ts_ns":2,"event":"wgc_open","detail":"League of Legends.exe"}` + "\n"
	comp, cok := lz4_compress_frame(transmute([]u8)sample)
	testing.expect(t, cok, "lz4 frame compression should succeed")
	defer delete(comp)

	// LZ4 Frame magic bytes little-endian 0x184D2204 -> 04 22 4D 18
	testing.expect(t, len(comp) >= 4 && comp[0] == 0x04 && comp[1] == 0x22 && comp[2] == 0x4D && comp[3] == 0x18,
		"lz4 output must start with standard LZ4 Frame magic bytes")

	decomp, dok := lz4_decompress_frame(comp)
	testing.expect(t, dok, "lz4 frame decompression should succeed")
	defer delete(decomp)

	testing.expect_value(t, string(decomp), sample)
}

@(test)
test_validate_remote_upload_url :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, validate_remote_upload_url("https://abc-123.trycloudflare.com/diagnostics"), "valid trycloudflare https URL")
	scheme :: "https://"
	lhr_dom :: "lhr.life"
	testing.expect(t, validate_remote_upload_url(scheme + "7d097548bfc5c6." + lhr_dom + "/upload"), "valid lhr.life https URL")
	testing.expect(t, validate_remote_upload_url(scheme + "7d097548bfc5c6.app." + lhr_dom + "/upload"), "valid app.lhr.life https URL")
	wd_dom :: "workers.dev"
	testing.expect(t, validate_remote_upload_url(scheme + "p2pshare-signaling.p2pshare-aucs." + wd_dom + "/diagnostics/pull/abc123def456"), "valid workers.dev https URL")
	testing.expect(t, !validate_remote_upload_url("http://abc-123.trycloudflare.com/diagnostics"), "must reject plain http")
	testing.expect(t, !validate_remote_upload_url("https://evil.com/diagnostics"), "must reject non-tunnel host")
	testing.expect(t, !validate_remote_upload_url("https://trycloudflare.com.evil.com/diagnostics"), "must reject suffix spoofing")
	testing.expect(t, !validate_remote_upload_url(scheme + lhr_dom + ".evil.com/upload"), "must reject lhr.life suffix spoofing")
	testing.expect(t, !validate_remote_upload_url(scheme + "admin." + lhr_dom + "/upload"), "must reject admin.lhr.life")
	testing.expect(t, !validate_remote_upload_url(scheme + "a.b.c." + lhr_dom + "/upload"), "must reject deep lhr.life subdomains")
	testing.expect(t, !validate_remote_upload_url(scheme + "onlyone." + wd_dom + "/diagnostics/pull/abc123"), "must reject single-label workers.dev")
	testing.expect(t, !validate_remote_upload_url(scheme + "a.b.c." + wd_dom + "/diagnostics/pull/abc123"), "must reject deep workers.dev subdomains")
	testing.expect(t, !validate_remote_upload_url(scheme + wd_dom + ".evil.com/upload"), "must reject workers.dev suffix spoofing")
	testing.expect(t, !validate_remote_upload_url("https://.trycloudflare.com/diagnostics"), "must reject empty subdomain")
}

@(test)
test_updater_semver_ed25519_and_zip_slip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	v14, ok1 := parse_stable_version("0.14.0")
	v13, ok2 := parse_stable_version("0.13.8")
	_, ok_pre := parse_stable_version("0.14.0-rc1")
	testing.expect(t, ok1 && ok2 && !ok_pre, "stable semver parsing")
	testing.expect(t, semver_gt(v14, v13) && !semver_gt(v13, v14), "semver comparison")

	// Sign a test manifest with ephemeral Ed25519 keypair and verify exact v2 message format.
	priv: ed25519.Private_Key
	testing.expect(t, ed25519.private_key_generate(&priv), "generate ed25519 test key")
	defer ed25519.private_key_clear(&priv)

	pub_bytes: [32]u8
	ed25519.private_key_public_bytes(&priv, pub_bytes[:])
	hex_digits := "0123456789abcdef"
	pub_hex_buf: [64]u8
	for b, i in pub_bytes {
		pub_hex_buf[i*2+0] = hex_digits[b >> 4]
		pub_hex_buf[i*2+1] = hex_digits[b & 0xf]
	}

	zip_writer: Mz_Zip_Archive
	testing.expect(t, mz_zip_writer_init_heap(&zip_writer, 0, 0) != 0, "init miniz heap writer")
	hello := "p2pshare test binary bytes"
	name_c := strings.clone_to_cstring("sub/hello.txt", context.temp_allocator)
	testing.expect(t, mz_zip_writer_add_mem(&zip_writer, name_c, raw_data(hello), c.size_t(len(hello)), MZ_DEFAULT_COMPRESSION) != 0, "add mem entry")
	zip_ptr: rawptr
	zip_sz: c.size_t
	testing.expect(t, mz_zip_writer_finalize_heap_archive(&zip_writer, &zip_ptr, &zip_sz) != 0, "finalize heap zip")
	_ = mz_zip_writer_end(&zip_writer)
	defer if zip_ptr != nil { mz_free(zip_ptr) }

	zip_bytes := ([^]u8)(zip_ptr)[:int(zip_sz)]
	sha_ctx: sha2.Context_256
	sha_raw: [32]u8
	sha2.init_256(&sha_ctx)
	sha2.update(&sha_ctx, zip_bytes)
	sha2.final(&sha_ctx, sha_raw[:])
	sha_hex_buf: [64]u8
	for b, i in sha_raw {
		sha_hex_buf[i*2+0] = hex_digits[b >> 4]
		sha_hex_buf[i*2+1] = hex_digits[b & 0xf]
	}

	payload := Update_Payload{
		version = "0.14.1",
		size    = u64(len(zip_bytes)),
		sha256  = string(sha_hex_buf[:]),
	}
	msg := signed_update_message(payload, context.temp_allocator)
	sig: [64]u8
	ed25519.sign(&priv, transmute([]u8)msg, sig[:])

	testing.expect(t, verify_update_payload_signature(payload, sig[:], string(pub_hex_buf[:])), "valid update signature must pass")
	testing.expect(t, verify_zip_checksum(zip_bytes, payload.sha256, payload.size), "zip checksum must match")

	payload_tampered := payload
	payload_tampered.size += 1
	testing.expect(t, !verify_update_payload_signature(payload_tampered, sig[:], string(pub_hex_buf[:])), "tampered size must fail signature check")

	// Extract safe zip to temporary dir and verify output.
	tmp_base, _ := os.temp_dir(context.temp_allocator)
	tmp_dir, _ := filepath.join({tmp_base, "p2pshare_ops_zip_test"}, context.temp_allocator)
	_ = os.remove_all(tmp_dir)
	defer _ = os.remove_all(tmp_dir)

	count, eok := zip_extract_safe(zip_bytes, tmp_dir)
	testing.expect(t, eok && count == 1, "safe zip extraction should extract 1 file")
	extracted_path, _ := filepath.join({tmp_dir, "sub", "hello.txt"}, context.temp_allocator)
	got_raw, rerr := os.read_entire_file(extracted_path, context.temp_allocator)
	testing.expect(t, rerr == nil && string(got_raw) == hello, "extracted contents must match")

	testing.expect(t, !is_safe_archive_rel_path("../evil.exe"), "zip-slip parent traversal must fail")
	testing.expect(t, !is_safe_archive_rel_path("/abs.exe"), "absolute path must fail")
	testing.expect(t, !is_safe_archive_rel_path("C:drive.exe"), "drive-relative path must fail")
}

@(test)
test_github_release_manifest_parsing :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	digest := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	valid_json := strings.concatenate({
		`{"tag_name":"v0.15.0","draft":false,"prerelease":false,"body":"notes","assets":[`,
		`{"name":"P2PShare-Windows-x64.zip","size":123456,"state":"uploaded","digest":"sha256:`, digest, `"},`,
		`{"name":"P2PShare-Windows-x64.zip.sig","size":64,"state":"uploaded"}]}`,
	}, context.temp_allocator)

	p, ok := parse_github_release_fallback(transmute([]u8)valid_json, context.temp_allocator)
	testing.expect(t, ok, "valid github-release manifest should parse")
	testing.expect_value(t, p.version, "0.15.0")
	testing.expect_value(t, p.size, u64(123456))
	testing.expect_value(t, p.sha256, digest)

	missing_sig := strings.concatenate({
		`{"tag_name":"v0.15.0","draft":false,"prerelease":false,"assets":[`,
		`{"name":"P2PShare-Windows-x64.zip","size":123456,"digest":"sha256:`, digest, `"}]}`,
	}, context.temp_allocator)
	_, ok_nosig := parse_github_release_fallback(transmute([]u8)missing_sig, context.temp_allocator)
	testing.expect(t, !ok_nosig, "manifest without 64-byte sig must be rejected")

	bad_sig_sz := strings.concatenate({
		`{"tag_name":"v0.15.0","draft":false,"prerelease":false,"assets":[`,
		`{"name":"P2PShare-Windows-x64.zip","size":123456,"digest":"sha256:`, digest, `"},`,
		`{"name":"P2PShare-Windows-x64.zip.sig","size":32}]}`,
	}, context.temp_allocator)
	_, ok_badsig := parse_github_release_fallback(transmute([]u8)bad_sig_sz, context.temp_allocator)
	testing.expect(t, !ok_badsig, "manifest with wrong sig size must be rejected")
}

@(test)
test_cleanup_legacy_rust_install :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_base, _ := os.temp_dir(context.temp_allocator)
	root, _ := filepath.join({tmp_base, "p2pshare_legacy_cleanup_test"}, context.temp_allocator)
	data_dir, _ := filepath.join({root, "data"}, context.temp_allocator)
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)

	make_file :: proc(parts: []string) {
		p, _ := filepath.join(parts, context.temp_allocator)
		_ = os.make_directory_all(filepath.dir(p))
		data := "x"
		_ = os.write_entire_file(p, transmute([]u8)data)
	}

	// Deprecated items that must be removed.
	make_file({root, "START-HERE.txt"})
	make_file({root, "licenses", "egui-directx11", "LICENSE-MIT"})
	make_file({data_dir, "legacy", "old.bin"})
	make_file({data_dir, "logs", "app.log"})
	make_file({data_dir, "firewall", "state.json"})
	make_file({data_dir, "firewall-preference.toml"})
	make_file({data_dir, "firewall-state.json"})
	make_file({data_dir, "hardware-capabilities.json"})
	make_file({data_dir, "identity.room.json"})
	make_file({data_dir, "identity.room.presence-clock"})
	make_file({data_dir, "P2PShare-previous.log"})
	make_file({data_dir, "validated-stream-profiles.json"})
	make_file({data_dir, "window-state.toml"})
	make_file({data_dir, "updates", "stage-42-999", "installed"})
	make_file({data_dir, "updates", "last_check.txt"})
	make_file({root, "themes", "OldTheme.toml"})
	make_file({root, "codecs", "avcodec-63.dll"})
	make_file({root, "SDL3.dll"})

	// Preserved items that must survive.
	make_file({root, "config.toml"})
	make_file({data_dir, "identity.key"})
	make_file({data_dir, "identity.cloudflare-room.json"})
	make_file({data_dir, "profile", "avatar.jpg"})
	make_file({data_dir, "diagnostics", "run.jsonl"})
	make_file({data_dir, "updates", "managed.json"})
	make_file({data_dir, "assets", "Inter-Regular.ttf"})
	make_file({root, "app", "avcodec-63.dll"})
	make_file({root, "app", "SDL3.dll"})

	cleanup_legacy_rust_install(root, data_dir, true)

	check_gone := [?][]string{
		{root, "START-HERE.txt"},
		{root, "licenses", "egui-directx11"},
		{root, "licenses"},
		{data_dir, "legacy"},
		{data_dir, "logs"},
		{data_dir, "firewall"},
		{data_dir, "firewall-preference.toml"},
		{data_dir, "firewall-state.json"},
		{data_dir, "hardware-capabilities.json"},
		{data_dir, "identity.room.json"},
		{data_dir, "identity.room.presence-clock"},
		{data_dir, "P2PShare-previous.log"},
		{data_dir, "validated-stream-profiles.json"},
		{data_dir, "window-state.toml"},
		{data_dir, "updates", "stage-42-999"},
		{data_dir, "updates", "last_check.txt"},
		{root, "themes", "OldTheme.toml"},
		{root, "themes"},
		{root, "codecs"},
		{root, "SDL3.dll"},
	}
	for parts in check_gone {
		p, _ := filepath.join(parts, context.temp_allocator)
		testing.expect(t, !os.exists(p), p)
	}

	check_kept := [?][]string{
		{root, "config.toml"},
		{data_dir, "identity.key"},
		{data_dir, "identity.cloudflare-room.json"},
		{data_dir, "profile", "avatar.jpg"},
		{data_dir, "diagnostics", "run.jsonl"},
		{data_dir, "updates", "managed.json"},
		{data_dir, "assets", "Inter-Regular.ttf"},
		{root, "app", "avcodec-63.dll"},
		{root, "app", "SDL3.dll"},
	}
	for parts in check_kept {
		p, _ := filepath.join(parts, context.temp_allocator)
		testing.expect(t, os.exists(p), p)
	}
}

@(test)
test_migrate_runtime_dll_layout_and_legacy_update_check :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_base, _ := os.temp_dir(context.temp_allocator)
	root, _ := filepath.join({tmp_base, "p2pshare_layout_migrate_test"}, context.temp_allocator)
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)

	make_file :: proc(parts: []string, content: string = "x") {
		p, _ := filepath.join(parts, context.temp_allocator)
		_ = os.make_directory_all(filepath.dir(p))
		_ = os.write_entire_file(p, transmute([]u8)content)
	}

	// Case 1: Older install with codecs/ + root SDL3.dll & datachannel.dll (no app/ yet).
	make_file({root, "codecs", "avcodec-63.dll"}, "avc")
	make_file({root, "codecs", "avutil-61.dll"}, "avu")
	make_file({root, "SDL3.dll"}, "sdl")
	make_file({root, "datachannel.dll"}, "dc")
	make_file({root, "data", "updates", "last_check.txt"}, "1798000555\n")

	data_dir, _ := filepath.join({root, "data"}, context.temp_allocator)
	testing.expect_value(t, load_legacy_update_check_time(data_dir), i64(1798000555))

	migrate_runtime_dll_layout(root)

	p_codecs, _ := filepath.join({root, "codecs"}, context.temp_allocator)
	p_root_sdl, _ := filepath.join({root, "SDL3.dll"}, context.temp_allocator)
	p_root_dc, _ := filepath.join({root, "datachannel.dll"}, context.temp_allocator)
	p_app_avc, _ := filepath.join({root, "app", "avcodec-63.dll"}, context.temp_allocator)
	p_app_sdl, _ := filepath.join({root, "app", "SDL3.dll"}, context.temp_allocator)
	p_app_dc, _ := filepath.join({root, "app", "datachannel.dll"}, context.temp_allocator)

	testing.expect(t, !os.exists(p_codecs), "codecs/ renamed to app/")
	testing.expect(t, !os.exists(p_root_sdl), "root SDL3.dll moved to app/")
	testing.expect(t, !os.exists(p_root_dc), "root datachannel.dll moved to app/")
	testing.expect(t, os.exists(p_app_avc), "app/avcodec-63.dll exists")
	testing.expect(t, os.exists(p_app_sdl), "app/SDL3.dll exists")
	testing.expect(t, os.exists(p_app_dc), "app/datachannel.dll exists")

	// Case 2: Both app/ and leftover codecs/ + stale root SDL3.dll (after auto-update from v0.15.5).
	make_file({root, "codecs", "avcodec-63.dll"}, "old_avc")
	make_file({root, "codecs", "extra_notice.txt"}, "note")
	make_file({root, "SDL3.dll"}, "old_sdl")
	migrate_runtime_dll_layout(root)
	testing.expect(t, !os.exists(p_codecs), "leftover codecs/ removed")
	testing.expect(t, !os.exists(p_root_sdl), "stale root SDL3.dll removed")
	p_extra, _ := filepath.join({root, "app", "extra_notice.txt"}, context.temp_allocator)
	testing.expect(t, os.exists(p_extra), "missing file from codecs/ preserved into app/")
}

@(test)
test_firewall_helpers_and_preference_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_base, _ := os.temp_dir(context.temp_allocator)
	data_dir, _ := filepath.join({tmp_base, "p2pshare_fw_pref_test"}, context.temp_allocator)
	_ = os.remove_all(data_dir)
	defer _ = os.remove_all(data_dir)

	exe := `C:\Portable\P2PShare\P2PShare.exe`
	verbatim := `\\?\C:\Portable\P2PShare\P2PShare.exe`

	r1 := firewall_rule_name_for_exe(exe, context.temp_allocator)
	r2 := firewall_rule_name_for_exe(verbatim, context.temp_allocator)
	testing.expect(t, strings.has_prefix(r1, "P2PShare-UDP-v1-"), "rule name prefix")
	testing.expect_value(t, len(r1), 16 + 24)
	testing.expect_value(t, r1, r2)

	testing.expect(t, is_firewall_access_denied("Acesso negado ao ActiveStore"), "pt-BR access denied")
	testing.expect(t, is_firewall_access_denied("Access is denied (0x80070005)"), "en-US access denied")
	testing.expect(t, !is_firewall_access_denied("Windows Firewall setup was canceled"), "cancel is not access denied")

	testing.expect(t, firewall_pref_matches(verbatim, true, exe), "config pref matches normalized path")
	testing.expect(t, !firewall_pref_matches(verbatim, false, exe), "config pref requires dismissed=true")
	testing.expect(t, !firewall_pref_matches(verbatim, true, `D:\Other\P2PShare.exe`), "config pref rejects different exe")

	testing.expect(t, !load_firewall_dismissed(data_dir, exe), "initially not dismissed")
	save_firewall_dismissed(data_dir, verbatim, true)
	testing.expect(t, load_firewall_dismissed(data_dir, exe), "saved preference matches normalized path")
	testing.expect(t, !load_firewall_dismissed(data_dir, `D:\Other\P2PShare.exe`), "different exe path does not match")

	save_firewall_dismissed(data_dir, exe, false)
	testing.expect(t, !load_firewall_dismissed(data_dir, exe), "cleared preference")
}

@(test)
test_diag_log_event_escapes_json_control_and_slashes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp_base, _ := os.temp_dir(context.temp_allocator)
	data_dir, _ := filepath.join({tmp_base, "p2pshare_diag_escape_test"}, context.temp_allocator)
	_ = os.remove_all(data_dir)
	defer _ = os.remove_all(data_dir)

	dl: Diag_Logger
	diag_logger_init(&dl, data_dir, true)
	defer diag_logger_destroy(&dl)

	raw_detail := "path=C:\\Program Files\\P2PShare \"quoted\"\r\nline2\tend"
	diag_log_event(&dl, "libdatachannel", raw_detail)

	raw, rerr := os.read_entire_file(dl.log_path, context.temp_allocator)
	testing.expect(t, rerr == nil && len(raw) > 0, "run.jsonl written")
	lines := strings.split(strings.trim_space(string(raw)), "\n", context.temp_allocator)
	testing.expect_value(t, len(lines), 1)

	Entry :: struct {
		event:  string `json:"event"`,
		detail: string `json:"detail"`,
	}
	parsed: Entry
	uerr := json.unmarshal(transmute([]u8)lines[0], &parsed, .JSON, context.temp_allocator)
	testing.expect(t, uerr == nil, "escaped JSONL line must parse cleanly")
	testing.expect_value(t, parsed.detail, raw_detail)
}
