package app

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "../platform"

THUMB_W           :: u32(480)
THUMB_H           :: u32(270)
MAX_THUMB_SOURCES :: 128

Thumb_Result :: struct {
	generation: u64,
	source_id:  u64,
	width:      u32,
	height:     u32,
	rgba:       []u8,
}

destroy_thumb_result :: proc(r: ^Thumb_Result, allocator := context.allocator) {
	delete(r.rgba, allocator)
	r^ = {}
}

Source_Thumbnails :: struct {
	mu:         sync.Mutex,
	allocator:  runtime.Allocator,
	running:    bool,
	host:       ^platform.D3D11_Host,
	generation: u64,
	pending:    [dynamic]platform.Capture_Source,
	results:    [dynamic]Thumb_Result,
	thread:     ^thread.Thread,
}

thumbnails_init :: proc(st: ^Source_Thumbnails, host: ^platform.D3D11_Host, allocator := context.allocator) {
	st^ = {}
	st.allocator = allocator
	st.host = host
	st.running = true
	st.pending = make([dynamic]platform.Capture_Source, allocator)
	st.results = make([dynamic]Thumb_Result, allocator)
	st.thread = thread.create_and_start_with_data(st, proc(data: rawptr) {
		thumbnails_worker_loop((^Source_Thumbnails)(data))
	})
}

thumbnails_destroy :: proc(st: ^Source_Thumbnails) {
	if st == nil { return }
	sync.mutex_lock(&st.mu)
	st.running = false
	st.generation += 1
	sync.mutex_unlock(&st.mu)

	if st.thread != nil {
		thread.join(st.thread)
		thread.destroy(st.thread)
		st.thread = nil
	}

	sync.mutex_lock(&st.mu)
	for s in st.pending { delete(s.title, st.allocator) }
	delete(st.pending)
	for &r in st.results { destroy_thumb_result(&r, st.allocator) }
	delete(st.results)
	sync.mutex_unlock(&st.mu)
	st^ = {}
}

thumbnails_clear :: proc(st: ^Source_Thumbnails) {
	if st == nil { return }
	sync.mutex_lock(&st.mu)
	st.generation += 1
	for s in st.pending { delete(s.title, st.allocator) }
	clear(&st.pending)
	for &r in st.results { destroy_thumb_result(&r, st.allocator) }
	clear(&st.results)
	sync.mutex_unlock(&st.mu)
}

thumbnails_request :: proc(st: ^Source_Thumbnails, sources: []platform.Capture_Source) {
	if st == nil { return }
	sync.mutex_lock(&st.mu)
	st.generation += 1
	for s in st.pending { delete(s.title, st.allocator) }
	clear(&st.pending)
	for &r in st.results { destroy_thumb_result(&r, st.allocator) }
	clear(&st.results)

	limit := min(len(sources), MAX_THUMB_SOURCES)
	// Prioritize monitors first so displays populate quickly, then windows.
	for i := 0; i < len(sources) && len(st.pending) < limit; i += 1 {
		s := sources[i]
		if s.kind == .Monitor {
			append(&st.pending, platform.Capture_Source{
				id         = s.id,
				kind       = s.kind,
				title      = strings.clone(s.title, st.allocator),
				width      = s.width,
				height     = s.height,
				process_id = s.process_id,
			})
		}
	}
	for i := 0; i < len(sources) && len(st.pending) < limit; i += 1 {
		s := sources[i]
		if s.kind == .Window && platform.usable_capture_size(s.width, s.height) {
			append(&st.pending, platform.Capture_Source{
				id         = s.id,
				kind       = s.kind,
				title      = strings.clone(s.title, st.allocator),
				width      = s.width,
				height     = s.height,
				process_id = s.process_id,
			})
		}
	}
	sync.mutex_unlock(&st.mu)
}

thumbnails_poll :: proc(st: ^Source_Thumbnails, allocator := context.allocator) -> (res: Thumb_Result, ok: bool) {
	if st == nil { return {}, false }
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	for len(st.results) > 0 {
		r := st.results[0]
		ordered_remove(&st.results, 0)
		if r.generation != st.generation {
			destroy_thumb_result(&r, st.allocator)
			continue
		}
		if allocator == st.allocator {
			return r, true
		}
		out := Thumb_Result{
			generation = r.generation,
			source_id  = r.source_id,
			width      = r.width,
			height     = r.height,
			rgba       = make([]u8, len(r.rgba), allocator),
		}
		copy(out.rgba, r.rgba)
		destroy_thumb_result(&r, st.allocator)
		return out, true
	}
	return {}, false
}

@(private)
downscale_bgra_to_thumb_rgba :: proc(bgra: []u8, stride: i32, src_w, src_h: u32, allocator := context.allocator) -> []u8 {
	out := make([]u8, int(THUMB_W * THUMB_H * 4), allocator)
	// Fill background with dark video slot color (#101117).
	for i := 0; i < int(THUMB_W * THUMB_H); i += 1 {
		out[i*4+0] = 16
		out[i*4+1] = 17
		out[i*4+2] = 23
		out[i*4+3] = 255
	}
	if src_w == 0 || src_h == 0 || len(bgra) == 0 { return out }

	scale := min(f32(THUMB_W) / f32(src_w), f32(THUMB_H) / f32(src_h))
	fit_w := max(u32(f32(src_w) * scale), 1)
	fit_h := max(u32(f32(src_h) * scale), 1)
	off_x := (THUMB_W - fit_w) / 2
	off_y := (THUMB_H - fit_h) / 2

	for dy := u32(0); dy < fit_h; dy += 1 {
		sy := min((dy * src_h) / fit_h, src_h - 1)
		src_row := int(sy) * int(stride)
		dst_row := int((off_y + dy) * THUMB_W)
		for dx := u32(0); dx < fit_w; dx += 1 {
			sx := min((dx * src_w) / fit_w, src_w - 1)
			si := src_row + int(sx) * 4
			if si + 3 >= len(bgra) { continue }
			di := (dst_row + int(off_x + dx)) * 4
			// BGRA -> RGBA with opaque alpha for crisp preview
			out[di+0] = bgra[si+2]
			out[di+1] = bgra[si+1]
			out[di+2] = bgra[si+0]
			out[di+3] = 255
		}
	}
	return out
}

@(private)
thumbnails_worker_loop :: proc(st: ^Source_Thumbnails) {
	sr: Staging_Readback
	defer {
		staging_readback_destroy(&sr)
		free_all(context.temp_allocator)
	}

	for {
		defer free_all(context.temp_allocator)

		sync.mutex_lock(&st.mu)
		alive := st.running
		has_work := len(st.pending) > 0
		src := platform.Capture_Source{}
		gen := st.generation
		if has_work {
			src = st.pending[0]
			ordered_remove(&st.pending, 0)
		}
		sync.mutex_unlock(&st.mu)

		if !alive {
			if has_work { delete(src.title, st.allocator) }
			break
		}
		if !has_work {
			time.sleep(25 * time.Millisecond)
			continue
		}

		src_id := src.id
		cap, _, open_ok := platform.wgc_open_source(st.host, src, false)
		delete(src.title, st.allocator)
		if !open_ok { continue }

		got_rgba: []u8
		for attempt := 0; attempt < 15; attempt += 1 {
			sync.mutex_lock(&st.mu)
			still_valid := st.running && st.generation == gen
			sync.mutex_unlock(&st.mu)
			if !still_valid { break }

			frame, has_frame, closed, ok := platform.wgc_poll_frame(&cap)
			if closed || !ok { break }
			if has_frame && frame.texture != nil {
				if bgra, stride, rok := readback_bgra_texture(&sr, st.host, frame.texture, frame.width, frame.height); rok {
					got_rgba = downscale_bgra_to_thumb_rgba(bgra, stride, frame.width, frame.height, st.allocator)
				}
				frame.texture->Release()
				if got_rgba != nil { break }
			}
			time.sleep(15 * time.Millisecond)
		}
		platform.wgc_close(&cap)

		if got_rgba != nil {
			sync.mutex_lock(&st.mu)
			if st.running && st.generation == gen {
				append(&st.results, Thumb_Result{
					generation = gen,
					source_id  = src_id,
					width      = THUMB_W,
					height     = THUMB_H,
					rgba       = got_rgba,
				})
			} else {
				delete(got_rgba, st.allocator)
			}
			sync.mutex_unlock(&st.mu)
		}
	}
}
