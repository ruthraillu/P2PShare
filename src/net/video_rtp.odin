package psnet

import "base:runtime"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

RTP_REORDER_CAP         :: 512
RTP_REORDER_MASK        :: RTP_REORDER_CAP - 1
RTP_REORDER_TIMEOUT     :: 350 * time.Millisecond
RTP_NACK_INITIAL_DELAY  :: 10 * time.Millisecond
RTP_NACK_RETRY_INTERVAL :: 40 * time.Millisecond
RTP_NACK_MAX_RETRIES    :: 8
RTP_MAX_FRAME_BYTES     :: 2 * 1024 * 1024
RTP_MAX_PAYLOAD_SIZE    :: 1180

Video_Rtp_Codec :: enum {
	Unknown,
	H264,
	Hevc,
}

Assembled_Video_Frame :: struct {
	data:       []u8,
	rtp_ts:     u32,
	codec:      Video_Rtp_Codec,
	keyframe:   bool,
	contiguous: bool,
}

destroy_assembled_video_frame :: proc(f: ^Assembled_Video_Frame, allocator := context.allocator) {
	if f == nil { return }
	delete(f.data, allocator)
	f^ = {}
}

@(private)
Rtp_Slot :: struct {
	occupied: bool,
	ext_seq:  u64,
	ts:       u32,
	marker:   bool,
	pt:       u8,
	payload:  []u8,
}

@(private)
Nack_Entry :: struct {
	first_seen: time.Tick,
	last_sent:  time.Tick,
	sent_count: int,
}

Rtx_Mapping :: struct {
	rtx_pt: u8,
	apt:    u8,
}

Video_Rtp_Receiver :: struct {
	allocator:            runtime.Allocator,
	h265_pts:             [8]u8,
	h265_pt_count:        int,
	h264_pts:             [8]u8,
	h264_pt_count:        int,
	rtx_map:              [16]Rtx_Mapping,
	rtx_count:            int,
	fallback_codec:       Video_Rtp_Codec,

	initialized:          bool,
	next_seq:             u64,
	highest_seq:          u64,
	media_ssrc:           u32,
	local_ssrc:           u32,
	wait_since:           time.Tick,

	slots:                [RTP_REORDER_CAP]Rtp_Slot,
	nacks:                map[u64]Nack_Entry,

	has_cur:              bool,
	cur_ts:               u32,
	cur_codec:            Video_Rtp_Codec,
	cur_buf:              [dynamic]u8,
	in_fu:                bool,
	cur_corrupt:          bool,
	stream_discontinuity: bool,
}

video_rtp_receiver_init :: proc(rx: ^Video_Rtp_Receiver, local_ssrc: u32 = 1, allocator := context.allocator) {
	if rx == nil { return }
	rx^ = {}
	rx.allocator = allocator
	rx.local_ssrc = local_ssrc
	rx.nacks = make(map[u64]Nack_Entry, 64, allocator)
	rx.cur_buf = make([dynamic]u8, allocator)
	rx.stream_discontinuity = true
}

video_rtp_receiver_reset :: proc(rx: ^Video_Rtp_Receiver) {
	if rx == nil { return }
	for i := 0; i < RTP_REORDER_CAP; i += 1 {
		if rx.slots[i].occupied {
			delete(rx.slots[i].payload, rx.allocator)
			rx.slots[i] = {}
		}
	}
	clear(&rx.nacks)
	clear(&rx.cur_buf)
	rx.initialized = false
	rx.next_seq = 0
	rx.highest_seq = 0
	rx.wait_since = {}
	rx.has_cur = false
	rx.cur_ts = 0
	rx.cur_codec = .Unknown
	rx.in_fu = false
	rx.cur_corrupt = false
	rx.stream_discontinuity = true
}

video_rtp_receiver_destroy :: proc(rx: ^Video_Rtp_Receiver) {
	if rx == nil { return }
	video_rtp_receiver_reset(rx)
	delete(rx.nacks)
	delete(rx.cur_buf)
	rx^ = {}
}

video_rtp_receiver_set_pts :: proc(rx: ^Video_Rtp_Receiver, h265_pts, h264_pts: []u8) {
	if rx == nil { return }
	rx.h265_pt_count = 0
	for pt in h265_pts {
		if rx.h265_pt_count >= len(rx.h265_pts) { break }
		rx.h265_pts[rx.h265_pt_count] = pt
		rx.h265_pt_count += 1
	}
	rx.h264_pt_count = 0
	for pt in h264_pts {
		if rx.h264_pt_count >= len(rx.h264_pts) { break }
		rx.h264_pts[rx.h264_pt_count] = pt
		rx.h264_pt_count += 1
	}
}

video_rtp_receiver_set_rtx :: proc(rx: ^Video_Rtp_Receiver, rtx_pts, apts: []u8) {
	if rx == nil { return }
	rx.rtx_count = 0
	n := min(len(rtx_pts), len(apts), len(rx.rtx_map))
	for i := 0; i < n; i += 1 {
		rx.rtx_map[i] = Rtx_Mapping{rtx_pt = rtx_pts[i], apt = apts[i]}
		rx.rtx_count += 1
	}
}

video_rtp_parse_rtx_from_sdp :: proc(rx: ^Video_Rtp_Receiver, sdp: string) {
	if rx == nil || len(sdp) == 0 { return }
	rx.rtx_count = 0
	rest := sdp
	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		line := nl >= 0 ? rest[:nl] : rest
		rest = nl >= 0 ? rest[nl + 1:] : ""
		line = strings.trim_space(line)
		if !strings.has_prefix(line, "a=fmtp:") { continue }
		body := line[len("a=fmtp:"):]
		sp := strings.index_byte(body, ' ')
		if sp <= 0 { continue }
		rtx_v, rtx_ok := strconv.parse_u64(body[:sp])
		if !rtx_ok || rtx_v == 0 || rtx_v > 127 { continue }
		params := body[sp + 1:]
		apt_idx := strings.index(params, "apt=")
		if apt_idx < 0 { continue }
		apt_rest := params[apt_idx + 4:]
		end := 0
		for end < len(apt_rest) && apt_rest[end] >= '0' && apt_rest[end] <= '9' { end += 1 }
		if end == 0 { continue }
		apt_v, apt_ok := strconv.parse_u64(apt_rest[:end])
		if !apt_ok || apt_v == 0 || apt_v > 127 { continue }
		if rx.rtx_count < len(rx.rtx_map) {
			rx.rtx_map[rx.rtx_count] = Rtx_Mapping{rtx_pt = u8(rtx_v), apt = u8(apt_v)}
			rx.rtx_count += 1
		}
	}
}

video_rtp_codec_for_pt :: proc(rx: ^Video_Rtp_Receiver, pt: u8) -> Video_Rtp_Codec {
	if rx == nil { return .Unknown }
	for i := 0; i < rx.h265_pt_count; i += 1 {
		if rx.h265_pts[i] == pt { return .Hevc }
	}
	for i := 0; i < rx.h264_pt_count; i += 1 {
		if rx.h264_pts[i] == pt { return .H264 }
	}
	if rx.h265_pt_count == 0 && rx.h264_pt_count == 0 {
		return rx.fallback_codec
	}
	return .Unknown
}

@(private)
parse_rtp_packet :: proc(raw: []u8) -> (seq: u16, ts: u32, ssrc: u32, pt: u8, marker: bool, payload: []u8, ok: bool) {
	if len(raw) < 12 { return }
	b0 := raw[0]
	b1 := raw[1]
	version := b0 >> 6
	if version != 2 { return }
	// Reject RTCP packets (payload types 192..223 live in byte 1 as full byte before masking marker).
	if b1 >= 192 && b1 <= 223 { return }

	has_pad := (b0 & 0x20) != 0
	has_ext := (b0 & 0x10) != 0
	csrc_count := int(b0 & 0x0F)

	marker = (b1 & 0x80) != 0
	pt = b1 & 0x7F
	seq = (u16(raw[2]) << 8) | u16(raw[3])
	ts = (u32(raw[4]) << 24) | (u32(raw[5]) << 16) | (u32(raw[6]) << 8) | u32(raw[7])
	ssrc = (u32(raw[8]) << 24) | (u32(raw[9]) << 16) | (u32(raw[10]) << 8) | u32(raw[11])

	hdr_len := 12 + csrc_count * 4
	if hdr_len > len(raw) { return }

	if has_ext {
		if hdr_len + 4 > len(raw) { return }
		ext_words := int((u16(raw[hdr_len + 2]) << 8) | u16(raw[hdr_len + 3]))
		hdr_len += 4 + ext_words * 4
		if hdr_len > len(raw) { return }
	}

	end := len(raw)
	if has_pad {
		if end <= hdr_len { return }
		pad_len := int(raw[end - 1])
		if pad_len == 0 || pad_len > end - hdr_len { return }
		end -= pad_len
	}

	return seq, ts, ssrc, pt, marker, raw[hdr_len:end], true
}

@(private)
reset_assembly_buffer :: proc(rx: ^Video_Rtp_Receiver) {
	clear(&rx.cur_buf)
	rx.has_cur = false
	rx.cur_ts = 0
	rx.cur_codec = .Unknown
	rx.in_fu = false
	rx.cur_corrupt = false
}

@(private)
append_start_code :: proc(buf: ^[dynamic]u8, max_bytes: int) -> bool {
	if len(buf) + 4 > max_bytes { return false }
	append(buf, 0x00, 0x00, 0x00, 0x01)
	return true
}

@(private)
append_bytes_bounded :: proc(buf: ^[dynamic]u8, data: []u8, max_bytes: int) -> bool {
	if len(buf) + len(data) > max_bytes { return false }
	append(buf, ..data)
	return true
}

annex_b_is_keyframe :: proc(data: []u8, codec: Video_Rtp_Codec) -> bool {
	n := len(data)
	i := 0
	for i + 3 < n {
		sc_len := 0
		if data[i] == 0 && data[i + 1] == 0 {
			if data[i + 2] == 1 {
				sc_len = 3
			} else if i + 4 <= n && data[i + 2] == 0 && data[i + 3] == 1 {
				sc_len = 4
			}
		}
		if sc_len > 0 {
			hdr_idx := i + sc_len
			if hdr_idx < n {
				b0 := data[hdr_idx]
				switch codec {
				case .Hevc:
					nal_type := (b0 >> 1) & 0x3F
					// BLA/IDR/CRA IRAP pictures in HEVC are types 16..21.
					if nal_type >= 16 && nal_type <= 21 {
						return true
					}
				case .H264:
					nal_type := b0 & 0x1F
					if nal_type == 5 {
						return true
					}
				case .Unknown:
				}
			}
			i += sc_len
			continue
		}
		i += 1
	}
	return false
}

@(private)
flush_current_frame :: proc(rx: ^Video_Rtp_Receiver, out_frames: ^[dynamic]Assembled_Video_Frame, need_pli: ^bool) {
	if !rx.has_cur { return }
	defer reset_assembly_buffer(rx)

	if rx.cur_corrupt || rx.in_fu || len(rx.cur_buf) <= 4 || len(rx.cur_buf) > RTP_MAX_FRAME_BYTES || rx.cur_codec == .Unknown {
		rx.stream_discontinuity = true
		if need_pli != nil { need_pli^ = true }
		return
	}

	out := make([]u8, len(rx.cur_buf), rx.allocator)
	copy(out, rx.cur_buf[:])
	is_kf := annex_b_is_keyframe(out, rx.cur_codec)
	contig := !rx.stream_discontinuity
	rx.stream_discontinuity = false

	append(out_frames, Assembled_Video_Frame{
		data       = out,
		rtp_ts     = rx.cur_ts,
		codec      = rx.cur_codec,
		keyframe   = is_kf,
		contiguous = contig,
	})
}

@(private)
depacketize_contiguous_packet :: proc(
	rx: ^Video_Rtp_Receiver,
	slot: ^Rtp_Slot,
	out_frames: ^[dynamic]Assembled_Video_Frame,
	need_pli: ^bool,
) {
	slot_codec := video_rtp_codec_for_pt(rx, slot.pt)
	if slot_codec == .Unknown {
		rx.stream_discontinuity = true
		return
	}

	if rx.has_cur && (slot.ts != rx.cur_ts || slot_codec != rx.cur_codec) {
		flush_current_frame(rx, out_frames, need_pli)
	}
	if !rx.has_cur {
		rx.has_cur = true
		rx.cur_ts = slot.ts
		rx.cur_codec = slot_codec
		rx.cur_corrupt = false
		rx.in_fu = false
		clear(&rx.cur_buf)
	}

	payload := slot.payload
	if !rx.cur_corrupt {
		switch slot_codec {
		case .Hevc:
			if len(payload) < 2 {
				rx.cur_corrupt = true
			} else {
				nal_type := (payload[0] >> 1) & 0x3F
				if nal_type == 48 {
					// RFC 7798 Aggregation Packet (AP)
					if rx.in_fu {
						rx.cur_corrupt = true
					} else {
						pos := 2
						for pos + 2 <= len(payload) {
							sz := (int(payload[pos]) << 8) | int(payload[pos + 1])
							pos += 2
							if sz == 0 || pos + sz > len(payload) {
								rx.cur_corrupt = true
								break
							}
							if !append_start_code(&rx.cur_buf, RTP_MAX_FRAME_BYTES) ||
							   !append_bytes_bounded(&rx.cur_buf, payload[pos:pos + sz], RTP_MAX_FRAME_BYTES) {
								rx.cur_corrupt = true
								break
							}
							pos += sz
						}
						if pos != len(payload) {
							rx.cur_corrupt = true
						}
					}
				} else if nal_type == 49 {
					// RFC 7798 Fragmentation Unit (FU)
					if len(payload) < 3 {
						rx.cur_corrupt = true
					} else {
						fu_hdr := payload[2]
						is_start := (fu_hdr & 0x80) != 0
						is_end := (fu_hdr & 0x40) != 0
						fu_type := fu_hdr & 0x3F
						frag := payload[3:]
						if is_start {
							if rx.in_fu || len(frag) == 0 {
								rx.cur_corrupt = true
							} else {
								h0 := (payload[0] & 0x81) | (fu_type << 1)
								h1 := payload[1]
								if !append_start_code(&rx.cur_buf, RTP_MAX_FRAME_BYTES) ||
								   len(rx.cur_buf) + 2 > RTP_MAX_FRAME_BYTES {
									rx.cur_corrupt = true
								} else {
									append(&rx.cur_buf, h0, h1)
									if !append_bytes_bounded(&rx.cur_buf, frag, RTP_MAX_FRAME_BYTES) {
										rx.cur_corrupt = true
									} else {
										rx.in_fu = !is_end
									}
								}
							}
						} else {
							if !rx.in_fu {
								rx.cur_corrupt = true
							} else if !append_bytes_bounded(&rx.cur_buf, frag, RTP_MAX_FRAME_BYTES) {
								rx.cur_corrupt = true
							} else if is_end {
								rx.in_fu = false
							}
						}
					}
				} else if nal_type < 48 {
					if rx.in_fu {
						rx.cur_corrupt = true
					} else if !append_start_code(&rx.cur_buf, RTP_MAX_FRAME_BYTES) ||
					          !append_bytes_bounded(&rx.cur_buf, payload, RTP_MAX_FRAME_BYTES) {
						rx.cur_corrupt = true
					}
				} else {
					rx.cur_corrupt = true
				}
			}

		case .H264:
			if len(payload) < 1 {
				rx.cur_corrupt = true
			} else {
				nal_type := payload[0] & 0x1F
				if nal_type >= 1 && nal_type <= 23 {
					if rx.in_fu {
						rx.cur_corrupt = true
					} else if !append_start_code(&rx.cur_buf, RTP_MAX_FRAME_BYTES) ||
					          !append_bytes_bounded(&rx.cur_buf, payload, RTP_MAX_FRAME_BYTES) {
						rx.cur_corrupt = true
					}
				} else if nal_type == 24 {
					// RFC 6184 STAP-A
					if rx.in_fu {
						rx.cur_corrupt = true
					} else {
						pos := 1
						for pos + 2 <= len(payload) {
							sz := (int(payload[pos]) << 8) | int(payload[pos + 1])
							pos += 2
							if sz == 0 || pos + sz > len(payload) {
								rx.cur_corrupt = true
								break
							}
							if !append_start_code(&rx.cur_buf, RTP_MAX_FRAME_BYTES) ||
							   !append_bytes_bounded(&rx.cur_buf, payload[pos:pos + sz], RTP_MAX_FRAME_BYTES) {
								rx.cur_corrupt = true
								break
							}
							pos += sz
						}
						if pos != len(payload) {
							rx.cur_corrupt = true
						}
					}
				} else if nal_type == 28 {
					// RFC 6184 FU-A
					if len(payload) < 2 {
						rx.cur_corrupt = true
					} else {
						fu_ind := payload[0]
						fu_hdr := payload[1]
						is_start := (fu_hdr & 0x80) != 0
						is_end := (fu_hdr & 0x40) != 0
						orig_type := fu_hdr & 0x1F
						frag := payload[2:]
						if is_start {
							if rx.in_fu || len(frag) == 0 {
								rx.cur_corrupt = true
							} else {
								hdr := (fu_ind & 0xE0) | orig_type
								if !append_start_code(&rx.cur_buf, RTP_MAX_FRAME_BYTES) ||
								   len(rx.cur_buf) + 1 > RTP_MAX_FRAME_BYTES {
									rx.cur_corrupt = true
								} else {
									append(&rx.cur_buf, hdr)
									if !append_bytes_bounded(&rx.cur_buf, frag, RTP_MAX_FRAME_BYTES) {
										rx.cur_corrupt = true
									} else {
										rx.in_fu = !is_end
									}
								}
							}
						} else {
							if !rx.in_fu {
								rx.cur_corrupt = true
							} else if !append_bytes_bounded(&rx.cur_buf, frag, RTP_MAX_FRAME_BYTES) {
								rx.cur_corrupt = true
							} else if is_end {
								rx.in_fu = false
							}
						}
					}
				} else {
					rx.cur_corrupt = true
				}
			}

		case .Unknown:
			rx.cur_corrupt = true
		}
	}

	if slot.marker {
		flush_current_frame(rx, out_frames, need_pli)
	}
}

@(private)
drain_contiguous_slots :: proc(rx: ^Video_Rtp_Receiver, out_frames: ^[dynamic]Assembled_Video_Frame, need_pli: ^bool) {
	for rx.next_seq <= rx.highest_seq {
		idx := rx.next_seq & RTP_REORDER_MASK
		slot := &rx.slots[idx]
		if !slot.occupied || slot.ext_seq != rx.next_seq {
			break
		}
		depacketize_contiguous_packet(rx, slot, out_frames, need_pli)
		delete(slot.payload, rx.allocator)
		slot^ = {}
		delete_key(&rx.nacks, rx.next_seq)
		rx.next_seq += 1
	}
	if rx.next_seq > rx.highest_seq {
		rx.wait_since = {}
	}
}

@(private)
build_rtcp_nack :: proc(rx: ^Video_Rtp_Receiver, now: time.Tick, immediate_only: bool, out_buf: []u8) -> int {
	if rx.media_ssrc == 0 || len(rx.nacks) == 0 || len(out_buf) < 16 { return 0 }

	candidates := make([dynamic]u64, context.temp_allocator)
	for seq, &entry in rx.nacks {
		if seq < rx.next_seq || seq >= rx.highest_seq { continue }
		if immediate_only {
			if entry.sent_count == 0 && rx.highest_seq >= seq + 2 {
				append(&candidates, seq)
			}
		} else {
			if entry.sent_count == 0 {
				if time.tick_diff(entry.first_seen, now) >= RTP_NACK_INITIAL_DELAY {
					append(&candidates, seq)
				}
			} else if entry.sent_count < RTP_NACK_MAX_RETRIES {
				if time.tick_diff(entry.last_sent, now) >= RTP_NACK_RETRY_INTERVAL {
					append(&candidates, seq)
				}
			}
		}
	}
	if len(candidates) == 0 { return 0 }

	slice.sort(candidates[:])

	max_fcis := min(16, (len(out_buf) - 12) / 4)
	if max_fcis <= 0 { return 0 }

	fci_count := 0
	cur_pid: u64 = 0
	cur_blp: u16 = 0
	has_fci := false

	write_fci :: proc(buf: []u8, idx: int, pid: u16, blp: u16) {
		off := 12 + idx * 4
		buf[off + 0] = u8(pid >> 8)
		buf[off + 1] = u8(pid & 0xFF)
		buf[off + 2] = u8(blp >> 8)
		buf[off + 3] = u8(blp & 0xFF)
	}

	for seq in candidates {
		if !has_fci {
			cur_pid = seq
			cur_blp = 0
			has_fci = true
		} else if seq > cur_pid && seq - cur_pid <= 16 {
			cur_blp |= u16(1) << u16(seq - cur_pid - 1)
		} else {
			write_fci(out_buf, fci_count, u16(cur_pid & 0xFFFF), cur_blp)
			fci_count += 1
			if fci_count >= max_fcis {
				has_fci = false
				break
			}
			cur_pid = seq
			cur_blp = 0
		}

		if entry, ok := &rx.nacks[seq]; ok {
			entry.last_sent = now
			entry.sent_count += 1
		}
	}
	if has_fci && fci_count < max_fcis {
		write_fci(out_buf, fci_count, u16(cur_pid & 0xFFFF), cur_blp)
		fci_count += 1
	}
	if fci_count == 0 { return 0 }

	// RFC 4585 Generic NACK: V=2, P=0, FMT=1 -> 0x81, PT=205 -> 0xCD.
	rtcp_len := u16(2 + fci_count)
	sender := rx.local_ssrc != 0 ? rx.local_ssrc : 1
	media := rx.media_ssrc
	out_buf[0] = 0x81
	out_buf[1] = 205
	out_buf[2] = u8(rtcp_len >> 8)
	out_buf[3] = u8(rtcp_len & 0xFF)
	out_buf[4] = u8(sender >> 24)
	out_buf[5] = u8(sender >> 16)
	out_buf[6] = u8(sender >> 8)
	out_buf[7] = u8(sender)
	out_buf[8] = u8(media >> 24)
	out_buf[9] = u8(media >> 16)
	out_buf[10] = u8(media >> 8)
	out_buf[11] = u8(media)
	return 12 + fci_count * 4
}

video_rtp_push_packet :: proc(
	rx: ^Video_Rtp_Receiver,
	raw_rtp: []u8,
	now: time.Tick,
	out_frames: ^[dynamic]Assembled_Video_Frame,
	out_nack_buf: []u8,
) -> (nack_len: int, need_pli: bool) {
	if rx == nil { return 0, false }

	seq, ts, ssrc, pt, marker, payload, ok := parse_rtp_packet(raw_rtp)
	if !ok { return 0, false }

	is_rtx := false
	for i := 0; i < rx.rtx_count; i += 1 {
		if rx.rtx_map[i].rtx_pt == pt {
			if len(payload) < 2 {
				return 0, false
			}
			seq = (u16(payload[0]) << 8) | u16(payload[1])
			payload = payload[2:]
			pt = rx.rtx_map[i].apt
			is_rtx = true
			break
		}
	}
	if len(payload) == 0 { return 0, false }
	if video_rtp_codec_for_pt(rx, pt) == .Unknown {
		return 0, false
	}
	if !is_rtx {
		rx.media_ssrc = ssrc
	}

	if !rx.initialized {
		rx.initialized = true
		ext_seq := u64(seq) + (1 << 16) // Leave room above 0 for safe signed wraparound diffs.
		rx.next_seq = ext_seq
		rx.highest_seq = ext_seq
		rx.stream_discontinuity = true
		need_pli = true

		slot := &rx.slots[ext_seq & RTP_REORDER_MASK]
		buf := make([]u8, len(payload), rx.allocator)
		copy(buf, payload)
		slot^ = Rtp_Slot{occupied = true, ext_seq = ext_seq, ts = ts, marker = marker, pt = pt, payload = buf}
		drain_contiguous_slots(rx, out_frames, &need_pli)
		return 0, need_pli
	}

	diff := i16(seq - u16(rx.highest_seq & 0xFFFF))
	ext_seq_i := i64(rx.highest_seq) + i64(diff)
	if ext_seq_i < 0 { return 0, false }
	ext_seq := u64(ext_seq_i)

	if ext_seq < rx.next_seq {
		// Late duplicate/reordered packet behind already-delivered frontier.
		return 0, false
	}

	if ext_seq >= rx.next_seq + RTP_REORDER_CAP {
		// Ring buffer jump -> reset buffer and resync on a fresh keyframe.
		for i := 0; i < RTP_REORDER_CAP; i += 1 {
			if rx.slots[i].occupied {
				delete(rx.slots[i].payload, rx.allocator)
				rx.slots[i] = {}
			}
		}
		clear(&rx.nacks)
		reset_assembly_buffer(rx)
		rx.stream_discontinuity = true
		rx.next_seq = ext_seq
		rx.highest_seq = ext_seq
		rx.wait_since = {}
		need_pli = true
	} else if ext_seq > rx.highest_seq {
		if ext_seq > rx.highest_seq + 1 {
			for m := rx.highest_seq + 1; m < ext_seq; m += 1 {
				if len(rx.nacks) >= RTP_REORDER_CAP { break }
				if !(m in rx.nacks) {
					rx.nacks[m] = Nack_Entry{first_seen = now}
				}
			}
			if rx.wait_since._nsec == 0 {
				rx.wait_since = now
			}
		}
		rx.highest_seq = ext_seq
	}

	delete_key(&rx.nacks, ext_seq)
	idx := ext_seq & RTP_REORDER_MASK
	slot := &rx.slots[idx]
	if slot.occupied {
		if slot.ext_seq == ext_seq {
			return 0, need_pli
		}
		delete(slot.payload, rx.allocator)
		slot^ = {}
	}
	buf := make([]u8, len(payload), rx.allocator)
	copy(buf, payload)
	slot^ = Rtp_Slot{
		occupied = true,
		ext_seq  = ext_seq,
		ts       = ts,
		marker   = marker,
		pt       = pt,
		payload  = buf,
	}

	prev_next := rx.next_seq
	drain_contiguous_slots(rx, out_frames, &need_pli)
	if rx.next_seq <= rx.highest_seq {
		if rx.next_seq != prev_next || rx.wait_since._nsec == 0 {
			rx.wait_since = now
		}
	}

	nack_len = build_rtcp_nack(rx, now, true, out_nack_buf)
	return nack_len, need_pli
}

video_rtp_poll :: proc(
	rx: ^Video_Rtp_Receiver,
	now: time.Tick,
	out_frames: ^[dynamic]Assembled_Video_Frame,
	out_nack_buf: []u8,
) -> (nack_len: int, need_pli: bool) {
	if rx == nil || !rx.initialized || rx.next_seq > rx.highest_seq {
		return 0, false
	}

	if rx.wait_since._nsec != 0 && time.tick_diff(rx.wait_since, now) >= RTP_REORDER_TIMEOUT {
		// Unrecoverable gap: drop broken in-flight frame, skip missing sequence numbers, request PLI, and resume from next available slot.
		reset_assembly_buffer(rx)
		rx.stream_discontinuity = true
		need_pli = true

		skipped_to := rx.highest_seq + 1
		for s := rx.next_seq + 1; s <= rx.highest_seq; s += 1 {
			delete_key(&rx.nacks, s)
			slot := &rx.slots[s & RTP_REORDER_MASK]
			if slot.occupied && slot.ext_seq == s {
				skipped_to = s
				break
			}
		}
		delete_key(&rx.nacks, rx.next_seq)
		rx.next_seq = skipped_to
		drain_contiguous_slots(rx, out_frames, &need_pli)
		if rx.next_seq <= rx.highest_seq {
			rx.wait_since = now
		} else {
			rx.wait_since = {}
		}
	}

	nack_len = build_rtcp_nack(rx, now, false, out_nack_buf)
	return nack_len, need_pli
}

// ============================================================================
// Outgoing RFC 7798 (H.265) / RFC 6184 (H.264) Packetizer
// ============================================================================

@(private)
write_rtp_packet :: proc(
	out_packets: ^[dynamic][]u8,
	allocator: runtime.Allocator,
	pt: u8,
	marker: bool,
	seq: ^u16,
	ts: u32,
	ssrc: u32,
	parts: ..[]u8,
) {
	total := 12
	for p in parts { total += len(p) }
	pkt := make([]u8, total, allocator)
	pkt[0] = 0x80 // V=2, P=0, X=0, CC=0
	pkt[1] = (marker ? 0x80 : 0x00) | (pt & 0x7F)
	s := seq^
	seq^ = s + 1
	pkt[2] = u8(s >> 8)
	pkt[3] = u8(s & 0xFF)
	pkt[4] = u8(ts >> 24)
	pkt[5] = u8(ts >> 16)
	pkt[6] = u8(ts >> 8)
	pkt[7] = u8(ts)
	pkt[8] = u8(ssrc >> 24)
	pkt[9] = u8(ssrc >> 16)
	pkt[10] = u8(ssrc >> 8)
	pkt[11] = u8(ssrc)
	off := 12
	for p in parts {
		if len(p) > 0 {
			copy(pkt[off:off + len(p)], p)
			off += len(p)
		}
	}
	append(out_packets, pkt)
}

@(private)
split_annex_b_nalus :: proc(annex_b: []u8, allocator := context.temp_allocator) -> [dynamic][]u8 {
	nalus := make([dynamic][]u8, allocator)
	n := len(annex_b)
	i := 0
	nal_start := -1

	for i < n {
		sc_len := 0
		if i + 3 <= n && annex_b[i] == 0 && annex_b[i + 1] == 0 {
			if annex_b[i + 2] == 1 {
				sc_len = 3
			} else if i + 4 <= n && annex_b[i + 2] == 0 && annex_b[i + 3] == 1 {
				sc_len = 4
			}
		}
		if sc_len > 0 {
			if nal_start >= 0 && i > nal_start {
				append(&nalus, annex_b[nal_start:i])
			}
			i += sc_len
			nal_start = i
			continue
		}
		i += 1
	}
	if nal_start >= 0 && n > nal_start {
		append(&nalus, annex_b[nal_start:n])
	}
	return nalus
}

video_rtp_packetize_annex_b :: proc(
	annex_b: []u8,
	codec: Video_Rtp_Codec,
	pt: u8,
	seq: ^u16,
	ts: u32,
	ssrc: u32,
	max_payload: int = RTP_MAX_PAYLOAD_SIZE,
	allocator := context.allocator,
) -> [dynamic][]u8 {
	pkts := make([dynamic][]u8, allocator)
	if len(annex_b) == 0 || seq == nil || codec == .Unknown {
		return pkts
	}
	nalus := split_annex_b_nalus(annex_b, context.temp_allocator)
	if len(nalus) == 0 {
		return pkts
	}
	mtu := max(max_payload, 256)

	for nal, ni in nalus {
		is_last_nal := ni == len(nalus) - 1
		if len(nal) <= mtu {
			write_rtp_packet(&pkts, allocator, pt, is_last_nal, seq, ts, ssrc, nal)
			continue
		}

		switch codec {
		case .Hevc:
			if len(nal) <= 2 {
				write_rtp_packet(&pkts, allocator, pt, is_last_nal, seq, ts, ssrc, nal)
				continue
			}
			orig_type := (nal[0] >> 1) & 0x3F
			pl_hdr := [2]u8{(nal[0] & 0x81) | (49 << 1), nal[1]}
			body := nal[2:]
			chunk_cap := mtu - 3
			off := 0
			for off < len(body) {
				end := min(off + chunk_cap, len(body))
				first := off == 0
				last := end == len(body)
				fu_hdr := orig_type | (first ? u8(0x80) : 0) | (last ? u8(0x40) : 0)
				hdr := [3]u8{pl_hdr[0], pl_hdr[1], fu_hdr}
				write_rtp_packet(&pkts, allocator, pt, is_last_nal && last, seq, ts, ssrc, hdr[:], body[off:end])
				off = end
			}

		case .H264:
			if len(nal) <= 1 {
				write_rtp_packet(&pkts, allocator, pt, is_last_nal, seq, ts, ssrc, nal)
				continue
			}
			orig_type := nal[0] & 0x1F
			fu_ind := (nal[0] & 0xE0) | 28
			body := nal[1:]
			chunk_cap := mtu - 2
			off := 0
			for off < len(body) {
				end := min(off + chunk_cap, len(body))
				first := off == 0
				last := end == len(body)
				fu_hdr := orig_type | (first ? u8(0x80) : 0) | (last ? u8(0x40) : 0)
				hdr := [2]u8{fu_ind, fu_hdr}
				write_rtp_packet(&pkts, allocator, pt, is_last_nal && last, seq, ts, ssrc, hdr[:], body[off:end])
				off = end
			}

		case .Unknown:
		}
	}

	return pkts
}
