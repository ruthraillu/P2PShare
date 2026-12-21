package ui

import "core:math"

OKLCH :: struct {
	l: f32, // 0..1
	c: f32, // >= 0
	h: f32, // radians
}

UI_Theme_Seed :: struct {
	base_hex:   u32,
	accent_hex: u32,
	contrast:   f32, // 0.30 .. 1.00
}

THEME_CUI_DARK :: UI_Theme_Seed{
	base_hex   = 0x0D0D0F,
	accent_hex = 0xF4F4F5,
	contrast   = 0.55,
}

THEME_CUI_LIGHT :: UI_Theme_Seed{
	base_hex   = 0xF7F8F8,
	accent_hex = 0x18181B,
	contrast   = 0.55,
}

THEME_HIGH_CONTRAST :: UI_Theme_Seed{
	base_hex   = 0x09090B,
	accent_hex = 0xFFFFFF,
	contrast   = 1.00,
}

THEME_EMERALD_DARK :: UI_Theme_Seed{
	base_hex   = 0x0D0F0E,
	accent_hex = 0x34D399,
	contrast   = 0.58,
}

THEME_GEMINI_DARK :: UI_Theme_Seed{
	base_hex   = 0x131314,
	accent_hex = 0xA8C7FA,
	contrast   = 0.52,
}

THEME_OMARCHY :: UI_Theme_Seed{
	base_hex   = 0x161822,
	accent_hex = 0xC6D0F5,
	contrast   = 0.58,
}

Shape_Preset :: enum {
	Round,
	Slightly_Round,
	Square,
}

SHAPE_NAMES := [Shape_Preset]string{
	.Round          = "Round",
	.Slightly_Round = "Slightly",
	.Square         = "Square",
}

Surface_Style :: enum u8 {
	Surface, // Default: layered bg_0 / bg_1 chrome + bordered cards
	Flush,   // Hairline-divided (Omarchy / Flea): flat bg_0 + 1px rules
}

SURFACE_STYLE_NAMES := [Surface_Style]string{
	.Surface = "Surface",
	.Flush   = "Flush",
}

UI_Metrics :: struct {
	scale:               f32,
	radius_sm:           f32,
	radius_md:           f32,
	radius_lg:           f32,
	radius_pill:         f32,
	border_width:        f32,
	focus_ring:          f32,
	control_h:           f32,
	row_h:               f32,
	pad_x:               f32,
	pad_y:               f32,
	gap:                 f32,
	top_highlight_alpha: f32,
	shadow_softness:     f32,
	scrollbar_w:         f32,
	scrollbar_hover_w:   f32,
	font_size_xs:        u16,
	font_size_sm:        u16,
	font_size_md:        u16,
	font_size_lg:        u16,
	font_size_title:     u16,
}

UI_Palette :: struct {
	is_dark:              bool,
	semantic_outline:     bool,

	bg_0:                 [4]f32, // App canvas
	bg_1:                 [4]f32, // Card / surface
	bg_2:                 [4]f32, // Elevated / popover
	bg_3:                 [4]f32, // Control rest
	bg_control_hover:     [4]f32,
	bg_control_active:    [4]f32,
	bg_input:             [4]f32,

	border_subtle:        [4]f32,
	border_default:       [4]f32,
	border_hover:         [4]f32,
	hairline:             [4]f32,

	text_primary:         [4]f32,
	text_secondary:       [4]f32,
	text_muted:           [4]f32,

	accent:               [4]f32,
	accent_hover:         [4]f32,
	accent_active:        [4]f32,
	accent_fg:            [4]f32,

	primary_btn_bg:       [4]f32,
	primary_btn_hover:    [4]f32,
	primary_btn_active:   [4]f32,
	primary_btn_border:   [4]f32,
	primary_btn_fg:       [4]f32,

	secondary_btn_bg:     [4]f32,
	secondary_btn_hover:  [4]f32,
	secondary_btn_active: [4]f32,
	secondary_btn_border: [4]f32,

	control_active_bg:    [4]f32,
	control_active_fg:    [4]f32,

	tab_pill_bg:          [4]f32,
	tab_pill_border:      [4]f32,

	selection_bg:         [4]f32,
	selection_border:     [4]f32,
	selection_fg:         [4]f32,
	selection_badge:      [4]f32,

	slider_track:         [4]f32,
	slider_fill:          [4]f32,
	slider_thumb:         [4]f32,

	focus_ring:           [4]f32,
	text_selection:       [4]f32,
	shadow:               [4]f32,
	scrollbar:            [4]f32,
	scrollbar_hover:      [4]f32,

	danger:               [4]f32,
	danger_hover:         [4]f32,
	danger_btn_bg:        [4]f32,
	danger_btn_hover:     [4]f32,
	danger_btn_active:    [4]f32,
	danger_btn_border:    [4]f32,
	danger_btn_text:      [4]f32,
	danger_btn_hover_text:[4]f32,
	info:                 [4]f32,
	success:              [4]f32,
	warning:              [4]f32,
}

Tone :: enum {
	Neutral,
	Info,
	Success,
	Warning,
	Danger,
}

hex_rgba :: proc(hex: u32, a: f32 = 1.0) -> [4]f32 {
	r := f32((hex >> 16) & 0xFF) / 255.0
	g := f32((hex >> 8)  & 0xFF) / 255.0
	b := f32((hex)       & 0xFF) / 255.0
	return {r, g, b, clamp(a, 0, 1)}
}

srgb_channel_to_linear :: proc(c: f32) -> f32 {
	if c <= 0.04045 {
		return c / 12.92
	}
	return math.pow((c + 0.055) / 1.055, 2.4)
}

linear_channel_to_srgb :: proc(c: f32) -> f32 {
	v := clamp(c, 0, 1)
	if v <= 0.0031308 {
		return v * 12.92
	}
	return 1.055 * math.pow(v, 1.0 / 2.4) - 0.055
}

srgb_to_linear :: proc(c: [4]f32) -> [4]f32 {
	return {
		srgb_channel_to_linear(clamp(c.r, 0, 1)),
		srgb_channel_to_linear(clamp(c.g, 0, 1)),
		srgb_channel_to_linear(clamp(c.b, 0, 1)),
		clamp(c.a, 0, 1),
	}
}

linear_to_srgb :: proc(c: [4]f32) -> [4]f32 {
	return {
		linear_channel_to_srgb(c.r),
		linear_channel_to_srgb(c.g),
		linear_channel_to_srgb(c.b),
		clamp(c.a, 0, 1),
	}
}

color_lerp :: proc(a, b: [4]f32, t: f32) -> [4]f32 {
	u := clamp(t, 0, 1)
	return {
		a.r + (b.r - a.r) * u,
		a.g + (b.g - a.g) * u,
		a.b + (b.b - a.b) * u,
		a.a + (b.a - a.a) * u,
	}
}

color_alpha :: proc(c: [4]f32, a: f32) -> [4]f32 {
	return {c.r, c.g, c.b, clamp(c.a * a, 0, 1)}
}

rgb_to_hsv :: proc(r, g, b: f32) -> (h, s, v: f32) {
	cr := clamp(r, 0, 1)
	cg := clamp(g, 0, 1)
	cb := clamp(b, 0, 1)
	cmax := max(cr, max(cg, cb))
	cmin := min(cr, min(cg, cb))
	delta := cmax - cmin

	v = cmax
	s = cmax > 1e-6 ? delta / cmax : 0
	if delta <= 1e-6 {
		h = 0
		return
	}
	if cmax == cr {
		h = 60.0 * math.mod((cg - cb) / delta + 6.0, 6.0)
	} else if cmax == cg {
		h = 60.0 * ((cb - cr) / delta + 2.0)
	} else {
		h = 60.0 * ((cr - cg) / delta + 4.0)
	}
	return
}

hsv_to_srgb :: proc(h, s, v: f32, a: f32 = 1.0) -> [4]f32 {
	hh := math.mod(h, 360.0)
	if hh < 0 { hh += 360.0 }
	ss := clamp(s, 0, 1)
	vv := clamp(v, 0, 1)
	c := vv * ss
	x := c * (1.0 - math.abs(math.mod(hh / 60.0, 2.0) - 1.0))
	m := vv - c

	r, g, b: f32
	switch int(hh / 60.0) % 6 {
	case 0: r, g, b = c, x, 0
	case 1: r, g, b = x, c, 0
	case 2: r, g, b = 0, c, x
	case 3: r, g, b = 0, x, c
	case 4: r, g, b = x, 0, c
	case:   r, g, b = c, 0, x
	}
	return {r + m, g + m, b + m, clamp(a, 0, 1)}
}

hex_to_hsv :: proc(hex: u32) -> (h, s, v: f32) {
	c := hex_rgba(hex)
	return rgb_to_hsv(c.r, c.g, c.b)
}

srgb_to_hex :: proc(c: [4]f32) -> u32 {
	r := u32(math.round(clamp(c.r, 0, 1) * 255.0))
	g := u32(math.round(clamp(c.g, 0, 1) * 255.0))
	b := u32(math.round(clamp(c.b, 0, 1) * 255.0))
	return (r << 16) | (g << 8) | b
}

Palette_Match_Kind :: enum u8 {
	Any,
	Bg,
	Border,
	Text,
}

@(private)
hex_near :: proc(a, b: u32) -> bool {
	dr := int((a >> 16) & 0xFF) - int((b >> 16) & 0xFF)
	dg := int((a >> 8) & 0xFF) - int((b >> 8) & 0xFF)
	db := int(a & 0xFF) - int(b & 0xFF)
	return abs(dr) <= 1 && abs(dg) <= 1 && abs(db) <= 1
}

palette_slot_names_for_hex :: proc(p: UI_Palette, hex: u32, buf: []u8, kind: Palette_Match_Kind = .Any) -> string {
	if len(buf) == 0 { return "" }
	Slot_Pair :: struct {
		name: string,
		hex:  u32,
	}
	bg_slots := [?]Slot_Pair{
		{"bg_0",              srgb_to_hex(p.bg_0)},
		{"bg_1",              srgb_to_hex(p.bg_1)},
		{"bg_2",              srgb_to_hex(p.bg_2)},
		{"bg_3",              srgb_to_hex(p.bg_3)},
		{"bg_input",          srgb_to_hex(p.bg_input)},
		{"bg_control_hover",  srgb_to_hex(p.bg_control_hover)},
		{"bg_control_active", srgb_to_hex(p.bg_control_active)},
		{"primary_btn_bg",    srgb_to_hex(p.primary_btn_bg)},
		{"secondary_btn_bg",  srgb_to_hex(p.secondary_btn_bg)},
		{"selection_bg",      srgb_to_hex(p.selection_bg)},
		{"control_active_bg", srgb_to_hex(p.control_active_bg)},
		{"slider_track",      srgb_to_hex(p.slider_track)},
		{"slider_fill",       srgb_to_hex(p.slider_fill)},
		{"danger_btn_bg",     srgb_to_hex(p.danger_btn_bg)},
	}
	brd_slots := [?]Slot_Pair{
		{"border_subtle",        srgb_to_hex(p.border_subtle)},
		{"border_default",       srgb_to_hex(p.border_default)},
		{"border_hover",         srgb_to_hex(p.border_hover)},
		{"secondary_btn_border", srgb_to_hex(p.secondary_btn_border)},
		{"selection_border",     srgb_to_hex(p.selection_border)},
		{"primary_btn_border",   srgb_to_hex(p.primary_btn_border)},
		{"danger_btn_border",    srgb_to_hex(p.danger_btn_border)},
		{"hairline",             srgb_to_hex(p.hairline)},
	}
	txt_slots := [?]Slot_Pair{
		{"text_primary",   srgb_to_hex(p.text_primary)},
		{"text_secondary", srgb_to_hex(p.text_secondary)},
		{"text_muted",     srgb_to_hex(p.text_muted)},
		{"accent",         srgb_to_hex(p.accent)},
		{"accent_fg",      srgb_to_hex(p.accent_fg)},
		{"primary_btn_fg", srgb_to_hex(p.primary_btn_fg)},
		{"selection_fg",   srgb_to_hex(p.selection_fg)},
		{"info",           srgb_to_hex(p.info)},
		{"success",        srgb_to_hex(p.success)},
		{"warning",        srgb_to_hex(p.warning)},
		{"danger",         srgb_to_hex(p.danger)},
	}

	used := 0
	matched := 0
	append_list :: proc(slots: []Slot_Pair, hex: u32, buf: []u8, used: ^int, matched: ^int) {
		for s in slots {
			if matched^ >= 2 { return }
			if !hex_near(s.hex, hex) { continue }
			sep := matched^ > 0 ? " / " : ""
			if used^ + len(sep) + len(s.name) > len(buf) { return }
			for i := 0; i < len(sep); i += 1 {
				buf[used^] = sep[i]
				used^ += 1
			}
			for i := 0; i < len(s.name); i += 1 {
				buf[used^] = s.name[i]
				used^ += 1
			}
			matched^ += 1
		}
	}

	switch kind {
	case .Bg:
		append_list(bg_slots[:], hex, buf, &used, &matched)
	case .Border:
		append_list(brd_slots[:], hex, buf, &used, &matched)
	case .Text:
		append_list(txt_slots[:], hex, buf, &used, &matched)
	case .Any:
	}

	if matched == 0 {
		append_list(bg_slots[:], hex, buf, &used, &matched)
		append_list(brd_slots[:], hex, buf, &used, &matched)
		append_list(txt_slots[:], hex, buf, &used, &matched)
	}
	return used > 0 ? string(buf[:used]) : ""
}

hsv_to_hex :: proc(h, s, v: f32) -> u32 {
	return srgb_to_hex(hsv_to_srgb(h, s, v))
}

rgb_to_hsl :: proc(r, g, b: f32) -> (h, s, l: f32) {
	cr := clamp(r, 0, 1)
	cg := clamp(g, 0, 1)
	cb := clamp(b, 0, 1)
	cmax := max(cr, max(cg, cb))
	cmin := min(cr, min(cg, cb))
	delta := cmax - cmin

	l = 0.5 * (cmax + cmin)
	if delta <= 1e-6 {
		return 0, 0, l
	}
	denom := 1.0 - math.abs(2.0 * l - 1.0)
	s = denom > 1e-6 ? clamp(delta / denom, 0, 1) : 0
	if cmax == cr {
		h = 60.0 * math.mod((cg - cb) / delta + 6.0, 6.0)
	} else if cmax == cg {
		h = 60.0 * ((cb - cr) / delta + 2.0)
	} else {
		h = 60.0 * ((cr - cg) / delta + 4.0)
	}
	return h, s, l
}

hsl_to_srgb :: proc(h, s, l: f32, a: f32 = 1.0) -> [4]f32 {
	hh := math.mod(h, 360.0)
	if hh < 0 { hh += 360.0 }
	ss := clamp(s, 0, 1)
	ll := clamp(l, 0, 1)
	c := (1.0 - math.abs(2.0 * ll - 1.0)) * ss
	x := c * (1.0 - math.abs(math.mod(hh / 60.0, 2.0) - 1.0))
	m := ll - 0.5 * c
	r, g, b: f32
	switch int(hh / 60.0) % 6 {
	case 0: r, g, b = c, x, 0
	case 1: r, g, b = x, c, 0
	case 2: r, g, b = 0, c, x
	case 3: r, g, b = 0, x, c
	case 4: r, g, b = x, 0, c
	case:   r, g, b = c, 0, x
	}
	return {r + m, g + m, b + m, clamp(a, 0, 1)}
}

hex_to_hsl :: proc(hex: u32) -> (h, s, l: f32) {
	c := hex_rgba(hex)
	return rgb_to_hsl(c.r, c.g, c.b)
}

hsl_to_hex :: proc(h, s, l: f32) -> u32 {
	return srgb_to_hex(hsl_to_srgb(h, s, l))
}

rgb_to_hwb :: proc(r, g, b: f32) -> (h, w, bl: f32) {
	h, _, _ = rgb_to_hsv(r, g, b)
	cr := clamp(r, 0, 1)
	cg := clamp(g, 0, 1)
	cb := clamp(b, 0, 1)
	w = min(cr, min(cg, cb))
	bl = 1.0 - max(cr, max(cg, cb))
	return h, w, bl
}

hwb_to_srgb :: proc(h, w, bl: f32, a: f32 = 1.0) -> [4]f32 {
	ww := clamp(w, 0, 1)
	bb := clamp(bl, 0, 1)
	if ww + bb >= 1.0 {
		gray := ww / (ww + bb)
		return {gray, gray, gray, clamp(a, 0, 1)}
	}
	rgb := hsv_to_srgb(h, 1, 1)
	scale := 1.0 - ww - bb
	return {rgb.r * scale + ww, rgb.g * scale + ww, rgb.b * scale + ww, clamp(a, 0, 1)}
}

hex_to_hwb :: proc(hex: u32) -> (h, w, bl: f32) {
	c := hex_rgba(hex)
	return rgb_to_hwb(c.r, c.g, c.b)
}

hwb_to_hex :: proc(h, w, bl: f32) -> u32 {
	return srgb_to_hex(hwb_to_srgb(h, w, bl))
}

oklch_to_hex :: proc(c: OKLCH) -> u32 {
	return srgb_to_hex(oklch_to_srgb(c))
}

@(private)
cbrtf :: proc(x: f32) -> f32 {
	if x == 0 { return 0 }
	mag := math.pow(math.abs(x), 1.0 / 3.0)
	return x < 0 ? -mag : mag
}

// Exact Bjorn Ottosson sRGB <-> OKLCH conversions
srgb_to_oklch :: proc(c: [4]f32) -> OKLCH {
	lr := srgb_channel_to_linear(clamp(c.r, 0, 1))
	lg := srgb_channel_to_linear(clamp(c.g, 0, 1))
	lb := srgb_channel_to_linear(clamp(c.b, 0, 1))

	l_ := cbrtf(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
	m_ := cbrtf(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
	s_ := cbrtf(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)

	L := 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
	a := 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
	b := 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_

	C := math.sqrt(a * a + b * b)
	H := C > 1e-6 ? math.atan2(b, a) : 0
	return OKLCH{l = L, c = C, h = H}
}

hex_to_oklch :: proc(hex: u32) -> OKLCH {
	return srgb_to_oklch(hex_rgba(hex))
}

@(private)
oklch_to_linear_rgb :: proc(L, C, h: f32) -> [3]f32 {
	a := C * math.cos(h)
	b := C * math.sin(h)

	l_ := L + 0.3963377774 * a + 0.2158037573 * b
	m_ := L - 0.1055613458 * a - 0.0638541728 * b
	s_ := L - 0.0894841775 * a - 1.2914855480 * b

	l := l_ * l_ * l_
	m := m_ * m_ * m_
	s := s_ * s_ * s_

	return {
		+4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
		-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
		-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
	}
}

@(private)
in_srgb_gamut :: proc(rgb: [3]f32) -> bool {
	return rgb.r >= -1e-4 && rgb.r <= 1.0001 &&
	       rgb.g >= -1e-4 && rgb.g <= 1.0001 &&
	       rgb.b >= -1e-4 && rgb.b <= 1.0001
}

// Preserves L and hue by binary-searching chroma inside the sRGB gamut when clipped.
oklch_to_srgb :: proc(col: OKLCH, a: f32 = 1.0) -> [4]f32 {
	L := clamp(col.l, 0, 1)
	C := max(col.c, 0)
	rgb := oklch_to_linear_rgb(L, C, col.h)
	if !in_srgb_gamut(rgb) && C > 0 {
		lo: f32 = 0
		hi := C
		for i := 0; i < 10; i += 1 {
			mid := 0.5 * (lo + hi)
			test := oklch_to_linear_rgb(L, mid, col.h)
			if in_srgb_gamut(test) {
				lo = mid
				rgb = test
			} else {
				hi = mid
			}
		}
	}
	return {
		linear_channel_to_srgb(rgb.r),
		linear_channel_to_srgb(rgb.g),
		linear_channel_to_srgb(rgb.b),
		clamp(a, 0, 1),
	}
}

generate_palette :: proc(seed: UI_Theme_Seed, semantic_outline: bool = false) -> UI_Palette {
	base := hex_to_oklch(seed.base_hex)
	accent := hex_to_oklch(seed.accent_hex)
	is_dark := base.l < 0.5

	// Cap surface chroma <= 0.01 so neutral chrome never acquires a blue/purple tint
	surf_c := min(base.c, 0.01)
	surf_h := base.h
	c_norm := clamp(seed.contrast, 0.30, 1.00)
	step := 0.60 + 0.70 * c_norm

	p: UI_Palette
	p.is_dark = is_dark
	p.semantic_outline = semantic_outline

	if is_dark {
		l0 := clamp(base.l, 0.05, 0.35)
		p.bg_0              = oklch_to_srgb({l0, surf_c, surf_h})
		p.bg_input          = oklch_to_srgb({clamp(l0 + 0.024 * step, 0.06, 0.40), surf_c, surf_h})
		p.bg_1              = oklch_to_srgb({clamp(l0 + 0.048 * step, 0.08, 0.44), surf_c, surf_h})
		p.bg_2              = oklch_to_srgb({clamp(l0 + 0.082 * step, 0.10, 0.48), surf_c, surf_h})
		p.bg_3              = oklch_to_srgb({clamp(l0 + 0.112 * step, 0.12, 0.52), surf_c, surf_h})
		p.bg_control_hover  = oklch_to_srgb({clamp(l0 + 0.155 * step, 0.15, 0.56), surf_c, surf_h})
		p.bg_control_active = oklch_to_srgb({clamp(l0 + 0.072 * step, 0.09, 0.46), surf_c, surf_h})

		p.border_subtle     = oklch_to_srgb({clamp(l0 + 0.092 * step, 0.12, 0.55), surf_c, surf_h})
		p.border_default    = oklch_to_srgb({clamp(l0 + 0.145 * step, 0.16, 0.64), surf_c, surf_h})
		p.border_hover      = oklch_to_srgb({clamp(l0 + 0.228 * step, 0.22, 0.76), surf_c, surf_h})
		p.hairline          = p.border_subtle

		p.text_primary      = oklch_to_srgb({clamp(0.88 + 0.11 * c_norm, 0.85, 0.99), surf_c * 0.5, surf_h})
		p.text_secondary    = oklch_to_srgb({clamp(0.66 + 0.11 * c_norm, 0.62, 0.84), surf_c * 0.6, surf_h})
		p.text_muted        = oklch_to_srgb({clamp(0.49 + 0.09 * c_norm, 0.44, 0.66), surf_c * 0.6, surf_h})

		p.shadow            = hex_rgba(0x000000, 0.58)
		p.scrollbar         = oklch_to_srgb({0.46, surf_c, surf_h}, 0.55)
		p.scrollbar_hover   = oklch_to_srgb({0.72, surf_c, surf_h}, 0.85)
		p.tab_pill_bg       = p.bg_3
		p.tab_pill_border   = p.border_default
		p.selection_bg      = p.bg_3
		p.selection_border  = p.border_hover
		p.selection_fg      = p.text_primary
		p.selection_badge   = p.text_secondary
		p.slider_track      = p.bg_3

		p.danger            = oklch_to_srgb({0.64, 0.20, 0.38})
		p.danger_hover      = oklch_to_srgb({0.74, 0.17, 0.38})
		p.danger_btn_bg     = oklch_to_srgb({0.22, 0.045, 0.35})
		p.danger_btn_hover  = oklch_to_srgb({0.27, 0.065, 0.35})
		p.danger_btn_active = oklch_to_srgb({0.19, 0.040, 0.35})
		p.danger_btn_border = oklch_to_srgb({0.36, 0.095, 0.35})
		p.danger_btn_text       = oklch_to_srgb({0.78, 0.14, 0.35})
		p.danger_btn_hover_text = oklch_to_srgb({0.85, 0.13, 0.35})
		p.info              = oklch_to_srgb({0.72, 0.13, 4.18})
		p.success           = oklch_to_srgb({0.78, 0.17, 2.55})
		p.warning           = oklch_to_srgb({0.80, 0.15, 1.35})
	} else {
		l0 := clamp(base.l, 0.80, 0.985)
		p.bg_0              = oklch_to_srgb({l0, surf_c, surf_h})
		p.bg_1              = oklch_to_srgb({clamp(l0 + 0.022 * step, 0.84, 0.996), surf_c, surf_h})
		p.bg_2              = oklch_to_srgb({clamp(l0 + 0.025 * step, 0.86, 0.999), surf_c, surf_h})
		p.bg_input          = oklch_to_srgb({clamp(l0 - 0.024 * step, 0.78, 0.965), surf_c, surf_h})
		p.bg_3              = oklch_to_srgb({clamp(l0 - 0.056 * step, 0.72, 0.940), surf_c, surf_h})
		p.bg_control_hover  = oklch_to_srgb({clamp(l0 - 0.092 * step, 0.68, 0.910), surf_c, surf_h})
		p.bg_control_active = oklch_to_srgb({clamp(l0 - 0.128 * step, 0.64, 0.880), surf_c, surf_h})

		p.border_subtle     = oklch_to_srgb({clamp(l0 - 0.088 * step, 0.62, 0.910), surf_c, surf_h})
		p.border_default    = oklch_to_srgb({clamp(l0 - 0.150 * step, 0.52, 0.870), surf_c, surf_h})
		p.border_hover      = oklch_to_srgb({clamp(l0 - 0.245 * step, 0.40, 0.800), surf_c, surf_h})
		p.hairline          = p.border_subtle

		p.text_primary      = oklch_to_srgb({clamp(0.24 - 0.14 * c_norm, 0.08, 0.28), surf_c * 0.5, surf_h})
		p.text_secondary    = oklch_to_srgb({clamp(0.46 - 0.10 * c_norm, 0.30, 0.50), surf_c * 0.6, surf_h})
		p.text_muted        = oklch_to_srgb({clamp(0.58 - 0.08 * c_norm, 0.44, 0.62), surf_c * 0.6, surf_h})

		p.shadow            = hex_rgba(0x000000, 0.16)
		p.scrollbar         = oklch_to_srgb({0.66, surf_c, surf_h}, 0.55)
		p.scrollbar_hover   = oklch_to_srgb({0.42, surf_c, surf_h}, 0.85)
		p.tab_pill_bg       = p.bg_1
		p.tab_pill_border   = p.border_default
		p.selection_bg      = oklch_to_srgb({clamp(l0 - 0.075 * step, 0.72, 0.935), surf_c, surf_h})
		p.selection_border  = p.border_hover
		p.selection_fg      = p.text_primary
		p.selection_badge   = p.text_secondary
		p.slider_track      = oklch_to_srgb({clamp(l0 - 0.100 * step, 0.68, 0.90), surf_c, surf_h})
		p.slider_thumb      = oklch_to_srgb({0.995, 0, 0})

		p.danger            = oklch_to_srgb({0.56, 0.21, 0.42})
		p.danger_hover      = oklch_to_srgb({0.48, 0.22, 0.42})
		p.danger_btn_bg     = oklch_to_srgb({0.94, 0.035, 0.35})
		p.danger_btn_hover  = oklch_to_srgb({0.89, 0.055, 0.35})
		p.danger_btn_active = oklch_to_srgb({0.84, 0.070, 0.35})
		p.danger_btn_border = oklch_to_srgb({0.78, 0.095, 0.35})
		p.danger_btn_text       = oklch_to_srgb({0.48, 0.20, 0.38})
		p.danger_btn_hover_text = oklch_to_srgb({0.40, 0.21, 0.38})
		p.info              = oklch_to_srgb({0.54, 0.16, 4.28})
		p.success           = oklch_to_srgb({0.62, 0.17, 2.55})
		p.warning           = oklch_to_srgb({0.68, 0.16, 1.35})
	}

	// Accent + automatic legible foreground
	acc_c := accent.c
	p.accent = oklch_to_srgb({accent.l, acc_c, accent.h})
	if accent.l > 0.62 {
		p.accent_hover  = oklch_to_srgb({min(accent.l + 0.04, 0.995), acc_c, accent.h})
		p.accent_active = oklch_to_srgb({max(accent.l - 0.10, 0.50), acc_c, accent.h})
		p.accent_fg     = hex_rgba(0x0D0D0F)
	} else {
		p.accent_hover  = oklch_to_srgb({min(accent.l + 0.07, 0.92), acc_c, accent.h})
		p.accent_active = oklch_to_srgb({max(accent.l - 0.06, 0.10), acc_c, accent.h})
		p.accent_fg     = hex_rgba(0xF7F8F8)
	}

	p.primary_btn_bg     = p.accent
	p.primary_btn_hover  = p.accent_hover
	p.primary_btn_active = p.accent_active
	p.primary_btn_border = is_dark ? color_alpha(p.accent_hover, 0.25) : color_alpha(p.accent_active, 0.35)
	p.primary_btn_fg     = p.accent_fg

	p.secondary_btn_bg     = p.bg_3
	p.secondary_btn_hover  = p.bg_control_hover
	p.secondary_btn_active = p.bg_control_active
	p.secondary_btn_border = p.border_default

	if semantic_outline {
		p.danger_btn_bg         = p.secondary_btn_bg
		p.danger_btn_hover      = p.secondary_btn_hover
		p.danger_btn_active     = p.secondary_btn_active
		p.danger_btn_border     = color_lerp(p.border_default, p.danger, is_dark ? 0.65 : 0.68)
		p.danger_btn_text       = p.danger
		p.danger_btn_hover_text = p.danger_hover
	}

	p.control_active_bg = p.accent
	p.control_active_fg = p.accent_fg
	p.slider_fill       = p.accent
	p.slider_thumb      = is_dark ? p.accent : p.slider_thumb

	p.focus_ring     = color_alpha(p.accent, is_dark ? 0.55 : 0.45)
	p.text_selection = color_alpha(p.accent, is_dark ? 0.24 : 0.20)

	return p
}

derive_surface_group :: proc(p: ^UI_Palette, lead_hex: u32, contrast: f32, spread: f32 = 1.0) {
	if p == nil { return }
	base := hex_to_oklch(lead_hex)
	surf_c := min(base.c, 0.03)
	c_norm := clamp(contrast, 0.30, 1.00)
	step := (0.60 + 0.70 * c_norm) * clamp(spread, 0.10, 1.50)

	p.bg_0 = hex_rgba(lead_hex)
	if p.is_dark {
		l0 := clamp(base.l, 0.0, 0.45)
		p.bg_input          = oklch_to_srgb({clamp(l0 + 0.024 * step, 0.02, 0.48), surf_c, base.h})
		p.bg_1              = oklch_to_srgb({clamp(l0 + 0.048 * step, 0.04, 0.52), surf_c, base.h})
		p.bg_2              = oklch_to_srgb({clamp(l0 + 0.082 * step, 0.06, 0.56), surf_c, base.h})
		p.bg_3              = oklch_to_srgb({clamp(l0 + 0.112 * step, 0.08, 0.60), surf_c, base.h})
		p.bg_control_hover  = oklch_to_srgb({clamp(l0 + 0.155 * step, 0.11, 0.64), surf_c, base.h})
		p.bg_control_active = oklch_to_srgb({clamp(l0 + 0.072 * step, 0.05, 0.54), surf_c, base.h})
		p.tab_pill_bg       = p.bg_3
		p.slider_track      = p.bg_3
	} else {
		l0 := clamp(base.l, 0.65, 0.995)
		p.bg_1              = oklch_to_srgb({clamp(l0 + 0.022 * step, 0.70, 0.996), surf_c, base.h})
		p.bg_2              = oklch_to_srgb({clamp(l0 + 0.025 * step, 0.72, 0.999), surf_c, base.h})
		p.bg_input          = oklch_to_srgb({clamp(l0 - 0.024 * step, 0.62, 0.965), surf_c, base.h})
		p.bg_3              = oklch_to_srgb({clamp(l0 - 0.056 * step, 0.58, 0.940), surf_c, base.h})
		p.bg_control_hover  = oklch_to_srgb({clamp(l0 - 0.092 * step, 0.54, 0.910), surf_c, base.h})
		p.bg_control_active = oklch_to_srgb({clamp(l0 - 0.128 * step, 0.50, 0.880), surf_c, base.h})
		p.tab_pill_bg       = p.bg_1
		p.slider_track      = oklch_to_srgb({clamp(l0 - 0.100 * step, 0.54, 0.90), surf_c, base.h})
	}
	p.secondary_btn_bg     = p.bg_3
	p.secondary_btn_hover  = p.bg_control_hover
	p.secondary_btn_active = p.bg_control_active
}

derive_border_group :: proc(p: ^UI_Palette, lead_hex: u32, contrast: f32, spread: f32 = 1.0) {
	if p == nil { return }
	b := hex_to_oklch(lead_hex)
	c_norm := clamp(contrast, 0.30, 1.00)
	step := (0.60 + 0.70 * c_norm) * clamp(spread, 0.10, 1.50)

	p.border_default = hex_rgba(lead_hex)
	if p.is_dark {
		p.border_subtle = oklch_to_srgb({clamp(b.l - 0.055 * step, 0.04, 0.85), b.c * 0.85, b.h})
		p.border_hover  = oklch_to_srgb({clamp(b.l + 0.085 * step, 0.10, 0.92), b.c, b.h})
	} else {
		p.border_subtle = oklch_to_srgb({clamp(b.l + 0.060 * step, 0.25, 0.95), b.c * 0.85, b.h})
		p.border_hover  = oklch_to_srgb({clamp(b.l - 0.095 * step, 0.15, 0.82), b.c, b.h})
	}
	p.hairline             = p.border_subtle
	p.secondary_btn_border = p.border_default
	p.tab_pill_border      = p.border_default
	p.selection_border     = p.border_hover
}

derive_text_group :: proc(p: ^UI_Palette, lead_hex: u32, contrast: f32, spread: f32 = 1.0) {
	if p == nil { return }
	t := hex_to_oklch(lead_hex)
	c_norm := clamp(contrast, 0.30, 1.00)
	sp := clamp(spread, 0.10, 1.50)

	p.text_primary = hex_rgba(lead_hex)
	if p.is_dark {
		l_sec := clamp(t.l - (0.20 - 0.03 * c_norm) * sp, 0.20, max(t.l - 0.02, 0.20))
		l_mut := clamp(t.l - (0.36 - 0.05 * c_norm) * sp, 0.15, max(l_sec - 0.02, 0.15))
		p.text_secondary = oklch_to_srgb({l_sec, t.c * 0.80, t.h})
		p.text_muted     = oklch_to_srgb({l_mut, t.c * 0.65, t.h})
	} else {
		l_sec := clamp(t.l + (0.22 - 0.03 * c_norm) * sp, min(t.l + 0.02, 0.78), 0.78)
		l_mut := clamp(t.l + (0.36 - 0.05 * c_norm) * sp, min(l_sec + 0.02, 0.85), 0.85)
		p.text_secondary = oklch_to_srgb({l_sec, t.c * 0.80, t.h})
		p.text_muted     = oklch_to_srgb({l_mut, t.c * 0.65, t.h})
	}
	p.selection_fg    = p.text_primary
	p.selection_badge = p.text_secondary
}

derive_accent_group :: proc(p: ^UI_Palette, lead_hex: u32) {
	if p == nil { return }
	acc := hex_to_oklch(lead_hex)
	p.accent = hex_rgba(lead_hex)
	if acc.l > 0.62 {
		p.accent_hover  = oklch_to_srgb({min(acc.l + 0.04, 0.995), acc.c, acc.h})
		p.accent_active = oklch_to_srgb({max(acc.l - 0.10, 0.50), acc.c, acc.h})
		p.accent_fg     = hex_rgba(0x0D0D0F)
	} else {
		p.accent_hover  = oklch_to_srgb({min(acc.l + 0.07, 0.92), acc.c, acc.h})
		p.accent_active = oklch_to_srgb({max(acc.l - 0.06, 0.10), acc.c, acc.h})
		p.accent_fg     = hex_rgba(0xF7F8F8)
	}
	p.primary_btn_bg     = p.accent
	p.primary_btn_hover  = p.accent_hover
	p.primary_btn_active = p.accent_active
	p.primary_btn_border = p.is_dark ? color_alpha(p.accent_hover, 0.25) : color_alpha(p.accent_active, 0.35)
	p.primary_btn_fg     = p.accent_fg
	p.control_active_bg  = p.accent
	p.control_active_fg  = p.accent_fg
	p.slider_fill        = p.accent
	if p.is_dark {
		p.slider_thumb = p.accent
	}
	p.focus_ring     = color_alpha(p.accent, p.is_dark ? 0.55 : 0.45)
	p.text_selection = color_alpha(p.accent, p.is_dark ? 0.24 : 0.20)
	p.selection_bg   = color_lerp(p.bg_3, p.accent, p.is_dark ? 0.18 : 0.14)
}

tone_colors :: proc(p: UI_Palette, tone: Tone) -> (bg, border, fg: [4]f32) {
	sem: [4]f32
	switch tone {
	case .Neutral:
		return p.bg_3, p.border_default, p.text_secondary
	case .Info:
		sem = p.info
	case .Success:
		sem = p.success
	case .Warning:
		sem = p.warning
	case .Danger:
		sem = p.danger
	}
	if p.semantic_outline {
		bg     = p.bg_1
		border = color_lerp(p.border_default, sem, p.is_dark ? 0.65 : 0.68)
	} else {
		bg     = color_lerp(p.bg_1, sem, p.is_dark ? 0.12 : 0.10)
		border = color_lerp(p.border_default, sem, p.is_dark ? 0.35 : 0.38)
	}
	fg     = sem
	return bg, border, fg
}

resolve_metrics :: proc(shape: Shape_Preset = .Round, ui_scale: f32 = 1.0, is_touch: bool = false) -> UI_Metrics {
	m := UI_Metrics{
		radius_sm           = 6,
		radius_md           = 10,
		radius_lg           = 14,
		radius_pill         = 999,
		border_width        = 1.0,
		focus_ring          = 1.5,
		control_h           = 34,
		row_h               = 46,
		pad_x               = 12,
		pad_y               = 8,
		gap                 = 8,
		top_highlight_alpha = 0.05,
		shadow_softness     = 14,
		scrollbar_w         = 6,
		scrollbar_hover_w   = 9,
		font_size_xs        = 12,
		font_size_sm        = 13,
		font_size_md        = 14,
		font_size_lg        = 16,
		font_size_title     = 17,
	}

	switch shape {
	case .Round:
		// Round preset: pill buttons and fuller container radii (6 / 10 / 14 / 999)
	case .Slightly_Round:
		m.radius_sm   = 4
		m.radius_md   = 6
		m.radius_lg   = 9
		m.radius_pill = 6
	case .Square:
		m.radius_sm   = 0
		m.radius_md   = 2
		m.radius_lg   = 2
		m.radius_pill = 2
	}

	s := clamp(ui_scale, 0.75, 3.0)
	m.scale             = s
	m.radius_sm         = math.round(m.radius_sm * s)
	m.radius_md         = math.round(m.radius_md * s)
	m.radius_lg         = math.round(m.radius_lg * s)
	if m.radius_pill < 900 {
		m.radius_pill   = math.round(m.radius_pill * s)
	}
	m.border_width      = max(math.round(m.border_width * s), 1.0)
	m.focus_ring        = max(m.focus_ring * s, 1.0)
	m.control_h         = math.round(m.control_h * s)
	m.row_h             = math.round(m.row_h * s)
	m.pad_x             = math.round(m.pad_x * s)
	m.pad_y             = math.round(m.pad_y * s)
	m.gap               = math.round(m.gap * s)
	m.shadow_softness   = math.round(m.shadow_softness * s)
	m.scrollbar_w       = max(math.round(m.scrollbar_w * s), 4.0)
	m.scrollbar_hover_w = max(math.round(m.scrollbar_hover_w * s), 6.0)
	m.font_size_xs      = u16(max(math.round(f32(m.font_size_xs) * s), 9))
	m.font_size_sm      = u16(max(math.round(f32(m.font_size_sm) * s), 10))
	m.font_size_md      = u16(max(math.round(f32(m.font_size_md) * s), 11))
	m.font_size_lg      = u16(max(math.round(f32(m.font_size_lg) * s), 12))
	m.font_size_title   = u16(max(math.round(f32(m.font_size_title) * s), 12))

	if is_touch {
		m.control_h = max(m.control_h, math.round(44 * s))
		m.row_h     = max(m.row_h, math.round(48 * s))
	}

	return m
}
