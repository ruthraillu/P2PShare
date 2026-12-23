package psnet

import "base:runtime"
import "core:c"
import "core:sync"

foreign import libdatachannel "../../vendor/lib/datachannel.lib"

RTC_ERR_SUCCESS   :: c.int(0)
RTC_ERR_INVALID   :: c.int(-1)
RTC_ERR_FAILURE   :: c.int(-2)
RTC_ERR_NOT_AVAIL :: c.int(-3)
RTC_ERR_TOO_SMALL :: c.int(-4)

Rtc_State :: enum c.int {
	New          = 0,
	Connecting   = 1,
	Connected    = 2,
	Disconnected = 3,
	Failed       = 4,
	Closed       = 5,
}

Rtc_Ice_State :: enum c.int {
	New          = 0,
	Checking     = 1,
	Connected    = 2,
	Completed    = 3,
	Failed       = 4,
	Disconnected = 5,
	Closed       = 6,
}

Rtc_Gathering_State :: enum c.int {
	New        = 0,
	InProgress = 1,
	Complete   = 2,
}

Rtc_Signaling_State :: enum c.int {
	Stable             = 0,
	Have_Local_Offer   = 1,
	Have_Remote_Offer  = 2,
	Have_Local_Pranswer = 3,
	Have_Remote_Pranswer = 4,
}

Rtc_Log_Level :: enum c.int {
	None    = 0,
	Fatal   = 1,
	Error   = 2,
	Warning = 3,
	Info    = 4,
	Debug   = 5,
	Verbose = 6,
}

Rtc_Certificate_Type :: enum c.int {
	Default = 0,
	Ecdsa   = 1,
	Rsa     = 2,
}

Rtc_Codec :: enum c.int {
	H264 = 0,
	VP8  = 1,
	VP9  = 2,
	H265 = 3,
	AV1  = 4,
	Opus = 128,
	PCMU = 129,
	PCMA = 130,
	AAC  = 131,
	G722 = 132,
}

Rtc_Direction :: enum c.int {
	Unknown  = 0,
	SendOnly = 1,
	RecvOnly = 2,
	SendRecv = 3,
	Inactive = 4,
}

Rtc_Transport_Policy :: enum c.int {
	All   = 0,
	Relay = 1,
}

Rtc_Nal_Unit_Separator :: enum c.int {
	Length              = 0,
	Long_Start_Sequence = 1,
	Short_Start_Sequence = 2,
	Start_Sequence      = 3,
}

Rtc_Obu_Packetization :: enum c.int {
	Obu           = 0,
	Temporal_Unit = 1,
}

Rtc_Frame_Info :: struct {
	timestamp:         c.uint32_t,
	payloadType:       c.uint8_t,
	timestampSeconds:  c.double,
}

Rtc_Configuration :: struct {
	iceServers:                     [^]cstring,
	iceServersCount:                c.int,
	proxyServer:                    cstring,
	bindAddress:                    cstring,
	certificateType:                Rtc_Certificate_Type,
	certificatePemFile:             cstring,
	keyPemFile:                     cstring,
	keyPemPass:                     cstring,
	iceTransportPolicy:             Rtc_Transport_Policy,
	enableIceTcp:                   bool,
	enableIceUdpMux:                bool,
	disableAutoNegotiation:         bool,
	forceMediaTransport:            bool,
	portRangeBegin:                 c.uint16_t,
	portRangeEnd:                   c.uint16_t,
	mtu:                            c.int,
	maxMessageSize:                 c.int,
	disableFingerprintVerification: bool,
}

Rtc_Track_Init :: struct {
	direction:   Rtc_Direction,
	codec:       Rtc_Codec,
	payloadType: c.int,
	ssrc:        c.uint32_t,
	mid:         cstring,
	name:        cstring,
	msid:        cstring,
	trackId:     cstring,
	profile:     cstring,
}

Rtc_Packetizer_Init :: struct {
	ssrc:              c.uint32_t,
	cname:             cstring,
	payloadType:       c.uint8_t,
	clockRate:         c.uint32_t,
	sequenceNumber:    c.uint16_t,
	timestamp:         c.uint32_t,
	maxFragmentSize:   c.uint16_t,
	nalSeparator:      Rtc_Nal_Unit_Separator,
	obuPacketization:  Rtc_Obu_Packetization,
	playoutDelayId:    c.uint8_t,
	playoutDelayMin:   c.uint16_t,
	playoutDelayMax:   c.uint16_t,
	colorSpaceId:      c.uint8_t,
	colorChromaSitingHorz: c.uint8_t,
	colorChromaSitingVert: c.uint8_t,
	colorRange:        c.uint8_t,
	colorPrimaries:    c.uint8_t,
	colorTransfer:     c.uint8_t,
	colorMatrix:       c.uint8_t,
}

Rtc_Ws_Configuration :: struct {
	disableTlsVerification: bool,
	proxyServer:            cstring,
	protocols:              ^cstring,
	protocolsCount:         c.int,
	tcpConnectionTimeoutMs: c.int,
	connectionTimeoutMs:    c.int,
	pingIntervalMs:         c.int,
	maxOutstandingPings:    c.int,
	maxMessageSize:         c.int,
}

Rtc_Log_Callback             :: #type proc "c" (level: Rtc_Log_Level, message: cstring)
Rtc_Description_Callback     :: #type proc "c" (pc: c.int, sdp: cstring, type: cstring, ptr: rawptr)
Rtc_Candidate_Callback       :: #type proc "c" (pc: c.int, cand: cstring, mid: cstring, ptr: rawptr)
Rtc_State_Change_Callback    :: #type proc "c" (pc: c.int, state: Rtc_State, ptr: rawptr)
Rtc_Ice_State_Callback       :: #type proc "c" (pc: c.int, state: Rtc_Ice_State, ptr: rawptr)
Rtc_Gathering_Callback       :: #type proc "c" (pc: c.int, state: Rtc_Gathering_State, ptr: rawptr)
Rtc_Signaling_Callback       :: #type proc "c" (pc: c.int, state: Rtc_Signaling_State, ptr: rawptr)
Rtc_DataChannel_Callback     :: #type proc "c" (pc: c.int, dc: c.int, ptr: rawptr)
Rtc_Track_Callback           :: #type proc "c" (pc: c.int, tr: c.int, ptr: rawptr)
Rtc_Open_Callback            :: #type proc "c" (id: c.int, ptr: rawptr)
Rtc_Closed_Callback          :: #type proc "c" (id: c.int, ptr: rawptr)
Rtc_Error_Callback           :: #type proc "c" (id: c.int, error: cstring, ptr: rawptr)
Rtc_Message_Callback         :: #type proc "c" (id: c.int, message: rawptr, size: c.int, ptr: rawptr)
Rtc_Pli_Handler_Callback     :: #type proc "c" (tr: c.int, ptr: rawptr)
Rtc_Frame_Callback           :: #type proc "c" (tr: c.int, data: rawptr, size: c.int, info: ^Rtc_Frame_Info, ptr: rawptr)

@(default_calling_convention = "c")
foreign libdatachannel {
	rtcInitLogger                    :: proc(level: Rtc_Log_Level, cb: Rtc_Log_Callback) ---
	rtcSetUserPointer                :: proc(id: c.int, ptr: rawptr) ---
	rtcGetUserPointer                :: proc(id: c.int) -> rawptr ---

	rtcCreatePeerConnection          :: proc(config: ^Rtc_Configuration) -> c.int ---
	rtcClosePeerConnection           :: proc(pc: c.int) -> c.int ---
	rtcDeletePeerConnection          :: proc(pc: c.int) -> c.int ---

	rtcSetLocalDescriptionCallback   :: proc(pc: c.int, cb: Rtc_Description_Callback) -> c.int ---
	rtcSetLocalCandidateCallback     :: proc(pc: c.int, cb: Rtc_Candidate_Callback) -> c.int ---
	rtcSetStateChangeCallback        :: proc(pc: c.int, cb: Rtc_State_Change_Callback) -> c.int ---
	rtcSetIceStateChangeCallback     :: proc(pc: c.int, cb: Rtc_Ice_State_Callback) -> c.int ---
	rtcSetGatheringStateChangeCallback :: proc(pc: c.int, cb: Rtc_Gathering_Callback) -> c.int ---
	rtcSetSignalingStateChangeCallback :: proc(pc: c.int, cb: Rtc_Signaling_Callback) -> c.int ---

	rtcSetLocalDescription           :: proc(pc: c.int, type: cstring) -> c.int ---
	rtcSetRemoteDescription          :: proc(pc: c.int, sdp: cstring, type: cstring) -> c.int ---
	rtcAddRemoteCandidate            :: proc(pc: c.int, cand: cstring, mid: cstring) -> c.int ---
	rtcGetLocalDescription           :: proc(pc: c.int, buffer: cstring, size: c.int) -> c.int ---
	rtcGetSelectedCandidatePair      :: proc(pc: c.int, local: [^]u8, localSize: c.int, remote: [^]u8, remoteSize: c.int) -> c.int ---

	rtcSetOpenCallback               :: proc(id: c.int, cb: Rtc_Open_Callback) -> c.int ---
	rtcSetClosedCallback             :: proc(id: c.int, cb: Rtc_Closed_Callback) -> c.int ---
	rtcSetErrorCallback              :: proc(id: c.int, cb: Rtc_Error_Callback) -> c.int ---
	rtcSetMessageCallback            :: proc(id: c.int, cb: Rtc_Message_Callback) -> c.int ---
	rtcSendMessage                   :: proc(id: c.int, data: rawptr, size: c.int) -> c.int ---
	rtcClose                         :: proc(id: c.int) -> c.int ---
	rtcDelete                        :: proc(id: c.int) -> c.int ---
	rtcIsOpen                        :: proc(id: c.int) -> bool ---
	rtcIsClosed                      :: proc(id: c.int) -> bool ---
	rtcGetBufferedAmount             :: proc(id: c.int) -> c.int ---

	rtcSetDataChannelCallback        :: proc(pc: c.int, cb: Rtc_DataChannel_Callback) -> c.int ---
	rtcCreateDataChannel             :: proc(pc: c.int, label: cstring) -> c.int ---
	rtcDeleteDataChannel             :: proc(dc: c.int) -> c.int ---
	rtcGetDataChannelLabel           :: proc(dc: c.int, buffer: [^]u8, size: c.int) -> c.int ---

	rtcSetTrackCallback              :: proc(pc: c.int, cb: Rtc_Track_Callback) -> c.int ---
	rtcAddTrack                      :: proc(pc: c.int, mediaDescriptionSdp: cstring) -> c.int ---
	rtcAddTrackEx                    :: proc(pc: c.int, init: ^Rtc_Track_Init) -> c.int ---
	rtcDeleteTrack                   :: proc(tr: c.int) -> c.int ---
	rtcGetTrackMid                   :: proc(tr: c.int, buffer: [^]u8, size: c.int) -> c.int ---
	rtcGetTrackDescription           :: proc(tr: c.int, buffer: [^]u8, size: c.int) -> c.int ---
	rtcRequestKeyframe               :: proc(tr: c.int) -> c.int ---
	rtcSetFrameCallback              :: proc(tr: c.int, cb: Rtc_Frame_Callback) -> c.int ---

	rtcSetH264Packetizer             :: proc(tr: c.int, init: ^Rtc_Packetizer_Init) -> c.int ---
	rtcSetH265Packetizer             :: proc(tr: c.int, init: ^Rtc_Packetizer_Init) -> c.int ---
	rtcSetOpusPacketizer             :: proc(tr: c.int, init: ^Rtc_Packetizer_Init) -> c.int ---
	rtcSetH264Depacketizer           :: proc(tr: c.int, nalSeparator: Rtc_Nal_Unit_Separator) -> c.int ---
	rtcSetH265Depacketizer           :: proc(tr: c.int, nalSeparator: Rtc_Nal_Unit_Separator) -> c.int ---
	rtcSetOpusDepacketizer           :: proc(tr: c.int) -> c.int ---

	rtcChainRtcpReceivingSession     :: proc(tr: c.int) -> c.int ---
	rtcChainRtcpSrReporter           :: proc(tr: c.int) -> c.int ---
	rtcChainRtcpNackResponder        :: proc(tr: c.int, maxStoredPacketsCount: c.uint) -> c.int ---
	rtcChainPliHandler               :: proc(tr: c.int, cb: Rtc_Pli_Handler_Callback) -> c.int ---
	rtcTransformSecondsToTimestamp   :: proc(id: c.int, seconds: c.double, timestamp: ^c.uint32_t) -> c.int ---
	rtcSetTrackRtpTimestamp          :: proc(id: c.int, timestamp: c.uint32_t) -> c.int ---
	rtcGetTrackPayloadTypesForCodec  :: proc(tr: c.int, ccodec: cstring, buffer: [^]c.int, size: c.int) -> c.int ---

	rtcCreateWebSocketEx             :: proc(url: cstring, config: ^Rtc_Ws_Configuration) -> c.int ---
	rtcDeleteWebSocket               :: proc(ws: c.int) -> c.int ---

	rtcPreload                       :: proc() -> bool ---
	rtcCleanup                       :: proc() ---
}

Rtc_Log_Handler :: #type proc(userdata: rawptr, level: Rtc_Log_Level, message: string)

@(private)
_rtc_mu: sync.Mutex
@(private)
_rtc_refs: int
@(private)
_rtc_inited: bool
@(private)
_rtc_log_level: Rtc_Log_Level = .Warning
@(private)
_rtc_log_fn: Rtc_Log_Handler
@(private)
_rtc_log_userdata: rawptr

@(private)
_rtc_log_trampoline :: proc "c" (level: Rtc_Log_Level, message: cstring) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if message == nil { return }
	msg := string(message)
	if len(msg) == 0 { return }

	sync.mutex_lock(&_rtc_mu)
	fn := _rtc_log_fn
	ud := _rtc_log_userdata
	sync.mutex_unlock(&_rtc_mu)

	if fn != nil {
		fn(ud, level, msg)
	}
}

rtc_set_log_handler :: proc(fn: Rtc_Log_Handler, userdata: rawptr, level := Rtc_Log_Level.Warning) {
	sync.mutex_lock(&_rtc_mu)
	_rtc_log_fn = fn
	_rtc_log_userdata = userdata
	_rtc_log_level = level
	inited := _rtc_inited
	sync.mutex_unlock(&_rtc_mu)

	if inited {
		if fn != nil {
			rtcInitLogger(level, _rtc_log_trampoline)
		} else {
			rtcInitLogger(level, nil)
		}
	}
}

rtc_runtime_init :: proc(level := Rtc_Log_Level.Warning) -> bool {
	sync.mutex_lock(&_rtc_mu)
	defer sync.mutex_unlock(&_rtc_mu)
	if _rtc_refs == 0 {
		if _rtc_log_fn != nil {
			rtcInitLogger(_rtc_log_level, _rtc_log_trampoline)
		} else {
			_rtc_log_level = level
			rtcInitLogger(level, nil)
		}
		_rtc_inited = rtcPreload()
	}
	if _rtc_inited {
		_rtc_refs += 1
	}
	return _rtc_inited
}

// Ensures rtcPreload() has completed without bumping the refcount if already initialized.
rtc_ensure_loaded :: proc(level := Rtc_Log_Level.Warning) -> bool {
	sync.mutex_lock(&_rtc_mu)
	defer sync.mutex_unlock(&_rtc_mu)
	if !_rtc_inited {
		if _rtc_log_fn != nil {
			rtcInitLogger(_rtc_log_level, _rtc_log_trampoline)
		} else {
			_rtc_log_level = level
			rtcInitLogger(level, nil)
		}
		_rtc_inited = rtcPreload()
		if _rtc_inited && _rtc_refs == 0 { _rtc_refs = 1 }
	}
	return _rtc_inited
}

rtc_runtime_shutdown :: proc() {
	sync.mutex_lock(&_rtc_mu)
	defer sync.mutex_unlock(&_rtc_mu)
	if _rtc_refs > 0 {
		_rtc_refs -= 1
		if _rtc_refs == 0 && _rtc_inited {
			_rtc_inited = false
			_rtc_log_fn = nil
			_rtc_log_userdata = nil
			rtcInitLogger(.None, nil)
			rtcCleanup()
		}
	}
}
