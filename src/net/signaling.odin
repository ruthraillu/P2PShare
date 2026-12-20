package psnet

import "core:crypto"
import "core:crypto/ed25519"
import "core:crypto/sha2"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:strings"

Cloudflare_Invite :: struct {
	version: u8     `json:"version"`,
	secret:  string `json:"secret,omitempty"`,
	server:  string `json:"server"`,
	room:    string `json:"room,omitempty"`,
}

destroy_invite :: proc(inv: ^Cloudflare_Invite, allocator := context.allocator) {
	delete(inv.secret, allocator)
	delete(inv.server, allocator)
	delete(inv.room, allocator)
	inv^ = {}
}

clone_invite :: proc(src: Cloudflare_Invite, allocator := context.allocator) -> Cloudflare_Invite {
	return Cloudflare_Invite{
		version = src.version,
		secret  = strings.clone(src.secret, allocator),
		server  = strings.clone(src.server, allocator),
		room    = strings.clone(src.room, allocator),
	}
}

clean_username :: proc(name: string, allocator := context.allocator) -> string {
	trimmed := strings.trim_space(name)
	b := strings.builder_make(0, 32, allocator)
	count := 0
	for r in trimmed {
		if r < 0x20 || r == 0x7f { continue }
		if count >= 32 { break }
		strings.write_rune(&b, r)
		count += 1
	}
	res := strings.to_string(b)
	if len(res) == 0 {
		delete(res, allocator)
		return strings.clone("Peer", allocator)
	}
	return res
}

canonical_room :: proc(raw: string, allocator := context.allocator) -> (room: string, ok: bool) {
	fields := strings.fields(raw, context.temp_allocator)
	if len(fields) == 0 {
		return "", false
	}
	joined := strings.join(fields, " ", context.temp_allocator)
	lower := strings.to_lower(joined, context.temp_allocator)
	if len(lower) < 3 || len(lower) > 64 {
		return "", false
	}
	for i := 0; i < len(lower); i += 1 {
		c := lower[i]
		allowed := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '_'
		if !allowed {
			return "", false
		}
	}
	return strings.clone(lower, allocator), true
}

validate_signaling_server :: proc(raw: string) -> bool {
	if len(raw) == 0 || len(raw) > 2048 || strings.contains_any(raw, "@#?") {
		return false
	}
	u, ok := parse_url(raw, context.temp_allocator)
	if !ok || u.path != "/" {
		return false
	}
	loopback := u.host == "127.0.0.1" || u.host == "localhost" || u.host == "::1" || u.host == "[::1]"
	return u.scheme == "wss" || (loopback && u.scheme == "ws")
}

invite_named :: proc(server, room: string, allocator := context.allocator) -> (inv: Cloudflare_Invite, ok: bool) {
	if !validate_signaling_server(server) { return {}, false }
	canon, cok := canonical_room(room, allocator)
	if !cok { return {}, false }
	return Cloudflare_Invite{
		version = 7,
		secret  = strings.clone("", allocator),
		server  = strings.clone(strings.trim_right(server, "/"), allocator),
		room    = canon,
	}, true
}

invite_new_secret :: proc(server: string, allocator := context.allocator) -> (inv: Cloudflare_Invite, ok: bool) {
	if !validate_signaling_server(server) { return {}, false }
	raw: [32]u8
	crypto.rand_bytes(raw[:])
	sec, _ := base64.encode(raw[:], base64.ENC_URL_TABLE, allocator, {.No_Padding})
	return Cloudflare_Invite{
		version = 5,
		secret  = sec,
		server  = strings.clone(strings.trim_right(server, "/"), allocator),
		room    = strings.clone("", allocator),
	}, true
}

invite_validate :: proc(inv: ^Cloudflare_Invite, allocator := context.allocator) -> bool {
	if !validate_signaling_server(inv.server) { return false }
	switch inv.version {
	case 5:
		if len(inv.room) != 0 || len(inv.secret) != 43 { return false }
		dec, err := base64.decode(inv.secret, base64.DEC_URL_TABLE, context.temp_allocator, {.No_Padding})
		if err != nil || len(dec) != 32 { return false }
	case 6:
		if len(inv.room) == 0 || len(inv.secret) != 43 { return false }
		dec, err := base64.decode(inv.secret, base64.DEC_URL_TABLE, context.temp_allocator, {.No_Padding})
		if err != nil || len(dec) != 32 { return false }
		canon, cok := canonical_room(inv.room, context.temp_allocator)
		if !cok || canon != inv.room { return false }
		// Upgrade v6 -> v7 (named room without shared secret).
		delete(inv.secret, allocator)
		inv.secret = strings.clone("", allocator)
		inv.version = 7
	case 7:
		if len(inv.room) == 0 || len(inv.secret) != 0 { return false }
		canon, cok := canonical_room(inv.room, context.temp_allocator)
		if !cok || canon != inv.room { return false }
	case:
		return false
	}
	return true
}

invite_encode :: proc(inv: Cloudflare_Invite, allocator := context.allocator) -> (string, bool) {
	copy_inv := clone_invite(inv, context.temp_allocator)
	if !invite_validate(&copy_inv, context.temp_allocator) {
		return "", false
	}
	raw, err := json.marshal(copy_inv, {}, context.temp_allocator)
	if err != nil { return "", false }
	b64, _ := base64.encode(raw, base64.ENC_URL_TABLE, context.temp_allocator, {.No_Padding})
	return fmt.aprintf("p2pshare://room/%s", b64, allocator = allocator), true
}

invite_parse :: proc(text: string, allocator := context.allocator) -> (inv: Cloudflare_Invite, ok: bool) {
	s := strings.trim_space(text)
	if len(s) > 4096 || !strings.has_prefix(s, "p2pshare://room/") {
		return {}, false
	}
	payload := s[len("p2pshare://room/"):]
	raw, err := base64.decode(payload, base64.DEC_URL_TABLE, context.temp_allocator, {.No_Padding})
	if err != nil {
		return {}, false
	}
	if json.unmarshal(raw, &inv, .JSON, allocator) != nil {
		destroy_invite(&inv, allocator)
		return {}, false
	}
	if !invite_validate(&inv, allocator) {
		destroy_invite(&inv, allocator)
		return {}, false
	}
	return inv, true
}

invite_room_id :: proc(inv: Cloudflare_Invite, allocator := context.allocator) -> (string, bool) {
	if len(inv.room) > 0 {
		msg := fmt.tprintf("P2PShare named room v1:%s", inv.room)
		return sha256_hex(transmute([]u8)msg, allocator), true
	}
	dec, err := base64.decode(inv.secret, base64.DEC_URL_TABLE, context.temp_allocator, {.No_Padding})
	if err != nil { return "", false }
	return sha256_hex(dec, allocator), true
}

build_signaling_connect :: proc(
	inv: Cloudflare_Invite,
	priv_key: ^ed25519.Private_Key,
	peer_id: string,
	session_bytes: [16]u8,
	unix_secs: i64,
	allocator := context.allocator,
	app_version := "",
) -> (url: string, headers: []Http_Header, ok: bool) {
	room_id, rok := invite_room_id(inv, context.temp_allocator)
	if !rok { return "", nil, false }

	sess_bytes := session_bytes
	session_b64, _ := base64.encode(sess_bytes[:], base64.ENC_URL_TABLE, context.temp_allocator, {.No_Padding})
	ts_str := fmt.tprintf("%d", unix_secs)
	named := len(inv.room) > 0

	proof := named \
		? fmt.tprintf("P2PShare signaling v3\n%s\n%s\n%s\n%s", room_id, peer_id, session_b64, ts_str) \
		: fmt.tprintf("P2PShare signaling v1\n%s\n%s\n%s\n%s", room_id, peer_id, session_b64, ts_str)

	sig: [ed25519.SIGNATURE_SIZE]u8
	ed25519.sign(priv_key, transmute([]u8)proof, sig[:])
	sig_b64, _ := base64.encode(sig[:], base64.ENC_URL_TABLE, context.temp_allocator, {.No_Padding})

	base := strings.trim_right(inv.server, "/")
	url = fmt.aprintf("%s/v%d/rooms/%s", base, named ? 3 : 1, room_id, allocator = allocator)

	hdrs := make([dynamic]Http_Header, 0, 6, allocator)
	append(&hdrs, Http_Header{strings.clone("x-p2p-peer", allocator), strings.clone(peer_id, allocator)})
	append(&hdrs, Http_Header{strings.clone("x-p2p-session", allocator), strings.clone(session_b64, allocator)})
	append(&hdrs, Http_Header{strings.clone("x-p2p-timestamp", allocator), strings.clone(ts_str, allocator)})
	append(&hdrs, Http_Header{strings.clone("x-p2p-signature", allocator), strings.clone(sig_b64, allocator)})
	if len(app_version) > 0 {
		append(&hdrs, Http_Header{strings.clone("x-p2p-version", allocator), strings.clone(app_version, allocator)})
	}
	if named {
		append(&hdrs, Http_Header{strings.clone("x-p2p-room", allocator), strings.clone(inv.room, allocator)})
	} else {
		append(&hdrs, Http_Header{strings.clone("authorization", allocator), fmt.aprintf("Bearer %s", inv.secret, allocator = allocator)})
	}
	return url, hdrs[:], true
}

@(private)
write_query_encoded :: proc(b: ^strings.Builder, s: string) {
	hex := "0123456789ABCDEF"
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		unreserved := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
			(ch >= '0' && ch <= '9') || ch == '-' || ch == '_' || ch == '.' || ch == '~'
		if unreserved {
			strings.write_byte(b, ch)
		} else {
			strings.write_byte(b, '%')
			strings.write_byte(b, hex[ch >> 4])
			strings.write_byte(b, hex[ch & 0x0F])
		}
	}
}

// Builds a wss:// URL with query-param auth for libdatachannel's rtcCreateWebSocketEx
// (which does not accept custom HTTP upgrade headers; the Cloudflare Worker supports both).
build_signaling_ws_url :: proc(
	inv: Cloudflare_Invite,
	priv_key: ^ed25519.Private_Key,
	peer_id: string,
	session_bytes: [16]u8,
	unix_secs: i64,
	allocator := context.allocator,
	app_version := "",
) -> (url: string, ok: bool) {
	base_url, hdrs, bok := build_signaling_connect(inv, priv_key, peer_id, session_bytes, unix_secs, context.temp_allocator, app_version)
	if !bok { return "", false }
	defer destroy_http_headers(hdrs, context.temp_allocator)

	b := strings.builder_make(0, len(base_url) + 256, allocator)
	strings.write_string(&b, base_url)
	sep := '?'
	for h in hdrs {
		key: string
		switch h.name {
		case "x-p2p-peer":      key = "peer"
		case "x-p2p-session":   key = "session"
		case "x-p2p-timestamp": key = "ts"
		case "x-p2p-signature": key = "sig"
		case "x-p2p-version":   key = "ver"
		case "x-p2p-room":      key = "room"
		case "authorization":
			key = "token"
		case:
			continue
		}
		val := h.name == "authorization" && strings.has_prefix(h.value, "Bearer ") ? h.value[len("Bearer "):] : h.value
		strings.write_byte(&b, byte(sep))
		sep = '&'
		strings.write_string(&b, key)
		strings.write_byte(&b, '=')
		write_query_encoded(&b, val)
	}
	return strings.to_string(b), true
}

destroy_http_headers :: proc(hdrs: []Http_Header, allocator := context.allocator) {
	for h in hdrs {
		delete(h.name, allocator)
		delete(h.value, allocator)
	}
	delete(hdrs, allocator)
}
