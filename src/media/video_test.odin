package media

import "core:testing"
import "../config"

@(test)
test_ffmpeg_init_and_h264_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	err_msg, init_ok := ffmpeg_init_from_base(".")
	testing.expect(t, init_ok, err_msg)
	if !init_ok { return }

	testing.expect(t, ps_ff_version() > 0, "avcodec_version non-zero")

	gpus := enumerate_gpus()
	defer destroy_gpus(&gpus)
	// Software encode/decode must always work regardless of GPU hardware.
	stream := config.default_config(context.temp_allocator).stream
	stream.codec = .Avc
	stream.encoder = .Software
	stream.width = 320
	stream.height = 180
	stream.fps = 30
	stream.bitrate_kbps = 2000

	enc, eok := video_encoder_open(320, 180, stream, nil, nil)
	defer video_encoder_close(&enc)
	testing.expect(t, eok, "software H264 encoder opens")
	if !eok { return }

	dec, dok := video_decoder_open(.H264, 2, nil)
	defer video_decoder_close(&dec)
	testing.expect(t, dok, "H264 decoder opens")
	if !dok { return }

	bgra := make([]u8, 320 * 180 * 4)
	defer delete(bgra)
	for y := 0; y < 180; y += 1 {
		for x := 0; x < 320; x += 1 {
			i := (y * 320 + x) * 4
			bgra[i + 0] = u8((x * 2) & 0xff) // B
			bgra[i + 1] = u8((y * 2) & 0xff) // G
			bgra[i + 2] = 200                // R
			bgra[i + 3] = 255                // A
		}
	}

	pkts := make([dynamic]Encoded_Packet)
	defer {
		for p in pkts { delete(p.data) }
		delete(pkts)
	}

	got_frame := false
	for frame_idx := 0; frame_idx < 10 && !got_frame; frame_idx += 1 {
		testing.expect(t, video_encoder_encode_cpu(&enc, bgra, 320 * 4, i64(frame_idx) * 33_333, frame_idx == 0, &pkts), "encode frame ok")
		for p in pkts {
			df, has_f, ok_d := video_decoder_decode(&dec, p.data)
			testing.expect(t, ok_d, "decode packet ok")
			if has_f {
				testing.expect_value(t, df.width, u32(320))
				testing.expect_value(t, df.height, u32(180))
				testing.expect(t, len(df.rgba) == 320 * 180 * 4, "decoded RGBA buffer complete")
				if len(df.rgba) >= 4 {
					testing.expect(t, df.rgba[0] > 100 || df.rgba[1] > 0 || df.rgba[2] > 0, "decoded pixels non-zero")
				}
				decoded_frame_release(&df)
				got_frame = true
			}
			delete(p.data)
		}
		clear(&pkts)
	}
	testing.expect(t, got_frame, "encoded H264 stream decoded at least 1 frame")
}

@(test)
test_compute_output_size :: proc(t: ^testing.T) {
	// Native (0x0) preserves even source dimensions instead of collapsing to 2x2.
	w, h := compute_output_size(1920, 1080, 0, 0)
	testing.expect_value(t, w, u32(1920))
	testing.expect_value(t, h, u32(1080))

	w, h = compute_output_size(1921, 1081, 0, 0)
	testing.expect_value(t, w, u32(1920))
	testing.expect_value(t, h, u32(1080))

	w, h = compute_output_size(2560, 1440, 1280, 720)
	testing.expect_value(t, w, u32(1280))
	testing.expect_value(t, h, u32(720))

	// Never upscale beyond source size.
	w, h = compute_output_size(1280, 720, 2560, 1440)
	testing.expect_value(t, w, u32(1280))
	testing.expect_value(t, h, u32(720))
}

@(test)
test_amd_vcn1_apu_prefers_h264_on_auto :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	vega8 := []Gpu_Adapter{
		{index = 0, vendor = 0x1002, device = 0x15D8, luid = 68948, name = "AMD Radeon(TM) Vega 8 Graphics"},
		{index = 1, vendor = 0x1414, device = 0x008C, luid = 72152, name = "Microsoft Basic Render Driver"},
	}
	stream := config.default_config(context.temp_allocator).stream
	stream.codec = .Auto
	stream.encoder = .Auto

	cands := build_encoder_candidates(stream, vega8, 68948, context.temp_allocator)
	testing.expect(t, len(cands) > 0, "has candidates")
	testing.expect_value(t, cands[0].name, "h264_amf")

	stream.codec = .Hevc
	hevc_cands := build_encoder_candidates(stream, vega8, 68948, context.temp_allocator)
	testing.expect_value(t, hevc_cands[0].name, "hevc_amf")
}
