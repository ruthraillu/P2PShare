package config

import "core:crypto"
import "core:crypto/ed25519"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/windows"

Codec :: enum {
	Avc,
	Hevc,
	Auto,
}

Encoder_Backend :: enum {
	Auto,
	Nvenc,
	Amf,
	Qsv,
	Software,
}

Process_Priority :: enum {
	Above_Normal,
	Normal,
}

Language :: enum {
	Unset,
	English,
	Pt_Br,
}

Stream_Config :: struct {
	codec:                   Codec,
	encoder:                 Encoder_Backend,
	software_encode_threads: int, // 0 = "auto", 1..8
	software_decode_threads: int, // 0 = "auto", 1..8
	bitrate_kbps:            u32,
	fps:                     u32,
	width:                   u32,
	height:                  u32,
	show_cursor:             bool,
	log_per_frame:           bool,
	preview_interval_secs:   u32,
	nvenc_preset:            int,  // 0=p1 .. 6=p7
	nvenc_rc:                int,  // 0=cbr, 1=vbr
	nvenc_aq:                bool, // spatial-aq
	nvenc_multipass:         int,  // 0=disabled, 1=qres, 2=fullres
	amf_quality:             int,  // 0=speed, 1=balanced, 2=quality
	amf_rc:                  int,  // 0=cbr, 1=vbr_latency, 2=vbr_peak
	amf_preanalysis:         bool,
	qsv_preset:              int,  // 0=veryfast, 1=faster, 2=fast, 3=medium
	qsv_lookahead:           bool,
	sw_preset:               int,  // 0=ultrafast, 1=superfast, 2=veryfast, 3=faster, 4=fast
}

Stream_Preset :: struct {
	name:                    string,
	width:                   u32,
	height:                  u32,
	fps:                     u32,
	bitrate_kbps:            u32,
	codec:                   Codec,
	encoder:                 Encoder_Backend,
	nvenc_preset:            int,
	nvenc_rc:                int,
	nvenc_aq:                bool,
	nvenc_multipass:         int,
	amf_quality:             int,
	amf_rc:                  int,
	amf_preanalysis:         bool,
	qsv_preset:              int,
	qsv_lookahead:           bool,
	sw_preset:               int,
	software_encode_threads: int,
}

Audio_Config :: struct {
	enabled:            bool,
	bitrate_kbps:       u32,
	playback_buffer_ms: u32,
}

Playback_Config :: struct {
	buffer_ms: u32,
}

Audio_Exclusions :: struct {
	enabled:   bool,
	processes: [dynamic]string,
}

Share_Group :: struct {
	name:            string,
	processes:       [dynamic]string,
	audio_processes: [dynamic]string,
}

Theme_Config :: struct {
	background:   string,
	sidebar:      string,
	surface:      string,
	hover:        string,
	border:       string,
	text:         string,
	muted:        string,
	accent:       string,
	accent_text:  string,
	success:      string,
	danger:       string,
	video:        string,
	corner_style: string,
	active_theme:     string,
	contrast:         f32,
	color_format:     int,
	compact:          bool,
	semantic_outline: bool,
}

Rail_Mode :: enum {
	Hidden,
	Icon,
	Expanded,
}

Window_Config :: struct {
	width:        i32,
	height:       i32,
	x:            i32,
	y:            i32,
	has_position: bool,
	maximized:    bool,
	rail_mode:    Rail_Mode,
	rail_width:   i32,
}

Firewall_Config :: struct {
	executable: string,
	dismissed:  bool,
}

parse_rail_mode :: proc(s: string) -> Rail_Mode {
	switch strings.to_lower(strings.trim_space(s), context.temp_allocator) {
	case "icon", "icons", "collapsed": return .Icon
	case "expanded", "full", "open":   return .Expanded
	case:                              return .Hidden
	}
}

rail_mode_to_str :: proc(m: Rail_Mode) -> string {
	switch m {
	case .Icon:     return "icon"
	case .Expanded: return "expanded"
	case .Hidden:   return "hidden"
	}
	return "hidden"
}

CONFIG_VERSION_CURRENT :: u32(3)

App_Config :: struct {
	config_version:           u32,
	language:                 Language,
	logging_enabled:          bool,
	allow_remote_diagnostics: bool,
	hide_local_preview:       bool,
	username:                 string,
	avatar:                   string,
	volume_step_percent:      u8,
	process_priority:         Process_Priority,
	profile_setup_complete:   bool,
	signaling_url:            string,
	room_name:                string,
	last_update_check:        i64,
	theme:                    Theme_Config,
	stream:                   Stream_Config,
	audio:                    Audio_Config,
	playback:                 Playback_Config,
	audio_exclusions:         Audio_Exclusions,
	share_groups:             [dynamic]Share_Group,
	stream_presets:           [dynamic]Stream_Preset,
	window:                   Window_Config,
	firewall:                 Firewall_Config,
}

Identity :: struct {
	seed:      [32]u8,
	priv_key:  ed25519.Private_Key,
	pub_bytes: [32]u8,
	peer_id:   string,
}

default_theme :: proc(allocator := context.allocator) -> Theme_Config {
	return Theme_Config{
		background       = strings.clone("#0D0D0F", allocator),
		sidebar          = strings.clone("#17171A", allocator),
		surface          = strings.clone("#1F1F21", allocator),
		hover            = strings.clone("#262628", allocator),
		border           = strings.clone("#2E2E31", allocator),
		text             = strings.clone("#B1B1B3", allocator),
		muted            = strings.clone("#9C9C9E", allocator),
		accent           = strings.clone("#8A8A8A", allocator),
		accent_text      = strings.clone("#0D0D0F", allocator),
		success          = strings.clone("#64D372", allocator),
		danger           = strings.clone("#ED4952", allocator),
		video            = strings.clone("#0D0D0F", allocator),
		corner_style     = strings.clone("square", allocator),
		active_theme     = strings.clone("", allocator),
		contrast         = 0.55,
		color_format     = 0,
		compact          = true,
		semantic_outline = true,
	}
}

default_share_groups :: proc(allocator := context.allocator) -> [dynamic]Share_Group {
	groups := make([dynamic]Share_Group, allocator)
	lol := Share_Group{
		name            = strings.clone("League of Legends", allocator),
		processes       = make([dynamic]string, allocator),
		audio_processes = make([dynamic]string, allocator),
	}
	append(&lol.processes, strings.clone("League of Legends.exe", allocator))
	append(&lol.processes, strings.clone("LeagueClientUx.exe", allocator))
	append(&lol.audio_processes, strings.clone("RiotClientServices.exe", allocator))
	append(&groups, lol)
	return groups
}

default_stream_presets :: proc(allocator := context.allocator) -> [dynamic]Stream_Preset {
	presets := make([dynamic]Stream_Preset, allocator)
	append(&presets, Stream_Preset{
		name                    = strings.clone("Balanced", allocator),
		width                   = 1920,
		height                  = 1080,
		fps                     = 60,
		bitrate_kbps            = 8000,
		codec                   = .Avc,
		encoder                 = .Auto,
		sw_preset               = 2,
		software_encode_threads = 2,
	})
	append(&presets, Stream_Preset{
		name                    = strings.clone("Performance", allocator),
		width                   = 1280,
		height                  = 720,
		fps                     = 60,
		bitrate_kbps            = 4000,
		codec                   = .Avc,
		encoder                 = .Auto,
		sw_preset               = 1,
		software_encode_threads = 2,
	})
	append(&presets, Stream_Preset{
		name                    = strings.clone("Quality", allocator),
		width                   = 2560,
		height                  = 1440,
		fps                     = 60,
		bitrate_kbps            = 16000,
		codec                   = .Hevc,
		encoder                 = .Auto,
		sw_preset               = 2,
		software_encode_threads = 2,
	})
	append(&presets, Stream_Preset{
		name                    = strings.clone("Text & Browser", allocator),
		width                   = 0,
		height                  = 0,
		fps                     = 30,
		bitrate_kbps            = 10000,
		codec                   = .Auto,
		encoder                 = .Auto,
		nvenc_preset            = 3,
		nvenc_rc                = 0,
		nvenc_aq                = true,
		amf_quality             = 2,
		amf_rc                  = 0,
		amf_preanalysis         = true,
		qsv_preset              = 2,
		sw_preset               = 3,
		software_encode_threads = 2,
	})
	return presets
}

destroy_stream_preset :: proc(p: ^Stream_Preset, allocator := context.allocator) {
	delete(p.name, allocator)
	p.name = ""
}

reset_encoder_defaults :: proc(s: ^Stream_Config, enc: Encoder_Backend) {
	if s == nil { return }
	switch enc {
	case .Nvenc:
		s.nvenc_preset = 0
		s.nvenc_rc = 0
		s.nvenc_aq = false
		s.nvenc_multipass = 0
	case .Amf:
		s.amf_quality = 0
		s.amf_rc = 0
		s.amf_preanalysis = false
	case .Qsv:
		s.qsv_preset = 0
		s.qsv_lookahead = false
	case .Software:
		s.sw_preset = 2
		s.software_encode_threads = 2
	case .Auto:
		s.nvenc_preset = 0
		s.nvenc_rc = 0
		s.nvenc_aq = false
		s.nvenc_multipass = 0
		s.amf_quality = 0
		s.amf_rc = 0
		s.amf_preanalysis = false
		s.qsv_preset = 0
		s.qsv_lookahead = false
		s.sw_preset = 2
		s.software_encode_threads = 2
	}
}

apply_stream_preset :: proc(s: ^Stream_Config, p: Stream_Preset) {
	if s == nil { return }
	s.width = p.width
	s.height = p.height
	s.fps = p.fps
	s.bitrate_kbps = p.bitrate_kbps
	s.codec = p.codec
	s.encoder = p.encoder
	s.nvenc_preset = clamp(p.nvenc_preset, 0, 6)
	s.nvenc_rc = clamp(p.nvenc_rc, 0, 1)
	s.nvenc_aq = p.nvenc_aq
	s.nvenc_multipass = clamp(p.nvenc_multipass, 0, 2)
	s.amf_quality = clamp(p.amf_quality, 0, 2)
	s.amf_rc = clamp(p.amf_rc, 0, 2)
	s.amf_preanalysis = p.amf_preanalysis
	s.qsv_preset = clamp(p.qsv_preset, 0, 3)
	s.qsv_lookahead = p.qsv_lookahead
	s.sw_preset = clamp(p.sw_preset, 0, 4)
	s.software_encode_threads = clamp(p.software_encode_threads, 0, 8)
}

capture_stream_preset :: proc(name: string, s: Stream_Config, allocator := context.allocator) -> Stream_Preset {
	return Stream_Preset{
		name                    = strings.clone(name, allocator),
		width                   = s.width,
		height                  = s.height,
		fps                     = s.fps,
		bitrate_kbps            = s.bitrate_kbps,
		codec                   = s.codec,
		encoder                 = s.encoder,
		nvenc_preset            = s.nvenc_preset,
		nvenc_rc                = s.nvenc_rc,
		nvenc_aq                = s.nvenc_aq,
		nvenc_multipass         = s.nvenc_multipass,
		amf_quality             = s.amf_quality,
		amf_rc                  = s.amf_rc,
		amf_preanalysis         = s.amf_preanalysis,
		qsv_preset              = s.qsv_preset,
		qsv_lookahead           = s.qsv_lookahead,
		sw_preset               = s.sw_preset,
		software_encode_threads = s.software_encode_threads,
	}
}

stream_preset_matches :: proc(p: Stream_Preset, s: Stream_Config) -> bool {
	return p.width == s.width &&
		p.height == s.height &&
		p.fps == s.fps &&
		p.bitrate_kbps == s.bitrate_kbps &&
		p.codec == s.codec &&
		p.encoder == s.encoder &&
		p.nvenc_preset == s.nvenc_preset &&
		p.nvenc_rc == s.nvenc_rc &&
		p.nvenc_aq == s.nvenc_aq &&
		p.nvenc_multipass == s.nvenc_multipass &&
		p.amf_quality == s.amf_quality &&
		p.amf_rc == s.amf_rc &&
		p.amf_preanalysis == s.amf_preanalysis &&
		p.qsv_preset == s.qsv_preset &&
		p.qsv_lookahead == s.qsv_lookahead &&
		p.sw_preset == s.sw_preset &&
		p.software_encode_threads == s.software_encode_threads
}

default_config :: proc(allocator := context.allocator) -> App_Config {
	ex := Audio_Exclusions{
		enabled   = true,
		processes = make([dynamic]string, allocator),
	}
	append(&ex.processes, strings.clone("discord.exe", allocator))
	append(&ex.processes, strings.clone("serein.exe", allocator))

	return App_Config{
		config_version           = CONFIG_VERSION_CURRENT,
		language                 = .Unset,
		logging_enabled          = true,
		allow_remote_diagnostics = true,
		hide_local_preview       = false,
		username                 = strings.clone("", allocator),
		avatar                   = strings.clone("", allocator),
		volume_step_percent      = 2,
		process_priority         = .Above_Normal,
		profile_setup_complete   = false,
		signaling_url            = strings.clone("", allocator),
		room_name                = strings.clone("", allocator),
		theme                    = default_theme(allocator),
		stream = {
			codec                   = .Avc,
			encoder                 = .Auto,
			software_encode_threads = 2,
			software_decode_threads = 0,
			bitrate_kbps            = 8000,
			fps                     = 60,
			width                   = 1920,
			height                  = 1080,
			show_cursor             = true,
			log_per_frame           = false,
			preview_interval_secs   = 10,
			sw_preset               = 2,
		},
		audio = {
			enabled            = true,
			bitrate_kbps       = 192,
			playback_buffer_ms = 30,
		},
		playback = {
			buffer_ms = 0,
		},
		audio_exclusions = ex,
		share_groups     = default_share_groups(allocator),
		stream_presets   = default_stream_presets(allocator),
		window = {
			width        = 1200,
			height       = 760,
			x            = 0,
			y            = 0,
			has_position = false,
			maximized    = false,
			rail_mode    = .Expanded,
			rail_width   = 202,
		},
	}
}

destroy_share_group :: proc(g: ^Share_Group, allocator := context.allocator) {
	delete(g.name, allocator)
	for s in g.processes { delete(s, allocator) }
	delete(g.processes)
	for s in g.audio_processes { delete(s, allocator) }
	delete(g.audio_processes)
}

destroy_theme :: proc(t: ^Theme_Config, allocator := context.allocator) {
	delete(t.background, allocator)
	delete(t.sidebar, allocator)
	delete(t.surface, allocator)
	delete(t.hover, allocator)
	delete(t.border, allocator)
	delete(t.text, allocator)
	delete(t.muted, allocator)
	delete(t.accent, allocator)
	delete(t.accent_text, allocator)
	delete(t.success, allocator)
	delete(t.danger, allocator)
	delete(t.video, allocator)
	delete(t.corner_style, allocator)
	delete(t.active_theme, allocator)
}

destroy_config :: proc(c: ^App_Config, allocator := context.allocator) {
	if c == nil { return }
	delete(c.username, allocator)
	delete(c.avatar, allocator)
	delete(c.signaling_url, allocator)
	delete(c.room_name, allocator)
	delete(c.firewall.executable, allocator)
	destroy_theme(&c.theme, allocator)
	for s in c.audio_exclusions.processes { delete(s, allocator) }
	delete(c.audio_exclusions.processes)
	for &g in c.share_groups { destroy_share_group(&g, allocator) }
	delete(c.share_groups)
	for &sp in c.stream_presets { destroy_stream_preset(&sp, allocator) }
	delete(c.stream_presets)
	c^ = {}
}

exe_dir :: proc(allocator := context.allocator) -> (string, bool) {
	buf: [windows.MAX_PATH]u16
	n := windows.GetModuleFileNameW(nil, &buf[0], u32(len(buf)))
	if n == 0 || n >= u32(len(buf)) {
		return "", false
	}
	full, err := windows.utf16_to_utf8(buf[:n], context.temp_allocator)
	if err != nil {
		return "", false
	}
	dir := strings.clone(filepath.dir(full), allocator)
	return dir, true
}

data_dir_for_base :: proc(base_dir: string, allocator := context.allocator) -> string {
	res, _ := filepath.join({base_dir, "data"}, allocator)
	return res
}

identity_path_for_base :: proc(base_dir: string, allocator := context.allocator) -> string {
	data := data_dir_for_base(base_dir, context.temp_allocator)
	res, _ := filepath.join({data, "identity.key"}, allocator)
	return res
}

config_path_for_base :: proc(base_dir: string, allocator := context.allocator) -> string {
	res, _ := filepath.join({base_dir, "config.toml"}, allocator)
	return res
}

room_cache_path_for_base :: proc(base_dir: string, allocator := context.allocator) -> string {
	data := data_dir_for_base(base_dir, context.temp_allocator)
	res, _ := filepath.join({data, "identity.cloudflare-room.json"}, allocator)
	return res
}

hex_encode :: proc(data: []u8, allocator := context.allocator) -> string {
	hex_digits := "0123456789abcdef"
	buf := make([]u8, len(data) * 2, allocator)
	for b, i in data {
		buf[i * 2 + 0] = hex_digits[b >> 4]
		buf[i * 2 + 1] = hex_digits[b & 0x0f]
	}
	return string(buf)
}

load_or_create_identity :: proc(path: string, allocator := context.allocator) -> (id: Identity, ok: bool) {
	raw, err := os.read_entire_file(path, context.temp_allocator)
	if err == nil && len(raw) == 32 {
		copy(id.seed[:], raw)
	} else if err == nil {
		return {}, false
	} else {
		crypto.rand_bytes(id.seed[:])
		parent := filepath.dir(path)
		if len(parent) > 0 && parent != "." {
			_ = os.make_directory_all(parent)
		}
		if werr := os.write_entire_file(path, id.seed[:]); werr != nil {
			return {}, false
		}
	}

	if !ed25519.private_key_set_bytes(&id.priv_key, id.seed[:]) {
		return {}, false
	}
	ed25519.private_key_public_bytes(&id.priv_key, id.pub_bytes[:])
	id.peer_id = hex_encode(id.pub_bytes[:], allocator)
	return id, true
}

identity_destroy :: proc(id: ^Identity, allocator := context.allocator) {
	if id == nil { return }
	ed25519.private_key_clear(&id.priv_key)
	crypto.zero_explicit(&id.seed[0], len(id.seed))
	delete(id.peer_id, allocator)
	id^ = {}
}

@(private)
strip_toml_comment :: proc(s: string) -> string {
	in_dq := false
	in_sq := false
	escaped := false
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		if in_dq {
			if escaped {
				escaped = false
			} else if c == '\\' {
				escaped = true
			} else if c == '"' {
				in_dq = false
			}
		} else if in_sq {
			if c == '\'' {
				in_sq = false
			}
		} else {
			if c == '"' {
				in_dq = true
			} else if c == '\'' {
				in_sq = true
			} else if c == '#' {
				return strings.trim_space(s[:i])
			}
		}
	}
	return strings.trim_space(s)
}

@(private)
parse_toml_string :: proc(raw: string, allocator := context.allocator) -> (string, bool) {
	s := strings.trim_space(raw)
	if len(s) >= 2 && s[0] == '\'' && s[len(s)-1] == '\'' {
		return strings.clone(s[1:len(s)-1], allocator), true
	}
	if len(s) >= 2 && s[0] == '"' && s[len(s)-1] == '"' {
		inner := s[1:len(s)-1]
		b := strings.builder_make(0, len(inner), allocator)
		for i := 0; i < len(inner); i += 1 {
			c := inner[i]
			if c == '\\' && i + 1 < len(inner) {
				i += 1
				switch inner[i] {
				case 'n':  strings.write_byte(&b, '\n')
				case 'r':  strings.write_byte(&b, '\r')
				case 't':  strings.write_byte(&b, '\t')
				case '\\': strings.write_byte(&b, '\\')
				case '"':  strings.write_byte(&b, '"')
				case:      strings.write_byte(&b, inner[i])
				}
			} else {
				strings.write_byte(&b, c)
			}
		}
		return strings.to_string(b), true
	}
	return "", false
}

@(private)
parse_toml_string_array :: proc(raw: string, out: ^[dynamic]string, allocator := context.allocator) -> bool {
	s := strings.trim_space(raw)
	if len(s) < 2 || s[0] != '[' || s[len(s)-1] != ']' {
		return false
	}
	for old in out^ { delete(old, allocator) }
	clear(out)

	inner := strings.trim_space(s[1:len(s)-1])
	if len(inner) == 0 {
		return true
	}

	i := 0
	for i < len(inner) {
		for i < len(inner) && (inner[i] == ' ' || inner[i] == '\t' || inner[i] == ',') {
			i += 1
		}
		if i >= len(inner) { break }
		q := inner[i]
		if q != '"' && q != '\'' {
			return false
		}
		start := i
		i += 1
		escaped := false
		for i < len(inner) {
			c := inner[i]
			if q == '"' && escaped {
				escaped = false
			} else if q == '"' && c == '\\' {
				escaped = true
			} else if c == q {
				i += 1
				break
			}
			i += 1
		}
		item, ok := parse_toml_string(inner[start:i], allocator)
		if !ok {
			return false
		}
		append(out, item)
	}
	return true
}

@(private)
assign_string :: proc(dst: ^string, raw: string, allocator := context.allocator) -> bool {
	v, ok := parse_toml_string(raw, allocator)
	if !ok { return false }
	delete(dst^, allocator)
	dst^ = v
	return true
}

@(private)
parse_bool :: proc(raw: string) -> (bool, bool) {
	s := strings.trim_space(raw)
	if s == "true"  { return true, true }
	if s == "false" { return false, true }
	return false, false
}

@(private)
parse_thread_count :: proc(raw: string) -> (int, bool) {
	s := strings.trim_space(raw)
	if str, ok := parse_toml_string(s, context.temp_allocator); ok {
		if str == "auto" { return 0, true }
		return 0, false
	}
	if n, ok := strconv.parse_int(s); ok && n >= 1 && n <= 8 {
		return n, true
	}
	return 0, false
}

parse_toml :: proc(text: string, allocator := context.allocator) -> (cfg: App_Config, upgraded: bool, ok: bool) {
	cfg, upgraded, _, ok = parse_toml_ex(text, allocator)
	return cfg, upgraded, ok
}

@(private)
parse_toml_ex :: proc(text: string, allocator := context.allocator) -> (cfg: App_Config, upgraded: bool, migrated_legacy: bool, ok: bool) {
	cfg = default_config(allocator)
	cfg.config_version = 0
	if len(text) > 32768 {
		destroy_config(&cfg, allocator)
		return {}, false, false, false
	}

	body := text
	if strings.has_prefix(body, "\xef\xbb\xbf") {
		body = body[3:]
	}

	Section :: enum {
		Root,
		Stream,
		Audio,
		Playback,
		Audio_Exclusions,
		Theme,
		Window,
		Firewall,
		Share_Group,
		Stream_Preset_Sec,
		Other,
	}

	section := Section.Root
	saw_share_groups := false
	saw_stream_presets := false
	has_win_x := false
	has_win_y := false
	has_audio_procs := make([dynamic]bool, context.temp_allocator)
	lines := strings.split_lines(body, context.temp_allocator)

	// Accumulate multiline [...] arrays if present cleanly.
	idx := 0
	for idx < len(lines) {
		line := strip_toml_comment(lines[idx])
		idx += 1
		if len(line) == 0 { continue }

		if strings.has_prefix(line, "[[") && strings.has_suffix(line, "]]") {
			name := strings.trim_space(line[2:len(line)-2])
			if name == "share_groups" {
				if !saw_share_groups {
					for &g in cfg.share_groups { destroy_share_group(&g, allocator) }
					clear(&cfg.share_groups)
					saw_share_groups = true
				}
				append(&cfg.share_groups, Share_Group{
					name            = strings.clone("", allocator),
					processes       = make([dynamic]string, allocator),
					audio_processes = make([dynamic]string, allocator),
				})
				append(&has_audio_procs, false)
				section = .Share_Group
			} else if name == "stream_presets" {
				if !saw_stream_presets {
					for &sp in cfg.stream_presets { destroy_stream_preset(&sp, allocator) }
					clear(&cfg.stream_presets)
					saw_stream_presets = true
				}
				append(&cfg.stream_presets, Stream_Preset{
					name                    = strings.clone("", allocator),
					width                   = 1920,
					height                  = 1080,
					fps                     = 60,
					bitrate_kbps            = 8000,
					codec                   = .Avc,
					encoder                 = .Auto,
					sw_preset               = 2,
					software_encode_threads = 2,
				})
				section = .Stream_Preset_Sec
			} else {
				section = .Other
			}
			continue
		}

		if strings.has_prefix(line, "[") && strings.has_suffix(line, "]") {
			name := strings.trim_space(line[1:len(line)-1])
			switch name {
			case "stream":           section = .Stream
			case "audio":            section = .Audio
			case "playback":         section = .Playback
			case "audio_exclusions": section = .Audio_Exclusions
			case "theme":            section = .Theme
			case "window":           section = .Window
			case "firewall":         section = .Firewall
			case:                    section = .Other
			}
			continue
		}

		eq := strings.index_byte(line, '=')
		if eq < 0 { continue }
		key := strings.trim_space(line[:eq])
		val_b := strings.builder_make(0, len(line) - eq, context.temp_allocator)
		strings.write_string(&val_b, strings.trim_space(line[eq+1:]))
		val_str := strings.to_string(val_b)
		if strings.has_prefix(val_str, "[") && !strings.has_suffix(val_str, "]") {
			for idx < len(lines) {
				next_line := strip_toml_comment(lines[idx])
				idx += 1
				if len(next_line) == 0 { continue }
				strings.write_byte(&val_b, ' ')
				strings.write_string(&val_b, next_line)
				val_str = strings.to_string(val_b)
				if strings.has_suffix(val_str, "]") { break }
			}
		}

		switch section {
		case .Root:
			switch key {
			case "config_version":
				if n, nok := strconv.parse_u64(val_str); nok { cfg.config_version = u32(n) }
			case "language":
				if v, vok := parse_toml_string(val_str, context.temp_allocator); vok {
					if v == "pt-BR" { cfg.language = .Pt_Br } else if v == "en" { cfg.language = .English }
				}
			case "logging_enabled":
				if b, bok := parse_bool(val_str); bok { cfg.logging_enabled = b }
			case "allow_remote_diagnostics":
				if b, bok := parse_bool(val_str); bok { cfg.allow_remote_diagnostics = b }
			case "hide_local_preview":
				if b, bok := parse_bool(val_str); bok { cfg.hide_local_preview = b }
			case "username":
				_ = assign_string(&cfg.username, val_str, allocator)
			case "avatar":
				_ = assign_string(&cfg.avatar, val_str, allocator)
			case "volume_step_percent":
				if n, nok := strconv.parse_u64(val_str); nok && n >= 1 && n <= 100 { cfg.volume_step_percent = u8(n) }
			case "process_priority":
				if v, vok := parse_toml_string(val_str, context.temp_allocator); vok {
					cfg.process_priority = v == "normal" ? .Normal : .Above_Normal
				}
			case "profile_setup_complete":
				if b, bok := parse_bool(val_str); bok { cfg.profile_setup_complete = b }
			case "signaling_url":
				_ = assign_string(&cfg.signaling_url, val_str, allocator)
			case "room_name":
				_ = assign_string(&cfg.room_name, val_str, allocator)
			case "last_update_check":
				if n, nok := strconv.parse_i64(val_str); nok && n >= 0 { cfg.last_update_check = n }
			}
		case .Stream:
			switch key {
			case "codec":
				if v, vok := parse_toml_string(val_str, context.temp_allocator); vok {
					switch v {
					case "hevc": cfg.stream.codec = .Hevc
					case "auto": cfg.stream.codec = .Auto
					case:        cfg.stream.codec = .Avc
					}
				}
			case "encoder":
				if v, vok := parse_toml_string(val_str, context.temp_allocator); vok {
					switch v {
					case "nvenc":    cfg.stream.encoder = .Nvenc
					case "amf":      cfg.stream.encoder = .Amf
					case "qsv":      cfg.stream.encoder = .Qsv
					case "software": cfg.stream.encoder = .Software
					case:            cfg.stream.encoder = .Auto
					}
				}
			case "software_encode_threads":
				if t, tok := parse_thread_count(val_str); tok { cfg.stream.software_encode_threads = t }
			case "software_decode_threads":
				if t, tok := parse_thread_count(val_str); tok { cfg.stream.software_decode_threads = t }
			case "bitrate_kbps":
				if n, nok := strconv.parse_u64(val_str); nok && n >= 100 && n <= 50000 { cfg.stream.bitrate_kbps = u32(n) }
			case "fps":
				if n, nok := strconv.parse_u64(val_str); nok && n >= 1 && n <= 120 { cfg.stream.fps = u32(n) }
			case "width":
				if n, nok := strconv.parse_u64(val_str); nok && (n == 0 || (n >= 64 && n <= 3840)) { cfg.stream.width = u32(n) }
			case "height":
				if n, nok := strconv.parse_u64(val_str); nok && (n == 0 || (n >= 64 && n <= 3840)) { cfg.stream.height = u32(n) }
			case "show_cursor":
				if b, bok := parse_bool(val_str); bok { cfg.stream.show_cursor = b }
			case "log_per_frame":
				if b, bok := parse_bool(val_str); bok { cfg.stream.log_per_frame = b }
			case "preview_interval_secs":
				if n, nok := strconv.parse_u64(val_str); nok && n >= 10 && n <= 60 { cfg.stream.preview_interval_secs = u32(n) }
			case "nvenc_preset":
				if n, nok := strconv.parse_i64(val_str); nok { cfg.stream.nvenc_preset = clamp(int(n), 0, 6) }
			case "nvenc_rc":
				if n, nok := strconv.parse_i64(val_str); nok { cfg.stream.nvenc_rc = clamp(int(n), 0, 1) }
			case "nvenc_aq":
				if b, bok := parse_bool(val_str); bok { cfg.stream.nvenc_aq = b }
			case "nvenc_multipass":
				if n, nok := strconv.parse_i64(val_str); nok { cfg.stream.nvenc_multipass = clamp(int(n), 0, 2) }
			case "amf_quality":
				if n, nok := strconv.parse_i64(val_str); nok { cfg.stream.amf_quality = clamp(int(n), 0, 2) }
			case "amf_rc":
				if n, nok := strconv.parse_i64(val_str); nok { cfg.stream.amf_rc = clamp(int(n), 0, 2) }
			case "amf_preanalysis":
				if b, bok := parse_bool(val_str); bok { cfg.stream.amf_preanalysis = b }
			case "qsv_preset":
				if n, nok := strconv.parse_i64(val_str); nok { cfg.stream.qsv_preset = clamp(int(n), 0, 3) }
			case "qsv_lookahead":
				if b, bok := parse_bool(val_str); bok { cfg.stream.qsv_lookahead = b }
			case "sw_preset":
				if n, nok := strconv.parse_i64(val_str); nok { cfg.stream.sw_preset = clamp(int(n), 0, 4) }
			}
		case .Audio:
			switch key {
			case "enabled":
				if b, bok := parse_bool(val_str); bok { cfg.audio.enabled = b }
			case "bitrate_kbps":
				if n, nok := strconv.parse_u64(val_str); nok && n >= 64 && n <= 512 { cfg.audio.bitrate_kbps = u32(n) }
			case "playback_buffer_ms":
				if n, nok := strconv.parse_u64(val_str); nok && n >= 10 && n <= 100 { cfg.audio.playback_buffer_ms = u32(n) }
			}
		case .Playback:
			if key == "buffer_ms" {
				if n, nok := strconv.parse_u64(val_str); nok && n <= 1000 { cfg.playback.buffer_ms = u32(n) }
			}
		case .Audio_Exclusions:
			if key == "enabled" {
				if b, bok := parse_bool(val_str); bok { cfg.audio_exclusions.enabled = b }
			} else if key == "processes" {
				_ = parse_toml_string_array(val_str, &cfg.audio_exclusions.processes, allocator)
			}
		case .Theme:
			switch key {
			case "background":  _ = assign_string(&cfg.theme.background, val_str, allocator)
			case "sidebar":     _ = assign_string(&cfg.theme.sidebar, val_str, allocator)
			case "surface":     _ = assign_string(&cfg.theme.surface, val_str, allocator)
			case "hover":       _ = assign_string(&cfg.theme.hover, val_str, allocator)
			case "border":      _ = assign_string(&cfg.theme.border, val_str, allocator)
			case "text":        _ = assign_string(&cfg.theme.text, val_str, allocator)
			case "muted":       _ = assign_string(&cfg.theme.muted, val_str, allocator)
			case "accent":      _ = assign_string(&cfg.theme.accent, val_str, allocator)
			case "accent_text": _ = assign_string(&cfg.theme.accent_text, val_str, allocator)
			case "success":     _ = assign_string(&cfg.theme.success, val_str, allocator)
			case "danger":       _ = assign_string(&cfg.theme.danger, val_str, allocator)
			case "video":        _ = assign_string(&cfg.theme.video, val_str, allocator)
			case "corner_style": _ = assign_string(&cfg.theme.corner_style, val_str, allocator)
			case "active_theme": _ = assign_string(&cfg.theme.active_theme, val_str, allocator)
			case "contrast":
				if f, fok := strconv.parse_f32(val_str); fok { cfg.theme.contrast = clamp(f, 0.30, 1.00) }
			case "color_format":
				if n, nok := strconv.parse_i64(val_str); nok { cfg.theme.color_format = clamp(int(n), 0, 5) }
			case "compact":
				if b, bok := parse_bool(val_str); bok { cfg.theme.compact = b }
			case "semantic_outline":
				if b, bok := parse_bool(val_str); bok { cfg.theme.semantic_outline = b }
			}
		case .Window:
			switch key {
			case "width":
				if n, nok := strconv.parse_i64(val_str); nok && n >= 840 && n <= 16384 {
					cfg.window.width = i32(n)
				}
			case "height":
				if n, nok := strconv.parse_i64(val_str); nok && n >= 560 && n <= 16384 {
					cfg.window.height = i32(n)
				}
			case "x":
				if n, nok := strconv.parse_i64(val_str); nok && n >= -32768 && n <= 32768 {
					cfg.window.x = i32(n)
					has_win_x = true
				}
			case "y":
				if n, nok := strconv.parse_i64(val_str); nok && n >= -32768 && n <= 32768 {
					cfg.window.y = i32(n)
					has_win_y = true
				}
			case "maximized":
				if b, bok := parse_bool(val_str); bok {
					cfg.window.maximized = b
				}
			case "rail_mode":
				cfg.window.rail_mode = parse_rail_mode(strings.trim(val_str, "\"'"))
			case "rail_width":
				if n, nok := strconv.parse_i64(val_str); nok && n >= 150 && n <= 420 {
					cfg.window.rail_width = i32(n)
				}
			}
		case .Firewall:
			switch key {
			case "executable":
				_ = assign_string(&cfg.firewall.executable, val_str, allocator)
			case "dismissed":
				if b, bok := parse_bool(val_str); bok { cfg.firewall.dismissed = b }
			}
		case .Share_Group:
			gi := len(cfg.share_groups) - 1
			if gi >= 0 {
				g := &cfg.share_groups[gi]
				switch key {
				case "name":
					_ = assign_string(&g.name, val_str, allocator)
				case "processes":
					_ = parse_toml_string_array(val_str, &g.processes, allocator)
				case "audio_processes":
					if parse_toml_string_array(val_str, &g.audio_processes, allocator) {
						has_audio_procs[gi] = true
					}
				}
			}
		case .Stream_Preset_Sec:
			pi := len(cfg.stream_presets) - 1
			if pi >= 0 {
				sp := &cfg.stream_presets[pi]
				switch key {
				case "name":
					_ = assign_string(&sp.name, val_str, allocator)
				case "width":
					if n, nok := strconv.parse_u64(val_str); nok && (n == 0 || (n >= 64 && n <= 3840)) { sp.width = u32(n) }
				case "height":
					if n, nok := strconv.parse_u64(val_str); nok && (n == 0 || (n >= 64 && n <= 3840)) { sp.height = u32(n) }
				case "fps":
					if n, nok := strconv.parse_u64(val_str); nok && n >= 1 && n <= 120 { sp.fps = u32(n) }
				case "bitrate_kbps":
					if n, nok := strconv.parse_u64(val_str); nok && n >= 100 && n <= 50000 { sp.bitrate_kbps = u32(n) }
				case "codec":
					if v, vok := parse_toml_string(val_str, context.temp_allocator); vok {
						switch v {
						case "hevc": sp.codec = .Hevc
						case "auto": sp.codec = .Auto
						case:        sp.codec = .Avc
						}
					}
				case "encoder":
					if v, vok := parse_toml_string(val_str, context.temp_allocator); vok {
						switch v {
						case "nvenc":    sp.encoder = .Nvenc
						case "amf":      sp.encoder = .Amf
						case "qsv":      sp.encoder = .Qsv
						case "software": sp.encoder = .Software
						case:            sp.encoder = .Auto
						}
					}
				case "nvenc_preset":    if n, nok := strconv.parse_i64(val_str); nok { sp.nvenc_preset = clamp(int(n), 0, 6) }
				case "nvenc_rc":        if n, nok := strconv.parse_i64(val_str); nok { sp.nvenc_rc = clamp(int(n), 0, 1) }
				case "nvenc_aq":        if b, bok := parse_bool(val_str); bok { sp.nvenc_aq = b }
				case "nvenc_multipass": if n, nok := strconv.parse_i64(val_str); nok { sp.nvenc_multipass = clamp(int(n), 0, 2) }
				case "amf_quality":     if n, nok := strconv.parse_i64(val_str); nok { sp.amf_quality = clamp(int(n), 0, 2) }
				case "amf_rc":          if n, nok := strconv.parse_i64(val_str); nok { sp.amf_rc = clamp(int(n), 0, 2) }
				case "amf_preanalysis": if b, bok := parse_bool(val_str); bok { sp.amf_preanalysis = b }
				case "qsv_preset":      if n, nok := strconv.parse_i64(val_str); nok { sp.qsv_preset = clamp(int(n), 0, 3) }
				case "qsv_lookahead":   if b, bok := parse_bool(val_str); bok { sp.qsv_lookahead = b }
				case "sw_preset":       if n, nok := strconv.parse_i64(val_str); nok { sp.sw_preset = clamp(int(n), 0, 4) }
				case "software_encode_threads":
					if t, tok := parse_thread_count(val_str); tok { sp.software_encode_threads = t }
				}
			}
		case .Other:
		}
	}

	if has_win_x && has_win_y {
		cfg.window.has_position = true
	}

	// Preserve legacy League of Legends upgrade: inject RiotClientServices.exe when audio_processes key was absent.
	if saw_share_groups {
		for &g, gi in cfg.share_groups {
			if g.name == "League of Legends" &&
				len(g.processes) == 2 &&
				strings.equal_fold(g.processes[0], "League of Legends.exe") &&
				strings.equal_fold(g.processes[1], "LeagueClientUx.exe") &&
				!has_audio_procs[gi] &&
				len(g.audio_processes) == 0 {
				append(&g.audio_processes, strings.clone("RiotClientServices.exe", allocator))
				upgraded = true
			}
		}
	}

	if cfg.config_version < 2 {
		destroy_theme(&cfg.theme, allocator)
		cfg.theme = default_theme(allocator)
		migrated_legacy = true
	}

	if cfg.config_version < 3 {
		// v3: Video bitrate uses integer Mbps steps (1..50 Mbps); reset older configs to 8 Mbps default.
		cfg.stream.bitrate_kbps = 8000
		for &sp in cfg.stream_presets {
			if sp.bitrate_kbps < 1000 || sp.bitrate_kbps > 50000 || sp.bitrate_kbps % 1000 != 0 {
				mbps := clamp(int((sp.bitrate_kbps + 500) / 1000), 1, 50)
				sp.bitrate_kbps = u32(mbps) * 1000
			}
		}
	}

	if cfg.config_version < CONFIG_VERSION_CURRENT {
		cfg.config_version = CONFIG_VERSION_CURRENT
		upgraded = true
	}

	// Always normalize stream.bitrate_kbps to clean integer Mbps (1000..50000).
	if cfg.stream.bitrate_kbps < 1000 || cfg.stream.bitrate_kbps > 50000 || cfg.stream.bitrate_kbps % 1000 != 0 {
		mbps := clamp(int((cfg.stream.bitrate_kbps + 500) / 1000), 1, 50)
		if cfg.stream.bitrate_kbps < 500 {
			mbps = 8
		}
		cfg.stream.bitrate_kbps = u32(mbps) * 1000
		upgraded = true
	}

	return cfg, upgraded, migrated_legacy, true
}

@(private)
write_toml_quoted :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i := 0; i < len(s); i += 1 {
		switch s[i] {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case:      strings.write_byte(b, s[i])
		}
	}
	strings.write_byte(b, '"')
}

@(private)
write_toml_array :: proc(b: ^strings.Builder, items: []string) {
	strings.write_byte(b, '[')
	for item, idx in items {
		if idx > 0 { strings.write_string(b, ", ") }
		write_toml_quoted(b, item)
	}
	strings.write_byte(b, ']')
}

serialize_toml :: proc(c: ^App_Config, allocator := context.allocator) -> string {
	b := strings.builder_make(0, 2048, allocator)
	ver := c.config_version == 0 ? CONFIG_VERSION_CURRENT : c.config_version
	fmt.sbprintf(&b, "config_version = %d\n", ver)
	if c.language == .Pt_Br {
		strings.write_string(&b, "language = \"pt-BR\"\n")
	} else if c.language == .English {
		strings.write_string(&b, "language = \"en\"\n")
	}
	fmt.sbprintf(&b, "logging_enabled = %v\n", c.logging_enabled)
	fmt.sbprintf(&b, "allow_remote_diagnostics = %v\n", c.allow_remote_diagnostics)
	fmt.sbprintf(&b, "hide_local_preview = %v\n", c.hide_local_preview)
	strings.write_string(&b, "username = ")
	write_toml_quoted(&b, c.username)
	strings.write_byte(&b, '\n')
	if len(c.avatar) > 0 {
		strings.write_string(&b, "avatar = ")
		write_toml_quoted(&b, c.avatar)
		strings.write_byte(&b, '\n')
	}
	strings.write_string(&b, "signaling_url = ")
	write_toml_quoted(&b, c.signaling_url)
	strings.write_byte(&b, '\n')
	strings.write_string(&b, "room_name = ")
	write_toml_quoted(&b, c.room_name)
	strings.write_byte(&b, '\n')
	fmt.sbprintf(&b, "profile_setup_complete = %v\n", c.profile_setup_complete)
	fmt.sbprintf(&b, "volume_step_percent = %d\n", c.volume_step_percent)
	fmt.sbprintf(&b, "process_priority = \"%s\"\n", c.process_priority == .Normal ? "normal" : "above_normal")
	if c.last_update_check > 0 {
		fmt.sbprintf(&b, "last_update_check = %d\n", c.last_update_check)
	}
	strings.write_byte(&b, '\n')

	strings.write_string(&b, "[stream]\n")
	codec_str := "avc"
	switch c.stream.codec {
	case .Avc:  codec_str = "avc"
	case .Hevc: codec_str = "hevc"
	case .Auto: codec_str = "auto"
	}
	enc_str := "auto"
	switch c.stream.encoder {
	case .Auto:     enc_str = "auto"
	case .Nvenc:    enc_str = "nvenc"
	case .Amf:      enc_str = "amf"
	case .Qsv:      enc_str = "qsv"
	case .Software: enc_str = "software"
	}
	fmt.sbprintf(&b, "codec = \"%s\"\nencoder = \"%s\"\n", codec_str, enc_str)
	if c.stream.software_encode_threads == 0 {
		strings.write_string(&b, "software_encode_threads = \"auto\"\n")
	} else {
		fmt.sbprintf(&b, "software_encode_threads = %d\n", c.stream.software_encode_threads)
	}
	if c.stream.software_decode_threads == 0 {
		strings.write_string(&b, "software_decode_threads = \"auto\"\n")
	} else {
		fmt.sbprintf(&b, "software_decode_threads = %d\n", c.stream.software_decode_threads)
	}
	fmt.sbprintf(&b, "bitrate_kbps = %d\nfps = %d\nwidth = %d\nheight = %d\nshow_cursor = %v\nlog_per_frame = %v\npreview_interval_secs = %d\n",
		c.stream.bitrate_kbps, c.stream.fps, c.stream.width, c.stream.height,
		c.stream.show_cursor, c.stream.log_per_frame, c.stream.preview_interval_secs)
	fmt.sbprintf(&b, "nvenc_preset = %d\nnvenc_rc = %d\nnvenc_aq = %v\nnvenc_multipass = %d\namf_quality = %d\namf_rc = %d\namf_preanalysis = %v\nqsv_preset = %d\nqsv_lookahead = %v\nsw_preset = %d\n\n",
		c.stream.nvenc_preset, c.stream.nvenc_rc, c.stream.nvenc_aq, c.stream.nvenc_multipass,
		c.stream.amf_quality, c.stream.amf_rc, c.stream.amf_preanalysis,
		c.stream.qsv_preset, c.stream.qsv_lookahead, c.stream.sw_preset)

	strings.write_string(&b, "[audio]\n")
	fmt.sbprintf(&b, "enabled = %v\nbitrate_kbps = %d\nplayback_buffer_ms = %d\n\n",
		c.audio.enabled, c.audio.bitrate_kbps, c.audio.playback_buffer_ms)

	strings.write_string(&b, "[playback]\n")
	fmt.sbprintf(&b, "buffer_ms = %d\n\n", c.playback.buffer_ms)

	strings.write_string(&b, "[audio_exclusions]\n")
	fmt.sbprintf(&b, "enabled = %v\nprocesses = ", c.audio_exclusions.enabled)
	write_toml_array(&b, c.audio_exclusions.processes[:])
	strings.write_string(&b, "\n\n")

	strings.write_string(&b, "[theme]\n")
	t := &c.theme
	pairs := [?][2]string{
		{"background", t.background}, {"sidebar", t.sidebar}, {"surface", t.surface},
		{"hover", t.hover}, {"border", t.border}, {"text", t.text},
		{"muted", t.muted}, {"accent", t.accent}, {"accent_text", t.accent_text},
		{"success", t.success}, {"danger", t.danger}, {"video", t.video},
		{"corner_style", len(t.corner_style) > 0 ? t.corner_style : "round"},
		{"active_theme", t.active_theme},
	}
	for kv in pairs {
		strings.write_string(&b, kv[0])
		strings.write_string(&b, " = ")
		write_toml_quoted(&b, kv[1])
		strings.write_byte(&b, '\n')
	}
	fmt.sbprintf(&b, "contrast = %.2f\ncolor_format = %d\ncompact = %v\nsemantic_outline = %v\n", clamp(t.contrast, 0.30, 1.00), clamp(t.color_format, 0, 5), t.compact, t.semantic_outline)

	strings.write_string(&b, "\n[window]\n")
	rw := c.window.rail_width > 0 ? clamp(c.window.rail_width, 150, 420) : 202
	fmt.sbprintf(&b, "width = %d\nheight = %d\nmaximized = %v\nrail_mode = \"%s\"\nrail_width = %d\n",
		c.window.width, c.window.height, c.window.maximized, rail_mode_to_str(c.window.rail_mode), rw)
	if c.window.has_position {
		fmt.sbprintf(&b, "x = %d\ny = %d\n", c.window.x, c.window.y)
	}

	if len(c.firewall.executable) > 0 || c.firewall.dismissed {
		strings.write_string(&b, "\n[firewall]\nexecutable = ")
		write_toml_quoted(&b, c.firewall.executable)
		fmt.sbprintf(&b, "\ndismissed = %v\n", c.firewall.dismissed)
	}

	for &g in c.share_groups {
		strings.write_string(&b, "\n[[share_groups]]\nname = ")
		write_toml_quoted(&b, g.name)
		strings.write_string(&b, "\nprocesses = ")
		write_toml_array(&b, g.processes[:])
		strings.write_string(&b, "\naudio_processes = ")
		write_toml_array(&b, g.audio_processes[:])
		strings.write_byte(&b, '\n')
	}

	for &sp in c.stream_presets {
		if len(strings.trim_space(sp.name)) == 0 { continue }
		pc := "avc"
		switch sp.codec {
		case .Avc:  pc = "avc"
		case .Hevc: pc = "hevc"
		case .Auto: pc = "auto"
		}
		pe := "auto"
		switch sp.encoder {
		case .Auto:     pe = "auto"
		case .Nvenc:    pe = "nvenc"
		case .Amf:      pe = "amf"
		case .Qsv:      pe = "qsv"
		case .Software: pe = "software"
		}
		strings.write_string(&b, "\n[[stream_presets]]\nname = ")
		write_toml_quoted(&b, sp.name)
		fmt.sbprintf(&b, "\nwidth = %d\nheight = %d\nfps = %d\nbitrate_kbps = %d\ncodec = \"%s\"\nencoder = \"%s\"\nnvenc_preset = %d\nnvenc_rc = %d\nnvenc_aq = %v\nnvenc_multipass = %d\namf_quality = %d\namf_rc = %d\namf_preanalysis = %v\nqsv_preset = %d\nqsv_lookahead = %v\nsw_preset = %d\nsoftware_encode_threads = %d\n",
			sp.width, sp.height, sp.fps, sp.bitrate_kbps, pc, pe,
			sp.nvenc_preset, sp.nvenc_rc, sp.nvenc_aq, sp.nvenc_multipass,
			sp.amf_quality, sp.amf_rc, sp.amf_preanalysis,
			sp.qsv_preset, sp.qsv_lookahead, sp.sw_preset, sp.software_encode_threads)
	}

	return strings.to_string(b)
}

load_or_create_config :: proc(path: string, allocator := context.allocator) -> (cfg: App_Config, ok: bool) {
	cfg, _, ok = load_or_create_config_ex(path, allocator)
	return cfg, ok
}

load_or_create_config_ex :: proc(path: string, allocator := context.allocator) -> (cfg: App_Config, migrated_legacy: bool, ok: bool) {
	bytes, err := os.read_entire_file(path, context.temp_allocator)
	if err == nil {
		parsed, upgraded, migrated, pok := parse_toml_ex(string(bytes), allocator)
		if !pok {
			return {}, false, false
		}
		if upgraded {
			doc := serialize_toml(&parsed, context.temp_allocator)
			_ = os.write_entire_file(path, transmute([]u8)doc)
		}
		return parsed, migrated, true
	}

	cfg = default_config(allocator)
	doc := serialize_toml(&cfg, context.temp_allocator)
	parent := filepath.dir(path)
	if len(parent) > 0 && parent != "." {
		_ = os.make_directory_all(parent)
	}
	_ = os.write_entire_file(path, transmute([]u8)doc)
	return cfg, false, true
}
