package psnet

import "core:crypto/sha2"
import "core:encoding/json"
import "core:fmt"
import "core:strings"

CONTROL_CHANNEL_LABEL :: "p2pshare-preview-v1"

CONTROL_TAG_WATCH          :: u8(1)
CONTROL_TAG_PREVIEW        :: u8(2)
CONTROL_TAG_STREAM_INFO    :: u8(3)
CONTROL_TAG_VIEWER_LIST    :: u8(5)
CONTROL_TAG_AVATAR_HASH    :: u8(6)
CONTROL_TAG_AVATAR_REQUEST :: u8(7)
CONTROL_TAG_AVATAR_DATA    :: u8(8)

MAX_CONTROL_MESSAGE_BYTES :: 49153
MAX_PREVIEW_BYTES         :: 262144
MAX_STREAM_INFO_BYTES     :: 512
MAX_AVATAR_BYTES          :: 49152

Stream_Info :: struct {
	codec:        string `json:"codec"`,
	bitrate_kbps: u32    `json:"bitrate_kbps"`,
}

Control_Message_Kind :: enum {
	Invalid,
	Watch,
	Preview,
	Stream_Info,
	Viewer_List,
	Avatar_Hash,
	Avatar_Request,
	Avatar_Data,
}

Control_Message :: struct {
	kind:        Control_Message_Kind,
	watching:    bool,
	bytes:       []u8,      // Owned slice for Preview / Avatar_Data
	stream_info: Stream_Info,
	viewers:     []string,  // Owned strings + slice for Viewer_List
	hash:        string,    // Owned hex string for Avatar_Hash / Avatar_Request / Avatar_Data
}

destroy_stream_info :: proc(info: ^Stream_Info, allocator := context.allocator) {
	delete(info.codec, allocator)
	info^ = {}
}

destroy_control_message :: proc(msg: ^Control_Message, allocator := context.allocator) {
	delete(msg.bytes, allocator)
	destroy_stream_info(&msg.stream_info, allocator)
	for v in msg.viewers { delete(v, allocator) }
	delete(msg.viewers, allocator)
	delete(msg.hash, allocator)
	msg^ = {}
}

sha256_hex :: proc(data: []u8, allocator := context.allocator) -> string {
	ctx: sha2.Context_256
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, digest[:])

	hex_digits := "0123456789abcdef"
	buf := make([]u8, 64, allocator)
	for b, i in digest {
		buf[i * 2 + 0] = hex_digits[b >> 4]
		buf[i * 2 + 1] = hex_digits[b & 0x0f]
	}
	return string(buf)
}

is_hex_64 :: proc(s: string) -> bool {
	if len(s) != 64 { return false }
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		is_hex := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !is_hex { return false }
	}
	return true
}

encode_watch :: proc(watching: bool, allocator := context.allocator) -> []u8 {
	out := make([]u8, 2, allocator)
	out[0] = CONTROL_TAG_WATCH
	out[1] = watching ? 1 : 0
	return out
}

encode_preview :: proc(jpeg: []u8, allocator := context.allocator) -> ([]u8, bool) {
	if len(jpeg) == 0 || len(jpeg) > MAX_PREVIEW_BYTES {
		return nil, false
	}
	out := make([]u8, len(jpeg) + 1, allocator)
	out[0] = CONTROL_TAG_PREVIEW
	copy(out[1:], jpeg)
	return out, true
}

encode_stream_info :: proc(info: Stream_Info, allocator := context.allocator) -> ([]u8, bool) {
	if info.bitrate_kbps < 100 || info.bitrate_kbps > 50_000 {
		return nil, false
	}
	json_str: string
	if len(info.codec) == 0 {
		json_str = fmt.tprintf(`{{"codec":null,"bitrate_kbps":%d}}`, info.bitrate_kbps)
	} else {
		json_str = fmt.tprintf(`{{"codec":"%s","bitrate_kbps":%d}}`, info.codec, info.bitrate_kbps)
	}
	if len(json_str) + 1 > MAX_STREAM_INFO_BYTES {
		return nil, false
	}
	out := make([]u8, len(json_str) + 1, allocator)
	out[0] = CONTROL_TAG_STREAM_INFO
	copy(out[1:], transmute([]u8)json_str)
	return out, true
}

encode_viewer_list :: proc(viewers: []string, allocator := context.allocator) -> ([]u8, bool) {
	raw, err := json.marshal(viewers, {}, context.temp_allocator)
	if err != nil || len(raw) + 1 > MAX_CONTROL_MESSAGE_BYTES {
		return nil, false
	}
	out := make([]u8, len(raw) + 1, allocator)
	out[0] = CONTROL_TAG_VIEWER_LIST
	copy(out[1:], raw)
	return out, true
}

encode_avatar_hash :: proc(hash_hex: string, allocator := context.allocator) -> ([]u8, bool) {
	if len(hash_hex) != 0 && !is_hex_64(hash_hex) {
		return nil, false
	}
	out := make([]u8, 1 + len(hash_hex), allocator)
	out[0] = CONTROL_TAG_AVATAR_HASH
	if len(hash_hex) > 0 {
		copy(out[1:], transmute([]u8)hash_hex)
	}
	return out, true
}

encode_avatar_request :: proc(hash_hex: string, allocator := context.allocator) -> ([]u8, bool) {
	if !is_hex_64(hash_hex) {
		return nil, false
	}
	out := make([]u8, 65, allocator)
	out[0] = CONTROL_TAG_AVATAR_REQUEST
	copy(out[1:], transmute([]u8)hash_hex)
	return out, true
}

encode_avatar_data :: proc(bytes: []u8, allocator := context.allocator) -> ([]u8, bool) {
	if len(bytes) == 0 || len(bytes) > MAX_AVATAR_BYTES {
		return nil, false
	}
	out := make([]u8, 1 + len(bytes), allocator)
	out[0] = CONTROL_TAG_AVATAR_DATA
	copy(out[1:], bytes)
	return out, true
}

decode_control_message :: proc(raw: []u8, allocator := context.allocator) -> (msg: Control_Message, ok: bool) {
	if len(raw) == 0 {
		return {}, false
	}
	tag := raw[0]
	payload := raw[1:]

	switch tag {
	case CONTROL_TAG_WATCH:
		if len(payload) != 1 || payload[0] > 1 { return {}, false }
		msg.kind = .Watch
		msg.watching = payload[0] == 1
		return msg, true

	case CONTROL_TAG_PREVIEW:
		if len(payload) == 0 || len(payload) > MAX_PREVIEW_BYTES { return {}, false }
		msg.kind = .Preview
		msg.bytes = make([]u8, len(payload), allocator)
		copy(msg.bytes, payload)
		return msg, true

	case CONTROL_TAG_STREAM_INFO:
		if len(raw) > MAX_STREAM_INFO_BYTES { return {}, false }
		info: Stream_Info
		if json.unmarshal(payload, &info, .JSON, allocator) != nil {
			destroy_stream_info(&info, allocator)
			return {}, false
		}
		if info.bitrate_kbps < 100 || info.bitrate_kbps > 50_000 {
			destroy_stream_info(&info, allocator)
			return {}, false
		}
		if len(info.codec) > 0 && info.codec != "h264" && info.codec != "hevc" {
			destroy_stream_info(&info, allocator)
			return {}, false
		}
		msg.kind = .Stream_Info
		msg.stream_info = info
		return msg, true

	case CONTROL_TAG_VIEWER_LIST:
		if len(raw) > MAX_CONTROL_MESSAGE_BYTES { return {}, false }
		viewers: []string
		if json.unmarshal(payload, &viewers, .JSON, allocator) != nil {
			return {}, false
		}
		for v in viewers {
			if len(v) > 128 {
				for item in viewers { delete(item, allocator) }
				delete(viewers, allocator)
				return {}, false
			}
		}
		msg.kind = .Viewer_List
		msg.viewers = viewers
		return msg, true

	case CONTROL_TAG_AVATAR_HASH:
		if len(payload) > 64 { return {}, false }
		h := string(payload)
		if len(h) > 0 && !is_hex_64(h) { return {}, false }
		msg.kind = .Avatar_Hash
		msg.hash = strings.to_lower(h, allocator)
		return msg, true

	case CONTROL_TAG_AVATAR_REQUEST:
		if len(payload) != 64 || !is_hex_64(string(payload)) { return {}, false }
		msg.kind = .Avatar_Request
		msg.hash = strings.to_lower(string(payload), allocator)
		return msg, true

	case CONTROL_TAG_AVATAR_DATA:
		if len(payload) == 0 || len(payload) > MAX_AVATAR_BYTES { return {}, false }
		msg.kind = .Avatar_Data
		msg.bytes = make([]u8, len(payload), allocator)
		copy(msg.bytes, payload)
		msg.hash = sha256_hex(msg.bytes, allocator)
		return msg, true
	}

	_ = fmt.tprint("") // ensure unused warning never triggers if fmt omitted later
	return {}, false
}
