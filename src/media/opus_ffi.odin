package media

import "core:c"

foreign import libopus "../../vendor/lib/opus.lib"

OPUS_OK                          :: c.int(0)
OPUS_APPLICATION_AUDIO           :: c.int(2049)
OPUS_APPLICATION_RESTRICTED_LOWDELAY :: c.int(2051)

OPUS_SET_BITRATE_REQUEST :: c.int(4002)
OPUS_SET_VBR_REQUEST     :: c.int(4006)
OPUS_SET_SIGNAL_REQUEST  :: c.int(4024)
OPUS_RESET_STATE         :: c.int(4028)

OPUS_SIGNAL_MUSIC        :: c.int32_t(3002)

Opus_Encoder :: distinct rawptr
Opus_Decoder :: distinct rawptr

@(default_calling_convention = "c")
foreign libopus {
	opus_encoder_create  :: proc(Fs: c.int32_t, channels: c.int, application: c.int, error: ^c.int) -> Opus_Encoder ---
	opus_encode_float    :: proc(st: Opus_Encoder, pcm: [^]f32, frame_size: c.int, data: [^]u8, max_data_bytes: c.int32_t) -> c.int32_t ---
	opus_encoder_destroy :: proc(st: Opus_Encoder) ---

	@(link_name = "opus_encoder_ctl")
	opus_encoder_ctl_i32 :: proc(st: Opus_Encoder, request: c.int, value: c.int32_t) -> c.int ---

	opus_decoder_create  :: proc(Fs: c.int32_t, channels: c.int, error: ^c.int) -> Opus_Decoder ---
	opus_decode_float    :: proc(st: Opus_Decoder, data: [^]u8, len: c.int32_t, pcm: [^]f32, frame_size: c.int, decode_fec: c.int) -> c.int ---
	opus_decoder_destroy :: proc(st: Opus_Decoder) ---

	@(link_name = "opus_decoder_ctl")
	opus_decoder_ctl_void :: proc(st: Opus_Decoder, request: c.int) -> c.int ---
}
