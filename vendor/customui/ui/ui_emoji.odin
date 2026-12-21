package ui

import "core:c"
import "core:mem"
import "core:os"
import stbtt "vendor:stb/truetype"

EMOJI_ATLAS_SIZE :: 512
EMOJI_CELL_SIZE  :: 64
EMOJI_GRID_COLS  :: EMOJI_ATLAS_SIZE / EMOJI_CELL_SIZE // 8
EMOJI_MAX_SLOTS  :: EMOJI_GRID_COLS * EMOJI_GRID_COLS  // 64

Emoji_Slot :: struct {
	cp:       rune,
	occupied: bool,
	u0, v0:   f32,
	u1, v1:   f32,
}

Emoji_Cache :: struct {
	tried_load: bool,
	loaded:     bool,
	ttf_data:   []u8,
	info:       stbtt.fontinfo,
	colr_off:   int,
	cpal_off:   int,
	base_count: int,
	base_off:   int,
	layer_off:  int,
	layer_cnt:  int,
	cpal_colors_off: int,
	cpal_color_cnt:  int,
	tex:        Texture_Handle,
	pixels:     []u8,
	slots:      [EMOJI_MAX_SLOTS]Emoji_Slot,
	next_slot:  int,
}

@(private)
_be_u16 :: proc(d: []u8, off: int) -> u16 {
	if off < 0 || off + 2 > len(d) { return 0 }
	return (u16(d[off]) << 8) | u16(d[off + 1])
}

@(private)
_be_u32 :: proc(d: []u8, off: int) -> u32 {
	if off < 0 || off + 4 > len(d) { return 0 }
	return (u32(d[off]) << 24) | (u32(d[off + 1]) << 16) | (u32(d[off + 2]) << 8) | u32(d[off + 3])
}

@(private)
_find_sfnt_table :: proc(d: []u8, tag: string) -> (off: int, size: int, ok: bool) {
	if len(d) < 12 || len(tag) != 4 { return 0, 0, false }
	nt := int(_be_u16(d, 4))
	for i := 0; i < nt; i += 1 {
		rec := 12 + i * 16
		if rec + 16 > len(d) { break }
		if string(d[rec : rec + 4]) == tag {
			return int(_be_u32(d, rec + 8)), int(_be_u32(d, rec + 12)), true
		}
	}
	return 0, 0, false
}

@(private)
emoji_cache_ensure_init :: proc(ctx: ^Context) -> bool {
	ec := &ctx.emoji
	if ec.tried_load {
		return ec.loaded && ec.tex != TEXTURE_INVALID
	}
	ec.tried_load = true

	candidates := [?]string{
		"C:/Windows/Fonts/seguiemj.ttf",
		"/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf",
	}
	data: []u8
	err: os.Error
	for path in candidates {
		data, err = os.read_entire_file(path, ctx.allocator)
		if err == nil && len(data) > 12 {
			break
		}
		if len(data) > 0 {
			delete(data, ctx.allocator)
			data = nil
		}
	}
	if len(data) == 0 { return false }

	if !stbtt.InitFont(&ec.info, raw_data(data), 0) {
		delete(data, ctx.allocator)
		return false
	}

	colr_off, _, colr_ok := _find_sfnt_table(data, "COLR")
	cpal_off, _, cpal_ok := _find_sfnt_table(data, "CPAL")
	if !colr_ok || !cpal_ok || colr_off + 14 > len(data) || cpal_off + 12 > len(data) {
		delete(data, ctx.allocator)
		return false
	}

	ec.ttf_data = data
	ec.colr_off = colr_off
	ec.cpal_off = cpal_off
	ec.base_count = int(_be_u16(data, colr_off + 2))
	ec.base_off   = colr_off + int(_be_u32(data, colr_off + 4))
	ec.layer_off  = colr_off + int(_be_u32(data, colr_off + 8))
	ec.layer_cnt  = int(_be_u16(data, colr_off + 12))
	ec.cpal_color_cnt  = int(_be_u16(data, cpal_off + 6))
	ec.cpal_colors_off = cpal_off + int(_be_u32(data, cpal_off + 8))

	ec.pixels = make([]u8, EMOJI_ATLAS_SIZE * EMOJI_ATLAS_SIZE * 4, ctx.allocator)
	ec.tex = backend_create_rgba_texture(ctx.backend, EMOJI_ATLAS_SIZE, EMOJI_ATLAS_SIZE, ec.pixels)
	if ec.tex == TEXTURE_INVALID {
		delete(ec.pixels, ctx.allocator)
		ec.pixels = nil
		delete(ec.ttf_data, ctx.allocator)
		ec.ttf_data = nil
		return false
	}

	ec.loaded = true
	return true
}

emoji_cache_destroy :: proc(ctx: ^Context) {
	ec := &ctx.emoji
	if ec.tex != TEXTURE_INVALID && ctx.backend != nil {
		backend_destroy_texture(ctx.backend, ec.tex)
		ec.tex = TEXTURE_INVALID
	}
	if ec.pixels != nil {
		delete(ec.pixels, ctx.allocator)
		ec.pixels = nil
	}
	if ec.ttf_data != nil {
		delete(ec.ttf_data, ctx.allocator)
		ec.ttf_data = nil
	}
	ec^ = {}
}

@(private)
_emoji_find_base :: proc(ec: ^Emoji_Cache, glyph_id: u16) -> (first_layer: int, num_layers: int, ok: bool) {
	lo := 0
	hi := ec.base_count - 1
	d := ec.ttf_data
	for lo <= hi {
		mid := (lo + hi) / 2
		off := ec.base_off + mid * 6
		if off + 6 > len(d) { return 0, 0, false }
		gid := _be_u16(d, off)
		if gid == glyph_id {
			return int(_be_u16(d, off + 2)), int(_be_u16(d, off + 4)), true
		} else if gid < glyph_id {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return 0, 0, false
}

@(private)
_emoji_get_or_raster :: proc(ctx: ^Context, cp: rune) -> (slot: Emoji_Slot, ok: bool) {
	if !emoji_cache_ensure_init(ctx) {
		return {}, false
	}
	ec := &ctx.emoji
	for s in ec.slots {
		if s.occupied && s.cp == cp {
			return s, true
		}
	}

	base_gid := stbtt.FindGlyphIndex(&ec.info, cp)
	if base_gid == 0 {
		return {}, false
	}
	first_layer, num_layers, has_colr := _emoji_find_base(ec, u16(base_gid))
	if !has_colr || num_layers == 0 {
		return {}, false
	}

	idx := ec.next_slot
	ec.next_slot = (ec.next_slot + 1) % EMOJI_MAX_SLOTS
	col := idx % EMOJI_GRID_COLS
	row := idx / EMOJI_GRID_COLS
	dst_x := col * EMOJI_CELL_SIZE
	dst_y := row * EMOJI_CELL_SIZE

	cell_buf: [EMOJI_CELL_SIZE * EMOJI_CELL_SIZE * 4]u8
	pad :: 4
	inner :: f32(EMOJI_CELL_SIZE - pad * 2)
	ascent, descent, line_gap: c.int
	stbtt.GetFontVMetrics(&ec.info, &ascent, &descent, &line_gap)
	scale := inner / max(f32(ascent - descent), 1.0)
	baseline := f32(pad) + f32(ascent) * scale

	// Compute union bbox across all color layers so each emoji sits centered inside its cell.
	ux0, uy0: c.int = 100000, 100000
	ux1, uy1: c.int = -100000, -100000
	for li := 0; li < num_layers; li += 1 {
		lrec := ec.layer_off + (first_layer + li) * 4
		if lrec + 4 > len(ec.ttf_data) { break }
		lgid := c.int(_be_u16(ec.ttf_data, lrec))
		bx0, by0, bx1, by1: c.int
		if stbtt.GetGlyphBox(&ec.info, lgid, &bx0, &by0, &bx1, &by1) != 0 {
			if bx0 < ux0 { ux0 = bx0 }
			if by0 < uy0 { uy0 = by0 }
			if bx1 > ux1 { ux1 = bx1 }
			if by1 > uy1 { uy1 = by1 }
		}
	}
	if ux1 <= ux0 || uy1 <= uy0 {
		return {}, false
	}
	bw := f32(ux1 - ux0)
	bh := f32(uy1 - uy0)
	scale = min(inner / max(bw, 1.0), inner / max(bh, 1.0))
	ox := f32(EMOJI_CELL_SIZE) * 0.5 - (f32(ux0 + ux1) * 0.5) * scale
	oy := f32(EMOJI_CELL_SIZE) * 0.5 + (f32(uy0 + uy1) * 0.5) * scale
	_ = baseline

	alpha_tmp: [EMOJI_CELL_SIZE * EMOJI_CELL_SIZE]u8
	for li := 0; li < num_layers; li += 1 {
		lrec := ec.layer_off + (first_layer + li) * 4
		if lrec + 4 > len(ec.ttf_data) { break }
		lgid := c.int(_be_u16(ec.ttf_data, lrec))
		pidx := int(_be_u16(ec.ttf_data, lrec + 2))
		cr, cg, cb, ca: f32 = 1, 1, 1, 1
		if pidx == 0xFFFF {
			fg := palette(ctx).text_primary
			cr, cg, cb, ca = fg.r, fg.g, fg.b, fg.a
		} else if pidx < ec.cpal_color_cnt {
			coff := ec.cpal_colors_off + pidx * 4
			if coff + 4 <= len(ec.ttf_data) {
				cb = f32(ec.ttf_data[coff + 0]) / 255.0
				cg = f32(ec.ttf_data[coff + 1]) / 255.0
				cr = f32(ec.ttf_data[coff + 2]) / 255.0
				ca = f32(ec.ttf_data[coff + 3]) / 255.0
			}
		}

		ix0, iy0, ix1, iy1: c.int
		stbtt.GetGlyphBitmapBox(&ec.info, lgid, scale, scale, &ix0, &iy0, &ix1, &iy1)
		gw := int(ix1 - ix0)
		gh := int(iy1 - iy0)
		if gw <= 0 || gh <= 0 || gw > EMOJI_CELL_SIZE || gh > EMOJI_CELL_SIZE { continue }
		mem.zero(&alpha_tmp[0], gw * gh)
		stbtt.MakeGlyphBitmap(&ec.info, &alpha_tmp[0], c.int(gw), c.int(gh), c.int(gw), scale, scale, lgid)

		px_base := int(ox + f32(ix0))
		py_base := int(oy + f32(iy0))
		for yy := 0; yy < gh; yy += 1 {
			dy := py_base + yy
			if dy < 0 || dy >= EMOJI_CELL_SIZE { continue }
			for xx := 0; xx < gw; xx += 1 {
				dx := px_base + xx
				if dx < 0 || dx >= EMOJI_CELL_SIZE { continue }
				sa := (f32(alpha_tmp[yy * gw + xx]) / 255.0) * ca
				if sa <= 0.002 { continue }
				off := (dy * EMOJI_CELL_SIZE + dx) * 4
				da := f32(cell_buf[off + 3]) / 255.0
				dr := f32(cell_buf[off + 0]) / 255.0
				dg := f32(cell_buf[off + 1]) / 255.0
				db := f32(cell_buf[off + 2]) / 255.0
				out_a := sa + da * (1.0 - sa)
				if out_a > 0.0001 {
					inv := 1.0 / out_a
					cell_buf[off + 0] = u8(clamp((cr * sa + dr * da * (1.0 - sa)) * inv * 255.0, 0, 255))
					cell_buf[off + 1] = u8(clamp((cg * sa + dg * da * (1.0 - sa)) * inv * 255.0, 0, 255))
					cell_buf[off + 2] = u8(clamp((cb * sa + db * da * (1.0 - sa)) * inv * 255.0, 0, 255))
					cell_buf[off + 3] = u8(clamp(out_a * 255.0, 0, 255))
				}
			}
		}
	}

	// Copy cell into CPU atlas and upload dirty region to GPU.
	for ry := 0; ry < EMOJI_CELL_SIZE; ry += 1 {
		src_off := ry * EMOJI_CELL_SIZE * 4
		dst_off := ((dst_y + ry) * EMOJI_ATLAS_SIZE + dst_x) * 4
		mem.copy(&ec.pixels[dst_off], &cell_buf[src_off], EMOJI_CELL_SIZE * 4)
	}
	if ctx.backend != nil && ctx.backend.update_texture_region != nil {
		ctx.backend->update_texture_region(ec.tex, i32(dst_x), i32(dst_y), EMOJI_CELL_SIZE, EMOJI_CELL_SIZE, cell_buf[:], EMOJI_CELL_SIZE * 4)
	}

	s := Emoji_Slot{
		cp       = cp,
		occupied = true,
		u0       = f32(dst_x) / f32(EMOJI_ATLAS_SIZE),
		v0       = f32(dst_y) / f32(EMOJI_ATLAS_SIZE),
		u1       = f32(dst_x + EMOJI_CELL_SIZE) / f32(EMOJI_ATLAS_SIZE),
		v1       = f32(dst_y + EMOJI_CELL_SIZE) / f32(EMOJI_ATLAS_SIZE),
	}
	ec.slots[idx] = s
	return s, true
}
