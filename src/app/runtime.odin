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

	log_fn:       Publisher_Log_Proc,
	log_userdata: rawptr,

	render_thread: ^thread.Thread,
	cap_thread:    ^thread.Thread,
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
	ar.desired_buffer_ms = clamp(buffer_ms, 20, 500)
	ar.cap_bitrate_kbps = 96
	ar.peer_gains = make(map[string]Peer_Gain_Entry, 16, allocator)
	ar.cap_extra_procs = make([dynamic]string, allocator)
	ar.cap_excl_procs = make([dynamic]string, allocator)
	media.audio_mixer_init(&ar.mixer, ar.desired_buffer_ms, allocator)

	ar.render_thread = thread.create_and_start_with_data(ar, proc(data: rawptr) {
		audio_render_loop((^Audio_Runtime)(data))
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

	sync.mutex_lock(&ar.mu)
	for k, _ in ar.peer_gains { delete(k, ar.allocator) }
	delete(ar.peer_gains)
	for s in ar.cap_extra_procs { delete(s, ar.allocator) }
	delete(ar.cap_extra_procs)
	for s in ar.cap_excl_procs { delete(s, ar.allocator) }
	delete(ar.cap_excl_procs)
	sync.mutex_unlock(&ar.mu)

	media.audio_mixer_destroy(&ar.mixer)
}

audio_runtime_set_buffer_ms :: proc(ar: ^Audio_Runtime, buffer_ms: u32) {
	if ar == nil { return }
	sync.mutex_lock(&ar.mu)
	ar.desired_buffer_ms = clamp(buffer_ms, 20, 500)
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

	Rtp_Unwrap :: struct {
		last_rtp: u32,
		ticks:    i64,
	}

	player: platform.Wasapi_Player_Handle
	last_open_attempt: time.Tick
	pcm: [AUDIO_FRAME_FLOATS]f32
	has_pending_pcm := false
	known_gains := make(map[string]Peer_Gain_Entry, 16, ar.allocator)
	rtp_state := make(map[string]Rtp_Unwrap, 16, ar.allocator)

	defer {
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
			micros: u64
			if st, has := &rtp_state[pkt.peer_id]; has {
				delta := i64(i32(pkt.rtp_ts - st.last_rtp))
				st.last_rtp = pkt.rtp_ts
				st.ticks += delta
				micros = u64(max(st.ticks, 0)) * 1000 / 48
			} else {
				st_new := Rtp_Unwrap{
					last_rtp = pkt.rtp_ts,
					ticks    = 48_000,
				}
				rtp_state[strings.clone(pkt.peer_id, ar.allocator)] = st_new
				micros = 1_000_000
			}
			_ = media.audio_mixer_push(&ar.mixer, pkt.peer_id, micros, pkt.data, time.tick_now()._nsec)
			if g, has_g := known_gains[pkt.peer_id]; has_g {
				media.audio_mixer_set_peer_gain(&ar.mixer, pkt.peer_id, g.volume_pct / 100.0, g.muted)
			}
			net.destroy_encoded_audio_packet(&pkt, context.temp_allocator)
		}

		now := time.tick_now()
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
audio_capture_loop :: proc(ar: ^Audio_Runtime) {
	_ = win.timeBeginPeriod(1)
	defer _ = win.timeEndPeriod(1)

	handles := make(map[u32]platform.Wasapi_Capture_Handle, 16, ar.allocator)
	enc: media.Audio_Encoder
	has_enc := false
	cur_bitrate := u32(0)
	cur_gen := u64(0)
	last_scan: time.Tick
	accum := make([dynamic]f32, 0, AUDIO_FRAME_FLOATS * 4, ar.allocator)
	read_buf := make([]f32, 4800 * 2, ar.allocator)
	emitted := make([dynamic][media.AUDIO_SAMPLES]f32, 0, 8, ar.allocator)
	tl: media.Capture_Timeline
	media.capture_timeline_init(&tl, ar.allocator)
	opus_out: [4096]u8
	cap_pts_us := u64(0)

	close_all_handles :: proc(handles: ^map[u32]platform.Wasapi_Capture_Handle) {
		for _, h in handles^ {
			if h != nil { platform.ps_wasapi_cap_close(h) }
		}
		clear(handles)
	}

	defer {
		close_all_handles(&handles)
		delete(handles)
		delete(accum)
		delete(read_buf, ar.allocator)
		delete(emitted)
		media.capture_timeline_destroy(&tl)
		if has_enc { media.audio_encoder_close(&enc) }
		free_all(context.temp_allocator)
	}

	self_pid := u32(win.GetCurrentProcessId())

	for {
		defer free_all(context.temp_allocator)

		sync.mutex_lock(&ar.mu)
		alive := ar.running
		enabled := ar.cap_enabled
		mode := ar.cap_mode
		target_pid := ar.cap_target_pid
		bitrate := ar.cap_bitrate_kbps
		gen := ar.cap_generation
		extra := make([]string, len(ar.cap_extra_procs), context.temp_allocator)
		for s, i in ar.cap_extra_procs { extra[i] = strings.clone(s, context.temp_allocator) }
		excl := make([]string, len(ar.cap_excl_procs), context.temp_allocator)
		for s, i in ar.cap_excl_procs { excl[i] = strings.clone(s, context.temp_allocator) }
		sync.mutex_unlock(&ar.mu)

		if !alive { break }
		if !enabled {
			if len(handles) > 0 { close_all_handles(&handles) }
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
		need_rescan := gen_changed || time.tick_diff(last_scan, now) >= time.Second
		if need_rescan {
			if gen_changed {
				close_all_handles(&handles)
				clear(&accum)
				tl.initialized = false
				cur_gen = gen
				audio_log(ar, "audio_capture_mode", fmt.tprintf("mode=%v target_pid=%d bitrate=%d extra=%d excl=%d", mode, target_pid, bitrate, len(extra), len(excl)))
			}
			last_scan = now
			prev_count := len(handles)

			desired := make(map[u32]bool, 16, context.temp_allocator)
			switch mode {
			case .Plain_Desktop:
				desired[0] = true
			case .Single_Process:
				if target_pid != 0 { desired[target_pid] = true }
			case .Include_Processes:
				tree := platform.process_snapshot(context.temp_allocator)
				pids := platform.select_included_pids(&tree, target_pid, extra, self_pid, context.temp_allocator)
				for pid in pids { desired[pid] = true }
				platform.destroy_process_snapshot(&tree, context.temp_allocator)
			case .Exclude_Processes:
				tree := platform.process_snapshot(context.temp_allocator)
				act := platform.active_audio_pids(context.temp_allocator)
				pids := platform.select_excluded_pids(&tree, act[:], excl, self_pid, context.temp_allocator)
				for pid in pids { desired[pid] = true }
				platform.destroy_process_snapshot(&tree, context.temp_allocator)
			}

			stale := make([dynamic]u32, context.temp_allocator)
			for pid, _ in handles {
				if !(pid in desired) { append(&stale, pid) }
			}
			for pid in stale {
				if h, ok := handles[pid]; ok && h != nil {
					platform.ps_wasapi_cap_close(h)
				}
				delete_key(&handles, pid)
			}
			// select_excluded_pids returns allowed PIDs to include, so all process-loopback modes use include_tree = true.
			for pid, _ in desired {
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
					handles[pid] = h
				} else {
					audio_log(ar, "audio_capture_open", fmt.tprintf("pid=%d mode=%v ok=false err=%s", pid, mode, err_s))
				}
			}
			if len(handles) != prev_count {
				audio_log(ar, "audio_capture_open", fmt.tprintf("mode=%v active_handles=%d desired=%d", mode, len(handles), len(desired)))
			}
			if (mode == .Exclude_Processes || mode == .Include_Processes) && len(handles) > 0 && (prev_count == 0 || !tl.initialized) {
				media.capture_timeline_reset(&tl, qpc_now_100ns())
			}
		}

		if len(handles) == 0 {
			time.sleep(20 * time.Millisecond)
			continue
		}

		use_timeline := mode == .Exclude_Processes || mode == .Include_Processes
		dead := make([dynamic]u32, context.temp_allocator)

		for pid, h in handles {
			for pkt_i := 0; pkt_i < 16; pkt_i += 1 {
				silent: i32
				qpc: i64
				n := int(platform.ps_wasapi_cap_read(h, &read_buf[0], 4800, &silent, &qpc))
				if n < 0 {
					append(&dead, pid)
					break
				}
				if n == 0 { break }
				if use_timeline {
					media.capture_timeline_add(&tl, qpc, read_buf[:n * 2], n, silent != 0)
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
			if h, ok := handles[pid]; ok && h != nil { platform.ps_wasapi_cap_close(h) }
			delete_key(&handles, pid)
		}

		if has_enc {
			if use_timeline {
				clear(&emitted)
				media.capture_timeline_emit(&tl, qpc_now_100ns(), &emitted)
				for &blk in emitted {
					nb, ok := media.audio_encoder_encode(&enc, blk[:], opus_out[:])
					if ok && nb > 0 {
						net.session_send_audio_packet(ar.session, opus_out[:nb], cap_pts_us)
						cap_pts_us += media.AUDIO_PACKET_US
					}
				}
			} else {
				for len(accum) >= AUDIO_FRAME_FLOATS {
					nb, ok := media.audio_encoder_encode(&enc, accum[:AUDIO_FRAME_FLOATS], opus_out[:])
					if ok && nb > 0 {
						net.session_send_audio_packet(ar.session, opus_out[:nb], cap_pts_us)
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

		time.sleep(5 * time.Millisecond)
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

	preview_enabled: bool,
	preview_tex:     ^d3d11.ITexture2D,
	preview_w:       u32,
	preview_h:       u32,
	preview_seq:     u64,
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
	if !vp.active || !vp.preview_enabled || vp.in_standby || vp.preview_tex == nil || vp.preview_w == 0 || vp.preview_h == 0 {
		if vt.handle != ui.TEXTURE_INVALID {
			media.video_texture_destroy(vt, backend)
		}
		last_seq^ = vp.preview_seq
		return
	}
	if vt.handle == ui.TEXTURE_INVALID || vp.preview_seq != last_seq^ {
		_, _ = media.video_texture_upload_d3d11_bgra(vt, host, backend, vp.preview_tex, vp.preview_w, vp.preview_h)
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

video_publisher_set_cursor :: proc(vp: ^Video_Publisher, show: bool) {
	if vp == nil { return }
	sync.mutex_lock(&vp.mu)
	vp.stream_cfg.show_cursor = show
	vp.generation += 1
	sync.mutex_unlock(&vp.mu)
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
	cap: platform.Wgc_Capture
	enc: media.Video_Encoder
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

	reset_media :: proc(
		vp: ^Video_Publisher,
		cap: ^platform.Wgc_Capture,
		enc: ^media.Video_Encoder,
		was_sharing: ^bool,
	) {
		platform.wgc_close(cap)
		if enc.handle != nil { media.video_encoder_close(enc, vp.allocator) }
		if was_sharing^ {
			was_sharing^ = false
			net.session_set_sharing(vp.session, false, 0, 0, "h264", 1000)
		}
		sync.mutex_lock(&vp.mu)
		delete(vp.encoder_backend, vp.allocator)
		vp.encoder_backend = ""
		vp.out_w = 0
		vp.out_h = 0
		if vp.preview_tex != nil {
			vp.preview_tex->Release()
			vp.preview_tex = nil
		}
		vp.preview_w = 0
		vp.preview_h = 0
		vp.preview_seq += 1
		sync.mutex_unlock(&vp.mu)
	}

	defer {
		reset_media(vp, &cap, &enc, &was_sharing)
		audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
		platform.active_group_destroy(&group_state, vp.allocator)
		staging_readback_destroy(&sr)
		for &p in pkts { delete(p.data, vp.allocator) }
		delete(pkts)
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
				reset_media(vp, &cap, &enc, &was_sharing)
				audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
				platform.active_group_destroy(&group_state, vp.allocator)
			}
			time.sleep(30 * time.Millisecond)
			continue
		}

		if cur_gen != gen {
			cur_gen = gen
			last_preview_tick = {}
			reset_media(vp, &cap, &enc, &was_sharing)
			logged_first_frame = false
			logged_fs_fallback = false
			platform.active_group_destroy(&group_state, vp.allocator)
			group_state.group_index = grp_idx
			last_group_scan = {}

			if !is_group {
				new_cap, cerr, cok := platform.wgc_open_source(vp.host, single_src, scfg.show_cursor)
				publisher_log(vp, "share_start_single", fmt.tprintf("kind=%v pid=%d size=%dx%d ok=%v err=%s", single_src.kind, single_src.process_id, single_src.width, single_src.height, cok, cerr))
				if !cok {
					sync.mutex_lock(&vp.mu)
					delete(vp.last_error, vp.allocator)
					vp.last_error = strings.clone(cerr, vp.allocator)
					vp.active = false
					sync.mutex_unlock(&vp.mu)
					continue
				}
				cap = new_cap
				if acfg.enabled {
					if single_src.kind == .Monitor {
						mode: platform.Audio_Filter_Mode = len(excl) > 0 ? .Exclude_Processes : .Plain_Desktop
						audio_runtime_set_capture(vp.audio_runtime, true, mode, 0, nil, excl, acfg.bitrate_kbps)
					} else {
						audio_runtime_set_capture(vp.audio_runtime, true, .Single_Process, single_src.process_id, nil, nil, acfg.bitrate_kbps)
					}
				} else {
					audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
				}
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
				reset_media(vp, &cap, &enc, &was_sharing)
				logged_first_frame = false
				logged_fs_fallback = false
				new_cap, cerr, cok := platform.wgc_open_source(vp.host, target.source, scfg.show_cursor)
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
				}
				sync.mutex_unlock(&vp.mu)
				if acfg.enabled {
					if len(grp_copy.audio_processes) > 0 {
						audio_runtime_set_capture(vp.audio_runtime, true, .Include_Processes, target.source.process_id, grp_copy.audio_processes[:], nil, acfg.bitrate_kbps)
					} else {
						audio_runtime_set_capture(vp.audio_runtime, true, .Single_Process, target.source.process_id, nil, nil, acfg.bitrate_kbps)
					}
				} else {
					audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
				}

			case .Enter_Standby:
				reset_media(vp, &cap, &enc, &was_sharing)
				sync.mutex_lock(&vp.mu)
				vp.in_standby = true
				sync.mutex_unlock(&vp.mu)
				if acfg.enabled && len(grp_copy.audio_processes) > 0 {
					audio_runtime_set_capture(vp.audio_runtime, true, .Include_Processes, 0, grp_copy.audio_processes[:], nil, acfg.bitrate_kbps)
				} else {
					audio_runtime_set_capture(vp.audio_runtime, false, .Plain_Desktop, 0, nil, nil, 96)
				}

			case .Unchanged:
			}
			platform.destroy_window_entries(&windows, context.temp_allocator)
		}

		if cap.handle == nil {
			time.sleep(30 * time.Millisecond)
			continue
		}

		frame, has_frame, target_closed, ok := platform.wgc_poll_frame(&cap)
		if !logged_fs_fallback && platform.wgc_is_fullscreen_fallback(&cap) {
			logged_fs_fallback = true
			publisher_log(vp, "capture_fullscreen_fallback", fmt.tprintf("group=%v", is_group))
		}
		if target_closed || !ok {
			reset_media(vp, &cap, &enc, &was_sharing)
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

		if has_frame && frame.texture != nil {
			if !logged_first_frame {
				logged_first_frame = true
				publisher_log(vp, "capture_first_frame", fmt.tprintf("size=%dx%d group=%v", frame.width, frame.height, is_group))
			}
			// Update zero-copy local preview texture when enabled (or seed the first frame
			// while hidden so clicking "Show preview" displays immediately on static sources).
			sync.mutex_lock(&vp.mu)
			if (vp.preview_enabled || vp.preview_tex == nil) && vp.host != nil && vp.host.device != nil && vp.host.ctx != nil && frame.width > 0 && frame.height > 0 {
				if vp.preview_tex == nil || vp.preview_w != frame.width || vp.preview_h != frame.height {
					if vp.preview_tex != nil {
						vp.preview_tex->Release()
						vp.preview_tex = nil
					}
					pdesc := d3d11.TEXTURE2D_DESC{
						Width      = frame.width,
						Height     = frame.height,
						MipLevels  = 1,
						ArraySize  = 1,
						Format     = .B8G8R8A8_UNORM,
						SampleDesc = {Count = 1, Quality = 0},
						Usage      = .DEFAULT,
						BindFlags  = {.SHADER_RESOURCE},
					}
					if vp.host.device->CreateTexture2D(&pdesc, nil, &vp.preview_tex) >= 0 && vp.preview_tex != nil {
						vp.preview_w = frame.width
						vp.preview_h = frame.height
					}
				}
				if vp.preview_tex != nil {
					vp.host.ctx->CopyResource(vp.preview_tex, frame.texture)
					vp.preview_seq += 1
				}
			}
			sync.mutex_unlock(&vp.mu)

			if enc.handle == nil || enc.src_w != frame.width || enc.src_h != frame.height {
				if enc.handle != nil { media.video_encoder_close(&enc, vp.allocator) }
				new_enc, eok := media.video_encoder_open(frame.width, frame.height, scfg, vp.host.device, vp.host.ctx, vp.allocator)
				if eok {
					enc = new_enc
					codec_str := enc.format == .Hevc ? "hevc" : "h264"
					publisher_log(vp, "video_encoder_open", fmt.tprintf("backend=%s codec=%s size=%dx%d gpu_input=%v ok=true", enc.backend, codec_str, enc.out_w, enc.out_h, enc.gpu_input))
					net.session_set_sharing(vp.session, true, enc.out_w, enc.out_h, codec_str, scfg.bitrate_kbps)
					was_sharing = true
					sync.mutex_lock(&vp.mu)
					delete(vp.encoder_backend, vp.allocator)
					vp.encoder_backend = strings.clone(enc.backend, vp.allocator)
					vp.out_w = enc.out_w
					vp.out_h = enc.out_h
					sync.mutex_unlock(&vp.mu)
				} else {
					publisher_log(vp, "video_encoder_open", fmt.tprintf("size=%dx%d ok=false", frame.width, frame.height))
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
					encoded = media.video_encoder_encode_gpu(&enc, frame.texture, micros, kf, &pkts, vp.allocator)
				} else if bgra, stride, rok := readback_bgra_texture(&sr, vp.host, frame.texture, frame.width, frame.height); rok {
					did_readback = true
					cpu_bgra = bgra
					cpu_stride = stride
					encoded = media.video_encoder_encode_cpu(&enc, bgra, stride, micros, kf, &pkts, vp.allocator)
				}
				if encoded {
					for &p in pkts {
						net.session_send_video_frame(vp.session, p.data, u64(p.micros))
						delete(p.data, vp.allocator)
					}
					clear(&pkts)
				}

				preview_gap := time.Duration(max(scfg.preview_interval_secs, 5)) * time.Second
				pnow := time.tick_now()
				if last_preview_tick._nsec == 0 || time.tick_diff(last_preview_tick, pnow) >= preview_gap {
					last_preview_tick = pnow
					if !did_readback {
						if bgra, stride, rok := readback_bgra_texture(&sr, vp.host, frame.texture, frame.width, frame.height); rok {
							did_readback = true
							cpu_bgra = bgra
							cpu_stride = stride
						}
					}
					if did_readback {
						if jpg, jok := encode_bgra_preview_jpeg(cpu_bgra, cpu_stride, frame.width, frame.height, context.temp_allocator); jok {
							net.session_broadcast_preview(vp.session, jpg)
						}
					}
				}
			}
			frame.texture->Release()
		}

		frame_ms := max(int(1000 / max(scfg.fps, 1)), 4)
		time.sleep(time.Duration(frame_ms) * time.Millisecond)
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
}

Video_Receiver :: struct {
	allocator: runtime.Allocator,
	slots:     map[string]^Peer_Video_Slot,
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
			slot.last_frame_tick = time.tick_now()
			slot.width = frame.width
			slot.height = frame.height
			media.decoded_frame_release(&frame, context.temp_allocator)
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
	}, true
}
