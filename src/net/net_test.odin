package psnet

import "base:runtime"
import "core:c"
import "core:crypto/ed25519"
import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import win "core:sys/windows"

@(test)
test_signaling_invites_and_headers :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	c1, ok1 := canonical_room("  Grupo   LoL  ")
	defer delete(c1)
	testing.expect(t, ok1, "canonical room valid")
	testing.expect_value(t, c1, "grupo lol")

	_, bad := canonical_room("a!")
	testing.expect(t, !bad, "invalid room chars must fail")

	testing.expect(t, validate_signaling_server("wss://signal.example.workers.dev/"), "wss root ok")
	testing.expect(t, validate_signaling_server("ws://127.0.0.1:8787/"), "ws loopback ok")
	testing.expect(t, !validate_signaling_server("ws://example.com/"), "non-loopback ws rejected")

	inv, ok2 := invite_named("wss://signal.example.workers.dev/", "Grupo")
	defer destroy_invite(&inv)
	testing.expect(t, ok2, "invite_named ok")

	rid, rok := invite_room_id(inv)
	defer delete(rid)
	testing.expect(t, rok, "invite_room_id ok")
	testing.expect_value(t, len(rid), 64)

	link, lok := invite_encode(inv)
	defer delete(link)
	testing.expect(t, lok, "invite_encode ok")
	testing.expect(t, strings.has_prefix(link, "p2pshare://room/"), "prefix ok")

	parsed, pok := invite_parse(link)
	defer destroy_invite(&parsed)
	testing.expect(t, pok, "invite_parse roundtrip ok")
	testing.expect_value(t, parsed.room, "grupo")
	testing.expect_value(t, parsed.version, u8(7))

	// Ed25519 proof signature check matching Cloudflare Worker v3.
	priv: ed25519.Private_Key
	testing.expect(t, ed25519.private_key_generate(&priv), "key gen ok")
	defer ed25519.private_key_clear(&priv)
	pub_bytes: [32]u8
	ed25519.private_key_public_bytes(&priv, pub_bytes[:])
	hex_digits := "0123456789abcdef"
	pid_buf: [64]u8
	for b, i in pub_bytes {
		pid_buf[i * 2 + 0] = hex_digits[b >> 4]
		pid_buf[i * 2 + 1] = hex_digits[b & 0x0f]
	}
	peer_id := string(pid_buf[:])

	sess := [16]u8{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16}
	url, hdrs, hok := build_signaling_connect(inv, &priv, peer_id, sess, 1700000000)
	defer delete(url)
	defer destroy_http_headers(hdrs)
	testing.expect(t, hok, "build_signaling_connect ok")
	testing.expect(t, strings.contains(url, "/v3/rooms/"), "v3 room path")

	sig_b64 := ""
	sess_b64 := ""
	for h in hdrs {
		if h.name == "x-p2p-signature" { sig_b64 = h.value }
		if h.name == "x-p2p-session"   { sess_b64 = h.value }
	}
	sig_raw, derr := base64.decode(sig_b64, base64.DEC_URL_TABLE, context.temp_allocator, {.No_Padding})
	testing.expect(t, derr == nil && len(sig_raw) == 64, "sig b64 decode ok")

	proof := fmt.tprintf("P2PShare signaling v3\n%s\n%s\n%s\n%d", rid, peer_id, sess_b64, 1700000000)
	pub: ed25519.Public_Key
	testing.expect(t, ed25519.public_key_set_bytes(&pub, pub_bytes[:]), "pub decode")
	testing.expect(t, ed25519.verify(&pub, transmute([]u8)proof, sig_raw), "worker proof signature valid")
}

@(test)
test_control_framing_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	w := encode_watch(true)
	defer delete(w)
	wm, wok := decode_control_message(w)
	defer destroy_control_message(&wm)
	testing.expect(t, wok && wm.kind == .Watch && wm.watching, "watch true roundtrip")

	si, siok := encode_stream_info(Stream_Info{codec = "h264", bitrate_kbps = 8000})
	defer delete(si)
	testing.expect(t, siok, "encode stream_info ok")
	sim, simok := decode_control_message(si)
	defer destroy_control_message(&sim)
	testing.expect(t, simok && sim.kind == .Stream_Info, "decode stream_info ok")
	testing.expect_value(t, sim.stream_info.codec, "h264")
	testing.expect_value(t, sim.stream_info.bitrate_kbps, u32(8000))

	vl, vlok := encode_viewer_list({"peer_a", "peer_b"})
	defer delete(vl)
	testing.expect(t, vlok, "encode viewer_list ok")
	vlm, vlmok := decode_control_message(vl)
	defer destroy_control_message(&vlm)
	testing.expect(t, vlmok && vlm.kind == .Viewer_List && len(vlm.viewers) == 2, "decode viewer_list ok")

	avatar := []u8{0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4}
	ad, adok := encode_avatar_data(avatar)
	defer delete(ad)
	testing.expect(t, adok, "encode avatar_data ok")
	adm, admok := decode_control_message(ad)
	defer destroy_control_message(&adm)
	testing.expect(t, admok && adm.kind == .Avatar_Data && len(adm.bytes) == len(avatar) && len(adm.hash) == 64, "decode avatar_data ok")
}

Loopback_Side :: struct {
	mu:            sync.Mutex,
	pc:            c.int,
	other_pc:      c.int,
	dc:            c.int,
	dc_open:       bool,
	got_watch:     bool,
	got_info_kbps: u32,
}

@(private)
lb_on_desc :: proc "c" (pc: c.int, sdp: cstring, kind: cstring, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Loopback_Side)(ptr)
	if side == nil || sdp == nil || kind == nil { return }
	sync.mutex_lock(&side.mu)
	other := side.other_pc
	sync.mutex_unlock(&side.mu)
	if other > 0 {
		_ = rtcSetRemoteDescription(other, sdp, kind)
		if string(kind) == "offer" {
			_ = rtcSetLocalDescription(other, "answer")
		}
	}
}

@(private)
lb_on_cand :: proc "c" (pc: c.int, cand: cstring, mid: cstring, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Loopback_Side)(ptr)
	if side == nil || cand == nil { return }
	sync.mutex_lock(&side.mu)
	other := side.other_pc
	sync.mutex_unlock(&side.mu)
	if other > 0 {
		_ = rtcAddRemoteCandidate(other, cand, mid)
	}
}

@(private)
lb_on_open :: proc "c" (dc: c.int, ptr: rawptr) {
	context = runtime.default_context()
	_ = dc
	side := (^Loopback_Side)(ptr)
	if side == nil { return }
	sync.mutex_lock(&side.mu)
	side.dc_open = true
	sync.mutex_unlock(&side.mu)
}

@(private)
lb_on_msg :: proc "c" (dc: c.int, data: rawptr, size: c.int, ptr: rawptr) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	_ = dc
	side := (^Loopback_Side)(ptr)
	if side == nil || data == nil || size <= 0 { return }
	msg, ok := decode_control_message(([^]u8)(data)[:size], context.temp_allocator)
	if !ok { return }

	sync.mutex_lock(&side.mu)
	if msg.kind == .Watch && msg.watching {
		side.got_watch = true
	} else if msg.kind == .Stream_Info {
		side.got_info_kbps = msg.stream_info.bitrate_kbps
	}
	sync.mutex_unlock(&side.mu)
}

@(private)
lb_on_dc :: proc "c" (pc: c.int, dc: c.int, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Loopback_Side)(ptr)
	if side == nil { return }
	rtcSetUserPointer(dc, side)
	_ = rtcSetOpenCallback(dc, lb_on_open)
	_ = rtcSetMessageCallback(dc, lb_on_msg)
	sync.mutex_lock(&side.mu)
	side.dc = dc
	if rtcIsOpen(dc) {
		side.dc_open = true
	}
	sync.mutex_unlock(&side.mu)
}

@(test)
test_libdatachannel_loopback_datachannel_and_tracks :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, rtc_runtime_init(.Warning), "rtcPreload ok")
	defer rtc_runtime_shutdown()

	a := new(Loopback_Side)
	b := new(Loopback_Side)
	defer free(a)
	defer free(b)

	cfg := Rtc_Configuration{
		disableAutoNegotiation = true,
	}
	a.pc = rtcCreatePeerConnection(&cfg)
	b.pc = rtcCreatePeerConnection(&cfg)
	testing.expect(t, a.pc > 0 && b.pc > 0, "create both PeerConnections")
	a.other_pc = b.pc
	b.other_pc = a.pc

	rtcSetUserPointer(a.pc, a)
	rtcSetUserPointer(b.pc, b)
	_ = rtcSetLocalDescriptionCallback(a.pc, lb_on_desc)
	_ = rtcSetLocalDescriptionCallback(b.pc, lb_on_desc)
	_ = rtcSetLocalCandidateCallback(a.pc, lb_on_cand)
	_ = rtcSetLocalCandidateCallback(b.pc, lb_on_cand)
	_ = rtcSetDataChannelCallback(b.pc, lb_on_dc)

	v_init := Rtc_Track_Init{direction = .SendRecv, codec = .H264, payloadType = 127, ssrc = 1, mid = "video"}
	a_init := Rtc_Track_Init{direction = .SendRecv, codec = .Opus, payloadType = 111, ssrc = 2, mid = "audio"}
	tr_v := rtcAddTrackEx(a.pc, &v_init)
	tr_a := rtcAddTrackEx(a.pc, &a_init)
	testing.expect(t, tr_v > 0 && tr_a > 0, "video + audio tracks created")

	a.dc = rtcCreateDataChannel(a.pc, CONTROL_CHANNEL_LABEL)
	testing.expect(t, a.dc > 0, "datachannel created")
	rtcSetUserPointer(a.dc, a)
	_ = rtcSetOpenCallback(a.dc, lb_on_open)
	_ = rtcSetMessageCallback(a.dc, lb_on_msg)

	testing.expect_value(t, rtcSetLocalDescription(a.pc, "offer"), RTC_ERR_SUCCESS)

	opened := false
	for i := 0; i < 100; i += 1 {
		sync.mutex_lock(&a.mu)
		ao := a.dc_open
		sync.mutex_unlock(&a.mu)
		sync.mutex_lock(&b.mu)
		bo := b.dc_open
		sync.mutex_unlock(&b.mu)
		if ao && bo {
			opened = true
			break
		}
		time.sleep(20 * time.Millisecond)
	}
	testing.expect(t, opened, "loopback DataChannel should open")

	watch_pkt := encode_watch(true, context.temp_allocator)
	info_pkt, _ := encode_stream_info(Stream_Info{codec = "h264", bitrate_kbps = 8000}, context.temp_allocator)
	_ = rtcSendMessage(a.dc, raw_data(watch_pkt), c.int(len(watch_pkt)))
	_ = rtcSendMessage(a.dc, raw_data(info_pkt), c.int(len(info_pkt)))

	received := false
	for i := 0; i < 100; i += 1 {
		sync.mutex_lock(&b.mu)
		gw := b.got_watch
		gk := b.got_info_kbps
		sync.mutex_unlock(&b.mu)
		if gw && gk == 8000 {
			received = true
			break
		}
		time.sleep(20 * time.Millisecond)
	}
	testing.expect(t, received, "peer B should receive watch + stream_info over DataChannel")

	sync.mutex_lock(&a.mu)
	a.other_pc = 0
	sync.mutex_unlock(&a.mu)
	sync.mutex_lock(&b.mu)
	b.other_pc = 0
	sync.mutex_unlock(&b.mu)

	_ = rtcClosePeerConnection(a.pc)
	_ = rtcClosePeerConnection(b.pc)
	_ = rtcDeletePeerConnection(a.pc)
	_ = rtcDeletePeerConnection(b.pc)
}

@(test)
test_video_rtp_rtx_unwrap_and_sdp_parse :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	rx: Video_Rtp_Receiver
	video_rtp_receiver_init(&rx, 1)
	defer video_rtp_receiver_destroy(&rx)
	video_rtp_receiver_set_pts(&rx, {102}, {127, 108})
	video_rtp_parse_rtx_from_sdp(&rx, VIDEO_TRACK_SDP)
	testing.expect_value(t, rx.rtx_count, 3)

	// Build a >=3-packet H.264 IDR frame, deliver packet 0 and 2..N, then repair packet 1 via RTX PT 121.
	h264_kf := make([dynamic]u8, context.temp_allocator)
	append(&h264_kf, 0, 0, 0, 1, 0x65, 0x88, 0x84, 0x21)
	for i := 0; i < 600; i += 1 {
		append(&h264_kf, u8((i * 13 + 7) & 0xFF))
	}
	seq := u16(10)
	pkts := video_rtp_packetize_annex_b(h264_kf[:], .H264, 127, &seq, 9000, 77, 200)
	defer {
		for p in pkts { delete(p) }
		delete(pkts)
	}
	testing.expect(t, len(pkts) >= 3, "frame should split into >=3 RTP packets")

	// Wrap pkts[1] into an RTX packet (PT 121, SSRC 88, 2-byte OSN = original seq 11).
	rtx_pkt := make([dynamic]u8, context.temp_allocator)
	append(&rtx_pkt, pkts[1][0], (pkts[1][1] & 0x80) | 121, 0x00, 0x01)
	append(&rtx_pkt, ..pkts[1][4:8])
	append(&rtx_pkt, 0, 0, 0, 88)
	append(&rtx_pkt, pkts[1][2], pkts[1][3]) // OSN
	append(&rtx_pkt, ..pkts[1][12:])

	frames := make([dynamic]Assembled_Video_Frame, context.temp_allocator)
	nack_buf: [80]u8
	now := time.tick_now()
	_, _ = video_rtp_push_packet(&rx, pkts[0], now, &frames, nack_buf[:])
	for i := 2; i < len(pkts); i += 1 {
		_, _ = video_rtp_push_packet(&rx, pkts[i], now, &frames, nack_buf[:])
	}
	testing.expect_value(t, len(frames), 0)
	_, _ = video_rtp_push_packet(&rx, rtx_pkt[:], now, &frames, nack_buf[:])
	testing.expect_value(t, len(frames), 1)
	if len(frames) == 1 {
		testing.expect(t, frames[0].keyframe, "reassembled RTX-repaired frame should be keyframe")
		testing.expect_value(t, len(frames[0].data), len(h264_kf))
		destroy_assembled_video_frame(&frames[0])
	}
}

Rtp_Loopback_Side :: struct {
	mu:          sync.Mutex,
	pc:          c.int,
	other_pc:    c.int,
	v_tr:        c.int,
	a_tr:        c.int,
	v_open:      bool,
	a_open:      bool,
	got_video:   [dynamic]u8,
	got_audio:   [dynamic]u8,
}

@(private)
rtp_on_desc :: proc "c" (pc: c.int, sdp: cstring, kind: cstring, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Rtp_Loopback_Side)(ptr)
	if side == nil || sdp == nil || kind == nil { return }
	sync.mutex_lock(&side.mu)
	other := side.other_pc
	sync.mutex_unlock(&side.mu)
	if other > 0 {
		_ = rtcSetRemoteDescription(other, sdp, kind)
		if string(kind) == "offer" {
			_ = rtcSetLocalDescription(other, "answer")
		}
	}
}

@(private)
rtp_on_cand :: proc "c" (pc: c.int, cand: cstring, mid: cstring, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Rtp_Loopback_Side)(ptr)
	if side == nil || cand == nil { return }
	sync.mutex_lock(&side.mu)
	other := side.other_pc
	sync.mutex_unlock(&side.mu)
	if other > 0 {
		_ = rtcAddRemoteCandidate(other, cand, mid)
	}
}

@(private)
rtp_on_track_open :: proc "c" (tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	side := (^Rtp_Loopback_Side)(ptr)
	if side == nil { return }
	sync.mutex_lock(&side.mu)
	if tr == side.v_tr { side.v_open = true }
	if tr == side.a_tr { side.a_open = true }
	sync.mutex_unlock(&side.mu)
}

@(private)
rtp_on_frame :: proc "c" (tr: c.int, data: rawptr, size: c.int, info: ^Rtc_Frame_Info, ptr: rawptr) {
	context = runtime.default_context()
	_ = info
	side := (^Rtp_Loopback_Side)(ptr)
	if side == nil || data == nil || size <= 0 { return }
	bytes := ([^]u8)(data)[:size]
	sync.mutex_lock(&side.mu)
	if tr == side.v_tr {
		clear(&side.got_video)
		append(&side.got_video, ..bytes)
	} else if tr == side.a_tr {
		clear(&side.got_audio)
		append(&side.got_audio, ..bytes)
	}
	sync.mutex_unlock(&side.mu)
}

@(private)
rtp_on_track :: proc "c" (pc: c.int, tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	_ = pc
	side := (^Rtp_Loopback_Side)(ptr)
	if side == nil { return }
	mid_buf: [64]u8
	if rtcGetTrackMid(tr, &mid_buf[0], 64) < 0 { return }
	mid := string(cstring(&mid_buf[0]))

	rtcSetUserPointer(tr, side)
	_ = rtcSetOpenCallback(tr, rtp_on_track_open)
	if mid == "video" {
		sync.mutex_lock(&side.mu)
		side.v_tr = tr
		if rtcIsOpen(tr) { side.v_open = true }
		sync.mutex_unlock(&side.mu)
		_ = rtcSetH264Depacketizer(tr, .Long_Start_Sequence)
		_ = rtcChainRtcpReceivingSession(tr)
		_ = rtcSetFrameCallback(tr, rtp_on_frame)
	} else if mid == "audio" {
		sync.mutex_lock(&side.mu)
		side.a_tr = tr
		if rtcIsOpen(tr) { side.a_open = true }
		sync.mutex_unlock(&side.mu)
		_ = rtcSetOpusDepacketizer(tr)
		_ = rtcChainRtcpReceivingSession(tr)
		_ = rtcSetFrameCallback(tr, rtp_on_frame)
	}
}

@(test)
test_libdatachannel_loopback_video_and_audio_rtp :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, rtc_runtime_init(.Warning), "rtcPreload ok")
	defer rtc_runtime_shutdown()

	a := new(Rtp_Loopback_Side)
	b := new(Rtp_Loopback_Side)
	a.got_video = make([dynamic]u8)
	a.got_audio = make([dynamic]u8)
	b.got_video = make([dynamic]u8)
	b.got_audio = make([dynamic]u8)
	defer {
		delete(a.got_video); delete(a.got_audio); free(a)
		delete(b.got_video); delete(b.got_audio); free(b)
	}

	cfg := Rtc_Configuration{disableAutoNegotiation = true}
	a.pc = rtcCreatePeerConnection(&cfg)
	b.pc = rtcCreatePeerConnection(&cfg)
	a.other_pc = b.pc
	b.other_pc = a.pc

	rtcSetUserPointer(a.pc, a)
	rtcSetUserPointer(b.pc, b)
	_ = rtcSetLocalDescriptionCallback(a.pc, rtp_on_desc)
	_ = rtcSetLocalDescriptionCallback(b.pc, rtp_on_desc)
	_ = rtcSetLocalCandidateCallback(a.pc, rtp_on_cand)
	_ = rtcSetLocalCandidateCallback(b.pc, rtp_on_cand)
	_ = rtcSetTrackCallback(b.pc, rtp_on_track)

	v_init := Rtc_Track_Init{direction = .SendRecv, codec = .H264, payloadType = 127, ssrc = 1, mid = "video"}
	a_init := Rtc_Track_Init{direction = .SendRecv, codec = .Opus, payloadType = 111, ssrc = 2, mid = "audio"}
	a.v_tr = rtcAddTrackEx(a.pc, &v_init)
	a.a_tr = rtcAddTrackEx(a.pc, &a_init)

	rtcSetUserPointer(a.v_tr, a)
	_ = rtcSetOpenCallback(a.v_tr, rtp_on_track_open)
	vp := Rtc_Packetizer_Init{ssrc = 1, cname = "a-vid", payloadType = 127, clockRate = 90000, nalSeparator = .Start_Sequence}
	_ = rtcSetH264Packetizer(a.v_tr, &vp)
	_ = rtcChainRtcpSrReporter(a.v_tr)
	_ = rtcChainRtcpNackResponder(a.v_tr, 64)

	rtcSetUserPointer(a.a_tr, a)
	_ = rtcSetOpenCallback(a.a_tr, rtp_on_track_open)
	ap := Rtc_Packetizer_Init{ssrc = 2, cname = "a-aud", payloadType = 111, clockRate = 48000}
	_ = rtcSetOpusPacketizer(a.a_tr, &ap)
	_ = rtcChainRtcpSrReporter(a.a_tr)

	testing.expect_value(t, rtcSetLocalDescription(a.pc, "offer"), RTC_ERR_SUCCESS)

	ready := false
	for i := 0; i < 100; i += 1 {
		sync.mutex_lock(&a.mu)
		ao := a.v_open && a.a_open
		sync.mutex_unlock(&a.mu)
		sync.mutex_lock(&b.mu)
		bo := b.v_open && b.a_open
		sync.mutex_unlock(&b.mu)
		if ao && bo {
			ready = true
			break
		}
		time.sleep(20 * time.Millisecond)
	}
	testing.expect(t, ready, "both video and audio RTP tracks should open")

	// Annex-B H.264 SPS + IDR frame and Opus frame.
	h264_nal := []u8{0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21, 0xAA, 0xBB, 0xCC, 0xDD}
	opus_pkt := []u8{0xF8, 0xFF, 0xFE, 0x11, 0x22, 0x33}
	_ = rtcSetTrackRtpTimestamp(a.v_tr, 9000)
	_ = rtcSendMessage(a.v_tr, raw_data(h264_nal), c.int(len(h264_nal)))
	_ = rtcSetTrackRtpTimestamp(a.a_tr, 480)
	_ = rtcSendMessage(a.a_tr, raw_data(opus_pkt), c.int(len(opus_pkt)))

	got := false
	for i := 0; i < 100; i += 1 {
		sync.mutex_lock(&b.mu)
		gv := len(b.got_video) >= len(h264_nal)
		ga := len(b.got_audio) == len(opus_pkt)
		sync.mutex_unlock(&b.mu)
		if gv && ga {
			got = true
			break
		}
		time.sleep(20 * time.Millisecond)
	}
	testing.expect(t, got, "peer B should receive reassembled H264 video frame and Opus audio packet")

	sync.mutex_lock(&a.mu); a.other_pc = 0; sync.mutex_unlock(&a.mu)
	sync.mutex_lock(&b.mu); b.other_pc = 0; sync.mutex_unlock(&b.mu)
	_ = rtcClosePeerConnection(a.pc)
	_ = rtcClosePeerConnection(b.pc)
	_ = rtcDeletePeerConnection(a.pc)
	_ = rtcDeletePeerConnection(b.pc)
}

@(test)
test_video_rtp_hevc_reorder_and_fragment_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Build Annex-B HEVC frame: VPS(32), SPS(33), PPS(34), and ~5KB IDR_W_RADL(19).
	expected := make([dynamic]u8, context.temp_allocator)
	append(&expected, 0, 0, 0, 1, 0x40, 0x01, 0x0C, 0x01, 0xFF) // VPS
	append(&expected, 0, 0, 0, 1, 0x42, 0x01, 0x01, 0x60, 0x00) // SPS
	append(&expected, 0, 0, 0, 1, 0x44, 0x01, 0xC0, 0xF1, 0x80) // PPS
	append(&expected, 0, 0, 0, 1, 0x26, 0x01)                   // IDR_W_RADL header
	for i := 0; i < 5000; i += 1 {
		append(&expected, u8((i * 37 + 13) & 0xFF))
	}

	seq := u16(65533) // Exercise 16-bit sequence number wraparound!
	pkts := video_rtp_packetize_annex_b(expected[:], .Hevc, 102, &seq, 9000, 1, RTP_MAX_PAYLOAD_SIZE)
	defer {
		for p in pkts { delete(p) }
		delete(pkts)
	}
	testing.expect(t, len(pkts) >= 6, "5KB HEVC IDR must split into multiple RTP packets")

	// Reorder packets inside the frame and even across wraparound.
	if len(pkts) >= 6 {
		pkts[1], pkts[2] = pkts[2], pkts[1]
		pkts[4], pkts[5] = pkts[5], pkts[4]
	}

	rx: Video_Rtp_Receiver
	video_rtp_receiver_init(&rx, 1)
	defer video_rtp_receiver_destroy(&rx)
	video_rtp_receiver_set_pts(&rx, []u8{102}, []u8{127})

	frames := make([dynamic]Assembled_Video_Frame, context.temp_allocator)
	nack_buf: [80]u8
	now := time.tick_now()
	for p in pkts {
		_, _ = video_rtp_push_packet(&rx, p, now, &frames, nack_buf[:])
	}

	testing.expect_value(t, len(frames), 1)
	if len(frames) == 1 {
		defer destroy_assembled_video_frame(&frames[0])
		testing.expect_value(t, frames[0].codec, Video_Rtp_Codec.Hevc)
		testing.expect(t, frames[0].keyframe, "assembled HEVC IDR detected as keyframe")
		testing.expect_value(t, frames[0].rtp_ts, u32(9000))
		testing.expect_value(t, len(frames[0].data), len(expected))
		same := len(frames[0].data) == len(expected)
		if same {
			for b, idx in expected {
				if frames[0].data[idx] != b {
					same = false
					break
				}
			}
		}
		testing.expect(t, same, "reordered HEVC Annex-B roundtrip matches byte-for-byte")
	}
}

@(test)
test_video_rtp_gap_timeout_drops_corrupt_and_resyncs :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Frame 1: multi-packet IDR keyframe
	f1 := make([dynamic]u8, context.temp_allocator)
	append(&f1, 0, 0, 0, 1, 0x26, 0x01)
	for i := 0; i < 4000; i += 1 { append(&f1, u8(i & 0xFF)) }

	// Frame 2: single P-frame (TRAIL_R, nal_type 1 -> 0x02, 0x01)
	f2 := []u8{0, 0, 0, 1, 0x02, 0x01, 0xAA, 0xBB, 0xCC, 0xDD}

	// Frame 3: second IDR keyframe
	f3 := []u8{0, 0, 0, 1, 0x26, 0x01, 0x11, 0x22, 0x33, 0x44, 0x55}

	seq := u16(100)
	pkts1 := video_rtp_packetize_annex_b(f1[:], .Hevc, 102, &seq, 3000, 1)
	pkts2 := video_rtp_packetize_annex_b(f2, .Hevc, 102, &seq, 6000, 1)
	pkts3 := video_rtp_packetize_annex_b(f3, .Hevc, 102, &seq, 9000, 1)
	defer {
		for p in pkts1 { delete(p) }; delete(pkts1)
		for p in pkts2 { delete(p) }; delete(pkts2)
		for p in pkts3 { delete(p) }; delete(pkts3)
	}
	testing.expect(t, len(pkts1) >= 4, "f1 split into >= 4 packets")

	rx: Video_Rtp_Receiver
	video_rtp_receiver_init(&rx, 1)
	defer video_rtp_receiver_destroy(&rx)
	video_rtp_receiver_set_pts(&rx, []u8{102}, []u8{127})

	frames := make([dynamic]Assembled_Video_Frame, context.temp_allocator)
	nack_buf: [80]u8
	t0 := time.Tick{_nsec = 1_000_000_000}

	got_nack := false
	for p, idx in pkts1 {
		if idx == 1 { continue } // Drop packet 101 permanently!
		nl, _ := video_rtp_push_packet(&rx, p, t0, &frames, nack_buf[:])
		if nl > 0 {
			got_nack = true
			testing.expect_value(t, nack_buf[1], u8(205))
			pid := (u16(nack_buf[12]) << 8) | u16(nack_buf[13])
			testing.expect_value(t, pid, u16(101))
		}
	}
	testing.expect(t, got_nack, "loss gap must immediately emit RFC 4585 NACK for lost seq")
	testing.expect_value(t, len(frames), 0)

	// Push frame 2 & frame 3 while still blocked on missing packet 101.
	for p in pkts2 { _, _ = video_rtp_push_packet(&rx, p, t0, &frames, nack_buf[:]) }
	for p in pkts3 { _, _ = video_rtp_push_packet(&rx, p, t0, &frames, nack_buf[:]) }
	testing.expect_value(t, len(frames), 0)

	// Advance clock past 350ms reorder timeout -> corrupt frame 1 dropped, frame 2 (discontinuous) and frame 3 (contiguous keyframe) emitted.
	t_timeout := time.Tick{_nsec = t0._nsec + i64(400 * time.Millisecond)}
	_, need_pli := video_rtp_poll(&rx, t_timeout, &frames, nack_buf[:])
	testing.expect(t, need_pli, "timeout across missing packet must request PLI")
	defer { for &f in frames { destroy_assembled_video_frame(&f) } }

	testing.expect_value(t, len(frames), 2)
	if len(frames) == 2 {
		testing.expect(t, !frames[0].keyframe && !frames[0].contiguous, "P-frame after timeout gap marked non-contiguous")
		testing.expect(t, frames[1].keyframe && frames[1].contiguous, "subsequent IDR resets contiguous state")
	}
}

Video_Nack_Loop_Side :: struct {
	mu:            sync.Mutex,
	pc:            c.int,
	other_pc:      c.int,
	v_tr:          c.int,
	v_open:        bool,
	pli_count:     int,
	drop_seq_once: u16,
	dropped_once:  bool,
	rx:            Video_Rtp_Receiver,
	frames:        [dynamic]Assembled_Video_Frame,
}

@(private)
vn_on_desc :: proc "c" (pc: c.int, sdp: cstring, kind: cstring, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Video_Nack_Loop_Side)(ptr)
	if side == nil || sdp == nil || kind == nil { return }
	sync.mutex_lock(&side.mu)
	other := side.other_pc
	sync.mutex_unlock(&side.mu)
	if other > 0 {
		_ = rtcSetRemoteDescription(other, sdp, kind)
		if string(kind) == "offer" {
			_ = rtcSetLocalDescription(other, "answer")
		}
	}
}

@(private)
vn_on_cand :: proc "c" (pc: c.int, cand: cstring, mid: cstring, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Video_Nack_Loop_Side)(ptr)
	if side == nil || cand == nil { return }
	sync.mutex_lock(&side.mu)
	other := side.other_pc
	sync.mutex_unlock(&side.mu)
	if other > 0 {
		_ = rtcAddRemoteCandidate(other, cand, mid)
	}
}

@(private)
vn_on_open :: proc "c" (tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	side := (^Video_Nack_Loop_Side)(ptr)
	if side == nil { return }
	sync.mutex_lock(&side.mu)
	if tr == side.v_tr { side.v_open = true }
	sync.mutex_unlock(&side.mu)
}

@(private)
vn_on_pli :: proc "c" (tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	_ = tr
	side := (^Video_Nack_Loop_Side)(ptr)
	if side == nil { return }
	sync.mutex_lock(&side.mu)
	side.pli_count += 1
	sync.mutex_unlock(&side.mu)
}

@(private)
vn_on_msg :: proc "c" (tr: c.int, data: rawptr, size: c.int, ptr: rawptr) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	side := (^Video_Nack_Loop_Side)(ptr)
	if side == nil || data == nil || size <= 0 { return }
	raw := ([^]u8)(data)[:size]

	nack_buf: [80]u8
	nack_len := 0
	now := time.tick_now()

	sync.mutex_lock(&side.mu)
	if len(raw) >= 4 {
		seq := (u16(raw[2]) << 8) | u16(raw[3])
		if !side.dropped_once && side.drop_seq_once != 0 && seq == side.drop_seq_once {
			side.dropped_once = true
			sync.mutex_unlock(&side.mu)
			return
		}
	}
	nack_len, _ = video_rtp_push_packet(&side.rx, raw, now, &side.frames, nack_buf[:])
	sync.mutex_unlock(&side.mu)

	if nack_len > 0 {
		_ = rtcSendMessage(tr, raw_data(nack_buf[:nack_len]), c.int(nack_len))
	}
}

@(private)
vn_on_track :: proc "c" (pc: c.int, tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Video_Nack_Loop_Side)(ptr)
	if side == nil { return }
	sync.mutex_lock(&side.mu)
	side.v_tr = tr
	if rtcIsOpen(tr) { side.v_open = true }
	sync.mutex_unlock(&side.mu)

	rtcSetUserPointer(tr, side)
	_ = rtcSetOpenCallback(tr, vn_on_open)
	_ = rtcChainRtcpReceivingSession(tr)
	_ = rtcChainPliHandler(tr, vn_on_pli)
	_ = rtcChainRtcpNackResponder(tr, 2048)
	_ = rtcSetMessageCallback(tr, vn_on_msg)
}

@(test)
test_libdatachannel_bidirectional_video_rtp_nack_loopback :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, rtc_runtime_init(.Warning), "rtcPreload ok")
	defer rtc_runtime_shutdown()

	a := new(Video_Nack_Loop_Side)
	b := new(Video_Nack_Loop_Side)
	video_rtp_receiver_init(&a.rx, 1)
	video_rtp_receiver_init(&b.rx, 1)
	a.frames = make([dynamic]Assembled_Video_Frame)
	b.frames = make([dynamic]Assembled_Video_Frame)
	defer {
		for &f in a.frames { destroy_assembled_video_frame(&f) }
		for &f in b.frames { destroy_assembled_video_frame(&f) }
		delete(a.frames); delete(b.frames)
		video_rtp_receiver_destroy(&a.rx)
		video_rtp_receiver_destroy(&b.rx)
		free(a); free(b)
	}

	cfg := Rtc_Configuration{disableAutoNegotiation = true}
	a.pc = rtcCreatePeerConnection(&cfg)
	b.pc = rtcCreatePeerConnection(&cfg)
	a.other_pc = b.pc
	b.other_pc = a.pc

	rtcSetUserPointer(a.pc, a)
	rtcSetUserPointer(b.pc, b)
	_ = rtcSetLocalDescriptionCallback(a.pc, vn_on_desc)
	_ = rtcSetLocalDescriptionCallback(b.pc, vn_on_desc)
	_ = rtcSetLocalCandidateCallback(a.pc, vn_on_cand)
	_ = rtcSetLocalCandidateCallback(b.pc, vn_on_cand)
	_ = rtcSetTrackCallback(b.pc, vn_on_track)

	a.v_tr = rtcAddTrack(a.pc, VIDEO_TRACK_SDP)
	testing.expect(t, a.v_tr > 0, "rtcAddTrack dual-codec VIDEO_TRACK_SDP succeeds")
	rtcSetUserPointer(a.v_tr, a)
	_ = rtcSetOpenCallback(a.v_tr, vn_on_open)
	_ = rtcChainRtcpReceivingSession(a.v_tr)
	_ = rtcChainPliHandler(a.v_tr, vn_on_pli)
	_ = rtcChainRtcpNackResponder(a.v_tr, 2048)
	_ = rtcSetMessageCallback(a.v_tr, vn_on_msg)

	testing.expect_value(t, rtcSetLocalDescription(a.pc, "offer"), RTC_ERR_SUCCESS)

	ready := false
	for i := 0; i < 100; i += 1 {
		sync.mutex_lock(&a.mu); ao := a.v_open; sync.mutex_unlock(&a.mu)
		sync.mutex_lock(&b.mu); bo := b.v_open; sync.mutex_unlock(&b.mu)
		if ao && bo { ready = true; break }
		time.sleep(20 * time.Millisecond)
	}
	testing.expect(t, ready, "bidirectional video track should open")

	// Verify negotiated payload types resolve for both H265 and H264.
	pt265, pt264: [4]c.int
	n265 := rtcGetTrackPayloadTypesForCodec(a.v_tr, "H265", &pt265[0], 4)
	n264 := rtcGetTrackPayloadTypesForCodec(a.v_tr, "H264", &pt264[0], 4)
	testing.expect(t, n265 >= 1 && pt265[0] == 102, "H265 PT 102 resolved")
	testing.expect(t, n264 >= 1 && pt264[0] == 127, "H264 PT 127 resolved")
	video_rtp_receiver_set_pts(&a.rx, []u8{u8(pt265[0])}, []u8{u8(pt264[0])})
	video_rtp_receiver_set_pts(&b.rx, []u8{u8(pt265[0])}, []u8{u8(pt264[0])})

	// Drop seq 2 on B so B must trigger RFC 4585 NACK and A's RtcpNackResponder must retransmit!
	sync.mutex_lock(&b.mu)
	b.drop_seq_once = 2
	sync.mutex_unlock(&b.mu)

	hevc_frame := make([dynamic]u8, context.temp_allocator)
	append(&hevc_frame, 0, 0, 0, 1, 0x40, 0x01, 0x0C, 0x01)
	append(&hevc_frame, 0, 0, 0, 1, 0x26, 0x01)
	for i := 0; i < 4200; i += 1 {
		append(&hevc_frame, u8((i * 19 + 5) & 0xFF))
	}
	seq_a := u16(1)
	tx_pkts := video_rtp_packetize_annex_b(hevc_frame[:], .Hevc, 102, &seq_a, 9000, 1)
	for p in tx_pkts {
		_ = rtcSendMessage(a.v_tr, raw_data(p), c.int(len(p)))
		delete(p)
	}
	delete(tx_pkts)

	got_hevc := false
	for i := 0; i < 100; i += 1 {
		nack_buf: [80]u8
		nack_len := 0
		sync.mutex_lock(&b.mu)
		if len(b.frames) >= 1 {
			got_hevc = true
		} else {
			nack_len, _ = video_rtp_poll(&b.rx, time.tick_now(), &b.frames, nack_buf[:])
		}
		sync.mutex_unlock(&b.mu)
		if nack_len > 0 {
			_ = rtcSendMessage(b.v_tr, raw_data(nack_buf[:nack_len]), c.int(nack_len))
		}
		if got_hevc { break }
		time.sleep(15 * time.Millisecond)
	}
	testing.expect(t, got_hevc, "B should recover dropped RTP packet via NACK and reassemble complete HEVC frame")
	sync.mutex_lock(&b.mu)
	if len(b.frames) >= 1 {
		testing.expect(t, b.dropped_once, "packet 2 was indeed dropped once")
		testing.expect_value(t, b.frames[0].codec, Video_Rtp_Codec.Hevc)
		testing.expect_value(t, len(b.frames[0].data), len(hevc_frame))
	}
	sync.mutex_unlock(&b.mu)

	// Also verify reverse direction B -> A with H.264 on the same SendRecv track + PLI delivery!
	_ = rtcRequestKeyframe(b.v_tr)
	h264_frame := []u8{0, 0, 0, 1, 0x65, 0x88, 0x84, 0x21, 0xDE, 0xAD, 0xBE, 0xEF}
	seq_b := u16(10)
	rev_pkts := video_rtp_packetize_annex_b(h264_frame, .H264, 127, &seq_b, 18000, 1)
	for p in rev_pkts {
		_ = rtcSendMessage(b.v_tr, raw_data(p), c.int(len(p)))
		delete(p)
	}
	delete(rev_pkts)

	got_h264 := false
	for i := 0; i < 60; i += 1 {
		sync.mutex_lock(&a.mu)
		if len(a.frames) >= 1 && a.pli_count >= 1 { got_h264 = true }
		sync.mutex_unlock(&a.mu)
		if got_h264 { break }
		time.sleep(15 * time.Millisecond)
	}
	testing.expect(t, got_h264, "A should receive reverse H264 frame and PLI on the same SendRecv track")

	sync.mutex_lock(&a.mu); a.other_pc = 0; sync.mutex_unlock(&a.mu)
	sync.mutex_lock(&b.mu); b.other_pc = 0; sync.mutex_unlock(&b.mu)
	_ = rtcClosePeerConnection(a.pc)
	_ = rtcClosePeerConnection(b.pc)
	_ = rtcDeletePeerConnection(a.pc)
	_ = rtcDeletePeerConnection(b.pc)
}

Bidir_Audio_Side :: struct {
	mu:       sync.Mutex,
	pc:       c.int,
	other_pc: c.int,
	a_tr:     c.int,
	a_open:   bool,
	got_ts:   u32,
	got_data: [dynamic]u8,
}

@(private)
ba_on_desc :: proc "c" (pc: c.int, sdp: cstring, kind: cstring, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Bidir_Audio_Side)(ptr)
	if side == nil { return }
	sync.mutex_lock(&side.mu)
	other := side.other_pc
	sync.mutex_unlock(&side.mu)
	if other > 0 {
		_ = rtcSetRemoteDescription(other, sdp, kind)
		if string(kind) == "offer" {
			_ = rtcSetLocalDescription(other, "answer")
		}
	}
}

@(private)
ba_on_cand :: proc "c" (pc: c.int, cand: cstring, mid: cstring, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Bidir_Audio_Side)(ptr)
	if side == nil { return }
	sync.mutex_lock(&side.mu)
	other := side.other_pc
	sync.mutex_unlock(&side.mu)
	if other > 0 { _ = rtcAddRemoteCandidate(other, cand, mid) }
}

@(private)
ba_on_open :: proc "c" (tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	side := (^Bidir_Audio_Side)(ptr)
	if side == nil { return }
	sync.mutex_lock(&side.mu)
	if tr == side.a_tr { side.a_open = true }
	sync.mutex_unlock(&side.mu)
}

@(private)
ba_on_msg :: proc "c" (tr: c.int, data: rawptr, size: c.int, ptr: rawptr) {
	context = runtime.default_context()
	side := (^Bidir_Audio_Side)(ptr)
	if side == nil || data == nil || size <= 0 { return }
	raw := ([^]u8)(data)[:size]
	_, ts, _, _, _, payload, ok := parse_rtp_packet(raw)
	if !ok || len(payload) == 0 { return }
	sync.mutex_lock(&side.mu)
	if tr == side.a_tr {
		side.got_ts = ts
		clear(&side.got_data)
		append(&side.got_data, ..payload)
	}
	sync.mutex_unlock(&side.mu)
}

@(private)
ba_on_track :: proc "c" (pc: c.int, tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	_ = pc
	side := (^Bidir_Audio_Side)(ptr)
	if side == nil { return }
	rtcSetUserPointer(tr, side)
	sync.mutex_lock(&side.mu)
	side.a_tr = tr
	if rtcIsOpen(tr) { side.a_open = true }
	sync.mutex_unlock(&side.mu)
	_ = rtcSetOpenCallback(tr, ba_on_open)
	_ = rtcChainRtcpReceivingSession(tr)
	_ = rtcSetMessageCallback(tr, ba_on_msg)
}

@(private)
ba_make_rtp :: proc(pt: u8, seq: u16, ts: u32, ssrc: u32, payload: []u8, buf: []u8) -> int {
	buf[0] = 0x80
	buf[1] = pt & 0x7F
	buf[2] = u8(seq >> 8)
	buf[3] = u8(seq)
	buf[4] = u8(ts >> 24)
	buf[5] = u8(ts >> 16)
	buf[6] = u8(ts >> 8)
	buf[7] = u8(ts)
	buf[8] = u8(ssrc >> 24)
	buf[9] = u8(ssrc >> 16)
	buf[10] = u8(ssrc >> 8)
	buf[11] = u8(ssrc)
	copy(buf[12:], payload)
	return 12 + len(payload)
}

@(test)
test_libdatachannel_bidirectional_raw_audio_rtp :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, rtc_runtime_init(.Warning), "rtcPreload ok")
	defer rtc_runtime_shutdown()

	a := new(Bidir_Audio_Side)
	b := new(Bidir_Audio_Side)
	a.got_data = make([dynamic]u8)
	b.got_data = make([dynamic]u8)
	defer {
		delete(a.got_data); free(a)
		delete(b.got_data); free(b)
	}

	cfg := Rtc_Configuration{disableAutoNegotiation = true}
	a.pc = rtcCreatePeerConnection(&cfg)
	b.pc = rtcCreatePeerConnection(&cfg)
	a.other_pc = b.pc
	b.other_pc = a.pc

	rtcSetUserPointer(a.pc, a)
	rtcSetUserPointer(b.pc, b)
	_ = rtcSetLocalDescriptionCallback(a.pc, ba_on_desc)
	_ = rtcSetLocalDescriptionCallback(b.pc, ba_on_desc)
	_ = rtcSetLocalCandidateCallback(a.pc, ba_on_cand)
	_ = rtcSetLocalCandidateCallback(b.pc, ba_on_cand)
	_ = rtcSetTrackCallback(b.pc, ba_on_track)

	a_init := Rtc_Track_Init{direction = .SendRecv, codec = .Opus, payloadType = 111, ssrc = 2, mid = "audio"}
	a.a_tr = rtcAddTrackEx(a.pc, &a_init)
	rtcSetUserPointer(a.a_tr, a)
	_ = rtcSetOpenCallback(a.a_tr, ba_on_open)
	_ = rtcChainRtcpReceivingSession(a.a_tr)
	_ = rtcSetMessageCallback(a.a_tr, ba_on_msg)

	testing.expect_value(t, rtcSetLocalDescription(a.pc, "offer"), RTC_ERR_SUCCESS)

	ready := false
	for i := 0; i < 100; i += 1 {
		sync.mutex_lock(&a.mu); ao := a.a_open; sync.mutex_unlock(&a.mu)
		sync.mutex_lock(&b.mu); bo := b.a_open; sync.mutex_unlock(&b.mu)
		if ao && bo { ready = true; break }
		time.sleep(20 * time.Millisecond)
	}
	testing.expect(t, ready, "bidirectional audio track should open")

	opus_ab := []u8{0xFC, 0x11, 0x22, 0x33, 0x44}
	opus_ba := []u8{0xFC, 0xAA, 0xBB, 0xCC, 0xDD}
	buf_ab: [64]u8
	buf_ba: [64]u8
	n_ab := ba_make_rtp(111, 7, 4800, 2, opus_ab, buf_ab[:])
	n_ba := ba_make_rtp(111, 9, 9600, 2, opus_ba, buf_ba[:])
	_ = rtcSendMessage(a.a_tr, &buf_ab[0], c.int(n_ab))
	_ = rtcSendMessage(b.a_tr, &buf_ba[0], c.int(n_ba))

	both := false
	for i := 0; i < 60; i += 1 {
		sync.mutex_lock(&a.mu); got_a := len(a.got_data) == len(opus_ba) && a.got_ts == 9600; sync.mutex_unlock(&a.mu)
		sync.mutex_lock(&b.mu); got_b := len(b.got_data) == len(opus_ab) && b.got_ts == 4800; sync.mutex_unlock(&b.mu)
		if got_a && got_b { both = true; break }
		time.sleep(15 * time.Millisecond)
	}
	testing.expect(t, both, "both A->B and B->A raw Opus RTP must arrive intact on SendRecv track")

	sync.mutex_lock(&a.mu); a.other_pc = 0; sync.mutex_unlock(&a.mu)
	sync.mutex_lock(&b.mu); b.other_pc = 0; sync.mutex_unlock(&b.mu)
	_ = rtcClosePeerConnection(a.pc)
	_ = rtcClosePeerConnection(b.pc)
	_ = rtcDeletePeerConnection(a.pc)
	_ = rtcDeletePeerConnection(b.pc)
}

@(test)
test_session_playback_delay_synchronizes_video_and_audio :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s: Session
	s.allocator = context.allocator
	s.video_queue = make([dynamic]Encoded_Video_Frame, context.allocator)
	s.audio_queue = make([dynamic]Encoded_Audio_Packet, context.allocator)
	defer {
		for &vf in s.video_queue { destroy_encoded_video_frame(&vf, context.allocator) }
		delete(s.video_queue)
		for &ap in s.audio_queue { destroy_encoded_audio_packet(&ap, context.allocator) }
		delete(s.audio_queue)
	}

	session_set_playback_delay_ms(&s, 60)
	testing.expect_value(t, session_get_playback_delay_ms(&s), u32(60))

	now := time.tick_now()
	vdata := make([]u8, 4, context.allocator)
	adata := make([]u8, 4, context.allocator)
	append(&s.video_queue, Encoded_Video_Frame{
		peer_id     = strings.clone("peer1", context.allocator),
		codec       = strings.clone("h264", context.allocator),
		data        = vdata,
		rtp_ts      = 9000,
		received_at = now,
	})
	append(&s.audio_queue, Encoded_Audio_Packet{
		peer_id     = strings.clone("peer1", context.allocator),
		data        = adata,
		rtp_ts      = 4800,
		received_at = now,
	})

	_, vok1 := session_pop_video_frame(&s, context.temp_allocator)
	_, aok1 := session_pop_audio_packet(&s, context.temp_allocator)
	testing.expect(t, !vok1, "video must stay queued before delay expires")
	testing.expect(t, !aok1, "audio must stay queued before delay expires")

	time.sleep(75 * time.Millisecond)

	vf, vok2 := session_pop_video_frame(&s, context.temp_allocator)
	ap, aok2 := session_pop_audio_packet(&s, context.temp_allocator)
	testing.expect(t, vok2, "video must pop after delay expires")
	testing.expect(t, aok2, "audio must pop after delay expires")
	if vok2 { destroy_encoded_video_frame(&vf, context.temp_allocator) }
	if aok2 { destroy_encoded_audio_packet(&ap, context.temp_allocator) }
}

@(test)
test_session_all_viewers_support_hevc :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s: Session
	s.allocator = context.allocator
	s.viewers = make(map[string]bool, 4, context.allocator)
	s.peers = make(map[string]Peer_Conn, 4, context.allocator)
	defer {
		for k in s.viewers { delete(k, context.allocator) }
		delete(s.viewers)
		for k, &p in s.peers {
			destroy_peer_conn_fields(&p, context.allocator)
			delete(k, context.allocator)
		}
		delete(s.peers)
	}

	s.viewers[strings.clone("browser1", context.allocator)] = true
	p := Peer_Conn{
		peer_id      = strings.clone("browser1", context.allocator),
		video_tr     = 1,
		video_open   = true,
		pts_resolved = true,
		tx_h265_pt   = 0,
		tx_h264_pt   = 127,
	}
	s.peers[strings.clone("browser1", context.allocator)] = p

	testing.expect(t, !session_all_viewers_support_hevc(&s), "browser viewer without H265 must disable HEVC auto-selection")
	peer_ptr := &s.peers["browser1"]
	peer_ptr.tx_h265_pt = 102
	testing.expect(t, session_all_viewers_support_hevc(&s), "HEVC allowed when all resolved viewers negotiate H265")
}

@(test)
test_reconcile_roster_clears_stale_watching :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s: Session
	s.allocator = context.allocator
	s.generation = 1
	s.local_id = strings.clone("self", context.allocator)
	s.members = make([dynamic]Remote_Member_Wire, context.allocator)
	s.peers = make(map[string]Peer_Conn, 4, context.allocator)
	s.watching = make(map[string]bool, 4, context.allocator)
	s.viewers = make(map[string]bool, 4, context.allocator)
	defer {
		delete(s.local_id, context.allocator)
		for m in s.members {
			delete(m.id, context.allocator)
			delete(m.session, context.allocator)
			delete(m.name, context.allocator)
			delete(m.codec, context.allocator)
			delete(m.version, context.allocator)
		}
		delete(s.members)
		for k, &p in s.peers {
			destroy_peer_conn_fields(&p, context.allocator)
			delete(k, context.allocator)
		}
		delete(s.peers)
		for k in s.watching { delete(k, context.allocator) }
		delete(s.watching)
		for k in s.viewers { delete(k, context.allocator) }
		delete(s.viewers)
	}

	p := Peer_Conn{
		peer_id        = strings.clone("peer1", context.allocator),
		remote_session = strings.clone("sess1", context.allocator),
		connected      = true,
	}
	video_rtp_receiver_init(&p.rtp_rx, 1, context.allocator)
	s.peers[strings.clone("peer1", context.allocator)] = p
	s.watching[strings.clone("peer1", context.allocator)] = true

	// Stopping share in roster must clear stale watching state so next share starts clean.
	reconcile_roster(&s, 1, []Remote_Member_Wire{
		{id = "peer1", session = "sess1", name = "Peer 1", sharing = false, version = "v0.15.6-odin"},
	})
	testing.expect(t, !("peer1" in s.watching), "stopping share clears peer from s.watching")
	testing.expect_value(t, s.members[0].version, "v0.15.6-odin")
}

@(test)
test_session_poll_snapshot_sorts_members_and_viewers_by_username :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	s: Session
	s.allocator = context.allocator
	s.in_room = true
	s.local_id = strings.clone("id_c", context.allocator)
	s.status = strings.clone("ok", context.allocator)
	s.members = make([dynamic]Remote_Member_Wire, context.allocator)
	s.peers = make(map[string]Peer_Conn, 4, context.allocator)
	s.watching = make(map[string]bool, 4, context.allocator)
	s.viewers = make(map[string]bool, 4, context.allocator)
	s.peer_viewers = make(map[string][]string, 4, context.allocator)
	s.stream_info = make(map[string]Stream_Info, 4, context.allocator)
	s.peer_avatar_epochs = make(map[string]u64, 4, context.allocator)
	s.peer_preview_epochs = make(map[string]u64, 4, context.allocator)
	defer {
		delete(s.local_id, context.allocator)
		delete(s.status, context.allocator)
		for m in s.members {
			delete(m.id, context.allocator)
			delete(m.name, context.allocator)
			delete(m.version, context.allocator)
		}
		delete(s.members)
		delete(s.peers)
		delete(s.watching)
		for k in s.viewers { delete(k, context.allocator) }
		delete(s.viewers)
		delete(s.peer_viewers)
		delete(s.stream_info)
		delete(s.peer_avatar_epochs)
		delete(s.peer_preview_epochs)
	}

	append(&s.members,
		Remote_Member_Wire{id = strings.clone("id_c", context.allocator), name = strings.clone("zoe", context.allocator)},
		Remote_Member_Wire{id = strings.clone("id_b", context.allocator), name = strings.clone("Bob", context.allocator), version = strings.clone("v0.15.5-odin", context.allocator)},
		Remote_Member_Wire{id = strings.clone("id_a2", context.allocator), name = strings.clone("alice", context.allocator)},
		Remote_Member_Wire{id = strings.clone("id_a1", context.allocator), name = strings.clone("Alice", context.allocator)},
	)
	s.viewers[strings.clone("id_b", context.allocator)] = true
	s.viewers[strings.clone("id_a2", context.allocator)] = true
	s.viewers[strings.clone("id_a1", context.allocator)] = true

	snap := session_poll_snapshot(&s)
	defer destroy_session_snapshot(&snap)

	testing.expect_value(t, len(snap.members), 4)
	testing.expect_value(t, snap.members[0].id, "id_a1")
	testing.expect_value(t, snap.members[1].id, "id_a2")
	testing.expect_value(t, snap.members[2].id, "id_b")
	testing.expect_value(t, snap.members[3].id, "id_c")

	testing.expect_value(t, len(snap.members[3].viewers), 3)
	testing.expect_value(t, snap.members[3].viewers[0], "id_a1")
	testing.expect_value(t, snap.members[3].viewers[1], "id_a2")
	testing.expect_value(t, snap.members[3].viewers[2], "id_b")
}

@(test)
test_rtc_log_trampoline_forwards_and_clears :: proc(t: ^testing.T) {
	Capture :: struct {
		mu:    sync.Mutex,
		count: int,
		level: Rtc_Log_Level,
		last:  string,
	}
	cap: Capture
	defer delete(cap.last, runtime.default_allocator())

	rtc_set_log_handler(proc(ud: rawptr, level: Rtc_Log_Level, msg: string) {
		c_ptr := (^Capture)(ud)
		sync.mutex_lock(&c_ptr.mu)
		defer sync.mutex_unlock(&c_ptr.mu)
		if msg == "tls handshake stalled" || msg == "after clear" {
			c_ptr.count += 1
			c_ptr.level = level
			delete(c_ptr.last, runtime.default_allocator())
			c_ptr.last = strings.clone(msg, runtime.default_allocator())
		}
	}, &cap, .Debug)
	defer rtc_set_log_handler(nil, nil, .Warning)

	_rtc_log_trampoline(.Debug, "tls handshake stalled")
	sync.mutex_lock(&cap.mu)
	testing.expect_value(t, cap.count, 1)
	testing.expect_value(t, cap.level, Rtc_Log_Level.Debug)
	testing.expect_value(t, cap.last, "tls handshake stalled")
	sync.mutex_unlock(&cap.mu)

	_rtc_log_trampoline(.Warning, nil)
	testing.expect_value(t, cap.count, 1)

	rtc_set_log_handler(nil, nil, .Warning)
	_rtc_log_trampoline(.Error, "after clear")
	testing.expect_value(t, cap.count, 1)
}

@(test)
test_happy_eyeballs_connect_parser_and_interleaving :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	h1, p1, ok1 := parse_connect_request("CONNECT p2pshare-signaling.p2pshare-aucs.workers.dev:443 HTTP/1.1\r\nHost: p2pshare-signaling.p2pshare-aucs.workers.dev:443\r\n\r\n")
	testing.expect(t, ok1, "valid CONNECT host:port parses")
	testing.expect_value(t, h1, "p2pshare-signaling.p2pshare-aucs.workers.dev")
	testing.expect_value(t, p1, u16(443))

	h2, p2, ok2 := parse_connect_request("CONNECT [2606:4700:3032::ac43:9b08]:8443 HTTP/1.1\r\n\r\n")
	testing.expect(t, ok2, "valid CONNECT [ipv6]:port parses")
	testing.expect_value(t, h2, "2606:4700:3032::ac43:9b08")
	testing.expect_value(t, p2, u16(8443))

	_, _, ok_bad := parse_connect_request("GET / HTTP/1.1\r\n\r\n")
	testing.expect(t, !ok_bad, "non-CONNECT request rejected")

	v6 := []Resolved_Endpoint{
		{family = 23, addrlen = 28},
		{family = 23, addrlen = 28},
	}
	v4 := []Resolved_Endpoint{
		{family = 2, addrlen = 16},
	}
	cands := build_happy_eyeballs_candidates(v6, v4, context.temp_allocator)
	testing.expect_value(t, len(cands), 3)
	testing.expect_value(t, cands[0].family, 23)
	testing.expect_value(t, cands[1].family, 2)
	testing.expect_value(t, cands[2].family, 23)
}

@(test)
test_ws_connect_proxy_tunnels_loopback_tcp :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	proxy: Ws_Connect_Proxy
	started := ws_connect_proxy_start(&proxy, "127.0.0.1", 0, nil, nil, context.allocator)
	testing.expect(t, started, "proxy starts on ephemeral loopback port")
	if !started { return }
	defer ws_connect_proxy_stop(&proxy)
	testing.expect(t, proxy.port > 0, "ephemeral port assigned")

	// Start a tiny loopback upstream listener to verify full HTTP CONNECT + byte relay.
	up_listen := win.socket(win.AF_INET, win.SOCK_STREAM, win.IPPROTO_TCP)
	testing.expect(t, up_listen != win.INVALID_SOCKET, "upstream listener created")
	if up_listen == win.INVALID_SOCKET { return }
	defer _ = win.closesocket(up_listen)

	bind_addr := win.sockaddr_in{
		sin_family = win.ADDRESS_FAMILY(win.AF_INET),
		sin_port   = 0,
		sin_addr   = {s_addr = u32(win.htonl(win.INADDR_LOOPBACK))},
	}
	testing.expect(t, win.bind(up_listen, (^win.SOCKADDR_STORAGE_LH)(&bind_addr), size_of(win.sockaddr_in)) == 0, "upstream bind")
	testing.expect(t, win.listen(up_listen, 2) == 0, "upstream listen")

	bound: win.SOCKADDR_STORAGE_LH
	bound_len := c.int(size_of(win.SOCKADDR_STORAGE_LH))
	testing.expect(t, win.getsockname(up_listen, &bound, &bound_len) == 0, "upstream getsockname")
	up_port := u16((^win.sockaddr_in)(&bound).sin_port)
	testing.expect(t, up_port > 0, "upstream ephemeral port")

	client_sock, _, conn_ok := happy_eyeballs_connect("127.0.0.1", proxy.port, 1000, &proxy)
	testing.expect(t, conn_ok, "happy_eyeballs_connect reaches local proxy")
	if !conn_ok { return }
	defer _ = win.closesocket(client_sock)
	_ = set_socket_nonblocking(client_sock, false)

	req := fmt.tprintf("CONNECT 127.0.0.1:%d HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n\r\n", up_port, up_port)
	_ = win.send(client_sock, raw_data(req), c.int(len(req)), 0)

	up_srv := win.accept(up_listen, nil, nil)
	testing.expect(t, up_srv != win.INVALID_SOCKET, "proxy connected to upstream")
	if up_srv == win.INVALID_SOCKET { return }
	defer _ = win.closesocket(up_srv)

	resp_buf: [256]u8
	rn := win.recv(client_sock, raw_data(resp_buf[:]), c.int(len(resp_buf)), 0)
	testing.expect(t, rn > 0 && strings.contains(string(resp_buf[:rn]), "200 Connection Established"), "proxy returned 200")

	ping := "hello-happy-eyeballs"
	_ = win.send(client_sock, raw_data(ping), c.int(len(ping)), 0)
	got_up: [64]u8
	un := win.recv(up_srv, raw_data(got_up[:]), c.int(len(got_up)), 0)
	testing.expect_value(t, string(got_up[:max(un, 0)]), ping)

	pong := "pong-back"
	_ = win.send(up_srv, raw_data(pong), c.int(len(pong)), 0)
	got_cli: [64]u8
	cn := win.recv(client_sock, raw_data(got_cli[:]), c.int(len(got_cli)), 0)
	testing.expect_value(t, string(got_cli[:max(cn, 0)]), pong)
}
