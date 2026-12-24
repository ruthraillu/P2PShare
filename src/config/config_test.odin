package config

import "core:crypto/ed25519"
import "core:os"
import "core:path/filepath"
import "core:testing"

@(test)
test_config_roundtrip_and_league_upgrade :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	def := default_config()
	defer destroy_config(&def)
	testing.expect_value(t, len(def.share_groups), 1)
	testing.expect_value(t, def.share_groups[0].name, "League of Legends")
	testing.expect_value(t, len(def.share_groups[0].audio_processes), 1)
	testing.expect_value(t, def.share_groups[0].audio_processes[0], "RiotClientServices.exe")

	doc := serialize_toml(&def)
	defer delete(doc)

	round, upgraded, ok := parse_toml(doc)
	defer destroy_config(&round)
	testing.expect(t, ok, "roundtrip parse should succeed")
	testing.expect(t, !upgraded, "new doc already has audio_processes")
	testing.expect_value(t, round.config_version, CONFIG_VERSION_CURRENT)
	testing.expect_value(t, round.stream.codec, Codec.Avc)
	testing.expect_value(t, round.stream.bitrate_kbps, u32(8000))
	testing.expect_value(t, round.stream.fps, u32(60))
	testing.expect_value(t, round.audio.playback_buffer_ms, u32(30))
	testing.expect_value(t, round.share_groups[0].audio_processes[0], "RiotClientServices.exe")

	// Legacy League config without audio_processes upgrades automatically.
	legacy_toml := `
[[share_groups]]
name = "League of Legends"
processes = ["League of Legends.exe", "LeagueClientUx.exe"]
`
	leg, leg_up, leg_ok := parse_toml(legacy_toml)
	defer destroy_config(&leg)
	testing.expect(t, leg_ok, "legacy parse ok")
	testing.expect(t, leg_up, "legacy League group should auto-upgrade")
	testing.expect_value(t, len(leg.share_groups[0].audio_processes), 1)
	testing.expect_value(t, leg.share_groups[0].audio_processes[0], "RiotClientServices.exe")

	// Explicit empty audio_processes = [] must be respected.
	explicit_empty := `
config_version = 3
[[share_groups]]
name = "League of Legends"
processes = ["League of Legends.exe", "LeagueClientUx.exe"]
audio_processes = []
`
	emp, emp_up, emp_ok := parse_toml(explicit_empty)
	defer destroy_config(&emp)
	testing.expect(t, emp_ok, "explicit empty parse ok")
	testing.expect(t, !emp_up, "explicit empty must not auto-upgrade")
	testing.expect_value(t, len(emp.share_groups[0].audio_processes), 0)
}

@(test)
test_identity_persistence_and_signing :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tmp, _ := filepath.join({".build-test", "identity.key"}, context.temp_allocator)
	_ = os.remove(tmp)
	_ = os.remove(".build-test")
	defer {
		_ = os.remove(tmp)
		_ = os.remove(".build-test")
	}

	id1, ok1 := load_or_create_identity(tmp)
	defer identity_destroy(&id1)
	testing.expect(t, ok1, "first identity creation should succeed")
	testing.expect_value(t, len(id1.peer_id), 64)

	id2, ok2 := load_or_create_identity(tmp)
	defer identity_destroy(&id2)
	testing.expect(t, ok2, "reload identity should succeed")
	testing.expect_value(t, id1.peer_id, id2.peer_id)

	msg := transmute([]u8)string("P2PShare test payload")
	sig: [ed25519.SIGNATURE_SIZE]u8
	ed25519.sign(&id1.priv_key, msg, sig[:])

	pub: ed25519.Public_Key
	testing.expect(t, ed25519.public_key_set_bytes(&pub, id2.pub_bytes[:]), "public key decode ok")
	testing.expect(t, ed25519.verify(&pub, msg, sig[:]), "ed25519 signature must verify")
}

@(test)
test_config_example_toml :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	raw, err := os.read_entire_file("config.example.toml", context.temp_allocator)
	testing.expect(t, err == nil, "config.example.toml should be readable")
	if err != nil { return }
	cfg, upgraded, ok := parse_toml(string(raw))
	defer destroy_config(&cfg)
	testing.expect(t, ok, "config.example.toml should parse cleanly")
	testing.expect(t, !upgraded, "config without [[share_groups]] should not trigger share_groups upgrade")
	testing.expect_value(t, cfg.config_version, CONFIG_VERSION_CURRENT)
	testing.expect_value(t, cfg.stream.codec, Codec.Avc)
	testing.expect_value(t, cfg.stream.bitrate_kbps, u32(8000))
	testing.expect_value(t, cfg.stream.width, u32(1920))
	testing.expect_value(t, cfg.stream.height, u32(1080))
	testing.expect_value(t, cfg.stream.fps, u32(60))
	testing.expect_value(t, cfg.audio.playback_buffer_ms, u32(30))
	testing.expect_value(t, len(cfg.audio_exclusions.processes), 2)
}

@(test)
test_window_config_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	def := default_config()
	defer destroy_config(&def)
	testing.expect_value(t, def.window.width, i32(1200))
	testing.expect_value(t, def.window.height, i32(760))
	testing.expect_value(t, def.window.has_position, false)
	testing.expect_value(t, def.window.maximized, false)
	testing.expect_value(t, def.window.rail_mode, Rail_Mode.Expanded)
	testing.expect_value(t, def.window.rail_width, i32(202))
	testing.expect_value(t, def.audio_exclusions.enabled, true)

	def.window.width = 1440
	def.window.height = 900
	def.window.x = -1920
	def.window.y = 40
	def.window.has_position = true
	def.window.maximized = true
	def.window.rail_mode = .Icon
	def.window.rail_width = 260

	doc := serialize_toml(&def)
	defer delete(doc)

	parsed, upgraded, ok := parse_toml(doc)
	defer destroy_config(&parsed)
	testing.expect(t, ok, "window config roundtrip parse should succeed")
	testing.expect(t, !upgraded, "no legacy upgrade expected")
	testing.expect_value(t, parsed.window.width, i32(1440))
	testing.expect_value(t, parsed.window.height, i32(900))
	testing.expect_value(t, parsed.window.x, i32(-1920))
	testing.expect_value(t, parsed.window.y, i32(40))
	testing.expect_value(t, parsed.window.has_position, true)
	testing.expect_value(t, parsed.window.maximized, true)
	testing.expect_value(t, parsed.window.rail_mode, Rail_Mode.Icon)
	testing.expect_value(t, parsed.window.rail_width, i32(260))
}

@(test)
test_legacy_rust_config_migration :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	rust_toml := `
language = "en"
username = "OldRustUser"
avatar = "data/profile/avatar.jpg"
signaling_url = "wss://example.com/signal"
room_name = "My Room"
profile_setup_complete = true

[stream]
codec = "avc"
bitrate_kbps = 8000
fps = 30
width = 1920
height = 1080

[theme]
background = "#15161C"
sidebar = "#1C1E27"
surface = "#252833"
hover = "#323644"
border = "#373C4C"
text = "#F3F4FA"
muted = "#AFB5C7"
accent = "#959AFF"
accent_text = "#15162C"
success = "#65D9A7"
danger = "#FF97A4"
video = "#101117"
`
	cfg, upgraded, migrated, ok := parse_toml_ex(rust_toml)
	defer destroy_config(&cfg)
	testing.expect(t, ok, "legacy rust config should parse")
	testing.expect(t, upgraded, "legacy rust config should report upgraded")
	testing.expect(t, migrated, "legacy rust config should report migrated_legacy")
	testing.expect_value(t, cfg.config_version, CONFIG_VERSION_CURRENT)
	testing.expect_value(t, cfg.username, "OldRustUser")
	testing.expect_value(t, cfg.room_name, "My Room")
	testing.expect_value(t, cfg.signaling_url, "wss://example.com/signal")
	testing.expect_value(t, cfg.avatar, "data/profile/avatar.jpg")
	testing.expect_value(t, cfg.theme.background, "#0D0D0F")
	testing.expect_value(t, cfg.theme.accent, "#8A8A8A")
	testing.expect_value(t, cfg.theme.corner_style, "square")
	testing.expect_value(t, cfg.theme.semantic_outline, true)
	testing.expect_value(t, cfg.theme.active_theme, "")
}

@(test)
test_stream_presets_and_encoder_tuning_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	cfg := default_config()
	defer destroy_config(&cfg)

	cfg.stream.width = 0
	cfg.stream.height = 0
	cfg.stream.bitrate_kbps = 12000
	cfg.stream.nvenc_preset = 3
	cfg.stream.nvenc_rc = 1
	cfg.stream.nvenc_aq = true
	cfg.stream.amf_quality = 2
	cfg.stream.amf_rc = 1
	cfg.stream.amf_preanalysis = true
	cfg.stream.sw_preset = 0
	append(&cfg.stream_presets, capture_stream_preset("4K Crisp", cfg.stream))
	cfg.stream_presets[len(cfg.stream_presets) - 1].width = 3840
	cfg.stream_presets[len(cfg.stream_presets) - 1].height = 2160
	cfg.last_update_check = 1798000123
	delete(cfg.firewall.executable)
	cfg.firewall.executable = "C:\\Portable\\P2PShare\\P2PShare.exe"
	cfg.firewall.dismissed = true

	doc := serialize_toml(&cfg)
	defer delete(doc)

	parsed, _, ok := parse_toml(doc)
	defer destroy_config(&parsed)
	testing.expect(t, ok, "presets roundtrip parse should succeed")
	testing.expect_value(t, parsed.stream.width, u32(0))
	testing.expect_value(t, parsed.stream.height, u32(0))
	testing.expect_value(t, parsed.stream.nvenc_preset, 3)
	testing.expect_value(t, parsed.stream.nvenc_aq, true)
	testing.expect_value(t, parsed.stream.amf_rc, 1)
	testing.expect_value(t, len(parsed.stream_presets), 5)
	testing.expect_value(t, parsed.stream_presets[3].name, "Text & Browser")
	testing.expect_value(t, parsed.stream_presets[3].nvenc_aq, true)
	testing.expect_value(t, parsed.stream_presets[4].name, "4K Crisp")
	testing.expect_value(t, parsed.stream_presets[4].height, u32(2160))
	testing.expect_value(t, parsed.last_update_check, i64(1798000123))
	testing.expect_value(t, parsed.firewall.executable, "C:\\Portable\\P2PShare\\P2PShare.exe")
	testing.expect_value(t, parsed.firewall.dismissed, true)
	cfg.firewall.executable = "" // literal above not heap-allocated
}

@(test)
test_v2_to_v3_bitrate_migration :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	v2_doc := `
config_version = 2
[stream]
bitrate_kbps = 7795
[theme]
background = "#111111"
`
	cfg, upgraded, migrated_legacy, ok := parse_toml_ex(v2_doc)
	defer destroy_config(&cfg)
	testing.expect(t, ok, "v2 parse ok")
	testing.expect(t, upgraded, "v2 config upgrades to v3")
	testing.expect(t, !migrated_legacy, "v2 config must not trigger v1 legacy theme reset")
	testing.expect_value(t, cfg.config_version, CONFIG_VERSION_CURRENT)
	testing.expect_value(t, cfg.stream.bitrate_kbps, u32(8000))
	testing.expect_value(t, cfg.theme.background, "#111111")
}
