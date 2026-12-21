package ui

import "core:c"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import sdl3 "vendor:sdl3"
import stbi "vendor:stb/image"

Agent_Action_Kind :: enum {
	None,
	Step,
	Click_Down,
	Click_Up,
	Click_Dbl_Down,
	Click_Dbl_Up,
	Click_Settle,
	Move_Settle,
	Drag_Move,
	Drag_Settle,
	Scroll_Settle,
	Key_Settle,
	Text_Settle,
	Screenshot,
}

Agent_Node :: struct {
	key:      Key,
	kind:     string, // owned
	text:     string, // owned
	rect:     Rect,
	clip:     Rect,
	toggle_t: f32,
	hot_t:    f32,
	focused:  bool,
	overlay:  bool,
}

Agent_Tag :: struct {
	key:   Key,
	label: string, // owned
}

Agent_Text_Span :: struct {
	rect: Rect,
	text: string, // owned
}

Agent_IPC :: struct {
	enabled:      bool,
	port:         int,
	listener:     net.TCP_Socket,
	client:       net.TCP_Socket,
	has_listener: bool,
	has_client:   bool,
	rx_buf:       [dynamic]u8,
	reply_buf:    [dynamic]u8,
	readback_buf: [dynamic]u8,
	crop_buf:     [dynamic]u8,

	tags:       [dynamic]Agent_Tag,
	text_spans: [dynamic]Agent_Text_Span,
	nodes:      [dynamic]Agent_Node,

	busy:              bool,
	action_kind:       Agent_Action_Kind,
	action_target_pop: bool,
	action_pos:        [2]f32,
	action_btn:        u8,
	action_double:     bool,
	step_remaining:    int,

	drag_p0:    [2]f32,
	drag_p1:    [2]f32,
	drag_step:  int,
	drag_total: int,

	scroll_dx:    f32,
	scroll_dy:    f32,
	scroll_steps: int,

	pending_shot:      bool,
	shot_path:         string, // owned
	shot_rect:         Rect,
	shot_has_rect:     bool,
	shot_pad:          i32,
	shot_target_popup: bool,

	want_quit: bool,
}

@(private)
_agent_clear_tags :: proc(a: ^Agent_IPC) {
	for t in a.tags { delete(t.label) }
	clear(&a.tags)
	for ts in a.text_spans { delete(ts.text) }
	clear(&a.text_spans)
}

@(private)
_agent_clear_nodes :: proc(a: ^Agent_IPC) {
	for n in a.nodes {
		delete(n.kind)
		delete(n.text)
	}
	clear(&a.nodes)
}

agent_ipc_init_from_env :: proc(ctx: ^Context) {
	if ctx == nil { return }
	port_s := strings.trim_space(os.get_env("CUSTOMUI_IPC_PORT", context.temp_allocator))
	if len(port_s) == 0 { return }
	port, ok := strconv.parse_int(port_s)
	if !ok || port <= 0 || port > 65535 { return }
	_ = agent_ipc_start(ctx, port)
}

agent_ipc_start :: proc(ctx: ^Context, port: int) -> bool {
	if ctx == nil || port <= 0 || port > 65535 { return false }
	agent_ipc_shutdown(ctx)

	ep := net.Endpoint{
		address = net.IP4_Address{127, 0, 0, 1},
		port    = port,
	}
	sock, err := net.listen_tcp(ep, backlog = 4)
	if err != nil {
		return false
	}
	_ = net.set_blocking(sock, false)
	ctx.agent.enabled = true
	ctx.agent.port = port
	ctx.agent.listener = sock
	ctx.agent.has_listener = true
	return true
}

agent_ipc_shutdown :: proc(ctx: ^Context) {
	if ctx == nil { return }
	a := &ctx.agent
	if a.has_client {
		net.close(a.client)
		a.has_client = false
	}
	if a.has_listener {
		net.close(a.listener)
		a.has_listener = false
	}
	_agent_clear_tags(a)
	_agent_clear_nodes(a)
	delete(a.tags)
	delete(a.text_spans)
	delete(a.nodes)
	delete(a.rx_buf)
	delete(a.reply_buf)
	delete(a.readback_buf)
	delete(a.crop_buf)
	if len(a.shot_path) > 0 { delete(a.shot_path) }
	a^ = {}
}

agent_ipc_active :: proc(ctx: ^Context) -> bool {
	return ctx != nil && ctx.agent.enabled
}

agent_ipc_is_busy :: proc(ctx: ^Context) -> bool {
	return ctx != nil && ctx.agent.enabled && ctx.agent.busy
}

agent_ipc_want_quit :: proc(ctx: ^Context) -> bool {
	return ctx != nil && ctx.agent.enabled && ctx.agent.want_quit
}

agent_ipc_begin_frame :: proc(ctx: ^Context) {
	if ctx == nil || (!ctx.agent.enabled && ctx.agent_parent == nil) { return }
	_agent_clear_tags(&ctx.agent)
}

agent_ipc_record_tag :: proc(ctx: ^Context, key: Key, label: string) {
	if ctx == nil || key == 0 || len(label) == 0 { return }
	if !ctx.agent.enabled && ctx.agent_parent == nil { return }
	for &t in ctx.agent.tags {
		if t.key == key { return }
	}
	append(&ctx.agent.tags, Agent_Tag{key = key, label = strings.clone(label)})
}

agent_ipc_record_text :: proc(ctx: ^Context, r: Rect, str: string) {
	if ctx == nil || len(str) == 0 { return }
	if !ctx.agent.enabled && ctx.agent_parent == nil { return }
	trimmed := strings.trim_space(str)
	if len(trimmed) == 0 { return }
	append(&ctx.agent.text_spans, Agent_Text_Span{rect = r, text = strings.clone(trimmed)})
}

agent_ipc_capture_nodes :: proc(ctx: ^Context) {
	if ctx == nil || (!ctx.agent.enabled && ctx.agent_parent == nil) { return }
	a := &ctx.agent
	_agent_clear_nodes(a)

	for &b in ctx.boxes {
		if !b.occupied || b.last_touched_frame < ctx.frame_index { continue }
		if rect_width(b.rect) <= 1 || rect_height(b.rect) <= 1 { continue }

		kind := ""
		for &t in a.tags {
			if t.key == b.key {
				kind = t.label
				break
			}
		}

		// Attach the shortest text label contained inside this box (avoids container-wide concatenation).
		best_txt := ""
		best_area: f32 = 1e20
		box_area := rect_width(b.rect) * rect_height(b.rect)
		for &ts in a.text_spans {
			tcx := 0.5 * (ts.rect.x0 + ts.rect.x1)
			tcy := 0.5 * (ts.rect.y0 + ts.rect.y1)
			if rect_contains(b.rect, {tcx, tcy}) {
				if box_area < best_area {
					best_area = box_area
					best_txt = ts.text
				}
			}
		}
		// Prefer first matching text directly inside leaf/small boxes.
		if len(best_txt) == 0 { continue }
		txt_out := best_txt
		if len(kind) > 0 && box_area > 0 {
			sb: strings.Builder
			strings.builder_init(&sb, context.temp_allocator)
			for &ts in a.text_spans {
				tcx := 0.5 * (ts.rect.x0 + ts.rect.x1)
				tcy := 0.5 * (ts.rect.y0 + ts.rect.y1)
				if rect_contains(b.rect, {tcx, tcy}) {
					if strings.builder_len(sb) > 0 {
						strings.write_string(&sb, " ")
					}
					strings.write_string(&sb, ts.text)
					if strings.builder_len(sb) >= 96 { break }
				}
			}
			if strings.builder_len(sb) > 0 {
				txt_out = strings.to_string(sb)
			}
		}

		append(&a.nodes, Agent_Node{
			key      = b.key,
			kind     = strings.clone(len(kind) > 0 ? kind : "Widget"),
			text     = strings.clone(txt_out),
			rect     = b.rect,
			clip     = b.clipped_rect,
			toggle_t = b.toggle_t,
			hot_t    = b.hot_t,
			focused  = ctx.focused_key == b.key,
			overlay  = b.is_overlay,
		})
	}
}

@(private)
_json_escape :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for i := 0; i < len(s); i += 1 {
		ch := s[i]
		switch ch {
		case '"':  strings.write_string(sb, `\"`)
		case '\\': strings.write_string(sb, `\\`)
		case '\n': strings.write_string(sb, `\n`)
		case '\r': strings.write_string(sb, `\r`)
		case '\t': strings.write_string(sb, `\t`)
		case:
			if ch >= 0x20 {
				strings.write_byte(sb, ch)
			}
		}
	}
	strings.write_byte(sb, '"')
}

@(private)
_json_str :: proc(obj: json.Object, k: string, def := "") -> string {
	v, ok := obj[k]
	if !ok { return def }
	if s, is_s := v.(json.String); is_s { return string(s) }
	return def
}

@(private)
_json_bool :: proc(obj: json.Object, k: string, def := false) -> bool {
	v, ok := obj[k]
	if !ok { return def }
	if b, is_b := v.(json.Boolean); is_b { return bool(b) }
	return def
}

@(private)
_json_f32 :: proc(obj: json.Object, k: string, def: f32 = 0) -> (f32, bool) {
	v, ok := obj[k]
	if !ok { return def, false }
	#partial switch x in v {
	case json.Float:   return f32(x), true
	case json.Integer: return f32(x), true
	}
	return def, false
}

@(private)
_json_int :: proc(obj: json.Object, k: string, def := 0) -> int {
	v, ok := obj[k]
	if !ok { return def }
	#partial switch x in v {
	case json.Integer: return int(x)
	case json.Float:   return int(math.round(f64(x)))
	}
	return def
}

@(private)
_agent_send_line :: proc(a: ^Agent_IPC, msg: string) {
	if !a.has_client { return }
	clear(&a.reply_buf)
	append(&a.reply_buf, ..transmute([]u8)msg)
	append(&a.reply_buf, '\n')
	sent := 0
	for sent < len(a.reply_buf) {
		n, err := net.send_tcp(a.client, a.reply_buf[sent:])
		if n > 0 {
			sent += n
		} else if err != nil && err != .Would_Block {
			net.close(a.client)
			a.has_client = false
			return
		} else {
			break
		}
	}
}

@(private)
_agent_send_err :: proc(a: ^Agent_IPC, msg: string) {
	sb: strings.Builder
	strings.builder_init(&sb, context.temp_allocator)
	strings.write_string(&sb, `{"ok":false,"error":`)
	_json_escape(&sb, msg)
	strings.write_byte(&sb, '}')
	_agent_send_line(a, strings.to_string(sb))
}

@(private)
_agent_target_ctx :: proc(ctx: ^Context, target: string) -> (^Context, bool) {
	if target == "popup" && ctx.detached.active && ctx.detached.ctx != nil {
		return ctx.detached.ctx, true
	}
	return ctx, false
}

@(private)
_agent_resolve_box :: proc(tctx: ^Context, obj: json.Object) -> (r: Rect, ok: bool) {
	if rv, has_r := obj["rect"]; has_r {
		if arr, is_a := rv.(json.Array); is_a && len(arr) == 4 {
			vals: [4]f32
			valid := true
			for i := 0; i < 4; i += 1 {
				#partial switch x in arr[i] {
				case json.Float:   vals[i] = f32(x)
				case json.Integer: vals[i] = f32(x)
				case:              valid = false
				}
			}
			if valid {
				return {vals[0], vals[1], vals[2], vals[3]}, true
			}
		}
	}

	key_s := _json_str(obj, "key")
	if len(key_s) > 0 {
		if parsed_u, u_ok := strconv.parse_u64(key_s); u_ok {
			if b := get_box(tctx, Key(parsed_u), false); b != nil && rect_width(b.rect) > 1 {
				return b.clipped_rect.x1 > b.clipped_rect.x0 ? b.clipped_rect : b.rect, true
			}
		}
		k, _ := key_from_string(key_s)
		if b := get_box(tctx, k, false); b != nil && rect_width(b.rect) > 1 {
			return b.clipped_rect.x1 > b.clipped_rect.x0 ? b.clipped_rect : b.rect, true
		}
		return {}, false
	}

	txt_q := strings.to_lower(strings.trim_space(_json_str(obj, "text")), context.temp_allocator)
	if len(txt_q) > 0 {
		// Exact match on smallest tagged node first, then substring match.
		best_area: f32 = 1e20
		best_rect: Rect
		found := false
		for &n in tctx.agent.nodes {
			tl := strings.to_lower(n.text, context.temp_allocator)
			if tl == txt_q {
				area := rect_width(n.rect) * rect_height(n.rect)
				if area > 0 && area < best_area {
					best_area = area
					best_rect = n.clip.x1 > n.clip.x0 ? n.clip : n.rect
					found = true
				}
			}
		}
		if found { return best_rect, true }

		for &n in tctx.agent.nodes {
			tl := strings.to_lower(n.text, context.temp_allocator)
			if strings.contains(tl, txt_q) {
				area := rect_width(n.rect) * rect_height(n.rect)
				if area > 0 && area < best_area {
					best_area = area
					best_rect = n.clip.x1 > n.clip.x0 ? n.clip : n.rect
					found = true
				}
			}
		}
		if found { return best_rect, true }

		for &ts in tctx.agent.text_spans {
			tl := strings.to_lower(ts.text, context.temp_allocator)
			if tl == txt_q || strings.contains(tl, txt_q) {
				return ts.rect, true
			}
		}
	}
	return {}, false
}

@(private)
_agent_resolve_point :: proc(tctx: ^Context, obj: json.Object) -> ([2]f32, bool) {
	if x, has_x := _json_f32(obj, "x"); has_x {
		if y, has_y := _json_f32(obj, "y"); has_y {
			return {x, y}, true
		}
	}
	if r, ok := _agent_resolve_box(tctx, obj); ok {
		return {0.5 * (r.x0 + r.x1), 0.5 * (r.y0 + r.y1)}, true
	}
	return {}, false
}

@(private)
_agent_inject_mouse_move :: proc(tctx: ^Context, pos: [2]f32) {
	density := tctx.input.pixel_density > 0.1 ? tctx.input.pixel_density : 1.0
	ev := sdl3.Event{
		motion = sdl3.MouseMotionEvent{
			type = .MOUSE_MOTION,
			x    = pos.x / density,
			y    = pos.y / density,
		},
	}
	process_sdl_event(tctx, &ev)
}

@(private)
_agent_inject_mouse_btn :: proc(tctx: ^Context, pos: [2]f32, btn: u8, down: bool) {
	density := tctx.input.pixel_density > 0.1 ? tctx.input.pixel_density : 1.0
	ev := sdl3.Event{
		button = sdl3.MouseButtonEvent{
			type   = down ? .MOUSE_BUTTON_DOWN : .MOUSE_BUTTON_UP,
			button = btn,
			down   = down,
			x      = pos.x / density,
			y      = pos.y / density,
		},
	}
	process_sdl_event(tctx, &ev)
}

@(private)
_agent_parse_keycode :: proc(name: string) -> (sdl3.Keycode, bool) {
	nl := strings.to_lower(strings.trim_space(name), context.temp_allocator)
	switch nl {
	case "escape", "esc":      return sdl3.K_ESCAPE, true
	case "enter", "return":    return sdl3.K_RETURN, true
	case "tab":                return sdl3.K_TAB, true
	case "space":              return sdl3.K_SPACE, true
	case "backspace", "bksp":  return sdl3.K_BACKSPACE, true
	case "delete", "del":      return sdl3.K_DELETE, true
	case "up":                 return sdl3.K_UP, true
	case "down":               return sdl3.K_DOWN, true
	case "left":               return sdl3.K_LEFT, true
	case "right":              return sdl3.K_RIGHT, true
	case "home":               return sdl3.K_HOME, true
	case "end":                return sdl3.K_END, true
	case "f1":                 return sdl3.K_F1, true
	case "f2":                 return sdl3.K_F2, true
	case "f3":                 return sdl3.K_F3, true
	case "f4":                 return sdl3.K_F4, true
	case "f5":                 return sdl3.K_F5, true
	case "f6":                 return sdl3.K_F6, true
	case "f7":                 return sdl3.K_F7, true
	case "f8":                 return sdl3.K_F8, true
	case "f9":                 return sdl3.K_F9, true
	case "f10":                return sdl3.K_F10, true
	case "f11":                return sdl3.K_F11, true
	case "f12":                return sdl3.K_F12, true
	}
	if len(nl) == 1 {
		return sdl3.Keycode(nl[0]), true
	}
	return 0, false
}

@(private)
_agent_write_screenshot :: proc(owner: ^Agent_IPC, target_ctx: ^Context) {
	if target_ctx == nil || target_ctx.backend == nil || target_ctx.backend.read_backbuffer == nil {
		_agent_send_err(owner, "backend has no read_backbuffer support")
		return
	}
	fw, fh: i32
	if !target_ctx.backend->read_backbuffer(&owner.readback_buf, &fw, &fh) || fw <= 0 || fh <= 0 {
		_agent_send_err(owner, "read_backbuffer failed")
		return
	}

	x0: i32 = 0
	y0: i32 = 0
	x1: i32 = fw
	y1: i32 = fh
	if owner.shot_has_rect {
		pad := owner.shot_pad
		x0 = clamp(i32(math.floor(owner.shot_rect.x0)) - pad, 0, fw - 1)
		y0 = clamp(i32(math.floor(owner.shot_rect.y0)) - pad, 0, fh - 1)
		x1 = clamp(i32(math.ceil(owner.shot_rect.x1)) + pad, x0 + 1, fw)
		y1 = clamp(i32(math.ceil(owner.shot_rect.y1)) + pad, y0 + 1, fh)
	}
	cw := x1 - x0
	ch := y1 - y0
	resize(&owner.crop_buf, int(cw) * int(ch) * 4)
	for row := 0; row < int(ch); row += 1 {
		src_off := (int(y0) + row) * int(fw) * 4 + int(x0) * 4
		dst_off := row * int(cw) * 4
		copy(owner.crop_buf[dst_off:dst_off + int(cw) * 4], owner.readback_buf[src_off:src_off + int(cw) * 4])
	}

	path_c := strings.clone_to_cstring(owner.shot_path, context.temp_allocator)
	ok := stbi.write_png(path_c, c.int(cw), c.int(ch), 4, raw_data(owner.crop_buf), c.ptrdiff_t(cw * 4)) != 0
	if !ok {
		_agent_send_err(owner, "stbi.write_png failed")
		return
	}

	sb: strings.Builder
	strings.builder_init(&sb, context.temp_allocator)
	fmt.sbprintf(&sb, `{{"ok":true,"path":`)
	_json_escape(&sb, owner.shot_path)
	fmt.sbprintf(&sb, `,"w":%d,"h":%d,"full_w":%d,"full_h":%d,"x0":%d,"y0":%d}}`, cw, ch, fw, fh, x0, y0)
	_agent_send_line(owner, strings.to_string(sb))
}

agent_ipc_before_present :: proc(ctx: ^Context) {
	if ctx == nil { return }
	if ctx.agent.enabled && ctx.agent.pending_shot && !ctx.agent.shot_target_popup {
		_agent_write_screenshot(&ctx.agent, ctx)
		ctx.agent.pending_shot = false
		ctx.agent.busy = false
		ctx.agent.action_kind = .None
		return
	}
	if ctx.agent_parent != nil && ctx.agent_parent.pending_shot && ctx.agent_parent.shot_target_popup {
		_agent_write_screenshot(ctx.agent_parent, ctx)
		ctx.agent_parent.pending_shot = false
		ctx.agent_parent.busy = false
		ctx.agent_parent.action_kind = .None
	}
}

@(private)
_agent_send_tree :: proc(ctx: ^Context, obj: json.Object) {
	target := _json_str(obj, "target", "main")
	tctx, is_pop := _agent_target_ctx(ctx, target)
	filter := strings.to_lower(strings.trim_space(_json_str(obj, "filter")), context.temp_allocator)
	vis_only := _json_bool(obj, "visible_only", true)
	limit := clamp(_json_int(obj, "limit", 80), 1, 512)

	sb: strings.Builder
	strings.builder_init(&sb, context.temp_allocator)
	clay_errs := tctx.clay_error_count != nil ? tctx.clay_error_count^ : 0
	missing := tctx.font != nil ? tctx.font.missing_glyph_count : 0
	fmt.sbprintf(
		&sb,
		`{{"ok":true,"target":"%s","w":%.0f,"h":%.0f,"scale":%.2f,"frame":%d,"animating":%v,"clay_errors":%d,"missing_glyphs":%d,"detached_active":%v,"nodes":[`,
		is_pop ? "popup" : "main",
		tctx.window_w, tctx.window_h, current_scale(tctx), tctx.frame_index,
		tctx.is_animating, clay_errs, missing, ctx.detached.active,
	)

	emitted := 0
	for &n in tctx.agent.nodes {
		if emitted >= limit { break }
		if vis_only && (n.clip.x1 <= n.clip.x0 || n.clip.y1 <= n.clip.y0) { continue }
		if len(filter) > 0 {
			kl := strings.to_lower(n.kind, context.temp_allocator)
			tl := strings.to_lower(n.text, context.temp_allocator)
			if !strings.contains(kl, filter) && !strings.contains(tl, filter) { continue }
		}
		if emitted > 0 { strings.write_byte(&sb, ',') }
		fmt.sbprintf(&sb, `{{"key":"%d","kind":`, u64(n.key))
		_json_escape(&sb, n.kind)
		strings.write_string(&sb, `,"text":`)
		_json_escape(&sb, n.text)
		fmt.sbprintf(&sb, `,"rect":[%.0f,%.0f,%.0f,%.0f],"toggle":%.2f,"hot":%.2f,"focused":%v,"overlay":%v}}`,
			n.rect.x0, n.rect.y0, n.rect.x1, n.rect.y1, n.toggle_t, n.hot_t, n.focused, n.overlay)
		emitted += 1
	}
	fmt.sbprintf(&sb, `],"returned":%d,"total":%d}}`, emitted, len(tctx.agent.nodes))
	_agent_send_line(&ctx.agent, strings.to_string(sb))
}

@(private)
_agent_dispatch_line :: proc(ctx: ^Context, line: []u8) -> (has_key: bool, key_ev: sdl3.KeyboardEvent) {
	a := &ctx.agent
	val, err := json.parse(line, allocator = context.temp_allocator)
	if err != nil {
		_agent_send_err(a, "invalid json")
		return false, {}
	}
	obj, ok := val.(json.Object)
	if !ok {
		_agent_send_err(a, "expected json object")
		return false, {}
	}

	cmd := _json_str(obj, "cmd")
	target := _json_str(obj, "target", "main")
	tctx, is_pop := _agent_target_ctx(ctx, target)

	switch cmd {
	case "ping":
		clay_errs := ctx.clay_error_count != nil ? ctx.clay_error_count^ : 0
		missing := ctx.font != nil ? ctx.font.missing_glyph_count : 0
		sb: strings.Builder
		strings.builder_init(&sb, context.temp_allocator)
		fmt.sbprintf(
			&sb,
			`{{"ok":true,"w":%.0f,"h":%.0f,"scale":%.2f,"frame":%d,"animating":%v,"clay_errors":%d,"missing_glyphs":%d,"detached_active":%v}}`,
			ctx.window_w, ctx.window_h, current_scale(ctx), ctx.frame_index,
			ctx.is_animating, clay_errs, missing, ctx.detached.active,
		)
		_agent_send_line(a, strings.to_string(sb))

	case "tree":
		_agent_send_tree(ctx, obj)

	case "screenshot":
		if target == "popup" && !is_pop {
			_agent_send_err(a, "no detached popup is active")
			return false, {}
		}
		path := _json_str(obj, "path")
		if len(path) == 0 {
			_agent_send_err(a, "missing path")
			return false, {}
		}
		if len(a.shot_path) > 0 { delete(a.shot_path) }
		a.shot_path = strings.clone(path)
		a.shot_pad = i32(max(_json_int(obj, "pad", 16), 0))
		a.shot_target_popup = is_pop
		a.shot_has_rect = false
		if len(_json_str(obj, "key")) > 0 || len(_json_str(obj, "text")) > 0 || (obj["rect"] != nil) {
			sr, rok := _agent_resolve_box(tctx, obj)
			if !rok {
				_agent_send_err(a, "target widget/text not found for screenshot")
				return false, {}
			}
			a.shot_rect = sr
			a.shot_has_rect = true
		}
		a.pending_shot = true
		a.action_kind = .Screenshot
		a.busy = true
		ctx.is_animating = true

	case "click":
		pt, pok := _agent_resolve_point(tctx, obj)
		if !pok {
			_agent_send_err(a, "target widget/coordinates not found")
			return false, {}
		}
		btn_idx := clamp(_json_int(obj, "button", 0), 0, 2)
		btn_map := [3]u8{sdl3.BUTTON_LEFT, sdl3.BUTTON_MIDDLE, sdl3.BUTTON_RIGHT}
		a.action_pos = pt
		a.action_btn = btn_map[btn_idx]
		a.action_double = _json_bool(obj, "double", false)
		a.action_target_pop = is_pop
		a.action_kind = .Click_Down
		a.busy = true
		ctx.is_animating = true

	case "move":
		pt, pok := _agent_resolve_point(tctx, obj)
		if !pok {
			_agent_send_err(a, "target widget/coordinates not found")
			return false, {}
		}
		_agent_inject_mouse_move(tctx, pt)
		a.action_pos = pt
		a.action_target_pop = is_pop
		a.step_remaining = 2
		a.action_kind = .Move_Settle
		a.busy = true
		ctx.is_animating = true

	case "drag":
		x0, ok0 := _json_f32(obj, "x0")
		y0, ok1 := _json_f32(obj, "y0")
		x1, ok2 := _json_f32(obj, "x1")
		y1, ok3 := _json_f32(obj, "y1")
		if !(ok0 && ok1 && ok2 && ok3) {
			_agent_send_err(a, "drag requires x0, y0, x1, y1")
			return false, {}
		}
		steps := clamp(_json_int(obj, "steps", 8), 1, 60)
		a.drag_p0 = {x0, y0}
		a.drag_p1 = {x1, y1}
		a.drag_step = 0
		a.drag_total = steps
		a.action_target_pop = is_pop
		_agent_inject_mouse_move(tctx, a.drag_p0)
		_agent_inject_mouse_btn(tctx, a.drag_p0, sdl3.BUTTON_LEFT, true)
		a.action_kind = .Drag_Move
		a.busy = true
		ctx.is_animating = true

	case "scroll":
		pt, pok := _agent_resolve_point(tctx, obj)
		if !pok {
			pt = {tctx.window_w * 0.5, tctx.window_h * 0.5}
		}
		dx, _ := _json_f32(obj, "dx", 0)
		dy, _ := _json_f32(obj, "dy", -3)
		steps := clamp(_json_int(obj, "steps", 4), 1, 60)
		_agent_inject_mouse_move(tctx, pt)
		density := tctx.input.pixel_density > 0.1 ? tctx.input.pixel_density : 1.0
		wev := sdl3.Event{
			wheel = sdl3.MouseWheelEvent{
				type    = .MOUSE_WHEEL,
				x       = dx,
				y       = dy,
				mouse_x = pt.x / density,
				mouse_y = pt.y / density,
			},
		}
		process_sdl_event(tctx, &wev)
		a.step_remaining = steps
		a.action_target_pop = is_pop
		a.action_kind = .Scroll_Settle
		a.busy = true
		ctx.is_animating = true

	case "key":
		kname := _json_str(obj, "key")
		kc, kok := _agent_parse_keycode(kname)
		if !kok {
			_agent_send_err(a, "unknown key name")
			return false, {}
		}
		mod: sdl3.Keymod
		if _json_bool(obj, "ctrl")  { mod += {.LCTRL} }
		if _json_bool(obj, "shift") { mod += {.LSHIFT} }
		if _json_bool(obj, "alt")   { mod += {.LALT} }
		kev := sdl3.Event{
			key = sdl3.KeyboardEvent{
				type = .KEY_DOWN,
				key  = kc,
				mod  = mod,
				down = true,
			},
		}
		process_sdl_event(tctx, &kev)
		a.step_remaining = 2
		a.action_target_pop = is_pop
		a.action_kind = .Key_Settle
		a.busy = true
		ctx.is_animating = true
		return !is_pop, kev.key

	case "text":
		val_s := _json_str(obj, "value")
		if len(val_s) > 0 {
			avail := len(tctx.input.text_buf) - tctx.input.text_len
			n := min(len(val_s), avail)
			if n > 0 {
				copy(tctx.input.text_buf[tctx.input.text_len:tctx.input.text_len + n], val_s[:n])
				tctx.input.text_len += n
			}
		}
		a.step_remaining = 2
		a.action_target_pop = is_pop
		a.action_kind = .Text_Settle
		a.busy = true
		ctx.is_animating = true

	case "step":
		frames := clamp(_json_int(obj, "frames", 4), 1, 120)
		a.step_remaining = frames
		a.action_kind = .Step
		a.busy = true
		ctx.is_animating = true

	case "quit":
		a.want_quit = true
		_agent_send_line(a, `{"ok":true}`)

	case:
		_agent_send_err(a, "unknown cmd")
	}

	return false, {}
}

agent_ipc_poll :: proc(ctx: ^Context) -> (has_key_event: bool, key_ev: sdl3.KeyboardEvent) {
	if ctx == nil || !ctx.agent.enabled { return false, {} }
	a := &ctx.agent

	if !a.has_client && a.has_listener {
		client, _, aerr := net.accept_tcp(a.listener)
		if aerr == nil {
			_ = net.set_blocking(client, false)
			a.client = client
			a.has_client = true
			clear(&a.rx_buf)
		}
	}

	if a.busy {
		ctx.is_animating = true
		tctx := (a.action_target_pop && ctx.detached.active && ctx.detached.ctx != nil) ? ctx.detached.ctx : ctx
		switch a.action_kind {
		case .None:
			a.busy = false
		case .Screenshot:
			// Handled in agent_ipc_before_present on this frame.
		case .Click_Down:
			_agent_inject_mouse_move(tctx, a.action_pos)
			_agent_inject_mouse_btn(tctx, a.action_pos, a.action_btn, true)
			a.action_kind = .Click_Up
		case .Click_Up:
			_agent_inject_mouse_btn(tctx, a.action_pos, a.action_btn, false)
			if a.action_double {
				a.action_kind = .Click_Dbl_Down
			} else {
				a.step_remaining = 2
				a.action_kind = .Click_Settle
			}
		case .Click_Dbl_Down:
			_agent_inject_mouse_btn(tctx, a.action_pos, a.action_btn, true)
			a.action_kind = .Click_Dbl_Up
		case .Click_Dbl_Up:
			_agent_inject_mouse_btn(tctx, a.action_pos, a.action_btn, false)
			a.step_remaining = 2
			a.action_kind = .Click_Settle
		case .Drag_Move:
			a.drag_step += 1
			t := f32(a.drag_step) / f32(max(a.drag_total, 1))
			pt := [2]f32{
				a.drag_p0.x + (a.drag_p1.x - a.drag_p0.x) * t,
				a.drag_p0.y + (a.drag_p1.y - a.drag_p0.y) * t,
			}
			_agent_inject_mouse_move(tctx, pt)
			if a.drag_step >= a.drag_total {
				_agent_inject_mouse_btn(tctx, pt, sdl3.BUTTON_LEFT, false)
				a.step_remaining = 1
				a.action_kind = .Drag_Settle
			}
		case .Click_Settle, .Move_Settle, .Drag_Settle, .Scroll_Settle, .Key_Settle, .Text_Settle, .Step:
			a.step_remaining -= 1
			if a.step_remaining <= 0 {
				a.busy = false
				a.action_kind = .None
				sb: strings.Builder
				strings.builder_init(&sb, context.temp_allocator)
				fmt.sbprintf(&sb, `{{"ok":true,"frame":%d,"animating":%v}}`, ctx.frame_index, ctx.is_animating)
				_agent_send_line(a, strings.to_string(sb))
			}
		}
		return false, {}
	}

	if !a.has_client { return false, {} }

	tmp: [4096]u8
	for {
		n, rerr := net.recv_tcp(a.client, tmp[:])
		if n > 0 {
			append(&a.rx_buf, ..tmp[:n])
		} else if n == 0 && rerr == nil {
			net.close(a.client)
			a.has_client = false
			clear(&a.rx_buf)
			return false, {}
		} else if rerr == .Would_Block {
			break
		} else {
			net.close(a.client)
			a.has_client = false
			clear(&a.rx_buf)
			return false, {}
		}
	}

	nl_idx := -1
	for i := 0; i < len(a.rx_buf); i += 1 {
		if a.rx_buf[i] == '\n' {
			nl_idx = i
			break
		}
	}
	if nl_idx < 0 { return false, {} }

	line := make([]u8, nl_idx, context.temp_allocator)
	if nl_idx > 0 {
		copy(line, a.rx_buf[:nl_idx])
	}
	remain := len(a.rx_buf) - (nl_idx + 1)
	if remain > 0 {
		copy(a.rx_buf[:remain], a.rx_buf[nl_idx + 1:])
	}
	resize(&a.rx_buf, remain)

	return _agent_dispatch_line(ctx, line)
}
