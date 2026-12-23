package psnet

import "core:strconv"
import "core:strings"
import "core:sync"
import win "core:sys/windows"

foreign import winhttp_sys "system:Winhttp.lib"

WINHTTP_OPTION_DISABLE_FEATURE            :: 63
WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET      :: 114
WINHTTP_OPTION_WEB_SOCKET_KEEPALIVE       :: 116
WINHTTP_DISABLE_REDIRECTS                 :: win.DWORD(0x00000002)
WINHTTP_DISABLE_COOKIES                   :: win.DWORD(0x00000001)
WINHTTP_QUERY_CONTENT_LENGTH              :: win.DWORD(5)

WINHTTP_WEB_SOCKET_BUFFER_TYPE :: enum win.DWORD {
	BINARY_MESSAGE  = 0,
	BINARY_FRAGMENT = 1,
	UTF8_MESSAGE    = 2,
	UTF8_FRAGMENT   = 3,
	CLOSE           = 4,
}

@(default_calling_convention = "system")
foreign winhttp_sys {
	WinHttpSetOption :: proc(
		hInternet: win.HINTERNET,
		dwOption: win.DWORD,
		lpBuffer: win.LPVOID,
		dwBufferLength: win.DWORD,
	) -> win.BOOL ---

	WinHttpSetTimeouts :: proc(
		hInternet: win.HINTERNET,
		nResolveTimeout: win.c_int,
		nConnectTimeout: win.c_int,
		nSendTimeout: win.c_int,
		nReceiveTimeout: win.c_int,
	) -> win.BOOL ---

	WinHttpAddRequestHeaders :: proc(
		hRequest: win.HINTERNET,
		lpszHeaders: win.LPCWSTR,
		dwHeadersLength: win.DWORD,
		dwModifiers: win.DWORD,
	) -> win.BOOL ---

	WinHttpWebSocketCompleteUpgrade :: proc(
		hRequest: win.HINTERNET,
		pContext: win.DWORD_PTR,
	) -> win.HINTERNET ---

	WinHttpWebSocketSend :: proc(
		hWebSocket: win.HINTERNET,
		eBufferType: WINHTTP_WEB_SOCKET_BUFFER_TYPE,
		pvBuffer: win.LPVOID,
		dwBufferLength: win.DWORD,
	) -> win.DWORD ---

	WinHttpWebSocketReceive :: proc(
		hWebSocket: win.HINTERNET,
		pvBuffer: win.LPVOID,
		dwBufferLength: win.DWORD,
		pdwBytesRead: ^win.DWORD,
		peBufferType: ^WINHTTP_WEB_SOCKET_BUFFER_TYPE,
	) -> win.DWORD ---

	WinHttpWebSocketShutdown :: proc(
		hWebSocket: win.HINTERNET,
		usStatus: u16,
		pvReason: win.LPVOID,
		dwReasonLength: win.DWORD,
	) -> win.DWORD ---

	WinHttpWebSocketClose :: proc(
		hWebSocket: win.HINTERNET,
		usStatus: u16,
		pvReason: win.LPVOID,
		dwReasonLength: win.DWORD,
	) -> win.DWORD ---

	WinHttpWebSocketQueryCloseStatus :: proc(
		hWebSocket: win.HINTERNET,
		pusStatus: ^u16,
		pvReason: win.LPVOID,
		dwReasonLength: win.DWORD,
		pdwReasonLengthConsumed: ^win.DWORD,
	) -> win.DWORD ---
}

Parsed_Url :: struct {
	scheme: string,
	host:   string,
	port:   u16,
	path:   string,
	secure: bool,
}

parse_url :: proc(raw: string, allocator := context.temp_allocator) -> (u: Parsed_Url, ok: bool) {
	scheme_end := strings.index(raw, "://")
	if scheme_end <= 0 {
		return {}, false
	}
	u.scheme = strings.to_lower(raw[:scheme_end], allocator)
	rest := raw[scheme_end + 3:]
	switch u.scheme {
	case "https", "wss":
		u.secure = true
		u.port = 443
	case "http", "ws":
		u.secure = false
		u.port = 80
	case:
		return {}, false
	}

	slash := strings.index_byte(rest, '/')
	authority := slash >= 0 ? rest[:slash] : rest
	path_part := slash >= 0 ? rest[slash:] : "/"
	if len(authority) == 0 || strings.contains_any(authority, "@#?") {
		return {}, false
	}

	if strings.has_prefix(authority, "[") {
		rb := strings.index_byte(authority, ']')
		if rb <= 1 { return {}, false }
		u.host = strings.clone(authority[1:rb], allocator)
		after := authority[rb + 1:]
		if len(after) > 0 {
			if after[0] != ':' { return {}, false }
			p, pok := strconv.parse_u64(after[1:])
			if !pok || p == 0 || p > 65535 { return {}, false }
			u.port = u16(p)
		}
	} else {
		colon := strings.last_index_byte(authority, ':')
		if colon >= 0 {
			u.host = strings.clone(authority[:colon], allocator)
			p, pok := strconv.parse_u64(authority[colon + 1:])
			if !pok || p == 0 || p > 65535 { return {}, false }
			u.port = u16(p)
		} else {
			u.host = strings.clone(authority, allocator)
		}
	}
	if len(u.host) == 0 {
		return {}, false
	}
	u.path = strings.clone(path_part, allocator)
	return u, true
}

Http_Header :: struct {
	name:  string,
	value: string,
}

Http_Progress_Proc :: #type proc(received: u64, total: u64, userdata: rawptr)

Http_Response :: struct {
	status_code: u32,
	body:        []u8,
}

http_request :: proc(
	method: string,
	raw_url: string,
	headers: []Http_Header = nil,
	body: []u8 = nil,
	timeout_ms: i32 = 30_000,
	allow_redirects: bool = true,
	allocator := context.allocator,
	on_progress: Http_Progress_Proc = nil,
	progress_userdata: rawptr = nil,
) -> (resp: Http_Response, ok: bool) {
	u, uok := parse_url(raw_url, context.temp_allocator)
	if !uok {
		return {}, false
	}

	agent_w := win.utf8_to_wstring("P2PShare/1.0", context.temp_allocator)
	session := win.WinHttpOpen(agent_w, win.WINHTTP_ACCESS_TYPE_NO_PROXY, nil, nil, 0)
	if session == nil {
		session = win.WinHttpOpen(agent_w, win.WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nil, nil, 0)
	}
	if session == nil {
		return {}, false
	}
	defer win.WinHttpCloseHandle(session)

	_ = WinHttpSetTimeouts(session, timeout_ms, timeout_ms, timeout_ms, timeout_ms)

	host_w := win.utf8_to_wstring(u.host, context.temp_allocator)
	conn := win.WinHttpConnect(session, host_w, u.port, 0)
	if conn == nil {
		return {}, false
	}
	defer win.WinHttpCloseHandle(conn)

	flags := u.secure ? win.DWORD(win.WINHTTP_FLAG_SECURE) : 0
	method_w := win.utf8_to_wstring(method, context.temp_allocator)
	path_w := win.utf8_to_wstring(u.path, context.temp_allocator)
	req := win.WinHttpOpenRequest(conn, method_w, path_w, nil, nil, nil, flags)
	if req == nil {
		return {}, false
	}
	defer win.WinHttpCloseHandle(req)

	disable := WINHTTP_DISABLE_COOKIES
	if !allow_redirects {
		disable |= WINHTTP_DISABLE_REDIRECTS
	}
	_ = WinHttpSetOption(req, WINHTTP_OPTION_DISABLE_FEATURE, &disable, size_of(disable))

	if len(headers) > 0 {
		hb := strings.builder_make(0, 256, context.temp_allocator)
		for h in headers {
			strings.write_string(&hb, h.name)
			strings.write_string(&hb, ": ")
			strings.write_string(&hb, h.value)
			strings.write_string(&hb, "\r\n")
		}
		hw := win.utf8_to_wstring(strings.to_string(hb), context.temp_allocator)
		if !WinHttpAddRequestHeaders(req, hw, ~win.DWORD(0), 0x20000000) {
			return {}, false
		}
	}

	opt_ptr := len(body) > 0 ? win.LPVOID(raw_data(body)) : nil
	opt_len := win.DWORD(len(body))
	if !win.WinHttpSendRequest(req, nil, 0, opt_ptr, opt_len, opt_len, 0) {
		return {}, false
	}
	if !win.WinHttpReceiveResponse(req, nil) {
		return {}, false
	}

	status: win.DWORD
	status_size := win.DWORD(size_of(status))
	if !win.WinHttpQueryHeaders(
		req,
		win.WINHTTP_QUERY_STATUS_CODE | win.WINHTTP_QUERY_FLAG_NUMBER,
		nil,
		&status,
		&status_size,
		nil,
	) {
		return {}, false
	}
	resp.status_code = u32(status)

	content_len: u64 = 0
	cl_val: win.DWORD = 0
	cl_size := win.DWORD(size_of(cl_val))
	if win.WinHttpQueryHeaders(
		req,
		WINHTTP_QUERY_CONTENT_LENGTH | win.WINHTTP_QUERY_FLAG_NUMBER,
		nil,
		&cl_val,
		&cl_size,
		nil,
	) {
		content_len = u64(cl_val)
	}

	buf: [dynamic]u8
	buf.allocator = allocator
	if content_len > 0 && content_len <= 256 * 1024 * 1024 {
		reserve(&buf, int(content_len))
	}
	chunk: [16384]u8
	for {
		read: win.DWORD
		if !win.WinHttpReadData(req, &chunk[0], u32(len(chunk)), &read) {
			delete(buf)
			return {}, false
		}
		if read == 0 {
			break
		}
		append(&buf, ..chunk[:read])
		if on_progress != nil {
			on_progress(u64(len(buf)), content_len, progress_userdata)
		}
	}
	resp.body = buf[:]
	return resp, true
}

Ws_Client :: struct {
	session: win.HINTERNET,
	conn:    win.HINTERNET,
	ws:      win.HINTERNET,
	send_mu: sync.Mutex,
	closed:  bool,
}

Ws_Cancel :: struct {
	mu:        sync.Mutex,
	req:       win.HINTERNET,
	cancelled: bool,
}

ws_cancel_reset :: proc(c: ^Ws_Cancel) {
	if c == nil { return }
	sync.mutex_lock(&c.mu)
	c.cancelled = false
	c.req = nil
	sync.mutex_unlock(&c.mu)
}

ws_cancel_trigger :: proc(c: ^Ws_Cancel) {
	if c == nil { return }
	sync.mutex_lock(&c.mu)
	c.cancelled = true
	req := c.req
	c.req = nil
	sync.mutex_unlock(&c.mu)
	if req != nil {
		win.WinHttpCloseHandle(req)
	}
}

ws_connect :: proc(raw_url: string, headers: []Http_Header, timeout_ms: i32 = 8000, cancel: ^Ws_Cancel = nil) -> (client: ^Ws_Client, status_code: u32, ok: bool) {
	u, uok := parse_url(raw_url, context.temp_allocator)
	if !uok || (u.scheme != "wss" && u.scheme != "ws") {
		return nil, 0, false
	}
	if cancel != nil && sync.atomic_load(&cancel.cancelled) { return nil, 0, false }

	agent_w := win.utf8_to_wstring("P2PShare/1.0", context.temp_allocator)
	session := win.WinHttpOpen(agent_w, win.WINHTTP_ACCESS_TYPE_NO_PROXY, nil, nil, 0)
	if session == nil {
		session = win.WinHttpOpen(agent_w, win.WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nil, nil, 0)
	}
	if session == nil {
		return nil, 0, false
	}

	// Bound handshake receive timeout so a stalled upgrade never hangs forever.
	_ = WinHttpSetTimeouts(session, timeout_ms, timeout_ms, timeout_ms, timeout_ms)

	host_w := win.utf8_to_wstring(u.host, context.temp_allocator)
	conn := win.WinHttpConnect(session, host_w, u.port, 0)
	if conn == nil {
		win.WinHttpCloseHandle(session)
		return nil, 0, false
	}

	flags := u.secure ? win.DWORD(win.WINHTTP_FLAG_SECURE) : 0
	get_w := win.utf8_to_wstring("GET", context.temp_allocator)
	path_w := win.utf8_to_wstring(u.path, context.temp_allocator)
	req := win.WinHttpOpenRequest(conn, get_w, path_w, nil, nil, nil, flags)
	if req == nil {
		win.WinHttpCloseHandle(conn)
		win.WinHttpCloseHandle(session)
		return nil, 0, false
	}

	if !WinHttpSetOption(req, WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET, nil, 0) {
		win.WinHttpCloseHandle(req)
		win.WinHttpCloseHandle(conn)
		win.WinHttpCloseHandle(session)
		return nil, 0, false
	}

	// Disable WinHTTP's internal WebSocket keepalive timer (INFINITE); the app sends
	// explicit 10s text "ping" heartbeats, and WinHTTP's unsolicited keepalive frames
	// can collide with synchronous WinHttpWebSocketSend and trigger error 12030.
	keepalive_off := ~win.DWORD(0)
	_ = WinHttpSetOption(req, WINHTTP_OPTION_WEB_SOCKET_KEEPALIVE, &keepalive_off, size_of(keepalive_off))

	if len(headers) > 0 {
		hb := strings.builder_make(0, 512, context.temp_allocator)
		for h in headers {
			strings.write_string(&hb, h.name)
			strings.write_string(&hb, ": ")
			strings.write_string(&hb, h.value)
			strings.write_string(&hb, "\r\n")
		}
		hw := win.utf8_to_wstring(strings.to_string(hb), context.temp_allocator)
		if !WinHttpAddRequestHeaders(req, hw, ~win.DWORD(0), 0x20000000) {
			win.WinHttpCloseHandle(req)
			win.WinHttpCloseHandle(conn)
			win.WinHttpCloseHandle(session)
			return nil, 0, false
		}
	}

	if cancel != nil {
		sync.mutex_lock(&cancel.mu)
		if cancel.cancelled {
			sync.mutex_unlock(&cancel.mu)
			win.WinHttpCloseHandle(req)
			win.WinHttpCloseHandle(conn)
			win.WinHttpCloseHandle(session)
			return nil, 0, false
		}
		cancel.req = req
		sync.mutex_unlock(&cancel.mu)
	}

	sent := win.WinHttpSendRequest(req, nil, 0, nil, 0, 0, 0) && win.WinHttpReceiveResponse(req, nil)

	req_still_owned := true
	if cancel != nil {
		sync.mutex_lock(&cancel.mu)
		if cancel.req == req {
			cancel.req = nil
		} else {
			// ws_cancel_trigger already closed req to abort the blocking call.
			req_still_owned = false
		}
		sync.mutex_unlock(&cancel.mu)
	}

	if !sent || !req_still_owned {
		if req_still_owned { win.WinHttpCloseHandle(req) }
		win.WinHttpCloseHandle(conn)
		win.WinHttpCloseHandle(session)
		return nil, 0, false
	}

	status: win.DWORD
	status_size := win.DWORD(size_of(status))
	if win.WinHttpQueryHeaders(
		req,
		win.WINHTTP_QUERY_STATUS_CODE | win.WINHTTP_QUERY_FLAG_NUMBER,
		nil,
		&status,
		&status_size,
		nil,
	) {
		status_code = u32(status)
	}
	if status_code != 101 {
		win.WinHttpCloseHandle(req)
		win.WinHttpCloseHandle(conn)
		win.WinHttpCloseHandle(session)
		return nil, status_code, false
	}

	ws := WinHttpWebSocketCompleteUpgrade(req, 0)
	win.WinHttpCloseHandle(req)
	if ws == nil {
		win.WinHttpCloseHandle(conn)
		win.WinHttpCloseHandle(session)
		return nil, status_code, false
	}
	_ = WinHttpSetOption(ws, WINHTTP_OPTION_WEB_SOCKET_KEEPALIVE, &keepalive_off, size_of(keepalive_off))
	// Upgraded WebSocket receives indefinitely; heartbeat thread enforces liveness.
	_ = WinHttpSetTimeouts(ws, 0, 0, timeout_ms, 0)

	client = new(Ws_Client)
	client.session = session
	client.conn = conn
	client.ws = ws
	return client, status_code, true
}

ws_send_text :: proc(client: ^Ws_Client, text: string) -> bool {
	if client == nil { return false }
	sync.mutex_lock(&client.send_mu)
	defer sync.mutex_unlock(&client.send_mu)
	if client.closed || client.ws == nil {
		return false
	}
	ptr := len(text) > 0 ? win.LPVOID(raw_data(text)) : nil
	err := WinHttpWebSocketSend(client.ws, .UTF8_MESSAGE, ptr, win.DWORD(len(text)))
	return err == 0
}

ws_recv_text :: proc(
	client: ^Ws_Client,
	max_bytes := 65536,
	allocator := context.allocator,
) -> (msg: string, remote_closed: bool, close_code: u16, win_err: u32, ok: bool) {
	if client == nil || client.ws == nil {
		return "", false, 0, 0, false
	}
	buf := make([dynamic]u8, 0, 1024, allocator)
	chunk: [4096]u8

	for {
		read: win.DWORD
		btype: WINHTTP_WEB_SOCKET_BUFFER_TYPE
		err := WinHttpWebSocketReceive(client.ws, &chunk[0], u32(len(chunk)), &read, &btype)
		if err != 0 {
			delete(buf)
			return "", false, 0, u32(err), false
		}
		switch btype {
		case .CLOSE:
			reason_buf: [128]u8
			reason_len: win.DWORD
			_ = WinHttpWebSocketQueryCloseStatus(client.ws, &close_code, &reason_buf[0], u32(len(reason_buf)), &reason_len)
			delete(buf)
			return "", true, close_code, 0, false
		case .UTF8_FRAGMENT:
			if len(buf) + int(read) > max_bytes {
				delete(buf)
				return "", false, 0, 0, false
			}
			append(&buf, ..chunk[:read])
		case .UTF8_MESSAGE:
			if len(buf) + int(read) > max_bytes {
				delete(buf)
				return "", false, 0, 0, false
			}
			append(&buf, ..chunk[:read])
			return string(buf[:]), false, 0, 0, true
		case .BINARY_FRAGMENT:
			// Signaling only uses UTF-8 text; drain unexpected binary frame without storing.
			continue
		case .BINARY_MESSAGE:
			clear(&buf)
			continue
		}
	}
}

ws_close :: proc(client: ^Ws_Client) {
	if client == nil { return }
	sync.mutex_lock(&client.send_mu)
	if client.closed {
		sync.mutex_unlock(&client.send_mu)
		return
	}
	client.closed = true
	ws := client.ws
	client.ws = nil
	sync.mutex_unlock(&client.send_mu)

	if ws != nil {
		// Close handle directly so a blocked WinHttpWebSocketReceive aborts immediately
		// instead of waiting on a synchronous remote close handshake.
		win.WinHttpCloseHandle(ws)
	}
}

ws_destroy :: proc(client: ^Ws_Client) {
	if client == nil { return }
	ws_close(client)
	if client.conn != nil {
		win.WinHttpCloseHandle(client.conn)
		client.conn = nil
	}
	if client.session != nil {
		win.WinHttpCloseHandle(client.session)
		client.session = nil
	}
	free(client)
}
