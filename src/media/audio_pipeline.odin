package media

import "base:runtime"
import "core:c"
import "core:slice"
import "core:strings"

AUDIO_RATE      :: 48000
AUDIO_FRAMES    :: 480   // 10 ms at 48 kHz
AUDIO_SAMPLES   :: AUDIO_FRAMES * 2
AUDIO_PACKET_US :: u64(10000)

NS_PER_MS  :: i64(1_000_000)
NS_PER_US  :: i64(1_000)
NS_PER_SEC :: i64(1_000_000_000)

Playback_Timeline :: struct {
	origin_us:         u64,
	origin_ns:         i64,
	newest_us:         u64,
	last_received_ns:  i64,
	late_window_ns:    i64,
	min_late_ns:       i64,
	has_min_late:      bool,
}

timeline_new :: proc(micros: u64, received_ns: i64) -> Playback_Timeline {
	return Playback_Timeline{
		origin_us        = micros,
		origin_ns        = received_ns,
		newest_us        = micros,
		last_received_ns = received_ns,
		late_window_ns   = received_ns,
	}
}

// Track sender clock drift in both directions so the 200 ms playback buffer stays centered.
timeline_observe :: proc(tl: ^Playback_Timeline, micros: u64, received_ns: i64) -> (reset: bool) {
	need_reset := micros + 2_000_000 < tl.newest_us ||
		micros > tl.newest_us + 2_000_000 ||
		(received_ns - tl.last_received_ns) > 3 * NS_PER_SEC

	if need_reset {
		tl^ = timeline_new(micros, received_ns)
	} else {
		delta_ns := micros >= tl.origin_us ? i64(micros - tl.origin_us) * NS_PER_US : -i64(tl.origin_us - micros) * NS_PER_US
		predicted := tl.origin_ns + delta_ns
		if received_ns < predicted {
			tl.has_min_late = true
			tl.min_late_ns = 0
			early := predicted - received_ns
			slew := min(early / 4, 10 * NS_PER_MS)
			tl.origin_ns -= slew
		} else {
			late := received_ns - predicted
			if !tl.has_min_late || late < tl.min_late_ns {
				tl.min_late_ns = late
				tl.has_min_late = true
			}
		}

		if (received_ns - tl.late_window_ns) >= 2 * NS_PER_SEC {
			if tl.has_min_late && tl.min_late_ns > 2 * NS_PER_MS {
				slew := min(tl.min_late_ns / 4, 10 * NS_PER_MS)
				tl.origin_ns += slew
			}
			tl.late_window_ns = received_ns
			tl.has_min_late = false
			tl.min_late_ns = 0
		}
	}

	if micros > tl.newest_us {
		tl.newest_us = micros
	}
	tl.last_received_ns = received_ns
	return need_reset
}

timeline_deadline :: proc(tl: Playback_Timeline, micros: u64, buffer_ms: u32) -> i64 {
	delta_ns := micros >= tl.origin_us ? i64(micros - tl.origin_us) * NS_PER_US : -i64(tl.origin_us - micros) * NS_PER_US
	return tl.origin_ns + delta_ns + i64(buffer_ms) * NS_PER_MS
}

Audio_Encoder :: struct {
	handle: Opus_Encoder,
}

audio_encoder_open :: proc(bitrate_kbps: u32) -> (enc: Audio_Encoder, ok: bool) {
	err: c.int
	h := opus_encoder_create(AUDIO_RATE, 2, OPUS_APPLICATION_RESTRICTED_LOWDELAY, &err)
	if h == nil || err != OPUS_OK {
		if h != nil { opus_encoder_destroy(h) }
		return {}, false
	}
	bps := c.int32_t(clamp(bitrate_kbps, 64, 512) * 1000)
	_ = opus_encoder_ctl_i32(h, OPUS_SET_BITRATE_REQUEST, bps)
	_ = opus_encoder_ctl_i32(h, OPUS_SET_VBR_REQUEST, 0)
	_ = opus_encoder_ctl_i32(h, OPUS_SET_SIGNAL_REQUEST, OPUS_SIGNAL_MUSIC)
	return Audio_Encoder{h}, true
}

Audio_Rtp_Unwrap :: struct {
	initialized:  bool,
	last_rtp:     u32,
	ticks:        i64,
	last_recv_ns: i64,
}

// Re-anchors monotonically forward when a sender restarts (rtp_ts jumps backward/stalls)
// so downstream timestamps never clamp to 0 and lock the mixer into PLC loops.
audio_rtp_unwrap_micros :: proc(st: ^Audio_Rtp_Unwrap, rtp_ts: u32, now_ns: i64) -> (micros: u64, reanchored: bool) {
	if !st.initialized {
		st^ = Audio_Rtp_Unwrap{
			initialized  = true,
			last_rtp     = rtp_ts,
			ticks        = 48_000,
			last_recv_ns = now_ns,
		}
		return 1_000_000, false
	}

	delta := i64(i32(rtp_ts - st.last_rtp))
	gap_ns := now_ns - st.last_recv_ns
	if gap_ns > 500 * NS_PER_MS || delta < -48_000 || delta > 480_000 || st.ticks + delta < 48_000 {
		st.ticks = max(st.ticks, 48_000) + 480_000
		st.last_rtp = rtp_ts
		st.last_recv_ns = now_ns
		return u64(st.ticks) * 1000 / 48, true
	}

	st.last_rtp = rtp_ts
	st.ticks += delta
	st.last_recv_ns = now_ns
	return u64(st.ticks) * 1000 / 48, false
}

audio_encoder_close :: proc(enc: ^Audio_Encoder) {
	if enc != nil && enc.handle != nil {
		opus_encoder_destroy(enc.handle)
		enc.handle = nil
	}
}

audio_encoder_encode :: proc(enc: ^Audio_Encoder, stereo_48k: []f32, out_buf: []u8) -> (nbytes: int, ok: bool) {
	if enc == nil || enc.handle == nil || len(stereo_48k) < AUDIO_SAMPLES || len(out_buf) == 0 {
		return 0, false
	}
	n := opus_encode_float(enc.handle, raw_data(stereo_48k), AUDIO_FRAMES, raw_data(out_buf), c.int32_t(len(out_buf)))
	if n <= 0 {
		return 0, false
	}
	return int(n), true
}

Queued_Audio_Pkt :: struct {
	micros: u64,
	data:   []u8,
}

Audio_Voice :: struct {
	decoder:       Opus_Decoder,
	packets:       [dynamic]Queued_Audio_Pkt,
	has_next:      bool,
	next_us:       u64,
	start_ns:      i64,
	last_ns:       i64,
	missing:       u32,
	recent_late:   u32,
	recent_win_ns: i64,
	volume:        f32,
	muted:         bool,
}

Audio_Mixer_Stats :: struct {
	received:  u64,
	played:    u64,
	late:      u64,
	resets:    u64,
	overflows: u64,
	concealed: u64,
}

Audio_Mixer :: struct {
	allocator: runtime.Allocator,
	buffer_ns: i64,
	voices:    map[string]Audio_Voice,
	stats:     Audio_Mixer_Stats,
}

audio_mixer_init :: proc(m: ^Audio_Mixer, buffer_ms: u32, allocator := context.allocator) {
	m^ = {}
	m.allocator = allocator
	m.buffer_ns = i64(clamp(buffer_ms, 10, 1000)) * NS_PER_MS
	m.voices = make(map[string]Audio_Voice, 8, allocator)
}

audio_mixer_destroy :: proc(m: ^Audio_Mixer) {
	if m == nil { return }
	alloc := m.allocator
	for peer, &v in m.voices {
		for p in v.packets { delete(p.data, alloc) }
		delete(v.packets)
		if v.decoder != nil { opus_decoder_destroy(v.decoder) }
		delete(peer, alloc)
	}
	delete(m.voices)
	m^ = {}
}

audio_mixer_set_peer_gain :: proc(m: ^Audio_Mixer, peer: string, gain: f32, muted: bool) {
	if m == nil { return }
	if v, ok := &m.voices[peer]; ok {
		v.volume = clamp(gain, 0, 2.0)
		v.muted = muted
	}
}

@(private)
reset_voice_locked :: proc(v: ^Audio_Voice, now_ns, buffer_ns: i64, alloc: runtime.Allocator) {
	if v.decoder != nil {
		_ = opus_decoder_ctl_void(v.decoder, OPUS_RESET_STATE)
	}
	for p in v.packets { delete(p.data, alloc) }
	clear(&v.packets)
	v.has_next = false
	v.next_us = 0
	v.start_ns = now_ns + buffer_ns
	v.missing = 0
	v.recent_late = 0
	v.recent_win_ns = now_ns
}

@(private)
insert_sorted_pkt :: proc(pkts: ^[dynamic]Queued_Audio_Pkt, micros: u64, bytes: []u8, alloc: runtime.Allocator) {
	for &existing in pkts^ {
		if existing.micros == micros {
			delete(existing.data, alloc)
			existing.data = make([]u8, len(bytes), alloc)
			copy(existing.data, bytes)
			return
		}
	}
	copied := make([]u8, len(bytes), alloc)
	copy(copied, bytes)
	append(pkts, Queued_Audio_Pkt{micros, copied})
	slice.sort_by(pkts[:], proc(a, b: Queued_Audio_Pkt) -> bool {
		return a.micros < b.micros
	})
}

audio_mixer_push :: proc(m: ^Audio_Mixer, peer: string, micros: u64, data: []u8, released_ns: i64) -> bool {
	if m == nil || len(data) == 0 { return false }
	alloc := m.allocator

	if !(peer in m.voices) {
		err: c.int
		dec := opus_decoder_create(AUDIO_RATE, 2, &err)
		if dec == nil || err != OPUS_OK {
			if dec != nil { opus_decoder_destroy(dec) }
			return false
		}
		m.voices[strings.clone(peer, alloc)] = Audio_Voice{
			decoder       = dec,
			packets       = make([dynamic]Queued_Audio_Pkt, alloc),
			start_ns      = released_ns + m.buffer_ns,
			last_ns       = released_ns,
			recent_win_ns = released_ns,
			volume        = 1.0,
		}
	}

	v := &m.voices[peer]
	max_ahead_us := max(u64(200_000), u64(max(m.buffer_ns, 0) / NS_PER_US) + 200_000)
	if (released_ns - v.last_ns) > 200 * NS_PER_MS ||
		micros > max(u64) - AUDIO_PACKET_US ||
		(v.has_next && micros > v.next_us + max_ahead_us) {
		reset_voice_locked(v, released_ns, m.buffer_ns, alloc)
		m.stats.resets += 1
		if micros > max(u64) - AUDIO_PACKET_US {
			v.last_ns = released_ns
			m.stats.received += 1
			return true
		}
	}

	v.last_ns = released_ns
	m.stats.received += 1

	// Rolling 1-second late detector breaks sustained 30-40% robotic Opus PLC lockups cleanly.
	if v.has_next && micros + 100 < v.next_us {
		m.stats.late += 1
		if (released_ns - v.recent_win_ns) >= NS_PER_SEC {
			v.recent_win_ns = released_ns
			v.recent_late = 0
		}
		v.recent_late += 1
		if v.recent_late >= 8 {
			reset_voice_locked(v, released_ns, m.buffer_ns, alloc)
			m.stats.resets += 1
			insert_sorted_pkt(&v.packets, micros, data, alloc)
		}
		return true
	}

	insert_sorted_pkt(&v.packets, micros, data, alloc)
	cap := max(int(m.buffer_ns / (10 * NS_PER_MS)) + 12, 16)
	if len(v.packets) > cap {
		m.stats.overflows += 1
		for len(v.packets) > cap {
			delete(v.packets[0].data, alloc)
			ordered_remove(&v.packets, 0)
		}
		if len(v.packets) > 0 {
			oldest := v.packets[0].micros
			v.next_us = v.has_next ? max(v.next_us, oldest) : oldest
			v.has_next = true
		}
	}
	return true
}

// Produces exactly 10 ms (480 stereo frames = 960 f32 samples) mixed across active peers.
audio_mixer_render :: proc(m: ^Audio_Mixer, now_ns: i64, out_pcm: []f32) {
	if len(out_pcm) < AUDIO_SAMPLES { return }
	slice.zero(out_pcm[:AUDIO_SAMPLES])
	if m == nil { return }

	alloc := m.allocator
	pcm: [AUDIO_SAMPLES]f32

	for _, &v in m.voices {
		if now_ns < v.start_ns || (now_ns - v.last_ns) > 200 * NS_PER_MS {
			continue
		}
		if !v.has_next {
			if len(v.packets) == 0 { continue }
			v.next_us = v.packets[0].micros
			v.has_next = true
		}
		if v.next_us > max(u64) - AUDIO_PACKET_US {
			reset_voice_locked(&v, now_ns, m.buffer_ns, alloc)
			m.stats.resets += 1
			continue
		}

		// Drop packets slightly behind next_us within jitter tolerance; pick first >= next_us - 100.
		decoded_ok := false
		for len(v.packets) > 0 && v.packets[0].micros + 100 < v.next_us {
			delete(v.packets[0].data, alloc)
			ordered_remove(&v.packets, 0)
		}

		if len(v.packets) > 0 && v.packets[0].micros <= v.next_us + 2000 {
			pkt := v.packets[0]
			ordered_remove(&v.packets, 0)
			n := opus_decode_float(v.decoder, raw_data(pkt.data), c.int32_t(len(pkt.data)), &pcm[0], AUDIO_FRAMES, 0)
			delete(pkt.data, alloc)
			decoded_ok = n == AUDIO_FRAMES
			v.missing = 0
		} else {
			// Packet missing: run PLC for up to 5 frames before stopping noise tail,
			// but keep counting missing frames so a stalled voice resets cleanly at 10.
			if v.missing < 5 {
				n := opus_decode_float(v.decoder, nil, 0, &pcm[0], AUDIO_FRAMES, 0)
				decoded_ok = n == AUDIO_FRAMES
				m.stats.concealed += 1
			}
			v.missing += 1
		}

		if decoded_ok {
			m.stats.played += 1
		}
		v.next_us += AUDIO_PACKET_US
		if v.missing >= 10 {
			reset_voice_locked(&v, now_ns, m.buffer_ns, alloc)
			m.stats.resets += 1
			continue
		}
		if !decoded_ok || v.muted || v.volume <= 0.001 {
			continue
		}
		for i := 0; i < AUDIO_SAMPLES; i += 1 {
			out_pcm[i] = clamp(out_pcm[i] + pcm[i] * v.volume, -1.0, 1.0)
		}
	}
}

// Mixes independent WASAPI process-loopback streams onto a shared 48 kHz QPC timeline.
Capture_Timeline :: struct {
	allocator:      runtime.Allocator,
	epoch_100ns:    i64,
	next_frame:     u64,
	blocks:         map[u64][AUDIO_SAMPLES]f32,
	late_frames:    u64,
	emitted_blocks: u64,
	initialized:    bool,
}

capture_timeline_init :: proc(tl: ^Capture_Timeline, allocator := context.allocator) {
	tl^ = {}
	tl.allocator = allocator
	tl.blocks = make(map[u64][AUDIO_SAMPLES]f32, 32, allocator)
}

capture_timeline_reset :: proc(tl: ^Capture_Timeline, now_100ns: i64) {
	if tl == nil { return }
	clear(&tl.blocks)
	tl.epoch_100ns = now_100ns
	tl.next_frame = 0
	tl.late_frames = 0
	tl.emitted_blocks = 0
	tl.initialized = now_100ns > 0
}

capture_timeline_destroy :: proc(tl: ^Capture_Timeline) {
	if tl == nil { return }
	delete(tl.blocks)
	tl^ = {}
}

capture_timeline_add_at_frame :: proc(tl: ^Capture_Timeline, start_frame: i128, pcm: []f32, frames: int, silent: bool) {
	if tl == nil || !tl.initialized || frames <= 0 || frames > AUDIO_RATE {
		return
	}
	if !silent && len(pcm) < frames * 2 {
		return
	}

	offset := clamp(i128(tl.next_frame) - start_frame, 0, i128(frames))
	tl.late_frames += u64(offset)
	if silent { return }

	end := clamp(i128(tl.next_frame) + i128(AUDIO_FRAMES * 12) - start_frame, 0, i128(frames))
	for offset < end {
		frame := u64(start_frame + offset)
		inside := int(frame % u64(AUDIO_FRAMES))
		count := min(AUDIO_FRAMES - inside, int(end - offset))
		key := frame / u64(AUDIO_FRAMES)
		blk := tl.blocks[key]
		for i := 0; i < count * 2; i += 1 {
			s := pcm[int(offset) * 2 + i]
			// Reject NaN/Inf from misbehaving drivers.
			if s == s && s >= -1e6 && s <= 1e6 {
				blk[inside * 2 + i] += s
			}
		}
		tl.blocks[key] = blk
		offset += i128(count)
	}
}

capture_timeline_add :: proc(tl: ^Capture_Timeline, qpc_100ns: i64, pcm: []f32, frames: int, silent: bool) {
	if tl == nil || !tl.initialized || qpc_100ns <= 0 || frames <= 0 || frames > AUDIO_RATE {
		return
	}
	diff_100ns := i128(qpc_100ns) - i128(tl.epoch_100ns)
	numer := diff_100ns * i128(AUDIO_RATE) + 5_000_000
	start := numer >= 0 ? numer / 10_000_000 : -((-numer + 9_999_999) / 10_000_000)
	capture_timeline_add_at_frame(tl, start, pcm, frames, silent)
}

capture_timeline_emit :: proc(tl: ^Capture_Timeline, now_100ns: i64, out_frames: ^[dynamic][AUDIO_SAMPLES]f32) {
	if tl == nil || !tl.initialized || now_100ns <= tl.epoch_100ns { return }
	elapsed_100ns := i128(now_100ns - tl.epoch_100ns)
	now_frame := u64((elapsed_100ns * i128(AUDIO_RATE)) / 10_000_000)
	// Leave 50 ms for independent WASAPI loopback clients to deliver the same sample times.
	delay := u64(AUDIO_RATE * 50 / 1000)
	if now_frame <= delay { return }
	ready := now_frame - delay
	if ready < tl.next_frame + u64(AUDIO_FRAMES) { return }

	if ready > tl.next_frame + u64(AUDIO_FRAMES * 8) {
		target_block := ready / u64(AUDIO_FRAMES)
		tl.next_frame = target_block > 2 ? (target_block - 2) * u64(AUDIO_FRAMES) : 0
		min_key := tl.next_frame / u64(AUDIO_FRAMES)
		stale := make([dynamic]u64, context.temp_allocator)
		for k in tl.blocks {
			if k < min_key { append(&stale, k) }
		}
		for k in stale {
			delete_key(&tl.blocks, k)
		}
	}

	for ready >= tl.next_frame + u64(AUDIO_FRAMES) {
		key := tl.next_frame / u64(AUDIO_FRAMES)
		blk, exists := tl.blocks[key]
		if exists {
			delete_key(&tl.blocks, key)
			for i := 0; i < AUDIO_SAMPLES; i += 1 {
				blk[i] = clamp(blk[i], -1.0, 1.0)
			}
		}
		append(out_frames, blk)
		tl.next_frame += u64(AUDIO_FRAMES)
		tl.emitted_blocks += 1
	}
}
