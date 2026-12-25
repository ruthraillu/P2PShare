package ui

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import stbtt "vendor:stb/truetype"
import "clay"

ATLAS_SIZE      :: DEFAULT_ATLAS_SIZE
GLYPH_TABLE_CAP :: 1024
ATLAS_NODE_CAP  :: 4096
ASCII_KERN_BASE  :: 32
ASCII_KERN_COUNT :: 96

FONT_ID_TEXT :: u16(0)
FONT_ID_MONO :: u16(1)
FONT_ID_ICON :: u16(2)

// Lucide icon codepoints (verified against assets/lucide/info.json)
ICON_ARCHIVE            :: rune(0xE041)
ICON_ARROW_DOWN         :: rune(0xE042)
ICON_ARROW_LEFT         :: rune(0xE048)
ICON_ARROW_RIGHT        :: rune(0xE049)
ICON_ARROW_UP           :: rune(0xE04A)
ICON_BELL               :: rune(0xE059)
ICON_BOOKMARK           :: rune(0xE060)
ICON_CHECK              :: rune(0xE06C)
ICON_CHEVRON_DOWN       :: rune(0xE06D)
ICON_CHEVRON_LEFT       :: rune(0xE06E)
ICON_CHEVRON_RIGHT      :: rune(0xE06F)
ICON_CHEVRON_UP         :: rune(0xE070)
ICON_CIRCLE_ALERT       :: rune(0xE077)
ICON_CIRCLE_CHECK       :: rune(0xE226)
ICON_CIRCLE_DOT         :: rune(0xE345)
ICON_CODE               :: rune(0xE093)
ICON_COMMAND            :: rune(0xE09A)
ICON_CONTRAST           :: rune(0xE09D)
ICON_COPY               :: rune(0xE09E)
ICON_CPU                :: rune(0xE0A9)
ICON_CROSSHAIR          :: rune(0xE0AC)
ICON_DOWNLOAD           :: rune(0xE0B2)
ICON_EXTERNAL_LINK      :: rune(0xE0B9)
ICON_EYE                :: rune(0xE0BA)
ICON_EYE_OFF            :: rune(0xE0BB)
ICON_FILE               :: rune(0xE0C0)
ICON_FILE_TEXT          :: rune(0xE0CC)
ICON_FOLDER             :: rune(0xE0D7)
ICON_FOLDER_OPEN        :: rune(0xE247)
ICON_GRIP_VERTICAL      :: rune(0xE0EB)
ICON_HARD_DRIVE         :: rune(0xE0ED)
ICON_HASH               :: rune(0xE0EF)
ICON_HOME               :: rune(0xE0F5)
ICON_IMAGE              :: rune(0xE0F6)
ICON_INBOX              :: rune(0xE0F7)
ICON_INFO               :: rune(0xE0F9)
ICON_KEYBOARD           :: rune(0xE284)
ICON_LAYERS             :: rune(0xE529)
ICON_LAYOUT_GRID        :: rune(0xE0FF)
ICON_LIST_TREE          :: rune(0xE408)
ICON_LOCK               :: rune(0xE10B)
ICON_LOG_OUT            :: rune(0xE10E)
ICON_MAXIMIZE_2         :: rune(0xE113)
ICON_MENU               :: rune(0xE115)
ICON_MINIMIZE_2         :: rune(0xE11B)
ICON_MINUS              :: rune(0xE11C)
ICON_MONITOR            :: rune(0xE11D)
ICON_MOON               :: rune(0xE11E)
ICON_MUSIC              :: rune(0xE122)
ICON_PALETTE            :: rune(0xE1DD)
ICON_PANEL_LEFT         :: rune(0xE12A)
ICON_PANEL_RIGHT        :: rune(0xE431)
ICON_PENCIL             :: rune(0xE1F9)
ICON_PIN                :: rune(0xE259)
ICON_PIN_OFF            :: rune(0xE2B6)
ICON_PIPETTE            :: rune(0xE13B)
ICON_PLAY               :: rune(0xE13C)
ICON_PLUS               :: rune(0xE13D)
ICON_REFRESH_CW         :: rune(0xE145)
ICON_SAVE               :: rune(0xE14D)
ICON_SCISSORS           :: rune(0xE14E)
ICON_SEARCH             :: rune(0xE151)
ICON_SETTINGS           :: rune(0xE154)
ICON_SHIELD             :: rune(0xE158)
ICON_SLIDERS_HORIZONTAL :: rune(0xE29A)
ICON_SPARKLES           :: rune(0xE412)
ICON_SQUARE             :: rune(0xE167)
ICON_STAR               :: rune(0xE176)
ICON_SUN                :: rune(0xE178)
ICON_TERMINAL           :: rune(0xE181)
ICON_TRASH_2            :: rune(0xE18E)
ICON_TRIANGLE_ALERT     :: rune(0xE193)
ICON_TYPE               :: rune(0xE198)
ICON_UPLOAD             :: rune(0xE19E)
ICON_USER               :: rune(0xE19F)
ICON_VIDEO              :: rune(0xE1A5)
ICON_VOLUME             :: rune(0xE1A9)
ICON_VOLUME_1           :: rune(0xE1AA)
ICON_VOLUME_2           :: rune(0xE1AB)
ICON_VOLUME_X           :: rune(0xE1AC)
ICON_X                  :: rune(0xE1B2)
ICON_ZAP                :: rune(0xE1B4)
ICON_ZOOM_IN            :: rune(0xE1B6)
ICON_ZOOM_OUT           :: rune(0xE1B7)

Glyph_Key :: struct {
	font_id:   u16,
	size_px:   u16,
	codepoint: rune,
}

Glyph_Info :: struct {
	key:       Glyph_Key,
	occupied:  bool,
	src_x0:    f32,
	src_y0:    f32,
	src_x1:    f32,
	src_y1:    f32,
	off_x:     f32,
	off_y:     f32,
	w:         f32,
	h:         f32,
	advance_x: f32,
}

Atlas_Node :: struct {
	x, y:         i32,
	w, h:         i32,
	max_free:     [2]i32,
	parent:       i32,
	children:     [4]i32,
	has_children: bool,
	taken:        bool,
}

Font_Metrics_Cache :: struct {
	size_px:     u16,
	scale:       f32,
	ascent:      f32,
	descent:     f32,
	line_height: f32,
}

Font_Face :: struct {
	ttf_data:     []u8,
	info:         stbtt.fontinfo,
	raw_ascent:   c.int,
	raw_descent:  c.int,
	raw_line_gap: c.int,
	loaded:       bool,
	path:         string,
}

Font_Atlas :: struct {
	allocator:           mem.Allocator,
	text_face:           Font_Face,
	mono_face:           Font_Face,
	icon_face:           Font_Face,

	has_mono_font:       bool,
	has_icon_font:       bool,
	font_path:           string,
	mono_font_path:      string,
	icon_font_path:      string,

	pixels:              []u8,
	dirty:               bool,
	dirty_x0:            i32,
	dirty_y0:            i32,
	dirty_x1:            i32,
	dirty_y1:            i32,
	nodes:               []Atlas_Node,
	node_count:          i32,
	glyphs:              []Glyph_Info,
	glyph_count:         i32,
	missing_glyph_count: u32,
	reset_count:         u32,
	text_kern_ascii:     [ASCII_KERN_COUNT][ASCII_KERN_COUNT]i16,
	has_text_kern:       bool,
}

@(private)
hash_glyph_key :: proc(k: Glyph_Key) -> u64 {
	h := u64(u32(k.codepoint)) * 0x9e3779b97f4a7c15
	h ~= (u64(k.size_px) | (u64(k.font_id) << 16)) * 0xbf58476d1ce4e5b9
	h ~= h >> 30
	h *= 0xbf58476d1ce4e5b9
	h ~= h >> 27
	return h
}

@(private)
load_font_face :: proc(candidates: []string, allocator: mem.Allocator) -> (face: Font_Face, ok: bool) {
	for path in candidates {
		if len(path) == 0 { continue }
		data, err := os.read_entire_file(path, allocator)
		if err != nil || len(data) == 0 {
			continue
		}
		if stbtt.InitFont(&face.info, raw_data(data), 0) {
			face.ttf_data = data
			face.loaded = true
			face.path = strings.clone(path, allocator)
			stbtt.GetFontVMetrics(&face.info, &face.raw_ascent, &face.raw_descent, &face.raw_line_gap)
			return face, true
		}
		delete(data, allocator)
	}
	return {}, false
}

@(private)
destroy_font_face :: proc(face: ^Font_Face, allocator: mem.Allocator) {
	if face.ttf_data != nil {
		delete(face.ttf_data, allocator)
		face.ttf_data = nil
	}
	if len(face.path) > 0 {
		delete(face.path, allocator)
		face.path = ""
	}
	face.loaded = false
}

font_atlas_init :: proc(atlas: ^Font_Atlas, asset_dir: string = "assets", allocator := context.allocator) -> bool {
	atlas^ = {}
	atlas.allocator = allocator

	dir := len(asset_dir) > 0 ? strings.trim_right(asset_dir, "/\\") : "assets"

	text_candidates := [?]string{
		fmt.tprintf("%s/Inter-Regular.ttf", dir),
		"assets/Inter-Regular.ttf",
		"../assets/Inter-Regular.ttf",
		"C:/Windows/Fonts/segoeui.ttf",
		"C:/Windows/Fonts/arial.ttf",
	}
	text_face, text_ok := load_font_face(text_candidates[:], allocator)
	if !text_ok {
		return false
	}
	atlas.text_face = text_face
	atlas.font_path = text_face.path
	for a := 0; a < ASCII_KERN_COUNT; a += 1 {
		for b := 0; b < ASCII_KERN_COUNT; b += 1 {
			k := stbtt.GetCodepointKernAdvance(&atlas.text_face.info, rune(ASCII_KERN_BASE + a), rune(ASCII_KERN_BASE + b))
			if k != 0 {
				atlas.text_kern_ascii[a][b] = i16(clamp(int(k), -32768, 32767))
				atlas.has_text_kern = true
			}
		}
	}

	mono_candidates := [?]string{
		fmt.tprintf("%s/JetBrainsMono-Regular.ttf", dir),
		"assets/JetBrainsMono-Regular.ttf",
		"../assets/JetBrainsMono-Regular.ttf",
		"C:/Windows/Fonts/consola.ttf",
		"C:/Windows/Fonts/cour.ttf",
	}
	if mono_face, mono_ok := load_font_face(mono_candidates[:], allocator); mono_ok {
		atlas.mono_face = mono_face
		atlas.has_mono_font = true
		atlas.mono_font_path = mono_face.path
	}

	icon_candidates := [?]string{
		fmt.tprintf("%s/lucide/lucide.ttf", dir),
		fmt.tprintf("%s/lucide.ttf", dir),
		"assets/lucide/lucide.ttf",
		"assets/lucide.ttf",
		"../assets/lucide/lucide.ttf",
		"../assets/lucide.ttf",
	}
	if icon_face, icon_ok := load_font_face(icon_candidates[:], allocator); icon_ok {
		atlas.icon_face = icon_face
		atlas.has_icon_font = true
		atlas.icon_font_path = icon_face.path
	}

	atlas.pixels = make([]u8, ATLAS_SIZE * ATLAS_SIZE, allocator)
	atlas.nodes  = make([]Atlas_Node, ATLAS_NODE_CAP, allocator)
	atlas.glyphs = make([]Glyph_Info, GLYPH_TABLE_CAP, allocator)
	font_atlas_reset(atlas)
	return true
}

font_atlas_destroy :: proc(atlas: ^Font_Atlas) {
	alloc := atlas.allocator
	destroy_font_face(&atlas.text_face, alloc)
	destroy_font_face(&atlas.mono_face, alloc)
	destroy_font_face(&atlas.icon_face, alloc)
	atlas.has_mono_font = false
	atlas.has_icon_font = false
	atlas.font_path = ""
	atlas.mono_font_path = ""
	atlas.icon_font_path = ""

	if atlas.pixels != nil {
		delete(atlas.pixels, alloc)
		atlas.pixels = nil
	}
	if atlas.nodes != nil {
		delete(atlas.nodes, alloc)
		atlas.nodes = nil
	}
	if atlas.glyphs != nil {
		delete(atlas.glyphs, alloc)
		atlas.glyphs = nil
	}
}

@(private)
font_atlas_mark_dirty :: proc(atlas: ^Font_Atlas, x0, y0, x1, y1: i32) {
	cx0 := clamp(x0, 0, ATLAS_SIZE)
	cy0 := clamp(y0, 0, ATLAS_SIZE)
	cx1 := clamp(x1, 0, ATLAS_SIZE)
	cy1 := clamp(y1, 0, ATLAS_SIZE)
	if cx1 <= cx0 || cy1 <= cy0 { return }
	if !atlas.dirty {
		atlas.dirty = true
		atlas.dirty_x0 = cx0
		atlas.dirty_y0 = cy0
		atlas.dirty_x1 = cx1
		atlas.dirty_y1 = cy1
	} else {
		atlas.dirty_x0 = min(atlas.dirty_x0, cx0)
		atlas.dirty_y0 = min(atlas.dirty_y0, cy0)
		atlas.dirty_x1 = max(atlas.dirty_x1, cx1)
		atlas.dirty_y1 = max(atlas.dirty_y1, cy1)
	}
}

font_atlas_clear_dirty :: proc(atlas: ^Font_Atlas) {
	atlas.dirty = false
	atlas.dirty_x0 = ATLAS_SIZE
	atlas.dirty_y0 = ATLAS_SIZE
	atlas.dirty_x1 = 0
	atlas.dirty_y1 = 0
}

font_atlas_reset :: proc(atlas: ^Font_Atlas) {
	for &b in atlas.pixels {
		b = 0
	}
	for &g in atlas.glyphs {
		g = {}
	}
	atlas.glyph_count = 0
	atlas.node_count = 1
	atlas.nodes[0] = Atlas_Node{
		x            = 0,
		y            = 0,
		w            = ATLAS_SIZE,
		h            = ATLAS_SIZE,
		max_free     = {ATLAS_SIZE, ATLAS_SIZE},
		parent       = -1,
		children     = {-1, -1, -1, -1},
		has_children = false,
		taken        = false,
	}
	atlas.dirty = false
	font_atlas_mark_dirty(atlas, 0, 0, ATLAS_SIZE, ATLAS_SIZE)
	atlas.reset_count += 1
}

@(private)
font_select :: proc(atlas: ^Font_Atlas, font_id: u16) -> (face: ^Font_Face, eff_id: u16) {
	if font_id == FONT_ID_ICON && atlas.has_icon_font {
		return &atlas.icon_face, FONT_ID_ICON
	}
	if font_id == FONT_ID_MONO && atlas.has_mono_font {
		return &atlas.mono_face, FONT_ID_MONO
	}
	return &atlas.text_face, FONT_ID_TEXT
}

font_atlas_has_glyph :: proc(atlas: ^Font_Atlas, codepoint: rune, font_id: u16 = FONT_ID_TEXT) -> bool {
	if atlas == nil || codepoint == 0 { return false }
	if font_id == FONT_ID_ICON && !atlas.has_icon_font { return false }
	face, _ := font_select(atlas, font_id)
	if !face.loaded { return false }
	return stbtt.FindGlyphIndex(&face.info, codepoint) != 0
}

font_metrics_for_size :: proc(atlas: ^Font_Atlas, size_px: u16, font_id: u16 = FONT_ID_TEXT) -> Font_Metrics_Cache {
	px := max(f32(size_px == 0 ? 14 : size_px), 8.0)
	face, _ := font_select(atlas, font_id)
	scale := stbtt.ScaleForPixelHeight(&face.info, px)
	ascent := f32(face.raw_ascent) * scale
	descent := f32(face.raw_descent) * scale
	line_gap := f32(face.raw_line_gap) * scale
	return Font_Metrics_Cache{
		size_px     = size_px == 0 ? 14 : size_px,
		scale       = scale,
		ascent      = ascent,
		descent     = descent,
		line_height = math.ceil(ascent - descent + line_gap),
	}
}

@(private)
quadtree_update_upwards :: proc(atlas: ^Font_Atlas, node_idx: i32) {
	idx := node_idx
	for idx >= 0 {
		n := &atlas.nodes[idx]
		if n.taken {
			n.max_free = {0, 0}
		} else if !n.has_children {
			n.max_free = {n.w, n.h}
		} else {
			mw: i32 = 0
			mh: i32 = 0
			for c_idx in n.children {
				if c_idx >= 0 {
					c := &atlas.nodes[c_idx]
					if c.max_free[0] > mw { mw = c.max_free[0] }
					if c.max_free[1] > mh { mh = c.max_free[1] }
				}
			}
			n.max_free = {mw, mh}
		}
		idx = n.parent
	}
}

@(private)
quadtree_alloc :: proc(atlas: ^Font_Atlas, req_w, req_h: i32) -> (out_x, out_y: i32, ok: bool) {
	if req_w <= 0 || req_h <= 0 {
		return 0, 0, true
	}
	if atlas.nodes[0].max_free[0] < req_w || atlas.nodes[0].max_free[1] < req_h {
		return 0, 0, false
	}

	idx: i32 = 0
	for {
		n := &atlas.nodes[idx]
		if n.taken {
			return 0, 0, false
		}
		if n.has_children {
			chosen: i32 = -1
			for c_idx in n.children {
				if c_idx >= 0 {
					c := &atlas.nodes[c_idx]
					if c.max_free[0] >= req_w && c.max_free[1] >= req_h {
						chosen = c_idx
						break
					}
				}
			}
			if chosen < 0 {
				return 0, 0, false
			}
			idx = chosen
			continue
		}

		half_w := n.w / 2
		half_h := n.h / 2
		if half_w >= req_w && half_h >= req_h && half_w >= 8 && half_h >= 8 && atlas.node_count + 4 <= ATLAS_NODE_CAP {
			base := atlas.node_count
			atlas.node_count += 4
			rem_w := n.w - half_w
			rem_h := n.h - half_h

			atlas.nodes[base + 0] = Atlas_Node{x = n.x,          y = n.y,          w = half_w, h = half_h, max_free = {half_w, half_h}, parent = idx, children = {-1,-1,-1,-1}}
			atlas.nodes[base + 1] = Atlas_Node{x = n.x + half_w, y = n.y,          w = rem_w,  h = half_h, max_free = {rem_w,  half_h}, parent = idx, children = {-1,-1,-1,-1}}
			atlas.nodes[base + 2] = Atlas_Node{x = n.x,          y = n.y + half_h, w = half_w, h = rem_h,  max_free = {half_w, rem_h},  parent = idx, children = {-1,-1,-1,-1}}
			atlas.nodes[base + 3] = Atlas_Node{x = n.x + half_w, y = n.y + half_h, w = rem_w,  h = rem_h,  max_free = {rem_w,  rem_h},  parent = idx, children = {-1,-1,-1,-1}}

			n.has_children = true
			n.children = {base + 0, base + 1, base + 2, base + 3}
			idx = base + 0
			continue
		}

		n.taken = true
		n.max_free = {0, 0}
		quadtree_update_upwards(atlas, n.parent)
		return n.x, n.y, true
	}
}

font_atlas_get_glyph :: proc(atlas: ^Font_Atlas, codepoint: rune, size_px: u16, font_id: u16 = FONT_ID_TEXT) -> Glyph_Info {
	sz := size_px == 0 ? 14 : size_px
	face, eff_id := font_select(atlas, font_id)
	k := Glyph_Key{font_id = eff_id, size_px = sz, codepoint = codepoint}
	if codepoint < ' ' {
		adv: f32 = 0
		if codepoint == '\t' {
			sp := font_atlas_get_glyph(atlas, ' ', sz, eff_id)
			adv = sp.advance_x * 4.0
		}
		return Glyph_Info{key = k, occupied = true, advance_x = adv}
	}
	mask := u64(GLYPH_TABLE_CAP - 1)
	slot := hash_glyph_key(k) & mask

	for i := u64(0); i < GLYPH_TABLE_CAP; i += 1 {
		idx := (slot + i) & mask
		g := &atlas.glyphs[idx]
		if !g.occupied {
			break
		}
		if g.key == k {
			return g^
		}
	}

	if atlas.glyph_count >= (GLYPH_TABLE_CAP * 7) / 8 {
		font_atlas_reset(atlas)
	}

	if codepoint > ' ' && stbtt.FindGlyphIndex(&face.info, codepoint) == 0 {
		atlas.missing_glyph_count += 1
	}

	m := font_metrics_for_size(atlas, sz, eff_id)
	adv_raw, lsb_raw: c.int
	stbtt.GetCodepointHMetrics(&face.info, codepoint, &adv_raw, &lsb_raw)
	advance_x := f32(adv_raw) * m.scale

	ix0, iy0, ix1, iy1: c.int
	stbtt.GetCodepointBitmapBox(&face.info, codepoint, m.scale, m.scale, &ix0, &iy0, &ix1, &iy1)
	gw := i32(ix1 - ix0)
	gh := i32(iy1 - iy0)

	entry := Glyph_Info{
		key       = k,
		occupied  = true,
		off_x     = f32(ix0),
		off_y     = f32(iy0),
		w         = f32(gw),
		h         = f32(gh),
		advance_x = advance_x,
	}

	if gw > 0 && gh > 0 {
		pad :: 1
		ax, ay, ok := quadtree_alloc(atlas, gw + pad * 2, gh + pad * 2)
		if !ok {
			font_atlas_reset(atlas)
			ax, ay, ok = quadtree_alloc(atlas, gw + pad * 2, gh + pad * 2)
		}
		if ok {
			gx := ax + pad
			gy := ay + pad
			dst_ptr := &atlas.pixels[gy * ATLAS_SIZE + gx]
			stbtt.MakeCodepointBitmap(&face.info, dst_ptr, c.int(gw), c.int(gh), ATLAS_SIZE, m.scale, m.scale, codepoint)
			entry.src_x0 = f32(gx)
			entry.src_y0 = f32(gy)
			entry.src_x1 = f32(gx + gw)
			entry.src_y1 = f32(gy + gh)
			font_atlas_mark_dirty(atlas, ax, ay, ax + gw + pad * 2, ay + gh + pad * 2)
		}
	}

	slot = hash_glyph_key(k) & mask
	for i := u64(0); i < GLYPH_TABLE_CAP; i += 1 {
		idx := (slot + i) & mask
		if !atlas.glyphs[idx].occupied {
			atlas.glyphs[idx] = entry
			atlas.glyph_count += 1
			break
		}
	}
	return entry
}

font_kern_raw :: proc(atlas: ^Font_Atlas, a, b: rune, font_id: u16 = FONT_ID_TEXT) -> c.int {
	if font_id != FONT_ID_TEXT || !atlas.has_text_kern {
		return 0
	}
	if a >= ASCII_KERN_BASE && a < ASCII_KERN_BASE + ASCII_KERN_COUNT && b >= ASCII_KERN_BASE && b < ASCII_KERN_BASE + ASCII_KERN_COUNT {
		return c.int(atlas.text_kern_ascii[int(a) - ASCII_KERN_BASE][int(b) - ASCII_KERN_BASE])
	}
	return stbtt.GetCodepointKernAdvance(&atlas.text_face.info, a, b)
}

font_atlas_measure_string :: proc(atlas: ^Font_Atlas, text: string, size_px: u16, letter_spacing: u16 = 0, font_id: u16 = FONT_ID_TEXT) -> [2]f32 {
	m := font_metrics_for_size(atlas, size_px, font_id)
	if len(text) == 0 {
		return {0, m.line_height}
	}
	x: f32 = 0
	prev_r: rune = 0
	has_prev := false
	for r in text {
		if has_prev {
			kern := font_kern_raw(atlas, prev_r, r, font_id)
			x += f32(kern) * m.scale + f32(letter_spacing)
		}
		g := font_atlas_get_glyph(atlas, r, m.size_px, font_id)
		x += g.advance_x
		prev_r = r
		has_prev = true
	}
	return {x, m.line_height}
}

font_atlas_measure_prefix_width :: proc(atlas: ^Font_Atlas, text: string, byte_end: int, size_px: u16, font_id: u16 = FONT_ID_TEXT) -> f32 {
	n := clamp(byte_end, 0, len(text))
	return font_atlas_measure_string(atlas, text[:n], size_px, 0, font_id).x
}

font_atlas_hit_test_x :: proc(atlas: ^Font_Atlas, text: string, size_px: u16, rel_x: f32, font_id: u16 = FONT_ID_TEXT) -> int {
	if rel_x <= 0 || len(text) == 0 {
		return 0
	}
	m := font_metrics_for_size(atlas, size_px, font_id)
	x: f32 = 0
	prev_r: rune = 0
	has_prev := false
	offset := 0
	for offset < len(text) {
		r, width := utf8.decode_rune_in_string(text[offset:])
		if width <= 0 { break }
		if has_prev {
			x += f32(font_kern_raw(atlas, prev_r, r, font_id)) * m.scale
		}
		g := font_atlas_get_glyph(atlas, r, m.size_px, font_id)
		mid := x + g.advance_x * 0.5
		if rel_x < mid {
			return offset
		}
		x += g.advance_x
		offset += width
		prev_r = r
		has_prev = true
	}
	return len(text)
}

clay_measure_text :: proc "c" (text: clay.StringSlice, config: ^clay.TextElementConfig, user_data: rawptr) -> clay.Dimensions {
	context = runtime.default_context()
	atlas := (^Font_Atlas)(user_data)
	if atlas == nil || text.length <= 0 || text.chars == nil {
		return {width = 0, height = config != nil && config.lineHeight > 0 ? f32(config.lineHeight) : 16}
	}
	str := string(([^]u8)(text.chars)[:text.length])
	sz: u16 = config != nil ? config.fontSize : 14
	ls: u16 = config != nil ? config.letterSpacing : 0
	fid: u16 = config != nil ? config.fontId : FONT_ID_TEXT
	dims := font_atlas_measure_string(atlas, str, sz, ls, fid)
	if config != nil && config.lineHeight > 0 {
		dims.y = f32(config.lineHeight)
	}
	return {width = dims.x, height = dims.y}
}
