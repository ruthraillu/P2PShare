package app

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import win "core:sys/windows"
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"
import stbi "vendor:stb/image"
import ui "customui:ui"
import "../config"
import "../media"
import net "../net"
import "../platform"

AUDIO_FRAME_SAMPLES :: media.AUDIO_FRAMES  // 480 frames = 10 ms at 48 kHz
AUDIO_FRAME_FLOATS  :: media.AUDIO_SAMPLES // 960 stereo f32 samples

Peer_Gain_Entry :: struct {
	volume_pct: f32,
	muted:      bool,
}

Desired_Audio_Pid :: struct {
	pid: u32,
	exe: string,
}

Audio_Runtime :: struct {
	mu:         sync.Mutex,
	allocator:  runtime.Allocator,
	running:    bool,
	session:    ^net.Session,
	mixer:      media.Audio_Mixer,

	desired_buffer_ms: u32,
	peer_gains:        map[string]Peer_Gain_Entry,
	gains_dirty:       bool,

	cap_generation:   u64,
	cap_enabled:      bool,
	cap_mode:         platform.Audio_Filter_Mode,
	cap_target_pid:   u32,
	cap_bitrate_kbps: u32,
	cap_extra_procs:  [dynamic]string,
	cap_excl_procs:   [dynamic]string,

	disc_seq:  u64,
	disc_gen:  u64,
	disc_pids: [dynamic]Desired_Audio_Pid,

	log_fn:       Publisher_Log_Proc,
	log_userdata: rawptr,

	render_thread: ^thread.Thread,
	cap_thread:    ^thread.Thread,
	disc_thread:   ^thread.Thread,
}

audio_runtime_set_logger :: proc(ar: ^Audio_Runtime, fn: Publisher_Log_Proc, userdata: rawptr) {
	if ar == nil { return }
	sync.mutex_lock(&ar.mu)
	ar.log_fn = fn
	ar.log_userdata = userdata
	sync.mutex_unlock(&ar.mu)
}

@(private)
audio_log :: proc(ar: ^Audio_Runtime, event, detail: string) {
	if ar == nil { return }
	sync.mutex_lock(&ar.mu)
	fn := ar.log_fn
	ud := ar.log_userdata
	sync.mutex_unlock(&ar.mu)
	if fn != nil { fn(ud, event, detail) }
}

audio_runtime_init :: proc(ar: ^Audio_Runtime, session: ^net.Session, buffer_ms: u32, allocator := context.allocator) {
	ar^ = {}
	ar.allocator = allocator
	ar.session = session
	ar.running = true
	ar.desired_buffer_ms = clamp(buffer_ms, 10, 500)
	ar.cap_bitrate_kbps = 96
	ar.peer_gains = make(map[string]Peer_Gain_Entry, 16, allocator)
	ar.cap_extra_procs = make([dynamic]string, allocator)
	ar.cap_excl_procs = make([dynamic]string, allocator)
	ar.disc_pids = make([dynamic]Desired_Audio_Pid, allocator)
	media.audio_mixer_init(&ar.mixer, ar.desired_buffer_ms, allocator)

	ar.render_thread = thread.create_and_start_with_data(ar, proc(data: rawptr) {
		audio_render_loop((^Audio_Runtime)(data))
	})
	ar.disc_thread = thread.create_and_start_with_data(ar, proc(data: rawptr) {
		audio_discovery_loop((^Audio_Runtime)(data))
	})
	ar.cap_thread = thread.create_and_start_with_data(ar, proc(data: rawptr) {
		audio_capture_loop((^Audio_Runtime)(data))
	})
}

audio_runtime_destroy :: proc(ar: ^Audio_Runtime) {
	if ar == nil { return }
	sync.mutex_lock(&ar.mu)
	ar.running = false
	sync.mutex_unlock(&ar.mu)

	if ar.render_thread != nil {
		thread.join(ar.render_thread)
		thread.destroy(ar.render_thread)
		ar.render_thread = nil
	}
	if ar.cap_thread != nil {
		thread.join(ar.cap_thread)
		thread.destroy(ar.cap_thread)
		ar.cap_thread = nil
	}
	if ar.disc_thread != nil {
		thread.join(ar.disc_thread)
		thread.destroy(ar.disc_thread)
		ar.disc_thread = nil
	}

	sync.mutex_lock(&ar.mu)
	for k, _ in ar.peer_gains { delete(k, ar.allocator) }
	delete(ar.peer_gains)
	for s in ar.cap_extra_procs { delete(s, ar.allocator) }
	delete(ar.cap_extra_procs)
	for s in ar.cap_excl_procs { delete(s, ar.allocator) }
	delete(ar.cap_excl_procs)
	for d in ar.disc_pids { delete(d.exe, ar.allocator) }
	delete(ar.disc_pids)
	sync.mutex_unlock(&ar.mu)

	media.audio_mixer_destroy(&ar.mixer)
}

audio_runtime_set_buffer_ms :: proc(ar: ^Audio_Runtime, buffer_ms: u32) {
	if ar == nil { return }
	sync.mutex_lock(&ar.mu)
	ar.desired_buffer_ms = clamp(buffer_ms, 10, 500)
	sync.mutex_unlock(&ar.mu)
}

audio_runtime_set_peer_gain :: proc(ar: ^Audio_Runtime, peer_id: string, volume_pct: f32, muted: bool) {
	if ar == nil { return }
	sync.mutex_lock(&ar.mu)
	if _, exists := ar.peer_gains[peer_id]; exists {
		ar.peer_gains[peer_id] = Peer_Gain_Entry{volume_pct, muted}
	} else {
		ar.peer_gains[strings.clone(peer_id, ar.allocator)] = Peer_Gain_Entry{volume_pct, muted}
	}
	ar.gains_dirty = true
	sync.mutex_unlock(&ar.mu)
}

audio_runtime_set_capture :: proc(
	ar: ^Audio_Runtime,
	enabled: bool,
	mode: platform.Audio_Filter_Mode,
	target_pid: u32,
	extra_procs: []string,
	excl_procs: []string,
	bitrate_kbps: u32,
) {
	if ar == nil { return }
	sync.mutex_lock(&ar.mu)
	ar.cap_enabled = enabled
	ar.cap_mode = mode
	ar.cap_target_pid = target_pid
	ar.cap_bitrate_kbps = clamp(bitrate_kbps, 24, 256)
	for s in ar.cap_extra_procs { delete(s, ar.allocator) }
	clear(&ar.cap_extra_procs)
	for s in extra_procs {
		append(&ar.cap_extra_procs, strings.clone(s, ar.allocator))
	}
	for s in ar.cap_excl_procs { delete(s, ar.allocator) }
	clear(&ar.cap_excl_procs)
	for s in excl_procs {
		append(&ar.cap_excl_procs, strings.clone(s, ar.allocator))
	}
	ar.cap_generation += 1
	sync.mutex_unlock(&ar.mu)
}

@(private)
audio_render_loop :: proc(ar: ^Audio_Runtime) {
	_ = win.timeBeginPeriod(1)
	defer _ = win.timeEndPeriod(1)

	player: platform.Wasapi_Player_Handle
	last_open_attempt: time.Tick
	last_endpoint_check: time.Tick
	cur_endpoint_id := ""
	pcm: [AUDIO_FRAME_FLOATS]f32
	has_pending_pcm := false
	known_gains := make(map[string]Peer_Gain_Entry, 16, ar.allocator)
	rtp_state := make(map[string]media.Audio_Rtp_Unwrap, 16, ar.allocator)
	rx_pkts := u64(0)
	reanchors := u64(0)
	prev_played := u64(0)
	prev_late := u64(0)
	prev_concealed := u64(0)
	prev_resets := u64(0)
	prev_overflows := u64(0)
	last_stats_tick := time.tick_now()

	defer {
		delete(cur_endpoint_id, ar.allocator)
		for k, _ in known_gains { delete(k, ar.allocator) }
		delete(known_gains)
		for k, _ in rtp_state { delete(k, ar.allocator) }
		delete(rtp_state)
		if player != nil {
			platform.ps_wasapi_play_close(player)
			player = nil
		}
		free_all(context.temp_allocator)
	}

	for {
		defer free_all(context.temp_allocator)

		sync.mutex_lock(&ar.mu)
		alive := ar.running
		buf_ns := i64(ar.desired_buffer_ms) * media.NS_PER_MS
		buf_ms := ar.desired_buffer_ms
		dirty := ar.gains_dirty
		ar.gains_dirty = false
		gains_copy := make(map[string]Peer_Gain_Entry, len(ar.peer_gains) + 1, context.temp_allocator)
		if dirty {
			for k, v in ar.peer_gains {
				gains_copy[strings.clone(k, context.temp_allocator)] = v
			}
		}
		sync.mutex_unlock(&ar.mu)
		if !alive { break }

		ar.mixer.buffer_ns = buf_ns
		if dirty {
			for k, v in gains_copy {
				if _, exists := known_gains[k]; exists {
					known_gains[k] = v
				} else {
					known_gains[strings.clone(k, ar.allocator)] = v
				}
				media.audio_mixer_set_peer_gain(&ar.mixer, k, v.volume_pct / 100.0, v.muted)
			}
		}

		for i := 0; i < 32; i += 1 {
			pkt, ok := net.session_pop_audio_packet(ar.session, context.temp_allocator)
			if !ok { break }
			now_ns := time.tick_now()._nsec
			micros: u64
			reanchored := false
			if st, has := &rtp_state[pkt.peer_id]; has {
				micros, reanchored = media.audio_rtp_unwrap_micros(st, pkt.rtp_ts, now_ns)
			} else {
				st_new: media.Audio_Rtp_Unwrap
				micros, reanchored = media.audio_rtp_unwrap_micros(&st_new, pkt.rtp_ts, now_ns)
				rtp_state[strings.clone(pkt.peer_id, ar.allocator)] = st_new
			}
			rx_pkts += 1
			if reanchored { reanchors += 1 }
			_ = media.audio_mixer_push(&ar.mixer, pkt.peer_id, micros, pkt.data, now_ns)
			if g, has_g := known_gains[pkt.peer_id]; has_g {
				media.audio_mixer_set_peer_gain(&ar.mixer, pkt.peer_id, g.volume_pct / 100.0, g.muted)
			}
			net.destroy_encoded_audio_packet(&pkt, context.temp_allocator)
		}

		now := time.tick_now()
		if time.tick_diff(last_endpoint_check, now) >= time.Second {
			last_endpoint_check = now
			ep := platform.wasapi_default_render_id(context.temp_allocator)
			if len(ep) > 0 && ep != cur_endpoint_id {
				if len(cur_endpoint_id) > 0 && player != nil {
					platform.ps_wasapi_play_close(player)
					player = nil
					has_pending_pcm = false
					last_open_attempt = {}
				}
				delete(cur_endpoint_id, ar.allocator)
				cur_endpoint_id = strings.clone(ep, ar.allocator)
			}
		}

		if player == nil && time.tick_diff(last_open_attempt, now) >= 2 * time.Second {
			last_open_attempt = now
			h, _, ok := platform.wasapi_play_open()
			if ok { player = h }
		}

		if player != nil {
			for step := 0; step < 4; step += 1 {
				if !has_pending_pcm {
					media.audio_mixer_render(&ar.mixer, time.tick_now()._nsec, pcm[:])
					has_pending_pcm = true
				}
				wrote := platform.ps_wasapi_play_write(player, &pcm[0], AUDIO_FRAME_SAMPLES)
				if wrote < 0 {
					platform.ps_wasapi_play_close(player)
					player = nil
					has_pending_pcm = false
					break
				}
				if wrote == 0 {
					// WASAPI ring buffer is full; keep pending frame for next tick.
					break
				}
				has_pending_pcm = false
			}
			time.sleep(3 * time.Millisecond)
		} else {
			time.sleep(20 * time.Millisecond)
		}

		if time.tick_diff(last_stats_tick, now) >= 5 * time.Second {
			last_stats_tick = now
			if rx_pkts > 0 {
				st := ar.mixer.stats
				audio_log(ar, "audio_rx_stats", fmt.tprintf(
					"rx_pkts=%d played=%d late=%d concealed=%d resets=%d overflows=%d reanchors=%d mixer_buf_ms=%d delay_ms=%d",
					rx_pkts, st.played - prev_played, st.late - prev_late, st.concealed - prev_concealed,
					st.resets - prev_resets, st.overflows - prev_overflows, reanchors, buf_ms,
					net.session_get_playback_delay_ms(ar.session),
				))
				rx_pkts = 0
				reanchors = 0
				prev_played = st.played
				prev_late = st.late
				prev_concealed = st.concealed
				prev_resets = st.resets
				prev_overflows = st.overflows
			}
		}
	}
}

@(private)
qpc_now_100ns :: proc() -> i64 {
	freq, count: win.LARGE_INTEGER
	if !win.QueryPerformanceFrequency(&freq) || freq <= 0 { return 0 }
	if !win.QueryPerformanceCounter(&count) || count <= 0 { return 0 }
	return i64((i128(count) * 10_000_000) / i128(freq))
}

@(private)
audio_discovery_loop :: proc(ar: ^Audio_Runtime) {
	self_pid := u32(win.GetCurrentProcessId())
	last_gen := u64(0)
	last_scan: time.Tick

	for {
		defer free_all(context.temp_allocator)

		sync.mutex_lock(&ar.mu)
		alive := ar.running
		enabled := ar.cap_enabled
		mode := ar.cap_mode
		target_pid := ar.cap_target_pid
		gen := ar.cap_generation
		extra := make([]string, len(ar.cap_extra_procs), context.temp_allocator)
		for s, i in ar.cap_extra_procs { extra[i] = strings.clone(s, context.temp_allocator) }
		excl := make([]string, len(ar.cap_excl_procs), context.temp_allocator)
		for s, i in ar.cap_excl_procs { excl[i] = strings.clone(s, context.temp_allocator) }
		sync.mutex_unlock(&ar.mu)

		if !alive { break }
		filtered := enabled && (mode == .Exclude_Processes || mode == .Include_Processes)
		if !filtered {
			last_gen = 0
			time.sleep(50 * time.Millisecond)
			continue
		}

		now := time.tick_now()
		if gen == last_gen && time.tick_diff(last_scan, now) < 250 * time.Millisecond {
			time.sleep(50 * time.Millisecond)
			continue
		}
		last_gen = gen
		last_scan = now

		tree := platform.process_snapshot(context.temp_allocator)
		pids: [dynamic]u32
		if mode == .Include_Processes {
			pids = platform.select_included_pids(&tree, target_pid, extra, self_pid, context.temp_allocator)
		} else {
			act := platform.active_audio_pids(context.temp_allocator)
			pids = platform.select_excluded_pids(&tree, act[:], excl, self_pid, context.temp_allocator)
		}

		resolved := make([dynamic]Desired_Audio_Pid, 0, len(pids), ar.allocator)
		for pid in pids {
			exe := ""
			if node, ok := tree[pid]; ok { exe = node.exe_lower }
			append(&resolved, Desired_Audio_Pid{pid = pid, exe = strings.clone(exe, ar.allocator)})
		}
		platform.destroy_process_snapshot(&tree, context.temp_allocator)

		sync.mutex_lock(&ar.mu)
		if ar.running && ar.cap_generation == gen {
			for d in ar.disc_pids { delete(d.exe, ar.allocator) }
			clear(&ar.disc_pids)
			append(&ar.disc_pids, ..resolved[:])
			delete(resolved)
			ar.disc_gen = gen
			ar.disc_seq += 1
		} else {
			for d in resolved { delete(d.exe, ar.allocator) }
			delete(resolved)
		}
		sync.mutex_unlock(&ar.mu)
	}
}

@(private)
audio_capture_loop :: proc(ar: ^Audio_Runtime) {
	_ = win.timeBeginPeriod(1)
	defer _ = win.timeEndPeriod(1)

	Capture_Slot :: struct {
		handle:         platform.Wasapi_Capture_Handle,
		exe:            string,
		fallback_frame: u64,
		has_fallback:   bool,
	}

	handles := make(map[u32]Capture_Slot, 16, ar.allocator)
	enc: media.Audio_Encoder
	has_enc := false
	cur_bitrate := u32(0)
	cur_gen := u64(0)
	seen_disc_seq := u64(0)
	last_direct_scan: time.Tick
	accum := make([dynamic]f32, 0, AUDIO_FRAME_FLOATS * 4, ar.allocator)
	read_buf := make([]f32, 4800 * 2, ar.allocator)
	emitted := make([dynamic][media.AUDIO_SAMPLES]f32, 0, 8, ar.allocator)
	tl: media.Capture_Timeline
	media.capture_timeline_init(&tl, ar.allocator)
	opus_out: [4096]u8
	cap_pts_us := u64(0)

	cap_pkts := u64(0)
	non_silent_pkts := u64(0)
	ts_err_pkts := u64(0)
	disc_pkts := u64(0)
	tx_pkts := u64(0)
	lag_min_ms := f64(1e9)
	lag_max_ms := f64(-1e9)
	last_stats_tick := time.tick_now()

	close_all_handles :: proc(handles: ^map[u32]Capture_Slot, alloc: runtime.Allocator) {
		for _, slot in handles^ {
			if slot.handle != nil { platform.ps_wasapi_cap_close(slot.handle) }
			delete(slot.exe, alloc)
		}
		clear(handles)
	}

	defer {
		close_all_handles(&handles, ar.allocator)
		delete(handles)
		delete(accum)
		delete(read_buf, ar.allocator)
		delete(emitted)
		media.capture_timeline_destroy(&tl)
		if has_enc { media.audio_encoder_close(&enc) }
		free_all(context.temp_allocator)
	}

	for {
		defer free_all(context.temp_allocator)

		sync.mutex_lock(&ar.mu)
		alive := ar.running
		enabled := ar.cap_enabled
		mode := ar.cap_mode
		target_pid := ar.cap_target_pid
		bitrate := ar.cap_bitrate_kbps
		gen := ar.cap_generation
		extra_len := len(ar.cap_extra_procs)
		excl_len := len(ar.cap_excl_procs)
		disc_ready := (mode == .Exclude_Processes || mode == .Include_Processes) && ar.disc_gen == gen && ar.disc_seq != seen_disc_seq
		disc_copy: [dynamic]Desired_Audio_Pid
		if disc_ready {
			seen_disc_seq = ar.disc_seq
			disc_copy = make([dynamic]Desired_Audio_Pid, 0, len(ar.disc_pids), context.temp_allocator)
			for d in ar.disc_pids {
				append(&disc_copy, Desired_Audio_Pid{pid = d.pid, exe = strings.clone(d.exe, context.temp_allocator)})
			}
		}
		sync.mutex_unlock(&ar.mu)

		if !alive { break }
		if !enabled {
			if len(handles) > 0 { close_all_handles(&handles, ar.allocator) }
			if has_enc {
				media.audio_encoder_close(&enc)
				has_enc = false
			}
			clear(&accum)
			tl.initialized = false
			cap_pts_us = 0
			time.sleep(30 * time.Millisecond)
			continue
		}

		if !has_enc || cur_bitrate != bitrate {
			if has_enc { media.audio_encoder_close(&enc) }
			enc, has_enc = media.audio_encoder_open(bitrate)
			cur_bitrate = bitrate
		}

		now := time.tick_now()
		gen_changed := gen != cur_gen
		if gen_changed {
			close_all_handles(&handles, ar.allocator)
			clear(&accum)
			tl.initialized = false
			cur_gen = gen
			seen_disc_seq = 0
			last_direct_scan = {}
			cap_pkts = 0
			non_silent_pkts = 0
			ts_err_pkts = 0
			disc_pkts = 0
			tx_pkts = 0
			lag_min_ms = 1e9
			lag_max_ms = -1e9
			last_stats_tick = now
			audio_log(ar, "audio_capture_mode", fmt.tprintf("mode=%v target_pid=%d bitrate=%d extra=%d excl=%d", mode, target_pid, bitrate, extra_len, excl_len))
		}

		use_timeline := mode == .Exclude_Processes || mode == .Include_Processes
		need_reconcile := false
		desired := make(map[u32]string, 16, context.temp_allocator)
		if use_timeline {
			if disc_ready {
				need_reconcile = true
				for d in disc_copy {
					desired[d.pid] = d.exe
				}
			}
		} else if gen_changed || (len(handles) == 0 && time.tick_diff(last_direct_scan, now) >= time.Second) {
			need_reconcile = true
			last_direct_scan = now
			if mode == .Plain_Desktop {
				desired[0] = "desktop"
			} else if target_pid != 0 {
				desired[target_pid] = "process"
			}
		}

		if need_reconcile {
			prev_count := len(handles)
			changed := false

			stale := make([dynamic]u32, context.temp_allocator)
			for pid, _ in handles {
				if !(pid in desired) { append(&stale, pid) }
			}
			for pid in stale {
				if slot, ok := handles[pid]; ok {
					if slot.handle != nil { platform.ps_wasapi_cap_close(slot.handle) }
					delete(slot.exe, ar.allocator)
				}
				delete_key(&handles, pid)
				changed = true
			}
			// select_excluded_pids returns allowed PIDs to include, so all process-loopback modes use include_tree = true.
			for pid, exe in desired {
				if pid in handles { continue }
				h: platform.Wasapi_Capture_Handle
				err_s: string
				ok: bool
				if pid == 0 {
					h, err_s, ok = platform.wasapi_cap_open_desktop()
				} else {
					h, err_s, ok = platform.wasapi_cap_open_process(pid, true)
				}
				if ok && h != nil {
					handles[pid] = Capture_Slot{handle = h, exe = strings.clone(exe, ar.allocator)}
					changed = true
				} else {
					audio_log(ar, "audio_capture_open", fmt.tprintf("pid=%d exe=%s mode=%v ok=false err=%s", pid, exe, mode, err_s))
				}
			}
			if changed {
				b := strings.builder_make(context.temp_allocator)
				first_pid := true
				for pid, slot in handles {
					if !first_pid { strings.write_byte(&b, ',') }
					fmt.sbprintf(&b, "%d:%s", pid, slot.exe)
					first_pid = false
				}
				audio_log(ar, "audio_capture_open", fmt.tprintf("mode=%v active_handles=%d desired=%d pids=%s", mode, len(handles), len(desired), strings.to_string(b)))
			}
			if use_timeline && len(handles) > 0 && (prev_count == 0 || !tl.initialized) {
				media.capture_timeline_reset(&tl, qpc_now_100ns())
			}
		}

		if len(handles) == 0 {
			time.sleep(20 * time.Millisecond)
			continue
		}

		dead := make([dynamic]u32, context.temp_allocator)
		now_100ns := qpc_now_100ns()
		now_frame := u64(0)
		if tl.initialized && now_100ns > tl.epoch_100ns {
			now_frame = u64((i128(now_100ns - tl.epoch_100ns) * i128(media.AUDIO_RATE)) / 10_000_000)
		}

		for pid, &slot in handles {
			for pkt_i := 0; pkt_i < 16; pkt_i += 1 {
				silent: i32
				qpc: i64
				flags: u32
				n := int(platform.ps_wasapi_cap_read(slot.handle, &read_buf[0], 4800, &silent, &qpc, &flags))
				if n < 0 {
					append(&dead, pid)
					break
				}
				if n == 0 { break }
				cap_pkts += 1
				if silent == 0 { non_silent_pkts += 1 }
				if (flags & platform.WASAPI_FLAG_DISCONTINUITY) != 0 { disc_pkts += 1 }
				if use_timeline {
					if qpc > 0 {
						lag_ms := f64(now_100ns - qpc) / 10_000.0
						if lag_ms < lag_min_ms { lag_min_ms = lag_ms }
						if lag_ms > lag_max_ms { lag_max_ms = lag_ms }
						diff_100ns := i128(qpc) - i128(tl.epoch_100ns)
						numer := diff_100ns * i128(media.AUDIO_RATE) + 5_000_000
						start_frame := numer >= 0 ? numer / 10_000_000 : -((-numer + 9_999_999) / 10_000_000)
						media.capture_timeline_add_at_frame(&tl, start_frame, read_buf[:n * 2], n, silent != 0)
						if start_frame >= 0 {
							slot.fallback_frame = u64(start_frame) + u64(n)
							slot.has_fallback = true
						}
					} else {
						ts_err_pkts += 1
						if !slot.has_fallback {
							seed := now_frame > 720 ? now_frame - 720 : 0
							slot.fallback_frame = max(tl.next_frame, seed)
							slot.has_fallback = true
						}
						max_fb := max(tl.next_frame, now_frame)
						slot.fallback_frame = clamp(slot.fallback_frame, tl.next_frame, max_fb)
						media.capture_timeline_add_at_frame(&tl, i128(slot.fallback_frame), read_buf[:n * 2], n, silent != 0)
						slot.fallback_frame += u64(n)
					}
				} else if silent == 0 {
					append(&accum, ..read_buf[:n * 2])
				} else {
					start_len := len(accum)
					resize(&accum, start_len + n * 2)
					mem.zero(&accum[start_len], n * 2 * size_of(f32))
				}
			}
		}
		for pid in dead {
			if slot, ok := handles[pid]; ok {
				if slot.handle != nil { platform.ps_wasapi_cap_close(slot.handle) }
				delete(slot.exe, ar.allocator)
			}
			delete_key(&handles, pid)
		}

		if has_enc {
			if use_timeline {
				clear(&emitted)
				media.capture_timeline_emit(&tl, qpc_now_100ns(), &emitted)
				for &blk in emitted {
					nb, ok := media.audio_encoder_encode(&enc, blk[:], opus_out[:])
					if ok && nb > 0 {
						if net.session_send_audio_packet(ar.session, opus_out[:nb], cap_pts_us) > 0 {
							tx_pkts += 1
						}
						cap_pts_us += media.AUDIO_PACKET_US
					}
				}
			} else {
				for len(accum) >= AUDIO_FRAME_FLOATS {
					nb, ok := media.audio_encoder_encode(&enc, accum[:AUDIO_FRAME_FLOATS], opus_out[:])
					if ok && nb > 0 {
						if net.session_send_audio_packet(ar.session, opus_out[:nb], cap_pts_us) > 0 {
							tx_pkts += 1
						}
						cap_pts_us += media.AUDIO_PACKET_US
					}
					rem := len(accum) - AUDIO_FRAME_FLOATS
					if rem > 0 {
						mem.copy(&accum[0], &accum[AUDIO_FRAME_FLOATS], rem * size_of(f32))
					}
					resize(&accum, rem)
				}
			}
		} else {
			clear(&accum)
		}

		if time.tick_diff(last_stats_tick, now) >= 5 * time.Second {
			last_stats_tick = now
			lmin := lag_min_ms <= lag_max_ms ? lag_min_ms : 0.0
			lmax := lag_min_ms <= lag_max_ms ? lag_max_ms : 0.0
			audio_log(ar, "audio_tx_stats", fmt.tprintf(
				"handles=%d cap_pkts=%d non_silent=%d ts_err=%d disc=%d tl_late=%d tx_pkts=%d lag_ms=[%.1f,%.1f]",
				len(handles), cap_pkts, non_silent_pkts, ts_err_pkts, disc_pkts, tl.late_frames, tx_pkts, lmin, lmax,
			))
			cap_pkts = 0
			non_silent_pkts = 0
			ts_err_pkts = 0
			disc_pkts = 0
			tx_pkts = 0
			lag_min_ms = 1e9
			lag_max_ms = -1e9
		}

		time.sleep(2 * time.Millisecond)
	}
}

Publisher_Stats :: struct {
	active:          bool,
	in_standby:      bool,
	encoder_backend: string,
	width:           u32,
	height:          u32,
	fps:             u32,
	bitrate_kbps:    u32,
	last_error:      string,
}

Publisher_Log_Proc :: #type proc(userdata: rawptr, event, detail: string)

Video_Publisher :: struct {
	mu:            sync.Mutex,
	allocator:     runtime.Allocator,
	running:       bool,
	thread:        ^thread.Thread,
	host:          ^platform.D3D11_Host,
	session:       ^net.Session,
	audio_runtime: ^Audio_Runtime,
	log_fn:        Publisher_Log_Proc,
	log_userdata:  rawptr,

	generation:    u64,
	active:        bool,
	is_group:      bool,
	group_index:   int,
	group:         config.Share_Group,
	single_source: platform.Capture_Source,
	stream_cfg:    config.Stream_Config,
	audio_cfg:     config.Audio_Config,
	excl_procs:    [dynamic]string,

	in_standby:      bool,
	encoder_backend: string,
	out_w, out_h:    u32,
	last_error:      string,

	preview_enabled:     bool,
	preview_tex:         ^d3d11.ITexture2D,
	preview_shared_tex:  ^d3d11.ITexture2D,
	preview_owns_shared: bool,
	preview_w:           u32,
	preview_h:           u32,
	preview_seq:         u64,
}

video_publisher_init :: proc(
	vp: ^Video_Publisher,
	host: ^platform.D3D11_Host,
	session: ^net.Session,
	audio_runtime: ^Audio_Runtime,
	allocator := context.allocator,
) {
	vp^ = {}
	vp.allocator = allocator
	vp.host = host
	vp.session = session
	vp.audio_runtime = audio_runtime
	vp.running = true
	vp.preview_enabled = true
	vp.excl_procs = make([dynamic]string, allocator)
	vp.thread = thread.create_and_start_with_data(vp, proc(data: rawptr) {
		video_publisher_loop((^Video_Publisher)(data))
	})
}

video_publisher_set_logger :: proc(vp: ^Video_Publisher, fn: Publisher_Log_Proc, userdata: rawptr) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	vp.log_fn = fn
	vp.log_userdata = userdata
	sync.mutex_unlock(&vp.mu)
}

@(private)
publisher_log :: proc(vp: ^Video_Publisher, event, detail: string) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	fn := vp.log_fn
	ud := vp.log_userdata
	sync.mutex_unlock(&vp.mu)
	if fn != nil { fn(ud, event, detail) }
}

video_publisher_destroy :: proc(vp: ^Video_Publisher) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	vp.running = false
	vp.active = false
	sync.mutex_unlock(&vp.mu)

	if vp.thread != nil {
		thread.join(vp.thread)
		thread.destroy(vp.thread)
		vp.thread = nil
	}

	sync.mutex_lock(&vp.mu)
	config.destroy_share_group(&vp.group, vp.allocator)
	delete(vp.single_source.title, vp.allocator)
	for s in vp.excl_procs { delete(s, vp.allocator) }
	delete(vp.excl_procs)
	delete(vp.encoder_backend, vp.allocator)
	delete(vp.last_error, vp.allocator)
	if vp.preview_owns_shared && vp.preview_shared_tex != nil {
		vp.preview_shared_tex->Release()
	}
	vp.preview_shared_tex = nil
	vp.preview_owns_shared = false
	if vp.preview_tex != nil {
		vp.preview_tex->Release()
		vp.preview_tex = nil
	}
	vp.preview_w = 0
	vp.preview_h = 0
	sync.mutex_unlock(&vp.mu)
}

video_publisher_set_preview_enabled :: proc(vp: ^Video_Publisher, enabled: bool) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	was_enabled := vp.preview_enabled
	vp.preview_enabled = enabled
	// Keep the last captured frame in vp.preview_tex so re-enabling shows immediately
	// even if the shared window/monitor is static; only bump seq to trigger re-sync.
	if enabled && !was_enabled && vp.preview_tex != nil {
		vp.preview_seq += 1
	}
	sync.mutex_unlock(&vp.mu)
}

video_publisher_sync_preview :: proc(
	vp: ^Video_Publisher,
	vt: ^media.Video_Texture,
	last_seq: ^u64,
	host: ^platform.D3D11_Host,
	backend: ^ui.Renderer_Backend,
) {
	if vp == nil || vt == nil || last_seq == nil || host == nil || backend == nil { return }
	sync.mutex_lock(&vp.mu)
	defer sync.mutex_unlock(&vp.mu)
	if !vp.active || !vp.preview_enabled || vp.in_standby || vp.preview_shared_tex == nil || vp.preview_w == 0 || vp.preview_h == 0 {
		if vt.handle != ui.TEXTURE_INVALID {
			media.video_texture_destroy(vt, backend)
		}
		last_seq^ = vp.preview_seq
		return
	}
	if vt.handle == ui.TEXTURE_INVALID || vp.preview_seq != last_seq^ {
		_, _ = media.video_texture_upload_d3d11_bgra(vt, host, backend, vp.preview_shared_tex, vp.preview_w, vp.preview_h)
		last_seq^ = vp.preview_seq
	}
}

video_publisher_start_source :: proc(
	vp: ^Video_Publisher,
	src: platform.Capture_Source,
	stream: config.Stream_Config,
	audio: config.Audio_Config,
	excl_procs: []string,
) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	config.destroy_share_group(&vp.group, vp.allocator)
	vp.group = {}
	delete(vp.single_source.title, vp.allocator)
	for s in vp.excl_procs { delete(s, vp.allocator) }
	clear(&vp.excl_procs)

	vp.single_source = platform.Capture_Source{
		id         = src.id,
		kind       = src.kind,
		title      = strings.clone(src.title, vp.allocator),
		width      = src.width,
		height     = src.height,
		process_id = src.process_id,
	}
	vp.stream_cfg = stream
	vp.audio_cfg = audio
	for s in excl_procs { append(&vp.excl_procs, strings.clone(s, vp.allocator)) }
	vp.is_group = false
	vp.active = true
	vp.in_standby = false
	delete(vp.last_error, vp.allocator)
	vp.last_error = ""
	vp.generation += 1
	sync.mutex_unlock(&vp.mu)
}

video_publisher_start_group :: proc(
	vp: ^Video_Publisher,
	idx: int,
	group: config.Share_Group,
	stream: config.Stream_Config,
	audio: config.Audio_Config,
	excl_procs: []string,
) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	config.destroy_share_group(&vp.group, vp.allocator)
	delete(vp.single_source.title, vp.allocator)
	vp.single_source = {}
	for s in vp.excl_procs { delete(s, vp.allocator) }
	clear(&vp.excl_procs)

	vp.group = config.Share_Group{
		name            = strings.clone(group.name, vp.allocator),
		processes       = make([dynamic]string, vp.allocator),
		audio_processes = make([dynamic]string, vp.allocator),
	}
	for p in group.processes { append(&vp.group.processes, strings.clone(p, vp.allocator)) }
	for ap in group.audio_processes { append(&vp.group.audio_processes, strings.clone(ap, vp.allocator)) }

	vp.group_index = idx
	vp.stream_cfg = stream
	vp.audio_cfg = audio
	for s in excl_procs { append(&vp.excl_procs, strings.clone(s, vp.allocator)) }
	vp.is_group = true
	vp.active = true
	vp.in_standby = false
	delete(vp.last_error, vp.allocator)
	vp.last_error = ""
	vp.generation += 1
	sync.mutex_unlock(&vp.mu)
}

video_publisher_stop :: proc(vp: ^Video_Publisher) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	vp.active = false
	vp.in_standby = false
	vp.generation += 1
	sync.mutex_unlock(&vp.mu)
}

video_publisher_update_stream :: proc(
	vp: ^Video_Publisher,
	stream: config.Stream_Config,
	audio: config.Audio_Config,
	excl_procs: []string,
) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	if vp.active {
		vp.stream_cfg = stream
		vp.audio_cfg = audio
		for s in vp.excl_procs { delete(s, vp.allocator) }
		clear(&vp.excl_procs)
		for s in excl_procs { append(&vp.excl_procs, strings.clone(s, vp.allocator)) }
	}
	sync.mutex_unlock(&vp.mu)
}

video_publisher_set_cursor :: proc(vp: ^Video_Publisher, show: bool) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	vp.stream_cfg.show_cursor = show
	sync.mutex_unlock(&vp.mu)
}

encoder_cfg_changed :: proc(a, b: config.Stream_Config) -> bool {
	return a.codec != b.codec ||
		a.encoder != b.encoder ||
		a.width != b.width ||
		a.height != b.height ||
		a.fps != b.fps ||
		a.bitrate_kbps != b.bitrate_kbps ||
		a.software_encode_threads != b.software_encode_threads ||
		a.nvenc_preset != b.nvenc_preset ||
		a.nvenc_rc != b.nvenc_rc ||
		a.nvenc_aq != b.nvenc_aq ||
		a.nvenc_multipass != b.nvenc_multipass ||
		a.amf_quality != b.amf_quality ||
		a.amf_rc != b.amf_rc ||
		a.amf_preanalysis != b.amf_preanalysis ||
		a.qsv_preset != b.qsv_preset ||
		a.qsv_lookahead != b.qsv_lookahead ||
		a.sw_preset != b.sw_preset
}

@(private)
string_slices_equal :: proc(a, b: []string) -> bool {
	if len(a) != len(b) { return false }
	for s, i in a {
		if s != b[i] { return false }
	}
	return true
}

video_publisher_stats :: proc(vp: ^Video_Publisher, allocator := context.allocator) -> Publisher_Stats {
	if vp == nil { return {} }
	sync.mutex_lock(&vp.mu)
	defer sync.mutex_unlock(&vp.mu)
	return Publisher_Stats{
		active          = vp.active,
		in_standby      = vp.in_standby,
		encoder_backend = strings.clone(vp.encoder_backend, allocator),
		width           = vp.out_w,
		height          = vp.out_h,
		fps             = vp.stream_cfg.fps,
		bitrate_kbps    = vp.stream_cfg.bitrate_kbps,
		last_error      = strings.clone(vp.last_error, allocator),
	}
}

destroy_publisher_stats :: proc(st: ^Publisher_Stats, allocator := context.allocator) {
	delete(st.encoder_backend, allocator)
	delete(st.last_error, allocator)
	st^ = {}
}

@(private)
Staging_Readback :: struct {
	tex:  ^d3d11.ITexture2D,
	w, h: u32,
	rgba: [dynamic]u8,
}

@(private)
staging_readback_destroy :: proc(sr: ^Staging_Readback) {
	if sr.tex != nil {
		sr.tex->Release()
		sr.tex = nil
	}
	delete(sr.rgba)
	sr^ = {}
}

@(private)
readback_bgra_texture :: proc(sr: ^Staging_Readback, host: ^platform.D3D11_Host, src_tex: ^d3d11.ITexture2D, w, h: u32) -> (data: []u8, stride: i32, ok: bool) {
	if host == nil || host.device == nil || host.ctx == nil || src_tex == nil || w == 0 || h == 0 {
		return nil, 0, false
	}
	if sr.tex == nil || sr.w != w || sr.h != h {
		if sr.tex != nil { sr.tex->Release(); sr.tex = nil }
		desc := d3d11.TEXTURE2D_DESC{
			Width          = w,
			Height         = h,
			MipLevels      = 1,
			ArraySize      = 1,
			Format         = .B8G8R8A8_UNORM,
			SampleDesc     = {Count = 1, Quality = 0},
			Usage          = .STAGING,
			CPUAccessFlags = {.READ},
		}
		if host.device->CreateTexture2D(&desc, nil, &sr.tex) < 0 || sr.tex == nil {
			return nil, 0, false
		}
		sr.w = w
		sr.h = h
		resize(&sr.rgba, int(w * h * 4))
	}

	host.ctx->CopyResource(sr.tex, src_tex)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if host.ctx->Map(sr.tex, 0, .READ, {}, &mapped) < 0 {
		return nil, 0, false
	}
	defer host.ctx->Unmap(sr.tex, 0)

	row_bytes := int(w * 4)
	src_bytes := ([^]u8)(mapped.pData)
	for y := 0; y < int(h); y += 1 {
		mem.copy(&sr.rgba[y * row_bytes], &src_bytes[y * int(mapped.RowPitch)], row_bytes)
	}
	return sr.rgba[:], i32(row_bytes), true
}

@(private)
encode_bgra_preview_jpeg :: proc(bgra: []u8, stride: i32, src_w, src_h: u32, allocator := context.temp_allocator) -> ([]u8, bool) {
	if len(bgra) == 0 || stride < i32(src_w * 4) || src_w == 0 || src_h == 0 {
		return nil, false
	}
	PW :: 480
	PH :: 270
	rgb := make([]u8, PW * PH * 3, context.temp_allocator)
	// Fill #09090B background
	for i := 0; i < PW * PH; i += 1 {
		rgb[i * 3 + 0] = 9
		rgb[i * 3 + 1] = 9
		rgb[i * 3 + 2] = 11
	}

	scale := min(f32(PW) / f32(src_w), f32(PH) / f32(src_h))
	fit_w := clamp(int(f32(src_w) * scale), 1, PW)
	fit_h := clamp(int(f32(src_h) * scale), 1, PH)
	off_x := (PW - fit_w) / 2
	off_y := (PH - fit_h) / 2

	for dy := 0; dy < fit_h; dy += 1 {
		sy := min((dy * int(src_h)) / fit_h, int(src_h) - 1)
		srow := sy * int(stride)
		drow := (off_y + dy) * PW
		for dx := 0; dx < fit_w; dx += 1 {
			sx := min((dx * int(src_w)) / fit_w, int(src_w) - 1)
			so := srow + sx * 4
			dst_off := (drow + off_x + dx) * 3
			rgb[dst_off + 0] = bgra[so + 2]
			rgb[dst_off + 1] = bgra[so + 1]
			rgb[dst_off + 2] = bgra[so + 0]
		}
	}

	Jpg_Sink :: struct {
		buf: ^[dynamic]u8,
	}
	write_cb :: proc "c" (ctx_ptr: rawptr, data: rawptr, size: c.int) {
		context = runtime.default_context()
		if ctx_ptr == nil || data == nil || size <= 0 { return }
		sink := (^Jpg_Sink)(ctx_ptr)
		append(sink.buf, ..([^]u8)(data)[:int(size)])
	}

	out := make([dynamic]u8, 0, 32 * 1024, allocator)
	sink := Jpg_Sink{buf = &out}
	qualities := [?]c.int{75, 55, 35}
	for q in qualities {
		clear(&out)
		if stbi.write_jpg_to_func(write_cb, &sink, PW, PH, 3, raw_data(rgb), q) != 0 && len(out) > 0 && len(out) <= net.MAX_PREVIEW_BYTES {
			return out[:], true
		}
	}
	return nil, false
}

@(private)
video_publisher_loop :: proc(vp: ^Video_Publisher) {
	_ = win.timeBeginPeriod(1)
	defer _ = win.timeEndPeriod(1)

	cap: platform.Wgc_Capture
	enc: media.Video_Encoder
	cap_host: platform.D3D11_Host
	has_cap_host := false
	sr: Staging_Readback
	group_state: platform.Active_Group_State
	cur_gen := u64(0)
	was_sharing := false
	logged_first_frame := false
	logged_fs_fallback := false
	last_group_scan: time.Tick
	last_preview_tick: time.Tick
	start_tick := time.tick_now()
	pkts := make([dynamic]media.Encoded_Packet, 0, 4, vp.allocator)
	enc_downgraded_for_viewer := false
	enc_cfg: config.Stream_Config
	enc_open_failed := false
	enc_failed_cfg: config.Stream_Config
	enc_failed_w: u32
	enc_failed_h: u32
	enc_failed_viewers_hevc := false
	force_cpu_upload := false
	consecutive_enc_errors := 0
	applied_cursor := false
	audio_applied := false
	audio_target_is_monitor := false
	audio_target_pid: u32
	audio_in_standby := false
	applied_acfg: config.Audio_Config
	applied_excl := make([dynamic]string, vp.allocator)
	tx_frames_enc := u64(0)
	tx_frames_sent := u64(0)
	tx_skipped_codec := u64(0)
	tx_bytes_enc := u64(0)
	last_vtx_stats := time.tick_now()
	next_frame_tick := time.tick_now()
	last_frame_tex: ^d3d11.ITexture2D
	last_frame_w: u32
	last_frame_h: u32

	apply_audio_capture :: proc(
		vp: ^Video_Publisher,
		is_group: bool,
		in_standby: bool,
		is_monitor: bool,
		target_pid: u32,
		grp_audio_procs: []string,
		acfg: config.Audio_Config,
		excl: []string,
		applied_acfg: ^config.Audio_Config,
		applied_excl: ^[dynamic]string,
		audio_applied: ^bool,
	) {
		if !acfg.enabled {
			audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
		} else if is_group {
			if in_standby {
				if len(grp_audio_procs) > 0 {
					audio_runtime_set_capture(vp.audio_runtime, true, .Include_Processes, 0, grp_audio_procs, nil, acfg.bitrate_kbps)
				} else {
					audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
				}
			} else if len(grp_audio_procs) > 0 {
				audio_runtime_set_capture(vp.audio_runtime, true, .Include_Processes, target_pid, grp_audio_procs, nil, acfg.bitrate_kbps)
			} else {
				audio_runtime_set_capture(vp.audio_runtime, true, .Single_Process, target_pid, nil, nil, acfg.bitrate_kbps)
			}
		} else if is_monitor {
			mode: platform.Audio_Filter_Mode = len(excl) > 0 ? .Exclude_Processes : .Plain_Desktop
			audio_runtime_set_capture(vp.audio_runtime, true, mode, 0, nil, excl, acfg.bitrate_kbps)
		} else {
			audio_runtime_set_capture(vp.audio_runtime, true, .Single_Process, target_pid, nil, nil, acfg.bitrate_kbps)
		}
		applied_acfg^ = acfg
		for s in applied_excl^ { delete(s, vp.allocator) }
		clear(applied_excl)
		for s in excl { append(applied_excl, strings.clone(s, vp.allocator)) }
		audio_applied^ = true
	}

	reset_media :: proc(
		vp: ^Video_Publisher,
		cap: ^platform.Wgc_Capture,
		enc: ^media.Video_Encoder,
		sr: ^Staging_Readback,
		cap_host: ^platform.D3D11_Host,
		has_cap_host: ^bool,
		was_sharing: ^bool,
		last_frame_tex: ^(^d3d11.ITexture2D),
		last_frame_w: ^u32,
		last_frame_h: ^u32,
		keep_session_sharing: bool = false,
	) {
		platform.wgc_close(cap)
		if enc.handle != nil { media.video_encoder_close(enc, vp.allocator) }
		staging_readback_destroy(sr)
		if was_sharing^ && !keep_session_sharing {
			was_sharing^ = false
			net.session_set_sharing(vp.session, false, 0, 0, "h264", 1000)
		}
		if last_frame_tex^ != nil {
			last_frame_tex^->Release()
			last_frame_tex^ = nil
		}
		last_frame_w^ = 0
		last_frame_h^ = 0
		sync.mutex_lock(&vp.mu)
		delete(vp.encoder_backend, vp.allocator)
		vp.encoder_backend = ""
		vp.out_w = 0
		vp.out_h = 0
		if vp.preview_owns_shared && vp.preview_shared_tex != nil {
			vp.preview_shared_tex->Release()
		}
		vp.preview_shared_tex = nil
		vp.preview_owns_shared = false
		if vp.preview_tex != nil {
			vp.preview_tex->Release()
			vp.preview_tex = nil
		}
		vp.preview_w = 0
		vp.preview_h = 0
		vp.preview_seq += 1
		sync.mutex_unlock(&vp.mu)
		if has_cap_host^ {
			platform.d3d11_headless_destroy(cap_host)
			has_cap_host^ = false
			cap_host^ = {}
		}
	}

	defer {
		reset_media(vp, &cap, &enc, &sr, &cap_host, &has_cap_host, &was_sharing, &last_frame_tex, &last_frame_w, &last_frame_h)
		audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
		platform.active_group_destroy(&group_state, vp.allocator)
		for &p in pkts { delete(p.data, vp.allocator) }
		delete(pkts)
		for s in applied_excl { delete(s, vp.allocator) }
		delete(applied_excl)
		free_all(context.temp_allocator)
	}

	for {
		defer free_all(context.temp_allocator)

		sync.mutex_lock(&vp.mu)
		alive := vp.running
		active := vp.active
		gen := vp.generation
		is_group := vp.is_group
		grp_idx := vp.group_index
		scfg := vp.stream_cfg
		acfg := vp.audio_cfg
		single_src := vp.single_source
		single_src.title = strings.clone(vp.single_source.title, context.temp_allocator)
		grp_copy := config.Share_Group{
			name            = strings.clone(vp.group.name, context.temp_allocator),
			processes       = make([dynamic]string, context.temp_allocator),
			audio_processes = make([dynamic]string, context.temp_allocator),
		}
		for s in vp.group.processes { append(&grp_copy.processes, strings.clone(s, context.temp_allocator)) }
		for s in vp.group.audio_processes { append(&grp_copy.audio_processes, strings.clone(s, context.temp_allocator)) }
		excl := make([]string, len(vp.excl_procs), context.temp_allocator)
		for s, i in vp.excl_procs { excl[i] = strings.clone(s, context.temp_allocator) }
		sync.mutex_unlock(&vp.mu)

		if !alive { break }

		if !active {
			if cur_gen != gen {
				cur_gen = gen
				last_preview_tick = {}
				enc_downgraded_for_viewer = false
				enc_cfg = {}
				enc_open_failed = false
				force_cpu_upload = false
				consecutive_enc_errors = 0
				applied_cursor = false
				audio_applied = false
				tx_frames_enc = 0
				tx_frames_sent = 0
				tx_skipped_codec = 0
				tx_bytes_enc = 0
				next_frame_tick = time.tick_now()
				last_vtx_stats = time.tick_now()
				reset_media(vp, &cap, &enc, &sr, &cap_host, &has_cap_host, &was_sharing, &last_frame_tex, &last_frame_w, &last_frame_h)
				audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
				platform.active_group_destroy(&group_state, vp.allocator)
			}
			time.sleep(30 * time.Millisecond)
			continue
		}

		if !has_cap_host && cap_host.device == nil {
			if ch, chok := platform.d3d11_headless_init(); chok {
				cap_host = ch
				has_cap_host = true
			} else if vp.host != nil {
				cap_host = vp.host^
			}
		}

		if cur_gen != gen {
			cur_gen = gen
			last_preview_tick = {}
			enc_downgraded_for_viewer = false
			enc_cfg = {}
			enc_open_failed = false
			force_cpu_upload = false
			consecutive_enc_errors = 0
			applied_cursor = false
			audio_applied = false
			audio_target_is_monitor = false
			audio_target_pid = 0
			audio_in_standby = false
			tx_frames_enc = 0
			tx_frames_sent = 0
			tx_skipped_codec = 0
			tx_bytes_enc = 0
			next_frame_tick = time.tick_now()
			last_vtx_stats = time.tick_now()
			reset_media(vp, &cap, &enc, &sr, &cap_host, &has_cap_host, &was_sharing, &last_frame_tex, &last_frame_w, &last_frame_h, keep_session_sharing = true)
			if ch, chok := platform.d3d11_headless_init(); chok {
				cap_host = ch
				has_cap_host = true
			} else if vp.host != nil {
				cap_host = vp.host^
			}
			logged_first_frame = false
			logged_fs_fallback = false
			platform.active_group_destroy(&group_state, vp.allocator)
			group_state.group_index = grp_idx
			last_group_scan = {}

			if !is_group {
				new_cap, cerr, cok := platform.wgc_open_source(&cap_host, single_src, scfg.show_cursor)
				backend := cok ? (platform.wgc_is_dxgi(&new_cap) ? "dxgi" : "wgc") : "none"
				publisher_log(vp, "share_start_single", fmt.tprintf("kind=%v pid=%d size=%dx%d backend=%s cursor=%v ok=%v err=%s", single_src.kind, single_src.process_id, single_src.width, single_src.height, backend, scfg.show_cursor, cok, cerr))
				if !cok {
					if was_sharing {
						was_sharing = false
						net.session_set_sharing(vp.session, false, 0, 0, "h264", 1000)
					}
					sync.mutex_lock(&vp.mu)
					delete(vp.last_error, vp.allocator)
					vp.last_error = strings.clone(cerr, vp.allocator)
					vp.active = false
					sync.mutex_unlock(&vp.mu)
					continue
				}
				cap = new_cap
				applied_cursor = scfg.show_cursor
				audio_target_is_monitor = single_src.kind == .Monitor
				audio_target_pid = single_src.process_id
				audio_in_standby = false
				apply_audio_capture(vp, false, false, audio_target_is_monitor, audio_target_pid, nil, acfg, excl, &applied_acfg, &applied_excl, &audio_applied)
			} else {
				publisher_log(vp, "share_start_group", fmt.tprintf("group=%s procs=%d", grp_copy.name, len(grp_copy.processes)))
			}
		}

		now := time.tick_now()
		if is_group && time.tick_diff(last_group_scan, now) >= 400 * time.Millisecond {
			last_group_scan = now
			if cap.handle == nil && !group_state.in_standby {
				group_state.has_current = false
			}
			raw_sources := platform.enumerate_sources(nil, context.temp_allocator)
			windows := platform.collect_window_entries(raw_sources[:], context.temp_allocator)
			action, target := platform.tick_share_group(&group_state, &grp_copy, windows[:], vp.allocator)
			platform.destroy_sources(&raw_sources, context.temp_allocator)

			switch action {
			case .Switch_Window:
				reset_media(vp, &cap, &enc, &sr, &cap_host, &has_cap_host, &was_sharing, &last_frame_tex, &last_frame_w, &last_frame_h, keep_session_sharing = true)
				if ch, chok := platform.d3d11_headless_init(); chok {
					cap_host = ch
					has_cap_host = true
				} else if vp.host != nil {
					cap_host = vp.host^
				}
				enc_cfg = {}
				enc_open_failed = false
				force_cpu_upload = false
				consecutive_enc_errors = 0
				logged_first_frame = false
				logged_fs_fallback = false
				new_cap, cerr, cok := platform.wgc_open_source(&cap_host, target.source, scfg.show_cursor)
				publisher_log(vp, "share_group_switch", fmt.tprintf("group=%s exe=%s pid=%d size=%dx%d ok=%v err=%s", grp_copy.name, target.exe, target.source.process_id, target.source.width, target.source.height, cok, cerr))
				sync.mutex_lock(&vp.mu)
				vp.in_standby = false
				if !cok {
					delete(vp.last_error, vp.allocator)
					vp.last_error = strings.clone(cerr, vp.allocator)
					// Allow next tick to retry opening this window once it finishes initializing.
					group_state.has_current = false
					group_state.current_id = 0
				} else {
					delete(vp.last_error, vp.allocator)
					vp.last_error = ""
					cap = new_cap
					applied_cursor = scfg.show_cursor
				}
				sync.mutex_unlock(&vp.mu)
				audio_target_is_monitor = false
				audio_target_pid = target.source.process_id
				audio_in_standby = false
				apply_audio_capture(vp, true, false, false, audio_target_pid, grp_copy.audio_processes[:], acfg, excl, &applied_acfg, &applied_excl, &audio_applied)

			case .Enter_Standby:
				reset_media(vp, &cap, &enc, &sr, &cap_host, &has_cap_host, &was_sharing, &last_frame_tex, &last_frame_w, &last_frame_h)
				enc_cfg = {}
				enc_open_failed = false
				sync.mutex_lock(&vp.mu)
				vp.in_standby = true
				sync.mutex_unlock(&vp.mu)
				audio_target_is_monitor = false
				audio_target_pid = 0
				audio_in_standby = true
				apply_audio_capture(vp, true, true, false, 0, grp_copy.audio_processes[:], acfg, excl, &applied_acfg, &applied_excl, &audio_applied)

			case .Unchanged:
			}
			platform.destroy_window_entries(&windows, context.temp_allocator)
		}

		if audio_applied && (applied_acfg != acfg || !string_slices_equal(applied_excl[:], excl)) {
			apply_audio_capture(vp, is_group, audio_in_standby, audio_target_is_monitor, audio_target_pid, grp_copy.audio_processes[:], acfg, excl, &applied_acfg, &applied_excl, &audio_applied)
		}

		if cap.handle == nil {
			time.sleep(30 * time.Millisecond)
			continue
		}

		if applied_cursor != scfg.show_cursor {
			platform.wgc_set_cursor(&cap, scfg.show_cursor)
			applied_cursor = scfg.show_cursor
		}

		frame, has_frame, target_closed, ok := platform.wgc_poll_frame(&cap)
		if !logged_fs_fallback && platform.wgc_is_fullscreen_fallback(&cap) {
			logged_fs_fallback = true
			publisher_log(vp, "capture_fullscreen_fallback", fmt.tprintf("group=%v", is_group))
		}
		if target_closed || !ok {
			reset_media(vp, &cap, &enc, &sr, &cap_host, &has_cap_host, &was_sharing, &last_frame_tex, &last_frame_w, &last_frame_h)
			if !is_group {
				sync.mutex_lock(&vp.mu)
				vp.active = false
				delete(vp.last_error, vp.allocator)
				vp.last_error = strings.clone("Capture target closed", vp.allocator)
				sync.mutex_unlock(&vp.mu)
				audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
			}
			time.sleep(20 * time.Millisecond)
			continue
		}
		if platform.wgc_is_paused(&cap) {
			if last_frame_tex != nil {
				last_frame_tex->Release()
				last_frame_tex = nil
			}
			last_frame_w = 0
			last_frame_h = 0
			time.sleep(25 * time.Millisecond)
			continue
		}

		if has_frame && frame.texture != nil {
			if last_frame_tex != nil {
				last_frame_tex->Release()
			}
			last_frame_tex = frame.texture
			last_frame_tex->AddRef()
			last_frame_w = frame.width
			last_frame_h = frame.height

			if !logged_first_frame {
				logged_first_frame = true
				publisher_log(vp, "capture_first_frame", fmt.tprintf("size=%dx%d group=%v", frame.width, frame.height, is_group))
			}
			// Update zero-copy local preview texture when enabled (or seed the first frame
			// while hidden so clicking "Show preview" displays immediately on static sources).
			sync.mutex_lock(&vp.mu)
			if (vp.preview_enabled || vp.preview_tex == nil) && cap_host.device != nil && cap_host.ctx != nil && vp.host != nil && vp.host.device != nil && frame.width > 0 && frame.height > 0 {
				if vp.preview_tex == nil || vp.preview_w != frame.width || vp.preview_h != frame.height {
					if vp.preview_owns_shared && vp.preview_shared_tex != nil {
						vp.preview_shared_tex->Release()
					}
					vp.preview_shared_tex = nil
					vp.preview_owns_shared = false
					if vp.preview_tex != nil {
						vp.preview_tex->Release()
						vp.preview_tex = nil
					}
					cross_device := cap_host.device != vp.host.device
					pdesc := d3d11.TEXTURE2D_DESC{
						Width      = frame.width,
						Height     = frame.height,
						MipLevels  = 1,
						ArraySize  = 1,
						Format     = .B8G8R8A8_UNORM,
						SampleDesc = {Count = 1, Quality = 0},
						Usage      = .DEFAULT,
						BindFlags  = {.SHADER_RESOURCE},
						MiscFlags  = cross_device ? {.SHARED} : {},
					}
					if cap_host.device->CreateTexture2D(&pdesc, nil, &vp.preview_tex) >= 0 && vp.preview_tex != nil {
						vp.preview_w = frame.width
						vp.preview_h = frame.height
						if !cross_device {
							vp.preview_shared_tex = vp.preview_tex
						} else {
							dxgi_res: ^dxgi.IResource
							if vp.preview_tex->QueryInterface(dxgi.IResource_UUID, (^rawptr)(&dxgi_res)) >= 0 && dxgi_res != nil {
								shared_h: dxgi.HANDLE
								if dxgi_res->GetSharedHandle(&shared_h) >= 0 && shared_h != nil {
									opened: ^d3d11.ITexture2D
									if vp.host.device->OpenSharedResource(shared_h, d3d11.ITexture2D_UUID, (^rawptr)(&opened)) >= 0 && opened != nil {
										vp.preview_shared_tex = opened
										vp.preview_owns_shared = true
									}
								}
								dxgi_res->Release()
							}
						}
					}
				}
				if vp.preview_tex != nil {
					cap_host.ctx->CopyResource(vp.preview_tex, frame.texture)
					if vp.preview_owns_shared {
						cap_host.ctx->Flush()
					}
					vp.preview_seq += 1
				}
			}
			sync.mutex_unlock(&vp.mu)
		}

		// Re-feed the cached texture at target FPS when WGC reports no screen changes so
		// inter-frames refine static text/UI and late-joining viewers receive an IDR immediately.
		work_tex: ^d3d11.ITexture2D
		work_w: u32
		work_h: u32
		if has_frame && frame.texture != nil {
			work_tex = frame.texture
			work_w = frame.width
			work_h = frame.height
		} else if last_frame_tex != nil && net.session_has_viewers(vp.session) {
			work_tex = last_frame_tex
			work_w = last_frame_w
			work_h = last_frame_h
		}

		if work_tex != nil {
			viewers_hevc := scfg.codec != .Auto || net.session_all_viewers_support_hevc(vp.session)
			cfg_changed := enc.handle != nil && encoder_cfg_changed(enc_cfg, scfg)
			need_enc_reopen := enc.handle == nil || enc.src_w != work_w || enc.src_h != work_h ||
				cfg_changed ||
				(scfg.codec == .Auto && enc.format == .Hevc && !viewers_hevc) ||
				(scfg.codec == .Auto && enc.format == .H264 && enc_downgraded_for_viewer && viewers_hevc)
			if need_enc_reopen && enc_open_failed &&
				!encoder_cfg_changed(enc_failed_cfg, scfg) &&
				enc_failed_w == work_w &&
				enc_failed_h == work_h &&
				enc_failed_viewers_hevc == viewers_hevc {
				need_enc_reopen = false
			}
			if need_enc_reopen {
				if enc.handle != nil { media.video_encoder_close(&enc, vp.allocator) }
				eff_cfg := scfg
				if scfg.codec == .Auto && !viewers_hevc {
					eff_cfg.codec = .Avc
				}
				enc_dev := force_cpu_upload ? nil : cap_host.device
				enc_ctx := force_cpu_upload ? nil : cap_host.ctx
				new_enc, eok := media.video_encoder_open(work_w, work_h, eff_cfg, enc_dev, enc_ctx, vp.allocator)
				if eok {
					enc = new_enc
					enc_cfg = scfg
					enc_open_failed = false
					enc_downgraded_for_viewer = scfg.codec == .Auto && !viewers_hevc
					codec_str := enc.format == .Hevc ? "hevc" : "h264"
					publisher_log(vp, "video_encoder_open", fmt.tprintf("backend=%s codec=%s size=%dx%d fps=%d bitrate_kbps=%d gpu_input=%v downgraded_h264=%v ok=true", enc.backend, codec_str, enc.out_w, enc.out_h, scfg.fps, scfg.bitrate_kbps, enc.gpu_input, enc_downgraded_for_viewer))
					net.session_set_sharing(vp.session, true, enc.out_w, enc.out_h, codec_str, scfg.bitrate_kbps)
					was_sharing = true
					sync.mutex_lock(&vp.mu)
					delete(vp.encoder_backend, vp.allocator)
					vp.encoder_backend = strings.clone(enc.backend, vp.allocator)
					vp.out_w = enc.out_w
					vp.out_h = enc.out_h
					delete(vp.last_error, vp.allocator)
					vp.last_error = ""
					sync.mutex_unlock(&vp.mu)
				} else {
					enc_cfg = {}
					enc_open_failed = true
					enc_failed_cfg = scfg
					enc_failed_w = work_w
					enc_failed_h = work_h
					enc_failed_viewers_hevc = viewers_hevc
					publisher_log(vp, "video_encoder_open", fmt.tprintf("size=%dx%d codec=%v encoder=%v fps=%d bitrate_kbps=%d ok=false", work_w, work_h, scfg.codec, scfg.encoder, scfg.fps, scfg.bitrate_kbps))
					sync.mutex_lock(&vp.mu)
					delete(vp.encoder_backend, vp.allocator)
					vp.encoder_backend = ""
					vp.out_w = 0
					vp.out_h = 0
					delete(vp.last_error, vp.allocator)
					vp.last_error = strings.clone("Failed to open video encoder for selected settings", vp.allocator)
					sync.mutex_unlock(&vp.mu)
				}
			}

			if enc.handle != nil {
				micros := i64(time.duration_microseconds(time.tick_diff(start_tick, time.tick_now())))
				kf := net.session_take_keyframe_request(vp.session)
				clear(&pkts)
				encoded := false
				did_readback := false
				cpu_bgra: []u8
				cpu_stride: i32
				if enc.gpu_input {
					encoded = media.video_encoder_encode_gpu(&enc, work_tex, micros, kf, &pkts, vp.allocator)
				} else if bgra, stride, rok := readback_bgra_texture(&sr, &cap_host, work_tex, work_w, work_h); rok {
					did_readback = true
					cpu_bgra = bgra
					cpu_stride = stride
					encoded = media.video_encoder_encode_cpu(&enc, bgra, stride, micros, kf, &pkts, vp.allocator)
				}
				if !encoded {
					consecutive_enc_errors += 1
					if enc.gpu_input && consecutive_enc_errors >= 3 {
						media.video_encoder_close(&enc, vp.allocator)
						force_cpu_upload = true
						consecutive_enc_errors = 0
					}
				} else {
					consecutive_enc_errors = 0
				}
				if encoded {
					for &p in pkts {
						tx_frames_enc += 1
						tx_bytes_enc += u64(len(p.data))
						sent, skipped := net.session_send_video_frame(vp.session, p.data, u64(p.micros))
						tx_frames_sent += u64(sent)
						tx_skipped_codec += u64(skipped)
						delete(p.data, vp.allocator)
					}
					clear(&pkts)
				}

				vnow := time.tick_now()
				vdiff := time.tick_diff(last_vtx_stats, vnow)
				if vdiff >= 5 * time.Second {
					last_vtx_stats = vnow
					codec_str := enc.format == .Hevc ? "hevc" : "h264"
					elapsed_ms := max(u64(time.duration_milliseconds(vdiff)), 1)
					enc_kbps := (tx_bytes_enc * 8) / elapsed_ms
					publisher_log(vp, "video_tx_stats", fmt.tprintf(
						"codec=%s backend=%s size=%dx%d frames=%d tx_frames=%d enc_kbps=%d skipped_codec=%d",
						codec_str, enc.backend, enc.out_w, enc.out_h, tx_frames_enc, tx_frames_sent, enc_kbps, tx_skipped_codec,
					))
					tx_frames_enc = 0
					tx_frames_sent = 0
					tx_skipped_codec = 0
					tx_bytes_enc = 0
				}

				preview_gap := time.Duration(max(scfg.preview_interval_secs, 5)) * time.Second
				pnow := time.tick_now()
				if last_preview_tick._nsec == 0 || time.tick_diff(last_preview_tick, pnow) >= preview_gap {
					last_preview_tick = pnow
					if !did_readback {
						if bgra, stride, rok := readback_bgra_texture(&sr, &cap_host, work_tex, work_w, work_h); rok {
							did_readback = true
							cpu_bgra = bgra
							cpu_stride = stride
						}
					}
					if did_readback {
						if jpg, jok := encode_bgra_preview_jpeg(cpu_bgra, cpu_stride, work_w, work_h, context.temp_allocator); jok {
							net.session_broadcast_preview(vp.session, jpg)
						}
					}
				}
			}
		}
		if has_frame && frame.texture != nil {
			frame.texture->Release()
		}

		frame_interval := time.Second / time.Duration(max(scfg.fps, 1))
		next_frame_tick._nsec += i64(frame_interval)
		now_after := time.tick_now()
		remaining := time.tick_diff(now_after, next_frame_tick)
		if remaining > 0 {
			if remaining > frame_interval * 2 {
				next_frame_tick = now_after
			} else {
				time.sleep(remaining)
			}
		} else if -remaining > frame_interval * 2 {
			next_frame_tick = now_after
		}
	}
}

Peer_Video_Slot :: struct {
	decoder:                   media.Video_Decoder,
	codec:                     media.Video_Format,
	has_decoder:               bool,
	force_software:            bool,
	consecutive_decode_errors: int,
	texture:                   media.Video_Texture,
	decoded_frames:            u64,
	last_frame_tick:           time.Tick,
	fps_window_start:          time.Tick,
	fps_window_frames:         u32,
	measured_fps:              u32,
	hardware:                  bool,
	gpu_zero_copy:             bool,
	width:                     u32,
	height:                    u32,
}

Peer_Video_View :: struct {
	tex:           ui.Texture_Handle,
	srv:           ^d3d11.IShaderResourceView,
	width:         u32,
	height:        u32,
	hardware:      bool,
	gpu_zero_copy: bool,
	frames:        u64,
	fps:           u32,
}

Video_Receiver :: struct {
	allocator:       runtime.Allocator,
	slots:           map[string]^Peer_Video_Slot,
	log_fn:          Publisher_Log_Proc,
	log_userdata:    rawptr,
	stats_rx_frames: u64,
	stats_decoded:   u64,
	stats_dec_errs:  u64,
	stats_last_tick: time.Tick,
}

video_receiver_set_logger :: proc(vr: ^Video_Receiver, fn: Publisher_Log_Proc, userdata: rawptr) {
	if vr == nil { return }
	vr.log_fn = fn
	vr.log_userdata = userdata
}

video_receiver_init :: proc(vr: ^Video_Receiver, allocator := context.allocator) {
	vr^ = {}
	vr.allocator = allocator
	vr.slots = make(map[string]^Peer_Video_Slot, 8, allocator)
}

video_receiver_destroy :: proc(vr: ^Video_Receiver, backend: ^ui.Renderer_Backend) {
	if vr == nil { return }
	for k, slot in vr.slots {
		if slot.has_decoder { media.video_decoder_close(&slot.decoder) }
		media.video_texture_destroy(&slot.texture, backend)
		free(slot, vr.allocator)
		delete(k, vr.allocator)
	}
	delete(vr.slots)
	vr^ = {}
}

video_receiver_tick :: proc(
	vr: ^Video_Receiver,
	session: ^net.Session,
	host: ^platform.D3D11_Host,
	backend: ^ui.Renderer_Backend,
	snap: ^net.Session_Snapshot,
	decode_threads: int,
) {
	if vr == nil || session == nil || host == nil || backend == nil { return }

	if snap != nil {
		stale := make([dynamic]string, context.temp_allocator)
		for peer_id, _ in vr.slots {
			still_watching := false
			for m in snap.members {
				if m.id == peer_id && m.watching {
					still_watching = true
					break
				}
			}
			if !still_watching { append(&stale, peer_id) }
		}
		for peer_id in stale {
			if k, slot := delete_key(&vr.slots, peer_id); slot != nil {
				if slot.has_decoder { media.video_decoder_close(&slot.decoder) }
				media.video_texture_destroy(&slot.texture, backend)
				free(slot, vr.allocator)
				delete(k, vr.allocator)
			}
		}
	}

	net.session_poll_video_rtp(session)

	for i := 0; i < 24; i += 1 {
		pkt, ok := net.session_pop_video_frame(session, context.temp_allocator)
		if !ok { break }
		defer net.destroy_encoded_video_frame(&pkt, context.temp_allocator)
		vr.stats_rx_frames += 1

		fmt_needed: media.Video_Format = pkt.codec == "hevc" ? .Hevc : .H264
		slot, exists := vr.slots[pkt.peer_id]
		if !exists {
			slot = new(Peer_Video_Slot, vr.allocator)
			vr.slots[strings.clone(pkt.peer_id, vr.allocator)] = slot
		}

		if !slot.has_decoder || slot.codec != fmt_needed {
			if slot.has_decoder { media.video_decoder_close(&slot.decoder) }
			if slot.codec != fmt_needed {
				slot.force_software = false
				slot.consecutive_decode_errors = 0
			}
			dec, dok := media.video_decoder_open(fmt_needed, decode_threads, host.device, !slot.force_software)
			if !dok { continue }
			slot.decoder = dec
			slot.codec = fmt_needed
			slot.has_decoder = true
			slot.hardware = dec.hardware
			slot.gpu_zero_copy = dec.gpu_zero_copy
		}

		frame, has_frame, dec_ok := media.video_decoder_decode(&slot.decoder, pkt.data, context.temp_allocator)
		if !dec_ok {
			vr.stats_dec_errs += 1
			slot.consecutive_decode_errors += 1
			if slot.hardware && !slot.force_software && slot.consecutive_decode_errors >= 3 {
				media.video_decoder_close(&slot.decoder)
				slot.has_decoder = false
				slot.force_software = true
				slot.consecutive_decode_errors = 0
				if sw_dec, sw_ok := media.video_decoder_open(fmt_needed, decode_threads, host.device, false); sw_ok {
					slot.decoder = sw_dec
					slot.has_decoder = true
					slot.hardware = false
					slot.gpu_zero_copy = false
				}
			}
			net.session_mark_peer_needs_keyframe(session, pkt.peer_id)
			continue
		}
		if has_frame {
			slot.consecutive_decode_errors = 0
			_, _ = media.video_texture_upload(&slot.texture, host, backend, &frame)
			slot.decoded_frames += 1
			vr.stats_decoded += 1
			now_f := time.tick_now()
			slot.last_frame_tick = now_f
			if slot.fps_window_start._nsec == 0 {
				slot.fps_window_start = now_f
				slot.fps_window_frames = 1
			} else {
				slot.fps_window_frames += 1
				elapsed_ms := time.duration_milliseconds(time.tick_diff(slot.fps_window_start, now_f))
				if elapsed_ms >= 1000.0 {
					slot.measured_fps = u32(f64(slot.fps_window_frames) * 1000.0 / elapsed_ms + 0.5)
					slot.fps_window_start = now_f
					slot.fps_window_frames = 0
				} else if slot.measured_fps == 0 && elapsed_ms >= 250.0 && slot.fps_window_frames >= 3 {
					slot.measured_fps = u32(f64(slot.fps_window_frames) * 1000.0 / elapsed_ms + 0.5)
				}
			}
			slot.width = frame.width
			slot.height = frame.height
			media.decoded_frame_release(&frame, context.temp_allocator)
		}
	}

	now := time.tick_now()
	if vr.stats_last_tick._nsec == 0 {
		vr.stats_last_tick = now
	} else if time.tick_diff(vr.stats_last_tick, now) >= 5 * time.Second {
		vr.stats_last_tick = now
		if vr.log_fn != nil && (vr.stats_rx_frames > 0 || vr.stats_decoded > 0 || vr.stats_dec_errs > 0) {
			hw_slots := 0
			for _, slot in vr.slots {
				if slot.hardware { hw_slots += 1 }
			}
			vr.log_fn(vr.log_userdata, "video_rx_stats", fmt.tprintf(
				"rx_frames=%d decoded=%d decode_errs=%d hw_slots=%d active_slots=%d delay_ms=%d",
				vr.stats_rx_frames, vr.stats_decoded, vr.stats_dec_errs, hw_slots, len(vr.slots),
				net.session_get_playback_delay_ms(session),
			))
			vr.stats_rx_frames = 0
			vr.stats_decoded = 0
			vr.stats_dec_errs = 0
		}
	}
}

video_receiver_get_view :: proc(vr: ^Video_Receiver, peer_id: string) -> (view: Peer_Video_View, ok: bool) {
	if vr == nil { return {}, false }
	slot, exists := vr.slots[peer_id]
	if !exists || slot.texture.handle == ui.TEXTURE_INVALID {
		return {}, false
	}
	return Peer_Video_View{
		tex           = slot.texture.handle,
		srv           = slot.texture.srv,
		width         = slot.width,
		height        = slot.height,
		hardware      = slot.hardware,
		gpu_zero_copy = slot.gpu_zero_copy,
		frames        = slot.decoded_frames,
		fps           = slot.measured_fps,
	}, true
}
