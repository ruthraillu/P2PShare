package ops

import "core:c"
import "core:crypto/ed25519"
import "core:crypto/sha2"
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
	testing.expect(t, !validate_remote_upload_url("http://abc-123.trycloudflare.com/diagnostics"), "must reject plain http")
	testing.expect(t, !validate_remote_upload_url("https://evil.com/diagnostics"), "must reject non-tunnel host")
	testing.expect(t, !validate_remote_upload_url("https://trycloudflare.com.evil.com/diagnostics"), "must reject suffix spoofing")
	testing.expect(t, !validate_remote_upload_url(scheme + lhr_dom + ".evil.com/upload"), "must reject lhr.life suffix spoofing")
	testing.expect(t, !validate_remote_upload_url(scheme + "admin." + lhr_dom + "/upload"), "must reject admin.lhr.life")
	testing.expect(t, !validate_remote_upload_url(scheme + "a.b.c." + lhr_dom + "/upload"), "must reject deep lhr.life subdomains")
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
