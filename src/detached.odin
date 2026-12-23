package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:strings"
import sdl3 "vendor:sdl3"
import stbi "vendor:stb/image"
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"
import ui "customui:ui"
import clay "customui:ui/clay"
import "app"
import "config"
import net "net"
import "platform"

Detached_Window :: struct {
	peer_id:          string,
	peer_name:        string,
	window:           ^sdl3.Window,
	win_id:           sdl3.WindowID,
	swapchain:        ^dxgi.ISwapChain1,
	backend:          ui.Renderer_Backend,
	ctx:              ui.Context,
	last_srv:         ^d3d11.IShaderResourceView,
	last_w:           u32,
	last_h:           u32,
	tex_handle:       ui.Texture_Handle,
	avatar_tex:       ui.Texture_Handle,
	avatar_epoch:     u64,
	maximized:        bool,
	fullscreen:       bool,
	last_fullscreen:  bool,
	always_on_top:    bool,
	last_on_top:      bool,
	last_pw:          i32,
	last_ph:          i32,
	app_s_ptr:        ^App_State,
	live_resize_hook: ui.Live_Resize_Hook,
}

open_detached_window :: proc(app_s: ^App_State, peer_id, peer_name: string) -> bool {
	for dw in app_s.detached {
		if dw.peer_id == peer_id {
			if dw.window != nil { _ = sdl3.RaiseWindow(dw.window) }
			return true
		}
	}

	title := fmt.tprintf("P2PShare — %s", peer_name)
	w_c := strings.clone_to_cstring(title, context.temp_allocator)
	flags := sdl3.WINDOW_RESIZABLE | sdl3.WINDOW_HIGH_PIXEL_DENSITY
	win_ptr := sdl3.CreateWindow(w_c, 960, 560, flags)
	if win_ptr == nil { return false }

	sc, pw, ph, sc_ok := platform.d3d11_create_window_swapchain(app_s.host, win_ptr)
	if !sc_ok {
		sdl3.DestroyWindow(win_ptr)
		return false
	}

	dw := new(Detached_Window)
	dw.app_s_ptr = app_s
	dw.peer_id = strings.clone(peer_id)
	dw.peer_name = strings.clone(peer_name)
	dw.window = win_ptr
	dw.win_id = sdl3.GetWindowID(win_ptr)
	dw.swapchain = sc
	dw.last_pw = pw
	dw.last_ph = ph
	dw.tex_handle = ui.TEXTURE_INVALID
	dw.avatar_tex = ui.TEXTURE_INVALID

	bok: bool
	dw.backend, bok = ui.d3d11_init_with_device(app_s.host.device, app_s.host.ctx, sc, pw, ph)
	if !bok {
		sc->Release()
		sdl3.DestroyWindow(win_ptr)
		delete(dw.peer_id)
		delete(dw.peer_name)
		free(dw)
		return false
	}
	seed := current_theme_seed(app_s)
	cok: bool
	asset_dir := resolve_asset_dir(app_s.exe_dir_path, context.temp_allocator)
	dw.ctx, cok = ui.init(&dw.backend, seed, asset_dir, 512)
	if !cok {
		ui.backend_destroy(&dw.backend)
		sc->Release()
		sdl3.DestroyWindow(win_ptr)
		delete(dw.peer_id)
		delete(dw.peer_name)
		free(dw)
		return false
	}
	ui.set_semantic_outline(&dw.ctx, app_s.cfg.theme.semantic_outline)
	ui.set_palette(&dw.ctx, app_s.theme_palette_cache)
	dw.ctx.color_format = app_s.theme_color_format
	dw.ctx.color_hex_owner = 0
	shape := current_shape_preset(app_s)
	ui.set_shape(&dw.ctx, shape)
	ui.set_surface_style(&dw.ctx, shape == .Square ? .Flush : .Surface)
	ui.sync_window_theme(win_ptr, dw.ctx.base_palette, ui.is_flush(&dw.ctx), shape)
	ui.update_window_metrics(&dw.ctx, win_ptr)
	_ = ui.install_live_resize(&dw.live_resize_hook, win_ptr, &dw.ctx, on_detached_live_resize, dw)

	append(&app_s.detached, dw)
	return true
}

close_detached_window_at :: proc(app_s: ^App_State, idx: int) {
	if idx < 0 || idx >= len(app_s.detached) { return }
	dw := app_s.detached[idx]
	ui.uninstall_live_resize(&dw.live_resize_hook)
	if dw.tex_handle != ui.TEXTURE_INVALID {
		ui.d3d11_unwrap_external_srv(&dw.backend, dw.tex_handle)
		dw.tex_handle = ui.TEXTURE_INVALID
	}
	if dw.avatar_tex != ui.TEXTURE_INVALID {
		ui.d3d11_destroy_texture(&dw.backend, dw.avatar_tex)
		dw.avatar_tex = ui.TEXTURE_INVALID
	}
	ui.destroy(&dw.ctx)
	ui.backend_destroy(&dw.backend)
	if dw.swapchain != nil {
		dw.swapchain->Release()
		dw.swapchain = nil
	}
	if dw.window != nil {
		if dw.always_on_top { _ = sdl3.SetWindowAlwaysOnTop(dw.window, false) }
		if dw.fullscreen { _ = sdl3.SetWindowFullscreen(dw.window, false) }
		sdl3.DestroyWindow(dw.window)
		dw.window = nil
	}
	delete(dw.peer_id)
	delete(dw.peer_name)
	free(dw)
	ordered_remove(&app_s.detached, idx)
}

close_all_detached_windows :: proc(app_s: ^App_State) {
	for len(app_s.detached) > 0 {
		close_detached_window_at(app_s, len(app_s.detached) - 1)
	}
	delete(app_s.detached)
}

sync_detached_window_size :: proc(dw: ^Detached_Window) {
	if dw == nil || dw.window == nil { return }
	ui.update_window_metrics(&dw.ctx, dw.window)
	pw, ph: i32
	if sdl3.GetWindowSizeInPixels(dw.window, &pw, &ph) && pw > 0 && ph > 0 {
		if pw != dw.last_pw || ph != dw.last_ph {
			dw.last_pw = pw
			dw.last_ph = ph
			ui.d3d11_resize(&dw.backend, pw, ph)
		}
	}
}

detached_handle_sdl_event :: proc(app_s: ^App_State, ev: ^sdl3.Event) -> bool {
	if ev == nil || len(app_s.detached) == 0 { return false }
	wid: sdl3.WindowID = 0
	#partial switch ev.type {
	case .WINDOW_CLOSE_REQUESTED, .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED, .WINDOW_DISPLAY_CHANGED:
		wid = ev.window.windowID
	case .MOUSE_MOTION:
		wid = ev.motion.windowID
	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		wid = ev.button.windowID
	case .MOUSE_WHEEL:
		wid = ev.wheel.windowID
	case .KEY_DOWN, .KEY_UP:
		wid = ev.key.windowID
	case:
		return false
	}

	for i := 0; i < len(app_s.detached); i += 1 {
		dw := app_s.detached[i]
		if dw.win_id != wid { continue }
		if ev.type == .WINDOW_CLOSE_REQUESTED {
			close_detached_window_at(app_s, i)
			return true
		}
		if ev.type == .KEY_DOWN && ev.key.key == sdl3.K_ESCAPE && dw.fullscreen {
			dw.fullscreen = false
			return true
		}
		if ev.type == .WINDOW_RESIZED || ev.type == .WINDOW_PIXEL_SIZE_CHANGED || ev.type == .WINDOW_DISPLAY_SCALE_CHANGED || ev.type == .WINDOW_DISPLAY_CHANGED {
			sync_detached_window_size(dw)
			ui.process_sdl_event(&dw.ctx, ev)
			return true
		}
		ui.process_sdl_event(&dw.ctx, ev)
		return true
	}
	return false
}

@(private)
sync_detached_avatar :: proc(app_s: ^App_State, dw: ^Detached_Window) {
	if dw == nil { return }
	for m in app_s.snap.members {
		if m.id != dw.peer_id { continue }
		if m.avatar_epoch != 0 && m.avatar_epoch != dw.avatar_epoch {
			if bytes, ep, ok := net.session_copy_peer_avatar(&app_s.session, dw.peer_id, context.temp_allocator); ok {
				if dw.avatar_tex != ui.TEXTURE_INVALID {
					ui.d3d11_destroy_texture(&dw.backend, dw.avatar_tex)
					dw.avatar_tex = ui.TEXTURE_INVALID
				}
				if len(bytes) > 0 {
					w, h, comp: c.int
					pixels := stbi.load_from_memory(raw_data(bytes), c.int(len(bytes)), &w, &h, &comp, 4)
					if pixels != nil && w > 0 && h > 0 {
						dw.avatar_tex = ui.d3d11_create_rgba_texture(&dw.backend, i32(w), i32(h), pixels[:int(w)*int(h)*4])
					}
					if pixels != nil { stbi.image_free(pixels) }
				}
				dw.avatar_epoch = ep
			}
		}
		break
	}
}

sync_detached_fullscreen :: proc(dw: ^Detached_Window, smoke_test: bool) {
	if smoke_test || dw == nil || dw.window == nil { return }
	if dw.fullscreen != dw.last_fullscreen {
		dw.last_fullscreen = dw.fullscreen
		_ = sdl3.SetWindowFullscreen(dw.window, dw.fullscreen)
		_ = sdl3.SyncWindow(dw.window)
		ui.update_window_metrics(&dw.ctx, dw.window)
		pw, ph: i32
		if sdl3.GetWindowSizeInPixels(dw.window, &pw, &ph) && pw > 0 && ph > 0 {
			dw.last_pw = pw
			dw.last_ph = ph
			ui.d3d11_resize(&dw.backend, pw, ph)
		}
	}
}

on_detached_live_resize :: proc(userdata: rawptr, dt: f32, now_s: f64) {
	dw := (^Detached_Window)(userdata)
	if dw == nil || dw.app_s_ptr == nil { return }
	app_s := dw.app_s_ptr
	if !app_s.running || app_s.smoke_test || app_s.in_render { return }
	app_s.in_render = true
	defer app_s.in_render = false
	_ = render_detached_window_one(app_s, dw, dt, now_s, false)
	free_all(context.temp_allocator)
}

render_detached_window_one :: proc(app_s: ^App_State, dw: ^Detached_Window, dt: f32, now_s: f64, allow_side_effects: bool) -> bool {
	if dw == nil { return false }
	lang := app_s.cfg.language
	if allow_side_effects {
		sync_detached_fullscreen(dw, app_s.smoke_test)
	}
	if !app_s.smoke_test {
		sync_detached_window_size(dw)
	}
	view, has_view := app.video_receiver_get_view(&app_s.receiver, dw.peer_id)
	if !dw.ctx.in_live_resize {
		sync_detached_avatar(app_s, dw)
	}

	peer_codec := ""
	peer_kbps: u32 = 0
	for m in app_s.snap.members {
		if m.id == dw.peer_id {
			peer_codec = m.has_stream_info && len(m.stream_info.codec) > 0 ? m.stream_info.codec : m.codec
			peer_kbps = m.has_stream_info ? m.stream_info.bitrate_kbps : u32(0)
			disp := format_peer_label(app_s, dw.peer_id, m.name, false)
			if disp != dw.peer_name {
				delete(dw.peer_name)
				dw.peer_name = strings.clone(disp)
				if allow_side_effects && dw.window != nil {
					_ = sdl3.SetWindowTitle(dw.window, strings.clone_to_cstring(fmt.tprintf("P2PShare — %s", disp), context.temp_allocator))
				}
			}
			break
		}
	}

	if has_view && view.srv != nil {
		if dw.last_srv != view.srv || dw.last_w != view.width || dw.last_h != view.height {
			if dw.tex_handle != ui.TEXTURE_INVALID {
				ui.d3d11_unwrap_external_srv(&dw.backend, dw.tex_handle)
			}
			dw.tex_handle = ui.d3d11_wrap_external_srv(&dw.backend, view.srv, i32(view.width), i32(view.height))
			dw.last_srv = view.srv
			dw.last_w = view.width
			dw.last_h = view.height
		}
	} else if dw.tex_handle != ui.TEXTURE_INVALID {
		ui.d3d11_unwrap_external_srv(&dw.backend, dw.tex_handle)
		dw.tex_handle = ui.TEXTURE_INVALID
		dw.last_srv = nil
	}

	ui.begin_frame(&dw.ctx, dw.ctx.window_w, dw.ctx.window_h, dt, now_s)
	p := ui.palette(&dw.ctx)
	m := ui.metrics(&dw.ctx)

	should_close := false
	pa := get_or_create_peer_audio(app_s, dw.peer_id)

		if dw.fullscreen {
			vid_key, _ := ui.key_from_string("##det_fs_canvas")
			bar_w := min(f32(452), max(dw.ctx.window_w - 24, 200))
			bar_h := max(math.round(56 * m.scale), m.control_h + 20)
			bar_x := (dw.ctx.window_w - bar_w) * 0.5
			bar_y := dw.ctx.window_h - bar_h - 18
			bar_rect := ui.Rect{bar_x, bar_y, bar_x + bar_w, bar_y + bar_h}
			show_bar := dw.ctx.input.pointer_pos.y >= dw.ctx.window_h - (bar_h + 54) || (dw.ctx.active_key != 0 && dw.ctx.active_key != vid_key)
			if show_bar {
				ui.register_blacklist_rect(&dw.ctx, bar_rect, 1)
			}
			prev_hand := dw.ctx.want_hand
			vid_sig := ui.signal_from_key(&dw.ctx, vid_key)
			dw.ctx.want_hand = prev_hand
			if ui.double_clicked(vid_sig) {
				dw.fullscreen = false
			}

			if clay.UI(ui.clay_id(vid_key))({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
					childAlignment  = {x = .Center, y = .Center},
					layoutDirection = .TopToBottom,
				},
				backgroundColor = {0, 0, 0, 1},
			}) {
				if dw.tex_handle != ui.TEXTURE_INVALID && dw.last_w > 0 && dw.last_h > 0 {
					avail_w := max(dw.ctx.window_w, 1)
					avail_h := max(dw.ctx.window_h, 1)
					scale := min(avail_w / f32(dw.last_w), avail_h / f32(dw.last_h))
					_ = ui.image(&dw.ctx, "##det_fs_video", dw.tex_handle, max(f32(dw.last_w) * scale, 1), max(f32(dw.last_h) * scale, 1))
				} else {
					clay.TextDynamic(config.tr(lang, .Waiting_Preview), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_md})
				}

				if show_bar {
					ui.push_overlay(&dw.ctx, true)
					defer ui.pop_overlay(&dw.ctx)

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
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
						border          = {color = p.border_subtle, width = clay.BorderOutside(1)},
					}) {
						if ui.clicked(ui.button(&dw.ctx, fmt.tprintf("%s [Esc]##det_fs_exit", config.tr(lang, .Exit_Fullscreen)), .Secondary, ui.ICON_MINIMIZE_2)) {
							dw.fullscreen = false
						}
						fm := m
						fm.font_size_xs = m.font_size_sm
						ui.push_metrics(&dw.ctx, fm)
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, layoutDirection = .LeftToRight, childAlignment = {y = .Center}}}) {
							if ui.audio_fader(&dw.ctx, "##det_fs_fader", &pa.volume, &pa.muted, 0, 200, f32(max(app_s.cfg.volume_step_percent, 1))) {
								app.audio_runtime_set_peer_gain(&app_s.audio_rt, dw.peer_id, pa.volume, pa.muted)
								app_s.peer_volumes_dirty = true
							}
						}
						ui.pop_metrics(&dw.ctx)
					}
				}
			}
		} else {
			meta_h := max(math.round(28 * m.scale), 26)
			avail_w := max(dw.ctx.window_w, 1)
			avail_h := max(dw.ctx.window_h - meta_h, 1)

			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
					layoutDirection = .TopToBottom,
				},
				backgroundColor = VIDEO_BG_COLOR,
			}) {
				vid_key, _ := ui.key_from_string("##det_vid_canvas")
				prev_hand := dw.ctx.want_hand
				vid_sig := ui.signal_from_key(&dw.ctx, vid_key)
				dw.ctx.want_hand = prev_hand
				if ui.double_clicked(vid_sig) {
					dw.fullscreen = true
				}

				if clay.UI(ui.clay_id(vid_key))({
					layout = {
						sizing         = {width = clay.SizingGrow(), height = clay.SizingGrow()},
						childAlignment = {x = .Center, y = .Center},
					},
					backgroundColor = VIDEO_BG_COLOR,
				}) {
					if dw.tex_handle != ui.TEXTURE_INVALID && dw.last_w > 0 && dw.last_h > 0 {
						scale := min(avail_w / f32(dw.last_w), avail_h / f32(dw.last_h))
						_ = ui.image(&dw.ctx, "##det_video", dw.tex_handle, max(f32(dw.last_w) * scale, 1), max(f32(dw.last_h) * scale, 1))
					} else {
						clay.TextDynamic(config.tr(lang, .Waiting_Preview), clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_md})
					}
				}

				// Slim single-row stream bar matching main window
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(meta_h)},
						padding         = {left = 8, right = 6},
						childGap        = 6,
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
					backgroundColor = p.bg_1,
					border          = {color = p.border_subtle, width = {top = 1}},
				}) {
					bm := compact_bar_metrics(&dw.ctx)
					bm.control_h = max(meta_h - 6, 20)
					ui.push_metrics(&dw.ctx, bm)
					defer ui.pop_metrics(&dw.ctx)

					if clay.UI()({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
							childGap        = 8,
							childAlignment  = {y = .Center},
							layoutDirection = .LeftToRight,
						},
						clip = {horizontal = true},
					}) {
						clay.TextDynamic(dw.peer_name, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_md, wrapMode = .None})
						if dw.last_w > 0 && dw.last_h > 0 {
							det_fps := has_view ? view.fps : u32(0)
							stats_txt := format_stream_stats(dw.last_w, dw.last_h, peer_codec, peer_kbps, det_fps)
							clay.TextDynamic(stats_txt, clay.TextElementConfig{textColor = p.text_secondary, fontId = ui.FONT_ID_MONO, fontSize = m.font_size_sm, wrapMode = .None})
						}
					}

					fader_w: f32 = dw.ctx.window_w < 380 ? 28 * m.scale : (dw.ctx.window_w < 540 ? 120 * m.scale : 168 * m.scale)
					fm := bm
					fm.font_size_xs = m.font_size_sm
					ui.push_metrics(&dw.ctx, fm)
					if clay.UI()({layout = {sizing = {width = clay.SizingFixed(fader_w), height = clay.SizingFit()}}}) {
						if ui.audio_fader(&dw.ctx, "##det_fader", &pa.volume, &pa.muted, 0, 200, f32(max(app_s.cfg.volume_step_percent, 1))) {
							app.audio_runtime_set_peer_gain(&app_s.audio_rt, dw.peer_id, pa.volume, pa.muted)
							app_s.peer_volumes_dirty = true
						}
					}
					ui.pop_metrics(&dw.ctx)

					btn_sz := max(meta_h - 6, 20)
					stop_sig := ui.icon_button(&dw.ctx, "##det_stop_watch", ui.ICON_X, .Ghost, btn_sz)
					if ui.hovering(stop_sig) {
						ui.tooltip(&dw.ctx, stop_sig.key, config.tr(lang, .Stop_Watching))
					}
					if ui.clicked(stop_sig) {
						toggle_watch_peer(app_s, dw.peer_id, false)
						should_close = true
					}

					pin_sig := ui.icon_button(
						&dw.ctx,
						"##det_pin",
						dw.always_on_top ? ui.ICON_PIN_OFF : ui.ICON_PIN,
						dw.always_on_top ? .Secondary : .Ghost,
						btn_sz,
					)
					if ui.hovering(pin_sig) {
						ui.tooltip(&dw.ctx, pin_sig.key, dw.always_on_top ? config.tr(lang, .Unpin_Top) : config.tr(lang, .Always_On_Top))
					}
					if ui.clicked(pin_sig) {
						dw.always_on_top = !dw.always_on_top
					}

					full_sig := ui.icon_button(&dw.ctx, "##det_full", ui.ICON_MAXIMIZE_2, .Ghost, btn_sz)
					if ui.hovering(full_sig) {
						ui.tooltip(&dw.ctx, full_sig.key, config.tr(lang, .Fullscreen))
					}
					if ui.clicked(full_sig) {
						dw.fullscreen = true
					}
				}
			}
		}

	ui.end_frame_and_render(&dw.ctx, !app_s.smoke_test)

	if allow_side_effects && !app_s.smoke_test && dw.window != nil {
		if dw.always_on_top != dw.last_on_top {
			dw.last_on_top = dw.always_on_top
			_ = sdl3.SetWindowAlwaysOnTop(dw.window, dw.always_on_top)
		}
		sync_detached_fullscreen(dw, app_s.smoke_test)
	}
	return should_close
}

render_detached_windows :: proc(app_s: ^App_State, dt: f32, now_s: f64) {
	for i := len(app_s.detached) - 1; i >= 0; i -= 1 {
		dw := app_s.detached[i]
		if render_detached_window_one(app_s, dw, dt, now_s, true) {
			close_detached_window_at(app_s, i)
		}
	}
}
