package app

import "core:testing"
import "../config"

@(test)
test_encoder_cfg_changed_ignores_capture_only_fields :: proc(t: ^testing.T) {
	base := config.default_config(context.temp_allocator).stream
	defer free_all(context.temp_allocator)

	next := base
	next.show_cursor = !base.show_cursor
	next.log_per_frame = !base.log_per_frame
	next.preview_interval_secs = base.preview_interval_secs + 10
	testing.expect(t, !encoder_cfg_changed(base, next), "capture/preview-only changes must not reopen encoder")

	for field in 0 ..< 6 {
		changed := base
		switch field {
		case 0: changed.codec = base.codec == .Hevc ? .Avc : .Hevc
		case 1: changed.encoder = base.encoder == .Software ? .Auto : .Software
		case 2: changed.width = 1280; changed.height = 720
		case 3: changed.fps = base.fps == 60 ? 30 : 60
		case 4: changed.bitrate_kbps = base.bitrate_kbps + 1000
		case 5: changed.software_encode_threads = base.software_encode_threads + 1
		}
		testing.expect(t, encoder_cfg_changed(base, changed), "encoder setting change must trigger reopen")
	}
}

@(test)
test_video_publisher_update_stream_preserves_generation :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	vp := Video_Publisher{
		allocator  = context.allocator,
		active     = true,
		generation = 7,
		stream_cfg = config.default_config(context.temp_allocator).stream,
		excl_procs = make([dynamic]string, context.allocator),
	}
	defer {
		for s in vp.excl_procs { delete(s) }
		delete(vp.excl_procs)
	}

	next := vp.stream_cfg
	next.codec = .Hevc
	next.bitrate_kbps = 12000
	next.fps = 120
	next.width = 1280
	next.height = 720
	audio := config.Audio_Config{enabled = true, bitrate_kbps = 128, playback_buffer_ms = 30}
	excl := [?]string{"discord.exe"}

	video_publisher_update_stream(&vp, next, audio, excl[:])
	testing.expect_value(t, vp.generation, u64(7))
	testing.expect_value(t, vp.stream_cfg.codec, config.Codec.Hevc)
	testing.expect_value(t, vp.stream_cfg.bitrate_kbps, u32(12000))
	testing.expect_value(t, vp.stream_cfg.fps, u32(120))
	testing.expect_value(t, vp.stream_cfg.width, u32(1280))
	testing.expect_value(t, vp.stream_cfg.height, u32(720))
	testing.expect_value(t, vp.audio_cfg.enabled, true)
	testing.expect_value(t, len(vp.excl_procs), 1)
	testing.expect_value(t, vp.excl_procs[0], "discord.exe")

	// Inactive publisher ignores live updates.
	vp.active = false
	inactive_cfg := next
	inactive_cfg.bitrate_kbps = 500
	video_publisher_update_stream(&vp, inactive_cfg, audio, nil)
	testing.expect_value(t, vp.stream_cfg.bitrate_kbps, u32(12000))
}
