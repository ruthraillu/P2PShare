package main

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import sdl3 "vendor:sdl3"
import ui "customui:ui"
import clay "customui:ui/clay"
import "app"
import "config"
import net "net"

// Matches CustomUI showcase.exe default dark palette (neutral monochrome + semantic_outline).
SHOWCASE_DARK_TOML :: `[theme]
name = "Dark"
mode = "dark"
base = "#0D0D0F"
accent = "#8A8A8A"
contrast = 0.55
custom_overrides = true
semantic_outline = true

[theme.colors]
bg_0 = "#0D0D0F"
bg_1 = "#17171A"
bg_2 = "#1F1F21"
bg_3 = "#262628"
bg_input = "#121214"
bg_control_hover = "#313133"
bg_control_active = "#1D1D1F"
border_subtle = "#212124"
border_default = "#2E2E31"
border_hover = "#434346"
text_primary = "#B1B1B3"
text_secondary = "#9C9C9E"
text_muted = "#86868A"
accent = "#86868A"
accent_hover = "#969696"
accent_active = "#6D6D6D"
accent_fg = "#0D0D0F"
primary_btn_bg = "#86868A"
primary_btn_fg = "#0D0D0F"
secondary_btn_bg = "#262628"
secondary_btn_border = "#2E2E31"
selection_bg = "#262628"
selection_border = "#434346"
selection_fg = "#B1B1B3"
slider_track = "#262628"
slider_thumb = "#86868A"
info = "#4AAFED"
success = "#64D372"
warning = "#F3B037"
danger = "#ED4952"`

apply_showcase_dark_theme :: proc(app_s: ^App_State, ctx: ^ui.Context, persist := true) {
	app_s.theme_group_auto = {}
	_ = import_theme_toml(app_s, ctx, SHOWCASE_DARK_TOML)
	if persist {
		delete(app_s.cfg.theme.active_theme)
		app_s.cfg.theme.active_theme = strings.clone("")
		persist_config_now(app_s)
	}
}

Palette_Group :: enum {
	Backgrounds,
	Borders,
	Text,
	Accent,
	Semantic,
}

Palette_Slot :: enum {
	Bg_0,
	Bg_1,
	Bg_2,
	Bg_3,
	Bg_Input,
	Border_Subtle,
	Border_Default,
	Border_Hover,
	Text_Primary,
	Text_Secondary,
	Text_Muted,
	Accent,
	Accent_Fg,
	Primary_Btn_Bg,
	Slider_Thumb,
	Selection_Bg,
	Info,
	Success,
	Warning,
	Danger,
}

PALETTE_SLOT_NAMES := [Palette_Slot]string{
	.Bg_0           = "bg_0 (canvas)",
	.Bg_1           = "bg_1 (surface)",
	.Bg_2           = "bg_2 (elevated)",
	.Bg_3           = "bg_3 (control)",
	.Bg_Input       = "bg_input",
	.Border_Subtle  = "border_subtle",
	.Border_Default = "border_default",
	.Border_Hover   = "border_hover",
	.Text_Primary   = "text_primary",
	.Text_Secondary = "text_secondary",
	.Text_Muted     = "text_muted",
	.Accent         = "accent",
	.Accent_Fg      = "accent_fg",
	.Primary_Btn_Bg = "primary_btn_bg",
	.Slider_Thumb   = "slider_thumb",
	.Selection_Bg   = "selection_bg",
	.Info           = "info",
	.Success        = "success",
	.Warning        = "warning",
	.Danger         = "danger",
}

Saved_Theme_Entry :: struct {
	name:      string,
	file_name: string,
	path:      string,
}

THEME_DIALOG_FILTERS := [2]sdl3.DialogFileFilter{
	{name = "TOML Theme (*.toml)", pattern = "toml"},
	{name = "All Files (*.*)",     pattern = "*"},
}

g_theme_dlg_mu:     sync.Mutex
g_theme_dlg_target: ^App_State

palette_slot_color :: proc(p: ui.UI_Palette, slot: Palette_Slot) -> [4]f32 {
	switch slot {
	case .Bg_0:           return p.bg_0
	case .Bg_1:           return p.bg_1
	case .Bg_2:           return p.bg_2
	case .Bg_3:           return p.bg_3
	case .Bg_Input:       return p.bg_input
	case .Border_Subtle:  return p.border_subtle
	case .Border_Default: return p.border_default
	case .Border_Hover:   return p.border_hover
	case .Text_Primary:   return p.text_primary
	case .Text_Secondary: return p.text_secondary
	case .Text_Muted:     return p.text_muted
	case .Accent:         return p.accent
	case .Accent_Fg:      return p.accent_fg
	case .Primary_Btn_Bg: return p.primary_btn_bg
	case .Slider_Thumb:   return p.slider_thumb
	case .Selection_Bg:   return p.selection_bg
	case .Info:           return p.info
	case .Success:        return p.success
	case .Warning:        return p.warning
	case .Danger:         return p.danger
	}
	return p.bg_0
}

palette_group_lead :: proc(g: Palette_Group) -> (slot: Palette_Slot, has_lead: bool) {
	switch g {
	case .Backgrounds: return .Bg_0, true
	case .Borders:     return .Border_Default, true
	case .Text:        return .Text_Primary, true
	case .Accent:      return .Accent, true
	case .Semantic:    return .Info, false
	}
	return .Bg_0, false
}

clear_group_sibling_overrides :: proc(app_s: ^App_State, g: Palette_Group) {
	switch g {
	case .Backgrounds:
		app_s.theme_override_mask -= {.Bg_1, .Bg_2, .Bg_3, .Bg_Input}
	case .Borders:
		app_s.theme_override_mask -= {.Border_Subtle, .Border_Hover}
	case .Text:
		app_s.theme_override_mask -= {.Text_Secondary, .Text_Muted}
	case .Accent:
		app_s.theme_override_mask -= {.Accent_Fg, .Primary_Btn_Bg, .Slider_Thumb, .Selection_Bg}
	case .Semantic:
	}
}

close_all_theme_pickers :: proc(app_s: ^App_State) {
	app_s.theme_seed_cp_open = {}
	app_s.theme_swatch_cp_open = {}
}

sync_detached_themes :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	if app_s == nil || ctx == nil { return }
	app_s.theme_palette_cache = ctx.base_palette
	app_s.theme_color_format = ctx.color_format
	for dw in app_s.detached {
		if dw == nil { continue }
		ui.set_theme_seed(&dw.ctx, ctx.theme_seed)
		ui.set_palette(&dw.ctx, ctx.base_palette)
		dw.ctx.color_format = ctx.color_format
		dw.ctx.color_hex_owner = 0
	}
}

sync_custom_theme_from_palette :: proc(app_s: ^App_State, seed: ui.UI_Theme_Seed, p: ui.UI_Palette) {
	app_s.theme_base_hex   = seed.base_hex & 0xFFFFFF
	app_s.theme_accent_hex = seed.accent_hex & 0xFFFFFF
	app_s.theme_contrast   = clamp(seed.contrast, 0.30, 1.00)
	for slot in Palette_Slot {
		if slot not_in app_s.theme_override_mask {
			app_s.theme_override_hex[slot] = ui.srgb_to_hex(palette_slot_color(p, slot))
		}
	}
}

sync_config_seed_from_app :: proc(app_s: ^App_State) {
	delete(app_s.cfg.theme.background)
	app_s.cfg.theme.background = hex_u32_to_str(app_s.theme_base_hex)
	delete(app_s.cfg.theme.accent)
	app_s.cfg.theme.accent = hex_u32_to_str(app_s.theme_accent_hex)
	app_s.cfg.theme.contrast = clamp(app_s.theme_contrast, 0.30, 1.00)
}

apply_custom_theme :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	seed := ui.UI_Theme_Seed{
		base_hex   = app_s.theme_base_hex & 0xFFFFFF,
		accent_hex = app_s.theme_accent_hex & 0xFFFFFF,
		contrast   = clamp(app_s.theme_contrast, 0.30, 1.00),
	}
	ui.set_theme_seed(ctx, seed)
	p := ctx.base_palette
	modified := false

	// 1. Per-group OKLCH auto-derivation from each enabled group's lead swatch
	if app_s.theme_group_auto[.Backgrounds] && (.Bg_0 in app_s.theme_override_mask) {
		ui.derive_surface_group(&p, app_s.theme_override_hex[.Bg_0], seed.contrast, app_s.theme_group_spread[.Backgrounds])
		modified = true
	}
	if app_s.theme_group_auto[.Borders] && (.Border_Default in app_s.theme_override_mask) {
		ui.derive_border_group(&p, app_s.theme_override_hex[.Border_Default], seed.contrast, app_s.theme_group_spread[.Borders])
		modified = true
	}
	if app_s.theme_group_auto[.Text] && (.Text_Primary in app_s.theme_override_mask) {
		ui.derive_text_group(&p, app_s.theme_override_hex[.Text_Primary], seed.contrast, app_s.theme_group_spread[.Text])
		modified = true
	}
	if app_s.theme_group_auto[.Accent] && (.Accent in app_s.theme_override_mask) {
		ui.derive_accent_group(&p, app_s.theme_override_hex[.Accent])
		modified = true
	}

	// 2. Individual manual overrides (win over auto-derived siblings)
	if app_s.theme_override_mask != {} {
		if .Bg_0 in app_s.theme_override_mask           { p.bg_0 = ui.hex_rgba(app_s.theme_override_hex[.Bg_0]) }
		if .Bg_1 in app_s.theme_override_mask           { p.bg_1 = ui.hex_rgba(app_s.theme_override_hex[.Bg_1]) }
		if .Bg_2 in app_s.theme_override_mask           { p.bg_2 = ui.hex_rgba(app_s.theme_override_hex[.Bg_2]) }
		if .Bg_3 in app_s.theme_override_mask {
			c := ui.hex_rgba(app_s.theme_override_hex[.Bg_3])
			p.bg_3 = c
			p.secondary_btn_bg = c
		}
		if .Bg_Input in app_s.theme_override_mask       { p.bg_input = ui.hex_rgba(app_s.theme_override_hex[.Bg_Input]) }
		if .Border_Subtle in app_s.theme_override_mask {
			c := ui.hex_rgba(app_s.theme_override_hex[.Border_Subtle])
			p.border_subtle = c
			p.hairline = c
		}
		if .Border_Default in app_s.theme_override_mask {
			c := ui.hex_rgba(app_s.theme_override_hex[.Border_Default])
			p.border_default = c
			p.secondary_btn_border = c
			p.tab_pill_border = c
		}
		if .Border_Hover in app_s.theme_override_mask {
			c := ui.hex_rgba(app_s.theme_override_hex[.Border_Hover])
			p.border_hover = c
			p.selection_border = c
		}
		if .Text_Primary in app_s.theme_override_mask {
			c := ui.hex_rgba(app_s.theme_override_hex[.Text_Primary])
			p.text_primary = c
			p.selection_fg = c
		}
		if .Text_Secondary in app_s.theme_override_mask {
			c := ui.hex_rgba(app_s.theme_override_hex[.Text_Secondary])
			p.text_secondary = c
			p.selection_badge = c
		}
		if .Text_Muted in app_s.theme_override_mask     { p.text_muted = ui.hex_rgba(app_s.theme_override_hex[.Text_Muted]) }
		if .Accent in app_s.theme_override_mask && !app_s.theme_group_auto[.Accent] {
			c := ui.hex_rgba(app_s.theme_override_hex[.Accent])
			p.accent = c
			p.control_active_bg = c
			p.slider_fill = c
			p.focus_ring = ui.color_alpha(c, p.is_dark ? 0.55 : 0.45)
			p.text_selection = ui.color_alpha(c, p.is_dark ? 0.24 : 0.20)
			if .Primary_Btn_Bg not_in app_s.theme_override_mask { p.primary_btn_bg = c }
			if p.is_dark && .Slider_Thumb not_in app_s.theme_override_mask { p.slider_thumb = c }
		}
		if .Primary_Btn_Bg in app_s.theme_override_mask { p.primary_btn_bg = ui.hex_rgba(app_s.theme_override_hex[.Primary_Btn_Bg]) }
		if .Selection_Bg in app_s.theme_override_mask   { p.selection_bg = ui.hex_rgba(app_s.theme_override_hex[.Selection_Bg]) }
		if .Accent_Fg in app_s.theme_override_mask {
			c := ui.hex_rgba(app_s.theme_override_hex[.Accent_Fg])
			p.accent_fg = c
			p.primary_btn_fg = c
			p.control_active_fg = c
		}
		if .Slider_Thumb in app_s.theme_override_mask   { p.slider_thumb = ui.hex_rgba(app_s.theme_override_hex[.Slider_Thumb]) }
		if .Info in app_s.theme_override_mask           { p.info = ui.hex_rgba(app_s.theme_override_hex[.Info]) }
		if .Success in app_s.theme_override_mask        { p.success = ui.hex_rgba(app_s.theme_override_hex[.Success]) }
		if .Warning in app_s.theme_override_mask        { p.warning = ui.hex_rgba(app_s.theme_override_hex[.Warning]) }
		if .Danger in app_s.theme_override_mask         { p.danger = ui.hex_rgba(app_s.theme_override_hex[.Danger]) }
		modified = true
	}
	if modified {
		ui.set_palette(ctx, p)
	}
	sync_custom_theme_from_palette(app_s, seed, ctx.base_palette)
	sync_detached_themes(app_s, ctx)
	sync_config_seed_from_app(app_s)
}

seed_color_picker :: proc(app_s: ^App_State, ctx: ^ui.Context, id: string, idx: int, hex_val: ^u32) -> bool {
	was_open := app_s.theme_seed_cp_open[idx]
	changed := ui.color_picker(ctx, id, hex_val, &app_s.theme_seed_cp_open[idx])
	if !was_open && app_s.theme_seed_cp_open[idx] {
		close_all_theme_pickers(app_s)
		app_s.theme_seed_cp_open[idx] = true
	}
	return changed
}

swatch_color_picker :: proc(app_s: ^App_State, ctx: ^ui.Context, id: string, slot: Palette_Slot, hex_val: ^u32) -> bool {
	was_open := app_s.theme_swatch_cp_open[slot]
	changed := ui.color_picker(ctx, id, hex_val, &app_s.theme_swatch_cp_open[slot])
	if !was_open && app_s.theme_swatch_cp_open[slot] {
		close_all_theme_pickers(app_s)
		app_s.theme_swatch_cp_open[slot] = true
	}
	return changed
}

format_theme_toml :: proc(buf: []u8, app_s: ^App_State, ctx: ^ui.Context) -> string {
	p := ctx.base_palette
	seed := ctx.theme_seed
	raw_name := strings.trim_space(ui.line_edit_str(&app_s.theme_name_input))
	if len(raw_name) == 0 {
		raw_name = "Custom Theme"
	}
	name_buf: [96]u8
	name_len := 0
	for i := 0; i < len(raw_name) && name_len < len(name_buf); i += 1 {
		ch := raw_name[i]
		if ch == '"' || ch == '\\' || ch == '\n' || ch == '\r' { continue }
		name_buf[name_len] = ch
		name_len += 1
	}
	safe_name := name_len > 0 ? string(name_buf[:name_len]) : "Custom Theme"

	return fmt.bprintf(
		buf,
		"[theme]\n"+
		"name = \"%s\"\n"+
		"mode = \"%s\"\n"+
		"base = \"#%06X\"\n"+
		"accent = \"#%06X\"\n"+
		"contrast = %.2f\n"+
		"custom_overrides = %v\n"+
		"semantic_outline = %v\n\n"+
		"[theme.colors]\n"+
		"bg_0 = \"#%06X\"\n"+
		"bg_1 = \"#%06X\"\n"+
		"bg_2 = \"#%06X\"\n"+
		"bg_3 = \"#%06X\"\n"+
		"bg_input = \"#%06X\"\n"+
		"bg_control_hover = \"#%06X\"\n"+
		"bg_control_active = \"#%06X\"\n"+
		"border_subtle = \"#%06X\"\n"+
		"border_default = \"#%06X\"\n"+
		"border_hover = \"#%06X\"\n"+
		"text_primary = \"#%06X\"\n"+
		"text_secondary = \"#%06X\"\n"+
		"text_muted = \"#%06X\"\n"+
		"accent = \"#%06X\"\n"+
		"accent_hover = \"#%06X\"\n"+
		"accent_active = \"#%06X\"\n"+
		"accent_fg = \"#%06X\"\n"+
		"primary_btn_bg = \"#%06X\"\n"+
		"primary_btn_fg = \"#%06X\"\n"+
		"secondary_btn_bg = \"#%06X\"\n"+
		"secondary_btn_border = \"#%06X\"\n"+
		"selection_bg = \"#%06X\"\n"+
		"selection_border = \"#%06X\"\n"+
		"selection_fg = \"#%06X\"\n"+
		"slider_track = \"#%06X\"\n"+
		"slider_thumb = \"#%06X\"\n"+
		"info = \"#%06X\"\n"+
		"success = \"#%06X\"\n"+
		"warning = \"#%06X\"\n"+
		"danger = \"#%06X\"\n",
		safe_name, p.is_dark ? "dark" : "light", seed.base_hex & 0xFFFFFF, seed.accent_hex & 0xFFFFFF, seed.contrast, app_s.theme_override_mask != {}, p.semantic_outline,
		ui.srgb_to_hex(p.bg_0), ui.srgb_to_hex(p.bg_1), ui.srgb_to_hex(p.bg_2), ui.srgb_to_hex(p.bg_3),
		ui.srgb_to_hex(p.bg_input), ui.srgb_to_hex(p.bg_control_hover), ui.srgb_to_hex(p.bg_control_active),
		ui.srgb_to_hex(p.border_subtle), ui.srgb_to_hex(p.border_default), ui.srgb_to_hex(p.border_hover),
		ui.srgb_to_hex(p.text_primary), ui.srgb_to_hex(p.text_secondary), ui.srgb_to_hex(p.text_muted),
		ui.srgb_to_hex(p.accent), ui.srgb_to_hex(p.accent_hover), ui.srgb_to_hex(p.accent_active), ui.srgb_to_hex(p.accent_fg),
		ui.srgb_to_hex(p.primary_btn_bg), ui.srgb_to_hex(p.primary_btn_fg),
		ui.srgb_to_hex(p.secondary_btn_bg), ui.srgb_to_hex(p.secondary_btn_border),
		ui.srgb_to_hex(p.selection_bg), ui.srgb_to_hex(p.selection_border), ui.srgb_to_hex(p.selection_fg),
		ui.srgb_to_hex(p.slider_track), ui.srgb_to_hex(p.slider_thumb),
		ui.srgb_to_hex(p.info), ui.srgb_to_hex(p.success), ui.srgb_to_hex(p.warning), ui.srgb_to_hex(p.danger),
	)
}

parse_toml_hex :: proc(s: string) -> (val: u32, ok: bool) {
	t := strings.trim_space(s)
	if len(t) >= 2 && ((t[0] == '"' && t[len(t) - 1] == '"') || (t[0] == '\'' && t[len(t) - 1] == '\'')) {
		t = strings.trim_space(t[1 : len(t) - 1])
	}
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
		ch := t[i]
		nib: u32
		switch ch {
		case '0'..='9': nib = u32(ch - '0')
		case 'a'..='f': nib = u32(ch - 'a' + 10)
		case 'A'..='F': nib = u32(ch - 'A' + 10)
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

strip_toml_comment :: proc(line: string) -> string {
	in_dq := false
	in_sq := false
	for i := 0; i < len(line); i += 1 {
		ch := line[i]
		if ch == '"' && !in_sq {
			in_dq = !in_dq
		} else if ch == '\'' && !in_dq {
			in_sq = !in_sq
		} else if ch == '#' && !in_dq && !in_sq {
			return line[:i]
		}
	}
	return line
}

unquote_toml_str :: proc(s: string) -> string {
	t := strings.trim_space(s)
	if len(t) >= 2 && ((t[0] == '"' && t[len(t) - 1] == '"') || (t[0] == '\'' && t[len(t) - 1] == '\'')) {
		return t[1 : len(t) - 1]
	}
	return t
}

extract_toml_theme_name :: proc(text: string) -> string {
	section := ""
	rest := text
	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		raw_line: string
		if nl >= 0 {
			raw_line = rest[:nl]
			rest = rest[nl + 1:]
		} else {
			raw_line = rest
			rest = ""
		}
		line := strings.trim_space(strip_toml_comment(raw_line))
		if len(line) == 0 { continue }
		if line[0] == '[' && line[len(line) - 1] == ']' {
			section = strings.trim_space(line[1 : len(line) - 1])
			continue
		}
		if section != "" && section != "theme" { continue }
		eq := strings.index_byte(line, '=')
		if eq <= 0 { continue }
		if strings.trim_space(line[:eq]) == "name" {
			return strings.trim_space(unquote_toml_str(line[eq + 1:]))
		}
	}
	return ""
}

import_theme_toml :: proc(app_s: ^App_State, ctx: ^ui.Context, text: string) -> bool {
	section := ""
	seed := ctx.theme_seed
	has_any := false
	parsed_name := ""
	parsed_outline := false
	has_outline := false

	Color_Entry :: struct {
		key: string,
		hex: u32,
	}
	color_entries: [48]Color_Entry
	color_count := 0

	rest := text
	for len(rest) > 0 {
		nl := strings.index_byte(rest, '\n')
		raw_line: string
		if nl >= 0 {
			raw_line = rest[:nl]
			rest = rest[nl + 1:]
		} else {
			raw_line = rest
			rest = ""
		}
		line := strings.trim_space(strip_toml_comment(raw_line))
		if len(line) == 0 { continue }
		if line[0] == '[' && line[len(line) - 1] == ']' {
			section = strings.trim_space(line[1 : len(line) - 1])
			continue
		}
		eq := strings.index_byte(line, '=')
		if eq <= 0 { continue }
		key := strings.trim_space(line[:eq])
		val := strings.trim_space(line[eq + 1:])

		if section == "" || section == "theme" {
			switch key {
			case "name":
				parsed_name = unquote_toml_str(val)
				has_any = true
			case "base":
				if h, ok := parse_toml_hex(val); ok {
					seed.base_hex = h
					has_any = true
				}
			case "accent":
				if h, ok := parse_toml_hex(val); ok {
					seed.accent_hex = h
					has_any = true
				}
			case "contrast":
				if f, ok := strconv.parse_f32(unquote_toml_str(val)); ok {
					seed.contrast = clamp(f, 0.30, 1.00)
					has_any = true
				}
			case "semantic_outline":
				low := strings.to_lower(unquote_toml_str(val), context.temp_allocator)
				parsed_outline = (low == "true" || low == "1")
				has_outline = true
				has_any = true
			}
		} else if section == "theme.colors" || section == "colors" {
			if h, ok := parse_toml_hex(val); ok && color_count < len(color_entries) {
				color_entries[color_count] = {key = key, hex = h}
				color_count += 1
				has_any = true
			}
		}
	}
	if !has_any {
		return false
	}

	app_s.theme_base_hex = seed.base_hex & 0xFFFFFF
	app_s.theme_accent_hex = seed.accent_hex & 0xFFFFFF
	app_s.theme_contrast = clamp(seed.contrast, 0.30, 1.00)
	if len(parsed_name) > 0 {
		ui.line_edit_set(&app_s.theme_name_input, parsed_name)
	}
	app_s.theme_override_mask = {}
	ui.set_theme_seed(ctx, seed)
	if has_outline {
		ui.set_semantic_outline(ctx, parsed_outline)
		app_s.cfg.theme.semantic_outline = parsed_outline
	}
	base_p := ctx.base_palette
	p := base_p

	for i := 0; i < color_count; i += 1 {
		e := color_entries[i]
		c := ui.hex_rgba(e.hex)
		switch e.key {
		case "bg_0":
			p.bg_0 = c
			if e.hex != ui.srgb_to_hex(base_p.bg_0) { app_s.theme_override_mask += {.Bg_0}; app_s.theme_override_hex[.Bg_0] = e.hex }
		case "bg_1":
			p.bg_1 = c
			if e.hex != ui.srgb_to_hex(base_p.bg_1) { app_s.theme_override_mask += {.Bg_1}; app_s.theme_override_hex[.Bg_1] = e.hex }
		case "bg_2":
			p.bg_2 = c
			if e.hex != ui.srgb_to_hex(base_p.bg_2) { app_s.theme_override_mask += {.Bg_2}; app_s.theme_override_hex[.Bg_2] = e.hex }
		case "bg_3":
			p.bg_3 = c
			if e.hex != ui.srgb_to_hex(base_p.bg_3) { app_s.theme_override_mask += {.Bg_3}; app_s.theme_override_hex[.Bg_3] = e.hex }
		case "bg_input":
			p.bg_input = c
			if e.hex != ui.srgb_to_hex(base_p.bg_input) { app_s.theme_override_mask += {.Bg_Input}; app_s.theme_override_hex[.Bg_Input] = e.hex }
		case "bg_control_hover":     p.bg_control_hover = c
		case "bg_control_active":    p.bg_control_active = c
		case "border_subtle":
			p.border_subtle = c; p.hairline = c
			if e.hex != ui.srgb_to_hex(base_p.border_subtle) { app_s.theme_override_mask += {.Border_Subtle}; app_s.theme_override_hex[.Border_Subtle] = e.hex }
		case "border_default":
			p.border_default = c
			if e.hex != ui.srgb_to_hex(base_p.border_default) { app_s.theme_override_mask += {.Border_Default}; app_s.theme_override_hex[.Border_Default] = e.hex }
		case "border_hover":
			p.border_hover = c; p.selection_border = c
			if e.hex != ui.srgb_to_hex(base_p.border_hover) { app_s.theme_override_mask += {.Border_Hover}; app_s.theme_override_hex[.Border_Hover] = e.hex }
		case "text_primary":
			p.text_primary = c
			p.selection_fg = c
			if e.hex != ui.srgb_to_hex(base_p.text_primary) { app_s.theme_override_mask += {.Text_Primary}; app_s.theme_override_hex[.Text_Primary] = e.hex }
		case "text_secondary":
			p.text_secondary = c
			p.selection_badge = c
			if e.hex != ui.srgb_to_hex(base_p.text_secondary) { app_s.theme_override_mask += {.Text_Secondary}; app_s.theme_override_hex[.Text_Secondary] = e.hex }
		case "text_muted":
			p.text_muted = c
			if e.hex != ui.srgb_to_hex(base_p.text_muted) { app_s.theme_override_mask += {.Text_Muted}; app_s.theme_override_hex[.Text_Muted] = e.hex }
		case "accent":
			p.accent = c
			p.control_active_bg = c
			p.slider_fill = c
			p.focus_ring = ui.color_alpha(c, p.is_dark ? 0.55 : 0.45)
			p.text_selection = ui.color_alpha(c, p.is_dark ? 0.24 : 0.20)
			if e.hex != ui.srgb_to_hex(base_p.accent) { app_s.theme_override_mask += {.Accent}; app_s.theme_override_hex[.Accent] = e.hex }
		case "accent_hover":         p.accent_hover = c; p.primary_btn_hover = c
		case "accent_active":        p.accent_active = c; p.primary_btn_active = c
		case "accent_fg":
			p.accent_fg = c
			p.primary_btn_fg = c
			p.control_active_fg = c
			if e.hex != ui.srgb_to_hex(base_p.accent_fg) { app_s.theme_override_mask += {.Accent_Fg}; app_s.theme_override_hex[.Accent_Fg] = e.hex }
		case "primary_btn_bg":
			p.primary_btn_bg = c
			if e.hex != ui.srgb_to_hex(base_p.primary_btn_bg) { app_s.theme_override_mask += {.Primary_Btn_Bg}; app_s.theme_override_hex[.Primary_Btn_Bg] = e.hex }
		case "primary_btn_fg":       p.primary_btn_fg = c
		case "secondary_btn_bg":     p.secondary_btn_bg = c
		case "secondary_btn_border": p.secondary_btn_border = c
		case "selection_bg":
			p.selection_bg = c
			if e.hex != ui.srgb_to_hex(base_p.selection_bg) { app_s.theme_override_mask += {.Selection_Bg}; app_s.theme_override_hex[.Selection_Bg] = e.hex }
		case "selection_border":     p.selection_border = c
		case "selection_fg":         p.selection_fg = c
		case "slider_track":         p.slider_track = c
		case "slider_thumb":
			p.slider_thumb = c
			if e.hex != ui.srgb_to_hex(base_p.slider_thumb) { app_s.theme_override_mask += {.Slider_Thumb}; app_s.theme_override_hex[.Slider_Thumb] = e.hex }
		case "info":
			p.info = c
			if e.hex != ui.srgb_to_hex(base_p.info) { app_s.theme_override_mask += {.Info}; app_s.theme_override_hex[.Info] = e.hex }
		case "success":
			p.success = c
			if e.hex != ui.srgb_to_hex(base_p.success) { app_s.theme_override_mask += {.Success}; app_s.theme_override_hex[.Success] = e.hex }
		case "warning":
			p.warning = c
			if e.hex != ui.srgb_to_hex(base_p.warning) { app_s.theme_override_mask += {.Warning}; app_s.theme_override_hex[.Warning] = e.hex }
		case "danger":
			p.danger = c
			if e.hex != ui.srgb_to_hex(base_p.danger) { app_s.theme_override_mask += {.Danger}; app_s.theme_override_hex[.Danger] = e.hex }
		}
	}

	ui.set_palette(ctx, p)
	app_s.theme_group_auto = {}
	sync_custom_theme_from_palette(app_s, seed, p)
	sync_detached_themes(app_s, ctx)
	sync_config_seed_from_app(app_s)
	close_all_theme_pickers(app_s)
	return true
}

themes_dir_for_app :: proc(app_s: ^App_State, allocator := context.temp_allocator) -> string {
	if len(app_s.exe_dir_path) > 0 {
		p, _ := filepath.join({app_s.exe_dir_path, "themes"}, allocator)
		return p
	}
	if len(app_s.data_dir) > 0 {
		p, _ := filepath.join({app_s.data_dir, "themes"}, allocator)
		return p
	}
	return strings.clone("themes", allocator)
}

sanitize_theme_filename :: proc(name: string, allocator := context.temp_allocator) -> string {
	trimmed := strings.trim_space(name)
	b := strings.builder_make(0, len(trimmed) + 8, allocator)
	prev_sep := false
	for i := 0; i < len(trimmed); i += 1 {
		ch := trimmed[i]
		if ch < 32 || ch == '<' || ch == '>' || ch == ':' || ch == '"' || ch == '/' || ch == '\\' || ch == '|' || ch == '?' || ch == '*' {
			if !prev_sep && strings.builder_len(b) > 0 {
				strings.write_byte(&b, '_')
				prev_sep = true
			}
			continue
		}
		strings.write_byte(&b, ch)
		prev_sep = false
	}
	stem := strings.trim(strings.to_string(b), " ._-")
	if len(stem) == 0 {
		stem = "Custom Theme"
	}
	return fmt.aprintf("%s.toml", stem, allocator = allocator)
}

destroy_saved_themes :: proc(app_s: ^App_State) {
	for e in app_s.saved_themes {
		delete(e.name)
		delete(e.file_name)
		delete(e.path)
	}
	clear(&app_s.saved_themes)
}

refresh_saved_themes :: proc(app_s: ^App_State) {
	destroy_saved_themes(app_s)
	if app_s == nil || app_s.smoke_test { return }
	tdir := themes_dir_for_app(app_s, context.temp_allocator)
	infos, err := os.read_all_directory_by_path(tdir, context.temp_allocator)
	if err != nil { return }

	for info in infos {
		if info.type == .Directory || len(info.name) == 0 { continue }
		if !strings.has_suffix(strings.to_lower(info.name, context.temp_allocator), ".toml") { continue }
		full_path, _ := filepath.join({tdir, info.name}, context.allocator)
		disp_name := strings.trim_suffix(info.name, filepath.ext(info.name))
		if raw, rerr := os.read_entire_file(full_path, context.temp_allocator); rerr == nil {
			if parsed := extract_toml_theme_name(string(raw)); len(parsed) > 0 {
				disp_name = parsed
			}
		}
		append(&app_s.saved_themes, Saved_Theme_Entry{
			name      = strings.clone(disp_name),
			file_name = strings.clone(info.name),
			path      = full_path,
		})
	}

	slice.sort_by(app_s.saved_themes[:], proc(a, b: Saved_Theme_Entry) -> bool {
		return strings.to_lower(a.name, context.temp_allocator) < strings.to_lower(b.name, context.temp_allocator)
	})
}

save_theme_to_library :: proc(app_s: ^App_State, ctx: ^ui.Context) -> bool {
	if app_s == nil || ctx == nil || app_s.smoke_test { return false }
	raw_name := strings.trim_space(ui.line_edit_str(&app_s.theme_name_input))
	if len(raw_name) == 0 {
		raw_name = "Custom Theme"
		ui.line_edit_set(&app_s.theme_name_input, raw_name)
	}
	tdir := themes_dir_for_app(app_s, context.temp_allocator)
	_ = os.make_directory_all(tdir)

	file_name := sanitize_theme_filename(raw_name, context.temp_allocator)
	full_path, _ := filepath.join({tdir, file_name}, context.temp_allocator)

	toml_buf: [2048]u8
	toml_str := format_theme_toml(toml_buf[:], app_s, ctx)
	if os.write_entire_file(full_path, transmute([]u8)toml_str) != nil {
		lang := app_s.cfg.language
		ui.toast_push(&app_s.toasts, config.tr(lang, .Theme_Save_Failed), config.tr(lang, .Theme_Write_Failed), .Danger, 3.0)
		return false
	}

	delete(app_s.cfg.theme.active_theme)
	app_s.cfg.theme.active_theme = strings.clone(file_name)
	persist_config_now(app_s)
	refresh_saved_themes(app_s)
	ui.toast_push(&app_s.toasts, config.tr(app_s.cfg.language, .Theme_Saved), raw_name, .Success, 2.5)
	return true
}

load_saved_theme_by_file :: proc(app_s: ^App_State, ctx: ^ui.Context, file_name: string, persist: bool) -> bool {
	if app_s == nil || ctx == nil || len(file_name) == 0 { return false }
	tdir := themes_dir_for_app(app_s, context.temp_allocator)
	full_path, _ := filepath.join({tdir, file_name}, context.temp_allocator)
	raw, err := os.read_entire_file(full_path, context.allocator)
	if err != nil { return false }
	defer delete(raw)
	if !import_theme_toml(app_s, ctx, string(raw)) { return false }

	if app_s.cfg.theme.active_theme != file_name {
		delete(app_s.cfg.theme.active_theme)
		app_s.cfg.theme.active_theme = strings.clone(file_name)
	}
	if persist {
		persist_config_now(app_s)
	}
	return true
}

delete_saved_theme :: proc(app_s: ^App_State, file_name: string) -> bool {
	if app_s == nil || len(file_name) == 0 || app_s.smoke_test { return false }
	tdir := themes_dir_for_app(app_s, context.temp_allocator)
	full_path, _ := filepath.join({tdir, file_name}, context.temp_allocator)
	if os.remove(full_path) != nil {
		lang := app_s.cfg.language
		ui.toast_push(&app_s.toasts, config.tr(lang, .Theme_Delete_Failed), config.tr(lang, .Theme_Delete_Err), .Danger, 3.0)
		return false
	}
	if app_s.cfg.theme.active_theme == file_name {
		delete(app_s.cfg.theme.active_theme)
		app_s.cfg.theme.active_theme = strings.clone("")
		persist_config_now(app_s)
	}
	refresh_saved_themes(app_s)
	return true
}

init_themes_on_startup :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	app_s.theme_group_auto = {}
	app_s.theme_group_spread = {
		.Backgrounds = 1.0,
		.Borders     = 1.0,
		.Text        = 0.60,
		.Accent      = 1.0,
		.Semantic    = 1.0,
	}
	app_s.theme_contrast = clamp(app_s.cfg.theme.contrast, 0.30, 1.00)
	if app_s.theme_contrast < 0.30 { app_s.theme_contrast = ui.THEME_CUI_DARK.contrast }
	ctx.color_format = clamp(app_s.cfg.theme.color_format, 0, 5)
	app_s.theme_color_format = ctx.color_format
	ui.set_semantic_outline(ctx, app_s.cfg.theme.semantic_outline)
	ui.line_edit_set(&app_s.theme_name_input, "Custom Theme")

	loaded_saved := false
	if !app_s.smoke_test && len(app_s.cfg.theme.active_theme) > 0 {
		refresh_saved_themes(app_s)
		loaded_saved = load_saved_theme_by_file(app_s, ctx, app_s.cfg.theme.active_theme, false)
	}
	if !loaded_saved {
		is_showcase_default := len(app_s.cfg.theme.active_theme) == 0 &&
			app_s.theme_base_hex == 0x0D0D0F &&
			(app_s.theme_accent_hex == 0x8A8A8A || app_s.theme_accent_hex == 0x86868A)
		is_legacy_default := len(app_s.cfg.theme.active_theme) == 0 &&
			app_s.theme_base_hex == 0x0D0D0F &&
			app_s.theme_accent_hex == 0xF4F4F5 &&
			!app_s.cfg.theme.semantic_outline
		if is_showcase_default || is_legacy_default {
			apply_showcase_dark_theme(app_s, ctx, false)
			if is_legacy_default {
				app_s.theme_shape_idx = 2
				delete(app_s.cfg.theme.corner_style)
				app_s.cfg.theme.corner_style = strings.clone("square")
				ui.set_shape(ctx, .Square)
				ui.set_surface_style(ctx, .Flush)
			}
		} else {
			seed := current_theme_seed(app_s)
			ui.set_theme_seed(ctx, seed)
			sync_custom_theme_from_palette(app_s, seed, ctx.base_palette)
			app_s.theme_palette_cache = ctx.base_palette
		}
	}
}

enqueue_theme_dialog_result :: proc(kind: int, filelist: [^]cstring) {
	sync.mutex_lock(&g_theme_dlg_mu)
	app_s := g_theme_dlg_target
	if app_s == nil {
		sync.mutex_unlock(&g_theme_dlg_mu)
		return
	}
	sync.mutex_lock(&app_s.theme_dlg_mu)
	if filelist == nil {
		app_s.theme_dlg_kind = kind
		app_s.theme_dlg_len = 0
		app_s.theme_dlg_err = true
	} else if filelist[0] != nil {
		p := string(filelist[0])
		n := min(len(p), len(app_s.theme_dlg_path))
		mem.copy(&app_s.theme_dlg_path[0], raw_data(p), n)
		app_s.theme_dlg_len = n
		app_s.theme_dlg_kind = kind
		app_s.theme_dlg_err = false
	}
	sync.mutex_unlock(&app_s.theme_dlg_mu)
	sync.mutex_unlock(&g_theme_dlg_mu)
	ev := sdl3.Event{type = .USER}
	_ = sdl3.PushEvent(&ev)
}

theme_import_dialog_cb :: proc "c" (userdata: rawptr, filelist: [^]cstring, filter: c.int) {
	_ = userdata
	_ = filter
	context = runtime.default_context()
	enqueue_theme_dialog_result(1, filelist)
}

theme_save_dialog_cb :: proc "c" (userdata: rawptr, filelist: [^]cstring, filter: c.int) {
	_ = userdata
	_ = filter
	context = runtime.default_context()
	enqueue_theme_dialog_result(2, filelist)
}

process_pending_theme_dialog :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	if app_s == nil || ctx == nil { return }
	kind := 0
	is_err := false
	path_buf: [1024]u8
	path_len := 0

	sync.mutex_lock(&app_s.theme_dlg_mu)
	if app_s.theme_dlg_kind != 0 {
		kind = app_s.theme_dlg_kind
		is_err = app_s.theme_dlg_err
		path_len = app_s.theme_dlg_len
		if path_len > 0 {
			mem.copy(&path_buf[0], &app_s.theme_dlg_path[0], path_len)
		}
		app_s.theme_dlg_kind = 0
		app_s.theme_dlg_len = 0
		app_s.theme_dlg_err = false
	}
	sync.mutex_unlock(&app_s.theme_dlg_mu)
	if kind == 0 { return }

	lang := app_s.cfg.language
	if is_err || path_len == 0 {
		ui.toast_push(&app_s.toasts, config.tr(lang, .Theme_Dialog_Title), config.tr(lang, .Theme_Dialog_Err), .Danger, 3.0)
		return
	}
	path := string(path_buf[:path_len])
	if kind == 1 {
		data, err := os.read_entire_file(path, context.allocator)
		if err != nil {
			ui.toast_push(&app_s.toasts, config.tr(lang, .Theme_Import_Failed), config.tr(lang, .Theme_Read_Err), .Danger, 3.0)
			return
		}
		defer delete(data)
		if import_theme_toml(app_s, ctx, string(data)) {
			delete(app_s.cfg.theme.active_theme)
			app_s.cfg.theme.active_theme = strings.clone("")
			persist_config_now(app_s)
			ui.toast_push(&app_s.toasts, config.tr(lang, .Theme_Imported), ui.line_edit_str(&app_s.theme_name_input), .Success, 2.5)
		} else {
			ui.toast_push(&app_s.toasts, config.tr(lang, .Theme_Import_Failed), config.tr(lang, .Theme_No_Valid_Keys), .Warning, 3.0)
		}
	} else if kind == 2 {
		save_path := path
		if !strings.has_suffix(strings.to_lower(path, context.temp_allocator), ".toml") {
			save_path = fmt.tprintf("%s.toml", path)
		}
		toml_buf: [2048]u8
		toml_str := format_theme_toml(toml_buf[:], app_s, ctx)
		if os.write_entire_file(save_path, transmute([]u8)toml_str) == nil {
			ui.toast_push(&app_s.toasts, config.tr(lang, .Theme_Exported), save_path, .Success, 2.5)
		} else {
			ui.toast_push(&app_s.toasts, config.tr(lang, .Theme_Save_Failed), config.tr(lang, .Theme_Toml_Write_Err), .Danger, 3.0)
		}
	}
}

apply_builtin_theme_seed :: proc(app_s: ^App_State, ctx: ^ui.Context, seed: ui.UI_Theme_Seed, name: string) {
	app_s.theme_base_hex = seed.base_hex & 0xFFFFFF
	app_s.theme_accent_hex = seed.accent_hex & 0xFFFFFF
	app_s.theme_contrast = seed.contrast
	app_s.theme_override_mask = {}
	app_s.theme_group_auto = {}
	ui.line_edit_set(&app_s.theme_name_input, name)
	ui.set_theme_seed(ctx, seed)
	sync_custom_theme_from_palette(app_s, seed, ctx.base_palette)
	sync_detached_themes(app_s, ctx)
	sync_config_seed_from_app(app_s)
	delete(app_s.cfg.theme.active_theme)
	app_s.cfg.theme.active_theme = strings.clone("")
	persist_config_now(app_s)
}

render_appearance_settings :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	lang := app_s.cfg.language
	m := ui.metrics(ctx)
	p := ui.palette(ctx)

	// 1. Built-in Presets & Saved Themes Library
	ui.section_label(ctx, config.tr(lang, .Preset_Themes_Upper))
	if ui.card(ctx) {
		if ui.settings_row(ctx, config.tr(lang, .Builtin_Presets), config.tr(lang, .Builtin_Presets_Hint)) {
			if clay.UI()({layout = {sizing = {width = clay.SizingFit(), height = clay.SizingFit()}, childGap = u16(m.gap), childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##th_dark", config.tr(lang, .Theme_Dark)), .Secondary)) {
					apply_showcase_dark_theme(app_s, ctx, true)
				}
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##th_light", config.tr(lang, .Theme_Light)), .Secondary)) {
					apply_builtin_theme_seed(app_s, ctx, ui.THEME_CUI_LIGHT, "Light")
				}
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##th_hc", config.tr(lang, .Theme_High_Contrast)), .Secondary)) {
					apply_builtin_theme_seed(app_s, ctx, ui.THEME_HIGH_CONTRAST, "High Contrast")
				}
				if app_s.theme_override_mask != {} {
					if ui.clicked(ui.button(ctx, fmt.tprintf("%s##reset_theme_swatches", config.tr(lang, .Reset_Swatches)), .Ghost)) {
						app_s.theme_override_mask = {}
						apply_custom_theme(app_s, ctx)
						persist_config_now(app_s)
					}
				}
			}
		}

		ui.hairline(ctx)
		if ui.settings_row(ctx, config.tr(lang, .Save_Current_Theme), config.tr(lang, .Save_Current_Theme_Hint)) {
			if clay.UI()({layout = {sizing = {width = clay.SizingFit(), height = clay.SizingFit()}, childGap = u16(m.gap), childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
				if clay.UI()({layout = {sizing = {width = clay.SizingFixed(math.round(180 * m.scale)), height = clay.SizingFit()}}}) {
					nsig := ui.line_edit(ctx, "##custom_theme_name", &app_s.theme_name_input, config.tr(lang, .Theme_Name_Placeholder))
					if .Commit in nsig.flags {
						_ = save_theme_to_library(app_s, ctx)
					}
				}
				if ui.clicked(ui.button(ctx, fmt.tprintf("%s##save_lib_theme", config.tr(lang, .Save_Theme_Btn)), .Primary)) {
					_ = save_theme_to_library(app_s, ctx)
				}
			}
		}

		ui.hairline(ctx)
		active_theme_label := config.tr(lang, .None_Label)
		if len(app_s.cfg.theme.active_theme) > 0 {
			active_theme_label = app_s.cfg.theme.active_theme
			for entry in app_s.saved_themes {
				if entry.file_name == app_s.cfg.theme.active_theme {
					active_theme_label = entry.name
					break
				}
			}
		}
		saved_acc_title := ui.frame_fmt(ctx, "%s##acc_saved_themes", fmt.tprintf(config.tr(lang, .Saved_Themes_Fmt), len(app_s.saved_themes), active_theme_label))
		if ui.accordion(ctx, saved_acc_title, &app_s.saved_themes_open) {
			if len(app_s.saved_themes) == 0 {
				clay.TextDynamic(config.tr(lang, .No_Saved_Themes), clay.TextElementConfig{
					textColor = p.text_muted,
					fontSize  = m.font_size_sm,
				})
			} else {
				load_file := ""
				delete_file := ""
				hpad := u16(max(math.round(10 * m.scale), 6))
				vpad := u16(max(math.round(6 * m.scale), 4))
				for entry, idx in app_s.saved_themes {
					is_active := app_s.cfg.theme.active_theme == entry.file_name
					row_key, _ := ui.key_from_string(ui.frame_fmt(ctx, "##load_th_row_%d", idx))
					row_sig := ui.signal_from_key(ctx, row_key)
					row_bg := [4]f32{0, 0, 0, 0}
					row_brd := [4]f32{0, 0, 0, 0}
					if is_active {
						row_bg = p.selection_bg
						row_brd = p.selection_border
					} else if ui.hovering(row_sig) {
						row_bg = p.bg_control_hover
					}

					if clay.UI()({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
							childGap        = u16(max(math.round(6 * m.scale), 4)),
							childAlignment  = {y = .Center},
							layoutDirection = .LeftToRight,
						},
					}) {
						if clay.UI(ui.clay_id(row_key))({
							layout = {
								sizing          = {width = clay.SizingGrow(), height = clay.SizingFit({min = m.row_h})},
								padding         = {left = hpad, right = hpad, top = vpad, bottom = vpad},
								childGap        = u16(m.gap),
								childAlignment  = {y = .Center},
								layoutDirection = .LeftToRight,
							},
							backgroundColor = row_bg,
							cornerRadius    = clay.CornerRadiusAll(m.radius_md),
							border          = is_active ? {color = row_brd, width = clay.BorderOutside(u16(m.border_width))} : {},
						}) {
							if clay.UI()({layout = {sizing = {width = clay.SizingGrow(), height = clay.SizingFit()}, childGap = 2, layoutDirection = .TopToBottom}}) {
								clay.TextDynamic(entry.name, clay.TextElementConfig{textColor = is_active ? p.selection_fg : p.text_primary, fontSize = m.font_size_md})
								clay.TextDynamic(entry.file_name, clay.TextElementConfig{textColor = p.text_muted, fontSize = m.font_size_sm})
							}
							if is_active {
								ui.icon(ctx, ui.ICON_CHECK, m.font_size_md, p.selection_badge, "*")
							}
						}
						if ui.clicked(row_sig) {
							load_file = strings.clone(entry.file_name, context.temp_allocator)
						}

						del_sig := ui.icon_button(ctx, fmt.tprintf("##del_th_%d", idx), ui.ICON_TRASH_2, .Ghost)
						if ui.hovering(del_sig) {
							ui.tooltip(ctx, del_sig.key, config.tr(lang, .Delete_Saved_Theme))
						}
						if ui.clicked(del_sig) {
							delete_file = strings.clone(entry.file_name, context.temp_allocator)
						}
					}
				}
				if len(load_file) > 0 {
					_ = load_saved_theme_by_file(app_s, ctx, load_file, true)
				} else if len(delete_file) > 0 {
					_ = delete_saved_theme(app_s, delete_file)
				}
			}
		}
	}

	// 2. Color Display Format, Seed, Contrast, Corners & TOML Import/Export
	ui.section_label(ctx, config.tr(lang, .Theme_Controls_Upper))
	if ui.card(ctx) {
		if ui.settings_row(ctx, config.tr(lang, .Color_Format_Label), config.tr(lang, .Color_Format_Hint)) {
			fmt_labels := [6]string{"HEX", "RGB", "HSL", "HSV", "OKLCH", "HWB"}
			if ui.segmented_control(ctx, "##theme_color_fmt", fmt_labels[:], &ctx.color_format) {
				ctx.color_hex_owner = 0
				app_s.cfg.theme.color_format = ctx.color_format
				sync_detached_themes(app_s, ctx)
				persist_config_now(app_s)
			}
		}

		ui.hairline(ctx)
		if ui.settings_row(ctx, config.tr(lang, .Base_Accent_Label), config.tr(lang, .Base_Accent_Hint)) {
			if clay.UI()({layout = {sizing = {width = clay.SizingFit(), height = clay.SizingFit()}, childGap = u16(m.gap), childAlignment = {y = .Center}, layoutDirection = .LeftToRight}}) {
				if seed_color_picker(app_s, ctx, "##base_cp", 0, &app_s.theme_base_hex) {
					apply_custom_theme(app_s, ctx)
					persist_config_now(app_s)
				}
				if seed_color_picker(app_s, ctx, "##accent_cp", 1, &app_s.theme_accent_hex) {
					apply_custom_theme(app_s, ctx)
					persist_config_now(app_s)
				}
			}
		}

		ui.hairline(ctx)
		if clay.UI()({
			layout = {
				sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
				padding         = {left = u16(m.pad_x + 2), right = u16(m.pad_x + 2), top = u16(m.pad_y), bottom = u16(m.pad_y)},
				layoutDirection = .TopToBottom,
			},
		}) {
			if ui.slider(ctx, "##contrast_sl", config.tr(lang, .Contrast_Label), &app_s.theme_contrast, 0.30, 1.00) {
				apply_custom_theme(app_s, ctx)
				persist_config_now(app_s)
			}
		}

		ui.hairline(ctx)
		if ui.settings_row(ctx, config.tr(lang, .Corners_Upper)) {
			shape_labels := []string{
				config.tr(lang, .Corner_Round),
				config.tr(lang, .Corner_Slightly),
				config.tr(lang, .Corner_Square),
			}
			if ui.segmented_control(ctx, "##shape_seg", shape_labels, &app_s.theme_shape_idx) {
				preset := current_shape_preset(app_s)
				ui.set_shape(ctx, preset)
				ui.set_surface_style(ctx, preset == .Square ? .Flush : .Surface)
				for dw in app_s.detached {
					ui.set_shape(&dw.ctx, preset)
					ui.set_surface_style(&dw.ctx, preset == .Square ? .Flush : .Surface)
				}
				delete(app_s.cfg.theme.corner_style)
				app_s.cfg.theme.corner_style = strings.clone(shape_idx_to_str(app_s.theme_shape_idx))
				persist_config_now(app_s)
			}
		}

		ui.hairline(ctx)
		if ui.settings_row(ctx, config.tr(lang, .Layout_Density_Label), config.tr(lang, .Layout_Density_Hint)) {
			if ui.clicked(ui.checkbox(ctx, fmt.tprintf("%s##theme_compact", config.tr(lang, .Compact_Label)), &app_s.cfg.theme.compact)) {
				persist_config_now(app_s)
			}
		}

		ui.hairline(ctx)
		sem_outline := ctx.semantic_outline
		if ui.settings_row(ctx, config.tr(lang, .Semantic_Outline_Label), config.tr(lang, .Semantic_Outline_Hint)) {
			if ui.clicked(ui.toggle_switch(ctx, "##theme_sem_outline", &sem_outline)) {
				ui.set_semantic_outline(ctx, sem_outline)
				app_s.cfg.theme.semantic_outline = sem_outline
				sync_detached_themes(app_s, ctx)
				persist_config_now(app_s)
			}
		}
	}

	// 3. Five Grouped Clickable Palette Swatch Cards
	bg_slots     := [?]Palette_Slot{.Bg_0, .Bg_1, .Bg_2, .Bg_3, .Bg_Input}
	border_slots := [?]Palette_Slot{.Border_Default, .Border_Subtle, .Border_Hover}
	text_slots   := [?]Palette_Slot{.Text_Primary, .Text_Secondary, .Text_Muted}
	accent_slots := [?]Palette_Slot{.Accent, .Accent_Fg, .Primary_Btn_Bg, .Slider_Thumb, .Selection_Bg}
	sem_slots    := [?]Palette_Slot{.Info, .Success, .Warning, .Danger}

	Group_Spec :: struct {
		group: Palette_Group,
		title: string,
		hint:  string,
		slots: []Palette_Slot,
	}
	groups := [?]Group_Spec{
		{.Backgrounds, config.tr(lang, .Grp_Backgrounds), config.tr(lang, .Grp_Backgrounds_Hint), bg_slots[:]},
		{.Borders,     config.tr(lang, .Grp_Borders),     config.tr(lang, .Grp_Borders_Hint),     border_slots[:]},
		{.Text,        config.tr(lang, .Grp_Text),        config.tr(lang, .Grp_Text_Hint),        text_slots[:]},
		{.Accent,      config.tr(lang, .Grp_Accent),      config.tr(lang, .Grp_Accent_Hint),      accent_slots[:]},
		{.Semantic,    config.tr(lang, .Grp_Semantic),    "",                                      sem_slots[:]},
	}

	ui.section_label(ctx, config.tr(lang, .Palette_Swatches_Upper))
	if ui.card(ctx) {
	for gs, gi in groups {
		if gi > 0 { ui.hairline(ctx) }
		acc_id := ui.frame_fmt(ctx, "%s (%d)##acc_pal_%d", gs.title, len(gs.slots), int(gs.group))
		if ui.accordion(ctx, acc_id, &app_s.theme_group_open[gs.group]) {
			lead_slot, has_lead := palette_group_lead(gs.group)
			if has_lead {
				if ui.settings_row(ctx, config.tr(lang, .Auto_Adjust_Group), gs.hint) {
					tog_id := ui.frame_fmt(ctx, "##grp_auto_%d", int(gs.group))
					if ui.clicked(ui.toggle_switch(ctx, tog_id, &app_s.theme_group_auto[gs.group])) {
						if app_s.theme_group_auto[gs.group] {
							clear_group_sibling_overrides(app_s, gs.group)
						}
						apply_custom_theme(app_s, ctx)
					}
				}
				if app_s.theme_group_auto[gs.group] && gs.group != .Accent {
					ui.hairline(ctx)
					if clay.UI()({
						layout = {
							sizing          = {width = clay.SizingGrow(), height = clay.SizingFit()},
							padding         = {left = u16(m.pad_x + 2), right = u16(m.pad_x + 2), top = u16(m.pad_y), bottom = u16(m.pad_y)},
							layoutDirection = .TopToBottom,
						},
					}) {
						sp_id := ui.frame_fmt(ctx, "##grp_spread_%d", int(gs.group))
						if ui.slider(ctx, sp_id, config.tr(lang, .Group_Step_Spread), &app_s.theme_group_spread[gs.group], 0.15, 1.50) {
							apply_custom_theme(app_s, ctx)
						}
					}
				}
				ui.hairline(ctx)
			}
			for slot, idx in gs.slots {
				if idx > 0 { ui.hairline(ctx) }
				sub := ""
				if slot in app_s.theme_override_mask {
					sub = (has_lead && slot == lead_slot && app_s.theme_group_auto[gs.group]) ? config.tr(lang, .Swatch_Group_Lead) : config.tr(lang, .Swatch_Custom_Override)
				} else if has_lead && slot == lead_slot && app_s.theme_group_auto[gs.group] {
					sub = config.tr(lang, .Swatch_Group_Lead)
				} else if has_lead && app_s.theme_group_auto[gs.group] && (lead_slot in app_s.theme_override_mask) {
					sub = config.tr(lang, .Swatch_Auto_Derived)
				}
				if ui.settings_row(ctx, PALETTE_SLOT_NAMES[slot], sub) {
					cp_id := ui.frame_fmt(ctx, "##cp_sw_%d", int(slot))
					if swatch_color_picker(app_s, ctx, cp_id, slot, &app_s.theme_override_hex[slot]) {
						app_s.theme_override_mask += {slot}
						if has_lead && slot == lead_slot && app_s.theme_group_auto[gs.group] {
							clear_group_sibling_overrides(app_s, gs.group)
						}
						apply_custom_theme(app_s, ctx)
					}
				}
			}
		}
	}
	}
}

render_command_palette :: proc(app_s: ^App_State, ctx: ^ui.Context) {
	if !app_s.cmd_pal.open { return }
	lang := app_s.cfg.language

	Cmd_Kind :: enum {
		Open_Room,
		Leave_Room,
		Share_Or_Stop,
		Stream_Settings,
		Settings_Profile,
		Settings_Appearance,
		Settings_Groups,
		Settings_Diagnostics,
		Toggle_Compact,
		Toggle_Outline,
		Preset_Dark,
		Preset_Light,
		Preset_HC,
		Saved_Theme,
	}
	Cmd_Entry :: struct {
		kind:      Cmd_Kind,
		file_name: string,
	}

	items := make([dynamic]ui.Command_Item, context.temp_allocator)
	entries := make([dynamic]Cmd_Entry, context.temp_allocator)

	add_cmd :: proc(items: ^[dynamic]ui.Command_Item, entries: ^[dynamic]Cmd_Entry, label, cat, shortcut: string, ico: rune, kind: Cmd_Kind, file_name := "") {
		append(items, ui.Command_Item{label = label, category = cat, shortcut = shortcut, icon = ico})
		append(entries, Cmd_Entry{kind = kind, file_name = file_name})
	}

	pub_st := app.video_publisher_stats(&app_s.publisher, context.temp_allocator)
	cat_stream := config.tr(lang, .Cmd_Cat_Stream)
	cat_room   := config.tr(lang, .Cmd_Cat_Room)
	cat_set    := config.tr(lang, .Cmd_Cat_Settings)
	cat_app    := config.tr(lang, .Cmd_Cat_Appearance)
	cat_theme  := config.tr(lang, .Cmd_Cat_Theme)
	cat_saved  := config.tr(lang, .Cmd_Cat_Saved_Theme)
	if app_s.snap.in_room {
		add_cmd(&items, &entries, pub_st.active ? config.tr(lang, .Stop_Sharing) : config.tr(lang, .Share_Screen), cat_stream, "", ui.ICON_MONITOR, .Share_Or_Stop)
		add_cmd(&items, &entries, config.tr(lang, .Stream_Settings), cat_stream, "", ui.ICON_SETTINGS, .Stream_Settings)
		add_cmd(&items, &entries, config.tr(lang, .Leave_Room), cat_room, "", ui.ICON_LOG_OUT, .Leave_Room)
	} else {
		add_cmd(&items, &entries, config.tr(lang, .Join_A_Room), cat_room, "", ui.ICON_USER, .Open_Room)
	}

	add_cmd(&items, &entries, ui.frame_fmt(ctx, "%s: %s", cat_set, config.tr(lang, .Tab_Profile)), cat_set, "", ui.ICON_USER, .Settings_Profile)
	add_cmd(&items, &entries, ui.frame_fmt(ctx, "%s: %s", cat_set, config.tr(lang, .Tab_Appearance)), cat_set, "", ui.ICON_PALETTE, .Settings_Appearance)
	add_cmd(&items, &entries, ui.frame_fmt(ctx, "%s: %s", cat_set, config.tr(lang, .Tab_Share_Groups)), cat_set, "", ui.ICON_LAYERS, .Settings_Groups)
	add_cmd(&items, &entries, ui.frame_fmt(ctx, "%s: %s", cat_set, config.tr(lang, .Tab_Diagnostics)), cat_set, "", ui.ICON_TERMINAL, .Settings_Diagnostics)

	add_cmd(&items, &entries, app_s.cfg.theme.compact ? config.tr(lang, .Cmd_Disable_Compact) : config.tr(lang, .Cmd_Enable_Compact), cat_app, "", ui.ICON_SLIDERS_HORIZONTAL, .Toggle_Compact)
	add_cmd(&items, &entries, ctx.semantic_outline ? config.tr(lang, .Cmd_Disable_Outline) : config.tr(lang, .Cmd_Enable_Outline), cat_app, "", ui.ICON_SLIDERS_HORIZONTAL, .Toggle_Outline)

	add_cmd(&items, &entries, config.tr(lang, .Cmd_Theme_Dark_Builtin), cat_theme, "", ui.ICON_PALETTE, .Preset_Dark)
	add_cmd(&items, &entries, config.tr(lang, .Cmd_Theme_Light_Builtin), cat_theme, "", ui.ICON_PALETTE, .Preset_Light)
	add_cmd(&items, &entries, config.tr(lang, .Cmd_Theme_Hc_Builtin), cat_theme, "", ui.ICON_PALETTE, .Preset_HC)

	for entry in app_s.saved_themes {
		is_active := app_s.cfg.theme.active_theme == entry.file_name
		lbl := ui.frame_fmt(ctx, config.tr(lang, .Cmd_Theme_Fmt), entry.name)
		add_cmd(&items, &entries, lbl, cat_saved, is_active ? config.tr(lang, .Cmd_Active_Tag) : "", ui.ICON_PALETTE, .Saved_Theme, entry.file_name)
	}

	chosen := ui.command_palette(ctx, "##p2p_cmd_pal", &app_s.cmd_pal, items[:])
	if chosen < 0 || chosen >= len(entries) { return }

	e := entries[chosen]
	switch e.kind {
	case .Open_Room:
		open_room_dialog(app_s)
	case .Leave_Room:
		app.video_publisher_stop(&app_s.publisher)
		net.session_leave(&app_s.session)
	case .Share_Or_Stop:
		if pub_st.active {
			app.video_publisher_stop(&app_s.publisher)
		} else {
			open_share_dialog(app_s, false)
		}
	case .Stream_Settings:
		open_share_dialog(app_s, app_s.snap.in_room)
	case .Settings_Profile:
		app_s.settings_tab = 0
		open_settings_dialog(app_s)
	case .Settings_Appearance:
		app_s.settings_tab = 1
		open_settings_dialog(app_s)
	case .Settings_Groups:
		app_s.settings_tab = 2
		open_settings_dialog(app_s)
	case .Settings_Diagnostics:
		app_s.settings_tab = 3
		open_settings_dialog(app_s)
	case .Toggle_Compact:
		app_s.cfg.theme.compact = !app_s.cfg.theme.compact
		persist_config_now(app_s)
	case .Toggle_Outline:
		next_val := !ctx.semantic_outline
		ui.set_semantic_outline(ctx, next_val)
		app_s.cfg.theme.semantic_outline = next_val
		sync_detached_themes(app_s, ctx)
		persist_config_now(app_s)
	case .Preset_Dark:
		apply_showcase_dark_theme(app_s, ctx, true)
	case .Preset_Light:
		apply_builtin_theme_seed(app_s, ctx, ui.THEME_CUI_LIGHT, "Light")
	case .Preset_HC:
		apply_builtin_theme_seed(app_s, ctx, ui.THEME_HIGH_CONTRAST, "High Contrast")
	case .Saved_Theme:
		_ = load_saved_theme_by_file(app_s, ctx, e.file_name, true)
	}
}
