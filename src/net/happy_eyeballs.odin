package psnet

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import win "core:sys/windows"

HAPPY_EYEBALLS_DELAY_MS :: 250

Ws_Connect_Proxy :: struct {
	mu:             sync.Mutex,
	running:        bool,
	wsa_inited:     bool,
	listen_sock:    win.SOCKET,
	port:           u16,
	allowed_host:   string,
	allowed_port:   u16,
	log_fn:         Session_Log_Proc,
	log_userdata:   rawptr,
	accept_thread:  ^thread.Thread,
	active_threads: [dynamic]^thread.Thread,
	allocator:      runtime.Allocator,
}

@(private)
Ws_Proxy_Client_Job :: struct {
	proxy:       ^Ws_Connect_Proxy,
	client_sock: win.SOCKET,
}

@(private)
Resolved_Endpoint :: struct {
	family:  c.int,
	addrlen: c.int,
	storage: win.SOCKADDR_STORAGE_LH,
}

@(private)
In_Flight_Attempt :: struct {
	sock:   win.SOCKET,
	family: c.int,
	ip_str: string,
}

ws_connect_proxy_start :: proc(
	p: ^Ws_Connect_Proxy,
	allowed_host := "",
	allowed_port := u16(0),
	log_fn: Session_Log_Proc = nil,
	log_userdata: rawptr = nil,
	allocator := context.allocator,
) -> bool {
	if p == nil { return false }
	p^ = {}
	p.allocator = allocator
	p.listen_sock = win.INVALID_SOCKET
	p.allowed_host = strings.clone(strings.trim_space(allowed_host), allocator)
	p.allowed_port = allowed_port
	p.log_fn = log_fn
	p.log_userdata = log_userdata
	p.active_threads = make([dynamic]^thread.Thread, allocator)

	wsa_data: win.WSADATA
	if win.WSAStartup(0x0202, &wsa_data) != 0 {
		ws_connect_proxy_cleanup_fields(p)
		return false
	}
	p.wsa_inited = true

	sock := win.socket(win.AF_INET, win.SOCK_STREAM, win.IPPROTO_TCP)
	if sock == win.INVALID_SOCKET {
		ws_connect_proxy_stop(p)
		return false
	}

	bind_addr := win.sockaddr_in{
		sin_family = win.ADDRESS_FAMILY(win.AF_INET),
		sin_port   = 0,
		sin_addr   = {s_addr = u32(win.htonl(win.INADDR_LOOPBACK))},
	}
	if win.bind(sock, (^win.SOCKADDR_STORAGE_LH)(&bind_addr), size_of(win.sockaddr_in)) == win.SOCKET_ERROR {
		_ = win.closesocket(sock)
		ws_connect_proxy_stop(p)
		return false
	}
	if win.listen(sock, 8) == win.SOCKET_ERROR {
		_ = win.closesocket(sock)
		ws_connect_proxy_stop(p)
		return false
	}

	bound: win.SOCKADDR_STORAGE_LH
	bound_len := c.int(size_of(win.SOCKADDR_STORAGE_LH))
	if win.getsockname(sock, &bound, &bound_len) == win.SOCKET_ERROR {
		_ = win.closesocket(sock)
		ws_connect_proxy_stop(p)
		return false
	}
	bound_in := (^win.sockaddr_in)(&bound)
	p.port = u16(bound_in.sin_port)
	if p.port == 0 {
		_ = win.closesocket(sock)
		ws_connect_proxy_stop(p)
		return false
	}

	p.listen_sock = sock
	p.running = true
	p.accept_thread = thread.create_and_start_with_data(p, proc(data: rawptr) {
		ws_proxy_accept_loop((^Ws_Connect_Proxy)(data))
	})
	if p.accept_thread == nil {
		p.running = false
		_ = win.closesocket(sock)
		p.listen_sock = win.INVALID_SOCKET
		ws_connect_proxy_stop(p)
		return false
	}
	return true
}

@(private)
ws_connect_proxy_cleanup_fields :: proc(p: ^Ws_Connect_Proxy) {
	delete(p.allowed_host, p.allocator)
	delete(p.active_threads)
	if p.wsa_inited {
		_ = win.WSACleanup()
	}
	p^ = {}
}

ws_connect_proxy_stop :: proc(p: ^Ws_Connect_Proxy) {
	if p == nil { return }
	sync.mutex_lock(&p.mu)
	p.running = false
	lsock := p.listen_sock
	p.listen_sock = win.INVALID_SOCKET
	sync.mutex_unlock(&p.mu)

	if lsock != win.INVALID_SOCKET {
		_ = win.closesocket(lsock)
	}
	if p.accept_thread != nil {
		thread.join(p.accept_thread)
		thread.destroy(p.accept_thread)
		p.accept_thread = nil
	}

	sync.mutex_lock(&p.mu)
	workers := make([]^thread.Thread, len(p.active_threads), context.temp_allocator)
	copy(workers, p.active_threads[:])
	clear(&p.active_threads)
	sync.mutex_unlock(&p.mu)

	for wt in workers {
		if wt != nil {
			thread.join(wt)
			thread.destroy(wt)
		}
	}
	ws_connect_proxy_cleanup_fields(p)
}

@(private)
ws_proxy_is_running :: proc(p: ^Ws_Connect_Proxy) -> bool {
	if p == nil { return false }
	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	return p.running
}

@(private)
ws_proxy_log :: proc(p: ^Ws_Connect_Proxy, event, detail: string) {
	if p == nil { return }
	sync.mutex_lock(&p.mu)
	fn := p.log_fn
	ud := p.log_userdata
	sync.mutex_unlock(&p.mu)
	if fn != nil {
		fn(ud, event, detail)
	}
}

@(private)
ws_proxy_prune_workers :: proc(p: ^Ws_Connect_Proxy) {
	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	i := 0
	for i < len(p.active_threads) {
		wt := p.active_threads[i]
		if wt != nil && thread.is_done(wt) {
			thread.join(wt)
			thread.destroy(wt)
			ordered_remove(&p.active_threads, i)
		} else {
			i += 1
		}
	}
}

@(private)
ws_proxy_accept_loop :: proc(p: ^Ws_Connect_Proxy) {
	for {
		defer free_all(context.temp_allocator)
		sync.mutex_lock(&p.mu)
		alive := p.running
		lsock := p.listen_sock
		sync.mutex_unlock(&p.mu)
		if !alive || lsock == win.INVALID_SOCKET { break }

		client := win.accept(lsock, nil, nil)
		if client == win.INVALID_SOCKET {
			if !ws_proxy_is_running(p) { break }
			time.sleep(10 * time.Millisecond)
			continue
		}

		nodelay := c.int(1)
		_ = win.setsockopt(client, win.IPPROTO_TCP, win.TCP_NODELAY, &nodelay, size_of(c.int))

		ws_proxy_prune_workers(p)
		job := new(Ws_Proxy_Client_Job, p.allocator)
		job.proxy = p
		job.client_sock = client
		wt := thread.create_and_start_with_data(job, proc(data: rawptr) {
			j := (^Ws_Proxy_Client_Job)(data)
			ws_proxy_handle_client(j.proxy, j.client_sock)
			free(j, j.proxy.allocator)
		})
		if wt == nil {
			_ = win.closesocket(client)
			free(job, p.allocator)
			continue
		}
		sync.mutex_lock(&p.mu)
		if p.running {
			append(&p.active_threads, wt)
			wt = nil
		}
		sync.mutex_unlock(&p.mu)
		if wt != nil {
			thread.join(wt)
			thread.destroy(wt)
		}
	}
}

@(private)
set_socket_nonblocking :: proc(sock: win.SOCKET, nonblocking: bool) -> bool {
	mode := win.c_ulong(nonblocking ? 1 : 0)
	return win.ioctlsocket(sock, transmute(win.c_long)win.FIONBIO, &mode) == 0
}

@(private)
send_all_nonblocking :: proc(sock: win.SOCKET, data: []u8, p: ^Ws_Connect_Proxy, timeout_ms: int) -> bool {
	sent_total := 0
	start := time.tick_now()
	for sent_total < len(data) {
		if !ws_proxy_is_running(p) { return false }
		chunk := data[sent_total:]
		n := win.send(sock, raw_data(chunk), c.int(len(chunk)), 0)
		if n > 0 {
			sent_total += int(n)
			continue
		}
		if n == 0 { return false }
		err := win.WSAGetLastError()
		if err != win.WSAEWOULDBLOCK && err != win.WSAEINTR {
			return false
		}
		elapsed := int(time.duration_milliseconds(time.tick_diff(start, time.tick_now())))
		if elapsed >= timeout_ms { return false }
		pfd := win.WSA_POLLFD{fd = sock, events = win.POLLWRNORM}
		rc := win.WSAPoll(&pfd, 1, c.int(min(50, timeout_ms - elapsed)))
		if rc < 0 || (rc > 0 && (pfd.revents & (win.POLLERR | win.POLLHUP | win.POLLNVAL)) != 0) {
			return false
		}
	}
	return true
}

@(private)
parse_connect_request :: proc(req_head: string) -> (host: string, port: u16, ok: bool) {
	line_end := strings.index(req_head, "\r\n")
	if line_end <= 0 { return "", 0, false }
	line := req_head[:line_end]
	if !strings.has_prefix(line, "CONNECT ") { return "", 0, false }
	rest := line[len("CONNECT "):]
	sp := strings.index_byte(rest, ' ')
	if sp <= 0 { return "", 0, false }
	target := rest[:sp]

	if strings.has_prefix(target, "[") {
		rb := strings.index_byte(target, ']')
		if rb <= 1 || rb + 2 >= len(target) || target[rb + 1] != ':' {
			return "", 0, false
		}
		host = target[1:rb]
		p_val, pok := strconv.parse_u64(target[rb + 2:])
		if !pok || p_val == 0 || p_val > 65535 { return "", 0, false }
		port = u16(p_val)
	} else {
		colon := strings.last_index_byte(target, ':')
		if colon <= 0 || colon + 1 >= len(target) {
			return "", 0, false
		}
		host = target[:colon]
		p_val, pok := strconv.parse_u64(target[colon + 1:])
		if !pok || p_val == 0 || p_val > 65535 { return "", 0, false }
		port = u16(p_val)
	}
	if len(host) == 0 || strings.contains_any(host, " \t\r\n/@#?") {
		return "", 0, false
	}
	return host, port, true
}

@(private)
read_connect_headers :: proc(sock: win.SOCKET, buf: []u8, p: ^Ws_Connect_Proxy, timeout_ms: int) -> (hdr_end: int, total_read: int, ok: bool) {
	start := time.tick_now()
	for total_read < len(buf) {
		if !ws_proxy_is_running(p) { return 0, total_read, false }
		elapsed := int(time.duration_milliseconds(time.tick_diff(start, time.tick_now())))
		if elapsed >= timeout_ms { return 0, total_read, false }

		pfd := win.WSA_POLLFD{fd = sock, events = win.POLLRDNORM}
		rc := win.WSAPoll(&pfd, 1, c.int(min(50, timeout_ms - elapsed)))
		if rc < 0 { return 0, total_read, false }
		if rc == 0 { continue }
		if (pfd.revents & (win.POLLERR | win.POLLHUP | win.POLLNVAL)) != 0 && (pfd.revents & win.POLLRDNORM) == 0 {
			return 0, total_read, false
		}

		n := win.recv(sock, raw_data(buf[total_read:]), c.int(len(buf) - total_read), 0)
		if n <= 0 {
			if n < 0 {
				err := win.WSAGetLastError()
				if err == win.WSAEWOULDBLOCK || err == win.WSAEINTR { continue }
			}
			return 0, total_read, false
		}
		total_read += int(n)
		idx := strings.index(string(buf[:total_read]), "\r\n\r\n")
		if idx >= 0 {
			return idx + 4, total_read, true
		}
	}
	return 0, total_read, false
}

@(private)
format_endpoint_ip :: proc(ep: ^Resolved_Endpoint, allocator := context.temp_allocator) -> string {
	if ep.family == win.AF_INET {
		sa := (^win.sockaddr_in)(&ep.storage)
		b := transmute([4]u8)sa.sin_addr.s_addr
		return fmt.aprintf("%d.%d.%d.%d:%d", b[0], b[1], b[2], b[3], u16(sa.sin_port), allocator = allocator)
	}
	if ep.family == win.AF_INET6 {
		sa := (^win.sockaddr_in6)(&ep.storage)
		b := sa.sin6_addr.s6_addr
		w0 := (u16(b[0]) << 8) | u16(b[1])
		w1 := (u16(b[2]) << 8) | u16(b[3])
		w2 := (u16(b[4]) << 8) | u16(b[5])
		w3 := (u16(b[6]) << 8) | u16(b[7])
		w4 := (u16(b[8]) << 8) | u16(b[9])
		w5 := (u16(b[10]) << 8) | u16(b[11])
		w6 := (u16(b[12]) << 8) | u16(b[13])
		w7 := (u16(b[14]) << 8) | u16(b[15])
		return fmt.aprintf("[%x:%x:%x:%x:%x:%x:%x:%x]:%d", w0, w1, w2, w3, w4, w5, w6, w7, u16(sa.sin6_port), allocator = allocator)
	}
	return strings.clone("unknown", allocator)
}

@(private)
build_happy_eyeballs_candidates :: proc(v6: []Resolved_Endpoint, v4: []Resolved_Endpoint, allocator := context.temp_allocator) -> [dynamic]Resolved_Endpoint {
	out := make([dynamic]Resolved_Endpoint, 0, len(v6) + len(v4), allocator)
	max_len := max(len(v6), len(v4))
	for i := 0; i < max_len; i += 1 {
		if i < len(v6) { append(&out, v6[i]) }
		if i < len(v4) { append(&out, v4[i]) }
	}
	return out
}

@(private)
resolve_happy_eyeballs_candidates :: proc(host: string, port: u16, allocator := context.temp_allocator) -> [dynamic]Resolved_Endpoint {
	hints := win.ADDRINFOA{
		ai_family   = win.AF_UNSPEC,
		ai_socktype = win.SOCK_STREAM,
		ai_protocol = win.IPPROTO_TCP,
	}
	host_c := strings.clone_to_cstring(host, context.temp_allocator)
	port_c := strings.clone_to_cstring(fmt.tprintf("%d", port), context.temp_allocator)
	res: ^win.ADDRINFOA
	if win.getaddrinfo(host_c, port_c, &hints, &res) != 0 || res == nil {
		return make([dynamic]Resolved_Endpoint, allocator)
	}
	defer win.freeaddrinfo(res)

	v6 := make([dynamic]Resolved_Endpoint, context.temp_allocator)
	v4 := make([dynamic]Resolved_Endpoint, context.temp_allocator)
	for cur := res; cur != nil; cur = cur.ai_next {
		if cur.ai_addr == nil { continue }
		if cur.ai_family == win.AF_INET6 && cur.ai_addrlen >= size_of(win.sockaddr_in6) {
			ep := Resolved_Endpoint{family = win.AF_INET6, addrlen = size_of(win.sockaddr_in6)}
			mem.copy(&ep.storage, cur.ai_addr, size_of(win.sockaddr_in6))
			append(&v6, ep)
		} else if cur.ai_family == win.AF_INET && cur.ai_addrlen >= size_of(win.sockaddr_in) {
			ep := Resolved_Endpoint{family = win.AF_INET, addrlen = size_of(win.sockaddr_in)}
			mem.copy(&ep.storage, cur.ai_addr, size_of(win.sockaddr_in))
			append(&v4, ep)
		}
	}
	return build_happy_eyeballs_candidates(v6[:], v4[:], allocator)
}

@(private)
close_all_in_flight :: proc(in_flight: ^[dynamic]In_Flight_Attempt, skip_idx := -1) {
	for att, i in in_flight^ {
		if i == skip_idx { continue }
		if att.sock != win.INVALID_SOCKET {
			_ = win.closesocket(att.sock)
		}
	}
	clear(in_flight)
}

// RFC 8305 Happy Eyeballs v2: tries IPv6 first, staggers IPv4/subsequent addresses
// every 250 ms, and returns the first socket that completes TCP handshake.
@(private)
happy_eyeballs_connect :: proc(host: string, port: u16, timeout_ms: int, p: ^Ws_Connect_Proxy) -> (win.SOCKET, string, bool) {
	cands := resolve_happy_eyeballs_candidates(host, port, context.temp_allocator)
	if len(cands) == 0 {
		return win.INVALID_SOCKET, "", false
	}

	in_flight := make([dynamic]In_Flight_Attempt, 0, len(cands), context.temp_allocator)
	defer close_all_in_flight(&in_flight)

	start := time.tick_now()
	next_idx := 0
	next_attempt_tick := start
	attempt_delay := time.Duration(HAPPY_EYEBALLS_DELAY_MS) * time.Millisecond

	for {
		if !ws_proxy_is_running(p) {
			return win.INVALID_SOCKET, "", false
		}
		now := time.tick_now()
		elapsed_ms := int(time.duration_milliseconds(time.tick_diff(start, now)))
		if elapsed_ms >= timeout_ms {
			return win.INVALID_SOCKET, "", false
		}

		for next_idx < len(cands) && (len(in_flight) == 0 || time.tick_diff(next_attempt_tick, now) >= 0) {
			ep := &cands[next_idx]
			next_idx += 1
			next_attempt_tick = time.tick_add(time.tick_now(), attempt_delay)

			sock := win.socket(ep.family, win.SOCK_STREAM, win.IPPROTO_TCP)
			if sock == win.INVALID_SOCKET { continue }
			if !set_socket_nonblocking(sock, true) {
				_ = win.closesocket(sock)
				continue
			}
			nodelay := c.int(1)
			_ = win.setsockopt(sock, win.IPPROTO_TCP, win.TCP_NODELAY, &nodelay, size_of(c.int))

			ip_str := format_endpoint_ip(ep, context.temp_allocator)
			rc := win.connect(sock, &ep.storage, ep.addrlen)
			if rc == 0 {
				close_all_in_flight(&in_flight)
				return sock, ip_str, true
			}
			err := win.WSAGetLastError()
			if err == win.WSAEWOULDBLOCK || err == win.WSAEINPROGRESS || err == win.WSAEALREADY {
				append(&in_flight, In_Flight_Attempt{sock = sock, family = ep.family, ip_str = ip_str})
			} else {
				_ = win.closesocket(sock)
			}
		}

		if len(in_flight) == 0 {
			if next_idx >= len(cands) {
				return win.INVALID_SOCKET, "", false
			}
			continue
		}

		rem_timeout := timeout_ms - int(time.duration_milliseconds(time.tick_diff(start, time.tick_now())))
		if rem_timeout <= 0 {
			return win.INVALID_SOCKET, "", false
		}
		wait_ms := min(50, rem_timeout)
		if next_idx < len(cands) {
			until_next := int(time.duration_milliseconds(time.tick_diff(time.tick_now(), next_attempt_tick)))
			if until_next <= 0 {
				wait_ms = 0
			} else {
				wait_ms = min(wait_ms, until_next)
			}
		}

		pfds := make([]win.WSA_POLLFD, len(in_flight), context.temp_allocator)
		for att, idx in in_flight {
			pfds[idx] = win.WSA_POLLFD{fd = att.sock, events = win.POLLWRNORM}
		}
		poll_rc := win.WSAPoll(raw_data(pfds), win.c_ulong(len(pfds)), c.int(wait_ms))
		if poll_rc <= 0 { continue }

		i := 0
		for pfd in pfds {
			rev := pfd.revents
			if rev == 0 {
				i += 1
				continue
			}
			if (rev & (win.POLLERR | win.POLLHUP | win.POLLNVAL)) != 0 {
				_ = win.closesocket(in_flight[i].sock)
				ordered_remove(&in_flight, i)
				next_attempt_tick = time.tick_now()
				continue
			}
			if (rev & win.POLLWRNORM) != 0 {
				so_err := c.int(0)
				opt_len := c.int(size_of(c.int))
				g_rc := win.getsockopt(in_flight[i].sock, win.SOL_SOCKET, win.SO_ERROR, ([^]win.c_char)(&so_err), &opt_len)
				if g_rc == 0 && so_err == 0 {
					winner := in_flight[i].sock
					winner_ip := in_flight[i].ip_str
					close_all_in_flight(&in_flight, i)
					return winner, winner_ip, true
				}
				_ = win.closesocket(in_flight[i].sock)
				ordered_remove(&in_flight, i)
				next_attempt_tick = time.tick_now()
				continue
			}
			i += 1
		}
	}
}

@(private)
ws_proxy_handle_client :: proc(p: ^Ws_Connect_Proxy, client_sock: win.SOCKET) {
	defer free_all(context.temp_allocator)
	defer if client_sock != win.INVALID_SOCKET {
		_ = win.closesocket(client_sock)
	}

	if !set_socket_nonblocking(client_sock, true) { return }

	req_buf: [8192]u8
	hdr_end, total_read, hok := read_connect_headers(client_sock, req_buf[:], p, 5000)
	if !hok { return }

	host, port, pok := parse_connect_request(string(req_buf[:hdr_end]))
	if !pok {
		resp := "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
		_ = send_all_nonblocking(client_sock, transmute([]u8)resp, p, 1000)
		return
	}

	if len(p.allowed_host) > 0 && (!strings.equal_fold(host, p.allowed_host) || (p.allowed_port > 0 && port != p.allowed_port)) {
		resp := "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
		_ = send_all_nonblocking(client_sock, transmute([]u8)resp, p, 1000)
		return
	}

	t0 := time.tick_now()
	upstream_sock, winner_ip, cok := happy_eyeballs_connect(host, port, 8000, p)
	elapsed_ms := int(time.duration_milliseconds(time.tick_diff(t0, time.tick_now())))
	if !cok {
		ws_proxy_log(p, "signaling_happy_eyeballs_failed", fmt.tprintf("host=%s port=%d elapsed_ms=%d", host, port, elapsed_ms))
		resp := "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
		_ = send_all_nonblocking(client_sock, transmute([]u8)resp, p, 1000)
		return
	}
	defer _ = win.closesocket(upstream_sock)

	ws_proxy_log(p, "signaling_happy_eyeballs_connected", fmt.tprintf("host=%s remote=%s connect_ms=%d", host, winner_ip, elapsed_ms))

	ok_resp := "HTTP/1.1 200 Connection Established\r\n\r\n"
	if !send_all_nonblocking(client_sock, transmute([]u8)ok_resp, p, 2000) {
		return
	}
	if total_read > hdr_end {
		if !send_all_nonblocking(upstream_sock, req_buf[hdr_end:total_read], p, 2000) {
			return
		}
	}

	relay_buf: [16384]u8
	client_eof := false
	upstream_eof := false
	for !client_eof || !upstream_eof {
		if !ws_proxy_is_running(p) { break }

		pfds: [2]win.WSA_POLLFD
		nfds := win.c_ulong(0)
		if !client_eof {
			pfds[nfds] = win.WSA_POLLFD{fd = client_sock, events = win.POLLRDNORM}
			nfds += 1
		}
		if !upstream_eof {
			pfds[nfds] = win.WSA_POLLFD{fd = upstream_sock, events = win.POLLRDNORM}
			nfds += 1
		}
		if nfds == 0 { break }

		rc := win.WSAPoll(&pfds[0], nfds, 50)
		if rc < 0 { break }
		if rc == 0 { continue }

		for i := win.c_ulong(0); i < nfds; i += 1 {
			rev := pfds[i].revents
			if rev == 0 { continue }
			src := pfds[i].fd
			dst := src == client_sock ? upstream_sock : client_sock

			if (rev & (win.POLLERR | win.POLLNVAL)) != 0 {
				return
			}
			if (rev & (win.POLLRDNORM | win.POLLHUP)) != 0 {
				n := win.recv(src, raw_data(relay_buf[:]), c.int(len(relay_buf)), 0)
				if n > 0 {
					if !send_all_nonblocking(dst, relay_buf[:n], p, 5000) {
						return
					}
				} else if n == 0 {
					_ = win.shutdown(dst, win.SD_SEND)
					if src == client_sock {
						client_eof = true
					} else {
						upstream_eof = true
					}
				} else {
					err := win.WSAGetLastError()
					if err != win.WSAEWOULDBLOCK && err != win.WSAEINTR {
						return
					}
				}
			}
		}
	}
}
