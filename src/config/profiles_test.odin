package config

import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_peer_volumes_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	dir, err := os.make_directory_temp("", "p2pshare_vol_test", context.temp_allocator)
	testing.expect(t, err == nil, "temp dir")
	defer os.remove_all(dir)

	path := peer_volumes_path_for_data(dir, context.temp_allocator)
	src := make(map[string]Saved_Peer_Volume, 4, context.temp_allocator)
	src["peer_a"] = Saved_Peer_Volume{volume = 46.0, muted = false}
	src["peer_b"] = Saved_Peer_Volume{volume = 135.0, muted = true}
	testing.expect(t, save_peer_volumes(path, src), "save volumes")

	dst := make(map[string]Saved_Peer_Volume, 4)
	defer {
		for k in dst { delete(k) }
		delete(dst)
	}
	load_peer_volumes(path, &dst)
	testing.expect_value(t, len(dst), 2)
	testing.expect_value(t, dst["peer_a"].volume, f32(46.0))
	testing.expect_value(t, dst["peer_a"].muted, false)
	testing.expect_value(t, dst["peer_b"].volume, f32(135.0))
	testing.expect_value(t, dst["peer_b"].muted, true)
}

@(test)
test_nickname_validation_and_persistence :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	_, empty_ok := validate_nickname("   ")
	testing.expect(t, !empty_ok, "empty nickname must fail")

	_, ctrl_ok := validate_nickname("bad\nnick")
	testing.expect(t, !ctrl_ok, "control chars must fail")

	_, long_ok := validate_nickname("123456789012345678901234567890123")
	testing.expect(t, !long_ok, "33-rune nickname must fail")

	valid_utf8, utf8_ok := validate_nickname("  Joãozinho  ")
	testing.expect(t, utf8_ok, "valid UTF-8 nickname should pass")
	testing.expect_value(t, valid_utf8, "Joãozinho")

	root := ".build-test-profiles"
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)

	peer_a := "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF"
	peer_b := "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
	testing.expect(t, write_nickname(root, peer_a, "Guga"), "write valid nickname")
	testing.expect(t, write_nickname(root, peer_b, "Biel"), "write second nickname")
	testing.expect(t, !write_nickname(root, "invalid-id", "Nope"), "reject invalid peer id")

	read_a, read_ok := read_nickname(root, "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
	defer delete(read_a)
	testing.expect(t, read_ok, "case-insensitive peer lookup must succeed")
	testing.expect_value(t, read_a, "Guga")

	loaded := make(map[string]string)
	defer {
		for k, v in loaded {
			delete(k)
			delete(v)
		}
		delete(loaded)
	}
	load_all_nicknames(root, &loaded)
	testing.expect_value(t, len(loaded), 2)

	testing.expect(t, write_nickname(root, peer_a, ""), "empty string removes nickname")
	missing_a, missing_ok := read_nickname(root, peer_a)
	defer delete(missing_a)
	testing.expect(t, !missing_ok, "removed nickname must no longer exist")
}

@(test)
test_profile_history_observe_and_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	root := ".build-test-history"
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)

	hpath := profile_history_path_for_data(root)
	defer delete(hpath)

	h := profile_history_load(hpath)
	defer profile_history_destroy(&h)

	peer := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	testing.expect(t, profile_history_observe(&h, peer, "Alpha"), "first observation marks dirty")
	testing.expect(t, !profile_history_observe(&h, peer, "Alpha"), "duplicate latest name does not change")
	testing.expect(t, profile_history_observe(&h, peer, "Beta"), "new name promotes to index 0")
	testing.expect(t, profile_history_observe(&h, peer, "Alpha"), "re-observed old name moves back to index 0")
	testing.expect(t, h.dirty, "history must be marked dirty")

	prev := profile_history_previous_names(&h, peer, "Alpha")
	testing.expect_value(t, len(prev), 1)
	testing.expect_value(t, prev[0], "Beta")

	testing.expect(t, profile_history_save(&h, hpath), "history JSON save should succeed")
	testing.expect(t, !h.dirty, "dirty flag clears after save")

	h2 := profile_history_load(hpath)
	defer profile_history_destroy(&h2)
	testing.expect_value(t, len(h2.users), 1)
	testing.expect_value(t, len(h2.users[0].names), 2)
	testing.expect_value(t, h2.users[0].names[0], "Alpha")
	testing.expect_value(t, h2.users[0].names[1], "Beta")

	// Preserve avatars array if present in Rust-created v2 JSON.
	rust_json := strings.concatenate({
		`{"version":2,"users":[{"id":"`, peer, `","names":["Beta","Alpha"],"avatars":["bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]}]}`,
	}, context.temp_allocator)
	_ = os.write_entire_file(hpath, transmute([]u8)rust_json)
	h3 := profile_history_load(hpath)
	defer profile_history_destroy(&h3)
	testing.expect_value(t, len(h3.users), 1)
	testing.expect_value(t, len(h3.users[0].avatars), 1)
	testing.expect(t, profile_history_observe(&h3, peer, "Gamma"), "observe after load preserves avatars")
	testing.expect(t, profile_history_save(&h3, hpath), "resave succeeds")

	h4 := profile_history_load(hpath)
	defer profile_history_destroy(&h4)
	testing.expect_value(t, len(h4.users[0].names), 3)
	testing.expect_value(t, len(h4.users[0].avatars), 1)
}
