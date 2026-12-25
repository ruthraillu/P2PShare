package media

import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/windows"
import "vendor:directx/d3d11"

foreign import ffmpeg_shim {
	"../../vendor/lib/ffmpeg_shim.lib",
	"system:d3d11.lib",
	"system:dxgi.lib",
	"system:advapi32.lib",
}

FF_Codec_Handle   :: distinct rawptr
FF_Display_Lease  :: distinct rawptr

FF_Gpu_Info :: struct {
	vendor:     c.uint,
	device:     c.uint,
	sub_system: c.uint,
	revision:   c.uint,
	luid:       c.longlong,
	driver:     c.longlong,
	name:       [128]c.wchar_t,
}

FF_Encoder_Opts :: struct {
	nvenc_preset:    c.int,
	nvenc_rc:        c.int,
	nvenc_aq:        c.int,
	nvenc_multipass: c.int,
	amf_quality:     c.int,
	amf_rc:          c.int,
	amf_preanalysis: c.int,
	qsv_preset:      c.int,
	qsv_lookahead:   c.int,
	sw_preset:       c.int,
}

@(default_calling_convention = "c")
foreign ffmpeg_shim {
	ps_ff_init            :: proc(util: windows.LPCWSTR, codec: windows.LPCWSTR, scale: windows.LPCWSTR, err: [^]u8, cap: c.int) -> c.int ---
	ps_ff_version         :: proc() -> c.uint ---
	ps_ff_diagnostics     :: proc(out: [^]u8, cap: c.int) -> c.int ---
	ps_ff_close           :: proc(s: FF_Codec_Handle) ---
	ps_ff_device          :: proc(index: c.int) -> ^d3d11.IDevice ---
	ps_ff_device_luid     :: proc(device: ^d3d11.IDevice) -> c.longlong ---
	ps_ff_gpu             :: proc(index: c.int, info: ^FF_Gpu_Info) -> c.int ---
	ps_ff_encoder         :: proc(name: cstring, width, height, fps, bitrate, threads: c.int, device: ^d3d11.IDevice, adapter: c.int, err: [^]u8, cap: c.int) -> FF_Codec_Handle ---
	ps_ff_encoder_ex      :: proc(name: cstring, width, height, fps, bitrate, threads: c.int, opts: ^FF_Encoder_Opts, device: ^d3d11.IDevice, adapter: c.int, err: [^]u8, cap: c.int) -> FF_Codec_Handle ---
	ps_ff_encode          :: proc(s: FF_Codec_Handle, bgra: [^]u8, stride: c.int, texture: ^d3d11.ITexture2D, micros: c.int64_t, keyframe: c.int, err: [^]u8, cap: c.int) -> c.int ---
	ps_ff_packet          :: proc(s: FF_Codec_Handle, data: ^([^]u8), size: ^c.int, micros: ^c.int64_t, keyframe: ^c.int, err: [^]u8, cap: c.int) -> c.int ---
	ps_ff_decoder         :: proc(hevc, threads, hardware, adapter: c.int, device: ^d3d11.IDevice, err: [^]u8, cap: c.int) -> FF_Codec_Handle ---
	ps_ff_codec_device_luid :: proc(s: FF_Codec_Handle) -> c.longlong ---
	ps_ff_decode          :: proc(s: FF_Codec_Handle, data: [^]u8, size: c.int, err: [^]u8, cap: c.int) -> c.int ---
	ps_ff_frame           :: proc(s: FF_Codec_Handle, width, height, hardware: ^c.int, gpu_output: c.int, lease: ^FF_Display_Lease, err: [^]u8, cap: c.int) -> c.int ---
	ps_ff_rgba            :: proc(s: FF_Codec_Handle, rgba: [^]u8, capacity: c.int, err: [^]u8, cap: c.int) -> c.int ---
	ps_ff_display_texture :: proc(lease: FF_Display_Lease) -> ^d3d11.ITexture2D ---
	ps_ff_display_release :: proc(lease: FF_Display_Lease) ---
}

@(private)
_ff_init_mu: sync.Mutex
@(private)
_ff_init_done: bool
@(private)
_ff_init_ok: bool
@(private)
_ff_base_dir: [1024]u8
@(private)
_ff_base_len: int

ffmpeg_set_base_dir :: proc(base_dir: string) {
	sync.mutex_lock(&_ff_init_mu)
	defer sync.mutex_unlock(&_ff_init_mu)
	n := min(len(base_dir), len(_ff_base_dir))
	if n > 0 {
		copy(_ff_base_dir[:n], base_dir[:n])
	}
	_ff_base_len = n
}

@(private)
ffmpeg_init_locked :: proc(base_dir: string) -> (err_msg: string, ok: bool) {
	if _ff_init_done { return "", _ff_init_ok }
	abs_base, aerr := filepath.abs(base_dir, context.temp_allocator)
	if aerr != nil {
		abs_base = base_dir
	}
	codecs_dir, _ := filepath.join({abs_base, "app"}, context.temp_allocator)
	if !os.is_directory(codecs_dir) {
		codecs_dir, _ = filepath.join({abs_base, "codecs"}, context.temp_allocator)
	}
	util_p, _ := filepath.join({codecs_dir, "avutil-61.dll"}, context.temp_allocator)
	codec_p, _ := filepath.join({codecs_dir, "avcodec-63.dll"}, context.temp_allocator)
	scale_p, _ := filepath.join({codecs_dir, "swscale-10.dll"}, context.temp_allocator)

	util_w := windows.utf8_to_wstring(util_p, context.temp_allocator)
	codec_w := windows.utf8_to_wstring(codec_p, context.temp_allocator)
	scale_w := windows.utf8_to_wstring(scale_p, context.temp_allocator)

	err_buf: [512]u8
	rc := ps_ff_init(util_w, codec_w, scale_w, &err_buf[0], c.int(len(err_buf)))
	_ff_init_done = true
	if rc != 0 {
		sync.atomic_store(&_ff_init_ok, false)
		msg := strings.clone(string(cstring(&err_buf[0])), context.temp_allocator)
		return msg, false
	}
	sync.atomic_store(&_ff_init_ok, true)
	return "", true
}

ffmpeg_is_ready :: proc() -> bool {
	return sync.atomic_load(&_ff_init_ok)
}

ffmpeg_wait_ready :: proc() -> bool {
	sync.mutex_lock(&_ff_init_mu)
	defer sync.mutex_unlock(&_ff_init_mu)
	if !_ff_init_done && _ff_base_len > 0 {
		_, _ = ffmpeg_init_locked(string(_ff_base_dir[:_ff_base_len]))
	}
	return _ff_init_ok
}

ffmpeg_init_from_base :: proc(base_dir: string) -> (err_msg: string, ok: bool) {
	sync.mutex_lock(&_ff_init_mu)
	defer sync.mutex_unlock(&_ff_init_mu)
	return ffmpeg_init_locked(base_dir)
}
