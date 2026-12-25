package ui

import "core:math"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"
import sdl3 "vendor:sdl3"
import "clay"

Button_Variant :: enum {
	Primary,
	Secondary,
	Ghost,
	Destructive,
	Icon_Label,
}

icon :: proc(ctx: ^Context, r: rune, size_px: u16, color: [4]f32, fallback: string = "") {
	if ctx.font != nil && r != 0 && font_atlas_has_glyph(ctx.font, r, FONT_ID_ICON) {
		s := frame_rune(ctx, r)
		clay.TextDynamic(s, clay.TextElementConfig{
			textColor = color,
			fontId    = FONT_ID_ICON,
			fontSize  = size_px,
		})
	} else if len(fallback) > 0 {
		clay.TextDynamic(fallback, clay.TextElementConfig{
			textColor = color,
			fontId    = FONT_ID_TEXT,
			fontSize  = size_px,
		})
	}
}

section_label :: proc(ctx: ^Context, title: string, font_id: u16 = FONT_ID_TEXT) {
	m := metrics(ctx)
	p := palette(ctx)
	clay.TextDynamic(title, clay.TextElementConfig{
		textColor = p.text_secondary,
		fontId    = font_id,
		fontSize  = m.font_size_xs,
	})
}

button :: proc(ctx: ^Context, id_label: string, variant: Button_Variant = .Secondary, icon_rune: rune = 0, icon_fallback: string = "", selected: bool = false, full_width: bool = false) -> Signal {
	key, display := key_from_string(id_label)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Button") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	hot_t := b != nil ? b.hot_t : 0
	act_t := b != nil ? b.active_t : 0
	foc_t := b != nil ? b.focus_t : 0

	in_grp, grp_first, grp_last, grp_rad := _button_group_slot(ctx)

	bg_base, bg_hover, bg_act, text_col, border_col: [4]f32
	switch variant {
	case .Primary:
		bg_base    = p.primary_btn_bg
		bg_hover   = p.primary_btn_hover
		bg_act     = p.primary_btn_active
		text_col   = p.primary_btn_fg
		border_col = p.primary_btn_border
	case .Secondary, .Icon_Label:
		if in_grp {
			bg_base    = selected ? p.selection_bg : color_alpha(p.bg_control_hover, 0.0)
			bg_hover   = p.bg_control_hover
			bg_act     = p.bg_control_active
			text_col   = p.text_primary
			border_col = {}
		} else {
			bg_base    = selected ? p.secondary_btn_hover : p.secondary_btn_bg
			bg_hover   = p.secondary_btn_hover
			bg_act     = p.secondary_btn_active
			text_col   = p.text_primary
			border_col = color_lerp(p.secondary_btn_border, p.border_hover, hot_t)
		}
	case .Ghost:
		bg_base    = selected ? p.selection_bg : color_alpha(p.bg_control_hover, 0.0)
		bg_hover   = p.bg_control_hover
		bg_act     = p.bg_control_active
		if in_grp || selected {
			text_col = p.text_primary
		} else {
			text_col = color_lerp(p.text_secondary, p.text_primary, hot_t)
		}
		border_col = {}
	case .Destructive:
		if p.semantic_outline {
			bg_base    = p.secondary_btn_bg
			bg_hover   = p.secondary_btn_hover
			bg_act     = p.secondary_btn_active
			text_col   = color_lerp(p.danger, p.danger_hover, hot_t)
			border_col = color_lerp(color_lerp(p.border_default, p.danger, p.is_dark ? 0.65 : 0.68), p.danger_hover, hot_t)
		} else {
			bg_base    = p.danger_btn_bg
			bg_hover   = p.danger_btn_hover
			bg_act     = p.danger_btn_active
			text_col   = color_lerp(p.danger_btn_text, p.danger_btn_hover_text, hot_t)
			border_col = p.danger_btn_border
		}
	}

	bg := color_lerp(bg_base, bg_hover, hot_t)
	bg = color_lerp(bg, bg_act, act_t)

	if disabled {
		bg = (in_grp || variant == .Ghost) ? {} : color_alpha(p.bg_3, 0.45)
		text_col = color_alpha(p.text_muted, 0.40)
		border_col = color_alpha(p.border_subtle, 0.45)
	}

	top_c := bg
	bot_c := bg
	has_grad := !disabled && variant != .Ghost && !in_grp && act_t > 0.01
	if has_grad {
		top_c = color_lerp(top_c, {0, 0, 0, bg.a}, act_t * 0.16)
		bot_c = color_lerp(bot_c, {1, 1, 1, bg.a}, act_t * 0.04)
	}

	extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_gradient = has_grad,
		top_color    = top_c,
		bot_color    = bot_c,
		has_focus    = !in_grp && foc_t > 0.05 && !disabled,
		focus_color  = color_alpha(p.focus_ring, foc_t),
		focus_thick  = m.focus_ring,
	})

	bw := in_grp ? u16(0) : u16(border_col.a > 0.001 ? math.round(m.border_width) : 0)
	pill_extra := (m.radius_pill > 900 && len(display) > 0) ? math.round(4 * m.scale) : 0
	h_pad := u16(len(display) == 0 ? math.round(10 * m.scale) : math.round(m.pad_x + pill_extra))
	inner_pad := u16(len(display) == 0 ? math.round(10 * m.scale) : math.round(m.pad_x))
	pad_l := in_grp ? inner_pad : h_pad
	pad_r := in_grp ? inner_pad : h_pad
	btn_rad := m.radius_pill > 900 ? m.control_h * 0.5 : m.radius_md
	inner_grp_rad := max(grp_rad - math.round(m.border_width), 0)
	corner_r := in_grp ? clay.CornerRadius{
		topLeft     = grp_first ? inner_grp_rad : 0,
		bottomLeft  = grp_first ? inner_grp_rad : 0,
		topRight    = grp_last ? inner_grp_rad : 0,
		bottomRight = grp_last ? inner_grp_rad : 0,
	} : clay.CornerRadiusAll(btn_rad)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = full_width ? clay.SizingGrow() : clay.SizingFit(), height = in_grp ? clay.SizingGrow() : clay.SizingFixed(m.control_h)},
			padding         = {left = pad_l, right = pad_r, top = 0, bottom = 0},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {x = .Center, y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = corner_r,
		border          = {color = border_col, width = clay.BorderOutside(bw)},
		userData        = extra,
	}) {
		if (variant == .Icon_Label || icon_rune != 0) && (icon_rune != 0 || len(icon_fallback) > 0) {
			ic := (variant == .Primary || disabled) ? text_col : color_lerp(p.text_secondary, text_col, hot_t)
			icon(ctx, icon_rune, m.font_size_md, ic, icon_fallback)
		}
		if len(display) > 0 {
			clay.TextDynamic(display, clay.TextElementConfig{
				textColor = text_col,
				fontSize  = m.font_size_md,
			})
		}
	}

	return sig
}

@(private)
_button_group_slot :: proc(ctx: ^Context) -> (in_group: bool, is_first: bool, is_last: bool, rad: f32) {
	if ctx.btn_group_top <= 0 {
		return false, false, false, 0
	}
	grp := &ctx.btn_group_stack[ctx.btn_group_top - 1]
	idx := grp.item_count
	grp.item_count += 1
	if idx > 0 {
		p := palette(ctx)
		div_col := color_lerp(p.border_default, p.border_hover, 0.45)
		if clay.UI()({
			layout = {
				sizing = {width = clay.SizingFixed(1), height = clay.SizingGrow()},
			},
			backgroundColor = div_col,
		}) {}
	}
	return true, idx == 0, grp.prev_count > 0 && idx == grp.prev_count - 1, grp.radius
}

@(deferred_in_out = _button_group_end)
button_group :: proc(ctx: ^Context, id: string) -> bool {
	key, _ := key_from_string(id)
	box := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)

	prev_count := box != nil && box.anim_init ? int(math.round(box.anim_w)) : 0
	if prev_count == 0 {
		ctx.is_animating = true
	}
	grp_rad := min(m.radius_md, m.control_h * 0.5)
	bw := u16(math.round(m.border_width))
	brd_col := color_lerp(p.border_default, p.border_hover, 0.45)

	if ctx.btn_group_top < len(ctx.btn_group_stack) {
		ctx.btn_group_stack[ctx.btn_group_top] = Button_Group_Frame{
			key        = key,
			item_count = 0,
			prev_count = prev_count,
			radius     = grp_rad,
		}
		ctx.btn_group_top += 1
	}

	clay._OpenElementWithId(clay_id(key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(m.control_h)},
			padding         = {left = bw, right = bw, top = bw, bottom = bw},
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = p.secondary_btn_bg,
		cornerRadius    = clay.CornerRadiusAll(grp_rad),
		border          = {color = brd_col, width = clay.BorderOutside(bw)},
	})
	return true
}

@(private)
_button_group_end :: proc(ctx: ^Context, id: string, opened: bool) {
	if !opened { return }
	clay._CloseElement()
	if ctx.btn_group_top > 0 {
		ctx.btn_group_top -= 1
		grp := ctx.btn_group_stack[ctx.btn_group_top]
		if box := get_box(ctx, grp.key); box != nil {
			if grp.item_count != grp.prev_count {
				ctx.is_animating = true
			}
			box.anim_w = f32(grp.item_count)
			box.anim_init = true
		}
	}
}

@(private)
_segmented_control_cell :: proc(
	ctx: ^Context,
	id: string,
	labels: []string,
	idx: int,
	selected: ^int,
	nav_handled: ^bool,
	cols: int,
	is_grid: bool,
	full_width: bool,
	has_pill: bool,
	inner_rad: f32,
	item_pad: u16,
	m: UI_Metrics,
	p: UI_Palette,
) -> (changed: bool) {
	lbl := labels[idx]
	tk, _ := key_from_string(id, u32(idx + 1))
	sig := signal_from_key(ctx, tk)
	tb := get_box(ctx, tk)
	is_sel := idx == selected^
	if (clicked(sig) || (.Keyboard_Pressed in sig.flags)) && !is_sel {
		selected^ = idx
		changed = true
	}
	if !nav_handled^ && ctx.focused_key == tk {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			target := -1
			if ev.key == sdl3.K_LEFT {
				target = (idx - 1 + len(labels)) % len(labels)
			} else if ev.key == sdl3.K_RIGHT {
				target = (idx + 1) % len(labels)
			} else if is_grid && ev.key == sdl3.K_UP && idx - cols >= 0 {
				target = idx - cols
			} else if is_grid && ev.key == sdl3.K_DOWN && idx + cols < len(labels) {
				target = idx + cols
			}
			if target >= 0 && target != idx {
				nk, _ := key_from_string(id, u32(target + 1))
				ctx.focused_key = nk
				nav_handled^ = true
				break
			}
		}
	}

	hot_t := tb != nil ? tb.hot_t : 0
	foc_t := tb != nil ? tb.focus_t : 0
	tc := is_sel ? p.text_primary : color_lerp(p.text_muted, p.text_primary, hot_t)

	tab_extra := foc_t > 0.05 ? alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = true,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	}) : nil

	fallback_bg := (is_sel && !has_pill) ? p.tab_pill_bg : [4]f32{}
	fallback_brd := (is_sel && !has_pill) ? clay.BorderElementConfig{color = p.tab_pill_border, width = clay.BorderOutside(u16(m.border_width))} : clay.BorderElementConfig{}
	disp_lbl := lbl
	overflowed := false
	if (is_grid || full_width) && tb != nil && rect_width(tb.rect) > 1 {
		avail_w := max(rect_width(tb.rect) - f32(item_pad) * 2, 12)
		disp_lbl = truncate_text_ellipsis(ctx, lbl, avail_w, m.font_size_md)
		overflowed = disp_lbl != lbl
	}
	if clay.UI(clay_id(tk))({
		layout = {
			sizing         = {width = (full_width || is_grid) ? clay.SizingGrow() : clay.SizingFit(), height = clay.SizingGrow()},
			padding        = {left = item_pad, right = item_pad},
			childAlignment = {x = .Center, y = .Center},
		},
		backgroundColor = fallback_bg,
		cornerRadius    = clay.CornerRadiusAll(inner_rad),
		border          = fallback_brd,
		userData        = tab_extra,
	}) {
		clay.TextDynamic(disp_lbl, clay.TextElementConfig{
			textColor = tc,
			fontSize  = m.font_size_md,
			wrapMode  = .None,
		})
	}
	if overflowed {
		tooltip(ctx, tk, lbl)
	}
	return changed
}

segmented_control :: proc(ctx: ^Context, id: string, labels: []string, selected: ^int, full_width: bool = false, columns: int = 0) -> (changed: bool) {
	if len(labels) == 0 { return false }
	bar_key, _ := key_from_string(id)
	bar_box := get_box(ctx, bar_key)
	if ctx.inspect_mode { inspect_tag_box(ctx, bar_key, "Segmented Control") }
	m := metrics(ctx)
	p := palette(ctx)

	is_grid := columns > 0
	cols := is_grid ? max(columns, 1) : len(labels)
	pad := u16(max(math.round(3 * m.scale), 2))
	gap := u16(max(math.round(2 * m.scale), 1))
	cell_h := max(m.control_h + 2 - f32(pad) * 2, math.round(24 * m.scale))
	pill_rad := min(m.radius_pill, (m.control_h + 2) * 0.5)
	inner_rad := ctx.shape == .Square ? f32(0) : max(pill_rad - f32(pad), 2)

	sel_idx := clamp(selected^, 0, len(labels) - 1)
	tab_key, _ := key_from_string(id, u32(sel_idx + 1))
	tab_box := get_box(ctx, tab_key, false)

	pill_x: f32 = 0
	pill_y: f32 = 0
	pill_w: f32 = 0
	pill_h: f32 = 0
	if bar_box != nil && rect_width(bar_box.rect) > 1 && tab_box != nil && rect_width(tab_box.rect) > 1 {
		target_x := tab_box.rect.x0 - bar_box.rect.x0
		target_y := tab_box.rect.y0 - bar_box.rect.y0
		target_w := rect_width(tab_box.rect)
		target_h := rect_height(tab_box.rect)
		if !bar_box.anim_init {
			bar_box.anim_x = target_x
			bar_box.anim_y = target_y
			bar_box.anim_w = target_w
			bar_box.anim_h = target_h
			bar_box.anim_init = true
		} else {
			anim_towards(ctx, &bar_box.anim_x, target_x, 22.0, 0.25)
			anim_towards(ctx, &bar_box.anim_w, target_w, 22.0, 0.25)
			if is_grid {
				anim_towards(ctx, &bar_box.anim_y, target_y, 22.0, 0.25)
				anim_towards(ctx, &bar_box.anim_h, target_h, 22.0, 0.25)
			} else {
				bar_box.anim_y = target_y
				bar_box.anim_h = target_h
			}
		}
		pill_x = bar_box.anim_x
		pill_y = bar_box.anim_y
		pill_w = bar_box.anim_w
		pill_h = bar_box.anim_h
	}
	has_pill := pill_w > 2 && (!is_grid || pill_h > 2)
	if !has_pill {
		ctx.is_animating = true
	}

	extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_pill    = has_pill,
		pill_x      = pill_x,
		pill_y      = is_grid ? pill_y : 0,
		pill_w      = pill_w,
		pill_h      = is_grid ? pill_h : 0,
		pill_color  = p.tab_pill_bg,
		pill_border = p.tab_pill_border,
		pill_radii  = {inner_rad, inner_rad, inner_rad, inner_rad},
	})

	item_pad := u16(max(math.round((is_grid ? 8 : 11) * m.scale), 6))
	nav_handled := false
	if is_grid {
		rows := (len(labels) + cols - 1) / cols
		if clay.UI(clay_id(bar_key))({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				padding         = {left = pad, right = pad, top = pad, bottom = pad},
				childGap        = gap,
				layoutDirection = .TopToBottom,
			},
			backgroundColor = p.bg_input,
			cornerRadius    = clay.CornerRadiusAll(pill_rad),
			border          = {color = p.border_subtle, width = clay.BorderOutside(u16(m.border_width))},
			userData        = extra,
		}) {
			for r := 0; r < rows; r += 1 {
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(cell_h)},
						childGap        = gap,
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
				}) {
					for c := 0; c < cols; c += 1 {
						idx := r * cols + c
						if idx >= len(labels) {
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}}}) {}
							continue
						}
						if _segmented_control_cell(ctx, id, labels, idx, selected, &nav_handled, cols, true, full_width, has_pill, inner_rad, item_pad, m, p) {
							changed = true
						}
					}
				}
			}
		}
	} else {
		if clay.UI(clay_id(bar_key))({
			layout = {
				sizing          = {width = full_width ? clay.SizingGrow() : clay.SizingFit(), height = clay.SizingFixed(m.control_h + 2)},
				padding         = {left = pad, right = pad, top = pad, bottom = pad},
				childGap        = gap,
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
			backgroundColor = p.bg_input,
			cornerRadius    = clay.CornerRadiusAll(pill_rad),
			border          = {color = p.border_subtle, width = clay.BorderOutside(u16(m.border_width))},
			userData        = extra,
		}) {
			for idx in 0 ..< len(labels) {
				if _segmented_control_cell(ctx, id, labels, idx, selected, &nav_handled, cols, false, full_width, has_pill, inner_rad, item_pad, m, p) {
					changed = true
				}
			}
		}
	}
	return changed
}

@(deferred_none = _card_end)
card :: proc(ctx: ^Context) -> bool {
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)
	vpad := u16(max(math.round(2 * m.scale), 1))
	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = {left = 0, right = 0, top = vpad, bottom = vpad},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = flush ? p.bg_0 : p.bg_1,
		cornerRadius    = clay.CornerRadiusAll(flush ? 0 : m.radius_lg),
		border          = {color = p.border_subtle, width = clay.BorderOutside(u16(m.border_width))},
	})
	return true
}

@(private)
_card_end :: proc() {
	clay._CloseElement()
}

hairline :: proc(ctx: ^Context, inset: f32 = 12) {
	m := metrics(ctx)
	p := palette(ctx)
	pad := u16(max(math.round(inset * m.scale), 0))
	if clay.UI()({
		layout = {
			sizing  = {width = clay.SizingGrow(), height = clay.SizingFixed(1)},
			padding = {left = pad, right = pad},
		},
	}) {
		if clay.UI()({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(1)}},
			backgroundColor = p.hairline,
		}) {}
	}
}

@(deferred_none = _row_end)
settings_row :: proc(ctx: ^Context, title: string, subtitle: string = "", icon_rune: rune = 0) -> bool {
	m := metrics(ctx)
	p := palette(ctx)
	hpad := u16(math.round(m.pad_x + 2 * m.scale))
	vpad := u16(max(math.round(6 * m.scale), 4))
	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit({min = m.row_h})},
			padding         = {left = hpad, right = hpad, top = vpad, bottom = vpad},
			childGap        = u16(m.gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	})
	if icon_rune != 0 {
		icon(ctx, icon_rune, m.font_size_md + 1, p.text_secondary)
	}
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = 2,
			layoutDirection = .TopToBottom,
		},
	}) {
		clay.TextDynamic(title, clay.TextElementConfig{
			textColor = p.text_primary,
			fontSize  = m.font_size_md,
		})
		if len(subtitle) > 0 {
			clay.TextDynamic(subtitle, clay.TextElementConfig{
				textColor = p.text_muted,
				fontSize  = m.font_size_sm,
			})
		}
	}
	return true
}

@(private)
_row_end :: proc() {
	clay._CloseElement()
}

toggle_switch :: proc(ctx: ^Context, id: string, value: ^bool) -> Signal {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key, true, true, value^)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Toggle Switch") }
	if clicked(sig) {
		value^ = !value^
		sig.flags += {.Commit}
	}

	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	tog_t := b != nil ? b.toggle_t : (value^ ? f32(1) : f32(0))
	hot_t := b != nil ? b.hot_t : 0
	act_t := b != nil ? b.active_t : 0
	foc_t := b != nil ? b.focus_t : 0

	track_off := color_lerp(p.bg_3, p.bg_control_hover, hot_t)
	track_on  := color_lerp(p.control_active_bg, p.accent_hover, hot_t)
	track_col := color_lerp(track_off, track_on, tog_t)
	if disabled {
		track_col = color_alpha(p.bg_3, 0.45)
	}

	track_h := math.round(24 * m.scale)
	track_w := math.round(44 * m.scale)
	rad := ctx.shape == .Square ? f32(0) : track_h * 0.5

	rect_extra := foc_t > 0.05 && !disabled ? alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = true,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	}) : nil

	knob_off := p.is_dark ? p.text_primary : p.bg_1
	knob_col := disabled ? p.text_muted : color_lerp(knob_off, p.control_active_fg, tog_t)
	knob_extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Toggle_Knob,
		t0      = tog_t,
		t2      = act_t,
		color_a = knob_col,
	})

	if clay.UI(clay_id(key))({
		layout          = {sizing = {width = clay.SizingFixed(track_w), height = clay.SizingFixed(track_h)}},
		backgroundColor = track_col,
		cornerRadius    = clay.CornerRadiusAll(rad),
		border          = {color = color_lerp(p.border_default, p.accent_hover, tog_t), width = clay.BorderOutside(u16(m.border_width))},
		userData        = rect_extra,
	}) {
		if clay.UI()({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
			custom = {customData = knob_extra},
		}) {}
	}
	return sig
}

checkbox :: proc(ctx: ^Context, id_label: string, value: ^bool) -> Signal {
	key, display := key_from_string(id_label)
	sig := signal_from_key(ctx, key, true, true, value^)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Checkbox") }
	if clicked(sig) {
		value^ = !value^
		sig.flags += {.Commit}
	}

	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	tog_t := b != nil ? b.toggle_t : (value^ ? f32(1) : f32(0))
	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0

	box_off := color_lerp(p.bg_input, p.bg_control_hover, hot_t)
	box_on  := color_lerp(p.control_active_bg, p.accent_hover, hot_t)
	box_col := color_lerp(box_off, box_on, tog_t)
	brd_col := color_lerp(color_lerp(p.border_default, p.border_hover, hot_t), p.accent_hover, tog_t)

	box_extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = foc_t > 0.05 && !disabled,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	})
	mark_extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Checkbox_Mark,
		t0      = tog_t,
		color_a = p.control_active_fg,
	})

	chk_sz := math.round(20 * m.scale)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(math.round(26 * m.scale))},
			childGap        = u16(max(math.round(8 * m.scale), 6)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if clay.UI()({
			layout          = {sizing = {width = clay.SizingFixed(chk_sz), height = clay.SizingFixed(chk_sz)}},
			backgroundColor = box_col,
			cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			border          = {color = brd_col, width = clay.BorderOutside(u16(m.border_width))},
			userData        = box_extra,
		}) {
			if clay.UI()({
				layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
				custom = {customData = mark_extra},
			}) {}
		}
		if len(display) > 0 {
			clay.TextDynamic(display, clay.TextElementConfig{
				textColor = disabled ? p.text_muted : p.text_primary,
				fontSize  = m.font_size_md,
			})
		}
	}
	return sig
}

radio :: proc(ctx: ^Context, id_label: string, selected: bool) -> Signal {
	key, display := key_from_string(id_label)
	sig := signal_from_key(ctx, key, true, true, selected)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Radio") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	tog_t := b != nil ? b.toggle_t : (selected ? f32(1) : f32(0))
	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0

	brd_col := color_lerp(color_lerp(p.border_default, p.border_hover, hot_t), p.control_active_bg, tog_t)
	bg_col  := color_lerp(p.bg_input, color_alpha(p.control_active_bg, 0.14), tog_t)

	box_extra := foc_t > 0.05 && !disabled ? alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = true,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	}) : nil
	dot_extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Radio_Dot,
		t0      = tog_t,
		color_a = p.control_active_bg,
	})

	rad_sz := math.round(20 * m.scale)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(math.round(26 * m.scale))},
			childGap        = u16(max(math.round(8 * m.scale), 6)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if clay.UI()({
			layout          = {sizing = {width = clay.SizingFixed(rad_sz), height = clay.SizingFixed(rad_sz)}},
			backgroundColor = bg_col,
			cornerRadius    = clay.CornerRadiusAll(ctx.shape == .Square ? 0 : rad_sz * 0.5),
			border          = {color = brd_col, width = clay.BorderOutside(u16(tog_t > 0.5 ? max(math.round(2 * m.scale), 2) : m.border_width))},
			userData        = box_extra,
		}) {
			if clay.UI()({
				layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
				custom = {customData = dot_extra},
			}) {}
		}
		if len(display) > 0 {
			clay.TextDynamic(display, clay.TextElementConfig{
				textColor = disabled ? p.text_muted : p.text_primary,
				fontSize  = m.font_size_md,
			})
		}
	}
	return sig
}

@(private)
truncate_text_ellipsis :: proc(ctx: ^Context, text: string, max_w: f32, font_size: u16) -> string {
	if ctx.font == nil || len(text) == 0 || max_w <= 0 {
		return text
	}
	if font_atlas_measure_string(ctx.font, text, font_size).x <= max_w {
		return text
	}
	ell :: "..."
	ell_w := font_atlas_measure_string(ctx.font, ell, font_size).x
	if max_w <= ell_w {
		return ell
	}
	target_w := max_w - ell_w
	best_end := 0
	offset := 0
	for offset < len(text) {
		_, w := utf8.decode_rune_in_string(text[offset:])
		if w <= 0 { break }
		next_end := offset + w
		if font_atlas_measure_string(ctx.font, text[:next_end], font_size).x > target_w {
			break
		}
		best_end = next_end
		offset = next_end
	}
	return frame_fmt(ctx, "%s%s", text[:best_end], ell)
}

select :: proc(ctx: ^Context, id: string, options: []string, selected: ^int, open_key: ^Key, full_width: bool = false) -> (changed: bool) {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Select") }
	if clicked(sig) {
		if open_key^ == key {
			open_key^ = 0
		} else {
			open_key^ = key
			push_nav(ctx, .Dropdown, key)
		}
	}

	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	is_open := open_key^ == key

	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0
	bg := color_lerp(p.bg_3, p.bg_control_hover, hot_t)
	brd := is_open ? p.accent : color_lerp(p.border_default, p.border_hover, hot_t)

	rect_extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = foc_t > 0.05,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	})
	chev_extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Chevron_Icon,
		color_a = p.text_secondary,
	})

	pad_l := max(math.round(12 * m.scale), 8.0)
	pad_r := max(math.round(10 * m.scale), 6.0)
	gap := max(math.round(6 * m.scale), 4.0)
	chev_sz := math.round(16 * m.scale)
	max_opt_w: f32 = 0
	if ctx.font != nil {
		for opt in options {
			w := font_atlas_measure_string(ctx.font, opt, m.font_size_md).x
			if w > max_opt_w { max_opt_w = w }
		}
	}
	min_trig_w := math.round(190 * m.scale)
	max_trig_w := max(math.round(340 * m.scale), min_trig_w)
	trig_w := clamp(math.ceil(max_opt_w + pad_l + pad_r + gap + chev_sz + 4 * m.scale), min_trig_w, max_trig_w)
	eff_trig_w := (full_width && b != nil && rect_width(b.rect) > 1) ? rect_width(b.rect) : trig_w

	sel_text := options[clamp(selected^, 0, len(options) - 1)]
	disp_sel := truncate_text_ellipsis(ctx, sel_text, eff_trig_w - pad_l - pad_r - gap - chev_sz, m.font_size_md)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = full_width ? clay.SizingGrow() : clay.SizingFixed(trig_w), height = clay.SizingFixed(m.control_h)},
			padding         = {left = u16(pad_l), right = u16(pad_r)},
			childGap        = u16(gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = brd, width = clay.BorderOutside(u16(m.border_width))},
		userData        = rect_extra,
	}) {
		clay.TextDynamic(disp_sel, clay.TextElementConfig{
			textColor = p.text_primary,
			fontSize  = m.font_size_md,
			wrapMode  = .None,
		})
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		if clay.UI()({
			layout = {sizing = {width = clay.SizingFixed(chev_sz), height = clay.SizingFixed(chev_sz)}},
			custom = {customData = chev_extra},
		}) {}
	}

	if is_open {
		menu_key, _ := key_from_string("##dd_menu", u32(key))
		menu_box := get_box(ctx, menu_key)
		parent_depth := overlay_depth(ctx)
		z_idx: i16 = is_overlay(ctx) ? 345 : 100

		if top_nav(ctx).kind == .Dropdown {
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
					open_key^ = 0
					pop_nav(ctx)
					return false
				}
			}
		}

		if menu_box != nil && rect_width(menu_box.rect) > 1 {
			register_blacklist_rect(ctx, menu_box.rect, parent_depth + 1)
		}

		if ctx.input.mouse_pressed[0] || ctx.input.mouse_pressed[2] {
			ppos := ctx.input.mouse_pressed[0] ? input_press_pos(ctx, 0) : input_press_pos(ctx, 2)
			in_trig := b != nil && rect_contains(b.rect, ppos)
			in_menu := menu_box != nil && rect_contains(menu_box.rect, ppos)
			if !in_trig && !in_menu {
				open_key^ = 0
				if top_nav(ctx).kind == .Dropdown { pop_nav(ctx) }
				return false
			}
		}

		push_overlay(ctx, true)
		defer pop_overlay(ctx)

		menu_pad := max(math.round(4 * m.scale), 3.0)
		row_gap := max(math.round(2 * m.scale), 1.0)
		row_hpad := max(math.round(8 * m.scale), 6.0)
		row_h := math.round(32 * m.scale)
		chk_w := f32(m.font_size_sm) + gap
		measured_w := b != nil && rect_width(b.rect) > 1 ? rect_width(b.rect) : trig_w
		base_w := full_width ? measured_w : max(trig_w, measured_w)
		menu_w := full_width ? base_w : clamp(math.ceil(max_opt_w + (row_hpad + menu_pad) * 2 + chk_w + 6 * m.scale), base_w, max(math.round(360 * m.scale), base_w))

		est_h := f32(len(options)) * row_h + f32(max(len(options) - 1, 0)) * row_gap + menu_pad * 2 + 2
		menu_h := menu_box != nil && rect_height(menu_box.rect) > 1 ? rect_height(menu_box.rect) : est_h
		margin := math.round(8 * m.scale)
		gap_y := math.round(4 * m.scale)

		open_up := false
		off_x: f32 = 0
		if b != nil && rect_height(b.rect) > 1 {
			space_below := ctx.window_h - margin - (b.rect.y1 + gap_y)
			space_above := (b.rect.y0 - gap_y) - margin
			open_up = space_below < menu_h && space_above > space_below
			if b.rect.x0 + menu_w > ctx.window_w - margin {
				off_x = (ctx.window_w - margin - menu_w) - b.rect.x0
				if b.rect.x0 + off_x < margin {
					off_x = margin - b.rect.x0
				}
			}
		}

		attach := clay.FloatingAttachPoints{element = .LeftTop, parent = .LeftBottom}
		if open_up {
			attach = clay.FloatingAttachPoints{element = .LeftBottom, parent = .LeftTop}
		}
		off_y := open_up ? -gap_y : gap_y

		shadow_extra := alloc_extra(ctx, Draw_Extra{
			kind         = .Rect_Decor,
			has_shadow   = true,
			shadow_color = p.shadow,
			shadow_soft  = m.shadow_softness,
			shadow_off_y = open_up ? -math.round(4 * m.scale) : math.round(6 * m.scale),
		})

		if clay.UI(clay_id(menu_key))({
			layout = {
				sizing          = {width = clay.SizingFixed(menu_w), height = clay.SizingFit()},
				padding         = clay.PaddingAll(u16(menu_pad)),
				childGap        = u16(row_gap),
				layoutDirection = .TopToBottom,
			},
			backgroundColor = p.bg_2,
			cornerRadius    = clay.CornerRadiusAll(m.radius_md),
			border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
			floating = {
				attachTo           = .ElementWithId,
				parentId           = u32(key),
				attachment         = attach,
				offset             = {math.round(off_x), off_y},
				zIndex             = z_idx,
				pointerCaptureMode = .Capture,
			},
			userData = shadow_extra,
		}) {
			opt_max_text_w := menu_w - (row_hpad + menu_pad) * 2 - chk_w
			for opt, idx in options {
				ok_key, _ := key_from_string("##dd_opt", u32(key) * 31 + u32(idx))
				osig := signal_from_key(ctx, ok_key)
				ob := get_box(ctx, ok_key)
				ohot := ob != nil ? ob.hot_t : 0
				is_cur := idx == selected^

				if clicked(osig) {
					selected^ = idx
					open_key^ = 0
					if top_nav(ctx).kind == .Dropdown { pop_nav(ctx) }
					changed = true
				}

				row_bg := is_cur ? p.selection_bg : color_alpha(p.bg_control_hover, ohot)
				disp_opt := truncate_text_ellipsis(ctx, opt, opt_max_text_w, m.font_size_md)
				if clay.UI(clay_id(ok_key))({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
						padding         = {left = u16(row_hpad), right = u16(row_hpad)},
						childGap        = u16(gap),
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
					backgroundColor = row_bg,
					cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
				}) {
					clay.TextDynamic(disp_opt, clay.TextElementConfig{
						textColor = is_cur ? p.selection_fg : p.text_primary,
						fontSize  = m.font_size_md,
						wrapMode  = .None,
					})
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					if is_cur {
						icon(ctx, ICON_CHECK, m.font_size_sm, p.selection_badge, "*")
					}
				}
			}
		}
	}

	return changed
}

// ============================================================================
// Rotary Knob
// ============================================================================

Rotary_Knob_Options :: struct {
	size:       f32,    // dial diameter in logical px (default 52)
	step:       f32,    // optional snap increment (0 = continuous)
	reset_val:  f32,    // double-click / Backspace reset value
	has_reset:  bool,   // if false, defaults to min_v (or midpoint if bipolar)
	bipolar:    bool,   // arc grows from 12-o'clock center
	log_scale:  bool,   // logarithmic mapping (requires min_v > 0)
	unit:       string, // optional unit suffix ("Hz", "dB", "%")
	decimals:   int,    // -1 = auto, 0..3 fixed decimals
	hide_value: bool,
	color:      [4]f32, // optional active arc color override
}

@(private)
_knob_val_to_t :: proc(v, lo, hi: f32, log_scale: bool) -> f32 {
	if hi <= lo { return 0 }
	if log_scale && lo > 0 {
		return clamp(math.ln(max(v, lo) / lo) / math.ln(hi / lo), 0, 1)
	}
	return clamp((v - lo) / (hi - lo), 0, 1)
}

@(private)
_knob_t_to_val :: proc(t, lo, hi, step: f32, log_scale: bool) -> f32 {
	ct := clamp(t, 0, 1)
	v: f32
	if log_scale && lo > 0 && hi > lo {
		v = lo * math.pow(hi / lo, ct)
	} else {
		v = lo + ct * (hi - lo)
	}
	if step > 0 {
		v = lo + math.round((v - lo) / step) * step
	}
	return clamp(v, min(lo, hi), max(lo, hi))
}

rotary_knob :: proc(
	ctx: ^Context,
	id_label: string,
	value: ^f32,
	min_v, max_v: f32,
	opts: Rotary_Knob_Options = {},
) -> (changed: bool) {
	lo := min_v
	hi := max_v > min_v ? max_v : min_v + 1
	lg := opts.log_scale && lo > 0

	key, display := key_from_string(id_label)
	dial_key, _ := key_from_string("##knob_dial", u32(key))
	disabled := is_disabled(ctx)
	sig := signal_from_key(ctx, dial_key, focusable = true, clickable = !disabled)
	b := get_box(ctx, dial_key)
	m := metrics(ctx)
	p := palette(ctx)

	old_v := clamp(value^, lo, hi)
	t := _knob_val_to_t(old_v, lo, hi, lg)
	reset_v := opts.has_reset ? clamp(opts.reset_val, lo, hi) : (opts.bipolar ? 0.5 * (lo + hi) : lo)
	reset_t := _knob_val_to_t(reset_v, lo, hi, lg)

	if !disabled {
		if b != nil && rect_width(b.clipped_rect) > 1 {
			register_wheel_capture_rect(ctx, b.clipped_rect)
		}
		mod_state := sdl3.GetModState()
		fine := (.LSHIFT in mod_state) || (.RSHIFT in mod_state)

		if pressed(sig) {
			ctx.drag_start_val = t
		}
		if dragging(sig) {
			drag_px := (fine ? 1200.0 : 180.0) * max(m.scale, 0.75)
			t = clamp(ctx.drag_start_val + (ctx.drag_start_mouse.y - ctx.input.pointer_pos.y) / drag_px, 0, 1)
		}
		if double_clicked(sig) {
			t = reset_t
		}
		if sig.scroll_delta.y != 0 {
			k := (!lg && opts.step > 0) ? (opts.step / (hi - lo)) : f32(0.02)
			t = clamp(t + sig.scroll_delta.y * k * (fine ? 0.25 : 1.0), 0, 1)
		}
		if ctx.focused_key == dial_key {
			k := (!lg && opts.step > 0) ? (opts.step / (hi - lo)) : f32(0.02)
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				ev := ctx.input.key_events[i]
				big: f32 = ((.LSHIFT in ev.mod) || (.RSHIFT in ev.mod)) ? 5.0 : 1.0
				if ev.key == sdl3.K_UP || ev.key == sdl3.K_RIGHT {
					t = clamp(t + k * big, 0, 1)
				} else if ev.key == sdl3.K_DOWN || ev.key == sdl3.K_LEFT {
					t = clamp(t - k * big, 0, 1)
				} else if ev.key == sdl3.K_HOME {
					t = 0
				} else if ev.key == sdl3.K_END {
					t = 1
				} else if ev.key == sdl3.K_BACKSPACE || ev.key == sdl3.K_DELETE {
					t = reset_t
				}
			}
		}
		if hovering(sig) || dragging(sig) {
			ctx.want_resize_ns = true
		}
	}

	new_v := _knob_t_to_val(t, lo, hi, opts.step, lg)
	value^ = new_v
	changed = math.abs(new_v - old_v) > 1e-6
	t = _knob_val_to_t(new_v, lo, hi, lg)

	shown_t := t
	if b != nil {
		if !b.anim_init || dragging(sig) {
			b.anim_x = t
			b.anim_init = true
		} else {
			anim_towards(ctx, &b.anim_x, t, 22.0, 0.001)
		}
		shown_t = b.anim_x
	}

	hot_t := b != nil ? b.hot_t : 0
	act_t := b != nil ? b.active_t : 0
	foc_t := b != nil ? b.focus_t : 0

	dial_sz := math.round((opts.size > 0 ? opts.size : 52.0) * m.scale)
	arc_col := opts.color.a > 0.001 ? opts.color : p.accent
	if disabled {
		arc_col = p.text_muted
	}
	track_col := color_lerp(p.slider_track, p.border_hover, hot_t * 0.4)
	body_base := p.is_dark ? color_lerp(p.bg_2, p.text_primary, 0.04 + 0.035 * hot_t + 0.03 * act_t) : color_lerp(p.bg_2, p.text_primary, 0.02 * hot_t + 0.03 * act_t)
	body_top := p.is_dark ? color_lerp(body_base, {1, 1, 1, 1}, m.top_highlight_alpha * 1.1) : body_base
	body_edge := color_lerp(p.border_default, p.border_hover, max(hot_t, act_t))
	ptr_col := disabled ? p.text_muted : p.text_primary
	sh_col := p.is_dark ? [4]f32{0, 0, 0, 0.35} : [4]f32{0, 0, 0, 0.14}

	extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rotary_Knob,
		t0           = shown_t,
		t1           = opts.bipolar ? 0.5 : 0.0,
		t2           = hot_t,
		top_color    = body_top,
		bot_color    = body_base,
		shadow_color = sh_col,
		color_a      = track_col,
		color_b      = arc_col,
		color_c      = body_edge,
		color_d      = ptr_col,
		focused      = foc_t > 0.05 && !disabled,
		focus_color  = color_alpha(p.focus_ring, foc_t),
		focus_thick  = m.focus_ring,
	})

	val_str := ""
	if !opts.hide_value {
		dec := opts.decimals
		if dec < 0 {
			span := hi - lo
			if span <= 2.5 { dec = 2 } else if span <= 20.0 { dec = 1 } else { dec = 0 }
		}
		dec_c := clamp(dec, 0, 3)
		eps: f32 = 0.5
		for _ in 0..<dec_c { eps *= 0.1 }
		disp_v := math.abs(new_v) < eps ? f32(0.0) : new_v
		show_sign := opts.bipolar && disp_v != 0.0
		num_s: string
		switch dec_c {
		case 0: num_s = show_sign ? frame_fmt(ctx, "%+.0f", disp_v) : frame_fmt(ctx, "%.0f", disp_v)
		case 1: num_s = show_sign ? frame_fmt(ctx, "%+.1f", disp_v) : frame_fmt(ctx, "%.1f", disp_v)
		case 2: num_s = show_sign ? frame_fmt(ctx, "%+.2f", disp_v) : frame_fmt(ctx, "%.2f", disp_v)
		case 3: num_s = show_sign ? frame_fmt(ctx, "%+.3f", disp_v) : frame_fmt(ctx, "%.3f", disp_v)
		}
		val_str = len(opts.unit) > 0 ? frame_fmt(ctx, "%s %s", num_s, opts.unit) : num_s
	}

	col_w := max(dial_sz + math.round(16 * m.scale), math.round(72 * m.scale))
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(col_w), height = clay.SizingFit()},
			childGap        = u16(max(math.round(3 * m.scale), 2)),
			childAlignment  = {x = .Center},
			layoutDirection = .TopToBottom,
		},
	}) {
		if clay.UI(clay_id(dial_key))({
			layout = {
				sizing = {width = clay.SizingFixed(dial_sz), height = clay.SizingFixed(dial_sz)},
			},
			custom = {customData = extra},
		}) {}
		if !opts.hide_value {
			clay.TextDynamic(val_str, clay.TextElementConfig{
				textColor = disabled ? p.text_muted : p.text_primary,
				fontId    = FONT_ID_MONO,
				fontSize  = m.font_size_xs,
				wrapMode  = .None,
			})
		}
		if len(display) > 0 {
			clay.TextDynamic(display, clay.TextElementConfig{
				textColor = p.text_secondary,
				fontSize  = m.font_size_xs,
				wrapMode  = .None,
			})
		}
	}

	return changed
}

// ============================================================================
// Level Meter (VU / Peak-Hold)
// ============================================================================

Level_Meter_Channel :: struct {
	shown_db: f32,
	peak_db:  f32,
	peak_age: f32,
	clipped:  bool,
}

Level_Meter_State :: struct {
	channels: [4]Level_Meter_Channel,
	init:     bool,
}

Level_Meter_Options :: struct {
	vertical:   bool, // false = horizontal bars (default), true = vertical bars
	segmented:  bool, // LED-style segments vs continuous bar
	min_db:     f32,  // default -60
	max_db:     f32,  // default 0
	warn_db:    f32,  // default -18
	danger_db:  f32,  // default -6
	decay_db_s: f32,  // default 28 dB/s
	peak_hold:  f32,  // default 1.1 s
	thickness:  f32,  // bar thickness in logical px (default 7)
	length:     f32,  // bar length in logical px (0 = SizingGrow for horizontal, 120 for vertical)
	show_clip:  bool, // show clickable clip indicator at high end
}

level_meter :: proc(
	ctx: ^Context,
	id: string,
	state: ^Level_Meter_State,
	levels_linear: []f32,
	opts: Level_Meter_Options = {},
) -> (any_clipped: bool) {
	ch_count := clamp(len(levels_linear), 1, len(state.channels))
	lo := opts.min_db < opts.max_db ? opts.min_db : f32(-60.0)
	hi := opts.min_db < opts.max_db ? opts.max_db : f32(0.0)
	warn_db := opts.warn_db != 0 ? opts.warn_db : f32(-18.0)
	danger_db := opts.danger_db != 0 ? opts.danger_db : f32(-6.0)
	decay := opts.decay_db_s > 0 ? opts.decay_db_s : f32(28.0)
	hold := opts.peak_hold > 0 ? opts.peak_hold : f32(1.1)
	span := max(hi - lo, 1.0)

	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key, focusable = false, clickable = opts.show_clip)
	if opts.show_clip && clicked(sig) {
		for c := 0; c < len(state.channels); c += 1 {
			state.channels[c].clipped = false
		}
	}

	dt := min(ctx.dt, 0.1)
	falling := false
	for c := 0; c < ch_count; c += 1 {
		ch := &state.channels[c]
		amp := c < len(levels_linear) ? levels_linear[c] : 0
		db := (amp > 0.00001 && !math.is_nan(amp)) ? (20.0 * math.log10(amp)) : (lo - 1.0)
		db = clamp(db, lo - 1.0, hi)
		if amp >= 1.0 {
			ch.clipped = true
		}
		if !state.init {
			ch.shown_db = db
			ch.peak_db = db
			ch.peak_age = 0
		} else {
			ch.shown_db = max(db, ch.shown_db - decay * dt)
			if db >= ch.peak_db {
				ch.peak_db = db
				ch.peak_age = 0
			} else {
				ch.peak_age += dt
				if ch.peak_age > hold {
					ch.peak_db = max(ch.shown_db, ch.peak_db - decay * dt)
				}
			}
			if ch.shown_db > db + 0.05 || ch.peak_db > ch.shown_db + 0.05 {
				falling = true
			}
		}
		if ch.clipped {
			any_clipped = true
		}
	}
	state.init = true
	if falling {
		ctx.is_animating = true
	}

	m := metrics(ctx)
	p := palette(ctx)
	horizontal := !opts.vertical
	thick := math.round((opts.thickness > 0 ? opts.thickness : 7.0) * m.scale)
	gap := u16(max(math.round(3 * m.scale), 2))
	clip_sz := max(math.round(thick), math.round(6 * m.scale))
	warn_t := clamp((warn_db - lo) / span, 0, 1)
	danger_t := clamp((danger_db - lo) / span, warn_t, 1)

	bar_len_sz := opts.length > 0 ? clay.SizingFixed(math.round(opts.length * m.scale)) : (horizontal ? clay.SizingGrow() : clay.SizingFixed(math.round(120 * m.scale)))
	outer_w := horizontal ? (opts.length > 0 ? clay.SizingFit() : clay.SizingGrow()) : clay.SizingFit()
	outer_h := horizontal ? clay.SizingFit() : (opts.length > 0 ? clay.SizingFit() : clay.SizingFit())

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = outer_w, height = outer_h},
			childGap        = gap,
			layoutDirection = horizontal ? .TopToBottom : .LeftToRight,
		},
	}) {
		for c := 0; c < ch_count; c += 1 {
			ch := state.channels[c]
			extra := alloc_extra(ctx, Draw_Extra{
				kind     = .Level_Meter,
				focused  = horizontal,
				has_pill = opts.segmented,
				t0       = clamp((ch.shown_db - lo) / span, 0, 1),
				t1       = clamp((ch.peak_db - lo) / span, 0, 1),
				pill_x   = warn_t,
				pill_w   = danger_t,
				color_a  = p.slider_track,
				color_b  = p.success,
				color_c  = p.warning,
				color_d  = p.danger,
			})

			if clay.UI()({
				layout = {
					sizing          = {width = horizontal ? clay.SizingGrow() : clay.SizingFit(), height = clay.SizingFit()},
					childGap        = gap,
					childAlignment  = {x = .Center, y = .Center},
					layoutDirection = horizontal ? .LeftToRight : .TopToBottom,
				},
			}) {
				if !horizontal && opts.show_clip {
					if clay.UI()({
						layout          = {sizing = {width = clay.SizingFixed(thick), height = clay.SizingFixed(clip_sz)}},
						backgroundColor = ch.clipped ? p.danger : p.slider_track,
						cornerRadius    = clay.CornerRadiusAll(min(2 * m.scale, thick * 0.5)),
					}) {}
				}
				if clay.UI()({
					layout = {
						sizing = {
							width  = horizontal ? bar_len_sz : clay.SizingFixed(thick),
							height = horizontal ? clay.SizingFixed(thick) : bar_len_sz,
						},
					},
					custom = {customData = extra},
				}) {}
				if horizontal && opts.show_clip {
					if clay.UI()({
						layout          = {sizing = {width = clay.SizingFixed(clip_sz), height = clay.SizingFixed(thick)}},
						backgroundColor = ch.clipped ? p.danger : p.slider_track,
						cornerRadius    = clay.CornerRadiusAll(min(2 * m.scale, thick * 0.5)),
					}) {}
				}
			}
		}
	}

	return any_clipped
}

// ============================================================================
// Sparkline
// ============================================================================

Sparkline_Options :: struct {
	width:        f32,    // 0 = SizingGrow(), >0 = fixed logical px
	height:       f32,    // logical px (default 36)
	color:        [4]f32, // optional line color override (defaults to p.accent)
	stroke_width: f32,    // logical px (default 1.75)
	show_area:    bool,   // draw subtle gradient fill under the line
	hide_end_dot: bool,   // hide the dot on the last sample
	min_v:        f32,
	max_v:        f32,
	has_bounds:   bool,
}

sparkline :: proc(
	ctx: ^Context,
	id: string,
	values: []f32,
	opts: Sparkline_Options = {},
) -> (hover_idx: int) {
	hover_idx = -1
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key, focusable = false, clickable = true)
	m := metrics(ctx)
	p := palette(ctx)

	n := len(values)
	avail := len(ctx.frame_f32_buf) - ctx.frame_f32_used
	copy_n := min(n, avail)
	copied: []f32
	if copy_n > 0 {
		start := ctx.frame_f32_used
		copy(ctx.frame_f32_buf[start:start + copy_n], values[:copy_n])
		ctx.frame_f32_used += copy_n
		copied = ctx.frame_f32_buf[start:start + copy_n]
	}

	lo: f32 = 0
	hi: f32 = 1
	if opts.has_bounds && opts.max_v > opts.min_v {
		lo = opts.min_v
		hi = opts.max_v
	} else if copy_n > 0 {
		lo = copied[0]
		hi = copied[0]
		for v in copied[1:] {
			if v < lo { lo = v }
			if v > hi { hi = v }
		}
	}

	if copy_n >= 2 && (.Mouse_Over in sig.flags) && rect_width(sig.rect) > 6 {
		pad_x := math.round(3.0 * m.scale)
		pw := max(rect_width(sig.rect) - pad_x * 2, 1.0)
		rel := clamp((ctx.input.pointer_pos.x - (sig.rect.x0 + pad_x)) / pw, 0, 1)
		hover_idx = clamp(int(math.round(rel * f32(copy_n - 1))), 0, copy_n - 1)
	}

	col := opts.color.a > 0.001 ? opts.color : p.accent
	stroke := (opts.stroke_width > 0 ? opts.stroke_width : 1.75) * m.scale
	w_sz := opts.width > 0 ? clay.SizingFixed(math.round(opts.width * m.scale)) : clay.SizingGrow()
	h_sz := clay.SizingFixed(math.round((opts.height > 0 ? opts.height : 36.0) * m.scale))

	extra := alloc_extra(ctx, Draw_Extra{
		kind       = .Sparkline,
		spark_vals = copied,
		t0         = lo,
		t1         = hi,
		t2         = stroke,
		color_a    = col,
		color_b    = color_alpha(p.border_hover, 0.75),
		has_pill   = opts.show_area,
		top_color  = color_alpha(col, p.is_dark ? 0.18 : 0.14),
		bot_color  = color_alpha(col, 0.0),
		focused    = !opts.hide_end_dot,
		cursor     = hover_idx,
	})

	if clay.UI(clay_id(key))({
		layout = {
			sizing = {width = w_sz, height = h_sz},
		},
		custom = {customData = extra},
	}) {}

	return hover_idx
}

// ============================================================================
// Tree View (Nested Collapsible Nodes)
// ============================================================================

Tree_Node_Options :: struct {
	icon:     rune,   // optional Lucide icon override (defaults to ICON_FOLDER / ICON_FILE)
	leaf:     bool,   // true = no disclosure chevron, open pointer ignored
	selected: bool,   // active row highlight
	trailing: string, // optional muted right-aligned metadata (e.g. item count or size)
}

tree_node_signal :: proc(ctx: ^Context) -> Signal {
	return ctx.tree_last_sig
}

tree_node_clicked :: proc(ctx: ^Context) -> bool {
	return clicked(ctx.tree_last_sig)
}

tree_node_double_clicked :: proc(ctx: ^Context) -> bool {
	return double_clicked(ctx.tree_last_sig)
}

@(private)
_tree_node_end :: proc(ctx: ^Context, id_label: string, open: ^bool, opts: Tree_Node_Options, opened: bool) {
	if !opened { return }
	clay._CloseElement()
	if ctx.tree_depth > 0 {
		ctx.tree_depth -= 1
	}
}

@(deferred_in_out = _tree_node_end)
tree_node :: proc(
	ctx: ^Context,
	id_label: string,
	open: ^bool = nil,
	opts: Tree_Node_Options = {},
) -> bool {
	key, display := key_from_string(id_label)
	disabled := is_disabled(ctx)
	sig := signal_from_key(ctx, key, focusable = true, clickable = !disabled)
	ctx.tree_last_sig = sig
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)

	is_open := !opts.leaf && open != nil && open^
	if !disabled && !opts.leaf && open != nil {
		if clicked(sig) {
			open^ = !open^
			is_open = open^
		}
		if ctx.focused_key == key {
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				ev := ctx.input.key_events[i]
				if ev.key == sdl3.K_RIGHT && !open^ {
					open^ = true
					is_open = true
				} else if ev.key == sdl3.K_LEFT && open^ {
					open^ = false
					is_open = false
				}
			}
		}
	}

	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0

	bg := opts.selected ? p.selection_bg : color_alpha(p.bg_control_hover, hot_t)
	tc := disabled ? p.text_muted : (opts.selected ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, hot_t))
	ic := disabled ? p.text_muted : (opts.selected ? p.text_primary : p.text_secondary)

	extra := foc_t > 0.05 && !disabled ? alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = true,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	}) : nil

	row_h := math.round(28 * m.scale)
	pad_l := u16(math.round((6.0 + 16.0 * f32(ctx.tree_depth)) * m.scale))
	pad_r := u16(max(math.round(8 * m.scale), 6))
	chev_w := math.round(14 * m.scale)
	node_icon := opts.icon != 0 ? opts.icon : (opts.leaf ? ICON_FILE : ICON_FOLDER)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
			padding         = {left = pad_l, right = pad_r},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
		userData        = extra,
	}) {
		if clay.UI()({
			layout = {
				sizing         = {width = clay.SizingFixed(chev_w), height = clay.SizingFixed(chev_w)},
				childAlignment = {x = .Center, y = .Center},
			},
		}) {
			if !opts.leaf {
				icon(ctx, is_open ? ICON_CHEVRON_DOWN : ICON_CHEVRON_RIGHT, m.font_size_xs, p.text_muted, is_open ? "v" : ">")
			}
		}
		icon(ctx, node_icon, m.font_size_md, ic, "")
		clay.TextDynamic(display, clay.TextElementConfig{
			textColor = tc,
			fontSize  = m.font_size_sm,
			wrapMode  = .None,
		})
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		if len(opts.trailing) > 0 {
			clay.TextDynamic(opts.trailing, clay.TextElementConfig{
				textColor = p.text_muted,
				fontId    = FONT_ID_MONO,
				fontSize  = m.font_size_xs,
				wrapMode  = .None,
			})
		}
	}

	if !is_open { return false }

	ctx.tree_depth += 1
	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = 1,
			layoutDirection = .TopToBottom,
		},
	})
	return true
}

// ============================================================================
// Path Bar (Editable Breadcrumb Trail)
// ============================================================================

Path_Bar_State :: struct {
	editing:       bool,
	just_started:  bool,
	overflow_open: bool,
	edit:          Line_Edit_State,
}

Path_Bar_Options :: struct {
	icon:        rune,   // optional leading icon (e.g. ICON_FOLDER)
	edit_text:   string, // text to prefill when entering edit mode (default: segments joined with "/")
	placeholder: string, // placeholder while editing (default: "Type a path...")
	width:       f32,    // 0 = SizingGrow(), >0 = fixed logical px
	no_edit:     bool,   // disable click/Ctrl+L text editing mode
	font_id:     u16,    // 0 = FONT_ID_TEXT, or FONT_ID_MONO
}

Path_Bar_Result :: struct {
	clicked:   int,    // index of clicked segment, or -1
	submitted: string, // frame-allocated submitted path on Enter (empty if none)
	editing:   bool,   // true while showing text input
}

@(private)
_path_bar_begin_edit :: proc(ctx: ^Context, state: ^Path_Bar_State, segments: []string, opts: Path_Bar_Options) {
	state.editing = true
	state.just_started = true
	state.overflow_open = false
	if len(opts.edit_text) > 0 {
		line_edit_set(&state.edit, opts.edit_text)
	} else {
		buf: [512]u8
		n := 0
		for seg, idx in segments {
			if idx > 0 && n < len(buf) {
				prev_end := n > 0 ? buf[n - 1] : 0
				if prev_end != '/' && prev_end != '\\' {
					buf[n] = '/'
					n += 1
				}
			}
			avail := min(len(seg), len(buf) - n)
			if avail > 0 {
				copy(buf[n:n + avail], seg[:avail])
				n += avail
			}
		}
		line_edit_set(&state.edit, string(buf[:n]))
	}
	state.edit.mark = 0
	state.edit.cursor = state.edit.len
}

path_bar :: proc(
	ctx: ^Context,
	id: string,
	state: ^Path_Bar_State,
	segments: []string,
	opts: Path_Bar_Options = {},
) -> (res: Path_Bar_Result) {
	res.clicked = -1
	key, _ := key_from_string(id)
	edit_id := frame_fmt(ctx, "##pb_edit_%d", u32(key))
	edit_key, _ := key_from_string(edit_id)
	disabled := is_disabled(ctx)
	editable := !opts.no_edit && !disabled
	if !editable {
		state.editing = false
	}

	// Ctrl+L activates edit mode when no other text input owns keyboard focus
	if editable && !state.editing && ctx.text_edit_key == 0 {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			ctrl := (.LCTRL in ev.mod) || (.RCTRL in ev.mod)
			if !ev.repeat && ctrl && ev.key == sdl3.K_L {
				_path_bar_begin_edit(ctx, state, segments, opts)
				break
			}
		}
	}

	m := metrics(ctx)
	p := palette(ctx)
	w_sz := opts.width > 0 ? clay.SizingFixed(math.round(opts.width * m.scale)) : clay.SizingGrow()

	if state.editing && !state.just_started && ctx.focused_key != edit_key {
		state.editing = false
	}

	if state.editing {
		first := state.just_started
		if first {
			ctx.focused_key = edit_key
			ctx.text_edit_key = edit_key
			state.edit.mark = 0
			state.edit.cursor = state.edit.len
			state.just_started = false
		}

		ph := len(opts.placeholder) > 0 ? opts.placeholder : "Type a path..."
		if clay.UI(clay_id(key))({
			layout = {
				sizing = {width = w_sz, height = clay.SizingFixed(m.control_h)},
			},
		}) {
			le_sig := line_edit(ctx, edit_id, &state.edit, ph, opts.icon, opts.font_id)
			if .Commit in le_sig.flags {
				res.submitted = frame_fmt(ctx, "%s", line_edit_str(&state.edit))
				state.editing = false
				if ctx.text_edit_key == edit_key { ctx.text_edit_key = 0 }
				ctx.is_animating = true
			} else if !first && ctx.focused_key != edit_key {
				state.editing = false
				ctx.is_animating = true
			} else if !first {
				for i := 0; i < ctx.input.key_event_count; i += 1 {
					if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
						state.editing = false
						if ctx.text_edit_key == edit_key { ctx.text_edit_key = 0 }
						ctx.is_animating = true
						break
					}
				}
			}
		}
		res.editing = state.editing
		return res
	}

	b := get_box(ctx, key)
	count := len(segments)
	pad_l := u16(max(math.round((opts.icon != 0 ? 10.0 : 6.0) * m.scale), 4))
	pad_r := u16(max(math.round(6 * m.scale), 4))
	seg_pad := u16(max(math.round(7 * m.scale), 5))
	sep_w := math.round(14 * m.scale)
	more_w := math.round(28 * m.scale)
	pill_h := max(m.control_h - math.round(8 * m.scale), math.round(20 * m.scale))
	rad := min(m.radius_md, m.control_h * 0.5)
	bw := u16(math.round(m.border_width))

	// Collapse middle segments into "..." when the bar width is tighter than the full trail
	avail: f32 = 1e9
	if b != nil && rect_width(b.rect) > 20 {
		avail = rect_width(b.rect) - f32(pad_l) - f32(pad_r) - (opts.icon != 0 ? math.round(22 * m.scale) : 0) - math.round(24 * m.scale)
	}
	seg_w: [32]f32
	vis_count := min(count, len(seg_w))
	total_w: f32 = 0
	for k := 0; k < vis_count; k += 1 {
		tw := ctx.font != nil ? font_atlas_measure_string(ctx.font, segments[k], m.font_size_sm, 0, opts.font_id).x : f32(len(segments[k])) * 7.5 * m.scale
		seg_w[k] = tw + f32(seg_pad) * 2
		total_w += seg_w[k] + (k > 0 ? sep_w : 0)
	}
	hide_from := vis_count
	hide_to := vis_count
	if vis_count > 2 && total_w > avail {
		hide_from = 1
		hide_to = 1
		t := total_w + more_w + sep_w
		for hide_to < vis_count - 1 && t > avail {
			t -= seg_w[hide_to] + sep_w
			hide_to += 1
		}
		if t > avail { hide_from = 0 }
	} else if vis_count == 2 && total_w > avail {
		hide_from = 0
		hide_to = 1
	}

	tail_key, _ := key_from_string("##pb_tail", u32(key))
	tail_sig := signal_from_key(ctx, tail_key, focusable = false, clickable = editable)
	if editable && hovering(tail_sig) {
		ctx.want_hand = false
		ctx.want_ibeam = true
	}
	want_edit := editable && clicked(tail_sig)

	more_key, _ := key_from_string("##pb_more", u32(key))
	more_open := false
	brd_col := color_lerp(p.border_default, p.border_hover, (b != nil && hovering(tail_sig)) ? 1.0 : 0.0)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = w_sz, height = clay.SizingFixed(m.control_h)},
			padding         = {left = pad_l, right = pad_r},
			childGap        = u16(max(math.round(2 * m.scale), 1)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = disabled ? color_alpha(p.bg_3, 0.45) : p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(rad),
		border          = {color = brd_col, width = clay.BorderOutside(bw)},
	}) {
		if opts.icon != 0 {
			icon(ctx, opts.icon, m.font_size_md, p.text_secondary, "")
			if clay.UI()({layout = {sizing = {width = clay.SizingFixed(math.round(4 * m.scale))}}}) {}
		}

		emitted := 0
		for k := 0; k < vis_count; k += 1 {
			if k >= hide_from && k < hide_to {
				if k == hide_from {
					if emitted > 0 {
						icon(ctx, ICON_CHEVRON_RIGHT, m.font_size_xs, p.text_muted, "/")
					}
					msig := signal_from_key(ctx, more_key, focusable = false, clickable = !disabled)
					mb := get_box(ctx, more_key)
					mhot := mb != nil ? mb.hot_t : 0
					if clicked(msig) {
						state.overflow_open = !state.overflow_open
					}
					more_open = state.overflow_open
					if clay.UI(clay_id(more_key))({
						layout = {
							sizing         = {width = clay.SizingFixed(more_w), height = clay.SizingFixed(pill_h)},
							childAlignment = {x = .Center, y = .Center},
						},
						backgroundColor = state.overflow_open ? p.bg_3 : color_alpha(p.bg_3, mhot),
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
					}) {
						clay.Text("...", clay.TextElementConfig{
							textColor = p.text_secondary,
							fontId    = opts.font_id,
							fontSize  = m.font_size_sm,
							wrapMode  = .None,
						})
					}
					emitted += 1
				}
				continue
			}

			if emitted > 0 {
				icon(ctx, ICON_CHEVRON_RIGHT, m.font_size_xs, p.text_muted, "/")
			}
			sk, _ := key_from_string("##pb_seg", u32(key) * 31 + u32(k + 1))
			ssig := signal_from_key(ctx, sk, focusable = false, clickable = !disabled)
			sb := get_box(ctx, sk)
			shot := sb != nil ? sb.hot_t : 0
			is_last := k == vis_count - 1
			if clicked(ssig) {
				if is_last && editable {
					want_edit = true
				} else {
					res.clicked = k
				}
			}
			tc := disabled ? p.text_muted : (is_last ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, shot))
			if clay.UI(clay_id(sk))({
				layout = {
					sizing         = {width = clay.SizingFit(), height = clay.SizingFixed(pill_h)},
					padding        = {left = seg_pad, right = seg_pad},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = color_alpha(p.bg_3, shot),
				cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			}) {
				clay.TextDynamic(segments[k], clay.TextElementConfig{
					textColor = tc,
					fontId    = opts.font_id,
					fontSize  = m.font_size_sm,
					wrapMode  = .None,
				})
			}
			emitted += 1
		}

		if clay.UI(clay_id(tail_key))({
			layout = {sizing = {width = clay.SizingGrow({min = 12}), height = clay.SizingGrow()}},
		}) {}
	}

	if more_open && hide_to > hide_from {
		menu_items: [32]Menu_Item
		mn := min(hide_to - hide_from, len(menu_items))
		for i := 0; i < mn; i += 1 {
			menu_items[i] = Menu_Item{
				kind  = .Action,
				label = segments[hide_from + i],
				icon  = ICON_FOLDER,
			}
		}
		picked := dropdown_menu(ctx, frame_fmt(ctx, "##pb_more_dd_%d", u32(key)), more_key, &state.overflow_open, menu_items[:mn], 200, .Bottom)
		if picked >= 0 && picked < mn {
			res.clicked = hide_from + picked
		}
	}

	if want_edit {
		_path_bar_begin_edit(ctx, state, segments, opts)
		res.editing = true
	}

	return res
}

// ============================================================================
// Shortcut Recorder
// ============================================================================

Key_Mod :: enum u8 {
	Ctrl,
	Shift,
	Alt,
	Gui,
}

Key_Mods :: bit_set[Key_Mod; u8]

Shortcut :: struct {
	key:  sdl3.Keycode,
	mods: Key_Mods,
}

shortcut_mods_from_sdl :: proc(mod: sdl3.Keymod) -> (m: Key_Mods) {
	if (.LCTRL in mod) || (.RCTRL in mod)   { m += {.Ctrl} }
	if (.LSHIFT in mod) || (.RSHIFT in mod) { m += {.Shift} }
	if (.LALT in mod) || (.RALT in mod)     { m += {.Alt} }
	if (.LGUI in mod) || (.RGUI in mod)     { m += {.Gui} }
	return m
}

@(private)
_shortcut_is_modifier_key :: proc(k: sdl3.Keycode) -> bool {
	switch k {
	case sdl3.K_LCTRL, sdl3.K_RCTRL,
	     sdl3.K_LSHIFT, sdl3.K_RSHIFT,
	     sdl3.K_LALT, sdl3.K_RALT,
	     sdl3.K_LGUI, sdl3.K_RGUI,
	     sdl3.K_CAPSLOCK, sdl3.K_NUMLOCKCLEAR, sdl3.K_SCROLLLOCK:
		return true
	}
	return false
}

@(private)
_shortcut_key_name :: proc(ctx: ^Context, k: sdl3.Keycode) -> string {
	switch k {
	case 0:                return ""
	case sdl3.K_RETURN, sdl3.K_KP_ENTER: return "Enter"
	case sdl3.K_ESCAPE:    return "Esc"
	case sdl3.K_BACKSPACE: return "Backspace"
	case sdl3.K_DELETE:    return "Del"
	case sdl3.K_TAB:       return "Tab"
	case sdl3.K_SPACE:     return "Space"
	case sdl3.K_LEFT:      return "Left"
	case sdl3.K_RIGHT:     return "Right"
	case sdl3.K_UP:        return "Up"
	case sdl3.K_DOWN:      return "Down"
	case sdl3.K_HOME:      return "Home"
	case sdl3.K_END:       return "End"
	case sdl3.K_PAGEUP:    return "PgUp"
	case sdl3.K_PAGEDOWN:  return "PgDn"
	case sdl3.K_INSERT:    return "Ins"
	}
	if k >= sdl3.K_A && k <= sdl3.K_Z {
		return frame_rune(ctx, rune('A' + (k - sdl3.K_A)))
	}
	cstr := sdl3.GetKeyName(k)
	if cstr != nil {
		s := string(cstr)
		if len(s) > 0 {
			return frame_fmt(ctx, "%s", s)
		}
	}
	return frame_fmt(ctx, "Key#%d", u32(k))
}

shortcut_label :: proc(ctx: ^Context, sc: Shortcut) -> string {
	if sc.key == 0 && sc.mods == {} { return "" }
	buf: [64]u8
	n := 0
	append_part :: proc(buf: []u8, n: ^int, part: string) {
		if len(part) == 0 { return }
		if n^ > 0 && n^ < len(buf) {
			buf[n^] = '+'
			n^ += 1
		}
		avail := min(len(part), len(buf) - n^)
		if avail > 0 {
			copy(buf[n^:n^ + avail], part[:avail])
			n^ += avail
		}
	}
	if .Ctrl  in sc.mods { append_part(buf[:], &n, "Ctrl") }
	if .Gui   in sc.mods { append_part(buf[:], &n, "Super") }
	if .Alt   in sc.mods { append_part(buf[:], &n, "Alt") }
	if .Shift in sc.mods { append_part(buf[:], &n, "Shift") }
	if sc.key != 0 {
		append_part(buf[:], &n, _shortcut_key_name(ctx, sc.key))
	}
	return frame_fmt(ctx, "%s", string(buf[:n]))
}

shortcut_pressed :: proc(ctx: ^Context, sc: Shortcut) -> bool {
	if sc.key == 0 || ctx.text_edit_key != 0 { return false }
	for i := 0; i < ctx.input.key_event_count; i += 1 {
		ev := ctx.input.key_events[i]
		if ev.repeat { continue }
		if ev.key == sc.key && shortcut_mods_from_sdl(ev.mod) == sc.mods {
			return true
		}
	}
	return false
}

shortcut_recorder :: proc(
	ctx: ^Context,
	id: string,
	combo: ^Shortcut,
	placeholder: string = "Click to record",
	width: f32 = 220,
) -> (changed: bool) {
	key, _ := key_from_string(id)
	clr_key, _ := key_from_string("##sr_clr", u32(key))
	disabled := is_disabled(ctx)
	b := get_box(ctx, key)

	clr_box := get_box(ctx, clr_key, false)
	over_clr := combo.key != 0 && clr_box != nil && rect_width(clr_box.rect) > 1 &&
		(rect_contains(clr_box.rect, ctx.input.pointer_pos) ||
		 (ctx.input.mouse_released[0] && rect_contains(clr_box.rect, input_release_pos(ctx, 0))))

	sig := signal_from_key(ctx, key, focusable = !over_clr, clickable = !over_clr)
	recording := b != nil && b.anim_init && !disabled

	if recording {
		outside_click := (ctx.input.mouse_pressed[0] || ctx.input.mouse_pressed[2]) && !(.Mouse_Over in sig.flags)
		if ctx.focused_key != key || outside_click {
			recording = false
			b.anim_init = false
			if ctx.text_edit_key == key { ctx.text_edit_key = 0 }
		} else {
			ctx.text_edit_key = key
			ctx.input.text_len = 0
			ctx.is_animating = true
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				ev := ctx.input.key_events[i]
				if ev.repeat || _shortcut_is_modifier_key(ev.key) { continue }
				mods := shortcut_mods_from_sdl(ev.mod)
				if ev.key == sdl3.K_ESCAPE && mods == {} {
					recording = false
					b.anim_init = false
					ctx.text_edit_key = 0
					break
				}
				if ev.key == sdl3.K_TAB && mods == {} {
					recording = false
					b.anim_init = false
					ctx.text_edit_key = 0
					break
				}
				if (ev.key == sdl3.K_BACKSPACE || ev.key == sdl3.K_DELETE) && mods == {} {
					changed = combo.key != 0 || combo.mods != {}
					combo^ = {}
					recording = false
					b.anim_init = false
					ctx.text_edit_key = 0
					break
				}
				next := Shortcut{key = ev.key, mods = mods}
				changed = next != combo^
				combo^ = next
				recording = false
				b.anim_init = false
				ctx.text_edit_key = 0
				break
			}
		}
	} else if !disabled && clicked(sig) && !over_clr {
		if b != nil { b.anim_init = true }
		recording = true
		ctx.focused_key = key
		ctx.text_edit_key = key
		ctx.is_animating = true
	}

	m := metrics(ctx)
	p := palette(ctx)
	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0
	rec_t: f32 = 0
	if b != nil {
		anim_towards(ctx, &b.toggle_t, recording ? 1.0 : 0.0, 16.0)
		rec_t = b.toggle_t
	}

	brd_col := color_lerp(color_lerp(p.border_default, p.border_hover, hot_t), p.accent, rec_t)
	bg_col := disabled ? color_alpha(p.bg_3, 0.45) : p.bg_input
	rad := min(m.radius_md, m.control_h * 0.5)
	bw := u16(math.round(m.border_width))

	extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = foc_t > 0.05 && !recording && !disabled,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	})

	box_w := width > 0 ? clay.SizingFixed(math.round(width * m.scale)) : clay.SizingGrow()
	pad_l := u16(max(math.round(10 * m.scale), 6))
	pad_r := u16(max(math.round(6 * m.scale), 4))

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = box_w, height = clay.SizingFixed(m.control_h)},
			padding         = {left = pad_l, right = pad_r},
			childGap        = u16(max(math.round(8 * m.scale), 4)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg_col,
		cornerRadius    = clay.CornerRadiusAll(rad),
		border          = {color = brd_col, width = clay.BorderOutside(bw)},
		userData        = extra,
	}) {
		if recording {
			pulse := f32(0.45 + 0.55 * (0.5 + 0.5 * math.sin(ctx.now_s * 6.0)))
			dot_sz := max(math.round(8 * m.scale), 6)
			if clay.UI()({
				layout          = {sizing = {width = clay.SizingFixed(dot_sz), height = clay.SizingFixed(dot_sz)}},
				backgroundColor = color_alpha(p.danger, pulse),
				cornerRadius    = clay.CornerRadiusAll(dot_sz * 0.5),
			}) {}
			held_mods := shortcut_mods_from_sdl(sdl3.GetModState())
			prompt := held_mods != {} ? frame_fmt(ctx, "%s+...", shortcut_label(ctx, Shortcut{mods = held_mods})) : "Press a shortcut"
			clay.TextDynamic(prompt, clay.TextElementConfig{
				textColor = p.text_secondary,
				fontSize  = m.font_size_sm,
				wrapMode  = .None,
			})
		} else if combo.key != 0 {
			kbd(ctx, shortcut_label(ctx, combo^))
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			clr_sig := signal_from_key(ctx, clr_key, !disabled, false)
			cb := get_box(ctx, clr_key)
			chot := cb != nil ? cb.hot_t : 0
			if clicked(clr_sig) && !disabled {
				combo^ = {}
				changed = true
			}
			clr_sz := math.round(22 * m.scale)
			if clay.UI(clay_id(clr_key))({
				layout = {
					sizing         = {width = clay.SizingFixed(clr_sz), height = clay.SizingFixed(clr_sz)},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = chot > 0.01 ? color_alpha(p.bg_3, chot) : [4]f32{},
				cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			}) {
				icon(ctx, ICON_X, m.font_size_xs, color_lerp(p.text_muted, p.text_primary, chot), "x")
			}
		} else {
			clay.TextDynamic(len(placeholder) > 0 ? placeholder : "Click to record", clay.TextElementConfig{
				textColor = p.text_muted,
				fontSize  = m.font_size_sm,
				wrapMode  = .None,
			})
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			icon(ctx, ICON_KEYBOARD, m.font_size_md, p.text_muted, "")
		}
	}

	return changed
}

slider :: proc(ctx: ^Context, id: string, label: string, val: ^f32, min_v, max_v: f32, unit: string = "", decimals: int = -1, wheel_step: f32 = 0, show_header: bool = true) -> (changed: bool) {
	key, _ := key_from_string(id)
	wrap_key: Key
	wrap_sig: Signal
	wrap_box: ^Box_State
	if show_header {
		wrap_key, _ = key_from_string("##sl_wrap", u32(key))
		wrap_sig = signal_from_key(ctx, wrap_key, false, false, false, false)
		wrap_box = get_box(ctx, wrap_key)
	}
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Slider") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	eff_dec := decimals
	if eff_dec < 0 {
		span := math.abs(max_v - min_v)
		has_frac := math.abs(min_v - math.round(min_v)) > 1e-4 || math.abs(max_v - math.round(max_v)) > 1e-4
		if span <= 2.0 {
			eff_dec = 2
		} else if span <= 10.0 || has_frac {
			eff_dec = 1
		} else {
			eff_dec = 0
		}
	}

	base_step := wheel_step > 0 ? wheel_step : (eff_dec == 0 ? max(math.round((max_v - min_v) * 0.02), 1.0) : (max_v - min_v) * 0.02)

	if !disabled {
		if show_header && wrap_box != nil && rect_width(wrap_box.clipped_rect) > 1 {
			register_wheel_capture_rect(ctx, wrap_box.clipped_rect)
		} else if b != nil && rect_width(b.clipped_rect) > 1 {
			register_wheel_capture_rect(ctx, b.clipped_rect)
		}
	}

	drag_pad := math.round(7.0 * m.scale)
	if !disabled && (pressed(sig) || dragging(sig)) && rect_width(sig.rect) > drag_pad * 2 {
		t := clamp((ctx.input.pointer_pos.x - (sig.rect.x0 + drag_pad)) / (rect_width(sig.rect) - drag_pad * 2), 0, 1)
		nv := min_v + (max_v - min_v) * t
		if math.abs(nv - val^) > 0.0001 {
			val^ = nv
			changed = true
		}
	}

	over_slider := (.Mouse_Over in sig.flags) || (show_header && (.Mouse_Over in wrap_sig.flags))
	if !disabled && over_slider {
		wy := sig.scroll_delta.y != 0 ? sig.scroll_delta.y : (show_header ? wrap_sig.scroll_delta.y : 0)
		if wy != 0 {
			mod_state := sdl3.GetModState()
			coarse := (.LSHIFT in mod_state) || (.RSHIFT in mod_state)
			step := base_step * (coarse ? 5.0 : 1.0)
			nv := clamp(val^ + wy * step, min_v, max_v)
			if math.abs(nv - val^) > 0.0001 {
				val^ = nv
				changed = true
			}
		}
	}

	if !disabled && ctx.focused_key == key {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			step := base_step * ((.LSHIFT in ev.mod || .RSHIFT in ev.mod) ? 5.0 : 1.0)
			if ev.key == sdl3.K_LEFT {
				val^ = clamp(val^ - step, min_v, max_v)
				changed = true
			} else if ev.key == sdl3.K_RIGHT {
				val^ = clamp(val^ + step, min_v, max_v)
				changed = true
			}
		}
	}

	frac := clamp((val^ - min_v) / max(max_v - min_v, 0.0001), 0, 1)
	hot_t := b != nil ? b.hot_t : 0
	act_t := b != nil ? b.active_t : 0

	extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Slider_Body,
		t0      = frac,
		t1      = hot_t,
		t2      = act_t,
		color_a = p.slider_track,
		color_b = disabled ? color_alpha(p.slider_fill, 0.42) : p.slider_fill,
		color_c = disabled ? color_alpha(p.slider_thumb, 0.48) : color_lerp(p.slider_thumb, {1, 1, 1, 1}, hot_t * 0.22),
		color_d = p.focus_ring,
		focused = !disabled && ctx.focused_key == key,
	})

	if !show_header {
		if clay.UI(clay_id(key))({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(24 * m.scale))}},
			custom = {customData = extra},
		}) {}
		return changed
	}

	val_str: string
	switch clamp(eff_dec, 0, 4) {
	case 0: val_str = frame_fmt(ctx, "%d%s", int(math.round(val^)), unit)
	case 1: val_str = frame_fmt(ctx, "%.1f%s", val^, unit)
	case 2: val_str = frame_fmt(ctx, "%.2f%s", val^, unit)
	case 3: val_str = frame_fmt(ctx, "%.3f%s", val^, unit)
	case 4: val_str = frame_fmt(ctx, "%.4f%s", val^, unit)
	}

	if clay.UI(clay_id(wrap_key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(4 * m.scale), 2)),
			layoutDirection = .TopToBottom,
		},
	}) {
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			clay.TextDynamic(label, clay.TextElementConfig{
				textColor = disabled ? p.text_muted : p.text_secondary,
				fontSize  = m.font_size_sm,
			})
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			clay.TextDynamic(val_str, clay.TextElementConfig{
				textColor = disabled ? p.text_muted : p.text_primary,
				fontId    = FONT_ID_MONO,
				fontSize  = m.font_size_md,
			})
		}
		if clay.UI(clay_id(key))({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(24 * m.scale))}},
			custom = {customData = extra},
		}) {}
	}
	return changed
}

progress_bar :: proc(ctx: ^Context, label: string, frac: f32) {
	m := metrics(ctx)
	p := palette(ctx)
	f := clamp(frac, 0, 1)
	pct_str := frame_fmt(ctx, "%d%%", int(math.round(f * 100)))

	rad := ctx.shape == .Square ? f32(0) : m.radius_sm
	extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Progress_Fill,
		t0           = f,
		color_a      = p.slider_fill,
		corner_radii = {rad, rad, rad, rad},
	})

	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(4 * m.scale), 2)),
			layoutDirection = .TopToBottom,
		},
	}) {
		if clay.UI()({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, layoutDirection = .LeftToRight},
		}) {
			clay.TextDynamic(label, clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			clay.TextDynamic(pct_str, clay.TextElementConfig{textColor = p.text_muted, fontId = FONT_ID_MONO, fontSize = m.font_size_sm})
		}
		if clay.UI()({
			layout          = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(max(math.round(8 * m.scale), 6))}},
			backgroundColor = p.slider_track,
			cornerRadius    = clay.CornerRadiusAll(rad),
		}) {
			if clay.UI()({
				layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
				custom = {customData = extra},
			}) {}
		}
	}
}

Line_Edit_State :: struct {
	buf:      [256]u8,
	len:      int,
	cursor:   int,
	mark:     int,
	scroll_x: f32,
}

line_edit_set :: proc(s: ^Line_Edit_State, text: string) {
	n := min(len(text), len(s.buf))
	mem.copy(&s.buf[0], raw_data(text), n)
	s.len = n
	s.cursor = n
	s.mark = n
	s.scroll_x = 0
}

line_edit_str :: proc(s: ^Line_Edit_State) -> string {
	return string(s.buf[:s.len])
}

@(private)
is_word_byte :: proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_' || b >= 0x80
}

@(private)
utf8_prev :: proc(s: string, pos: int) -> int {
	i := clamp(pos, 0, len(s))
	if i == 0 { return 0 }
	i -= 1
	for i > 0 && (s[i] & 0xC0) == 0x80 {
		i -= 1
	}
	return i
}

@(private)
utf8_next :: proc(s: string, pos: int) -> int {
	i := clamp(pos, 0, len(s))
	if i >= len(s) { return len(s) }
	_, w := utf8.decode_rune_in_string(s[i:])
	return min(i + max(w, 1), len(s))
}

@(private)
word_left :: proc(s: string, pos: int) -> int {
	i := clamp(pos, 0, len(s))
	for i > 0 && !is_word_byte(s[i - 1]) { i -= 1 }
	for i > 0 && is_word_byte(s[i - 1])  { i -= 1 }
	return i
}

@(private)
word_right :: proc(s: string, pos: int) -> int {
	i := clamp(pos, 0, len(s))
	for i < len(s) && !is_word_byte(s[i]) { i += 1 }
	for i < len(s) && is_word_byte(s[i])  { i += 1 }
	return i
}

@(private)
word_bounds_at :: proc(s: string, pos: int) -> (start, end: int) {
	n := len(s)
	if n == 0 { return 0, 0 }
	p := clamp(pos, 0, n)
	idx := p < n ? p : n - 1
	if p > 0 && p < n && !is_word_byte(s[p]) && is_word_byte(s[p - 1]) {
		idx = p - 1
	}
	start = idx
	end = idx + 1
	if is_word_byte(s[idx]) {
		for start > 0 && is_word_byte(s[start - 1]) { start -= 1 }
		for end < n && is_word_byte(s[end])         { end += 1 }
	} else if s[idx] == ' ' || s[idx] == '\t' {
		for start > 0 && (s[start - 1] == ' ' || s[start - 1] == '\t') { start -= 1 }
		for end < n && (s[end] == ' ' || s[end] == '\t')               { end += 1 }
	} else {
		for start > 0 && !is_word_byte(s[start - 1]) && s[start - 1] != ' ' && s[start - 1] != '\t' { start -= 1 }
		for end < n && !is_word_byte(s[end]) && s[end] != ' ' && s[end] != '\t'                     { end += 1 }
	}
	return start, end
}

line_edit_delete_range :: proc(s: ^Line_Edit_State, a, b: int) {
	r0 := clamp(min(a, b), 0, s.len)
	r1 := clamp(max(a, b), 0, s.len)
	if r0 == r1 { return }
	tail := s.len - r1
	if tail > 0 {
		mem.copy(&s.buf[r0], &s.buf[r1], tail)
	}
	s.len -= (r1 - r0)
	s.cursor = r0
	s.mark = r0
}

line_edit_insert :: proc(s: ^Line_Edit_State, ins: string) {
	if s.cursor != s.mark {
		line_edit_delete_range(s, s.cursor, s.mark)
	}
	if len(ins) == 0 { return }
	avail := len(s.buf) - s.len
	if avail <= 0 { return }
	n := min(len(ins), avail)
	for n > 0 && n < len(ins) && (ins[n] & 0xC0) == 0x80 {
		n -= 1
	}
	if n <= 0 { return }
	tail := s.len - s.cursor
	if tail > 0 {
		mem.copy(&s.buf[s.cursor + n], &s.buf[s.cursor], tail)
	}
	mem.copy(&s.buf[s.cursor], raw_data(ins), n)
	s.len += n
	s.cursor += n
	s.mark = s.cursor
}

line_edit_process_key :: proc(s: ^Line_Edit_State, key: sdl3.Keycode, mod: sdl3.Keymod) -> (edited: bool, committed: bool) {
	ctrl  := (.LCTRL in mod) || (.RCTRL in mod)
	shift := (.LSHIFT in mod) || (.RSHIFT in mod)
	txt := line_edit_str(s)

	switch key {
	case sdl3.K_LEFT:
		if !shift && s.cursor != s.mark {
			s.cursor = min(s.cursor, s.mark)
			s.mark = s.cursor
		} else {
			next := ctrl ? word_left(txt, s.cursor) : utf8_prev(txt, s.cursor)
			s.cursor = next
			if !shift { s.mark = s.cursor }
		}
	case sdl3.K_RIGHT:
		if !shift && s.cursor != s.mark {
			s.cursor = max(s.cursor, s.mark)
			s.mark = s.cursor
		} else {
			next := ctrl ? word_right(txt, s.cursor) : utf8_next(txt, s.cursor)
			s.cursor = next
			if !shift { s.mark = s.cursor }
		}
	case sdl3.K_HOME:
		s.cursor = 0
		if !shift { s.mark = 0 }
	case sdl3.K_END:
		s.cursor = s.len
		if !shift { s.mark = s.len }
	case sdl3.K_A:
		if ctrl {
			s.mark = 0
			s.cursor = s.len
		}
	case sdl3.K_C:
		if ctrl && s.cursor != s.mark {
			r0 := min(s.cursor, s.mark)
			r1 := max(s.cursor, s.mark)
			cstr := strings.clone_to_cstring(txt[r0:r1], context.temp_allocator)
			sdl3.SetClipboardText(cstr)
		}
	case sdl3.K_X:
		if ctrl && s.cursor != s.mark {
			r0 := min(s.cursor, s.mark)
			r1 := max(s.cursor, s.mark)
			cstr := strings.clone_to_cstring(txt[r0:r1], context.temp_allocator)
			sdl3.SetClipboardText(cstr)
			line_edit_delete_range(s, r0, r1)
			edited = true
		}
	case sdl3.K_V:
		if ctrl {
			raw := sdl3.GetClipboardText()
			if raw != nil {
				clip := string(cstring(raw))
				cleaned := strings.Builder{}
				strings.builder_init(&cleaned, context.temp_allocator)
				for i := 0; i < len(clip); i += 1 {
					if clip[i] != '\r' && clip[i] != '\n' {
						strings.write_byte(&cleaned, clip[i])
					}
				}
				line_edit_insert(s, strings.to_string(cleaned))
				sdl3.free(raw)
				edited = true
			}
		}
	case sdl3.K_BACKSPACE:
		if s.cursor != s.mark {
			line_edit_delete_range(s, s.cursor, s.mark)
			edited = true
		} else if s.cursor > 0 {
			prev := ctrl ? word_left(txt, s.cursor) : utf8_prev(txt, s.cursor)
			line_edit_delete_range(s, prev, s.cursor)
			edited = true
		}
	case sdl3.K_DELETE:
		if s.cursor != s.mark {
			line_edit_delete_range(s, s.cursor, s.mark)
			edited = true
		} else if s.cursor < s.len {
			next := ctrl ? word_right(txt, s.cursor) : utf8_next(txt, s.cursor)
			line_edit_delete_range(s, s.cursor, next)
			edited = true
		}
	case sdl3.K_RETURN, sdl3.K_KP_ENTER:
		committed = true
	}
	return edited, committed
}

Line_Edit_Options :: struct {
	placeholder:  string,
	leading_icon: rune,
	prefix:       string,
	suffix:       string,
	password:     bool,
	show_clear:   bool,
	font_id:      u16,
}

line_edit :: proc(ctx: ^Context, id: string, state: ^Line_Edit_State, placeholder: string = "", leading_icon: rune = 0, font_id: u16 = FONT_ID_TEXT) -> Signal {
	sig, _ := _line_edit_field(ctx, id, state, Line_Edit_Options{placeholder = placeholder, leading_icon = leading_icon, font_id = font_id})
	return sig
}

search_field :: proc(ctx: ^Context, id: string, state: ^Line_Edit_State, placeholder: string = "Search...", font_id: u16 = FONT_ID_TEXT) -> (sig: Signal, cleared: bool) {
	return _line_edit_field(ctx, id, state, Line_Edit_Options{placeholder = placeholder, leading_icon = ICON_SEARCH, show_clear = true, font_id = font_id})
}

line_edit_ex :: proc(ctx: ^Context, id: string, state: ^Line_Edit_State, opts: Line_Edit_Options = {}) -> (sig: Signal, cleared: bool) {
	return _line_edit_field(ctx, id, state, opts)
}

@(private)
_mask_password_alloc :: proc(text: string, cursor, mark: int) -> (masked: string, mc, mm: int) {
	rc := 0
	for _, byte_idx in text {
		if byte_idx < cursor { mc += 1 }
		if byte_idx < mark   { mm += 1 }
		rc += 1
	}
	if cursor >= len(text) { mc = rc }
	if mark   >= len(text) { mm = rc }
	bullet :: "•"
	mb := strings.Builder{}
	strings.builder_init(&mb, context.temp_allocator)
	for i := 0; i < rc; i += 1 {
		strings.write_string(&mb, bullet)
	}
	return strings.to_string(mb), mc * len(bullet), mm * len(bullet)
}

@(private)
_rune_index_to_byte :: proc(text: string, rune_idx: int) -> int {
	if rune_idx <= 0 { return 0 }
	ri := 0
	for _, byte_idx in text {
		if ri >= rune_idx { return byte_idx }
		ri += 1
	}
	return len(text)
}

@(private)
_line_edit_field :: proc(
	ctx: ^Context,
	id: string,
	state: ^Line_Edit_State,
	opts: Line_Edit_Options,
) -> (sig: Signal, cleared: bool) {
	key, _ := key_from_string(id)
	clear_key, _ := key_from_string("##le_clear", u32(key))
	eye_key, _ := key_from_string("##le_eye", u32(key))
	has_clear := opts.show_clear && state.len > 0
	has_eye := opts.password
	font_id := opts.font_id
	cur_depth := overlay_depth(ctx)
	check_pos := ctx.input.mouse_pressed[0] ? input_press_pos(ctx, 0) : (ctx.input.mouse_released[0] ? input_release_pos(ctx, 0) : ctx.input.pointer_pos)

	clear_box := has_clear ? get_box(ctx, clear_key, false) : nil
	over_clear := clear_box != nil && rect_contains(clear_box.clipped_rect, check_pos) && !point_in_blacklist(ctx, check_pos, cur_depth)
	eye_box := has_eye ? get_box(ctx, eye_key, false) : nil
	over_eye := eye_box != nil && rect_contains(eye_box.clipped_rect, check_pos) && !point_in_blacklist(ctx, check_pos, cur_depth)
	over_action := over_clear || over_eye || ctx.active_key == clear_key || ctx.active_key == eye_key

	sig = signal_from_key(ctx, key, true, false, false, !over_action)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Line Edit") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)

	revealed := opts.password && b != nil && b.toggle_t > 0.5
	masked := opts.password && !revealed

	if hovering(sig) && !over_action {
		ctx.want_hand = false
		ctx.want_ibeam = true
	}

	if pressed(sig) && !over_action {
		ctx.focused_key = key
		ctx.text_edit_key = key
		ctx.caret_blink_t0 = ctx.now_s
		push_nav(ctx, .Text_Edit, key)
	} else if ctx.focused_key == key && ctx.text_edit_key != key {
		ctx.text_edit_key = key
		ctx.caret_blink_t0 = ctx.now_s
	}

	has_icon := opts.leading_icon != 0 && font_atlas_has_glyph(ctx.font, opts.leading_icon, FONT_ID_ICON)
	pad_l := math.round(10 * m.scale)
	icon_gap := math.round(8 * m.scale)
	icon_off := has_icon ? f32(m.font_size_md) + icon_gap : 0
	prefix_off := len(opts.prefix) > 0 && ctx.font != nil ? font_atlas_measure_string(ctx.font, opts.prefix, m.font_size_md, 0, font_id).x + icon_gap : 0
	suffix_off := len(opts.suffix) > 0 && ctx.font != nil ? font_atlas_measure_string(ctx.font, opts.suffix, m.font_size_md, 0, font_id).x + icon_gap : 0
	clear_sz := math.round(20 * m.scale)
	clear_off := has_clear ? clear_sz + icon_gap : 0
	eye_off := has_eye ? clear_sz + icon_gap : 0
	caret_pad := math.round(2 * m.scale)

	is_editing := ctx.focused_key == key && ctx.text_edit_key == key
	inner_x0 := (b != nil ? b.rect.x0 : 0) + pad_l + icon_off + prefix_off + caret_pad
	inner_w := max((b != nil ? rect_width(b.rect) : 200) - (pad_l + caret_pad) * 2 - icon_off - prefix_off - suffix_off - clear_off - eye_off, 20)

	if is_editing {
		txt := line_edit_str(state)
		hit_text_pos :: proc(ctx: ^Context, txt: string, masked: bool, size_px: u16, rel_x: f32, font_id: u16) -> int {
			if !masked {
				return font_atlas_hit_test_x(ctx.font, txt, size_px, rel_x, font_id)
			}
			m_txt, _, _ := _mask_password_alloc(txt, 0, 0)
			m_byte := font_atlas_hit_test_x(ctx.font, m_txt, size_px, rel_x, font_id)
			bullet_len :: len("•")
			return _rune_index_to_byte(txt, m_byte / bullet_len)
		}
		if triple_clicked(sig) && !over_action {
			state.mark = 0
			state.cursor = state.len
		} else if double_clicked(sig) && !over_action {
			pos := hit_text_pos(ctx, txt, masked, m.font_size_md, ctx.input.pointer_pos.x - inner_x0 + state.scroll_x, font_id)
			if masked {
				state.mark = 0
				state.cursor = state.len
			} else {
				ws, we := word_bounds_at(txt, pos)
				state.mark = ws
				state.cursor = we
			}
		} else if pressed(sig) && !over_action {
			pos := hit_text_pos(ctx, txt, masked, m.font_size_md, ctx.input.pointer_pos.x - inner_x0 + state.scroll_x, font_id)
			state.cursor = pos
			state.mark = pos
		} else if dragging(sig) && ctx.drag_click_count <= 1 {
			pos := hit_text_pos(ctx, txt, masked, m.font_size_md, ctx.input.pointer_pos.x - inner_x0 + state.scroll_x, font_id)
			state.cursor = pos
		}

		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			if ev.key == sdl3.K_ESCAPE {
				ctx.text_edit_key = 0
				if top_nav(ctx).kind == .Text_Edit { pop_nav(ctx) }
				break
			}
			_, committed := line_edit_process_key(state, ev.key, ev.mod)
			if committed {
				sig.flags += {.Commit}
			}
		}

		if ctx.input.text_len > 0 {
			line_edit_insert(state, string(ctx.input.text_buf[:ctx.input.text_len]))
		}

		meas_txt := line_edit_str(state)
		meas_cur := state.cursor
		if masked {
			meas_txt, meas_cur, _ = _mask_password_alloc(meas_txt, state.cursor, state.mark)
		}
		caret_px := font_atlas_measure_prefix_width(ctx.font, meas_txt, meas_cur, m.font_size_md, font_id)
		if caret_px - state.scroll_x > inner_w - 4 {
			state.scroll_x = caret_px - (inner_w - 4)
		} else if caret_px - state.scroll_x < 2 {
			state.scroll_x = max(caret_px - 2, 0)
		}
		total_w := font_atlas_measure_string(ctx.font, meas_txt, m.font_size_md, 0, font_id).x
		if total_w <= inner_w {
			state.scroll_x = 0
		} else {
			state.scroll_x = clamp(state.scroll_x, 0, max(total_w - inner_w + 8, 0))
		}
	}

	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0
	brd := is_editing ? p.accent : color_lerp(p.border_default, p.border_hover, hot_t)

	box_extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = foc_t > 0.05,
		focus_color = color_alpha(p.focus_ring, foc_t * 0.7),
		focus_thick = m.focus_ring,
	})
	body_extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Line_Edit_Body,
		text        = frame_clone(ctx, line_edit_str(state)),
		placeholder = opts.placeholder,
		font_size   = m.font_size_md,
		font_id     = font_id,
		cursor      = state.cursor,
		mark        = state.mark,
		scroll_x    = state.scroll_x,
		focused     = is_editing,
		has_pill    = masked,
		color_a     = p.text_primary,
		color_b     = p.text_muted,
		color_c     = p.text_selection,
		color_d     = p.text_primary,
	})

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(m.control_h + 2)},
			padding         = {left = u16(pad_l), right = u16(pad_l), top = 2, bottom = 2},
			childGap        = u16(icon_gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = brd, width = clay.BorderOutside(u16(m.border_width))},
		userData        = box_extra,
	}) {
		if has_icon {
			icon(ctx, opts.leading_icon, m.font_size_md, is_editing ? p.text_secondary : p.text_muted)
		}
		if len(opts.prefix) > 0 {
			clay.TextDynamic(opts.prefix, clay.TextElementConfig{
				textColor = p.text_muted,
				fontSize  = m.font_size_md,
				fontId    = font_id,
				wrapMode  = .None,
			})
		}
		if clay.UI()({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
			custom = {customData = body_extra},
		}) {}
		if len(opts.suffix) > 0 {
			clay.TextDynamic(opts.suffix, clay.TextElementConfig{
				textColor = p.text_muted,
				fontSize  = m.font_size_md,
				fontId    = font_id,
				wrapMode  = .None,
			})
		}
		if has_clear {
			csig := signal_from_key(ctx, clear_key, false)
			cb := get_box(ctx, clear_key)
			chot := cb != nil ? cb.hot_t : 0
			if clicked(csig) {
				line_edit_set(state, "")
				cleared = true
				ctx.focused_key = key
				ctx.text_edit_key = key
			}
			if clay.UI(clay_id(clear_key))({
				layout = {
					sizing         = {width = clay.SizingFixed(clear_sz), height = clay.SizingFixed(clear_sz)},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = color_alpha(p.bg_control_hover, chot),
				cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			}) {
				icon(ctx, ICON_X, m.font_size_sm, color_lerp(p.text_muted, p.text_primary, chot), "x")
			}
		}
		if has_eye {
			esig := signal_from_key(ctx, eye_key, false)
			eb := get_box(ctx, eye_key)
			ehot := eb != nil ? eb.hot_t : 0
			if clicked(esig) && b != nil {
				b.toggle_t = revealed ? 0.0 : 1.0
			}
			if clay.UI(clay_id(eye_key))({
				layout = {
					sizing         = {width = clay.SizingFixed(clear_sz), height = clay.SizingFixed(clear_sz)},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = color_alpha(p.bg_control_hover, ehot),
				cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			}) {
				icon(ctx, revealed ? ICON_EYE_OFF : ICON_EYE, m.font_size_sm, color_lerp(p.text_muted, p.text_primary, ehot), revealed ? "h" : "s")
			}
		}
	}

	return sig, cleared
}

virtual_list :: proc(
	ctx: ^Context,
	id: string,
	items: []string,
	selected: ^int,
	open_ctx_menu: ^bool,
	ctx_pos: ^[2]f32,
) {
	key, _ := key_from_string(id)
	sb_key, _ := key_from_string("##vlist_sb", u32(key))
	list_sig := signal_from_key(ctx, key, true, false, false, false)
	sb_sig := signal_from_key(ctx, sb_key, false)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Virtual List") }

	lb := get_box(ctx, key)
	sb := get_box(ctx, sb_key)
	m := metrics(ctx)
	p := palette(ctx)

	row_h := max(m.row_h - math.round(10 * m.scale), math.round(32 * m.scale))
	total_h := f32(len(items)) * row_h
	view_h := rect_height(list_sig.rect) > 10 ? rect_height(list_sig.rect) : math.round(240 * m.scale)
	max_scroll := max(total_h - view_h, 0)

	if lb != nil {
		if list_sig.scroll_delta.y != 0 && !point_in_wheel_capture(ctx, ctx.input.pointer_pos) {
			step_mult := (ctx.scroll_config.wheel_step > 0 ? ctx.scroll_config.wheel_step : 36.0) / 36.0
			lb.scroll_target_y = clamp(lb.scroll_target_y - list_sig.scroll_delta.y * row_h * 2.5 * step_mult, 0, max_scroll)
		}
		if ctx.focused_key == key {
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				ev := ctx.input.key_events[i]
				if ev.key == sdl3.K_DOWN {
					selected^ = min(selected^ + 1, len(items) - 1)
					row_y := f32(selected^) * row_h
					if row_y + row_h > lb.scroll_target_y + view_h {
						lb.scroll_target_y = row_y + row_h - view_h
					}
				} else if ev.key == sdl3.K_UP {
					selected^ = max(selected^ - 1, 0)
					row_y := f32(selected^) * row_h
					if row_y < lb.scroll_target_y {
						lb.scroll_target_y = row_y
					}
				}
			}
		}

		if (pressed(sb_sig) || dragging(sb_sig)) && rect_height(sb_sig.rect) > 10 && max_scroll > 0 {
			t := clamp((ctx.input.pointer_pos.y - sb_sig.rect.y0) / rect_height(sb_sig.rect), 0, 1)
			lb.scroll_target_y = t * max_scroll
			lb.scroll_y = lb.scroll_target_y
		}

		lb.scroll_target_y = clamp(lb.scroll_target_y, 0, max_scroll)
		step_scroll_value(ctx, &lb.scroll_y, lb.scroll_target_y, ctx.scroll_config.smooth, ctx.scroll_config.smooth_rate > 0 ? ctx.scroll_config.smooth_rate : 20.0, 0.25)
	}

	scroll_y := lb != nil ? lb.scroll_y : 0
	first_vis := clamp(int(math.floor(scroll_y / row_h)) - 1, 0, len(items))
	last_vis  := clamp(int(math.ceil((scroll_y + view_h) / row_h)) + 1, 0, len(items))

	sb_hot := sb != nil ? max(sb.hot_t, sb.active_t) : 0
	sb_w := m.scrollbar_w + (m.scrollbar_hover_w - m.scrollbar_w) * sb_hot
	sb_col := color_lerp(p.scrollbar, p.scrollbar_hover, sb_hot)
	sb_extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Scrollbar_Body,
		t0      = sb_w,
		t1      = total_h > 0 ? view_h / total_h : 1.0,
		t2      = max_scroll > 0 ? scroll_y / max_scroll : 0.0,
		color_a = sb_col,
	})

	foc_t := lb != nil ? lb.focus_t : 0
	list_extra := (ctx.focused_key == key && foc_t > 0.05) ? alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = true,
		focus_color = color_alpha(p.focus_ring, foc_t * 0.55),
		focus_thick = min(m.focus_ring, 1.5),
	}) : nil

	row_pl := u16(max(math.round(10 * m.scale), 8))
	row_pr := u16(max(math.round(14 * m.scale), 10))
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow({min = math.round(180 * m.scale)})},
			padding         = clay.PaddingAll(1),
			layoutDirection = .LeftToRight,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_md),
		border          = {color = p.border_subtle, width = clay.BorderOutside(u16(m.border_width))},
		userData        = list_extra,
	}) {
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				layoutDirection = .TopToBottom,
			},
			clip = {vertical = true, childOffset = {0, -scroll_y}},
		}) {
			if first_vis > 0 {
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(f32(first_vis) * row_h)}}}) {}
			}
			for i := first_vis; i < last_vis; i += 1 {
				rk, _ := key_from_string("##vrow", u32(key) * 17 + u32(i + 1))
				rsig := signal_from_key(ctx, rk, false)
				rb := get_box(ctx, rk)
				rhot := rb != nil ? rb.hot_t : 0

				if clicked(rsig) {
					selected^ = i
					ctx.focused_key = key
				}
				if right_clicked(rsig) {
					selected^ = i
					open_ctx_menu^ = true
					ctx_pos^ = ctx.input.pointer_pos
					push_nav(ctx, .Context_Menu, key)
				}

				is_sel := i == selected^
				rbg := is_sel ? p.selection_bg : color_alpha(p.bg_control_hover, rhot)
				if clay.UI(clay_id(rk))({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
						padding         = {left = row_pl, right = row_pr},
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
					backgroundColor = rbg,
				}) {
					clay.TextDynamic(items[i], clay.TextElementConfig{
						textColor = is_sel ? p.selection_fg : p.text_secondary,
						fontSize  = m.font_size_md,
					})
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					if is_sel {
						clay.Text("Selected", clay.TextElementConfig{
							textColor = p.selection_badge,
							fontSize  = m.font_size_sm,
						})
					}
				}
			}
			if last_vis < len(items) {
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(f32(len(items) - last_vis) * row_h)}}}) {}
			}
		}

		if clay.UI(clay_id(sb_key))({
			layout = {sizing = {width = clay.SizingFixed(math.round(10 * m.scale)), height = clay.SizingFixed(view_h)}},
			floating = {
				attachTo           = .Parent,
				attachment         = {element = .RightTop, parent = .RightTop},
				offset             = {-2 * m.scale, 0},
				clipTo             = .AttachedParent,
				zIndex             = 10,
				pointerCaptureMode = .Capture,
			},
			custom = {customData = sb_extra},
		}) {}
	}

	if (.Mouse_Over in list_sig.flags) && ctx.input.mouse_released[2] && !open_ctx_menu^ {
		open_ctx_menu^ = true
		ctx_pos^ = ctx.input.pointer_pos
		push_nav(ctx, .Context_Menu, key)
	}
}

tooltip :: proc(ctx: ^Context, anchor_key: Key, text: string) {
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)
	z_idx: i16 = is_overlay(ctx) ? 380 : 200
	push_overlay(ctx, true)
	defer pop_overlay(ctx)

	extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_shadow   = true,
		shadow_color = p.shadow,
		shadow_soft  = m.shadow_softness,
		shadow_off_y = math.round(4 * m.scale),
	})

	px := u16(max(math.round(10 * m.scale), 6))
	py := u16(max(math.round(7 * m.scale), 4))
	max_tw := math.round(260 * m.scale)

	flt := clay.FloatingElementConfig{
		attachTo           = .ElementWithId,
		parentId           = u32(anchor_key),
		attachment         = {element = .CenterBottom, parent = .CenterTop},
		offset             = {0, -math.round(8 * m.scale)},
		zIndex             = z_idx,
		pointerCaptureMode = .Passthrough,
	}
	anc_box := get_box(ctx, anchor_key, false)
	if anc_box != nil && rect_width(anc_box.rect) > 1 {
		anc := anc_box.rect
		text_w := ctx.font != nil ? font_atlas_measure_string(ctx.font, text, m.font_size_sm, 0, FONT_ID_TEXT).x : f32(len(text)) * f32(m.font_size_sm) * 0.55
		tip_w := min(text_w, max_tw) + f32(px) * 2 + 2
		lines := max(math.ceil(text_w / max(max_tw, 1)), 1)
		tip_h := lines * f32(m.font_size_sm) * 1.25 + f32(py) * 2 + 2
		margin := math.round(6 * m.scale)
		gap := math.round(8 * m.scale)
		tx := 0.5 * (anc.x0 + anc.x1) - 0.5 * tip_w
		ty := anc.y0 - gap - tip_h
		if ty < margin {
			ty = anc.y1 + gap
		}
		tx = clamp(tx, margin, max(ctx.window_w - tip_w - margin, margin))
		ty = clamp(ty, margin, max(ctx.window_h - tip_h - margin, margin))
		flt = {
			attachTo           = .Root,
			attachment         = {element = .LeftTop, parent = .LeftTop},
			offset             = {math.round(tx), math.round(ty)},
			zIndex             = z_idx,
			pointerCaptureMode = .Passthrough,
		}
	}

	if clay.UI()({
		layout = {
			sizing  = {width = clay.SizingFit({max = max_tw}), height = clay.SizingFit()},
			padding = {left = px, right = px, top = py, bottom = py},
		},
		backgroundColor = flush ? p.bg_0 : p.bg_2,
		cornerRadius    = clay.CornerRadiusAll(flush ? 0 : m.radius_md),
		border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
		floating        = flt,
		userData        = extra,
	}) {
		clay.TextDynamic(text, clay.TextElementConfig{
			textColor = p.text_primary,
			fontSize  = m.font_size_sm,
		})
	}
}

context_menu :: proc(ctx: ^Context, id: string, pos: [2]f32, open: ^bool, items: []string) -> int {
	if !open^ { return -1 }

	key, _ := key_from_string(id)
	mb := get_box(ctx, key)
	parent_depth := overlay_depth(ctx)
	z_idx: i16 = is_overlay(ctx) ? 346 : 150
	if mb != nil && rect_width(mb.rect) > 1 {
		register_blacklist_rect(ctx, mb.rect, parent_depth + 1)
	}

	if ctx.input.mouse_pressed[0] {
		ppos := input_press_pos(ctx, 0)
		if mb != nil && !rect_contains(mb.rect, ppos) {
			open^ = false
			if top_nav(ctx).kind == .Context_Menu { pop_nav(ctx) }
			return -1
		}
	}

	m := metrics(ctx)
	p := palette(ctx)
	push_overlay(ctx, true)
	defer pop_overlay(ctx)

	menu_w := math.round(190 * m.scale)
	item_h := math.round(30 * m.scale)
	est_h := f32(len(items)) * item_h + math.round(10 * m.scale)
	margin := math.round(8 * m.scale)
	clamped_x := clamp(pos.x, margin, max(ctx.window_w - menu_w - margin, margin))
	clamped_y := clamp(pos.y, margin, max(ctx.window_h - est_h - margin, margin))

	shadow_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_shadow   = true,
		shadow_color = p.shadow,
		shadow_soft  = m.shadow_softness,
		shadow_off_y = math.round(6 * m.scale),
	})

	chosen := -1
	menu_pad := u16(max(math.round(4 * m.scale), 3))
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(menu_w), height = clay.SizingFit()},
			padding         = clay.PaddingAll(menu_pad),
			childGap        = u16(max(math.round(2 * m.scale), 1)),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = p.bg_2,
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
		floating = {
			attachTo           = .Root,
			attachment         = {element = .LeftTop, parent = .LeftTop},
			offset             = {clamped_x, clamped_y},
			zIndex             = z_idx,
			pointerCaptureMode = .Capture,
		},
		userData = shadow_extra,
	}) {
		for item, idx in items {
			if item == "---" {
				hairline(ctx, 4)
				continue
			}
			ik, _ := key_from_string("##ctx_item", u32(idx + 1))
			isig := signal_from_key(ctx, ik, false)
			ib := get_box(ctx, ik)
			ihot := ib != nil ? ib.hot_t : 0
			if clicked(isig) {
				chosen = idx
				open^ = false
				if top_nav(ctx).kind == .Context_Menu { pop_nav(ctx) }
			}
			is_danger := strings.has_prefix(item, "Delete") || strings.has_prefix(item, "Reset")
			d_txt := p.semantic_outline ? p.danger : p.danger_btn_text
			d_hov := p.semantic_outline ? p.danger_hover : p.danger_btn_hover_text
			tc := is_danger ? color_lerp(d_txt, d_hov, ihot) : p.text_primary
			bg := (is_danger && !p.semantic_outline) ? color_alpha(p.danger_btn_hover, ihot) : color_alpha(p.bg_control_hover, ihot)
			hpad := u16(max(math.round(10 * m.scale), 6))
			if clay.UI(clay_id(ik))({
				layout = {
					sizing         = {width = clay.SizingGrow(), height = clay.SizingFixed(item_h)},
					padding        = {left = hpad, right = hpad},
					childAlignment = {y = .Center},
				},
				backgroundColor = bg,
				cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			}) {
				clay.TextDynamic(item, clay.TextElementConfig{
					textColor = tc,
					fontSize  = m.font_size_md,
				})
			}
		}
	}
	return chosen
}

status_bar :: proc(ctx: ^Context, status_label: string, dot_color: [4]f32, message: string, stats: string) {
	m := metrics(ctx)
	p := palette(ctx)
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(34 * m.scale))},
			padding         = {left = u16(m.pad_x), right = u16(m.pad_x)},
			childGap        = u16(m.gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_1,
		border          = {color = p.border_subtle, width = {top = u16(m.border_width)}},
	}) {
		dot_sz := math.round(8 * m.scale)
		if clay.UI()({
			layout          = {sizing = {width = clay.SizingFixed(dot_sz), height = clay.SizingFixed(dot_sz)}},
			backgroundColor = dot_color,
			cornerRadius    = clay.CornerRadiusAll(dot_sz * 0.5),
		}) {}
		clay.TextDynamic(status_label, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_sm})
		clay.Text("|", clay.TextElementConfig{textColor = p.border_default, fontSize = m.font_size_sm})
		clay.TextDynamic(message, clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		clay.TextDynamic(stats, clay.TextElementConfig{textColor = p.text_muted, fontId = FONT_ID_MONO, fontSize = m.font_size_sm})
	}
}

inspect_status_strip :: proc(ctx: ^Context, id: string) -> (copied: bool) {
	if ctx == nil || !ctx.inspect_mode || !ctx.inspect_info.valid {
		return false
	}
	info := ctx.inspect_info
	m := metrics(ctx)
	p := palette(ctx)
	bw := u16(max(math.round(m.border_width), 1))
	sw_sz := math.round(10 * m.scale)

	bg_buf: [64]u8
	brd_buf: [64]u8
	txt_buf: [64]u8
	bg_slot := info.has_bg ? palette_slot_names_for_hex(p, info.bg_hex, bg_buf[:], .Bg) : ""
	brd_slot := info.has_border ? palette_slot_names_for_hex(p, info.border_hex, brd_buf[:], .Border) : ""
	txt_slot := info.has_text ? palette_slot_names_for_hex(p, info.text_hex, txt_buf[:], .Text) : ""

	lbl := inspect_label(ctx)
	if len(lbl) == 0 {
		lbl = "Element"
	}

	copy_buf: [320]u8
	cu := 0
	append_copy :: proc(dst: []u8, used: ^int, s: string) {
		if len(s) == 0 || used^ >= len(dst) { return }
		n := min(len(s), len(dst) - used^)
		mem.copy(&dst[used^], raw_data(s), n)
		used^ += n
	}
	append_copy(copy_buf[:], &cu, lbl)
	if info.has_bg {
		seg := len(bg_slot) > 0 ? frame_fmt(ctx, " | bg: %s (#%06X)", bg_slot, info.bg_hex) : frame_fmt(ctx, " | bg: #%06X", info.bg_hex)
		append_copy(copy_buf[:], &cu, seg)
	}
	if info.has_border {
		seg := len(brd_slot) > 0 ? frame_fmt(ctx, " | border: %s (#%06X)", brd_slot, info.border_hex) : frame_fmt(ctx, " | border: #%06X", info.border_hex)
		append_copy(copy_buf[:], &cu, seg)
	}
	if info.has_text {
		seg := len(txt_slot) > 0 ? frame_fmt(ctx, " | text: %s (#%06X)", txt_slot, info.text_hex) : frame_fmt(ctx, " | text: #%06X", info.text_hex)
		append_copy(copy_buf[:], &cu, seg)
	}
	copy_str := string(copy_buf[:cu])

	swatch_item :: proc(ctx: ^Context, prefix: string, col: [4]f32, hex: u32, slot: string, sw_sz: f32, bw: u16) {
		m := metrics(ctx)
		p := palette(ctx)
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
				childGap        = u16(max(math.round(4 * m.scale), 3)),
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			if clay.UI()({
				layout          = {sizing = {width = clay.SizingFixed(sw_sz), height = clay.SizingFixed(sw_sz)}},
				backgroundColor = col,
				cornerRadius    = clay.CornerRadiusAll(ctx.shape == .Square ? 0 : 2),
				border          = {color = p.border_hover, width = clay.BorderOutside(bw)},
			}) {}
			clay.TextDynamic(prefix, clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_xs})
			val := len(slot) > 0 ? frame_fmt(ctx, "%s #%06X", slot, hex) : frame_fmt(ctx, "#%06X", hex)
			clay.TextDynamic(val, clay.TextElementConfig{textColor = p.text_secondary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs})
		}
	}

	cp_id := frame_fmt(ctx, "%s_cp", id)
	cp_key, _ := key_from_string(cp_id)
	cp_box := get_box(ctx, cp_key)
	is_copied := cp_box != nil && ctx.now_s < cp_box.timer_until
	if is_copied {
		ctx.is_animating = true
	}

	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(8 * m.scale), 5)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		clay.TextDynamic(lbl, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_xs})
		if info.has_bg {
			swatch_item(ctx, "bg:", info.bg_color, info.bg_hex, bg_slot, sw_sz, bw)
		}
		if info.has_border {
			swatch_item(ctx, "brd:", info.border_color, info.border_hex, brd_slot, sw_sz, bw)
		}
		if info.has_text {
			swatch_item(ctx, "txt:", info.text_color, info.text_hex, txt_slot, sw_sz, bw)
		}
		cp_sig := icon_button(ctx, cp_id, is_copied ? ICON_CHECK : ICON_COPY, .Ghost, 24, is_copied ? "ok" : "cp")
		if clicked(cp_sig) && len(copy_str) > 0 {
			cstr := strings.clone_to_cstring(copy_str, context.temp_allocator)
			_ = sdl3.SetClipboardText(cstr)
			if b2 := get_box(ctx, cp_key); b2 != nil {
				b2.timer_until = ctx.now_s + 1.4
			}
			ctx.is_animating = true
			copied = true
		}
	}
	return copied
}

image :: proc(
	ctx: ^Context,
	id: string,
	tex: Texture_Handle,
	w, h: f32,
	radius: f32 = 0,
	tint: [4]f32 = {1, 1, 1, 1},
	is_linear: bool = false,
) -> Signal {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key, false, false, false, false)
	extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Image_Quad,
		tex          = tex,
		t0           = is_linear ? 3.0 : 2.0,
		color_a      = tint,
		corner_radii = {radius, radius, radius, radius},
	})
	if clay.UI(clay_id(key))({
		layout = {sizing = {width = clay.SizingFixed(max(w, 1)), height = clay.SizingFixed(max(h, 1))}},
		custom = {customData = extra},
	}) {}
	return sig
}

Menu_Item_Kind :: enum {
	Action,
	Separator,
	Label,
}

Menu_Item :: struct {
	kind:     Menu_Item_Kind,
	label:    string,
	icon:     rune,
	shortcut: string,
	checked:  bool,
	danger:   bool,
	disabled: bool,
}

dropdown_menu :: proc(
	ctx: ^Context,
	id: string,
	anchor_key: Key,
	open: ^bool,
	items: []Menu_Item,
	width: f32 = 220,
	placement: Popover_Placement = .Auto,
) -> (chosen: int) {
	chosen = -1
	key, _ := key_from_string(id)
	mb := get_box(ctx, key)
	if !open^ {
		if mb != nil {
			mb.anim_init = false
			mb.scroll_y = -1
		}
		return -1
	}

	anchor_box := get_box(ctx, anchor_key, false)

	for i := 0; i < ctx.input.key_event_count; i += 1 {
		if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
			open^ = false
			if mb != nil {
				mb.anim_init = false
				mb.scroll_y = -1
			}
			if top_nav(ctx).kind == .Dropdown { pop_nav(ctx) }
			return -1
		}
	}

	if ctx.input.mouse_pressed[0] || ctx.input.mouse_pressed[2] {
		ppos := ctx.input.mouse_pressed[0] ? input_press_pos(ctx, 0) : input_press_pos(ctx, 2)
		in_menu := mb != nil && rect_width(mb.rect) > 1 && rect_contains(mb.rect, ppos)
		in_anc := anchor_box != nil && rect_width(anchor_box.rect) > 1 && rect_contains(anchor_box.rect, ppos)
		if !in_menu && !in_anc {
			open^ = false
			if mb != nil {
				mb.anim_init = false
				mb.scroll_y = -1
			}
			if top_nav(ctx).kind == .Dropdown { pop_nav(ctx) }
			return -1
		}
	}

	parent_depth := overlay_depth(ctx)
	if mb != nil && rect_width(mb.rect) > 1 {
		register_blacklist_rect(ctx, mb.rect, parent_depth + 1)
	}

	m := metrics(ctx)
	p := palette(ctx)
	z_idx: i16 = is_overlay(ctx) ? 344 : 224
	push_overlay(ctx, true)
	defer pop_overlay(ctx)

	menu_w := min(math.round(width * m.scale), max(ctx.window_w - math.round(16 * m.scale), 160))
	has_menu_h := mb != nil && rect_height(mb.rect) > 1
	est_h := has_menu_h ? rect_height(mb.rect) : f32(len(items)) * math.round(30 * m.scale) + math.round(12 * m.scale)
	margin := math.round(8 * m.scale)
	gap := math.round(6 * m.scale)

	anc := anchor_box != nil && rect_width(anchor_box.rect) > 1 ? anchor_box.rect : Rect{ctx.window_w * 0.5, ctx.window_h * 0.5, ctx.window_w * 0.5, ctx.window_h * 0.5}
	px: f32
	py: f32
	elem_attach := clay.FloatingAttachPointType.LeftTop

	if mb != nil && mb.anim_init {
		px = mb.anim_x
		py = mb.anim_w
		elem_attach = mb.toggle_t > 0.5 ? .LeftBottom : .LeftTop
	} else {
		eff := placement
		if eff == .Auto {
			space_below := ctx.window_h - margin - (anc.y1 + gap)
			space_above := (anc.y0 - gap) - margin
			eff = (space_below < est_h && space_above > space_below) ? .Top : .Bottom
		}
		switch eff {
		case .Auto, .Bottom:
			px = anc.x0
			py = anc.y1 + gap
		case .Top:
			elem_attach = .LeftBottom
			px = anc.x0
			py = anc.y0 - gap
		case .Left:
			px = anc.x0 - gap - menu_w
			py = anc.y0
		case .Right:
			px = anc.x1 + gap
			py = anc.y0
		}
		if mb != nil {
			mb.anim_x = px
			mb.anim_w = py
			mb.toggle_t = elem_attach == .LeftBottom ? 1.0 : 0.0
			mb.anim_init = true
			mb.scroll_y = -1
		}
	}

	px = clamp(px, margin, max(ctx.window_w - menu_w - margin, margin))
	if elem_attach == .LeftBottom {
		min_bottom := has_menu_h ? min(margin + est_h, max(ctx.window_h - margin, margin)) : margin
		py = clamp(py, min_bottom, max(ctx.window_h - margin, min_bottom))
	} else {
		py = clamp(py, margin, max(ctx.window_h - est_h - margin, margin))
	}

	hl := mb != nil ? int(math.round(mb.scroll_y)) : -1
	key_activate := false
	for i := 0; i < ctx.input.key_event_count; i += 1 {
		ev := ctx.input.key_events[i]
		if ev.key == sdl3.K_DOWN || ev.key == sdl3.K_UP {
			dir := ev.key == sdl3.K_DOWN ? 1 : -1
			for step := 0; step < len(items); step += 1 {
				cand := hl < 0 ? (dir > 0 ? step : len(items) - 1 - step) : (hl + dir * (step + 1) + len(items) * 2) % len(items)
				if items[cand].kind == .Action && !items[cand].disabled {
					hl = cand
					break
				}
			}
		} else if !ev.repeat && (ev.key == sdl3.K_RETURN || ev.key == sdl3.K_KP_ENTER || ev.key == sdl3.K_SPACE) {
			if hl >= 0 && hl < len(items) && items[hl].kind == .Action && !items[hl].disabled {
				key_activate = true
			}
		}
	}

	shadow_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_shadow   = true,
		shadow_color = p.shadow,
		shadow_soft  = m.shadow_softness,
		shadow_off_y = math.round(6 * m.scale),
	})

	menu_pad := u16(max(math.round(4 * m.scale), 3))
	item_h := math.round(30 * m.scale)
	hpad := u16(max(math.round(10 * m.scale), 6))

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(menu_w), height = clay.SizingFit()},
			padding         = clay.PaddingAll(menu_pad),
			childGap        = u16(max(math.round(2 * m.scale), 1)),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = p.bg_2,
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
		floating = {
			attachTo           = .Root,
			attachment         = {element = elem_attach, parent = .LeftTop},
			offset             = {px, py},
			zIndex             = z_idx,
			pointerCaptureMode = .Capture,
		},
		userData = shadow_extra,
	}) {
		for item, idx in items {
			switch item.kind {
			case .Separator:
				if clay.UI()({
					layout = {
						sizing  = {width = clay.SizingGrow(), height = clay.SizingFit()},
						padding = {top = 3, bottom = 3},
					},
				}) {
					hairline(ctx, 4)
				}
			case .Label:
				if clay.UI()({
					layout = {
						sizing  = {width = clay.SizingGrow(), height = clay.SizingFit()},
						padding = {left = hpad, right = hpad, top = u16(max(math.round(6 * m.scale), 4)), bottom = 2},
					},
				}) {
					clay.TextDynamic(item.label, clay.TextElementConfig{
						textColor = p.text_muted,
						fontSize  = m.font_size_xs,
						wrapMode  = .None,
					})
				}
			case .Action:
				ik, _ := key_from_string("##ddm_item", u32(key) ~ u32(idx + 1))
				isig := signal_from_key(ctx, ik, focusable = false, clickable = !item.disabled)
				ib := get_box(ctx, ik)
				if (.Hovering in isig.flags) && !item.disabled {
					hl = idx
				}
				is_hl := !item.disabled && hl == idx
				ihot := ib != nil ? max(ib.hot_t, is_hl ? f32(1.0) : f32(0.0)) : (is_hl ? f32(1.0) : f32(0.0))

				if !item.disabled && (clicked(isig) || (key_activate && hl == idx)) {
					chosen = idx
					open^ = false
					if mb != nil {
						mb.anim_init = false
						mb.scroll_y = -1
					}
					if top_nav(ctx).kind == .Dropdown { pop_nav(ctx) }
				}

				tc: [4]f32
				ic: [4]f32
				bg: [4]f32
				if item.disabled {
					tc = p.text_muted
					ic = p.text_muted
				} else if item.danger {
					d_txt := p.semantic_outline ? p.danger : p.danger_btn_text
					d_hov := p.semantic_outline ? p.danger_hover : p.danger_btn_hover_text
					tc = color_lerp(d_txt, d_hov, ihot)
					ic = tc
					bg = p.semantic_outline ? color_alpha(p.bg_control_hover, ihot) : color_alpha(p.danger_btn_hover, ihot)
				} else {
					tc = p.text_primary
					ic = color_lerp(p.text_secondary, p.text_primary, ihot)
					bg = color_alpha(p.bg_control_hover, ihot)
				}

				if clay.UI(clay_id(ik))({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(item_h)},
						padding         = {left = hpad, right = hpad},
						childGap        = u16(max(math.round(8 * m.scale), 5)),
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
					backgroundColor = bg,
					cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
				}) {
					if item.icon != 0 {
						icon(ctx, item.icon, m.font_size_md, ic, "")
					}
					clay.TextDynamic(item.label, clay.TextElementConfig{
						textColor = tc,
						fontSize  = m.font_size_md,
						wrapMode  = .None,
					})
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					if len(item.shortcut) > 0 {
						clay.TextDynamic(item.shortcut, clay.TextElementConfig{
							textColor = p.text_muted,
							fontId    = FONT_ID_MONO,
							fontSize  = m.font_size_xs,
							wrapMode  = .None,
						})
					}
					if item.checked {
						icon(ctx, ICON_CHECK, m.font_size_sm, tc, "*")
					}
				}
			}
		}
	}

	if mb != nil && open^ {
		mb.scroll_y = f32(hl)
	}
	return chosen
}

// ============================================================================
// Typography & Display
// ============================================================================

Heading_Level :: enum {
	H1,
	H2,
	H3,
	H4,
}

heading :: proc(ctx: ^Context, text: string, level: Heading_Level = .H2) {
	m := metrics(ctx)
	p := palette(ctx)
	base_sz: f32 = 21
	switch level {
	case .H1: base_sz = 26
	case .H2: base_sz = 21
	case .H3: base_sz = 17
	case .H4: base_sz = 15
	}
	sz := u16(max(math.round(base_sz * m.scale), 12))
	clay.TextDynamic(text, clay.TextElementConfig{
		textColor = p.text_primary,
		fontSize  = sz,
	})
}

Axis :: enum {
	Horizontal,
	Vertical,
}

separator :: proc(ctx: ^Context, axis: Axis = .Horizontal, inset: f32 = 0) {
	m := metrics(ctx)
	p := palette(ctx)
	pad := u16(max(math.round(inset * m.scale), 0))
	if axis == .Horizontal {
		if clay.UI()({
			layout = {
				sizing  = {width = clay.SizingGrow(), height = clay.SizingFixed(1)},
				padding = {left = pad, right = pad},
			},
		}) {
			if clay.UI()({
				layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(1)}},
				backgroundColor = p.hairline,
			}) {}
		}
	} else {
		if clay.UI()({
			layout = {
				sizing  = {width = clay.SizingFixed(1), height = clay.SizingGrow()},
				padding = {top = pad, bottom = pad},
			},
		}) {
			if clay.UI()({
				layout = {sizing = {width = clay.SizingFixed(1), height = clay.SizingGrow()}},
				backgroundColor = p.hairline,
			}) {}
		}
	}
}

badge :: proc(ctx: ^Context, text: string, tone: Tone = .Neutral, icon_rune: rune = 0) {
	m := metrics(ctx)
	p := palette(ctx)
	bg, brd, fg := tone_colors(p, tone)
	px := u16(max(math.round(8 * m.scale), 5))
	py := u16(max(math.round(2 * m.scale), 2))
	rad := m.radius_pill <= 4 ? m.radius_sm : m.radius_pill
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			padding         = {left = px, right = px, top = py, bottom = py},
			childGap        = u16(max(math.round(4 * m.scale), 3)),
			childAlignment  = {x = .Center, y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(rad),
		border          = {color = brd, width = clay.BorderOutside(u16(m.border_width))},
	}) {
		if icon_rune != 0 {
			icon(ctx, icon_rune, m.font_size_xs, fg)
		}
		clay.TextDynamic(text, clay.TextElementConfig{
			textColor = fg,
			fontSize  = m.font_size_xs,
		})
	}
}

kbd :: proc(ctx: ^Context, keys: string) {
	m := metrics(ctx)
	p := palette(ctx)
	px := u16(max(math.round(6 * m.scale), 4))
	py := u16(max(math.round(2 * m.scale), 2))
	if clay.UI()({
		layout = {
			sizing         = {width = clay.SizingFit(), height = clay.SizingFit()},
			padding        = {left = px, right = px, top = py, bottom = py},
			childAlignment = {x = .Center, y = .Center},
		},
		backgroundColor = p.bg_3,
		cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
		border          = {color = p.border_default, width = clay.BorderOutside(u16(m.border_width))},
	}) {
		clay.TextDynamic(keys, clay.TextElementConfig{
			textColor = p.text_primary,
			fontId    = FONT_ID_MONO,
			fontSize  = m.font_size_xs,
		})
	}
}

@(private)
default_tone_icon :: proc(tone: Tone) -> rune {
	switch tone {
	case .Neutral: return ICON_INFO
	case .Info:    return ICON_INFO
	case .Success: return ICON_CIRCLE_CHECK
	case .Warning: return ICON_TRIANGLE_ALERT
	case .Danger:  return ICON_CIRCLE_ALERT
	}
	return ICON_INFO
}

alert :: proc(ctx: ^Context, title: string, description: string = "", tone: Tone = .Neutral, icon_rune: rune = 0) {
	m := metrics(ctx)
	p := palette(ctx)
	bg, brd, fg := tone_colors(p, tone)
	if tone == .Neutral {
		bg = p.bg_1
	}
	r_icon := icon_rune != 0 ? icon_rune : default_tone_icon(tone)
	px := u16(max(math.round(12 * m.scale), 8))
	py := u16(max(math.round(10 * m.scale), 6))
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = {left = px, right = px, top = py, bottom = py},
			childGap        = u16(max(math.round(10 * m.scale), 6)),
			childAlignment  = {y = .Top},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = brd, width = clay.BorderOutside(u16(m.border_width))},
	}) {
		icon(ctx, r_icon, m.font_size_md + 1, fg, "i")
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				childGap        = u16(max(math.round(2 * m.scale), 2)),
				layoutDirection = .TopToBottom,
			},
		}) {
			clay.TextDynamic(title, clay.TextElementConfig{
				textColor = (p.semantic_outline && tone != .Neutral) ? fg : p.text_primary,
				fontSize  = m.font_size_md,
			})
			if len(description) > 0 {
				clay.TextDynamic(description, clay.TextElementConfig{
					textColor = p.text_secondary,
					fontSize  = m.font_size_sm,
				})
			}
		}
	}
}

// ============================================================================
// Navigation & Layout
// ============================================================================

Tabs_Variant :: enum {
	Underline,
	Pill,
}

Tab_Item :: struct {
	label: string,
	icon:  rune,
}

tabs :: proc(ctx: ^Context, id: string, items: []Tab_Item, selected: ^int, variant: Tabs_Variant = .Underline, full_width: bool = false) -> (changed: bool) {
	if len(items) == 0 { return false }
	bar_key, _ := key_from_string(id)
	bar_box := get_box(ctx, bar_key)
	if ctx.inspect_mode { inspect_tag_box(ctx, bar_key, "Tabs") }
	m := metrics(ctx)
	p := palette(ctx)

	sel_idx := clamp(selected^, 0, len(items) - 1)
	tab_key, _ := key_from_string(id, u32(sel_idx + 1))
	tab_box := get_box(ctx, tab_key, false)

	pill_x: f32 = 0
	pill_w: f32 = 0
	if bar_box != nil && rect_width(bar_box.rect) > 1 && tab_box != nil && rect_width(tab_box.rect) > 1 {
		target_x := tab_box.rect.x0 - bar_box.rect.x0
		target_w := rect_width(tab_box.rect)
		if !bar_box.anim_init {
			bar_box.anim_x = target_x
			bar_box.anim_w = target_w
			bar_box.anim_init = true
		} else {
			anim_towards(ctx, &bar_box.anim_x, target_x, 22.0, 0.25)
			anim_towards(ctx, &bar_box.anim_w, target_w, 22.0, 0.25)
		}
		pill_x = bar_box.anim_x
		pill_w = bar_box.anim_w
	}
	has_pill := pill_w > 2
	if !has_pill {
		ctx.is_animating = true
	}

	is_underline := variant == .Underline
	pad := u16(is_underline ? 0 : max(math.round(3 * m.scale), 2))
	pill_rad := min(m.radius_pill, (m.control_h + 2) * 0.5)
	inner_rad := ctx.shape == .Square ? f32(0) : max(pill_rad - f32(pad), 2)

	extra := alloc_extra(ctx, Draw_Extra{
		kind           = .Rect_Decor,
		has_pill       = has_pill,
		pill_underline = is_underline,
		pill_x         = pill_x,
		pill_w         = pill_w,
		pill_color     = is_underline ? p.accent : p.tab_pill_bg,
		pill_border    = is_underline ? [4]f32{} : p.tab_pill_border,
		pill_radii     = is_underline ? [4]f32{1, 1, 1, 1} : [4]f32{inner_rad, inner_rad, inner_rad, inner_rad},
	})

	bar_bg := is_underline ? [4]f32{} : p.bg_input
	bar_brd := clay.BorderElementConfig{
		color = p.border_subtle,
		width = is_underline ? clay.BorderWidth{bottom = u16(m.border_width)} : clay.BorderOutside(u16(m.border_width)),
	}

	if clay.UI(clay_id(bar_key))({
		layout = {
			sizing          = {width = (is_underline || full_width) ? clay.SizingGrow() : clay.SizingFit(), height = clay.SizingFixed(m.control_h + 2)},
			padding         = {left = pad, right = pad, top = pad, bottom = pad},
			childGap        = u16(max(math.round((is_underline ? 4 : 2) * m.scale), 2)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bar_bg,
		cornerRadius    = is_underline ? clay.CornerRadius{} : clay.CornerRadiusAll(pill_rad),
		border          = bar_brd,
		userData        = extra,
	}) {
		for item, idx in items {
			tk, _ := key_from_string(id, u32(idx + 1))
			sig := signal_from_key(ctx, tk)
			tb := get_box(ctx, tk)
			is_sel := idx == selected^

			if clicked(sig) && !is_sel {
				selected^ = idx
				changed = true
			}
			if ctx.focused_key == tk {
				for i := 0; i < ctx.input.key_event_count; i += 1 {
					ev := ctx.input.key_events[i]
					if ev.key == sdl3.K_LEFT {
						next := (idx - 1 + len(items)) % len(items)
						nk, _ := key_from_string(id, u32(next + 1))
						ctx.focused_key = nk
						selected^ = next
						changed = true
						break
					} else if ev.key == sdl3.K_RIGHT {
						next := (idx + 1) % len(items)
						nk, _ := key_from_string(id, u32(next + 1))
						ctx.focused_key = nk
						selected^ = next
						changed = true
						break
					}
				}
			}

			hot_t := tb != nil ? tb.hot_t : 0
			foc_t := tb != nil ? tb.focus_t : 0
			tc := is_sel ? p.text_primary : color_lerp(p.text_muted, p.text_primary, hot_t)

			tab_extra := foc_t > 0.05 ? alloc_extra(ctx, Draw_Extra{
				kind        = .Rect_Decor,
				has_focus   = true,
				focus_color = color_alpha(p.focus_ring, foc_t),
				focus_thick = m.focus_ring,
			}) : nil

			item_pad := u16(max(math.round(12 * m.scale), 8))
			fallback_bg := (is_sel && !has_pill && !is_underline) ? p.tab_pill_bg : [4]f32{}
			fallback_brd := clay.BorderElementConfig{}
			if is_sel && !has_pill {
				fallback_brd = is_underline \
					? clay.BorderElementConfig{color = p.accent, width = {bottom = u16(max(math.round(2 * m.scale), 2))}} \
					: clay.BorderElementConfig{color = p.tab_pill_border, width = clay.BorderOutside(u16(m.border_width))}
			}
			if clay.UI(clay_id(tk))({
				layout = {
					sizing          = {width = full_width ? clay.SizingGrow() : clay.SizingFit(), height = clay.SizingGrow()},
					padding         = {left = item_pad, right = item_pad},
					childGap        = u16(max(math.round(6 * m.scale), 4)),
					childAlignment  = {x = .Center, y = .Center},
					layoutDirection = .LeftToRight,
				},
				backgroundColor = fallback_bg,
				cornerRadius    = clay.CornerRadiusAll(is_underline ? m.radius_sm : inner_rad),
				border          = fallback_brd,
				userData        = tab_extra,
			}) {
				if item.icon != 0 {
					icon(ctx, item.icon, m.font_size_sm, tc)
				}
				clay.TextDynamic(item.label, clay.TextElementConfig{
					textColor = tc,
					fontSize  = m.font_size_md,
				})
			}
		}
	}
	return changed
}

Choice_Card_Item :: struct {
	label:     string,
	subtitle:  string,
	icon_rune: rune,
	disabled:  bool,
}

Choice_Cards_Style :: enum {
	Cards,     // Individual bordered cards with gaps
	Segmented, // Unified recessed track with sliding active highlight
}

@(private)
_choice_cards_next_enabled :: proc(items: []Choice_Card_Item, start_idx: int, step: int, wrap: bool) -> int {
	n := len(items)
	if n == 0 { return -1 }
	idx := start_idx + step
	if wrap {
		for _ in 0 ..< n {
			w := ((idx % n) + n) % n
			if !items[w].disabled { return w }
			idx += step
		}
		return -1
	}
	for idx >= 0 && idx < n {
		if !items[idx].disabled { return idx }
		idx += step
	}
	return -1
}

choice_cards :: proc(
	ctx: ^Context,
	id: string,
	items: []Choice_Card_Item,
	selected: ^int,
	columns: int = 3,
	compact: bool = false,
	style: Choice_Cards_Style = .Cards,
) -> (changed: bool) {
	if len(items) == 0 { return false }
	key, _ := key_from_string(id)
	bar_box := get_box(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Choice Cards") }
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	is_seg := style == .Segmented
	cols := max(columns, 1)
	rows := (len(items) + cols - 1) / cols
	pad := u16(max(math.round(3 * m.scale), 2))
	gap := is_seg ? u16(max(math.round(2 * m.scale), 1)) : u16(max(math.round((compact ? 6 : 8) * m.scale), 4))
	pad_x := math.round((compact ? (is_seg ? 8 : 10) : 12) * m.scale)
	pad_y := compact ? f32(0) : max(math.round((is_seg ? 6 : 8) * m.scale), 4.0)
	has_any_sub := false
	if !compact {
		for it in items {
			if len(it.subtitle) > 0 {
				has_any_sub = true
				break
			}
		}
	}
	card_h := is_seg \
		? (compact ? max(m.control_h + 2 - f32(pad) * 2, math.round(24 * m.scale)) : (has_any_sub ? math.round(50 * m.scale) : max(m.control_h, math.round(34 * m.scale)))) \
		: (compact ? m.control_h : (has_any_sub ? math.round(54 * m.scale) : max(m.control_h + math.round(6 * m.scale), math.round(40 * m.scale))))
	outer_rad := min(m.radius_md, (m.control_h + 2) * 0.5)
	inner_rad := ctx.shape == .Square ? f32(0) : max(outer_rad - f32(pad), 2)
	card_rad := min(m.radius_md, card_h * 0.5)
	bw := u16(max(math.round(m.border_width), 1))
	icon_gap := max(math.round(6 * m.scale), 4.0)
	icon_sz := compact ? m.font_size_sm : m.font_size_md

	pill_x: f32 = 0
	pill_y: f32 = 0
	pill_w: f32 = 0
	pill_h: f32 = 0
	has_pill := false
	var_bar_extra: ^Draw_Extra = nil
	if is_seg {
		sel_idx := clamp(selected^, 0, len(items) - 1)
		sel_ck, _ := key_from_string("##cc_item", u32(key) * 67 + u32(sel_idx))
		sel_box := get_box(ctx, sel_ck, false)
		if bar_box != nil && rect_width(bar_box.rect) > 1 && sel_box != nil && rect_width(sel_box.rect) > 1 {
			target_x := sel_box.rect.x0 - bar_box.rect.x0
			target_y := sel_box.rect.y0 - bar_box.rect.y0
			target_w := rect_width(sel_box.rect)
			target_h := rect_height(sel_box.rect)
			if !bar_box.anim_init {
				bar_box.anim_x = target_x
				bar_box.anim_y = target_y
				bar_box.anim_w = target_w
				bar_box.anim_h = target_h
				bar_box.anim_init = true
			} else {
				anim_towards(ctx, &bar_box.anim_x, target_x, 22.0, 0.25)
				anim_towards(ctx, &bar_box.anim_y, target_y, 22.0, 0.25)
				anim_towards(ctx, &bar_box.anim_w, target_w, 22.0, 0.25)
				anim_towards(ctx, &bar_box.anim_h, target_h, 22.0, 0.25)
			}
			pill_x = bar_box.anim_x
			pill_y = bar_box.anim_y
			pill_w = bar_box.anim_w
			pill_h = bar_box.anim_h
		}
		has_pill = pill_w > 2 && pill_h > 2
		if !has_pill {
			ctx.is_animating = true
		}
		var_bar_extra = alloc_extra(ctx, Draw_Extra{
			kind        = .Rect_Decor,
			has_pill    = has_pill,
			pill_x      = pill_x,
			pill_y      = pill_y,
			pill_w      = pill_w,
			pill_h      = pill_h,
			pill_color  = p.tab_pill_bg,
			pill_border = p.tab_pill_border,
			pill_radii  = {inner_rad, inner_rad, inner_rad, inner_rad},
		})
	} else if bar_box != nil {
		bar_box.anim_init = false
	}

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = is_seg ? clay.Padding{left = pad, right = pad, top = pad, bottom = pad} : clay.Padding{},
			childGap        = gap,
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_seg ? p.bg_input : [4]f32{},
		cornerRadius    = is_seg ? clay.CornerRadiusAll(outer_rad) : clay.CornerRadius{},
		border          = is_seg ? clay.BorderElementConfig{color = p.border_subtle, width = clay.BorderOutside(bw)} : clay.BorderElementConfig{},
		userData        = var_bar_extra,
	}) {
		cc_nav_handled := false
		for r := 0; r < rows; r += 1 {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childGap        = gap,
					layoutDirection = .LeftToRight,
				},
			}) {
				for c := 0; c < cols; c += 1 {
					idx := r * cols + c
					if idx >= len(items) {
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(card_h)}}}) {}
						continue
					}

					item := items[idx]
					ck, _ := key_from_string("##cc_item", u32(key) * 67 + u32(idx))
					item_disabled := disabled || item.disabled
					sig := signal_from_key(ctx, ck, focusable = !item_disabled, clickable = !item_disabled)
					cb := get_box(ctx, ck)
					is_sel := idx == selected^

					if !item_disabled && (clicked(sig) || (.Keyboard_Pressed in sig.flags)) {
						if !is_sel {
							selected^ = idx
							changed = true
						}
					}

					if !item_disabled && !cc_nav_handled && ctx.focused_key == ck {
						for i := 0; i < ctx.input.key_event_count; i += 1 {
							ev := ctx.input.key_events[i]
							target := -1
							if ev.key == sdl3.K_LEFT {
								target = _choice_cards_next_enabled(items, idx, -1, true)
							} else if ev.key == sdl3.K_RIGHT {
								target = _choice_cards_next_enabled(items, idx, 1, true)
							} else if ev.key == sdl3.K_UP {
								target = _choice_cards_next_enabled(items, idx, -cols, false)
							} else if ev.key == sdl3.K_DOWN {
								target = _choice_cards_next_enabled(items, idx, cols, false)
							}
							if target >= 0 && target != idx {
								nk, _ := key_from_string("##cc_item", u32(key) * 67 + u32(target))
								ctx.focused_key = nk
								cc_nav_handled = true
								break
							}
						}
					}

					hot_t := (!item_disabled && cb != nil) ? cb.hot_t : 0
					act_t := (!item_disabled && cb != nil) ? cb.active_t : 0
					foc_t := (!item_disabled && cb != nil) ? cb.focus_t : 0

					bg: [4]f32 = {}
					brd := clay.BorderElementConfig{}
					text_col: [4]f32
					sub_col: [4]f32
					icon_col: [4]f32
					extra: ^Draw_Extra = nil

					if is_seg {
						if is_sel && !has_pill {
							bg = p.tab_pill_bg
							brd = {color = p.tab_pill_border, width = clay.BorderOutside(bw)}
						} else if !is_sel && !item_disabled {
							if act_t > 0.01 {
								bg = color_alpha(p.bg_control_active, act_t * 0.65)
							} else if hot_t > 0.01 {
								bg = color_alpha(p.bg_3, hot_t * 0.5)
							}
						}
						text_col = is_sel ? p.text_primary : color_lerp(p.text_muted, p.text_primary, hot_t)
						sub_col = is_sel ? p.text_secondary : p.text_muted
						icon_col = is_sel ? p.text_primary : color_lerp(p.text_muted, p.text_primary, hot_t)
						if item_disabled {
							text_col = color_alpha(p.text_muted, 0.55)
							sub_col = color_alpha(p.text_muted, 0.45)
							icon_col = color_alpha(p.text_muted, 0.55)
						}
						extra = (foc_t > 0.05 && !item_disabled) ? alloc_extra(ctx, Draw_Extra{
							kind        = .Rect_Decor,
							has_focus   = true,
							focus_color = color_alpha(p.focus_ring, foc_t),
							focus_thick = m.focus_ring,
						}) : nil
					} else {
						bg_base := is_sel ? p.secondary_btn_hover : p.secondary_btn_bg
						bg = color_lerp(bg_base, p.secondary_btn_hover, hot_t)
						bg = color_lerp(bg, p.secondary_btn_active, act_t)
						border_col := is_sel ? p.border_hover : color_lerp(p.secondary_btn_border, p.border_hover, hot_t)
						text_col = p.text_primary
						sub_col = is_sel ? p.text_secondary : p.text_muted
						icon_col = is_sel ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, hot_t)
						if item_disabled {
							bg = color_alpha(p.bg_3, 0.45)
							border_col = color_alpha(p.border_subtle, 0.45)
							text_col = p.text_muted
							sub_col = p.text_muted
							icon_col = p.text_muted
						}
						brd = {color = border_col, width = clay.BorderOutside(bw)}
						top_c := bg
						bot_c := bg
						has_grad := !item_disabled && act_t > 0.01
						if has_grad {
							top_c = color_lerp(top_c, {0, 0, 0, bg.a}, act_t * 0.16)
							bot_c = color_lerp(bot_c, {1, 1, 1, bg.a}, act_t * 0.04)
						}
						extra = alloc_extra(ctx, Draw_Extra{
							kind         = .Rect_Decor,
							has_gradient = has_grad,
							top_color    = top_c,
							bot_color    = bot_c,
							has_focus    = foc_t > 0.05 && !item_disabled,
							focus_color  = color_alpha(p.focus_ring, foc_t),
							focus_thick  = m.focus_ring,
						})
					}

					has_icon := item.icon_rune != 0 && ctx.font != nil && font_atlas_has_glyph(ctx.font, item.icon_rune, FONT_ID_ICON)
					avail_w: f32 = (cb != nil && rect_width(cb.rect) > 1) ? max(rect_width(cb.rect) - pad_x * 2, 16) : 0
					lbl_avail_w := avail_w > 0 ? max(avail_w - (has_icon ? (f32(icon_sz) + icon_gap) : 0), 12) : 0
					disp_lbl := lbl_avail_w > 0 ? truncate_text_ellipsis(ctx, item.label, lbl_avail_w, m.font_size_md) : item.label
					overflowed := lbl_avail_w > 0 && disp_lbl != item.label

					show_sub := !compact && len(item.subtitle) > 0
					disp_sub := item.subtitle
					if show_sub && avail_w > 0 {
						disp_sub = truncate_text_ellipsis(ctx, item.subtitle, avail_w, m.font_size_xs)
						if disp_sub != item.subtitle { overflowed = true }
					}

					if clay.UI(clay_id(ck))({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(card_h)},
							padding         = {left = u16(pad_x), right = u16(pad_x), top = u16(pad_y), bottom = u16(pad_y)},
							childGap        = u16(max(math.round(2 * m.scale), 1)),
							childAlignment  = {x = .Center, y = .Center},
							layoutDirection = .TopToBottom,
						},
						backgroundColor = bg,
						cornerRadius    = clay.CornerRadiusAll(is_seg ? inner_rad : card_rad),
						border          = brd,
						userData        = extra,
					}) {
						if has_icon {
							if clay.UI()({
								layout = {
									sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
									childGap        = u16(icon_gap),
									childAlignment  = {x = .Center, y = .Center},
									layoutDirection = .LeftToRight,
								},
							}) {
								icon(ctx, item.icon_rune, icon_sz, icon_col)
								clay.TextDynamic(disp_lbl, clay.TextElementConfig{
									textColor = text_col,
									fontSize  = m.font_size_md,
									wrapMode  = .None,
								})
							}
						} else {
							clay.TextDynamic(disp_lbl, clay.TextElementConfig{
								textColor = text_col,
								fontSize  = m.font_size_md,
								wrapMode  = .None,
							})
						}
						if show_sub {
							clay.TextDynamic(disp_sub, clay.TextElementConfig{
								textColor = sub_col,
								fontSize  = m.font_size_xs,
								wrapMode  = .None,
							})
						}
					}

					if overflowed {
						tip := show_sub ? frame_fmt(ctx, "%s — %s", item.label, item.subtitle) : item.label
						tooltip(ctx, ck, tip)
					}
				}
			}
		}
	}
	return changed
}

sidebar_nav_item :: proc(ctx: ^Context, id_label: string, icon_rune: rune, active: bool, count: int = -1) -> Signal {
	key, display := key_from_string(id_label)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Sidebar Nav") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	flush := is_flush(ctx)
	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0
	bg := active ? p.selection_bg : color_alpha(p.bg_control_hover, hot_t)
	tc := active ? p.selection_fg : color_lerp(p.text_secondary, p.text_primary, hot_t)
	ic := active ? p.selection_fg : color_lerp(p.text_muted, p.text_primary, hot_t)
	if flush {
		bg = active ? color_lerp(p.bg_0, p.bg_3, 0.92) : color_alpha(p.bg_2, hot_t * 0.65)
		tc = active ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, hot_t)
		ic = active ? p.text_primary : color_lerp(p.text_muted, p.text_primary, hot_t)
	}

	extra := foc_t > 0.05 && !disabled ? alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = true,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	}) : nil

	hpad := u16(max(math.round((flush ? 12 : 10) * m.scale), 6))
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(34 * m.scale))},
			padding         = {left = hpad, right = hpad},
			childGap        = u16(max(math.round(8 * m.scale), 5)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(flush ? 0 : m.radius_md),
		userData        = extra,
	}) {
		if icon_rune != 0 {
			icon(ctx, icon_rune, m.font_size_md, ic)
		}
		clay.TextDynamic(display, clay.TextElementConfig{
			textColor = tc,
			fontSize  = m.font_size_md,
		})
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		if count >= 0 {
			clay.TextDynamic(frame_fmt(ctx, "%d", count), clay.TextElementConfig{
				textColor = active ? p.selection_badge : p.text_muted,
				fontId    = FONT_ID_MONO,
				fontSize  = m.font_size_xs,
			})
		}
	}
	return sig
}

Split_State :: struct {
	ratio:     f32,
	min_ratio: f32,
	max_ratio: f32,
}

@(private)
_elem_end :: proc() {
	clay._CloseElement()
}

@(private)
_split_clamp :: proc(state: ^Split_State) -> f32 {
	if state.min_ratio <= 0 { state.min_ratio = 0.15 }
	if state.max_ratio <= state.min_ratio { state.max_ratio = 0.85 }
	if state.ratio <= 0 { state.ratio = 0.50 }
	state.ratio = clamp(state.ratio, state.min_ratio, state.max_ratio)
	return state.ratio
}

@(deferred_none = _elem_end)
split_pane :: proc(ctx: ^Context, id: string, state: ^Split_State, axis: Axis = .Horizontal) -> bool {
	key, _ := key_from_string(id)
	_ = get_box(ctx, key)
	_ = _split_clamp(state)
	m := metrics(ctx)
	p := palette(ctx)
	clay._OpenElementWithId(clay_id(key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			layoutDirection = axis == .Horizontal ? .LeftToRight : .TopToBottom,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_1,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_md),
		border          = {color = p.border_subtle, width = clay.BorderOutside(u16(m.border_width))},
	})
	return true
}

@(deferred_none = _elem_end)
split_first :: proc(ctx: ^Context, state: ^Split_State, axis: Axis = .Horizontal) -> bool {
	r := _split_clamp(state)
	sizing := clay.Sizing{width = clay.SizingGrow(), height = clay.SizingPercent(r)}
	if axis == .Horizontal {
		sizing = clay.Sizing{width = clay.SizingPercent(r), height = clay.SizingGrow()}
	}
	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = sizing,
			layoutDirection = .TopToBottom,
		},
	})
	return true
}

split_divider :: proc(ctx: ^Context, id: string, state: ^Split_State, axis: Axis = .Horizontal) -> Signal {
	pane_key, _ := key_from_string(id)
	div_key, _ := key_from_string("##split_div", u32(pane_key))
	sig := signal_from_key(ctx, div_key)
	b := get_box(ctx, div_key)
	pb := get_box(ctx, pane_key, false)
	m := metrics(ctx)
	p := palette(ctx)
	_ = _split_clamp(state)

	if hovering(sig) || dragging(sig) {
		ctx.want_hand = false
		if axis == .Horizontal {
			ctx.want_resize_ew = true
		} else {
			ctx.want_resize_ns = true
		}
	}

	if dragging(sig) && pb != nil {
		if axis == .Horizontal && rect_width(pb.rect) > 10 {
			nr := (ctx.input.pointer_pos.x - pb.rect.x0) / rect_width(pb.rect)
			state.ratio = clamp(nr, state.min_ratio, state.max_ratio)
			sig.flags += {.Commit}
		} else if axis == .Vertical && rect_height(pb.rect) > 10 {
			nr := (ctx.input.pointer_pos.y - pb.rect.y0) / rect_height(pb.rect)
			state.ratio = clamp(nr, state.min_ratio, state.max_ratio)
			sig.flags += {.Commit}
		}
	}

	if ctx.focused_key == div_key {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			step: f32 = (.LSHIFT in ev.mod || .RSHIFT in ev.mod) ? 0.08 : 0.02
			if (axis == .Horizontal && ev.key == sdl3.K_LEFT) || (axis == .Vertical && ev.key == sdl3.K_UP) {
				state.ratio = clamp(state.ratio - step, state.min_ratio, state.max_ratio)
				sig.flags += {.Commit}
			} else if (axis == .Horizontal && ev.key == sdl3.K_RIGHT) || (axis == .Vertical && ev.key == sdl3.K_DOWN) {
				state.ratio = clamp(state.ratio + step, state.min_ratio, state.max_ratio)
				sig.flags += {.Commit}
			}
		}
	}

	hot_t := b != nil ? max(b.hot_t, b.active_t) : 0
	line_col := color_lerp(p.hairline, p.accent, hot_t)
	hit_thick := math.round(8 * m.scale)

	if axis == .Horizontal {
		if clay.UI(clay_id(div_key))({
			layout = {
				sizing         = {width = clay.SizingFixed(hit_thick), height = clay.SizingGrow()},
				childAlignment = {x = .Center, y = .Center},
			},
		}) {
			if clay.UI()({
				layout = {sizing = {width = clay.SizingFixed(1 + hot_t), height = clay.SizingGrow()}},
				backgroundColor = line_col,
			}) {}
		}
	} else {
		if clay.UI(clay_id(div_key))({
			layout = {
				sizing         = {width = clay.SizingGrow(), height = clay.SizingFixed(hit_thick)},
				childAlignment = {x = .Center, y = .Center},
			},
		}) {
			if clay.UI()({
				layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(1 + hot_t)}},
				backgroundColor = line_col,
			}) {}
		}
	}
	return sig
}

@(deferred_none = _elem_end)
split_second :: proc(ctx: ^Context) -> bool {
	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			layoutDirection = .TopToBottom,
		},
	})
	return true
}

@(private)
_close_if_open :: proc(opened: bool) {
	if opened {
		clay._CloseElement()
	}
}

@(deferred_out = _close_if_open)
accordion :: proc(ctx: ^Context, id_title: string, open: ^bool) -> bool {
	key, title := key_from_string(id_title)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Accordion") }
	if clicked(sig) {
		open^ = !open^
	}

	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0
	foc_w := foc_t > 0.05 ? u16(max(math.round(m.focus_ring), 1)) : 0
	foc_c := foc_t > 0.05 ? color_alpha(p.focus_ring, foc_t) : [4]f32{}

	hpad := u16(max(math.round(12 * m.scale), 8))
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(40 * m.scale))},
			padding         = {left = hpad, right = hpad},
			childGap        = u16(m.gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = color_alpha(p.bg_control_hover, hot_t * 0.65),
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_sm),
		border          = {color = foc_c, width = clay.BorderOutside(foc_w)},
	}) {
		clay.TextDynamic(title, clay.TextElementConfig{
			textColor = p.text_primary,
			fontSize  = m.font_size_md,
		})
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		icon(ctx, open^ ? ICON_CHEVRON_UP : ICON_CHEVRON_DOWN, m.font_size_md, color_lerp(p.text_muted, p.text_primary, hot_t))
	}

	if !open^ {
		return false
	}

	hairline(ctx, 12)
	bpad := u16(max(math.round(10 * m.scale), 6))
	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = {left = hpad, right = hpad, top = bpad, bottom = bpad},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			layoutDirection = .TopToBottom,
		},
	})
	return true
}

// ============================================================================
// Actions & Inputs
// ============================================================================

icon_button :: proc(ctx: ^Context, id: string, icon_rune: rune, variant: Button_Variant = .Secondary, size: f32 = 0, fallback: string = "") -> Signal {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Icon Button") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	hot_t := b != nil ? b.hot_t : 0
	act_t := b != nil ? b.active_t : 0
	foc_t := b != nil ? b.focus_t : 0

	in_grp, grp_first, grp_last, grp_rad := _button_group_slot(ctx)

	bg_base, bg_hover, bg_act, text_col, border_col: [4]f32
	switch variant {
	case .Primary:
		bg_base    = p.primary_btn_bg
		bg_hover   = p.primary_btn_hover
		bg_act     = p.primary_btn_active
		text_col   = p.primary_btn_fg
		border_col = p.primary_btn_border
	case .Secondary, .Icon_Label:
		if in_grp {
			bg_base    = color_alpha(p.bg_3, 0.0)
			bg_hover   = p.bg_3
			bg_act     = p.bg_control_active
			text_col   = p.text_primary
			border_col = {}
		} else {
			bg_base    = p.secondary_btn_bg
			bg_hover   = p.secondary_btn_hover
			bg_act     = p.secondary_btn_active
			text_col   = p.text_primary
			border_col = color_lerp(p.secondary_btn_border, p.border_hover, hot_t)
		}
	case .Ghost:
		bg_base    = color_alpha(p.bg_3, 0.0)
		bg_hover   = p.bg_3
		bg_act     = p.bg_control_active
		text_col   = color_lerp(p.text_secondary, p.text_primary, hot_t)
		border_col = {}
	case .Destructive:
		if p.semantic_outline {
			bg_base    = p.secondary_btn_bg
			bg_hover   = p.secondary_btn_hover
			bg_act     = p.secondary_btn_active
			text_col   = color_lerp(p.danger, p.danger_hover, hot_t)
			border_col = color_lerp(color_lerp(p.border_default, p.danger, p.is_dark ? 0.65 : 0.68), p.danger_hover, hot_t)
		} else {
			bg_base    = p.danger_btn_bg
			bg_hover   = p.danger_btn_hover
			bg_act     = p.danger_btn_active
			text_col   = color_lerp(p.danger_btn_text, p.danger_btn_hover_text, hot_t)
			border_col = p.danger_btn_border
		}
	}

	bg := color_lerp(bg_base, bg_hover, hot_t)
	bg = color_lerp(bg, bg_act, act_t)
	if disabled {
		bg = (in_grp || variant == .Ghost) ? {} : color_alpha(p.bg_3, 0.45)
		text_col = color_alpha(p.text_muted, 0.40)
		border_col = color_alpha(p.border_subtle, 0.45)
	}

	extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = !in_grp && foc_t > 0.05 && !disabled,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	})

	sz := size > 0 ? math.round(size * m.scale) : m.control_h
	bw := in_grp ? u16(0) : u16(border_col.a > 0.001 ? math.round(m.border_width) : 0)
	icon_sz := u16(max(math.round(f32(m.font_size_md) * (sz / max(m.control_h, 1))), 11))
	btn_rad := m.radius_pill > 900 ? sz * 0.5 : m.radius_md
	inner_grp_rad := max(grp_rad - math.round(m.border_width), 0)
	corner_r := in_grp ? clay.CornerRadius{
		topLeft     = grp_first ? inner_grp_rad : 0,
		bottomLeft  = grp_first ? inner_grp_rad : 0,
		topRight    = grp_last ? inner_grp_rad : 0,
		bottomRight = grp_last ? inner_grp_rad : 0,
	} : clay.CornerRadiusAll(btn_rad)

	if clay.UI(clay_id(key))({
		layout = {
			sizing         = {width = clay.SizingFixed(sz), height = in_grp ? clay.SizingGrow() : clay.SizingFixed(sz)},
			childAlignment = {x = .Center, y = .Center},
		},
		backgroundColor = bg,
		cornerRadius    = corner_r,
		border          = {color = border_col, width = clay.BorderOutside(bw)},
		userData        = extra,
	}) {
		ic := (variant == .Primary || disabled) ? text_col : color_lerp(p.text_secondary, text_col, hot_t)
		icon(ctx, icon_rune, icon_sz, ic, fallback)
	}
	return sig
}

copy_button :: proc(ctx: ^Context, id_label: string, text_to_copy: string, variant: Button_Variant = .Secondary) -> Signal {
	_, display := key_from_string(id_label)
	key_id := frame_fmt(ctx, "###copy_%s", id_label)
	key, _ := key_from_string(key_id)
	b := get_box(ctx, key)
	copied := b != nil && ctx.now_s < b.timer_until
	if copied {
		ctx.is_animating = true
	}

	eff_label := display
	eff_icon := ICON_COPY
	if copied {
		eff_icon = ICON_CHECK
		if len(display) > 0 {
			eff_label = "Copied"
		}
	}

	full_label := frame_fmt(ctx, "%s%s", eff_label, key_id)
	sig: Signal
	if len(display) == 0 {
		sig = icon_button(ctx, key_id, eff_icon, variant, 0, copied ? "ok" : "cp")
	} else {
		sig = button(ctx, full_label, variant, eff_icon, copied ? "ok" : "cp")
	}

	if clicked(sig) && len(text_to_copy) > 0 {
		cstr := strings.clone_to_cstring(text_to_copy, context.temp_allocator)
		_ = sdl3.SetClipboardText(cstr)
		if b != nil {
			b.timer_until = ctx.now_s + 1.5
		}
		sig.flags += {.Commit}
	}
	return sig
}

Pin_Scope :: enum {
	Window, // Pins the entire OS window always-on-top
	Popup,  // Detaches and pins only the current popup/widget on top of all windows
}

pin_button :: proc(
	ctx: ^Context,
	id_label: string,
	pinned: ^bool = nil,
	scope: Pin_Scope = .Window,
	size: f32 = 0,
	window: ^sdl3.Window = nil,
	tip_off: string = "",
	tip_on: string = "",
) -> (changed: bool) {
	_, display := key_from_string(id_label)
	target_win := window != nil ? window : ctx.window
	is_pinned := false
	if pinned != nil {
		is_pinned = pinned^
	} else if scope == .Window && target_win != nil {
		is_pinned = (.ALWAYS_ON_TOP in sdl3.GetWindowFlags(target_win))
	}

	eff_icon := is_pinned ? ICON_PIN : ICON_PIN_OFF
	variant := is_pinned ? Button_Variant.Primary : Button_Variant.Secondary
	sig: Signal
	if len(display) == 0 {
		sig = icon_button(ctx, id_label, eff_icon, variant, size, "T")
	} else {
		sig = button(ctx, id_label, variant, eff_icon, "T")
	}
	if ctx.inspect_mode {
		inspect_tag_box(ctx, sig.key, "Pin Button")
	}

	def_off := scope == .Popup ? "Pin popup on top of all windows" : "Pin window always on top"
	def_on := scope == .Popup ? "Popup pinned on top (click to unpin)" : "Window pinned on top (click to unpin)"
	tip := is_pinned ? (len(tip_on) > 0 ? tip_on : def_on) : (len(tip_off) > 0 ? tip_off : def_off)
	if hovering(sig) && len(tip) > 0 {
		tooltip(ctx, sig.key, tip)
	}

	if clicked(sig) {
		next_pinned := !is_pinned
		if pinned != nil {
			pinned^ = next_pinned
		}
		if scope == .Window && target_win != nil {
			_ = sdl3.SetWindowAlwaysOnTop(target_win, next_pinned)
		}
		return true
	}
	return false
}

hold_button :: proc(
	ctx: ^Context,
	id_label: string,
	duration_s: f32 = 1.2,
	variant: Button_Variant = .Destructive,
	icon_rune: rune = 0,
	icon_fallback: string = "",
) -> (triggered: bool) {
	key, display := key_from_string(id_label)
	sig := signal_from_key(ctx, key)
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	dur := duration_s > 0 ? duration_s : 1.2
	held := !disabled && (.Left_Dragging in sig.flags) && (.Mouse_Over in sig.flags)

	progress: f32 = 0
	if b != nil {
		if held && !b.anim_init {
			b.anim_x = min(b.anim_x + ctx.dt / dur, 1.0)
			ctx.is_animating = true
			if b.anim_x >= 1.0 {
				b.anim_x = 1.0
				b.anim_init = true
				triggered = true
			}
		} else {
			if !held {
				b.anim_init = false
			}
			anim_towards(ctx, &b.anim_x, 0.0, 12.0, 0.002)
		}
		progress = b.anim_x
	}

	hot_t := b != nil ? b.hot_t : 0
	act_t := b != nil ? b.active_t : 0
	foc_t := b != nil ? b.focus_t : 0

	in_grp, grp_first, grp_last, grp_rad := _button_group_slot(ctx)

	bg_base, bg_hover, bg_act, text_col, border_col, fill_col: [4]f32
	switch variant {
	case .Primary:
		bg_base    = p.primary_btn_bg
		bg_hover   = p.primary_btn_hover
		bg_act     = p.primary_btn_active
		text_col   = p.primary_btn_fg
		border_col = p.primary_btn_border
		fill_col   = color_alpha(p.primary_btn_fg, 0.22)
	case .Secondary, .Icon_Label:
		bg_base    = in_grp ? color_alpha(p.bg_3, 0.0) : p.secondary_btn_bg
		bg_hover   = in_grp ? p.bg_3 : p.secondary_btn_hover
		bg_act     = in_grp ? p.bg_control_active : p.secondary_btn_active
		text_col   = p.text_primary
		border_col = in_grp ? [4]f32{} : color_lerp(p.secondary_btn_border, p.border_hover, hot_t)
		fill_col   = color_alpha(p.accent, p.is_dark ? 0.22 : 0.18)
	case .Ghost:
		bg_base    = color_alpha(p.bg_3, 0.0)
		bg_hover   = p.bg_3
		bg_act     = p.bg_control_active
		text_col   = in_grp ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, hot_t)
		border_col = {}
		fill_col   = color_alpha(p.accent, p.is_dark ? 0.22 : 0.18)
	case .Destructive:
		if p.semantic_outline {
			bg_base    = p.secondary_btn_bg
			bg_hover   = p.secondary_btn_hover
			bg_act     = p.secondary_btn_active
			text_col   = color_lerp(p.danger, p.danger_hover, hot_t)
			border_col = color_lerp(color_lerp(p.border_default, p.danger, p.is_dark ? 0.65 : 0.68), p.danger_hover, hot_t)
			fill_col   = color_alpha(p.danger, p.is_dark ? 0.28 : 0.22)
		} else {
			bg_base    = p.danger_btn_bg
			bg_hover   = p.danger_btn_hover
			bg_act     = p.danger_btn_active
			text_col   = color_lerp(p.danger_btn_text, p.danger_btn_hover_text, hot_t)
			border_col = p.danger_btn_border
			fill_col   = color_alpha(p.danger, p.is_dark ? 0.38 : 0.30)
		}
	}

	bg := color_lerp(bg_base, bg_hover, hot_t)
	bg = color_lerp(bg, bg_act, act_t * 0.5)
	if disabled {
		bg = (in_grp || variant == .Ghost) ? {} : color_alpha(p.bg_3, 0.45)
		text_col = color_alpha(p.text_muted, 0.40)
		border_col = color_alpha(p.border_subtle, 0.45)
	}

	extra := alloc_extra(ctx, Draw_Extra{
		kind          = .Rect_Decor,
		has_hold_fill = progress > 0.001,
		t0            = progress,
		color_a       = fill_col,
		has_focus     = !in_grp && foc_t > 0.05 && !disabled,
		focus_color   = color_alpha(p.focus_ring, foc_t),
		focus_thick   = m.focus_ring,
	})

	bw := in_grp ? u16(0) : u16(border_col.a > 0.001 ? math.round(m.border_width) : 0)
	pill_extra := (m.radius_pill > 900 && len(display) > 0) ? math.round(4 * m.scale) : 0
	h_pad := u16(len(display) == 0 ? math.round(10 * m.scale) : math.round(m.pad_x + pill_extra))
	inner_pad := u16(len(display) == 0 ? math.round(10 * m.scale) : math.round(m.pad_x))
	btn_rad := m.radius_pill > 900 ? m.control_h * 0.5 : m.radius_md
	inner_grp_rad := max(grp_rad - math.round(m.border_width), 0)
	corner_r := in_grp ? clay.CornerRadius{
		topLeft     = grp_first ? inner_grp_rad : 0,
		bottomLeft  = grp_first ? inner_grp_rad : 0,
		topRight    = grp_last ? inner_grp_rad : 0,
		bottomRight = grp_last ? inner_grp_rad : 0,
	} : clay.CornerRadiusAll(btn_rad)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = in_grp ? clay.SizingGrow() : clay.SizingFixed(m.control_h)},
			padding         = {left = in_grp ? inner_pad : h_pad, right = in_grp ? inner_pad : h_pad, top = 0, bottom = 0},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {x = .Center, y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = corner_r,
		border          = {color = border_col, width = clay.BorderOutside(bw)},
		userData        = extra,
	}) {
		if icon_rune != 0 || len(icon_fallback) > 0 {
			ic := (variant == .Primary || variant == .Destructive || disabled) ? text_col : color_lerp(p.text_secondary, text_col, hot_t)
			icon(ctx, icon_rune, m.font_size_md, ic, icon_fallback)
		}
		if len(display) > 0 {
			clay.TextDynamic(display, clay.TextElementConfig{
				textColor = text_col,
				fontSize  = m.font_size_md,
			})
		}
	}

	return triggered
}

number_field :: proc(ctx: ^Context, id: string, value: ^f64, min_v, max_v: f64, step: f64 = 1.0, decimals: int = 0, unit: string = "") -> (changed: bool) {
	key, _ := key_from_string(id)
	dec_key, _ := key_from_string("##num_dec", u32(key))
	inc_key, _ := key_from_string("##num_inc", u32(key))

	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	value^ = clamp(value^, min_v, max_v)
	can_dec := !disabled && value^ > min_v + 1e-9
	can_inc := !disabled && value^ < max_v - 1e-9

	dec_sig := signal_from_key(ctx, dec_key, false, false, false, can_dec)
	inc_sig := signal_from_key(ctx, inc_key, false, false, false, can_inc)
	dec_box := get_box(ctx, dec_key)
	inc_box := get_box(ctx, inc_key)

	over_btn := (.Mouse_Over in dec_sig.flags) || (.Mouse_Over in inc_sig.flags) ||
		ctx.active_key == dec_key || ctx.active_key == inc_key
	sig := signal_from_key(ctx, key, focusable = true, clickable = !over_btn)
	b := get_box(ctx, key)
	if !disabled && b != nil {
		register_wheel_capture_rect(ctx, b.clipped_rect)
	}

	mod_state := sdl3.GetModState()
	click_mul: f64 = ((.LSHIFT in mod_state) || (.RSHIFT in mod_state)) ? 10.0 : 1.0
	if clicked(dec_sig) && can_dec {
		value^ = clamp(value^ - step * click_mul, min_v, max_v)
		changed = true
		ctx.focused_key = key
	}
	if clicked(inc_sig) && can_inc {
		value^ = clamp(value^ + step * click_mul, min_v, max_v)
		changed = true
		ctx.focused_key = key
	}
	if !disabled && sig.scroll_delta.y != 0 {
		dir: f64 = sig.scroll_delta.y > 0 ? 1.0 : -1.0
		next_v := clamp(value^ + dir * step * click_mul, min_v, max_v)
		if next_v != value^ {
			value^ = next_v
			changed = true
		}
	}

	if ctx.focused_key == key {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			mul: f64 = (.LSHIFT in ev.mod || .RSHIFT in ev.mod) ? 10.0 : 1.0
			if ev.key == sdl3.K_UP || ev.key == sdl3.K_RIGHT {
				value^ = clamp(value^ + step * mul, min_v, max_v)
				changed = true
			} else if ev.key == sdl3.K_DOWN || ev.key == sdl3.K_LEFT {
				value^ = clamp(value^ - step * mul, min_v, max_v)
				changed = true
			}
		}
	}

	hot_t := max(b != nil ? b.hot_t : 0, max(dec_box != nil ? dec_box.hot_t : 0, inc_box != nil ? inc_box.hot_t : 0))
	foc_t := b != nil ? b.focus_t : 0
	box_extra := foc_t > 0.05 ? alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = true,
		focus_color = color_alpha(p.focus_ring, foc_t * 0.7),
		focus_thick = m.focus_ring,
	}) : nil
	can_dec = !disabled && value^ > min_v + 1e-9
	can_inc = !disabled && value^ < max_v - 1e-9

	val_str: string
	switch clamp(decimals, 0, 4) {
	case 0: val_str = frame_fmt(ctx, "%d", int(math.round(value^)))
	case 1: val_str = frame_fmt(ctx, "%.1f", value^)
	case 2: val_str = frame_fmt(ctx, "%.2f", value^)
	case 3: val_str = frame_fmt(ctx, "%.3f", value^)
	case 4: val_str = frame_fmt(ctx, "%.4f", value^)
	}

	btn_sz := max(m.control_h - math.round(8 * m.scale), math.round(22 * m.scale))
	pad_l := u16(max(math.round(10 * m.scale), 6))
	pad_r := u16(max(math.round(4 * m.scale), 3))
	rad := min(m.radius_md, m.control_h * 0.5)
	btn_rad := min(m.radius_sm, btn_sz * 0.5)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(math.round(170 * m.scale)), height = clay.SizingFixed(m.control_h)},
			padding         = {left = pad_l, right = pad_r},
			childGap        = u16(max(math.round(4 * m.scale), 2)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = disabled ? color_alpha(p.bg_3, 0.45) : p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(rad),
		border          = {color = color_lerp(p.border_default, p.border_hover, hot_t), width = clay.BorderOutside(u16(m.border_width))},
		userData        = box_extra,
	}) {
		clay.TextDynamic(val_str, clay.TextElementConfig{
			textColor = disabled ? p.text_muted : p.text_primary,
			fontId    = FONT_ID_MONO,
			fontSize  = m.font_size_md,
			wrapMode  = .None,
		})
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		if len(unit) > 0 {
			clay.TextDynamic(unit, clay.TextElementConfig{
				textColor = p.text_muted,
				fontId    = FONT_ID_MONO,
				fontSize  = m.font_size_xs,
				wrapMode  = .None,
			})
		}

		dec_hot := dec_box != nil && can_dec ? dec_box.hot_t : 0
		dec_act := dec_box != nil && can_dec ? dec_box.active_t : 0
		dec_bg := dec_act > 0.01 ? color_alpha(p.bg_control_active, dec_act) : color_alpha(p.bg_3, dec_hot)
		if clay.UI(clay_id(dec_key))({
			layout = {
				sizing         = {width = clay.SizingFixed(btn_sz), height = clay.SizingFixed(btn_sz)},
				childAlignment = {x = .Center, y = .Center},
			},
			backgroundColor = dec_bg,
			cornerRadius    = clay.CornerRadiusAll(btn_rad),
		}) {
			icon(ctx, ICON_MINUS, m.font_size_sm, can_dec ? color_lerp(p.text_secondary, p.text_primary, dec_hot) : p.text_muted, "-")
		}

		inc_hot := inc_box != nil && can_inc ? inc_box.hot_t : 0
		inc_act := inc_box != nil && can_inc ? inc_box.active_t : 0
		inc_bg := inc_act > 0.01 ? color_alpha(p.bg_control_active, inc_act) : color_alpha(p.bg_3, inc_hot)
		if clay.UI(clay_id(inc_key))({
			layout = {
				sizing         = {width = clay.SizingFixed(btn_sz), height = clay.SizingFixed(btn_sz)},
				childAlignment = {x = .Center, y = .Center},
			},
			backgroundColor = inc_bg,
			cornerRadius    = clay.CornerRadiusAll(btn_rad),
		}) {
			icon(ctx, ICON_PLUS, m.font_size_sm, can_inc ? color_lerp(p.text_secondary, p.text_primary, inc_hot) : p.text_muted, "+")
		}
	}
	return changed
}

// ============================================================================
// Overlays & Feedback
// ============================================================================

@(private)
_modal_dialog_end :: proc(ctx: ^Context, id: string, title: string, open: ^bool, width: f32, opened: bool) {
	if !opened { return }
	clay._CloseElement() // body
	clay._CloseElement() // card
	clay._CloseElement() // backdrop
	pop_overlay(ctx)
}

@(deferred_in_out = _modal_dialog_end)
modal_dialog :: proc(ctx: ^Context, id: string, title: string, open: ^bool, width: f32 = 460) -> bool {
	if !open^ { return false }

	key, _ := key_from_string(id)
	panel_key, _ := key_from_string("##modal_card", u32(key))
	panel_box := get_box(ctx, panel_key)
	my_depth := overlay_depth(ctx) + 1

	register_blacklist_rect(ctx, {0, 0, ctx.window_w, ctx.window_h}, my_depth)
	push_nav(ctx, .Modal, key)

	if top_nav(ctx).kind == .Modal {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
				open^ = false
				pop_nav(ctx)
				return false
			}
		}
	}

	if ctx.input.mouse_pressed[0] && panel_box != nil && rect_width(panel_box.rect) > 1 {
		ppos := input_press_pos(ctx, 0)
		if !rect_contains(panel_box.rect, ppos) && !point_in_blacklist(ctx, ppos, my_depth) {
			open^ = false
			if top_nav(ctx).kind == .Modal { pop_nav(ctx) }
			return false
		}
	}

	m := metrics(ctx)
	p := palette(ctx)
	push_overlay(ctx, true)

	shadow_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_shadow   = true,
		shadow_color = p.shadow,
		shadow_soft  = m.shadow_softness * 1.25,
		shadow_off_y = math.round(10 * m.scale),
	})

	backdrop_col := p.is_dark ? [4]f32{0, 0, 0, 0.62} : [4]f32{0, 0, 0, 0.32}
	card_w := min(math.round(width * m.scale), max(ctx.window_w - math.round(32 * m.scale), 260))

	clay._OpenElementWithId(clay_id(key))
	clay.ConfigureOpenElement({
		layout = {
			sizing         = {width = clay.SizingFixed(ctx.window_w), height = clay.SizingFixed(ctx.window_h)},
			childAlignment = {x = .Center, y = .Center},
		},
		backgroundColor = backdrop_col,
		floating = {
			attachTo           = .Root,
			attachment         = {element = .LeftTop, parent = .LeftTop},
			zIndex             = 300,
			pointerCaptureMode = .Capture,
		},
	})

	clay._OpenElementWithId(clay_id(panel_key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingFixed(card_w), height = clay.SizingFit()},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_2,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_lg),
		border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
		userData        = shadow_extra,
	})

	hdr_px := u16(max(math.round(16 * m.scale), 10))
	hdr_py := u16(max(math.round(12 * m.scale), 8))
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = {left = hdr_px, right = hdr_px, top = hdr_py, bottom = hdr_py},
			childGap        = u16(m.gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		heading(ctx, title, .H3)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		if clicked(icon_button(ctx, frame_fmt(ctx, "##modal_x_%d", u32(key)), ICON_X, .Ghost, 28, "x")) {
			open^ = false
			if top_nav(ctx).kind == .Modal { pop_nav(ctx) }
		}
	}

	hairline(ctx, 0)

	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = {left = hdr_px, right = hdr_px, top = hdr_px, bottom = hdr_px},
			childGap        = u16(max(math.round(12 * m.scale), 8)),
			layoutDirection = .TopToBottom,
		},
	})
	return true
}

Sheet_Side :: enum {
	Right,
	Left,
}

@(private)
_side_sheet_end :: proc(ctx: ^Context, id: string, title: string, open: ^bool, side: Sheet_Side, width: f32, opened: bool) {
	if !opened { return }
	clay._CloseElement() // body
	clay._CloseElement() // panel
	clay._CloseElement() // backdrop
	pop_overlay(ctx)
}

@(deferred_in_out = _side_sheet_end)
side_sheet :: proc(ctx: ^Context, id: string, title: string, open: ^bool, side: Sheet_Side = .Right, width: f32 = 360) -> bool {
	if !open^ { return false }

	key, _ := key_from_string(id)
	panel_key, _ := key_from_string("##sheet_panel", u32(key))
	panel_box := get_box(ctx, panel_key)
	b := get_box(ctx, key)
	my_depth := overlay_depth(ctx) + 1

	register_blacklist_rect(ctx, {0, 0, ctx.window_w, ctx.window_h}, my_depth)
	push_nav(ctx, .Side_Sheet, key)

	if top_nav(ctx).kind == .Side_Sheet {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
				open^ = false
				pop_nav(ctx)
				return false
			}
		}
	}

	if ctx.input.mouse_pressed[0] && panel_box != nil && rect_width(panel_box.rect) > 1 {
		ppos := input_press_pos(ctx, 0)
		if !rect_contains(panel_box.rect, ppos) && !point_in_blacklist(ctx, ppos, my_depth) {
			open^ = false
			if top_nav(ctx).kind == .Side_Sheet { pop_nav(ctx) }
			return false
		}
	}

	m := metrics(ctx)
	p := palette(ctx)
	push_overlay(ctx, true)

	sheet_w := min(math.round(width * m.scale), max(ctx.window_w - math.round(48 * m.scale), 240))
	slide_t: f32 = 1.0
	if b != nil {
		anim_towards(ctx, &b.toggle_t, 1.0, 18.0, 0.005)
		slide_t = b.toggle_t
	}
	slide_off := (1.0 - slide_t) * sheet_w
	x_pos := side == .Right ? (ctx.window_w - sheet_w + slide_off) : -slide_off

	shadow_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_shadow   = true,
		shadow_color = p.shadow,
		shadow_soft  = m.shadow_softness * 1.2,
		shadow_off_y = 0,
	})

	backdrop_col := p.is_dark ? [4]f32{0, 0, 0, 0.50 * slide_t} : [4]f32{0, 0, 0, 0.25 * slide_t}

	clay._OpenElementWithId(clay_id(key))
	clay.ConfigureOpenElement({
		layout = {
			sizing = {width = clay.SizingFixed(ctx.window_w), height = clay.SizingFixed(ctx.window_h)},
		},
		backgroundColor = backdrop_col,
		floating = {
			attachTo           = .Root,
			attachment         = {element = .LeftTop, parent = .LeftTop},
			zIndex             = 310,
			pointerCaptureMode = .Capture,
		},
	})

	bw := u16(m.border_width)
	brd_w := side == .Right ? clay.BorderWidth{left = bw} : clay.BorderWidth{right = bw}
	clay._OpenElementWithId(clay_id(panel_key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingFixed(sheet_w), height = clay.SizingFixed(ctx.window_h)},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_2,
		border          = {color = p.border_hover, width = brd_w},
		floating = {
			attachTo           = .Root,
			attachment         = {element = .LeftTop, parent = .LeftTop},
			offset             = {x_pos, 0},
			zIndex             = 311,
			pointerCaptureMode = .Capture,
		},
		userData = shadow_extra,
	})

	hdr_px := u16(max(math.round(16 * m.scale), 10))
	hdr_py := u16(max(math.round(14 * m.scale), 10))
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = {left = hdr_px, right = hdr_px, top = hdr_py, bottom = hdr_py},
			childGap        = u16(m.gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		heading(ctx, title, .H3)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		if clicked(icon_button(ctx, frame_fmt(ctx, "##sheet_x_%d", u32(key)), ICON_X, .Ghost, 28, "x")) {
			open^ = false
			if top_nav(ctx).kind == .Side_Sheet { pop_nav(ctx) }
		}
	}

	hairline(ctx, 0)

	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
			padding         = {left = hdr_px, right = hdr_px, top = hdr_px, bottom = hdr_px},
			childGap        = u16(max(math.round(12 * m.scale), 8)),
			layoutDirection = .TopToBottom,
		},
	})
	return true
}

MAX_TOASTS :: 8

Toast_Item :: struct {
	id:          u64,
	title_buf:   [64]u8,
	title_len:   int,
	msg_buf:     [128]u8,
	msg_len:     int,
	tone:        Tone,
	duration_s:  f32,
	remaining_s: f32,
}

Toast_Stack :: struct {
	items:   [MAX_TOASTS]Toast_Item,
	count:   int,
	next_id: u64,
}

toast_push :: proc(stack: ^Toast_Stack, title: string, message: string = "", tone: Tone = .Neutral, duration_s: f32 = 3.5) {
	if stack == nil { return }
	if stack.count >= MAX_TOASTS {
		for i := 1; i < stack.count; i += 1 {
			stack.items[i - 1] = stack.items[i]
		}
		stack.count -= 1
	}
	stack.next_id += 1
	item := Toast_Item{
		id          = stack.next_id,
		tone        = tone,
		duration_s  = max(duration_s, 0.5),
		remaining_s = max(duration_s, 0.5),
	}
	tn := min(len(title), len(item.title_buf))
	if tn > 0 { mem.copy(&item.title_buf[0], raw_data(title), tn) }
	item.title_len = tn
	mn := min(len(message), len(item.msg_buf))
	if mn > 0 { mem.copy(&item.msg_buf[0], raw_data(message), mn) }
	item.msg_len = mn

	stack.items[stack.count] = item
	stack.count += 1
}

toast_stack :: proc(ctx: ^Context, stack: ^Toast_Stack) {
	if stack == nil || stack.count <= 0 { return }

	write_idx := 0
	for i := 0; i < stack.count; i += 1 {
		stack.items[i].remaining_s -= ctx.dt
		if stack.items[i].remaining_s > 0 {
			stack.items[write_idx] = stack.items[i]
			write_idx += 1
		}
	}
	stack.count = write_idx
	if stack.count <= 0 { return }

	ctx.is_animating = true
	m := metrics(ctx)
	p := palette(ctx)
	push_overlay(ctx, true)
	defer pop_overlay(ctx)

	margin := math.round(18 * m.scale)
	toast_w := math.round(330 * m.scale)
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingFixed(toast_w), height = clay.SizingFit()},
			childGap        = u16(max(math.round(8 * m.scale), 6)),
			layoutDirection = .TopToBottom,
		},
		floating = {
			attachTo           = .Root,
			attachment         = {element = .RightBottom, parent = .RightBottom},
			offset             = {-margin, -math.round(46 * m.scale)},
			zIndex             = 400,
			pointerCaptureMode = .Passthrough,
		},
	}) {
		i := 0
		for i < stack.count {
			it := &stack.items[i]
			t_title := string(it.title_buf[:it.title_len])
			t_msg := string(it.msg_buf[:it.msg_len])
			_, brd, fg := tone_colors(p, it.tone)
			if it.tone == .Neutral {
				brd = p.border_hover
			}

			shadow_extra := alloc_extra(ctx, Draw_Extra{
				kind         = .Rect_Decor,
				has_shadow   = true,
				shadow_color = p.shadow,
				shadow_soft  = m.shadow_softness,
				shadow_off_y = math.round(4 * m.scale),
			})
			frac := clamp(it.remaining_s / max(it.duration_s, 0.1), 0, 1)
			bar_h := max(math.round(2.5 * m.scale), 2.0)
			bar_r := bar_h * 0.5
			bar_extra := alloc_extra(ctx, Draw_Extra{
				kind         = .Progress_Fill,
				t0           = frac,
				color_a      = it.tone == .Neutral ? p.accent : fg,
				corner_radii = {bar_r, bar_r, bar_r, bar_r},
			})

			dismissed := false
			px := u16(max(math.round(12 * m.scale), 8))
			py := u16(max(math.round(10 * m.scale), 6))
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					layoutDirection = .TopToBottom,
				},
				backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_2,
				cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_md),
				border          = {color = brd, width = clay.BorderOutside(u16(m.border_width))},
				userData        = shadow_extra,
			}) {
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
						padding         = {left = px, right = u16(max(math.round(8 * m.scale), 6)), top = py, bottom = u16(max(math.round(7 * m.scale), 5))},
						childGap        = u16(max(math.round(8 * m.scale), 6)),
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
				}) {
					icon(ctx, default_tone_icon(it.tone), m.font_size_md, fg)
					if clay.UI()({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
							childGap        = 2,
							layoutDirection = .TopToBottom,
						},
					}) {
						clay.TextDynamic(t_title, clay.TextElementConfig{
							textColor = p.text_primary,
							fontSize  = m.font_size_md,
						})
						if len(t_msg) > 0 {
							clay.TextDynamic(t_msg, clay.TextElementConfig{
								textColor = p.text_secondary,
								fontSize  = m.font_size_sm,
							})
						}
					}
					if clicked(icon_button(ctx, frame_fmt(ctx, "##toast_x_%d", it.id), ICON_X, .Ghost, 24, "x")) {
						dismissed = true
					}
				}
				bar_pad_x := u16(max(math.round(m.radius_md), math.round(8 * m.scale)))
				bar_pad_b := u16(max(math.round(4 * m.scale), 3))
				if clay.UI()({
					layout = {
						sizing  = {width = clay.SizingGrow(), height = clay.SizingFit()},
						padding = {left = bar_pad_x, right = bar_pad_x, top = 0, bottom = bar_pad_b},
					},
				}) {
					if clay.UI()({
						layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(bar_h)}},
						custom = {customData = bar_extra},
					}) {}
				}
			}

			if dismissed {
				for j := i + 1; j < stack.count; j += 1 {
					stack.items[j - 1] = stack.items[j]
				}
				stack.count -= 1
			} else {
				i += 1
			}
		}
	}
}

spinner :: proc(ctx: ^Context, size: f32 = 20, color: [4]f32 = {}) {
	m := metrics(ctx)
	p := palette(ctx)
	sz := math.round(max(size, 10) * m.scale)
	col := color.a > 0.001 ? color : p.text_primary
	extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Spinner,
		t0      = f32(math.mod(ctx.now_s * 1.15, 1.0)),
		color_a = col,
	})
	if clay.UI()({
		layout = {sizing = {width = clay.SizingFixed(sz), height = clay.SizingFixed(sz)}},
		custom = {customData = extra},
	}) {}
}

Command_Item :: struct {
	label:    string,
	category: string,
	shortcut: string,
	icon:     rune,
}

Command_Palette_State :: struct {
	open:        bool,
	just_opened: bool,
	query:       Line_Edit_State,
	selected:    int,
}

command_palette_open :: proc(state: ^Command_Palette_State) {
	state.open = true
	state.just_opened = true
	state.selected = 0
	line_edit_set(&state.query, "")
}

command_palette :: proc(ctx: ^Context, id: string, state: ^Command_Palette_State, items: []Command_Item) -> (chosen_idx: int) {
	chosen_idx = -1
	if !state.open { return -1 }

	key, _ := key_from_string(id)
	panel_key, _ := key_from_string("##cmd_pal_card", u32(key))
	search_id := frame_fmt(ctx, "##cmd_pal_search_%d", u32(key))
	search_key, _ := key_from_string(search_id)
	panel_box := get_box(ctx, panel_key)

	register_blacklist_rect(ctx, {0, 0, ctx.window_w, ctx.window_h})
	push_nav(ctx, .Command_Palette, key)

	if state.just_opened {
		ctx.focused_key = search_key
		ctx.text_edit_key = search_key
		state.just_opened = false
	}

	for i := 0; i < ctx.input.key_event_count; i += 1 {
		if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
			state.open = false
			ctx.text_edit_key = 0
			if top_nav(ctx).kind == .Command_Palette { pop_nav(ctx) }
			return -1
		}
	}

	if ctx.input.mouse_pressed[0] && panel_box != nil && rect_width(panel_box.rect) > 1 {
		ppos := input_press_pos(ctx, 0)
		if !rect_contains(panel_box.rect, ppos) {
			state.open = false
			ctx.text_edit_key = 0
			if top_nav(ctx).kind == .Command_Palette { pop_nav(ctx) }
			return -1
		}
	}

	q_lower := strings.to_lower(line_edit_str(&state.query), context.temp_allocator)
	matched := make([dynamic]int, 0, len(items), context.temp_allocator)
	for item, idx in items {
		if len(q_lower) == 0 {
			append(&matched, idx)
			continue
		}
		l_low := strings.to_lower(item.label, context.temp_allocator)
		c_low := strings.to_lower(item.category, context.temp_allocator)
		if strings.contains(l_low, q_lower) || strings.contains(c_low, q_lower) {
			append(&matched, idx)
		}
	}

	if len(matched) > 0 {
		state.selected = clamp(state.selected, 0, len(matched) - 1)
	} else {
		state.selected = 0
	}

	for i := 0; i < ctx.input.key_event_count; i += 1 {
		ev := ctx.input.key_events[i]
		if ev.key == sdl3.K_DOWN && len(matched) > 0 {
			state.selected = (state.selected + 1) % len(matched)
		} else if ev.key == sdl3.K_UP && len(matched) > 0 {
			state.selected = (state.selected - 1 + len(matched)) % len(matched)
		}
	}

	m := metrics(ctx)
	p := palette(ctx)
	push_overlay(ctx, true)
	defer pop_overlay(ctx)

	shadow_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_shadow   = true,
		shadow_color = p.shadow,
		shadow_soft  = m.shadow_softness * 1.25,
		shadow_off_y = math.round(12 * m.scale),
	})

	backdrop_col := p.is_dark ? [4]f32{0, 0, 0, 0.56} : [4]f32{0, 0, 0, 0.28}
	pal_w := min(math.round(520 * m.scale), max(ctx.window_w - math.round(32 * m.scale), 280))
	top_off := math.round(88 * m.scale)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(ctx.window_w), height = clay.SizingFixed(ctx.window_h)},
			padding         = {top = u16(top_off)},
			childAlignment  = {x = .Center, y = .Top},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = backdrop_col,
		floating = {
			attachTo           = .Root,
			attachment         = {element = .LeftTop, parent = .LeftTop},
			zIndex             = 350,
			pointerCaptureMode = .Capture,
		},
	}) {
		if clay.UI(clay_id(panel_key))({
			layout = {
				sizing          = {width = clay.SizingFixed(pal_w), height = clay.SizingFit()},
				layoutDirection = .TopToBottom,
			},
			backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_2,
			cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_lg),
			border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
			userData        = shadow_extra,
		}) {
			pad := u16(max(math.round(10 * m.scale), 6))
			if clay.UI()({
				layout = {
					sizing  = {width = clay.SizingGrow(), height = clay.SizingFit()},
					padding = clay.PaddingAll(pad),
				},
			}) {
				ssig, _ := _line_edit_field(ctx, search_id, &state.query, Line_Edit_Options{placeholder = "Type a command or search...", leading_icon = ICON_SEARCH, show_clear = true})
				if (.Commit in ssig.flags) && len(matched) > 0 {
					chosen_idx = matched[state.selected]
					state.open = false
					ctx.text_edit_key = 0
					if top_nav(ctx).kind == .Command_Palette { pop_nav(ctx) }
				}
			}

			hairline(ctx, 0)

			list_pad := u16(max(math.round(6 * m.scale), 4))
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit({max = math.round(320 * m.scale)})},
					padding         = clay.PaddingAll(list_pad),
					childGap        = 2,
					layoutDirection = .TopToBottom,
				},
			}) {
				if len(matched) == 0 {
					if clay.UI()({
						layout = {
							sizing         = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(48 * m.scale))},
							childAlignment = {x = .Center, y = .Center},
						},
					}) {
						clay.Text("No matching commands", clay.TextElementConfig{
							textColor = p.text_muted,
							fontSize  = m.font_size_sm,
						})
					}
				} else {
					vis_count := min(len(matched), 8)
					for m_idx := 0; m_idx < vis_count; m_idx += 1 {
						orig_idx := matched[m_idx]
						item := items[orig_idx]
						rk, _ := key_from_string("##cmd_row", u32(key) * 37 + u32(orig_idx + 1))
						rsig := signal_from_key(ctx, rk, false)
						rb := get_box(ctx, rk)
						rhot := rb != nil ? rb.hot_t : 0
						is_sel := m_idx == state.selected

						if clicked(rsig) {
							chosen_idx = orig_idx
							state.open = false
							ctx.text_edit_key = 0
							if top_nav(ctx).kind == .Command_Palette { pop_nav(ctx) }
						}

						rbg := is_sel ? p.selection_bg : color_alpha(p.bg_control_hover, rhot)
						rpad := u16(max(math.round(10 * m.scale), 6))
						if clay.UI(clay_id(rk))({
							layout = {
								sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(36 * m.scale))},
								padding         = {left = rpad, right = rpad},
								childGap        = u16(max(math.round(8 * m.scale), 6)),
								childAlignment  = {y = .Center},
								layoutDirection = .LeftToRight,
							},
							backgroundColor = rbg,
							cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
						}) {
							if item.icon != 0 {
								icon(ctx, item.icon, m.font_size_md, is_sel ? p.selection_fg : p.text_secondary)
							}
							clay.TextDynamic(item.label, clay.TextElementConfig{
								textColor = is_sel ? p.selection_fg : p.text_primary,
								fontSize  = m.font_size_md,
							})
							if len(item.category) > 0 {
								clay.TextDynamic(item.category, clay.TextElementConfig{
									textColor = p.text_muted,
									fontSize  = m.font_size_xs,
								})
							}
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
							if len(item.shortcut) > 0 {
								kbd(ctx, item.shortcut)
							}
						}
					}
				}
			}
		}
	}
	return chosen_idx
}

// ============================================================================
// Avatar & Avatar Upload
// ============================================================================

@(private)
avatar_initials_text :: proc(ctx: ^Context, initials: string) -> string {
	if len(initials) == 0 { return "" }
	buf: [16]u8
	pos := 0
	count := 0
	offset := 0
	for offset < len(initials) && count < 2 {
		r, w := utf8.decode_rune_in_string(initials[offset:])
		if w <= 0 { break }
		offset += w
		if r == ' ' || r == '\t' { continue }
		if r >= 'a' && r <= 'z' {
			r = r - 'a' + 'A'
		}
		enc, enc_len := utf8.encode_rune(r)
		if pos + enc_len <= len(buf) {
			mem.copy(&buf[pos], &enc[0], enc_len)
			pos += enc_len
			count += 1
		}
	}
	return frame_clone(ctx, string(buf[:pos]))
}

avatar :: proc(
	ctx: ^Context,
	id: string,
	tex: Texture_Handle = TEXTURE_INVALID,
	initials: string = "",
	size: f32 = 32,
	uv: [4]f32 = {0, 0, 1, 1},
	status_dot_color: [4]f32 = {},
) -> Signal {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)

	sz := max(math.round(size * m.scale), math.round(16 * m.scale))
	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0
	init_str := tex == TEXTURE_INVALID ? avatar_initials_text(ctx, initials) : ""
	font_sz := u16(clamp(math.round(sz * 0.38), 10, 40))

	extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Avatar,
		tex         = tex,
		uv          = uv,
		text        = init_str,
		font_size   = font_sz,
		t0          = foc_t,
		t1          = hot_t,
		color_a     = p.bg_3,
		color_b     = color_lerp(p.border_default, p.border_hover, hot_t),
		bot_color   = p.text_primary,
		color_c     = p.focus_ring,
		focus_thick = m.focus_ring,
		color_d     = status_dot_color,
		top_color   = p.bg_0,
	})

	if clay.UI(clay_id(key))({
		layout = {sizing = {width = clay.SizingFixed(sz), height = clay.SizingFixed(sz)}},
		custom = {customData = extra},
	}) {}
	return sig
}

Avatar_Crop_State :: struct {
	zoom:   f32,    // 1.0..=8.0
	offset: [2]f32, // 0.0..=1.0
}

avatar_crop_uv :: proc(tw, th: f32, zoom: f32, offset: [2]f32) -> [4]f32 {
	z := clamp(zoom, 1.0, 8.0)
	ox := clamp(offset.x, 0.0, 1.0)
	oy := clamp(offset.y, 0.0, 1.0)

	w := max(tw, 1.0)
	h := max(th, 1.0)
	base_u: f32 = w > h ? h / w : 1.0
	base_v: f32 = h > w ? w / h : 1.0

	span_u := clamp(base_u / z, 0.01, 1.0)
	span_v := clamp(base_v / z, 0.01, 1.0)
	max_u := max(1.0 - span_u, 0.0)
	max_v := max(1.0 - span_v, 0.0)
	u0 := clamp(max_u * ox, 0.0, max_u)
	v0 := clamp(max_v * oy, 0.0, max_v)
	return {u0, v0, u0 + span_u, v0 + span_v}
}

avatar_upload :: proc(
	ctx: ^Context,
	id: string,
	source_tex: Texture_Handle,
	state: ^Avatar_Crop_State,
	preview_size: f32 = 96,
) -> (uv_rect: [4]f32, changed: bool) {
	if state.zoom < 1.0 {
		state.zoom = 1.0
		state.offset = {0.5, 0.5}
	}
	state.zoom = clamp(state.zoom, 1.0, 8.0)
	state.offset.x = clamp(state.offset.x, 0.0, 1.0)
	state.offset.y = clamp(state.offset.y, 0.0, 1.0)

	key, _ := key_from_string(id)
	crop_key, _ := key_from_string("##avatar_crop", u32(key))
	crop_sig := signal_from_key(ctx, crop_key)
	crop_box := get_box(ctx, crop_key)
	m := metrics(ctx)
	p := palette(ctx)

	tw: f32 = 1
	th: f32 = 1
	if source_tex != TEXTURE_INVALID && ctx.backend != nil && ctx.backend.get_texture_size != nil {
		w, h, ok := ctx.backend->get_texture_size(source_tex)
		if ok {
			tw = f32(max(w, 1))
			th = f32(max(h, 1))
		}
	}

	crop_sz := max(math.round(preview_size * 1.65 * m.scale), math.round(148 * m.scale))
	uv_now := avatar_crop_uv(tw, th, state.zoom, state.offset)

	if pressed(crop_sig) {
		ctx.drag_start_vec = state.offset
	}
	if dragging(crop_sig) {
		delta := ctx.input.pointer_pos - ctx.drag_start_mouse
		span_u := uv_now.z - uv_now.x
		span_v := uv_now.w - uv_now.y
		max_u := 1.0 - span_u
		max_v := 1.0 - span_v
		nx := state.offset.x
		ny := state.offset.y
		if max_u > 1e-4 {
			nx = clamp(ctx.drag_start_vec.x - (delta.x / crop_sz) * (span_u / max_u), 0.0, 1.0)
		}
		if max_v > 1e-4 {
			ny = clamp(ctx.drag_start_vec.y - (delta.y / crop_sz) * (span_v / max_v), 0.0, 1.0)
		}
		if math.abs(nx - state.offset.x) > 1e-5 || math.abs(ny - state.offset.y) > 1e-5 {
			state.offset = {nx, ny}
			changed = true
		}
	}
	if (.Mouse_Over in crop_sig.flags) && crop_sig.scroll_delta.y != 0 {
		next_z := clamp(state.zoom * (1.0 + crop_sig.scroll_delta.y * 0.12), 1.0, 8.0)
		if math.abs(next_z - state.zoom) > 1e-4 {
			state.zoom = next_z
			changed = true
		}
	}

	ring_t := crop_box != nil ? max(crop_box.hot_t, crop_box.active_t) : 0
	ring_col := color_lerp(p.border_hover, p.accent, max(ring_t, dragging(crop_sig) ? 1.0 : 0.0))

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(16 * m.scale), 10)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		uv_crop := avatar_crop_uv(tw, th, state.zoom, state.offset)
		crop_extra := alloc_extra(ctx, Draw_Extra{
			kind         = .Avatar_Crop,
			tex          = source_tex,
			uv           = uv_crop,
			corner_radii = {m.radius_md, m.radius_md, m.radius_md, m.radius_md},
			color_a      = p.bg_input,
			color_b      = ring_col,
			color_c      = p.text_muted,
		})
		if clay.UI(clay_id(crop_key))({
			layout = {sizing = {width = clay.SizingFixed(crop_sz), height = clay.SizingFixed(crop_sz)}},
			border = {color = p.border_subtle, width = clay.BorderOutside(u16(m.border_width))},
			cornerRadius = clay.CornerRadiusAll(m.radius_md),
			custom = {customData = crop_extra},
		}) {}

		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingFixed(math.round(190 * m.scale)), height = clay.SizingFit()},
				childGap        = u16(max(math.round(10 * m.scale), 6)),
				layoutDirection = .TopToBottom,
			},
		}) {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childGap        = u16(max(math.round(12 * m.scale), 8)),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
			}) {
				prev_uv := avatar_crop_uv(tw, th, state.zoom, state.offset)
				avatar(ctx, frame_fmt(ctx, "##av_prev_%d", u32(key)), source_tex, "AV", preview_size, prev_uv)
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
						childGap        = u16(max(math.round(4 * m.scale), 2)),
						layoutDirection = .TopToBottom,
					},
				}) {
					clay.Text("Preview", clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_sm})
					clay.Text("Drag or scroll to crop", clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_xs})
				}
			}

			if slider(ctx, frame_fmt(ctx, "##av_zoom_%d", u32(key)), "Zoom", &state.zoom, 1.0, 8.0, "x") {
				changed = true
			}
		}
	}

	uv_rect = avatar_crop_uv(tw, th, state.zoom, state.offset)
	return uv_rect, changed
}

// ============================================================================
// Tag Input
// ============================================================================

tag_input :: proc(
	ctx: ^Context,
	id: string,
	tags: []string,
	input_state: ^Line_Edit_State,
	placeholder: string = "",
	add_label: string = "Add",
	empty_text: string = "",
) -> (submitted: bool, removed_idx: int) {
	removed_idx = -1
	key, _ := key_from_string(id)
	outer_box := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)

	avail_w := outer_box != nil && rect_width(outer_box.rect) > 40 ? rect_width(outer_box.rect) : math.round(360 * m.scale)
	chip_gap := math.round(6 * m.scale)
	chip_px := math.round(8 * m.scale)
	chip_py := math.round(4 * m.scale)
	rm_sz := math.round(16 * m.scale)
	rad := m.radius_pill <= 4 ? m.radius_sm : m.radius_pill

	le_id := frame_fmt(ctx, "##ti_edit_%d", u32(key))
	add_id := frame_fmt(ctx, "%s##ti_add_%d", add_label, u32(key))

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(8 * m.scale), 6)),
			layoutDirection = .TopToBottom,
		},
	}) {
		if len(tags) == 0 {
			if len(empty_text) > 0 {
				clay.TextDynamic(empty_text, clay.TextElementConfig{
					textColor = p.text_muted,
					fontSize  = m.font_size_sm,
				})
			}
		} else {
			idx := 0
			for idx < len(tags) {
				row_w: f32 = 0
				row_start := idx
				row_end := idx
				for row_end < len(tags) {
					tw: f32 = 40
					if ctx.font != nil {
						tw = font_atlas_measure_string(ctx.font, tags[row_end], m.font_size_sm).x
					}
					chip_w := tw + chip_px * 2 + rm_sz + math.round(6 * m.scale)
					next_w := row_end == row_start ? chip_w : (row_w + chip_gap + chip_w)
					if row_end > row_start && next_w > avail_w {
						break
					}
					row_w = next_w
					row_end += 1
				}

				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
						childGap        = u16(chip_gap),
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
				}) {
					for i := row_start; i < row_end; i += 1 {
						rm_key, _ := key_from_string("##ti_rm", u32(key) * 67 + u32(i + 1))
						rm_sig := signal_from_key(ctx, rm_key)
						rm_box := get_box(ctx, rm_key)
						rm_hot := rm_box != nil ? rm_box.hot_t : 0

						if clicked(rm_sig) {
							removed_idx = i
						}
						if hovering(rm_sig) {
							tooltip(ctx, rm_key, "Remove")
						}

						if clay.UI()({
							layout = {
								sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
								padding         = {left = u16(chip_px), right = u16(max(math.round(5 * m.scale), 4)), top = u16(chip_py), bottom = u16(chip_py)},
								childGap        = u16(max(math.round(5 * m.scale), 4)),
								childAlignment  = {y = .Center},
								layoutDirection = .LeftToRight,
							},
							backgroundColor = p.bg_3,
							cornerRadius    = clay.CornerRadiusAll(rad),
							border          = {color = p.border_default, width = clay.BorderOutside(u16(m.border_width))},
						}) {
							clay.TextDynamic(tags[i], clay.TextElementConfig{
								textColor = p.text_primary,
								fontSize  = m.font_size_sm,
							})
							rm_bg := color_alpha(p.bg_control_hover, rm_hot)
							if clay.UI(clay_id(rm_key))({
								layout = {
									sizing         = {width = clay.SizingFixed(rm_sz), height = clay.SizingFixed(rm_sz)},
									childAlignment = {x = .Center, y = .Center},
								},
								backgroundColor = rm_bg,
								cornerRadius    = clay.CornerRadiusAll(rm_sz * 0.5),
							}) {
								icon(ctx, ICON_X, u16(max(math.round(11 * m.scale), 9)), rm_hot > 0.2 ? p.text_primary : p.text_muted, "x")
							}
						}
					}
				}
				idx = row_end
			}
		}

		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				childGap        = u16(m.gap),
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			le_sig := line_edit(ctx, le_id, input_state, placeholder)
			add_sig := button(ctx, add_id, .Secondary, ICON_PLUS, "+")
			if (.Commit in le_sig.flags) || clicked(add_sig) {
				trimmed := strings.trim_space(line_edit_str(input_state))
				if len(trimmed) > 0 {
					line_edit_set(input_state, trimmed)
					submitted = true
				}
				ctx.focused_key = le_sig.key
				ctx.text_edit_key = le_sig.key
				push_nav(ctx, .Text_Edit, le_sig.key)
			}
		}
	}

	return submitted, removed_idx
}

// ============================================================================
// Popover
// ============================================================================

Popover_Placement :: enum {
	Auto,
	Top,
	Bottom,
	Left,
	Right,
}

@(private)
_popover_end :: proc(ctx: ^Context, id: string, anchor_key: Key, open: ^bool, width: f32, placement: Popover_Placement, dismiss_on_outside: bool, force_top_z: bool, opened: bool) {
	if !opened { return }
	clay._CloseElement()
	pop_overlay(ctx)
	if top_nav(ctx).kind == .Popover {
		pop_nav(ctx)
	}
}

@(deferred_in_out = _popover_end)
popover :: proc(
	ctx: ^Context,
	id: string,
	anchor_key: Key,
	open: ^bool,
	width: f32 = 240,
	placement: Popover_Placement = .Auto,
	dismiss_on_outside: bool = true,
	force_top_z: bool = false,
) -> bool {
	if !open^ { return false }

	key, _ := key_from_string(id)
	pop_box := get_box(ctx, key)
	anchor_box := get_box(ctx, anchor_key, false)

	if dismiss_on_outside {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
				open^ = false
				if pop_box != nil { pop_box.anim_init = false }
				if top_nav(ctx).kind == .Popover { pop_nav(ctx) }
				return false
			}
		}

		if ctx.input.mouse_pressed[0] || ctx.input.mouse_pressed[2] {
			ppos := ctx.input.mouse_pressed[0] ? input_press_pos(ctx, 0) : input_press_pos(ctx, 2)
			in_pop := pop_box != nil && rect_width(pop_box.rect) > 1 && rect_contains(pop_box.rect, ppos)
			in_anc := anchor_box != nil && rect_width(anchor_box.rect) > 1 && rect_contains(anchor_box.rect, ppos)
			if !in_pop && !in_anc {
				open^ = false
				if pop_box != nil { pop_box.anim_init = false }
				if top_nav(ctx).kind == .Popover { pop_nav(ctx) }
				return false
			}
		}
	}

	if pop_box != nil && rect_width(pop_box.rect) > 1 {
		register_blacklist_rect(ctx, pop_box.rect, overlay_depth(ctx) + 1)
	}

	m := metrics(ctx)
	p := palette(ctx)
	z_idx: i16 = force_top_z ? 360 : (is_overlay(ctx) ? 340 : 220)
	push_overlay(ctx, true)
	push_nav(ctx, .Popover, key)

	pop_w := min(math.round(width * m.scale), max(ctx.window_w - math.round(16 * m.scale), 160))
	has_pop_h := pop_box != nil && rect_height(pop_box.rect) > 1
	pop_h := has_pop_h ? rect_height(pop_box.rect) : math.round(160 * m.scale)
	margin := math.round(8 * m.scale)
	gap := math.round(6 * m.scale)

	anc := anchor_box != nil && rect_width(anchor_box.rect) > 1 ? anchor_box.rect : Rect{ctx.window_w * 0.5, ctx.window_h * 0.5, ctx.window_w * 0.5, ctx.window_h * 0.5}
	px: f32
	py: f32
	elem_attach := clay.FloatingAttachPointType.LeftTop

	// Lock popover anchor position while open so dynamic trigger-width changes never shift it sideways.
	if pop_box != nil && pop_box.anim_init {
		px = pop_box.anim_x
		py = pop_box.anim_w
		elem_attach = pop_box.toggle_t > 0.5 ? .LeftBottom : .LeftTop
	} else {
		eff := placement
		if eff == .Auto {
			space_below := ctx.window_h - margin - (anc.y1 + gap)
			space_above := (anc.y0 - gap) - margin
			eff = (space_below < pop_h && space_above > space_below) ? .Top : .Bottom
		}

		switch eff {
		case .Auto, .Bottom:
			px = anc.x0
			py = anc.y1 + gap
		case .Top:
			// Anchor bottom-left to root top-left so Frame 1 sits flush above the anchor without guessing pop_h.
			elem_attach = .LeftBottom
			px = anc.x0
			py = anc.y0 - gap
		case .Left:
			px = anc.x0 - gap - pop_w
			py = anc.y0
		case .Right:
			px = anc.x1 + gap
			py = anc.y0
		}
		if pop_box != nil {
			pop_box.anim_x = px
			pop_box.anim_w = py
			pop_box.toggle_t = elem_attach == .LeftBottom ? 1.0 : 0.0
			pop_box.anim_init = true
		}
	}

	px = clamp(px, margin, max(ctx.window_w - pop_w - margin, margin))
	if elem_attach == .LeftBottom {
		min_bottom := has_pop_h ? min(margin + pop_h, max(ctx.window_h - margin, margin)) : margin
		py = clamp(py, min_bottom, max(ctx.window_h - margin, min_bottom))
	} else {
		py = clamp(py, margin, max(ctx.window_h - pop_h - margin, margin))
	}

	shadow_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_shadow   = true,
		shadow_color = p.shadow,
		shadow_soft  = m.shadow_softness * 1.1,
		shadow_off_y = math.round(6 * m.scale),
	})

	pad := u16(max(math.round(12 * m.scale), 8))
	clay._OpenElementWithId(clay_id(key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingFixed(pop_w), height = clay.SizingFit()},
			padding         = clay.PaddingAll(pad),
			childGap        = u16(m.gap),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_2,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_lg),
		border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
		floating = {
			attachTo           = .Root,
			attachment         = {element = elem_attach, parent = .LeftTop},
			offset             = {math.round(px), math.round(py)},
			zIndex             = z_idx,
			pointerCaptureMode = .Capture,
		},
		userData = shadow_extra,
	})
	return true
}

@(private)
_detached_popup_end :: proc(
	parent: ^Context,
	id: string,
	anchor_key: Key,
	open: ^bool,
	width: f32,
	title: string,
	dismiss_on_escape: bool,
	pop_ctx: ^Context,
	opened: bool,
) {
	if !opened || pop_ctx == nil || parent == nil || !parent.detached.active { return }
	d := &parent.detached
	clay._CloseElement()
	end_frame_and_render(pop_ctx, false)

	density := pop_ctx.input.pixel_density > 0.1 ? pop_ctx.input.pixel_density : 1.0
	want_w := max(i32(math.round(d.target_width * current_scale(pop_ctx) / density)), 160)
	root_box := get_box(pop_ctx, d.root_key, false)
	want_h := d.logical_h
	if root_box != nil && rect_height(root_box.rect) > 1 {
		want_h = max(i32(math.ceil(rect_height(root_box.rect) / density)), 64)
	}
	if want_w != d.logical_w || want_h != d.logical_h {
		d.logical_w = want_w
		d.logical_h = want_h
		_ = sdl3.SetWindowSize(d.window, want_w, want_h)
		update_window_metrics(pop_ctx, d.window)
		parent.is_animating = true
	} else if !d.shown {
		if parent.window == nil || !(.HIDDEN in sdl3.GetWindowFlags(parent.window)) {
			_ = sdl3.ShowWindow(d.window)
		}
		d.shown = true
	}

	parent.is_animating = parent.is_animating || pop_ctx.is_animating
	parent.want_hand = parent.want_hand || pop_ctx.want_hand
	parent.want_ibeam = parent.want_ibeam || pop_ctx.want_ibeam
	clay.SetCurrentContext(d.prev_clay)
	if open != nil && !open^ {
		detached_popup_close(parent)
	}
}

// Hosts a popup in its own borderless always-on-top OS window sharing the parent's GPU device and font atlas.
@(deferred_in_out = _detached_popup_end)
detached_popup_begin :: proc(
	parent: ^Context,
	id: string,
	anchor_key: Key,
	open: ^bool,
	width: f32 = 240,
	title: string = "",
	dismiss_on_escape: bool = true,
) -> (pop_ctx: ^Context, opened: bool) {
	if parent == nil || open == nil || !open^ { return nil, false }
	key, _ := key_from_string(id)
	d := &parent.detached

	if d.active && d.owner_key != key {
		detached_popup_close(parent)
	}

	if !d.active {
		if parent.backend == nil { return nil, false }
		density := parent.input.pixel_density > 0.1 ? parent.input.pixel_density : 1.0
		init_w := max(i32(math.round(width * current_scale(parent) / density)), 160)
		init_h := i32(220)

		sx: i32 = 120
		sy: i32 = 120
		if parent.window != nil {
			wx, wy, main_lw, main_lh: i32
			_ = sdl3.GetWindowPosition(parent.window, &wx, &wy)
			_ = sdl3.GetWindowSize(parent.window, &main_lw, &main_lh)
			anc_box := get_box(parent, anchor_key, false)
			if anc_box != nil && rect_width(anc_box.rect) > 1 {
				rel_x := i32(math.round(anc_box.rect.x0 / density))
				if main_lw > 0 {
					rel_x = clamp(rel_x, 8, max(main_lw - init_w - 8, 8))
				}
				sx = wx + rel_x
				sy = wy + i32(math.round(anc_box.rect.y1 / density)) + 6
			} else {
				sx = wx + 80
				sy = wy + 80
			}
			disp := sdl3.GetDisplayForWindow(parent.window)
			ub: sdl3.Rect
			if disp != 0 && sdl3.GetDisplayUsableBounds(disp, &ub) {
				sx = clamp(sx, ub.x, max(ub.x + ub.w - init_w, ub.x))
				sy = clamp(sy, ub.y, max(ub.y + ub.h - init_h, ub.y))
			}
		}

		win_flags := sdl3.WINDOW_BORDERLESS | sdl3.WINDOW_ALWAYS_ON_TOP | sdl3.WINDOW_UTILITY | sdl3.WINDOW_HIGH_PIXEL_DENSITY | sdl3.WINDOW_HIDDEN
		pop_win := sdl3.CreateWindow("CustomUI Popup", init_w, init_h, win_flags)
		if pop_win == nil { return nil, false }
		_ = sdl3.SetWindowPosition(pop_win, sx, sy)
		_ = sdl3.StartTextInput(pop_win)
		sync_window_theme(pop_win, parent.base_palette, is_flush(parent), parent.shape)

		pop_backend, b_ok := backend_init_shared_window(parent.backend, pop_win)
		if !b_ok {
			sdl3.DestroyWindow(pop_win)
			return nil, false
		}
		d.backend = pop_backend
		pop_c, c_ok := init_child_context(parent, &d.backend, pop_win, 512)
		if !c_ok {
			backend_destroy(&d.backend)
			sdl3.DestroyWindow(pop_win)
			d.backend = {}
			return nil, false
		}

		d.active = true
		d.owner_key = key
		d.window = pop_win
		d.window_id = sdl3.GetWindowID(pop_win)
		d.ctx = pop_c
		d.logical_w = init_w
		d.logical_h = init_h
		d.shown = false
		d.want_close = false
		d.dragging = false
		d.root_key, _ = key_from_string("##detached_root")
		d.last_theme_bg = srgb_to_hex(parent.base_palette.bg_0)
		d.last_shape = parent.shape
		if parent.agent.enabled {
			pop_c.agent_parent = &parent.agent
		}
	}

	if d.want_close {
		open^ = false
		detached_popup_close(parent)
		return nil, false
	}

	if dismiss_on_escape {
		for i := 0; i < d.ctx.input.key_event_count; i += 1 {
			if d.ctx.input.key_events[i].key == sdl3.K_ESCAPE {
				open^ = false
				detached_popup_close(parent)
				return nil, false
			}
		}
	}

	// Keep theme, shape, zoom, and scroll settings synchronized with parent window.
	d.ctx.base_palette = parent.base_palette
	d.ctx.theme_seed = parent.theme_seed
	d.ctx.shape = parent.shape
	d.ctx.surface_style = parent.surface_style
	d.ctx.semantic_outline = parent.semantic_outline
	d.ctx.user_zoom = parent.user_zoom
	d.ctx.scroll_config = parent.scroll_config
	d.ctx.inspect_mode = parent.inspect_mode
	cur_bg := srgb_to_hex(parent.base_palette.bg_0)
	if cur_bg != d.last_theme_bg || parent.shape != d.last_shape {
		sync_window_theme(d.window, parent.base_palette, is_flush(parent), parent.shape)
		d.last_theme_bg = cur_bg
		d.last_shape = parent.shape
	}

	if d.dragging {
		gx, gy: f32
		ms := sdl3.GetGlobalMouseState(&gx, &gy)
		if .LEFT in ms {
			_ = sdl3.SetWindowPosition(d.window, i32(math.round(gx - d.drag_off_x)), i32(math.round(gy - d.drag_off_y)))
			parent.is_animating = true
		} else {
			d.dragging = false
			_ = sdl3.CaptureMouse(false)
		}
	}

	d.used_this_frame = true
	d.target_width = width
	d.prev_clay = clay.GetCurrentContext()

	begin_frame(d.ctx, d.ctx.window_w, d.ctx.window_h, parent.dt, parent.now_s)
	m := metrics(d.ctx)
	p := palette(d.ctx)
	pad_x := u16(max(math.round(12 * m.scale), 8))
	pad_top := u16(max(math.round(6 * m.scale), 4))
	pad_bot := pad_x
	hdr_h := math.round(18 * m.scale)
	close_sz := math.round(18 * m.scale)

	drag_key, _ := key_from_string("##dp_drag", u32(key))
	close_id := frame_fmt(d.ctx, "##dp_close_%d", u32(key))
	// Register root box every frame so update_box_rect_from_cmd records its measured height for window resizing.
	_ = get_box(d.ctx, d.root_key, true)

	clay._OpenElementWithId(clay_id(d.root_key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = {left = pad_x, right = pad_x, top = pad_top, bottom = pad_bot},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_flush(d.ctx) ? p.bg_0 : p.bg_2,
		border          = {color = p.border_hover, width = clay.BorderAll(u16(max(m.border_width, 1)))},
	})

	// Keep drag region and close button as non-overlapping siblings so dragging never steals the close click.
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(hdr_h)},
			childGap        = u16(max(math.round(4 * m.scale), 3)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if clay.UI(clay_id(drag_key))({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				childGap        = u16(max(math.round(5 * m.scale), 3)),
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			icon(d.ctx, ICON_PIN, u16(max(math.round(11 * m.scale), 9)), p.text_muted, "")
			if len(title) > 0 {
				clay.TextDynamic(title, clay.TextElementConfig{
					textColor = p.text_secondary,
					fontSize  = m.font_size_xs,
					wrapMode  = .None,
				})
			}
		}
		if clicked(icon_button(d.ctx, close_id, ICON_X, .Ghost, close_sz, "x")) {
			open^ = false
			d.want_close = true
			parent.is_animating = true
		}
	}

	drag_sig := signal_from_key(d.ctx, drag_key, false)
	if pressed(drag_sig) && !d.want_close {
		gx, gy: f32
		_ = sdl3.GetGlobalMouseState(&gx, &gy)
		wx, wy: i32
		_ = sdl3.GetWindowPosition(d.window, &wx, &wy)
		d.drag_off_x = gx - f32(wx)
		d.drag_off_y = gy - f32(wy)
		d.dragging = true
		_ = sdl3.CaptureMouse(true)
		parent.is_animating = true
	}

	return d.ctx, true
}
// ============================================================================

Scroll_Area_State :: struct {
	scroll_y:    f32,
	content_h:   f32,
	mode:        Scroll_Mode, // .Inherit (zero) uses ctx.scroll_config.smooth
	wheel_step:  f32,         // <= 0 inherits ctx.scroll_config.wheel_step (logical px/notch)
	smooth_rate: f32,         // <= 0 inherits ctx.scroll_config.smooth_rate
}

@(private)
_scroll_area_end :: proc(ctx: ^Context, id: string, state: ^Scroll_Area_State, max_height: f32, opened: bool) {
	if !opened { return }
	clay._CloseElement() // sa_content
	clay._CloseElement() // sa_clip

	key, _ := key_from_string(id)
	clip_key, _ := key_from_string("##sa_clip", u32(key))
	sb_key, _ := key_from_string("##sa_sb", u32(key))
	clip_box := get_box(ctx, clip_key)

	m := metrics(ctx)
	p := palette(ctx)

	has_layout := clip_box != nil && rect_height(clip_box.rect) > 1.0
	view_h := has_layout ? rect_height(clip_box.rect) : 0
	content_h := has_layout ? state.content_h : 0
	max_scroll := max(content_h - view_h, 0)

	sb_col_w := math.round(10 * m.scale)
	if has_layout && max_scroll > 0.5 {
		sb_box := get_box(ctx, sb_key)
		sb_sig := signal_from_key(ctx, sb_key, false)
		if (pressed(sb_sig) || dragging(sb_sig)) && rect_height(sb_sig.rect) > 10 {
			t := clamp((ctx.input.pointer_pos.y - sb_sig.rect.y0) / rect_height(sb_sig.rect), 0, 1)
			clip_box.scroll_target_y = t * max_scroll
			clip_box.scroll_y = clip_box.scroll_target_y
			state.scroll_y = clip_box.scroll_y
		}

		sb_hot := sb_box != nil ? max(sb_box.hot_t, sb_box.active_t) : 0
		sb_w := (4.0 + sb_hot * 3.0) * m.scale
		sb_col := color_lerp(p.scrollbar, p.scrollbar_hover, sb_hot)
		sb_extra := alloc_extra(ctx, Draw_Extra{
			kind    = .Scrollbar_Body,
			t0      = sb_w,
			t1      = content_h > 0 ? view_h / content_h : 1.0,
			t2      = max_scroll > 0 ? clamp(state.scroll_y / max_scroll, 0, 1) : 0.0,
			color_a = sb_col,
		})

		ov_d := overlay_depth(ctx)
		sb_z: i16 = ov_d >= 2 ? 342 : (ov_d == 1 ? 335 : 15)
		if clay.UI(clay_id(sb_key))({
			layout = {sizing = {width = clay.SizingFixed(sb_col_w), height = clay.SizingFixed(view_h)}},
			floating = {
				attachTo           = .Parent,
				attachment         = {element = .RightTop, parent = .RightTop},
				clipTo             = .AttachedParent,
				pointerCaptureMode = .Capture,
				zIndex             = sb_z,
			},
			custom = {customData = sb_extra},
		}) {}
	}

	clay._CloseElement() // sa_outer
}

@(deferred_in_out = _scroll_area_end)
scroll_area :: proc(
	ctx: ^Context,
	id: string,
	state: ^Scroll_Area_State,
	max_height: f32 = 0,
) -> bool {
	key, _ := key_from_string(id)
	clip_key, _ := key_from_string("##sa_clip", u32(key))
	content_key, _ := key_from_string("##sa_content", u32(key))
	clip_sig := signal_from_key(ctx, clip_key, false, false, false, false)
	clip_box := get_box(ctx, clip_key)
	content_box := get_box(ctx, content_key)
	m := metrics(ctx)
	sa_pad := u16(max(math.ceil(m.focus_ring) + 1.0, math.round(3.0 * m.scale)))

	has_layout := clip_box != nil && rect_height(clip_box.rect) > 1.0
	if has_layout {
		sc := clay.GetScrollContainerData(clay_id(clip_key))
		view_h := (sc.found && sc.scrollContainerDimensions.height > 1.0) ? sc.scrollContainerDimensions.height : rect_height(clip_box.rect)
		measured_h := (content_box != nil && rect_height(content_box.rect) > 0.5) ? (rect_height(content_box.rect) + f32(sa_pad) * 2.0) : 0
		content_h := (sc.found && sc.contentDimensions.height > 0.5) ? sc.contentDimensions.height : (measured_h > 0 ? measured_h : clip_box.content_h)
		state.content_h = content_h
		clip_box.content_h = content_h
		max_scroll := max(content_h - view_h, 0)

		if math.abs(state.scroll_y - clip_box.scroll_y) > 0.5 {
			clip_box.scroll_target_y = clamp(state.scroll_y, 0, max_scroll)
			clip_box.scroll_y = clip_box.scroll_target_y
		}
		base_step := state.wheel_step > 0 ? state.wheel_step : (ctx.scroll_config.wheel_step > 0 ? ctx.scroll_config.wheel_step : 36.0)
		use_smooth := ctx.scroll_config.smooth
		switch state.mode {
		case .Smooth:  use_smooth = true
		case .Instant: use_smooth = false
		case .Inherit:
		}
		rate := state.smooth_rate > 0 ? state.smooth_rate : (ctx.scroll_config.smooth_rate > 0 ? ctx.scroll_config.smooth_rate : 22.0)

		if clip_sig.scroll_delta.y != 0 && max_scroll > 0 && !point_in_wheel_capture(ctx, ctx.input.pointer_pos) {
			step := math.round(base_step * m.scale)
			clip_box.scroll_target_y = clamp(clip_box.scroll_target_y - clip_sig.scroll_delta.y * step, 0, max_scroll)
		}
		clip_box.scroll_target_y = clamp(clip_box.scroll_target_y, 0, max_scroll)
		step_scroll_value(ctx, &clip_box.scroll_y, clip_box.scroll_target_y, use_smooth, rate, 0.5)
		clip_box.scroll_y = clamp(clip_box.scroll_y, 0, max_scroll)
		state.scroll_y = clip_box.scroll_y
	} else {
		state.content_h = 0
		state.scroll_y = max(state.scroll_y, 0)
		if clip_box != nil {
			clip_box.content_h = 0
			clip_box.scroll_y = state.scroll_y
			clip_box.scroll_target_y = state.scroll_y
		}
		ctx.is_animating = true
	}

	target_h := math.round(max_height * m.scale)
	min_h := (has_layout && state.content_h > 1.0) ? min(math.ceil(state.content_h), target_h) : target_h
	outer_h := max_height > 0 ? clay.SizingFit({min = min_h, max = target_h}) : clay.SizingGrow()
	clip_h := max_height > 0 ? clay.SizingFit({min = min_h, max = target_h}) : clay.SizingGrow()

	clay._OpenElementWithId(clay_id(key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = outer_h},
			layoutDirection = .LeftToRight,
		},
	})

	clay._OpenElementWithId(clay_id(clip_key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clip_h},
			padding         = clay.PaddingAll(sa_pad),
			layoutDirection = .TopToBottom,
		},
		clip = {vertical = true, childOffset = {0, -state.scroll_y}},
	})

	// Track inner height directly because Clay caps scrollContainerDatas at 10 containers.
	clay._OpenElementWithId(clay_id(content_key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(m.gap),
			layoutDirection = .TopToBottom,
		},
	})
	return true
}

// ============================================================================
// Title Bar
// ============================================================================

Title_Bar_Action :: enum {
	None,
	Drag,
	Minimize,
	Toggle_Maximize,
	Close,
}

title_bar :: proc(
	ctx: ^Context,
	id: string,
	title: string,
	icon_tex: Texture_Handle = TEXTURE_INVALID,
	maximized: bool = false,
	auto_hide: bool = false,
	animate: bool = true,
) -> Title_Bar_Action {
	action := Title_Bar_Action.None
	key, _ := key_from_string(id)
	bar_box := get_box(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Title Bar") }
	m := metrics(ctx)
	p := palette(ctx)

	h := math.round(32 * m.scale)
	reveal_t: f32 = 1.0

	if auto_hide && bar_box != nil {
		if ctx.frame_index <= 1 && bar_box.toggle_t == 0 {
			bar_box.toggle_t = 0
		}
		edge_zone := math.round(8 * m.scale)
		keep_zone := h + math.round(6 * m.scale)
		zone_y := bar_box.toggle_t > 0.1 ? keep_zone : edge_zone
		in_zone :: proc(pos: [2]f32, win_w, zy: f32) -> bool {
			return pos.x >= 0 && pos.x <= win_w && pos.y >= 0 && pos.y <= zy
		}
		want_show := in_zone(ctx.input.pointer_pos, ctx.window_w, zone_y) ||
			(ctx.input.mouse_pressed[0] && in_zone(input_press_pos(ctx, 0), ctx.window_w, zone_y)) ||
			(ctx.input.mouse_released[0] && in_zone(input_release_pos(ctx, 0), ctx.window_w, zone_y))
		if animate {
			anim_towards(ctx, &bar_box.toggle_t, want_show ? 1.0 : 0.0, 14.0)
		} else {
			bar_box.toggle_t = want_show ? 1.0 : 0.0
		}
		reveal_t = bar_box.toggle_t
		if reveal_t < 0.02 {
			ctx.title_bar_drag_rect = {}
			return .None
		}
	}

	off_y := auto_hide ? -math.round(h * (1.0 - reveal_t)) : 0
	if auto_hide {
		tb_rect := Rect{0, off_y, ctx.window_w, off_y + h}
		if rect_width(tb_rect) > 1 && tb_rect.y1 > 0 {
			register_blacklist_rect(ctx, tb_rect, overlay_depth(ctx) + 1)
		}
		push_overlay(ctx, true)
	}
	defer if auto_hide { pop_overlay(ctx) }

	drag_key, _ := key_from_string("##tb_drag", u32(key))
	min_key, _ := key_from_string("##tb_min", u32(key))
	max_key, _ := key_from_string("##tb_max", u32(key))
	cls_key, _ := key_from_string("##tb_cls", u32(key))

	btn_w := math.round(40 * m.scale)
	if auto_hide && reveal_t > 0.5 {
		seed_tb_rect :: proc(ctx: ^Context, k: Key, r: Rect) {
			b := get_box(ctx, k, true)
			if b != nil && rect_width(b.clipped_rect) <= 1.0 {
				b.rect = r
				b.clipped_rect = r
			}
		}
		drag_w := max(ctx.window_w - btn_w * 3, 0)
		seed_tb_rect(ctx, drag_key, {0, off_y, drag_w, off_y + h})
		seed_tb_rect(ctx, min_key, {drag_w, off_y, drag_w + btn_w, off_y + h})
		seed_tb_rect(ctx, max_key, {drag_w + btn_w, off_y, drag_w + btn_w * 2, off_y + h})
		seed_tb_rect(ctx, cls_key, {drag_w + btn_w * 2, off_y, ctx.window_w, off_y + h})
	}

	drag_sig := signal_from_key(ctx, drag_key, false)
	if hovering(drag_sig) {
		ctx.want_hand = false
	}
	drag_box := get_box(ctx, drag_key, false)
	if drag_box != nil && rect_width(drag_box.rect) > 1 && (auto_hide || rect_width(ctx.title_bar_drag_rect) <= 1) {
		ctx.title_bar_drag_rect = drag_box.rect
	}
	if double_clicked(drag_sig) {
		action = .Toggle_Maximize
	} else if pressed(drag_sig) || dragging(drag_sig) {
		action = .Drag
	}

	min_sig := signal_from_key(ctx, min_key, false)
	max_sig := signal_from_key(ctx, max_key, false)
	cls_sig := signal_from_key(ctx, cls_key, false)

	min_box := get_box(ctx, min_key)
	max_box := get_box(ctx, max_key)
	cls_box := get_box(ctx, cls_key)

	if clicked(min_sig) { action = .Minimize }
	if clicked(max_sig) { action = .Toggle_Maximize }
	if clicked(cls_sig) { action = .Close }

	icon_sz := math.round(16 * m.scale)
	glyph_sz := u16(max(math.round(14 * m.scale), 11))
	pad_l := u16(max(math.round(10 * m.scale), 8))

	cfg := clay.ElementDeclaration{
		layout = {
			sizing          = {width = auto_hide ? clay.SizingFixed(ctx.window_w) : clay.SizingGrow(), height = clay.SizingFixed(h)},
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_1,
		border          = {color = p.border_subtle, width = {bottom = u16(m.border_width)}},
	}
	if auto_hide {
		cfg.floating = {
			attachTo           = .Root,
			attachment         = {element = .LeftTop, parent = .LeftTop},
			offset             = {0, -math.round(h * (1.0 - reveal_t))},
			zIndex             = 180,
			pointerCaptureMode = .Capture,
		}
		cfg.userData = alloc_extra(ctx, Draw_Extra{
			kind         = .Rect_Decor,
			has_shadow   = true,
			shadow_color = p.shadow,
			shadow_soft  = m.shadow_softness * 0.8,
			shadow_off_y = math.round(4 * m.scale),
		})
	}

	if clay.UI(clay_id(key))(cfg) {
		if clay.UI(clay_id(drag_key))({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				padding         = {left = pad_l, right = pad_l},
				childGap        = u16(max(math.round(8 * m.scale), 6)),
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			if icon_tex != TEXTURE_INVALID {
				image(ctx, frame_fmt(ctx, "##tb_ico_%d", u32(key)), icon_tex, icon_sz, icon_sz, m.radius_sm)
			}
			clay.TextDynamic(title, clay.TextElementConfig{
				textColor = p.text_primary,
				fontSize  = m.font_size_sm,
			})
		}

		min_hot := min_box != nil ? min_box.hot_t : 0
		max_hot := max_box != nil ? max_box.hot_t : 0
		cls_hot := cls_box != nil ? cls_box.hot_t : 0

		if clay.UI(clay_id(min_key))({
			layout = {
				sizing         = {width = clay.SizingFixed(btn_w), height = clay.SizingGrow()},
				childAlignment = {x = .Center, y = .Center},
			},
			backgroundColor = color_alpha(p.bg_control_hover, min_hot),
		}) {
			icon(ctx, ICON_MINUS, glyph_sz, min_hot > 0.2 ? p.text_primary : p.text_secondary, "-")
		}

		if clay.UI(clay_id(max_key))({
			layout = {
				sizing         = {width = clay.SizingFixed(btn_w), height = clay.SizingGrow()},
				childAlignment = {x = .Center, y = .Center},
			},
			backgroundColor = color_alpha(p.bg_control_hover, max_hot),
		}) {
			icon(ctx, maximized ? ICON_COPY : ICON_SQUARE, u16(max(glyph_sz - 1, 10)), max_hot > 0.2 ? p.text_primary : p.text_secondary, "[]")
		}

		cls_bg := color_alpha(p.danger, cls_hot)
		cls_fg := color_lerp(p.text_secondary, {0.98, 0.98, 0.99, 1.0}, cls_hot)
		if clay.UI(clay_id(cls_key))({
			layout = {
				sizing         = {width = clay.SizingFixed(btn_w), height = clay.SizingGrow()},
				childAlignment = {x = .Center, y = .Center},
			},
			backgroundColor = cls_bg,
		}) {
			icon(ctx, ICON_X, glyph_sz, cls_fg, "x")
		}
	}

	return action
}

// ============================================================================
// Color Picker
// ============================================================================

@(private)
parse_hex_rgb :: proc(s: string) -> (val: u32, ok: bool) {
	t := strings.trim_space(s)
	if len(t) > 0 && t[0] == '#' {
		t = t[1:]
	} else if len(t) > 2 && t[0] == '0' && (t[1] == 'x' || t[1] == 'X') {
		t = t[2:]
	}
	if len(t) != 6 && len(t) != 3 {
		return 0, false
	}
	res: u32 = 0
	for i := 0; i < len(t); i += 1 {
		c := t[i]
		nib: u32
		switch c {
		case '0'..='9': nib = u32(c - '0')
		case 'a'..='f': nib = u32(c - 'a' + 10)
		case 'A'..='F': nib = u32(c - 'A' + 10)
		case: return 0, false
		}
		if len(t) == 3 {
			res = (res << 8) | (nib << 4) | nib
		} else {
			res = (res << 4) | nib
		}
	}
	return res, true
}

@(private)
parse_color_triplet :: proc(s: string) -> (vals: [3]f32, ok: bool) {
	n := 0
	i := 0
	for i < len(s) && n < 3 {
		for i < len(s) && (s[i] == ' ' || s[i] == '\t' || s[i] == ',' || s[i] == '%' || s[i] == '/') {
			i += 1
		}
		if i >= len(s) { break }
		start := i
		if s[i] == '-' || s[i] == '+' { i += 1 }
		has_digit := false
		has_dot := false
		for i < len(s) {
			ch := s[i]
			if ch >= '0' && ch <= '9' {
				has_digit = true
				i += 1
			} else if ch == '.' && !has_dot {
				has_dot = true
				i += 1
			} else {
				break
			}
		}
		if !has_digit { return {}, false }
		// Parse float manually without importing strconv
		tok := s[start:i]
		sign: f32 = 1.0
		k := 0
		if tok[0] == '-' { sign = -1.0; k = 1 } else if tok[0] == '+' { k = 1 }
		v: f32 = 0
		frac: f32 = 0
		frac_div: f32 = 1
		in_frac := false
		for ; k < len(tok); k += 1 {
			if tok[k] == '.' {
				in_frac = true
			} else if !in_frac {
				v = v * 10.0 + f32(tok[k] - '0')
			} else {
				frac = frac * 10.0 + f32(tok[k] - '0')
				frac_div *= 10.0
			}
		}
		vals[n] = sign * (v + frac / frac_div)
		n += 1
	}
	for i < len(s) {
		ch := s[i]
		if ch != ' ' && ch != '\t' && ch != '%' && ch != ')' {
			return {}, false
		}
		i += 1
	}
	return vals, n == 3
}

@(private)
parse_single_float :: proc(s: string) -> (val: f32, ok: bool) {
	t := strings.trim_space(s)
	if len(t) == 0 { return 0, false }
	if t[len(t) - 1] == '%' {
		t = strings.trim_space(t[:len(t) - 1])
	}
	if len(t) == 0 { return 0, false }
	sign: f32 = 1.0
	i := 0
	if t[0] == '-' { sign = -1.0; i = 1 } else if t[0] == '+' { i = 1 }
	v: f32 = 0
	frac: f32 = 0
	frac_div: f32 = 1
	in_frac := false
	has_digit := false
	for ; i < len(t); i += 1 {
		ch := t[i]
		if ch >= '0' && ch <= '9' {
			has_digit = true
			if !in_frac {
				v = v * 10.0 + f32(ch - '0')
			} else {
				frac = frac * 10.0 + f32(ch - '0')
				frac_div *= 10.0
			}
		} else if ch == '.' && !in_frac {
			in_frac = true
		} else {
			return 0, false
		}
	}
	return sign * (v + frac / frac_div), has_digit
}

@(private)
parse_color_input :: proc(s: string, active_fmt: int) -> (val: u32, ok: bool) {
	t := strings.trim_space(s)
	if len(t) == 0 { return 0, false }
	if hex_v, hex_ok := parse_hex_rgb(t); hex_ok {
		return hex_v, true
	}
	lower := strings.to_lower(t, context.temp_allocator)
	mode := active_fmt
	inner := lower
	if strings.has_prefix(lower, "rgb(") && strings.has_suffix(lower, ")") {
		mode = 1
		inner = lower[4 : len(lower) - 1]
	} else if strings.has_prefix(lower, "hsl(") && strings.has_suffix(lower, ")") {
		mode = 2
		inner = lower[4 : len(lower) - 1]
	} else if strings.has_prefix(lower, "hsv(") && strings.has_suffix(lower, ")") {
		mode = 3
		inner = lower[4 : len(lower) - 1]
	} else if strings.has_prefix(lower, "oklch(") && strings.has_suffix(lower, ")") {
		mode = 4
		inner = lower[6 : len(lower) - 1]
	} else if strings.has_prefix(lower, "hwb(") && strings.has_suffix(lower, ")") {
		mode = 5
		inner = lower[4 : len(lower) - 1]
	} else if active_fmt == 0 {
		return 0, false
	}
	vals, v_ok := parse_color_triplet(inner)
	if !v_ok { return 0, false }
	switch mode {
	case 1:
		r := u32(math.round(clamp(vals[0], 0, 255)))
		g := u32(math.round(clamp(vals[1], 0, 255)))
		b := u32(math.round(clamp(vals[2], 0, 255)))
		return (r << 16) | (g << 8) | b, true
	case 2:
		return hsl_to_hex(vals[0], clamp(vals[1], 0, 100) / 100.0, clamp(vals[2], 0, 100) / 100.0), true
	case 3:
		return hsv_to_hex(vals[0], clamp(vals[1], 0, 100) / 100.0, clamp(vals[2], 0, 100) / 100.0), true
	case 4:
		l := vals[0] > 1.0 ? clamp(vals[0], 0, 100) / 100.0 : clamp(vals[0], 0, 1)
		c := clamp(vals[1], 0, 0.40)
		return oklch_to_hex({l, c, vals[2] * (math.PI / 180.0)}), true
	case 5:
		return hwb_to_hex(vals[0], clamp(vals[1], 0, 100) / 100.0, clamp(vals[2], 0, 100) / 100.0), true
	}
	return 0, false
}

format_color :: proc(ctx: ^Context, hex: u32, fmt_idx: int = -1, fallback_hue: f32 = 0) -> string {
	f := fmt_idx >= 0 ? fmt_idx : ctx.color_format
	h_clean := hex & 0xFFFFFF
	switch f {
	case 1:
		r := (h_clean >> 16) & 0xFF
		g := (h_clean >> 8) & 0xFF
		b := h_clean & 0xFF
		return frame_fmt(ctx, "rgb(%d, %d, %d)", r, g, b)
	case 2:
		h, s, l := hex_to_hsl(h_clean)
		if s < 0.001 { h = fallback_hue }
		return frame_fmt(ctx, "hsl(%d, %d%%, %d%%)", int(math.round(h)) % 360, int(math.round(s * 100)), int(math.round(l * 100)))
	case 3:
		h, s, v := hex_to_hsv(h_clean)
		if s < 0.001 { h = fallback_hue }
		return frame_fmt(ctx, "hsv(%d, %d%%, %d%%)", int(math.round(h)) % 360, int(math.round(s * 100)), int(math.round(v * 100)))
	case 4:
		lch := hex_to_oklch(h_clean)
		deg := lch.c < 0.001 ? fallback_hue : math.mod(lch.h * (180.0 / math.PI) + 360.0, 360.0)
		return frame_fmt(ctx, "oklch(%.1f%% %.3f %.0f)", lch.l * 100.0, lch.c, deg)
	case 5:
		h, w, bl := hex_to_hwb(h_clean)
		if w + bl >= 0.999 { h = fallback_hue }
		return frame_fmt(ctx, "hwb(%d %d%% %d%%)", int(math.round(h)) % 360, int(math.round(w * 100)), int(math.round(bl * 100)))
	}
	return frame_fmt(ctx, "#%06X", h_clean)
}

@(private)
color_format_sample :: proc(fmt_idx: int) -> string {
	switch fmt_idx {
	case 1: return "rgb(255, 255, 255)"
	case 2: return "hsl(360, 100%, 100%)"
	case 3: return "hsv(360, 100%, 100%)"
	case 4: return "oklch(100.0% 0.400 360)"
	case 5: return "hwb(360 100% 100%)"
	}
	return "#FFFFFF"
}

@(private)
slider_mode_to_fmt :: proc(slider_mode: int) -> int {
	switch slider_mode {
	case 0: return 4 // OKLCH
	case 1: return 5 // HWB
	case 2: return 2 // HSL
	case 3: return 3 // HSV
	case 4: return 1 // RGB
	}
	return 3
}

@(private)
fmt_to_slider_mode :: proc(fmt_idx: int, cur_mode: int) -> int {
	switch fmt_idx {
	case 1: return 4 // RGB
	case 2: return 2 // HSL
	case 3: return 3 // HSV
	case 4: return 0 // OKLCH
	case 5: return 1 // HWB
	}
	return clamp(cur_mode, 0, 4)
}

@(private)
Color_Channel_Spec :: struct {
	min_v:    f32,
	max_v:    f32,
	step:     f32,
	decimals: int,
}

@(private)
color_mode_specs :: proc(mode: int) -> [3]Color_Channel_Spec {
	switch mode {
	case 0: // OKLCH: L (0..100), C (0..0.40), H (0..360)
		return {{0, 100, 1.0, 1}, {0, 0.40, 0.005, 3}, {0, 360, 1.0, 0}}
	case 1: // HWB: H (0..360), W (0..100), B (0..100)
		return {{0, 360, 1.0, 0}, {0, 100, 1.0, 1}, {0, 100, 1.0, 1}}
	case 2: // HSL: H (0..360), S (0..100), L (0..100)
		return {{0, 360, 1.0, 0}, {0, 100, 1.0, 1}, {0, 100, 1.0, 1}}
	case 3: // HSV: H (0..360), S (0..100), V (0..100)
		return {{0, 360, 1.0, 0}, {0, 100, 1.0, 1}, {0, 100, 1.0, 1}}
	case 4: // RGB: R, G, B (0..255)
		return {{0, 255, 1.0, 0}, {0, 255, 1.0, 0}, {0, 255, 1.0, 0}}
	}
	return {{0, 360, 1.0, 0}, {0, 100, 1.0, 1}, {0, 100, 1.0, 1}}
}

@(private)
hex_to_mode_channels :: proc(hex: u32, mode: int, fallback_hue: f32) -> [3]f32 {
	h_clean := hex & 0xFFFFFF
	switch mode {
	case 0: // OKLCH
		lch := hex_to_oklch(h_clean)
		deg := lch.c < 0.001 ? fallback_hue : math.mod(lch.h * (180.0 / math.PI) + 360.0, 360.0)
		return {lch.l * 100.0, clamp(lch.c, 0, 0.40), deg}
	case 1: // HWB
		h, w, bl := hex_to_hwb(h_clean)
		if w + bl >= 0.999 { h = fallback_hue }
		return {h, w * 100.0, bl * 100.0}
	case 2: // HSL
		h, s, l := hex_to_hsl(h_clean)
		if s < 0.001 { h = fallback_hue }
		return {h, s * 100.0, l * 100.0}
	case 3: // HSV
		h, s, v := hex_to_hsv(h_clean)
		if s < 0.001 { h = fallback_hue }
		return {h, s * 100.0, v * 100.0}
	case 4: // RGB
		return {f32((h_clean >> 16) & 0xFF), f32((h_clean >> 8) & 0xFF), f32(h_clean & 0xFF)}
	}
	return {}
}

@(private)
mode_channels_to_srgb :: proc(mode: int, ch: [3]f32) -> [4]f32 {
	switch mode {
	case 0: // OKLCH
		return oklch_to_srgb({clamp(ch[0], 0, 100) / 100.0, clamp(ch[1], 0, 0.40), ch[2] * (math.PI / 180.0)})
	case 1: // HWB
		return hwb_to_srgb(ch[0], clamp(ch[1], 0, 100) / 100.0, clamp(ch[2], 0, 100) / 100.0)
	case 2: // HSL
		return hsl_to_srgb(ch[0], clamp(ch[1], 0, 100) / 100.0, clamp(ch[2], 0, 100) / 100.0)
	case 3: // HSV
		return hsv_to_srgb(ch[0], clamp(ch[1], 0, 100) / 100.0, clamp(ch[2], 0, 100) / 100.0)
	case 4: // RGB
		return {clamp(ch[0], 0, 255) / 255.0, clamp(ch[1], 0, 255) / 255.0, clamp(ch[2], 0, 255) / 255.0, 1.0}
	}
	return {0, 0, 0, 1}
}

@(private)
mode_channels_to_hex :: proc(mode: int, ch: [3]f32) -> u32 {
	return srgb_to_hex(mode_channels_to_srgb(mode, ch))
}

@(private)
format_mode_channels :: proc(ctx: ^Context, mode: int, ch: [3]f32) -> string {
	switch mode {
	case 0:
		return frame_fmt(ctx, "oklch(%.1f%% %.3f %.0f)", ch[0], ch[1], math.mod(ch[2] + 360.0, 360.0))
	case 1:
		return frame_fmt(ctx, "hwb(%.0f %.1f%% %.1f%%)", math.mod(ch[0] + 360.0, 360.0), ch[1], ch[2])
	case 2:
		return frame_fmt(ctx, "hsl(%.0f, %.1f%%, %.1f%%)", math.mod(ch[0] + 360.0, 360.0), ch[1], ch[2])
	case 3:
		return frame_fmt(ctx, "hsv(%.0f, %.1f%%, %.1f%%)", math.mod(ch[0] + 360.0, 360.0), ch[1], ch[2])
	case 4:
		return frame_fmt(ctx, "rgb(%.0f, %.0f, %.0f)", ch[0], ch[1], ch[2])
	}
	return ""
}

@(private)
format_channel_num :: proc(ctx: ^Context, val: f32, decimals: int) -> string {
	switch decimals {
	case 0: return frame_fmt(ctx, "%d", int(math.round(val)))
	case 1: return frame_fmt(ctx, "%.1f", val)
	case 3: return frame_fmt(ctx, "%.3f", val)
	}
	return frame_fmt(ctx, "%.2f", val)
}

@(private)
color_history_reset :: proc(ctx: ^Context, owner: Key, initial_hex: u32) {
	ctx.color_history[0] = initial_hex & 0xFFFFFF
	ctx.color_history_count = 1
	ctx.color_history_idx = 0
	ctx.color_history_owner = owner
	ctx.color_drag_pushed = false
}

@(private)
color_history_push :: proc(ctx: ^Context, new_hex: u32, coalesce: bool = false) {
	h := new_hex & 0xFFFFFF
	if ctx.color_history_count <= 0 {
		ctx.color_history[0] = h
		ctx.color_history_count = 1
		ctx.color_history_idx = 0
		return
	}
	if ctx.color_history[ctx.color_history_idx] == h {
		return
	}
	if coalesce && ctx.color_history_idx > 0 {
		ctx.color_history[ctx.color_history_idx] = h
		ctx.color_history_count = ctx.color_history_idx + 1
		return
	}
	ctx.color_history_count = ctx.color_history_idx + 1
	if ctx.color_history_count >= COLOR_HISTORY_CAP {
		mem.copy(&ctx.color_history[0], &ctx.color_history[1], (COLOR_HISTORY_CAP - 1) * size_of(u32))
		ctx.color_history_count = COLOR_HISTORY_CAP - 1
		ctx.color_history_idx = ctx.color_history_count - 1
	}
	ctx.color_history[ctx.color_history_count] = h
	ctx.color_history_idx = ctx.color_history_count
	ctx.color_history_count += 1
}

@(private)
sync_color_picker_edits :: proc(ctx: ^Context, owner: Key, cur_hex: u32, mode: int, ch: [3]f32, skip_edit: Key = 0) {
	specs := color_mode_specs(mode)
	hex_key, _ := key_from_string(frame_fmt(ctx, "##cp_hex_%d", u32(owner)))
	fmt_key, _ := key_from_string(frame_fmt(ctx, "##cp_fmt_ed_%d", u32(owner)))
	if skip_edit != hex_key {
		line_edit_set(&ctx.color_hex_edit, frame_fmt(ctx, "#%06X", cur_hex & 0xFFFFFF))
	}
	if skip_edit != fmt_key {
		line_edit_set(&ctx.color_fmt_edit, format_mode_channels(ctx, mode, ch))
	}
	for i := 0; i < 3; i += 1 {
		ch_key, _ := key_from_string(frame_fmt(ctx, "##cp_ch_ed_%d_%d", u32(owner), i))
		if skip_edit != ch_key {
			line_edit_set(&ctx.color_ch_edits[i], format_channel_num(ctx, ch[i], specs[i].decimals))
		}
	}
}

@(private)
fill_color_grad_stops :: proc(ctx: ^Context, mode: int, ch: [3]f32) {
	specs := color_mode_specs(mode)
	for c_idx := 0; c_idx < 3; c_idx += 1 {
		sp := specs[c_idx]
		for i := 0; i < 13; i += 1 {
			t := f32(i) / 12.0
			sample := ch
			sample[c_idx] = sp.min_v + (sp.max_v - sp.min_v) * t
			ctx.color_grad_stops[c_idx][i] = mode_channels_to_srgb(mode, sample)
		}
	}
}

@(private)
color_picker_body :: proc(
	ui_ctx: ^Context,
	state_ctx: ^Context,
	key: Key,
	trig_box: ^Box_State,
	hex_color: ^u32,
	cur_hex: ^u32,
	changed: ^bool,
	ed_active: ^bool,
) {
	m := metrics(ui_ctx)
	p := palette(ui_ctx)

	if state_ctx.color_channels_mode != state_ctx.color_slider_mode || state_ctx.color_channels_hex != cur_hex^ {
		fallback_h := trig_box != nil ? trig_box.hsv.x : 0
		state_ctx.color_channels = hex_to_mode_channels(cur_hex^, state_ctx.color_slider_mode, fallback_h)
		state_ctx.color_channels_mode = state_ctx.color_slider_mode
		state_ctx.color_channels_hex = cur_hex^
		sync_color_picker_edits(state_ctx, key, cur_hex^, state_ctx.color_slider_mode, state_ctx.color_channels)
	}

	mode := clamp(state_ctx.color_slider_mode, 0, 4)
	specs := color_mode_specs(mode)
	ch := state_ctx.color_channels

	if state_ctx.color_history_owner != key || state_ctx.color_history_count <= 0 {
		color_history_reset(state_ctx, key, cur_hex^)
	}

	// Handle Ctrl+Z (Undo) and Ctrl+Y / Ctrl+Shift+Z (Redo) anywhere inside the open color picker
	for i := 0; i < ui_ctx.input.key_event_count; i += 1 {
		ev := &ui_ctx.input.key_events[i]
		ctrl := (.LCTRL in ev.mod) || (.RCTRL in ev.mod)
		shift := (.LSHIFT in ev.mod) || (.RSHIFT in ev.mod)
		if !ctrl || (ev.key != sdl3.K_Z && ev.key != sdl3.K_Y) {
			continue
		}
		is_redo := ev.key == sdl3.K_Y || shift
		ev.key = 0
		restored_ok := false
		restored_hex := cur_hex^
		if is_redo {
			if state_ctx.color_history_idx + 1 < state_ctx.color_history_count {
				state_ctx.color_history_idx += 1
				restored_hex = state_ctx.color_history[state_ctx.color_history_idx]
				restored_ok = true
			}
		} else {
			if state_ctx.color_history_idx > 0 {
				state_ctx.color_history_idx -= 1
				restored_hex = state_ctx.color_history[state_ctx.color_history_idx]
				restored_ok = true
			}
		}
		if restored_ok {
			hex_color^ = restored_hex
			cur_hex^ = restored_hex
			changed^ = true
			if trig_box != nil {
				nh, ns, nv := hex_to_hsv(restored_hex)
				if ns < 0.001 && trig_box.hsv_init {
					nh = trig_box.hsv.x
				}
				trig_box.hsv = {nh, ns, nv}
				trig_box.hsv_hex = restored_hex
				trig_box.hsv_init = true
			}
			fallback_h := trig_box != nil ? trig_box.hsv.x : 0
			ch = hex_to_mode_channels(restored_hex, mode, fallback_h)
			state_ctx.color_channels = ch
			state_ctx.color_channels_mode = mode
			state_ctx.color_channels_hex = restored_hex
			state_ctx.color_hex_owner = key
			sync_color_picker_edits(state_ctx, key, restored_hex, mode, ch)
		}
	}

	// Header row: color-space selector + screen eyedropper + popup always-on-top pin
	mode_labels := [5]string{"OKLCH", "HWB", "HSL", "HSV", "RGB"}
	fmt_id := frame_fmt(ui_ctx, "##cp_fmt_%d", u32(key))
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if segmented_control(ui_ctx, fmt_id, mode_labels[:], &state_ctx.color_slider_mode) {
			mode = clamp(state_ctx.color_slider_mode, 0, 4)
			if state_ctx.color_format != 0 {
				state_ctx.color_format = slider_mode_to_fmt(mode)
			}
			fallback_h := trig_box != nil ? trig_box.hsv.x : 0
			ch = hex_to_mode_channels(cur_hex^, mode, fallback_h)
			state_ctx.color_channels = ch
			state_ctx.color_channels_mode = mode
			state_ctx.color_channels_hex = cur_hex^
			specs = color_mode_specs(mode)
			sync_color_picker_edits(state_ctx, key, cur_hex^, mode, ch)
		}

		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}

		ed_copied := !ed_active^ && state_ctx.now_s < state_ctx.color_eyedropper_copied_until
		pick_id := frame_fmt(ui_ctx, "##cp_pick_%d", u32(key))
		pick_sig := icon_button(ui_ctx, pick_id, ed_copied ? ICON_CHECK : ICON_PIPETTE, ed_active^ ? .Primary : .Secondary, m.control_h, "P")
		if hovering(pick_sig) {
			tooltip(
				ui_ctx,
				pick_sig.key,
				ed_active^ ? "Click anywhere on screen to pick & copy (Esc / Right-click to cancel)" : (ed_copied ? "Color picked & copied to clipboard" : "Pick color from anywhere on screen & copy"),
			)
		}
		if clicked(pick_sig) {
			if ed_active^ {
				eyedropper_stop()
				state_ctx.color_eyedropper_owner = 0
				ed_active^ = false
			} else if eyedropper_start() {
				state_ctx.color_eyedropper_owner = key
				state_ctx.color_eyedropper_preview = cur_hex^
				state_ctx.is_animating = true
				ed_active^ = true
			}
		}

		pin_id := frame_fmt(ui_ctx, "##cp_pin_%d", u32(key))
		_ = pin_button(ui_ctx, pin_id, &state_ctx.color_picker_on_top, .Popup, m.control_h, nil, "Float color picker on top of all windows", "Color picker pinned on top (click to dock)")
	}

	mod := sdl3.GetModState()
	shift_held := (.LSHIFT in mod) || (.RSHIFT in mod)
	bar_pad_x := math.round(6.0 * m.scale)
	row_h := math.round(30 * m.scale)
	row_gap := u16(max(math.round(6 * m.scale), 4))
	preview_w := math.round(126 * m.scale)
	preview_h := row_h * 3 + f32(row_gap) * 2
	num_w := math.round(88 * m.scale)
	spin_w := math.round(20 * m.scale)

	apply_channel_change :: proc(
		state_ctx: ^Context,
		owner: Key,
		trig_box: ^Box_State,
		hex_color: ^u32,
		cur_hex: ^u32,
		changed: ^bool,
		mode: int,
		ch: ^[3]f32,
		skip_edit: Key = 0,
		coalesce_history: bool = false,
		preserve_hex: bool = false,
	) {
		if !preserve_hex {
			new_hex := mode_channels_to_hex(mode, ch^)
			if new_hex != cur_hex^ {
				hex_color^ = new_hex
				cur_hex^ = new_hex
				changed^ = true
				color_history_push(state_ctx, new_hex, coalesce_history)
			}
		}
		state_ctx.color_channels = ch^
		state_ctx.color_channels_mode = mode
		state_ctx.color_channels_hex = cur_hex^
		if trig_box != nil {
			nh, ns, nv := hex_to_hsv(cur_hex^)
			if mode == 1 || mode == 2 || mode == 3 {
				nh = ch[0]
			} else if mode == 0 {
				nh = ch[2]
			} else if ns < 0.001 && trig_box.hsv_init {
				nh = trig_box.hsv.x
			}
			trig_box.hsv = {nh, ns, nv}
			trig_box.hsv_hex = cur_hex^
			trig_box.hsv_init = true
		}
		state_ctx.color_hex_owner = owner
		sync_color_picker_edits(state_ctx, owner, cur_hex^, mode, ch^, skip_edit)
	}

	bar_keys: [3]Key
	for i := 0; i < 3; i += 1 {
		bar_keys[i], _ = key_from_string(frame_fmt(ui_ctx, "##cp_bar_%d", i), u32(key))
		bar_sig := signal_from_key(ui_ctx, bar_keys[i], false)
		if rect_width(bar_sig.rect) > 1 {
			register_wheel_capture_rect(ui_ctx, bar_sig.rect)
		}
		sp := specs[i]
		span := max(sp.max_v - sp.min_v, 0.0001)
		if (pressed(bar_sig) || dragging(bar_sig)) && rect_width(bar_sig.rect) > bar_pad_x * 2 + 1 {
			iw := rect_width(bar_sig.rect) - bar_pad_x * 2
			pos := pressed(bar_sig) ? input_press_pos(ui_ctx, 0) : ui_ctx.input.pointer_pos
			nv: f32
			if pressed(bar_sig) {
				state_ctx.color_drag_pushed = false
				nv = sp.min_v + clamp((pos.x - (bar_sig.rect.x0 + bar_pad_x)) / iw, 0, 1) * span
				ui_ctx.drag_start_val = nv
			} else if shift_held {
				nv = clamp(ui_ctx.drag_start_val + ((pos.x - ui_ctx.drag_start_mouse.x) / iw) * span * 0.2, sp.min_v, sp.max_v)
			} else {
				nv = sp.min_v + clamp((pos.x - (bar_sig.rect.x0 + bar_pad_x)) / iw, 0, 1) * span
				ui_ctx.drag_start_mouse = pos
				ui_ctx.drag_start_val = nv
			}
			ch[i] = nv
			prev_h := cur_hex^
			apply_channel_change(state_ctx, key, trig_box, hex_color, cur_hex, changed, mode, &ch, 0, state_ctx.color_drag_pushed)
			if cur_hex^ != prev_h {
				state_ctx.color_drag_pushed = true
			}
		} else if (.Mouse_Over in bar_sig.flags) && bar_sig.scroll_delta.y != 0 {
			step := sp.step * (shift_held ? 10.0 : 1.0)
			dir: f32 = bar_sig.scroll_delta.y > 0 ? 1.0 : -1.0
			ch[i] = clamp(ch[i] + dir * step, sp.min_v, sp.max_v)
			apply_channel_change(state_ctx, key, trig_box, hex_color, cur_hex, changed, mode, &ch)
		}
	}

	fill_color_grad_stops(ui_ctx, mode, ch)

	// Two-column body: Left = preview + hex, Right = 3 gradient sliders + numeric boxes + format bar
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(10 * m.scale), 8)),
			layoutDirection = .LeftToRight,
		},
	}) {
		// Left column: large preview swatch + #RRGGBB edit + copy
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingFixed(preview_w), height = clay.SizingFit()},
				childGap        = row_gap,
				layoutDirection = .TopToBottom,
			},
		}) {
			if ed_active^ {
				prev_c := hex_rgba(state_ctx.color_eyedropper_preview)
				lum := 0.2126 * prev_c.r + 0.7152 * prev_c.g + 0.0722 * prev_c.b
				lbl_c := lum > 0.52 ? hex_rgba(0x0D0D0F) : hex_rgba(0xF4F4F5)
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(preview_h)},
						layoutDirection = .TopToBottom,
					},
					cornerRadius = clay.CornerRadiusAll(m.radius_md),
					border       = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
				}) {
					if clay.UI()({
						layout = {
							sizing         = {width = clay.SizingGrow(), height = clay.SizingPercent(0.5)},
							childAlignment = {x = .Center, y = .Center},
						},
						backgroundColor = prev_c,
						cornerRadius    = {topLeft = m.radius_md, topRight = m.radius_md},
					}) {
						clay.TextDynamic(frame_fmt(ui_ctx, "#%06X", state_ctx.color_eyedropper_preview & 0xFFFFFF), clay.TextElementConfig{
							textColor = lbl_c,
							fontId    = FONT_ID_MONO,
							fontSize  = m.font_size_xs,
							wrapMode  = .None,
						})
					}
					if clay.UI()({
						layout          = {sizing = {width = clay.SizingGrow(), height = clay.SizingPercent(0.5)}},
						backgroundColor = hex_rgba(cur_hex^),
						cornerRadius    = {bottomLeft = m.radius_md, bottomRight = m.radius_md},
					}) {}
				}
			} else {
				if clay.UI()({
					layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(preview_h)}},
					backgroundColor = hex_rgba(cur_hex^),
					cornerRadius    = clay.CornerRadiusAll(m.radius_md),
					border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
				}) {}
			}

			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childGap        = u16(max(math.round(4 * m.scale), 3)),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
			}) {
				hex_id := frame_fmt(ui_ctx, "##cp_hex_%d", u32(key))
				hex_key, _ := key_from_string(hex_id)
				hex_sig := line_edit(ui_ctx, hex_id, &state_ctx.color_hex_edit, "#RRGGBB", 0, FONT_ID_MONO)
				if parsed, ok := parse_hex_rgb(line_edit_str(&state_ctx.color_hex_edit)); ok && parsed != cur_hex^ {
					hex_color^ = parsed
					cur_hex^ = parsed
					changed^ = true
					color_history_push(state_ctx, parsed)
					fallback_h := trig_box != nil ? trig_box.hsv.x : 0
					ch = hex_to_mode_channels(cur_hex^, mode, fallback_h)
					apply_channel_change(state_ctx, key, trig_box, hex_color, cur_hex, changed, mode, &ch, hex_key, false, true)
				} else if .Commit in hex_sig.flags {
					line_edit_set(&state_ctx.color_hex_edit, frame_fmt(ui_ctx, "#%06X", cur_hex^))
				}
				_ = copy_button(ui_ctx, frame_fmt(ui_ctx, "##cp_copy_hex_%d", u32(key)), frame_fmt(ui_ctx, "#%06X", cur_hex^), .Secondary)
			}
		}

		// Right column: 3 gradient sliders + numeric edit boxes with up/down arrows + active format string
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				childGap        = row_gap,
				layoutDirection = .TopToBottom,
			},
		}) {
			cur_srgb := hex_rgba(cur_hex^)
			for i := 0; i < 3; i += 1 {
				sp := specs[i]
				t_norm := clamp((ch[i] - sp.min_v) / max(sp.max_v - sp.min_v, 0.0001), 0, 1)
				bar_extra := alloc_extra(ui_ctx, Draw_Extra{
					kind      = .Color_Grad_Bar,
					cursor    = i,
					t0        = t_norm,
					top_color = p.slider_thumb,
					color_b   = p.border_default,
					color_c   = cur_srgb,
				})

				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
						childGap        = u16(max(math.round(8 * m.scale), 6)),
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
				}) {
					if clay.UI(clay_id(bar_keys[i]))({
						layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)}},
						custom = {customData = bar_extra},
					}) {}

					// Editable numeric value + stacked up/down arrows
					ch_ed_id := frame_fmt(ui_ctx, "##cp_ch_ed_%d_%d", u32(key), i)
					ch_ed_key, _ := key_from_string(ch_ed_id)
					up_key, _ := key_from_string(frame_fmt(ui_ctx, "##cp_ch_u_%d", i), u32(key))
					dn_key, _ := key_from_string(frame_fmt(ui_ctx, "##cp_ch_d_%d", i), u32(key))
					up_sig := signal_from_key(ui_ctx, up_key, false)
					dn_sig := signal_from_key(ui_ctx, dn_key, false)
					up_box := get_box(ui_ctx, up_key)
					dn_box := get_box(ui_ctx, dn_key)
					up_hot := up_box != nil ? up_box.hot_t : 0
					dn_hot := dn_box != nil ? dn_box.hot_t : 0

					step := sp.step * (shift_held ? 10.0 : 1.0)
					if clicked(up_sig) {
						ch[i] = clamp(ch[i] + step, sp.min_v, sp.max_v)
						apply_channel_change(state_ctx, key, trig_box, hex_color, cur_hex, changed, mode, &ch)
					} else if clicked(dn_sig) {
						ch[i] = clamp(ch[i] - step, sp.min_v, sp.max_v)
						apply_channel_change(state_ctx, key, trig_box, hex_color, cur_hex, changed, mode, &ch)
					}

					if clay.UI()({
						layout = {
							sizing          = {width = clay.SizingFixed(num_w), height = clay.SizingFixed(row_h)},
							childGap        = u16(max(math.round(3 * m.scale), 2)),
							childAlignment  = {y = .Center},
							layoutDirection = .LeftToRight,
						},
					}) {
						ed_sig := line_edit(ui_ctx, ch_ed_id, &state_ctx.color_ch_edits[i], "0", 0, FONT_ID_MONO)
						if rect_width(ed_sig.rect) > 1 {
							register_wheel_capture_rect(ui_ctx, ed_sig.rect)
						}
						if (.Mouse_Over in ed_sig.flags) && ed_sig.scroll_delta.y != 0 {
							dir: f32 = ed_sig.scroll_delta.y > 0 ? 1.0 : -1.0
							ch[i] = clamp(ch[i] + dir * step, sp.min_v, sp.max_v)
							apply_channel_change(state_ctx, key, trig_box, hex_color, cur_hex, changed, mode, &ch)
						} else if ui_ctx.text_edit_key == ch_ed_key {
							if parsed_v, ok := parse_single_float(line_edit_str(&state_ctx.color_ch_edits[i])); ok {
								clamped_v := clamp(parsed_v, sp.min_v, sp.max_v)
								if math.abs(clamped_v - ch[i]) > 0.0004 {
									ch[i] = clamped_v
									apply_channel_change(state_ctx, key, trig_box, hex_color, cur_hex, changed, mode, &ch, ch_ed_key)
								}
							}
							if .Commit in ed_sig.flags {
								line_edit_set(&state_ctx.color_ch_edits[i], format_channel_num(ui_ctx, ch[i], sp.decimals))
							}
						}

						if clay.UI()({
							layout = {
								sizing          = {width = clay.SizingFixed(spin_w), height = clay.SizingFixed(row_h)},
								layoutDirection = .TopToBottom,
							},
							backgroundColor = p.bg_input,
							cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
							border          = {color = p.border_default, width = clay.BorderOutside(u16(m.border_width))},
						}) {
							half_h := math.floor(row_h * 0.5)
							if clay.UI(clay_id(up_key))({
								layout          = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(half_h)}, childAlignment = {x = .Center, y = .Center}},
								backgroundColor = color_alpha(p.bg_3, up_hot),
								cornerRadius    = {topLeft = m.radius_sm, topRight = m.radius_sm},
							}) {
								icon(ui_ctx, ICON_CHEVRON_UP, u16(max(math.round(11 * m.scale), 9)), color_lerp(p.text_muted, p.text_primary, up_hot), "^")
							}
							if clay.UI(clay_id(dn_key))({
								layout          = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}, childAlignment = {x = .Center, y = .Center}},
								backgroundColor = color_alpha(p.bg_3, dn_hot),
								cornerRadius    = {bottomLeft = m.radius_sm, bottomRight = m.radius_sm},
							}) {
								icon(ui_ctx, ICON_CHEVRON_DOWN, u16(max(math.round(11 * m.scale), 9)), color_lerp(p.text_muted, p.text_primary, dn_hot), "v")
							}
						}
					}
				}
			}

			// Bottom active-format string + copy button
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childGap        = u16(max(math.round(4 * m.scale), 3)),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
			}) {
				fmt_ed_id := frame_fmt(ui_ctx, "##cp_fmt_ed_%d", u32(key))
				fmt_ed_key, _ := key_from_string(fmt_ed_id)
				active_fmt_idx := slider_mode_to_fmt(mode)
				fmt_sig := line_edit(ui_ctx, fmt_ed_id, &state_ctx.color_fmt_edit, "oklch(...)", 0, FONT_ID_MONO)
				if ui_ctx.text_edit_key == fmt_ed_key {
					if parsed, ok := parse_color_input(line_edit_str(&state_ctx.color_fmt_edit), active_fmt_idx); ok && parsed != cur_hex^ {
						hex_color^ = parsed
						cur_hex^ = parsed
						changed^ = true
						color_history_push(state_ctx, parsed)
						fallback_h := trig_box != nil ? trig_box.hsv.x : 0
						ch = hex_to_mode_channels(cur_hex^, mode, fallback_h)
						apply_channel_change(state_ctx, key, trig_box, hex_color, cur_hex, changed, mode, &ch, fmt_ed_key, false, true)
					} else if .Commit in fmt_sig.flags {
						line_edit_set(&state_ctx.color_fmt_edit, format_mode_channels(ui_ctx, mode, ch))
					}
				}
				_ = copy_button(ui_ctx, frame_fmt(ui_ctx, "##cp_copy_fmt_%d", u32(key)), format_mode_channels(ui_ctx, mode, ch), .Secondary)
			}
		}
	}
}

color_picker :: proc(
	ctx: ^Context,
	id: string,
	hex_color: ^u32,
	open: ^bool,
) -> bool {
	changed := false
	key, _ := key_from_string(id)
	trig_sig := signal_from_key(ctx, key)
	trig_box := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)

	cur_hex := hex_color^ & 0xFFFFFF
	if trig_box != nil && (!trig_box.hsv_init || trig_box.hsv_hex != cur_hex) {
		h, s, v := hex_to_hsv(cur_hex)
		if s < 0.001 && trig_box.hsv_init {
			h = trig_box.hsv.x
		}
		trig_box.hsv = {h, s, v}
		trig_box.hsv_hex = cur_hex
		trig_box.hsv_init = true
	}

	was_open := open^
	if clicked(trig_sig) {
		open^ = !open^
	}

	swatch_sz := math.round(18 * m.scale)
	hot_t := trig_box != nil ? trig_box.hot_t : 0
	bg := color_lerp(p.secondary_btn_bg, p.secondary_btn_hover, hot_t)
	brd := open^ ? p.border_hover : color_lerp(p.secondary_btn_border, p.border_hover, hot_t)
	pad_l := u16(max(math.round(8 * m.scale), 6))
	pad_r := u16(max(math.round(10 * m.scale), 8))
	gap_w := u16(max(math.round(8 * m.scale), 6))
	hsv_cur := trig_box != nil ? trig_box.hsv : [3]f32{0, 0, 1}
	sample_w := ctx.font != nil ? font_atlas_measure_string(ctx.font, color_format_sample(ctx.color_format), m.font_size_md, 0, FONT_ID_MONO).x : math.round(120 * m.scale)
	trig_w := math.ceil(f32(pad_l) + swatch_sz + f32(gap_w) + sample_w + f32(pad_r))

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(trig_w), height = clay.SizingFixed(m.control_h)},
			padding         = {left = pad_l, right = pad_r},
			childGap        = gap_w,
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = brd, width = clay.BorderOutside(u16(m.border_width))},
	}) {
		if clay.UI()({
			layout = {sizing = {width = clay.SizingFixed(swatch_sz), height = clay.SizingFixed(swatch_sz)}},
			backgroundColor = hex_rgba(cur_hex),
			cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
		}) {}
		clay.TextDynamic(format_color(ctx, cur_hex, ctx.color_format, hsv_cur.x), clay.TextElementConfig{
			textColor = p.text_primary,
			fontId    = FONT_ID_MONO,
			fontSize  = m.font_size_md,
			wrapMode  = .None,
		})
	}

	if open^ && (!was_open || ctx.color_hex_owner != key) {
		ctx.color_hex_owner = key
		color_history_reset(ctx, key, cur_hex)
		if ctx.color_format != 0 {
			ctx.color_slider_mode = fmt_to_slider_mode(ctx.color_format, ctx.color_slider_mode)
		}
		ctx.color_channels = hex_to_mode_channels(cur_hex, ctx.color_slider_mode, hsv_cur.x)
		ctx.color_channels_mode = ctx.color_slider_mode
		ctx.color_channels_hex = cur_hex
		sync_color_picker_edits(ctx, key, cur_hex, ctx.color_slider_mode, ctx.color_channels)
	}

	ed_active := ctx.color_eyedropper_owner == key
	ed_just_finished := false
	if ed_active {
		if !open^ {
			eyedropper_stop()
			ctx.color_eyedropper_owner = 0
			ed_active = false
		} else {
			ctx.is_animating = true
			esc_consumed := false
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
					ctx.input.key_events[i].key = 0
					esc_consumed = true
					break
				}
			}
			if !esc_consumed && ctx.detached.active && ctx.detached.ctx != nil {
				for i := 0; i < ctx.detached.ctx.input.key_event_count; i += 1 {
					if ctx.detached.ctx.input.key_events[i].key == sdl3.K_ESCAPE {
						ctx.detached.ctx.input.key_events[i].key = 0
						esc_consumed = true
						break
					}
				}
			}
			if esc_consumed {
				eyedropper_stop()
				ctx.color_eyedropper_owner = 0
				ed_active = false
				ed_just_finished = true
			} else {
				ed_ev, ed_hex := eyedropper_poll()
				switch ed_ev {
				case .Active:
					ctx.color_eyedropper_preview = ed_hex & 0xFFFFFF
				case .Picked:
					ctx.color_eyedropper_owner = 0
					ed_active = false
					ed_just_finished = true
					picked := ed_hex & 0xFFFFFF
					if picked != cur_hex {
						hex_color^ = picked
						cur_hex = picked
						changed = true
						color_history_push(ctx, picked)
					}
					picked_str := frame_fmt(ctx, "#%06X", picked)
					_ = sdl3.SetClipboardText(strings.clone_to_cstring(picked_str, context.temp_allocator))
					ctx.color_eyedropper_copied_until = ctx.now_s + 1.5
					if trig_box != nil {
						nh, ns, nv := hex_to_hsv(picked)
						if ns < 0.001 && trig_box.hsv_init {
							nh = trig_box.hsv.x
						}
						trig_box.hsv = {nh, ns, nv}
						trig_box.hsv_hex = picked
						trig_box.hsv_init = true
					}
					fallback_h := trig_box != nil ? trig_box.hsv.x : 0
					ctx.color_hex_owner = key
					ctx.color_channels = hex_to_mode_channels(picked, ctx.color_slider_mode, fallback_h)
					ctx.color_channels_mode = ctx.color_slider_mode
					ctx.color_channels_hex = picked
					sync_color_picker_edits(ctx, key, picked, ctx.color_slider_mode, ctx.color_channels)
				case .Cancelled:
					ctx.color_eyedropper_owner = 0
					ed_active = false
					ed_just_finished = true
				}
			}
		}
	}

	if open^ {
		ctx.color_picker_any_open = true
	}

	pop_id := frame_fmt(ctx, "##cp_pop_%d", u32(key))
	if open^ && ctx.color_picker_on_top {
		if pctx, pop_ok := detached_popup_begin(ctx, pop_id, key, open, 488, "Color Picker", !(ed_active || ed_just_finished)); pop_ok {
			color_picker_body(pctx, ctx, key, trig_box, hex_color, &cur_hex, &changed, &ed_active)
		}
	} else {
		if popover(ctx, pop_id, key, open, 488, .Auto, !(ed_active || ed_just_finished), false) {
			color_picker_body(ctx, ctx, key, trig_box, hex_color, &cur_hex, &changed, &ed_active)
		}
	}

	return changed
}

// ============================================================================
// Veil (Spoiler / Secret Reveal)
// ============================================================================

@(private)
_veil_end :: proc(
	ctx: ^Context,
	id: string,
	revealed: ^bool,
	hint: string = "Click to reveal",
	show_hide_btn: bool = false,
	open_ok: bool = true,
) {
	pop_disabled(ctx)
	if !open_ok { return }

	m := metrics(ctx)
	p := palette(ctx)
	key, _ := key_from_string(id)
	box := get_box(ctx, key, false)
	is_rev := revealed != nil ? revealed^ : true
	reveal_t := box != nil ? box.toggle_t : (is_rev ? 1.0 : 0.0)
	cover_alpha := clamp(1.0 - reveal_t, 0, 1)

	if cover_alpha > 0.01 {
		hot_t := box != nil ? box.hot_t : 0
		focus_t := box != nil ? box.focus_t : 0
		cov_key, _ := key_from_string("##veil_cov", u32(key))
		top_c := color_lerp(p.bg_2, p.bg_3, hot_t)
		bot_c := color_lerp(p.bg_1, p.bg_2, hot_t)
		top_c.a = 1.0
		bot_c.a = 1.0
		rest_brd := color_lerp(p.border_default, p.border_hover, hot_t)
		brd_c := focus_t > 0.01 ? color_lerp(rest_brd, p.focus_ring, focus_t) : rest_brd
		fg_c := color_lerp(p.text_muted, p.text_primary, hot_t)

		cov_extra := alloc_extra(ctx, Draw_Extra{
			kind         = .Veil_Cover,
			top_color    = top_c,
			color_a      = bot_c,
			color_b      = brd_c,
			color_c      = p.text_muted,
			color_d      = fg_c,
			corner_radii = {m.radius_md, m.radius_md, m.radius_md, m.radius_md},
			t0           = cover_alpha,
			t1           = focus_t,
			text         = frame_clone(ctx, hint),
			font_size    = m.font_size_sm,
		})

		cov_z: i16 = is_overlay(ctx) ? 320 : 20
		if clay.UI(clay_id(cov_key))({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
			floating = {
				attachTo           = .Parent,
				attachment         = {element = .LeftTop, parent = .LeftTop},
				clipTo             = .AttachedParent,
				pointerCaptureMode = is_rev ? .Passthrough : .Capture,
				zIndex             = cov_z,
			},
			custom = {customData = cov_extra},
		}) {}
	}

	clay._CloseElement() // veil_body

	if is_rev && show_hide_btn && revealed != nil {
		hide_id := frame_fmt(ctx, "##veil_hide_%d", u32(key))
		hsig := icon_button(ctx, hide_id, ICON_EYE_OFF, .Ghost, 0, "-")
		tooltip(ctx, hsig.key, "Hide")
		if clicked(hsig) {
			revealed^ = false
		}
	}

	clay._CloseElement() // veil_outer
}

@(deferred_in_out = _veil_end)
veil :: proc(
	ctx: ^Context,
	id: string,
	revealed: ^bool,
	hint: string = "Click to reveal",
	show_hide_btn: bool = false,
) -> bool {
	m := metrics(ctx)
	key, _ := key_from_string(id)
	body_key, _ := key_from_string("##veil_body", u32(key))
	is_rev := revealed != nil ? revealed^ : true

	box := get_box(ctx, key)
	if box != nil && !box.anim_init {
		box.toggle_t = is_rev ? 1.0 : 0.0
		box.anim_init = true
	}

	// Only capture pointer clicks while covered so revealed child widgets stay interactive.
	sig := signal_from_key(
		ctx,
		key,
		focusable  = !is_rev || !show_hide_btn,
		is_toggle  = true,
		toggle_val = is_rev,
		clickable  = !is_rev,
	)

	if revealed != nil && !is_disabled(ctx) {
		if !is_rev && clicked(sig) {
			revealed^ = true
		} else if is_rev && !show_hide_btn && ctx.focused_key == key && ctx.text_edit_key != key {
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				ev := ctx.input.key_events[i]
				if !ev.repeat && (ev.key == sdl3.K_RETURN || ev.key == sdl3.K_KP_ENTER || ev.key == sdl3.K_SPACE) {
					revealed^ = false
					break
				}
			}
		}
	}

	clay._OpenElementWithId(clay_id(key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	})

	clay._OpenElementWithId(clay_id(body_key))
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			layoutDirection = .TopToBottom,
		},
	})

	// Balanced unconditionally by pop_disabled in _veil_end.
	push_disabled(ctx, !is_rev)
	return true
}

// ============================================================================
// Audio Fader
// ============================================================================

audio_fader :: proc(
	ctx: ^Context,
	id: string,
	volume: ^f32,
	muted: ^bool,
	min_v: f32 = 0,
	max_v: f32 = 200,
	wheel_step: f32 = 2,
) -> (changed: bool) {
	if volume == nil || muted == nil { return false }

	key, _ := key_from_string(id)
	mute_key, _ := key_from_string("##af_mute", u32(key))
	track_key, _ := key_from_string("##af_track", u32(key))
	fader_sig := signal_from_key(ctx, key, false, false, false, false)
	fader_box := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	if !disabled && fader_box != nil && rect_width(fader_box.clipped_rect) > 1 {
		register_wheel_capture_rect(ctx, fader_box.clipped_rect)
	}

	min_nonzero := max(min_v, 0.001)
	if fader_box != nil && !fader_box.anim_init {
		fader_box.anim_x = volume^ > min_nonzero ? volume^ : clamp(f32(100), min_v, max_v)
		fader_box.anim_init = true
	}
	if fader_box != nil && !muted^ && volume^ > min_nonzero {
		fader_box.anim_x = volume^
	}

	avail_w := (fader_box != nil && rect_width(fader_box.rect) > 1) ? rect_width(fader_box.rect) : math.round(200 * m.scale)
	show_track := avail_w >= math.round(80 * m.scale)
	show_readout := avail_w >= math.round(132 * m.scale)

	mute_sig := signal_from_key(ctx, mute_key)
	mute_box := get_box(ctx, mute_key)
	if ctx.focused_key == mute_key {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
				ctx.focused_key = 0
				ctx.is_animating = true
				break
			}
		}
	}
	if !disabled && clicked(mute_sig) {
		if muted^ || volume^ <= min_nonzero {
			muted^ = false
			if volume^ <= min_nonzero {
				restore := (fader_box != nil && fader_box.anim_x > min_nonzero) ? fader_box.anim_x : clamp(f32(100), min_v, max_v)
				volume^ = clamp(restore, min_v, max_v)
			}
		} else {
			if fader_box != nil {
				fader_box.anim_x = volume^
			}
			muted^ = true
		}
		changed = true
	}

	track_box: ^Box_State
	if show_track {
		track_sig := signal_from_key(ctx, track_key)
		track_box = get_box(ctx, track_key)
		drag_pad := math.round(7.0 * m.scale)
		if !disabled && (pressed(track_sig) || dragging(track_sig)) && rect_width(track_sig.rect) > drag_pad * 2 {
			pos := pressed(track_sig) ? input_press_pos(ctx, 0) : ctx.input.pointer_pos
			t := clamp((pos.x - (track_sig.rect.x0 + drag_pad)) / (rect_width(track_sig.rect) - drag_pad * 2), 0, 1)
			nv := min_v + (max_v - min_v) * t
			if math.abs(nv - volume^) > 0.0001 || (muted^ && nv > min_nonzero) {
				volume^ = nv
				if nv > min_nonzero {
					muted^ = false
					if fader_box != nil {
						fader_box.anim_x = nv
					}
				}
				changed = true
			}
		}

		if !disabled && ctx.focused_key == track_key {
			base_step := wheel_step > 0 ? wheel_step : max((max_v - min_v) * 0.02, 1.0)
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				ev := ctx.input.key_events[i]
				if ev.key == sdl3.K_ESCAPE {
					ctx.focused_key = 0
					ctx.is_animating = true
					break
				}
				step := base_step * ((.LSHIFT in ev.mod || .RSHIFT in ev.mod) ? 5.0 : 1.0)
				nv := volume^
				steered := false
				if ev.key == sdl3.K_LEFT || ev.key == sdl3.K_DOWN {
					nv = clamp(volume^ - step, min_v, max_v)
					steered = true
				} else if ev.key == sdl3.K_RIGHT || ev.key == sdl3.K_UP {
					nv = clamp(volume^ + step, min_v, max_v)
					steered = true
				} else if ev.key == sdl3.K_HOME {
					nv = min_v
					steered = true
				} else if ev.key == sdl3.K_END {
					nv = max_v
					steered = true
				}
				if steered && (math.abs(nv - volume^) > 0.0001 || (muted^ && nv > min_nonzero)) {
					volume^ = nv
					if nv > min_nonzero {
						muted^ = false
						if fader_box != nil {
							fader_box.anim_x = nv
						}
					}
					changed = true
				}
			}
		}
	}

	if !disabled && (.Mouse_Over in fader_sig.flags) && fader_sig.scroll_delta.y != 0 && wheel_step > 0 {
		delta := fader_sig.scroll_delta.y * wheel_step
		if muted^ {
			if fader_sig.scroll_delta.y > 0 {
				muted^ = false
				nv := clamp(max(volume^, min_v) + delta, min_v, max_v)
				volume^ = nv
				if fader_box != nil && nv > min_nonzero {
					fader_box.anim_x = nv
				}
				changed = true
			}
		} else {
			nv := clamp(volume^ + delta, min_v, max_v)
			if math.abs(nv - volume^) > 0.0001 {
				volume^ = nv
				if fader_box != nil && nv > min_nonzero {
					fader_box.anim_x = nv
				}
				changed = true
			}
		}
	}

	eff_vol := muted^ ? min_v : clamp(volume^, min_v, max_v)
	frac := clamp((eff_vol - min_v) / max(max_v - min_v, 0.0001), 0, 1)

	vol_icon := ICON_VOLUME_2
	if muted^ || eff_vol <= min_nonzero {
		vol_icon = ICON_VOLUME_X
	} else if frac < 0.5 {
		vol_icon = ICON_VOLUME_1
	}

	mute_hot := mute_box != nil ? mute_box.hot_t : 0
	mute_act := mute_box != nil ? mute_box.active_t : 0
	mute_foc := mute_box != nil ? mute_box.focus_t : 0
	mute_bg := color_alpha(p.bg_3, mute_hot)
	if mute_act > 0.01 {
		mute_bg = color_lerp(mute_bg, p.bg_control_active, mute_act)
	}
	is_muted := muted^ || eff_vol <= min_nonzero
	mute_fg := is_muted ? color_lerp(p.danger, p.danger_hover, mute_hot) : color_lerp(p.text_secondary, p.text_primary, mute_hot)
	if disabled {
		mute_bg = {}
		mute_fg = p.text_muted
	}
	mute_extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = mute_foc > 0.05 && !disabled,
		focus_color = color_alpha(p.focus_ring, mute_foc),
		focus_thick = m.focus_ring,
	})

	mute_w := math.round(28 * m.scale)
	row_gap := u16(max(math.round(6 * m.scale), 4))
	pct_w := math.round(36 * m.scale)
	track_h := math.round(20 * m.scale)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow({min = m.control_h}), height = clay.SizingFixed(m.control_h)},
			childGap        = row_gap,
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if clay.UI(clay_id(mute_key))({
			layout = {
				sizing         = {width = clay.SizingFixed(mute_w), height = clay.SizingFixed(m.control_h)},
				childAlignment = {x = .Center, y = .Center},
			},
			backgroundColor = mute_bg,
			cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			userData        = mute_extra,
		}) {
			icon(ctx, vol_icon, m.font_size_md, mute_fg, muted^ ? "x" : "v")
		}

		if show_track {
			t_hot := track_box != nil ? track_box.hot_t : 0
			t_act := track_box != nil ? track_box.active_t : 0
			track_extra := alloc_extra(ctx, Draw_Extra{
				kind    = .Slider_Body,
				t0      = frac,
				t1      = t_hot,
				t2      = t_act,
				color_a = p.slider_track,
				color_b = muted^ ? p.text_muted : p.slider_fill,
				color_c = muted^ ? p.text_muted : color_lerp(p.slider_thumb, {1, 1, 1, 1}, t_hot * 0.22),
				color_d = p.focus_ring,
				focused = ctx.focused_key == track_key && !disabled,
			})
			if clay.UI(clay_id(track_key))({
				layout = {
					sizing = {width = clay.SizingGrow({min = 24}), height = clay.SizingFixed(track_h)},
				},
				custom = {customData = track_extra},
			}) {}
		}

		if show_readout {
			if clay.UI()({
				layout = {
					sizing         = {width = clay.SizingFixed(pct_w), height = clay.SizingFixed(m.control_h)},
					childAlignment = {x = .Right, y = .Center},
				},
			}) {
				clay.TextDynamic(frame_fmt(ctx, "%d%%", int(math.round(eff_vol))), clay.TextElementConfig{
					textColor = disabled ? p.text_muted : (is_muted ? p.text_secondary : p.text_primary),
					fontSize  = m.font_size_xs,
					wrapMode  = .None,
				})
			}
		}
	}

	return changed
}

// ============================================================================
// Empty State
// ============================================================================

empty_state :: proc(
	ctx: ^Context,
	id: string,
	title: string,
	description: string = "",
	icon_rune: rune = ICON_INBOX,
	action_label: string = "",
	action_icon: rune = 0,
	bordered: bool = true,
) -> (action_clicked: bool) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)

	pad_x := u16(max(math.round(24 * m.scale), 16))
	pad_y := u16(max(math.round(32 * m.scale), 20))
	icon_sz := u16(max(math.round(28 * m.scale), 20))

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = {left = pad_x, right = pad_x, top = pad_y, bottom = pad_y},
			childGap        = u16(max(math.round(8 * m.scale), 6)),
			childAlignment  = {x = .Center, y = .Center},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = bordered ? (flush ? p.bg_0 : p.bg_input) : {0, 0, 0, 0},
		cornerRadius    = clay.CornerRadiusAll(flush ? 0 : m.radius_lg),
		border          = bordered ? clay.BorderElementConfig{color = p.border_subtle, width = clay.BorderOutside(u16(m.border_width))} : clay.BorderElementConfig{},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Empty State") }
		if icon_rune != 0 {
			icon(ctx, icon_rune, icon_sz, p.text_muted)
		}
		if len(title) > 0 {
			clay.TextDynamic(title, clay.TextElementConfig{
				textColor     = p.text_primary,
				fontSize      = m.font_size_md,
				textAlignment = .Center,
			})
		}
		if len(description) > 0 {
			clay.TextDynamic(description, clay.TextElementConfig{
				textColor     = p.text_secondary,
				fontSize      = m.font_size_sm,
				textAlignment = .Center,
			})
		}
		if len(action_label) > 0 {
			if clay.UI()({layout = {sizing = {height = clay.SizingFixed(max(math.round(4 * m.scale), 2))}}}) {}
			btn_id := frame_fmt(ctx, "%s##es_act", action_label)
			if clicked(button(ctx, btn_id, .Primary, action_icon)) {
				action_clicked = true
			}
		}
	}

	return action_clicked
}

// ============================================================================
// Confirm Popover
// ============================================================================

Confirm_Popover_Result :: enum {
	None,
	Confirmed,
	Cancelled,
}

confirm_popover :: proc(
	ctx: ^Context,
	id: string,
	anchor_key: Key,
	open: ^bool,
	title: string,
	description: string = "",
	confirm_label: string = "Confirm",
	cancel_label: string = "Cancel",
	danger: bool = true,
	width: f32 = 264,
	placement: Popover_Placement = .Auto,
) -> Confirm_Popover_Result {
	res := Confirm_Popover_Result.None
	if popover(ctx, id, anchor_key, open, width, placement) {
		m := metrics(ctx)
		p := palette(ctx)
		key, _ := key_from_string(id)

		if len(title) > 0 {
			clay.TextDynamic(title, clay.TextElementConfig{
				textColor = p.text_primary,
				fontSize  = m.font_size_md,
			})
		}
		if len(description) > 0 {
			clay.TextDynamic(description, clay.TextElementConfig{
				textColor = p.text_secondary,
				fontSize  = m.font_size_sm,
			})
		}
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				padding         = {top = u16(max(math.round(4 * m.scale), 2))},
				childGap        = u16(m.gap),
				childAlignment  = {x = .Right, y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			cancel_id := frame_fmt(ctx, "%s##cp_no_%x", cancel_label, u32(key))
			confirm_id := frame_fmt(ctx, "%s##cp_ok_%x", confirm_label, u32(key))
			if clicked(button(ctx, cancel_id, .Secondary)) {
				res = .Cancelled
			}
			if clicked(button(ctx, confirm_id, danger ? .Destructive : .Primary)) {
				res = .Confirmed
			}
		}
		if res != .None {
			open^ = false
			if pop_box := get_box(ctx, key); pop_box != nil {
				pop_box.anim_init = false
			}
		}
	}
	return res
}

// ============================================================================
// Combobox & Multi-Select
// ============================================================================

@(private)
_str_contains_ci :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 { return true }
	lh := strings.to_lower(haystack, context.temp_allocator)
	ln := strings.to_lower(needle, context.temp_allocator)
	return strings.contains(lh, ln)
}

Combobox_State :: struct {
	open:            bool,
	query:           Line_Edit_State,
	highlight:       int,
	scroll_y:        f32,
	scroll_target_y: f32,
}

combobox :: proc(
	ctx: ^Context,
	id: string,
	state: ^Combobox_State,
	options: []string,
	selected: ^int,
	placeholder: string = "Select...",
	search_placeholder: string = "Filter...",
	width: f32 = 240,
) -> (changed: bool) {
	key, _ := key_from_string(id)
	search_id := frame_fmt(ctx, "##cb_q_%x", u32(key))
	search_key, _ := key_from_string(search_id)
	menu_key, _ := key_from_string("##cb_menu", u32(key))

	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Combobox") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)

	if clicked(sig) {
		state.open = !state.open
		if state.open {
			line_edit_set(&state.query, "")
			state.highlight = 0
			state.scroll_y = 0
			state.scroll_target_y = 0
			ctx.focused_key = search_key
			ctx.text_edit_key = search_key
			push_nav(ctx, .Dropdown, key)
		} else if top_nav(ctx).kind == .Dropdown {
			pop_nav(ctx)
		}
	}

	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0
	bg := color_lerp(p.bg_3, p.bg_control_hover, hot_t)
	brd := state.open ? p.accent : color_lerp(p.border_default, p.border_hover, hot_t)

	rect_extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = foc_t > 0.05 && !state.open,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	})
	chev_extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Chevron_Icon,
		color_a = p.text_secondary,
	})

	pad_l := max(math.round(12 * m.scale), 8.0)
	pad_r := max(math.round(10 * m.scale), 6.0)
	gap := max(math.round(6 * m.scale), 4.0)
	chev_sz := math.round(16 * m.scale)
	trig_w := math.round(max(width, 160) * m.scale)

	has_sel := selected^ >= 0 && selected^ < len(options)
	raw_label := has_sel ? options[selected^] : placeholder
	disp_sel := truncate_text_ellipsis(ctx, raw_label, trig_w - pad_l - pad_r - gap - chev_sz, m.font_size_md)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(trig_w), height = clay.SizingFixed(m.control_h)},
			padding         = {left = u16(pad_l), right = u16(pad_r)},
			childGap        = u16(gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = brd, width = clay.BorderOutside(u16(m.border_width))},
		userData        = rect_extra,
	}) {
		clay.TextDynamic(disp_sel, clay.TextElementConfig{
			textColor = has_sel ? p.text_primary : p.text_muted,
			fontSize  = m.font_size_md,
			wrapMode  = .None,
		})
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		if clay.UI()({
			layout = {sizing = {width = clay.SizingFixed(chev_sz), height = clay.SizingFixed(chev_sz)}},
			custom = {customData = chev_extra},
		}) {}
	}

	if !state.open { return false }

	menu_box := get_box(ctx, menu_key)
	parent_depth := overlay_depth(ctx)
	z_idx: i16 = is_overlay(ctx) ? 350 : 120

	close_cb :: proc(ctx: ^Context, state: ^Combobox_State, key: Key) {
		state.open = false
		if ctx.text_edit_key != 0 {
			ctx.text_edit_key = 0
		}
		if top_nav(ctx).kind == .Dropdown { pop_nav(ctx) }
		ctx.focused_key = key
	}

	for i := 0; i < ctx.input.key_event_count; i += 1 {
		if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
			close_cb(ctx, state, key)
			return false
		}
	}

	if menu_box != nil && rect_width(menu_box.rect) > 1 {
		register_blacklist_rect(ctx, menu_box.rect, parent_depth + 1)
	}
	if ctx.input.mouse_pressed[0] || ctx.input.mouse_pressed[2] {
		ppos := ctx.input.mouse_pressed[0] ? input_press_pos(ctx, 0) : input_press_pos(ctx, 2)
		in_trig := b != nil && rect_contains(b.rect, ppos)
		in_menu := menu_box != nil && rect_contains(menu_box.rect, ppos)
		if !in_trig && !in_menu {
			state.open = false
			if top_nav(ctx).kind == .Dropdown { pop_nav(ctx) }
			return false
		}
	}

	q := line_edit_str(&state.query)
	matches := make([dynamic]int, 0, len(options), context.temp_allocator)
	for opt, idx in options {
		if _str_contains_ci(opt, q) {
			append(&matches, idx)
		}
	}
	if len(matches) == 0 {
		state.highlight = 0
	} else {
		state.highlight = clamp(state.highlight, 0, len(matches) - 1)
	}

	row_h := math.round(30 * m.scale)
	row_gap := max(math.round(2 * m.scale), 1.0)
	max_vis := 7
	vis_count := min(max(len(matches), 1), max_vis)
	list_h := f32(vis_count) * row_h + f32(max(vis_count - 1, 0)) * row_gap
	total_h := f32(len(matches)) * row_h + f32(max(len(matches) - 1, 0)) * row_gap
	max_scroll := max(total_h - list_h, 0)

	commit_hl := false
	for i := 0; i < ctx.input.key_event_count; i += 1 {
		ek := ctx.input.key_events[i].key
		if ek == sdl3.K_DOWN && len(matches) > 0 {
			state.highlight = min(state.highlight + 1, len(matches) - 1)
			ry := f32(state.highlight) * (row_h + row_gap)
			if ry + row_h > state.scroll_target_y + list_h {
				state.scroll_target_y = ry + row_h - list_h
			}
		} else if ek == sdl3.K_UP && len(matches) > 0 {
			state.highlight = max(state.highlight - 1, 0)
			ry := f32(state.highlight) * (row_h + row_gap)
			if ry < state.scroll_target_y {
				state.scroll_target_y = ry
			}
		} else if (ek == sdl3.K_RETURN || ek == sdl3.K_KP_ENTER) && len(matches) > 0 {
			commit_hl = true
		}
	}
	if menu_box != nil && rect_contains(menu_box.rect, ctx.input.pointer_pos) && ctx.input.scroll_delta.y != 0 && max_scroll > 0 {
		state.scroll_target_y = clamp(state.scroll_target_y - ctx.input.scroll_delta.y * row_h * 2.0, 0, max_scroll)
	}
	state.scroll_target_y = clamp(state.scroll_target_y, 0, max_scroll)
	step_scroll_value(ctx, &state.scroll_y, state.scroll_target_y, ctx.scroll_config.smooth, 22.0, 0.25)

	push_overlay(ctx, true)
	defer pop_overlay(ctx)

	menu_pad := max(math.round(6 * m.scale), 4.0)
	row_hpad := max(math.round(8 * m.scale), 6.0)
	menu_w := max(trig_w, b != nil && rect_width(b.rect) > 1 ? rect_width(b.rect) : trig_w)
	est_h := m.control_h + 2 + menu_pad * 3 + list_h + 6
	menu_h := menu_box != nil && rect_height(menu_box.rect) > 1 ? rect_height(menu_box.rect) : est_h
	margin := math.round(8 * m.scale)
	gap_y := math.round(4 * m.scale)

	open_up := false
	off_x: f32 = 0
	if b != nil && rect_height(b.rect) > 1 {
		space_below := ctx.window_h - margin - (b.rect.y1 + gap_y)
		space_above := (b.rect.y0 - gap_y) - margin
		open_up = space_below < menu_h && space_above > space_below
		if b.rect.x0 + menu_w > ctx.window_w - margin {
			off_x = max(margin - b.rect.x0, (ctx.window_w - margin - menu_w) - b.rect.x0)
		}
	}
	attach := open_up ? clay.FloatingAttachPoints{element = .LeftBottom, parent = .LeftTop} : clay.FloatingAttachPoints{element = .LeftTop, parent = .LeftBottom}
	off_y := open_up ? -gap_y : gap_y

	shadow_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_shadow   = true,
		shadow_color = p.shadow,
		shadow_soft  = m.shadow_softness,
		shadow_off_y = open_up ? -math.round(4 * m.scale) : math.round(6 * m.scale),
	})

	if clay.UI(clay_id(menu_key))({
		layout = {
			sizing          = {width = clay.SizingFixed(menu_w), height = clay.SizingFit()},
			padding         = clay.PaddingAll(u16(menu_pad)),
			childGap        = u16(menu_pad),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_2,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_md),
		border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
		floating = {
			attachTo           = .ElementWithId,
			parentId           = u32(key),
			attachment         = attach,
			offset             = {math.round(off_x), off_y},
			zIndex             = z_idx,
			pointerCaptureMode = .Capture,
		},
		userData = shadow_extra,
	}) {
		_, cleared := search_field(ctx, search_id, &state.query, search_placeholder)
		if cleared {
			state.highlight = 0
			state.scroll_target_y = 0
		}

		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(list_h)},
				childGap        = u16(row_gap),
				layoutDirection = .TopToBottom,
			},
			clip = {vertical = true, childOffset = {0, -state.scroll_y}},
		}) {
			if len(matches) == 0 {
				if clay.UI()({
					layout = {
						sizing         = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
						childAlignment = {x = .Center, y = .Center},
					},
				}) {
					clay.Text("No matches", clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_sm})
				}
			} else {
				opt_max_w := menu_w - (row_hpad + menu_pad) * 2 - f32(m.font_size_sm) - gap
				for orig_idx, mi in matches {
					rk, _ := key_from_string("##cb_opt", u32(key) * 37 + u32(orig_idx + 1))
					rsig := signal_from_key(ctx, rk)
					rb := get_box(ctx, rk)
					rhot := rb != nil ? rb.hot_t : 0
					is_sel := orig_idx == selected^
					is_hl := mi == state.highlight

					if hovering(rsig) && rhot > 0.2 {
						state.highlight = mi
					}
					if clicked(rsig) {
						selected^ = orig_idx
						changed = true
						close_cb(ctx, state, key)
					}

					rbg := is_sel ? p.selection_bg : (is_hl ? p.bg_control_hover : color_alpha(p.bg_control_hover, rhot))
					disp := truncate_text_ellipsis(ctx, options[orig_idx], opt_max_w, m.font_size_md)
					if clay.UI(clay_id(rk))({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
							padding         = {left = u16(row_hpad), right = u16(row_hpad)},
							childGap        = u16(gap),
							childAlignment  = {y = .Center},
							layoutDirection = .LeftToRight,
						},
						backgroundColor = rbg,
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
					}) {
						clay.TextDynamic(disp, clay.TextElementConfig{
							textColor = is_sel ? p.selection_fg : p.text_primary,
							fontSize  = m.font_size_md,
							wrapMode  = .None,
						})
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
						if is_sel {
							icon(ctx, ICON_CHECK, m.font_size_sm, p.selection_badge, "*")
						}
					}
				}
			}
		}
	}

	if commit_hl && !changed && len(matches) > 0 {
		selected^ = matches[state.highlight]
		changed = true
		close_cb(ctx, state, key)
	}
	return changed
}

Multi_Select_State :: struct {
	open:            bool,
	query:           Line_Edit_State,
	scroll_y:        f32,
	scroll_target_y: f32,
}

multi_select :: proc(
	ctx: ^Context,
	id: string,
	state: ^Multi_Select_State,
	options: []string,
	selected: []bool,
	placeholder: string = "Select items...",
	search_placeholder: string = "Filter...",
	width: f32 = 280,
	max_chips: int = 3,
) -> (changed: bool) {
	key, _ := key_from_string(id)
	search_id := frame_fmt(ctx, "##ms_q_%x", u32(key))
	search_key, _ := key_from_string(search_id)
	menu_key, _ := key_from_string("##ms_menu", u32(key))

	count := min(len(options), len(selected))
	sel_count := 0
	for i := 0; i < count; i += 1 {
		if selected[i] { sel_count += 1 }
	}

	removed_chip := -1
	chip_hit := false
	cur_depth := overlay_depth(ctx)
	check_pos := ctx.input.mouse_pressed[0] ? input_press_pos(ctx, 0) : (ctx.input.mouse_released[0] ? input_release_pos(ctx, 0) : ctx.input.pointer_pos)
	shown_check := 0
	for i := 0; i < count; i += 1 {
		if !selected[i] { continue }
		if max_chips > 0 && shown_check >= max_chips { break }
		shown_check += 1
		ck, _ := key_from_string("##ms_chip_x", u32(key) * 43 + u32(i + 1))
		if ctx.active_key == ck {
			chip_hit = true
			break
		}
		if cb := get_box(ctx, ck, false); cb != nil && rect_width(cb.clipped_rect) > 0 && rect_height(cb.clipped_rect) > 0 {
			if rect_contains(cb.clipped_rect, check_pos) && !point_in_blacklist(ctx, check_pos, cur_depth) {
				chip_hit = true
				break
			}
		}
	}

	// Keep the outer trigger non-clickable when targeting a chip's remove button so it never steals active_key.
	sig := signal_from_key(ctx, key, true, false, false, !chip_hit)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Multi Select") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)

	if clicked(sig) && !chip_hit {
		state.open = !state.open
		if state.open {
			line_edit_set(&state.query, "")
			state.scroll_y = 0
			state.scroll_target_y = 0
			ctx.focused_key = search_key
			ctx.text_edit_key = search_key
			push_nav(ctx, .Dropdown, key)
		} else if top_nav(ctx).kind == .Dropdown {
			pop_nav(ctx)
		}
	}

	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0
	bg := color_lerp(p.bg_3, p.bg_control_hover, hot_t)
	brd := state.open ? p.accent : color_lerp(p.border_default, p.border_hover, hot_t)

	rect_extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = foc_t > 0.05 && !state.open,
		focus_color = color_alpha(p.focus_ring, foc_t),
		focus_thick = m.focus_ring,
	})
	chev_extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Chevron_Icon,
		color_a = p.text_secondary,
	})

	pad_l := max(math.round(8 * m.scale), 6.0)
	pad_r := max(math.round(10 * m.scale), 6.0)
	gap := max(math.round(4 * m.scale), 3.0)
	chev_sz := math.round(16 * m.scale)
	trig_w := math.round(max(width, 200) * m.scale)
	chip_h := max(m.control_h - math.round(10 * m.scale), math.round(20 * m.scale))

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(trig_w), height = clay.SizingFit({min = m.control_h})},
			padding         = {left = u16(pad_l), right = u16(pad_r), top = u16(max(math.round(4 * m.scale), 2)), bottom = u16(max(math.round(4 * m.scale), 2))},
			childGap        = u16(gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = brd, width = clay.BorderOutside(u16(m.border_width))},
		userData        = rect_extra,
	}) {
		if sel_count == 0 {
			clay.TextDynamic(placeholder, clay.TextElementConfig{
				textColor = p.text_muted,
				fontSize  = m.font_size_md,
				wrapMode  = .None,
			})
		} else {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childGap        = u16(gap),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
				clip = {horizontal = true},
			}) {
				shown := 0
				for i := 0; i < count; i += 1 {
					if !selected[i] { continue }
					if max_chips > 0 && shown >= max_chips { break }
					ck, _ := key_from_string("##ms_chip_x", u32(key) * 43 + u32(i + 1))
					csig := signal_from_key(ctx, ck, false)
					cb := get_box(ctx, ck)
					chot := cb != nil ? cb.hot_t : 0
					if clicked(csig) {
						removed_chip = i
					}
					chip_label := truncate_text_ellipsis(ctx, options[i], math.round(84 * m.scale), m.font_size_xs)
					if clay.UI()({
						layout = {
							sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(chip_h)},
							padding         = {left = u16(max(math.round(6 * m.scale), 4)), right = u16(max(math.round(4 * m.scale), 3))},
							childGap        = u16(max(math.round(3 * m.scale), 2)),
							childAlignment  = {y = .Center},
							layoutDirection = .LeftToRight,
						},
						backgroundColor = p.bg_2,
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
						border          = {color = p.border_subtle, width = clay.BorderOutside(u16(m.border_width))},
					}) {
						clay.TextDynamic(chip_label, clay.TextElementConfig{
							textColor = p.text_primary,
							fontSize  = m.font_size_xs,
							wrapMode  = .None,
						})
						if clay.UI(clay_id(ck))({
							layout = {
								sizing         = {width = clay.SizingFixed(math.round(14 * m.scale)), height = clay.SizingFixed(math.round(14 * m.scale))},
								childAlignment = {x = .Center, y = .Center},
							},
							backgroundColor = color_alpha(p.bg_control_hover, chot),
							cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
						}) {
							icon(ctx, ICON_X, u16(max(math.round(10 * m.scale), 9)), color_lerp(p.text_muted, p.text_primary, chot), "x")
						}
					}
					shown += 1
				}
				rem := sel_count - shown
				if rem > 0 {
					clay.TextDynamic(frame_fmt(ctx, "+%d", rem), clay.TextElementConfig{
						textColor = p.text_secondary,
						fontSize  = m.font_size_xs,
						wrapMode  = .None,
					})
				}
			}
		}
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		if clay.UI()({
			layout = {sizing = {width = clay.SizingFixed(chev_sz), height = clay.SizingFixed(chev_sz)}},
			custom = {customData = chev_extra},
		}) {}
	}

	if removed_chip >= 0 {
		selected[removed_chip] = false
		changed = true
	}

	if !state.open { return changed }

	menu_box := get_box(ctx, menu_key)
	parent_depth := overlay_depth(ctx)
	z_idx: i16 = is_overlay(ctx) ? 350 : 120

	for i := 0; i < ctx.input.key_event_count; i += 1 {
		if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
			state.open = false
			ctx.text_edit_key = 0
			if top_nav(ctx).kind == .Dropdown { pop_nav(ctx) }
			ctx.focused_key = key
			return changed
		}
	}

	if menu_box != nil && rect_width(menu_box.rect) > 1 {
		register_blacklist_rect(ctx, menu_box.rect, parent_depth + 1)
	}
	if ctx.input.mouse_pressed[0] || ctx.input.mouse_pressed[2] {
		ppos := ctx.input.mouse_pressed[0] ? input_press_pos(ctx, 0) : input_press_pos(ctx, 2)
		in_trig := b != nil && rect_contains(b.rect, ppos)
		in_menu := menu_box != nil && rect_contains(menu_box.rect, ppos)
		if !in_trig && !in_menu {
			state.open = false
			if top_nav(ctx).kind == .Dropdown { pop_nav(ctx) }
			return changed
		}
	}

	q := line_edit_str(&state.query)
	matches := make([dynamic]int, 0, count, context.temp_allocator)
	for i := 0; i < count; i += 1 {
		if _str_contains_ci(options[i], q) {
			append(&matches, i)
		}
	}

	row_h := math.round(30 * m.scale)
	row_gap := max(math.round(2 * m.scale), 1.0)
	max_vis := 7
	vis_count := min(max(len(matches), 1), max_vis)
	list_h := f32(vis_count) * row_h + f32(max(vis_count - 1, 0)) * row_gap
	total_h := f32(len(matches)) * row_h + f32(max(len(matches) - 1, 0)) * row_gap
	max_scroll := max(total_h - list_h, 0)

	if menu_box != nil && rect_contains(menu_box.rect, ctx.input.pointer_pos) && ctx.input.scroll_delta.y != 0 && max_scroll > 0 {
		state.scroll_target_y = clamp(state.scroll_target_y - ctx.input.scroll_delta.y * row_h * 2.0, 0, max_scroll)
	}
	state.scroll_target_y = clamp(state.scroll_target_y, 0, max_scroll)
	step_scroll_value(ctx, &state.scroll_y, state.scroll_target_y, ctx.scroll_config.smooth, 22.0, 0.25)

	push_overlay(ctx, true)
	defer pop_overlay(ctx)

	menu_pad := max(math.round(6 * m.scale), 4.0)
	row_hpad := max(math.round(8 * m.scale), 6.0)
	menu_w := max(trig_w, b != nil && rect_width(b.rect) > 1 ? rect_width(b.rect) : trig_w)
	est_h := m.control_h + 2 + menu_pad * 3 + list_h + (sel_count > 0 ? math.round(24 * m.scale) : 0)
	menu_h := menu_box != nil && rect_height(menu_box.rect) > 1 ? rect_height(menu_box.rect) : est_h
	margin := math.round(8 * m.scale)
	gap_y := math.round(4 * m.scale)

	open_up := false
	off_x: f32 = 0
	if b != nil && rect_height(b.rect) > 1 {
		space_below := ctx.window_h - margin - (b.rect.y1 + gap_y)
		space_above := (b.rect.y0 - gap_y) - margin
		open_up = space_below < menu_h && space_above > space_below
		if b.rect.x0 + menu_w > ctx.window_w - margin {
			off_x = max(margin - b.rect.x0, (ctx.window_w - margin - menu_w) - b.rect.x0)
		}
	}
	attach := open_up ? clay.FloatingAttachPoints{element = .LeftBottom, parent = .LeftTop} : clay.FloatingAttachPoints{element = .LeftTop, parent = .LeftBottom}
	off_y := open_up ? -gap_y : gap_y

	shadow_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Rect_Decor,
		has_shadow   = true,
		shadow_color = p.shadow,
		shadow_soft  = m.shadow_softness,
		shadow_off_y = open_up ? -math.round(4 * m.scale) : math.round(6 * m.scale),
	})

	chk_sz := math.round(15 * m.scale)
	if clay.UI(clay_id(menu_key))({
		layout = {
			sizing          = {width = clay.SizingFixed(menu_w), height = clay.SizingFit()},
			padding         = clay.PaddingAll(u16(menu_pad)),
			childGap        = u16(menu_pad),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_2,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_md),
		border          = {color = p.border_hover, width = clay.BorderOutside(u16(m.border_width))},
		floating = {
			attachTo           = .ElementWithId,
			parentId           = u32(key),
			attachment         = attach,
			offset             = {math.round(off_x), off_y},
			zIndex             = z_idx,
			pointerCaptureMode = .Capture,
		},
		userData = shadow_extra,
	}) {
		_, cleared := search_field(ctx, search_id, &state.query, search_placeholder)
		if cleared {
			state.scroll_target_y = 0
		}

		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(list_h)},
				childGap        = u16(row_gap),
				layoutDirection = .TopToBottom,
			},
			clip = {vertical = true, childOffset = {0, -state.scroll_y}},
		}) {
			if len(matches) == 0 {
				if clay.UI()({
					layout = {
						sizing         = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
						childAlignment = {x = .Center, y = .Center},
					},
				}) {
					clay.Text("No matches", clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_sm})
				}
			} else {
				opt_max_w := menu_w - (row_hpad + menu_pad) * 2 - chk_sz - math.round(8 * m.scale)
				for orig_idx in matches {
					rk, _ := key_from_string("##ms_opt", u32(key) * 53 + u32(orig_idx + 1))
					rsig := signal_from_key(ctx, rk)
					rb := get_box(ctx, rk)
					rhot := rb != nil ? rb.hot_t : 0
					is_sel := selected[orig_idx]
					if clicked(rsig) {
						selected[orig_idx] = !selected[orig_idx]
						is_sel = selected[orig_idx]
						changed = true
					}
					chk_extra := alloc_extra(ctx, Draw_Extra{
						kind    = .Checkbox_Mark,
						t0      = is_sel ? 1.0 : 0.0,
						color_a = p.control_active_fg,
					})
					disp := truncate_text_ellipsis(ctx, options[orig_idx], opt_max_w, m.font_size_md)
					if clay.UI(clay_id(rk))({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
							padding         = {left = u16(row_hpad), right = u16(row_hpad)},
							childGap        = u16(max(math.round(8 * m.scale), 6)),
							childAlignment  = {y = .Center},
							layoutDirection = .LeftToRight,
						},
						backgroundColor = color_alpha(p.bg_control_hover, rhot),
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
					}) {
						if clay.UI()({
							layout = {sizing = {width = clay.SizingFixed(chk_sz), height = clay.SizingFixed(chk_sz)}},
							backgroundColor = is_sel ? p.control_active_bg : p.bg_input,
							cornerRadius    = clay.CornerRadiusAll(min(m.radius_sm, 4 * m.scale)),
							border          = {color = is_sel ? p.control_active_bg : p.border_default, width = clay.BorderOutside(u16(m.border_width))},
						}) {
							if clay.UI()({
								layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
								custom = {customData = chk_extra},
							}) {}
						}
						clay.TextDynamic(disp, clay.TextElementConfig{
							textColor = is_sel ? p.text_primary : p.text_secondary,
							fontSize  = m.font_size_md,
							wrapMode  = .None,
						})
					}
				}
			}
		}

		if sel_count > 0 {
			hairline(ctx, 0)
			clr_key, _ := key_from_string("##ms_clr", u32(key))
			csig := signal_from_key(ctx, clr_key)
			cb := get_box(ctx, clr_key)
			chot := cb != nil ? cb.hot_t : 0
			if clicked(csig) {
				for i := 0; i < count; i += 1 { selected[i] = false }
				changed = true
			}
			if clay.UI(clay_id(clr_key))({
				layout = {
					sizing         = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(24 * m.scale))},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = color_alpha(p.bg_control_hover, chot),
				cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			}) {
				clay.TextDynamic(frame_fmt(ctx, "Clear selected (%d)", sel_count), clay.TextElementConfig{
					textColor = color_lerp(p.text_muted, p.text_primary, chot),
					fontSize  = m.font_size_xs,
					wrapMode  = .None,
				})
			}
		}
	}

	return changed
}

// ============================================================================
// Multi-Line Text Area
// ============================================================================

TEXT_AREA_DEFAULT_CAP :: 4096

Text_Area_State :: struct {
	buf:             [TEXT_AREA_DEFAULT_CAP]u8,
	len:             int,
	cursor:          int,
	mark:            int,
	scroll_y:        f32,
	scroll_target_y: f32,
	pref_x:          f32,
	has_pref_x:      bool,
}

Text_Area_Line :: struct {
	start: int,
	end:   int,
}

text_area_set :: proc(s: ^Text_Area_State, text: string) {
	w := 0
	for i := 0; i < len(text) && w < len(s.buf); i += 1 {
		b := text[i]
		if b == '\r' {
			if i + 1 < len(text) && text[i + 1] == '\n' { i += 1 }
			s.buf[w] = '\n'
			w += 1
		} else {
			s.buf[w] = b
			w += 1
		}
	}
	s.len = w
	s.cursor = w
	s.mark = w
	s.scroll_y = 0
	s.scroll_target_y = 0
	s.has_pref_x = false
}

text_area_str :: proc(s: ^Text_Area_State) -> string {
	return string(s.buf[:s.len])
}

text_area_delete_range :: proc(s: ^Text_Area_State, a, b: int) {
	r0 := clamp(min(a, b), 0, s.len)
	r1 := clamp(max(a, b), 0, s.len)
	if r0 == r1 { return }
	tail := s.len - r1
	if tail > 0 {
		mem.copy(&s.buf[r0], &s.buf[r1], tail)
	}
	s.len -= (r1 - r0)
	s.cursor = r0
	s.mark = r0
}

text_area_insert :: proc(s: ^Text_Area_State, ins: string, max_len: int = 0) {
	if s.cursor != s.mark {
		text_area_delete_range(s, s.cursor, s.mark)
	}
	if len(ins) == 0 { return }
	cap_n := max_len > 0 ? min(max_len, len(s.buf)) : len(s.buf)
	avail := cap_n - s.len
	if avail <= 0 { return }

	cleaned := strings.Builder{}
	strings.builder_init(&cleaned, context.temp_allocator)
	for i := 0; i < len(ins); i += 1 {
		if ins[i] == '\r' {
			if i + 1 < len(ins) && ins[i + 1] == '\n' { i += 1 }
			strings.write_byte(&cleaned, '\n')
		} else {
			strings.write_byte(&cleaned, ins[i])
		}
	}
	src := strings.to_string(cleaned)
	n := min(len(src), avail)
	for n > 0 && n < len(src) && (src[n] & 0xC0) == 0x80 {
		n -= 1
	}
	if n <= 0 { return }
	tail := s.len - s.cursor
	if tail > 0 {
		mem.copy(&s.buf[s.cursor + n], &s.buf[s.cursor], tail)
	}
	mem.copy(&s.buf[s.cursor], raw_data(src), n)
	s.len += n
	s.cursor += n
	s.mark = s.cursor
}

text_area_wrap_lines :: proc(
	atlas: ^Font_Atlas,
	text: string,
	max_w: f32,
	font_size: u16,
	font_id: u16,
	allocator := context.temp_allocator,
) -> []Text_Area_Line {
	lines := make([dynamic]Text_Area_Line, 0, 8, allocator)
	if len(text) == 0 || atlas == nil {
		append(&lines, Text_Area_Line{0, len(text)})
		return lines[:]
	}

	fm := font_metrics_for_size(atlas, font_size, font_id)
	line_start := 0
	pen_x: f32 = 0
	prev_r: rune = 0
	has_prev := false
	break_end := -1
	break_after_w: f32 = 0

	i := 0
	for i < len(text) {
		if text[i] == '\n' {
			append(&lines, Text_Area_Line{line_start, i})
			i += 1
			line_start = i
			pen_x = 0
			has_prev = false
			break_end = -1
			break_after_w = 0
			continue
		}

		r, w := utf8.decode_rune_in_string(text[i:])
		if w <= 0 { break }
		kern: f32 = has_prev ? f32(font_kern_raw(atlas, prev_r, r, font_id)) * fm.scale : 0
		g := font_atlas_get_glyph(atlas, r, fm.size_px, font_id)
		step_w := kern + g.advance_x

		if max_w > 0 && i > line_start && r != ' ' && r != '\t' && pen_x + step_w > max_w {
			if break_end > line_start {
				append(&lines, Text_Area_Line{line_start, break_end})
				line_start = break_end
				pen_x = max(pen_x - break_after_w, 0)
				break_end = -1
				break_after_w = 0
				has_prev = false
				continue
			} else {
				append(&lines, Text_Area_Line{line_start, i})
				line_start = i
				pen_x = 0
				has_prev = false
				break_end = -1
				break_after_w = 0
				continue
			}
		}

		pen_x += step_w
		i += w
		prev_r = r
		has_prev = true
		if r == ' ' || r == '\t' {
			break_end = i
			break_after_w = pen_x
		}
	}

	append(&lines, Text_Area_Line{line_start, len(text)})
	return lines[:]
}

text_area_cursor_pos :: proc(
	atlas: ^Font_Atlas,
	text: string,
	lines: []Text_Area_Line,
	cursor: int,
	font_size: u16,
	font_id: u16,
) -> (line_idx: int, px_x: f32) {
	if len(lines) == 0 { return 0, 0 }
	c := clamp(cursor, 0, len(text))
	for ln, li in lines {
		if c >= ln.start && c <= ln.end {
			px := atlas != nil ? font_atlas_measure_string(atlas, text[ln.start:c], font_size, 0, font_id).x : 0
			return li, px
		}
	}
	last := lines[len(lines) - 1]
	px := atlas != nil ? font_atlas_measure_string(atlas, text[last.start:last.end], font_size, 0, font_id).x : 0
	return len(lines) - 1, px
}

@(private)
_text_area_hit_test :: proc(
	atlas: ^Font_Atlas,
	text: string,
	lines: []Text_Area_Line,
	rel_x, rel_y, line_h: f32,
	font_size: u16,
	font_id: u16,
) -> int {
	if len(lines) == 0 || atlas == nil { return 0 }
	li := clamp(int(math.floor(rel_y / max(line_h, 1))), 0, len(lines) - 1)
	ln := lines[li]
	local := font_atlas_hit_test_x(atlas, text[ln.start:ln.end], font_size, rel_x, font_id)
	return ln.start + local
}

text_area :: proc(
	ctx: ^Context,
	id: string,
	state: ^Text_Area_State,
	placeholder: string = "",
	min_height: f32 = 104,
	font_id: u16 = FONT_ID_TEXT,
	show_counter: bool = false,
	max_len: int = 0,
	read_only: bool = false,
) -> (sig: Signal, edited: bool) {
	key, _ := key_from_string(id)
	sb_key, _ := key_from_string("##ta_sb", u32(key))
	sig = signal_from_key(ctx, key)
	sb_sig := signal_from_key(ctx, sb_key, false)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Text Area") }

	b := get_box(ctx, key)
	sb := get_box(ctx, sb_key)
	m := metrics(ctx)
	p := palette(ctx)
	s := max(m.scale, 0.75)

	if hovering(sig) && !(sb != nil && rect_contains(sb.clipped_rect, ctx.input.pointer_pos)) {
		ctx.want_hand = false
		ctx.want_ibeam = true
	}

	if pressed(sig) {
		ctx.focused_key = key
		ctx.text_edit_key = key
		push_nav(ctx, .Text_Edit, key)
	} else if ctx.focused_key == key && ctx.text_edit_key != key {
		ctx.text_edit_key = key
	}

	pad_x := math.round(10 * m.scale)
	pad_y := math.round(8 * m.scale)
	caret_pad := math.round(2 * s)
	sb_gutter := math.round(12 * m.scale)
	fm := font_metrics_for_size(ctx.font, m.font_size_md, font_id)
	line_h := math.round(fm.line_height * 1.25)
	box_h := math.round(max(min_height, 64) * m.scale)
	view_h := max(rect_height(b != nil ? b.rect : Rect{0, 0, 260, box_h}) - pad_y * 2, line_h)
	inner_x0 := (b != nil ? b.rect.x0 : 0) + pad_x + caret_pad
	inner_y0 := (b != nil ? b.rect.y0 : 0) + pad_y
	inner_w := max((b != nil ? rect_width(b.rect) : 260) - pad_x * 2 - sb_gutter - caret_pad * 2, 24)

	is_editing := ctx.focused_key == key && ctx.text_edit_key == key
	txt := text_area_str(state)
	lines := text_area_wrap_lines(ctx.font, txt, inner_w, m.font_size_md, font_id, context.temp_allocator)
	total_h := f32(len(lines)) * line_h
	max_scroll := max(total_h - view_h, 0)

	if max_scroll > 0 && b != nil && rect_width(b.clipped_rect) > 1 {
		register_wheel_capture_rect(ctx, b.clipped_rect)
	}
	if sig.scroll_delta.y != 0 && max_scroll > 0 {
		state.scroll_target_y = clamp(state.scroll_target_y - sig.scroll_delta.y * line_h * 2.5, 0, max_scroll)
	}
	if (pressed(sb_sig) || dragging(sb_sig)) && rect_height(sb_sig.rect) > 10 && max_scroll > 0 {
		t := clamp((ctx.input.pointer_pos.y - sb_sig.rect.y0) / rect_height(sb_sig.rect), 0, 1)
		state.scroll_target_y = t * max_scroll
		state.scroll_y = state.scroll_target_y
	}

	if is_editing {
		if triple_clicked(sig) {
			li, _ := text_area_cursor_pos(ctx.font, txt, lines, _text_area_hit_test(ctx.font, txt, lines, ctx.input.pointer_pos.x - inner_x0, ctx.input.pointer_pos.y - inner_y0 + state.scroll_y, line_h, m.font_size_md, font_id), m.font_size_md, font_id)
			state.mark = lines[li].start
			state.cursor = lines[li].end
			state.has_pref_x = false
		} else if double_clicked(sig) {
			pos := _text_area_hit_test(ctx.font, txt, lines, ctx.input.pointer_pos.x - inner_x0, ctx.input.pointer_pos.y - inner_y0 + state.scroll_y, line_h, m.font_size_md, font_id)
			ws, we := word_bounds_at(txt, pos)
			state.mark = ws
			state.cursor = we
			state.has_pref_x = false
		} else if pressed(sig) {
			pos := _text_area_hit_test(ctx.font, txt, lines, ctx.input.pointer_pos.x - inner_x0, ctx.input.pointer_pos.y - inner_y0 + state.scroll_y, line_h, m.font_size_md, font_id)
			state.cursor = pos
			state.mark = pos
			state.has_pref_x = false
		} else if dragging(sig) && ctx.drag_click_count <= 1 {
			pos := _text_area_hit_test(ctx.font, txt, lines, ctx.input.pointer_pos.x - inner_x0, ctx.input.pointer_pos.y - inner_y0 + state.scroll_y, line_h, m.font_size_md, font_id)
			state.cursor = pos
			state.has_pref_x = false
		}

		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			ctrl := (.LCTRL in ev.mod) || (.RCTRL in ev.mod)
			shift := (.LSHIFT in ev.mod) || (.RSHIFT in ev.mod)
			txt = text_area_str(state)
			switch ev.key {
			case sdl3.K_ESCAPE:
				ctx.text_edit_key = 0
				if top_nav(ctx).kind == .Text_Edit { pop_nav(ctx) }
			case sdl3.K_LEFT:
				if !shift && state.cursor != state.mark {
					state.cursor = min(state.cursor, state.mark)
					state.mark = state.cursor
				} else {
					state.cursor = ctrl ? word_left(txt, state.cursor) : utf8_prev(txt, state.cursor)
					if !shift { state.mark = state.cursor }
				}
				state.has_pref_x = false
			case sdl3.K_RIGHT:
				if !shift && state.cursor != state.mark {
					state.cursor = max(state.cursor, state.mark)
					state.mark = state.cursor
				} else {
					state.cursor = ctrl ? word_right(txt, state.cursor) : utf8_next(txt, state.cursor)
					if !shift { state.mark = state.cursor }
				}
				state.has_pref_x = false
			case sdl3.K_UP:
				cur_li, cur_px := text_area_cursor_pos(ctx.font, txt, lines, state.cursor, m.font_size_md, font_id)
				if !state.has_pref_x {
					state.pref_x = cur_px
					state.has_pref_x = true
				}
				if cur_li > 0 {
					tl := lines[cur_li - 1]
					state.cursor = tl.start + font_atlas_hit_test_x(ctx.font, txt[tl.start:tl.end], m.font_size_md, state.pref_x, font_id)
				} else {
					state.cursor = 0
				}
				if !shift { state.mark = state.cursor }
			case sdl3.K_DOWN:
				cur_li, cur_px := text_area_cursor_pos(ctx.font, txt, lines, state.cursor, m.font_size_md, font_id)
				if !state.has_pref_x {
					state.pref_x = cur_px
					state.has_pref_x = true
				}
				if cur_li + 1 < len(lines) {
					tl := lines[cur_li + 1]
					state.cursor = tl.start + font_atlas_hit_test_x(ctx.font, txt[tl.start:tl.end], m.font_size_md, state.pref_x, font_id)
				} else {
					state.cursor = state.len
				}
				if !shift { state.mark = state.cursor }
			case sdl3.K_HOME:
				if ctrl {
					state.cursor = 0
				} else {
					cur_li, _ := text_area_cursor_pos(ctx.font, txt, lines, state.cursor, m.font_size_md, font_id)
					state.cursor = lines[cur_li].start
				}
				if !shift { state.mark = state.cursor }
				state.has_pref_x = false
			case sdl3.K_END:
				if ctrl {
					state.cursor = state.len
				} else {
					cur_li, _ := text_area_cursor_pos(ctx.font, txt, lines, state.cursor, m.font_size_md, font_id)
					state.cursor = lines[cur_li].end
				}
				if !shift { state.mark = state.cursor }
				state.has_pref_x = false
			case sdl3.K_A:
				if ctrl {
					state.mark = 0
					state.cursor = state.len
					state.has_pref_x = false
				}
			case sdl3.K_C:
				if ctrl && state.cursor != state.mark {
					r0, r1 := min(state.cursor, state.mark), max(state.cursor, state.mark)
					sdl3.SetClipboardText(strings.clone_to_cstring(txt[r0:r1], context.temp_allocator))
				}
			case sdl3.K_X:
				if ctrl && !read_only && state.cursor != state.mark {
					r0, r1 := min(state.cursor, state.mark), max(state.cursor, state.mark)
					sdl3.SetClipboardText(strings.clone_to_cstring(txt[r0:r1], context.temp_allocator))
					text_area_delete_range(state, r0, r1)
					edited = true
					state.has_pref_x = false
				}
			case sdl3.K_V:
				if ctrl && !read_only {
					raw := sdl3.GetClipboardText()
					if raw != nil {
						text_area_insert(state, string(cstring(raw)), max_len)
						sdl3.free(raw)
						edited = true
						state.has_pref_x = false
					}
				}
			case sdl3.K_BACKSPACE:
				if !read_only {
					if state.cursor != state.mark {
						text_area_delete_range(state, state.cursor, state.mark)
						edited = true
					} else if state.cursor > 0 {
						prev := ctrl ? word_left(txt, state.cursor) : utf8_prev(txt, state.cursor)
						text_area_delete_range(state, prev, state.cursor)
						edited = true
					}
					state.has_pref_x = false
				}
			case sdl3.K_DELETE:
				if !read_only {
					if state.cursor != state.mark {
						text_area_delete_range(state, state.cursor, state.mark)
						edited = true
					} else if state.cursor < state.len {
						next := ctrl ? word_right(txt, state.cursor) : utf8_next(txt, state.cursor)
						text_area_delete_range(state, state.cursor, next)
						edited = true
					}
					state.has_pref_x = false
				}
			case sdl3.K_RETURN, sdl3.K_KP_ENTER:
				if ctrl {
					sig.flags += {.Commit}
				} else if !read_only {
					text_area_insert(state, "\n", max_len)
					edited = true
					state.has_pref_x = false
				}
			}
			if edited {
				lines = text_area_wrap_lines(ctx.font, text_area_str(state), inner_w, m.font_size_md, font_id, context.temp_allocator)
			}
		}

		if !read_only && ctx.input.text_len > 0 {
			text_area_insert(state, string(ctx.input.text_buf[:ctx.input.text_len]), max_len)
			edited = true
			state.has_pref_x = false
			lines = text_area_wrap_lines(ctx.font, text_area_str(state), inner_w, m.font_size_md, font_id, context.temp_allocator)
		}

		total_h = f32(len(lines)) * line_h
		max_scroll = max(total_h - view_h, 0)
		cur_li, _ := text_area_cursor_pos(ctx.font, text_area_str(state), lines, state.cursor, m.font_size_md, font_id)
		cur_y := f32(cur_li) * line_h
		if cur_y < state.scroll_target_y {
			state.scroll_target_y = cur_y
		} else if cur_y + line_h > state.scroll_target_y + view_h {
			state.scroll_target_y = cur_y + line_h - view_h
		}
	}

	state.scroll_target_y = clamp(state.scroll_target_y, 0, max_scroll)
	step_scroll_value(ctx, &state.scroll_y, state.scroll_target_y, ctx.scroll_config.smooth, 22.0, 0.25)

	hot_t := b != nil ? b.hot_t : 0
	foc_t := b != nil ? b.focus_t : 0
	brd := is_editing ? p.accent : color_lerp(p.border_default, p.border_hover, hot_t)

	box_extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = foc_t > 0.05,
		focus_color = color_alpha(p.focus_ring, foc_t * 0.7),
		focus_thick = m.focus_ring,
	})
	body_extra := alloc_extra(ctx, Draw_Extra{
		kind        = .Text_Area_Body,
		text        = frame_clone(ctx, text_area_str(state)),
		placeholder = placeholder,
		font_size   = m.font_size_md,
		font_id     = font_id,
		cursor      = state.cursor,
		mark        = state.mark,
		t0          = state.scroll_y,
		focused     = is_editing && !read_only,
		color_a     = read_only ? p.text_secondary : p.text_primary,
		color_b     = p.text_muted,
		color_c     = p.text_selection,
		color_d     = p.text_primary,
	})

	sb_hot := sb != nil ? max(sb.hot_t, sb.active_t) : 0
	sb_w := m.scrollbar_w + (m.scrollbar_hover_w - m.scrollbar_w) * sb_hot
	sb_extra := max_scroll > 0.5 ? alloc_extra(ctx, Draw_Extra{
		kind    = .Scrollbar_Body,
		t0      = sb_w,
		t1      = total_h > 0 ? view_h / total_h : 1.0,
		t2      = max_scroll > 0 ? state.scroll_y / max_scroll : 0.0,
		color_a = color_lerp(p.scrollbar, p.scrollbar_hover, sb_hot),
	}) : nil

	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(4 * m.scale), 2)),
			layoutDirection = .TopToBottom,
		},
	}) {
		if clay.UI(clay_id(key))({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(box_h)},
				padding         = {left = u16(pad_x), right = u16(max(math.round(2 * m.scale), 2)), top = u16(pad_y), bottom = u16(pad_y)},
				layoutDirection = .LeftToRight,
			},
			backgroundColor = p.bg_input,
			cornerRadius    = clay.CornerRadiusAll(m.radius_md),
			border          = {color = brd, width = clay.BorderOutside(u16(m.border_width))},
			userData        = box_extra,
		}) {
			if clay.UI()({
				layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
				custom = {customData = body_extra},
			}) {}
			if clay.UI(clay_id(sb_key))({
				layout = {sizing = {width = clay.SizingFixed(sb_gutter), height = clay.SizingGrow()}},
				custom = {customData = sb_extra},
			}) {}
		}
		if show_counter {
			lim := max_len > 0 ? max_len : len(state.buf)
			if clay.UI()({
				layout = {
					sizing         = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childAlignment = {x = .Right},
				},
			}) {
				clay.TextDynamic(frame_fmt(ctx, "%d / %d", state.len, lim), clay.TextElementConfig{
					textColor = state.len >= lim ? p.warning : p.text_muted,
					fontSize  = m.font_size_xs,
				})
			}
		}
	}

	return sig, edited
}

// ============================================================================
// Reusable Virtualized Data Table
// ============================================================================

Table_Align :: enum u8 {
	Left,
	Center,
	Right,
}

Table_Column :: struct {
	title:    string,
	width:    f32, // 0 = flexible grow column
	min_w:    f32,
	align:    Table_Align,
	sortable: bool,
}

Table_State :: struct {
	sort_col:        int,
	sort_desc:       bool,
	selected_row:    int,
	scroll_y:        f32,
	scroll_target_y: f32,
}

Table_Options :: struct {
	height:          f32,
	row_h:           f32,
	striped:         bool,
	column_dividers: bool,
	empty_text:      string,
	font_id:         u16,
}

Table_Result :: struct {
	clicked_row:        int,
	double_clicked_row: int,
	sort_changed:       bool,
}

Table_Cell_Proc :: #type proc(ctx: ^Context, row: int, col: int, user_data: rawptr)

table_text_cell :: proc(ctx: ^Context, text: string, color: [4]f32 = {}, font_id: u16 = FONT_ID_TEXT) {
	m := metrics(ctx)
	p := palette(ctx)
	col := color.a > 0.001 ? color : p.text_primary
	clay.TextDynamic(text, clay.TextElementConfig{
		textColor = col,
		fontSize  = m.font_size_sm,
		fontId    = font_id,
		wrapMode  = .None,
	})
}

table :: proc(
	ctx: ^Context,
	id: string,
	state: ^Table_State,
	columns: []Table_Column,
	row_count: int,
	cell_proc: Table_Cell_Proc,
	user_data: rawptr = nil,
	opts: Table_Options = {},
) -> Table_Result {
	res := Table_Result{clicked_row = -1, double_clicked_row = -1}
	key, _ := key_from_string(id)
	body_key, _ := key_from_string("##tbl_body", u32(key))
	sb_key, _ := key_from_string("##tbl_sb", u32(key))

	tbl_sig := signal_from_key(ctx, key, true, false, false, false)
	body_sig := signal_from_key(ctx, body_key, false, false, false, false)
	sb_sig := signal_from_key(ctx, sb_key, false)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Table") }

	tb := get_box(ctx, key)
	body_box := get_box(ctx, body_key)
	sb := get_box(ctx, sb_key)
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)

	hdr_h := math.round(32 * m.scale)
	row_h := math.round((opts.row_h > 0 ? opts.row_h : 34) * m.scale)
	total_tbl_h := math.round((opts.height > 0 ? opts.height : 240) * m.scale)
	body_h := body_box != nil && rect_height(body_box.rect) > 10 ? rect_height(body_box.rect) : max(total_tbl_h - hdr_h - 2, row_h)
	total_h := f32(row_count) * row_h
	max_scroll := max(total_h - body_h, 0)

	if max_scroll > 0 && tb != nil && rect_width(tb.clipped_rect) > 1 {
		register_wheel_capture_rect(ctx, tb.clipped_rect)
	}
	if (tbl_sig.scroll_delta.y != 0 || body_sig.scroll_delta.y != 0) && max_scroll > 0 {
		dy := body_sig.scroll_delta.y != 0 ? body_sig.scroll_delta.y : tbl_sig.scroll_delta.y
		step_mult := (ctx.scroll_config.wheel_step > 0 ? ctx.scroll_config.wheel_step : 36.0) / 36.0
		state.scroll_target_y = clamp(state.scroll_target_y - dy * row_h * 2.5 * step_mult, 0, max_scroll)
	}
	if ctx.focused_key == key && row_count > 0 {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			moved := false
			switch ev.key {
			case sdl3.K_DOWN:
				state.selected_row = min(max(state.selected_row, -1) + 1, row_count - 1)
				moved = true
			case sdl3.K_UP:
				state.selected_row = max(state.selected_row - 1, 0)
				moved = true
			case sdl3.K_HOME:
				state.selected_row = 0
				moved = true
			case sdl3.K_END:
				state.selected_row = row_count - 1
				moved = true
			case sdl3.K_PAGEUP:
				pg := max(int(body_h / row_h), 1)
				state.selected_row = max(state.selected_row - pg, 0)
				moved = true
			case sdl3.K_PAGEDOWN:
				pg := max(int(body_h / row_h), 1)
				state.selected_row = min(max(state.selected_row, 0) + pg, row_count - 1)
				moved = true
			}
			if moved {
				ry := f32(state.selected_row) * row_h
				if ry < state.scroll_target_y {
					state.scroll_target_y = ry
				} else if ry + row_h > state.scroll_target_y + body_h {
					state.scroll_target_y = ry + row_h - body_h
				}
			}
		}
	}
	if (pressed(sb_sig) || dragging(sb_sig)) && rect_height(sb_sig.rect) > 10 && max_scroll > 0 {
		t := clamp((ctx.input.pointer_pos.y - sb_sig.rect.y0) / rect_height(sb_sig.rect), 0, 1)
		state.scroll_target_y = t * max_scroll
		state.scroll_y = state.scroll_target_y
	}
	state.scroll_target_y = clamp(state.scroll_target_y, 0, max_scroll)
	step_scroll_value(ctx, &state.scroll_y, state.scroll_target_y, ctx.scroll_config.smooth, 22.0, 0.25)

	first_vis := clamp(int(math.floor(state.scroll_y / row_h)) - 1, 0, row_count)
	last_vis := clamp(int(math.ceil((state.scroll_y + body_h) / row_h)) + 1, 0, row_count)

	col_sizing :: proc(col: Table_Column, scale: f32) -> clay.SizingAxis {
		if col.width > 0 {
			return clay.SizingFixed(math.round(col.width * scale))
		}
		return clay.SizingGrow({min = max(math.round(col.min_w * scale), math.round(72 * scale))})
	}
	col_align_x :: proc(a: Table_Align) -> clay.LayoutAlignmentX {
		switch a {
		case .Left:   return .Left
		case .Center: return .Center
		case .Right:  return .Right
		}
		return .Left
	}

	cell_pad := u16(max(math.round(10 * m.scale), 6))
	sb_gutter := math.round(12 * m.scale)
	sb_hot := sb != nil ? max(sb.hot_t, sb.active_t) : 0
	sb_w := m.scrollbar_w + (m.scrollbar_hover_w - m.scrollbar_w) * sb_hot
	sb_extra := max_scroll > 0.5 ? alloc_extra(ctx, Draw_Extra{
		kind    = .Scrollbar_Body,
		t0      = sb_w,
		t1      = total_h > 0 ? body_h / total_h : 1.0,
		t2      = max_scroll > 0 ? state.scroll_y / max_scroll : 0.0,
		color_a = color_lerp(p.scrollbar, p.scrollbar_hover, sb_hot),
	}) : nil

	foc_t := tb != nil ? tb.focus_t : 0
	tbl_extra := (ctx.focused_key == key && foc_t > 0.05) ? alloc_extra(ctx, Draw_Extra{
		kind        = .Rect_Decor,
		has_focus   = true,
		focus_color = color_alpha(p.focus_ring, foc_t * 0.5),
		focus_thick = min(m.focus_ring, 1.5),
	}) : nil

	fid := opts.font_id
	bw := max(u16(m.border_width), 1)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(total_tbl_h)},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = flush ? p.bg_0 : p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(flush ? 0 : m.radius_md),
		border          = {color = p.border_subtle, width = clay.BorderOutside(bw)},
		userData        = tbl_extra,
	}) {
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(hdr_h)},
				padding         = {right = u16(sb_gutter)},
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
			backgroundColor = flush ? p.bg_0 : p.bg_2,
			border          = {color = p.border_subtle, width = {bottom = bw}},
		}) {
			for col, ci in columns {
				hk, _ := key_from_string("##tbl_hdr", u32(key) * 31 + u32(ci + 1))
				hsig := col.sortable ? signal_from_key(ctx, hk) : Signal{}
				hb := col.sortable ? get_box(ctx, hk) : nil
				hhot := hb != nil ? hb.hot_t : 0
				if col.sortable && clicked(hsig) {
					if state.sort_col == ci {
						state.sort_desc = !state.sort_desc
					} else {
						state.sort_col = ci
						state.sort_desc = false
					}
					res.sort_changed = true
				}
				is_sorted := col.sortable && state.sort_col == ci
				hdr_brd := (opts.column_dividers && ci > 0) ? clay.BorderElementConfig{color = p.border_default, width = {left = bw}} : clay.BorderElementConfig{}
				if clay.UI(clay_id(hk))({
					layout = {
						sizing          = {width = col_sizing(col, m.scale), height = clay.SizingGrow()},
						padding         = {left = cell_pad, right = cell_pad},
						childGap        = u16(max(math.round(4 * m.scale), 2)),
						childAlignment  = {x = col_align_x(col.align), y = .Center},
						layoutDirection = .LeftToRight,
					},
					backgroundColor = color_alpha(p.bg_control_hover, hhot * 0.6),
					border          = hdr_brd,
				}) {
					clay.TextDynamic(col.title, clay.TextElementConfig{
						textColor = is_sorted ? p.text_primary : color_lerp(p.text_muted, p.text_secondary, hhot),
						fontSize  = m.font_size_xs,
						fontId    = fid,
						wrapMode  = .None,
					})
					if is_sorted {
						icon(ctx, state.sort_desc ? ICON_CHEVRON_DOWN : ICON_CHEVRON_UP, u16(max(math.round(12 * m.scale), 10)), p.text_primary)
					}
				}
			}
		}

		if clay.UI(clay_id(body_key))({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				layoutDirection = .LeftToRight,
			},
		}) {
			if row_count == 0 {
				if clay.UI()({
					layout = {
						sizing         = {width = clay.SizingGrow(), height = clay.SizingGrow()},
						childAlignment = {x = .Center, y = .Center},
					},
				}) {
					clay.TextDynamic(len(opts.empty_text) > 0 ? opts.empty_text : "No rows", clay.TextElementConfig{
						textColor = p.text_muted,
						fontSize  = m.font_size_sm,
						fontId    = fid,
					})
				}
			} else {
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
						layoutDirection = .TopToBottom,
					},
					clip = {vertical = true, childOffset = {0, -state.scroll_y}},
				}) {
					if first_vis > 0 {
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(f32(first_vis) * row_h)}}}) {}
					}
					for ri := first_vis; ri < last_vis; ri += 1 {
						rk, _ := key_from_string("##tbl_row", u32(key) * 61 + u32(ri + 1))
						rsig := signal_from_key(ctx, rk, false)
						rb := get_box(ctx, rk)
						rhot := rb != nil ? rb.hot_t : 0
						if clicked(rsig) {
							state.selected_row = ri
							ctx.focused_key = key
							res.clicked_row = ri
						}
						if double_clicked(rsig) {
							state.selected_row = ri
							res.double_clicked_row = ri
						}
						is_sel := ri == state.selected_row
						rbg: [4]f32
						if is_sel {
							rbg = p.selection_bg
						} else if opts.striped && (ri % 2 == 1) {
							rbg = color_lerp(color_alpha(p.bg_control_hover, 0.24), p.bg_control_hover, rhot)
						} else {
							rbg = color_alpha(p.bg_control_hover, rhot * 0.7)
						}
						if clay.UI(clay_id(rk))({
							layout = {
								sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
								padding         = {right = u16(sb_gutter)},
								childAlignment  = {y = .Center},
								layoutDirection = .LeftToRight,
							},
							backgroundColor = rbg,
							border          = {color = p.border_subtle, width = {bottom = bw}},
						}) {
							for col, ci in columns {
								cell_brd := (opts.column_dividers && ci > 0) ? clay.BorderElementConfig{color = p.border_subtle, width = {left = bw}} : clay.BorderElementConfig{}
								if clay.UI()({
									layout = {
										sizing          = {width = col_sizing(col, m.scale), height = clay.SizingGrow()},
										padding         = {left = cell_pad, right = cell_pad},
										childAlignment  = {x = col_align_x(col.align), y = .Center},
										layoutDirection = .LeftToRight,
									},
									border = cell_brd,
									clip   = {horizontal = true},
								}) {
									if cell_proc != nil {
										cell_proc(ctx, ri, ci, user_data)
									}
								}
							}
						}
					}
					if last_vis < row_count {
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(f32(row_count - last_vis) * row_h)}}}) {}
					}
				}
				if clay.UI(clay_id(sb_key))({
					layout = {sizing = {width = clay.SizingFixed(sb_gutter), height = clay.SizingGrow()}},
					floating = {
						attachTo           = .Parent,
						attachment         = {element = .RightTop, parent = .RightTop},
						clipTo             = .AttachedParent,
						zIndex             = 10,
						pointerCaptureMode = .Capture,
					},
					custom = {customData = sb_extra},
				}) {}
			}
		}
	}

	return res
}

// ============================================================================
// Range Slider (Dual-Thumb Min/Max)
// ============================================================================

range_slider :: proc(
	ctx: ^Context,
	id: string,
	label: string,
	low: ^f32,
	high: ^f32,
	min_v, max_v: f32,
	unit: string = "",
	decimals: int = -1,
) -> (changed: bool) {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Range Slider") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	disabled := is_disabled(ctx)

	span := max(max_v - min_v, 0.0001)
	low^ = clamp(low^, min_v, max_v)
	high^ = clamp(high^, low^, max_v)

	drag_pad := math.round(7.0 * m.scale)
	active_idx := b != nil ? int(b.anim_x) : 0
	if active_idx != 0 && active_idx != 1 { active_idx = 0 }

	if !disabled && rect_width(sig.rect) > drag_pad * 2 {
		if pressed(sig) {
			t := clamp((input_press_pos(ctx, 0).x - (sig.rect.x0 + drag_pad)) / (rect_width(sig.rect) - drag_pad * 2), 0, 1)
			t_lo := (low^ - min_v) / span
			t_hi := (high^ - min_v) / span
			d_lo := math.abs(t - t_lo)
			d_hi := math.abs(t - t_hi)
			if d_hi < d_lo {
				active_idx = 1
			} else if d_lo < d_hi {
				active_idx = 0
			} else {
				active_idx = t >= t_hi ? 1 : 0
			}
			if b != nil { b.anim_x = f32(active_idx) }
		}
		if pressed(sig) || dragging(sig) {
			t := clamp((ctx.input.pointer_pos.x - (sig.rect.x0 + drag_pad)) / (rect_width(sig.rect) - drag_pad * 2), 0, 1)
			nv := min_v + span * t
			if active_idx == 0 {
				nv = min(nv, high^)
				if math.abs(nv - low^) > 0.0001 {
					low^ = nv
					changed = true
				}
			} else {
				nv = max(nv, low^)
				if math.abs(nv - high^) > 0.0001 {
					high^ = nv
					changed = true
				}
			}
		}
	}

	if !disabled && ctx.focused_key == key {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			step := span * ((.LSHIFT in ev.mod || .RSHIFT in ev.mod) ? 0.10 : 0.02)
			delta: f32 = 0
			if ev.key == sdl3.K_LEFT { delta = -step }
			else if ev.key == sdl3.K_RIGHT { delta = step }
			if delta != 0 {
				if active_idx == 0 {
					low^ = clamp(low^ + delta, min_v, high^)
				} else {
					high^ = clamp(high^ + delta, low^, max_v)
				}
				changed = true
			}
		}
	}

	f_lo := clamp((low^ - min_v) / span, 0, 1)
	f_hi := clamp((high^ - min_v) / span, f_lo, 1)
	hot_t := b != nil ? b.hot_t : 0
	is_drag := !disabled && ctx.active_key == key && ctx.active_button == 0

	lo_hot: f32 = 0
	hi_hot: f32 = 0
	if hot_t > 0.05 && rect_width(sig.rect) > drag_pad * 2 {
		pt := clamp((ctx.input.pointer_pos.x - (sig.rect.x0 + drag_pad)) / (rect_width(sig.rect) - drag_pad * 2), 0, 1)
		if math.abs(pt - f_hi) < math.abs(pt - f_lo) {
			hi_hot = hot_t
		} else {
			lo_hot = hot_t
		}
	}

	extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Range_Slider_Body,
		t0      = f_lo,
		t1      = f_hi,
		t2      = is_drag ? f32(active_idx + 1) : 0,
		pill_x  = lo_hot,
		pill_w  = hi_hot,
		cursor  = active_idx,
		color_a = p.slider_track,
		color_b = disabled ? color_alpha(p.slider_fill, 0.42) : p.slider_fill,
		color_c = disabled ? color_alpha(p.slider_thumb, 0.48) : p.slider_thumb,
		color_d = p.focus_ring,
		focused = !disabled && ctx.focused_key == key,
	})

	eff_dec := decimals
	if eff_dec < 0 {
		has_frac := math.abs(min_v - math.round(min_v)) > 1e-4 || math.abs(max_v - math.round(max_v)) > 1e-4
		if span <= 2.0 { eff_dec = 2 }
		else if span <= 10.0 || has_frac { eff_dec = 1 }
		else { eff_dec = 0 }
	}
	fmt_num :: proc(ctx: ^Context, v: f32, dec: int, unit: string) -> string {
		switch clamp(dec, 0, 4) {
		case 0: return frame_fmt(ctx, "%d%s", int(math.round(v)), unit)
		case 1: return frame_fmt(ctx, "%.1f%s", v, unit)
		case 2: return frame_fmt(ctx, "%.2f%s", v, unit)
		case 3: return frame_fmt(ctx, "%.3f%s", v, unit)
		case 4: return frame_fmt(ctx, "%.4f%s", v, unit)
		}
		return frame_fmt(ctx, "%.0f%s", v, unit)
	}
	val_str := frame_fmt(ctx, "%s – %s", fmt_num(ctx, low^, eff_dec, unit), fmt_num(ctx, high^, eff_dec, unit))

	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(4 * m.scale), 2)),
			layoutDirection = .TopToBottom,
		},
	}) {
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				layoutDirection = .LeftToRight,
			},
		}) {
			clay.TextDynamic(label, clay.TextElementConfig{
				textColor = disabled ? p.text_muted : p.text_secondary,
				fontSize  = m.font_size_sm,
			})
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			clay.TextDynamic(val_str, clay.TextElementConfig{
				textColor = disabled ? p.text_muted : p.text_primary,
				fontId    = FONT_ID_MONO,
				fontSize  = m.font_size_sm,
			})
		}
		if clay.UI(clay_id(key))({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(24 * m.scale))}},
			custom = {customData = extra},
		}) {}
	}
	return changed
}

// ============================================================================
// Progress Ring / Gauge
// ============================================================================

Progress_Ring_Options :: struct {
	size:        f32,
	stroke:      f32,
	color:       [4]f32,
	label:       string,
	sublabel:    string,
	is_gauge:    bool,
	hide_center: bool,
}

progress_ring :: proc(ctx: ^Context, id: string, frac: f32, opts: Progress_Ring_Options = {}) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	sz := math.round((opts.size > 0 ? opts.size : 68) * m.scale)
	stroke := (opts.stroke > 0 ? opts.stroke : 5.0) * m.scale
	f := clamp(frac, 0, 1)
	fill_col := opts.color.a > 0.001 ? opts.color : p.accent

	extra := alloc_extra(ctx, Draw_Extra{
		kind     = .Progress_Ring,
		t0       = f,
		t1       = stroke,
		has_pill = opts.is_gauge,
		color_a  = p.slider_track,
		color_b  = fill_col,
	})

	if clay.UI(clay_id(key))({
		layout = {
			sizing         = {width = clay.SizingFixed(sz), height = clay.SizingFixed(sz)},
			childAlignment = {x = .Center, y = .Center},
		},
		custom = {customData = extra},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, opts.is_gauge ? "Gauge" : "Progress Ring") }
		if !opts.hide_center {
			lbl := len(opts.label) > 0 ? opts.label : frame_fmt(ctx, "%d%%", int(math.round(f * 100)))
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
					childAlignment  = {x = .Center, y = .Center},
					layoutDirection = .TopToBottom,
				},
			}) {
				clay.TextDynamic(lbl, clay.TextElementConfig{
					textColor = p.text_primary,
					fontId    = FONT_ID_MONO,
					fontSize  = sz >= 80 * m.scale ? m.font_size_md : m.font_size_sm,
					wrapMode  = .None,
				})
				if len(opts.sublabel) > 0 {
					clay.TextDynamic(opts.sublabel, clay.TextElementConfig{
						textColor = p.text_muted,
						fontSize  = u16(max(math.round(10 * m.scale), 9)),
						wrapMode  = .None,
					})
				}
			}
		}
	}
}

// ============================================================================
// Metric Card
// ============================================================================

Metric_Card_Options :: struct {
	delta:       string,
	delta_tone:  Tone,
	sublabel:    string,
	trend:       []f32,
	trend_color: [4]f32,
}

metric_card :: proc(ctx: ^Context, id: string, label: string, value: string, opts: Metric_Card_Options = {}) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)
	pad := u16(max(math.round(14 * m.scale), 10))

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = clay.PaddingAll(pad),
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = flush ? p.bg_0 : p.bg_1,
		cornerRadius    = clay.CornerRadiusAll(flush ? 0 : m.radius_lg),
		border          = {color = p.border_subtle, width = clay.BorderOutside(u16(m.border_width))},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Metric Card") }
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				childGap        = u16(m.gap),
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			clay.TextDynamic(label, clay.TextElementConfig{
				textColor = p.text_secondary,
				fontSize  = m.font_size_xs,
				wrapMode  = .None,
			})
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			if len(opts.delta) > 0 {
				badge(ctx, opts.delta, opts.delta_tone)
			}
		}
		clay.TextDynamic(value, clay.TextElementConfig{
			textColor = p.text_primary,
			fontId    = FONT_ID_MONO,
			fontSize  = u16(max(math.round(22 * m.scale), 18)),
			wrapMode  = .None,
		})
		if len(opts.sublabel) > 0 {
			clay.TextDynamic(opts.sublabel, clay.TextElementConfig{
				textColor = p.text_muted,
				fontSize  = m.font_size_xs,
				wrapMode  = .None,
			})
		}
		if len(opts.trend) >= 2 {
			sp_id := frame_fmt(ctx, "##mc_sp_%x", u32(key))
			sparkline(ctx, sp_id, opts.trend, {height = 28, show_area = true, color = opts.trend_color})
		}
	}
}

// ============================================================================
// Skeleton Loading Placeholder
// ============================================================================

Skeleton_Options :: struct {
	width:      f32,
	height:     f32,
	radius:     f32,
	circle:     bool,
	no_animate: bool,
}

skeleton :: proc(ctx: ^Context, opts: Skeleton_Options = {}) {
	m := metrics(ctx)
	p := palette(ctx)
	h := math.round((opts.height > 0 ? opts.height : (opts.circle ? 36 : 14)) * m.scale)
	w_sz := opts.circle ? clay.SizingFixed(h) : (opts.width > 0 ? clay.SizingFixed(math.round(opts.width * m.scale)) : clay.SizingGrow())
	rad := opts.circle ? h * 0.5 : (opts.radius >= 0.001 ? opts.radius * m.scale : m.radius_sm)
	phase := f32(math.mod(ctx.now_s * 0.65, 1.0))

	extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Skeleton,
		t0      = phase,
		t1      = rad,
		focused = !opts.no_animate,
		color_a = p.bg_2,
		color_b = p.bg_3,
	})

	if clay.UI()({
		layout = {sizing = {width = w_sz, height = clay.SizingFixed(h)}},
		custom = {customData = extra},
	}) {}
}

// ============================================================================
// Inline Edit
// ============================================================================

inline_edit :: proc(
	ctx: ^Context,
	id: string,
	state: ^Line_Edit_State,
	editing: ^bool,
	placeholder: string = "Click to edit",
	font_size: u16 = 0,
	font_id: u16 = FONT_ID_TEXT,
) -> (committed: bool, cancelled: bool) {
	key, _ := key_from_string(id)
	edit_id := frame_fmt(ctx, "##ie_ed_%x", u32(key))
	edit_key, _ := key_from_string(edit_id)
	m := metrics(ctx)
	p := palette(ctx)
	fsz := font_size > 0 ? font_size : m.font_size_md

	if editing^ && ctx.focused_key != edit_key && ctx.text_edit_key != edit_key {
		editing^ = false
		committed = true
	}

	if editing^ {
		esig, _ := _line_edit_field(ctx, edit_id, state, Line_Edit_Options{placeholder = placeholder, font_id = font_id})
		if ctx.focused_key != edit_key && ctx.text_edit_key != edit_key {
			editing^ = false
			committed = true
			ctx.is_animating = true
		} else if .Commit in esig.flags {
			editing^ = false
			ctx.text_edit_key = 0
			committed = true
			ctx.is_animating = true
		} else {
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				if ctx.input.key_events[i].key == sdl3.K_ESCAPE {
					editing^ = false
					ctx.text_edit_key = 0
					cancelled = true
					ctx.is_animating = true
					break
				}
			}
		}
		return committed, cancelled
	}

	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Inline Edit") }
	b := get_box(ctx, key)
	hot_t := b != nil ? b.hot_t : 0
	if clicked(sig) {
		editing^ = true
		state.mark = 0
		state.cursor = state.len
		ctx.focused_key = edit_key
		ctx.text_edit_key = edit_key
		push_nav(ctx, .Text_Edit, edit_key)
	}

	txt := line_edit_str(state)
	has_txt := len(txt) > 0
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit({min = math.round(80 * m.scale)}), height = clay.SizingFixed(m.control_h)},
			padding         = {left = u16(max(math.round(8 * m.scale), 6)), right = u16(max(math.round(8 * m.scale), 6))},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = color_alpha(p.bg_control_hover, hot_t * 0.75),
		cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
	}) {
		clay.TextDynamic(has_txt ? txt : placeholder, clay.TextElementConfig{
			textColor = has_txt ? p.text_primary : p.text_muted,
			fontSize  = fsz,
			fontId    = font_id,
			wrapMode  = .None,
		})
		if hot_t > 0.1 {
			icon(ctx, ICON_PENCIL, u16(max(math.round(12 * m.scale), 10)), color_alpha(p.text_muted, hot_t))
		}
	}
	return false, false
}

// ============================================================================
// Log Console
// ============================================================================

Log_Level :: enum u8 {
	Debug,
	Info,
	Warn,
	Error,
}

Log_Entry :: struct {
	level:     Log_Level,
	timestamp: string,
	message:   string,
}

Log_Console_State :: struct {
	filter:          Line_Edit_State,
	min_level:       Log_Level,
	auto_scroll:     bool,
	last_count:      int,
	scroll_y:        f32,
	scroll_target_y: f32,
}

Log_Console_Options :: struct {
	height:          f32,
	hide_toolbar:    bool,
	show_timestamps: bool,
	show_clear:      bool,
}

log_console :: proc(
	ctx: ^Context,
	id: string,
	state: ^Log_Console_State,
	entries: []Log_Entry,
	opts: Log_Console_Options = {},
) -> (cleared: bool) {
	key, _ := key_from_string(id)
	body_key, _ := key_from_string("##lc_body", u32(key))
	sb_key, _ := key_from_string("##lc_sb", u32(key))
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)

	q := line_edit_str(&state.filter)
	filtered := make([dynamic]int, 0, len(entries), context.temp_allocator)
	for entry, idx in entries {
		if entry.level < state.min_level { continue }
		if len(q) > 0 && !_str_contains_ci(entry.message, q) && !_str_contains_ci(entry.timestamp, q) {
			continue
		}
		append(&filtered, idx)
	}

	row_h := math.round(22 * m.scale)
	total_h := math.round((opts.height > 0 ? opts.height : 220) * m.scale)
	tb_h := opts.hide_toolbar ? f32(0) : max(math.round(44 * m.scale), m.control_h + 10 * m.scale)
	body_box := get_box(ctx, body_key)
	body_h := body_box != nil && rect_height(body_box.rect) > 10 ? rect_height(body_box.rect) : max(total_h - tb_h - 2, row_h)
	content_h := f32(len(filtered)) * row_h
	max_scroll := max(content_h - body_h, 0)

	body_sig := signal_from_key(ctx, body_key, false, false, false, false)
	sb_sig := signal_from_key(ctx, sb_key, false)
	sb := get_box(ctx, sb_key)

	if max_scroll > 0 && body_box != nil && rect_width(body_box.clipped_rect) > 1 {
		register_wheel_capture_rect(ctx, body_box.clipped_rect)
	}
	if body_sig.scroll_delta.y != 0 && max_scroll > 0 {
		step_mult := (ctx.scroll_config.wheel_step > 0 ? ctx.scroll_config.wheel_step : 36.0) / 36.0
		state.scroll_target_y = clamp(state.scroll_target_y - body_sig.scroll_delta.y * row_h * 3.0 * step_mult, 0, max_scroll)
		if body_sig.scroll_delta.y > 0 {
			state.auto_scroll = false
		}
	}
	if (pressed(sb_sig) || dragging(sb_sig)) && rect_height(sb_sig.rect) > 10 && max_scroll > 0 {
		t := clamp((ctx.input.pointer_pos.y - sb_sig.rect.y0) / rect_height(sb_sig.rect), 0, 1)
		state.scroll_target_y = t * max_scroll
		state.scroll_y = state.scroll_target_y
		state.auto_scroll = t > 0.98
	}
	if state.auto_scroll && len(entries) != state.last_count {
		state.scroll_target_y = max_scroll
	}
	state.last_count = len(entries)
	state.scroll_target_y = clamp(state.scroll_target_y, 0, max_scroll)
	step_scroll_value(ctx, &state.scroll_y, state.scroll_target_y, ctx.scroll_config.smooth, 24.0, 0.25)

	first_vis := clamp(int(math.floor(state.scroll_y / row_h)) - 1, 0, len(filtered))
	last_vis := clamp(int(math.ceil((state.scroll_y + body_h) / row_h)) + 1, 0, len(filtered))

	sb_gutter := math.round(12 * m.scale)
	sb_hot := sb != nil ? max(sb.hot_t, sb.active_t) : 0
	sb_w := m.scrollbar_w + (m.scrollbar_hover_w - m.scrollbar_w) * sb_hot
	sb_extra := max_scroll > 0.5 ? alloc_extra(ctx, Draw_Extra{
		kind    = .Scrollbar_Body,
		t0      = sb_w,
		t1      = content_h > 0 ? body_h / content_h : 1.0,
		t2      = max_scroll > 0 ? state.scroll_y / max_scroll : 0.0,
		color_a = color_lerp(p.scrollbar, p.scrollbar_hover, sb_hot),
	}) : nil

	bw := max(u16(m.border_width), 1)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(total_h)},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = flush ? p.bg_0 : p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(flush ? 0 : m.radius_md),
		border          = {color = p.border_subtle, width = clay.BorderOutside(bw)},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Log Console") }
		if !opts.hide_toolbar {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(tb_h)},
					padding         = {left = u16(max(math.round(6 * m.scale), 4)), right = u16(max(math.round(6 * m.scale), 4))},
					childGap        = u16(max(math.round(6 * m.scale), 4)),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
				backgroundColor = flush ? p.bg_0 : p.bg_2,
				border          = {color = p.border_subtle, width = {bottom = bw}},
			}) {
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow({min = math.round(110 * m.scale), max = math.round(210 * m.scale)})}}}) {
					search_field(ctx, frame_fmt(ctx, "##lc_q_%x", u32(key)), &state.filter, "Filter logs...", FONT_ID_MONO)
				}
				lv_names := [4]string{"DBG", "INF", "WRN", "ERR"}
				chip_h := max(m.control_h - math.round(4 * m.scale), math.round(24 * m.scale))
				for lv := 0; lv < 4; lv += 1 {
					lk, _ := key_from_string("##lc_lv", u32(key) * 67 + u32(lv + 1))
					lsig := signal_from_key(ctx, lk, false)
					lb := get_box(ctx, lk)
					lhot := lb != nil ? lb.hot_t : 0
					active := int(state.min_level) == lv
					if clicked(lsig) {
						state.min_level = Log_Level(lv)
						state.scroll_target_y = 0
					}
					if clay.UI(clay_id(lk))({
						layout = {
							sizing         = {width = clay.SizingFit(), height = clay.SizingFixed(chip_h)},
							padding        = {left = u16(max(math.round(8 * m.scale), 6)), right = u16(max(math.round(8 * m.scale), 6))},
							childAlignment = {x = .Center, y = .Center},
						},
						backgroundColor = active ? p.control_active_bg : color_alpha(p.bg_control_hover, lhot * 0.8),
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
						border          = active ? clay.BorderElementConfig{} : clay.BorderElementConfig{color = p.border_subtle, width = clay.BorderOutside(bw)},
					}) {
						clay.TextDynamic(lv_names[lv], clay.TextElementConfig{
							textColor = active ? p.control_active_fg : color_lerp(p.text_secondary, p.text_primary, lhot),
							fontId    = FONT_ID_MONO,
							fontSize  = m.font_size_xs,
							wrapMode  = .None,
						})
					}
				}
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
				if clicked(icon_button(ctx, frame_fmt(ctx, "##lc_fol_%x", u32(key)), ICON_ARROW_DOWN, state.auto_scroll ? .Primary : .Ghost, 26)) {
					state.auto_scroll = !state.auto_scroll
					if state.auto_scroll {
						state.scroll_target_y = max_scroll
					}
				}
				if clicked(icon_button(ctx, frame_fmt(ctx, "##lc_cpy_%x", u32(key)), ICON_COPY, .Ghost, 26)) {
					cb := strings.Builder{}
					strings.builder_init(&cb, context.temp_allocator)
					for idx in filtered {
						en := entries[idx]
						if opts.show_timestamps && len(en.timestamp) > 0 {
							strings.write_string(&cb, en.timestamp)
							strings.write_byte(&cb, ' ')
						}
						strings.write_string(&cb, lv_names[int(en.level)])
						strings.write_byte(&cb, ' ')
						strings.write_string(&cb, en.message)
						strings.write_byte(&cb, '\n')
					}
					sdl3.SetClipboardText(strings.clone_to_cstring(strings.to_string(cb), context.temp_allocator))
				}
				if opts.show_clear {
					if clicked(icon_button(ctx, frame_fmt(ctx, "##lc_clr_%x", u32(key)), ICON_TRASH_2, .Ghost, 26)) {
						cleared = true
					}
				}
			}
		}

		if clay.UI(clay_id(body_key))({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
				layoutDirection = .LeftToRight,
			},
		}) {
			if len(filtered) == 0 {
				if clay.UI()({
					layout = {
						sizing         = {width = clay.SizingGrow(), height = clay.SizingGrow()},
						childAlignment = {x = .Center, y = .Center},
					},
				}) {
					clay.Text("No matching log entries", clay.TextElementConfig{textColor = p.text_muted, fontId = FONT_ID_MONO, fontSize = m.font_size_xs})
				}
			} else {
				pad_x := u16(max(math.round(10 * m.scale), 6))
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
						layoutDirection = .TopToBottom,
					},
					clip = {vertical = true, childOffset = {0, -state.scroll_y}},
				}) {
					if first_vis > 0 {
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(f32(first_vis) * row_h)}}}) {}
					}
					lv_tags := [4]string{"DBG", "INF", "WRN", "ERR"}
					for vi := first_vis; vi < last_vis; vi += 1 {
						en := entries[filtered[vi]]
						lv_col := p.text_muted
						msg_col := p.text_secondary
						switch en.level {
						case .Debug: lv_col = p.text_muted;  msg_col = p.text_muted
						case .Info:  lv_col = p.info;        msg_col = p.text_primary
						case .Warn:  lv_col = p.warning;     msg_col = p.text_primary
						case .Error: lv_col = p.danger;      msg_col = p.danger
						}
						if clay.UI()({
							layout = {
								sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
								padding         = {left = pad_x, right = u16(sb_gutter)},
								childGap        = u16(max(math.round(8 * m.scale), 6)),
								childAlignment  = {y = .Center},
								layoutDirection = .LeftToRight,
							},
							backgroundColor = en.level == .Error ? color_alpha(p.danger, 0.08) : (en.level == .Warn ? color_alpha(p.warning, 0.06) : [4]f32{}),
						}) {
							if opts.show_timestamps && len(en.timestamp) > 0 {
								clay.TextDynamic(en.timestamp, clay.TextElementConfig{textColor = p.text_muted, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
							}
							clay.TextDynamic(lv_tags[int(en.level)], clay.TextElementConfig{textColor = lv_col, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
							clay.TextDynamic(en.message, clay.TextElementConfig{textColor = msg_col, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
						}
					}
					if last_vis < len(filtered) {
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(f32(len(filtered) - last_vis) * row_h)}}}) {}
					}
				}
				if clay.UI(clay_id(sb_key))({
					layout = {sizing = {width = clay.SizingFixed(sb_gutter), height = clay.SizingGrow()}},
					floating = {
						attachTo           = .Parent,
						attachment         = {element = .RightTop, parent = .RightTop},
						clipTo             = .AttachedParent,
						zIndex             = 10,
						pointerCaptureMode = .Capture,
					},
					custom = {customData = sb_extra},
				}) {}
			}
		}
	}
	return cleared
}

// ============================================================================
// Document Tabs (Closable + Dirty Dot)
// ============================================================================

Doc_Tab :: struct {
	label:    string,
	icon:     rune,
	dirty:    bool,
	closable: bool,
}

Doc_Tabs_Result :: struct {
	selected_changed: bool,
	closed_idx:       int,
	new_clicked:      bool,
}

document_tabs :: proc(
	ctx: ^Context,
	id: string,
	items: []Doc_Tab,
	selected: ^int,
	show_add: bool = false,
) -> Doc_Tabs_Result {
	res := Doc_Tabs_Result{closed_idx = -1}
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)
	cur_depth := overlay_depth(ctx)
	check_pos := ctx.input.mouse_pressed[0] ? input_press_pos(ctx, 0) : (ctx.input.mouse_released[0] ? input_release_pos(ctx, 0) : ctx.input.pointer_pos)
	bar_h := math.round(34 * m.scale)
	bw := max(u16(m.border_width), 1)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(bar_h)},
			padding         = {left = u16(max(math.round(4 * m.scale), 2)), right = u16(max(math.round(4 * m.scale), 2)), top = u16(max(math.round(3 * m.scale), 2))},
			childGap        = u16(max(math.round(2 * m.scale), 1)),
			childAlignment  = {y = .Bottom},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = flush ? p.bg_0 : p.bg_1,
		border          = {color = p.border_subtle, width = {bottom = bw}},
		clip            = {horizontal = true},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Document Tabs") }
		for item, idx in items {
			tk, _ := key_from_string("##dtab", u32(key) * 41 + u32(idx + 1))
			xk, _ := key_from_string("##dtab_x", u32(key) * 47 + u32(idx + 1))
			close_hit := false
			if item.closable {
				if ctx.active_key == xk {
					close_hit = true
				} else if xb := get_box(ctx, xk, false); xb != nil && rect_width(xb.clipped_rect) > 0 {
					if rect_contains(xb.clipped_rect, check_pos) && !point_in_blacklist(ctx, check_pos, cur_depth) {
						close_hit = true
					}
				}
			}

			tsig := signal_from_key(ctx, tk, true, false, false, !close_hit)
			tb := get_box(ctx, tk)
			thot := tb != nil ? tb.hot_t : 0
			is_sel := idx == selected^

			if clicked(tsig) && !close_hit && idx != selected^ {
				selected^ = idx
				res.selected_changed = true
			}
			if item.closable && (.Mouse_Over in tsig.flags) && ctx.input.mouse_released[1] {
				res.closed_idx = idx
			}

			tbg := is_sel ? (flush ? p.bg_1 : p.bg_2) : color_alpha(p.bg_control_hover, thot * 0.65)
			rad := flush ? f32(0) : m.radius_sm
			if clay.UI(clay_id(tk))({
				layout = {
					sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(bar_h - math.round(3 * m.scale))},
					padding         = {left = u16(max(math.round(10 * m.scale), 8)), right = u16(max(math.round(8 * m.scale), 6))},
					childGap        = u16(max(math.round(6 * m.scale), 4)),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
				backgroundColor = tbg,
				cornerRadius    = {topLeft = rad, topRight = rad},
				border          = is_sel ? clay.BorderElementConfig{color = p.border_hover, width = {left = bw, right = bw, top = bw}} : clay.BorderElementConfig{},
			}) {
				if item.icon != 0 {
					icon(ctx, item.icon, u16(max(math.round(13 * m.scale), 11)), is_sel ? p.text_primary : p.text_muted)
				}
				clay.TextDynamic(item.label, clay.TextElementConfig{
					textColor = is_sel ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, thot),
					fontSize  = m.font_size_sm,
					wrapMode  = .None,
				})
				if item.dirty || item.closable {
					slot_sz := math.round(16 * m.scale)
					show_x := item.closable && (!item.dirty || thot >= 0.1 || close_hit)
					xhot: f32 = 0
					if item.closable {
						xsig := signal_from_key(ctx, xk, false)
						xb := get_box(ctx, xk)
						xhot = xb != nil ? xb.hot_t : 0
						if clicked(xsig) {
							res.closed_idx = idx
						}
					}
					if clay.UI(clay_id(xk))({
						layout = {
							sizing         = {width = clay.SizingFixed(slot_sz), height = clay.SizingFixed(slot_sz)},
							childAlignment = {x = .Center, y = .Center},
						},
						backgroundColor = show_x ? color_alpha(p.bg_control_hover, xhot) : [4]f32{},
						cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
					}) {
						if show_x {
							icon(ctx, ICON_X, u16(max(math.round(11 * m.scale), 9)), color_lerp(p.text_muted, p.text_primary, max(xhot, is_sel ? 0.35 : 0.0)), "x")
						} else {
							d := math.round(6 * m.scale)
							if clay.UI()({
								layout = {sizing = {width = clay.SizingFixed(d), height = clay.SizingFixed(d)}},
								backgroundColor = p.accent,
								cornerRadius = clay.CornerRadiusAll(d * 0.5),
							}) {}
						}
					}
				}
			}
		}
		if show_add {
			if clicked(icon_button(ctx, frame_fmt(ctx, "##dtab_add_%x", u32(key)), ICON_PLUS, .Ghost, 24)) {
				res.new_clicked = true
			}
		}
	}
	return res
}

// ============================================================================
// Menu Bar
// ============================================================================

Menu_Bar_Menu :: struct {
	label: string,
	items: []Menu_Item,
}

Menu_Bar_Result :: struct {
	menu_idx: int,
	item_idx: int,
}

menu_bar :: proc(
	ctx: ^Context,
	id: string,
	menus: []Menu_Bar_Menu,
	open_idx: ^int,
) -> Menu_Bar_Result {
	res := Menu_Bar_Result{menu_idx = -1, item_idx = -1}
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)
	bar_h := math.round(30 * m.scale)
	bw := max(u16(m.border_width), 1)
	anchor_keys := make([]Key, len(menus), context.temp_allocator)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(bar_h)},
			padding         = {left = u16(max(math.round(4 * m.scale), 2)), right = u16(max(math.round(4 * m.scale), 2))},
			childGap        = u16(max(math.round(2 * m.scale), 1)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = flush ? p.bg_0 : p.bg_1,
		border          = {color = p.border_subtle, width = {bottom = bw}},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Menu Bar") }
		for menu, idx in menus {
			mk, _ := key_from_string("##mb_item", u32(key) * 59 + u32(idx + 1))
			anchor_keys[idx] = mk
			msig := signal_from_key(ctx, mk, false)
			mb := get_box(ctx, mk)
			mhot := mb != nil ? mb.hot_t : 0
			is_open := open_idx^ == idx

			if clicked(msig) {
				open_idx^ = is_open ? -1 : idx
			} else if open_idx^ >= 0 && open_idx^ != idx && (.Mouse_Over in msig.flags) {
				open_idx^ = idx
			}

			if clay.UI(clay_id(mk))({
				layout = {
					sizing         = {width = clay.SizingFit(), height = clay.SizingFixed(bar_h - math.round(6 * m.scale))},
					padding        = {left = u16(max(math.round(10 * m.scale), 8)), right = u16(max(math.round(10 * m.scale), 8))},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = is_open ? p.bg_control_hover : color_alpha(p.bg_control_hover, mhot * 0.7),
				cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			}) {
				clay.TextDynamic(menu.label, clay.TextElementConfig{
					textColor = is_open ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, mhot),
					fontSize  = m.font_size_sm,
					wrapMode  = .None,
				})
			}
		}
	}

	if open_idx^ >= 0 && open_idx^ < len(menus) {
		idx := open_idx^
		dd_open := true
		dd_id := frame_fmt(ctx, "##mb_dd_%x_%d", u32(key), idx)
		chosen := dropdown_menu(ctx, dd_id, anchor_keys[idx], &dd_open, menus[idx].items, 212, .Bottom)
		if chosen >= 0 {
			res.menu_idx = idx
			res.item_idx = chosen
			open_idx^ = -1
		} else if !dd_open {
			open_idx^ = -1
		}
	}
	return res
}

// ============================================================================
// Group 3: Inputs & Pickers (file_dropzone, filter_chips, toggle_group, scrub_field, otp_input)
// ============================================================================

file_dropzone :: proc(
	ctx: ^Context,
	id: string,
	title: string = "Drop files here or click to browse",
	subtitle: string = "",
	icon_rune: rune = ICON_UPLOAD,
	height: f32 = 104,
) -> (dropped_path: string, browse_clicked: bool) {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "File Dropzone") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	hot_t := b != nil ? b.hot_t : 0
	is_over_drop := ctx.input.drop_active && b != nil && rect_contains(b.clipped_rect, ctx.input.drop_pos)

	if ctx.input.drop_file_len > 0 && b != nil && rect_contains(b.clipped_rect, ctx.input.drop_pos) {
		dropped_path = frame_clone(ctx, string(ctx.input.drop_file_buf[:ctx.input.drop_file_len]))
	}
	if clicked(sig) {
		browse_clicked = true
	}

	bg := is_over_drop ? color_alpha(p.accent, 0.10) : color_lerp(is_flush(ctx) ? p.bg_0 : p.bg_input, p.bg_2, hot_t * 0.5)
	brd := is_over_drop ? p.accent : color_lerp(p.border_default, p.border_hover, hot_t)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(max(height, 72) * m.scale))},
			padding         = clay.PaddingAll(u16(max(math.round(16 * m.scale), 10))),
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {x = .Center, y = .Center},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_lg),
		border          = {color = brd, width = clay.BorderOutside(max(u16(m.border_width), 1))},
	}) {
		if icon_rune != 0 {
			icon(ctx, icon_rune, u16(max(math.round(22 * m.scale), 16)), is_over_drop ? p.accent : p.text_muted)
		}
		clay.TextDynamic(title, clay.TextElementConfig{
			textColor = is_over_drop ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, hot_t),
			fontSize  = m.font_size_sm,
		})
		if len(subtitle) > 0 {
			clay.TextDynamic(subtitle, clay.TextElementConfig{
				textColor = p.text_muted,
				fontSize  = m.font_size_xs,
			})
		}
	}
	return dropped_path, browse_clicked
}

filter_chips :: proc(
	ctx: ^Context,
	id: string,
	labels: []string,
	selected: []bool,
) -> (changed: bool) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	count := min(len(labels), len(selected))
	chip_h := max(m.control_h - math.round(4 * m.scale), math.round(26 * m.scale))
	bw := max(u16(m.border_width), 1)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Filter Chips") }
		for i := 0; i < count; i += 1 {
			ck, _ := key_from_string("##fchip", u32(key) * 31 + u32(i + 1))
			csig := signal_from_key(ctx, ck)
			cb := get_box(ctx, ck)
			chot := cb != nil ? cb.hot_t : 0
			active := selected[i]
			if clicked(csig) {
				selected[i] = !selected[i]
				active = selected[i]
				changed = true
			}
			rad := ctx.shape == .Square ? f32(0) : chip_h * 0.5
			bg := active ? color_lerp(p.selection_bg, p.bg_control_hover, chot) : color_lerp(p.secondary_btn_bg, p.bg_control_hover, chot)
			brd := active ? p.selection_border : color_lerp(p.secondary_btn_border, p.border_hover, chot)
			fg := active ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, chot)
			if clay.UI(clay_id(ck))({
				layout = {
					sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(chip_h)},
					padding         = {left = u16(max(math.round(12 * m.scale), 8)), right = u16(max(math.round(12 * m.scale), 8))},
					childGap        = u16(max(math.round(5 * m.scale), 3)),
					childAlignment  = {x = .Center, y = .Center},
					layoutDirection = .LeftToRight,
				},
				backgroundColor = bg,
				cornerRadius    = clay.CornerRadiusAll(rad),
				border          = {color = brd, width = clay.BorderOutside(bw)},
			}) {
				if active {
					icon(ctx, ICON_CHECK, u16(max(math.round(12 * m.scale), 10)), fg)
				}
				clay.TextDynamic(labels[i], clay.TextElementConfig{
					textColor = fg,
					fontSize  = m.font_size_xs,
					wrapMode  = .None,
				})
			}
		}
	}
	return changed
}

toggle_group :: proc(
	ctx: ^Context,
	id: string,
	labels: []string,
	selected: []bool,
	multi: bool = true,
) -> (changed: bool) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	count := min(len(labels), len(selected))
	bw := max(u16(m.border_width), 1)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(m.control_h)},
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = p.border_default, width = clay.BorderOutside(bw)},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Toggle Group") }
		for i := 0; i < count; i += 1 {
			tk, _ := key_from_string("##tgrp", u32(key) * 37 + u32(i + 1))
			tsig := signal_from_key(ctx, tk)
			tb := get_box(ctx, tk)
			thot := tb != nil ? tb.hot_t : 0
			active := selected[i]
			if clicked(tsig) {
				if multi {
					selected[i] = !selected[i]
				} else {
					for j := 0; j < count; j += 1 { selected[j] = j == i }
				}
				active = selected[i]
				changed = true
			}
			if clay.UI(clay_id(tk))({
				layout = {
					sizing         = {width = clay.SizingFit(), height = clay.SizingGrow()},
					padding        = {left = u16(max(math.round(12 * m.scale), 8)), right = u16(max(math.round(12 * m.scale), 8))},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = active ? p.control_active_bg : color_alpha(p.bg_control_hover, thot),
				border          = i > 0 ? clay.BorderElementConfig{color = p.border_default, width = {left = bw}} : clay.BorderElementConfig{},
			}) {
				clay.TextDynamic(labels[i], clay.TextElementConfig{
					textColor = active ? p.control_active_fg : color_lerp(p.text_secondary, p.text_primary, thot),
					fontSize  = m.font_size_sm,
					wrapMode  = .None,
				})
			}
		}
	}
	return changed
}

scrub_field :: proc(
	ctx: ^Context,
	id: string,
	label: string,
	value: ^f32,
	min_v, max_v: f32,
	step: f32 = 0.5,
	unit: string = "",
	decimals: int = 1,
	width: f32 = 160,
) -> (changed: bool) {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Scrub Field") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)

	if b != nil && rect_width(b.clipped_rect) > 1 {
		register_wheel_capture_rect(ctx, b.clipped_rect)
	}
	rw := rect_width(sig.rect)
	span := max(max_v - min_v, 1e-4)
	if (pressed(sig) || dragging(sig)) && b != nil && rw > 2 {
		fine := (sdl3.GetModState() & {.LSHIFT, .RSHIFT}) != {}
		if pressed(sig) {
			b.anim_x = input_press_pos(ctx, 0).x
			if fine {
				b.anim_w = value^
			}
		}
		nv: f32
		if fine && dragging(sig) {
			dx := ctx.input.pointer_pos.x - b.anim_x
			nv = clamp(b.anim_w + (dx / rw) * span * 0.15, min_v, max_v)
		} else {
			px := pressed(sig) ? input_press_pos(ctx, 0).x : ctx.input.pointer_pos.x
			t := clamp((px - sig.rect.x0) / rw, 0, 1)
			nv = min_v + t * span
			if step > 0 {
				nv = clamp(min_v + math.round((nv - min_v) / step) * step, min_v, max_v)
			}
			if pressed(sig) {
				b.anim_w = nv
			}
		}
		if math.abs(nv - value^) > 1e-4 {
			value^ = nv
			changed = true
		}
	}
	if sig.scroll_delta.y != 0 {
		nv := clamp(value^ + sig.scroll_delta.y * step, min_v, max_v)
		if math.abs(nv - value^) > 1e-4 {
			value^ = nv
			changed = true
		}
	}

	hot_t := b != nil ? b.hot_t : 0
	is_drag := ctx.active_key == key && ctx.active_button == 0
	frac := clamp((value^ - min_v) / max(max_v - min_v, 1e-4), 0, 1)
	fill_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Progress_Fill,
		t0           = frac,
		color_a      = color_alpha(p.accent, is_drag ? 0.22 : 0.12),
		corner_radii = {m.radius_md, m.radius_md, m.radius_md, m.radius_md},
	})
	val_s: string
	switch clamp(decimals, 0, 3) {
	case 0: val_s = frame_fmt(ctx, "%d%s", int(math.round(value^)), unit)
	case 1: val_s = frame_fmt(ctx, "%.1f%s", value^, unit)
	case 2: val_s = frame_fmt(ctx, "%.2f%s", value^, unit)
	case 3: val_s = frame_fmt(ctx, "%.3f%s", value^, unit)
	}
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(math.round(max(width, 110) * m.scale)), height = clay.SizingFixed(m.control_h)},
			padding         = {left = u16(max(math.round(10 * m.scale), 8)), right = u16(max(math.round(10 * m.scale), 8))},
			childGap        = u16(m.gap),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = color_lerp(p.bg_input, p.bg_2, hot_t * 0.5),
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = {color = is_drag ? p.accent : color_lerp(p.border_default, p.border_hover, hot_t), width = clay.BorderOutside(max(u16(m.border_width), 1))},
		clip            = {horizontal = true, vertical = true},
	}) {
		if clay.UI()({
			layout = {sizing = {width = clay.SizingFixed(math.round(max(width, 110) * m.scale)), height = clay.SizingFixed(m.control_h)}},
			floating = {
				attachTo           = .Parent,
				attachment         = {element = .LeftTop, parent = .LeftTop},
				clipTo             = .AttachedParent,
				pointerCaptureMode = .Passthrough,
			},
			custom = {customData = fill_extra},
		}) {}
		clay.TextDynamic(label, clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_xs, wrapMode = .None})
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
		clay.TextDynamic(val_s, clay.TextElementConfig{textColor = p.text_primary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
	}
	return changed
}

OTP_MAX_DIGITS :: 8

OTP_State :: struct {
	digits: [OTP_MAX_DIGITS]u8,
	count:  int,
	cursor: int,
}

otp_str :: proc(s: ^OTP_State) -> string {
	return string(s.digits[:clamp(s.count, 0, OTP_MAX_DIGITS)])
}

otp_input :: proc(
	ctx: ^Context,
	id: string,
	state: ^OTP_State,
	length: int = 6,
) -> (completed: bool) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	n := clamp(length, 3, OTP_MAX_DIGITS)
	state.count = clamp(state.count, 0, n)
	state.cursor = clamp(state.cursor, 0, n - 1)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "OTP Input") }
	if pressed(sig) {
		ctx.focused_key = key
		ctx.text_edit_key = key
	}
	focused := ctx.focused_key == key
	if focused {
		for i := 0; i < ctx.input.key_event_count; i += 1 {
			ev := ctx.input.key_events[i]
			switch ev.key {
			case sdl3.K_LEFT:  state.cursor = max(state.cursor - 1, 0)
			case sdl3.K_RIGHT: state.cursor = min(state.cursor + 1, n - 1)
			case sdl3.K_BACKSPACE:
				if state.digits[state.cursor] != 0 {
					state.digits[state.cursor] = 0
				} else if state.cursor > 0 {
					state.cursor -= 1
					state.digits[state.cursor] = 0
				}
			case sdl3.K_ESCAPE:
				ctx.text_edit_key = 0
			case sdl3.K_V:
				if (.LCTRL in ev.mod || .RCTRL in ev.mod) {
					if raw := sdl3.GetClipboardText(); raw != nil {
						clip := string(cstring(raw))
						for j := 0; j < len(clip) && state.cursor < n; j += 1 {
							ch := clip[j]
							if ch >= '0' && ch <= '9' {
								state.digits[state.cursor] = ch
								state.cursor += 1
							}
						}
						state.cursor = min(state.cursor, n - 1)
						sdl3.free(raw)
					}
				}
			}
		}
		for j := 0; j < ctx.input.text_len && state.cursor < n; j += 1 {
			ch := ctx.input.text_buf[j]
			if ch >= '0' && ch <= '9' {
				state.digits[state.cursor] = ch
				state.cursor = min(state.cursor + 1, n - 1)
			}
		}
		filled := 0
		for j := 0; j < n; j += 1 {
			if state.digits[j] != 0 { filled += 1 }
		}
		state.count = filled
		if filled == n && ctx.input.text_len > 0 {
			completed = true
		}
	}

	cell_w := math.round(38 * m.scale)
	cell_h := math.round(44 * m.scale)
	bw := max(u16(m.border_width), 1)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		for i := 0; i < n; i += 1 {
			if n == 6 && i == 3 {
				clay.Text("-", clay.TextElementConfig{textColor = p.text_muted, fontId = FONT_ID_MONO, fontSize = m.font_size_md})
			}
			ck, _ := key_from_string("##otp_c", u32(key) * 43 + u32(i + 1))
			csig := signal_from_key(ctx, ck, false)
			if clicked(csig) {
				state.cursor = i
				ctx.focused_key = key
				ctx.text_edit_key = key
			}
			is_cur := focused && state.cursor == i
			ch := state.digits[i]
			txt := ch != 0 ? frame_fmt(ctx, "%c", rune(ch)) : ""
			if clay.UI(clay_id(ck))({
				layout = {
					sizing         = {width = clay.SizingFixed(cell_w), height = clay.SizingFixed(cell_h)},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = p.bg_input,
				cornerRadius    = clay.CornerRadiusAll(m.radius_md),
				border          = {color = is_cur ? p.accent : p.border_default, width = clay.BorderOutside(bw)},
			}) {
				if len(txt) > 0 {
					clay.TextDynamic(txt, clay.TextElementConfig{textColor = p.text_primary, fontId = FONT_ID_MONO, fontSize = u16(max(math.round(18 * m.scale), 14)), wrapMode = .None})
				} else if is_cur {
					ctx.is_animating = true
					if caret_blink_visible(ctx) {
						clay.Text("|", clay.TextElementConfig{textColor = p.accent, fontId = FONT_ID_MONO, fontSize = m.font_size_md, wrapMode = .None})
					}
				}
			}
		}
	}
	return completed
}

// ============================================================================
// Group 3: Navigation & Lists (pagination, stepper, reorderable_list)
// ============================================================================

pagination :: proc(
	ctx: ^Context,
	id: string,
	page: ^int,
	total_pages: int,
) -> (changed: bool) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	tp := max(total_pages, 1)
	page^ = clamp(page^, 0, tp - 1)
	sz := max(m.control_h - math.round(2 * m.scale), math.round(28 * m.scale))
	bw := max(u16(m.border_width), 1)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(4 * m.scale), 3)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Pagination") }
		if clicked(icon_button(ctx, frame_fmt(ctx, "##pg_prev_%x", u32(key)), ICON_CHEVRON_LEFT, .Secondary, sz)) && page^ > 0 {
			page^ -= 1
			changed = true
		}
		lo := max(page^ - 1, 0)
		hi := min(page^ + 1, tp - 1)
		show_btn :: proc(ctx: ^Context, key: Key, idx: int, page: ^int, sz: f32, bw: u16, changed: ^bool) {
			m := metrics(ctx)
			p := palette(ctx)
			pk, _ := key_from_string("##pg_n", u32(key) * 53 + u32(idx + 1))
			psig := signal_from_key(ctx, pk)
			pb := get_box(ctx, pk)
			phot := pb != nil ? pb.hot_t : 0
			active := page^ == idx
			if clicked(psig) && page^ != idx {
				page^ = idx
				changed^ = true
			}
			if clay.UI(clay_id(pk))({
				layout = {
					sizing         = {width = clay.SizingFixed(sz), height = clay.SizingFixed(sz)},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = active ? p.control_active_bg : color_alpha(p.bg_control_hover, phot),
				cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
				border          = active ? clay.BorderElementConfig{} : clay.BorderElementConfig{color = p.border_subtle, width = clay.BorderOutside(bw)},
			}) {
				clay.TextDynamic(frame_fmt(ctx, "%d", idx + 1), clay.TextElementConfig{
					textColor = active ? p.control_active_fg : color_lerp(p.text_secondary, p.text_primary, phot),
					fontId    = FONT_ID_MONO,
					fontSize  = m.font_size_xs,
					wrapMode  = .None,
				})
			}
		}
		if lo > 0 {
			show_btn(ctx, key, 0, page, sz, bw, &changed)
			if lo > 1 { clay.Text("...", clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_xs}) }
		}
		for i := lo; i <= hi; i += 1 {
			show_btn(ctx, key, i, page, sz, bw, &changed)
		}
		if hi < tp - 1 {
			if hi < tp - 2 { clay.Text("...", clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_xs}) }
			show_btn(ctx, key, tp - 1, page, sz, bw, &changed)
		}
		if clicked(icon_button(ctx, frame_fmt(ctx, "##pg_next_%x", u32(key)), ICON_CHEVRON_RIGHT, .Secondary, sz)) && page^ < tp - 1 {
			page^ += 1
			changed = true
		}
	}
	return changed
}

stepper :: proc(
	ctx: ^Context,
	id: string,
	steps: []string,
	active: ^int,
) -> (changed: bool) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	if len(steps) == 0 { return false }
	active^ = clamp(active^, 0, len(steps) - 1)
	dot_sz := math.round(24 * m.scale)

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(8 * m.scale), 6)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Stepper") }
		for step_lbl, i in steps {
			if i > 0 {
				if clay.UI()({
					layout = {sizing = {width = clay.SizingGrow({min = 12}), height = clay.SizingFixed(max(math.round(1.5 * m.scale), 1))}},
					backgroundColor = i <= active^ ? p.control_active_bg : p.border_default,
				}) {}
			}
			sk, _ := key_from_string("##step", u32(key) * 61 + u32(i + 1))
			ssig := signal_from_key(ctx, sk)
			if clicked(ssig) && active^ != i {
				active^ = i
				changed = true
			}
			done := i < active^
			cur := i == active^
			rad := ctx.shape == .Square ? f32(0) : dot_sz * 0.5
			bg := (done || cur) ? p.control_active_bg : p.bg_2
			fg := (done || cur) ? p.control_active_fg : p.text_muted
			if clay.UI(clay_id(sk))({
				layout = {
					sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
					childGap        = u16(max(math.round(6 * m.scale), 4)),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
			}) {
				if clay.UI()({
					layout = {
						sizing         = {width = clay.SizingFixed(dot_sz), height = clay.SizingFixed(dot_sz)},
						childAlignment = {x = .Center, y = .Center},
					},
					backgroundColor = bg,
					cornerRadius    = clay.CornerRadiusAll(rad),
					border          = (done || cur) ? clay.BorderElementConfig{} : clay.BorderElementConfig{color = p.border_default, width = clay.BorderOutside(max(u16(m.border_width), 1))},
				}) {
					if done {
						icon(ctx, ICON_CHECK, u16(max(math.round(13 * m.scale), 10)), fg)
					} else {
						clay.TextDynamic(frame_fmt(ctx, "%d", i + 1), clay.TextElementConfig{textColor = fg, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
					}
				}
				clay.TextDynamic(step_lbl, clay.TextElementConfig{
					textColor = cur ? p.text_primary : (done ? p.text_secondary : p.text_muted),
					fontSize  = m.font_size_xs,
					wrapMode  = .None,
				})
			}
		}
	}
	return changed
}

reorderable_list :: proc(
	ctx: ^Context,
	id: string,
	items: []string,
) -> (moved_from: int, moved_to: int) {
	moved_from = -1
	moved_to = -1
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	b := get_box(ctx, key)
	row_h := math.round(36 * m.scale)
	gap := math.round(4 * m.scale)
	bw := max(u16(m.border_width), 1)
	dragging_idx := -1
	for i := 0; i < len(items); i += 1 {
		rk, _ := key_from_string("##rlist_r", u32(key) * 71 + u32(i + 1))
		if ctx.active_key == rk && ctx.active_button == 0 {
			dragging_idx = i
			break
		}
	}
	if dragging_idx >= 0 && b != nil && ctx.input.mouse_down[0] {
		rel_y := ctx.input.pointer_pos.y - b.rect.y0
		target := clamp(int(math.floor(rel_y / max(row_h + gap, 1))), 0, len(items) - 1)
		if target != dragging_idx {
			tmp := items[dragging_idx]
			if target > dragging_idx {
				for k := dragging_idx; k < target; k += 1 { items[k] = items[k + 1] }
			} else {
				for k := dragging_idx; k > target; k -= 1 { items[k] = items[k - 1] }
			}
			items[target] = tmp
			new_rk, _ := key_from_string("##rlist_r", u32(key) * 71 + u32(target + 1))
			ctx.active_key = new_rk
			moved_from = dragging_idx
			moved_to = target
			dragging_idx = target
		}
	}

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(gap),
			layoutDirection = .TopToBottom,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Reorderable List") }
		for item, i in items {
			rk, _ := key_from_string("##rlist_r", u32(key) * 71 + u32(i + 1))
			rsig := signal_from_key(ctx, rk)
			rb := get_box(ctx, rk)
			rhot := rb != nil ? rb.hot_t : 0
			is_drag := i == dragging_idx
			if hovering(rsig) || is_drag {
				ctx.want_hand = true
			}
			if clay.UI(clay_id(rk))({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
					padding         = {left = u16(max(math.round(10 * m.scale), 8)), right = u16(max(math.round(10 * m.scale), 8))},
					childGap        = u16(max(math.round(8 * m.scale), 6)),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
				backgroundColor = is_drag ? p.bg_2 : color_lerp(p.bg_input, p.bg_control_hover, rhot * 0.45),
				cornerRadius    = clay.CornerRadiusAll(m.radius_md),
				border          = {color = is_drag ? p.accent : p.border_subtle, width = clay.BorderOutside(bw)},
			}) {
				icon(ctx, ICON_GRIP_VERTICAL, m.font_size_sm, is_drag ? p.text_primary : p.text_muted)
				clay.TextDynamic(item, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_sm, wrapMode = .None})
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
				clay.Text("Drag", clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_xs, wrapMode = .None})
			}
		}
	}
	return moved_from, moved_to
}

Reorderable_List_Options :: struct {
	show_index:        bool,
	show_move_buttons: bool,
	show_remove:       bool,
	hide_drag_handle:  bool,
	mutate_in_place:   bool,
	empty_text:        string,
	badges:            []string,
	row_height:        f32,
}

Reorderable_List_Result :: struct {
	moved_from:  int,
	moved_to:    int,
	removed_idx: int,
}

reorderable_list_ex :: proc(
	ctx: ^Context,
	id: string,
	items: []string,
	opts: Reorderable_List_Options = {show_index = true, show_move_buttons = true, show_remove = true},
) -> Reorderable_List_Result {
	res := Reorderable_List_Result{
		moved_from  = -1,
		moved_to    = -1,
		removed_idx = -1,
	}
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	b := get_box(ctx, key, true)
	base_row_h := opts.row_height > 0 ? opts.row_height : 38
	row_h := math.round(base_row_h * m.scale)
	gap := math.round(4 * m.scale)
	bw := max(u16(m.border_width), 1)
	pad_x := u16(max(math.round(10 * m.scale), 8))
	btn_sz: f32 = 24
	parent_disabled := is_disabled(ctx)
	cur_depth := overlay_depth(ctx)
	drag_enabled := !opts.hide_drag_handle

	dragging_idx := -1
	if drag_enabled {
		for i := 0; i < len(items); i += 1 {
			dk, _ := key_from_string("##rlistx_d", u32(key) * 73 + u32(i + 1))
			if ctx.active_key == dk && ctx.active_button == 0 {
				dragging_idx = i
				break
			}
		}
	}

	if dragging_idx >= 0 && b != nil && ctx.input.mouse_down[0] && len(items) > 1 {
		rel_y := ctx.input.pointer_pos.y - b.rect.y0
		target := clamp(int(math.floor(rel_y / max(row_h + gap, 1))), 0, len(items) - 1)
		if target != dragging_idx {
			res.moved_from = dragging_idx
			res.moved_to = target
			if opts.mutate_in_place {
				tmp := items[dragging_idx]
				if target > dragging_idx {
					for k := dragging_idx; k < target; k += 1 { items[k] = items[k + 1] }
				} else {
					for k := dragging_idx; k > target; k -= 1 { items[k] = items[k - 1] }
				}
				items[target] = tmp
			}
			// Keep the active drag locked to the destination slot on the next frame.
			new_dk, _ := key_from_string("##rlistx_d", u32(key) * 73 + u32(target + 1))
			ctx.active_key = new_dk
			dragging_idx = target
		}
	}

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(gap),
			layoutDirection = .TopToBottom,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Reorderable List Ex") }

		if len(items) == 0 {
			empty_lbl := len(opts.empty_text) > 0 ? opts.empty_text : "No items"
			if clay.UI()({
				layout = {
					sizing         = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
					padding        = {left = pad_x, right = pad_x},
					childAlignment = {x = .Center, y = .Center},
				},
				backgroundColor = p.bg_input,
				cornerRadius    = clay.CornerRadiusAll(m.radius_md),
				border          = {color = p.border_subtle, width = clay.BorderOutside(bw)},
			}) {
				clay.TextDynamic(empty_lbl, clay.TextElementConfig{
					textColor = p.text_muted,
					fontSize  = m.font_size_sm,
					wrapMode  = .None,
				})
			}
		} else {
			for item, i in items {
				rk, _ := key_from_string("##rlistx_r", u32(key) * 73 + u32(i + 1))
				dk, _ := key_from_string("##rlistx_d", u32(key) * 73 + u32(i + 1))
				rb := get_box(ctx, rk, true)
				row_hover := rb != nil && rect_width(rb.clipped_rect) > 0 && rect_contains(rb.clipped_rect, ctx.input.pointer_pos) && !point_in_blacklist(ctx, ctx.input.pointer_pos, cur_depth)
				rhot := rb != nil ? rb.hot_t : 0
				is_drag := i == dragging_idx
				if drag_enabled {
					dsig := signal_from_key(ctx, dk, focusable = false, clickable = true)
					if hovering(dsig) || is_drag {
						ctx.want_hand = true
					}
				}

				if clay.UI(clay_id(rk))({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(row_h)},
						padding         = {left = pad_x, right = u16(max(math.round(6 * m.scale), 4))},
						childGap        = u16(max(math.round(6 * m.scale), 4)),
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
					backgroundColor = is_drag ? p.bg_2 : color_lerp(p.bg_input, p.bg_control_hover, (row_hover ? max(rhot, 0.35) : rhot) * 0.45),
					cornerRadius    = clay.CornerRadiusAll(m.radius_md),
					border          = {color = is_drag ? p.accent : p.border_subtle, width = clay.BorderOutside(bw)},
				}) {
					// Separate drag region keeps button clicks from being captured as row drags.
					if clay.UI(clay_id(dk))({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingGrow()},
							childGap        = u16(max(math.round(8 * m.scale), 6)),
							childAlignment  = {y = .Center},
							layoutDirection = .LeftToRight,
						},
					}) {
						if drag_enabled {
							icon(ctx, ICON_GRIP_VERTICAL, m.font_size_sm, is_drag ? p.text_primary : p.text_muted)
						}
						if opts.show_index {
							rank_bg := i == 0 ? p.bg_3 : p.bg_2
							rank_fg := i == 0 ? p.text_primary : p.text_muted
							rank_brd := i == 0 ? p.border_hover : p.border_subtle
							rank_sz := math.round(20 * m.scale)
							if clay.UI()({
								layout = {
									sizing         = {width = clay.SizingFixed(rank_sz), height = clay.SizingFixed(rank_sz)},
									childAlignment = {x = .Center, y = .Center},
								},
								backgroundColor = rank_bg,
								cornerRadius    = clay.CornerRadiusAll(min(m.radius_sm, rank_sz * 0.5)),
								border          = {color = rank_brd, width = clay.BorderOutside(bw)},
							}) {
								clay.TextDynamic(frame_fmt(ctx, "%d", i + 1), clay.TextElementConfig{
									textColor = rank_fg,
									fontSize  = m.font_size_xs,
									fontId    = FONT_ID_MONO,
									wrapMode  = .None,
								})
							}
						}
						clay.TextDynamic(item, clay.TextElementConfig{
							textColor = p.text_primary,
							fontSize  = m.font_size_sm,
							wrapMode  = .None,
						})
						if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
						if i < len(opts.badges) && len(opts.badges[i]) > 0 {
							badge(ctx, opts.badges[i], .Neutral)
						}
					}

					if opts.show_move_buttons {
						up_id := frame_fmt(ctx, "##rlistx_up_%x_%d", u32(key), i)
						dn_id := frame_fmt(ctx, "##rlistx_dn_%x_%d", u32(key), i)
						push_disabled(ctx, parent_disabled || i == 0)
						up_sig := icon_button(ctx, up_id, ICON_CHEVRON_UP, .Ghost, btn_sz, "^")
						pop_disabled(ctx)
						if hovering(up_sig) && i > 0 {
							tooltip(ctx, up_sig.key, "Move up")
						}
						if clicked(up_sig) && i > 0 && res.moved_from < 0 {
							res.moved_from = i
							res.moved_to = i - 1
							if opts.mutate_in_place {
								items[i], items[i - 1] = items[i - 1], items[i]
							}
						}

						push_disabled(ctx, parent_disabled || i == len(items) - 1)
						dn_sig := icon_button(ctx, dn_id, ICON_CHEVRON_DOWN, .Ghost, btn_sz, "v")
						pop_disabled(ctx)
						if hovering(dn_sig) && i < len(items) - 1 {
							tooltip(ctx, dn_sig.key, "Move down")
						}
						if clicked(dn_sig) && i < len(items) - 1 && res.moved_from < 0 {
							res.moved_from = i
							res.moved_to = i + 1
							if opts.mutate_in_place {
								items[i], items[i + 1] = items[i + 1], items[i]
							}
						}
					}

					if opts.show_remove {
						rm_id := frame_fmt(ctx, "##rlistx_rm_%x_%d", u32(key), i)
						rm_sig := icon_button(ctx, rm_id, ICON_X, .Ghost, btn_sz, "x")
						if hovering(rm_sig) {
							tooltip(ctx, rm_sig.key, "Remove")
						}
						if clicked(rm_sig) && res.removed_idx < 0 {
							res.removed_idx = i
						}
					}
				}
			}
		}
	}

	return res
}

// ============================================================================
// Group 3: Media & Data Visualization (bar_chart, line_chart, donut_chart, audio_waveform, image_viewer, image_compare)
// ============================================================================

@(private)
_copy_frame_f32 :: proc(ctx: ^Context, values: []f32) -> []f32 {
	avail := len(ctx.frame_f32_buf) - ctx.frame_f32_used
	n := min(len(values), avail)
	if n <= 0 { return nil }
	start := ctx.frame_f32_used
	copy(ctx.frame_f32_buf[start:start + n], values[:n])
	ctx.frame_f32_used += n
	return ctx.frame_f32_buf[start:start + n]
}

bar_chart :: proc(
	ctx: ^Context,
	id: string,
	values: []f32,
	labels: []string = nil,
	height: f32 = 140,
	color: [4]f32 = {},
) -> (hover_idx: int) {
	hover_idx = -1
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key, focusable = false, clickable = true)
	m := metrics(ctx)
	p := palette(ctx)
	copied := _copy_frame_f32(ctx, values)
	if len(copied) == 0 { return -1 }

	hi: f32 = copied[0]
	for v in copied[1:] { if v > hi { hi = v } }
	if hi <= 0 { hi = 1 }

	if (.Mouse_Over in sig.flags) && rect_width(sig.rect) > 10 {
		rel := clamp((ctx.input.pointer_pos.x - sig.rect.x0) / rect_width(sig.rect), 0, 0.9999)
		hover_idx = clamp(int(rel * f32(len(copied))), 0, len(copied) - 1)
	}
	base_col := color.a > 0.001 ? color : p.accent
	extra := alloc_extra(ctx, Draw_Extra{
		kind       = .Bar_Chart,
		spark_vals = copied,
		t0         = 0,
		t1         = hi * 1.08,
		color_a    = color_alpha(base_col, 0.78),
		color_b    = base_col,
		color_c    = p.border_subtle,
		cursor     = hover_idx,
	})

	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(4 * m.scale), 2)),
			layoutDirection = .TopToBottom,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Bar Chart") }
		if clay.UI(clay_id(key))({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(max(height, 64) * m.scale))}},
			custom = {customData = extra},
		}) {}
		if len(labels) == len(values) && len(labels) > 0 {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					layoutDirection = .LeftToRight,
				},
			}) {
				for lbl, i in labels {
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}, childAlignment = {x = .Center}}}) {
						clay.TextDynamic(lbl, clay.TextElementConfig{
							textColor = i == hover_idx ? p.text_primary : p.text_muted,
							fontId    = FONT_ID_MONO,
							fontSize  = m.font_size_xs,
							wrapMode  = .None,
						})
					}
				}
			}
		}
	}
	return hover_idx
}

line_chart :: proc(
	ctx: ^Context,
	id: string,
	values: []f32,
	labels: []string = nil,
	height: f32 = 140,
	color: [4]f32 = {},
	show_area: bool = true,
) -> (hover_idx: int) {
	hover_idx = -1
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key, focusable = false, clickable = true)
	m := metrics(ctx)
	p := palette(ctx)
	copied := _copy_frame_f32(ctx, values)
	if len(copied) < 2 { return -1 }

	lo := copied[0]
	hi := copied[0]
	for v in copied[1:] {
		if v < lo { lo = v }
		if v > hi { hi = v }
	}
	pad := (hi - lo) * 0.12
	if pad < 1e-4 { pad = 1 }
	lo -= pad * 0.5
	hi += pad

	if (.Mouse_Over in sig.flags) && rect_width(sig.rect) > 12 {
		rel := clamp((ctx.input.pointer_pos.x - sig.rect.x0) / rect_width(sig.rect), 0, 1)
		hover_idx = clamp(int(math.round(rel * f32(len(copied) - 1))), 0, len(copied) - 1)
	}
	col := color.a > 0.001 ? color : p.accent
	extra := alloc_extra(ctx, Draw_Extra{
		kind       = .Line_Chart,
		spark_vals = copied,
		t0         = lo,
		t1         = hi,
		t2         = 2.0 * m.scale,
		color_a    = col,
		color_b    = color_alpha(p.border_hover, 0.8),
		color_c    = color_alpha(p.border_subtle, 0.8),
		has_pill   = show_area,
		top_color  = color_alpha(col, p.is_dark ? 0.22 : 0.16),
		bot_color  = color_alpha(col, 0.0),
		cursor     = hover_idx,
	})

	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(4 * m.scale), 2)),
			layoutDirection = .TopToBottom,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Line Chart") }
		if clay.UI(clay_id(key))({
			layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(max(height, 64) * m.scale))}},
			custom = {customData = extra},
		}) {}
		if len(labels) > 0 {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					layoutDirection = .LeftToRight,
				},
			}) {
				for lbl, i in labels {
					if i > 0 { if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {} }
					clay.TextDynamic(lbl, clay.TextElementConfig{textColor = p.text_muted, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
				}
			}
		}
	}
	return hover_idx
}

Donut_Slice :: struct {
	label: string,
	value: f32,
	color: [4]f32,
}

donut_chart :: proc(
	ctx: ^Context,
	id: string,
	slices: []Donut_Slice,
	center_label: string = "",
	center_sub: string = "",
	size: f32 = 112,
	stroke: f32 = 14,
) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	vals := make([dynamic]f32, 0, len(slices), context.temp_allocator)
	total: f32 = 0
	for s in slices {
		append(&vals, max(s.value, 0))
		total += max(s.value, 0)
	}
	copied := _copy_frame_f32(ctx, vals[:])
	defaults := [6][4]f32{p.info, p.success, p.warning, p.danger, p.accent, p.text_secondary}
	cols: [6][4]f32
	for i := 0; i < 6; i += 1 {
		cols[i] = (i < len(slices) && slices[i].color.a > 0.001) ? slices[i].color : defaults[i]
	}
	sz := math.round(max(size, 64) * m.scale)
	extra := alloc_extra(ctx, Draw_Extra{
		kind       = .Donut_Chart,
		spark_vals = copied,
		t0         = total,
		t1         = 0.05,
		t2         = stroke * m.scale,
		color_a    = cols[0],
		color_b    = cols[1],
		color_c    = cols[2],
		color_d    = cols[3],
		top_color  = cols[4],
		bot_color  = cols[5],
		cursor     = -1,
	})

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(18 * m.scale), 12)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Donut Chart") }
		if clay.UI()({
			layout = {
				sizing         = {width = clay.SizingFixed(sz), height = clay.SizingFixed(sz)},
				childAlignment = {x = .Center, y = .Center},
			},
			custom = {customData = extra},
		}) {
			if len(center_label) > 0 || len(center_sub) > 0 {
				if clay.UI()({layout = {sizing = {width = clay.SizingFit(), height = clay.SizingFit()}, childAlignment = {x = .Center, y = .Center}, layoutDirection = .TopToBottom}}) {
					if len(center_label) > 0 {
						clay.TextDynamic(center_label, clay.TextElementConfig{textColor = p.text_primary, fontId = FONT_ID_MONO, fontSize = m.font_size_md, wrapMode = .None})
					}
					if len(center_sub) > 0 {
						clay.TextDynamic(center_sub, clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_xs, wrapMode = .None})
					}
				}
			}
		}
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
				childGap        = u16(max(math.round(6 * m.scale), 4)),
				layoutDirection = .TopToBottom,
			},
		}) {
			for sl, i in slices {
				pct := total > 0 ? int(math.round((sl.value / total) * 100)) : 0
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingFixed(math.round(140 * m.scale)), height = clay.SizingFit()},
						childGap        = u16(max(math.round(8 * m.scale), 6)),
						childAlignment  = {y = .Center},
						layoutDirection = .LeftToRight,
					},
				}) {
					sw := math.round(8 * m.scale)
					if clay.UI()({
						layout = {sizing = {width = clay.SizingFixed(sw), height = clay.SizingFixed(sw)}},
						backgroundColor = cols[i % 6],
						cornerRadius = clay.CornerRadiusAll(2),
					}) {}
					clay.TextDynamic(sl.label, clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_xs, wrapMode = .None})
					if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
					clay.TextDynamic(frame_fmt(ctx, "%d%%", pct), clay.TextElementConfig{textColor = p.text_primary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
				}
			}
		}
	}
}

audio_waveform :: proc(
	ctx: ^Context,
	id: string,
	peaks: []f32,
	progress: ^f32,
	height: f32 = 48,
	color: [4]f32 = {},
) -> (scrubbed: bool) {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Audio Waveform") }
	m := metrics(ctx)
	p := palette(ctx)
	copied := _copy_frame_f32(ctx, peaks)
	if len(copied) == 0 { return false }

	if (pressed(sig) || dragging(sig)) && rect_width(sig.rect) > 6 {
		nt := clamp((ctx.input.pointer_pos.x - sig.rect.x0) / rect_width(sig.rect), 0, 1)
		if math.abs(nt - progress^) > 0.001 {
			progress^ = nt
			scrubbed = true
		}
	}
	play_col := color.a > 0.001 ? color : p.accent
	extra := alloc_extra(ctx, Draw_Extra{
		kind       = .Audio_Waveform,
		spark_vals = copied,
		t0         = clamp(progress^, 0, 1),
		color_a    = play_col,
		color_b    = p.slider_track,
		color_c    = p.text_primary,
		focused    = true,
	})
	if clay.UI(clay_id(key))({
		layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(max(height, 28) * m.scale))}},
		custom = {customData = extra},
	}) {}
	return scrubbed
}

Image_Viewer_State :: struct {
	zoom:  f32, // 0 initializes to 1.0
	pan_x: f32,
	pan_y: f32,
}

image_viewer :: proc(
	ctx: ^Context,
	id: string,
	tex: Texture_Handle,
	state: ^Image_Viewer_State,
	width: f32 = 340,
	height: f32 = 190,
) {
	if state.zoom <= 0.05 { state.zoom = 1.0 }
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Image Viewer") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	vw := math.round(max(width, 160) * m.scale)
	vh := math.round(max(height, 100) * m.scale)

	if b != nil && rect_width(b.clipped_rect) > 1 {
		register_wheel_capture_rect(ctx, b.clipped_rect)
	}
	if sig.scroll_delta.y != 0 {
		state.zoom = clamp(state.zoom * (sig.scroll_delta.y > 0 ? 1.15 : 0.87), 0.5, 6.0)
	}
	if pressed(sig) && b != nil {
		b.anim_x = ctx.input.pointer_pos.x - state.pan_x
		b.anim_w = ctx.input.pointer_pos.y - state.pan_y
	}
	if dragging(sig) && b != nil {
		state.pan_x = ctx.input.pointer_pos.x - b.anim_x
		state.pan_y = ctx.input.pointer_pos.y - b.anim_w
	}
	max_px := (state.zoom - 1.0) * 0.5 * vw
	max_py := (state.zoom - 1.0) * 0.5 * vh
	state.pan_x = state.zoom > 1 ? clamp(state.pan_x, -max_px, max_px) : 0
	state.pan_y = state.zoom > 1 ? clamp(state.pan_y, -max_py, max_py) : 0

	inv_z := 1.0 / state.zoom
	cx := 0.5 - state.pan_x / max(vw * state.zoom, 1)
	cy := 0.5 - state.pan_y / max(vh * state.zoom, 1)
	u0 := clamp(cx - inv_z * 0.5, 0, max(1 - inv_z, 0))
	v0 := clamp(cy - inv_z * 0.5, 0, max(1 - inv_z, 0))
	uv := [4]f32{u0, v0, min(u0 + inv_z, 1), min(v0 + inv_z, 1)}

	img_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Image_Quad,
		tex          = tex,
		t0           = 2.0,
		uv           = uv,
		corner_radii = {m.radius_md, m.radius_md, m.radius_md, m.radius_md},
		color_a      = {1, 1, 1, 1},
	})
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingFixed(vw), height = clay.SizingFit()},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			layoutDirection = .TopToBottom,
		},
	}) {
		if clay.UI(clay_id(key))({
			layout = {sizing = {width = clay.SizingFixed(vw), height = clay.SizingFixed(vh)}},
			backgroundColor = p.bg_input,
			cornerRadius    = clay.CornerRadiusAll(m.radius_md),
			border          = {color = p.border_subtle, width = clay.BorderOutside(max(u16(m.border_width), 1))},
		}) {
			if clay.UI()({
				layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingGrow()}},
				custom = {customData = img_extra},
			}) {}
		}
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				childGap        = u16(max(math.round(6 * m.scale), 4)),
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			if clicked(icon_button(ctx, frame_fmt(ctx, "##iv_out_%x", u32(key)), ICON_ZOOM_OUT, .Secondary, 26)) {
				state.zoom = clamp(state.zoom * 0.8, 0.5, 6.0)
			}
			clay.TextDynamic(frame_fmt(ctx, "%d%%", int(math.round(state.zoom * 100))), clay.TextElementConfig{textColor = p.text_primary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
			if clicked(icon_button(ctx, frame_fmt(ctx, "##iv_in_%x", u32(key)), ICON_ZOOM_IN, .Secondary, 26)) {
				state.zoom = clamp(state.zoom * 1.25, 0.5, 6.0)
			}
			if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
			if clicked(button(ctx, frame_fmt(ctx, "Reset##iv_rst_%x", u32(key)), .Ghost)) {
				state.zoom = 1.0
				state.pan_x = 0
				state.pan_y = 0
			}
		}
	}
}

image_compare :: proc(
	ctx: ^Context,
	id: string,
	tex_before: Texture_Handle,
	tex_after: Texture_Handle,
	split: ^f32,
	width: f32 = 340,
	height: f32 = 180,
) {
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Image Compare") }
	m := metrics(ctx)
	p := palette(ctx)
	vw := math.round(max(width, 160) * m.scale)
	vh := math.round(max(height, 100) * m.scale)
	if hovering(sig) || dragging(sig) {
		ctx.want_resize_ew = true
	}
	if (pressed(sig) || dragging(sig)) && rect_width(sig.rect) > 8 {
		split^ = clamp((ctx.input.pointer_pos.x - sig.rect.x0) / rect_width(sig.rect), 0.05, 0.95)
	}
	sp := clamp(split^, 0.05, 0.95)
	lw := math.round(vw * sp)
	rw := max(vw - lw, 0)

	left_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Image_Quad,
		tex          = tex_before,
		t0           = 2.0,
		uv           = {0, 0, sp, 1},
		corner_radii = {m.radius_md, 0, m.radius_md, 0},
		color_a      = {0.65, 0.65, 0.65, 1},
	})
	right_extra := alloc_extra(ctx, Draw_Extra{
		kind         = .Image_Quad,
		tex          = tex_after,
		t0           = 2.0,
		uv           = {sp, 0, 1, 1},
		corner_radii = {0, m.radius_md, 0, m.radius_md},
		color_a      = {1, 1, 1, 1},
	})
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(vw), height = clay.SizingFixed(vh)},
			layoutDirection = .LeftToRight,
		},
		cornerRadius = clay.CornerRadiusAll(m.radius_md),
		border       = {color = p.border_subtle, width = clay.BorderOutside(max(u16(m.border_width), 1))},
		clip         = {horizontal = true, vertical = true},
	}) {
		if clay.UI()({layout = {sizing = {width = clay.SizingFixed(lw), height = clay.SizingFixed(vh)}}, custom = {customData = left_extra}}) {}
		if clay.UI()({layout = {sizing = {width = clay.SizingFixed(2), height = clay.SizingFixed(vh)}}, backgroundColor = p.text_primary}) {}
		if clay.UI()({layout = {sizing = {width = clay.SizingFixed(rw), height = clay.SizingFixed(vh)}}, custom = {customData = right_extra}}) {}
	}
}

// ============================================================================
// Group 3: Dev, Code & Editors (code_block, json_viewer, diff_viewer, markdown_view, property_inspector, key_value_editor)
// ============================================================================

code_block :: proc(
	ctx: ^Context,
	id: string,
	code: string,
	filename: string = "",
	lang: string = "",
) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)
	bw := max(u16(m.border_width), 1)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = flush ? p.bg_0 : p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(flush ? 0 : m.radius_md),
		border          = {color = p.border_subtle, width = clay.BorderOutside(bw)},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Code Block") }
		if len(filename) > 0 || len(lang) > 0 {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(32 * m.scale))},
					padding         = {left = u16(max(math.round(12 * m.scale), 8)), right = u16(max(math.round(6 * m.scale), 4))},
					childGap        = u16(m.gap),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
				backgroundColor = flush ? p.bg_0 : p.bg_2,
				border          = {color = p.border_subtle, width = {bottom = bw}},
			}) {
				if len(filename) > 0 {
					icon(ctx, ICON_FILE_TEXT, m.font_size_xs, p.text_muted)
					clay.TextDynamic(filename, clay.TextElementConfig{textColor = p.text_secondary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
				}
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}}}) {}
				if len(lang) > 0 {
					badge(ctx, lang, .Neutral)
				}
				copy_button(ctx, frame_fmt(ctx, "Copy##cb_cp_%x", u32(key)), code, .Ghost)
			}
		}
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				padding         = clay.PaddingAll(u16(max(math.round(10 * m.scale), 8))),
				childGap        = u16(max(math.round(3 * m.scale), 2)),
				layoutDirection = .TopToBottom,
			},
			clip = {horizontal = true},
		}) {
			rest := code
			ln := 1
			for len(rest) > 0 {
				nl := strings.index_byte(rest, '\n')
				line := nl >= 0 ? rest[:nl] : rest
				if clay.UI()({
					layout = {
						sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
						childGap        = u16(max(math.round(12 * m.scale), 8)),
						layoutDirection = .LeftToRight,
					},
				}) {
					if clay.UI()({layout = {sizing = {width = clay.SizingFixed(math.round(22 * m.scale))}, childAlignment = {x = .Right}}}) {
						clay.TextDynamic(frame_fmt(ctx, "%d", ln), clay.TextElementConfig{textColor = p.text_muted, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
					}
					clay.TextDynamic(len(line) > 0 ? line : " ", clay.TextElementConfig{textColor = p.text_primary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
				}
				ln += 1
				if nl < 0 { break }
				rest = rest[nl + 1:]
			}
		}
	}
}

@(private)
_json_skip_ws :: proc(s: string, pos: ^int) {
	for pos^ < len(s) {
		ch := s[pos^]
		if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' {
			pos^ += 1
		} else {
			break
		}
	}
}

@(private)
_json_parse_str :: proc(s: string, pos: ^int) -> string {
	if pos^ >= len(s) || s[pos^] != '"' { return "" }
	start := pos^
	pos^ += 1
	for pos^ < len(s) {
		if s[pos^] == '\\' && pos^ + 1 < len(s) {
			pos^ += 2
			continue
		}
		if s[pos^] == '"' {
			pos^ += 1
			return s[start:pos^]
		}
		pos^ += 1
	}
	return s[start:]
}

@(private)
_json_render_val :: proc(ctx: ^Context, root_key: Key, label: string, s: string, pos: ^int, depth: int, counter: ^int) {
	_json_skip_ws(s, pos)
	if pos^ >= len(s) || depth > 8 { return }
	m := metrics(ctx)
	p := palette(ctx)
	ch := s[pos^]
	counter^ += 1
	nid := counter^

	if ch == '{' || ch == '[' {
		is_obj := ch == '{'
		close_ch: u8 = is_obj ? '}' : ']'
		nk, _ := key_from_string("##jv_n", u32(root_key) * 73 + u32(nid))
		nb := get_box(ctx, nk)
		if nb != nil && !nb.anim_init {
			nb.toggle_t = depth < 2 ? 1.0 : 0.0
			nb.anim_init = true
		}
		is_open := nb != nil ? (nb.toggle_t > 0.5) : (depth < 2)
		nsig := signal_from_key(ctx, nk, false)
		if clicked(nsig) && nb != nil {
			nb.toggle_t = is_open ? 0.0 : 1.0
			is_open = !is_open
		}
		if clay.UI(clay_id(nk))({
			layout = {
				sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
				padding         = {left = u16(depth * int(math.round(14 * m.scale)))},
				childGap        = u16(max(math.round(4 * m.scale), 2)),
				childAlignment  = {y = .Center},
				layoutDirection = .LeftToRight,
			},
		}) {
			icon(ctx, is_open ? ICON_CHEVRON_DOWN : ICON_CHEVRON_RIGHT, u16(max(math.round(12 * m.scale), 10)), p.text_muted)
			if len(label) > 0 {
				clay.TextDynamic(frame_fmt(ctx, "%s: ", label), clay.TextElementConfig{textColor = p.info, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
			}
			clay.TextDynamic(is_open ? (is_obj ? "{" : "[") : (is_obj ? "{ ... }" : "[ ... ]"), clay.TextElementConfig{textColor = p.text_secondary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
		}
		pos^ += 1
		if is_open {
			for pos^ < len(s) {
				_json_skip_ws(s, pos)
				if pos^ >= len(s) { break }
				if s[pos^] == close_ch {
					pos^ += 1
					break
				}
				child_lbl := ""
				if is_obj {
					child_lbl = _json_parse_str(s, pos)
					_json_skip_ws(s, pos)
					if pos^ < len(s) && s[pos^] == ':' { pos^ += 1 }
				}
				_json_render_val(ctx, root_key, child_lbl, s, pos, depth + 1, counter)
				_json_skip_ws(s, pos)
				if pos^ < len(s) && s[pos^] == ',' { pos^ += 1 }
			}
			if clay.UI()({layout = {padding = {left = u16((depth + 1) * int(math.round(14 * m.scale)))}}}) {
				clay.TextDynamic(is_obj ? "}" : "]", clay.TextElementConfig{textColor = p.text_secondary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
			}
		} else {
			skip_d := 1
			for pos^ < len(s) && skip_d > 0 {
				c := s[pos^]
				pos^ += 1
				if c == '"' {
					for pos^ < len(s) {
						if s[pos^] == '\\' && pos^ + 1 < len(s) { pos^ += 2; continue }
						if s[pos^] == '"' { pos^ += 1; break }
						pos^ += 1
					}
				} else if c == '{' || c == '[' {
					skip_d += 1
				} else if c == '}' || c == ']' {
					skip_d -= 1
				}
			}
		}
		return
	}

	val_str := ""
	val_col := p.text_primary
	if ch == '"' {
		val_str = _json_parse_str(s, pos)
		val_col = p.success
	} else {
		st := pos^
		for pos^ < len(s) && s[pos^] != ',' && s[pos^] != '}' && s[pos^] != ']' && s[pos^] != '\n' {
			pos^ += 1
		}
		val_str = strings.trim_space(s[st:pos^])
		if val_str == "true" || val_str == "false" || val_str == "null" {
			val_col = p.warning
		} else {
			val_col = p.text_primary
		}
	}
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			padding         = {left = u16(depth * int(math.round(14 * m.scale)) + int(math.round(16 * m.scale)))},
			layoutDirection = .LeftToRight,
		},
	}) {
		if len(label) > 0 {
			clay.TextDynamic(frame_fmt(ctx, "%s: ", label), clay.TextElementConfig{textColor = p.info, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
		}
		clay.TextDynamic(val_str, clay.TextElementConfig{textColor = val_col, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
	}
}

json_viewer :: proc(
	ctx: ^Context,
	id: string,
	json_text: string,
) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = clay.PaddingAll(u16(max(math.round(10 * m.scale), 8))),
			childGap        = u16(max(math.round(2 * m.scale), 1)),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_md),
		border          = {color = p.border_subtle, width = clay.BorderOutside(max(u16(m.border_width), 1))},
		clip            = {horizontal = true},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "JSON Viewer") }
		pos := 0
		counter := 0
		_json_render_val(ctx, key, "", json_text, &pos, 0, &counter)
	}
}

diff_viewer :: proc(
	ctx: ^Context,
	id: string,
	unified_diff: string,
	title: string = "",
) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	flush := is_flush(ctx)
	bw := max(u16(m.border_width), 1)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			layoutDirection = .TopToBottom,
		},
		backgroundColor = flush ? p.bg_0 : p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(flush ? 0 : m.radius_md),
		border          = {color = p.border_subtle, width = clay.BorderOutside(bw)},
		clip            = {horizontal = true},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Diff Viewer") }
		if len(title) > 0 {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(30 * m.scale))},
					padding         = {left = u16(max(math.round(10 * m.scale), 8)), right = u16(max(math.round(10 * m.scale), 8))},
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
				backgroundColor = flush ? p.bg_0 : p.bg_2,
				border          = {color = p.border_subtle, width = {bottom = bw}},
			}) {
				clay.TextDynamic(title, clay.TextElementConfig{textColor = p.text_secondary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
			}
		}
		rest := unified_diff
		for len(rest) > 0 {
			nl := strings.index_byte(rest, '\n')
			line := nl >= 0 ? rest[:nl] : rest
			bg := [4]f32{}
			fg := p.text_secondary
			if len(line) > 0 {
				if line[0] == '+' {
					bg = color_alpha(p.success, 0.12)
					fg = p.success
				} else if line[0] == '-' {
					bg = color_alpha(p.danger, 0.12)
					fg = p.danger
				} else if strings.has_prefix(line, "@@") {
					bg = color_alpha(p.info, 0.10)
					fg = p.info
				}
			}
			if clay.UI()({
				layout = {
					sizing  = {width = clay.SizingGrow(), height = clay.SizingFit()},
					padding = {left = u16(max(math.round(10 * m.scale), 6)), right = u16(max(math.round(10 * m.scale), 6)), top = 2, bottom = 2},
				},
				backgroundColor = bg,
			}) {
				clay.TextDynamic(len(line) > 0 ? line : " ", clay.TextElementConfig{textColor = fg, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
			}
			if nl < 0 { break }
			rest = rest[nl + 1:]
		}
	}
}

markdown_view :: proc(
	ctx: ^Context,
	id: string,
	md: string,
) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			padding         = clay.PaddingAll(u16(max(math.round(12 * m.scale), 8))),
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			layoutDirection = .TopToBottom,
		},
		backgroundColor = is_flush(ctx) ? p.bg_0 : p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(is_flush(ctx) ? 0 : m.radius_md),
		border          = {color = p.border_subtle, width = clay.BorderOutside(max(u16(m.border_width), 1))},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Markdown View") }
		rest := md
		in_code := false
		for len(rest) > 0 {
			nl := strings.index_byte(rest, '\n')
			line := nl >= 0 ? rest[:nl] : rest
			trim := strings.trim_right(line, "\r")
			if strings.has_prefix(trim, "```") {
				in_code = !in_code
			} else if in_code {
				if clay.UI()({
					layout = {sizing = {width = clay.SizingGrow()}, padding = {left = 8, right = 8, top = 2, bottom = 2}},
					backgroundColor = p.bg_2,
				}) {
					clay.TextDynamic(len(trim) > 0 ? trim : " ", clay.TextElementConfig{textColor = p.text_primary, fontId = FONT_ID_MONO, fontSize = m.font_size_xs})
				}
			} else if len(strings.trim_space(trim)) == 0 {
				if clay.UI()({layout = {sizing = {height = clay.SizingFixed(4)}}}) {}
			} else if strings.has_prefix(trim, "### ") {
				clay.TextDynamic(trim[4:], clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_md})
			} else if strings.has_prefix(trim, "## ") {
				clay.TextDynamic(trim[3:], clay.TextElementConfig{textColor = p.text_primary, fontSize = u16(max(math.round(16 * m.scale), 14))})
			} else if strings.has_prefix(trim, "# ") {
				clay.TextDynamic(trim[2:], clay.TextElementConfig{textColor = p.text_primary, fontSize = u16(max(math.round(19 * m.scale), 16))})
			} else if trim == "---" {
				hairline(ctx, 0)
			} else if strings.has_prefix(trim, "> ") {
				if clay.UI()({
					layout = {sizing = {width = clay.SizingGrow()}, padding = {left = 10, top = 2, bottom = 2}},
					border = {color = p.border_hover, width = {left = 2}},
				}) {
					clay.TextDynamic(trim[2:], clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})
				}
			} else if strings.has_prefix(trim, "- [x] ") || strings.has_prefix(trim, "- [ ] ") {
				checked := trim[3] == 'x'
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}, childGap = 6, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
					icon(ctx, checked ? ICON_CIRCLE_CHECK : ICON_SQUARE, m.font_size_sm, checked ? p.success : p.text_muted)
					clay.TextDynamic(trim[6:], clay.TextElementConfig{textColor = checked ? p.text_secondary : p.text_primary, fontSize = m.font_size_sm})
				}
			} else if strings.has_prefix(trim, "- ") {
				if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}, childGap = 6, childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
					clay.Text("•", clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_sm})
					clay.TextDynamic(trim[2:], clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_sm})
				}
			} else {
				clay.TextDynamic(trim, clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_sm})
			}
			if nl < 0 { break }
			rest = rest[nl + 1:]
		}
	}
}

@(private)
_prop_row_end :: proc(ctx: ^Context, label: string, label_w: f32, opened: bool) {
	if !opened { return }
	clay._CloseElement()
	clay._CloseElement()
}

@(deferred_in_out = _prop_row_end)
property_row :: proc(ctx: ^Context, label: string, label_w: f32 = 120) -> bool {
	m := metrics(ctx)
	p := palette(ctx)
	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit({min = math.round(30 * m.scale)})},
			padding         = {top = 3, bottom = 3},
			childGap        = u16(max(math.round(10 * m.scale), 6)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	})
	if clay.UI()({layout = {sizing = {width = clay.SizingFixed(math.round(label_w * m.scale))}}}) {
		clay.TextDynamic(label, clay.TextElementConfig{textColor = p.text_secondary, fontSize = m.font_size_xs, wrapMode = .None})
	}
	clay._OpenElement()
	clay.ConfigureOpenElement({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	})
	return true
}

KV_Pair :: struct {
	key: Line_Edit_State,
	val: Line_Edit_State,
}

key_value_editor :: proc(
	ctx: ^Context,
	id: string,
	pairs: ^[dynamic]KV_Pair,
	key_placeholder: string = "Key",
	val_placeholder: string = "Value",
) -> (changed: bool) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	remove_idx := -1

	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			layoutDirection = .TopToBottom,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Key-Value Editor") }
		for i := 0; i < len(pairs^); i += 1 {
			if clay.UI()({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
					childGap        = u16(max(math.round(6 * m.scale), 4)),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
			}) {
				line_edit(ctx, frame_fmt(ctx, "##kv_k_%x_%d", u32(key), i), &pairs^[i].key, key_placeholder, 0, FONT_ID_MONO)
				line_edit(ctx, frame_fmt(ctx, "##kv_v_%x_%d", u32(key), i), &pairs^[i].val, val_placeholder, 0, FONT_ID_MONO)
				if clicked(icon_button(ctx, frame_fmt(ctx, "##kv_d_%x_%d", u32(key), i), ICON_TRASH_2, .Ghost, 28)) {
					remove_idx = i
				}
			}
		}
		if clicked(button(ctx, frame_fmt(ctx, "Add Entry##kv_add_%x", u32(key)), .Secondary, ICON_PLUS)) {
			append(pairs, KV_Pair{})
			changed = true
		}
	}
	if remove_idx >= 0 && remove_idx < len(pairs^) {
		ordered_remove(pairs, remove_idx)
		changed = true
	}
	return changed
}

// ============================================================================
// Batch 4: Typography (text/textf, inline_code, text_link, color_emoji)
// ============================================================================

Text_Tone :: enum u8 {
	Primary,
	Secondary,
	Muted,
	Accent,
	Info,
	Success,
	Warning,
	Danger,
}

text :: proc(
	ctx: ^Context,
	s: string,
	tone: Text_Tone = .Primary,
	size: u16 = 0,
	font_id: u16 = FONT_ID_TEXT,
) {
	m := metrics(ctx)
	p := palette(ctx)
	col := p.text_primary
	switch tone {
	case .Primary:   col = p.text_primary
	case .Secondary: col = p.text_secondary
	case .Muted:     col = p.text_muted
	case .Accent:    col = p.accent
	case .Info:      col = p.info
	case .Success:   col = p.success
	case .Warning:   col = p.warning
	case .Danger:    col = p.danger
	}
	clay.TextDynamic(s, clay.TextElementConfig{
		textColor = col,
		fontSize  = size > 0 ? size : m.font_size_md,
		fontId    = font_id,
	})
}

textf :: proc(ctx: ^Context, format: string, args: ..any) {
	text(ctx, frame_fmt(ctx, format, ..args))
}

inline_code :: proc(ctx: ^Context, code: string) {
	m := metrics(ctx)
	p := palette(ctx)
	if clay.UI()({
		layout = {
			sizing         = {width = clay.SizingFit(), height = clay.SizingFit()},
			padding        = {left = u16(max(math.round(6 * m.scale), 4)), right = u16(max(math.round(6 * m.scale), 4)), top = u16(max(math.round(2 * m.scale), 1)), bottom = u16(max(math.round(2 * m.scale), 1))},
			childAlignment = {y = .Center},
		},
		backgroundColor = p.bg_2,
		cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
		border          = {color = p.border_subtle, width = clay.BorderOutside(max(u16(m.border_width), 1))},
	}) {
		clay.TextDynamic(code, clay.TextElementConfig{
			textColor = p.text_primary,
			fontId    = FONT_ID_MONO,
			fontSize  = m.font_size_xs,
			wrapMode  = .None,
		})
	}
}

text_link :: proc(ctx: ^Context, id_label: string, url_to_open: string = "") -> (was_clicked: bool) {
	key, display := key_from_string(id_label)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Text Link") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	hot_t := b != nil ? b.hot_t : 0
	if clicked(sig) {
		was_clicked = true
		if len(url_to_open) > 0 {
			_ = sdl3.OpenURL(strings.clone_to_cstring(url_to_open, context.temp_allocator))
		}
	}
	col := color_lerp(p.info, p.text_primary, hot_t * 0.45)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			padding         = {bottom = 1},
			layoutDirection = .TopToBottom,
		},
		border = {color = color_alpha(col, 0.35 + 0.65 * hot_t), width = {bottom = 1}},
	}) {
		clay.TextDynamic(display, clay.TextElementConfig{
			textColor = col,
			fontSize  = m.font_size_md,
			wrapMode  = .None,
		})
	}
	return was_clicked
}

color_emoji :: proc(ctx: ^Context, cp: rune, size_px: f32 = 22) {
	m := metrics(ctx)
	sz := math.round(max(size_px, 12) * m.scale)
	slot, ok := _emoji_get_or_raster(ctx, cp)
	if !ok {
		icon(ctx, ICON_SPARKLES, u16(sz), palette(ctx).text_muted)
		return
	}
	extra := alloc_extra(ctx, Draw_Extra{
		kind    = .Image_Quad,
		tex     = ctx.emoji.tex,
		t0      = 2.0,
		uv      = {slot.u0, slot.v0, slot.u1, slot.v1},
		color_a = {1, 1, 1, 1},
	})
	if clay.UI()({
		layout = {sizing = {width = clay.SizingFixed(sz), height = clay.SizingFixed(sz)}},
		custom = {customData = extra},
	}) {}
}

// ============================================================================
// Batch 4: Buttons & Actions (split_button, confirm_button, status_button, reactions, speed_dial, theme_switcher, theme_toggle, user_menu)
// ============================================================================

split_button :: proc(
	ctx: ^Context,
	id_label: string,
	items: []Menu_Item,
	open: ^bool,
	variant: Button_Variant = .Secondary,
	icon_rune: rune = 0,
) -> (main_clicked: bool, menu_chosen: int) {
	menu_chosen = -1
	key, display := key_from_string(id_label)
	main_key, _ := key_from_string("##sb_main", u32(key))
	drop_key, _ := key_from_string("##sb_drop", u32(key))
	m := metrics(ctx)
	p := palette(ctx)
	bw := max(u16(m.border_width), 1)
	is_pri := variant == .Primary
	is_des := variant == .Destructive
	base_bg := is_pri ? p.primary_btn_bg : (is_des ? (ctx.semantic_outline ? p.secondary_btn_bg : color_alpha(p.danger, 0.14)) : p.secondary_btn_bg)
	base_fg := is_pri ? p.primary_btn_fg : (is_des ? p.danger : p.text_primary)
	brd_col := is_pri ? p.primary_btn_border : (is_des ? color_alpha(p.danger, 0.55) : p.secondary_btn_border)
	div_col := is_pri ? color_alpha(p.primary_btn_fg, 0.25) : brd_col

	msig := signal_from_key(ctx, main_key)
	dsig := signal_from_key(ctx, drop_key)
	mb := get_box(ctx, main_key)
	db := get_box(ctx, drop_key)
	mhot := mb != nil ? mb.hot_t : 0
	dhot := db != nil ? db.hot_t : 0
	if clicked(msig) {
		main_clicked = true
	}
	if clicked(dsig) {
		open^ = !open^
	}

	rad := ctx.shape == .Round ? m.control_h * 0.5 : m.radius_md
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(m.control_h)},
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = base_bg,
		cornerRadius    = clay.CornerRadiusAll(rad),
		border          = {color = brd_col, width = clay.BorderOutside(bw)},
		clip            = {horizontal = true, vertical = true},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Split Button") }
		if clay.UI(clay_id(main_key))({
			layout = {
				sizing          = {width = clay.SizingFit(), height = clay.SizingGrow()},
				padding         = {left = u16(max(math.round(12 * m.scale), 8)), right = u16(max(math.round(10 * m.scale), 6))},
				childGap        = u16(max(math.round(6 * m.scale), 4)),
				childAlignment  = {x = .Center, y = .Center},
				layoutDirection = .LeftToRight,
			},
			backgroundColor = color_alpha(is_pri ? [4]f32{0, 0, 0, 1} : p.bg_control_hover, mhot * (is_pri ? 0.14 : 1.0)),
		}) {
			if icon_rune != 0 {
				icon(ctx, icon_rune, m.font_size_sm, base_fg)
			}
			clay.TextDynamic(display, clay.TextElementConfig{textColor = base_fg, fontSize = m.font_size_sm, wrapMode = .None})
		}
		if clay.UI(clay_id(drop_key))({
			layout = {
				sizing         = {width = clay.SizingFixed(math.round(28 * m.scale)), height = clay.SizingGrow()},
				childAlignment = {x = .Center, y = .Center},
			},
			backgroundColor = color_alpha(is_pri ? [4]f32{0, 0, 0, 1} : p.bg_control_hover, (open^ ? 0.9 : dhot) * (is_pri ? 0.18 : 1.0)),
			border          = {color = div_col, width = {left = bw}},
		}) {
			icon(ctx, ICON_CHEVRON_DOWN, m.font_size_xs, base_fg, "v")
		}
	}

	if open^ {
		menu_chosen = dropdown_menu(ctx, frame_fmt(ctx, "##sb_menu_%x", u32(key)), key, open, items, 200, .Bottom)
	}
	return main_clicked, menu_chosen
}

confirm_button :: proc(
	ctx: ^Context,
	id_label: string,
	armed_label: string = "Click to confirm",
	timeout_s: f64 = 3.0,
	icon_rune: rune = ICON_TRASH_2,
) -> (confirmed: bool) {
	key, display := key_from_string(id_label)
	b := get_box(ctx, key)
	armed := b != nil && b.timer_until > ctx.now_s
	if b != nil && b.timer_until > ctx.now_s {
		ctx.is_animating = true
	}
	lbl := armed ? armed_label : display
	var := armed ? Button_Variant.Destructive : Button_Variant.Secondary
	sig := button(ctx, frame_fmt(ctx, "%s##cb_btn_%x", lbl, u32(key)), var, armed ? ICON_TRIANGLE_ALERT : icon_rune)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Confirm Button") }
	if clicked(sig) {
		if armed {
			if b != nil { b.timer_until = 0 }
			return true
		} else if b != nil {
			b.timer_until = ctx.now_s + timeout_s
		}
	}
	return false
}

Button_Status :: enum u8 {
	Idle,
	Loading,
	Success,
	Error,
}

status_button :: proc(
	ctx: ^Context,
	id_label: string,
	status: Button_Status,
	loading_label: string = "Working...",
	success_label: string = "Done",
	error_label: string = "Failed",
	icon_rune: rune = 0,
) -> Signal {
	key, display := key_from_string(id_label)
	m := metrics(ctx)
	p := palette(ctx)
	is_dis := status == .Loading || is_disabled(ctx)
	if is_dis { push_disabled(ctx, true) }
	defer if is_dis { pop_disabled(ctx) }

	bg := p.control_active_bg
	fg := p.control_active_fg
	brd := p.control_active_bg
	lbl := display
	switch status {
	case .Idle:
		bg = p.control_active_bg; fg = p.control_active_fg; brd = p.control_active_bg
	case .Loading:
		bg = p.bg_3; fg = p.text_secondary; brd = p.border_default; lbl = loading_label
	case .Success:
		bg = ctx.semantic_outline ? p.bg_2 : color_alpha(p.success, 0.14); fg = p.success; brd = color_alpha(p.success, 0.55); lbl = success_label
	case .Error:
		bg = ctx.semantic_outline ? p.bg_2 : color_alpha(p.danger, 0.14); fg = p.danger; brd = color_alpha(p.danger, 0.55); lbl = error_label
	}

	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Status Button") }
	b := get_box(ctx, key)
	hot_t := b != nil ? b.hot_t : 0
	if status == .Idle && hot_t > 0.01 {
		bg = color_lerp(bg, p.accent_hover, hot_t)
	}
	rad := ctx.shape == .Round ? m.control_h * 0.5 : m.radius_md
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit({min = math.round(120 * m.scale)}), height = clay.SizingFixed(m.control_h)},
			padding         = {left = u16(max(math.round(14 * m.scale), 10)), right = u16(max(math.round(14 * m.scale), 10))},
			childGap        = u16(max(math.round(7 * m.scale), 5)),
			childAlignment  = {x = .Center, y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = bg,
		cornerRadius    = clay.CornerRadiusAll(rad),
		border          = {color = brd, width = clay.BorderOutside(max(u16(m.border_width), 1))},
	}) {
		switch status {
		case .Idle:
			if icon_rune != 0 { icon(ctx, icon_rune, m.font_size_sm, fg) }
		case .Loading:
			spinner(ctx, 14, fg)
		case .Success:
			icon(ctx, ICON_CIRCLE_CHECK, m.font_size_sm, fg)
		case .Error:
			icon(ctx, ICON_CIRCLE_ALERT, m.font_size_sm, fg)
		}
		clay.TextDynamic(lbl, clay.TextElementConfig{textColor = fg, fontSize = m.font_size_sm, wrapMode = .None})
	}
	return sig
}

Reaction_Item :: struct {
	icon:   rune,
	label:  string,
	count:  int,
	active: bool,
}

reactions :: proc(
	ctx: ^Context,
	id: string,
	items: []Reaction_Item,
) -> (clicked_idx: int) {
	clicked_idx = -1
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	pill_h := max(m.control_h - math.round(6 * m.scale), math.round(26 * m.scale))
	bw := max(u16(m.border_width), 1)
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(6 * m.scale), 4)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Reactions") }
		for item, i in items {
			rk, _ := key_from_string("##react", u32(key) * 41 + u32(i + 1))
			rsig := signal_from_key(ctx, rk)
			rb := get_box(ctx, rk)
			rhot := rb != nil ? rb.hot_t : 0
			if clicked(rsig) {
				clicked_idx = i
			}
			rad := ctx.shape == .Square ? f32(0) : pill_h * 0.5
			bg := item.active ? color_lerp(p.selection_bg, p.bg_control_hover, rhot) : color_lerp(p.secondary_btn_bg, p.bg_control_hover, rhot)
			brd := item.active ? p.selection_border : color_lerp(p.secondary_btn_border, p.border_hover, rhot)
			fg := item.active ? p.text_primary : color_lerp(p.text_secondary, p.text_primary, rhot)
			if clay.UI(clay_id(rk))({
				layout = {
					sizing          = {width = clay.SizingFit(), height = clay.SizingFixed(pill_h)},
					padding         = {left = u16(max(math.round(9 * m.scale), 6)), right = u16(max(math.round(9 * m.scale), 6))},
					childGap        = u16(max(math.round(5 * m.scale), 3)),
					childAlignment  = {x = .Center, y = .Center},
					layoutDirection = .LeftToRight,
				},
				backgroundColor = bg,
				cornerRadius    = clay.CornerRadiusAll(rad),
				border          = {color = brd, width = clay.BorderOutside(bw)},
			}) {
				if item.icon != 0 {
					icon(ctx, item.icon, u16(max(math.round(13 * m.scale), 11)), fg)
				} else if len(item.label) > 0 {
					clay.TextDynamic(item.label, clay.TextElementConfig{textColor = fg, fontSize = m.font_size_xs, wrapMode = .None})
				}
				clay.TextDynamic(frame_fmt(ctx, "%d", item.count), clay.TextElementConfig{textColor = fg, fontId = FONT_ID_MONO, fontSize = m.font_size_xs, wrapMode = .None})
			}
		}
	}
	return clicked_idx
}

Speed_Dial_Action :: struct {
	label: string,
	icon:  rune,
}

speed_dial :: proc(
	ctx: ^Context,
	id: string,
	open: ^bool,
	actions: []Speed_Dial_Action,
	main_icon: rune = ICON_PLUS,
) -> (chosen_idx: int) {
	chosen_idx = -1
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	fab_sz := math.round(42 * m.scale)
	rad := ctx.shape == .Square ? f32(0) : fab_sz * 0.5
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "Speed Dial") }
	b := get_box(ctx, key)
	hot_t := b != nil ? b.hot_t : 0
	if clicked(sig) {
		open^ = !open^
	}
	if clay.UI(clay_id(key))({
		layout = {
			sizing         = {width = clay.SizingFixed(fab_sz), height = clay.SizingFixed(fab_sz)},
			childAlignment = {x = .Center, y = .Center},
		},
		backgroundColor = color_lerp(p.control_active_bg, p.accent_hover, hot_t),
		cornerRadius    = clay.CornerRadiusAll(rad),
	}) {
		icon(ctx, open^ ? ICON_X : main_icon, u16(max(math.round(18 * m.scale), 14)), p.control_active_fg)
	}
	if popover(ctx, frame_fmt(ctx, "##sd_pop_%x", u32(key)), key, open, 196, .Right) {
		for act, i in actions {
			ak, _ := key_from_string("##sd_act", u32(key) * 47 + u32(i + 1))
			asig := signal_from_key(ctx, ak)
			ab := get_box(ctx, ak)
			ahot := ab != nil ? ab.hot_t : 0
			if clicked(asig) {
				chosen_idx = i
				open^ = false
			}
			if clay.UI(clay_id(ak))({
				layout = {
					sizing          = {width = clay.SizingGrow(), height = clay.SizingFixed(math.round(32 * m.scale))},
					padding         = {left = u16(max(math.round(10 * m.scale), 8)), right = u16(max(math.round(10 * m.scale), 8))},
					childGap        = u16(max(math.round(8 * m.scale), 6)),
					childAlignment  = {y = .Center},
					layoutDirection = .LeftToRight,
				},
				backgroundColor = color_alpha(p.bg_control_hover, ahot),
				cornerRadius    = clay.CornerRadiusAll(m.radius_sm),
			}) {
				if act.icon != 0 {
					icon(ctx, act.icon, m.font_size_sm, p.text_secondary)
				}
				clay.TextDynamic(act.label, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_sm, wrapMode = .None})
			}
		}
	}
	return chosen_idx
}

theme_switcher :: proc(ctx: ^Context, id: string, is_dark: ^bool) -> (changed: bool) {
	key, _ := key_from_string(id)
	m := metrics(ctx)
	p := palette(ctx)
	btn_sz := math.round(28 * m.scale)
	bw := max(u16(m.border_width), 1)
	rad := ctx.shape == .Square ? f32(0) : (btn_sz + 4) * 0.5
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFit(), height = clay.SizingFit()},
			padding         = clay.PaddingAll(2),
			childGap        = 2,
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = p.bg_input,
		cornerRadius    = clay.CornerRadiusAll(rad),
		border          = {color = p.border_default, width = clay.BorderOutside(bw)},
	}) {
		if ctx.inspect_mode { inspect_tag_box(ctx, key, "Theme Switcher") }
		lk, _ := key_from_string("##ts_light", u32(key))
		dk, _ := key_from_string("##ts_dark", u32(key))
		if clicked(signal_from_key(ctx, lk)) && is_dark^ {
			is_dark^ = false
			changed = true
		}
		if clicked(signal_from_key(ctx, dk)) && !is_dark^ {
			is_dark^ = true
			changed = true
		}
		sub_rad := ctx.shape == .Square ? f32(0) : btn_sz * 0.5
		if clay.UI(clay_id(lk))({
			layout = {sizing = {width = clay.SizingFixed(btn_sz), height = clay.SizingFixed(btn_sz)}, childAlignment = {x = .Center, y = .Center}},
			backgroundColor = !is_dark^ ? p.control_active_bg : [4]f32{},
			cornerRadius    = clay.CornerRadiusAll(sub_rad),
		}) {
			icon(ctx, ICON_SUN, m.font_size_sm, !is_dark^ ? p.control_active_fg : p.text_muted)
		}
		if clay.UI(clay_id(dk))({
			layout = {sizing = {width = clay.SizingFixed(btn_sz), height = clay.SizingFixed(btn_sz)}, childAlignment = {x = .Center, y = .Center}},
			backgroundColor = is_dark^ ? p.control_active_bg : [4]f32{},
			cornerRadius    = clay.CornerRadiusAll(sub_rad),
		}) {
			icon(ctx, ICON_MOON, m.font_size_sm, is_dark^ ? p.control_active_fg : p.text_muted)
		}
	}
	return changed
}

theme_toggle :: proc(ctx: ^Context, id: string, is_dark: ^bool) -> (changed: bool) {
	sig := icon_button(ctx, id, is_dark^ ? ICON_SUN : ICON_MOON, .Ghost, 32)
	if ctx.inspect_mode {
		k, _ := key_from_string(id)
		inspect_tag_box(ctx, k, "Theme Toggle")
	}
	if clicked(sig) {
		is_dark^ = !is_dark^
		changed = true
	}
	return changed
}

user_menu :: proc(
	ctx: ^Context,
	id: string,
	name: string,
	subtitle: string,
	tex: Texture_Handle,
	initials: string,
	items: []Menu_Item,
	open: ^bool,
	width: f32 = 240,
) -> (chosen_idx: int) {
	chosen_idx = -1
	key, _ := key_from_string(id)
	sig := signal_from_key(ctx, key)
	if ctx.inspect_mode { inspect_tag_box(ctx, key, "User Menu") }
	b := get_box(ctx, key)
	m := metrics(ctx)
	p := palette(ctx)
	hot_t := b != nil ? b.hot_t : 0
	if clicked(sig) {
		open^ = !open^
	}
	if clay.UI(clay_id(key))({
		layout = {
			sizing          = {width = clay.SizingFixed(math.round(max(width, 180) * m.scale)), height = clay.SizingFit()},
			padding         = {left = u16(max(math.round(8 * m.scale), 6)), right = u16(max(math.round(10 * m.scale), 6)), top = u16(max(math.round(6 * m.scale), 4)), bottom = u16(max(math.round(6 * m.scale), 4))},
			childGap        = u16(max(math.round(10 * m.scale), 8)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
		backgroundColor = color_lerp(open^ ? p.bg_2 : [4]f32{}, p.bg_control_hover, hot_t * 0.7),
		cornerRadius    = clay.CornerRadiusAll(m.radius_md),
		border          = open^ ? clay.BorderElementConfig{color = p.border_hover, width = clay.BorderOutside(max(u16(m.border_width), 1))} : clay.BorderElementConfig{},
	}) {
		avatar(ctx, frame_fmt(ctx, "##um_av_%x", u32(key)), tex, initials, 32)
		if clay.UI()({layout = {sizing = {width = clay.SizingGrow()}, childGap = 1, layoutDirection = .TopToBottom}}) {
			clay.TextDynamic(name, clay.TextElementConfig{textColor = p.text_primary, fontSize = m.font_size_sm, wrapMode = .None})
			if len(subtitle) > 0 {
				clay.TextDynamic(subtitle, clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_xs, wrapMode = .None})
			}
		}
		icon(ctx, ICON_CHEVRON_DOWN, m.font_size_xs, p.text_muted, "v")
	}
	if open^ {
		chosen_idx = dropdown_menu(ctx, frame_fmt(ctx, "##um_dd_%x", u32(key)), key, open, items, width, .Auto)
	}
	return chosen_idx
}

// ============================================================================
// Batch 4: Inputs (money_field, password_strength)
// ============================================================================

money_field :: proc(
	ctx: ^Context,
	id: string,
	state: ^Line_Edit_State,
	amount: ^f64,
	symbol: string = "$",
	currency_code: string = "USD",
) -> (changed: bool) {
	sig, _ := _line_edit_field(ctx, id, state, Line_Edit_Options{
		placeholder = "0.00",
		prefix      = symbol,
		suffix      = currency_code,
		font_id     = FONT_ID_MONO,
	})
	if ctx.inspect_mode {
		k, _ := key_from_string(id)
		inspect_tag_box(ctx, k, "Money Field")
	}
	if .Commit in sig.flags {
		raw := strings.trim_space(line_edit_str(state))
		cleaned := strings.Builder{}
		strings.builder_init(&cleaned, context.temp_allocator)
		for i := 0; i < len(raw); i += 1 {
			if raw[i] != ',' && raw[i] != ' ' {
				strings.write_byte(&cleaned, raw[i])
			}
		}
		if v, ok := parse_single_float(strings.to_string(cleaned)); ok {
			amount^ = f64(max(v, 0))
			line_edit_set(state, frame_fmt(ctx, "%.2f", amount^))
			changed = true
		}
	}
	return changed
}

password_score :: proc(pw: string) -> (score: int, label: string) {
	if len(pw) == 0 { return 0, "" }
	has_lo, has_hi, has_num, has_sym := false, false, false, false
	for i := 0; i < len(pw); i += 1 {
		b := pw[i]
		if b >= 'a' && b <= 'z'      { has_lo = true }
		else if b >= 'A' && b <= 'Z' { has_hi = true }
		else if b >= '0' && b <= '9' { has_num = true }
		else                         { has_sym = true }
	}
	pts := 0
	if len(pw) >= 8  { pts += 1 }
	if len(pw) >= 12 { pts += 1 }
	if has_lo && has_hi { pts += 1 }
	if has_num { pts += 1 }
	if has_sym { pts += 1 }
	score = clamp((pts * 4 + 2) / 5, 1, 4)
	switch score {
	case 1: return 1, "Weak"
	case 2: return 2, "Fair"
	case 3: return 3, "Good"
	case 4: return 4, "Strong"
	}
	return 0, ""
}

password_strength :: proc(ctx: ^Context, password: string) {
	m := metrics(ctx)
	p := palette(ctx)
	score, label := password_score(password)
	bar_col := p.text_muted
	switch score {
	case 1: bar_col = p.danger
	case 2: bar_col = p.warning
	case 3: bar_col = p.info
	case 4: bar_col = p.success
	}
	bar_h := max(math.round(4 * m.scale), 3)
	rad := ctx.shape == .Square ? f32(0) : bar_h * 0.5
	if clay.UI()({
		layout = {
			sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
			childGap        = u16(max(math.round(8 * m.scale), 6)),
			childAlignment  = {y = .Center},
			layoutDirection = .LeftToRight,
		},
	}) {
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				childGap        = u16(max(math.round(4 * m.scale), 3)),
				layoutDirection = .LeftToRight,
			},
		}) {
			for i := 0; i < 4; i += 1 {
				if clay.UI()({
					layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFixed(bar_h)}},
					backgroundColor = i < score ? bar_col : p.slider_track,
					cornerRadius    = clay.CornerRadiusAll(rad),
				}) {}
			}
		}
		if len(label) > 0 {
			clay.TextDynamic(label, clay.TextElementConfig{textColor = bar_col, fontSize = m.font_size_xs, wrapMode = .None})
		}
	}
}
