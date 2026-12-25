package media

import "core:c"
import "core:strings"
import "core:sys/windows"
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"
import "../config"

Video_Format :: enum {
	H264,
	Hevc,
}

Gpu_Adapter :: struct {
	index:  i32,
	vendor: u32,
	device: u32,
	luid:   i64,
	driver: i64,
	name:   string,
}

enumerate_gpus :: proc(allocator := context.allocator) -> [dynamic]Gpu_Adapter {
	out := make([dynamic]Gpu_Adapter, allocator)
	for idx := c.int(0); idx < 16; idx += 1 {
		info: FF_Gpu_Info
		if ps_ff_gpu(idx, &info) <= 0 {
			break
		}
		name_utf8, _ := windows.utf16_to_utf8(transmute([]u16)info.name[:], context.temp_allocator)
		// Trim trailing nul if utf16 slice included embedded zeros.
		if nul := strings.index_byte(name_utf8, 0); nul >= 0 {
			name_utf8 = name_utf8[:nul]
		}
		append(&out, Gpu_Adapter{
			index  = i32(idx),
			vendor = u32(info.vendor),
			device = u32(info.device),
			luid   = i64(info.luid),
			driver = i64(info.driver),
			name   = strings.clone(name_utf8, allocator),
		})
	}
	return out
}

destroy_gpus :: proc(gpus: ^[dynamic]Gpu_Adapter, allocator := context.allocator) {
	for g in gpus^ { delete(g.name, allocator) }
	delete(gpus^)
	gpus^ = nil
}

Encoded_Packet :: struct {
	data:     []u8,
	micros:   i64,
	keyframe: bool,
}

Gpu_Nv12_Converter :: struct {
	device:      ^d3d11.IDevice,
	ctx:         ^d3d11.IDeviceContext,
	video:       ^d3d11.IVideoDevice,
	vctx:        ^d3d11.IVideoContext,
	enumerator:  ^d3d11.IVideoProcessorEnumerator,
	processor:   ^d3d11.IVideoProcessor,
	target:      ^d3d11.ITexture2D,
	output_view: ^d3d11.IVideoProcessorOutputView,
	src_w:       u32,
	src_h:       u32,
	dst_w:       u32,
	dst_h:       u32,
}

gpu_nv12_init :: proc(c: ^Gpu_Nv12_Converter, device: ^d3d11.IDevice, ctx: ^d3d11.IDeviceContext, src_w, src_h, dst_w, dst_h, fps: u32) -> bool {
	c^ = {}
	if device == nil || ctx == nil { return false }

	video: ^d3d11.IVideoDevice
	if device->QueryInterface(d3d11.IVideoDevice_UUID, (^rawptr)(&video)) < 0 || video == nil {
		return false
	}
	vctx: ^d3d11.IVideoContext
	if ctx->QueryInterface(d3d11.IVideoContext_UUID, (^rawptr)(&vctx)) < 0 || vctx == nil {
		video->Release()
		return false
	}

	content := d3d11.VIDEO_PROCESSOR_CONTENT_DESC{
		InputFrameFormat = .PROGRESSIVE,
		InputFrameRate   = {fps, 1},
		InputWidth       = src_w,
		InputHeight      = src_h,
		OutputFrameRate  = {fps, 1},
		OutputWidth      = dst_w,
		OutputHeight     = dst_h,
		Usage            = .PLAYBACK_NORMAL,
	}
	enumerator: ^d3d11.IVideoProcessorEnumerator
	if video->CreateVideoProcessorEnumerator(&content, &enumerator) < 0 || enumerator == nil {
		vctx->Release()
		video->Release()
		return false
	}
	processor: ^d3d11.IVideoProcessor
	if video->CreateVideoProcessor(enumerator, 0, &processor) < 0 || processor == nil {
		enumerator->Release()
		vctx->Release()
		video->Release()
		return false
	}

	tex_desc := d3d11.TEXTURE2D_DESC{
		Width      = dst_w,
		Height     = dst_h,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .NV12,
		SampleDesc = {Count = 1, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.RENDER_TARGET},
	}
	target: ^d3d11.ITexture2D
	if device->CreateTexture2D(&tex_desc, nil, &target) < 0 || target == nil {
		processor->Release()
		enumerator->Release()
		vctx->Release()
		video->Release()
		return false
	}

	out_desc := d3d11.VIDEO_PROCESSOR_OUTPUT_VIEW_DESC{
		ViewDimension = .TEXTURE2D,
	}
	output_view: ^d3d11.IVideoProcessorOutputView
	if video->CreateVideoProcessorOutputView(target, enumerator, &out_desc, &output_view) < 0 || output_view == nil {
		target->Release()
		processor->Release()
		enumerator->Release()
		vctx->Release()
		video->Release()
		return false
	}

	src_rect := d3d11.RECT{0, 0, i32(src_w), i32(src_h)}
	dst_rect := d3d11.RECT{0, 0, i32(dst_w), i32(dst_h)}
	src_cs := d3d11.VIDEO_PROCESSOR_COLOR_SPACE{}
	// BT.601 matrix and studio-range NV12 match the AVC/HEVC encoder stream tags.
	dst_cs := d3d11.VIDEO_PROCESSOR_COLOR_SPACE{.Nominal_Range}
	vctx->VideoProcessorSetStreamFrameFormat(processor, 0, .PROGRESSIVE)
	vctx->VideoProcessorSetStreamAutoProcessingMode(processor, 0, false)
	vctx->VideoProcessorSetStreamSourceRect(processor, 0, true, &src_rect)
	vctx->VideoProcessorSetStreamDestRect(processor, 0, true, &dst_rect)
	vctx->VideoProcessorSetOutputTargetRect(processor, true, &dst_rect)
	vctx->VideoProcessorSetStreamColorSpace(processor, 0, &src_cs)
	vctx->VideoProcessorSetOutputColorSpace(processor, &dst_cs)

	c.device = device
	c.ctx = ctx
	c.video = video
	c.vctx = vctx
	c.enumerator = enumerator
	c.processor = processor
	c.target = target
	c.output_view = output_view
	c.src_w = src_w
	c.src_h = src_h
	c.dst_w = dst_w
	c.dst_h = dst_h
	return true
}

gpu_nv12_convert :: proc(c: ^Gpu_Nv12_Converter, bgra_tex: ^d3d11.ITexture2D) -> ^d3d11.ITexture2D {
	if c == nil || c.processor == nil || bgra_tex == nil { return nil }
	in_desc := d3d11.VIDEO_PROCESSOR_INPUT_VIEW_DESC{
		ViewDimension = .TEXTURE2D,
	}
	in_view: ^d3d11.IVideoProcessorInputView
	if c.video->CreateVideoProcessorInputView(bgra_tex, c.enumerator, &in_desc, &in_view) < 0 || in_view == nil {
		return nil
	}
	defer in_view->Release()

	stream := d3d11.VIDEO_PROCESSOR_STREAM{
		Enable        = true,
		pInputSurface = in_view,
	}
	if c.vctx->VideoProcessorBlt(c.processor, c.output_view, 0, 1, &stream) < 0 {
		return nil
	}
	return c.target
}

gpu_nv12_destroy :: proc(c: ^Gpu_Nv12_Converter) {
	if c == nil { return }
	if c.output_view != nil { c.output_view->Release() }
	if c.target != nil { c.target->Release() }
	if c.processor != nil { c.processor->Release() }
	if c.enumerator != nil { c.enumerator->Release() }
	if c.vctx != nil { c.vctx->Release() }
	if c.video != nil { c.video->Release() }
	c^ = {}
}

Video_Encoder :: struct {
	handle:     FF_Codec_Handle,
	format:     Video_Format,
	backend:    string,
	hardware:   bool,
	gpu_input:  bool,
	src_w:      u32,
	src_h:      u32,
	out_w:      u32,
	out_h:      u32,
	nv12:       Gpu_Nv12_Converter,
}

compute_output_size :: proc(src_w, src_h, max_w, max_h: u32) -> (u32, u32) {
	if src_w == 0 || src_h == 0 { return 2, 2 }
	// 0x0 means native resolution (no downscale cap).
	if max_w == 0 || max_h == 0 {
		return max(src_w & ~u32(1), 2), max(src_h & ~u32(1), 2)
	}
	r1 := f64(max(max_w, max_h)) / f64(max(src_w, src_h))
	r2 := f64(min(max_w, max_h)) / f64(min(src_w, src_h))
	ratio := min(min(r1, r2), 1.0)
	ow := max((u32(f64(src_w) * ratio) & ~u32(1)), 2)
	oh := max((u32(f64(src_h) * ratio) & ~u32(1)), 2)
	return ow, oh
}

Encoder_Candidate :: struct {
	name:     string,
	format:   Video_Format,
	adapter:  i32,
	hardware: bool,
	use_gpu:  bool,
}

// AMD Ryzen 2000/3000 APUs (Raven Ridge 0x15DD / Picasso 0x15D8, VCN 1.0) share system RAM
// and can stall in the driver under 60fps HEVC AMF load; prefer H.264 AMF on Auto.
is_amd_vcn1_apu :: proc(g: Gpu_Adapter) -> bool {
	return g.vendor == 0x1002 && (g.device == 0x15D8 || g.device == 0x15DD)
}

prefer_h264_on_auto :: proc(gpus: []Gpu_Adapter, display_luid: i64) -> bool {
	for g in gpus {
		if g.vendor == 0x1414 { continue }
		if display_luid != 0 && g.luid == display_luid {
			return is_amd_vcn1_apu(g)
		}
	}
	for g in gpus {
		if g.vendor == 0x1414 { continue }
		return is_amd_vcn1_apu(g)
	}
	return false
}

build_encoder_candidates :: proc(stream: config.Stream_Config, gpus: []Gpu_Adapter, display_luid: i64, allocator := context.temp_allocator) -> [dynamic]Encoder_Candidate {
	out := make([dynamic]Encoder_Candidate, allocator)
	if stream.encoder != .Software {
		formats: [dynamic]Video_Format
		formats.allocator = context.temp_allocator
		switch stream.codec {
		case .Auto:
			if prefer_h264_on_auto(gpus, display_luid) {
				append(&formats, Video_Format.H264, Video_Format.Hevc)
			} else {
				append(&formats, Video_Format.Hevc, Video_Format.H264)
			}
		case .Hevc: append(&formats, Video_Format.Hevc)
		case .Avc:  append(&formats, Video_Format.H264)
		}
		for fmt_kind in formats {
			for g in gpus {
				if g.vendor == 0x1414 { continue } // Skip Microsoft Basic Render Driver (WARP)
				is_display := display_luid != 0 && g.luid == display_luid
				want_nvenc := (stream.encoder == .Auto || stream.encoder == .Nvenc) && g.vendor == 0x10DE
				want_amf   := (stream.encoder == .Auto || stream.encoder == .Amf)   && g.vendor == 0x1002
				want_qsv   := (stream.encoder == .Auto || stream.encoder == .Qsv)   && g.vendor == 0x8086
				if want_nvenc {
					name := fmt_kind == .Hevc ? "hevc_nvenc" : "h264_nvenc"
					if is_display { append(&out, Encoder_Candidate{name, fmt_kind, g.index, true, true}) }
					append(&out, Encoder_Candidate{name, fmt_kind, g.index, true, false})
				} else if want_amf {
					name := fmt_kind == .Hevc ? "hevc_amf" : "h264_amf"
					if is_display { append(&out, Encoder_Candidate{name, fmt_kind, g.index, true, true}) }
					append(&out, Encoder_Candidate{name, fmt_kind, g.index, true, false})
				} else if want_qsv {
					append(&out, Encoder_Candidate{fmt_kind == .Hevc ? "hevc_qsv" : "h264_qsv", fmt_kind, g.index, true, false})
				}
			}
		}
	}
	if stream.encoder == .Auto || stream.encoder == .Software {
		sw_fmt := stream.codec == .Hevc ? Video_Format.Hevc : Video_Format.H264
		append(&out, Encoder_Candidate{sw_fmt == .Hevc ? "libx265" : "libx264", sw_fmt, 0, false, false})
	}
	return out
}

video_encoder_open :: proc(
	src_w, src_h: u32,
	stream: config.Stream_Config,
	device: ^d3d11.IDevice = nil,
	ctx: ^d3d11.IDeviceContext = nil,
	allocator := context.allocator,
) -> (enc: Video_Encoder, ok: bool) {
	if !ffmpeg_wait_ready() { return {}, false }
	out_w, out_h := compute_output_size(src_w, src_h, stream.width, stream.height)
	gpus := enumerate_gpus(context.temp_allocator)
	disp_luid := device != nil ? i64(ps_ff_device_luid(device)) : 0
	cands := build_encoder_candidates(stream, gpus[:], disp_luid, context.temp_allocator)

	threads := stream.software_encode_threads == 0 ? c.int(0) : c.int(stream.software_encode_threads)
	bitrate := c.int(stream.bitrate_kbps) * 1000
	err_buf: [512]u8
	enc_opts := FF_Encoder_Opts{
		nvenc_preset    = c.int(clamp(stream.nvenc_preset, 0, 6)),
		nvenc_rc        = c.int(clamp(stream.nvenc_rc, 0, 1)),
		nvenc_aq        = c.int(stream.nvenc_aq ? 1 : 0),
		nvenc_multipass = c.int(clamp(stream.nvenc_multipass, 0, 2)),
		amf_quality     = c.int(clamp(stream.amf_quality, 0, 2)),
		amf_rc          = c.int(clamp(stream.amf_rc, 0, 2)),
		amf_preanalysis = c.int(stream.amf_preanalysis ? 1 : 0),
		qsv_preset      = c.int(clamp(stream.qsv_preset, 0, 3)),
		qsv_lookahead   = c.int(stream.qsv_lookahead ? 1 : 0),
		sw_preset       = c.int(clamp(stream.sw_preset, 0, 4)),
	}

	for cand in cands {
		name_c := strings.clone_to_cstring(cand.name, context.temp_allocator)
		dev_arg := cand.use_gpu ? device : nil
		h := ps_ff_encoder_ex(name_c, c.int(out_w), c.int(out_h), c.int(stream.fps), bitrate, threads, &enc_opts, dev_arg, c.int(cand.adapter), &err_buf[0], c.int(len(err_buf)))
		if h != nil {
			if cand.use_gpu && !gpu_nv12_init(&enc.nv12, device, ctx, src_w, src_h, out_w, out_h, stream.fps) {
				ps_ff_close(h)
				continue
			}
			enc.handle = h
			enc.format = cand.format
			enc.backend = strings.clone(cand.name, allocator)
			enc.hardware = cand.hardware
			enc.gpu_input = cand.use_gpu
			enc.src_w = src_w
			enc.src_h = src_h
			enc.out_w = out_w
			enc.out_h = out_h
			return enc, true
		}
	}
	return {}, false
}

video_encoder_close :: proc(enc: ^Video_Encoder, allocator := context.allocator) {
	if enc == nil { return }
	gpu_nv12_destroy(&enc.nv12)
	if enc.handle != nil {
		ps_ff_close(enc.handle)
		enc.handle = nil
	}
	delete(enc.backend, allocator)
	enc^ = {}
}

video_encoder_encode_cpu :: proc(enc: ^Video_Encoder, bgra: []u8, stride: i32, micros: i64, keyframe: bool, out_packets: ^[dynamic]Encoded_Packet, allocator := context.allocator) -> bool {
	if enc == nil || enc.handle == nil || enc.gpu_input { return false }
	err_buf: [512]u8
	if ps_ff_encode(enc.handle, raw_data(bgra), c.int(stride), nil, c.int64_t(micros), keyframe ? 1 : 0, &err_buf[0], c.int(len(err_buf))) < 0 {
		return false
	}
	return drain_encoder_packets(enc, out_packets, allocator)
}

video_encoder_encode_gpu :: proc(enc: ^Video_Encoder, bgra_tex: ^d3d11.ITexture2D, micros: i64, keyframe: bool, out_packets: ^[dynamic]Encoded_Packet, allocator := context.allocator) -> bool {
	if enc == nil || enc.handle == nil || !enc.gpu_input { return false }
	nv12_tex := gpu_nv12_convert(&enc.nv12, bgra_tex)
	if nv12_tex == nil { return false }
	err_buf: [512]u8
	if ps_ff_encode(enc.handle, nil, 0, nv12_tex, c.int64_t(micros), keyframe ? 1 : 0, &err_buf[0], c.int(len(err_buf))) < 0 {
		return false
	}
	return drain_encoder_packets(enc, out_packets, allocator)
}

@(private)
drain_encoder_packets :: proc(enc: ^Video_Encoder, out_packets: ^[dynamic]Encoded_Packet, allocator := context.allocator) -> bool {
	err_buf: [512]u8
	for {
		ptr: [^]u8
		sz: c.int
		pts: c.int64_t
		kf: c.int
		r := ps_ff_packet(enc.handle, &ptr, &sz, &pts, &kf, &err_buf[0], c.int(len(err_buf)))
		if r == 0 { break }
		if r < 0 { return false }
		if sz > 0 && ptr != nil {
			buf := make([]u8, int(sz), allocator)
			copy(buf, ptr[:sz])
			append(out_packets, Encoded_Packet{
				data     = buf,
				micros   = i64(pts),
				keyframe = kf != 0,
			})
		}
	}
	return true
}

Decoded_Frame :: struct {
	width:    u32,
	height:   u32,
	hardware: bool,
	lease:    FF_Display_Lease, // non-nil for zero-copy GPU output
	rgba:     []u8,             // non-empty for CPU fallback output
}

decoded_frame_release :: proc(f: ^Decoded_Frame, allocator := context.allocator) {
	if f == nil { return }
	if f.lease != nil {
		ps_ff_display_release(f.lease)
		f.lease = nil
	}
	delete(f.rgba, allocator)
	f^ = {}
}

Video_Decoder :: struct {
	handle:   FF_Codec_Handle,
	format:   Video_Format,
	hardware: bool,
	gpu_zero_copy: bool,
}

video_decoder_open :: proc(format: Video_Format, threads: int, display_device: ^d3d11.IDevice = nil, allow_hw := true) -> (dec: Video_Decoder, ok: bool) {
	if !ffmpeg_wait_ready() { return {}, false }
	hevc_flag := c.int(format == .Hevc ? 1 : 0)
	t_arg := c.int(max(threads, 0))
	err_buf: [512]u8

	if allow_hw {
		if display_device != nil {
			h := ps_ff_decoder(hevc_flag, t_arg, 1, 0, display_device, &err_buf[0], c.int(len(err_buf)))
			if h != nil {
				if ps_ff_codec_device_luid(h) == ps_ff_device_luid(display_device) {
					return Video_Decoder{h, format, true, true}, true
				}
				ps_ff_close(h)
			}
		}

		// Hardware decode on non-WARP adapters -> CPU download path if display device rejected.
		if gpus := enumerate_gpus(context.temp_allocator); len(gpus) > 0 {
			for g in gpus {
				if g.vendor == 0x1414 { continue }
				h := ps_ff_decoder(hevc_flag, t_arg, 1, c.int(g.index), nil, &err_buf[0], c.int(len(err_buf)))
				if h != nil {
					return Video_Decoder{h, format, true, false}, true
				}
			}
		}
	}

	// Multithreaded CPU software decoder fallback.
	h := ps_ff_decoder(hevc_flag, t_arg, 0, 0, nil, &err_buf[0], c.int(len(err_buf)))
	if h == nil { return {}, false }
	return Video_Decoder{h, format, false, false}, true
}

video_decoder_close :: proc(dec: ^Video_Decoder) {
	if dec == nil { return }
	if dec.handle != nil {
		ps_ff_close(dec.handle)
		dec.handle = nil
	}
	dec^ = {}
}

video_decoder_decode :: proc(dec: ^Video_Decoder, pkt: []u8, allocator := context.allocator) -> (frame: Decoded_Frame, has_frame: bool, ok: bool) {
	if dec == nil || dec.handle == nil || len(pkt) == 0 {
		return {}, false, false
	}
	err_buf: [512]u8
	if ps_ff_decode(dec.handle, raw_data(pkt), c.int(len(pkt)), &err_buf[0], c.int(len(err_buf))) < 0 {
		return {}, false, false
	}
	w, h, hw: c.int
	lease: FF_Display_Lease
	gpu_out := c.int(dec.gpu_zero_copy ? 1 : 0)
	r := ps_ff_frame(dec.handle, &w, &h, &hw, gpu_out, &lease, &err_buf[0], c.int(len(err_buf)))
	if r <= 0 || r == 2 {
		return {}, false, r >= 0
	}
	if r == 1 && lease != nil {
		return Decoded_Frame{
			width    = u32(w),
			height   = u32(h),
			hardware = hw != 0,
			lease    = lease,
		}, true, true
	}
	// Software or CPU download path -> RGBA slice.
	need := int(w) * int(h) * 4
	rgba := make([]u8, need, allocator)
	if ps_ff_rgba(dec.handle, raw_data(rgba), c.int(need), &err_buf[0], c.int(len(err_buf))) != 1 {
		delete(rgba, allocator)
		return {}, false, false
	}
	return Decoded_Frame{
		width    = u32(w),
		height   = u32(h),
		hardware = hw != 0,
		rgba     = rgba,
	}, true, true
}
