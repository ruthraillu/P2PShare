package main

import "base:runtime"
import "core:c"
import "core:crypto/ed25519"
import "core:hash"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import win "core:sys/windows"
import sdl3 "vendor:sdl3"
import stbi "vendor:stb/image"
import ui "customui:ui"
import "app"
import "config"
import "media"
import net "net"
import "ops"
import "platform"

STARTUP_TIMING :: #config(STARTUP_TIMING, false)

when STARTUP_TIMING {
	st_qpc :: proc() -> i64 {
		v: win.LARGE_INTEGER
		win.QueryPerformanceCounter(&v)
		return i64(v)
	}
	st_ms :: proc(a, b, freq: i64) -> f64 {
		return freq > 0 ? f64(b - a) * 1000.0 / f64(freq) : 0.0
	}
}

Active_Dialog :: enum {
	None,
	Onboarding,
	Room,
	Share,
	Settings,
	Crop,
	Profile_Viewer,
	Update,
	Update_Prompt,
}

Peer_Audio_Pref :: struct {
	volume: f32,
	muted:  bool,
}

Peer_Texture :: struct {
	tex:   ui.Texture_Handle,
	w:     i32,
	h:     i32,
	epoch: u64,
}

Window_Hit_State :: struct {
	win_w:         f32,
	win_h:         f32,
	maximized:     bool,
	fullscreen:    bool,
	drag_rect:     ui.Rect,
	win_btns_rect: ui.Rect,
}

App_State :: struct {
	running:        bool,
	smoke_test:     bool,
	smoke_skip_poll: bool,
	idle_frames:    int,
	rtc_ok:         bool,
	ffmpeg_ok:      bool,
	tb_maximized:       bool,
	fullscreen:         bool,
	last_fullscreen:    bool,
	local_preview_hidden: bool,
	local_preview_tex:    media.Video_Texture,
	local_preview_seq:    u64,
	normal_win_x:       i32,
	normal_win_y:       i32,
	normal_win_w:       i32,
	normal_win_h:       i32,
	has_normal_win_pos:  bool,
	top_drag_rect:       ui.Rect,
	win_btns_rect:       ui.Rect,
	last_open_rail_mode: config.Rail_Mode,
	rail_resizing:       bool,

	window:         ^sdl3.Window,
	main_ctx:       ^ui.Context,
	main_wid:       sdl3.WindowID,
	last_main_pw:     i32,
	last_main_ph:     i32,
	in_render:        bool,
	live_resize_hook: ui.Live_Resize_Hook,
	host:           ^platform.D3D11_Host,
	backend:        ^ui.Renderer_Backend,
	hit_state:      Window_Hit_State,
	cfg:            config.App_Config,
	cfg_path:       string,
	data_dir:       string,
	exe_dir_path:   string,
	identity:       config.Identity,
	session:        net.Session,
	snap:           net.Session_Snapshot,
	audio_rt:       app.Audio_Runtime,
	publisher:      app.Video_Publisher,
	receiver:       app.Video_Receiver,
	thumb_worker:   app.Source_Thumbnails,
	diag_logger:    ops.Diag_Logger,
	updater:        ops.Updater,
	fw_status:      ops.Firewall_Status,

	fw_mu:             sync.Mutex,
	fw_thread:         ^thread.Thread,
	fw_busy:           bool,
	fw_applying:       bool,
	fw_modal_open:     bool,
	fw_auto_prompt:    bool,
	fw_has_result:     bool,
	fw_pending_result: ops.Firewall_Status,
	update_auto_prompted: bool,
	bg_init_thread:    ^thread.Thread,
	ffmpeg_init_thread: ^thread.Thread,
	ffmpeg_init_started: bool,

	// Inputs & lists
	room_input:          ui.Line_Edit_State,
	name_input:          ui.Line_Edit_State,
	server_input:        ui.Line_Edit_State,
	source_search_input: ui.Line_Edit_State,
	profile_name_input:  ui.Line_Edit_State,
	avatar_path_input:   ui.Line_Edit_State,
	excl_tag_input:      ui.Line_Edit_State,
	group_name_input:    ui.Line_Edit_State,
	grp_proc_input:      ui.Line_Edit_State,
	grp_aud_input:       ui.Line_Edit_State,

	member_scroll:       ui.Scroll_Area_State,
	picker_scroll:       ui.Scroll_Area_State,
	share_qual_scroll:   ui.Scroll_Area_State,
	settings_scroll:     ui.Scroll_Area_State,

	// Dialogs, tabs, stream focus, popovers, toasts
	active_dialog:       Active_Dialog,
	share_settings_only: bool,
	picker_tab:          int,
	share_right_tab:     int,
	preset_creating:     bool,
	active_preset_idx:   int,
	preset_name_input:   ui.Line_Edit_State,
	preset_del_confirm_open: bool,
	preset_del_anchor_key:   ui.Key,
	share_init_stream:       config.Stream_Config,
	share_init_audio:        config.Audio_Config,
	share_init_playback:     config.Playback_Config,
	share_init_excl_enabled: bool,
	settings_tab:        int,
	selected_source_idx: int,
	picker_sources:      [dynamic]platform.Capture_Source,
	source_thumbs:       map[u64]ui.Texture_Handle,
	focus_peer:             string,
	solo_mode:              bool,
	focus_missing_since_ms: u64,
	notice:              string,
	detached:            [dynamic]^Detached_Window,

	profile_view_peer:      string,
	profile_view_name:      string,
	profile_view_sharing:   bool,
	profile_history:        config.Profile_History,
	profile_history_path:   string,
	peer_nicknames:         map[string]string,
	nickname_input:         ui.Line_Edit_State,
	nickname_save_failed:   bool,
	profile_show_all_names: bool,
	profile_scroll:         ui.Scroll_Area_State,

	viewers_popover_open: bool,
	viewers_popover_peer: string,
	viewers_anchor_key:   ui.Key,
	users_popover_open:   bool,
	users_anchor_key:     ui.Key,
	peer_audio:          map[string]Peer_Audio_Pref,
	peer_volumes_path:   string,
	peer_volumes_dirty:  bool,
	peer_avatars:        map[string]Peer_Texture,
	peer_previews:       map[string]Peer_Texture,

	// Settings cached widget state
	open_select_key:     ui.Key,
	signaling_revealed:  bool,
	lang_idx:            int,
	codec_idx:               int,
	enc_idx:                 int,
	available_encoders:      [4]config.Encoder_Backend,
	available_encoder_count: int,
	res_idx:             int,
	fps_idx:             int,
	prio_idx:            int,
	selected_group_idx:  int,
	bitrate_f:           f32,
	audio_bitrate_f:     f32,
	buffer_ms_f:         f32,
	stream_bitrate_dirty:     bool,
	stream_bitrate_change_ms: u64,

	theme_base_hex:      u32,
	theme_accent_hex:    u32,
	theme_contrast:      f32,
	theme_shape_idx:     int,
	focus_room_input:    bool,
	theme_name_input:     ui.Line_Edit_State,
	theme_seed_cp_open:   [2]bool,
	theme_override_mask:  bit_set[Palette_Slot],
	theme_override_hex:   [Palette_Slot]u32,
	theme_swatch_cp_open: [Palette_Slot]bool,
	theme_group_auto:     [Palette_Group]bool,
	theme_group_spread:   [Palette_Group]f32,
	theme_palette_cache:  ui.UI_Palette,
	theme_color_format:   int,
	saved_themes:         [dynamic]Saved_Theme_Entry,
	theme_creating:       bool,
	theme_group_open:     [Palette_Group]bool,
	theme_dlg_mu:         sync.Mutex,
	theme_dlg_kind:       int,
	theme_dlg_path:       [1024]u8,
	theme_dlg_len:        int,
	theme_dlg_err:        bool,
	cmd_pal:              ui.Command_Palette_State,

	avatar_tex:          ui.Texture_Handle,
	avatar_crop:         ui.Avatar_Crop_State,
	avatar_uv:           [4]f32,
	avatar_src_rgba:     []u8,
	avatar_src_w:        i32,
	avatar_src_h:        i32,
	crop_return_dialog:  Active_Dialog,
	avatar_pick_mu:      sync.Mutex,
	avatar_pick_path:    string,
	avatar_pick_pending: bool,
	avatar_pick_active:  bool,
	toasts:              ui.Toast_Stack,

	toast_mu:            sync.Mutex,
	pending_toasts:      [dynamic]string,
}

window_hit_test_cb :: proc "c" (win: ^sdl3.Window, area: ^sdl3.Point, data: rawptr) -> sdl3.HitTestResult {
	_ = win
	if area == nil || data == nil { return .NORMAL }
	hs := (^Window_Hit_State)(data)
	x := f32(area.x)
	y := f32(area.y)

	wb := hs.win_btns_rect
	if !hs.fullscreen && (wb.x1 - wb.x0) > 4 && (wb.y1 - wb.y0) > 4 {
		if x >= wb.x0 && x <= wb.x1 && y >= wb.y0 && y <= wb.y1 {
			return .NORMAL
		}
	}

	is_max := hs.maximized || (.MAXIMIZED in sdl3.GetWindowFlags(win))
	if !is_max && !hs.fullscreen && hs.win_w > 20 && hs.win_h > 20 {
		edge: f32 = 6
		top_edge: f32 = 3
		left := x < edge
		right := x >= hs.win_w - edge
		top := y < top_edge
		bottom := y >= hs.win_h - edge

		if top && left { return .RESIZE_TOPLEFT }
		if top && right { return .RESIZE_TOPRIGHT }
		if bottom && left { return .RESIZE_BOTTOMLEFT }
		if bottom && right { return .RESIZE_BOTTOMRIGHT }
		if top { return .RESIZE_TOP }
		if bottom { return .RESIZE_BOTTOM }
		if left { return .RESIZE_LEFT }
		if right { return .RESIZE_RIGHT }
	}

	dr := hs.drag_rect
	if !hs.fullscreen && (dr.x1 - dr.x0) > 4 && (dr.y1 - dr.y0) > 4 {
		if x >= dr.x0 && x <= dr.x1 && y >= dr.y0 && y <= dr.y1 {
			return .DRAGGABLE
		}
	}
	return .NORMAL
}

g_avatar_pick_mu:     sync.Mutex
g_avatar_pick_target: ^App_State

exe_path_for_app :: proc(app_s: ^App_State, allocator := context.temp_allocator) -> (string, bool) {
	if len(app_s.exe_dir_path) > 0 {
		p, _ := filepath.join({app_s.exe_dir_path, "P2PShare.exe"}, allocator)
		return p, true
	}
	if base, ok := config.exe_dir(allocator); ok {
		p, _ := filepath.join({base, "P2PShare.exe"}, allocator)
		return p, true
	}
	return "", false
}

Firewall_Job :: struct {
	app_s:    ^App_State,
	exe_path: string,
	apply:    bool,
	hwnd:     win.HWND,
}

firewall_worker_proc :: proc(data: rawptr) {
	defer free_all(context.temp_allocator)
	j := (^Firewall_Job)(data)
	when STARTUP_TIMING {
		fw_t0 := st_qpc()
		fw_freq: win.LARGE_INTEGER
		win.QueryPerformanceFrequency(&fw_freq)
	}
	st := j.apply ? ops.apply_and_check_firewall(j.exe_path, j.hwnd) : ops.query_firewall_status(j.exe_path, false)
	when STARTUP_TIMING {
		fw_t1 := st_qpc()
		ops.diag_log_event(&j.app_s.diag_logger, "startup_timing",
			fmt.tprintf("phase=fw_worker apply=%v ms=%.1f configured=%v", j.apply, st_ms(fw_t0, fw_t1, i64(fw_freq)), st.configured))
	}
	sync.mutex_lock(&j.app_s.fw_mu)
	ops.destroy_firewall_status(&j.app_s.fw_pending_result)
	j.app_s.fw_pending_result = st
	j.app_s.fw_has_result = true
	sync.mutex_unlock(&j.app_s.fw_mu)
	delete(j.exe_path)
	free(j)
}

start_firewall_worker :: proc(app_s: ^App_State, apply: bool, auto_prompt: bool) {
	if app_s.smoke_test { return }
	sync.mutex_lock(&app_s.fw_mu)
	if app_s.fw_busy {
		sync.mutex_unlock(&app_s.fw_mu)
		return
	}
	old_t := app_s.fw_thread
	app_s.fw_thread = nil
	sync.mutex_unlock(&app_s.fw_mu)

	if old_t != nil {
		thread.join(old_t)
		thread.destroy(old_t)
	}

	exe, ok := exe_path_for_app(app_s, context.temp_allocator)
	if !ok || len(exe) == 0 { return }

	hwnd: win.HWND = nil
	if app_s.window != nil {
		hwnd = win.HWND(sdl3.GetPointerProperty(sdl3.GetWindowProperties(app_s.window), sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	}

	job := new(Firewall_Job)
	job^ = Firewall_Job{
		app_s    = app_s,
		exe_path = strings.clone(exe),
		apply    = apply,
		hwnd     = hwnd,
	}

	sync.mutex_lock(&app_s.fw_mu)
	app_s.fw_busy = true
	app_s.fw_applying = apply
	if auto_prompt { app_s.fw_auto_prompt = true }
	sync.mutex_unlock(&app_s.fw_mu)

	app_s.fw_thread = thread.create_and_start_with_data(job, firewall_worker_proc)
	if app_s.fw_thread == nil {
		sync.mutex_lock(&app_s.fw_mu)
		app_s.fw_busy = false
		app_s.fw_applying = false
		app_s.fw_auto_prompt = false
		sync.mutex_unlock(&app_s.fw_mu)
		delete(job.exe_path)
		free(job)
	}
}

start_firewall_check :: proc(app_s: ^App_State, auto_prompt: bool) {
	start_firewall_worker(app_s, false, auto_prompt)
}

start_firewall_apply :: proc(app_s: ^App_State) {
	start_firewall_worker(app_s, true, false)
}

save_firewall_state_in_config :: proc(app_s: ^App_State, exe_path: string, dismissed: bool) {
	if app_s == nil || len(exe_path) == 0 { return }
	norm := ops.normalize_firewall_exe_path(exe_path, context.temp_allocator)
	if app_s.cfg.firewall.dismissed == dismissed && strings.equal_fold(app_s.cfg.firewall.executable, norm) {
		return
	}
	delete(app_s.cfg.firewall.executable)
	app_s.cfg.firewall.executable = strings.clone(norm)
	app_s.cfg.firewall.dismissed = dismissed
	persist_config_now(app_s)
}

ensure_ffmpeg_loading_async :: proc(app_s: ^App_State) {
	if app_s == nil || app_s.smoke_test || app_s.ffmpeg_ok || app_s.ffmpeg_init_started { return }
	app_s.ffmpeg_init_started = true
	FFmpeg_Init_Job :: struct {
		app_s:    ^App_State,
		base_dir: string,
	}
	job := new(FFmpeg_Init_Job)
	job^ = FFmpeg_Init_Job{
		app_s    = app_s,
		base_dir = strings.clone(len(app_s.exe_dir_path) > 0 ? app_s.exe_dir_path : "."),
	}
	app_s.ffmpeg_init_thread = thread.create_and_start_with_data(job, proc(data: rawptr) {
		defer free_all(context.temp_allocator)
		j := (^FFmpeg_Init_Job)(data)
		defer {
			delete(j.base_dir)
			free(j)
		}
		ff_err, ff_ok := media.ffmpeg_init_from_base(j.base_dir)
		ops.diag_log_event(&j.app_s.diag_logger, "ffmpeg_init", fmt.tprintf("ok=%v err=%s", ff_ok, ff_err))
		gpus := media.enumerate_gpus(context.temp_allocator)
		for g in gpus {
			ops.diag_log_event(&j.app_s.diag_logger, "hardware_adapter", fmt.tprintf("adapter=%d vendor=0x%04X device=0x%04X luid=%d driver=%d name=%s", g.index, g.vendor, g.device, g.luid, g.driver, g.name))
		}
		ev := sdl3.Event{type = .USER}
		_ = sdl3.PushEvent(&ev)
	})
}

poll_app_state :: proc(app_s: ^App_State) {
	pick_path := ""
	pick_ready := false
	sync.mutex_lock(&app_s.avatar_pick_mu)
	if app_s.avatar_pick_pending {
		pick_path = app_s.avatar_pick_path
		app_s.avatar_pick_path = ""
		app_s.avatar_pick_pending = false
		pick_ready = true
	}
	sync.mutex_unlock(&app_s.avatar_pick_mu)
	if pick_ready {
		defer delete(pick_path)
		if len(pick_path) > 0 {
			load_avatar_file(app_s, pick_path, true)
		}
	}

	fw_done := false
	fw_res: ops.Firewall_Status
	was_applying := false
	was_auto := false
	sync.mutex_lock(&app_s.fw_mu)
	if app_s.fw_has_result {
		fw_res = app_s.fw_pending_result
		app_s.fw_pending_result = {}
		app_s.fw_has_result = false
		app_s.fw_busy = false
		was_applying = app_s.fw_applying
		app_s.fw_applying = false
		was_auto = app_s.fw_auto_prompt
		app_s.fw_auto_prompt = false
		fw_done = true
	}
	sync.mutex_unlock(&app_s.fw_mu)
	if fw_done {
		ops.destroy_firewall_status(&app_s.fw_status)
		app_s.fw_status = fw_res
		if was_auto && !app_s.fw_status.configured {
			if !ops.is_firewall_access_denied(app_s.fw_status.err) {
				app_s.fw_modal_open = true
			}
		}
		if was_applying && app_s.fw_status.configured {
			if exe, eok := exe_path_for_app(app_s, context.temp_allocator); eok {
				save_firewall_state_in_config(app_s, exe, true)
			}
			app_s.fw_modal_open = false
			ui.toast_push(&app_s.toasts, "Firewall", config.tr(app_s.cfg.language, .Firewall_Ok), .Success)
		} else if app_s.fw_status.configured {
			if exe, eok := exe_path_for_app(app_s, context.temp_allocator); eok {
				save_firewall_state_in_config(app_s, exe, true)
			}
		}
	}

	if !app_s.smoke_test {
		up := ops.updater_snapshot(&app_s.updater, context.temp_allocator)
		if up.last_check_unix > app_s.cfg.last_update_check {
			app_s.cfg.last_update_check = up.last_check_unix
			persist_config_now(app_s)
		}
		if !app_s.update_auto_prompted && app_s.active_dialog == .None && !app_s.fw_modal_open && up.phase == .Available {
			app_s.update_auto_prompted = true
			app_s.active_dialog = .Update_Prompt
		}
	}

	if app_s.smoke_skip_poll { return }
	net.destroy_session_snapshot(&app_s.snap)
	app_s.snap = net.session_poll_snapshot(&app_s.session)
	if !app_s.smoke_test && app_s.snap.in_room {
		for member in app_s.snap.members {
			obs_name := member.name
			if member.id == app_s.snap.local_id && len(strings.trim_space(app_s.cfg.username)) > 0 {
				obs_name = app_s.cfg.username
			}
			_ = config.profile_history_observe(&app_s.profile_history, member.id, obs_name)
		}
		if app_s.profile_history.dirty && len(app_s.profile_history_path) > 0 {
			_ = config.profile_history_save(&app_s.profile_history, app_s.profile_history_path)
		}
	}
	if !app_s.ffmpeg_ok && !app_s.ffmpeg_init_started && !app_s.smoke_test {
		need_ffmpeg := app.video_publisher_stats(&app_s.publisher, context.temp_allocator).active
		if !need_ffmpeg {
			for m in app_s.snap.members {
				if m.sharing && m.watching && m.id != app_s.snap.local_id {
					need_ffmpeg = true
					break
				}
			}
		}
		if need_ffmpeg {
			ensure_ffmpeg_loading_async(app_s)
		}
	}
	if !app_s.ffmpeg_ok && media.ffmpeg_is_ready() {
		app_s.ffmpeg_ok = true
	}
	if app_s.ffmpeg_ok {
		app.video_receiver_tick(&app_s.receiver, &app_s.session, app_s.host, app_s.backend, &app_s.snap, int(app_s.cfg.stream.software_decode_threads))
	}
	if app_s.stream_bitrate_dirty && sdl3.GetTicks() - app_s.stream_bitrate_change_ms >= 180 {
		apply_live_stream_settings(app_s)
	}
	app.video_publisher_sync_preview(&app_s.publisher, &app_s.local_preview_tex, &app_s.local_preview_seq, app_s.host, app_s.backend)
	sync_peer_media_textures(app_s)
	if app_s.active_dialog == .Share && app_s.backend != nil {
		for i := 0; i < 4; i += 1 {
			tr, tok := app.thumbnails_poll(&app_s.thumb_worker, context.temp_allocator)
			if !tok { break }
			if old_tex, exists := app_s.source_thumbs[tr.source_id]; exists && old_tex != ui.TEXTURE_INVALID {
				ui.d3d11_destroy_texture(app_s.backend, old_tex)
			}
			app_s.source_thumbs[tr.source_id] = ui.d3d11_create_rgba_texture(app_s.backend, i32(tr.width), i32(tr.height), tr.rgba)
			app.destroy_thumb_result(&tr, context.temp_allocator)
		}
	} else if len(app_s.source_thumbs) > 0 {
		clear_source_thumbs(app_s)
	}

	sync.mutex_lock(&app_s.toast_mu)
	for msg in app_s.pending_toasts {
		ui.toast_push(&app_s.toasts, config.tr(app_s.cfg.language, .Tab_Diagnostics), msg, .Success)
		delete(msg)
	}
	clear(&app_s.pending_toasts)
	sync.mutex_unlock(&app_s.toast_mu)

	for {
		req, ok := net.session_pop_diagnostics_request(&app_s.session, context.temp_allocator)
		if !ok { break }
		if !app_s.cfg.allow_remote_diagnostics || app_s.smoke_test {
			net.destroy_diagnostics_request(&req, context.temp_allocator)
			continue
		}
		Remote_Diag_Job :: struct {
			data_dir:     string,
			upload_url:   string,
			upload_token: string,
			count:        int,
			peer_name:    string,
		}
		job := new(Remote_Diag_Job)
		job^ = Remote_Diag_Job{
			data_dir     = strings.clone(app_s.data_dir),
			upload_url   = strings.clone(req.upload_url),
			upload_token = strings.clone(req.upload_token),
			count        = req.count,
			peer_name    = strings.clone(app_s.cfg.username),
		}
		net.destroy_diagnostics_request(&req, context.temp_allocator)

		_ = thread.create_and_start_with_data(job, proc(data: rawptr) {
			defer free_all(context.temp_allocator)
			j := (^Remote_Diag_Job)(data)
			_, _ = ops.upload_remote_diagnostics(j.data_dir, j.upload_url, j.upload_token, j.count, j.peer_name)
			delete(j.data_dir)
			delete(j.upload_url)
			delete(j.upload_token)
			delete(j.peer_name)
			free(j)
		}, self_cleanup = true)
	}
}

initials_for :: proc(name: string) -> string {
	s := strings.trim_space(name)
	if len(s) == 0 { return "?" }
	return strings.to_upper(s[:1], context.temp_allocator)
}

resolve_initial_window_geometry :: proc(wcfg: config.Window_Config) -> (w, h, x, y: i32, has_pos: bool, maximized: bool) {
	w = max(wcfg.width, 840)
	h = max(wcfg.height, 560)
	x = wcfg.x
	y = wcfg.y
	has_pos = wcfg.has_position
	maximized = wcfg.maximized

	if has_pos {
		disp_count: c.int
		displays := sdl3.GetDisplays(&disp_count)
		matched := false
		if displays != nil {
			defer sdl3.free(displays)
			for i in 0..<int(disp_count) {
				bounds: sdl3.Rect
				if !sdl3.GetDisplayUsableBounds(displays[i], &bounds) { continue }
				bw := i32(bounds.w)
				bh := i32(bounds.h)
				bx := i32(bounds.x)
				by := i32(bounds.y)
				if bw <= 0 || bh <= 0 { continue }
				ov_w := min(x + w, bx + bw) - max(x, bx)
				ov_h := min(y + h, by + bh) - max(y, by)
				if ov_w >= 120 && ov_h >= 80 && y >= by - 8 && y < by + bh - 48 {
					w = clamp(w, min(i32(840), bw), bw)
					h = clamp(h, min(i32(560), bh), bh)
					if bw >= 840 { w = max(w, 840) }
					if bh >= 560 { h = max(h, 560) }
					matched = true
					break
				}
			}
		}
		if !matched {
			has_pos = false
		}
	}

	if !has_pos {
		prim := sdl3.GetPrimaryDisplay()
		bounds: sdl3.Rect
		if prim != 0 && sdl3.GetDisplayUsableBounds(prim, &bounds) && bounds.w > 0 && bounds.h > 0 {
			bw := i32(bounds.w)
			bh := i32(bounds.h)
			w = clamp(w, min(i32(840), bw), bw)
			h = clamp(h, min(i32(560), bh), bh)
			if bw >= 840 { w = max(w, 840) }
			if bh >= 560 { h = max(h, 560) }
		}
	}
	return w, h, x, y, has_pos, maximized
}

record_normal_window_bounds :: proc(app_s: ^App_State) {
	if app_s.smoke_test || app_s.window == nil || app_s.fullscreen { return }
	flags := sdl3.GetWindowFlags(app_s.window)
	if .MAXIMIZED in flags || .MINIMIZED in flags || .FULLSCREEN in flags { return }
	wx, wy, ww, wh: c.int
	if !sdl3.GetWindowPosition(app_s.window, &wx, &wy) { return }
	if !sdl3.GetWindowSize(app_s.window, &ww, &wh) { return }
	if ww >= 840 && wh >= 560 {
		app_s.normal_win_x = i32(wx)
		app_s.normal_win_y = i32(wy)
		app_s.normal_win_w = i32(ww)
		app_s.normal_win_h = i32(wh)
		app_s.has_normal_win_pos = true
	}
}

sync_window_config_from_state :: proc(app_s: ^App_State) {
	if app_s.smoke_test { return }
	record_normal_window_bounds(app_s)
	if app_s.window != nil {
		flags := sdl3.GetWindowFlags(app_s.window)
		if !(.MINIMIZED in flags) {
			app_s.tb_maximized = (.MAXIMIZED in flags)
		}
	}
	app_s.cfg.window.maximized = app_s.tb_maximized
	if app_s.normal_win_w >= 840 && app_s.normal_win_h >= 560 {
		app_s.cfg.window.width = app_s.normal_win_w
		app_s.cfg.window.height = app_s.normal_win_h
	}
	if app_s.has_normal_win_pos {
		app_s.cfg.window.x = app_s.normal_win_x
		app_s.cfg.window.y = app_s.normal_win_y
		app_s.cfg.window.has_position = true
	}
}

sync_main_fullscreen :: proc(app_s: ^App_State, ctx: ^ui.Context, backend: ^ui.Renderer_Backend, window: ^sdl3.Window) {
	if app_s.smoke_test || window == nil { return }
	if app_s.fullscreen != app_s.last_fullscreen {
		app_s.last_fullscreen = app_s.fullscreen
		_ = sdl3.SetWindowFullscreen(window, app_s.fullscreen)
		_ = sdl3.SyncWindow(window)
		flags := sdl3.GetWindowFlags(window)
		if !(.MINIMIZED in flags) && !app_s.fullscreen {
			app_s.tb_maximized = (.MAXIMIZED in flags)
		}
		ui.update_window_metrics(ctx, window)
		pw, ph: i32
		if sdl3.GetWindowSizeInPixels(window, &pw, &ph) && pw > 0 && ph > 0 {
			app_s.last_main_pw = pw
			app_s.last_main_ph = ph
			ui.d3d11_resize(backend, pw, ph)
		}
	}
}

handle_title_bar_action :: proc(app_s: ^App_State, act: ui.Title_Bar_Action) {
	if app_s.window == nil { return }
	#partial switch act {
	case .Minimize:
		_ = sdl3.MinimizeWindow(app_s.window)
	case .Toggle_Maximize:
		if app_s.tb_maximized {
			_ = sdl3.RestoreWindow(app_s.window)
			app_s.tb_maximized = false
		} else {
			record_normal_window_bounds(app_s)
			_ = sdl3.MaximizeWindow(app_s.window)
			app_s.tb_maximized = true
		}
	case .Close:
		app_s.running = false
	}
}

sync_main_window_size :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	if app_s.smoke_test || app_s.window == nil || ctx == nil { return }
	ui.update_window_metrics(ctx, app_s.window)
	pw, ph: i32
	if sdl3.GetWindowSizeInPixels(app_s.window, &pw, &ph) && pw > 0 && ph > 0 {
		if pw != app_s.last_main_pw || ph != app_s.last_main_ph {
			app_s.last_main_pw = pw
			app_s.last_main_ph = ph
			if app_s.backend != nil {
				ui.d3d11_resize(app_s.backend, pw, ph)
			}
		}
	}
}

on_main_live_resize :: proc(userdata: rawptr, dt: f32, now_s: f64) {
	app_s := (^App_State)(userdata)
	if app_s == nil || !app_s.running || app_s.smoke_test || app_s.in_render || app_s.main_ctx == nil {
		return
	}
	app_s.in_render = true
	defer app_s.in_render = false
	render_frame(app_s, app_s.main_ctx, dt, now_s)
}

render_frame :: proc(app_s: ^App_State, ctx: ^ui.Context, dt: f32, now_s: f64, present: bool = true) {
	defer free_all(context.temp_allocator)

	sync_main_window_size(app_s, ctx)
	if !ctx.in_live_resize {
		poll_app_state(app_s)
		process_pending_theme_dialog(app_s, ctx)
	}
	ui.begin_frame(ctx, ctx.window_w, ctx.window_h, dt, now_s)
	if app_s.cfg.theme.compact {
		cm := ui.metrics(ctx)
		cm.row_h = max(cm.row_h - math.round(6 * cm.scale), math.round(32 * cm.scale))
		cm.pad_y = max(cm.pad_y - math.round(2 * cm.scale), math.round(4 * cm.scale))
		ui.push_metrics(ctx, cm)
	}
	defer if app_s.cfg.theme.compact { ui.pop_metrics(ctx) }

	if !ctx.in_live_resize && app_s.peer_volumes_dirty && !ctx.input.mouse_down[0] {
		save_peer_volumes_now(app_s)
	}

	if app_s.fullscreen {
		app_s.top_drag_rect = {}
		app_s.win_btns_rect = {}
		render_fullscreen_view(app_s, ctx)
	} else {
		render_main_shell(app_s, ctx)
	}

	switch app_s.active_dialog {
	case .None:
	case .Onboarding:     render_onboarding_dialog(app_s, ctx)
	case .Room:           render_room_dialog(app_s, ctx)
	case .Share:          render_share_dialog(app_s, ctx)
	case .Settings:       render_settings_dialog(app_s, ctx)
	case .Crop:           render_crop_dialog(app_s, ctx)
	case .Profile_Viewer: render_profile_viewer_dialog(app_s, ctx)
	case .Update:         render_update_dialog(app_s, ctx)
	case .Update_Prompt:  render_update_prompt_dialog(app_s, ctx)
	}
	if app_s.active_dialog == .None && app_s.fw_modal_open {
		render_firewall_dialog(app_s, ctx)
	}
	render_command_palette(app_s, ctx)
	ui.toast_stack(ctx, &app_s.toasts)

	can_drag := !app_s.fullscreen && app_s.active_dialog == .None && !app_s.fw_modal_open && !app_s.cmd_pal.open && !app_s.users_popover_open
	app_s.hit_state = Window_Hit_State{
		win_w         = ctx.window_w,
		win_h         = ctx.window_h,
		maximized     = app_s.tb_maximized,
		fullscreen    = app_s.fullscreen,
		drag_rect     = can_drag ? app_s.top_drag_rect : ui.Rect{},
		win_btns_rect = !app_s.fullscreen ? app_s.win_btns_rect : ui.Rect{},
	}

	ui.end_frame_and_render(ctx, present && !app_s.smoke_test)
}

run_smoke_test :: proc(app_s: ^App_State, ctx: ^ui.Context) -> bool {
	max_errors := 0
	step := 0
	pump :: proc(app_s: ^App_State, ctx: ^ui.Context, max_errors: ^int, step: ^int) {
		render_frame(app_s, ctx, 0.016, f64(step^) * 0.016)
		step^ += 1
		if ctx.clay_error_count != nil && ctx.clay_error_count^ > max_errors^ {
			max_errors^ = ctx.clay_error_count^
		}
	}

	// 1. Offline hero shell
	pump(app_s, ctx, &max_errors, &step)
	pump(app_s, ctx, &max_errors, &step)

	// 2. Room dialog
	app_s.active_dialog = .Room
	pump(app_s, ctx, &max_errors, &step)

	// 3. Two-column Share/Quality dialog across tabs (Applications, Displays, Share groups)
	app_s.active_dialog = .Share
	for tab := 0; tab < 3; tab += 1 {
		app_s.picker_tab = tab
		pump(app_s, ctx, &max_errors, &step)
	}

	// 4. Settings dialog across all 5 vertical sidebar tabs (Profile, Appearance, Share groups, System, Diagnostics)
	app_s.active_dialog = .Settings
	for tab := 0; tab < 5; tab += 1 {
		app_s.settings_tab = tab
		pump(app_s, ctx, &max_errors, &step)
	}

	// 5. Joined room grid -> focus view -> immersive fullscreen
	app_s.smoke_skip_poll = true
	app_s.snap.in_room = true
	append(&app_s.snap.members,
		net.Member_Snapshot{id = app_s.snap.local_id, name = "You", sharing = false, connected = true},
		net.Member_Snapshot{id = "peer_a", name = "Gabriel", sharing = true, width = 1920, height = 1080, codec = "avc", connected = true, watching = false},
		net.Member_Snapshot{id = "peer_b", name = "Chovy", sharing = true, width = 2560, height = 1440, codec = "hevc", connected = true, watching = true},
	)
	pump(app_s, ctx, &max_errors, &step) // Grid view (2 streams, rail hidden)
	app_s.users_popover_open = true
	app_s.users_anchor_key, _ = ui.key_from_string("##top_users_btn")
	pump(app_s, ctx, &max_errors, &step) // Users dropdown popover below top bar
	app_s.users_popover_open = false
	app_s.cfg.window.rail_mode = .Icon
	pump(app_s, ctx, &max_errors, &step) // Grid view (44px icon rail)
	app_s.cfg.window.rail_mode = .Expanded
	pump(app_s, ctx, &max_errors, &step) // Grid view (196px expanded rail)
	app_s.cfg.window.rail_mode = .Hidden
	app_s.focus_peer = strings.clone("peer_b")
	pump(app_s, ctx, &max_errors, &step) // Focus view + bottom strip
	app_s.solo_mode = true
	pump(app_s, ctx, &max_errors, &step) // Solo view (single stream, no strip)
	app_s.fullscreen = true
	pump(app_s, ctx, &max_errors, &step) // Immersive fullscreen
	app_s.fullscreen = false
	app_s.solo_mode = false
	delete(app_s.focus_peer)
	app_s.focus_peer = ""
	clear(&app_s.snap.members)
	app_s.snap.in_room = false
	app_s.smoke_skip_poll = false

	// 6. Crop dialog (avatar_upload), Onboarding, Profile Viewer, Firewall & Update dialogs
	app_s.active_dialog = .Crop
	pump(app_s, ctx, &max_errors, &step)
	app_s.active_dialog = .Onboarding
	pump(app_s, ctx, &max_errors, &step)
	sample_peer := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	_ = config.profile_history_observe(&app_s.profile_history, sample_peer, "OldNick1")
	_ = config.profile_history_observe(&app_s.profile_history, sample_peer, "OldNick2")
	_ = config.profile_history_observe(&app_s.profile_history, sample_peer, "OldNick3")
	_ = config.profile_history_observe(&app_s.profile_history, sample_peer, "OldNick4")
	_ = config.profile_history_observe(&app_s.profile_history, sample_peer, "Gabriel")
	open_profile_viewer(app_s, sample_peer, "Gabriel", true)
	pump(app_s, ctx, &max_errors, &step)
	app_s.profile_show_all_names = true
	pump(app_s, ctx, &max_errors, &step)
	app_s.profile_show_all_names = false
	ops.updater_set_preview_available(&app_s.updater, "0.15.0")
	app_s.active_dialog = .Update_Prompt
	pump(app_s, ctx, &max_errors, &step)
	app_s.active_dialog = .Update
	pump(app_s, ctx, &max_errors, &step)
	app_s.active_dialog = .None
	app_s.fw_modal_open = true
	pump(app_s, ctx, &max_errors, &step)
	app_s.fw_modal_open = false
	ui.command_palette_open(&app_s.cmd_pal)
	pump(app_s, ctx, &max_errors, &step)
	app_s.cmd_pal.open = false

	glyphs := ctx.font != nil ? ctx.font.glyph_count : 0
	missing := ctx.font != nil ? ctx.font.missing_glyph_count : 999

	fmt.printf("SMOKE_TEST_OK rtc_ok=%v clay_errors=%d glyphs=%d missing_glyphs=%d widgets=%d\n",
		app_s.rtc_ok, max_errors, glyphs, missing, ctx.last_cmd_count)

	return app_s.rtc_ok && max_errors == 0 && glyphs > 0 && missing == 0
}

foreign import kernel32_rt "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32_rt {
	@(link_name = "SetDllDirectoryW")
	ps_set_dll_directory_w :: proc(lpPathName: win.LPCWSTR) -> win.BOOL ---
}

configure_runtime_dll_dir :: proc() {
	base, ok := config.exe_dir(context.temp_allocator)
	if !ok { return }
	for sub in ([?]string{"app", "codecs"}) {
		dll_dir, jerr := filepath.join({base, sub}, context.temp_allocator)
		if jerr != nil { continue }
		if os.is_directory(dll_dir) {
			if wdir := win.utf8_to_wstring(dll_dir, context.temp_allocator); wdir != nil {
				_ = ps_set_dll_directory_w(wdir)
			}
			return
		}
	}
}

resolve_asset_dir :: proc(base_dir: string, allocator := context.temp_allocator) -> string {
	if len(base_dir) > 0 {
		p1, _ := filepath.join({base_dir, "data", "assets", "Inter-Regular.ttf"}, context.temp_allocator)
		if os.exists(p1) {
			d1, _ := filepath.join({base_dir, "data", "assets"}, allocator)
			return d1
		}
		p2, _ := filepath.join({base_dir, "assets", "Inter-Regular.ttf"}, context.temp_allocator)
		if os.exists(p2) {
			d2, _ := filepath.join({base_dir, "assets"}, allocator)
			return d2
		}
	}
	if os.exists("data/assets/Inter-Regular.ttf") {
		return strings.clone("data/assets", allocator)
	}
	return strings.clone("assets", allocator)
}

run_app :: proc(smoke: bool, preview_update: bool = false) -> bool {
	when STARTUP_TIMING {
		st_freq_li: win.LARGE_INTEGER
		win.QueryPerformanceFrequency(&st_freq_li)
		st_freq := i64(st_freq_li)
		t_run_start := st_qpc()
	}
	if !sdl3.Init({.VIDEO, .EVENTS}) {
		fmt.eprintln("SDL3 Init failed:", sdl3.GetError())
		return false
	}
	when STARTUP_TIMING {
		t_sdl_init := st_qpc()
	}
	defer sdl3.Quit()

	base, base_ok := config.exe_dir(context.temp_allocator)
	init_cfg: config.App_Config
	init_exe_dir: string
	init_data_dir: string
	init_cfg_path: string
	init_identity: config.Identity
	init_migrated_legacy := false
	pre_owned := true
	defer if pre_owned {
		delete(init_exe_dir)
		delete(init_data_dir)
		delete(init_cfg_path)
		config.identity_destroy(&init_identity)
		config.destroy_config(&init_cfg)
	}

	if smoke {
		init_cfg = config.default_config()
		tmp_d, _ := os.temp_dir(context.temp_allocator)
		init_data_dir, _ = filepath.join({tmp_d, "p2pshare_smoke_data"})
		_ = ed25519.private_key_generate(&init_identity.priv_key)
		ed25519.private_key_public_bytes(&init_identity.priv_key, init_identity.pub_bytes[:])
		init_identity.peer_id = config.hex_encode(init_identity.pub_bytes[:])
	} else if base_ok {
		init_exe_dir = strings.clone(base)
		init_data_dir = config.data_dir_for_base(base)
		init_cfg_path = config.config_path_for_base(base)
		cfg, migrated_legacy, cok := config.load_or_create_config_ex(init_cfg_path)
		init_cfg = cok ? cfg : config.default_config()
		init_migrated_legacy = migrated_legacy
		id_path := config.identity_path_for_base(base, context.temp_allocator)
		id, iok := config.load_or_create_identity(id_path)
		if iok {
			init_identity = id
		} else {
			_ = ed25519.private_key_generate(&init_identity.priv_key)
			ed25519.private_key_public_bytes(&init_identity.priv_key, init_identity.pub_bytes[:])
			init_identity.peer_id = config.hex_encode(init_identity.pub_bytes[:])
		}
	} else {
		init_cfg = config.default_config()
		init_data_dir = strings.clone("data")
	}
	when STARTUP_TIMING {
		t_cfg_load := st_qpc()
	}

	init_w, init_h, init_x, init_y: i32 = 1200, 760, 0, 0
	init_has_pos, init_max := false, false
	if !smoke {
		init_w, init_h, init_x, init_y, init_has_pos, init_max = resolve_initial_window_geometry(init_cfg.window)
	}

	win_flags := sdl3.WINDOW_BORDERLESS | sdl3.WINDOW_RESIZABLE | sdl3.WINDOW_HIGH_PIXEL_DENSITY | sdl3.WINDOW_HIDDEN
	window := sdl3.CreateWindow("P2PShare", c.int(init_w), c.int(init_h), win_flags)
	if window == nil {
		fmt.eprintln("SDL3 CreateWindow failed:", sdl3.GetError())
		return false
	}
	defer sdl3.DestroyWindow(window)
	sdl3.SetWindowMinimumSize(window, 840, 560)
	_ = sdl3.StartTextInput(window)

	// Keep the window hidden during D3D11, font, FFmpeg, and WebRTC init so Windows
	// never displays an unpainted black surface or triggers a ghost "Not Responding" state.
	if !smoke && init_has_pos {
		_ = sdl3.SetWindowPosition(window, c.int(init_x), c.int(init_y))
	}
	when STARTUP_TIMING {
		t_win_create := st_qpc()
	}

	host, host_ok := platform.d3d11_host_init(window)
	if !host_ok {
		fmt.eprintln("Failed to initialize shared D3D11 device")
		return false
	}
	defer platform.d3d11_host_destroy(&host)

	backend, backend_ok := ui.d3d11_init_with_device(host.device, host.ctx, host.swapchain, host.width, host.height)
	if !backend_ok {
		fmt.eprintln("Failed to initialize CustomUI D3D11 backend")
		return false
	}
	defer ui.backend_destroy(&backend)
	when STARTUP_TIMING {
		t_d3d11 := st_qpc()
	}

	asset_dir := resolve_asset_dir(base_ok ? base : "", context.temp_allocator)
	ctx, ctx_ok := ui.init(&backend, ui.THEME_CUI_DARK, asset_dir, 2048)
	if !ctx_ok {
		fmt.eprintln("Failed to initialize CustomUI context")
		return false
	}
	defer ui.destroy(&ctx)
	when STARTUP_TIMING {
		t_ui_init := st_qpc()
	}

	ui.update_window_metrics(&ctx, window)

	ffmpeg_ok := false
	rtc_ok := false
	if smoke {
		if base_ok {
			_, ffmpeg_ok = media.ffmpeg_init_from_base(base)
		} else {
			_, ffmpeg_ok = media.ffmpeg_init_from_base(".")
		}
		rtc_ok = net.rtc_runtime_init()
	}

	app_s := App_State{
		running             = true,
		smoke_test          = smoke,
		rtc_ok              = rtc_ok,
		ffmpeg_ok           = ffmpeg_ok,
		tb_maximized        = !smoke && init_max,
		normal_win_x        = init_x,
		normal_win_y        = init_y,
		normal_win_w        = init_w,
		normal_win_h        = init_h,
		has_normal_win_pos  = init_has_pos,
		window              = window,
		main_ctx            = &ctx,
		main_wid            = sdl3.GetWindowID(window),
		last_main_pw        = host.width,
		last_main_ph        = host.height,
		host                = &host,
		backend             = &backend,
		cfg                 = init_cfg,
		cfg_path            = init_cfg_path,
		data_dir            = init_data_dir,
		exe_dir_path        = init_exe_dir,
		identity            = init_identity,
		selected_source_idx = -1,
		source_thumbs       = make(map[u64]ui.Texture_Handle, 32),
		avatar_tex          = ui.TEXTURE_INVALID,
		avatar_crop         = {zoom = 1.0, offset = {0.5, 0.5}},
		avatar_uv           = {0, 0, 1, 1},
		theme_base_hex      = ui.THEME_CUI_DARK.base_hex,
		theme_accent_hex    = ui.THEME_CUI_DARK.accent_hex,
		theme_contrast      = ui.THEME_CUI_DARK.contrast,
		peer_audio          = make(map[string]Peer_Audio_Pref, 16),
		peer_avatars        = make(map[string]Peer_Texture, 16),
		peer_previews       = make(map[string]Peer_Texture, 16),
		peer_nicknames      = make(map[string]string, 16),
	}
	pre_owned = false

	if !smoke {
		_ = sdl3.SetWindowHitTest(window, window_hit_test_cb, &app_s.hit_state)
		if !app_s.tb_maximized {
			record_normal_window_bounds(&app_s)
		}
	}

	defer {
		sync.mutex_lock(&g_avatar_pick_mu)
		g_avatar_pick_target = nil
		sync.mutex_unlock(&g_avatar_pick_mu)
		sync.mutex_lock(&g_theme_dlg_mu)
		g_theme_dlg_target = nil
		sync.mutex_unlock(&g_theme_dlg_mu)
		if app_s.bg_init_thread != nil {
			thread.join(app_s.bg_init_thread)
			thread.destroy(app_s.bg_init_thread)
			app_s.bg_init_thread = nil
		}
		if app_s.ffmpeg_init_thread != nil {
			thread.join(app_s.ffmpeg_init_thread)
			thread.destroy(app_s.ffmpeg_init_thread)
			app_s.ffmpeg_init_thread = nil
		}
		if app_s.fw_thread != nil {
			thread.join(app_s.fw_thread)
			thread.destroy(app_s.fw_thread)
			app_s.fw_thread = nil
		}
		ops.destroy_firewall_status(&app_s.fw_pending_result)
		close_all_detached_windows(&app_s)
		clear_source_thumbs(&app_s)
		delete(app_s.source_thumbs)
		app.thumbnails_destroy(&app_s.thumb_worker)
		app.video_publisher_destroy(&app_s.publisher)
		app.audio_runtime_destroy(&app_s.audio_rt)
		app.video_receiver_destroy(&app_s.receiver, &backend)
		media.video_texture_destroy(&app_s.local_preview_tex, &backend)
		if app_s.avatar_tex != ui.TEXTURE_INVALID {
			ui.d3d11_destroy_texture(&backend, app_s.avatar_tex)
		}
		delete(app_s.avatar_src_rgba)
		delete(app_s.avatar_pick_path)
		delete(app_s.exe_dir_path)
		ops.updater_destroy(&app_s.updater)
		net.rtc_set_log_handler(nil, nil, .Warning)
		net.rtc_runtime_shutdown()
		ops.diag_logger_destroy(&app_s.diag_logger)
		ops.destroy_firewall_status(&app_s.fw_status)
		platform.destroy_sources(&app_s.picker_sources)
		net.destroy_session_snapshot(&app_s.snap)
		net.session_destroy(&app_s.session)
		config.identity_destroy(&app_s.identity)
		config.destroy_config(&app_s.cfg)
		delete(app_s.cfg_path)
		delete(app_s.data_dir)
		delete(app_s.focus_peer)
		delete(app_s.notice)
		delete(app_s.profile_view_peer)
		delete(app_s.profile_view_name)
		config.profile_history_destroy(&app_s.profile_history)
		delete(app_s.profile_history_path)
		for k, v in app_s.peer_nicknames {
			delete(k)
			delete(v)
		}
		delete(app_s.peer_nicknames)
		delete(app_s.viewers_popover_peer)
		for k, _ in app_s.peer_audio { delete(k) }
		delete(app_s.peer_audio)
		delete(app_s.peer_volumes_path)
		destroy_saved_themes(&app_s)
		delete(app_s.saved_themes)
		destroy_peer_texture_map(app_s.backend, &app_s.peer_avatars)
		destroy_peer_texture_map(app_s.backend, &app_s.peer_previews)
		sync.mutex_lock(&app_s.toast_mu)
		for m in app_s.pending_toasts { delete(m) }
		delete(app_s.pending_toasts)
		sync.mutex_unlock(&app_s.toast_mu)
	}

	ops.diag_logger_init(&app_s.diag_logger, app_s.data_dir, app_s.cfg.logging_enabled && !smoke)
	net.rtc_set_log_handler(proc(ud: rawptr, level: net.Rtc_Log_Level, msg: string) {
		if ud == nil { return }
		clean := redact_ws_url_queries(msg, context.temp_allocator)
		ops.diag_log_event((^ops.Diag_Logger)(ud), "libdatachannel", fmt.tprintf("lvl=%v %s", level, clean))
	}, &app_s.diag_logger, .Warning)
	ops.updater_init(&app_s.updater, app_s.data_dir)
	ops.updater_set_wake(&app_s.updater, proc(ud: rawptr) {
		ev := sdl3.Event{type = .USER}
		_ = sdl3.PushEvent(&ev)
	}, nil)
	net.session_init(&app_s.session, &app_s.identity.priv_key, app_s.identity.peer_id, app_s.cfg.username, app_s.cfg.signaling_url)
	net.session_set_app_version(&app_s.session, fmt.tprintf("v%s-odin", ops.APP_VERSION))
	net.session_set_wake(&app_s.session, proc(ud: rawptr) {
		ev := sdl3.Event{type = .USER}
		_ = sdl3.PushEvent(&ev)
	}, nil)
	net.session_set_logger(&app_s.session, proc(ud: rawptr, ev, detail: string) {
		if ud == nil { return }
		ops.diag_log_event((^ops.Diag_Logger)(ud), ev, detail)
	}, &app_s.diag_logger)
	net.session_set_playback_delay_ms(&app_s.session, app_s.cfg.playback.buffer_ms)
	mixer_buf := app_s.cfg.playback.buffer_ms > 0 ? u32(10) : max(app_s.cfg.audio.playback_buffer_ms, u32(30))
	app.audio_runtime_init(&app_s.audio_rt, &app_s.session, mixer_buf)
	ops.diag_log_event(&app_s.diag_logger, "playback_config", fmt.tprintf("audio_buf_ms=%d playback_delay_ms=%d mixer_buf_ms=%d", app_s.cfg.audio.playback_buffer_ms, app_s.cfg.playback.buffer_ms, mixer_buf))
	app.audio_runtime_set_logger(&app_s.audio_rt, proc(ud: rawptr, ev, detail: string) {
		if ud == nil { return }
		ops.diag_log_event((^ops.Diag_Logger)(ud), ev, detail)
	}, &app_s.diag_logger)
	app.video_publisher_init(&app_s.publisher, &host, &app_s.session, &app_s.audio_rt)
	app.video_publisher_set_logger(&app_s.publisher, proc(ud: rawptr, ev, detail: string) {
		if ud == nil { return }
		ops.diag_log_event((^ops.Diag_Logger)(ud), ev, detail)
	}, &app_s.diag_logger)
	app.video_receiver_init(&app_s.receiver)
	app.video_receiver_set_logger(&app_s.receiver, proc(ud: rawptr, ev, detail: string) {
		if ud == nil { return }
		ops.diag_log_event((^ops.Diag_Logger)(ud), ev, detail)
	}, &app_s.diag_logger)
	app_s.local_preview_hidden = app_s.cfg.hide_local_preview
	app.video_publisher_set_preview_enabled(&app_s.publisher, !app_s.local_preview_hidden)
	app.thumbnails_init(&app_s.thumb_worker, &host)

	init_available_encoders(&app_s)
	sync_ui_from_config(&app_s)
	init_themes_on_startup(&app_s, &ctx)
	shape := current_shape_preset(&app_s)
	ui.set_shape(&ctx, shape)
	ui.set_surface_style(&ctx, .Flush)
	ui.line_edit_set(&app_s.room_input, app_s.cfg.room_name)
	ui.line_edit_set(&app_s.name_input, app_s.cfg.username)
	ui.line_edit_set(&app_s.server_input, app_s.cfg.signaling_url)

	if smoke {
		return run_smoke_test(&app_s, &ctx)
	}

	app_s.profile_history_path = config.profile_history_path_for_data(app_s.data_dir)
	app_s.profile_history = config.profile_history_load(app_s.profile_history_path)
	config.load_all_nicknames(app_s.data_dir, &app_s.peer_nicknames)
	app_s.peer_volumes_path = config.peer_volumes_path_for_data(app_s.data_dir)
	{
		saved_vols := make(map[string]config.Saved_Peer_Volume, 16, context.temp_allocator)
		config.load_peer_volumes(app_s.peer_volumes_path, &saved_vols, context.temp_allocator)
		for pid, sv in saved_vols {
			app_s.peer_audio[strings.clone(pid)] = Peer_Audio_Pref{volume = sv.volume, muted = sv.muted}
			app.audio_runtime_set_peer_gain(&app_s.audio_rt, pid, sv.volume, sv.muted)
		}
	}
	if len(strings.trim_space(app_s.cfg.username)) > 0 {
		if config.profile_history_observe(&app_s.profile_history, app_s.identity.peer_id, app_s.cfg.username) {
			_ = config.profile_history_save(&app_s.profile_history, app_s.profile_history_path)
		}
	}

	sync.mutex_lock(&g_avatar_pick_mu)
	g_avatar_pick_target = &app_s
	sync.mutex_unlock(&g_avatar_pick_mu)
	sync.mutex_lock(&g_theme_dlg_mu)
	g_theme_dlg_target = &app_s
	sync.mutex_unlock(&g_theme_dlg_mu)

	if len(strings.trim_space(app_s.cfg.avatar)) > 0 {
		av_path := strings.trim_space(app_s.cfg.avatar)
		resolved := av_path
		if !filepath.is_abs(av_path) && len(app_s.exe_dir_path) > 0 {
			resolved, _ = filepath.join({app_s.exe_dir_path, av_path}, context.temp_allocator)
		}
		load_avatar_file(&app_s, resolved, false)
	}

	if !app_s.cfg.profile_setup_complete || len(strings.trim_space(app_s.cfg.username)) == 0 || len(strings.trim_space(app_s.cfg.signaling_url)) == 0 {
		app_s.crop_return_dialog = .Onboarding
		app_s.active_dialog = .Onboarding
	}


	cur_arrow := sdl3.CreateSystemCursor(.DEFAULT)
	cur_hand  := sdl3.CreateSystemCursor(.POINTER)
	cur_ibeam := sdl3.CreateSystemCursor(.TEXT)
	cur_ew    := sdl3.CreateSystemCursor(.EW_RESIZE)
	cur_ns    := sdl3.CreateSystemCursor(.NS_RESIZE)
	defer {
		if cur_arrow != nil { sdl3.DestroyCursor(cur_arrow) }
		if cur_hand  != nil { sdl3.DestroyCursor(cur_hand) }
		if cur_ibeam != nil { sdl3.DestroyCursor(cur_ibeam) }
		if cur_ew    != nil { sdl3.DestroyCursor(cur_ew) }
		if cur_ns    != nil { sdl3.DestroyCursor(cur_ns) }
	}
	last_cursor_mode := -1

	ops.diag_log_event(&app_s.diag_logger, "app_start", fmt.tprintf("v%s", ops.APP_VERSION))
	when STARTUP_TIMING {
		t_app_start := st_qpc()
		ops.diag_log_event(&app_s.diag_logger, "startup_timing",
			fmt.tprintf("phase=pre_show sdl_ms=%.1f cfg_ms=%.1f win_ms=%.1f d3d11_ms=%.1f ui_ms=%.1f rest_ms=%.1f total_ms=%.1f",
				st_ms(t_run_start, t_sdl_init, st_freq),
				st_ms(t_sdl_init, t_cfg_load, st_freq),
				st_ms(t_cfg_load, t_win_create, st_freq),
				st_ms(t_win_create, t_d3d11, st_freq),
				st_ms(t_d3d11, t_ui_init, st_freq),
				st_ms(t_ui_init, t_app_start, st_freq),
				st_ms(t_run_start, t_app_start, st_freq)))
		t_show_done: i64
	}

	freq := f64(sdl3.GetPerformanceFrequency())
	prev_ticks := sdl3.GetPerformanceCounter()
	main_wid := app_s.main_wid
	if !smoke {
		// Load datachannel.dll before ShowWindow so its Loader Lock / DllMain never stalls the visible UI.
		when STARTUP_TIMING { t_rtc0 := st_qpc() }
		app_s.rtc_ok = net.rtc_ensure_loaded()
		when STARTUP_TIMING { t_rtc1 := st_qpc() }

		// Pre-render 1 layout settle frame without VSync while hidden, then show/maximize and present.
		ui.sync_window_theme(window, ctx.base_palette, ui.is_flush(&ctx), shape)
		ui.paint_window_background(window, ctx.base_palette.bg_0)
		app_s.in_render = true
		render_frame(&app_s, &ctx, 1.0 / 60.0, 0.0, false)
		app_s.in_render = false
		when STARTUP_TIMING { t_pre_render := st_qpc() }
		if init_max {
			_ = sdl3.MaximizeWindow(window)
		}
		_ = sdl3.ShowWindow(window)
		_ = sdl3.SyncWindow(window)
		if init_max && !(.MAXIMIZED in sdl3.GetWindowFlags(window)) {
			_ = sdl3.MaximizeWindow(window)
			_ = sdl3.SyncWindow(window)
		}
		app_s.tb_maximized = (.MAXIMIZED in sdl3.GetWindowFlags(window))
		when STARTUP_TIMING { t_show := st_qpc(); t_show_done = t_show }
		app_s.in_render = true
		render_frame(&app_s, &ctx, 1.0 / 60.0, 2.0 / 60.0)
		app_s.in_render = false
		prev_ticks = sdl3.GetPerformanceCounter()
		when STARTUP_TIMING { t_first_present := st_qpc() }
		_ = ui.install_live_resize(&app_s.live_resize_hook, window, &ctx, on_main_live_resize, &app_s)

		// Migrate legacy data/firewall-state.json and data/updates/last_check.txt into config.toml
		// BEFORE bg_init_thread runs cleanup_legacy_rust_install so there is no delete-vs-read race.
		if app_s.cfg.last_update_check == 0 {
			if legacy_ts := ops.load_legacy_update_check_time(app_s.data_dir); legacy_ts > 0 {
				app_s.cfg.last_update_check = legacy_ts
				persist_config_now(&app_s)
			}
		}
		fw_auto_check := true
		if exe, eok := exe_path_for_app(&app_s, context.temp_allocator); eok {
			if ops.firewall_pref_matches(app_s.cfg.firewall.executable, app_s.cfg.firewall.dismissed, exe) {
				fw_auto_check = false
			} else if ops.load_firewall_dismissed(app_s.data_dir, exe) {
				save_firewall_state_in_config(&app_s, exe, true)
				fw_auto_check = false
			}
		}
		start_firewall_check(&app_s, fw_auto_check)

		// Register FFmpeg base dir for on-demand loading (avutil/avcodec/swscale stay unloaded
		// until the user watches or shares a stream, saving ~114 MB RAM when idle).
		media.ffmpeg_set_base_dir(len(app_s.exe_dir_path) > 0 ? app_s.exe_dir_path : ".")

		// Run legacy cleanup in the background on startup.
		Bg_Init_Job :: struct {
			app_s:           ^App_State,
			base_dir:        string,
			data_dir:        string,
			migrated_legacy: bool,
		}
		bg_job := new(Bg_Init_Job)
		bg_job^ = Bg_Init_Job{
			app_s           = &app_s,
			base_dir        = strings.clone(len(app_s.exe_dir_path) > 0 ? app_s.exe_dir_path : "."),
			data_dir        = strings.clone(app_s.data_dir),
			migrated_legacy = init_migrated_legacy,
		}
		app_s.bg_init_thread = thread.create_and_start_with_data(bg_job, proc(data: rawptr) {
			defer free_all(context.temp_allocator)
			j := (^Bg_Init_Job)(data)
			defer {
				delete(j.base_dir)
				delete(j.data_dir)
				free(j)
			}
			when STARTUP_TIMING {
				bg_t0 := st_qpc()
				bg_freq: win.LARGE_INTEGER
				win.QueryPerformanceFrequency(&bg_freq)
			}
			ops.cleanup_legacy_rust_install(j.base_dir, j.data_dir, j.migrated_legacy)
			when STARTUP_TIMING { ops.diag_log_event(&j.app_s.diag_logger, "startup_timing", fmt.tprintf("phase=bg_cleanup ms=%.1f", st_ms(bg_t0, st_qpc(), i64(bg_freq)))) }
			ev := sdl3.Event{type = .USER}
			_ = sdl3.PushEvent(&ev)
		})
		if preview_update {
			ops.updater_set_preview_available(&app_s.updater, "0.15.0")
		} else {
			ops.updater_check_async(&app_s.updater, true)
		}
		when STARTUP_TIMING {
			t_post_show := st_qpc()
			ops.diag_log_event(&app_s.diag_logger, "startup_timing",
				fmt.tprintf("phase=show rtc_ms=%.1f pre_render_ms=%.1f show_ms=%.1f first_present_ms=%.1f post_show_ms=%.1f total_ms=%.1f",
					st_ms(t_rtc0, t_rtc1, st_freq),
					st_ms(t_rtc1, t_pre_render, st_freq),
					st_ms(t_pre_render, t_show, st_freq),
					st_ms(t_show, t_first_present, st_freq),
					st_ms(t_first_present, t_post_show, st_freq),
					st_ms(t_run_start, t_post_show, st_freq)))
		}
	}
	defer if !smoke {
		ui.uninstall_live_resize(&app_s.live_resize_hook)
	}

has_active_media :: proc(app_s: ^App_State) -> bool {
	if app_s.snap.busy || len(app_s.detached) > 0 || app_s.active_dialog == .Share {
		return true
	}
	if app.video_publisher_stats(&app_s.publisher, context.temp_allocator).active {
		return true
	}
	for m in app_s.snap.members {
		if m.sharing && m.watching && m.id != app_s.snap.local_id {
			return true
		}
	}
	return false
}

idle_poll_signature :: proc(app_s: ^App_State) -> u64 {
	h: u64 = 0xcbf29ce484222325
	mix_u64 :: proc(h: ^u64, v: u64) {
		h^ = (h^ ~ v) * 0x100000001b3
	}
	mix_str :: proc(h: ^u64, s: string) {
		mix_u64(h, hash.fnv64a(transmute([]u8)s))
	}
	mix_u64(&h, u64(app_s.snap.in_room ? 1 : 0))
	mix_u64(&h, u64(app_s.snap.busy ? 1 : 0))
	mix_str(&h, app_s.snap.status)
	mix_u64(&h, u64(app_s.snap.viewer_count))
	mix_u64(&h, u64(len(app_s.snap.members)))
	for m in app_s.snap.members {
		mix_str(&h, m.id)
		mix_str(&h, m.name)
		mix_u64(&h, u64(m.sharing ? 1 : 0) | (u64(m.watching ? 1 : 0) << 1) | (u64(m.connected ? 1 : 0) << 2))
		mix_u64(&h, m.avatar_epoch)
		mix_u64(&h, m.preview_epoch)
		mix_u64(&h, u64(m.width) | (u64(m.height) << 32))
		mix_u64(&h, u64(len(m.viewers)))
		if m.has_stream_info {
			mix_str(&h, m.stream_info.codec)
			mix_u64(&h, u64(m.stream_info.bitrate_kbps))
		}
	}
	mix_u64(&h, u64(app_s.active_dialog))
	mix_u64(&h, u64(app_s.fw_modal_open ? 1 : 0))
	mix_u64(&h, u64(app_s.toasts.count))
	up := ops.updater_snapshot(&app_s.updater, context.temp_allocator)
	mix_u64(&h, u64(up.phase))
	mix_u64(&h, up.download_received)
	mix_u64(&h, up.download_total)
	return h
}

	when STARTUP_TIMING {
		st_loop_iter := 0
		st_saw_click := false
	}

	for app_s.running {
		when STARTUP_TIMING {
			t_iter0 := st_qpc()
			st_waited := false
			st_ev_count := 0
			if st_loop_iter == 0 && !smoke {
				ops.diag_log_event(&app_s.diag_logger, "startup_timing",
					fmt.tprintf("phase=loop_enter after_show_ms=%.1f", st_ms(t_show_done, t_iter0, st_freq)))
			}
		}
		event: sdl3.Event
		got_event := false
		if !ctx.is_animating && app_s.idle_frames >= 2 && !has_active_media(&app_s) {
			got_event = sdl3.WaitEventTimeout(&event, 100)
			when STARTUP_TIMING { st_waited = true }
			if !got_event {
				prev_sig := idle_poll_signature(&app_s)
				poll_app_state(&app_s)
				free_all(context.temp_allocator)
				prev_ticks = sdl3.GetPerformanceCounter()
				if idle_poll_signature(&app_s) == prev_sig && !has_active_media(&app_s) {
					continue
				}
				app_s.idle_frames = 0
			} else {
				app_s.idle_frames = 0
			}
		} else {
			got_event = sdl3.PollEvent(&event)
		}
		when STARTUP_TIMING { t_after_wait := st_qpc() }

		for got_event {
			when STARTUP_TIMING {
				st_ev_count += 1
				if !st_saw_click && event.type == .MOUSE_BUTTON_DOWN && !smoke {
					st_saw_click = true
					ops.diag_log_event(&app_s.diag_logger, "startup_timing",
						fmt.tprintf("phase=first_click after_show_ms=%.1f", st_ms(t_show_done, st_qpc(), st_freq)))
				}
			}
			app_s.idle_frames = 0
			if detached_handle_sdl_event(&app_s, &event) {
				got_event = sdl3.PollEvent(&event)
				continue
			}
			#partial switch event.type {
			case .QUIT:
				app_s.running = false
			case .WINDOW_CLOSE_REQUESTED:
				if event.window.windowID == main_wid {
					app_s.running = false
				}
			case .WINDOW_MOVED:
				if event.window.windowID == main_wid {
					record_normal_window_bounds(&app_s)
				}
				ui.process_sdl_event(&ctx, &event)
			case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED, .WINDOW_DISPLAY_CHANGED, .WINDOW_MAXIMIZED, .WINDOW_RESTORED:
				if event.window.windowID == main_wid {
					flags := sdl3.GetWindowFlags(window)
					if !(.MINIMIZED in flags) {
						app_s.tb_maximized = (.MAXIMIZED in flags)
					}
					record_normal_window_bounds(&app_s)
					sync_main_window_size(&app_s, &ctx)
				}
				ui.process_sdl_event(&ctx, &event)
			case .KEY_DOWN:
				ctrl_down := (.LCTRL in event.key.mod) || (.RCTRL in event.key.mod)
				if event.key.windowID == main_wid && ctrl_down && event.key.key == sdl3.K_K && !event.key.repeat {
					if app_s.cmd_pal.open {
						app_s.cmd_pal.open = false
					} else {
						refresh_saved_themes(&app_s)
						ui.command_palette_open(&app_s.cmd_pal)
					}
				} else if event.key.windowID == main_wid && event.key.key == sdl3.K_ESCAPE && !app_s.cmd_pal.open && app_s.active_dialog == .None && !app_s.viewers_popover_open && !app_s.users_popover_open {
					if app_s.fullscreen {
						app_s.fullscreen = false
					} else if len(app_s.focus_peer) > 0 || app_s.solo_mode {
						delete(app_s.focus_peer)
						app_s.focus_peer = ""
						app_s.solo_mode = false
						app_s.focus_missing_since_ms = 0
					}
				} else {
					ui.process_sdl_event(&ctx, &event)
				}
			case:
				ui.process_sdl_event(&ctx, &event)
			}
			got_event = sdl3.PollEvent(&event)
		}
		if !app_s.running { break }
		when STARTUP_TIMING { t_after_events := st_qpc() }

		now_ticks := sdl3.GetPerformanceCounter()
		dt := f32(f64(now_ticks - prev_ticks) / freq)
		prev_ticks = now_ticks
		now_s := f64(now_ticks) / freq
		app_s.in_render = true
		sync_main_fullscreen(&app_s, &ctx, &backend, window)
		render_frame(&app_s, &ctx, dt, now_s)
		sync_main_fullscreen(&app_s, &ctx, &backend, window)
		render_detached_windows(&app_s, dt, now_s)
		app_s.in_render = false
		when STARTUP_TIMING {
			t_after_render := st_qpc()
			after_show := st_ms(t_show_done, t_after_render, st_freq)
			if !smoke && after_show <= 15000.0 {
				wait_ms := st_ms(t_iter0, t_after_wait, st_freq)
				ev_ms := st_ms(t_after_wait, t_after_events, st_freq)
				rend_ms := st_ms(t_after_events, t_after_render, st_freq)
				if st_loop_iter < 3 || (!st_waited && wait_ms >= 80.0) || ev_ms >= 80.0 || rend_ms >= 80.0 {
					ops.diag_log_event(&app_s.diag_logger, "startup_timing",
						fmt.tprintf("phase=frame iter=%d after_show_ms=%.1f waited=%v wait_ms=%.1f ev_ms=%.1f render_ms=%.1f evs=%d",
							st_loop_iter, after_show, st_waited, wait_ms, ev_ms, rend_ms, st_ev_count))
				}
			}
			st_loop_iter += 1
		}

		cursor_mode := 0
		if ctx.want_resize_ew {
			cursor_mode = 3
		} else if ctx.want_resize_ns {
			cursor_mode = 4
		} else if ctx.want_ibeam {
			cursor_mode = 2
		} else if ctx.want_hand {
			cursor_mode = 1
		}
		if cursor_mode != last_cursor_mode {
			last_cursor_mode = cursor_mode
			switch cursor_mode {
			case 0: if cur_arrow != nil { _ = sdl3.SetCursor(cur_arrow) }
			case 1: if cur_hand  != nil { _ = sdl3.SetCursor(cur_hand) }
			case 2: if cur_ibeam != nil { _ = sdl3.SetCursor(cur_ibeam) }
			case 3: if cur_ew    != nil { _ = sdl3.SetCursor(cur_ew) }
			case 4: if cur_ns    != nil { _ = sdl3.SetCursor(cur_ns) }
			}
		}

		if ctx.is_animating {
			app_s.idle_frames = 0
		} else {
			app_s.idle_frames += 1
		}
	}
	if app_s.peer_volumes_dirty {
		save_peer_volumes_now(&app_s)
	}
	if !smoke {
		ui.uninstall_live_resize(&app_s.live_resize_hook)
		// Hide windows immediately on close so teardown never looks frozen on screen.
		sdl3.HideWindow(window)
		close_all_detached_windows(&app_s)
		persist_config_now(&app_s)
		free_all(context.temp_allocator)
	}
	return true
}

redact_ws_url_queries :: proc(msg: string, allocator := context.temp_allocator) -> string {
	if !strings.contains(msg, "ws://") && !strings.contains(msg, "wss://") {
		return msg
	}
	b := strings.builder_make(0, len(msg), allocator)
	i := 0
	for i < len(msg) {
		rem := msg[i:]
		ws_idx := strings.index(rem, "ws://")
		wss_idx := strings.index(rem, "wss://")
		next_idx := -1
		if ws_idx >= 0 && (wss_idx < 0 || ws_idx < wss_idx) {
			next_idx = ws_idx
		} else if wss_idx >= 0 {
			next_idx = wss_idx
		}
		if next_idx < 0 {
			strings.write_string(&b, rem)
			break
		}
		strings.write_string(&b, rem[:next_idx])
		url_start := i + next_idx
		end := url_start
		q_pos := -1
		for end < len(msg) {
			ch := msg[end]
			if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '"' || ch == '\'' || ch == ')' || ch == ']' || ch == '>' {
				break
			}
			if ch == '?' && q_pos < 0 {
				q_pos = end
			}
			end += 1
		}
		if q_pos >= 0 {
			strings.write_string(&b, msg[url_start:q_pos])
			strings.write_string(&b, "?<redacted>")
		} else {
			strings.write_string(&b, msg[url_start:end])
		}
		i = end
	}
	return strings.to_string(b)
}

main :: proc() {
	_ = runtime.default_context()
	smoke := false
	preview_update := false
	for arg, idx in os.args {
		if idx == 0 { continue }
		switch arg {
		case "--smoke-test":
			smoke = true
		case "--preview-update":
			preview_update = true
		case "--firewall-status":
			if base, ok := config.exe_dir(context.temp_allocator); ok {
				exe, _ := filepath.join({base, "P2PShare.exe"}, context.temp_allocator)
				st := ops.query_firewall_status(exe)
				fmt.printf("configured=%v blocks=%d restricted=%d rule=%s err=%s\n",
					st.configured, st.app_udp_blocks, st.restricted_profiles, st.rule, st.err)
				ops.destroy_firewall_status(&st)
				os.exit(st.configured ? 0 : 2)
			}
			os.exit(1)
		case "--configure-firewall":
			os.exit(ops.configure_firewall_cli() ? 0 : 1)
		case "--apply-p2pshare-update":
			if idx + 2 < len(os.args) {
				pid, ok := strconv.parse_uint(os.args[idx+1], 10)
				if ok && ops.apply_staged_update_cli(u32(pid), os.args[idx+2]) {
					os.exit(0)
				}
			}
			os.exit(1)
		}
	}

	// Migrate older codecs/ + root DLL layouts into app/ before any delay-loaded DLL is mapped
	// (skip in dev source tree and --smoke-test).
	if !smoke {
		if base, bok := config.exe_dir(context.temp_allocator); bok {
			dev_marker, derr := filepath.join({base, "src", "main.odin"}, context.temp_allocator)
			if derr != nil || !os.exists(dev_marker) {
				ops.migrate_runtime_dll_layout(base)
			}
		}
	}
	configure_runtime_dll_dir()

	ok := false
	when ODIN_DEBUG {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		context.allocator = mem.tracking_allocator(&track)
		defer {
			if len(track.allocation_map) > 0 {
				fmt.eprintf("MEMORY LEAKS: %d allocations\n", len(track.allocation_map))
				for _, entry in track.allocation_map {
					fmt.eprintf("  - %d bytes at %v\n", entry.size, entry.location)
				}
				ok = false
			}
			if len(track.bad_free_array) > 0 {
				fmt.eprintf("BAD FREES: %d\n", len(track.bad_free_array))
				for entry in track.bad_free_array {
					fmt.eprintf("  - %p at %v\n", entry.memory, entry.location)
				}
				ok = false
			}
			mem.tracking_allocator_destroy(&track)
			if !ok {
				os.exit(1)
			}
		}
	}

	ok = run_app(smoke, preview_update)
	when !ODIN_DEBUG {
		if !ok {
			os.exit(1)
		}
	}
}
