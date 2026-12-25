package ui

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"
import sdl3 "vendor:sdl3"
import "clay"

BOX_CACHE_CAP   :: 1024
DRAW_EXTRA_CAP  :: 1024
INST_BATCH_CAP  :: 512
FOCUS_ORDER_CAP :: 128
NAV_STACK_CAP   :: 8
STYLE_STACK_CAP :: 16
FRAME_STR_CAP   :: 16384
COLOR_HISTORY_CAP :: 64

Rect :: struct {
	x0, y0, x1, y1: f32,
}

rect_width    :: proc(r: Rect) -> f32 { return max(r.x1 - r.x0, 0) }
rect_height   :: proc(r: Rect) -> f32 { return max(r.y1 - r.y0, 0) }
rect_contains :: proc(r: Rect, p: [2]f32) -> bool {
	return p.x >= r.x0 && p.x < r.x1 && p.y >= r.y0 && p.y < r.y1
}
rect_intersect :: proc(a, b: Rect) -> Rect {
	return Rect{
		x0 = max(a.x0, b.x0),
		y0 = max(a.y0, b.y0),
		x1 = min(a.x1, b.x1),
		y1 = min(a.y1, b.y1),
	}
}

Key :: u64

Scroll_Mode :: enum u8 {
	Inherit, // Use ctx.scroll_config.smooth
	Smooth,  // Always smooth-scroll
	Instant, // Always snap immediately on wheel
}

Scroll_Config :: struct {
	smooth:      bool,
	smooth_rate: f32, // Exponential decay rate (default 22.0)
	wheel_step:  f32, // Logical px per wheel notch (default 36.0)
}

Inspect_Info :: struct {
	valid:        bool,
	rect:         Rect,
	has_bg:       bool,
	bg_color:     [4]f32,
	bg_hex:       u32,
	has_border:   bool,
	border_color: [4]f32,
	border_hex:   u32,
	has_text:     bool,
	text_color:   [4]f32,
	text_hex:     u32,
	label_buf:    [128]u8,
	label_len:    int,
}

Box_State :: struct {
	key:                Key,
	occupied:           bool,
	last_touched_frame: u64,
	rect_updated_frame: u64,
	rect:               Rect,
	clipped_rect:       Rect,
	hot_t:              f32,
	active_t:           f32,
	toggle_t:           f32,
	focus_t:            f32,
	scroll_y:           f32,
	scroll_target_y:    f32,
	scroll_x:           f32,
	scroll_target_x:    f32,
	anim_x:             f32,
	anim_y:             f32,
	anim_w:             f32,
	anim_h:             f32,
	anim_init:          bool,
	timer_until:        f64,
	is_overlay:         bool,
	content_h:          f32,
	hsv:                [3]f32,
	hsv_hex:            u32,
	hsv_init:           bool,
}

Signal_Flag :: enum u32 {
	Left_Pressed,
	Left_Released,
	Left_Clicked,
	Left_Double_Clicked,
	Left_Triple_Clicked,
	Left_Dragging,
	Right_Pressed,
	Right_Released,
	Right_Clicked,
	Hovering,
	Mouse_Over,
	Keyboard_Pressed,
	Commit,
}
Signal_Flags :: bit_set[Signal_Flag; u32]

Signal :: struct {
	key:          Key,
	rect:         Rect,
	flags:        Signal_Flags,
	scroll_delta: [2]f32,
}

pressed        :: proc(s: Signal) -> bool { return .Left_Pressed in s.flags }
clicked        :: proc(s: Signal) -> bool { return .Left_Clicked in s.flags || .Keyboard_Pressed in s.flags }
double_clicked :: proc(s: Signal) -> bool { return .Left_Double_Clicked in s.flags }
triple_clicked :: proc(s: Signal) -> bool { return .Left_Triple_Clicked in s.flags }
right_clicked  :: proc(s: Signal) -> bool { return .Right_Clicked in s.flags }
dragging       :: proc(s: Signal) -> bool { return .Left_Dragging in s.flags }
hovering       :: proc(s: Signal) -> bool { return .Hovering in s.flags }

Eyedropper_Event :: enum {
	Active,
	Picked,
	Cancelled,
}

Detached_Popup :: struct {
	active:          bool,
	owner_key:       Key,
	window:          ^sdl3.Window,
	window_id:       sdl3.WindowID,
	backend:         Renderer_Backend,
	ctx:             ^Context,
	logical_w:       i32,
	logical_h:       i32,
	shown:           bool,
	used_this_frame: bool,
	dragging:        bool,
	drag_off_x:      f32,
	drag_off_y:      f32,
	want_close:      bool,
	prev_clay:       ^clay.Context,
	root_key:        Key,
	target_width:    f32,
	last_theme_bg:   u32,
	last_shape:      Shape_Preset,
}

Nav_Kind :: enum {
	Main,
	Dropdown,
	Popover,
	Context_Menu,
	Text_Edit,
	Modal,
	Side_Sheet,
	Command_Palette,
}

Nav_Scope :: struct {
	kind: Nav_Kind,
	key:  Key,
}

Press_History_Entry :: struct {
	key:    Key,
	time_s: f64,
	pos:    [2]f32,
}

Key_Event :: struct {
	scancode: sdl3.Scancode,
	key:      sdl3.Keycode,
	mod:      sdl3.Keymod,
	repeat:   bool,
}

Input :: struct {
	pointer_pos:           [2]f32,
	mouse_down:            [3]bool, // 0=left, 1=mid, 2=right
	mouse_pressed:         [3]bool,
	mouse_released:        [3]bool,
	mouse_press_pos:       [3][2]f32,
	mouse_release_pos:     [3][2]f32,
	has_mouse_press_pos:   [3]bool,
	has_mouse_release_pos: [3]bool,
	scroll_delta:          [2]f32,
	key_events:            [16]Key_Event,
	key_event_count:       int,
	text_buf:              [128]u8,
	text_len:              int,
	drop_active:           bool,
	drop_pos:              [2]f32,
	drop_file_buf:         [512]u8,
	drop_file_len:         int,
	is_touch:              bool,
	display_scale:         f32,
	pixel_density:         f32,
}

Blacklist_Entry :: struct {
	rect:      Rect,
	min_depth: int,
}

Wheel_Capture_Entry :: struct {
	rect:  Rect,
	depth: int,
}

Button_Group_Frame :: struct {
	key:        Key,
	item_count: int,
	prev_count: int,
	radius:     f32,
}

Draw_Extra_Kind :: enum {
	Rect_Decor,
	Checkbox_Mark,
	Radio_Dot,
	Toggle_Knob,
	Slider_Body,
	Progress_Fill,
	Line_Edit_Body,
	Scrollbar_Body,
	Chevron_Icon,
	Image_Quad,
	Spinner,
	Avatar,
	Avatar_Crop,
	Color_SV_Box,
	Color_Hue_Bar,
	Color_Grad_Bar,
	Veil_Cover,
	Rotary_Knob,
	Level_Meter,
	Sparkline,
	Text_Area_Body,
	Range_Slider_Body,
	Progress_Ring,
	Skeleton,
	Bar_Chart,
	Donut_Chart,
	Audio_Waveform,
	Line_Chart,
}

Draw_Extra :: struct {
	kind:         Draw_Extra_Kind,
	has_gradient: bool,
	top_color:    [4]f32,
	bot_color:    [4]f32,
	has_shadow:   bool,
	shadow_color: [4]f32,
	shadow_soft:  f32,
	shadow_off_y: f32,
	has_focus:    bool,
	focus_color:  [4]f32,
	focus_thick:  f32,
	corner_radii: [4]f32,
	uv:           [4]f32,
	has_pill:       bool,
	has_hold_fill:  bool,
	pill_underline: bool,
	pill_x:         f32,
	pill_y:         f32,
	pill_w:         f32,
	pill_h:         f32,
	pill_color:     [4]f32,
	pill_border:    [4]f32,
	pill_radii:     [4]f32,
	t0:           f32,
	t1:           f32,
	t2:           f32,
	color_a:      [4]f32,
	color_b:      [4]f32,
	color_c:      [4]f32,
	color_d:      [4]f32,
	text:         string,
	placeholder:  string,
	font_size:    u16,
	font_id:      u16,
	cursor:       int,
	mark:         int,
	scroll_x:     f32,
	focused:      bool,
	tex:          Texture_Handle,
	spark_vals:   []f32,
}

Context :: struct {
	allocator:        mem.Allocator,
	backend:          ^Renderer_Backend,
	font:             ^Font_Atlas,
	emoji:            Emoji_Cache,
	clay_ctx:         ^clay.Context,
	clay_mem:         []u8,
	clay_arena_bytes: u32,
	clay_error_count: ^int,

	theme_seed:       UI_Theme_Seed,
	shape:            Shape_Preset,
	surface_style:    Surface_Style,
	semantic_outline: bool,
	user_zoom:        f32,
	base_metrics:     UI_Metrics,
	base_palette:     UI_Palette,

	frame_index:      u64,
	dt:               f32,
	now_s:            f64,
	window_w:         f32,
	window_h:         f32,

	metrics_stack:    [STYLE_STACK_CAP]UI_Metrics,
	metrics_top:      int,
	palette_stack:    [STYLE_STACK_CAP]UI_Palette,
	palette_top:      int,
	disabled_stack:   [STYLE_STACK_CAP]bool,
	disabled_top:     int,
	overlay_stack:    [STYLE_STACK_CAP]bool,
	overlay_top:      int,
	btn_group_stack:  [8]Button_Group_Frame,
	btn_group_top:    int,
	tree_depth:       int,
	tree_last_sig:    Signal,

	boxes:            []Box_State,
	cached_box_count: int,

	input:            Input,
	scroll_config:    Scroll_Config,
	drag_start_mouse: [2]f32,
	drag_start_val:   f32,
	drag_start_vec:   [2]f32,

	hot_key:          Key,
	next_hot_key:     Key,
	active_key:       Key,
	active_button:    int,
	drag_click_count: int,
	focused_key:      Key,
	text_edit_key:    Key,
	prev_text_edit_key: Key,
	press_claimed_this_frame: bool,
	caret_blink_t0:   f64,
	press_history:    [3]Press_History_Entry,

	has_blacklist:         bool,
	blacklist_rect:        Rect,
	blacklist_entries:     [8]Blacklist_Entry,
	blacklist_count:       int,
	next_has_blacklist:    bool,
	next_blacklist_rect:   Rect,
	next_blacklist_entries:[8]Blacklist_Entry,
	next_blacklist_count:  int,

	wheel_capture_rects:      [32]Wheel_Capture_Entry,
	wheel_capture_count:      int,
	next_wheel_capture_rects: [32]Wheel_Capture_Entry,
	next_wheel_capture_count: int,

	window:                ^sdl3.Window,
	title_bar_drag_rect:   Rect,
	color_hex_edit:        Line_Edit_State,
	color_fmt_edit:        Line_Edit_State,
	color_ch_edits:        [3]Line_Edit_State,
	color_hex_owner:       Key,
	color_format:          int, // 0=HEX, 1=RGB, 2=HSL, 3=HSV, 4=OKLCH, 5=HWB
	color_slider_mode:     int, // 0=OKLCH, 1=HWB, 2=HSL, 3=HSV, 4=RGB
	color_channels:        [3]f32,
	color_channels_mode:   int,
	color_channels_hex:    u32,
	color_history:         [COLOR_HISTORY_CAP]u32,
	color_history_count:   int,
	color_history_idx:     int,
	color_history_owner:   Key,
	color_drag_pushed:     bool,
	color_grad_stops:      [3][13][4]f32,
	color_eyedropper_owner:        Key,
	color_eyedropper_preview:      u32,
	color_eyedropper_copied_until: f64,
	color_picker_on_top:           bool,
	color_picker_any_open:         bool,
	owns_font:                     bool,
	clay_max_elements:             i32,
	detached:                      Detached_Popup,
	agent:                         Agent_IPC,
	agent_parent:                  ^Agent_IPC,

	focus_order:      [FOCUS_ORDER_CAP]Key,
	focus_count:      int,
	nav_stack:        [NAV_STACK_CAP]Nav_Scope,
	nav_top:          int,

	extras:           []Draw_Extra,
	extra_count:      int,
	inst_buf:         []Rect2D_Inst,
	inst_count:       int,
	current_tex:      Texture_Handle,
	scissor_stack:    [16]Scissor_Rect,
	scissor_top:      int,
	frame_str_buf:    []u8,
	frame_str_used:   int,
	frame_f32_buf:    [2048]f32,
	frame_f32_used:   int,

	is_animating:        bool,
	in_live_resize:      bool,
	want_ibeam:          bool,
	want_hand:           bool,
	want_resize_ew:      bool,
	want_resize_ns:      bool,
	inspect_mode:        bool,
	inspect_info:        Inspect_Info,
	inspect_next:        Inspect_Info,
	inspect_ignore_rect: Rect,
	frame_start_ticks: u64,
	last_cpu_ms:       f32,
	last_build_ms:     f32,
	last_layout_ms:    f32,
	last_render_ms:    f32,
	last_present_ms:   f32,
	last_draw_calls:   int,
	last_inst_count:   int,
	last_cmd_count:    int,
}

@(private)
_clay_error_handler :: proc "c" (err: clay.ErrorData) {
	context = runtime.default_context()
	cnt := (^int)(err.userData)
	if cnt != nil {
		cnt^ += 1
	}
	msg := err.errorText.chars != nil && err.errorText.length > 0 ? string(([^]u8)(err.errorText.chars)[:err.errorText.length]) : ""
	fmt.eprintln("Clay Error:", err.errorType, msg)
}

init :: proc(
	backend: ^Renderer_Backend,
	seed: UI_Theme_Seed = THEME_CUI_DARK,
	asset_dir: string = "assets",
	clay_max_elements: i32 = 1024,
	allocator := context.allocator,
) -> (ctx: Context, ok: bool) {
	ctx.allocator = allocator
	ctx.backend = backend
	ctx.theme_seed = seed
	ctx.shape = .Round
	ctx.user_zoom = 1.0
	ctx.scroll_config = {
		smooth      = true,
		smooth_rate = 22.0,
		wheel_step  = 36.0,
	}
	ctx.input.display_scale = 1.0
	ctx.input.pixel_density = 1.0
	ctx.active_button = -1

	// SDL3 swallows the activating click on unfocused windows by default; enable clickthrough unless explicitly configured.
	if sdl3.GetHint(sdl3.HINT_MOUSE_FOCUS_CLICKTHROUGH) == nil {
		_ = sdl3.SetHint(sdl3.HINT_MOUSE_FOCUS_CLICKTHROUGH, "1")
	}

	ctx.font = new(Font_Atlas, allocator)
	if !font_atlas_init(ctx.font, asset_dir, allocator) {
		free(ctx.font, allocator)
		ctx.font = nil
		return {}, false
	}

	ctx.clay_error_count = new(int, allocator)
	ctx.boxes = make([]Box_State, BOX_CACHE_CAP, allocator)
	ctx.extras = make([]Draw_Extra, DRAW_EXTRA_CAP, allocator)
	ctx.inst_buf = make([]Rect2D_Inst, INST_BATCH_CAP, allocator)
	ctx.frame_str_buf = make([]u8, FRAME_STR_CAP, allocator)

	ctx.clay_max_elements = clay_max_elements
	ctx.owns_font = true
	clay.SetMaxElementCount(clay_max_elements)
	clay.SetMaxMeasureTextCacheWordCount(4096)
	min_mem := clay.MinMemorySize()
	ctx.clay_arena_bytes = u32(min_mem)
	ctx.clay_mem = make([]u8, min_mem, allocator)
	arena := clay.CreateArenaWithCapacityAndMemory(uint(min_mem), raw_data(ctx.clay_mem))
	ctx.clay_ctx = clay.Initialize(arena, {1240, 820}, {handler = _clay_error_handler, userData = ctx.clay_error_count})
	clay.SetCurrentContext(ctx.clay_ctx)
	clay.SetMeasureTextFunction(clay_measure_text, ctx.font)
	// Disable Clay's viewport culling so offscreen nested clip boxes still emit ScissorStart/End;
	// render_clay_commands culls every draw command against the intersected scissor stack.
	clay.SetCullingEnabled(false)

	ctx.base_palette = generate_palette(seed)
	ctx.base_metrics = resolve_metrics(ctx.shape, 1.0, false)
	ctx.metrics_stack[0] = ctx.base_metrics
	ctx.metrics_top = 1
	ctx.palette_stack[0] = ctx.base_palette
	ctx.palette_top = 1
	ctx.disabled_stack[0] = false
	ctx.disabled_top = 1
	ctx.overlay_stack[0] = false
	ctx.overlay_top = 1
	ctx.nav_stack[0] = {kind = .Main, key = 0}
	ctx.nav_top = 1

	agent_ipc_init_from_env(&ctx)
	return ctx, true
}

destroy :: proc(ctx: ^Context) {
	if ctx == nil { return }
	agent_ipc_shutdown(ctx)
	detached_popup_close(ctx)
	if ctx.color_eyedropper_owner != 0 {
		eyedropper_stop()
		ctx.color_eyedropper_owner = 0
	}
	alloc := ctx.allocator
	if ctx.owns_font && ctx.font != nil {
		font_atlas_destroy(ctx.font)
		free(ctx.font, alloc)
		ctx.font = nil
	}
	emoji_cache_destroy(ctx)
	if ctx.clay_error_count != nil {
		free(ctx.clay_error_count, alloc)
		ctx.clay_error_count = nil
	}
	if ctx.boxes != nil {
		delete(ctx.boxes, alloc)
		ctx.boxes = nil
	}
	if ctx.extras != nil {
		delete(ctx.extras, alloc)
		ctx.extras = nil
	}
	if ctx.inst_buf != nil {
		delete(ctx.inst_buf, alloc)
		ctx.inst_buf = nil
	}
	if ctx.frame_str_buf != nil {
		delete(ctx.frame_str_buf, alloc)
		ctx.frame_str_buf = nil
	}
	if ctx.clay_mem != nil {
		delete(ctx.clay_mem, alloc)
		ctx.clay_mem = nil
	}
}

current_scale :: proc(ctx: ^Context) -> f32 {
	ds := ctx.input.display_scale > 0.1 ? ctx.input.display_scale : 1.0
	uz := clamp(ctx.user_zoom, 0.85, 1.50)
	return clamp(ds * uz, 0.75, 3.0)
}

set_theme_seed :: proc(ctx: ^Context, seed: UI_Theme_Seed) {
	ctx.theme_seed = seed
	ctx.base_palette = generate_palette(seed, ctx.semantic_outline)
	ctx.is_animating = true
}

set_palette :: proc(ctx: ^Context, p: UI_Palette) {
	ctx.base_palette = p
	ctx.semantic_outline = p.semantic_outline
	ctx.is_animating = true
}

set_semantic_outline :: proc(ctx: ^Context, outline: bool) {
	ctx.semantic_outline = outline
	ctx.base_palette.semantic_outline = outline
	p := &ctx.base_palette
	if outline {
		p.danger_btn_bg         = p.secondary_btn_bg
		p.danger_btn_hover      = p.secondary_btn_hover
		p.danger_btn_active     = p.secondary_btn_active
		p.danger_btn_border     = color_lerp(p.border_default, p.danger, p.is_dark ? 0.65 : 0.68)
		p.danger_btn_text       = p.danger
		p.danger_btn_hover_text = p.danger_hover
	} else {
		gen := generate_palette(ctx.theme_seed, false)
		p.danger_btn_bg         = gen.danger_btn_bg
		p.danger_btn_hover      = gen.danger_btn_hover
		p.danger_btn_active     = gen.danger_btn_active
		p.danger_btn_border     = gen.danger_btn_border
		p.danger_btn_text       = gen.danger_btn_text
		p.danger_btn_hover_text = gen.danger_btn_hover_text
	}
	ctx.is_animating = true
}

set_shape :: proc(ctx: ^Context, shape: Shape_Preset) {
	ctx.shape = shape
	ctx.base_metrics = resolve_metrics(ctx.shape, current_scale(ctx), ctx.input.is_touch)
	ctx.is_animating = true
}

set_surface_style :: proc(ctx: ^Context, style: Surface_Style) {
	if ctx == nil { return }
	ctx.surface_style = style
	ctx.is_animating = true
}

is_flush :: proc(ctx: ^Context) -> bool {
	return ctx != nil && ctx.surface_style == .Flush
}

set_inspect_mode :: proc(ctx: ^Context, enabled: bool) {
	if ctx == nil { return }
	ctx.inspect_mode = enabled
	if !enabled {
		ctx.inspect_info = {}
		ctx.inspect_next = {}
	}
	ctx.is_animating = true
}

inspect_label :: proc(ctx: ^Context) -> string {
	if ctx == nil || ctx.inspect_info.label_len <= 0 { return "" }
	return string(ctx.inspect_info.label_buf[:ctx.inspect_info.label_len])
}

inspect_region :: proc(ctx: ^Context, rect: Rect, label: string) {
	if ctx == nil || !ctx.inspect_mode || len(label) == 0 { return }
	if !rect_contains(rect, ctx.input.pointer_pos) { return }
	n := min(len(label), len(ctx.inspect_next.label_buf))
	mem.copy(&ctx.inspect_next.label_buf[0], raw_data(label), n)
	ctx.inspect_next.label_len = n
}

inspect_tag_box :: proc(ctx: ^Context, key: Key, label: string) {
	if ctx == nil || key == 0 { return }
	if ctx.agent.enabled || ctx.agent_parent != nil {
		agent_ipc_record_tag(ctx, key, label)
	}
	if !ctx.inspect_mode { return }
	if b := get_box(ctx, key, true); b != nil {
		inspect_region(ctx, b.clipped_rect, label)
	}
}

inspect_ignore_box :: proc(ctx: ^Context, key: Key) {
	if ctx == nil || !ctx.inspect_mode || key == 0 { return }
	if b := get_box(ctx, key, true); b != nil && rect_width(b.rect) > 1 {
		ctx.inspect_ignore_rect = b.rect
	}
}

set_scroll_config :: proc(ctx: ^Context, cfg: Scroll_Config) {
	if ctx == nil { return }
	ctx.scroll_config = cfg
	if ctx.scroll_config.smooth_rate <= 0 { ctx.scroll_config.smooth_rate = 22.0 }
	if ctx.scroll_config.wheel_step <= 0  { ctx.scroll_config.wheel_step = 36.0 }
}

set_user_zoom :: proc(ctx: ^Context, zoom: f32) {
	ctx.user_zoom = clamp(zoom, 0.85, 1.50)
	ctx.base_metrics = resolve_metrics(ctx.shape, current_scale(ctx), ctx.input.is_touch)
	ctx.is_animating = true
}

adjust_user_zoom :: proc(ctx: ^Context, delta: f32) {
	set_user_zoom(ctx, ctx.user_zoom + delta)
}

reset_user_zoom :: proc(ctx: ^Context) {
	set_user_zoom(ctx, 1.0)
}

set_window :: proc(ctx: ^Context, window: ^sdl3.Window) {
	if ctx == nil { return }
	ctx.window = window
}

update_window_metrics :: proc(ctx: ^Context, window: ^sdl3.Window) {
	if window == nil { return }
	ctx.window = window
	lw, lh, pw, ph: i32
	_ = sdl3.GetWindowSize(window, &lw, &lh)
	if cw, ch, ok := window_client_size(window); ok {
		pw = cw
		ph = ch
	} else {
		_ = sdl3.GetWindowSizeInPixels(window, &pw, &ph)
	}
	ds := sdl3.GetWindowDisplayScale(window)
	ctx.input.display_scale = ds > 0.1 ? ds : 1.0
	if lw > 0 && pw > 0 {
		ctx.input.pixel_density = f32(pw) / f32(lw)
	} else {
		ctx.input.pixel_density = 1.0
	}
	if pw > 0 && ph > 0 && (f32(pw) != ctx.window_w || f32(ph) != ctx.window_h) {
		ctx.window_w = f32(pw)
		ctx.window_h = f32(ph)
		if ctx.backend != nil && ctx.backend.resize != nil {
			ctx.backend->resize(pw, ph)
		}
	}
}

input_press_pos :: proc(ctx: ^Context, btn: int = 0) -> [2]f32 {
	if btn >= 0 && btn < 3 && ctx.input.has_mouse_press_pos[btn] {
		return ctx.input.mouse_press_pos[btn]
	}
	return ctx.input.pointer_pos
}

input_release_pos :: proc(ctx: ^Context, btn: int = 0) -> [2]f32 {
	if btn >= 0 && btn < 3 && ctx.input.has_mouse_release_pos[btn] {
		return ctx.input.mouse_release_pos[btn]
	}
	return ctx.input.pointer_pos
}

@(private)
reset_pointer_capture :: proc(ctx: ^Context) {
	ctx.input.mouse_down = {}
	ctx.input.mouse_pressed = {}
	ctx.input.mouse_released = {}
	ctx.input.has_mouse_press_pos = {}
	ctx.input.has_mouse_release_pos = {}
	ctx.input.scroll_delta = {}
	ctx.input.pointer_pos = {-1e6, -1e6}
	ctx.active_key = 0
	ctx.active_button = -1
	ctx.hot_key = 0
	ctx.next_hot_key = 0
	ctx.is_animating = true
}

init_child_context :: proc(
	parent: ^Context,
	backend: ^Renderer_Backend,
	window: ^sdl3.Window,
	clay_max_elements: i32 = 512,
) -> (^Context, bool) {
	if parent == nil || backend == nil || window == nil {
		return nil, false
	}
	alloc := parent.allocator
	child := new(Context, alloc)
	child.allocator = alloc
	child.backend = backend
	child.window = window
	child.font = parent.font
	child.owns_font = false
	child.theme_seed = parent.theme_seed
	child.base_palette = parent.base_palette
	child.shape = parent.shape
	child.surface_style = parent.surface_style
	child.semantic_outline = parent.semantic_outline
	child.user_zoom = parent.user_zoom
	child.scroll_config = parent.scroll_config
	child.inspect_mode = parent.inspect_mode
	child.input.display_scale = parent.input.display_scale > 0.1 ? parent.input.display_scale : 1.0
	child.input.pixel_density = parent.input.pixel_density > 0.1 ? parent.input.pixel_density : 1.0
	child.active_button = -1
	child.clay_max_elements = clay_max_elements

	child.clay_error_count = new(int, alloc)
	child.boxes = make([]Box_State, BOX_CACHE_CAP, alloc)
	child.extras = make([]Draw_Extra, 512, alloc)
	child.inst_buf = make([]Rect2D_Inst, 2048, alloc)
	child.frame_str_buf = make([]u8, 32 * 1024, alloc)

	prev_clay := clay.GetCurrentContext()
	// Keep Clay's global max-element / measure-cache settings intact so parent and child contexts never disagree.
	min_mem := clay.MinMemorySize()
	child.clay_arena_bytes = u32(min_mem)
	child.clay_mem = make([]u8, min_mem, alloc)
	arena := clay.CreateArenaWithCapacityAndMemory(uint(min_mem), raw_data(child.clay_mem))
	child.clay_ctx = clay.Initialize(arena, {488, 220}, {handler = _clay_error_handler, userData = child.clay_error_count})
	clay.SetCurrentContext(child.clay_ctx)
	clay.SetMeasureTextFunction(clay_measure_text, child.font)
	clay.SetCullingEnabled(false)
	clay.SetCurrentContext(prev_clay)

	child.base_metrics = resolve_metrics(child.shape, current_scale(child), false)
	child.metrics_stack[0] = child.base_metrics
	child.metrics_top = 1
	child.palette_stack[0] = child.base_palette
	child.palette_top = 1
	child.disabled_stack[0] = false
	child.disabled_top = 1
	child.overlay_stack[0] = false
	child.overlay_top = 1
	child.nav_stack[0] = {kind = .Main, key = 0}
	child.nav_top = 1

	update_window_metrics(child, window)
	return child, true
}

detached_popup_close :: proc(ctx: ^Context) {
	if ctx == nil || !ctx.detached.active { return }
	d := &ctx.detached
	if d.dragging {
		_ = sdl3.CaptureMouse(false)
		d.dragging = false
	}
	if d.ctx != nil {
		destroy(d.ctx)
		free(d.ctx, ctx.allocator)
		d.ctx = nil
	}
	backend_destroy(&d.backend)
	if d.window != nil {
		sdl3.DestroyWindow(d.window)
		d.window = nil
	}
	ctx.detached = {}
}

@(private)
sdl_event_window_id :: proc(ev: ^sdl3.Event) -> sdl3.WindowID {
	#partial switch ev.type {
	case .WINDOW_SHOWN, .WINDOW_HIDDEN, .WINDOW_EXPOSED, .WINDOW_MOVED, .WINDOW_RESIZED,
	     .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_METAL_VIEW_RESIZED, .WINDOW_MINIMIZED,
	     .WINDOW_MAXIMIZED, .WINDOW_RESTORED, .WINDOW_MOUSE_ENTER, .WINDOW_MOUSE_LEAVE,
	     .WINDOW_FOCUS_GAINED, .WINDOW_FOCUS_LOST, .WINDOW_CLOSE_REQUESTED,
	     .WINDOW_HIT_TEST, .WINDOW_ICCPROF_CHANGED, .WINDOW_DISPLAY_CHANGED,
	     .WINDOW_DISPLAY_SCALE_CHANGED, .WINDOW_SAFE_AREA_CHANGED, .WINDOW_OCCLUDED,
	     .WINDOW_ENTER_FULLSCREEN, .WINDOW_LEAVE_FULLSCREEN, .WINDOW_DESTROYED,
	     .WINDOW_HDR_STATE_CHANGED:
		return ev.window.windowID
	case .MOUSE_MOTION:
		return ev.motion.windowID
	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		return ev.button.windowID
	case .MOUSE_WHEEL:
		return ev.wheel.windowID
	case .KEY_DOWN, .KEY_UP:
		return ev.key.windowID
	case .TEXT_INPUT:
		return ev.text.windowID
	case .FINGER_DOWN, .FINGER_MOTION, .FINGER_UP, .FINGER_CANCELED:
		return ev.tfinger.windowID
	}
	return 0
}

process_sdl_event :: proc(ctx: ^Context, ev: ^sdl3.Event) {
	if ctx.detached.active && ctx.detached.ctx != nil {
		wid := sdl_event_window_id(ev)
		if wid != 0 && wid == ctx.detached.window_id {
			#partial switch ev.type {
			case .WINDOW_CLOSE_REQUESTED:
				ctx.detached.want_close = true
			case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED, .WINDOW_DISPLAY_CHANGED:
				update_window_metrics(ctx.detached.ctx, ctx.detached.window)
			case:
				process_sdl_event(ctx.detached.ctx, ev)
			}
			return
		}
	}
	density := ctx.input.pixel_density > 0.1 ? ctx.input.pixel_density : 1.0
	#partial switch ev.type {
	case .WINDOW_FOCUS_LOST, .WINDOW_MINIMIZED, .WINDOW_HIDDEN:
		reset_pointer_capture(ctx)
	case .WINDOW_MOUSE_LEAVE:
		// Keep same-frame button press/release intact when fast motion leaves right after clicking.
		ctx.input.pointer_pos = {-1e6, -1e6}
		ctx.input.scroll_delta = {}
		ctx.hot_key = 0
		ctx.next_hot_key = 0
		ctx.is_animating = true
		for i := 0; i < 3; i += 1 {
			if !ctx.input.mouse_pressed[i] && !ctx.input.mouse_released[i] {
				ctx.input.mouse_down[i] = false
				if ctx.active_key != 0 && ctx.active_button == i {
					ctx.active_key = 0
					ctx.active_button = -1
				}
			}
		}
	case .WINDOW_FOCUS_GAINED, .WINDOW_MOUSE_ENTER:
		ms := sdl3.GetMouseState(nil, nil)
		down_now := [3]bool{.LEFT in ms, .MIDDLE in ms, .RIGHT in ms}
		for i := 0; i < 3; i += 1 {
			if !ctx.input.mouse_pressed[i] && !down_now[i] {
				ctx.input.mouse_down[i] = false
			}
		}
		if ctx.active_key != 0 && ctx.active_button >= 0 && ctx.active_button < 3 && !ctx.input.mouse_down[ctx.active_button] && !ctx.input.mouse_released[ctx.active_button] {
			ctx.active_key = 0
			ctx.active_button = -1
		}
	case .MOUSE_MOTION:
		ctx.input.is_touch = false
		ctx.input.pointer_pos = {ev.motion.x * density, ev.motion.y * density}
	case .MOUSE_BUTTON_DOWN:
		ctx.input.is_touch = false
		pos := [2]f32{ev.button.x * density, ev.button.y * density}
		ctx.input.pointer_pos = pos
		idx := int(ev.button.button) - 1
		if idx >= 0 && idx < 3 {
			ctx.input.mouse_down[idx] = true
			ctx.input.mouse_pressed[idx] = true
			ctx.input.mouse_press_pos[idx] = pos
			ctx.input.has_mouse_press_pos[idx] = true
		}
	case .MOUSE_BUTTON_UP:
		pos := [2]f32{ev.button.x * density, ev.button.y * density}
		ctx.input.pointer_pos = pos
		idx := int(ev.button.button) - 1
		if idx >= 0 && idx < 3 {
			ctx.input.mouse_down[idx] = false
			ctx.input.mouse_released[idx] = true
			ctx.input.mouse_release_pos[idx] = pos
			ctx.input.has_mouse_release_pos[idx] = true
		}
	case .MOUSE_WHEEL:
		ctx.input.is_touch = false
		ctx.input.pointer_pos = {ev.wheel.mouse_x * density, ev.wheel.mouse_y * density}
		ctx.input.scroll_delta.x += ev.wheel.x
		ctx.input.scroll_delta.y += ev.wheel.y
	case .FINGER_DOWN:
		ctx.input.is_touch = true
		pos := [2]f32{ev.tfinger.x * ctx.window_w, ev.tfinger.y * ctx.window_h}
		ctx.input.pointer_pos = pos
		ctx.input.mouse_down[0] = true
		ctx.input.mouse_pressed[0] = true
		ctx.input.mouse_press_pos[0] = pos
		ctx.input.has_mouse_press_pos[0] = true
	case .FINGER_MOTION:
		ctx.input.is_touch = true
		ctx.input.pointer_pos = {ev.tfinger.x * ctx.window_w, ev.tfinger.y * ctx.window_h}
	case .FINGER_UP:
		pos := [2]f32{ev.tfinger.x * ctx.window_w, ev.tfinger.y * ctx.window_h}
		ctx.input.pointer_pos = pos
		ctx.input.mouse_down[0] = false
		ctx.input.mouse_released[0] = true
		ctx.input.mouse_release_pos[0] = pos
		ctx.input.has_mouse_release_pos[0] = true
	case .KEY_DOWN:
		if ctx.input.key_event_count < len(ctx.input.key_events) {
			ctx.input.key_events[ctx.input.key_event_count] = Key_Event{
				scancode = ev.key.scancode,
				key      = ev.key.key,
				mod      = ev.key.mod,
				repeat   = ev.key.repeat,
			}
			ctx.input.key_event_count += 1
		}
	case .TEXT_INPUT:
		if ev.text.text != nil {
			s := string(ev.text.text)
			avail := len(ctx.input.text_buf) - ctx.input.text_len
			n := min(len(s), avail)
			for i := 0; i < n; i += 1 {
				ctx.input.text_buf[ctx.input.text_len + i] = s[i]
			}
			ctx.input.text_len += n
		}
	case .DROP_BEGIN:
		ctx.input.drop_active = true
	case .DROP_POSITION:
		ctx.input.drop_active = true
		ctx.input.drop_pos = {ev.drop.x, ev.drop.y}
	case .DROP_FILE:
		if ev.drop.data != nil {
			s := string(ev.drop.data)
			n := min(len(s), len(ctx.input.drop_file_buf))
			copy(ctx.input.drop_file_buf[:n], s[:n])
			ctx.input.drop_file_len = n
			ctx.input.drop_pos = {ev.drop.x, ev.drop.y}
		}
	case .DROP_COMPLETE:
		ctx.input.drop_active = false
	}
}

metrics :: proc(ctx: ^Context) -> UI_Metrics {
	return ctx.metrics_stack[max(ctx.metrics_top - 1, 0)]
}

palette :: proc(ctx: ^Context) -> UI_Palette {
	return ctx.palette_stack[max(ctx.palette_top - 1, 0)]
}

is_disabled :: proc(ctx: ^Context) -> bool {
	return ctx.disabled_stack[max(ctx.disabled_top - 1, 0)]
}

is_overlay :: proc(ctx: ^Context) -> bool {
	return ctx.overlay_stack[max(ctx.overlay_top - 1, 0)]
}

overlay_depth :: proc(ctx: ^Context) -> int {
	depth := 0
	for i := 0; i < ctx.overlay_top; i += 1 {
		if ctx.overlay_stack[i] {
			depth += 1
		}
	}
	return depth
}

push_metrics :: proc(ctx: ^Context, m: UI_Metrics) {
	if ctx.metrics_top < STYLE_STACK_CAP {
		ctx.metrics_stack[ctx.metrics_top] = m
		ctx.metrics_top += 1
	}
}
pop_metrics :: proc(ctx: ^Context) {
	if ctx.metrics_top > 1 { ctx.metrics_top -= 1 }
}

push_palette :: proc(ctx: ^Context, p: UI_Palette) {
	if ctx.palette_top < STYLE_STACK_CAP {
		ctx.palette_stack[ctx.palette_top] = p
		ctx.palette_top += 1
	}
}
pop_palette :: proc(ctx: ^Context) {
	if ctx.palette_top > 1 { ctx.palette_top -= 1 }
}

push_disabled :: proc(ctx: ^Context, d: bool) {
	if ctx.disabled_top < STYLE_STACK_CAP {
		ctx.disabled_stack[ctx.disabled_top] = d
		ctx.disabled_top += 1
	}
}
pop_disabled :: proc(ctx: ^Context) {
	if ctx.disabled_top > 1 { ctx.disabled_top -= 1 }
}

push_overlay :: proc(ctx: ^Context, v: bool) {
	if ctx.overlay_top < STYLE_STACK_CAP {
		ctx.overlay_stack[ctx.overlay_top] = v
		ctx.overlay_top += 1
	}
}
pop_overlay :: proc(ctx: ^Context) {
	if ctx.overlay_top > 1 { ctx.overlay_top -= 1 }
}

hash_bytes :: proc(s: string, seed: u64 = 0xcbf29ce484222325) -> Key {
	if len(s) == 0 {
		return 0
	}
	h := seed
	for i := 0; i < len(s); i += 1 {
		h ~= u64(s[i])
		h *= 0x100000001b3
	}
	if u32(h) == 0 {
		h |= 1
	}
	return h
}

key_from_string :: proc(raw: string, index: u32 = 0) -> (key: Key, display: string) {
	if len(raw) == 0 {
		return 0, ""
	}
	hash_part := raw
	display = raw
	if idx := strings.index(raw, "###"); idx >= 0 {
		display = raw[:idx]
		hash_part = raw[idx:]
	} else if idx2 := strings.index(raw, "##"); idx2 >= 0 {
		display = raw[:idx2]
		hash_part = raw
	}
	h := hash_bytes(hash_part)
	if index != 0 {
		h ~= u64(index) * 0x9e3779b97f4a7c15
		h *= 0xbf58476d1ce4e5b9
		if u32(h) == 0 { h |= 1 }
	}
	return h, display
}

clay_id :: proc(key: Key) -> clay.ElementId {
	if key == 0 {
		return {}
	}
	return clay.ElementId{
		id     = u32(key),
		baseId = u32(key),
	}
}

get_box :: proc(ctx: ^Context, key: Key, create: bool = true) -> ^Box_State {
	if key == 0 || ctx.boxes == nil {
		return nil
	}
	mask := u64(BOX_CACHE_CAP - 1)
	slot := key & mask
	first_free := -1
	first_stale := -1

	for i := u64(0); i < BOX_CACHE_CAP; i += 1 {
		idx := int((slot + i) & mask)
		b := &ctx.boxes[idx]
		if !b.occupied {
			if first_free < 0 { first_free = idx }
			break
		}
		if b.key == key {
			if create {
				b.last_touched_frame = ctx.frame_index
			}
			return b
		}
		if first_stale < 0 && b.last_touched_frame < ctx.frame_index && b.key != ctx.active_key && b.key != ctx.focused_key {
			first_stale = idx
		}
	}

	if !create {
		return nil
	}
	reuse_stale := false
	target := first_free
	if target < 0 {
		if first_stale < 0 {
			return nil
		}
		// Keep occupied=true when reclaiming a stale slot so linear-probing chains stay intact.
		target = first_stale
		reuse_stale = true
	}
	b := &ctx.boxes[target]
	b^ = Box_State{
		key                = key,
		occupied           = true,
		last_touched_frame = ctx.frame_index,
		is_overlay         = is_overlay(ctx),
	}
	if !reuse_stale {
		ctx.cached_box_count += 1
	}
	return b
}

@(private)
find_box_by_u32_id :: proc(ctx: ^Context, id: u32) -> ^Box_State {
	if id == 0 { return nil }
	for &b in ctx.boxes {
		if b.occupied && u32(b.key) == id {
			return &b
		}
	}
	return nil
}

alloc_extra :: proc(ctx: ^Context, extra: Draw_Extra) -> ^Draw_Extra {
	if ctx.extra_count >= len(ctx.extras) {
		return nil
	}
	ptr := &ctx.extras[ctx.extra_count]
	ctx.extra_count += 1
	ptr^ = extra
	return ptr
}

frame_fmt :: proc(ctx: ^Context, format: string, args: ..any) -> string {
	avail := len(ctx.frame_str_buf) - ctx.frame_str_used
	if avail <= 0 { return "" }
	res := fmt.bprintf(ctx.frame_str_buf[ctx.frame_str_used:], format, ..args)
	ctx.frame_str_used += len(res)
	return res
}

frame_clone :: proc(ctx: ^Context, s: string) -> string {
	if len(s) == 0 { return "" }
	avail := len(ctx.frame_str_buf) - ctx.frame_str_used
	if avail <= 0 { return "" }
	n := min(len(s), avail)
	mem.copy(&ctx.frame_str_buf[ctx.frame_str_used], raw_data(s), n)
	out := string(ctx.frame_str_buf[ctx.frame_str_used : ctx.frame_str_used + n])
	ctx.frame_str_used += n
	return out
}

frame_rune :: proc(ctx: ^Context, r: rune) -> string {
	bytes, n := utf8.encode_rune(r)
	if n <= 0 { return "" }
	return frame_clone(ctx, string(bytes[:n]))
}

begin_frame :: proc(ctx: ^Context, w, h, dt: f32, now_s: f64) {
	ctx.frame_start_ticks = sdl3.GetPerformanceCounter()
	ctx.last_draw_calls = 0
	ctx.last_inst_count = 0
	ctx.frame_index += 1
	ctx.dt = clamp(dt, 0.0001, 0.05)
	ctx.now_s = now_s
	ctx.window_w = max(w, 1)
	ctx.window_h = max(h, 1)

	ctx.base_metrics = resolve_metrics(ctx.shape, current_scale(ctx), ctx.input.is_touch)
	ctx.metrics_stack[0] = ctx.base_metrics
	ctx.metrics_top = 1
	ctx.palette_stack[0] = ctx.base_palette
	ctx.palette_top = 1
	ctx.disabled_stack[0] = false
	ctx.disabled_top = 1
	ctx.overlay_stack[0] = false
	ctx.overlay_top = 1
	ctx.btn_group_top = 0
	ctx.tree_depth = 0
	ctx.tree_last_sig = {}

	ctx.extra_count = 0
	ctx.frame_str_used = 0
	ctx.frame_f32_used = 0
	ctx.focus_count = 0
	ctx.next_hot_key = 0
	ctx.press_claimed_this_frame = false
	ctx.next_has_blacklist = false
	ctx.next_blacklist_rect = {}
	ctx.next_blacklist_count = 0
	ctx.next_wheel_capture_count = 0
	ctx.title_bar_drag_rect = {}
	ctx.color_picker_any_open = false
	ctx.detached.used_this_frame = false
	ctx.is_animating = false
	ctx.want_ibeam = false
	ctx.want_hand = false
	ctx.want_resize_ew = false
	ctx.want_resize_ns = false
	if ctx.agent.enabled || ctx.agent_parent != nil {
		agent_ipc_begin_frame(ctx)
	}
	ctx.inspect_next = {}
	ctx.inspect_ignore_rect = {}

	if ctx.active_key != 0 && ctx.active_button >= 0 && !ctx.input.mouse_down[ctx.active_button] && !ctx.input.mouse_released[ctx.active_button] {
		ctx.active_key = 0
		ctx.active_button = -1
		ctx.drag_click_count = 0
	}

	if ctx.text_edit_key != ctx.prev_text_edit_key ||
	   (ctx.text_edit_key != 0 && (ctx.input.key_event_count > 0 || ctx.input.text_len > 0 || ctx.input.mouse_pressed[0])) {
		ctx.caret_blink_t0 = ctx.now_s
		ctx.prev_text_edit_key = ctx.text_edit_key
	}

	clay.SetCurrentContext(ctx.clay_ctx)
	clay.SetLayoutDimensions({ctx.window_w, ctx.window_h})
	clay.BeginLayout()
}

caret_blink_visible :: proc(ctx: ^Context) -> bool {
	if ctx == nil { return true }
	elapsed := max(ctx.now_s - ctx.caret_blink_t0, 0.0)
	return (int(math.floor(elapsed / 0.53)) & 1) == 0
}

register_blacklist_rect :: proc(ctx: ^Context, r: Rect, min_depth: int = 1) {
	if rect_width(r) <= 1 || rect_height(r) <= 1 { return }
	d := max(min_depth, 1)
	entry := Blacklist_Entry{rect = r, min_depth = d}
	ctx.has_blacklist = true
	ctx.blacklist_rect = r
	ctx.next_has_blacklist = true
	ctx.next_blacklist_rect = r

	dup_cur := false
	for i := 0; i < ctx.blacklist_count; i += 1 {
		if ctx.blacklist_entries[i] == entry {
			dup_cur = true
			break
		}
	}
	if !dup_cur && ctx.blacklist_count < len(ctx.blacklist_entries) {
		ctx.blacklist_entries[ctx.blacklist_count] = entry
		ctx.blacklist_count += 1
	}

	dup_next := false
	for i := 0; i < ctx.next_blacklist_count; i += 1 {
		if ctx.next_blacklist_entries[i] == entry {
			dup_next = true
			break
		}
	}
	if !dup_next && ctx.next_blacklist_count < len(ctx.next_blacklist_entries) {
		ctx.next_blacklist_entries[ctx.next_blacklist_count] = entry
		ctx.next_blacklist_count += 1
	}
}

point_in_blacklist :: proc(ctx: ^Context, p: [2]f32, depth: int = 0) -> bool {
	for i := 0; i < ctx.blacklist_count; i += 1 {
		e := ctx.blacklist_entries[i]
		if depth < e.min_depth && rect_contains(e.rect, p) {
			return true
		}
	}
	if ctx.blacklist_count == 0 && ctx.has_blacklist && depth < 1 && rect_contains(ctx.blacklist_rect, p) {
		return true
	}
	return false
}

register_wheel_capture_rect :: proc(ctx: ^Context, r: Rect) {
	if rect_width(r) <= 1 || rect_height(r) <= 1 { return }
	entry := Wheel_Capture_Entry{rect = r, depth = overlay_depth(ctx)}
	dup_cur := false
	for i := 0; i < ctx.wheel_capture_count; i += 1 {
		if ctx.wheel_capture_rects[i] == entry {
			dup_cur = true
			break
		}
	}
	if !dup_cur && ctx.wheel_capture_count < len(ctx.wheel_capture_rects) {
		ctx.wheel_capture_rects[ctx.wheel_capture_count] = entry
		ctx.wheel_capture_count += 1
	}

	dup_next := false
	for i := 0; i < ctx.next_wheel_capture_count; i += 1 {
		if ctx.next_wheel_capture_rects[i] == entry {
			dup_next = true
			break
		}
	}
	if !dup_next && ctx.next_wheel_capture_count < len(ctx.next_wheel_capture_rects) {
		ctx.next_wheel_capture_rects[ctx.next_wheel_capture_count] = entry
		ctx.next_wheel_capture_count += 1
	}
}

point_in_wheel_capture :: proc(ctx: ^Context, p: [2]f32, depth: int = -1) -> bool {
	eff_depth := depth >= 0 ? depth : overlay_depth(ctx)
	for i := 0; i < ctx.wheel_capture_count; i += 1 {
		e := ctx.wheel_capture_rects[i]
		if e.depth >= eff_depth && rect_contains(e.rect, p) {
			return true
		}
	}
	return false
}

title_bar_drag_rect :: proc(ctx: ^Context) -> Rect {
	if ctx == nil { return {} }
	return ctx.title_bar_drag_rect
}

push_nav :: proc(ctx: ^Context, kind: Nav_Kind, key: Key) {
	for i := 0; i < ctx.nav_top; i += 1 {
		if ctx.nav_stack[i].kind == kind && ctx.nav_stack[i].key == key {
			return
		}
	}
	if ctx.nav_top < NAV_STACK_CAP {
		ctx.nav_stack[ctx.nav_top] = {kind = kind, key = key}
		ctx.nav_top += 1
	}
}

top_nav :: proc(ctx: ^Context) -> Nav_Scope {
	if ctx.nav_top <= 0 { return {kind = .Main} }
	return ctx.nav_stack[ctx.nav_top - 1]
}

pop_nav :: proc(ctx: ^Context) -> Nav_Scope {
	if ctx.nav_top > 1 {
		ctx.nav_top -= 1
		return ctx.nav_stack[ctx.nav_top]
	}
	return {kind = .Main}
}

register_focusable :: proc(ctx: ^Context, key: Key) {
	if key == 0 || is_disabled(ctx) { return }
	if ctx.focus_count < FOCUS_ORDER_CAP {
		ctx.focus_order[ctx.focus_count] = key
		ctx.focus_count += 1
	}
}

@(private)
handle_tab_navigation :: proc(ctx: ^Context) {
	if ctx.focus_count == 0 { return }
	for i := 0; i < ctx.input.key_event_count; i += 1 {
		ev := ctx.input.key_events[i]
		if ev.key == sdl3.K_TAB {
			shift := (.LSHIFT in ev.mod) || (.RSHIFT in ev.mod)
			cur := -1
			for j := 0; j < ctx.focus_count; j += 1 {
				if ctx.focus_order[j] == ctx.focused_key {
					cur = j
					break
				}
			}
			if cur < 0 {
				ctx.focused_key = shift ? ctx.focus_order[ctx.focus_count - 1] : ctx.focus_order[0]
			} else if shift {
				ctx.focused_key = ctx.focus_order[(cur - 1 + ctx.focus_count) % ctx.focus_count]
			} else {
				ctx.focused_key = ctx.focus_order[(cur + 1) % ctx.focus_count]
			}
			ctx.text_edit_key = 0
			ctx.is_animating = true
		}
	}
}

anim_towards :: proc(ctx: ^Context, cur: ^f32, target: f32, speed: f32, eps: f32 = 0.004) {
	if ctx.in_live_resize {
		cur^ = target
		return
	}
	diff := target - cur^
	if math.abs(diff) <= eps {
		cur^ = target
		return
	}
	rate := 1.0 - math.exp(-speed * ctx.dt)
	cur^ += diff * rate
	if math.abs(target - cur^) <= eps {
		cur^ = target
	} else {
		ctx.is_animating = true
	}
}

step_scroll_value :: proc(ctx: ^Context, cur: ^f32, target: f32, smooth: bool, rate: f32, eps: f32 = 0.5) {
	if smooth {
		anim_towards(ctx, cur, target, clamp(rate, 2.0, 60.0), eps)
	} else {
		cur^ = target
	}
}

signal_from_key :: proc(ctx: ^Context, key: Key, focusable: bool = true, is_toggle: bool = false, toggle_val: bool = false, clickable: bool = true) -> Signal {
	sig := Signal{key = key}
	if key == 0 { return sig }

	b := get_box(ctx, key, true)
	if b == nil { return sig }
	sig.rect = b.rect

	disabled := is_disabled(ctx)
	cur_depth := overlay_depth(ctx)
	if focusable && !disabled {
		register_focusable(ctx, key)
	}

	hit_rect := b.clipped_rect
	mouse_over := rect_width(hit_rect) > 0 && rect_height(hit_rect) > 0 && rect_contains(hit_rect, ctx.input.pointer_pos)
	if mouse_over && point_in_blacklist(ctx, ctx.input.pointer_pos, cur_depth) {
		mouse_over = false
	}

	if mouse_over {
		sig.flags += {.Mouse_Over}
	}

	can_hover := clickable && mouse_over && !disabled && (ctx.active_key == 0 || ctx.active_key == key)
	if can_hover {
		ctx.next_hot_key = key
		sig.flags += {.Hovering}
		ctx.want_hand = true
	}

	if !disabled && clickable {
		has_hit := rect_width(hit_rect) > 0 && rect_height(hit_rect) > 0
		press_pos := input_press_pos(ctx, 0)
		release_pos := input_release_pos(ctx, 0)
		rpress_pos := input_press_pos(ctx, 2)
		rrelease_pos := input_release_pos(ctx, 2)
		press_over := has_hit && rect_contains(hit_rect, press_pos) && !point_in_blacklist(ctx, press_pos, cur_depth)
		release_over := has_hit && rect_contains(hit_rect, release_pos) && !point_in_blacklist(ctx, release_pos, cur_depth)
		rpress_over := has_hit && rect_contains(hit_rect, rpress_pos) && !point_in_blacklist(ctx, rpress_pos, cur_depth)
		rrelease_over := has_hit && rect_contains(hit_rect, rrelease_pos) && !point_in_blacklist(ctx, rrelease_pos, cur_depth)

		if ctx.input.mouse_pressed[0] && (ctx.active_key == 0 || ctx.active_key == key) && press_over {
			ctx.press_claimed_this_frame = true
			ctx.active_key = key
			ctx.active_button = 0
			ctx.drag_start_mouse = press_pos
			sig.flags += {.Left_Pressed}
			if focusable {
				ctx.focused_key = key
				if ctx.text_edit_key != key {
					ctx.text_edit_key = 0
				}
			}

			is_double := ctx.press_history[0].key == key &&
				(ctx.now_s - ctx.press_history[0].time_s) < 0.40 &&
				math.abs(press_pos.x - ctx.press_history[0].pos.x) < 10 &&
				math.abs(press_pos.y - ctx.press_history[0].pos.y) < 10
			is_triple := is_double && ctx.press_history[1].key == key &&
				(ctx.now_s - ctx.press_history[1].time_s) < 0.75

			ctx.press_history[2] = ctx.press_history[1]
			ctx.press_history[1] = ctx.press_history[0]
			ctx.press_history[0] = Press_History_Entry{key = key, time_s = ctx.now_s, pos = press_pos}

			if is_triple {
				ctx.drag_click_count = 3
				sig.flags += {.Left_Triple_Clicked}
			} else if is_double {
				ctx.drag_click_count = 2
				sig.flags += {.Left_Double_Clicked}
			} else {
				ctx.drag_click_count = 1
			}
		}

		if ctx.active_key == key && ctx.active_button == 0 {
			if ctx.input.mouse_down[0] {
				sig.flags += {.Left_Dragging}
			}
			if ctx.input.mouse_released[0] {
				sig.flags += {.Left_Released}
				if release_over || mouse_over {
					sig.flags += {.Left_Clicked}
				}
				ctx.active_key = 0
				ctx.active_button = -1
				ctx.drag_click_count = 0
			}
		}

		if ctx.input.mouse_pressed[2] && (ctx.active_key == 0 || ctx.active_key == key) && rpress_over {
			ctx.press_claimed_this_frame = true
			ctx.active_key = key
			ctx.active_button = 2
			sig.flags += {.Right_Pressed}
		}
		if ctx.active_key == key && ctx.active_button == 2 && ctx.input.mouse_released[2] {
			sig.flags += {.Right_Released}
			if rrelease_over || mouse_over {
				sig.flags += {.Right_Clicked}
			}
			ctx.active_key = 0
			ctx.active_button = -1
		}

		if ctx.focused_key == key && ctx.text_edit_key != key {
			for i := 0; i < ctx.input.key_event_count; i += 1 {
				ev := ctx.input.key_events[i]
				if !ev.repeat && (ev.key == sdl3.K_RETURN || ev.key == sdl3.K_KP_ENTER || ev.key == sdl3.K_SPACE) {
					sig.flags += {.Keyboard_Pressed}
				}
			}
		}
	}

	if (ctx.input.scroll_delta.x != 0 || ctx.input.scroll_delta.y != 0) && mouse_over {
		sig.scroll_delta = ctx.input.scroll_delta
	}

	is_hot := clickable && !disabled && (ctx.next_hot_key == key || ctx.hot_key == key) && mouse_over
	is_active := clickable && !disabled && ctx.active_key == key
	is_focused := !disabled && ctx.focused_key == key

	if is_active {
		b.active_t = 1.0
	} else {
		anim_towards(ctx, &b.active_t, 0.0, 18.0)
	}
	anim_towards(ctx, &b.hot_t, is_hot ? 1.0 : 0.0, 18.0)
	anim_towards(ctx, &b.focus_t, is_focused ? 1.0 : 0.0, 20.0)
	if is_toggle {
		if !b.anim_init {
			b.toggle_t = toggle_val ? 1.0 : 0.0
			b.anim_init = true
		} else {
			anim_towards(ctx, &b.toggle_t, toggle_val ? 1.0 : 0.0, 16.0)
		}
	}

	return sig
}

end_frame_and_render :: proc(ctx: ^Context, vsync: bool = true) {
	freq := f64(sdl3.GetPerformanceFrequency())
	t_layout_start := sdl3.GetPerformanceCounter()
	cmds := clay.EndLayout(ctx.dt)
	t_layout_end := sdl3.GetPerformanceCounter()
	ctx.last_cmd_count = int(cmds.length)

	if ctx.font != nil && ctx.font.dirty && ctx.backend != nil && ctx.backend.update_texture_region != nil {
		dw := ctx.font.dirty_x1 - ctx.font.dirty_x0
		dh := ctx.font.dirty_y1 - ctx.font.dirty_y0
		if dw > 0 && dh > 0 {
			ctx.backend->update_texture_region(TEXTURE_ATLAS, ctx.font.dirty_x0, ctx.font.dirty_y0, dw, dh, ctx.font.pixels, ATLAS_SIZE)
		}
		font_atlas_clear_dirty(ctx.font)
	}

	if ctx.backend != nil {
		ctx.backend->begin_frame(srgb_to_linear(ctx.base_palette.bg_0))
		t_begin_end := sdl3.GetPerformanceCounter()
		render_clay_commands(ctx, &cmds, ctx.backend)
		if ctx.agent.enabled || ctx.agent_parent != nil {
			agent_ipc_capture_nodes(ctx)
			agent_ipc_before_present(ctx)
		}
		t_render_end := sdl3.GetPerformanceCounter()
		ctx.backend->end_frame(vsync)
		t_present_end := sdl3.GetPerformanceCounter()
		if freq > 0 && ctx.frame_start_ticks > 0 {
			ctx.last_build_ms = f32(f64(t_layout_start - ctx.frame_start_ticks) * 1000.0 / freq)
			ctx.last_layout_ms = f32(f64(t_layout_end - t_layout_start) * 1000.0 / freq)
			ctx.last_render_ms = f32(f64(t_render_end - t_begin_end) * 1000.0 / freq)
			ctx.last_cpu_ms = ctx.last_build_ms + ctx.last_layout_ms + ctx.last_render_ms
			ctx.last_present_ms = f32(f64((t_begin_end - t_layout_end) + (t_present_end - t_render_end)) * 1000.0 / freq)
		}
	}

	ctx.hot_key = ctx.next_hot_key
	ctx.has_blacklist = ctx.next_has_blacklist
	ctx.blacklist_rect = ctx.next_blacklist_rect
	ctx.blacklist_count = ctx.next_blacklist_count
	for i := 0; i < ctx.next_blacklist_count; i += 1 {
		ctx.blacklist_entries[i] = ctx.next_blacklist_entries[i]
	}
	ctx.wheel_capture_count = ctx.next_wheel_capture_count
	for i := 0; i < ctx.next_wheel_capture_count; i += 1 {
		ctx.wheel_capture_rects[i] = ctx.next_wheel_capture_rects[i]
	}
	if (ctx.input.mouse_pressed[0] || ctx.input.mouse_pressed[2]) && !ctx.press_claimed_this_frame {
		if ctx.focused_key != 0 || ctx.text_edit_key != 0 {
			ctx.focused_key = 0
			ctx.text_edit_key = 0
			ctx.is_animating = true
		}
	}
	handle_tab_navigation(ctx)

	if ctx.detached.active && !ctx.detached.used_this_frame {
		detached_popup_close(ctx)
	}
	if !ctx.color_picker_any_open && ctx.color_eyedropper_owner != 0 {
		eyedropper_stop()
		ctx.color_eyedropper_owner = 0
	}

	ctx.input.mouse_pressed = {}
	ctx.input.mouse_released = {}
	ctx.input.has_mouse_press_pos = {}
	ctx.input.has_mouse_release_pos = {}
	ctx.input.scroll_delta = {}
	ctx.input.key_event_count = 0
	ctx.input.text_len = 0
	ctx.input.drop_file_len = 0

	count := 0
	evicted := false
	for &b in ctx.boxes {
		if b.occupied {
			if b.last_touched_frame < ctx.frame_index {
				b = {}
				evicted = true
			} else {
				if b.rect_updated_frame < ctx.frame_index {
					ed := clay.GetElementData(clay_id(b.key))
					if ed.found {
						b.rect = Rect{
							x0 = ed.boundingBox.x,
							y0 = ed.boundingBox.y,
							x1 = ed.boundingBox.x + ed.boundingBox.width,
							y1 = ed.boundingBox.y + ed.boundingBox.height,
						}
						b.clipped_rect = b.rect
						b.rect_updated_frame = ctx.frame_index
					}
				}
				count += 1
			}
		}
	}
	// Re-pack surviving boxes when any entry is evicted so linear-probing chains never break.
	if evicted && count > 0 {
		mask := u64(BOX_CACHE_CAP - 1)
		tmp := make([]Box_State, count, context.temp_allocator)
		n := 0
		for &b in ctx.boxes {
			if b.occupied {
				tmp[n] = b
				n += 1
				b = {}
			}
		}
		for i := 0; i < n; i += 1 {
			slot := tmp[i].key & mask
			for probe := u64(0); probe < BOX_CACHE_CAP; probe += 1 {
				idx := int((slot + probe) & mask)
				if !ctx.boxes[idx].occupied {
					ctx.boxes[idx] = tmp[i]
					break
				}
			}
		}
	}
	ctx.cached_box_count = count
	free_all(context.temp_allocator)
}

@(private)
flush_instances :: proc(ctx: ^Context, renderer: ^Renderer_Backend) {
	if ctx.inst_count <= 0 { return }
	ctx.last_draw_calls += 1
	ctx.last_inst_count += ctx.inst_count
	scissor := ctx.scissor_top > 0 ? ctx.scissor_stack[ctx.scissor_top - 1] : Scissor_Rect{0, 0, i32(ctx.window_w), i32(ctx.window_h)}
	renderer->draw_instances(ctx.inst_buf[:ctx.inst_count], scissor, ctx.current_tex)
	ctx.inst_count = 0
}

push_inst :: proc(ctx: ^Context, renderer: ^Renderer_Backend, inst: Rect2D_Inst, tex: Texture_Handle = TEXTURE_ATLAS) {
	if tex != ctx.current_tex && ctx.inst_count > 0 {
		flush_instances(ctx, renderer)
	}
	ctx.current_tex = tex
	if ctx.inst_count >= len(ctx.inst_buf) {
		flush_instances(ctx, renderer)
	}
	ctx.inst_buf[ctx.inst_count] = inst
	ctx.inst_count += 1
}

emit_solid_rect :: proc(
	ctx: ^Context,
	renderer: ^Renderer_Backend,
	r: Rect,
	c00, c01, c10, c11: [4]f32,
	radii: [4]f32 = {},
	border_thick: f32 = 0,
	softness: f32 = 0.5,
) {
	tex := ctx.current_tex != TEXTURE_INVALID ? ctx.current_tex : TEXTURE_ATLAS
	dst := [4]f32{r.x0, r.y0, r.x1, r.y1}
	push_inst(ctx, renderer, Rect2D_Inst{
		dst          = dst,
		colors       = {srgb_to_linear(c00), srgb_to_linear(c01), srgb_to_linear(c10), srgb_to_linear(c11)},
		corner_radii = radii,
		style_params = {border_thick, softness, 1.0, 0.0},
	}, tex)
}

emit_text :: proc(
	ctx: ^Context,
	renderer: ^Renderer_Backend,
	text: string,
	x, y: f32,
	size_px: u16,
	color: [4]f32,
	letter_spacing: u16 = 0,
	font_id: u16 = FONT_ID_TEXT,
) {
	if ctx.font == nil || len(text) == 0 || color.a <= 0.001 { return }
	m := font_metrics_for_size(ctx.font, size_px, font_id)
	lin := srgb_to_linear(color)
	pen_x := x
	baseline_y := y + m.ascent

	prev_r: rune = 0
	has_prev := false
	offset := 0
	for offset < len(text) {
		r, w := utf8.decode_rune_in_string(text[offset:])
		if w <= 0 { break }
		offset += w
		if has_prev {
			kern := f32(font_kern_raw(ctx.font, prev_r, r, font_id)) * m.scale
			pen_x += kern + f32(letter_spacing)
		}
		g := font_atlas_get_glyph(ctx.font, r, m.size_px, font_id)
		if g.w > 0 && g.h > 0 {
			gx0 := math.round(pen_x + g.off_x)
			gy0 := math.round(baseline_y + g.off_y)
			push_inst(ctx, renderer, Rect2D_Inst{
				dst          = {gx0, gy0, gx0 + g.w, gy0 + g.h},
				src          = {g.src_x0, g.src_y0, g.src_x1, g.src_y1},
				colors       = {lin, lin, lin, lin},
				style_params = {0, 0.5, 0.0, 0.0},
			}, TEXTURE_ATLAS)
		}
		pen_x += g.advance_x
		prev_r = r
		has_prev = true
	}
}

@(private)
update_box_rect_from_cmd :: proc(ctx: ^Context, cmd_id: u32, bb: clay.BoundingBox) {
	if cmd_id == 0 { return }
	b := find_box_by_u32_id(ctx, cmd_id)
	if b == nil { return }
	r := Rect{bb.x, bb.y, bb.x + bb.width, bb.y + bb.height}
	sc := ctx.scissor_top > 0 ? ctx.scissor_stack[ctx.scissor_top - 1] : Scissor_Rect{0, 0, i32(ctx.window_w), i32(ctx.window_h)}
	sc_r := Rect{f32(sc.x0), f32(sc.y0), f32(sc.x1), f32(sc.y1)}
	b.rect = r
	b.clipped_rect = rect_intersect(r, sc_r)
	b.rect_updated_frame = ctx.frame_index
}

@(private)
snap_rect :: proc(r: Rect) -> Rect {
	w := r.x1 - r.x0
	h := r.y1 - r.y0
	x0 := math.round(r.x0)
	y0 := math.round(r.y0)
	x1 := w > 0 ? x0 + max(math.round(w), 1.0) : x0
	y1 := h > 0 ? y0 + max(math.round(h), 1.0) : y0
	return {x0, y0, x1, y1}
}

render_clay_commands :: proc(ctx: ^Context, cmds: ^clay.ClayArray(clay.RenderCommand), renderer: ^Renderer_Backend) {
	ctx.inst_count = 0
	ctx.current_tex = TEXTURE_ATLAS
	ctx.scissor_top = 1
	ctx.scissor_stack[0] = Scissor_Rect{0, 0, i32(ctx.window_w), i32(ctx.window_h)}

	insp_pt := ctx.input.pointer_pos
	insp_active := ctx.inspect_mode &&
		insp_pt.x >= 0 && insp_pt.y >= 0 && insp_pt.x <= ctx.window_w && insp_pt.y <= ctx.window_h &&
		!(rect_width(ctx.inspect_ignore_rect) > 1 && rect_contains(ctx.inspect_ignore_rect, insp_pt))

	for i: i32 = 0; i < cmds.length; i += 1 {
		cmd := clay.RenderCommandArray_Get(cmds, i)
		bb := cmd.boundingBox
		r := Rect{bb.x, bb.y, bb.x + bb.width, bb.y + bb.height}
		if cmd.commandType != .ScissorEnd && cmd.commandType != .None {
			update_box_rect_from_cmd(ctx, cmd.id, bb)
		}

		#partial switch cmd.commandType {
		case .None:
			continue

		case .ScissorStart:
			flush_instances(ctx, renderer)
			parent := ctx.scissor_stack[max(ctx.scissor_top - 1, 0)]
			next := Scissor_Rect{
				x0 = max(parent.x0, i32(math.floor(r.x0))),
				y0 = max(parent.y0, i32(math.floor(r.y0))),
				x1 = min(parent.x1, i32(math.ceil(r.x1))),
				y1 = min(parent.y1, i32(math.ceil(r.y1))),
			}
			if ctx.scissor_top < len(ctx.scissor_stack) {
				ctx.scissor_stack[ctx.scissor_top] = next
				ctx.scissor_top += 1
			}
			continue

		case .ScissorEnd:
			flush_instances(ctx, renderer)
			if ctx.scissor_top > 1 {
				ctx.scissor_top -= 1
			}
			continue
		}

		cur_sc := ctx.scissor_stack[max(ctx.scissor_top - 1, 0)]
		sc_r := Rect{f32(cur_sc.x0), f32(cur_sc.y0), f32(cur_sc.x1), f32(cur_sc.y1)}
		if sc_r.x1 <= sc_r.x0 || sc_r.y1 <= sc_r.y0 {
			continue
		}

		#partial switch cmd.commandType {

		case .Rectangle:
			r = snap_rect(r)
			rd := cmd.renderData.rectangle
			radii := [4]f32{rd.cornerRadius.topLeft, rd.cornerRadius.topRight, rd.cornerRadius.bottomLeft, rd.cornerRadius.bottomRight}
			extra := (^Draw_Extra)(cmd.userData)

			cull_pad: f32 = 2.0
			if extra != nil && extra.kind == .Rect_Decor {
				if extra.has_shadow { cull_pad = max(cull_pad, extra.shadow_soft + math.abs(extra.shadow_off_y) + 2.0) }
				if extra.has_focus  { cull_pad = max(cull_pad, extra.focus_thick + 2.0) }
			}
			if r.x1 + cull_pad < sc_r.x0 || r.x0 - cull_pad > sc_r.x1 || r.y1 + cull_pad < sc_r.y0 || r.y0 - cull_pad > sc_r.y1 {
				continue
			}

			if extra != nil && extra.kind == .Rect_Decor {
				if extra.has_shadow && extra.shadow_color.a > 0.001 {
					pad := extra.shadow_soft
					sr := Rect{r.x0 - pad, r.y0 - pad + extra.shadow_off_y, r.x1 + pad, r.y1 + pad + extra.shadow_off_y}
					s_radii := [4]f32{radii[0] + pad * 0.5, radii[1] + pad * 0.5, radii[2] + pad * 0.5, radii[3] + pad * 0.5}
					emit_solid_rect(ctx, renderer, sr, extra.shadow_color, extra.shadow_color, extra.shadow_color, extra.shadow_color, s_radii, 0, extra.shadow_soft)
				}
				fill_c := rd.backgroundColor
				if extra.has_gradient {
					fill_c = extra.top_color
					emit_solid_rect(ctx, renderer, r, extra.top_color, extra.bot_color, extra.top_color, extra.bot_color, radii)
				} else if rd.backgroundColor.a > 0.001 {
					c := rd.backgroundColor
					emit_solid_rect(ctx, renderer, r, c, c, c, c, radii)
				}
				if insp_active && fill_c.a > 0.05 {
					clipped := Rect{max(r.x0, sc_r.x0), max(r.y0, sc_r.y0), min(r.x1, sc_r.x1), min(r.y1, sc_r.y1)}
					if rect_contains(clipped, insp_pt) {
						ctx.inspect_next.valid = true
						ctx.inspect_next.rect = clipped
						ctx.inspect_next.has_bg = true
						ctx.inspect_next.bg_color = fill_c
						ctx.inspect_next.bg_hex = srgb_to_hex(fill_c)
						ctx.inspect_next.has_border = false
						ctx.inspect_next.has_text = false
					}
				}
				if extra.has_pill && extra.pill_w > 2 {
					px := r.x0 + extra.pill_x
					pr: Rect
					if extra.pill_underline {
						uh := max(math.round(2 * metrics(ctx).scale), 2.0)
						pr = Rect{px, r.y1 - uh, px + extra.pill_w, r.y1}
						emit_solid_rect(ctx, renderer, pr, extra.pill_color, extra.pill_color, extra.pill_color, extra.pill_color, extra.pill_radii)
					} else {
						if extra.pill_h > 2 {
							py := r.y0 + extra.pill_y
							pr = Rect{px, py, px + extra.pill_w, py + extra.pill_h}
						} else {
							pill_pad := math.round(3 * metrics(ctx).scale)
							pr = Rect{px, r.y0 + pill_pad, px + extra.pill_w, r.y1 - pill_pad}
						}
						emit_solid_rect(ctx, renderer, pr, extra.pill_color, extra.pill_color, extra.pill_color, extra.pill_color, extra.pill_radii)
						if extra.pill_border.a > 0.001 {
							emit_solid_rect(ctx, renderer, pr, extra.pill_border, extra.pill_border, extra.pill_border, extra.pill_border, extra.pill_radii, 1.0)
						}
					}
					if insp_active && extra.pill_color.a > 0.05 && rect_contains(pr, insp_pt) {
						ctx.inspect_next.valid = true
						ctx.inspect_next.rect = pr
						ctx.inspect_next.has_bg = true
						ctx.inspect_next.bg_color = extra.pill_color
						ctx.inspect_next.bg_hex = srgb_to_hex(extra.pill_color)
					}
				}
				if extra.has_hold_fill && extra.t0 > 0.001 && extra.color_a.a > 0.001 {
					fill_w := rect_width(r) * clamp(extra.t0, 0, 1)
					if fill_w >= 1.0 {
						flush_instances(ctx, renderer)
						parent := ctx.scissor_stack[max(ctx.scissor_top - 1, 0)]
						clip := Scissor_Rect{
							x0 = max(parent.x0, i32(math.floor(r.x0))),
							y0 = max(parent.y0, i32(math.floor(r.y0))),
							x1 = min(parent.x1, i32(math.ceil(r.x0 + fill_w))),
							y1 = min(parent.y1, i32(math.ceil(r.y1))),
						}
						if ctx.scissor_top < len(ctx.scissor_stack) {
							ctx.scissor_stack[ctx.scissor_top] = clip
							ctx.scissor_top += 1
							emit_solid_rect(ctx, renderer, r, extra.color_a, extra.color_a, extra.color_a, extra.color_a, radii)
							flush_instances(ctx, renderer)
							ctx.scissor_top -= 1
						}
					}
				}
				if extra.has_focus && extra.focus_color.a > 0.001 && extra.focus_thick > 0 {
					pad := extra.focus_thick
					fr := Rect{r.x0 - pad, r.y0 - pad, r.x1 + pad, r.y1 + pad}
					f_radii := [4]f32{radii[0] + pad, radii[1] + pad, radii[2] + pad, radii[3] + pad}
					emit_solid_rect(ctx, renderer, fr, extra.focus_color, extra.focus_color, extra.focus_color, extra.focus_color, f_radii, pad)
				}
			} else if rd.backgroundColor.a > 0.001 {
				c := rd.backgroundColor
				emit_solid_rect(ctx, renderer, r, c, c, c, c, radii)
				if insp_active && c.a > 0.05 {
					clipped := Rect{max(r.x0, sc_r.x0), max(r.y0, sc_r.y0), min(r.x1, sc_r.x1), min(r.y1, sc_r.y1)}
					if rect_contains(clipped, insp_pt) {
						ctx.inspect_next.valid = true
						ctx.inspect_next.rect = clipped
						ctx.inspect_next.has_bg = true
						ctx.inspect_next.bg_color = c
						ctx.inspect_next.bg_hex = srgb_to_hex(c)
						ctx.inspect_next.has_border = false
						ctx.inspect_next.has_text = false
					}
				}
			}

		case .Border:
			r = snap_rect(r)
			if r.x1 + 2.0 < sc_r.x0 || r.x0 - 2.0 > sc_r.x1 || r.y1 + 2.0 < sc_r.y0 || r.y0 - 2.0 > sc_r.y1 {
				continue
			}
			bd := cmd.renderData.border
			radii := [4]f32{bd.cornerRadius.topLeft, bd.cornerRadius.topRight, bd.cornerRadius.bottomLeft, bd.cornerRadius.bottomRight}
			c := bd.color
			if c.a > 0.001 {
				if insp_active && c.a > 0.05 {
					clipped := Rect{max(r.x0, sc_r.x0), max(r.y0, sc_r.y0), min(r.x1, sc_r.x1), min(r.y1, sc_r.y1)}
					if rect_contains(clipped, insp_pt) {
						ctx.inspect_next.valid = true
						ctx.inspect_next.has_border = true
						ctx.inspect_next.border_color = c
						ctx.inspect_next.border_hex = srgb_to_hex(c)
					}
				}
				if bd.width.left == bd.width.right && bd.width.top == bd.width.bottom && bd.width.left == bd.width.top && bd.width.left > 0 {
					emit_solid_rect(ctx, renderer, r, c, c, c, c, radii, f32(bd.width.left))
				} else {
					if bd.width.top > 0 {
						emit_solid_rect(ctx, renderer, {r.x0, r.y0, r.x1, r.y0 + f32(bd.width.top)}, c, c, c, c)
					}
					if bd.width.bottom > 0 {
						emit_solid_rect(ctx, renderer, {r.x0, r.y1 - f32(bd.width.bottom), r.x1, r.y1}, c, c, c, c)
					}
					if bd.width.left > 0 {
						emit_solid_rect(ctx, renderer, {r.x0, r.y0, r.x0 + f32(bd.width.left), r.y1}, c, c, c, c)
					}
					if bd.width.right > 0 {
						emit_solid_rect(ctx, renderer, {r.x1 - f32(bd.width.right), r.y0, r.x1, r.y1}, c, c, c, c)
					}
				}
			}

		case .Text:
			if r.x1 < sc_r.x0 || r.x0 > sc_r.x1 || r.y1 < sc_r.y0 || r.y0 > sc_r.y1 {
				continue
			}
			td := cmd.renderData.text
			if td.stringContents.length > 0 && td.stringContents.chars != nil {
				str := string(([^]u8)(td.stringContents.chars)[:td.stringContents.length])
				emit_text(ctx, renderer, str, r.x0, r.y0, td.fontSize, td.textColor, td.letterSpacing, td.fontId)
				if ctx.agent.enabled || ctx.agent_parent != nil {
					agent_ipc_record_text(ctx, r, str)
				}
				if insp_active && td.textColor.a > 0.05 {
					clipped := Rect{max(r.x0, sc_r.x0), max(r.y0, sc_r.y0), min(r.x1, sc_r.x1), min(r.y1, sc_r.y1)}
					if rect_contains(clipped, insp_pt) {
						ctx.inspect_next.valid = true
						ctx.inspect_next.has_text = true
						ctx.inspect_next.text_color = td.textColor
						ctx.inspect_next.text_hex = srgb_to_hex(td.textColor)
					}
				}
			}

		case .Custom:
			r = snap_rect(r)
			if r.x1 + 4.0 < sc_r.x0 || r.x0 - 4.0 > sc_r.x1 || r.y1 + 4.0 < sc_r.y0 || r.y0 - 4.0 > sc_r.y1 {
				continue
			}
			extra := (^Draw_Extra)(cmd.renderData.custom.customData)
			if extra != nil {
				render_custom_extra(ctx, renderer, r, extra)
				if insp_active && (extra.kind == .Slider_Body || extra.kind == .Progress_Fill || extra.kind == .Toggle_Knob || extra.kind == .Scrollbar_Body) && extra.color_a.a > 0.05 {
					clipped := Rect{max(r.x0, sc_r.x0), max(r.y0, sc_r.y0), min(r.x1, sc_r.x1), min(r.y1, sc_r.y1)}
					if rect_contains(clipped, insp_pt) {
						ctx.inspect_next.valid = true
						ctx.inspect_next.has_bg = true
						ctx.inspect_next.bg_color = extra.color_a
						ctx.inspect_next.bg_hex = srgb_to_hex(extra.color_a)
					}
				}
			}

		case .Image, .OverlayColorStart, .OverlayColorEnd:
		}
	}

	if insp_active && ctx.inspect_next.valid {
		prev := ctx.inspect_info
		next := ctx.inspect_next
		changed := !prev.valid ||
			prev.bg_hex != next.bg_hex || prev.has_bg != next.has_bg ||
			prev.border_hex != next.border_hex || prev.has_border != next.has_border ||
			prev.text_hex != next.text_hex || prev.has_text != next.has_text ||
			prev.label_len != next.label_len ||
			(prev.label_len > 0 && string(prev.label_buf[:prev.label_len]) != string(next.label_buf[:next.label_len]))
		ctx.inspect_info = next
		if changed {
			ctx.is_animating = true
		}
	}

	flush_instances(ctx, renderer)
}

@(private)
render_custom_extra :: proc(ctx: ^Context, renderer: ^Renderer_Backend, r: Rect, e: ^Draw_Extra) {
	switch e.kind {
	case .Rect_Decor:

	case .Checkbox_Mark:
		if e.t0 > 0.05 {
			c := color_alpha(e.color_a, e.t0)
			if ctx.font != nil && font_atlas_has_glyph(ctx.font, ICON_CHECK, FONT_ID_ICON) {
				sz := u16(max(math.round(rect_height(r) * 0.72), 10))
				s := frame_rune(ctx, ICON_CHECK)
				dims := font_atlas_measure_string(ctx.font, s, sz, 0, FONT_ID_ICON)
				ix := r.x0 + (rect_width(r) - dims.x) * 0.5
				iy := r.y0 + (rect_height(r) - dims.y) * 0.5
				emit_text(ctx, renderer, s, ix, iy, sz, c, 0, FONT_ID_ICON)
			} else {
				cx := 0.5 * (r.x0 + r.x1)
				cy := 0.5 * (r.y0 + r.y1)
				s := max(metrics(ctx).scale, 0.75)
				push_inst(ctx, renderer, Rect2D_Inst{
					dst          = {cx - 4.8 * s, cy - 1.2 * s, cx - 1.0 * s, cy + 0.8 * s},
					colors       = {srgb_to_linear(c), srgb_to_linear(c), srgb_to_linear(c), srgb_to_linear(c)},
					style_params = {0, 0.5, 1.0, 3.2 * s},
				})
				push_inst(ctx, renderer, Rect2D_Inst{
					dst          = {cx - 1.4 * s, cy + 1.4 * s, cx + 4.8 * s, cy + 3.4 * s},
					colors       = {srgb_to_linear(c), srgb_to_linear(c), srgb_to_linear(c), srgb_to_linear(c)},
					style_params = {0, 0.5, 1.0, -5.8 * s},
				})
			}
		}

	case .Radio_Dot:
		if e.t0 > 0.05 {
			c := color_alpha(e.color_a, e.t0)
			cx := 0.5 * (r.x0 + r.x1)
			cy := 0.5 * (r.y0 + r.y1)
			rad := (rect_width(r) * 0.24) * e.t0
			dot_rad := ctx.shape == .Square ? f32(0) : rad
			emit_solid_rect(ctx, renderer, {cx - rad, cy - rad, cx + rad, cy + rad}, c, c, c, c, {dot_rad, dot_rad, dot_rad, dot_rad})
		}

	case .Toggle_Knob:
		s := max(metrics(ctx).scale, 0.75)
		pad := math.round(3.0 * s)
		h := rect_height(r)
		w := rect_width(r)
		knob_d := max(h - pad * 2, 6)
		stretch := e.t2 * 3.0 * s
		travel := max(w - pad * 2 - knob_d - stretch, 0)
		kx0 := r.x0 + pad + travel * e.t0
		ky0 := r.y0 + pad
		kx1 := kx0 + knob_d + stretch
		ky1 := ky0 + knob_d
		rad := ctx.shape == .Square ? f32(0) : knob_d * 0.5
		emit_solid_rect(ctx, renderer, {kx0, ky0, kx1, ky1}, e.color_a, e.color_a, e.color_a, e.color_a, {rad, rad, rad, rad}, 0, 0.75)

	case .Slider_Body:
		p := palette(ctx)
		s := max(metrics(ctx).scale, 0.75)
		sq := ctx.shape == .Square
		cy := 0.5 * (r.y0 + r.y1)
		track_h := math.round(5.0 * s)
		tr_y0 := sq ? math.round(cy - track_h * 0.5) : (cy - track_h * 0.5)
		tr := Rect{r.x0, tr_y0, r.x1, tr_y0 + track_h}
		tr_rad := sq ? [4]f32{0, 0, 0, 0} : [4]f32{track_h * 0.5, track_h * 0.5, track_h * 0.5, track_h * 0.5}
		emit_solid_rect(ctx, renderer, tr, e.color_a, e.color_a, e.color_a, e.color_a, tr_rad)

		frac := clamp(e.t0, 0, 1)
		fill_x := tr.x0 + rect_width(tr) * frac
		fill_x_draw := sq ? math.round(fill_x) : fill_x
		if fill_x_draw > tr.x0 + 1 {
			fr := Rect{tr.x0, tr.y0, fill_x_draw, tr.y1}
			emit_solid_rect(ctx, renderer, fr, e.color_b, e.color_b, e.color_b, e.color_b, tr_rad)
		}

		thumb_r := (7.5 + e.t1 * 1.5 + e.t2 * 1.5) * s
		thumb_rad := sq ? f32(0) : thumb_r
		tx := clamp(fill_x, r.x0 + thumb_r, r.x1 - thumb_r)
		thumb_rect: Rect
		focus_rect: Rect
		shadow_rect: Rect
		bw := max(math.round(1.0 * s), 1.0)
		if sq {
			// Snap all thumb layers to one integer rect so fill, 1px border, focus ring, and shadow move rigidly.
			thumb_sz := math.round(thumb_r * 2.0)
			tx0 := math.round(tx - thumb_sz * 0.5)
			ty0 := math.round(cy - thumb_sz * 0.5)
			thumb_rect = {tx0, ty0, tx0 + thumb_sz, ty0 + thumb_sz}
			f_pad := max(math.round(2.5 * s), 2.0)
			focus_rect = {thumb_rect.x0 - f_pad, thumb_rect.y0 - f_pad, thumb_rect.x1 + f_pad, thumb_rect.y1 + f_pad}
			sh_x := max(math.round(2.0 * s), 1.0)
			sh_top := max(math.round(1.0 * s), 1.0)
			sh_bot := max(math.round(3.0 * s), 2.0)
			shadow_rect = {thumb_rect.x0 - sh_x, thumb_rect.y0 - sh_top, thumb_rect.x1 + sh_x, thumb_rect.y1 + sh_bot}
		} else {
			thumb_rect = {tx - thumb_r, cy - thumb_r, tx + thumb_r, cy + thumb_r}
			focus_rect = {tx - thumb_r - 2.5 * s, cy - thumb_r - 2.5 * s, tx + thumb_r + 2.5 * s, cy + thumb_r + 2.5 * s}
			shadow_rect = {tx - thumb_r - 2 * s, cy - thumb_r - 1 * s, tx + thumb_r + 2 * s, cy + thumb_r + 3 * s}
		}
		if e.focused {
			fr_r := sq ? f32(0) : thumb_r + 2.5 * s
			emit_solid_rect(ctx, renderer, focus_rect, e.color_d, e.color_d, e.color_d, e.color_d, {fr_r, fr_r, fr_r, fr_r}, max(2.0 * s, 1.5))
		}
		sh := color_alpha({0, 0, 0, 1}, p.is_dark ? 0.35 : 0.16)
		sh_r := sq ? f32(0) : thumb_r + 2 * s
		emit_solid_rect(ctx, renderer, shadow_rect, sh, sh, sh, sh, {sh_r, sh_r, sh_r, sh_r}, 0, 2.5 * s)
		emit_solid_rect(ctx, renderer, thumb_rect, e.color_c, e.color_c, e.color_c, e.color_c, {thumb_rad, thumb_rad, thumb_rad, thumb_rad}, 0, sq ? 0.0 : 0.75)
		thumb_brd: [4]f32
		if !p.is_dark {
			thumb_brd = p.border_hover
		} else {
			l := srgb_to_oklch(e.color_c).l
			thumb_brd = l > 0.70 ? color_alpha({0, 0, 0, 1}, 0.45) : color_alpha(color_lerp(e.color_c, {1, 1, 1, 1}, 0.45), 0.72)
		}
		emit_solid_rect(ctx, renderer, thumb_rect, thumb_brd, thumb_brd, thumb_brd, thumb_brd, {thumb_rad, thumb_rad, thumb_rad, thumb_rad}, bw)

	case .Range_Slider_Body:
		p := palette(ctx)
		s := max(metrics(ctx).scale, 0.75)
		sq := ctx.shape == .Square
		cy := 0.5 * (r.y0 + r.y1)
		track_h := math.round(5.0 * s)
		tr_y0 := sq ? math.round(cy - track_h * 0.5) : (cy - track_h * 0.5)
		tr := Rect{r.x0, tr_y0, r.x1, tr_y0 + track_h}
		tr_rad := sq ? [4]f32{0, 0, 0, 0} : [4]f32{track_h * 0.5, track_h * 0.5, track_h * 0.5, track_h * 0.5}
		emit_solid_rect(ctx, renderer, tr, e.color_a, e.color_a, e.color_a, e.color_a, tr_rad)

		f0 := clamp(e.t0, 0, 1)
		f1 := clamp(e.t1, f0, 1)
		x0 := tr.x0 + rect_width(tr) * f0
		x1 := tr.x0 + rect_width(tr) * f1
		fx0 := sq ? math.round(x0) : x0
		fx1 := sq ? math.round(x1) : x1
		if fx1 > fx0 + 1 {
			emit_solid_rect(ctx, renderer, {fx0, tr.y0, fx1, tr.y1}, e.color_b, e.color_b, e.color_b, e.color_b, tr_rad)
		}

		bw := max(math.round(1.0 * s), 1.0)
		sh := color_alpha({0, 0, 0, 1}, p.is_dark ? 0.35 : 0.16)
		fracs := [2]f32{f0, f1}
		hots := [2]f32{e.pill_x, e.pill_w}
		active_idx := int(e.t2) - 1
		for idx := 0; idx < 2; idx += 1 {
			is_act := idx == active_idx
			thumb_r := (7.5 + hots[idx] * 1.5 + (is_act ? 1.5 : 0.0)) * s
			thumb_rad := sq ? f32(0) : thumb_r
			tx := clamp(tr.x0 + rect_width(tr) * fracs[idx], r.x0 + thumb_r, r.x1 - thumb_r)
			thumb_rect, focus_rect, shadow_rect: Rect
			if sq {
				thumb_sz := math.round(thumb_r * 2.0)
				tx0 := math.round(tx - thumb_sz * 0.5)
				ty0 := math.round(cy - thumb_sz * 0.5)
				thumb_rect = {tx0, ty0, tx0 + thumb_sz, ty0 + thumb_sz}
				f_pad := max(math.round(2.5 * s), 2.0)
				focus_rect = {thumb_rect.x0 - f_pad, thumb_rect.y0 - f_pad, thumb_rect.x1 + f_pad, thumb_rect.y1 + f_pad}
				sh_x := max(math.round(2.0 * s), 1.0)
				shadow_rect = {thumb_rect.x0 - sh_x, thumb_rect.y0 - max(math.round(1.0 * s), 1.0), thumb_rect.x1 + sh_x, thumb_rect.y1 + max(math.round(3.0 * s), 2.0)}
			} else {
				thumb_rect = {tx - thumb_r, cy - thumb_r, tx + thumb_r, cy + thumb_r}
				focus_rect = {tx - thumb_r - 2.5 * s, cy - thumb_r - 2.5 * s, tx + thumb_r + 2.5 * s, cy + thumb_r + 2.5 * s}
				shadow_rect = {tx - thumb_r - 2 * s, cy - thumb_r - 1 * s, tx + thumb_r + 2 * s, cy + thumb_r + 3 * s}
			}
			if e.focused && e.cursor == idx {
				fr_r := sq ? f32(0) : thumb_r + 2.5 * s
				emit_solid_rect(ctx, renderer, focus_rect, e.color_d, e.color_d, e.color_d, e.color_d, {fr_r, fr_r, fr_r, fr_r}, max(2.0 * s, 1.5))
			}
			sh_r := sq ? f32(0) : thumb_r + 2 * s
			emit_solid_rect(ctx, renderer, shadow_rect, sh, sh, sh, sh, {sh_r, sh_r, sh_r, sh_r}, 0, 2.5 * s)
			tc := color_lerp(e.color_c, {1, 1, 1, 1}, hots[idx] * 0.22)
			emit_solid_rect(ctx, renderer, thumb_rect, tc, tc, tc, tc, {thumb_rad, thumb_rad, thumb_rad, thumb_rad}, 0, sq ? 0.0 : 0.75)
			thumb_brd: [4]f32
			if !p.is_dark {
				thumb_brd = p.border_hover
			} else {
				l := srgb_to_oklch(tc).l
				thumb_brd = l > 0.70 ? color_alpha({0, 0, 0, 1}, 0.45) : color_alpha(color_lerp(tc, {1, 1, 1, 1}, 0.45), 0.72)
			}
			emit_solid_rect(ctx, renderer, thumb_rect, thumb_brd, thumb_brd, thumb_brd, thumb_brd, {thumb_rad, thumb_rad, thumb_rad, thumb_rad}, bw)
		}

	case .Progress_Ring:
		s := max(metrics(ctx).scale, 0.75)
		cx := 0.5 * (r.x0 + r.x1)
		cy := 0.5 * (r.y0 + r.y1)
		rad_outer := min(rect_width(r), rect_height(r)) * 0.5 - 1.0 * s
		if rad_outer < 6 { return }
		th := clamp(e.t1, 2.0 * s, rad_outer * 0.35)
		ar := rad_outer - th * 0.5
		dot_r := th * 0.5
		is_gauge := e.has_pill
		a0: f32 = is_gauge ? 0.75 * math.PI : -0.5 * math.PI
		span: f32 = is_gauge ? 1.5 * math.PI : 2.0 * math.PI

		track_steps := clamp(int(math.ceil(span * ar / max(th * 0.38, 1.0))), 32, 96)
		for i := 0; i <= track_steps; i += 1 {
			a := a0 + span * (f32(i) / f32(track_steps))
			px := cx + math.cos(a) * ar
			py := cy + math.sin(a) * ar
			emit_solid_rect(ctx, renderer, {px - dot_r, py - dot_r, px + dot_r, py + dot_r}, e.color_a, e.color_a, e.color_a, e.color_a, {dot_r, dot_r, dot_r, dot_r}, 0, 0.75)
		}

		frac := clamp(e.t0, 0, 1)
		if frac > 0.002 {
			fill_span := span * frac
			fill_steps := clamp(int(math.ceil(fill_span * ar / max(th * 0.35, 1.0))), 2, 96)
			for i := 0; i <= fill_steps; i += 1 {
				a := a0 + fill_span * (f32(i) / f32(fill_steps))
				px := cx + math.cos(a) * ar
				py := cy + math.sin(a) * ar
				emit_solid_rect(ctx, renderer, {px - dot_r, py - dot_r, px + dot_r, py + dot_r}, e.color_b, e.color_b, e.color_b, e.color_b, {dot_r, dot_r, dot_r, dot_r}, 0, 0.75)
			}
		}

	case .Skeleton:
		rad := clamp(e.t1, 0, min(rect_width(r), rect_height(r)) * 0.5)
		rr := [4]f32{rad, rad, rad, rad}
		emit_solid_rect(ctx, renderer, r, e.color_a, e.color_a, e.color_a, e.color_a, rr)
		if e.focused {
			ctx.is_animating = true
			pulse := 0.5 + 0.5 * math.sin(e.t0 * 2.0 * math.PI)
			sheen := color_alpha(e.color_b, 0.35 + 0.45 * pulse)
			emit_solid_rect(ctx, renderer, r, sheen, sheen, sheen, sheen, rr)
		}

	case .Progress_Fill:
		frac := clamp(e.t0, 0, 1)
		w := math.round(rect_width(r) * frac)
		if w > 1 {
			rad := min(e.corner_radii[0], w * 0.5)
			emit_solid_rect(ctx, renderer, {r.x0, r.y0, r.x0 + w, r.y1}, e.color_a, e.color_a, e.color_a, e.color_a, {rad, rad, rad, rad})
		}

	case .Line_Edit_Body:
		m := metrics(ctx)
		s := max(m.scale, 0.75)
		flush_instances(ctx, renderer)
		parent_sc := ctx.scissor_stack[max(ctx.scissor_top - 1, 0)]
		clip_sc := Scissor_Rect{
			x0 = max(parent_sc.x0, i32(math.floor(r.x0))),
			y0 = max(parent_sc.y0, i32(math.floor(r.y0))),
			x1 = min(parent_sc.x1, i32(math.ceil(r.x1))),
			y1 = min(parent_sc.y1, i32(math.ceil(r.y1))),
		}
		if ctx.scissor_top < len(ctx.scissor_stack) {
			ctx.scissor_stack[ctx.scissor_top] = clip_sc
			ctx.scissor_top += 1
		}

		fm := font_metrics_for_size(ctx.font, e.font_size, e.font_id)
		text_y := math.round(r.y0 + (rect_height(r) - fm.line_height) * 0.5)
		caret_pad := math.round(2 * s)
		text_x := r.x0 + caret_pad - e.scroll_x

		disp_text := e.text
		disp_cursor := e.cursor
		disp_mark := e.mark
		if e.has_pill && len(e.text) > 0 {
			// Mask password display with bullets while mapping byte offsets to rune counts.
			rc := 0
			cc := 0
			mc := 0
			for _, byte_idx in e.text {
				if byte_idx < e.cursor { cc += 1 }
				if byte_idx < e.mark   { mc += 1 }
				rc += 1
			}
			if e.cursor >= len(e.text) { cc = rc }
			if e.mark   >= len(e.text) { mc = rc }
			bullet :: "•"
			mb := strings.Builder{}
			strings.builder_init(&mb, context.temp_allocator)
			for i := 0; i < rc; i += 1 {
				strings.write_string(&mb, bullet)
			}
			disp_text = strings.to_string(mb)
			disp_cursor = cc * len(bullet)
			disp_mark = mc * len(bullet)
		}

		if e.focused && disp_cursor != disp_mark {
			s0 := min(disp_cursor, disp_mark)
			s1 := max(disp_cursor, disp_mark)
			x0 := text_x + font_atlas_measure_prefix_width(ctx.font, disp_text, s0, e.font_size, e.font_id)
			x1 := text_x + font_atlas_measure_prefix_width(ctx.font, disp_text, s1, e.font_size, e.font_id)
			pad_v := math.round(3 * s)
			sr := Rect{x0, r.y0 + pad_v, x1, r.y1 - pad_v}
			emit_solid_rect(ctx, renderer, sr, e.color_c, e.color_c, e.color_c, e.color_c, {2, 2, 2, 2})
		}

		if len(disp_text) > 0 {
			emit_text(ctx, renderer, disp_text, text_x, text_y, e.font_size, e.color_a, 0, e.font_id)
		} else if len(e.placeholder) > 0 {
			emit_text(ctx, renderer, e.placeholder, text_x, text_y, e.font_size, e.color_b, 0, e.font_id)
		}

		if e.focused && disp_cursor == disp_mark {
			ctx.is_animating = true
			if caret_blink_visible(ctx) {
				cw := max(math.round(1.5 * s), 1.0)
				cx := clamp(
					math.round(text_x + font_atlas_measure_prefix_width(ctx.font, disp_text, disp_cursor, e.font_size, e.font_id) - cw * 0.5),
					r.x0,
					max(r.x1 - cw, r.x0),
				)
				pad_c := math.round(4 * s)
				cr := Rect{cx, r.y0 + pad_c, cx + cw, r.y1 - pad_c}
				emit_solid_rect(ctx, renderer, cr, e.color_d, e.color_d, e.color_d, e.color_d)
			}
		}

		flush_instances(ctx, renderer)
		if ctx.scissor_top > 1 {
			ctx.scissor_top -= 1
		}

	case .Text_Area_Body:
		m := metrics(ctx)
		s := max(m.scale, 0.75)
		flush_instances(ctx, renderer)
		parent_sc := ctx.scissor_stack[max(ctx.scissor_top - 1, 0)]
		clip_sc := Scissor_Rect{
			x0 = max(parent_sc.x0, i32(math.floor(r.x0))),
			y0 = max(parent_sc.y0, i32(math.floor(r.y0))),
			x1 = min(parent_sc.x1, i32(math.ceil(r.x1))),
			y1 = min(parent_sc.y1, i32(math.ceil(r.y1))),
		}
		if ctx.scissor_top < len(ctx.scissor_stack) {
			ctx.scissor_stack[ctx.scissor_top] = clip_sc
			ctx.scissor_top += 1
		}

		fm := font_metrics_for_size(ctx.font, e.font_size, e.font_id)
		line_h := math.round(fm.line_height * 1.25)
		text_y_off := math.round((line_h - fm.line_height) * 0.5)
		caret_pad := math.round(2 * s)
		text_x := r.x0 + caret_pad
		wrap_w := max(rect_width(r) - caret_pad * 2, 16)
		scroll_y := e.t0
		view_h := rect_height(r)

		lines := text_area_wrap_lines(ctx.font, e.text, wrap_w, e.font_size, e.font_id, context.temp_allocator)
		first_l := clamp(int(math.floor(scroll_y / max(line_h, 1))), 0, max(len(lines) - 1, 0))
		last_l := clamp(int(math.ceil((scroll_y + view_h) / max(line_h, 1))), 0, max(len(lines) - 1, 0))

		if e.focused && e.cursor != e.mark && len(lines) > 0 {
			s0 := min(e.cursor, e.mark)
			s1 := max(e.cursor, e.mark)
			sel_pad := max(math.round(1 * s), 1)
			for li := first_l; li <= last_l; li += 1 {
				ln := lines[li]
				if s1 < ln.start || s0 > ln.end { continue }
				if s0 == s1 { continue }
				a := max(s0, ln.start)
				b := min(s1, ln.end)
				if a == b && s1 <= ln.end { continue }
				x0 := text_x + font_atlas_measure_string(ctx.font, e.text[ln.start:a], e.font_size, 0, e.font_id).x
				x1 := text_x + font_atlas_measure_string(ctx.font, e.text[ln.start:b], e.font_size, 0, e.font_id).x
				if s1 > ln.end {
					x1 += max(math.round(5 * s), 4)
				}
				if x1 > x0 {
					ly := r.y0 + f32(li) * line_h - scroll_y
					emit_solid_rect(ctx, renderer, {x0, ly + sel_pad, x1, ly + line_h - sel_pad}, e.color_c, e.color_c, e.color_c, e.color_c, {2, 2, 2, 2})
				}
			}
		}

		if len(e.text) > 0 {
			for li := first_l; li <= last_l; li += 1 {
				ln := lines[li]
				if ln.end > ln.start {
					ly := r.y0 + f32(li) * line_h - scroll_y + text_y_off
					emit_text(ctx, renderer, e.text[ln.start:ln.end], text_x, ly, e.font_size, e.color_a, 0, e.font_id)
				}
			}
		} else if len(e.placeholder) > 0 {
			ph_lines := text_area_wrap_lines(ctx.font, e.placeholder, wrap_w, e.font_size, e.font_id, context.temp_allocator)
			for ln, li in ph_lines {
				ly := r.y0 + f32(li) * line_h + text_y_off
				if ly > r.y1 { break }
				if ln.end > ln.start {
					emit_text(ctx, renderer, e.placeholder[ln.start:ln.end], text_x, ly, e.font_size, e.color_b, 0, e.font_id)
				}
			}
		}

		if e.focused && e.cursor == e.mark && len(lines) > 0 {
			ctx.is_animating = true
			if caret_blink_visible(ctx) {
				cur_li, cur_px := text_area_cursor_pos(ctx.font, e.text, lines, e.cursor, e.font_size, e.font_id)
				if cur_li >= first_l && cur_li <= last_l {
					cw := max(math.round(1.5 * s), 1.0)
					cx := clamp(math.round(text_x + cur_px - cw * 0.5), r.x0, max(r.x1 - cw, r.x0))
					ly := r.y0 + f32(cur_li) * line_h - scroll_y
					pad_c := max(math.round(2 * s), 1)
					emit_solid_rect(ctx, renderer, {cx, ly + pad_c, cx + cw, ly + line_h - pad_c}, e.color_d, e.color_d, e.color_d, e.color_d)
				}
			}
		}

		flush_instances(ctx, renderer)
		if ctx.scissor_top > 1 {
			ctx.scissor_top -= 1
		}

	case .Scrollbar_Body:
		s := max(metrics(ctx).scale, 0.75)
		w := e.t0
		pad_y := math.round(4.0 * s)
		track_h := max(rect_height(r) - pad_y * 2.0, 1.0)
		thumb_frac := clamp(e.t1, 0.08, 1.0)
		scroll_frac := clamp(e.t2, 0.0, 1.0)
		thumb_h := min(max(track_h * thumb_frac, math.round(22.0 * s)), track_h)
		travel := max(track_h - thumb_h, 0.0)
		ty0 := r.y0 + pad_y + travel * scroll_frac
		tx1 := r.x1 - math.round(2.0 * s)
		tx0 := tx1 - w
		rad := w * 0.5
		emit_solid_rect(ctx, renderer, {tx0, ty0, tx1, ty0 + thumb_h}, e.color_a, e.color_a, e.color_a, e.color_a, {rad, rad, rad, rad})

	case .Chevron_Icon:
		c := e.color_a
		if ctx.font != nil && font_atlas_has_glyph(ctx.font, ICON_CHEVRON_DOWN, FONT_ID_ICON) {
			sz := u16(max(math.round(rect_height(r) * 0.88), 11))
			s := frame_rune(ctx, ICON_CHEVRON_DOWN)
			dims := font_atlas_measure_string(ctx.font, s, sz, 0, FONT_ID_ICON)
			ix := r.x0 + (rect_width(r) - dims.x) * 0.5
			iy := r.y0 + (rect_height(r) - dims.y) * 0.5
			emit_text(ctx, renderer, s, ix, iy, sz, c, 0, FONT_ID_ICON)
		} else {
			cx := 0.5 * (r.x0 + r.x1)
			cy := 0.5 * (r.y0 + r.y1)
			s := max(metrics(ctx).scale, 0.75)
			push_inst(ctx, renderer, Rect2D_Inst{
				dst          = {cx - 4.0 * s, cy - 2.0 * s, cx + 0.3 * s, cy - 0.3 * s},
				colors       = {srgb_to_linear(c), srgb_to_linear(c), srgb_to_linear(c), srgb_to_linear(c)},
				style_params = {0, 0.5, 1.0, 3.6 * s},
			})
			push_inst(ctx, renderer, Rect2D_Inst{
				dst          = {cx - 0.3 * s, cy + 1.6 * s, cx + 4.0 * s, cy + 3.3 * s},
				colors       = {srgb_to_linear(c), srgb_to_linear(c), srgb_to_linear(c), srgb_to_linear(c)},
				style_params = {0, 0.5, 1.0, -3.6 * s},
			})
		}

	case .Image_Quad:
		if renderer != nil && renderer.get_texture_size != nil && e.tex != TEXTURE_INVALID {
			tw, th, ok := renderer->get_texture_size(e.tex)
			if ok {
				lin := srgb_to_linear(e.color_a)
				src_r := [4]f32{0, 0, f32(tw), f32(th)}
				if e.uv.z > e.uv.x && e.uv.w > e.uv.y {
					src_r = {e.uv.x * f32(tw), e.uv.y * f32(th), e.uv.z * f32(tw), e.uv.w * f32(th)}
				}
				push_inst(ctx, renderer, Rect2D_Inst{
					dst          = {r.x0, r.y0, r.x1, r.y1},
					src          = src_r,
					colors       = {lin, lin, lin, lin},
					corner_radii = e.corner_radii,
					style_params = {0, 0.5, e.t0, 0.0},
				}, e.tex)
			}
		}

	case .Spinner:
		ctx.is_animating = true
		cx := 0.5 * (r.x0 + r.x1)
		cy := 0.5 * (r.y0 + r.y1)
		sz := min(rect_width(r), rect_height(r))
		ring_r := sz * 0.36
		dot_r := max(sz * 0.11, 1.5)
		DOT_COUNT :: 8
		for i := 0; i < DOT_COUNT; i += 1 {
			angle := f32(i) * (2.0 * math.PI / f32(DOT_COUNT))
			dx := cx + math.cos(angle) * ring_r
			dy := cy + math.sin(angle) * ring_r
			rel := math.mod(f32(DOT_COUNT) - f32(i) + e.t0 * f32(DOT_COUNT), f32(DOT_COUNT)) / f32(DOT_COUNT)
			alpha := 0.15 + 0.85 * (1.0 - rel)
			c := color_alpha(e.color_a, alpha)
			emit_solid_rect(ctx, renderer, {dx - dot_r, dy - dot_r, dx + dot_r, dy + dot_r}, c, c, c, c, {dot_r, dot_r, dot_r, dot_r}, 0, 0.75)
		}

	case .Avatar:
		s := max(metrics(ctx).scale, 0.75)
		sz := min(rect_width(r), rect_height(r))
		rad := sz * 0.5
		if e.tex != TEXTURE_INVALID && renderer != nil && renderer.get_texture_size != nil {
			tw, th, ok := renderer->get_texture_size(e.tex)
			if ok {
				uv := e.uv
				if uv.z <= uv.x || uv.w <= uv.y {
					uv = {0, 0, 1, 1}
				}
				lin := srgb_to_linear({1, 1, 1, 1})
				push_inst(ctx, renderer, Rect2D_Inst{
					dst          = {r.x0, r.y0, r.x1, r.y1},
					src          = {uv.x * f32(tw), uv.y * f32(th), uv.z * f32(tw), uv.w * f32(th)},
					colors       = {lin, lin, lin, lin},
					corner_radii = {rad, rad, rad, rad},
					style_params = {0, 0.75, 2.0, 0.0},
				}, e.tex)
			}
		} else {
			emit_solid_rect(ctx, renderer, r, e.color_a, e.color_a, e.color_a, e.color_a, {rad, rad, rad, rad}, 0, 0.75)
			if e.color_b.a > 0.001 {
				emit_solid_rect(ctx, renderer, r, e.color_b, e.color_b, e.color_b, e.color_b, {rad, rad, rad, rad}, max(math.round(1.0 * s), 1.0), 0.75)
			}
			if len(e.text) > 0 && ctx.font != nil {
				dims := font_atlas_measure_string(ctx.font, e.text, e.font_size)
				tx := math.round(r.x0 + (rect_width(r) - dims.x) * 0.5)
				ty := math.round(r.y0 + (rect_height(r) - dims.y) * 0.5)
				emit_text(ctx, renderer, e.text, tx, ty, e.font_size, e.bot_color)
			}
		}

		if e.t1 > 0.01 && e.color_b.a > 0.001 {
			hov_c := color_alpha(e.color_b, 0.85 * e.t1)
			emit_solid_rect(ctx, renderer, r, hov_c, hov_c, hov_c, hov_c, {rad, rad, rad, rad}, max(math.round(1.0 * s), 1.0), 0.75)
		}

		if e.t0 > 0.01 && e.focus_thick > 0 && e.color_c.a > 0.001 {
			ring_c := color_alpha(e.color_c, e.t0)
			emit_solid_rect(ctx, renderer, r, ring_c, ring_c, ring_c, ring_c, {rad, rad, rad, rad}, max(math.round(e.focus_thick), 1.5), 0.75)
		}

		if e.color_d.a > 0.001 {
			dot_d := clamp(math.round(sz * 0.28), math.round(6.0 * s), math.round(13.0 * s))
			ring_w := max(math.round(2.0 * s), 2.0)
			dr := dot_d * 0.5
			or := dr + ring_w
			cx := min(r.x1 - dot_d * 0.48, r.x1 - or)
			cy := min(r.y1 - dot_d * 0.48, r.y1 - or)
			emit_solid_rect(ctx, renderer, {cx - or, cy - or, cx + or, cy + or}, e.top_color, e.top_color, e.top_color, e.top_color, {or, or, or, or}, 0, 0.75)
			emit_solid_rect(ctx, renderer, {cx - dr, cy - dr, cx + dr, cy + dr}, e.color_d, e.color_d, e.color_d, e.color_d, {dr, dr, dr, dr}, 0, 0.75)
		}

	case .Avatar_Crop:
		s := max(metrics(ctx).scale, 0.75)
		rad := e.corner_radii[0]
		emit_solid_rect(ctx, renderer, r, e.color_a, e.color_a, e.color_a, e.color_a, {rad, rad, rad, rad}, 0, 0.75)

		cx := 0.5 * (r.x0 + r.x1)
		cy := 0.5 * (r.y0 + r.y1)
		circle_r := min(rect_width(r), rect_height(r)) * 0.5 - math.round(6.0 * s)
		cr := Rect{cx - circle_r, cy - circle_r, cx + circle_r, cy + circle_r}

		if e.tex != TEXTURE_INVALID && renderer != nil && renderer.get_texture_size != nil {
			tw, th, ok := renderer->get_texture_size(e.tex)
			if ok {
				uv := e.uv
				if uv.z <= uv.x || uv.w <= uv.y {
					uv = {0, 0, 1, 1}
				}
				dim := srgb_to_linear({1, 1, 1, 0.18})
				push_inst(ctx, renderer, Rect2D_Inst{
					dst          = {r.x0, r.y0, r.x1, r.y1},
					src          = {uv.x * f32(tw), uv.y * f32(th), uv.z * f32(tw), uv.w * f32(th)},
					colors       = {dim, dim, dim, dim},
					corner_radii = {rad, rad, rad, rad},
					style_params = {0, 0.5, 2.0, 0.0},
				}, e.tex)

				full := srgb_to_linear({1, 1, 1, 1})
				push_inst(ctx, renderer, Rect2D_Inst{
					dst          = {cr.x0, cr.y0, cr.x1, cr.y1},
					src          = {uv.x * f32(tw), uv.y * f32(th), uv.z * f32(tw), uv.w * f32(th)},
					colors       = {full, full, full, full},
					corner_radii = {circle_r, circle_r, circle_r, circle_r},
					style_params = {0, 0.75, 2.0, 0.0},
				}, e.tex)
			}
		} else if ctx.font != nil && font_atlas_has_glyph(ctx.font, ICON_UPLOAD, FONT_ID_ICON) {
			sz := u16(max(math.round(28 * s), 16))
			txt := frame_rune(ctx, ICON_UPLOAD)
			dims := font_atlas_measure_string(ctx.font, txt, sz, 0, FONT_ID_ICON)
			emit_text(ctx, renderer, txt, math.round(cx - dims.x * 0.5), math.round(cy - dims.y * 0.5), sz, e.color_c, 0, FONT_ID_ICON)
		}

		ring_thick := max(math.round(2.0 * s), 1.5)
		emit_solid_rect(ctx, renderer, cr, e.color_b, e.color_b, e.color_b, e.color_b, {circle_r, circle_r, circle_r, circle_r}, ring_thick, 0.75)

	case .Color_SV_Box:
		s := max(metrics(ctx).scale, 0.75)
		// Inset the gradient inside the hit box so the handle circle stays 100% inside the grabbable rect at corners/edges.
		pad := math.round(8.0 * s)
		ir := Rect{r.x0 + pad, r.y0 + pad, r.x1 - pad, r.y1 - pad}
		rad := e.corner_radii[0]
		white := [4]f32{1, 1, 1, 1}
		hue_col := [4]f32{e.color_a.r, e.color_a.g, e.color_a.b, 1}
		clear_black := [4]f32{0, 0, 0, 0}
		solid_black := [4]f32{0, 0, 0, 1}
		emit_solid_rect(ctx, renderer, ir, white, white, hue_col, hue_col, {rad, rad, rad, rad})
		emit_solid_rect(ctx, renderer, ir, clear_black, solid_black, clear_black, solid_black, {rad, rad, rad, rad})
		emit_solid_rect(ctx, renderer, ir, e.color_b, e.color_b, e.color_b, e.color_b, {rad, rad, rad, rad}, max(math.round(1.0 * s), 1.0))

		px := clamp(ir.x0 + e.t0 * rect_width(ir), ir.x0, ir.x1)
		py := clamp(ir.y0 + (1.0 - e.t1) * rect_height(ir), ir.y0, ir.y1)
		knob_r := math.round(7.0 * s)
		emit_solid_rect(ctx, renderer, {px - knob_r - 1.5 * s, py - knob_r - 1.5 * s, px + knob_r + 1.5 * s, py + knob_r + 1.5 * s},
			solid_black, solid_black, solid_black, solid_black, {knob_r + 1.5 * s, knob_r + 1.5 * s, knob_r + 1.5 * s, knob_r + 1.5 * s}, 0, 0.75)
		emit_solid_rect(ctx, renderer, {px - knob_r, py - knob_r, px + knob_r, py + knob_r},
			white, white, white, white, {knob_r, knob_r, knob_r, knob_r}, 0, 0.75)
		inner_r := max(knob_r - 2.0 * s, 2.0)
		emit_solid_rect(ctx, renderer, {px - inner_r, py - inner_r, px + inner_r, py + inner_r},
			e.color_c, e.color_c, e.color_c, e.color_c, {inner_r, inner_r, inner_r, inner_r}, 0, 0.75)

	case .Color_Hue_Bar:
		s := max(metrics(ctx).scale, 0.75)
		pad_x := math.round(8.0 * s)
		pad_y := math.round(3.0 * s)
		ir := Rect{r.x0 + pad_x, r.y0 + pad_y, r.x1 - pad_x, r.y1 - pad_y}
		rad := rect_height(ir) * 0.5
		hue_stops := [7][4]f32{
			{1, 0, 0, 1},
			{1, 1, 0, 1},
			{0, 1, 0, 1},
			{0, 1, 1, 1},
			{0, 0, 1, 1},
			{1, 0, 1, 1},
			{1, 0, 0, 1},
		}
		total_w := rect_width(ir)
		seg_w := total_w / 6.0
		for i := 0; i < 6; i += 1 {
			x0 := ir.x0 + f32(i) * seg_w
			x1 := i == 5 ? ir.x1 : (ir.x0 + f32(i + 1) * seg_w + 0.5)
			sr := Rect{x0, ir.y0, x1, ir.y1}
			sr_rad := [4]f32{i == 0 ? rad : 0, i == 5 ? rad : 0, i == 0 ? rad : 0, i == 5 ? rad : 0}
			emit_solid_rect(ctx, renderer, sr, hue_stops[i], hue_stops[i], hue_stops[i + 1], hue_stops[i + 1], sr_rad)
		}
		emit_solid_rect(ctx, renderer, ir, e.color_b, e.color_b, e.color_b, e.color_b, {rad, rad, rad, rad}, max(math.round(1.0 * s), 1.0))

		hx := clamp(ir.x0 + (clamp(e.t0, 0, 360) / 360.0) * total_w, ir.x0, ir.x1)
		cy := 0.5 * (ir.y0 + ir.y1)
		thumb_r := rect_height(ir) * 0.5 + 2.0 * s
		white := [4]f32{1, 1, 1, 1}
		dark := [4]f32{0, 0, 0, 0.55}
		emit_solid_rect(ctx, renderer, {hx - thumb_r - 1.5 * s, cy - thumb_r - 1.5 * s, hx + thumb_r + 1.5 * s, cy + thumb_r + 1.5 * s},
			dark, dark, dark, dark, {thumb_r + 1.5 * s, thumb_r + 1.5 * s, thumb_r + 1.5 * s, thumb_r + 1.5 * s}, 0, 1.0)
		emit_solid_rect(ctx, renderer, {hx - thumb_r, cy - thumb_r, hx + thumb_r, cy + thumb_r},
			white, white, white, white, {thumb_r, thumb_r, thumb_r, thumb_r}, 0, 0.75)
		inner_r := max(thumb_r - 2.0 * s, 2.0)
		emit_solid_rect(ctx, renderer, {hx - inner_r, cy - inner_r, hx + inner_r, cy + inner_r},
			e.color_c, e.color_c, e.color_c, e.color_c, {inner_r, inner_r, inner_r, inner_r}, 0, 0.75)

	case .Color_Grad_Bar:
		m := metrics(ctx)
		p := palette(ctx)
		s := max(m.scale, 0.75)
		sq := ctx.shape == .Square
		ch_idx := clamp(e.cursor, 0, 2)
		pad_x := math.round(6.0 * s)
		pad_y := math.round(4.0 * s)
		ir := Rect{r.x0 + pad_x, r.y0 + pad_y, r.x1 - pad_x, r.y1 - pad_y}
		rad := sq ? f32(0) : (m.radius_pill <= 4 ? m.radius_sm : rect_height(ir) * 0.5)
		total_w := rect_width(ir)
		seg_w := total_w / 12.0
		for i := 0; i < 12; i += 1 {
			x0 := ir.x0 + f32(i) * seg_w
			x1 := i == 11 ? ir.x1 : (ir.x0 + f32(i + 1) * seg_w + 0.5)
			sr := Rect{x0, ir.y0, x1, ir.y1}
			sr_rad := [4]f32{i == 0 ? rad : 0, i == 11 ? rad : 0, i == 0 ? rad : 0, i == 11 ? rad : 0}
			c0 := ctx.color_grad_stops[ch_idx][i]
			c1 := ctx.color_grad_stops[ch_idx][i + 1]
			emit_solid_rect(ctx, renderer, sr, c0, c0, c1, c1, sr_rad)
		}
		emit_solid_rect(ctx, renderer, ir, e.color_b, e.color_b, e.color_b, e.color_b, {rad, rad, rad, rad}, max(math.round(1.0 * s), 1.0))

		tx := clamp(ir.x0 + clamp(e.t0, 0, 1) * total_w, ir.x0, ir.x1)
		cy := 0.5 * (r.y0 + r.y1)
		tw := math.round(10.0 * s)
		th := math.round(max(rect_height(r) - math.round(2.0 * s), rect_height(ir) + math.round(6.0 * s)))
		tr_outer := sq ? f32(0) : (m.radius_pill <= 4 ? m.radius_sm : tw * 0.5)
		halo_r := sq ? f32(0) : (tr_outer + 1.5 * s)
		halo := color_alpha(p.bg_0, p.is_dark ? 0.78 : 0.35)
		thumb_col := e.top_color.a > 0.01 ? e.top_color : p.slider_thumb
		iw := max(tw - 4.0 * s, 3.0)
		ih := max(th - 5.0 * s, 6.0)
		irad := sq ? f32(0) : (m.radius_pill <= 4 ? max(m.radius_sm - 1, 0) : iw * 0.5)
		if sq {
			tx0 := math.round(tx - tw * 0.5)
			ty0 := math.round(cy - th * 0.5)
			thumb_rect := Rect{tx0, ty0, tx0 + tw, ty0 + th}
			hp := max(math.round(1.5 * s), 1.0)
			ix := max(math.round(2.0 * s), 1.0)
			iy := max(math.round(2.5 * s), 2.0)
			emit_solid_rect(ctx, renderer, {thumb_rect.x0 - hp, thumb_rect.y0 - hp, thumb_rect.x1 + hp, thumb_rect.y1 + hp},
				halo, halo, halo, halo, {0, 0, 0, 0}, 0, 0.0)
			emit_solid_rect(ctx, renderer, thumb_rect,
				thumb_col, thumb_col, thumb_col, thumb_col, {0, 0, 0, 0}, 0, 0.0)
			emit_solid_rect(ctx, renderer, {thumb_rect.x0 + ix, thumb_rect.y0 + iy, thumb_rect.x1 - ix, thumb_rect.y1 - iy},
				e.color_c, e.color_c, e.color_c, e.color_c, {0, 0, 0, 0}, 0, 0.0)
		} else {
			emit_solid_rect(ctx, renderer, {tx - tw * 0.5 - 1.5 * s, cy - th * 0.5 - 1.5 * s, tx + tw * 0.5 + 1.5 * s, cy + th * 0.5 + 1.5 * s},
				halo, halo, halo, halo, {halo_r, halo_r, halo_r, halo_r}, 0, 1.0)
			emit_solid_rect(ctx, renderer, {tx - tw * 0.5, cy - th * 0.5, tx + tw * 0.5, cy + th * 0.5},
				thumb_col, thumb_col, thumb_col, thumb_col, {tr_outer, tr_outer, tr_outer, tr_outer}, 0, 0.75)
			emit_solid_rect(ctx, renderer, {tx - iw * 0.5, cy - ih * 0.5, tx + iw * 0.5, cy + ih * 0.5},
				e.color_c, e.color_c, e.color_c, e.color_c, {irad, irad, irad, irad}, 0, 0.75)
		}

	case .Veil_Cover:
		alpha := clamp(e.t0, 0, 1)
		if alpha > 0.005 {
			m := metrics(ctx)
			s := max(m.scale, 0.75)
			bg0 := color_alpha(e.top_color, alpha)
			bg1 := color_alpha(e.color_a, alpha)
			brd := color_alpha(e.color_b, e.color_b.a * alpha)
			emit_solid_rect(ctx, renderer, r, bg0, bg1, bg0, bg1, e.corner_radii)
			if brd.a > 0.005 {
				bw := max(math.round(m.border_width + e.t1 * max(m.focus_ring - m.border_width, 0)), 1.0)
				emit_solid_rect(ctx, renderer, r, brd, brd, brd, brd, e.corner_radii, bw)
			}

			// Deterministic frosted speckle texture that dissolves cleanly with alpha
			flush_instances(ctx, renderer)
			parent_sc := ctx.scissor_stack[max(ctx.scissor_top - 1, 0)]
			clip_sc := Scissor_Rect{
				x0 = max(parent_sc.x0, i32(math.floor(r.x0))),
				y0 = max(parent_sc.y0, i32(math.floor(r.y0))),
				x1 = min(parent_sc.x1, i32(math.ceil(r.x1))),
				y1 = min(parent_sc.y1, i32(math.ceil(r.y1))),
			}
			if ctx.scissor_top < len(ctx.scissor_stack) {
				ctx.scissor_stack[ctx.scissor_top] = clip_sc
				ctx.scissor_top += 1
			}

			inset := math.round(4 * s)
			ix0 := r.x0 + inset
			iy0 := r.y0 + inset
			ix1 := r.x1 - inset
			iy1 := r.y1 - inset
			if ix1 > ix0 + 4 && iy1 > iy0 + 4 {
				step := max(math.round(9 * s), 7.0)
				cols := max(int(math.floor((ix1 - ix0) / step)), 1)
				rows := max(int(math.floor((iy1 - iy0) / step)), 1)
				total := cols * rows
				// Increase stride when area is large so speckle stays bounded
				stride := 1
				for (total / stride) > 120 {
					stride += 1
				}
				dot_sz := max(math.round(2.0 * s), 1.5)
				dot_r := dot_sz * 0.5
				idx := 0
				for gy := 0; gy < rows; gy += 1 {
					for gx := 0; gx < cols; gx += 1 {
						idx += 1
						if (idx % stride) != 0 {
							continue
						}
						h := (u32(gx) * 73856093) ~ (u32(gy) * 19349663) ~ 0x9E3779B9
						jx := f32((h >> 4) & 3) - 1.5
						jy := f32((h >> 8) & 3) - 1.5
						px := ix0 + f32(gx) * step + jx * s + step * 0.35
						py := iy0 + f32(gy) * step + jy * s + step * 0.35
						dot_a := (0.04 + 0.08 * f32(h & 7) / 7.0) * alpha
						dc := color_alpha(e.color_c, dot_a)
						emit_solid_rect(ctx, renderer, {px, py, px + dot_sz, py + dot_sz}, dc, dc, dc, dc, {dot_r, dot_r, dot_r, dot_r}, 0, 0.5)
					}
				}
			}

			if rect_height(r) >= 20 * s && rect_width(r) >= 48 * s && ctx.font != nil {
				fg := color_alpha(e.color_d, e.color_d.a * alpha)
				icon_sz := u16(max(math.round(13 * s), 10))
				text_sz := e.font_size > 0 ? e.font_size : m.font_size_sm
				has_icon := font_atlas_has_glyph(ctx.font, ICON_EYE, FONT_ID_ICON)
				icon_str := has_icon ? frame_rune(ctx, ICON_EYE) : ""
				icon_w := has_icon ? font_atlas_measure_string(ctx.font, icon_str, icon_sz, 0, FONT_ID_ICON).x : 0
				has_text := len(e.text) > 0
				text_w := has_text ? font_atlas_measure_string(ctx.font, e.text, text_sz, 0, FONT_ID_TEXT).x : 0
				gap := (has_icon && has_text) ? math.round(6 * s) : 0
				total_w := icon_w + gap + text_w
				if total_w <= rect_width(r) - 8 * s {
					start_x := math.round(0.5 * (r.x0 + r.x1) - total_w * 0.5)
					cy := 0.5 * (r.y0 + r.y1)
					if has_icon {
						ifm := font_metrics_for_size(ctx.font, icon_sz, FONT_ID_ICON)
						iy := math.round(cy - ifm.line_height * 0.5)
						emit_text(ctx, renderer, icon_str, start_x, iy, icon_sz, fg, 0, FONT_ID_ICON)
					}
					if has_text {
						tfm := font_metrics_for_size(ctx.font, text_sz, FONT_ID_TEXT)
						ty := math.round(cy - tfm.line_height * 0.5)
						emit_text(ctx, renderer, e.text, start_x + icon_w + gap, ty, text_sz, fg, 0, FONT_ID_TEXT)
					}
				} else if has_icon {
					ifm := font_metrics_for_size(ctx.font, icon_sz, FONT_ID_ICON)
					ix := math.round(0.5 * (r.x0 + r.x1) - icon_w * 0.5)
					iy := math.round(0.5 * (r.y0 + r.y1) - ifm.line_height * 0.5)
					emit_text(ctx, renderer, icon_str, ix, iy, icon_sz, fg, 0, FONT_ID_ICON)
				}
			}

			flush_instances(ctx, renderer)
			if ctx.scissor_top > 1 {
				ctx.scissor_top -= 1
			}
		}

	case .Rotary_Knob:
		s := max(metrics(ctx).scale, 0.75)
		cx := 0.5 * (r.x0 + r.x1)
		cy := 0.5 * (r.y0 + r.y1)
		rad_outer := min(rect_width(r), rect_height(r)) * 0.5 - 1.0 * s
		if rad_outer < 6 { return }

		th := clamp(rad_outer * 0.13, 2.5 * s, 4.2 * s)
		ar := rad_outer - th * 0.5
		dot_r := th * 0.5
		a0: f32 = 0.75 * math.PI
		span: f32 = 1.5 * math.PI
		a1 := a0 + span

		// Track arc (270 degrees, gap at bottom)
		track_steps := clamp(int(math.ceil(span * ar / max(th * 0.45, 1.0))), 24, 64)
		for i := 0; i <= track_steps; i += 1 {
			a := a0 + span * (f32(i) / f32(track_steps))
			px := cx + math.cos(a) * ar
			py := cy + math.sin(a) * ar
			emit_solid_rect(ctx, renderer, {px - dot_r, py - dot_r, px + dot_r, py + dot_r}, e.color_a, e.color_a, e.color_a, e.color_a, {dot_r, dot_r, dot_r, dot_r}, 0, 0.75)
		}

		// Active value arc (unipolar from a0 or bipolar from 12-o'clock center)
		t_val := clamp(e.t0, 0, 1)
		t_base := clamp(e.t1, 0, 1)
		av := a0 + span * t_val
		ab := a0 + span * t_base
		arc_span := math.abs(av - ab)
		if arc_span > 0.002 {
			lo_a := min(ab, av)
			hi_a := max(ab, av)
			fill_steps := clamp(int(math.ceil(arc_span * ar / max(th * 0.40, 1.0))), 2, 64)
			for i := 0; i <= fill_steps; i += 1 {
				a := lo_a + (hi_a - lo_a) * (f32(i) / f32(fill_steps))
				px := cx + math.cos(a) * ar
				py := cy + math.sin(a) * ar
				emit_solid_rect(ctx, renderer, {px - dot_r, py - dot_r, px + dot_r, py + dot_r}, e.color_b, e.color_b, e.color_b, e.color_b, {dot_r, dot_r, dot_r, dot_r}, 0, 0.75)
			}
		}

		// Tactile circular knob body
		rb := rad_outer - th - 3.5 * s
		if rb < 4 { return }
		br := Rect{cx - rb, cy - rb, cx + rb, cy + rb}
		if e.shadow_color.a > 0.001 {
			sr := Rect{br.x0 - 2 * s, br.y0 - 1 * s, br.x1 + 2 * s, br.y1 + 3 * s}
			s_rad := rb + 2 * s
			emit_solid_rect(ctx, renderer, sr, e.shadow_color, e.shadow_color, e.shadow_color, e.shadow_color, {s_rad, s_rad, s_rad, s_rad}, 0, 4.0 * s)
		}
		emit_solid_rect(ctx, renderer, br, e.top_color, e.bot_color, e.top_color, e.bot_color, {rb, rb, rb, rb}, 0, 0.75)
		emit_solid_rect(ctx, renderer, br, e.color_c, e.color_c, e.color_c, e.color_c, {rb, rb, rb, rb}, max(math.round(1.0 * s), 1.0), 0.75)

		// Radial pointer needle
		dx := math.cos(av)
		dy := math.sin(av)
		r0 := rb * 0.30
		r1 := max(rb - 3.5 * s, r0 + 1.0)
		nr := max(1.05 * s, 1.0)
		needle_steps := max(int(math.ceil((r1 - r0) / max(nr * 0.75, 0.8))), 3)
		for i := 0; i <= needle_steps; i += 1 {
			rr := r0 + (r1 - r0) * (f32(i) / f32(needle_steps))
			px := cx + dx * rr
			py := cy + dy * rr
			emit_solid_rect(ctx, renderer, {px - nr, py - nr, px + nr, py + nr}, e.color_d, e.color_d, e.color_d, e.color_d, {nr, nr, nr, nr}, 0, 0.65)
		}

		// Focus ring
		if e.focused && e.focus_color.a > 0.001 && e.focus_thick > 0 {
			fp := e.focus_thick
			fr := Rect{br.x0 - fp, br.y0 - fp, br.x1 + fp, br.y1 + fp}
			fr_r := rb + fp
			emit_solid_rect(ctx, renderer, fr, e.focus_color, e.focus_color, e.focus_color, e.focus_color, {fr_r, fr_r, fr_r, fr_r}, fp, 0.75)
		}

	case .Level_Meter:
		s := max(metrics(ctx).scale, 0.75)
		horizontal := e.focused
		segmented := e.has_pill
		len_px := horizontal ? rect_width(r) : rect_height(r)
		thick_px := horizontal ? rect_height(r) : rect_width(r)
		if len_px <= 2 || thick_px <= 1 { return }

		rad := min(2.0 * s, thick_px * 0.5)
		emit_solid_rect(ctx, renderer, r, e.color_a, e.color_a, e.color_a, e.color_a, {rad, rad, rad, rad})

		fill_t := clamp(e.t0, 0, 1)
		peak_t := clamp(e.t1, 0, 1)
		warn_t := clamp(e.pill_x, 0, 1)
		danger_t := clamp(e.pill_w, warn_t, 1)
		fill_px := fill_t * len_px

		if segmented {
			seg := max(math.round(4.0 * s), 3.0)
			gap := max(math.round(1.0 * s), 1.0)
			for pos: f32 = 0; pos + seg - gap <= fill_px + 0.01; pos += seg {
				mid_t := (pos + seg * 0.5) / len_px
				col := mid_t >= danger_t ? e.color_d : (mid_t >= warn_t ? e.color_c : e.color_b)
				q := horizontal ? Rect{r.x0 + pos, r.y0, r.x0 + pos + seg - gap, r.y1} : Rect{r.x0, r.y1 - pos - (seg - gap), r.x1, r.y1 - pos}
				emit_solid_rect(ctx, renderer, q, col, col, col, col, {0.5, 0.5, 0.5, 0.5})
			}
		} else if fill_px > 0.5 {
			edges := [4]f32{0.0, warn_t, danger_t, 1.0}
			zones := [3][4]f32{e.color_b, e.color_c, e.color_d}
			for z := 0; z < 3; z += 1 {
				z0 := edges[z]
				z1 := min(edges[z + 1], fill_t)
				if z1 <= z0 + 0.001 { continue }
				q := horizontal ? Rect{r.x0 + z0 * len_px, r.y0, r.x0 + z1 * len_px, r.y1} : Rect{r.x0, r.y1 - z1 * len_px, r.x1, r.y1 - z0 * len_px}
				cc: [4]f32
				if z0 <= 0.001 {
					if horizontal { cc[0] = rad; cc[2] = rad } else { cc[2] = rad; cc[3] = rad }
				}
				if z1 >= fill_t - 0.001 {
					if horizontal { cc[1] = rad; cc[3] = rad } else { cc[0] = rad; cc[1] = rad }
				}
				emit_solid_rect(ctx, renderer, q, zones[z], zones[z], zones[z], zones[z], cc)
			}
		}

		if peak_t > 0.005 {
			pk_w := max(math.round(2.0 * s), 2.0)
			at := peak_t * len_px
			pk_col := peak_t >= danger_t ? e.color_d : (peak_t >= warn_t ? e.color_c : e.color_b)
			pq := horizontal ? Rect{r.x0 + max(at - pk_w, 0), r.y0, r.x0 + max(at, pk_w), r.y1} : Rect{r.x0, r.y1 - max(at, pk_w), r.x1, r.y1 - max(at - pk_w, 0)}
			emit_solid_rect(ctx, renderer, pq, pk_col, pk_col, pk_col, pk_col, {0.5, 0.5, 0.5, 0.5})
		}

	case .Sparkline:
		vals := e.spark_vals
		n := len(vals)
		if n < 2 { return }
		s := max(metrics(ctx).scale, 0.75)
		pad_x := math.round(3.0 * s)
		pad_y := math.round(4.0 * s)
		pw := rect_width(r) - pad_x * 2
		ph := rect_height(r) - pad_y * 2
		if pw <= 2 || ph <= 2 { return }

		lo := e.t0
		hi := e.t1
		span := hi - lo
		flat := span <= 1e-6
		thick := max(e.t2, 1.25)
		col := e.color_a
		lin_col := srgb_to_linear(col)
		base_y := r.y1 - pad_y

		pt_at :: proc(vals: []f32, idx: int, r: Rect, pad_x, pad_y, pw, ph, lo, span: f32, flat: bool) -> (x, y: f32) {
			t_x := f32(idx) / f32(len(vals) - 1)
			t_y := flat ? f32(0.5) : clamp((vals[idx] - lo) / span, 0, 1)
			return r.x0 + pad_x + pw * t_x, r.y0 + pad_y + ph * (1.0 - t_y)
		}

		// Seamless vertical gradient area fill using top-sloped trapezoids (tex_mode = 5.0)
		if e.has_pill && e.top_color.a > 0.001 {
			lin_top := srgb_to_linear(e.top_color)
			lin_bot := srgb_to_linear(e.bot_color)
			for i := 0; i < n - 1; i += 1 {
				x0, y0 := pt_at(vals, i, r, pad_x, pad_y, pw, ph, lo, span, flat)
				x1, y1 := pt_at(vals, i + 1, r, pad_x, pad_y, pw, ph, lo, span, flat)
				fy0 := min(y0, base_y)
				fy1 := min(y1, base_y)
				if base_y > min(fy0, fy1) + 0.1 {
					push_inst(ctx, renderer, Rect2D_Inst{
						dst          = {x0, fy0, x1, base_y},
						colors       = {lin_top, lin_bot, lin_top, lin_bot},
						style_params = {0, 0.5, 5.0, fy1 - fy0},
					})
				}
			}
		}

		// Anti-aliased 2D capsule SDF polyline segments (tex_mode = 4.0)
		radius := thick * 0.5
		for i := 0; i < n - 1; i += 1 {
			x0, y0 := pt_at(vals, i, r, pad_x, pad_y, pw, ph, lo, span, flat)
			x1, y1 := pt_at(vals, i + 1, r, pad_x, pad_y, pw, ph, lo, span, flat)
			push_inst(ctx, renderer, Rect2D_Inst{
				dst          = {x0, y0, x1, y1},
				colors       = {lin_col, lin_col, lin_col, lin_col},
				style_params = {radius, 0.6, 4.0, 0},
			})
		}

		// End dot on latest sample
		if e.focused {
			ex, ey := pt_at(vals, n - 1, r, pad_x, pad_y, pw, ph, lo, span, flat)
			er := max(2.75 * s, 2.2)
			emit_solid_rect(ctx, renderer, {ex - er, ey - er, ex + er, ey + er}, col, col, col, col, {er, er, er, er}, 0, 0.75)
		}

		// Hover guide & highlighted sample dot
		if e.cursor >= 0 && e.cursor < n {
			hx, hy := pt_at(vals, e.cursor, r, pad_x, pad_y, pw, ph, lo, span, flat)
			emit_solid_rect(ctx, renderer, {math.round(hx), r.y0 + 2, math.round(hx) + 1, r.y1 - 2}, e.color_b, e.color_b, e.color_b, e.color_b)
			hr := max(3.5 * s, 2.8)
			emit_solid_rect(ctx, renderer, {hx - hr, hy - hr, hx + hr, hy + hr}, col, col, col, col, {hr, hr, hr, hr}, 0, 0.75)
		}

	case .Bar_Chart:
		vals := e.spark_vals
		n := len(vals)
		if n == 0 { return }
		s := max(metrics(ctx).scale, 0.75)
		pad_x := math.round(4 * s)
		pad_y := math.round(6 * s)
		pw := rect_width(r) - pad_x * 2
		ph := rect_height(r) - pad_y * 2
		if pw <= 4 || ph <= 4 { return }
		lo := e.t0
		hi := e.t1
		span := max(hi - lo, 1e-5)
		base_y := r.y1 - pad_y
		// Subtle baseline hairline
		emit_solid_rect(ctx, renderer, {r.x0 + pad_x, base_y, r.x1 - pad_x, base_y + 1}, e.color_c, e.color_c, e.color_c, e.color_c)
		slot_w := pw / f32(n)
		gap := clamp(slot_w * 0.24, 2 * s, 10 * s)
		bw := max(slot_w - gap, 2 * s)
		rad := ctx.shape == .Square ? f32(0) : min(3 * s, bw * 0.5)
		for v, i in vals {
			t := clamp((v - lo) / span, 0, 1)
			bh := max(t * ph, 2 * s)
			bx0 := r.x0 + pad_x + f32(i) * slot_w + gap * 0.5
			by0 := base_y - bh
			c := (i == e.cursor) ? e.color_b : e.color_a
			emit_solid_rect(ctx, renderer, {bx0, by0, bx0 + bw, base_y}, c, c, c, c, {rad, rad, 0, 0})
		}

	case .Donut_Chart:
		vals := e.spark_vals
		n := len(vals)
		if n == 0 { return }
		s := max(metrics(ctx).scale, 0.75)
		cx := 0.5 * (r.x0 + r.x1)
		cy := 0.5 * (r.y0 + r.y1)
		rad_outer := min(rect_width(r), rect_height(r)) * 0.5 - 2 * s
		if rad_outer < 10 { return }
		th := clamp(e.t2, 4 * s, rad_outer * 0.45)
		ar := rad_outer - th * 0.5
		dot_r := th * 0.5
		total := max(e.t0, 1e-5)
		gap_a := n > 1 ? e.t1 : f32(0)
		pal := [6][4]f32{e.color_a, e.color_b, e.color_c, e.color_d, e.top_color, e.bot_color}
		cur_a: f32 = -0.5 * math.PI
		for v, i in vals {
			if v <= 0 { continue }
			span := (v / total) * (2.0 * math.PI)
			draw_span := max(span - gap_a, 0.01)
			col := pal[i % len(pal)]
			if e.cursor >= 0 && e.cursor != i {
				col = color_alpha(col, 0.45)
			}
			steps := clamp(int(math.ceil(draw_span * ar / max(th * 0.32, 1.0))), 2, 72)
			for si := 0; si <= steps; si += 1 {
				a := cur_a + gap_a * 0.5 + draw_span * (f32(si) / f32(steps))
				px := cx + math.cos(a) * ar
				py := cy + math.sin(a) * ar
				emit_solid_rect(ctx, renderer, {px - dot_r, py - dot_r, px + dot_r, py + dot_r}, col, col, col, col, {dot_r, dot_r, dot_r, dot_r}, 0, 0.75)
			}
			cur_a += span
		}

	case .Audio_Waveform:
		vals := e.spark_vals
		n := len(vals)
		if n == 0 { return }
		s := max(metrics(ctx).scale, 0.75)
		pad_x := math.round(3 * s)
		pad_y := math.round(4 * s)
		pw := rect_width(r) - pad_x * 2
		ph := rect_height(r) - pad_y * 2
		if pw <= 4 || ph <= 4 { return }
		cy := 0.5 * (r.y0 + r.y1)
		slot_w := pw / f32(n)
		gap := clamp(slot_w * 0.36, 1 * s, 3 * s)
		bw := max(slot_w - gap, 1.5 * s)
		rad := ctx.shape == .Square ? f32(0) : bw * 0.5
		prog := clamp(e.t0, 0, 1)
		for v, i in vals {
			amp := clamp(v, 0.04, 1.0)
			bh := max(amp * ph, 3 * s)
			bx0 := r.x0 + pad_x + f32(i) * slot_w + gap * 0.5
			ft := f32(i) / max(f32(n - 1), 1.0)
			c := ft <= prog ? e.color_a : e.color_b
			emit_solid_rect(ctx, renderer, {bx0, cy - bh * 0.5, bx0 + bw, cy + bh * 0.5}, c, c, c, c, {rad, rad, rad, rad})
		}
		if e.focused {
			px := math.round(r.x0 + pad_x + pw * prog)
			emit_solid_rect(ctx, renderer, {px - 1, r.y0 + 1, px + 1, r.y1 - 1}, e.color_c, e.color_c, e.color_c, e.color_c)
		}

	case .Line_Chart:
		vals := e.spark_vals
		n := len(vals)
		if n < 2 { return }
		s := max(metrics(ctx).scale, 0.75)
		pad_x := math.round(6 * s)
		pad_y := math.round(8 * s)
		pw := rect_width(r) - pad_x * 2
		ph := rect_height(r) - pad_y * 2
		if pw <= 4 || ph <= 4 { return }
		lo := e.t0
		hi := e.t1
		span := max(hi - lo, 1e-5)
		base_y := r.y1 - pad_y
		// Subtle horizontal gridlines
		for gi := 0; gi <= 3; gi += 1 {
			gy := math.round(r.y0 + pad_y + ph * (f32(gi) / 3.0))
			emit_solid_rect(ctx, renderer, {r.x0 + pad_x, gy, r.x1 - pad_x, gy + 1}, e.color_c, e.color_c, e.color_c, e.color_c)
		}
		lin_col := srgb_to_linear(e.color_a)
		if e.has_pill && e.top_color.a > 0.001 {
			lin_top := srgb_to_linear(e.top_color)
			lin_bot := srgb_to_linear(e.bot_color)
			for i := 0; i < n - 1; i += 1 {
				t0 := clamp((vals[i] - lo) / span, 0, 1)
				t1 := clamp((vals[i + 1] - lo) / span, 0, 1)
				x0 := r.x0 + pad_x + pw * (f32(i) / f32(n - 1))
				x1 := r.x0 + pad_x + pw * (f32(i + 1) / f32(n - 1))
				y0 := r.y0 + pad_y + ph * (1.0 - t0)
				y1 := r.y0 + pad_y + ph * (1.0 - t1)
				if base_y > min(y0, y1) + 0.1 {
					push_inst(ctx, renderer, Rect2D_Inst{
						dst          = {x0, y0, x1, base_y},
						colors       = {lin_top, lin_bot, lin_top, lin_bot},
						style_params = {0, 0.5, 5.0, y1 - y0},
					})
				}
			}
		}
		radius := max(e.t2, 1.5) * 0.5
		for i := 0; i < n - 1; i += 1 {
			t0 := clamp((vals[i] - lo) / span, 0, 1)
			t1 := clamp((vals[i + 1] - lo) / span, 0, 1)
			x0 := r.x0 + pad_x + pw * (f32(i) / f32(n - 1))
			x1 := r.x0 + pad_x + pw * (f32(i + 1) / f32(n - 1))
			y0 := r.y0 + pad_y + ph * (1.0 - t0)
			y1 := r.y0 + pad_y + ph * (1.0 - t1)
			push_inst(ctx, renderer, Rect2D_Inst{
				dst          = {x0, y0, x1, y1},
				colors       = {lin_col, lin_col, lin_col, lin_col},
				style_params = {radius, 0.6, 4.0, 0},
			})
		}
		if e.cursor >= 0 && e.cursor < n {
			ct := clamp((vals[e.cursor] - lo) / span, 0, 1)
			hx := r.x0 + pad_x + pw * (f32(e.cursor) / f32(n - 1))
			hy := r.y0 + pad_y + ph * (1.0 - ct)
			emit_solid_rect(ctx, renderer, {math.round(hx), r.y0 + pad_y, math.round(hx) + 1, base_y}, e.color_b, e.color_b, e.color_b, e.color_b)
			hr := max(4 * s, 3.0)
			emit_solid_rect(ctx, renderer, {hx - hr, hy - hr, hx + hr, hy + hr}, e.color_a, e.color_a, e.color_a, e.color_a, {hr, hr, hr, hr}, 0, 0.75)
		}
	}
}
