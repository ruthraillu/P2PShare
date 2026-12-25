package main

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"
import sdl3 "vendor:sdl3"
import stbi "vendor:stb/image"
import ui "customui:ui"
import clay "customui:ui/clay"
import "app"
import "config"
import net "net"
import "ops"
import "platform"

VIDEO_BG_COLOR :: [4]f32{13.0 / 255.0, 13.0 / 255.0, 15.0 / 255.0, 1.0}

hex_u32_to_str :: proc(c: u32, allocator := context.allocator) -> string {
	return fmt.aprintf("#%06X", c & 0xFFFFFF, allocator = allocator)
}

parse_hex_color :: proc(s: string, fallback: u32) -> u32 {
	t := strings.trim_prefix(strings.trim_space(s), "#")
	if len(t) != 6 { return fallback }
	val, ok := strconv.parse_u64(t, 16)
	if !ok { return fallback }
	return u32(val) & 0xFFFFFF
}

current_theme_seed :: proc(app_s: ^App_State) -> ui.UI_Theme_Seed {
	return ui.UI_Theme_Seed{
		base_hex   = app_s.theme_base_hex,
		accent_hex = app_s.theme_accent_hex,
		contrast   = app_s.theme_contrast,
	}
}

truncate_runes :: proc(s: string, max_chars: int, allocator := context.temp_allocator) -> string {
	if max_chars <= 3 || utf8.rune_count_in_string(s) <= max_chars {
		return s
	}
	b := strings.builder_make(0, len(s), allocator)
	cnt := 0
	for r in s {
		if cnt >= max_chars - 3 { break }
		strings.write_rune(&b, r)
		cnt += 1
	}
	strings.write_string(&b, "...")
	return strings.to_string(b)
}

truncate_to_width :: proc(
	ctx: ^ui.Context,
	s: string,
	max_w: f32,
	font_size: u16,
	font_id: u16 = ui.FONT_ID_TEXT,
	allocator := context.temp_allocator,
) -> string {
	if ctx == nil || ctx.font == nil || max_w <= 0 || len(s) == 0 {
		return s
	}
	if ui.font_atlas_measure_string(ctx.font, s, font_size, 0, font_id).x <= max_w {
		return s
	}
	ell := "..."
	ell_w := ui.font_atlas_measure_string(ctx.font, ell, font_size, 0, font_id).x
	target_w := max(max_w - ell_w, 0)
	best_end := 0
	for i := 0; i < len(s); {
		_, w := utf8.decode_rune_in_string(s[i:])
		if w <= 0 { break }
		next_end := i + w
		if ui.font_atlas_measure_string(ctx.font, s[:next_end], font_size, 0, font_id).x > target_w {
			break
		}
		best_end = next_end
		i = next_end
	}
	if best_end == 0 {
		return ell
	}
	b := strings.builder_make(0, best_end + 3, allocator)
	strings.write_string(&b, s[:best_end])
	strings.write_string(&b, ell)
	return strings.to_string(b)
}

current_shape_preset :: proc(app_s: ^App_State) -> ui.Shape_Preset {
	switch clamp(app_s.theme_shape_idx, 0, 2) {
	case 1:  return .Slightly_Round
	case 2:  return .Square
	case:    return .Round
	}
}

parse_shape_idx :: proc(s: string) -> int {
	t := strings.to_lower(strings.trim_space(s), context.temp_allocator)
	switch t {
	case "slightly", "slightly_round", "suave": return 1
	case "square", "quadrado":                  return 2
	case:                                       return 0
	}
}

shape_idx_to_str :: proc(idx: int) -> string {
	switch clamp(idx, 0, 2) {
	case 1:  return "slightly_round"
	case 2:  return "square"
	case:    return "round"
	}
}

init_available_encoders :: proc(app_s: ^App_State) {
	if app_s == nil { return }
	has_nv, has_amd, has_intel := platform.detect_gpu_vendors()
	n := 0
	if has_nv {
		app_s.available_encoders[n] = .Nvenc
		n += 1
	}
	if has_amd {
		app_s.available_encoders[n] = .Amf
		n += 1
	}
	if has_intel {
		app_s.available_encoders[n] = .Qsv
		n += 1
	}
	app_s.available_encoders[n] = .Software
	n += 1
	app_s.available_encoder_count = n

	best := app_s.available_encoders[0]
	enc_ok := false
	for i := 0; i < n; i += 1 {
		if app_s.available_encoders[i] == app_s.cfg.stream.encoder {
			enc_ok = true
			break
		}
	}
	if !enc_ok {
		app_s.cfg.stream.encoder = best
	}
	if len(app_s.cfg.stream_presets) > 0 && app_s.cfg.stream_presets[0].name == "Default" {
		app_s.cfg.stream_presets[0].encoder = best
	}
}

encoder_backend_label :: proc(enc: config.Encoder_Backend) -> string {
	switch enc {
	case .Nvenc:    return "NVIDIA NVENC"
	case .Amf:      return "AMD AMF"
	case .Qsv:      return "Intel QSV"
	case .Software: return "Software"
	case .Auto:     return "Auto"
	}
	return "Software"
}

sync_ui_from_config :: proc(app_s: ^App_State) {
	app_s.lang_idx = app_s.cfg.language == .Pt_Br ? 1 : 0
	switch app_s.cfg.stream.codec {
	case .Avc:  app_s.codec_idx = 0
	case .Hevc: app_s.codec_idx = 1
	case .Auto: app_s.codec_idx = 2
	}
	app_s.enc_idx = 0
	for i := 0; i < app_s.available_encoder_count; i += 1 {
		if app_s.available_encoders[i] == app_s.cfg.stream.encoder {
			app_s.enc_idx = i
			break
		}
	}
	if app_s.cfg.stream.width == 0 && app_s.cfg.stream.height == 0 {
		app_s.res_idx = 0
	} else if app_s.cfg.stream.height <= 480 {
		app_s.res_idx = 1
	} else if app_s.cfg.stream.height <= 720 {
		app_s.res_idx = 2
	} else if app_s.cfg.stream.height <= 1080 {
		app_s.res_idx = 3
	} else if app_s.cfg.stream.height <= 1440 {
		app_s.res_idx = 4
	} else {
		app_s.res_idx = 5
	}
	switch app_s.cfg.stream.fps {
	case 24:  app_s.fps_idx = 0
	case 30:  app_s.fps_idx = 1
	case 60:  app_s.fps_idx = 2
	case 90:  app_s.fps_idx = 3
	case 120: app_s.fps_idx = 4
	case:     app_s.fps_idx = 2
	}
	app_s.prio_idx = app_s.cfg.process_priority == .Above_Normal ? 0 : 1
	app_s.bitrate_f = f32(clamp(int(math.round(f64(app_s.cfg.stream.bitrate_kbps) / 1000.0)), 1, 50))
	app_s.audio_bitrate_f = f32(clamp(app_s.cfg.audio.bitrate_kbps, 24, 256))
	buf_snapped := clamp(int(math.round(f64(app_s.cfg.playback.buffer_ms) / 100.0)) * 100, 0, 1000)
	app_s.buffer_ms_f = f32(buf_snapped)

	app_s.theme_base_hex = parse_hex_color(app_s.cfg.theme.background, ui.THEME_CUI_DARK.base_hex)
	app_s.theme_accent_hex = parse_hex_color(app_s.cfg.theme.accent, ui.THEME_CUI_DARK.accent_hex)
	app_s.theme_shape_idx = parse_shape_idx(app_s.cfg.theme.corner_style)
	app_s.theme_contrast = app_s.cfg.theme.contrast
	if app_s.theme_contrast < 0.3 { app_s.theme_contrast = ui.THEME_CUI_DARK.contrast }
	if (app_s.theme_base_hex == 0x0E1015 && app_s.theme_accent_hex == 0x7C84F3) ||
	   (app_s.theme_base_hex == 0x15161C && app_s.theme_accent_hex == 0x959AFF) {
		app_s.theme_base_hex = ui.THEME_CUI_DARK.base_hex
		app_s.theme_accent_hex = ui.THEME_CUI_DARK.accent_hex
		app_s.theme_contrast = ui.THEME_CUI_DARK.contrast
		delete(app_s.cfg.theme.background)
		app_s.cfg.theme.background = hex_u32_to_str(ui.THEME_CUI_DARK.base_hex)
		delete(app_s.cfg.theme.accent)
		app_s.cfg.theme.accent = hex_u32_to_str(ui.THEME_CUI_DARK.accent_hex)
	}

	ui.line_edit_set(&app_s.profile_name_input, app_s.cfg.username)
	ui.line_edit_set(&app_s.server_input, app_s.cfg.signaling_url)
	ui.line_edit_set(&app_s.avatar_path_input, app_s.cfg.avatar)
	if len(app_s.cfg.share_groups) > 0 {
		idx := clamp(app_s.selected_group_idx, 0, len(app_s.cfg.share_groups) - 1)
		app_s.selected_group_idx = idx
		ui.line_edit_set(&app_s.group_name_input, app_s.cfg.share_groups[idx].name)
	}
}

persist_config_now :: proc(app_s: ^App_State) {
	if !app_s.smoke_test && len(app_s.cfg_path) > 0 {
		sync_window_config_from_state(app_s)
		doc := config.serialize_toml(&app_s.cfg, context.temp_allocator)
		_ = os.write_entire_file(app_s.cfg_path, transmute([]u8)doc)
	}
}

apply_live_stream_settings :: proc(app_s: ^App_State) {
	app_s.stream_bitrate_dirty = false
	excl := app_s.cfg.audio_exclusions.enabled ? app_s.cfg.audio_exclusions.processes[:] : nil
	app.video_publisher_update_stream(&app_s.publisher, app_s.cfg.stream, app_s.cfg.audio, excl)
}

observe_local_profile_name :: proc(app_s: ^App_State, name: string) {
	if app_s.smoke_test || len(app_s.identity.peer_id) == 0 { return }
	if config.profile_history_observe(&app_s.profile_history, app_s.identity.peer_id, name) {
		if len(app_s.profile_history_path) > 0 {
			_ = config.profile_history_save(&app_s.profile_history, app_s.profile_history_path)
		}
	}
}

peer_nickname_lookup :: proc(app_s: ^App_State, peer_id: string) -> (string, bool) {
	if len(peer_id) == 0 || len(app_s.peer_nicknames) == 0 { return "", false }
	norm := strings.to_lower(peer_id, context.temp_allocator)
	v, ok := app_s.peer_nicknames[norm]
	return v, ok
}

format_peer_label :: proc(app_s: ^App_State, peer_id, raw_name: string, is_local: bool, allocator := context.temp_allocator) -> string {
	if is_local { return raw_name }
	if nick, ok := peer_nickname_lookup(app_s, peer_id); ok {
		return fmt.tprintf("%s (%s)", raw_name, nick) if allocator == context.temp_allocator else fmt.aprintf("%s (%s)", raw_name, nick, allocator = allocator)
	}
	return raw_name
}

open_profile_viewer :: proc(app_s: ^App_State, peer_id, raw_name: string, sharing: bool) {
	delete(app_s.profile_view_peer)
	app_s.profile_view_peer = strings.clone(peer_id)
	delete(app_s.profile_view_name)
	app_s.profile_view_name = strings.clone(raw_name)
	app_s.profile_view_sharing = sharing
	app_s.profile_show_all_names = false
	app_s.nickname_save_failed = false
	app_s.profile_scroll = {}
	if nick, ok := peer_nickname_lookup(app_s, peer_id); ok {
		ui.line_edit_set(&app_s.nickname_input, nick)
	} else {
		ui.line_edit_set(&app_s.nickname_input, "")
	}
	app_s.active_dialog = .Profile_Viewer
}

apply_peer_nickname :: proc(app_s: ^App_State, peer_id, raw_nick: string) {
	trimmed := strings.trim_space(raw_nick)
	if len(trimmed) == 0 {
		if !app_s.smoke_test && !config.write_nickname(app_s.data_dir, peer_id, "") {
			app_s.nickname_save_failed = true
			return
		}
		norm := strings.to_lower(peer_id, context.temp_allocator)
		for k, v in app_s.peer_nicknames {
			if k == norm {
				delete_key(&app_s.peer_nicknames, k)
				delete(k)
				delete(v)
				break
			}
		}
		app_s.nickname_save_failed = false
		ui.line_edit_set(&app_s.nickname_input, "")
		return
	}

	valid, vok := config.validate_nickname(trimmed)
	if !vok {
		app_s.nickname_save_failed = true
		return
	}
	if !app_s.smoke_test && !config.write_nickname(app_s.data_dir, peer_id, valid) {
		app_s.nickname_save_failed = true
		return
	}
	norm := strings.to_lower(peer_id, context.temp_allocator)
	if old_v, exists := app_s.peer_nicknames[norm]; exists {
		delete(old_v)
		app_s.peer_nicknames[norm] = strings.clone(valid)
	} else {
		app_s.peer_nicknames[strings.clone(norm)] = strings.clone(valid)
	}
	app_s.nickname_save_failed = false
	ui.line_edit_set(&app_s.nickname_input, valid)
}

clear_source_thumbs :: proc(app_s: ^App_State) {
	for _, tex in app_s.source_thumbs {
		if app_s.backend != nil && tex != ui.TEXTURE_INVALID {
			ui.d3d11_destroy_texture(app_s.backend, tex)
		}
	}
	clear(&app_s.source_thumbs)
	app.thumbnails_clear(&app_s.thumb_worker)
}

refresh_source_picker_list :: proc(app_s: ^App_State) {
	clear_source_thumbs(app_s)
	platform.destroy_sources(&app_s.picker_sources)
	hwnd := app_s.window != nil ? sdl3.GetPointerProperty(sdl3.GetWindowProperties(app_s.window), sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil) : nil
	app_s.picker_sources = platform.enumerate_sources(hwnd)
	app_s.selected_source_idx = -1
	if !app_s.smoke_test && len(app_s.picker_sources) > 0 {
		app.thumbnails_request(&app_s.thumb_worker, app_s.picker_sources[:])
	}
}

open_share_dialog :: proc(app_s: ^App_State, settings_only: bool) {
	sync_ui_from_config(app_s)
	refresh_source_picker_list(app_s)
	app_s.share_settings_only = settings_only
	app_s.share_init_stream = app_s.cfg.stream
	app_s.share_init_audio = app_s.cfg.audio
	app_s.share_init_playback = app_s.cfg.playback
	app_s.share_init_excl_enabled = app_s.cfg.audio_exclusions.enabled
	app_s.open_select_key = 0
	app_s.preset_creating = false
	app_s.preset_del_confirm_open = false
	app_s.active_preset_idx = -1
	for sp, pi in app_s.cfg.stream_presets {
		if config.stream_preset_matches(sp, app_s.cfg.stream) {
			app_s.active_preset_idx = pi
			break
		}
	}
	ui.line_edit_set(&app_s.preset_name_input, "")
	ui.line_edit_set(&app_s.source_search_input, "")
	app_s.active_dialog = .Share
}

open_room_dialog :: proc(app_s: ^App_State) {
	app_s.open_select_key = 0
	cur_room := len(strings.trim_space(app_s.cfg.room_name)) > 0 ? strings.trim_space(app_s.cfg.room_name) : "screen-lounge"
	ui.line_edit_set(&app_s.room_input, cur_room)
	app_s.room_input.mark = 0
	app_s.room_input.cursor = app_s.room_input.len
	app_s.focus_room_input = true
	ui.line_edit_set(&app_s.server_input, app_s.cfg.signaling_url)
	app_s.active_dialog = .Room
}

open_settings_dialog :: proc(app_s: ^App_State) {
	sync_ui_from_config(app_s)
	app_s.open_select_key = 0
	app_s.signaling_revealed = false
	app_s.settings_scroll = {}
	app_s.active_dialog = .Settings
}

save_peer_volumes_now :: proc(app_s: ^App_State) {
	if app_s.smoke_test || len(app_s.peer_volumes_path) == 0 {
		app_s.peer_volumes_dirty = false
		return
	}
	tmp := make(map[string]config.Saved_Peer_Volume, len(app_s.peer_audio), context.temp_allocator)
	for k, v in app_s.peer_audio {
		tmp[k] = config.Saved_Peer_Volume{volume = clamp(v.volume, 0.0, 200.0), muted = v.muted}
	}
	_ = config.save_peer_volumes(app_s.peer_volumes_path, tmp)
	app_s.peer_volumes_dirty = false
}

get_or_create_peer_audio :: proc(app_s: ^App_State, peer_id: string) -> ^Peer_Audio_Pref {
	if p, ok := &app_s.peer_audio[peer_id]; ok { return p }
	app_s.peer_audio[strings.clone(peer_id)] = Peer_Audio_Pref{volume = 100.0, muted = false}
	p, _ := &app_s.peer_audio[peer_id]
	return p
}

set_notice :: proc(app_s: ^App_State, msg: string) {
	delete(app_s.notice)
	app_s.notice = len(msg) > 0 ? strings.clone(msg) : ""
}

is_peer_detached :: proc(app_s: ^App_State, peer_id: string) -> bool {
	for dw in app_s.detached {
		if dw.peer_id == peer_id { return true }
	}
	return false
}

toggle_watch_peer :: proc(app_s: ^App_State, peer_id: string, watch: bool) {
	net.session_set_watching(&app_s.session, peer_id, watch)
	if watch {
		delete(app_s.focus_peer)
		app_s.focus_peer = strings.clone(peer_id)
		app_s.focus_missing_since_ms = 0
	} else if app_s.focus_peer == peer_id {
		delete(app_s.focus_peer)
		app_s.focus_peer = ""
		app_s.solo_mode = false
		app_s.focus_missing_since_ms = 0
		if app_s.fullscreen { app_s.fullscreen = false }
	}
}

open_avatar_file_filters := [1]sdl3.DialogFileFilter{
	{name = "Images (PNG, JPEG, BMP, GIF, TGA, PPM)", pattern = "png;jpg;jpeg;bmp;gif;tga;ppm"},
}

avatar_file_dialog_cb :: proc "c" (userdata: rawptr, filelist: [^]cstring, filter: c.int) {
	_ = userdata
	_ = filter
	context = runtime.default_context()
	sync.mutex_lock(&g_avatar_pick_mu)
	app_s := g_avatar_pick_target
	if app_s == nil {
		sync.mutex_unlock(&g_avatar_pick_mu)
		return
	}
	sync.mutex_lock(&app_s.avatar_pick_mu)
	app_s.avatar_pick_active = false
	if filelist != nil && filelist[0] != nil {
		delete(app_s.avatar_pick_path)
		app_s.avatar_pick_path = strings.clone(string(filelist[0]))
		app_s.avatar_pick_pending = true
	}
	sync.mutex_unlock(&app_s.avatar_pick_mu)
	sync.mutex_unlock(&g_avatar_pick_mu)
}

open_avatar_file_picker :: proc(app_s: ^App_State, return_to: Active_Dialog) {
	if app_s == nil || app_s.smoke_test || app_s.window == nil { return }
	sync.mutex_lock(&app_s.avatar_pick_mu)
	if app_s.avatar_pick_active {
		sync.mutex_unlock(&app_s.avatar_pick_mu)
		return
	}
	app_s.avatar_pick_active = true
	sync.mutex_unlock(&app_s.avatar_pick_mu)

	app_s.crop_return_dialog = return_to
	sdl3.ShowOpenFileDialog(avatar_file_dialog_cb, app_s, app_s.window, &open_avatar_file_filters[0], 1, nil, false)
}

set_avatar_rgba_texture :: proc(app_s: ^App_State, w, h: i32, rgba: []u8) {
	if app_s == nil || app_s.backend == nil || w <= 0 || h <= 0 || len(rgba) < int(w * h * 4) { return }
	delete(app_s.avatar_src_rgba)
	app_s.avatar_src_rgba = make([]u8, len(rgba))
	copy(app_s.avatar_src_rgba, rgba)
	app_s.avatar_src_w = w
	app_s.avatar_src_h = h

	if app_s.avatar_tex != ui.TEXTURE_INVALID {
		ui.d3d11_destroy_texture(app_s.backend, app_s.avatar_tex)
	}
	app_s.avatar_tex = ui.d3d11_create_rgba_texture(app_s.backend, w, h, rgba)
	app_s.avatar_crop = {zoom = 1.0, offset = {0.5, 0.5}}
	app_s.avatar_uv = ui.avatar_crop_uv(f32(w), f32(h), 1.0, {0.5, 0.5})
}

	remove_avatar :: proc(app_s: ^App_State) {
	if app_s == nil { return }
	if app_s.backend != nil && app_s.avatar_tex != ui.TEXTURE_INVALID {
		ui.d3d11_destroy_texture(app_s.backend, app_s.avatar_tex)
		app_s.avatar_tex = ui.TEXTURE_INVALID
	}
	delete(app_s.avatar_src_rgba)
	app_s.avatar_src_rgba = nil
	app_s.avatar_src_w = 0
	app_s.avatar_src_h = 0
	app_s.avatar_crop = {zoom = 1.0, offset = {0.5, 0.5}}
	app_s.avatar_uv = {0, 0, 1, 1}
	delete(app_s.cfg.avatar)
	app_s.cfg.avatar = strings.clone("")
	net.session_set_avatar(&app_s.session, nil)
	persist_config_now(app_s)
}

encode_avatar_jpeg_256 :: proc(rgba: []u8, sw, sh: i32, allocator := context.temp_allocator) -> ([]u8, bool) {
	if sw <= 0 || sh <= 0 || len(rgba) < int(sw * sh * 4) {
		return nil, false
	}
	OUT_SZ :: 256
	rgb := make([]u8, OUT_SZ * OUT_SZ * 3, context.temp_allocator)
	bg := [3]f32{21.0, 22.0, 28.0}
	for dy := 0; dy < OUT_SZ; dy += 1 {
		fy := clamp((f32(dy) + 0.5) * f32(sh) / f32(OUT_SZ) - 0.5, 0, f32(sh - 1))
		y0 := i32(math.floor(fy))
		y1 := min(y0 + 1, sh - 1)
		wy := fy - f32(y0)
		for dx := 0; dx < OUT_SZ; dx += 1 {
			fx := clamp((f32(dx) + 0.5) * f32(sw) / f32(OUT_SZ) - 0.5, 0, f32(sw - 1))
			x0 := i32(math.floor(fx))
			x1 := min(x0 + 1, sw - 1)
			wx := fx - f32(x0)

			i00 := int(y0 * sw + x0) * 4
			i10 := int(y0 * sw + x1) * 4
			i01 := int(y1 * sw + x0) * 4
			i11 := int(y1 * sw + x1) * 4
			interp :: #force_inline proc(a, b, c, d, wx, wy: f32) -> f32 {
				top := a + (b - a) * wx
				bot := c + (d - c) * wx
				return top + (bot - top) * wy
			}
			a := clamp(interp(f32(rgba[i00+3]), f32(rgba[i10+3]), f32(rgba[i01+3]), f32(rgba[i11+3]), wx, wy) / 255.0, 0, 1)
			di := (dy * OUT_SZ + dx) * 3
			for ch := 0; ch < 3; ch += 1 {
				fg := interp(f32(rgba[i00+ch]), f32(rgba[i10+ch]), f32(rgba[i01+ch]), f32(rgba[i11+ch]), wx, wy)
				v := fg * a + bg[ch] * (1.0 - a)
				rgb[di + ch] = u8(clamp(math.round(v), 0, 255))
			}
		}
	}

	out := make([dynamic]u8, 0, 24 * 1024, allocator)
	qualities := [?]c.int{85, 70, 50, 30, 10}
	for q in qualities {
		clear(&out)
		if stbi.write_jpg_to_func(png_write_cb, &out, OUT_SZ, OUT_SZ, 3, raw_data(rgb), q) != 0 && len(out) > 0 && len(out) <= net.MAX_AVATAR_BYTES {
			return out[:], true
		}
	}
	return nil, false
}

destroy_peer_texture_map :: proc(backend: ^ui.Renderer_Backend, m: ^map[string]Peer_Texture) {
	if m == nil { return }
	for k, pt in m^ {
		if backend != nil && pt.tex != ui.TEXTURE_INVALID {
			ui.d3d11_destroy_texture(backend, pt.tex)
		}
		delete(k)
	}
	delete(m^)
}

update_peer_texture_entry :: proc(
	backend: ^ui.Renderer_Backend,
	m: ^map[string]Peer_Texture,
	peer_id: string,
	epoch: u64,
	raw_bytes: []u8,
) {
	if backend == nil || m == nil { return }
	if prev, exists := m[peer_id]; exists {
		if prev.tex != ui.TEXTURE_INVALID {
			ui.d3d11_destroy_texture(backend, prev.tex)
		}
		k_old, _ := delete_key(m, peer_id)
		delete(k_old)
	}
	pt := Peer_Texture{tex = ui.TEXTURE_INVALID, epoch = epoch}
	if len(raw_bytes) > 0 {
		w, h, comp: c.int
		pixels := stbi.load_from_memory(raw_data(raw_bytes), c.int(len(raw_bytes)), &w, &h, &comp, 4)
		if pixels != nil && w > 0 && h > 0 {
			byte_len := int(w) * int(h) * 4
			pt.tex = ui.d3d11_create_rgba_texture(backend, i32(w), i32(h), pixels[:byte_len])
			pt.w = i32(w)
			pt.h = i32(h)
			stbi.image_free(pixels)
		} else if pixels != nil {
			stbi.image_free(pixels)
		}
	}
	m[strings.clone(peer_id)] = pt
}

sync_peer_media_textures :: proc(app_s: ^App_State) {
	if app_s == nil || app_s.backend == nil || app_s.smoke_test { return }
	for m in app_s.snap.members {
		if m.id == app_s.snap.local_id { continue }
		if m.avatar_epoch != 0 {
			cur, has := app_s.peer_avatars[m.id]
			if !has || cur.epoch != m.avatar_epoch {
				if bytes, ep, ok := net.session_copy_peer_avatar(&app_s.session, m.id, context.temp_allocator); ok {
					update_peer_texture_entry(app_s.backend, &app_s.peer_avatars, m.id, ep, bytes)
				}
			}
		}
		if m.preview_epoch != 0 && m.sharing {
			cur, has := app_s.peer_previews[m.id]
			if !has || cur.epoch != m.preview_epoch {
				if bytes, ep, ok := net.session_copy_peer_preview(&app_s.session, m.id, context.temp_allocator); ok {
					update_peer_texture_entry(app_s.backend, &app_s.peer_previews, m.id, ep, bytes)
				}
			}
		} else if !m.sharing {
			if prev, has := app_s.peer_previews[m.id]; has {
				if prev.tex != ui.TEXTURE_INVALID {
					ui.d3d11_destroy_texture(app_s.backend, prev.tex)
				}
				k_old, _ := delete_key(&app_s.peer_previews, m.id)
				delete(k_old)
			}
		}
	}

	// Evict textures for peers no longer in room.
	prune_map :: proc(app_s: ^App_State, m: ^map[string]Peer_Texture) {
		stale := make([dynamic]string, context.temp_allocator)
		for k, _ in m^ {
			found := false
			for mem in app_s.snap.members {
				if mem.id == k { found = true; break }
			}
			if !found { append(&stale, k) }
		}
		for k in stale {
			if pt, ok := m[k]; ok {
				if pt.tex != ui.TEXTURE_INVALID {
					ui.d3d11_destroy_texture(app_s.backend, pt.tex)
				}
				k_old, _ := delete_key(m, k)
				delete(k_old)
			}
		}
	}
	prune_map(app_s, &app_s.peer_avatars)
	prune_map(app_s, &app_s.peer_previews)
}

peer_avatar_tex :: proc(app_s: ^App_State, peer_id: string, is_local: bool) -> (ui.Texture_Handle, [4]f32) {
	if is_local {
		return app_s.avatar_tex, app_s.avatar_uv
	}
	if pt, ok := app_s.peer_avatars[peer_id]; ok && pt.tex != ui.TEXTURE_INVALID {
		return pt.tex, {0, 0, 1, 1}
	}
	return ui.TEXTURE_INVALID, {0, 0, 1, 1}
}

load_avatar_file :: proc(app_s: ^App_State, path: string, open_crop: bool) {
	if app_s == nil || app_s.backend == nil || len(path) == 0 { return }
	raw, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil || len(raw) < 12 || len(raw) > 16 * 1024 * 1024 {
		if open_crop {
			ui.toast_push(&app_s.toasts, "Avatar", config.tr(app_s.cfg.language, .Avatar_Read_Err), .Danger)
		}
		return
	}

	if strings.has_prefix(string(raw), "P6\n") || strings.has_prefix(string(raw), "P6 ") || strings.has_prefix(string(raw), "P6\r") {
		pos := 2
		skip_ws :: proc(b: []u8, pos: ^int) {
			for pos^ < len(b) {
				if b[pos^] == '#' {
					for pos^ < len(b) && b[pos^] != '\n' { pos^ += 1 }
				} else if b[pos^] == ' ' || b[pos^] == '\t' || b[pos^] == '\n' || b[pos^] == '\r' {
					pos^ += 1
				} else {
					break
				}
			}
		}
		read_int :: proc(b: []u8, pos: ^int) -> (int, bool) {
			start := pos^
			for pos^ < len(b) && b[pos^] >= '0' && b[pos^] <= '9' { pos^ += 1 }
			if pos^ == start { return 0, false }
			v, ok := strconv.parse_int(string(b[start:pos^]), 10)
			return v, ok
		}
		skip_ws(raw, &pos)
		w, ok1 := read_int(raw, &pos)
		skip_ws(raw, &pos)
		h, ok2 := read_int(raw, &pos)
		skip_ws(raw, &pos)
		maxv, ok3 := read_int(raw, &pos)
		if !ok1 || !ok2 || !ok3 || maxv <= 0 || w <= 0 || h <= 0 || w > 4096 || h > 4096 || pos >= len(raw) {
			if open_crop { ui.toast_push(&app_s.toasts, "Avatar", config.tr(app_s.cfg.language, .Avatar_Ppm_Err), .Danger) }
			return
		}
		pos += 1
		need_rgb := w * h * 3
		if pos + need_rgb > len(raw) { return }
		rgba := make([]u8, w * h * 4, context.temp_allocator)
		rgb := raw[pos : pos + need_rgb]
		for i := 0; i < w * h; i += 1 {
			rgba[i*4+0] = rgb[i*3+0]
			rgba[i*4+1] = rgb[i*3+1]
			rgba[i*4+2] = rgb[i*3+2]
			rgba[i*4+3] = 255
		}
		set_avatar_rgba_texture(app_s, i32(w), i32(h), rgba)
		if open_crop { app_s.active_dialog = .Crop }
		return
	}

	w, h, comp: c.int
	pixels := stbi.load_from_memory(raw_data(raw), c.int(len(raw)), &w, &h, &comp, 4)
	if pixels == nil || w <= 0 || h <= 0 {
		if open_crop {
			ui.toast_push(&app_s.toasts, "Avatar", config.tr(app_s.cfg.language, .Avatar_Unsupported_Err), .Danger)
		}
		return
	}
	defer stbi.image_free(pixels)

	byte_len := int(w) * int(h) * 4
	rgba := pixels[:byte_len]
	set_avatar_rgba_texture(app_s, i32(w), i32(h), rgba)
	if open_crop {
		app_s.active_dialog = .Crop
	} else if !app_s.smoke_test {
		if jpg, jok := encode_avatar_jpeg_256(rgba, i32(w), i32(h), context.temp_allocator); jok {
			net.session_set_avatar(&app_s.session, jpg)
		}
	}
}

png_write_cb :: proc "c" (ctx_ptr: rawptr, data: rawptr, size: c.int) {
	if ctx_ptr == nil || data == nil || size <= 0 { return }
	context = runtime.default_context()
	buf := (^[dynamic]u8)(ctx_ptr)
	bytes := ([^]u8)(data)[:int(size)]
	append(buf, ..bytes)
}

save_cropped_avatar :: proc(app_s: ^App_State) -> bool {
	if app_s == nil || len(app_s.avatar_src_rgba) == 0 || app_s.avatar_src_w <= 0 || app_s.avatar_src_h <= 0 {
		return false
	}
	sw := app_s.avatar_src_w
	sh := app_s.avatar_src_h
	uv := app_s.avatar_uv
	if uv.z <= uv.x || uv.w <= uv.y { uv = {0, 0, 1, 1} }

	OUT_SZ :: 256
	out_rgba := make([]u8, OUT_SZ * OUT_SZ * 4, context.temp_allocator)
	for dy := 0; dy < OUT_SZ; dy += 1 {
		v := uv.y + ((f32(dy) + 0.5) / f32(OUT_SZ)) * (uv.w - uv.y)
		fy := clamp(v * f32(sh) - 0.5, 0, f32(sh - 1))
		y0 := i32(math.floor(fy))
		y1 := min(y0 + 1, sh - 1)
		wy := fy - f32(y0)
		for dx := 0; dx < OUT_SZ; dx += 1 {
			u := uv.x + ((f32(dx) + 0.5) / f32(OUT_SZ)) * (uv.z - uv.x)
			fx := clamp(u * f32(sw) - 0.5, 0, f32(sw - 1))
			x0 := i32(math.floor(fx))
			x1 := min(x0 + 1, sw - 1)
			wx := fx - f32(x0)

			i00 := int(y0 * sw + x0) * 4
			i10 := int(y0 * sw + x1) * 4
			i01 := int(y1 * sw + x0) * 4
			i11 := int(y1 * sw + x1) * 4
			di := (dy * OUT_SZ + dx) * 4
			for c_idx := 0; c_idx < 4; c_idx += 1 {
				c00 := f32(app_s.avatar_src_rgba[i00 + c_idx])
				c10 := f32(app_s.avatar_src_rgba[i10 + c_idx])
				c01 := f32(app_s.avatar_src_rgba[i01 + c_idx])
				c11 := f32(app_s.avatar_src_rgba[i11 + c_idx])
				top := c00 + (c10 - c00) * wx
				bot := c01 + (c11 - c01) * wx
				out_rgba[di + c_idx] = u8(clamp(math.round(top + (bot - top) * wy), 0, 255))
			}
		}
	}

	if !app_s.smoke_test && len(app_s.data_dir) > 0 {
		png_buf := make([dynamic]u8, context.temp_allocator)
		rc := stbi.write_png_to_func(png_write_cb, &png_buf, OUT_SZ, OUT_SZ, 4, raw_data(out_rgba), OUT_SZ * 4)
		if rc != 0 && len(png_buf) > 0 {
			prof_dir, _ := filepath.join({app_s.data_dir, "profile"}, context.temp_allocator)
			_ = os.make_directory(app_s.data_dir)
			_ = os.make_directory(prof_dir)
			dest, _ := filepath.join({prof_dir, "avatar.png"}, context.temp_allocator)
			if os.write_entire_file(dest, png_buf[:]) == nil {
				delete(app_s.cfg.avatar)
				app_s.cfg.avatar = strings.clone("data/profile/avatar.png")
			}
		}
	}

	set_avatar_rgba_texture(app_s, OUT_SZ, OUT_SZ, out_rgba)
	if !app_s.smoke_test {
		if jpg, jok := encode_avatar_jpeg_256(out_rgba, OUT_SZ, OUT_SZ, context.temp_allocator); jok {
			net.session_set_avatar(&app_s.session, jpg)
		}
	}
	persist_config_now(app_s)
	return true
}

Stream_Tile_Item :: struct {
	peer_id:    string,
	name:       string,
	is_local:   bool,
	watching:   bool,
	detached:   bool,
	stats:      string,
	in_standby: bool,
	viewers:    []string,
}

format_codec_label :: proc(codec: string) -> string {
	switch strings.to_lower(strings.trim_space(codec), context.temp_allocator) {
	case "hevc", "h265":
		return "HEVC"
	case "h264", "avc", "auto", "":
		return "AVC"
	case:
		return strings.to_upper(codec, context.temp_allocator)
	}
}

format_bitrate_label :: proc(bitrate_kbps: u32, allocator := context.temp_allocator) -> string {
	if bitrate_kbps >= 1000 {
		s := fmt.tprintf("%.1fMbps", f32(bitrate_kbps) / 1000.0)
		return allocator == context.temp_allocator ? s : strings.clone(s, allocator)
	}
	if bitrate_kbps > 0 {
		s := fmt.tprintf("%dkbps", bitrate_kbps)
		return allocator == context.temp_allocator ? s : strings.clone(s, allocator)
	}
	return ""
}

format_stream_stats :: proc(w, h: u32, codec: string, bitrate_kbps: u32, fps: u32 = 0, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(context.temp_allocator)
	if w > 0 && h > 0 {
		fmt.sbprintf(&b, "%dx%d", w, h)
	}
	if fps > 0 {
		if strings.builder_len(b) > 0 { strings.write_byte(&b, ' ') }
		fmt.sbprintf(&b, "%dfps", fps)
	}
	br_lbl := format_bitrate_label(bitrate_kbps)
	if len(br_lbl) > 0 {
		if strings.builder_len(b) > 0 { strings.write_byte(&b, ' ') }
		strings.write_string(&b, br_lbl)
	}
	codec_lbl := format_codec_label(codec)
	if len(codec_lbl) > 0 {
		if strings.builder_len(b) > 0 { strings.write_byte(&b, ' ') }
		strings.write_string(&b, codec_lbl)
	}
	res := strings.to_string(b)
	return allocator == context.temp_allocator ? res : strings.clone(res, allocator)
}

collect_stream_tiles :: proc(app_s: ^App_State, allocator := context.temp_allocator) -> [dynamic]Stream_Tile_Item {
	items := make([dynamic]Stream_Tile_Item, allocator)
	local_viewers: []string
	for m in app_s.snap.members {
		if m.id == app_s.snap.local_id {
			local_viewers = m.viewers
			break
		}
	}
	pub_st := app.video_publisher_stats(&app_s.publisher, allocator)
	if pub_st.active {
		local_codec := "avc"
		switch app_s.cfg.stream.codec {
		case .Avc:  local_codec = "avc"
		case .Hevc: local_codec = "hevc"
		case .Auto: local_codec = "auto"
		}
		stat_str := pub_st.in_standby ? config.tr(app_s.cfg.language, .Standby_Status) : (
			pub_st.width > 0 ? format_stream_stats(pub_st.width, pub_st.height, local_codec, pub_st.bitrate_kbps, pub_st.fps, allocator) : config.tr(app_s.cfg.language, .Sharing_Local)
		)
		append(&items, Stream_Tile_Item{
			peer_id    = app_s.snap.local_id,
			name       = len(strings.trim_space(app_s.cfg.username)) > 0 ? app_s.cfg.username : "You",
			is_local   = true,
			watching   = true,
			stats      = stat_str,
			in_standby = pub_st.in_standby,
			viewers    = local_viewers,
		})
	}
	for m in app_s.snap.members {
		if m.id == app_s.snap.local_id || !m.sharing { continue }
		rw := m.width
		rh := m.height
		rfps := u32(0)
		if v, vok := app.video_receiver_get_view(&app_s.receiver, m.id); vok && v.width > 0 {
			rw = v.width
			rh = v.height
			rfps = v.fps
		}
		peer_codec := m.has_stream_info && len(m.stream_info.codec) > 0 ? m.stream_info.codec : m.codec
		peer_kbps := m.has_stream_info ? m.stream_info.bitrate_kbps : u32(0)
		stat_str := format_stream_stats(rw, rh, peer_codec, peer_kbps, rfps, allocator)
		append(&items, Stream_Tile_Item{
			peer_id  = m.id,
			name     = m.name,
			is_local = false,
			watching = m.watching,
			detached = is_peer_detached(app_s, m.id),
			stats    = stat_str,
			viewers  = m.viewers,
		})
	}
	return items
}

sidebar_width :: proc(app_s: ^App_State, ctx: ^ui.Context) -> f32 {
	m := ui.metrics(ctx)
	switch app_s.cfg.window.rail_mode {
	case .Icon:     return math.round(44 * m.scale)
	case .Expanded:
		rw := app_s.cfg.window.rail_width > 0 ? clamp(app_s.cfg.window.rail_width, 150, 420) : 202
		return math.round(f32(rw) * m.scale)
	case .Hidden:   return 0
	}
	return 0
}

top_bar_height :: proc(ctx: ^ui.Context) -> f32 {
	m := ui.metrics(ctx)
	return max(math.round(34 * m.scale), math.round(28 * m.scale))
}

compact_bar_metrics :: proc(ctx: ^ui.Context) -> ui.UI_Metrics {
	m := ui.metrics(ctx)
	bm := m
	bm.control_h = max(math.round(24 * m.scale), 22)
	bm.pad_x = max(math.round(8 * m.scale), 6)
	bm.pad_y = max(math.round(3 * m.scale), 2)
	bm.gap = max(math.round(5 * m.scale), 4)
	bm.font_size_md = max(m.font_size_sm, 11)
	if bm.radius_pill > 900 {
		bm.radius_md = min(bm.radius_md, 4)
	}
	return bm
}

cycle_rail_mode :: proc(app_s: ^App_State) {
	if app_s.cfg.window.rail_mode == .Hidden {
		app_s.users_popover_open = false
		app_s.cfg.window.rail_mode = app_s.last_open_rail_mode == .Expanded ? .Expanded : .Icon
	} else {
		app_s.last_open_rail_mode = app_s.cfg.window.rail_mode
		app_s.cfg.window.rail_mode = .Hidden
	}
	persist_config_now(app_s)
}

set_rail_mode :: proc(app_s: ^App_State, mode: config.Rail_Mode) {
	if mode != .Hidden {
		app_s.last_open_rail_mode = mode
	}
	if app_s.cfg.window.rail_mode != mode {
		app_s.cfg.window.rail_mode = mode
		persist_config_now(app_s)
	}
}

// ============================================================================
// Collapsible Left Rail (Hidden default / 44px Icons / 196px Expanded)
// ============================================================================

render_rail :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	mode := app_s.cfg.window.rail_mode
	if mode == .Hidden { return }

	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	lang := app_s.cfg.language
	sw := sidebar_width(app_s, ctx)
	hdr_h := top_bar_height(ctx)
	expanded := mode == .Expanded
	user_count := app_s.snap.in_room ? len(app_s.snap.members) : 0

	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingFixed(sw), height = clay.SizingGrow()},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = p.bg_1,
		border          = {color = p.border_subtle, width = {right = 1}},
	}) {
		// Header aligned with top bar
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(hdr_h)},
				padding         = expanded ? clay.Padding{left = 10, right = 6} : clay.Padding{},
				childGap        = expanded ? 2 : 0,
				childAlignment  = expanded ? clay.ChildAlignment{y = .Center} : clay.ChildAlignment{x = .Center, y = .Center},
				layoutDirection = .LeftToRight,
			},
			border = {color = p.border_subtle, width = {bottom = 1}},
		}) {
			if expanded {
				clay.TextDynamic(fmt.tprintf(config.tr(lang, .Users_Count_Fmt), user_count), clay.TextElementConfig{
					textColor = p.text_secondary,
					fontSize  = m.font_size_xs,
					wrapMode  = .None,
				})
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
				rst_sig := ui.icon_button(ctx, "##rail_reset_w", ui.ICON_REFRESH_CW, .Ghost, 24)
				if ui.hovering(rst_sig) {
					ui.tooltip(ctx, rst_sig.key, config.tr(lang, .Reset_Rail_Width_Tip))
				}
				if ui.clicked(rst_sig) {
					app_s.cfg.window.rail_width = 202
					persist_config_now(app_s)
				}
				col_sig := ui.icon_button(ctx, "##rail_collapse", ui.ICON_CHEVRON_LEFT, .Ghost, 24)
				if ui.hovering(col_sig) {
					ui.tooltip(ctx, col_sig.key, config.tr(lang, .Collapse_Rail_Tip))
				}
				if ui.clicked(col_sig) {
					set_rail_mode(app_s, .Icon)
				}
			} else {
				exp_sig := ui.icon_button(ctx, "##rail_expand", ui.ICON_CHEVRON_RIGHT, .Ghost, 24)
				if ui.hovering(exp_sig) {
					ui.tooltip(ctx, exp_sig.key, config.tr(lang, .Expand_Rail_Tip))
				}
				if ui.clicked(exp_sig) {
					set_rail_mode(app_s, .Expanded)
				}
			}
		}

		// Scrollable Members List
		if ui.scroll_area(ctx, "##member_scroll", &app_s.member_scroll, 0) {
			if app_s.snap.in_room {
				// Single wrapper removes scroll_area's default inter-item gap so vertical gap matches ~5px horizontal padding.
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
						childGap        = expanded ? u16(max(m.gap, 0)) : 5,
						layoutDirection = .TopToBottom,
					},
				}) {
					for member, idx in app_s.snap.members {
						is_local := member.id == app_s.snap.local_id
						row_key, _ := ui.key_from_string(fmt.tprintf("##member_row_%d", idx))
						row_sig := ui.signal_from_key(ctx, row_key)
						row_bg := ui.hovering(row_sig) ? p.bg_3 : (app_s.solo_mode && member.id == app_s.focus_peer ? p.bg_2 : [4]f32{0, 0, 0, 0})

						raw_name := member.name
						if is_local {
							raw_name = len(strings.trim_space(app_s.cfg.username)) > 0 ? app_s.cfg.username : config.tr(lang, .You_Fallback)
						}
						av_tex, av_uv := peer_avatar_tex(app_s, member.id, is_local)
						dot_col := member.sharing ? p.success : [4]f32{0, 0, 0, 0}

						if expanded {
							if clay.UI(ui.clay_id(row_key))({
								layout = {
									sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(54 * m.scale))},
									padding         = {left = 8, right = 8, top = 4, bottom = 4},
									childGap        = 10,
									childAlignment  = {y = .Center},
									layoutDirection = .LeftToRight,
								},
								backgroundColor = row_bg,
								cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
							}) {
								_ = ui.avatar(ctx, fmt.tprintf("##m_av_%d", idx), av_tex, initials_for(raw_name), math.round(42 * m.scale), av_uv, dot_col)

								if clay.UI()({
									layout = {
										sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
										childGap        = 1,
										layoutDirection = .TopToBottom,
									},
									clip = {horizontal = true},
								}) {
									if is_local {
										clay.TextDynamic(fmt.tprintf("%s%s", raw_name, config.tr(lang, .You_Tag)), clay.TextElementConfig{
											textColor = p.text_primary,
											fontSize  = m.font_size_sm,
											wrapMode  = .None,
										})
									} else if nick, has_nick := peer_nickname_lookup(app_s, member.id); has_nick {
										if clay.UI()({
											layout = {
												sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
												layoutDirection = .LeftToRight,
											},
											clip = {horizontal = true},
										}) {
											clay.TextDynamic(raw_name, clay.TextElementConfig{
												textColor = p.text_primary,
												fontSize  = m.font_size_sm,
												wrapMode  = .None,
											})
											clay.TextDynamic(fmt.tprintf(" (%s)", nick), clay.TextElementConfig{
												textColor = p.text_secondary,
												fontSize  = m.font_size_xs,
												wrapMode  = .None,
											})
										}
										if ui.hovering(row_sig) {
											ui.tooltip(ctx, row_key, fmt.tprintf("%s (%s)", raw_name, nick))
										}
									} else {
										clay.TextDynamic(raw_name, clay.TextElementConfig{
											textColor = p.text_primary,
											fontSize  = m.font_size_sm,
											wrapMode  = .None,
										})
									}
									if member.sharing {
										clay.TextDynamic(config.tr(lang, .Sharing_Screen), clay.TextElementConfig{
											textColor = p.success,
											fontSize  = m.font_size_xs,
											wrapMode  = .None,
										})
									}
								}
							}
						} else {
							if clay.UI(ui.clay_id(row_key))({
								layout = {
									sizing         = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(34 * m.scale))},
									childAlignment = {x = .Center, y = .Center},
								},
								backgroundColor = row_bg,
								cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
							}) {
								_ = ui.avatar(ctx, fmt.tprintf("##m_av_%d", idx), av_tex, initials_for(raw_name), math.round(34 * m.scale), av_uv, dot_col)
							}
							if ui.hovering(row_sig) {
								tip_name := format_peer_label(app_s, member.id, raw_name, is_local)
								if member.sharing {
									ui.tooltip(ctx, row_key, fmt.tprintf("%s — %s", tip_name, config.tr(lang, .Sharing_Screen)))
								} else {
									ui.tooltip(ctx, row_key, tip_name)
								}
							}
						}

						if ui.clicked(row_sig) {
							if app_s.solo_mode && member.sharing && member.id != app_s.focus_peer {
								delete(app_s.focus_peer)
								app_s.focus_peer = strings.clone(member.id)
								app_s.focus_missing_since_ms = 0
								if !is_local {
									net.session_set_watching(&app_s.session, member.id, true)
								}
							} else {
								open_profile_viewer(app_s, member.id, raw_name, member.sharing)
							}
						}
					}
				}
			}
		}

		// Bottom Room / Settings Footer (single compact row; no duplicate self avatar while in room)
		ui.hairline(ctx, 0)
		rm_name := len(app_s.cfg.room_name) > 0 ? app_s.cfg.room_name : "screen-lounge"
		if expanded {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(40 * m.scale))},
					padding         = {left = 6, right = 6},
					childGap        = 2,
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
			}) {
				if app_s.snap.in_room {
					rs_key, _ := ui.key_from_string("##room_selector")
					rs_sig := ui.signal_from_key(ctx, rs_key)
					rs_bg := ui.hovering(rs_sig) ? p.bg_3 : [4]f32{0, 0, 0, 0}
					if clay.UI(ui.clay_id(rs_key))({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(30 * m.scale))},
							padding         = {left = 6, right = 6},
							childGap        = 4,
							childAlignment  = {y = .Center},
							layoutDirection = .LeftToRight,
						},
						backgroundColor = rs_bg,
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
						clip            = {horizontal = true},
					}) {
						avail_rm_w := max(ui.rect_width(rs_sig.rect) - math.round(30 * m.scale), 40)
						rm_lbl := truncate_to_width(ctx, fmt.tprintf("# %s", rm_name), avail_rm_w, m.font_size_md, ui.FONT_ID_MONO)
						clay.TextDynamic(rm_lbl, clay.TextElementConfig{
							textColor = p.text_primary,
							fontId    = ui.FONT_ID_MONO,
							fontSize  = m.font_size_md,
							wrapMode  = .None,
						})
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
						ui.icon(ctx, ui.ICON_PENCIL, 12, p.text_secondary)
					}
					if ui.hovering(rs_sig) {
						ui.tooltip(ctx, rs_key, config.tr(lang, .Join_Room))
					}
					if ui.clicked(rs_sig) {
						open_room_dialog(app_s)
					}
				} else {
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
				}
				set_sig := ui.icon_button(ctx, "##open_settings_gear", ui.ICON_SETTINGS, .Ghost, 30)
				if ui.hovering(set_sig) {
					ui.tooltip(ctx, set_sig.key, config.tr(lang, .Settings))
				}
				if ui.clicked(set_sig) {
					open_settings_dialog(app_s)
				}
			}
		} else {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					padding         = {top = 6, bottom = 6},
					childGap        = 4,
					childAlignment  = {x = .Center},
					layoutDirection = .TopToBottom,
				},
			}) {
				if app_s.snap.in_room {
					rs_key, _ := ui.key_from_string("##room_selector")
					rs_sig := ui.signal_from_key(ctx, rs_key)
					rm_upper := strings.to_upper(rm_name, context.temp_allocator)
					v_fs := m.font_size_md
					if clay.UI(ui.clay_id(rs_key))({
						layout = {
							sizing          = {width = clay.SizingFixed(30), height = clay.SizingFit()},
							padding         = {top = 4, bottom = 4},
							childGap        = 1,
							childAlignment  = {x = .Center, y = .Center},
							layoutDirection = .TopToBottom,
						},
						backgroundColor = ui.hovering(rs_sig) ? p.bg_3 : [4]f32{0, 0, 0, 0},
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
					}) {
						count := 0
						truncated := false
						for r in rm_upper {
							if count >= 16 {
								truncated = true
								break
							}
							ch_str := r == ' ' ? "·" : fmt.tprintf("%r", r)
							clay.TextDynamic(ch_str, clay.TextElementConfig{
								textColor = p.text_primary,
								fontId    = ui.FONT_ID_MONO,
								fontSize  = v_fs,
								wrapMode  = .None,
							})
							count += 1
						}
						if truncated {
							clay.TextDynamic("…", clay.TextElementConfig{
								textColor = p.text_muted,
								fontId    = ui.FONT_ID_MONO,
								fontSize  = v_fs,
								wrapMode  = .None,
							})
						}
					}
					if ui.hovering(rs_sig) {
						ui.tooltip(ctx, rs_key, fmt.tprintf("# %s", rm_name))
					}
					if ui.clicked(rs_sig) {
						open_room_dialog(app_s)
					}
				}

				set_sig := ui.icon_button(ctx, "##open_settings_gear", ui.ICON_SETTINGS, .Ghost, 32)
				if ui.hovering(set_sig) {
					ui.tooltip(ctx, set_sig.key, config.tr(lang, .Settings))
				}
				if ui.clicked(set_sig) {
					open_settings_dialog(app_s)
				}
			}
		}
	}
}

// ============================================================================
// Stream Tile + Grid/Focus + Room Footer
// ============================================================================

render_stream_tile :: proc(
	app_s: ^App_State,
	ctx: ^ui.Context,
	item: Stream_Tile_Item,
	tile_idx: int,
	tile_w, tile_h: f32,
	small: bool,
	focused: bool,
) {
	p := ui.palette(ctx)
	m := ui.metrics(ctx)
	lang := app_s.cfg.language

	meta_h: f32 = small ? max(math.round(22 * m.scale), 20) : max(math.round(28 * m.scale), 26)
	video_h := max(tile_h - meta_h, 24)
	brd_col := p.border_subtle
	brd_w := u16(1)
	tile_rad := m.radius_sm

	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingFixed(tile_w), height = clay.SizingFixed(tile_h)},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = VIDEO_BG_COLOR,
		cornerRadius    = clay.CornerRadiusAll(tile_rad),
		border          = {color = brd_col, width = clay.BorderOutside(brd_w)},
	}) {
		vid_key, _ := ui.key_from_string(fmt.tprintf("##tile_vid_%d_%v", tile_idx, small))
		prev_hand := ctx.want_hand
		vid_sig := ui.signal_from_key(ctx, vid_key)
		if !item.detached && !small && (item.watching || item.is_local) {
			ctx.want_hand = prev_hand
		}

		if clay.UI(ui.clay_id(vid_key))({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(video_h)},
				childGap        = 8,
				childAlignment  = {x = .Center, y = .Center},
				layoutDirection = .TopToBottom,
			},
			backgroundColor = VIDEO_BG_COLOR,
			cornerRadius    = {tile_rad, tile_rad, 0, 0},
		}) {
			if item.detached {
				clay.TextDynamic(config.tr(lang, .Show_Window), clay.TextElementConfig{
					textColor = p.text_secondary,
					fontSize  = m.font_size_sm,
				})
			} else if !item.is_local {
				view, has_view := app.video_receiver_get_view(&app_s.receiver, item.peer_id)
				prev, has_prev := app_s.peer_previews[item.peer_id]
				if item.watching && has_view && view.tex != ui.TEXTURE_INVALID {
					scale := min(max(tile_w, 1) / max(f32(view.width), 1), max(video_h, 1) / max(f32(view.height), 1))
					draw_w := max(f32(view.width) * scale, 16)
					draw_h := max(f32(view.height) * scale, 16)
					_ = ui.image(ctx, fmt.tprintf("##tile_img_%d_%v", tile_idx, small), view.tex, draw_w, draw_h)
				} else if has_prev && prev.tex != ui.TEXTURE_INVALID && prev.w > 0 && prev.h > 0 {
					scale := min(max(tile_w, 1) / f32(prev.w), max(video_h, 1) / f32(prev.h))
					draw_w := max(f32(prev.w) * scale, 16)
					draw_h := max(f32(prev.h) * scale, 16)
					_ = ui.image(ctx, fmt.tprintf("##tile_prev_%d_%v", tile_idx, small), prev.tex, draw_w, draw_h)
					if !item.watching {
						if clay.UI()({
							layout = {sizing = {width = clay.SizingFit(), height = clay.SizingFit()}},
							floating = {
								attachTo   = .Parent,
								attachment = {element = .CenterCenter, parent = .CenterCenter},
								zIndex     = 8,
							},
						}) {
							if small {
								wsig := ui.icon_button(ctx, fmt.tprintf("##watch_btn_%d_s", tile_idx), ui.ICON_PLAY, .Primary, max(math.round(28 * m.scale), 24))
								if ui.hovering(wsig) { ui.tooltip(ctx, wsig.key, config.tr(lang, .Watch_Screen)) }
								if ui.clicked(wsig) {
									toggle_watch_peer(app_s, item.peer_id, true)
								}
							} else if ui.clicked(ui.button(ctx, fmt.tprintf("%s##watch_btn_%d", config.tr(lang, .Watch_Screen), tile_idx), .Primary, ui.ICON_PLAY)) {
								toggle_watch_peer(app_s, item.peer_id, true)
							}
						}
					}
				} else if !item.watching {
					if small {
						wsig := ui.icon_button(ctx, fmt.tprintf("##watch_btn_%d_s", tile_idx), ui.ICON_PLAY, .Primary, max(math.round(28 * m.scale), 24))
						if ui.hovering(wsig) { ui.tooltip(ctx, wsig.key, config.tr(lang, .Watch_Screen)) }
						if ui.clicked(wsig) {
							toggle_watch_peer(app_s, item.peer_id, true)
						}
					} else if ui.clicked(ui.button(ctx, fmt.tprintf("%s##watch_btn_%d", config.tr(lang, .Watch_Screen), tile_idx), .Primary, ui.ICON_PLAY)) {
						toggle_watch_peer(app_s, item.peer_id, true)
					}
				} else {
					clay.TextDynamic(config.tr(lang, .Waiting_Preview), clay.TextElementConfig{
						textColor = p.text_secondary,
						fontSize  = m.font_size_sm,
					})
				}
			} else {
				if !item.in_standby && !app_s.local_preview_hidden && app_s.local_preview_tex.handle != ui.TEXTURE_INVALID && app_s.local_preview_tex.width > 0 && app_s.local_preview_tex.height > 0 {
					scale := min(max(tile_w, 1) / f32(app_s.local_preview_tex.width), max(video_h, 1) / f32(app_s.local_preview_tex.height))
					draw_w := max(f32(app_s.local_preview_tex.width) * scale, 16)
					draw_h := max(f32(app_s.local_preview_tex.height) * scale, 16)
					_ = ui.image(ctx, fmt.tprintf("##tile_local_%d_%v", tile_idx, small), app_s.local_preview_tex.handle, draw_w, draw_h)
				} else {
					clay.TextDynamic(item.in_standby ? config.tr(lang, .Standby_Status) : config.tr(lang, .Sharing_Local), clay.TextElementConfig{
						textColor = item.in_standby ? p.warning : p.text_secondary,
						fontSize  = m.font_size_sm,
					})
				}
			}
		}

		disp_name := format_peer_label(app_s, item.peer_id, item.name, item.is_local)
		if ui.double_clicked(vid_sig) && !item.detached {
			delete(app_s.focus_peer)
			app_s.focus_peer = strings.clone(item.peer_id)
			if !item.is_local && !item.watching {
				net.session_set_watching(&app_s.session, item.peer_id, true)
			}
			app_s.fullscreen = true
		} else if ui.clicked(vid_sig) {
			if item.detached {
				_ = open_detached_window(app_s, item.peer_id, disp_name)
			} else {
				delete(app_s.focus_peer)
				app_s.focus_peer = strings.clone(item.peer_id)
				if !item.is_local && !item.watching {
					net.session_set_watching(&app_s.session, item.peer_id, true)
				}
			}
		}

		// Slim single-row stream bar
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(meta_h)},
				padding         = {left = 8, right = 6},
				childGap        = 6,
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
			backgroundColor = p.bg_1,
			cornerRadius    = {0, 0, tile_rad, tile_rad},
			border          = {color = p.border_subtle, width = {top = 1}},
		}) {
			if small {
				clay.TextDynamic(disp_name, clay.TextElementConfig{
					textColor = p.text_primary,
					fontSize  = m.font_size_xs,
					wrapMode  = .None,
				})
			} else {
				bm := compact_bar_metrics(ctx)
				bm.control_h = max(meta_h - 6, 20)
				ui.push_metrics(ctx, bm)
				defer ui.pop_metrics(ctx)

				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
						childGap        = 8,
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
					clip = {horizontal = true},
				}) {
					clay.TextDynamic(disp_name, clay.TextElementConfig{
						textColor = p.text_primary,
						fontSize  = m.font_size_md,
						wrapMode  = .None,
					})
					if len(item.stats) > 0 && tile_w >= 440 {
						clay.TextDynamic(item.stats, clay.TextElementConfig{
							textColor = p.text_secondary,
							fontId    = ui.FONT_ID_MONO,
							fontSize  = m.font_size_sm,
							wrapMode  = .None,
						})
					}
				}

				vcnt := len(item.viewers)
				if item.is_local && app_s.snap.viewer_count > vcnt {
					vcnt = app_s.snap.viewer_count
				}
				vlbl := vcnt > 0 ? fmt.tprintf("%d", vcnt) : "0"
				vsig := ui.button(ctx, fmt.tprintf("%s##sf_viewers_%d", vlbl, tile_idx), .Ghost, ui.ICON_EYE)
				if ui.clicked(vsig) {
					if app_s.viewers_popover_open && app_s.viewers_popover_peer == item.peer_id {
						app_s.viewers_popover_open = false
					} else {
						delete(app_s.viewers_popover_peer)
						app_s.viewers_popover_peer = strings.clone(item.peer_id)
						app_s.viewers_popover_open = true
						app_s.viewers_anchor_key = vsig.key
					}
				}

				btn_sz := max(meta_h - 6, 20)
				if item.detached {
					if ui.clicked(ui.button(ctx, fmt.tprintf("%s##sf_show_%d", config.tr(lang, .Show_Window), tile_idx), .Secondary)) {
						_ = open_detached_window(app_s, item.peer_id, disp_name)
					}
				} else {
					if !item.is_local && item.watching {
						pa := get_or_create_peer_audio(app_s, item.peer_id)
						fader_w: f32 = tile_w < 380 ? 28 * m.scale : (tile_w < 540 ? 120 * m.scale : 168 * m.scale)
						wheel_step := f32(max(app_s.cfg.volume_step_percent, 1))
						fm := bm
						fm.font_size_xs = m.font_size_sm
						ui.push_metrics(ctx, fm)
						if clay.UI()({layout = {sizing = {width = clay.SizingFixed(fader_w), height = clay.SizingFit()}}}) {
							if ui.audio_fader(ctx, fmt.tprintf("##sf_fader_%d", tile_idx), &pa.volume, &pa.muted, 0, 200, wheel_step) {
								app.audio_runtime_set_peer_gain(&app_s.audio_rt, item.peer_id, pa.volume, pa.muted)
								app_s.peer_volumes_dirty = true
							}
						}
						ui.pop_metrics(ctx)
						stop_sig := ui.icon_button(ctx, fmt.tprintf("##sf_stop_%d", tile_idx), ui.ICON_X, .Ghost, btn_sz)
						if ui.hovering(stop_sig) {
							ui.tooltip(ctx, stop_sig.key, config.tr(lang, .Stop_Watching))
						}
						if ui.clicked(stop_sig) {
							toggle_watch_peer(app_s, item.peer_id, false)
						}
					} else if item.is_local {
						prev_icon := app_s.local_preview_hidden ? ui.ICON_EYE : ui.ICON_EYE_OFF
						prev_lbl := app_s.local_preview_hidden ? config.tr(lang, .Show_Preview) : config.tr(lang, .Hide_Preview)
						psig := ui.icon_button(ctx, "##sf_prev_loc", prev_icon, .Ghost, btn_sz)
						if ui.hovering(psig) {
							ui.tooltip(ctx, psig.key, prev_lbl)
						}
						if ui.clicked(psig) {
							app_s.local_preview_hidden = !app_s.local_preview_hidden
							app_s.cfg.hide_local_preview = app_s.local_preview_hidden
							app.video_publisher_set_preview_enabled(&app_s.publisher, !app_s.local_preview_hidden)
							if !app_s.local_preview_hidden {
								app.video_publisher_sync_preview(&app_s.publisher, &app_s.local_preview_tex, &app_s.local_preview_seq, app_s.host, app_s.backend)
							}
							persist_config_now(app_s)
						}
						if ui.clicked(ui.button(ctx, fmt.tprintf("%s##sf_stop_loc", config.tr(lang, .Stop_Short)), .Destructive)) {
							app.video_publisher_stop(&app_s.publisher)
						}
					}
					if !item.is_local && item.watching {
						pop_sig := ui.icon_button(ctx, fmt.tprintf("##sf_pop_%d", tile_idx), ui.ICON_EXTERNAL_LINK, .Ghost, btn_sz)
						if ui.hovering(pop_sig) {
							ui.tooltip(ctx, pop_sig.key, config.tr(lang, .Detach_Window))
						}
						if ui.clicked(pop_sig) {
							_ = open_detached_window(app_s, item.peer_id, disp_name)
						}
					}
					full_sig := ui.icon_button(ctx, fmt.tprintf("##sf_full_%d", tile_idx), ui.ICON_MAXIMIZE_2, .Ghost, btn_sz)
					if ui.hovering(full_sig) {
						ui.tooltip(ctx, full_sig.key, config.tr(lang, .Fullscreen))
					}
					if ui.clicked(full_sig) {
						delete(app_s.focus_peer)
						app_s.focus_peer = strings.clone(item.peer_id)
						if !item.is_local && !item.watching {
							net.session_set_watching(&app_s.session, item.peer_id, true)
						}
						app_s.fullscreen = true
					}
				}
			}
		}
	}
}

// ============================================================================
// Top Bar (Option A Full-Bleed Header — no duplicate chrome when rail is open)
// ============================================================================

render_top_bar :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	p := ui.palette(ctx)
	lang := app_s.cfg.language
	pub_st := app.video_publisher_stats(&app_s.publisher, context.temp_allocator)
	compact := ctx.window_w < 860
	rail_open := app_s.cfg.window.rail_mode != .Hidden
	user_count := app_s.snap.in_room ? len(app_s.snap.members) : 0

	tb_h := top_bar_height(ctx)
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(tb_h)},
			padding         = {left = 8, right = 0},
			childGap        = 6,
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = p.bg_1,
		border          = {color = p.border_subtle, width = {bottom = 1}},
	}) {
		bm := compact_bar_metrics(ctx)
		ui.push_metrics(ctx, bm)
		defer ui.pop_metrics(ctx)

		// Toggle rail visibility only (remembers Icon vs Expanded); chevron inside rail expands/collapses
		rail_sig := ui.icon_button(ctx, "##top_rail_btn", ui.ICON_PANEL_LEFT, rail_open ? .Secondary : .Ghost, bm.control_h)
		if ui.hovering(rail_sig) {
			ui.tooltip(ctx, rail_sig.key, config.tr(lang, .Toggle_Rail_Tip))
		}
		if ui.clicked(rail_sig) {
			cycle_rail_mode(app_s)
		}

		// Settings gear, users count popover, and room switcher live in top-left only when rail is hidden
		if !rail_open {
			set_sig := ui.icon_button(ctx, "##top_settings", ui.ICON_SETTINGS, .Ghost, bm.control_h)
			if ui.hovering(set_sig) {
				ui.tooltip(ctx, set_sig.key, config.tr(lang, .Settings))
			}
			if ui.clicked(set_sig) {
				open_settings_dialog(app_s)
			}

			users_lbl := fmt.tprintf("%d##top_users_btn", user_count)
			usig := ui.button(ctx, users_lbl, app_s.users_popover_open ? .Secondary : .Ghost, ui.ICON_USER, "", app_s.users_popover_open)
			if ui.clicked(usig) {
				app_s.users_popover_open = !app_s.users_popover_open
				app_s.users_anchor_key = usig.key
			}

			if app_s.snap.in_room {
				rm_name := len(app_s.cfg.room_name) > 0 ? app_s.cfg.room_name : "screen-lounge"
				rm_key, _ := ui.key_from_string("##top_room_btn")
				rm_sig := ui.signal_from_key(ctx, rm_key)
				if clay.UI(ui.clay_id(rm_key))({
					layout = {
						sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(bm.control_h)},
						padding         = {left = 8, right = 7},
						childGap        = 6,
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
					backgroundColor = ui.hovering(rm_sig) ? p.bg_3 : [4]f32{0, 0, 0, 0},
					cornerRadius    = clay.CornerRadiusAll(bm.radius_md),
				}) {
					clay.TextDynamic(fmt.tprintf("# %s", rm_name), clay.TextElementConfig{
						textColor = p.text_primary,
						fontId    = ui.FONT_ID_MONO,
						fontSize  = bm.font_size_md,
						wrapMode  = .None,
					})
					ui.icon(ctx, ui.ICON_PENCIL, 11, p.text_secondary)
				}
				if ui.clicked(rm_sig) {
					open_room_dialog(app_s)
				}
			}
		}

		if app_s.snap.in_room {
			ui.separator(ctx, .Vertical, 6)

			tiles := collect_stream_tiles(app_s, context.temp_allocator)
			view_idx := 0
			if app_s.solo_mode {
				view_idx = 2
			} else if len(app_s.focus_peer) > 0 {
				view_idx = 1
			}
			mode_labels := []string{config.tr(lang, .Grid_View), config.tr(lang, .Focus_View), config.tr(lang, .Solo_View)}
			if ui.segmented_control(ctx, "##top_view_mode", mode_labels, &view_idx) {
				app_s.focus_missing_since_ms = 0
				if view_idx == 0 {
					delete(app_s.focus_peer)
					app_s.focus_peer = ""
					app_s.solo_mode = false
				} else if view_idx == 1 {
					app_s.solo_mode = false
					if len(tiles) > 0 && len(app_s.focus_peer) == 0 {
						app_s.focus_peer = strings.clone(tiles[0].peer_id)
					}
				} else {
					app_s.solo_mode = true
					if len(tiles) > 0 && len(app_s.focus_peer) == 0 {
						app_s.focus_peer = strings.clone(tiles[0].peer_id)
					}
				}
			}
		}

		drag_key, _ := ui.key_from_string("##top_drag_spacer")
		if clay.UI(ui.clay_id(drag_key))({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(tb_h)}},
		}) {}
		if drag_box := ui.get_box(ctx, drag_key); drag_box != nil {
			app_s.top_drag_rect = drag_box.rect
		} else {
			app_s.top_drag_rect = {}
		}

		// Conditional Update button
		up := ops.updater_snapshot(&app_s.updater, context.temp_allocator)
		if up.phase == .Available || up.phase == .Downloading || up.phase == .Ready_To_Install {
			top_upd_txt := config.tr_updater_status(lang, up.status_text)
			if up.phase == .Downloading && up.download_total > 0 {
				pct := clamp(int(math.round(f64(up.download_received) * 100.0 / f64(up.download_total))), 0, 100)
				top_upd_txt = fmt.tprintf("%s %d%%", top_upd_txt, pct)
			}
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##top_upd", top_upd_txt), .Ghost, ui.ICON_DOWNLOAD)) {
				app_s.active_dialog = .Update
			}
			if app_s.snap.in_room || app_s.snap.busy {
				ui.separator(ctx, .Vertical, 8)
			}
		}

		// Option 3: Ultra-Minimal Ghost Strip — flat borderless controls separated by vertical hairlines.
		if app_s.snap.in_room {
			has_remote := false
			all_muted := true
			for mem in app_s.snap.members {
				if mem.id == app_s.snap.local_id { continue }
				has_remote = true
				if !get_or_create_peer_audio(app_s, mem.id).muted {
					all_muted = false
				}
			}

			if has_remote {
				mute_icon := all_muted ? ui.ICON_VOLUME_X : ui.ICON_VOLUME_2
				mute_lbl := all_muted ? config.tr(lang, .Unmute_Short) : config.tr(lang, .Mute_All)
				msig := ui.icon_button(ctx, "##top_mute", mute_icon, all_muted ? .Destructive : .Ghost, bm.control_h)
				if ui.hovering(msig) {
					ui.tooltip(ctx, msig.key, mute_lbl)
				}
				if ui.clicked(msig) {
					target := !all_muted
					for mem in app_s.snap.members {
						if mem.id == app_s.snap.local_id { continue }
						pa := get_or_create_peer_audio(app_s, mem.id)
						pa.muted = target
						app.audio_runtime_set_peer_gain(&app_s.audio_rt, mem.id, pa.volume, pa.muted)
						app_s.peer_volumes_dirty = true
					}
				}
			}

			if has_remote {
				ui.separator(ctx, .Vertical, 8)
			}

			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##top_share", config.tr(lang, .Stream_Short)), .Ghost, ui.ICON_MONITOR, "", pub_st.active)) {
				open_share_dialog(app_s, false)
			}
			if pub_st.active {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##top_stop", config.tr(lang, .Stop_Short)), .Ghost, ui.ICON_SQUARE)) {
					app.video_publisher_stop(&app_s.publisher)
				}
			}
		}

		if app_s.snap.in_room || app_s.snap.busy {
			if app_s.snap.in_room {
				ui.separator(ctx, .Vertical, 8)
			}
			leave_clicked := false
			if compact {
				lsig := ui.icon_button(ctx, "##top_leave", ui.ICON_LOG_OUT, .Ghost, bm.control_h)
				if ui.hovering(lsig) {
					ui.tooltip(ctx, lsig.key, config.tr(lang, .Leave_Room))
				}
				leave_clicked = ui.clicked(lsig)
			} else {
				leave_clicked = ui.clicked(ui.button(ctx, fmt.tprintf("%s##top_leave", config.tr(lang, .Leave_Short)), .Ghost, ui.ICON_LOG_OUT))
			}
			if leave_clicked {
				app.video_publisher_stop(&app_s.publisher)
				net.session_leave(&app_s.session)
				delete(app_s.focus_peer)
				app_s.focus_peer = ""
				app_s.solo_mode = false
				app_s.focus_missing_since_ms = 0
			}
		}

		// Integrated window controls (Min / Max / Close) flush to top-right corner (y=0, x=win_w)
		ui.separator(ctx, .Vertical, 8)
		m_btn_w := math.round(44 * ui.metrics(ctx).scale)
		wb_key, _ := ui.key_from_string("##top_win_btns")
		if clay.UI(ui.clay_id(wb_key))({
			layout = {
				sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(tb_h)},
				padding         = {bottom = 1},
				childGap        = 0,
				childAlignment  = {y = .Top},
				layoutDirection = .LeftToRight,
			},
		}) {
			min_key, _ := ui.key_from_string("##top_win_min")
			min_sig := ui.signal_from_key(ctx, min_key)
			if clay.UI(ui.clay_id(min_key))({
				layout = {
					sizing         = {width = clay.SizingFixed(m_btn_w), height = clay.SizingGrow()},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = ui.hovering(min_sig) ? p.bg_3 : [4]f32{0, 0, 0, 0},
			}) {
				ui.icon(ctx, ui.ICON_MINUS, 12, ui.hovering(min_sig) ? p.text_primary : p.text_secondary)
			}
			if ui.clicked(min_sig) {
				handle_title_bar_action(app_s, .Minimize)
			}

			max_key, _ := ui.key_from_string("##top_win_max")
			max_sig := ui.signal_from_key(ctx, max_key)
			if clay.UI(ui.clay_id(max_key))({
				layout = {
					sizing         = {width = clay.SizingFixed(m_btn_w), height = clay.SizingGrow()},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = ui.hovering(max_sig) ? p.bg_3 : [4]f32{0, 0, 0, 0},
			}) {
				ui.icon(ctx, app_s.tb_maximized ? ui.ICON_COPY : ui.ICON_SQUARE, 11, ui.hovering(max_sig) ? p.text_primary : p.text_secondary)
			}
			if ui.clicked(max_sig) {
				handle_title_bar_action(app_s, .Toggle_Maximize)
			}

			cls_key, _ := ui.key_from_string("##top_win_close")
			cls_sig := ui.signal_from_key(ctx, cls_key)
			cls_hot := ui.hovering(cls_sig)
			if clay.UI(ui.clay_id(cls_key))({
				layout = {
					sizing         = {width = clay.SizingFixed(m_btn_w), height = clay.SizingGrow()},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = cls_hot ? p.danger : [4]f32{0, 0, 0, 0},
			}) {
				ui.icon(ctx, ui.ICON_X, 13, cls_hot ? [4]f32{1, 1, 1, 1} : p.text_secondary)
			}
			if ui.clicked(cls_sig) {
				handle_title_bar_action(app_s, .Close)
			}
		}
		if wb_box := ui.get_box(ctx, wb_key); wb_box != nil {
			app_s.win_btns_rect = wb_box.rect
		} else {
			app_s.win_btns_rect = {}
		}
	}

	if !rail_open && app_s.users_popover_open {
		m := ui.metrics(ctx)
		if ui.popover(ctx, "##top_users_pop", app_s.users_anchor_key, &app_s.users_popover_open, 240, .Bottom) {
			if clay.UI()({
				layout = {
					sizing         = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childAlignment = {y = .Center},
					layoutDirection = .LeftToRight,
				},
			}) {
				ui.section_label(ctx, fmt.tprintf(config.tr(lang, .Users_Count_Fmt), user_count))
			}
			ui.hairline(ctx, 0)
			if !app_s.snap.in_room || len(app_s.snap.members) == 0 {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##tup_join", config.tr(lang, .Join_A_Room)), .Ghost)) {
					app_s.users_popover_open = false
					open_room_dialog(app_s)
				}
			} else {
				for member, idx in app_s.snap.members {
					is_local := member.id == app_s.snap.local_id
					raw_name := member.name
					if is_local {
						raw_name = len(strings.trim_space(app_s.cfg.username)) > 0 ? app_s.cfg.username : config.tr(lang, .You_Fallback)
					}
					rkey, _ := ui.key_from_string(fmt.tprintf("##tup_row_%d", idx))
					rsig := ui.signal_from_key(ctx, rkey)
					if clay.UI(ui.clay_id(rkey))({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(44 * m.scale))},
							padding         = {left = 6, right = 6},
							childGap        = 8,
							childAlignment  = {y = .Center},
							layoutDirection = .LeftToRight,
						},
						backgroundColor = ui.hovering(rsig) ? p.bg_3 : (app_s.solo_mode && member.id == app_s.focus_peer ? p.bg_2 : [4]f32{0, 0, 0, 0}),
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
					}) {
						av_tex, av_uv := peer_avatar_tex(app_s, member.id, is_local)
						dot_col := member.sharing ? p.success : [4]f32{0, 0, 0, 0}
						_ = ui.avatar(ctx, fmt.tprintf("##tup_av_%d", idx), av_tex, initials_for(raw_name), math.round(34 * m.scale), av_uv, dot_col)
						if clay.UI()({
							layout = {
								sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
								childGap        = 1,
								layoutDirection = .TopToBottom,
							},
							clip = {horizontal = true},
						}) {
							lbl := format_peer_label(app_s, member.id, raw_name, is_local)
							clay.TextDynamic(lbl, clay.TextElementConfig{
								textColor = p.text_primary,
								fontSize  = m.font_size_sm,
								wrapMode  = .None,
							})
							if member.sharing {
								clay.TextDynamic(config.tr(lang, .Sharing_Screen), clay.TextElementConfig{
									textColor = p.success,
									fontSize  = m.font_size_xs,
									wrapMode  = .None,
								})
							}
						}
					}
					if ui.clicked(rsig) {
						app_s.users_popover_open = false
						if app_s.solo_mode && member.sharing && member.id != app_s.focus_peer {
							delete(app_s.focus_peer)
							app_s.focus_peer = strings.clone(member.id)
							app_s.focus_missing_since_ms = 0
							if !is_local {
								net.session_set_watching(&app_s.session, member.id, true)
							}
						} else {
							open_profile_viewer(app_s, member.id, raw_name, member.sharing)
						}
					}
				}
			}
		}
	}
}

render_main_stage :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	lang := app_s.cfg.language

	stage_key, _ := ui.key_from_string("##stage_content_box")
	stage_pad: f32 = 4
	avail_w := max(ctx.window_w - sidebar_width(app_s, ctx) - stage_pad * 2, 160)
	avail_h := max(ctx.window_h - top_bar_height(ctx) - stage_pad * 2, 120)

	if clay.UI(ui.clay_id(stage_key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			padding         = clay.PaddingAll(u16(stage_pad)),
			childGap        = 4,
			layoutDirection = .TopToBottom,
		},
	}) {
		if !app_s.snap.in_room {
			// Hero Landing
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
					childGap        = 10,
					childAlignment  = {x = .Center, y = .Center},
					layoutDirection = .TopToBottom,
				},
			}) {
				uname := len(strings.trim_space(app_s.cfg.username)) > 0 ? app_s.cfg.username : config.tr(lang, .You_Fallback)
				av_sig := ui.avatar(ctx, "##hero_self_av", app_s.avatar_tex, initials_for(uname), math.round(96 * m.scale), app_s.avatar_uv)
				if ui.hovering(av_sig) {
					ui.tooltip(ctx, av_sig.key, config.tr(lang, .Tab_Profile))
				}
				if ui.clicked(av_sig) {
					app_s.settings_tab = 0
					open_settings_dialog(app_s)
				}
				ui.heading(ctx, uname, .H2)
				hero_status := len(app_s.snap.status) > 0 ? config.tr_session_status(lang, app_s.snap.status) : config.tr_session_status(lang, "Enter a room name to join")
				clay.TextDynamic(hero_status, clay.TextElementConfig{
					textColor = p.text_secondary,
					fontSize  = m.font_size_sm,
				})
				if clay.UI()({layout = {sizing = {height = clay.SizingFixed(8)}}}) {}
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##hero_join", config.tr(lang, .Join_A_Room)), .Secondary)) {
					open_room_dialog(app_s)
				}
				ver_px := u16(max(math.round(10 * m.scale), 7))
				ver_py := u16(max(math.round(4 * m.scale), 3))
				ver_rad := m.radius_sm
				if clay.UI()({
					layout = {
						sizing         = {width = clay.SizingFit(), height = clay.SizingFit()},
						padding        = {left = ver_px, right = ver_px, top = ver_py, bottom = ver_py},
						childAlignment = {x = .Center, y = .Center},
					},
					backgroundColor = p.bg_2,
					cornerRadius    = clay.CornerRadiusAll(ver_rad),
					border          = {color = p.border_default, width = clay.BorderOutside(u16(m.border_width))},
				}) {
					clay.TextDynamic(ui.frame_fmt(ctx, "v%s", ops.APP_VERSION), clay.TextElementConfig{
						textColor = p.text_secondary,
						fontId    = ui.FONT_ID_MONO,
						fontSize  = m.font_size_sm,
					})
				}
			}
		} else {
			if len(app_s.notice) > 0 {
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(32)},
						padding         = {left = 10, right = 6},
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
					backgroundColor = p.bg_2,
					cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
					border          = {color = p.danger, width = clay.BorderOutside(1)},
				}) {
					clay.TextDynamic(app_s.notice, clay.TextElementConfig{
						textColor = p.danger,
						fontSize  = m.font_size_sm,
					})
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					if ui.clicked(ui.icon_button(ctx, "##dismiss_notice", ui.ICON_X, .Ghost, 22)) {
						set_notice(app_s, "")
					}
				}
				avail_h = max(avail_h - 36, 120)
			}

			tiles := collect_stream_tiles(app_s, context.temp_allocator)
			n := len(tiles)
			if n == 0 && !(app_s.solo_mode && len(app_s.focus_peer) > 0) {
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
						childGap        = 10,
						childAlignment  = {x = .Center, y = .Center},
						layoutDirection = .TopToBottom,
					},
				}) {
					clay.TextDynamic(config.tr(lang, .No_Screens_Shared), clay.TextElementConfig{
						textColor = p.text_secondary,
						fontSize  = m.font_size_md,
					})
					if ui.clicked(ui.button(ctx, fmt.tprintf("%s##empty_share", config.tr(lang, .Share_Screen)), .Secondary, ui.ICON_MONITOR)) {
						open_share_dialog(app_s, false)
					}
				}
			} else {
				focus_idx := -1
				hold_solo_reconnect := false
				if len(app_s.focus_peer) > 0 {
					for item, idx in tiles {
						if item.peer_id == app_s.focus_peer {
							focus_idx = idx
							break
						}
					}
					if focus_idx >= 0 {
						app_s.focus_missing_since_ms = 0
					} else if app_s.solo_mode {
						now_ms := sdl3.GetTicks()
						if app_s.focus_missing_since_ms == 0 {
							app_s.focus_missing_since_ms = now_ms
						}
						if now_ms - app_s.focus_missing_since_ms < 5000 {
							hold_solo_reconnect = true
						} else {
							app_s.focus_missing_since_ms = 0
							delete(app_s.focus_peer)
							app_s.focus_peer = ""
							app_s.solo_mode = false
							app_s.fullscreen = false
						}
					} else {
						app_s.focus_missing_since_ms = 0
						delete(app_s.focus_peer)
						app_s.focus_peer = ""
						app_s.solo_mode = false
					}
				} else if app_s.solo_mode && n > 0 {
					app_s.focus_peer = strings.clone(tiles[0].peer_id)
					focus_idx = 0
				}

				gap: f32 = 4
				if hold_solo_reconnect {
					if clay.UI()({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
							childGap        = 8,
							childAlignment  = {x = .Center, y = .Center},
							layoutDirection = .TopToBottom,
						},
						backgroundColor = p.bg_0,
					}) {
						clay.TextDynamic(config.tr(lang, .Reconnecting_Stream), clay.TextElementConfig{
							textColor = p.text_secondary,
							fontSize  = m.font_size_md,
						})
					}
				} else if focus_idx >= 0 {
					if app_s.solo_mode {
						render_stream_tile(app_s, ctx, tiles[focus_idx], focus_idx, avail_w, avail_h, false, true)
					} else {
						others := make([dynamic]int, context.temp_allocator)
						for idx := 0; idx < n; idx += 1 {
							if idx != focus_idx { append(&others, idx) }
						}
						mini_h: f32 = min(math.round(96 * m.scale), max(avail_h * 0.25, 64))
						strip_h: f32 = len(others) > 0 ? mini_h + gap : 0
						main_h := max(avail_h - strip_h, 56)
						render_stream_tile(app_s, ctx, tiles[focus_idx], focus_idx, avail_w, main_h, false, true)
						if len(others) > 0 {
							mini_w := min((avail_w - gap * f32(len(others) - 1)) / f32(len(others)), 190)
							if clay.UI()({
								layout = {
									sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(mini_h)},
									childGap        = u16(gap),
									layoutDirection = .LeftToRight,
								},
							}) {
								for oi in others {
									render_stream_tile(app_s, ctx, tiles[oi], oi, max(mini_w, 90), mini_h, true, false)
								}
							}
						}
					}
				} else {
					cols_cap := max(int((avail_w + gap) / (280 + gap)), 1)
					split := min(n <= 2 ? n : (n + 1) / 2, cols_cap)
					split = max(split, 1)
					rows := (n + split - 1) / split
					tile_h := max((avail_h - gap * f32(rows - 1)) / f32(rows), 80)

					for row := 0; row < rows; row += 1 {
						row_start := row * split
						row_end := min(row_start + split, n)
						cnt := row_end - row_start
						tile_w := max((avail_w - gap * f32(cnt - 1)) / f32(cnt), 160)
						if clay.UI()({
							layout = {
								sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(tile_h)},
								childGap        = u16(gap),
								layoutDirection = .LeftToRight,
							},
						}) {
							for ti := row_start; ti < row_end; ti += 1 {
								render_stream_tile(app_s, ctx, tiles[ti], ti, tile_w, tile_h, false, false)
							}
						}
					}
				}
			}
		}

		if app_s.viewers_popover_open && len(app_s.viewers_popover_peer) > 0 {
			if ui.popover(ctx, "##peer_viewers_pop", app_s.viewers_anchor_key, &app_s.viewers_popover_open, 240) {
				vids: []string
				for m in app_s.snap.members {
					if m.id == app_s.viewers_popover_peer {
						vids = m.viewers
						break
					}
				}
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
					ui.section_label(ctx, config.tr(lang, .Viewers_Title))
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					clay.TextDynamic(fmt.tprintf("%d", len(vids)), clay.TextElementConfig{textColor = p.text_secondary, fontId = ui.FONT_ID_MONO, fontSize = m.font_size_xs})
				}
				ui.hairline(ctx, 0)
				if len(vids) == 0 {
					clay.TextDynamic(config.tr(lang, .No_Viewers), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})
				} else {
					for vid, vi in vids {
						v_raw := vid[:min(len(vid), 12)]
						v_sharing := false
						for mem in app_s.snap.members {
							if mem.id == vid {
								v_raw = mem.name
								v_sharing = mem.sharing
								break
							}
						}
						v_disp := format_peer_label(app_s, vid, v_raw, vid == app_s.snap.local_id)
						rkey, _ := ui.key_from_string(fmt.tprintf("##vp_row_%d", vi))
						rsig := ui.signal_from_key(ctx, rkey)
						if clay.UI(ui.clay_id(rkey))({
							layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(44 * m.scale))}, padding = {left = 6, right = 6}, childGap = 8, childAlignment = {y = .Center}, layoutDirection = .LeftToRight},
							backgroundColor = ui.hovering(rsig) ? p.bg_3 : [4]f32{0, 0, 0, 0},
							cornerRadius = clay.CornerRadiusAll(m.radius_sm),
						}) {
							vat, vuv := peer_avatar_tex(app_s, vid, vid == app_s.snap.local_id)
							v_dot := v_sharing ? p.success : [4]f32{0, 0, 0, 0}
							_ = ui.avatar(ctx, fmt.tprintf("##vp_av_%d", vi), vat, initials_for(v_raw), math.round(34 * m.scale), vuv, v_dot)
							clay.TextDynamic(v_disp, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_sm, wrapMode = .None})
						}
						if ui.clicked(rsig) {
							app_s.viewers_popover_open = false
							open_profile_viewer(app_s, vid, v_raw, v_sharing)
						}
					}
				}
			}
		}
	}
}

render_main_shell :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	p := ui.palette(ctx)
	m := ui.metrics(ctx)
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = p.bg_0,
	}) {
		render_rail(app_s, ctx)
		if app_s.cfg.window.rail_mode == .Expanded {
			div_key, _ := ui.key_from_string("##rail_resize_div")
			div_sig := ui.signal_from_key(ctx, div_key)
			is_drag := ui.dragging(div_sig)
			is_hot := ui.hovering(div_sig) || is_drag
			if is_hot {
				ctx.want_hand = false
				ctx.want_resize_ew = true
			}
			if is_drag {
				app_s.rail_resizing = true
				inv_s := m.scale > 0.1 ? 1.0 / m.scale : 1.0
				new_w := i32(clamp(math.round(ctx.input.pointer_pos.x * inv_s), 150, 420))
				app_s.cfg.window.rail_width = new_w
			} else if app_s.rail_resizing {
				app_s.rail_resizing = false
				persist_config_now(app_s)
			}
			rw_px := sidebar_width(app_s, ctx)
			if clay.UI(ui.clay_id(div_key))({
				layout = {sizing = {width = clay.SizingFixed(5), height = clay.SizingFixed(ctx.window_h)}},
				backgroundColor = is_hot ? p.border_hover : [4]f32{0, 0, 0, 0},
				floating = {
					attachTo   = .Root,
					attachment = {element = .LeftTop, parent = .LeftTop},
					offset     = {rw_px - 2, 0},
					zIndex     = 20,
				},
			}) {}
		} else {
			app_s.rail_resizing = false
		}
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				layoutDirection = .TopToBottom,
			},
			backgroundColor = p.bg_0,
		}) {
			render_top_bar(app_s, ctx)
			render_main_stage(app_s, ctx)
		}
	}
}

// ============================================================================
// Immersive Fullscreen View
// ============================================================================

render_fullscreen_view :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	p := ui.palette(ctx)
	m := ui.metrics(ctx)
	lang := app_s.cfg.language
	view, has_view := app.video_receiver_get_view(&app_s.receiver, app_s.focus_peer)
	is_local := app_s.focus_peer == app_s.snap.local_id
	fs_key, _ := ui.key_from_string("##fs_canvas")
	bar_w := min(f32(is_local ? 220 : 452), max(ctx.window_w - 24, 200))
	bar_h := max(math.round(56 * m.scale), m.control_h + 20)
	bar_x := (ctx.window_w - bar_w) * 0.5
	bar_y := ctx.window_h - bar_h - 18
	bar_rect := ui.Rect{bar_x, bar_y, bar_x + bar_w, bar_y + bar_h}
	show_bar := ctx.input.pointer_pos.y >= ctx.window_h - (bar_h + 54) || (ctx.active_key != 0 && ctx.active_key != fs_key)
	if show_bar {
		ui.register_blacklist_rect(ctx, bar_rect, 1)
	}
	prev_hand := ctx.want_hand
	fs_sig := ui.signal_from_key(ctx, fs_key)
	ctx.want_hand = prev_hand
	if ui.double_clicked(fs_sig) {
		app_s.fullscreen = false
	}

	if clay.UI(ui.clay_id(fs_key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			childAlignment  = {x = .Center, y = .Center},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = {0, 0, 0, 1},
	}) {
		if !is_local && has_view && view.tex != ui.TEXTURE_INVALID {
			scale := min(max(ctx.window_w, 1) / max(f32(view.width), 1), max(ctx.window_h, 1) / max(f32(view.height), 1))
			_ = ui.image(ctx, "##fs_video", view.tex, max(f32(view.width) * scale, 16), max(f32(view.height) * scale, 16))
		} else if is_local && !app_s.local_preview_hidden && app_s.local_preview_tex.handle != ui.TEXTURE_INVALID && app_s.local_preview_tex.width > 0 && app_s.local_preview_tex.height > 0 {
			scale := min(max(ctx.window_w, 1) / f32(app_s.local_preview_tex.width), max(ctx.window_h, 1) / f32(app_s.local_preview_tex.height))
			_ = ui.image(ctx, "##fs_video_local", app_s.local_preview_tex.handle, max(f32(app_s.local_preview_tex.width) * scale, 16), max(f32(app_s.local_preview_tex.height) * scale, 16))
		} else {
			clay.TextDynamic(is_local ? config.tr(lang, .Sharing_Local) : config.tr(lang, .Waiting_Preview), clay.TextElementConfig{
				textColor = p.text_secondary,
				fontSize  = 16,
			})
		}

		if show_bar {
			ui.push_overlay(ctx, true)
			defer ui.pop_overlay(ctx)

			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingFixed(bar_w), height = clay.SizingFixed(bar_h)},
					padding         = {left = 12, right = 12},
					childGap        = 12,
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
				floating        = {attachTo = .Root, offset = {bar_x, bar_y}, pointerCaptureMode = .Capture, zIndex = 80},
				backgroundColor = p.bg_1,
				cornerRadius    = clay.CornerRadiusAll(m.radius_pill > 900 ? bar_h * 0.5 : m.radius_lg),
				border          = {color = p.border_default, width = clay.BorderOutside(1)},
			}) {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s [Esc]##fs_exit", config.tr(lang, .Exit_Fullscreen)), .Secondary, ui.ICON_MINIMIZE_2)) {
					app_s.fullscreen = false
				}
				if !is_local {
					pa := get_or_create_peer_audio(app_s, app_s.focus_peer)
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, layoutDirection = .LeftToRight, childAlignment = {y = .Center}}}) {
						if ui.audio_fader(ctx, "##fs_fader", &pa.volume, &pa.muted, 0, 200, f32(max(app_s.cfg.volume_step_percent, 1))) {
							app.audio_runtime_set_peer_gain(&app_s.audio_rt, app_s.focus_peer, pa.volume, pa.muted)
							app_s.peer_volumes_dirty = true
						}
					}
				}
			}
		}
	}
}

// ============================================================================
// Dialogs (Room, Two-Column Share/Quality, Two-Column Settings, Crop, Viewer, Update)
// ============================================================================

render_onboarding_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	open := true

	if ui.modal_dialog(ctx, "##onboarding_modal", config.tr(lang, .Onboarding_Title), &open, 460) {
		clay.TextDynamic(config.tr(lang, .Onboarding_Subtitle), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})

		ui.section_label(ctx, config.tr(lang, .Language_Upper))
		if ui.segmented_control(ctx, "##onb_lang", []string{"English", "Português (Brasil)"}, &app_s.lang_idx) {
			app_s.cfg.language = app_s.lang_idx == 1 ? .Pt_Br : .English
			lang = app_s.cfg.language
			persist_config_now(app_s)
		}

		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = u16(max(math.round(12 * m.scale), 8)), childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
			disp := strings.trim_space(ui.line_edit_str(&app_s.profile_name_input))
			if len(disp) == 0 { disp = "You" }
			_ = ui.avatar(ctx, "##onb_av", app_s.avatar_tex, initials_for(disp), 60, app_s.avatar_uv)
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##onb_pick_av", config.tr(lang, .Choose_Image)), .Secondary)) {
				open_avatar_file_picker(app_s, .Onboarding)
			}
			if app_s.avatar_tex != ui.TEXTURE_INVALID {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##onb_rm_av", config.tr(lang, .Remove)), .Ghost)) {
					remove_avatar(app_s)
				}
			}
		}

		ui.section_label(ctx, config.tr(lang, .Display_Name_Upper))
		_ = ui.line_edit(ctx, "##onb_name", &app_s.profile_name_input, config.tr(lang, .Name_Placeholder))

		ui.section_label(ctx, config.tr(lang, .Signaling_Server_Upper))
		_ = ui.line_edit(ctx, "##onb_srv", &app_s.server_input, config.tr(lang, .Server_Placeholder))

		ui.hairline(ctx, 0)
		uname := strings.trim_space(ui.line_edit_str(&app_s.profile_name_input))
		surl := strings.trim_space(ui.line_edit_str(&app_s.server_input))
		valid := len(uname) > 0 && len(surl) > 0

		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, layoutDirection = .LeftToRight}}) {
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			ui.push_disabled(ctx, !valid)
			cont_sig := ui.button(ctx, fmt.tprintf("%s##onb_go", config.tr(lang, .Continue)), .Primary)
			ui.pop_disabled(ctx)
			if valid && ui.clicked(cont_sig) {
				app_s.cfg.language = app_s.lang_idx == 1 ? .Pt_Br : .English
				delete(app_s.cfg.username)
				app_s.cfg.username = strings.clone(uname)
				delete(app_s.cfg.signaling_url)
				app_s.cfg.signaling_url = strings.clone(surl)
				app_s.cfg.profile_setup_complete = true
				ui.line_edit_set(&app_s.name_input, uname)
				net.session_set_username(&app_s.session, uname)
				observe_local_profile_name(app_s, uname)
				net.session_set_signaling_url(&app_s.session, surl)
				persist_config_now(app_s)
				app_s.active_dialog = .None
			}
		}
	}
}

render_update_prompt_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	open := app_s.active_dialog == .Update_Prompt
	up := ops.updater_snapshot(&app_s.updater, context.temp_allocator)

	if ui.modal_dialog(ctx, "##update_prompt_modal", config.tr(lang, .Update_Available_Title), &open, 460) {
		clay.TextDynamic(config.tr(lang, .Update_Prompt_Subtitle), clay.TextElementConfig{
			textColor = p.text_secondary,
			fontSize  = m.font_size_sm,
		})

		if ui.card(ctx) {
			if ui.settings_row(ctx, config.tr(lang, .Update_Current_Label)) {
				clay.TextDynamic(ui.frame_fmt(ctx, "v%s", ops.APP_VERSION), clay.TextElementConfig{
					textColor = p.text_secondary,
					fontSize  = m.font_size_md,
					fontId    = ui.FONT_ID_MONO,
				})
			}
			ui.hairline(ctx, 0)
			if ui.settings_row(ctx, config.tr(lang, .Update_New_Label)) {
				ver_txt := len(up.available_version) > 0 ? ui.frame_fmt(ctx, "v%s", up.available_version) : "—"
				ui.badge(ctx, ver_txt, .Success)
			}
			if up.available_size > 0 {
				ui.hairline(ctx, 0)
				if ui.settings_row(ctx, config.tr(lang, .Update_Size_Label)) {
					size_mb := f64(up.available_size) / (1024.0 * 1024.0)
					clay.TextDynamic(ui.frame_fmt(ctx, "%.1f MB", size_mb), clay.TextElementConfig{
						textColor = p.text_secondary,
						fontSize  = m.font_size_md,
						fontId    = ui.FONT_ID_MONO,
					})
				}
			}
		}

		if up.phase == .Downloading {
			frac: f32 = up.download_total > 0 ? clamp(f32(f64(up.download_received) / f64(up.download_total)), 0.0, 1.0) : 0.0
			dl_lbl := config.tr_updater_status(lang, up.status_text)
			if up.download_total > 0 {
				recv_mb := f64(up.download_received) / (1024.0 * 1024.0)
				tot_mb := f64(up.download_total) / (1024.0 * 1024.0)
				dl_lbl = ui.frame_fmt(ctx, "%s  ·  %.1f / %.1f MB", dl_lbl, recv_mb, tot_mb)
			}
			ui.progress_bar(ctx, dl_lbl, frac)
		} else if up.phase == .Checking {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childGap        = 8,
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
			}) {
				ui.spinner(ctx, 16)
				clay.TextDynamic(config.tr_updater_status(lang, up.status_text), clay.TextElementConfig{
					textColor = p.text_secondary,
					fontSize  = m.font_size_sm,
				})
			}
		} else if up.phase == .Ready_To_Install {
			clay.TextDynamic(config.tr_updater_status(lang, up.status_text), clay.TextElementConfig{
				textColor = p.success,
				fontSize  = m.font_size_sm,
			})
		} else if up.phase == .Error && len(up.status_text) > 0 {
			ui.alert(ctx, config.tr_updater_status(lang, up.status_text), "", .Danger)
		}

		ui.hairline(ctx, 0)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, layoutDirection = .LeftToRight}}) {
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##upd_prompt_later", config.tr(lang, .Later)), .Ghost)) {
				app_s.active_dialog = .None
			}
			if up.phase == .Available {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##upd_prompt_go", config.tr(lang, .Update_Now)), .Primary, ui.ICON_DOWNLOAD)) && !app_s.smoke_test {
					ops.updater_download_async(&app_s.updater)
				}
			} else if up.phase == .Ready_To_Install {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##upd_prompt_inst", config.tr(lang, .Install_Restart)), .Primary, ui.ICON_DOWNLOAD)) && !app_s.smoke_test {
					if ops.updater_launch_staged_install(&app_s.updater) {
						app_s.running = false
					}
				}
			} else if up.phase == .Error {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##upd_prompt_retry", config.tr(lang, .Check_Updates)), .Primary)) && !app_s.smoke_test {
					ops.updater_check_async(&app_s.updater, false)
				}
			}
		}
	}
	if !open && app_s.active_dialog == .Update_Prompt { app_s.active_dialog = .None }
}

render_firewall_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	open := app_s.fw_modal_open

	sync.mutex_lock(&app_s.fw_mu)
	busy := app_s.fw_busy
	applying := app_s.fw_applying
	sync.mutex_unlock(&app_s.fw_mu)

	configured := app_s.fw_status.checked && app_s.fw_status.configured && len(app_s.fw_status.err) == 0 && !busy

	if ui.modal_dialog(ctx, "##fw_modal", config.tr(lang, .Firewall_Title), &open, 460) {
		msg := config.tr(lang, .Firewall_Prompt_Desc)
		if applying && busy {
			msg = config.tr(lang, .Firewall_Applying_Desc)
		} else if busy {
			msg = config.tr(lang, .Firewall_Checking_Desc)
		} else if configured {
			msg = config.tr(lang, .Firewall_Ok)
		}
		clay.TextDynamic(msg, clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})

		if len(app_s.fw_status.err) > 0 && !busy {
			ui.alert(ctx, app_s.fw_status.err, "", .Danger)
		}

		ui.hairline(ctx, 0)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, layoutDirection = .LeftToRight}}) {
			if !busy && !configured {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##fw_allow", config.tr(lang, .Firewall_Allow_Btn)), .Primary)) {
					start_firewall_apply(app_s)
				}
			}
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			close_lbl := configured ? config.tr(lang, .Firewall_Done) : config.tr(lang, .Firewall_Not_Now)
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##fw_dismiss", close_lbl), .Secondary)) {
				open = false
			}
		}
	}
	if !open && app_s.fw_modal_open {
		app_s.fw_modal_open = false
		if !busy {
			if exe, eok := exe_path_for_app(app_s, context.temp_allocator); eok {
				save_firewall_state_in_config(app_s, exe, true)
			}
		}
	}
}

render_room_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	open := app_s.active_dialog == .Room

	if ui.modal_dialog(ctx, "##room_modal", config.tr(lang, .Join_Room), &open, 430) {
		clay.TextDynamic(config.tr(lang, .Room_Dialog_Subtitle), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})
		if app_s.focus_room_input {
			rm_key, _ := ui.key_from_string("##rm_name_ed")
			ctx.focused_key = rm_key
			ctx.text_edit_key = rm_key
			app_s.room_input.mark = 0
			app_s.room_input.cursor = app_s.room_input.len
			app_s.focus_room_input = false
		}
		rsig: ui.Signal
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				childGap        = 6,
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}}}) {
				rsig = ui.line_edit(ctx, "##rm_name_ed", &app_s.room_input, config.tr(lang, .Room_Placeholder), ui.ICON_HASH)
			}
			if app_s.snap.in_room && len(app_s.snap.invite_link) > 0 {
				copy_sig := ui.icon_button(ctx, "##rm_copy", ui.ICON_COPY, .Secondary)
				if ui.hovering(copy_sig) {
					ui.tooltip(ctx, copy_sig.key, config.tr(lang, .Copy_Invite))
				}
				if ui.clicked(copy_sig) {
					inv_c := strings.clone_to_cstring(app_s.snap.invite_link, context.temp_allocator)
					_ = sdl3.SetClipboardText(inv_c)
					ui.toast_push(&app_s.toasts, config.tr(lang, .Room_Label), config.tr(lang, .Invite_Copied), .Success)
				}
			}
		}

		ui.hairline(ctx, 0)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, layoutDirection = .LeftToRight}}) {
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##rm_cancel", config.tr(lang, .Cancel)), .Ghost)) {
				app_s.active_dialog = .None
			}
			submit_join := (.Commit in rsig.flags) || ui.clicked(ui.button(ctx, fmt.tprintf("%s##rm_join", config.tr(lang, .Join_Btn)), .Ghost))
			if submit_join {
				r := strings.trim_space(ui.line_edit_str(&app_s.room_input))
				u := app_s.cfg.username
				if len(r) > 0 {
					delete(app_s.cfg.room_name)
					app_s.cfg.room_name = strings.clone(r)
					persist_config_now(app_s)
					_ = net.session_join_named(&app_s.session, r, u, app_s.cfg.signaling_url)
					app_s.active_dialog = .None
				}
			}
		}
	}
	if !open && app_s.active_dialog == .Room { app_s.active_dialog = .None }
}

render_share_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	open := app_s.active_dialog == .Share
	modal_w: f32 = 1096

	if ui.modal_dialog(ctx, "##share_modal", config.tr(lang, .Share_Dialog_Title), &open, modal_w) {
		clay.TextDynamic(config.tr(lang, .Share_Dialog_Subtitle), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})

		body_h: f32 = min(math.round(645 * m.scale), max(ctx.window_h - math.round(190 * m.scale), math.round(300 * m.scale)))
		right_w: f32 = math.round(318 * m.scale)
		modal_card_w := min(math.round(modal_w * m.scale), max(ctx.window_w - math.round(32 * m.scale), 260))
		modal_pad_x := max(math.round(18 * m.scale), 12)
		col_gap := max(math.round(12 * m.scale), 8)
		fallback_left_w := max(modal_card_w - modal_pad_x * 2 - right_w - 1 - col_gap * 2, math.round(300 * m.scale))
		left_col_key, _ := ui.key_from_string("##sh_left_col")
		left_col_box := ui.get_box(ctx, left_col_key)
		left_w := left_col_box != nil && ui.rect_width(left_col_box.rect) > 100 ? ui.rect_width(left_col_box.rect) : fallback_left_w

		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(body_h)},
				childGap        = u16(max(math.round(12 * m.scale), 8)),
				layoutDirection = .LeftToRight,
			},
		}) {
			// Left Column: Tabs + Search + 2-column Source Cards Grid
			if clay.UI(ui.clay_id(left_col_key))({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
					childGap        = u16(m.gap),
					layoutDirection = .TopToBottom,
				},
			}) {
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
					tab_items := []ui.Tab_Item{
						{label = config.tr(lang, .Applications_Tab)},
						{label = config.tr(lang, .Displays_Tab)},
						{label = config.tr(lang, .Share_Groups_Tab)},
					}
					prev_tab := app_s.picker_tab
					_ = ui.tabs(ctx, "##sh_tabs", tab_items, &app_s.picker_tab, .Pill)
					if app_s.picker_tab != prev_tab {
						app_s.selected_source_idx = -1
					}
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					if ui.clicked(ui.icon_button(ctx, "##sh_refresh", ui.ICON_REFRESH_CW, .Ghost, 30)) {
						refresh_source_picker_list(app_s)
					}
				}

				_, cleared := ui.search_field(ctx, "##sh_search", &app_s.source_search_input, config.tr(lang, .Find_Window_Placeholder))
				if cleared { ui.line_edit_set(&app_s.source_search_input, "") }
				q := strings.to_lower(strings.trim_space(ui.line_edit_str(&app_s.source_search_input)), context.temp_allocator)

				if ui.scroll_area(ctx, "##sh_cards_scroll", &app_s.picker_scroll, 0) {
					if app_s.picker_tab == 2 {
						for grp, gi in app_s.cfg.share_groups {
							if len(q) > 0 && !strings.contains(strings.to_lower(grp.name, context.temp_allocator), q) { continue }
							sel := app_s.selected_source_idx == gi
							ckey, _ := ui.key_from_string(fmt.tprintf("##sh_grp_c_%d", gi))
							csig := ui.signal_from_key(ctx, ckey)
							c_bg := sel ? p.selection_bg : (ui.hovering(csig) ? p.bg_3 : p.bg_2)
							c_brd := sel ? p.border_hover : p.border_subtle

							if clay.UI(ui.clay_id(ckey))({
								layout = {
									sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
									padding         = clay.PaddingAll(10),
									childGap        = 4,
									layoutDirection = .TopToBottom,
								},
								backgroundColor = c_bg,
								cornerRadius    = clay.CornerRadiusAll(m.radius_md),
								border          = {color = c_brd, width = clay.BorderOutside(sel ? 2 : 1)},
							}) {
								clay.TextDynamic(grp.name, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_md})
								clay.TextDynamic(fmt.tprintf(config.tr(lang, .Processes_Count_Fmt), len(grp.processes)), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_xs})
							}
							if ui.clicked(csig) {
								app_s.selected_source_idx = gi
							}
						}
					} else {
						want_kind: platform.Source_Kind = app_s.picker_tab == 1 ? .Monitor : .Window
						matches := make([dynamic]int, context.temp_allocator)
						for src, si in app_s.picker_sources {
							if src.kind != want_kind { continue }
							if len(q) > 0 && !strings.contains(strings.to_lower(src.title, context.temp_allocator), q) { continue }
							append(&matches, si)
						}
						if len(matches) == 0 {
							clay.TextDynamic(config.tr(lang, .No_Matching_Windows), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_md})
						}
						row_gap := u16(max(math.round(8 * m.scale), 4))
						sa_pad := max(math.ceil(m.focus_ring) + 1, math.round(3 * m.scale))
						scroll_reserve := math.round(14 * m.scale) + sa_pad * 2
						card_pad := u16(max(math.round(6 * m.scale), 4))
						avail_cards_w := max(left_w - scroll_reserve - f32(row_gap), 200)
						thumb_w := clamp(math.floor(avail_cards_w * 0.5) - f32(card_pad) * 2 - 2, 120, 640)
						thumb_h := max(math.round(thumb_w * 9.0 / 16.0), 68)
						for i := 0; i < len(matches); i += 2 {
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = row_gap, layoutDirection = .LeftToRight}}) {
								for col := 0; col < 2; col += 1 {
									if i + col >= len(matches) {
										if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(1)}}}) {}
										continue
									}
									si := matches[i + col]
									src := app_s.picker_sources[si]
									sel := app_s.selected_source_idx == si
									ckey, _ := ui.key_from_string(fmt.tprintf("##sh_src_c_%d", si))
									csig := ui.signal_from_key(ctx, ckey)
									c_bg := sel ? p.selection_bg : (ui.hovering(csig) ? p.bg_3 : p.bg_2)
									c_brd := sel ? p.border_hover : p.border_subtle

									if clay.UI(ui.clay_id(ckey))({
										layout = {
											sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
											padding         = clay.PaddingAll(card_pad),
											childGap        = 4,
											layoutDirection = .TopToBottom,
										},
										clip            = {horizontal = true},
										backgroundColor = c_bg,
										cornerRadius    = clay.CornerRadiusAll(m.radius_md),
										border          = {color = c_brd, width = clay.BorderOutside(sel ? 2 : 1)},
									}) {
										thumb_tex, has_thumb := app_s.source_thumbs[src.id]
										if has_thumb && thumb_tex != ui.TEXTURE_INVALID {
											_ = ui.image(ctx, fmt.tprintf("##src_thumb_%d", si), thumb_tex, thumb_w, thumb_h, m.radius_sm)
										} else {
											if clay.UI()({
												layout = {sizing = {width = clay.SizingFixed(thumb_w), height = clay.SizingFixed(thumb_h)}, childAlignment = {x = .Center, y = .Center}},
												backgroundColor = VIDEO_BG_COLOR,
												cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
											}) {
												ui.icon(ctx, want_kind == .Monitor ? ui.ICON_MONITOR : ui.ICON_LAYOUT_GRID, 22, p.text_secondary)
											}
										}
										disp_title := truncate_to_width(ctx, src.title, thumb_w, m.font_size_xs)
										clay.TextDynamic(disp_title, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_xs, wrapMode = .None})
										if disp_title != src.title && ui.hovering(csig) {
											ui.tooltip(ctx, ckey, src.title)
										}
										sub_txt := fmt.tprintf("%d x %d", src.width, src.height)
										if want_kind == .Window {
											if gi, in_grp := platform.find_group_for_source(app_s.cfg.share_groups[:], src); in_grp {
												sub_txt = fmt.tprintf("%s · %d x %d", app_s.cfg.share_groups[gi].name, src.width, src.height)
											}
										}
										clay.TextDynamic(sub_txt, clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_xs, wrapMode = .None})
									}
									if ui.clicked(csig) {
										app_s.selected_source_idx = si
									}
								}
							}
						}
					}
				}
			}

			// Vertical Divider
			if clay.UI()({
				layout = {sizing = {width = clay.SizingFixed(1), height = clay.SizingGrow()}},
				backgroundColor = p.border_default,
			}) {}

			// Right Column: 3-Tab Stream Settings (Quality / Encoder / Playback)
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingFixed(right_w), height = clay.SizingGrow()},
					childGap        = u16(m.gap),
					layoutDirection = .TopToBottom,
				},
			}) {
				right_tab_items := []ui.Tab_Item{
					{label = config.tr(lang, .Share_Tab_Quality)},
					{label = config.tr(lang, .Share_Tab_Encoder)},
					{label = config.tr(lang, .Share_Tab_Playback)},
				}
				prev_rtab := app_s.share_right_tab
				_ = ui.tabs(ctx, "##sh_rtabs", right_tab_items, &app_s.share_right_tab, .Pill, full_width = true)
				if app_s.share_right_tab != prev_rtab {
					app_s.open_select_key = 0
					app_s.preset_del_confirm_open = false
				}

				if ui.scroll_area(ctx, "##sh_qual_scroll", &app_s.share_qual_scroll, 0) {
					switch app_s.share_right_tab {
					case 0:
						// Tab 0: Quality (Presets, 3x2 Resolution Grid, FPS Segmented, Bitrate Mbps, Options)
						ui.section_label(ctx, config.tr(lang, .Presets_Upper))
						matched_preset := -1
						for sp, pi in app_s.cfg.stream_presets {
							if config.stream_preset_matches(sp, app_s.cfg.stream) {
								matched_preset = pi
								break
							}
						}
						if matched_preset >= 0 {
							app_s.active_preset_idx = matched_preset
						} else if app_s.active_preset_idx >= len(app_s.cfg.stream_presets) {
							app_s.active_preset_idx = -1
						}
						editing_custom := matched_preset < 0 && app_s.active_preset_idx > 0 && app_s.active_preset_idx < len(app_s.cfg.stream_presets)

						preset_opts := make([dynamic]string, context.temp_allocator)
						for sp, pi in app_s.cfg.stream_presets {
							disp := (pi == 0 && sp.name == "Default") ? config.tr(lang, .Preset_Default) : sp.name
							if editing_custom && pi == app_s.active_preset_idx {
								disp = fmt.tprintf("%s *", disp)
							}
							append(&preset_opts, disp)
						}
						custom_idx := len(preset_opts)
						if matched_preset < 0 && !editing_custom {
							append(&preset_opts, config.tr(lang, .Preset_Custom))
						}
						sel_preset := matched_preset >= 0 ? matched_preset : (editing_custom ? app_s.active_preset_idx : custom_idx)
						target_custom_idx := matched_preset > 0 ? matched_preset : (editing_custom ? app_s.active_preset_idx : -1)

						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 6, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {
								if ui.select(ctx, "##sh_preset", preset_opts[:], &sel_preset, &app_s.open_select_key, full_width = true) {
									if sel_preset >= 0 && sel_preset < len(app_s.cfg.stream_presets) {
										config.apply_stream_preset(&app_s.cfg.stream, app_s.cfg.stream_presets[sel_preset])
										if app_s.cfg.stream.encoder == .Auto && app_s.available_encoder_count > 0 {
											app_s.cfg.stream.encoder = app_s.available_encoders[0]
										}
										app_s.active_preset_idx = sel_preset
										app_s.preset_del_confirm_open = false
										sync_ui_from_config(app_s)
										apply_live_stream_settings(app_s)
										persist_config_now(app_s)
									}
								}
							}
							can_update_preset := editing_custom
							can_delete_preset := target_custom_idx > 0 && target_custom_idx < len(app_s.cfg.stream_presets)
							if !can_delete_preset && app_s.preset_del_confirm_open {
								app_s.preset_del_confirm_open = false
							}
							if ui.button_group(ctx, "##sh_preset_actions") {
								ui.push_disabled(ctx, !can_update_preset)
								upd_psig := ui.icon_button(ctx, "##sh_preset_upd", ui.ICON_SAVE, .Secondary, m.control_h)
								ui.pop_disabled(ctx)
								if can_update_preset && ui.hovering(upd_psig) { ui.tooltip(ctx, upd_psig.key, config.tr(lang, .Preset_Update_Tip)) }
								if can_update_preset && ui.clicked(upd_psig) {
									sp := &app_s.cfg.stream_presets[app_s.active_preset_idx]
									old_name := sp.name
									sp^ = config.capture_stream_preset(old_name, app_s.cfg.stream)
									delete(old_name)
									persist_config_now(app_s)
								}

								add_psig := ui.icon_button(ctx, "##sh_preset_add", ui.ICON_PLUS, app_s.preset_creating ? .Primary : .Secondary, m.control_h)
								if ui.hovering(add_psig) { ui.tooltip(ctx, add_psig.key, config.tr(lang, .Preset_New_Tip)) }
								if ui.clicked(add_psig) {
									app_s.preset_creating = !app_s.preset_creating
									app_s.preset_del_confirm_open = false
									if app_s.preset_creating {
										ui.line_edit_set(&app_s.preset_name_input, "")
									}
								}
								ui.push_disabled(ctx, !can_delete_preset)
								del_psig := ui.icon_button(ctx, "##sh_preset_del", ui.ICON_TRASH_2, app_s.preset_del_confirm_open ? .Destructive : .Secondary, m.control_h)
								ui.pop_disabled(ctx)
								if can_delete_preset && ui.hovering(del_psig) { ui.tooltip(ctx, del_psig.key, config.tr(lang, .Preset_Delete_Tip)) }
								if can_delete_preset && ui.clicked(del_psig) {
									app_s.preset_del_anchor_key = del_psig.key
									app_s.preset_del_confirm_open = !app_s.preset_del_confirm_open
									app_s.preset_creating = false
									app_s.open_select_key = 0
								}
							}
						}

						if app_s.preset_del_confirm_open && target_custom_idx > 0 && target_custom_idx < len(app_s.cfg.stream_presets) {
							if ui.popover(ctx, "##sh_preset_del_pop", app_s.preset_del_anchor_key, &app_s.preset_del_confirm_open, 250, .Bottom, true, true) {
								clay.TextDynamic(config.tr(lang, .Preset_Delete_Confirm_Title), clay.TextElementConfig{
									textColor = p.text_primary,
									fontSize  = m.font_size_md,
								})
								clay.TextDynamic(fmt.tprintf(config.tr(lang, .Preset_Delete_Confirm_Desc_Fmt), app_s.cfg.stream_presets[target_custom_idx].name), clay.TextElementConfig{
									textColor = p.text_secondary,
									fontSize  = m.font_size_sm,
								})
								if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 6, layoutDirection = .LeftToRight}}) {
									if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
									if ui.clicked(ui.button(ctx, fmt.tprintf("%s##sh_pdel_cancel", config.tr(lang, .Cancel)), .Ghost)) {
										app_s.preset_del_confirm_open = false
									}
									if ui.clicked(ui.button(ctx, fmt.tprintf("%s##sh_pdel_ok", config.tr(lang, .Delete_Action)), .Destructive)) {
										config.destroy_stream_preset(&app_s.cfg.stream_presets[target_custom_idx])
										ordered_remove(&app_s.cfg.stream_presets, target_custom_idx)
										app_s.active_preset_idx = -1
										persist_config_now(app_s)
										app_s.preset_del_confirm_open = false
									}
								}
							}
						}

						if app_s.preset_creating {
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 6, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
								p_sig: ui.Signal
								if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {
									p_sig = ui.line_edit(ctx, "##sh_preset_name", &app_s.preset_name_input, config.tr(lang, .Preset_Name_Placeholder))
								}
								save_p := (.Commit in p_sig.flags) || ui.clicked(ui.icon_button(ctx, "##sh_preset_ok", ui.ICON_CHECK, .Secondary, m.control_h))
								if save_p {
									pname := strings.trim_space(ui.line_edit_str(&app_s.preset_name_input))
									if len(pname) > 0 && !strings.equal_fold(pname, "Default") && !strings.equal_fold(pname, config.tr(lang, .Preset_Default)) {
										updated_existing := false
										for &sp, pi in app_s.cfg.stream_presets {
											if pi > 0 && strings.equal_fold(sp.name, pname) {
												old_name := sp.name
												sp = config.capture_stream_preset(old_name, app_s.cfg.stream)
												delete(old_name)
												app_s.active_preset_idx = pi
												updated_existing = true
												break
											}
										}
										if !updated_existing {
											append(&app_s.cfg.stream_presets, config.capture_stream_preset(pname, app_s.cfg.stream))
											app_s.active_preset_idx = len(app_s.cfg.stream_presets) - 1
										}
										persist_config_now(app_s)
										app_s.preset_creating = false
										ui.line_edit_set(&app_s.preset_name_input, "")
									}
								}
								if ui.clicked(ui.icon_button(ctx, "##sh_preset_cancel", ui.ICON_X, .Ghost, m.control_h)) {
									app_s.preset_creating = false
									ui.line_edit_set(&app_s.preset_name_input, "")
								}
							}
						}

						ui.section_label(ctx, config.tr(lang, .Resolution_Upper))
						res_labels := [6]string{config.tr(lang, .Res_Native), "480p", "720p", "1080p", "1440p", "2160p"}
						res_dims := [6][2]u32{{0, 0}, {854, 480}, {1280, 720}, {1920, 1080}, {2560, 1440}, {3840, 2160}}
						if ui.segmented_control(ctx, "##sh_res", res_labels[:], &app_s.res_idx, full_width = true, columns = 3) {
							ri := clamp(app_s.res_idx, 0, len(res_dims) - 1)
							app_s.cfg.stream.width = res_dims[ri][0]
							app_s.cfg.stream.height = res_dims[ri][1]
							apply_live_stream_settings(app_s)
						}

						ui.section_label(ctx, config.tr(lang, .Fps_Upper))
						if ui.segmented_control(ctx, "##sh_fps", []string{"24", "30", "60", "90", "120"}, &app_s.fps_idx, full_width = true) {
							fps_vals := [5]u32{24, 30, 60, 90, 120}
							app_s.cfg.stream.fps = fps_vals[app_s.fps_idx]
							apply_live_stream_settings(app_s)
						}

						if ui.slider(ctx, "##sh_btr", config.tr(lang, .Bitrate_Upper), &app_s.bitrate_f, 1, 50, " Mbps", 0, wheel_step = 1) {
							mbps := clamp(int(math.round(f64(app_s.bitrate_f))), 1, 50)
							app_s.bitrate_f = f32(mbps)
							app_s.cfg.stream.bitrate_kbps = u32(mbps) * 1000
							app_s.stream_bitrate_dirty = true
							app_s.stream_bitrate_change_ms = sdl3.GetTicks()
						}

						ui.hairline(ctx, 0)
						if .Commit in ui.checkbox(ctx, fmt.tprintf("%s##sh_aud", config.tr(lang, .Share_Audio_Label)), &app_s.cfg.audio.enabled).flags {
							apply_live_stream_settings(app_s)
						}
						if .Commit in ui.checkbox(ctx, fmt.tprintf("%s##sh_cur", config.tr(lang, .Show_Cursor_Label)), &app_s.cfg.stream.show_cursor).flags {
							apply_live_stream_settings(app_s)
						}
						if .Commit in ui.checkbox(ctx, fmt.tprintf("%s##sh_excl", config.tr(lang, .Exclude_App_Audio_Label)), &app_s.cfg.audio_exclusions.enabled).flags {
							apply_live_stream_settings(app_s)
						}

					case 1:
						// Tab 1: Encoder (Codec, Backend, Per-Encoder Advanced Card + Reset Defaults)
						ui.section_label(ctx, config.tr(lang, .Codec_Upper))
						codec_opts := [3]string{config.tr(lang, .Codec_Avc_Compat), config.tr(lang, .Codec_Hevc_Eff), config.tr(lang, .Codec_Auto_Hevc)}
						if ui.select(ctx, "##sh_codec", codec_opts[:], &app_s.codec_idx, &app_s.open_select_key, full_width = true) {
							switch app_s.codec_idx {
							case 0: app_s.cfg.stream.codec = .Avc
							case 1: app_s.cfg.stream.codec = .Hevc
							case 2: app_s.cfg.stream.codec = .Auto
							}
							apply_live_stream_settings(app_s)
						}

						ui.section_label(ctx, config.tr(lang, .Encoder_Upper))
						enc_labels := make([]string, app_s.available_encoder_count, context.temp_allocator)
						for i := 0; i < app_s.available_encoder_count; i += 1 {
							enc_labels[i] = encoder_backend_label(app_s.available_encoders[i])
						}
						if ui.select(ctx, "##sh_enc", enc_labels, &app_s.enc_idx, &app_s.open_select_key, full_width = true) {
							if app_s.enc_idx >= 0 && app_s.enc_idx < app_s.available_encoder_count {
								app_s.cfg.stream.encoder = app_s.available_encoders[app_s.enc_idx]
								apply_live_stream_settings(app_s)
							}
						}

						ui.hairline(ctx, 0)
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 6, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
							ui.section_label(ctx, config.tr(lang, .Encoder_Advanced_Upper))
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
							rst_sig := ui.icon_button(ctx, "##sh_enc_rst", ui.ICON_REFRESH_CW, .Ghost, m.control_h)
							if ui.hovering(rst_sig) {
								ui.tooltip(ctx, rst_sig.key, config.tr(lang, .Encoder_Reset_Defaults))
							}
							if ui.clicked(rst_sig) {
								config.reset_encoder_defaults(&app_s.cfg.stream, app_s.cfg.stream.encoder)
								apply_live_stream_settings(app_s)
							}
						}

						enc_tip_label :: proc(ctx: ^ui.Context, id, label, tip: string) {
							m := ui.metrics(ctx)
							p := ui.palette(ctx)
							lk, _ := ui.key_from_string(id)
							ls := ui.signal_from_key(ctx, lk)
							if clay.UI(ui.clay_id(lk))({layout = {sizing = {width = clay.SizingFit(), height = clay.SizingFit()}}}) {
								clay.TextDynamic(label, clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_xs})
							}
							if ui.hovering(ls) {
								ui.tooltip(ctx, lk, tip)
							}
						}

						switch app_s.cfg.stream.encoder {
						case .Auto:
						case .Nvenc:
							enc_tip_label(ctx, "##sh_nv_pre_lbl", config.tr(lang, .Encoder_Preset_Label), config.tr(lang, .Tip_Nvenc_Preset))
							nv_presets := [7]string{config.tr(lang, .Nvenc_P1_Fastest), "P2", "P3", config.tr(lang, .Nvenc_P4_Balanced), "P5", "P6", config.tr(lang, .Nvenc_P7_Best)}
							if ui.select(ctx, "##sh_nv_pre", nv_presets[:], &app_s.cfg.stream.nvenc_preset, &app_s.open_select_key, full_width = true) {
								apply_live_stream_settings(app_s)
							}
							enc_tip_label(ctx, "##sh_nv_rc_lbl", config.tr(lang, .Encoder_Rc_Label), config.tr(lang, .Tip_Nvenc_Rc))
							if ui.segmented_control(ctx, "##sh_nv_rc", []string{"CBR", "VBR"}, &app_s.cfg.stream.nvenc_rc, full_width = true) {
								apply_live_stream_settings(app_s)
							}
							enc_tip_label(ctx, "##sh_nv_mp_lbl", config.tr(lang, .Encoder_Multipass_Label), config.tr(lang, .Tip_Nvenc_Multipass))
							mp_opts := [3]string{config.tr(lang, .Multipass_Single), config.tr(lang, .Multipass_Qres), config.tr(lang, .Multipass_Fullres)}
							if ui.segmented_control(ctx, "##sh_nv_mp", mp_opts[:], &app_s.cfg.stream.nvenc_multipass, full_width = true) {
								apply_live_stream_settings(app_s)
							}
							nv_aq_sig := ui.checkbox(ctx, fmt.tprintf("%s##sh_nv_aq", config.tr(lang, .Encoder_Spatial_Aq)), &app_s.cfg.stream.nvenc_aq)
							if ui.hovering(nv_aq_sig) { ui.tooltip(ctx, nv_aq_sig.key, config.tr(lang, .Tip_Nvenc_Aq)) }
							if .Commit in nv_aq_sig.flags {
								apply_live_stream_settings(app_s)
							}
						case .Amf:
							enc_tip_label(ctx, "##sh_amf_q_lbl", config.tr(lang, .Encoder_Quality_Label), config.tr(lang, .Tip_Amf_Quality))
							amf_quals := [3]string{config.tr(lang, .Amf_Speed), config.tr(lang, .Amf_Balanced), config.tr(lang, .Amf_Quality)}
							if ui.segmented_control(ctx, "##sh_amf_q", amf_quals[:], &app_s.cfg.stream.amf_quality, full_width = true) {
								apply_live_stream_settings(app_s)
							}
							enc_tip_label(ctx, "##sh_amf_rc_lbl", config.tr(lang, .Encoder_Rc_Label), config.tr(lang, .Tip_Amf_Rc))
							amf_rcs := [3]string{"CBR", config.tr(lang, .Amf_Rc_Vbr_Latency), config.tr(lang, .Amf_Rc_Vbr_Peak)}
							if ui.select(ctx, "##sh_amf_rc", amf_rcs[:], &app_s.cfg.stream.amf_rc, &app_s.open_select_key, full_width = true) {
								apply_live_stream_settings(app_s)
							}
							amf_pa_sig := ui.checkbox(ctx, fmt.tprintf("%s##sh_amf_pa", config.tr(lang, .Encoder_Preanalysis)), &app_s.cfg.stream.amf_preanalysis)
							if ui.hovering(amf_pa_sig) { ui.tooltip(ctx, amf_pa_sig.key, config.tr(lang, .Tip_Amf_Preanalysis)) }
							if .Commit in amf_pa_sig.flags {
								apply_live_stream_settings(app_s)
							}
						case .Qsv:
							enc_tip_label(ctx, "##sh_qsv_pre_lbl", config.tr(lang, .Encoder_Preset_Label), config.tr(lang, .Tip_Qsv_Preset))
							qsv_presets := [4]string{config.tr(lang, .Enc_Veryfast), config.tr(lang, .Enc_Faster), config.tr(lang, .Enc_Fast), config.tr(lang, .Enc_Medium)}
							if ui.select(ctx, "##sh_qsv_pre", qsv_presets[:], &app_s.cfg.stream.qsv_preset, &app_s.open_select_key, full_width = true) {
								apply_live_stream_settings(app_s)
							}
							qsv_la_sig := ui.checkbox(ctx, fmt.tprintf("%s##sh_qsv_la", config.tr(lang, .Encoder_Lookahead)), &app_s.cfg.stream.qsv_lookahead)
							if ui.hovering(qsv_la_sig) { ui.tooltip(ctx, qsv_la_sig.key, config.tr(lang, .Tip_Qsv_Lookahead)) }
							if .Commit in qsv_la_sig.flags {
								apply_live_stream_settings(app_s)
							}
						case .Software:
							enc_tip_label(ctx, "##sh_sw_pre_lbl", config.tr(lang, .Encoder_Preset_Label), config.tr(lang, .Tip_Sw_Preset))
							sw_presets := [5]string{config.tr(lang, .Sw_Ultrafast), config.tr(lang, .Sw_Superfast), config.tr(lang, .Enc_Veryfast), config.tr(lang, .Enc_Faster), config.tr(lang, .Enc_Fast)}
							if ui.select(ctx, "##sh_sw_pre", sw_presets[:], &app_s.cfg.stream.sw_preset, &app_s.open_select_key, full_width = true) {
								apply_live_stream_settings(app_s)
							}
							enc_tip_label(ctx, "##sh_sw_thr_lbl", config.tr(lang, .Encoder_Threads_Label), config.tr(lang, .Tip_Sw_Threads))
							thr_vals := [7]int{0, 1, 2, 3, 4, 6, 8}
							thr_idx := 0
							for tv, ti in thr_vals {
								if tv == app_s.cfg.stream.software_encode_threads { thr_idx = ti; break }
							}
							if ui.select(ctx, "##sh_sw_thr", []string{"Auto", "1", "2", "3", "4", "6", "8"}, &thr_idx, &app_s.open_select_key, full_width = true) {
								app_s.cfg.stream.software_encode_threads = thr_vals[thr_idx]
								apply_live_stream_settings(app_s)
							}
						}

					case 2:
						// Tab 2: Playback (Buffer in 100 ms steps; custom header with hover hint + inline reset over full-width track)
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = u16(max(math.round(4 * m.scale), 2)), layoutDirection = .TopToBottom}}) {
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 6, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
								buf_lbl_key, _ := ui.key_from_string("##sh_buf_lbl")
								buf_lbl_sig := ui.signal_from_key(ctx, buf_lbl_key)
								if clay.UI(ui.clay_id(buf_lbl_key))({layout = {sizing = {width = clay.SizingFit(), height = clay.SizingFit()}}}) {
									clay.TextDynamic(config.tr(lang, .Playback_Buffer_Upper), clay.TextElementConfig{
										textColor = p.text_secondary,
										fontSize  = m.font_size_sm,
									})
								}
								if ui.hovering(buf_lbl_sig) {
									ui.tooltip(ctx, buf_lbl_key, config.tr(lang, .Playback_Buffer_Hint))
								}
								if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
								clay.TextDynamic(fmt.tprintf("%d ms", app_s.cfg.playback.buffer_ms), clay.TextElementConfig{
									textColor = p.text_primary,
									fontId    = ui.FONT_ID_MONO,
									fontSize  = m.font_size_md,
								})
								has_buf := app_s.cfg.playback.buffer_ms > 0
								ui.push_disabled(ctx, !has_buf)
								rst_sig := ui.icon_button(ctx, "##sh_buf_rst", ui.ICON_REFRESH_CW, .Ghost, math.round(20 * m.scale))
								ui.pop_disabled(ctx)
								if has_buf && ui.hovering(rst_sig) {
									ui.tooltip(ctx, rst_sig.key, config.tr(lang, .Reset))
								}
								if has_buf && ui.clicked(rst_sig) {
									app_s.buffer_ms_f = 0
									app_s.cfg.playback.buffer_ms = 0
									net.session_set_playback_delay_ms(&app_s.session, 0)
									app.audio_runtime_set_buffer_ms(&app_s.audio_rt, max(app_s.cfg.audio.playback_buffer_ms, u32(30)))
								}
							}
							if ui.slider(ctx, "##sh_buf", "", &app_s.buffer_ms_f, 0, 1000, " ms", 0, wheel_step = 100, show_header = false) {
								snapped := clamp(int(math.round(f64(app_s.buffer_ms_f) / 100.0)) * 100, 0, 1000)
								app_s.buffer_ms_f = f32(snapped)
								app_s.cfg.playback.buffer_ms = u32(snapped)
								net.session_set_playback_delay_ms(&app_s.session, app_s.cfg.playback.buffer_ms)
								mixer_buf := app_s.cfg.playback.buffer_ms > 0 ? u32(10) : max(app_s.cfg.audio.playback_buffer_ms, u32(30))
								app.audio_runtime_set_buffer_ms(&app_s.audio_rt, mixer_buf)
							}
						}
					}
				}
			}
		}

		ui.hairline(ctx, 0)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##sh_cancel", config.tr(lang, .Cancel)), .Ghost)) {
				app_s.active_dialog = .None
			}
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}

			settings_changed := app_s.cfg.stream != app_s.share_init_stream ||
				app_s.cfg.audio != app_s.share_init_audio ||
				app_s.cfg.playback != app_s.share_init_playback ||
				app_s.cfg.audio_exclusions.enabled != app_s.share_init_excl_enabled

			pub_active := app.video_publisher_stats(&app_s.publisher, context.temp_allocator).active
			has_selected_source := (app_s.picker_tab == 2 && app_s.selected_source_idx >= 0 && app_s.selected_source_idx < len(app_s.cfg.share_groups)) ||
				(app_s.picker_tab != 2 && app_s.selected_source_idx >= 0 && app_s.selected_source_idx < len(app_s.picker_sources))
			btn_lbl := (pub_active && has_selected_source) ? config.tr(lang, .Switch_Screen) : config.tr(lang, .Start_Sharing)

			save_clicked := false
			go_clicked := false
			if ui.button_group(ctx, "##sh_footer_grp") {
				ui.push_disabled(ctx, !settings_changed)
				save_sig := ui.button(ctx, fmt.tprintf("%s##sh_save", config.tr(lang, .Save)), .Secondary, ui.ICON_SAVE)
				ui.pop_disabled(ctx)
				save_clicked = settings_changed && ui.clicked(save_sig)

				go_sig := ui.button(ctx, fmt.tprintf("%s##sh_go", btn_lbl), .Secondary, ui.ICON_MONITOR)
				go_clicked = ui.clicked(go_sig)
			}

			if save_clicked {
				persist_config_now(app_s)
				apply_live_stream_settings(app_s)
				app_s.share_init_stream = app_s.cfg.stream
				app_s.share_init_audio = app_s.cfg.audio
				app_s.share_init_playback = app_s.cfg.playback
				app_s.share_init_excl_enabled = app_s.cfg.audio_exclusions.enabled
				app_s.active_dialog = .None
			}

			if go_clicked {
				persist_config_now(app_s)
				if has_selected_source {
					app_s.stream_bitrate_dirty = false
					excl := app_s.cfg.audio_exclusions.enabled ? app_s.cfg.audio_exclusions.processes[:] : nil
					if app_s.picker_tab == 2 {
						gi := clamp(app_s.selected_source_idx, 0, len(app_s.cfg.share_groups) - 1)
						if gi >= 0 && gi < len(app_s.cfg.share_groups) {
							app.video_publisher_start_group(&app_s.publisher, gi, app_s.cfg.share_groups[gi], app_s.cfg.stream, app_s.cfg.audio, excl)
							app_s.active_dialog = .None
						}
					} else if app_s.selected_source_idx >= 0 && app_s.selected_source_idx < len(app_s.picker_sources) {
						chosen := app_s.picker_sources[app_s.selected_source_idx]
						if gi, in_grp := platform.find_group_for_source(app_s.cfg.share_groups[:], chosen); in_grp {
							// Auto-promote windowed apps belonging to a Share Group (e.g. LeagueClientUx.exe -> League of Legends)
							app.video_publisher_start_group(&app_s.publisher, gi, app_s.cfg.share_groups[gi], app_s.cfg.stream, app_s.cfg.audio, excl)
						} else {
							app.video_publisher_start_source(&app_s.publisher, chosen, app_s.cfg.stream, app_s.cfg.audio, excl)
						}
						app_s.active_dialog = .None
					}
				}
			}
		}
	}
	if !open && app_s.active_dialog == .Share {
		if app_s.stream_bitrate_dirty { apply_live_stream_settings(app_s) }
		app_s.active_dialog = .None
	}
}

render_settings_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	open := app_s.active_dialog == .Settings
	modal_w: f32 = 925

	if ui.modal_dialog(ctx, "##settings_modal", config.tr(lang, .Settings), &open, modal_w) {
		body_h := min(math.round(600 * m.scale), max(ctx.window_h - math.round(160 * m.scale), math.round(280 * m.scale)))
		pane_gap := u16(max(math.round(12 * m.scale), 8))
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(body_h)},
				layoutDirection = .LeftToRight,
			},
		}) {
			// Vertical sidebar tabs matching Rust dialogs.rs lines 549-596
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingFixed(math.round(148 * m.scale) + f32(pane_gap)), height = clay.SizingGrow()},
					padding         = {right = pane_gap},
					childGap        = 2,
					layoutDirection = .TopToBottom,
				},
			}) {
				tab_titles := [5]config.Tr_Key{.Tab_Profile, .Tab_Appearance, .Tab_Share_Groups, .Tab_System, .Tab_Diagnostics}
				tab_icons := [5]rune{ui.ICON_USER, ui.ICON_PALETTE, ui.ICON_LAYERS, ui.ICON_SLIDERS_HORIZONTAL, ui.ICON_TERMINAL}
				for tk, ti in tab_titles {
					if ui.clicked(ui.sidebar_nav_item(ctx, fmt.tprintf("%s##stab_%d", config.tr(lang, tk), ti), tab_icons[ti], app_s.settings_tab == ti)) {
						app_s.settings_tab = ti
						app_s.open_select_key = 0
						app_s.signaling_revealed = false
						app_s.settings_scroll = {}
						close_all_theme_pickers(app_s)
					}
				}
			}

			if clay.UI()({
				layout = {sizing = {width = clay.SizingFixed(1), height = clay.SizingGrow()}},
				backgroundColor = p.border_default,
			}) {}

			if clay.UI()({
				layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}, layoutDirection = .TopToBottom},
			}) {
				if ui.scroll_area(ctx, "##settings_scroll", &app_s.settings_scroll, 0) {
					if clay.UI()({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
							padding         = {left = pane_gap},
							childGap        = u16(m.gap),
							layoutDirection = .TopToBottom,
						},
					}) {
					switch app_s.settings_tab {
					case 0: // Profile
						if ui.card(ctx) {
							if clay.UI()({
								layout = {
									sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
									padding         = clay.PaddingAll(u16(m.pad_x)),
									childGap        = u16(max(math.round(6 * m.scale), 4)),
									layoutDirection = .TopToBottom,
								},
							}) {
								ui.section_label(ctx, config.tr(lang, .Display_Name_Upper))
								nsig := ui.line_edit(ctx, "##set_name", &app_s.profile_name_input, config.tr(lang, .Name_Placeholder))
								if .Commit in nsig.flags {
									nv := strings.trim_space(ui.line_edit_str(&app_s.profile_name_input))
									if len(nv) > 0 {
										delete(app_s.cfg.username)
										app_s.cfg.username = strings.clone(nv)
										ui.line_edit_set(&app_s.name_input, nv)
										net.session_set_username(&app_s.session, nv)
										observe_local_profile_name(app_s, nv)
										persist_config_now(app_s)
									}
								}
							}

							ui.hairline(ctx)
							if clay.UI()({
								layout = {
									sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
									padding         = {left = u16(m.pad_x), right = u16(m.pad_x), top = u16(math.round(24 * m.scale)), bottom = u16(math.round(24 * m.scale))},
									childGap        = u16(math.round(14 * m.scale)),
									childAlignment  = {x = .Center},
									layoutDirection = .TopToBottom,
								},
							}) {
								disp := len(strings.trim_space(app_s.cfg.username)) > 0 ? app_s.cfg.username : "You"
								_ = ui.avatar(ctx, "##set_av_prev", app_s.avatar_tex, initials_for(disp), math.round(128 * m.scale), app_s.avatar_uv)
								has_av := app_s.avatar_tex != ui.TEXTURE_INVALID
								if ui.button_group(ctx, "##set_av_grp") {
									chg_sig := ui.icon_button(ctx, "##set_chg_av", ui.ICON_UPLOAD, .Secondary, m.control_h)
									if ui.hovering(chg_sig) { ui.tooltip(ctx, chg_sig.key, config.tr(lang, .Change_Avatar)) }
									if ui.clicked(chg_sig) {
										open_avatar_file_picker(app_s, .Settings)
									}

									ui.push_disabled(ctx, !has_av)
									crop_sig := ui.icon_button(ctx, "##set_crop_av", ui.ICON_IMAGE, .Secondary, m.control_h)
									ui.pop_disabled(ctx)
									if has_av && ui.hovering(crop_sig) { ui.tooltip(ctx, crop_sig.key, config.tr(lang, .Avatar_Crop_Title)) }
									if has_av && ui.clicked(crop_sig) {
										app_s.crop_return_dialog = .Settings
										app_s.active_dialog = .Crop
									}

									ui.push_disabled(ctx, !has_av)
									rm_sig := ui.icon_button(ctx, "##set_rm_av", ui.ICON_TRASH_2, .Secondary, m.control_h)
									ui.pop_disabled(ctx)
									if has_av && ui.hovering(rm_sig) { ui.tooltip(ctx, rm_sig.key, config.tr(lang, .Remove)) }
									if has_av && ui.clicked(rm_sig) {
										remove_avatar(app_s)
									}
								}
							}
						}

					case 1: // Appearance
						render_appearance_settings(app_s, ctx)

					case 2: // Share Groups + Audio Exclusions
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = u16(max(math.round(6 * m.scale), 4)), childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
							has_groups := len(app_s.cfg.share_groups) > 0
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {
								if has_groups {
									grp_names := make([]string, len(app_s.cfg.share_groups), context.temp_allocator)
									for g, gi in app_s.cfg.share_groups { grp_names[gi] = g.name }
									if ui.select(ctx, "##grp_sel", grp_names, &app_s.selected_group_idx, &app_s.open_select_key, full_width = true) {
										ui.line_edit_set(&app_s.group_name_input, app_s.cfg.share_groups[app_s.selected_group_idx].name)
									}
								} else {
									empty_opts := [1]string{config.tr(lang, .None_Label)}
									dummy_idx := 0
									ui.push_disabled(ctx, true)
									_ = ui.select(ctx, "##grp_sel_empty", empty_opts[:], &dummy_idx, &app_s.open_select_key, full_width = true)
									ui.pop_disabled(ctx)
								}
							}
							if ui.button_group(ctx, "##grp_actions") {
								new_sig := ui.icon_button(ctx, "##grp_new", ui.ICON_PLUS, .Secondary, m.control_h)
								if ui.hovering(new_sig) { ui.tooltip(ctx, new_sig.key, config.tr(lang, .New_Group)) }
								if ui.clicked(new_sig) {
									def_grp := config.tr(lang, .Custom_Group_Default)
									g := config.Share_Group{
										name            = strings.clone(def_grp),
										processes       = make([dynamic]string),
										audio_processes = make([dynamic]string),
									}
									append(&app_s.cfg.share_groups, g)
									app_s.selected_group_idx = len(app_s.cfg.share_groups) - 1
									ui.line_edit_set(&app_s.group_name_input, def_grp)
									persist_config_now(app_s)
								}

								can_del := len(app_s.cfg.share_groups) > 0
								ui.push_disabled(ctx, !can_del)
								del_sig := ui.icon_button(ctx, "##grp_del", ui.ICON_TRASH_2, .Secondary, m.control_h)
								ui.pop_disabled(ctx)
								if can_del && ui.hovering(del_sig) { ui.tooltip(ctx, del_sig.key, config.tr(lang, .Delete_Group)) }
								if can_del && ui.clicked(del_sig) {
									idx := clamp(app_s.selected_group_idx, 0, len(app_s.cfg.share_groups) - 1)
									config.destroy_share_group(&app_s.cfg.share_groups[idx])
									ordered_remove(&app_s.cfg.share_groups, idx)
									app_s.selected_group_idx = max(0, min(idx, len(app_s.cfg.share_groups) - 1))
									if len(app_s.cfg.share_groups) > 0 {
										ui.line_edit_set(&app_s.group_name_input, app_s.cfg.share_groups[app_s.selected_group_idx].name)
									}
									persist_config_now(app_s)
								}
							}
						}
						if len(app_s.cfg.share_groups) > 0 {
							cur_g := &app_s.cfg.share_groups[app_s.selected_group_idx]
							if ui.card(ctx) {
								if clay.UI()({
									layout = {
										sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
										padding         = clay.PaddingAll(u16(m.pad_x)),
										childGap        = u16(m.gap),
										layoutDirection = .TopToBottom,
									},
								}) {
									ui.section_label(ctx, config.tr(lang, .Group_Name_Upper))
									g_sig := ui.line_edit(ctx, "##grp_name_ed", &app_s.group_name_input, config.tr(lang, .Group_Name_Upper))
									if .Commit in g_sig.flags {
										nv := strings.trim_space(ui.line_edit_str(&app_s.group_name_input))
										if len(nv) > 0 {
											delete(cur_g.name)
											cur_g.name = strings.clone(nv)
											persist_config_now(app_s)
										}
									}
									ui.section_label(ctx, config.tr(lang, .Priority_Procs_Upper))
									rl_res := ui.reorderable_list_ex(ctx, "##grp_procs_rl", cur_g.processes[:], ui.Reorderable_List_Options{
										show_index        = true,
										show_move_buttons = true,
										show_remove       = true,
										empty_text        = config.tr(lang, .No_Processes),
									})
									if rl_res.moved_from >= 0 && rl_res.moved_to >= 0 && rl_res.moved_from != rl_res.moved_to &&
									   rl_res.moved_from < len(cur_g.processes) && rl_res.moved_to < len(cur_g.processes) {
										tmp := cur_g.processes[rl_res.moved_from]
										if rl_res.moved_to > rl_res.moved_from {
											for k := rl_res.moved_from; k < rl_res.moved_to; k += 1 {
												cur_g.processes[k] = cur_g.processes[k + 1]
											}
										} else {
											for k := rl_res.moved_from; k > rl_res.moved_to; k -= 1 {
												cur_g.processes[k] = cur_g.processes[k - 1]
											}
										}
										cur_g.processes[rl_res.moved_to] = tmp
										persist_config_now(app_s)
									}
									if rl_res.removed_idx >= 0 && rl_res.removed_idx < len(cur_g.processes) {
										delete(cur_g.processes[rl_res.removed_idx])
										ordered_remove(&cur_g.processes, rl_res.removed_idx)
										persist_config_now(app_s)
									}
									if clay.UI()({
										layout = {
											sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
											childGap        = u16(m.gap),
											childAlignment  = {y = .Center},
											layoutDirection = .LeftToRight,
										},
									}) {
										le_sig := ui.line_edit(ctx, "##grp_procs_add", &app_s.grp_proc_input, config.tr(lang, .Procs_Placeholder))
										add_sig := ui.button(ctx, "##grp_procs_add_btn", .Secondary, ui.ICON_PLUS, "+")
										if ui.hovering(add_sig) { ui.tooltip(ctx, add_sig.key, config.tr(lang, .Add_Label)) }
										if (.Commit in le_sig.flags) || ui.clicked(add_sig) {
											val := strings.trim_space(ui.line_edit_str(&app_s.grp_proc_input))
											if len(val) > 0 {
												append(&cur_g.processes, strings.clone(val))
												ui.line_edit_set(&app_s.grp_proc_input, "")
												persist_config_now(app_s)
											}
										}
									}

									lbl_key, _ := ui.key_from_string("##extra_audio_lbl")
									lbl_sig := ui.signal_from_key(ctx, lbl_key)
									if clay.UI(ui.clay_id(lbl_key))({layout = {sizing = {width = clay.SizingFit(), height = clay.SizingFit()}, padding = {top = 4, bottom = 2}}}) {
										ui.section_label(ctx, config.tr(lang, .Extra_Audio_Upper))
									}
									if ui.hovering(lbl_sig) {
										ui.tooltip(ctx, lbl_key, config.tr(lang, .Extra_Audio_Tooltip))
									}
									sub_a, rem_a := ui.tag_input(ctx, "##grp_aud_ti", cur_g.audio_processes[:], &app_s.grp_aud_input, "RiotClientServices.exe", "")
									if sub_a {
										val := strings.trim_space(ui.line_edit_str(&app_s.grp_aud_input))
										if len(val) > 0 {
											append(&cur_g.audio_processes, strings.clone(val))
											ui.line_edit_set(&app_s.grp_aud_input, "")
											persist_config_now(app_s)
										}
									}
									if rem_a >= 0 && rem_a < len(cur_g.audio_processes) {
										delete(cur_g.audio_processes[rem_a])
										ordered_remove(&cur_g.audio_processes, rem_a)
										persist_config_now(app_s)
									}
								}
							}
						}

						if ui.card(ctx) {
							if clay.UI()({
								layout = {
									sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
									padding         = clay.PaddingAll(u16(m.pad_x)),
									childGap        = u16(m.gap),
									layoutDirection = .TopToBottom,
								},
							}) {
								ui.section_label(ctx, config.tr(lang, .Audio_Exclusions_Upper))
								sub_ex, rem_ex := ui.tag_input(ctx, "##excl_tags", app_s.cfg.audio_exclusions.processes[:], &app_s.excl_tag_input, config.tr(lang, .Exclusions_Placeholder), "")
								if sub_ex {
									val := strings.trim_space(ui.line_edit_str(&app_s.excl_tag_input))
									if len(val) > 0 {
										append(&app_s.cfg.audio_exclusions.processes, strings.clone(val))
										ui.line_edit_set(&app_s.excl_tag_input, "")
										persist_config_now(app_s)
									}
								}
								if rem_ex >= 0 && rem_ex < len(app_s.cfg.audio_exclusions.processes) {
									delete(app_s.cfg.audio_exclusions.processes[rem_ex])
									ordered_remove(&app_s.cfg.audio_exclusions.processes, rem_ex)
									persist_config_now(app_s)
								}
							}
						}

					case 3: // System (Network + Application)
						ui.section_label(ctx, config.tr(lang, .Network_Upper))
						if ui.card(ctx) {
							if clay.UI()({
								layout = {
									sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
									padding         = clay.PaddingAll(u16(m.pad_x)),
									childGap        = u16(max(math.round(6 * m.scale), 4)),
									layoutDirection = .TopToBottom,
								},
							}) {
								ui.section_label(ctx, config.tr(lang, .Signaling_Server_Upper))
								if ui.veil(ctx, "##set_srv_veil", &app_s.signaling_revealed, config.tr(lang, .Click_To_Reveal), true) {
									ssig := ui.line_edit(ctx, "##set_srv", &app_s.server_input, config.tr(lang, .Server_Placeholder))
									if .Commit in ssig.flags {
										sv := strings.trim_space(ui.line_edit_str(&app_s.server_input))
										if len(sv) > 0 {
											delete(app_s.cfg.signaling_url)
											app_s.cfg.signaling_url = strings.clone(sv)
											net.session_set_signaling_url(&app_s.session, sv)
											persist_config_now(app_s)
										}
									}
								}
							}

							ui.hairline(ctx)
							if ui.settings_row(ctx, config.tr(lang, .Firewall_Label), "") {
								if clay.UI()({layout = {sizing = {width = clay.SizingFit(), height = clay.SizingFit()}, childGap = 8, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
									fw_msg := config.tr(lang, .Firewall_Unknown)
									fw_icon := ui.ICON_SHIELD
									fw_col := p.text_muted
									if app_s.fw_status.checked {
										if app_s.fw_status.configured {
											fw_msg = config.tr(lang, .Firewall_Ok)
											fw_icon = ui.ICON_CHECK
											fw_col = p.text_secondary
										} else {
											fw_msg = config.tr(lang, .Firewall_Missing)
											fw_icon = ui.ICON_TRIANGLE_ALERT
											fw_col = p.danger
										}
									}
									fw_ic_key, _ := ui.key_from_string("##fw_status_ic")
									fw_ic_sig := ui.signal_from_key(ctx, fw_ic_key)
									if clay.UI(ui.clay_id(fw_ic_key))({
										layout = {
											sizing         = {width = clay.SizingFixed(math.round(24 * m.scale)), height = clay.SizingFixed(m.control_h)},
											childAlignment = {x = .Center, y = .Center},
										},
									}) {
										ui.icon(ctx, fw_icon, m.font_size_md, fw_col)
									}
									if ui.hovering(fw_ic_sig) {
										ui.tooltip(ctx, fw_ic_key, fw_msg)
									}

									if ui.clicked(ui.button(ctx, fmt.tprintf("%s##fw_cfg", config.tr(lang, .Configure_Short)), .Secondary)) && !app_s.smoke_test {
										app_s.active_dialog = .None
										app_s.fw_modal_open = true
										if !app_s.fw_status.checked { start_firewall_check(app_s, false) }
									}
								}
							}
						}

						ui.section_label(ctx, config.tr(lang, .App_Upper))
						if ui.card(ctx) {
							if ui.settings_row(ctx, config.tr(lang, .Language_Label), "") {
								if clay.UI()({layout = {sizing = {width = clay.SizingFixed(math.round(240 * m.scale))}}}) {
									if ui.select(ctx, "##set_lang", []string{"English", "Português (Brasil)"}, &app_s.lang_idx, &app_s.open_select_key, full_width = true) {
										app_s.cfg.language = app_s.lang_idx == 1 ? .Pt_Br : .English
										persist_config_now(app_s)
									}
								}
							}
							ui.hairline(ctx)
							if ui.settings_row(ctx, config.tr(lang, .Process_Priority_Label), "") {
								if clay.UI()({layout = {sizing = {width = clay.SizingFixed(math.round(240 * m.scale))}}}) {
									if ui.select(ctx, "##set_prio", []string{config.tr(lang, .Priority_Above_Normal), config.tr(lang, .Priority_Normal)}, &app_s.prio_idx, &app_s.open_select_key, full_width = true) {
										app_s.cfg.process_priority = app_s.prio_idx == 0 ? .Above_Normal : .Normal
										_ = platform.apply_process_priority(app_s.cfg.process_priority)
										persist_config_now(app_s)
									}
								}
							}
							ui.hairline(ctx)
							if ui.settings_row(ctx, config.tr(lang, .Updates_Label), ui.frame_fmt(ctx, "v%s", ops.APP_VERSION)) {
								if ui.clicked(ui.button(ctx, fmt.tprintf("%s##set_upd", config.tr(lang, .Firewall_Check)), .Secondary, ui.ICON_REFRESH_CW)) && !app_s.smoke_test {
									ops.updater_check_async(&app_s.updater, false)
									app_s.active_dialog = .Update
								}
							}
						}

					case 4: // Diagnostics
						if .Commit in ui.checkbox(ctx, fmt.tprintf("%s##diag_rem", config.tr(lang, .Allow_Remote_Diag)), &app_s.cfg.allow_remote_diagnostics).flags {
							persist_config_now(app_s)
						}
						if .Commit in ui.checkbox(ctx, fmt.tprintf("%s##diag_log", config.tr(lang, .Logging_Enabled)), &app_s.cfg.logging_enabled).flags {
							ops.diag_logger_set_enabled(&app_s.diag_logger, app_s.cfg.logging_enabled)
							persist_config_now(app_s)
						}
						ui.hairline(ctx, 0)
						runs := ops.list_recent_runs(app_s.data_dir, context.temp_allocator)
						if len(app_s.diag_logger.run_id) > 0 {
							for r, ri in runs {
								if r.id == app_s.diag_logger.run_id && ri > 0 {
									cur := runs[ri]
									for k := ri; k > 0; k -= 1 { runs[k] = runs[k - 1] }
									runs[0] = cur
									break
								}
							}
						}
						if len(runs) == 0 {
							clay.TextDynamic(config.tr(lang, .No_Diag_Runs), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})
						}
						for r, ri in runs {
							id_key, _ := ui.key_from_string(fmt.tprintf("##diag_run_%d", ri))
							id_sig := ui.signal_from_key(ctx, id_key, false, false, false, false)
							avail_id_w := ui.rect_width(id_sig.rect) > 1 ? ui.rect_width(id_sig.rect) : max(modal_w - 420, 200)
							disp_id := truncate_to_width(ctx, r.id, avail_id_w, m.font_size_sm, ui.FONT_ID_MONO)
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
								if clay.UI(ui.clay_id(id_key))({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}}, clip = {horizontal = true}}) {
									clay.TextDynamic(disp_id, clay.TextElementConfig{textColor = p.text_primary, fontId = ui.FONT_ID_MONO, fontSize = m.font_size_sm, wrapMode = .None})
								}
								if disp_id != r.id && (.Mouse_Over in id_sig.flags) {
									ui.tooltip(ctx, id_key, r.id)
								}
								if ui.clicked(ui.button(ctx, fmt.tprintf("%s##dsave_%d", config.tr(lang, .Save_Jsonl), ri), .Secondary)) {
									dest, _ := filepath.join({app_s.data_dir, fmt.tprintf("%s.jsonl", r.id)}, context.temp_allocator)
									if ops.export_run_jsonl(app_s.data_dir, r.id, dest) {
										ui.toast_push(&app_s.toasts, config.tr(lang, .Tab_Diagnostics), dest, .Success)
									}
								}
								if ui.clicked(ui.button(ctx, fmt.tprintf("%s##dcopy_%d", config.tr(lang, .Copy_Log_File), ri), .Ghost)) {
									if ops.copy_file_to_clipboard(r.jsonl_path) {
										ui.toast_push(&app_s.toasts, config.tr(lang, .Tab_Diagnostics), config.tr(lang, .Copied_To_Clipboard), .Success)
									}
								}
							}
						}
					}
					}
				}
			}
		}

		ui.hairline(ctx, 0)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
			clay.TextDynamic(
				ui.frame_fmt(ctx, "P2PShare v%s", ops.APP_VERSION),
				clay.TextElementConfig{
					textColor = p.text_muted,
					fontSize  = m.font_size_sm,
				},
			)
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##set_close", config.tr(lang, .Close)), .Secondary)) {
				nv := strings.trim_space(ui.line_edit_str(&app_s.profile_name_input))
				if len(nv) > 0 && nv != app_s.cfg.username {
					delete(app_s.cfg.username)
					app_s.cfg.username = strings.clone(nv)
					ui.line_edit_set(&app_s.name_input, nv)
					net.session_set_username(&app_s.session, nv)
					observe_local_profile_name(app_s, nv)
				}
				sv := strings.trim_space(ui.line_edit_str(&app_s.server_input))
				if len(sv) > 0 && sv != app_s.cfg.signaling_url {
					delete(app_s.cfg.signaling_url)
					app_s.cfg.signaling_url = strings.clone(sv)
					net.session_set_signaling_url(&app_s.session, sv)
				}
				persist_config_now(app_s)
				app_s.signaling_revealed = false
				app_s.active_dialog = .None
				close_all_theme_pickers(app_s)
			}
		}
	}
	if !open && app_s.active_dialog == .Settings {
		app_s.signaling_revealed = false
		app_s.active_dialog = .None
		close_all_theme_pickers(app_s)
	}
}

render_crop_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	open := app_s.active_dialog == .Crop
	ret_dlg := app_s.crop_return_dialog == .Onboarding ? Active_Dialog.Onboarding : Active_Dialog.Settings

	if ui.modal_dialog(ctx, "##crop_modal", config.tr(lang, .Avatar_Crop_Title), &open, 500) {
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##crop_pick", config.tr(lang, .Choose_Image)), .Secondary)) {
				open_avatar_file_picker(app_s, ret_dlg)
			}
		}
		uv_rect, uv_changed := ui.avatar_upload(ctx, "##crop_widget", app_s.avatar_tex, &app_s.avatar_crop, 112)
		if uv_changed { app_s.avatar_uv = uv_rect }

		ui.hairline(ctx, 0)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, layoutDirection = .LeftToRight}}) {
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##crop_back", config.tr(lang, .Back)), .Ghost)) {
				app_s.active_dialog = ret_dlg
			}
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##crop_apply", config.tr(lang, .Apply)), .Primary)) {
				_ = save_cropped_avatar(app_s)
				app_s.active_dialog = ret_dlg
			}
		}
	}
	if !open && app_s.active_dialog == .Crop { app_s.active_dialog = ret_dlg }
}

open_peer_avatar_in_default_app :: proc(app_s: ^App_State, peer_id: string, is_local: bool) {
	if app_s.smoke_test { return }
	if is_local {
		cand := ""
		if len(app_s.cfg.avatar) > 0 {
			if filepath.is_abs(app_s.cfg.avatar) {
				cand = app_s.cfg.avatar
			} else if len(app_s.exe_dir_path) > 0 {
				cand, _ = filepath.join({app_s.exe_dir_path, app_s.cfg.avatar}, context.temp_allocator)
			}
		}
		if (len(cand) == 0 || !os.exists(cand)) && len(app_s.data_dir) > 0 {
			cand, _ = filepath.join({app_s.data_dir, "profile", "avatar.png"}, context.temp_allocator)
		}
		if len(cand) > 0 && os.exists(cand) {
			_ = ops.open_file_in_default_app(cand)
		}
		return
	}
	if len(app_s.data_dir) == 0 || len(peer_id) == 0 { return }
	bytes, _, ok := net.session_copy_peer_avatar(&app_s.session, peer_id, context.temp_allocator)
	if !ok || len(bytes) < 12 { return }
	ext := "jpg"
	if len(bytes) >= 8 && bytes[0] == 0x89 && bytes[1] == 'P' && bytes[2] == 'N' && bytes[3] == 'G' {
		ext = "png"
	}
	cache_dir, _ := filepath.join({app_s.data_dir, "profile", "cache"}, context.temp_allocator)
	_ = os.make_directory_all(cache_dir)
	short_id := len(peer_id) >= 16 ? peer_id[:16] : peer_id
	dest, _ := filepath.join({cache_dir, fmt.tprintf("avatar_%s.%s", short_id, ext)}, context.temp_allocator)
	if os.write_entire_file(dest, bytes) == nil {
		_ = ops.open_file_in_default_app(dest)
	}
}

render_profile_viewer_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	open := app_s.active_dialog == .Profile_Viewer
	is_local := app_s.profile_view_peer == app_s.snap.local_id
	saved_nick, has_saved := peer_nickname_lookup(app_s, app_s.profile_view_peer)
	title := !is_local && has_saved ? fmt.tprintf("%s (%s)", app_s.profile_view_name, saved_nick) : app_s.profile_view_name

	if ui.modal_dialog(ctx, "##pview_modal", title, &open, 460) {
		av_tex, av_uv := peer_avatar_tex(app_s, app_s.profile_view_peer, is_local)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, childAlignment = {x = .Center}, layoutDirection = .TopToBottom}}) {
			av_size := math.round(220 * m.scale)
			av_sig := ui.avatar(ctx, "##pv_av", av_tex, initials_for(app_s.profile_view_name), av_size, av_uv)
			if av_tex != ui.TEXTURE_INVALID {
				if ui.hovering(av_sig) {
					ui.tooltip(ctx, av_sig.key, config.tr(lang, .Open_Image_Tip))
				}
				if ui.clicked(av_sig) {
					open_peer_avatar_in_default_app(app_s, app_s.profile_view_peer, is_local)
				}
			}
			ui.heading(ctx, app_s.profile_view_name, .H3)
			if app_s.profile_view_sharing {
				ui.badge(ctx, config.tr(lang, .Sharing_Screen), .Success)
			}
			short_id := len(app_s.profile_view_peer) >= 16 ? app_s.profile_view_peer[:16] : app_s.profile_view_peer
			peer_ver := ""
			for mem in app_s.snap.members {
				if mem.id == app_s.profile_view_peer {
					peer_ver = mem.version
					break
				}
			}
			if len(peer_ver) == 0 && is_local {
				peer_ver = fmt.tprintf("v%s-odin", ops.APP_VERSION)
			}
			meta_line := len(peer_ver) > 0 && peer_ver != "unknown" ? fmt.tprintf("ID: %s... · %s", short_id, peer_ver) : fmt.tprintf("ID: %s...", short_id)
			clay.TextDynamic(meta_line, clay.TextElementConfig{textColor = p.text_secondary, fontId = ui.FONT_ID_MONO, fontSize = m.font_size_xs})
		}

		if !is_local {
			ui.hairline(ctx, 0)
			ui.section_label(ctx, config.tr(lang, .Nickname_Upper))
			nick_sig := ui.line_edit(ctx, "##pv_nick", &app_s.nickname_input, config.tr(lang, .Add_Nickname_Placeholder))
			clay.TextDynamic(config.tr(lang, .Nickname_Hint), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_xs})

			trimmed, valid := config.validate_nickname(ui.line_edit_str(&app_s.nickname_input))
			can_save := valid && (!has_saved || trimmed != saved_nick)
			if .Commit in nick_sig.flags && can_save {
				apply_peer_nickname(app_s, app_s.profile_view_peer, trimmed)
			}

			if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
				if has_saved {
					if ui.clicked(ui.button(ctx, fmt.tprintf("%s##pv_rm_nick", config.tr(lang, .Remove_Nickname)), .Ghost)) {
						apply_peer_nickname(app_s, app_s.profile_view_peer, "")
					}
				}
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
				ui.push_disabled(ctx, !can_save)
				save_sig := ui.button(ctx, fmt.tprintf("%s##pv_save_nick", config.tr(lang, .Save)), .Primary)
				ui.pop_disabled(ctx)
				if can_save && ui.clicked(save_sig) {
					apply_peer_nickname(app_s, app_s.profile_view_peer, trimmed)
				}
			}
			if app_s.nickname_save_failed {
				clay.TextDynamic(config.tr(lang, .Nickname_Save_Failed), clay.TextElementConfig{textColor = p.danger, fontSize = m.font_size_xs})
			}
		}

		ui.hairline(ctx, 0)
		prev_names := config.profile_history_previous_names(&app_s.profile_history, app_s.profile_view_peer, app_s.profile_view_name)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
			ui.section_label(ctx, config.tr(lang, .Previous_Names_Upper))
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			if len(prev_names) > 0 {
				clay.TextDynamic(fmt.tprintf("%d", len(prev_names)), clay.TextElementConfig{textColor = p.text_secondary, fontId = ui.FONT_ID_MONO, fontSize = m.font_size_xs})
			}
		}

		if len(prev_names) == 0 {
			clay.TextDynamic(config.tr(lang, .No_Previous_Names), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})
		} else {
			if app_s.profile_show_all_names {
				max_h := min(math.round(180 * m.scale), max(ctx.window_h - math.round(360 * m.scale), math.round(100 * m.scale)))
				if ui.scroll_area(ctx, "##pv_names_scroll", &app_s.profile_scroll, max_h) {
					for pname in prev_names {
						clay.TextDynamic(pname, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_md})
					}
				}
			} else {
				show_n := min(len(prev_names), 3)
				for i := 0; i < show_n; i += 1 {
					clay.TextDynamic(prev_names[i], clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_md})
				}
			}
			if len(prev_names) > 3 {
				toggle_lbl := app_s.profile_show_all_names ? config.tr(lang, .Show_Fewer_Names) : fmt.tprintf(config.tr(lang, .Show_All_Names_Fmt), len(prev_names))
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##pv_names_toggle", toggle_lbl), .Secondary)) {
					app_s.profile_show_all_names = !app_s.profile_show_all_names
				}
			}
		}

		ui.hairline(ctx, 0)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
			clay.TextDynamic(config.tr(lang, .History_Saved_Locally), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_xs})
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##pv_close", config.tr(lang, .Close)), .Secondary)) {
				app_s.active_dialog = .None
			}
		}
	}
	if !open && app_s.active_dialog == .Profile_Viewer { app_s.active_dialog = .None }
}

render_update_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	m := ui.metrics(ctx)
	p := ui.palette(ctx)
	open := app_s.active_dialog == .Update

	if ui.modal_dialog(ctx, "##update_modal", config.tr(lang, .Updates), &open, 440) {
		up := ops.updater_snapshot(&app_s.updater, context.temp_allocator)
		clay.TextDynamic(fmt.tprintf(config.tr(lang, .Current_Version_Fmt), ops.APP_VERSION), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})
		if up.phase == .Downloading {
			frac: f32 = up.download_total > 0 ? clamp(f32(f64(up.download_received) / f64(up.download_total)), 0.0, 1.0) : 0.0
			dl_lbl := config.tr_updater_status(lang, up.status_text)
			if up.download_total > 0 {
				recv_mb := f64(up.download_received) / (1024.0 * 1024.0)
				tot_mb := f64(up.download_total) / (1024.0 * 1024.0)
				dl_lbl = ui.frame_fmt(ctx, "%s  ·  %.1f / %.1f MB", dl_lbl, recv_mb, tot_mb)
			}
			ui.progress_bar(ctx, dl_lbl, frac)
		} else if up.phase == .Checking {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childGap        = 8,
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
			}) {
				ui.spinner(ctx, 16)
				clay.TextDynamic(config.tr_updater_status(lang, up.status_text), clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_md})
			}
		} else {
			clay.TextDynamic(config.tr_updater_status(lang, up.status_text), clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_md})
		}

		ui.hairline(ctx, 0)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 8, layoutDirection = .LeftToRight}}) {
			if up.phase == .Available {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##upd_dl", config.tr(lang, .Download_Update)), .Primary)) && !app_s.smoke_test {
					ops.updater_download_async(&app_s.updater)
				}
			} else if up.phase == .Ready_To_Install {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##upd_inst", config.tr(lang, .Install_Restart)), .Primary)) && !app_s.smoke_test {
					if ops.updater_launch_staged_install(&app_s.updater) {
						app_s.running = false
					}
				}
			} else if up.phase != .Checking && up.phase != .Downloading {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##upd_chk", config.tr(lang, .Check_Updates)), .Primary)) && !app_s.smoke_test {
					ops.updater_check_async(&app_s.updater, false)
				}
			}
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			if ui.clicked(ui.button(ctx, fmt.tprintf("%s##upd_cls", config.tr(lang, .Close)), .Ghost)) {
				app_s.active_dialog = .None
			}
		}
	}
	if !open && app_s.active_dialog == .Update { app_s.active_dialog = .None }
}
