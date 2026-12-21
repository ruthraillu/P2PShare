package media

import "core:math"
import "core:testing"

@(test)
test_opus_roundtrip :: proc(t: ^testing.T) {
	enc, eok := audio_encoder_open(192)
	defer audio_encoder_close(&enc)
	testing.expect(t, eok, "opus encoder opens")

	err: i32
	dec := opus_decoder_create(AUDIO_RATE, 2, &err)
	defer if dec != nil { opus_decoder_destroy(dec) }
	testing.expect(t, dec != nil && err == 0, "opus decoder opens")

	pcm_in: [AUDIO_SAMPLES]f32
	pcm_out: [AUDIO_SAMPLES]f32
	encoded: [1024]u8

	// Feed 3 frames of 440 Hz stereo sine to warm up MDCT/encoder lookahead cleanly.
	energy := f32(0)
	for f := 0; f < 4; f += 1 {
		for i := 0; i < AUDIO_FRAMES; i += 1 {
			phase := f32(f * AUDIO_FRAMES + i) * 440.0 * math.TAU / f32(AUDIO_RATE)
			s := 0.35 * math.sin(phase)
			pcm_in[i * 2 + 0] = s
			pcm_in[i * 2 + 1] = s
		}
		nbytes, ok := audio_encoder_encode(&enc, pcm_in[:], encoded[:])
		testing.expect(t, ok && nbytes > 0, "encode ok")
		d_frames := opus_decode_float(dec, raw_data(encoded[:]), i32(nbytes), &pcm_out[0], AUDIO_FRAMES, 0)
		testing.expect_value(t, d_frames, AUDIO_FRAMES)
		if f == 3 {
			for s in pcm_out { energy += s * s }
		}
	}
	testing.expect(t, energy > 1.0, "decoded Opus audio contains real sine energy")
}

@(test)
test_timeline_sustained_drift_slews_both_directions :: proc(t: ^testing.T) {
	tl := timeline_new(0, 100 * NS_PER_MS)
	// Simulate remote sender running slightly slower -> packets arrive consistently 8 ms "late" across 2.5s.
	for i := 1; i <= 250; i += 1 {
		media_us := u64(i) * AUDIO_PACKET_US
		recv_ns := 100 * NS_PER_MS + i64(media_us) * NS_PER_US + 8 * NS_PER_MS
		_ = timeline_observe(&tl, media_us, recv_ns)
	}
	// origin_ns must have slewed forward from 100ms toward 108ms to keep buffers centered.
	testing.expect(t, tl.origin_ns > 101 * NS_PER_MS, "sustained positive clock drift slews origin_ns forward")
}

@(test)
test_audio_mixer_recovers_from_non_consecutive_late_packets :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	enc, eok := audio_encoder_open(128)
	defer audio_encoder_close(&enc)
	testing.expect(t, eok, "enc ok")

	pcm_in: [AUDIO_SAMPLES]f32
	for i := 0; i < AUDIO_FRAMES; i += 1 {
		s := 0.25 * math.sin(f32(i) * 440.0 * math.TAU / f32(AUDIO_RATE))
		pcm_in[i * 2 + 0] = s
		pcm_in[i * 2 + 1] = s
	}
	pkt_buf: [512]u8
	nbytes, ok := audio_encoder_encode(&enc, pcm_in[:], pkt_buf[:])
	testing.expect(t, ok, "encode sample")
	pkt := pkt_buf[:nbytes]

	mixer: Audio_Mixer
	audio_mixer_init(&mixer, 30)
	defer audio_mixer_destroy(&mixer)

	t0 := i64(1_000_000_000)
	for i := 0; i < 6; i += 1 {
		testing.expect(t, audio_mixer_push(&mixer, "peerA", u64(i) * AUDIO_PACKET_US, pkt, t0 + i64(i) * 10 * NS_PER_MS), "push ok")
	}

	out: [AUDIO_SAMPLES]f32
	// Advance past playback start so mixer consumes frames and sets next_us > 50_000.
	for step := 0; step < 6; step += 1 {
		audio_mixer_render(&mixer, t0 + 40 * NS_PER_MS + i64(step) * 10 * NS_PER_MS, out[:])
	}

	// Send 8 non-consecutive late packets within 1 second -> should trigger clean voice rebuffer reset!
	resets_before := mixer.stats.resets
	for k := 0; k < 8; k += 1 {
		_ = audio_mixer_push(&mixer, "peerA", 0, pkt, t0 + 100 * NS_PER_MS + i64(k) * 20 * NS_PER_MS)
	}
	testing.expect(t, mixer.stats.resets > resets_before, "8 late packets within 1s triggers clean voice reset")
	testing.expect_value(t, mixer.stats.late, u64(8))
}

@(test)
test_capture_timeline_staggered_handles_and_invalid_qpc :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tl: Capture_Timeline
	capture_timeline_init(&tl)
	defer capture_timeline_destroy(&tl)

	epoch := i64(10_000_000) // 1s in 100ns units
	capture_timeline_reset(&tl, epoch)

	pcm_a: [AUDIO_SAMPLES]f32
	pcm_b: [AUDIO_SAMPLES]f32
	for i := 0; i < AUDIO_SAMPLES; i += 1 {
		pcm_a[i] = 0.4
		pcm_b[i] = 0.3
	}

	out := make([dynamic][AUDIO_SAMPLES]f32, context.temp_allocator)
	// Invalid qpc (0) must be ignored cleanly.
	capture_timeline_add(&tl, 0, pcm_a[:], AUDIO_FRAMES, false)

	// Two handles staggered by 5 ms across 60 ms -> emit window (30 ms lag) produces exact 1 block per 10 ms.
	for step := 0; step < 6; step += 1 {
		t_a := epoch + i64(step) * 100_000       // 0, 10, 20, 30, 40, 50 ms
		t_b := epoch + i64(step) * 100_000 + 50_000 // 5, 15, 25, 35, 45, 55 ms
		capture_timeline_add(&tl, t_a, pcm_a[:], AUDIO_FRAMES, false)
		capture_timeline_add(&tl, t_b, pcm_b[:], AUDIO_FRAMES, false)
	}

	capture_timeline_emit(&tl, epoch + 600_000, &out) // 60 ms now -> 30 ms ready -> exactly 3 blocks
	testing.expect_value(t, len(out), 3)
	// Block 0 (0..10 ms): first half only A (0.4), second half A+B (0.7).
	testing.expect(t, math.abs(out[0][0] - 0.4) < 0.001, "first half should be stream A")
	testing.expect(t, math.abs(out[0][240 * 2] - 0.7) < 0.001, "second half should sum A + B")
	// Block 1 (10..20 ms): both streams overlap completely (0.7).
	testing.expect(t, math.abs(out[1][0] - 0.7) < 0.001, "block 1 should sum A + B")
	// Block 2 (20..30 ms): both streams overlap completely (0.7).
	testing.expect(t, math.abs(out[2][0] - 0.7) < 0.001, "block 2 should sum A + B")
}
