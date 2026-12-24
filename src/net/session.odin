package psnet

import "base:runtime"
import "core:c"
import "core:crypto"
import "core:crypto/ed25519"
import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

STUN_CLOUDFLARE :: "stun:stun.cloudflare.com:3478"
STUN_GOOGLE     :: "stun:stun.l.google.com:19302"

MAX_QUEUED_VIDEO_FRAMES  :: 24
MAX_QUEUED_VIDEO_BYTES   :: 8 * 1024 * 1024
MAX_QUEUED_AUDIO_PACKETS :: 64
PC_ROSTER_GRACE          :: 6 * time.Second

VIDEO_TRACK_SDP :: "m=video 9 UDP/TLS/RTP/SAVPF 102 103 127 121 108 109\r\n" +
	"c=IN IP4 0.0.0.0\r\n" +
	"a=mid:video\r\n" +
	"a=sendrecv\r\n" +
	"a=rtcp-mux\r\n" +
	"a=rtpmap:102 H265/90000\r\n" +
	"a=rtcp-fb:102 nack\r\n" +
	"a=rtcp-fb:102 nack pli\r\n" +
	"a=rtpmap:103 rtx/90000\r\n" +
	"a=fmtp:103 apt=102\r\n" +
	"a=rtpmap:127 H264/90000\r\n" +
	"a=fmtp:127 profile-level-id=420033;level-asymmetry-allowed=1;packetization-mode=1\r\n" +
	"a=rtcp-fb:127 nack\r\n" +
	"a=rtcp-fb:127 nack pli\r\n" +
	"a=rtpmap:121 rtx/90000\r\n" +
	"a=fmtp:121 apt=127\r\n" +
	"a=rtpmap:108 H264/90000\r\n" +
	"a=fmtp:108 profile-level-id=42e033;level-asymmetry-allowed=1;packetization-mode=1\r\n" +
	"a=rtcp-fb:108 nack\r\n" +
	"a=rtcp-fb:108 nack pli\r\n" +
	"a=rtpmap:109 rtx/90000\r\n" +
	"a=fmtp:109 apt=108\r\n" +
	"a=ssrc-group:FID 1 11\r\n" +
	"a=ssrc:1 cname:p2pshare-video\r\n" +
	"a=ssrc:11 cname:p2pshare-video\r\n"

Encoded_Video_Frame :: struct {
	peer_id:     string,
	codec:       string, // "h264" or "hevc"
	data:        []u8,
	rtp_ts:      u32,
	received_at: time.Tick,
}

Encoded_Audio_Packet :: struct {
	peer_id:     string,
	data:        []u8,
	rtp_ts:      u32,
	received_at: time.Tick,
}

destroy_encoded_video_frame :: proc(f: ^Encoded_Video_Frame, allocator := context.allocator) {
	delete(f.peer_id, allocator)
	delete(f.codec, allocator)
	delete(f.data, allocator)
	f^ = {}
}

destroy_encoded_audio_packet :: proc(p: ^Encoded_Audio_Packet, allocator := context.allocator) {
	delete(p.peer_id, allocator)
	delete(p.data, allocator)
	p^ = {}
}

Member_Snapshot :: struct {
	id:              string,
	name:            string,
	sharing:         bool,
	width:           u32,
	height:          u32,
	codec:           string,
	version:         string,
	connected:       bool,
	watching:        bool,
	path_version:    string,
	stream_info:     Stream_Info,
	has_stream_info: bool,
	avatar_epoch:    u64,
	preview_epoch:   u64,
	viewers:         []string,
}

Session_Snapshot :: struct {
	local_id:     string,
	in_room:      bool,
	busy:         bool,
	status:       string,
	invite_link:  string,
	viewer_count: int,
	members:      [dynamic]Member_Snapshot,
}

Diagnostics_Request :: struct {
	count:        int,
	upload_url:   string,
	upload_token: string,
}

Peer_Rtc_Callbacks :: struct {
	session:    ^Session,
	peer_id:    string,
	generation: u64,
}

Peer_Conn :: struct {
	peer_id:       string,
	remote_session: string,
	attempt_token: string,
	pc:            c.int,
	dc:            c.int,
	video_tr:      c.int,
	audio_tr:      c.int,
	video_open:    bool,
	audio_open:    bool,
	dc_open:         bool,
	initial_dc_sent: bool,
	connected:       bool,
	negotiated:    bool,
	path_version:  string,
	cb_ctx:        ^Peer_Rtc_Callbacks,
	local_sdp_kind:       string,
	local_sdp_sent:       bool,
	gathering_complete:   bool,
	remote_desc_set:      bool,
	created_at:           time.Tick,
	absent_since:         time.Tick,
	retry_count:          int,
	retry_at:             time.Tick,
	pending_local_cands:  [dynamic]string,
	pending_remote_cands: [dynamic]string,

	rtp_rx:               Video_Rtp_Receiver,
	waiting_for_keyframe: bool,
	last_pli_tick:        time.Tick,
	last_rx_codec:        string,
	send_seq:             u16,
	send_ssrc:            u32,
	pts_resolved:         bool,
	tx_h265_pt:           u8,
	tx_h264_pt:           u8,
	audio_tx_seq:         u16,
	tx_audio_pt:          u8,
}

Remote_Member_Wire :: struct {
	id:      string `json:"id"`,
	session: string `json:"session"`,
	name:    string `json:"name"`,
	sharing: bool   `json:"sharing"`,
	width:   u32    `json:"width"`,
	height:  u32    `json:"height"`,
	codec:   string `json:"codec"`,
	version: string `json:"version"`,
}

Welcome_Msg :: struct {
	type:     string               `json:"type"`,
	protocol: int                  `json:"protocol"`,
	id:       string               `json:"id"`,
	session:  string               `json:"session"`,
	members:  []Remote_Member_Wire `json:"members"`,
}

Members_Msg :: struct {
	type:    string               `json:"type"`,
	members: []Remote_Member_Wire `json:"members"`,
}

Signal_Envelope :: struct {
	type:         string `json:"type"`,
	from:         string `json:"from"`,
	to:           string `json:"to"`,
	to_session:   string `json:"to_session"`,
	from_session: string `json:"from_session"`,
	kind:         string `json:"kind"`,
	payload:      string `json:"payload"`,
}

Signal_Sdp_Payload :: struct {
	type:             string `json:"type"`,
	sdp:              string `json:"sdp"`,
	p2pshare_attempt: string `json:"p2pshare_attempt"`,
}

Signal_Ice_Payload :: struct {
	candidates:       []string `json:"candidates"`,
	p2pshare_attempt: string   `json:"p2pshare_attempt"`,
	restart:          bool     `json:"restart,omitempty"`,
}

Session_Log_Proc :: #type proc(userdata: rawptr, event, detail: string)
Session_Wake_Proc :: #type proc(userdata: rawptr)

@(private)
Rtc_Ws_Client :: struct {
	mu:         sync.Mutex,
	cond:       sync.Cond,
	allocator:  runtime.Allocator,
	ws:         c.int,
	opened:     bool,
	closed:     bool,
	error_text: string,
	messages:   [dynamic]string,
}

Session :: struct {
	mu:           sync.Mutex,
	allocator:    runtime.Allocator,
	running:      bool,
	generation:   u64,

	priv_key:     ed25519.Private_Key,
	log_fn:       Session_Log_Proc,
	log_userdata: rawptr,
	wake_fn:      Session_Wake_Proc,
	wake_userdata: rawptr,
	local_id:     string,
	username:     string,
	signaling_url: string,
	app_version:  string,

	has_invite:   bool,
	invite:       Cloudflare_Invite,
	in_room:      bool,
	busy:         bool,
	status:       string,
	own_session:  string,

	sharing:      bool,
	share_w:      u32,
	share_h:      u32,
	share_codec:  string,
	own_stream_info:     Stream_Info,
	has_own_stream_info: bool,
	own_avatar_hash:     string,
	own_avatar_bytes:    []u8,
	own_preview_jpeg:    []u8,

	members:             [dynamic]Remote_Member_Wire,
	peers:               map[string]Peer_Conn,
	watching:            map[string]bool,
	viewers:             map[string]bool,
	stream_info:         map[string]Stream_Info,
	peer_avatar_hashes:  map[string]string,
	peer_avatar_bytes:   map[string][]u8,
	peer_avatar_epochs:  map[string]u64,
	peer_preview_bytes:  map[string][]u8,
	peer_preview_epochs: map[string]u64,
	peer_viewers:        map[string][]string,
	next_media_epoch:    u64,

	keyframe_requested: bool,
	playback_delay_ms:  u32,
	video_queue:        [dynamic]Encoded_Video_Frame,
	audio_queue:        [dynamic]Encoded_Audio_Packet,
	diag_requests:      [dynamic]Diagnostics_Request,

	ws_mu:        sync.Mutex,
	ws_gen:       u64,
	rtc_ws:       ^Rtc_Ws_Client,
	worker:       ^thread.Thread,
}

session_init :: proc(s: ^Session, priv_key: ^ed25519.Private_Key, local_id, username, signaling_url: string, allocator := context.allocator) {
	s^ = {}
	s.allocator = allocator
	ed25519.private_key_set(&s.priv_key, priv_key)
	s.local_id = strings.clone(local_id, allocator)
	s.username = clean_username(username, allocator)
	s.signaling_url = strings.clone(signaling_url, allocator)
	s.share_codec = strings.clone("h264", allocator)
	s.status = strings.clone("Enter a room name to join", allocator)
	s.members = make([dynamic]Remote_Member_Wire, allocator)
	s.peers = make(map[string]Peer_Conn, 16, allocator)
	s.watching = make(map[string]bool, 16, allocator)
	s.viewers = make(map[string]bool, 16, allocator)
	s.stream_info = make(map[string]Stream_Info, 16, allocator)
	s.peer_avatar_hashes = make(map[string]string, 16, allocator)
	s.peer_avatar_bytes = make(map[string][]u8, 16, allocator)
	s.peer_avatar_epochs = make(map[string]u64, 16, allocator)
	s.peer_preview_bytes = make(map[string][]u8, 16, allocator)
	s.peer_preview_epochs = make(map[string]u64, 16, allocator)
	s.peer_viewers = make(map[string][]string, 16, allocator)
	s.video_queue = make([dynamic]Encoded_Video_Frame, allocator)
	s.audio_queue = make([dynamic]Encoded_Audio_Packet, allocator)
	s.diag_requests = make([dynamic]Diagnostics_Request, allocator)
	s.running = true
}

session_set_logger :: proc(s: ^Session, fn: Session_Log_Proc, userdata: rawptr) {
	if s == nil { return }
	sync.mutex_lock(&s.mu)
	s.log_fn = fn
	s.log_userdata = userdata
	sync.mutex_unlock(&s.mu)
}

session_set_app_version :: proc(s: ^Session, version: string) {
	if s == nil { return }
	sync.mutex_lock(&s.mu)
	delete(s.app_version, s.allocator)
	s.app_version = strings.clone(strings.trim_space(version), s.allocator)
	sync.mutex_unlock(&s.mu)
}

session_set_wake :: proc(s: ^Session, fn: Session_Wake_Proc, userdata: rawptr) {
	if s == nil { return }
	sync.mutex_lock(&s.mu)
	s.wake_fn = fn
	s.wake_userdata = userdata
	sync.mutex_unlock(&s.mu)
}

@(private)
session_wake :: proc(s: ^Session) {
	if s == nil { return }
	sync.mutex_lock(&s.mu)
	fn := s.wake_fn
	ud := s.wake_userdata
	sync.mutex_unlock(&s.mu)
	if fn != nil { fn(ud) }
}

@(private)
session_log :: proc(s: ^Session, event, detail: string) {
	if s == nil { return }
	sync.mutex_lock(&s.mu)
	fn := s.log_fn
	ud := s.log_userdata
	sync.mutex_unlock(&s.mu)
	if fn != nil { fn(ud, event, detail) }
}

session_destroy :: proc(s: ^Session) {
	if s == nil { return }
	session_leave(s)

	sync.mutex_lock(&s.mu)
	s.running = false
	alloc := s.allocator
	delete(s.local_id, alloc)
	delete(s.username, alloc)
	delete(s.signaling_url, alloc)
	delete(s.app_version, alloc)
	delete(s.share_codec, alloc)
	delete(s.status, alloc)
	delete(s.own_session, alloc)
	delete(s.own_avatar_hash, alloc)
	delete(s.own_avatar_bytes, alloc)
	delete(s.own_preview_jpeg, alloc)
	destroy_stream_info(&s.own_stream_info, alloc)
	destroy_invite(&s.invite, alloc)
	for m in s.members {
		delete(m.id, alloc)
		delete(m.session, alloc)
		delete(m.name, alloc)
		delete(m.codec, alloc)
		delete(m.version, alloc)
	}
	delete(s.members)
	for k in s.watching { delete(k, alloc) }
	delete(s.watching)
	for k in s.viewers { delete(k, alloc) }
	delete(s.viewers)
	for k, &info in s.stream_info {
		delete(k, alloc)
		destroy_stream_info(&info, alloc)
	}
	delete(s.stream_info)
	for k, v in s.peer_avatar_hashes { delete(k, alloc); delete(v, alloc) }
	delete(s.peer_avatar_hashes)
	for k, v in s.peer_avatar_bytes { delete(k, alloc); delete(v, alloc) }
	delete(s.peer_avatar_bytes)
	for k in s.peer_avatar_epochs { delete(k, alloc) }
	delete(s.peer_avatar_epochs)
	for k, v in s.peer_preview_bytes { delete(k, alloc); delete(v, alloc) }
	delete(s.peer_preview_bytes)
	for k in s.peer_preview_epochs { delete(k, alloc) }
	delete(s.peer_preview_epochs)
	for k, vs in s.peer_viewers {
		delete(k, alloc)
		for v in vs { delete(v, alloc) }
		delete(vs, alloc)
	}
	delete(s.peer_viewers)
	for &vf in s.video_queue { destroy_encoded_video_frame(&vf, alloc) }
	delete(s.video_queue)
	for &ap in s.audio_queue { destroy_encoded_audio_packet(&ap, alloc) }
	delete(s.audio_queue)
	for d in s.diag_requests {
		delete(d.upload_url, alloc)
		delete(d.upload_token, alloc)
	}
	delete(s.diag_requests)
	delete(s.peers)
	ed25519.private_key_clear(&s.priv_key)
	sync.mutex_unlock(&s.mu)
}

@(private)
set_status_locked :: proc(s: ^Session, text: string) {
	delete(s.status, s.allocator)
	s.status = strings.clone(text, s.allocator)
}

@(private)
destroy_peer_conn_fields :: proc(p: ^Peer_Conn, alloc: runtime.Allocator) {
	video_rtp_receiver_destroy(&p.rtp_rx)
	delete(p.peer_id, alloc)
	delete(p.remote_session, alloc)
	delete(p.attempt_token, alloc)
	delete(p.path_version, alloc)
	delete(p.last_rx_codec, alloc)
	delete(p.local_sdp_kind, alloc)
	for c in p.pending_local_cands { delete(c, alloc) }
	delete(p.pending_local_cands)
	for c in p.pending_remote_cands { delete(c, alloc) }
	delete(p.pending_remote_cands)
}

@(private)
close_all_peers :: proc(s: ^Session) {
	To_Delete :: struct {
		pc:     c.int,
		cb_ctx: ^Peer_Rtc_Callbacks,
	}
	list := make([dynamic]To_Delete, context.temp_allocator)
	alloc: runtime.Allocator

	sync.mutex_lock(&s.mu)
	alloc = s.allocator
	for k, &p in s.peers {
		append(&list, To_Delete{p.pc, p.cb_ctx})
		destroy_peer_conn_fields(&p, alloc)
		delete(k, alloc)
	}
	clear(&s.peers)
	for k in s.viewers { delete(k, alloc) }
	clear(&s.viewers)
	for k, &info in s.stream_info {
		delete(k, alloc)
		destroy_stream_info(&info, alloc)
	}
	clear(&s.stream_info)
	for k, v in s.peer_avatar_hashes { delete(k, alloc); delete(v, alloc) }
	clear(&s.peer_avatar_hashes)
	for k, v in s.peer_avatar_bytes { delete(k, alloc); delete(v, alloc) }
	clear(&s.peer_avatar_bytes)
	for k in s.peer_avatar_epochs { delete(k, alloc) }
	clear(&s.peer_avatar_epochs)
	for k, v in s.peer_preview_bytes { delete(k, alloc); delete(v, alloc) }
	clear(&s.peer_preview_bytes)
	for k in s.peer_preview_epochs { delete(k, alloc) }
	clear(&s.peer_preview_epochs)
	for k, vs in s.peer_viewers {
		delete(k, alloc)
		for v in vs { delete(v, alloc) }
		delete(vs, alloc)
	}
	clear(&s.peer_viewers)
	delete(s.own_preview_jpeg, alloc)
	s.own_preview_jpeg = nil
	sync.mutex_unlock(&s.mu)

	// Delete PeerConnections outside s.mu so any active libdatachannel callback cannot deadlock.
	for item in list {
		if item.pc > 0 {
			_ = rtcClosePeerConnection(item.pc)
			_ = rtcDeletePeerConnection(item.pc)
		}
		if item.cb_ctx != nil {
			delete(item.cb_ctx.peer_id, alloc)
			free(item.cb_ctx, alloc)
		}
	}
}

session_join_named :: proc(s: ^Session, room_name, username, server_url: string) -> bool {
	if s == nil { return false }
	inv, ok := invite_named(server_url, room_name, s.allocator)
	if !ok { return false }

	session_leave(s)

	sync.mutex_lock(&s.mu)
	delete(s.username, s.allocator)
	s.username = clean_username(username, s.allocator)
	delete(s.signaling_url, s.allocator)
	s.signaling_url = strings.clone(server_url, s.allocator)
	s.invite = inv
	s.has_invite = true
	s.generation += 1
	gen := s.generation
	s.busy = true
	set_status_locked(s, "Connecting to Cloudflare signaling...")
	sync.mutex_unlock(&s.mu)

	_ = gen
	s.worker = thread.create_and_start_with_poly_data(s, signaling_thread_proc)
	return true
}

session_leave :: proc(s: ^Session) {
	if s == nil { return }

	sync.mutex_lock(&s.mu)
	s.generation += 1
	was_in_room := s.in_room
	w := s.worker
	s.worker = nil
	s.has_invite = false
	destroy_invite(&s.invite, s.allocator)
	s.in_room = false
	s.busy = false
	s.sharing = false
	delete(s.own_session, s.allocator)
	s.own_session = strings.clone("", s.allocator)
	for m in s.members {
		delete(m.id, s.allocator)
		delete(m.session, s.allocator)
		delete(m.name, s.allocator)
		delete(m.codec, s.allocator)
		delete(m.version, s.allocator)
	}
	clear(&s.members)
	for k in s.viewers { delete(k, s.allocator) }
	clear(&s.viewers)
	for &vf in s.video_queue { destroy_encoded_video_frame(&vf, s.allocator) }
	clear(&s.video_queue)
	for &ap in s.audio_queue { destroy_encoded_audio_packet(&ap, s.allocator) }
	clear(&s.audio_queue)
	s.keyframe_requested = false
	set_status_locked(s, "Left room")
	sync.mutex_unlock(&s.mu)

	sync.mutex_lock(&s.ws_mu)
	if s.rtc_ws != nil {
		if was_in_room { _ = rtc_ws_send_text(s.rtc_ws, `{"type":"leave"}`) }
		rtc_ws_close(s.rtc_ws)
		s.rtc_ws = nil
	}
	sync.mutex_unlock(&s.ws_mu)

	if w != nil {
		thread.join(w)
		thread.destroy(w)
	}
	close_all_peers(s)
}

session_set_watching :: proc(s: ^Session, peer_id: string, watch: bool) {
	if s == nil { return }
	dc, vtr: c.int

	sync.mutex_lock(&s.mu)
	if watch {
		if !(peer_id in s.watching) {
			s.watching[strings.clone(peer_id, s.allocator)] = true
		}
	} else {
		if peer_id in s.watching {
			k_rem, _ := delete_key(&s.watching, peer_id)
			delete(k_rem, s.allocator)
		}
		clear_peer_video_queue_locked(s, peer_id)
	}
	if p, found := &s.peers[peer_id]; found {
		if p.dc_open && p.dc > 0 { dc = p.dc }
		vtr = p.video_tr
		if watch {
			video_rtp_receiver_reset(&p.rtp_rx)
			clear_peer_video_queue_locked(s, peer_id)
			p.waiting_for_keyframe = true
		} else {
			video_rtp_receiver_reset(&p.rtp_rx)
			p.waiting_for_keyframe = true
		}
	}
	sync.mutex_unlock(&s.mu)

	if dc > 0 {
		pkt := encode_watch(watch, context.temp_allocator)
		_ = rtcSendMessage(dc, raw_data(pkt), c.int(len(pkt)))
	}
	if watch && vtr > 0 {
		_ = rtcRequestKeyframe(vtr)
	}
}

session_poll_snapshot :: proc(s: ^Session, allocator := context.allocator) -> Session_Snapshot {
	snap := Session_Snapshot{
		members = make([dynamic]Member_Snapshot, allocator),
	}
	if s == nil { return snap }

	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)

	snap.local_id = strings.clone(s.local_id, allocator)
	snap.in_room = s.in_room
	snap.busy = s.busy
	snap.status = strings.clone(s.status, allocator)
	if s.has_invite {
		if link, ok := invite_encode(s.invite, allocator); ok {
			snap.invite_link = link
		}
	}
	snap.viewer_count = len(s.viewers)

	for m in s.members {
		ms := Member_Snapshot{
			id      = strings.clone(m.id, allocator),
			name    = strings.clone(m.name, allocator),
			sharing = m.sharing,
			width   = m.width,
			height  = m.height,
			codec   = strings.clone(m.codec, allocator),
			version = strings.clone(m.version, allocator),
			watching = m.id in s.watching,
		}
		if p, found := s.peers[m.id]; found {
			ms.connected = p.connected
			ms.path_version = strings.clone(p.path_version, allocator)
		}
		if info, has := s.stream_info[m.id]; has {
			ms.has_stream_info = true
			ms.stream_info = Stream_Info{
				codec        = strings.clone(info.codec, allocator),
				bitrate_kbps = info.bitrate_kbps,
			}
		}
		if ep, has := s.peer_avatar_epochs[m.id]; has {
			ms.avatar_epoch = ep
		}
		if ep, has := s.peer_preview_epochs[m.id]; has {
			ms.preview_epoch = ep
		}
		if m.id == s.local_id {
			if len(s.viewers) > 0 {
				vs := make([]string, len(s.viewers), allocator)
				vi := 0
				for vid in s.viewers {
					vs[vi] = strings.clone(vid, allocator)
					vi += 1
				}
				ms.viewers = vs
			}
		} else if pvs, has := s.peer_viewers[m.id]; has && len(pvs) > 0 {
			vs := make([]string, len(pvs), allocator)
			for v, vi in pvs {
				vs[vi] = strings.clone(v, allocator)
			}
			ms.viewers = vs
		}
		append(&snap.members, ms)
	}

	{
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		sort_members_by_name(snap.members[:])
		for &ms in snap.members {
			if len(ms.viewers) <= 1 { continue }
			Viewer_Sort_Entry :: struct {
				id:       string,
				sort_key: string,
			}
			entries := make([]Viewer_Sort_Entry, len(ms.viewers), context.temp_allocator)
			for vid, i in ms.viewers {
				vname := vid
				for m in s.members {
					if m.id == vid && len(strings.trim_space(m.name)) > 0 {
						vname = m.name
						break
					}
				}
				entries[i] = Viewer_Sort_Entry{
					id       = vid,
					sort_key = strings.to_lower(strings.trim_space(vname), context.temp_allocator),
				}
			}
			slice.sort_by(entries, proc(a, b: Viewer_Sort_Entry) -> bool {
				if a.sort_key != b.sort_key { return a.sort_key < b.sort_key }
				return a.id < b.id
			})
			for e, i in entries {
				ms.viewers[i] = e.id
			}
		}
	}
	return snap
}

sort_members_by_name :: proc(members: []Member_Snapshot) {
	if len(members) <= 1 { return }
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	slice.sort_by(members, proc(a, b: Member_Snapshot) -> bool {
		na := strings.to_lower(strings.trim_space(a.name), context.temp_allocator)
		nb := strings.to_lower(strings.trim_space(b.name), context.temp_allocator)
		if na != nb { return na < nb }
		return a.id < b.id
	})
}

destroy_session_snapshot :: proc(snap: ^Session_Snapshot, allocator := context.allocator) {
	delete(snap.local_id, allocator)
	delete(snap.status, allocator)
	delete(snap.invite_link, allocator)
	for &m in snap.members {
		delete(m.id, allocator)
		delete(m.name, allocator)
		delete(m.codec, allocator)
		delete(m.version, allocator)
		delete(m.path_version, allocator)
		for v in m.viewers { delete(v, allocator) }
		delete(m.viewers, allocator)
		destroy_stream_info(&m.stream_info, allocator)
	}
	delete(snap.members)
	snap^ = {}
}

@(private)
on_rtc_ws_open :: proc "c" (id: c.int, ptr: rawptr) {
	context = runtime.default_context()
	_ = id
	c_ws := (^Rtc_Ws_Client)(ptr)
	if c_ws == nil { return }
	sync.mutex_lock(&c_ws.mu)
	c_ws.opened = true
	sync.cond_broadcast(&c_ws.cond)
	sync.mutex_unlock(&c_ws.mu)
}

@(private)
on_rtc_ws_closed :: proc "c" (id: c.int, ptr: rawptr) {
	context = runtime.default_context()
	_ = id
	c_ws := (^Rtc_Ws_Client)(ptr)
	if c_ws == nil { return }
	sync.mutex_lock(&c_ws.mu)
	c_ws.closed = true
	sync.cond_broadcast(&c_ws.cond)
	sync.mutex_unlock(&c_ws.mu)
}

@(private)
on_rtc_ws_error :: proc "c" (id: c.int, error: cstring, ptr: rawptr) {
	context = runtime.default_context()
	_ = id
	c_ws := (^Rtc_Ws_Client)(ptr)
	if c_ws == nil { return }
	sync.mutex_lock(&c_ws.mu)
	if error != nil && len(c_ws.error_text) == 0 {
		c_ws.error_text = strings.clone(string(error), c_ws.allocator)
	}
	c_ws.closed = true
	sync.cond_broadcast(&c_ws.cond)
	sync.mutex_unlock(&c_ws.mu)
}

@(private)
on_rtc_ws_message :: proc "c" (id: c.int, data: rawptr, size: c.int, ptr: rawptr) {
	context = runtime.default_context()
	_ = id
	c_ws := (^Rtc_Ws_Client)(ptr)
	if c_ws == nil || data == nil || size >= 0 { return }
	txt := string(cstring(data))
	if len(txt) == 0 || len(txt) > 65536 { return }
	sync.mutex_lock(&c_ws.mu)
	if !c_ws.closed && len(c_ws.messages) < 512 {
		append(&c_ws.messages, strings.clone(txt, c_ws.allocator))
		sync.cond_signal(&c_ws.cond)
	}
	sync.mutex_unlock(&c_ws.mu)
}

@(private)
rtc_ws_send_text :: proc(c_ws: ^Rtc_Ws_Client, text: string) -> bool {
	if c_ws == nil || len(text) == 0 { return false }
	sync.mutex_lock(&c_ws.mu)
	ws := (c_ws.opened && !c_ws.closed) ? c_ws.ws : c.int(0)
	sync.mutex_unlock(&c_ws.mu)
	if ws <= 0 { return false }
	cstr := strings.clone_to_cstring(text, context.temp_allocator)
	return rtcSendMessage(ws, rawptr(cstr), -1) >= 0
}

@(private)
rtc_ws_close :: proc(c_ws: ^Rtc_Ws_Client) {
	if c_ws == nil { return }
	sync.mutex_lock(&c_ws.mu)
	c_ws.closed = true
	ws := c_ws.ws
	sync.cond_broadcast(&c_ws.cond)
	sync.mutex_unlock(&c_ws.mu)
	if ws > 0 {
		_ = rtcClose(ws)
	}
}

@(private)
ws_send_json :: proc(s: ^Session, gen: u64, v: any) -> bool {
	raw, err := json.marshal(v, {}, context.temp_allocator)
	if err != nil { return false }

	sync.mutex_lock(&s.ws_mu)
	defer sync.mutex_unlock(&s.ws_mu)
	if s.ws_gen != gen || s.rtc_ws == nil { return false }
	return rtc_ws_send_text(s.rtc_ws, string(raw))
}

@(private)
is_valid_udp_candidate :: proc(cand: string) -> bool {
	low := strings.to_lower(cand, context.temp_allocator)
	if !strings.contains(low, " udp ") { return false }
	if strings.contains(low, " 0.0.0.0 ") || strings.contains(low, " :: ") { return false }
	return true
}

@(private)
send_local_sdp_now :: proc(s: ^Session, gen: u64, peer_id: string, pc: c.int, kind_str, to_session, attempt_token: string) {
	if pc <= 0 || len(kind_str) == 0 || len(to_session) == 0 { return }
	sdp_buf := make([]u8, 16384, context.temp_allocator)
	n := rtcGetLocalDescription(pc, cstring(raw_data(sdp_buf)), c.int(len(sdp_buf)))
	if n <= 0 { return }
	sdp_str := string(cstring(raw_data(sdp_buf)))
	if len(sdp_str) == 0 { return }

	inner := Signal_Sdp_Payload{
		type             = kind_str,
		sdp              = sdp_str,
		p2pshare_attempt = attempt_token,
	}
	inner_raw, err1 := json.marshal(inner, {}, context.temp_allocator)
	if err1 != nil { return }

	Out_Signal :: struct {
		type:       string `json:"type"`,
		to:         string `json:"to"`,
		to_session: string `json:"to_session"`,
		kind:       string `json:"kind"`,
		payload:    string `json:"payload"`,
	}
	_ = ws_send_json(s, gen, Out_Signal{
		type       = "signal",
		to         = peer_id,
		to_session = to_session,
		kind       = kind_str,
		payload    = string(inner_raw),
	})
	session_log(s, "media_sdp_sent", fmt.tprintf("peer=%s kind=%s bytes=%d", peer_id[:min(len(peer_id), 12)], kind_str, len(sdp_str)))
}

@(private)
on_pc_description :: proc "c" (pc: c.int, sdp: cstring, kind: cstring, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil || sdp == nil || kind == nil { return }
	s := cb.session

	kind_str := string(kind)

	to_session: string
	attempt_token: string
	send_now := false
	sync.mutex_lock(&s.mu)
	if s.generation == cb.generation {
		if p, ok := &s.peers[cb.peer_id]; ok && p.pc == pc {
			delete(p.local_sdp_kind, s.allocator)
			p.local_sdp_kind = strings.clone(kind_str, s.allocator)
			if p.gathering_complete && !p.local_sdp_sent {
				p.local_sdp_sent = true
				send_now = true
				to_session = strings.clone(p.remote_session, context.temp_allocator)
				attempt_token = strings.clone(p.attempt_token, context.temp_allocator)
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if send_now {
		send_local_sdp_now(s, cb.generation, cb.peer_id, pc, kind_str, to_session, attempt_token)
	}
}

@(private)
on_pc_gathering_state :: proc "c" (pc: c.int, state: Rtc_Gathering_State, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	if state != .Complete { return }
	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil { return }
	s := cb.session

	send_now := false
	kind_str: string
	to_session: string
	attempt_token: string
	sync.mutex_lock(&s.mu)
	if s.generation == cb.generation {
		if p, ok := &s.peers[cb.peer_id]; ok && p.pc == pc {
			p.gathering_complete = true
			if !p.local_sdp_sent && len(p.local_sdp_kind) > 0 {
				p.local_sdp_sent = true
				send_now = true
				kind_str = strings.clone(p.local_sdp_kind, context.temp_allocator)
				to_session = strings.clone(p.remote_session, context.temp_allocator)
				attempt_token = strings.clone(p.attempt_token, context.temp_allocator)
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if send_now {
		send_local_sdp_now(s, cb.generation, cb.peer_id, pc, kind_str, to_session, attempt_token)
	}
}

@(private)
on_pc_candidate :: proc "c" (pc: c.int, cand: cstring, mid: cstring, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	_ = mid

	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil || cand == nil { return }
	s := cb.session

	raw_cand := string(cand)
	sdp_cand := strings.has_prefix(raw_cand, "a=") ? raw_cand : fmt.tprintf("a=%s", raw_cand)
	if !is_valid_udp_candidate(sdp_cand) { return }

	to_session: string
	attempt_token: string
	send_now := false
	sync.mutex_lock(&s.mu)
	if s.generation == cb.generation {
		if p, ok := &s.peers[cb.peer_id]; ok && p.pc == pc {
			if !p.local_sdp_sent {
				// Candidate will be embedded in the full SDP when gathering completes.
			} else if p.negotiated {
				send_now = true
				to_session = strings.clone(p.remote_session, context.temp_allocator)
				attempt_token = strings.clone(p.attempt_token, context.temp_allocator)
			} else if len(p.pending_local_cands) < 32 {
				append(&p.pending_local_cands, strings.clone(sdp_cand, s.allocator))
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if !send_now || len(to_session) == 0 { return }
	send_local_ice_batch(s, cb.generation, cb.peer_id, to_session, attempt_token, []string{sdp_cand})
}

@(private)
send_local_ice_batch :: proc(s: ^Session, gen: u64, peer_id, to_session, attempt_token: string, cands: []string) {
	if len(cands) == 0 || len(to_session) == 0 { return }
	inner := Signal_Ice_Payload{
		candidates       = cands,
		p2pshare_attempt = attempt_token,
	}
	inner_raw, err1 := json.marshal(inner, {}, context.temp_allocator)
	if err1 != nil { return }

	Out_Ice :: struct {
		type:       string `json:"type"`,
		to:         string `json:"to"`,
		to_session: string `json:"to_session"`,
		kind:       string `json:"kind"`,
		payload:    string `json:"payload"`,
	}
	_ = ws_send_json(s, gen, Out_Ice{
		type       = "signal",
		to         = peer_id,
		to_session = to_session,
		kind       = "ice",
		payload    = string(inner_raw),
	})
}

@(private)
on_pc_state :: proc "c" (pc: c.int, state: Rtc_State, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil { return }
	s := cb.session

	local_buf:  [128]u8
	remote_buf: [128]u8
	path_ver := ""
	if state == .Connected {
		if rtcGetSelectedCandidatePair(pc, &local_buf[0], 128, &remote_buf[0], 128) == RTC_ERR_SUCCESS {
			r := string(cstring(&remote_buf[0]))
			path_ver = strings.contains(r, ":") && strings.count(r, ":") > 1 ? "IPv6" : "IPv4"
		}
	}

	now := time.tick_now()
	log_state := ""
	sync.mutex_lock(&s.mu)
	if s.generation == cb.generation {
		if p, ok := &s.peers[cb.peer_id]; ok && p.pc == pc {
			p.connected = state == .Connected
			if len(path_ver) > 0 {
				delete(p.path_version, s.allocator)
				p.path_version = strings.clone(path_ver, s.allocator)
			}
			if state == .Connected {
				p.retry_count = 0
				p.retry_at = {}
				log_state = fmt.tprintf("peer=%s state=Connected path=%s", cb.peer_id[:min(len(cb.peer_id), 12)], path_ver)
			} else if state == .Failed || state == .Disconnected || state == .Closed {
				if p.absent_since._nsec == 0 && p.retry_at._nsec == 0 {
					delay := state == .Closed ? 200 * time.Millisecond : time.Duration(min(2 << u32(min(p.retry_count, 3)), 15)) * time.Second
					p.retry_at = time.Tick{_nsec = now._nsec + i64(delay)}
				}
				log_state = fmt.tprintf("peer=%s state=%v", cb.peer_id[:min(len(cb.peer_id), 12)], state)
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if len(log_state) > 0 {
		session_log(s, "media_ice_state", log_state)
		session_wake(s)
	}
}

@(private)
remove_peer_cached_state_locked :: proc(s: ^Session, peer_id: string) {
	alloc := s.allocator
	if peer_id in s.watching {
		k, _ := delete_key(&s.watching, peer_id)
		delete(k, alloc)
	}
	clear_peer_video_queue_locked(s, peer_id)
	if peer_id in s.stream_info {
		k, info := delete_key(&s.stream_info, peer_id)
		delete(k, alloc)
		destroy_stream_info(&info, alloc)
	}
	if peer_id in s.peer_avatar_hashes {
		k, v := delete_key(&s.peer_avatar_hashes, peer_id)
		delete(k, alloc)
		delete(v, alloc)
	}
	if peer_id in s.peer_avatar_bytes {
		k, v := delete_key(&s.peer_avatar_bytes, peer_id)
		delete(k, alloc)
		delete(v, alloc)
	}
	if peer_id in s.peer_avatar_epochs {
		k, _ := delete_key(&s.peer_avatar_epochs, peer_id)
		delete(k, alloc)
	}
	if peer_id in s.peer_preview_bytes {
		k, v := delete_key(&s.peer_preview_bytes, peer_id)
		delete(k, alloc)
		delete(v, alloc)
	}
	if peer_id in s.peer_preview_epochs {
		k, _ := delete_key(&s.peer_preview_epochs, peer_id)
		delete(k, alloc)
	}
	if peer_id in s.peer_viewers {
		k, vs := delete_key(&s.peer_viewers, peer_id)
		delete(k, alloc)
		for v in vs { delete(v, alloc) }
		delete(vs, alloc)
	}
}

@(private)
broadcast_viewer_list :: proc(s: ^Session) {
	dcs := make([dynamic]c.int, context.temp_allocator)
	vlist := make([dynamic]string, context.temp_allocator)
	sync.mutex_lock(&s.mu)
	sharing := s.sharing
	if s.in_room {
		for k in s.viewers {
			append(&vlist, strings.clone(k, context.temp_allocator))
		}
		for _, p in s.peers {
			if p.dc_open && p.dc > 0 {
				append(&dcs, p.dc)
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if len(dcs) == 0 { return }
	out_list := sharing ? vlist[:] : []string{}
	if pkt, ok := encode_viewer_list(out_list, context.temp_allocator); ok {
		for dc in dcs {
			_ = rtcSendMessage(dc, raw_data(pkt), c.int(len(pkt)))
		}
	}
}

@(private)
send_initial_dc_state :: proc(s: ^Session, dc: c.int, peer_id: string, gen: u64) {
	watching := false
	has_info := false
	info := Stream_Info{}
	av_hash := ""
	send_av := false
	sharing := false
	vlist := make([dynamic]string, context.temp_allocator)
	prev_copy: []u8

	sync.mutex_lock(&s.mu)
	if s.generation == gen {
		if p, ok := &s.peers[peer_id]; ok && p.dc == dc && !p.initial_dc_sent {
			p.initial_dc_sent = true
			watching = peer_id in s.watching
			sharing = s.sharing
			if s.has_own_stream_info && len(s.own_stream_info.codec) > 0 {
				has_info = true
				info.codec = strings.clone(s.own_stream_info.codec, context.temp_allocator)
				info.bitrate_kbps = s.own_stream_info.bitrate_kbps
			}
			if len(s.own_avatar_hash) > 0 {
				av_hash = strings.clone(s.own_avatar_hash, context.temp_allocator)
				send_av = true
			}
			if sharing {
				for k in s.viewers {
					append(&vlist, strings.clone(k, context.temp_allocator))
				}
				if !watching && len(s.own_preview_jpeg) > 0 {
					prev_copy = make([]u8, len(s.own_preview_jpeg), context.temp_allocator)
					copy(prev_copy, s.own_preview_jpeg)
				}
			}
		} else {
			sync.mutex_unlock(&s.mu)
			return
		}
	} else {
		sync.mutex_unlock(&s.mu)
		return
	}
	sync.mutex_unlock(&s.mu)

	pkt := encode_watch(watching, context.temp_allocator)
	_ = rtcSendMessage(dc, raw_data(pkt), c.int(len(pkt)))
	if has_info {
		if si_pkt, ok := encode_stream_info(info, context.temp_allocator); ok {
			_ = rtcSendMessage(dc, raw_data(si_pkt), c.int(len(si_pkt)))
		}
	}
	if send_av {
		if ah_pkt, ok := encode_avatar_hash(av_hash, context.temp_allocator); ok {
			_ = rtcSendMessage(dc, raw_data(ah_pkt), c.int(len(ah_pkt)))
		}
	}
	if sharing {
		if vl_pkt, ok := encode_viewer_list(vlist[:], context.temp_allocator); ok {
			_ = rtcSendMessage(dc, raw_data(vl_pkt), c.int(len(vl_pkt)))
		}
		if len(prev_copy) > 0 {
			if pv_pkt, ok := encode_preview(prev_copy, context.temp_allocator); ok {
				_ = rtcSendMessage(dc, raw_data(pv_pkt), c.int(len(pv_pkt)))
			}
		}
	}
}

@(private)
on_dc_open :: proc "c" (dc: c.int, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil { return }
	s := cb.session

	sync.mutex_lock(&s.mu)
	valid := s.generation == cb.generation
	if valid {
		if p, ok := &s.peers[cb.peer_id]; ok && p.dc == dc {
			p.dc_open = true
		} else {
			valid = false
		}
	}
	sync.mutex_unlock(&s.mu)
	if !valid { return }

	send_initial_dc_state(s, dc, cb.peer_id, cb.generation)
}

@(private)
on_dc_message :: proc "c" (dc: c.int, data: rawptr, size: c.int, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil || data == nil || size <= 0 { return }
	s := cb.session
	alloc := s.allocator

	bytes := ([^]u8)(data)[:size]
	msg, ok := decode_control_message(bytes, alloc)
	if !ok { return }

	viewers_changed := false
	send_reply: []u8

	sync.mutex_lock(&s.mu)
	if s.generation != cb.generation {
		sync.mutex_unlock(&s.mu)
		destroy_control_message(&msg, alloc)
		return
	}

	switch msg.kind {
	case .Watch:
		if msg.watching {
			if !(cb.peer_id in s.viewers) {
				s.viewers[strings.clone(cb.peer_id, alloc)] = true
				viewers_changed = true
			}
			s.keyframe_requested = true
		} else {
			if cb.peer_id in s.viewers {
				k_rem, _ := delete_key(&s.viewers, cb.peer_id)
				delete(k_rem, alloc)
				viewers_changed = true
			}
		}
		destroy_control_message(&msg, alloc)
	case .Stream_Info:
		if prev, has := &s.stream_info[cb.peer_id]; has {
			destroy_stream_info(prev, alloc)
			prev^ = msg.stream_info
			msg.stream_info = {}
		} else {
			s.stream_info[strings.clone(cb.peer_id, alloc)] = msg.stream_info
			msg.stream_info = {}
		}
		destroy_control_message(&msg, alloc)
	case .Preview:
		if prev_b, has := s.peer_preview_bytes[cb.peer_id]; has {
			delete(prev_b, alloc)
			s.peer_preview_bytes[cb.peer_id] = msg.bytes
		} else {
			s.peer_preview_bytes[strings.clone(cb.peer_id, alloc)] = msg.bytes
		}
		msg.bytes = nil
		s.next_media_epoch += 1
		if _, has_e := s.peer_preview_epochs[cb.peer_id]; has_e {
			s.peer_preview_epochs[cb.peer_id] = s.next_media_epoch
		} else {
			s.peer_preview_epochs[strings.clone(cb.peer_id, alloc)] = s.next_media_epoch
		}
		destroy_control_message(&msg, alloc)
	case .Viewer_List:
		if prev_vs, has := s.peer_viewers[cb.peer_id]; has {
			for v in prev_vs { delete(v, alloc) }
			delete(prev_vs, alloc)
			s.peer_viewers[cb.peer_id] = msg.viewers
		} else {
			s.peer_viewers[strings.clone(cb.peer_id, alloc)] = msg.viewers
		}
		msg.viewers = nil
		destroy_control_message(&msg, alloc)
	case .Avatar_Hash:
		if len(msg.hash) == 0 {
			if old_h, has_h := s.peer_avatar_hashes[cb.peer_id]; has_h {
				delete(old_h, alloc)
				s.peer_avatar_hashes[cb.peer_id] = strings.clone("", alloc)
			}
			if old_b, has_b := s.peer_avatar_bytes[cb.peer_id]; has_b {
				k_b, _ := delete_key(&s.peer_avatar_bytes, cb.peer_id)
				delete(k_b, alloc)
				delete(old_b, alloc)
			}
			s.next_media_epoch += 1
			if _, has_e := s.peer_avatar_epochs[cb.peer_id]; has_e {
				s.peer_avatar_epochs[cb.peer_id] = s.next_media_epoch
			} else {
				s.peer_avatar_epochs[strings.clone(cb.peer_id, alloc)] = s.next_media_epoch
			}
		} else {
			cur_h, has_h := s.peer_avatar_hashes[cb.peer_id]
			cur_b, has_b := s.peer_avatar_bytes[cb.peer_id]
			if !has_h || cur_h != msg.hash || !has_b || len(cur_b) == 0 {
				if req_pkt, rok := encode_avatar_request(msg.hash, context.temp_allocator); rok {
					send_reply = req_pkt
				}
			}
		}
		destroy_control_message(&msg, alloc)
	case .Avatar_Request:
		if len(s.own_avatar_bytes) > 0 && msg.hash == s.own_avatar_hash {
			if data_pkt, dok := encode_avatar_data(s.own_avatar_bytes, context.temp_allocator); dok {
				send_reply = data_pkt
			}
		}
		destroy_control_message(&msg, alloc)
	case .Avatar_Data:
		if len(msg.bytes) > 0 {
			if old_h, has_h := s.peer_avatar_hashes[cb.peer_id]; has_h {
				delete(old_h, alloc)
				s.peer_avatar_hashes[cb.peer_id] = msg.hash
			} else {
				s.peer_avatar_hashes[strings.clone(cb.peer_id, alloc)] = msg.hash
			}
			msg.hash = ""
			if old_b, has_b := s.peer_avatar_bytes[cb.peer_id]; has_b {
				delete(old_b, alloc)
				s.peer_avatar_bytes[cb.peer_id] = msg.bytes
			} else {
				s.peer_avatar_bytes[strings.clone(cb.peer_id, alloc)] = msg.bytes
			}
			msg.bytes = nil
			s.next_media_epoch += 1
			if _, has_e := s.peer_avatar_epochs[cb.peer_id]; has_e {
				s.peer_avatar_epochs[cb.peer_id] = s.next_media_epoch
			} else {
				s.peer_avatar_epochs[strings.clone(cb.peer_id, alloc)] = s.next_media_epoch
			}
		}
		destroy_control_message(&msg, alloc)
	case .Invalid:
		destroy_control_message(&msg, alloc)
	}
	sync.mutex_unlock(&s.mu)

	if len(send_reply) > 0 && dc > 0 {
		_ = rtcSendMessage(dc, raw_data(send_reply), c.int(len(send_reply)))
	}
	if viewers_changed {
		broadcast_viewer_list(s)
	}
}

@(private)
on_pc_datachannel :: proc "c" (pc: c.int, dc: c.int, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	_ = pc

	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil { return }

	label_buf: [64]u8
	if rtcGetTrackMid(dc, &label_buf[0], 0) == 0 {}
	if rtcGetDataChannelLabel(dc, &label_buf[0], 64) < 0 { return }
	if string(cstring(&label_buf[0])) != CONTROL_CHANNEL_LABEL { return }

	rtcSetUserPointer(dc, cb)
	_ = rtcSetOpenCallback(dc, on_dc_open)
	_ = rtcSetMessageCallback(dc, on_dc_message)

	s := cb.session
	is_open_now := rtcIsOpen(dc)
	sync.mutex_lock(&s.mu)
	if s.generation == cb.generation {
		if p, ok := &s.peers[cb.peer_id]; ok && p.pc == pc {
			p.dc = dc
			p.dc_open = is_open_now
		} else {
			is_open_now = false
		}
	} else {
		is_open_now = false
	}
	sync.mutex_unlock(&s.mu)

	if is_open_now {
		send_initial_dc_state(s, dc, cb.peer_id, cb.generation)
	}
}

@(private)
on_video_pli :: proc "c" (tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	_ = tr
	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil { return }
	s := cb.session
	sync.mutex_lock(&s.mu)
	if s.generation == cb.generation {
		s.keyframe_requested = true
	}
	sync.mutex_unlock(&s.mu)
}

@(private)
on_track_open :: proc "c" (tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil { return }
	s := cb.session
	sync.mutex_lock(&s.mu)
	if s.generation == cb.generation {
		if p, ok := &s.peers[cb.peer_id]; ok {
			if p.video_tr == tr { p.video_open = true }
			if p.audio_tr == tr { p.audio_open = true }
		}
	}
	sync.mutex_unlock(&s.mu)
}

@(private)
resolve_peer_audio_pt_locked :: proc(p: ^Peer_Conn) {
	if p == nil || p.audio_tr <= 0 { return }
	raw_pts: [4]c.int
	n := int(rtcGetTrackPayloadTypesForCodec(p.audio_tr, "opus", &raw_pts[0], c.int(len(raw_pts))))
	if n > 0 {
		for i := 0; i < min(n, len(raw_pts)); i += 1 {
			if raw_pts[i] > 0 && raw_pts[i] <= 127 {
				p.tx_audio_pt = u8(raw_pts[i])
				return
			}
		}
	}
	if p.tx_audio_pt == 0 {
		p.tx_audio_pt = 111
	}
}

@(private)
on_audio_rtp :: proc "c" (tr: c.int, data: rawptr, size: c.int, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil || data == nil || size <= 0 { return }
	s := cb.session
	raw := ([^]u8)(data)[:size]

	// parse_rtp_packet rejects RTCP (payload types 192..223) and malformed frames.
	_, ts, _, _, _, payload, ok := parse_rtp_packet(raw)
	if !ok || len(payload) == 0 { return }

	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	if s.generation != cb.generation { return }
	p, found := &s.peers[cb.peer_id]
	if !found || p.audio_tr != tr || !(cb.peer_id in s.watching) { return }

	max_audio := s.playback_delay_ms > 0 ? 160 : MAX_QUEUED_AUDIO_PACKETS
	if len(s.audio_queue) >= max_audio {
		oldest := s.audio_queue[0]
		destroy_encoded_audio_packet(&oldest, s.allocator)
		ordered_remove(&s.audio_queue, 0)
	}
	buf := make([]u8, len(payload), s.allocator)
	copy(buf, payload)
	append(&s.audio_queue, Encoded_Audio_Packet{
		peer_id     = strings.clone(cb.peer_id, s.allocator),
		data        = buf,
		rtp_ts      = ts,
		received_at = time.tick_now(),
	})
}

@(private)
clear_peer_video_queue_locked :: proc(s: ^Session, peer_id: string) {
	for i := len(s.video_queue) - 1; i >= 0; i -= 1 {
		if s.video_queue[i].peer_id == peer_id {
			old := s.video_queue[i]
			destroy_encoded_video_frame(&old, s.allocator)
			ordered_remove(&s.video_queue, i)
		}
	}
}

@(private)
resolve_peer_video_pts_locked :: proc(s: ^Session, p: ^Peer_Conn) -> (resolved_now: bool, codec_detail: string) {
	if p == nil || p.video_tr <= 0 || p.pts_resolved { return false, "" }
	raw_265: [8]c.int
	raw_264: [8]c.int
	n265 := int(rtcGetTrackPayloadTypesForCodec(p.video_tr, "H265", &raw_265[0], c.int(len(raw_265))))
	n264 := int(rtcGetTrackPayloadTypesForCodec(p.video_tr, "H264", &raw_264[0], c.int(len(raw_264))))

	h265_pts: [8]u8
	h265_len := 0
	if n265 > 0 {
		for i := 0; i < min(n265, len(h265_pts)); i += 1 {
			if raw_265[i] > 0 && raw_265[i] <= 127 {
				h265_pts[h265_len] = u8(raw_265[i])
				h265_len += 1
			}
		}
	}
	h264_pts: [8]u8
	h264_len := 0
	if n264 > 0 {
		for i := 0; i < min(n264, len(h264_pts)); i += 1 {
			if raw_264[i] > 0 && raw_264[i] <= 127 {
				h264_pts[h264_len] = u8(raw_264[i])
				h264_len += 1
			}
		}
	}

	if h265_len > 0 || h264_len > 0 {
		video_rtp_receiver_set_pts(&p.rtp_rx, h265_pts[:h265_len], h264_pts[:h264_len])
		p.tx_h265_pt = h265_len > 0 ? h265_pts[0] : 0
		p.tx_h264_pt = h264_len > 0 ? h264_pts[0] : 0
		if p.video_open || p.negotiated {
			p.pts_resolved = true
			if p.audio_tr > 0 {
				resolve_peer_audio_pt_locked(p)
			}
			resolved_now = true
			codec_detail = fmt.tprintf(
				"peer=%s h265_pt=%d h264_pt=%d opus_pt=%d video_open=%v audio_open=%v",
				p.peer_id, p.tx_h265_pt, p.tx_h264_pt, p.tx_audio_pt, p.video_open, p.audio_open,
			)
		}
	}
	desc_buf: [4096]u8
	if rtcGetTrackDescription(p.video_tr, &desc_buf[0], c.int(len(desc_buf))) > 0 {
		desc := string(cstring(&desc_buf[0]))
		video_rtp_parse_rtx_from_sdp(&p.rtp_rx, desc)
	}
	if si, has := s.stream_info[p.peer_id]; has {
		p.rtp_rx.fallback_codec = si.codec == "hevc" ? .Hevc : .H264
	}
	return resolved_now, codec_detail
}

@(private)
enqueue_assembled_video_frame_locked :: proc(s: ^Session, p: ^Peer_Conn, af: ^Assembled_Video_Frame, now: time.Tick) -> (want_pli: bool) {
	if s == nil || p == nil || af == nil || len(af.data) == 0 { return false }

	codec_str := af.codec == .Hevc ? "hevc" : "h264"
	codec_changed := len(p.last_rx_codec) > 0 && p.last_rx_codec != codec_str
	if len(p.last_rx_codec) == 0 || codec_changed {
		delete(p.last_rx_codec, s.allocator)
		p.last_rx_codec = strings.clone(codec_str, s.allocator)
	}

	peer_frames := 0
	peer_bytes := 0
	for &item in s.video_queue {
		if item.peer_id == p.peer_id {
			peer_frames += 1
			peer_bytes += len(item.data)
		}
	}
	max_frames := s.playback_delay_ms > 0 ? 144 : MAX_QUEUED_VIDEO_FRAMES
	max_bytes := s.playback_delay_ms > 0 ? 16 * 1024 * 1024 : MAX_QUEUED_VIDEO_BYTES
	full := peer_frames >= max_frames || peer_bytes + len(af.data) > max_bytes
	contig := af.contiguous && !codec_changed
	if full || !contig {
		clear_peer_video_queue_locked(s, p.peer_id)
		p.waiting_for_keyframe = true
		want_pli = true
	}
	if af.keyframe {
		p.waiting_for_keyframe = false
	}
	if p.waiting_for_keyframe {
		delete(af.data, s.allocator)
		af.data = nil
		return true
	}

	append(&s.video_queue, Encoded_Video_Frame{
		peer_id     = strings.clone(p.peer_id, s.allocator),
		codec       = strings.clone(codec_str, s.allocator),
		data        = af.data,
		rtp_ts      = af.rtp_ts,
		received_at = now,
	})
	af.data = nil
	return want_pli
}

@(private)
should_send_pli_locked :: proc(p: ^Peer_Conn, now: time.Tick, min_interval := 500 * time.Millisecond) -> bool {
	if p == nil || p.video_tr <= 0 { return false }
	if p.last_pli_tick._nsec == 0 || time.tick_diff(p.last_pli_tick, now) >= min_interval {
		p.last_pli_tick = now
		return true
	}
	return false
}

@(private)
on_track_rtp :: proc "c" (tr: c.int, data: rawptr, size: c.int, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil || data == nil || size <= 0 { return }
	s := cb.session
	raw := ([^]u8)(data)[:size]
	now := time.tick_now()

	nack_buf: [80]u8
	nack_len := 0
	send_pli := false
	codec_log := ""
	log_fn: Session_Log_Proc
	log_ud: rawptr

	sync.mutex_lock(&s.mu)
	if s.generation == cb.generation {
		if p, ok := &s.peers[cb.peer_id]; ok && p.video_tr == tr {
			if si, has := s.stream_info[cb.peer_id]; has && len(si.codec) > 0 {
				p.rtp_rx.fallback_codec = si.codec == "hevc" ? .Hevc : .H264
			}
			if rn, cd := resolve_peer_video_pts_locked(s, p); rn {
				codec_log = cd
				log_fn = s.log_fn
				log_ud = s.log_userdata
			}
			frames := make([dynamic]Assembled_Video_Frame, context.temp_allocator)
			nack_len_raw, need_pli := video_rtp_push_packet(&p.rtp_rx, raw, now, &frames, nack_buf[:])
			nack_len = nack_len_raw
			watching := cb.peer_id in s.watching
			if !watching {
				for &af in frames {
					delete(af.data, s.allocator)
				}
			} else {
				for &af in frames {
					if enqueue_assembled_video_frame_locked(s, p, &af, now) {
						need_pli = true
					}
				}
				if need_pli && should_send_pli_locked(p, now) {
					send_pli = true
				}
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if len(codec_log) > 0 && log_fn != nil {
		log_fn(log_ud, "media_codecs_negotiated", codec_log)
	}

	if nack_len > 0 {
		_ = rtcSendMessage(tr, raw_data(nack_buf[:nack_len]), c.int(nack_len))
	}
	if send_pli {
		_ = rtcRequestKeyframe(tr)
	}
}

@(private)
configure_video_track :: proc(tr: c.int, cb: ^Peer_Rtc_Callbacks) {
	if tr <= 0 { return }
	rtcSetUserPointer(tr, cb)
	_ = rtcSetOpenCallback(tr, on_track_open)
	_ = rtcChainRtcpReceivingSession(tr)
	_ = rtcChainPliHandler(tr, on_video_pli)
	_ = rtcChainRtcpNackResponder(tr, 2048)
	_ = rtcSetMessageCallback(tr, on_track_rtp)
}

@(private)
configure_audio_track :: proc(tr: c.int, cb: ^Peer_Rtc_Callbacks) {
	if tr <= 0 { return }
	rtcSetUserPointer(tr, cb)
	_ = rtcSetOpenCallback(tr, on_track_open)
	_ = rtcChainRtcpReceivingSession(tr)
	_ = rtcSetMessageCallback(tr, on_audio_rtp)
}

@(private)
on_pc_track :: proc "c" (pc: c.int, tr: c.int, ptr: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	cb := (^Peer_Rtc_Callbacks)(ptr)
	if cb == nil || cb.session == nil { return }

	mid_buf: [64]u8
	if rtcGetTrackMid(tr, &mid_buf[0], 64) < 0 { return }
	mid := strings.to_lower(string(cstring(&mid_buf[0])), context.temp_allocator)

	desc_buf: [2048]u8
	desc := ""
	if rtcGetTrackDescription(tr, &desc_buf[0], 2048) > 0 {
		desc = strings.to_lower(string(cstring(&desc_buf[0])), context.temp_allocator)
	}

	is_video := strings.contains(mid, "video") || strings.contains(desc, "m=video")
	is_audio := strings.contains(mid, "audio") || strings.contains(desc, "m=audio")

	s := cb.session
	codec_log := ""
	log_fn: Session_Log_Proc
	log_ud: rawptr
	sync.mutex_lock(&s.mu)
	valid := false
	if s.generation == cb.generation {
		if p, ok := &s.peers[cb.peer_id]; ok && p.pc == pc {
			if is_video {
				p.video_tr = tr
				p.video_open = rtcIsOpen(tr)
				p.pts_resolved = false
				if rn, cd := resolve_peer_video_pts_locked(s, p); rn {
					codec_log = cd
					log_fn = s.log_fn
					log_ud = s.log_userdata
				}
				valid = true
			}
			if is_audio {
				p.audio_tr = tr
				p.audio_open = rtcIsOpen(tr)
				resolve_peer_audio_pt_locked(p)
				valid = true
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if len(codec_log) > 0 && log_fn != nil {
		log_fn(log_ud, "media_codecs_negotiated", codec_log)
	}
	if valid && is_video { configure_video_track(tr, cb) }
	if valid && is_audio { configure_audio_track(tr, cb) }
}

session_has_viewers :: proc(s: ^Session) -> bool {
	if s == nil { return false }
	sync.mutex_lock(&s.mu)
	has := len(s.viewers) > 0
	sync.mutex_unlock(&s.mu)
	return has
}

session_all_viewers_support_hevc :: proc(s: ^Session) -> bool {
	if s == nil { return true }
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	logs := make([dynamic]string, context.temp_allocator)
	log_fn: Session_Log_Proc
	log_ud: rawptr
	all_ok := true

	sync.mutex_lock(&s.mu)
	for peer_id, _ in s.viewers {
		if p, ok := &s.peers[peer_id]; ok && p.video_tr > 0 && p.video_open {
			if rn, cd := resolve_peer_video_pts_locked(s, p); rn {
				append(&logs, cd)
				log_fn = s.log_fn
				log_ud = s.log_userdata
			}
			if p.pts_resolved && p.tx_h265_pt == 0 {
				all_ok = false
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if log_fn != nil {
		for cd in logs { log_fn(log_ud, "media_codecs_negotiated", cd) }
	}
	return all_ok
}

session_send_video_frame :: proc(s: ^Session, annex_b: []u8, micros: u64) -> (sent_viewers: int, skipped_unsupported: int) {
	if s == nil || len(annex_b) == 0 { return 0, 0 }
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	Viewer_Pkts :: struct {
		tr:   c.int,
		pkts: [dynamic][]u8,
	}
	list := make([dynamic]Viewer_Pkts, context.temp_allocator)
	logs := make([dynamic]string, context.temp_allocator)
	log_fn: Session_Log_Proc
	log_ud: rawptr
	rtp_ts := u32((micros * 90) / 1000)

	sync.mutex_lock(&s.mu)
	if s.in_room && s.sharing {
		send_codec: Video_Rtp_Codec = s.share_codec == "hevc" ? .Hevc : .H264
		for peer_id, _ in s.viewers {
			if p, ok := &s.peers[peer_id]; ok && p.video_tr > 0 && p.video_open {
				if rn, cd := resolve_peer_video_pts_locked(s, p); rn {
					append(&logs, cd)
					log_fn = s.log_fn
					log_ud = s.log_userdata
				}
				if send_codec == .Hevc && p.pts_resolved && p.tx_h265_pt == 0 {
					skipped_unsupported += 1
					continue
				}
				if send_codec == .H264 && p.pts_resolved && p.tx_h264_pt == 0 {
					skipped_unsupported += 1
					continue
				}
				pt := send_codec == .Hevc ? (p.tx_h265_pt != 0 ? p.tx_h265_pt : u8(102)) : (p.tx_h264_pt != 0 ? p.tx_h264_pt : u8(127))
				ssrc := p.send_ssrc != 0 ? p.send_ssrc : u32(1)
				pkts := video_rtp_packetize_annex_b(annex_b, send_codec, pt, &p.send_seq, rtp_ts, ssrc, RTP_MAX_PAYLOAD_SIZE, s.allocator)
				append(&list, Viewer_Pkts{p.video_tr, pkts})
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if log_fn != nil {
		for cd in logs { log_fn(log_ud, "media_codecs_negotiated", cd) }
	}

	for &item in list {
		for pkt in item.pkts {
			_ = rtcSendMessage(item.tr, raw_data(pkt), c.int(len(pkt)))
			delete(pkt, s.allocator)
		}
		delete(item.pkts)
	}
	return len(list), skipped_unsupported
}

session_poll_video_rtp :: proc(s: ^Session) {
	if s == nil { return }
	now := time.tick_now()

	Poll_Action :: struct {
		tr:       c.int,
		nack_buf: [80]u8,
		nack_len: int,
		send_pli: bool,
	}
	Sdp_Flush :: struct {
		peer_id:       string,
		pc:            c.int,
		kind:          string,
		to_session:    string,
		attempt_token: string,
	}
	Retry_Peer :: struct {
		peer_id:        string,
		remote_session: string,
		retry_count:    int,
	}
	actions := make([dynamic]Poll_Action, context.temp_allocator)
	sdp_flushes := make([dynamic]Sdp_Flush, context.temp_allocator)
	retries := make([dynamic]Retry_Peer, context.temp_allocator)
	stale_pcs := make([dynamic]Peer_Conn, context.temp_allocator)
	viewers_changed := false
	gen := u64(0)

	sync.mutex_lock(&s.mu)
	gen = s.generation
	for peer_id, &p in s.peers {
		if p.absent_since._nsec != 0 && (!p.connected || time.tick_diff(p.absent_since, now) >= PC_ROSTER_GRACE) {
			append(&stale_pcs, p)
			k_p, _ := delete_key(&s.peers, peer_id)
			delete(k_p, s.allocator)
			if peer_id in s.viewers {
				kv, _ := delete_key(&s.viewers, peer_id)
				delete(kv, s.allocator)
				viewers_changed = true
			}
			remove_peer_cached_state_locked(s, peer_id)
			continue
		}
		// Flush local SDP if STUN gathering takes longer than 1.5s.
		if !p.local_sdp_sent && len(p.local_sdp_kind) > 0 && time.tick_diff(p.created_at, now) >= 1500 * time.Millisecond {
			p.local_sdp_sent = true
			append(&sdp_flushes, Sdp_Flush{
				peer_id       = strings.clone(peer_id, context.temp_allocator),
				pc            = p.pc,
				kind          = strings.clone(p.local_sdp_kind, context.temp_allocator),
				to_session    = strings.clone(p.remote_session, context.temp_allocator),
				attempt_token = strings.clone(p.attempt_token, context.temp_allocator),
			})
		}
		// Schedule retry if peer stays disconnected for > 15s after creation, or execute due retry.
		if p.absent_since._nsec == 0 {
			if !p.connected && p.retry_at._nsec == 0 && time.tick_diff(p.created_at, now) >= 15 * time.Second {
				delay_s := min(2 << u32(min(p.retry_count, 3)), 15)
				p.retry_at = time.Tick{_nsec = now._nsec + i64(time.Duration(delay_s) * time.Second)}
			}
			if !p.connected && p.retry_at._nsec != 0 && now._nsec >= p.retry_at._nsec && s.in_room {
				p.retry_at = {}
				append(&retries, Retry_Peer{
					peer_id        = strings.clone(peer_id, context.temp_allocator),
					remote_session = strings.clone(p.remote_session, context.temp_allocator),
					retry_count    = p.retry_count + 1,
				})
			}
		}

		if p.video_tr > 0 && p.video_open && (peer_id in s.watching) {
			frames := make([dynamic]Assembled_Video_Frame, context.temp_allocator)
			act := Poll_Action{tr = p.video_tr}
			nack_len, need_pli := video_rtp_poll(&p.rtp_rx, now, &frames, act.nack_buf[:])
			act.nack_len = nack_len
			for &af in frames {
				if enqueue_assembled_video_frame_locked(s, &p, &af, now) {
					need_pli = true
				}
			}
			if need_pli && should_send_pli_locked(&p, now) {
				act.send_pli = true
			}
			if act.nack_len > 0 || act.send_pli {
				append(&actions, act)
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	for &sp in stale_pcs {
		if sp.pc > 0 {
			_ = rtcClosePeerConnection(sp.pc)
			_ = rtcDeletePeerConnection(sp.pc)
		}
		if sp.cb_ctx != nil {
			delete(sp.cb_ctx.peer_id, s.allocator)
			free(sp.cb_ctx, s.allocator)
		}
		destroy_peer_conn_fields(&sp, s.allocator)
	}
	if viewers_changed {
		broadcast_viewer_list(s)
	}
	for sf in sdp_flushes {
		send_local_sdp_now(s, gen, sf.peer_id, sf.pc, sf.kind, sf.to_session, sf.attempt_token)
	}
	for rt in retries {
		if len(rt.peer_id) == 0 { continue }
		session_log(s, "media_connection_retry", fmt.tprintf("peer=%s attempt=%d", rt.peer_id[:min(len(rt.peer_id), 12)], rt.retry_count))
		create_peer_conn(s, gen, rt.peer_id, rt.remote_session, rt.retry_count)
		// Answerers request a fresh offer from the designated offerer rather than sending competing offers.
		if s.local_id > rt.peer_id && len(rt.remote_session) > 0 {
			Out_Restart :: struct {
				type:       string `json:"type"`,
				to:         string `json:"to"`,
				to_session: string `json:"to_session"`,
				kind:       string `json:"kind"`,
				payload:    string `json:"payload"`,
			}
			_ = ws_send_json(s, gen, Out_Restart{
				type       = "signal",
				to         = rt.peer_id,
				to_session = rt.remote_session,
				kind       = "ice",
				payload    = `{"restart":true}`,
			})
		}
	}
	for &act in actions {
		if act.nack_len > 0 {
			_ = rtcSendMessage(act.tr, raw_data(act.nack_buf[:act.nack_len]), c.int(act.nack_len))
		}
		if act.send_pli {
			_ = rtcRequestKeyframe(act.tr)
		}
	}
}

session_mark_peer_needs_keyframe :: proc(s: ^Session, peer_id: string) {
	if s == nil || len(peer_id) == 0 { return }
	tr := c.int(0)
	now := time.tick_now()
	sync.mutex_lock(&s.mu)
	clear_peer_video_queue_locked(s, peer_id)
	if p, ok := &s.peers[peer_id]; ok {
		p.waiting_for_keyframe = true
		if should_send_pli_locked(p, now, 250 * time.Millisecond) {
			tr = p.video_tr
		}
	}
	sync.mutex_unlock(&s.mu)
	if tr > 0 {
		_ = rtcRequestKeyframe(tr)
	}
}

session_send_audio_packet :: proc(s: ^Session, opus_bytes: []u8, micros: u64) -> int {
	if s == nil || len(opus_bytes) == 0 || len(opus_bytes) > 1500 { return 0 }

	Audio_Tx :: struct {
		tr:  c.int,
		seq: u16,
		pt:  u8,
	}
	targets := make([dynamic]Audio_Tx, context.temp_allocator)

	sync.mutex_lock(&s.mu)
	if s.in_room {
		for peer_id, _ in s.viewers {
			if p, ok := &s.peers[peer_id]; ok && p.audio_tr > 0 && p.audio_open {
				if p.tx_audio_pt == 0 {
					resolve_peer_audio_pt_locked(p)
				}
				pt := p.tx_audio_pt != 0 ? p.tx_audio_pt : u8(111)
				append(&targets, Audio_Tx{tr = p.audio_tr, seq = p.audio_tx_seq, pt = pt})
				p.audio_tx_seq += 1
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if len(targets) == 0 { return 0 }

	rtp_ts := u32((micros * 48) / 1000)
	ssrc := u32(2)
	pkt: [12 + 1500]u8
	pkt[0] = 0x80
	pkt[4] = u8(rtp_ts >> 24)
	pkt[5] = u8(rtp_ts >> 16)
	pkt[6] = u8(rtp_ts >> 8)
	pkt[7] = u8(rtp_ts)
	pkt[8] = u8(ssrc >> 24)
	pkt[9] = u8(ssrc >> 16)
	pkt[10] = u8(ssrc >> 8)
	pkt[11] = u8(ssrc)
	copy(pkt[12:], opus_bytes)
	total_len := c.int(12 + len(opus_bytes))

	sent := 0
	for item in targets {
		pkt[1] = item.pt & 0x7F
		pkt[2] = u8(item.seq >> 8)
		pkt[3] = u8(item.seq)
		if rtcSendMessage(item.tr, &pkt[0], total_len) >= 0 {
			sent += 1
		}
	}
	return sent
}

session_take_keyframe_request :: proc(s: ^Session) -> bool {
	if s == nil { return false }
	sync.mutex_lock(&s.mu)
	req := s.keyframe_requested
	s.keyframe_requested = false
	sync.mutex_unlock(&s.mu)
	return req
}

session_set_playback_delay_ms :: proc(s: ^Session, delay_ms: u32) {
	if s == nil { return }
	sync.mutex_lock(&s.mu)
	s.playback_delay_ms = clamp(delay_ms, 0, 1000)
	sync.mutex_unlock(&s.mu)
}

session_get_playback_delay_ms :: proc(s: ^Session) -> u32 {
	if s == nil { return 0 }
	sync.mutex_lock(&s.mu)
	d := s.playback_delay_ms
	sync.mutex_unlock(&s.mu)
	return d
}

session_pop_video_frame :: proc(s: ^Session, allocator := context.allocator) -> (frame: Encoded_Video_Frame, ok: bool) {
	if s == nil { return {}, false }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	if len(s.video_queue) == 0 { return {}, false }
	if s.playback_delay_ms > 0 {
		delay := time.Duration(s.playback_delay_ms) * time.Millisecond
		if time.tick_diff(s.video_queue[0].received_at, time.tick_now()) < delay {
			return {}, false
		}
	}
	f := s.video_queue[0]
	ordered_remove(&s.video_queue, 0)
	if allocator == s.allocator {
		return f, true
	}
	out := Encoded_Video_Frame{
		peer_id     = strings.clone(f.peer_id, allocator),
		codec       = strings.clone(f.codec, allocator),
		data        = make([]u8, len(f.data), allocator),
		rtp_ts      = f.rtp_ts,
		received_at = f.received_at,
	}
	copy(out.data, f.data)
	destroy_encoded_video_frame(&f, s.allocator)
	return out, true
}

session_pop_audio_packet :: proc(s: ^Session, allocator := context.allocator) -> (pkt: Encoded_Audio_Packet, ok: bool) {
	if s == nil { return {}, false }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	if len(s.audio_queue) == 0 { return {}, false }
	if s.playback_delay_ms > 0 {
		delay := time.Duration(s.playback_delay_ms) * time.Millisecond
		if time.tick_diff(s.audio_queue[0].received_at, time.tick_now()) < delay {
			return {}, false
		}
	}
	p := s.audio_queue[0]
	ordered_remove(&s.audio_queue, 0)
	if allocator == s.allocator {
		return p, true
	}
	out := Encoded_Audio_Packet{
		peer_id     = strings.clone(p.peer_id, allocator),
		data        = make([]u8, len(p.data), allocator),
		rtp_ts      = p.rtp_ts,
		received_at = p.received_at,
	}
	copy(out.data, p.data)
	destroy_encoded_audio_packet(&p, s.allocator)
	return out, true
}

session_request_keyframe :: proc(s: ^Session, peer_id: string) {
	if s == nil { return }
	tr := c.int(0)
	sync.mutex_lock(&s.mu)
	if p, ok := s.peers[peer_id]; ok && p.video_tr > 0 {
		tr = p.video_tr
	}
	sync.mutex_unlock(&s.mu)
	if tr > 0 {
		_ = rtcRequestKeyframe(tr)
	}
}

session_set_username :: proc(s: ^Session, username: string) {
	if s == nil { return }
	gen := u64(0)
	in_room := false
	sync.mutex_lock(&s.mu)
	delete(s.username, s.allocator)
	s.username = clean_username(username, s.allocator)
	clean := strings.clone(s.username, context.temp_allocator)
	gen = s.generation
	in_room = s.in_room
	sync.mutex_unlock(&s.mu)

	if in_room {
		Name_Msg :: struct {
			type: string `json:"type"`,
			name: string `json:"name"`,
		}
		_ = ws_send_json(s, gen, Name_Msg{"name", clean})
	}
}

session_set_signaling_url :: proc(s: ^Session, server_url: string) {
	if s == nil { return }
	trimmed := strings.trim_space(server_url)
	if len(trimmed) == 0 { return }
	sync.mutex_lock(&s.mu)
	delete(s.signaling_url, s.allocator)
	s.signaling_url = strings.clone(trimmed, s.allocator)
	sync.mutex_unlock(&s.mu)
}

session_set_sharing :: proc(s: ^Session, sharing: bool, width, height: u32, codec: string, bitrate_kbps: u32) {
	if s == nil { return }
	norm_codec := "h264"
	if codec == "hevc" { norm_codec = "hevc" }
	clamped_kbps := clamp(bitrate_kbps, 100, 50_000)

	dcs := make([dynamic]c.int, context.temp_allocator)

	sync.mutex_lock(&s.mu)
	gen := s.generation
	in_room := s.in_room

	s.sharing = sharing
	s.share_w = sharing ? width : 0
	s.share_h = sharing ? height : 0
	delete(s.share_codec, s.allocator)
	s.share_codec = strings.clone(norm_codec, s.allocator)

	destroy_stream_info(&s.own_stream_info, s.allocator)
	if sharing {
		s.own_stream_info = Stream_Info{
			codec        = strings.clone(norm_codec, s.allocator),
			bitrate_kbps = clamped_kbps,
		}
		s.has_own_stream_info = true
		s.keyframe_requested = true
	} else {
		s.has_own_stream_info = false
		delete(s.own_preview_jpeg, s.allocator)
		s.own_preview_jpeg = nil
		for k in s.viewers { delete(k, s.allocator) }
		clear(&s.viewers)
	}

	for _, p in s.peers {
		if p.dc_open && p.dc > 0 {
			append(&dcs, p.dc)
		}
	}
	sync.mutex_unlock(&s.mu)

	if len(dcs) > 0 {
		info := Stream_Info{
			codec        = sharing ? norm_codec : "",
			bitrate_kbps = clamped_kbps,
		}
		if si_pkt, ok := encode_stream_info(info, context.temp_allocator); ok {
			for dc in dcs {
				_ = rtcSendMessage(dc, raw_data(si_pkt), c.int(len(si_pkt)))
			}
		}
	}

	if in_room {
		Share_Msg :: struct {
			type:    string `json:"type"`,
			sharing: bool   `json:"sharing"`,
			width:   u32    `json:"width"`,
			height:  u32    `json:"height"`,
			codec:   string `json:"codec"`,
		}
		_ = ws_send_json(s, gen, Share_Msg{
			type    = "share",
			sharing = sharing,
			width   = sharing ? width : 0,
			height  = sharing ? height : 0,
			codec   = sharing ? norm_codec : "",
		})
	}
}

session_set_avatar :: proc(s: ^Session, bytes: []u8) {
	if s == nil { return }
	dcs := make([dynamic]c.int, context.temp_allocator)
	hash_hex := ""

	sync.mutex_lock(&s.mu)
	delete(s.own_avatar_hash, s.allocator)
	delete(s.own_avatar_bytes, s.allocator)
	if len(bytes) > 0 && len(bytes) <= MAX_AVATAR_BYTES {
		s.own_avatar_bytes = make([]u8, len(bytes), s.allocator)
		copy(s.own_avatar_bytes, bytes)
		s.own_avatar_hash = sha256_hex(bytes, s.allocator)
	} else {
		s.own_avatar_bytes = nil
		s.own_avatar_hash = strings.clone("", s.allocator)
	}
	hash_hex = strings.clone(s.own_avatar_hash, context.temp_allocator)
	if s.in_room {
		for _, p in s.peers {
			if p.dc_open && p.dc > 0 {
				append(&dcs, p.dc)
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	if len(dcs) > 0 {
		if pkt, ok := encode_avatar_hash(hash_hex, context.temp_allocator); ok {
			for dc in dcs {
				_ = rtcSendMessage(dc, raw_data(pkt), c.int(len(pkt)))
			}
		}
	}
}

session_copy_peer_avatar :: proc(s: ^Session, peer_id: string, allocator := context.allocator) -> (bytes: []u8, epoch: u64, ok: bool) {
	if s == nil || len(peer_id) == 0 { return nil, 0, false }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	ep, has_ep := s.peer_avatar_epochs[peer_id]
	if !has_ep { return nil, 0, false }
	epoch = ep
	if raw, has_b := s.peer_avatar_bytes[peer_id]; has_b && len(raw) > 0 {
		bytes = make([]u8, len(raw), allocator)
		copy(bytes, raw)
	}
	return bytes, epoch, true
}

session_copy_peer_preview :: proc(s: ^Session, peer_id: string, allocator := context.allocator) -> (bytes: []u8, epoch: u64, ok: bool) {
	if s == nil || len(peer_id) == 0 { return nil, 0, false }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	ep, has_ep := s.peer_preview_epochs[peer_id]
	if !has_ep { return nil, 0, false }
	epoch = ep
	if raw, has_b := s.peer_preview_bytes[peer_id]; has_b && len(raw) > 0 {
		bytes = make([]u8, len(raw), allocator)
		copy(bytes, raw)
	}
	return bytes, epoch, true
}

session_broadcast_preview :: proc(s: ^Session, jpeg: []u8) {
	if s == nil || len(jpeg) == 0 { return }
	pkt, ok := encode_preview(jpeg, context.temp_allocator)
	if !ok { return }

	dcs := make([dynamic]c.int, context.temp_allocator)
	sync.mutex_lock(&s.mu)
	delete(s.own_preview_jpeg, s.allocator)
	s.own_preview_jpeg = make([]u8, len(jpeg), s.allocator)
	copy(s.own_preview_jpeg, jpeg)
	if s.in_room && s.sharing {
		for peer_id, p in s.peers {
			if p.dc_open && p.dc > 0 && !(peer_id in s.viewers) {
				append(&dcs, p.dc)
			}
		}
	}
	sync.mutex_unlock(&s.mu)

	for dc in dcs {
		_ = rtcSendMessage(dc, raw_data(pkt), c.int(len(pkt)))
	}
}

destroy_diagnostics_request :: proc(req: ^Diagnostics_Request, allocator := context.allocator) {
	delete(req.upload_url, allocator)
	delete(req.upload_token, allocator)
	req^ = {}
}

session_pop_diagnostics_request :: proc(s: ^Session, allocator := context.allocator) -> (req: Diagnostics_Request, ok: bool) {
	if s == nil { return {}, false }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	if len(s.diag_requests) == 0 { return {}, false }
	r := s.diag_requests[0]
	ordered_remove(&s.diag_requests, 0)
	if allocator == s.allocator {
		return r, true
	}
	out := Diagnostics_Request{
		count        = r.count,
		upload_url   = strings.clone(r.upload_url, allocator),
		upload_token = strings.clone(r.upload_token, allocator),
	}
	destroy_diagnostics_request(&r, s.allocator)
	return out, true
}

@(private)
create_peer_conn :: proc(s: ^Session, gen: u64, peer_id, remote_session: string, retry_count := 0) {
	if len(peer_id) == 0 { return }
	pid_copy := strings.clone(peer_id, context.temp_allocator)
	rsess_copy := strings.clone(remote_session, context.temp_allocator)

	// Ensure no previous PeerConnection for this peer remains.
	old_pc := c.int(0)
	old_cb: ^Peer_Rtc_Callbacks
	sync.mutex_lock(&s.mu)
	if existing, ok := s.peers[pid_copy]; ok {
		old_pc = existing.pc
		old_cb = existing.cb_ctx
		destroy_peer_conn_fields(&existing, s.allocator)
		k_old, _ := delete_key(&s.peers, pid_copy)
		delete(k_old, s.allocator)
	}
	sync.mutex_unlock(&s.mu)
	if old_pc > 0 {
		_ = rtcClosePeerConnection(old_pc)
		_ = rtcDeletePeerConnection(old_pc)
	}
	if old_cb != nil {
		delete(old_cb.peer_id, s.allocator)
		free(old_cb, s.allocator)
	}

	ice_servers := [?]cstring{STUN_CLOUDFLARE, STUN_GOOGLE}
	cfg := Rtc_Configuration{
		iceServers            = raw_data(ice_servers[:]),
		iceServersCount       = c.int(len(ice_servers)),
		disableAutoNegotiation = true,
	}
	pc := rtcCreatePeerConnection(&cfg)
	if pc <= 0 { return }

	sync.mutex_lock(&s.mu)
	alloc := s.allocator
	is_offerer := s.local_id < pid_copy
	cb := new(Peer_Rtc_Callbacks, alloc)
	cb.session = s
	cb.peer_id = strings.clone(pid_copy, alloc)
	cb.generation = gen

	tok_bytes: [8]u8
	crypto.rand_bytes(tok_bytes[:])
	hex_digits := "0123456789abcdef"
	tok_buf := make([]u8, 16, alloc)
	for b, ti in tok_bytes {
		tok_buf[ti * 2 + 0] = hex_digits[b >> 4]
		tok_buf[ti * 2 + 1] = hex_digits[b & 0x0f]
	}
	token := string(tok_buf)

	p := Peer_Conn{
		peer_id              = strings.clone(pid_copy, alloc),
		remote_session       = strings.clone(rsess_copy, alloc),
		attempt_token        = token,
		pc                   = pc,
		cb_ctx               = cb,
		created_at           = time.tick_now(),
		retry_count          = retry_count,
		pending_local_cands  = make([dynamic]string, alloc),
		pending_remote_cands = make([dynamic]string, alloc),
		waiting_for_keyframe = true,
		send_ssrc            = 1,
		tx_h265_pt           = 0,
		tx_h264_pt           = 0,
		tx_audio_pt          = 111,
	}
	video_rtp_receiver_init(&p.rtp_rx, 1, alloc)
	sync.mutex_unlock(&s.mu)

	rtcSetUserPointer(pc, cb)
	_ = rtcSetLocalDescriptionCallback(pc, on_pc_description)
	_ = rtcSetLocalCandidateCallback(pc, on_pc_candidate)
	_ = rtcSetGatheringStateChangeCallback(pc, on_pc_gathering_state)
	_ = rtcSetStateChangeCallback(pc, on_pc_state)
	_ = rtcSetDataChannelCallback(pc, on_pc_datachannel)
	_ = rtcSetTrackCallback(pc, on_pc_track)

	if is_offerer {
		p.video_tr = rtcAddTrack(pc, VIDEO_TRACK_SDP)
		configure_video_track(p.video_tr, cb)
		a_init := Rtc_Track_Init{direction = .SendRecv, codec = .Opus, payloadType = 111, ssrc = 2, mid = "audio"}
		p.audio_tr = rtcAddTrackEx(pc, &a_init)
		configure_audio_track(p.audio_tr, cb)
		p.dc = rtcCreateDataChannel(pc, CONTROL_CHANNEL_LABEL)
		if p.dc > 0 {
			rtcSetUserPointer(p.dc, cb)
			_ = rtcSetOpenCallback(p.dc, on_dc_open)
			_ = rtcSetMessageCallback(p.dc, on_dc_message)
		}
	}

	sync.mutex_lock(&s.mu)
	if s.generation != gen {
		sync.mutex_unlock(&s.mu)
		_ = rtcClosePeerConnection(pc)
		_ = rtcDeletePeerConnection(pc)
		destroy_peer_conn_fields(&p, alloc)
		delete(cb.peer_id, alloc)
		free(cb, alloc)
		return
	}
	s.peers[strings.clone(pid_copy, alloc)] = p
	sync.mutex_unlock(&s.mu)

	if is_offerer {
		_ = rtcSetLocalDescription(pc, "offer")
	}
}

@(private)
reconcile_roster :: proc(s: ^Session, gen: u64, members: []Remote_Member_Wire) {
	alloc := s.allocator
	new_peers := make([dynamic]Remote_Member_Wire, context.temp_allocator)
	stale_pcs := make([dynamic]Peer_Conn, context.temp_allocator)

	sync.mutex_lock(&s.mu)
	if s.generation != gen {
		sync.mutex_unlock(&s.mu)
		return
	}

	// Replace stored member roster.
	for m in s.members {
		delete(m.id, alloc)
		delete(m.session, alloc)
		delete(m.name, alloc)
		delete(m.codec, alloc)
		delete(m.version, alloc)
	}
	clear(&s.members)
	for m in members {
		append(&s.members, Remote_Member_Wire{
			id      = strings.clone(m.id, alloc),
			session = strings.clone(m.session, alloc),
			name    = strings.clone(m.name, alloc),
			sharing = m.sharing,
			width   = m.width,
			height  = m.height,
			codec   = strings.clone(m.codec, alloc),
			version = strings.clone(m.version, alloc),
		})
	}

	// Keep connected P2P peers alive across signaling reconnects / brief roster blips.
	now := time.tick_now()
	viewers_changed := false
	for peer_id, &p in s.peers {
		found_idx := -1
		for m, mi in members {
			if m.id == peer_id && m.id != s.local_id {
				found_idx = mi
				break
			}
		}
		keep := false
		if found_idx >= 0 {
			m := members[found_idx]
			p.absent_since = {}
			if m.session == p.remote_session {
				keep = true
			} else if p.connected {
				delete(p.remote_session, alloc)
				p.remote_session = strings.clone(m.session, alloc)
				keep = true
			}
			if keep && !m.sharing {
				if peer_id in s.watching {
					kw, _ := delete_key(&s.watching, peer_id)
					delete(kw, alloc)
				}
				clear_peer_video_queue_locked(s, peer_id)
				video_rtp_receiver_reset(&p.rtp_rx)
				p.waiting_for_keyframe = true
			}
		} else if p.connected {
			if p.absent_since._nsec == 0 {
				p.absent_since = now
			}
			if time.tick_diff(p.absent_since, now) < PC_ROSTER_GRACE {
				keep = true
			}
		}
		if !keep {
			append(&stale_pcs, p)
			k_p, _ := delete_key(&s.peers, peer_id)
			delete(k_p, alloc)
			if peer_id in s.viewers {
				kv, _ := delete_key(&s.viewers, peer_id)
				delete(kv, alloc)
				viewers_changed = true
			}
			remove_peer_cached_state_locked(s, peer_id)
		}
	}

	// Identify missing peers to create outside the lock.
	for m in members {
		if m.id == s.local_id { continue }
		if !(m.id in s.peers) {
			append(&new_peers, m)
		}
	}
	sync.mutex_unlock(&s.mu)

	for &sp in stale_pcs {
		if sp.pc > 0 {
			_ = rtcClosePeerConnection(sp.pc)
			_ = rtcDeletePeerConnection(sp.pc)
		}
		if sp.cb_ctx != nil {
			delete(sp.cb_ctx.peer_id, alloc)
			free(sp.cb_ctx, alloc)
		}
		destroy_peer_conn_fields(&sp, alloc)
	}
	for m in new_peers {
		create_peer_conn(s, gen, m.id, m.session)
	}
	if viewers_changed {
		broadcast_viewer_list(s)
	}
	session_wake(s)
}

@(private)
handle_signaling_text :: proc(s: ^Session, gen: u64, raw: string) {
	parsed, perr := json.parse(transmute([]u8)raw, .JSON, false, context.temp_allocator)
	if perr != nil { return }
	obj, is_obj := parsed.(json.Object)
	if !is_obj { return }
	msg_type, has_type := obj["type"].(json.String)
	if !has_type { return }

	switch msg_type {
	case "welcome":
		w: Welcome_Msg
		if json.unmarshal(transmute([]u8)raw, &w, .JSON, context.temp_allocator) != nil { return }
		if w.protocol != 1 || w.id != s.local_id { return }

		sync.mutex_lock(&s.mu)
		if s.generation != gen {
			sync.mutex_unlock(&s.mu)
			return
		}
		// Keep healthy P2P connections alive across signaling WS reconnects; reconcile_roster updates remote_session.
		delete(s.own_session, s.allocator)
		s.own_session = strings.clone(w.session, s.allocator)
		s.in_room = true
		s.busy = false
		set_status_locked(s, "Room connected • Cloudflare signaling")
		uname := strings.clone(s.username, context.temp_allocator)
		sharing := s.sharing
		sw := s.share_w
		sh := s.share_h
		sc := strings.clone(s.share_codec, context.temp_allocator)
		sync.mutex_unlock(&s.mu)

		session_wake(s)
		Name_Msg :: struct {
			type: string `json:"type"`,
			name: string `json:"name"`,
		}
		_ = ws_send_json(s, gen, Name_Msg{"name", uname})
		reconcile_roster(s, gen, w.members)
		if sharing {
			Share_Msg :: struct {
				type:    string `json:"type"`,
				sharing: bool   `json:"sharing"`,
				width:   u32    `json:"width"`,
				height:  u32    `json:"height"`,
				codec:   string `json:"codec"`,
			}
			_ = ws_send_json(s, gen, Share_Msg{"share", true, sw, sh, sc})
		}

	case "members":
		m: Members_Msg
		if json.unmarshal(transmute([]u8)raw, &m, .JSON, context.temp_allocator) != nil { return }
		reconcile_roster(s, gen, m.members)

	case "signal":
		sig: Signal_Envelope
		if json.unmarshal(transmute([]u8)raw, &sig, .JSON, context.temp_allocator) != nil { return }

		pc := c.int(0)
		expected_attempt: string
		is_offerer := false
		sync.mutex_lock(&s.mu)
		if s.generation == gen && sig.to_session == s.own_session {
			if p, ok := &s.peers[sig.from]; ok && p.remote_session == sig.from_session {
				pc = p.pc
				expected_attempt = strings.clone(p.attempt_token, context.temp_allocator)
				is_offerer = s.local_id < sig.from
			}
		}
		sync.mutex_unlock(&s.mu)
		if pc <= 0 { return }

		switch sig.kind {
		case "offer":
			if is_offerer { return }
			sp: Signal_Sdp_Payload
			if json.unmarshal(transmute([]u8)sig.payload, &sp, .JSON, context.temp_allocator) != nil { return }
			need_rebuild := false
			ignore_dup := false
			prev_retry := 0
			sync.mutex_lock(&s.mu)
			if p, ok := &s.peers[sig.from]; ok && p.pc == pc {
				if p.connected && p.negotiated && len(sp.p2pshare_attempt) > 0 && p.attempt_token == sp.p2pshare_attempt {
					ignore_dup = true
				} else if p.negotiated || p.local_sdp_sent || p.remote_desc_set {
					need_rebuild = true
					prev_retry = p.retry_count
				}
			}
			sync.mutex_unlock(&s.mu)
			if ignore_dup { return }
			if need_rebuild {
				create_peer_conn(s, gen, sig.from, sig.from_session, prev_retry)
				sync.mutex_lock(&s.mu)
				if p, ok := &s.peers[sig.from]; ok && p.remote_session == sig.from_session {
					pc = p.pc
				} else {
					pc = 0
				}
				sync.mutex_unlock(&s.mu)
				if pc <= 0 { return }
			}
			sync.mutex_lock(&s.mu)
			if p, ok := &s.peers[sig.from]; ok && p.pc == pc {
				delete(p.attempt_token, s.allocator)
				p.attempt_token = strings.clone(sp.p2pshare_attempt, s.allocator)
				p.negotiated = true
				p.pts_resolved = false
			}
			sync.mutex_unlock(&s.mu)

			sdp_c := strings.clone_to_cstring(sp.sdp, context.temp_allocator)
			if rtcSetRemoteDescription(pc, sdp_c, "offer") == RTC_ERR_SUCCESS {
				queued_remote := make([dynamic]string, context.temp_allocator)
				sync.mutex_lock(&s.mu)
				if p, ok := &s.peers[sig.from]; ok && p.pc == pc {
					p.remote_desc_set = true
					for rc in p.pending_remote_cands {
						append(&queued_remote, strings.clone(rc, context.temp_allocator))
						delete(rc, s.allocator)
					}
					clear(&p.pending_remote_cands)
				}
				sync.mutex_unlock(&s.mu)
				for rc in queued_remote {
					cand_c := strings.clone_to_cstring(rc, context.temp_allocator)
					_ = rtcAddRemoteCandidate(pc, cand_c, "")
				}
				_ = rtcSetLocalDescription(pc, "answer")
			}

		case "answer":
			if !is_offerer { return }
			sp: Signal_Sdp_Payload
			if json.unmarshal(transmute([]u8)sig.payload, &sp, .JSON, context.temp_allocator) != nil { return }
			if len(expected_attempt) > 0 && sp.p2pshare_attempt != expected_attempt { return }

			sdp_c := strings.clone_to_cstring(sp.sdp, context.temp_allocator)
			if rtcSetRemoteDescription(pc, sdp_c, "answer") == RTC_ERR_SUCCESS {
				queued_remote := make([dynamic]string, context.temp_allocator)
				queued_local := make([dynamic]string, context.temp_allocator)
				to_sess := ""
				tok := ""
				sync.mutex_lock(&s.mu)
				if p, ok := &s.peers[sig.from]; ok && p.pc == pc {
					p.negotiated = true
					p.remote_desc_set = true
					p.pts_resolved = false
					to_sess = strings.clone(p.remote_session, context.temp_allocator)
					tok = strings.clone(p.attempt_token, context.temp_allocator)
					for rc in p.pending_remote_cands {
						append(&queued_remote, strings.clone(rc, context.temp_allocator))
						delete(rc, s.allocator)
					}
					clear(&p.pending_remote_cands)
					for lc in p.pending_local_cands {
						append(&queued_local, strings.clone(lc, context.temp_allocator))
						delete(lc, s.allocator)
					}
					clear(&p.pending_local_cands)
				}
				sync.mutex_unlock(&s.mu)
				for rc in queued_remote {
					cand_c := strings.clone_to_cstring(rc, context.temp_allocator)
					_ = rtcAddRemoteCandidate(pc, cand_c, "")
				}
				if len(queued_local) > 0 {
					send_local_ice_batch(s, gen, sig.from, to_sess, tok, queued_local[:])
				}
			}

		case "ice":
			ip: Signal_Ice_Payload
			if json.unmarshal(transmute([]u8)sig.payload, &ip, .JSON, context.temp_allocator) != nil { return }
			if ip.restart && is_offerer {
				can_restart := false
				prev_retry := 0
				sync.mutex_lock(&s.mu)
				if p, ok := &s.peers[sig.from]; ok && p.pc == pc {
					if time.tick_diff(p.created_at, time.tick_now()) >= 5 * time.Second {
						can_restart = true
						prev_retry = p.retry_count
					}
				}
				sync.mutex_unlock(&s.mu)
				if can_restart {
					create_peer_conn(s, gen, sig.from, sig.from_session, prev_retry + 1)
				}
				return
			}
			remote_ready := false
			sync.mutex_lock(&s.mu)
			if p, ok := &s.peers[sig.from]; ok && p.pc == pc {
				remote_ready = p.remote_desc_set
				if !remote_ready {
					for cand in ip.candidates {
						if len(cand) > 0 && len(p.pending_remote_cands) < 64 {
							append(&p.pending_remote_cands, strings.clone(cand, s.allocator))
						}
					}
				}
			}
			sync.mutex_unlock(&s.mu)
			if !remote_ready { return }
			for cand in ip.candidates {
				if len(cand) == 0 { continue }
				cand_c := strings.clone_to_cstring(cand, context.temp_allocator)
				_ = rtcAddRemoteCandidate(pc, cand_c, "")
			}
		}

	case "request_diagnostics":
		Diag_Wire :: struct {
			count:        int    `json:"count"`,
			upload_url:   string `json:"upload_url"`,
			upload_token: string `json:"upload_token"`,
		}
		dw: Diag_Wire
		if json.unmarshal(transmute([]u8)raw, &dw, .JSON, context.temp_allocator) != nil { return }
		if dw.count < 1 || dw.count > 10 || len(dw.upload_token) < 16 || len(dw.upload_token) > 128 { return }
		sync.mutex_lock(&s.mu)
		if s.generation == gen {
			append(&s.diag_requests, Diagnostics_Request{
				count        = dw.count,
				upload_url   = strings.clone(dw.upload_url, s.allocator),
				upload_token = strings.clone(dw.upload_token, s.allocator),
			})
		}
		sync.mutex_unlock(&s.mu)

	case "error":
		if msg, ok := obj["error"].(json.String); ok && msg != "peer_session_changed" {
			sync.mutex_lock(&s.mu)
			if s.generation == gen {
				set_status_locked(s, fmt.tprintf("Signaling: %s", msg))
			}
			sync.mutex_unlock(&s.mu)
		}
	}
}

@(private)
signaling_thread_proc :: proc(s: ^Session) {
	defer free_all(context.temp_allocator)

	_ = rtc_ensure_loaded()

	sync.mutex_lock(&s.mu)
	gen := s.generation
	has_inv := s.has_invite
	inv := has_inv ? clone_invite(s.invite, s.allocator) : Cloudflare_Invite{}
	sync.mutex_unlock(&s.mu)
	if !has_inv { return }
	defer destroy_invite(&inv, s.allocator)

	sleep_interruptible :: proc(s: ^Session, gen: u64, total_ms: int) -> bool {
		elapsed := 0
		for elapsed < total_ms {
			step := min(25, total_ms - elapsed)
			time.sleep(time.Duration(step) * time.Millisecond)
			elapsed += step
			sync.mutex_lock(&s.mu)
			keep := s.running && s.generation == gen && s.has_invite
			sync.mutex_unlock(&s.mu)
			if !keep { return false }
		}
		return true
	}

	inv_parsed, inv_pok := parse_url(inv.server, context.temp_allocator)
	ws_proxy: Ws_Connect_Proxy
	use_ws_proxy := false
	if inv_pok && inv_parsed.scheme == "wss" {
		use_ws_proxy = ws_connect_proxy_start(&ws_proxy, inv_parsed.host, inv_parsed.port, proc(ud: rawptr, ev, detail: string) {
			if ud != nil {
				session_log((^Session)(ud), ev, detail)
			}
		}, s, s.allocator)
	}
	defer if use_ws_proxy { ws_connect_proxy_stop(&ws_proxy) }

	backoff_ms := 500
	for {
		defer free_all(context.temp_allocator)

		sync.mutex_lock(&s.mu)
		active := s.running && s.generation == gen && s.has_invite
		app_ver := strings.clone(s.app_version, context.temp_allocator)
		sync.mutex_unlock(&s.mu)
		if !active { break }

		sess_bytes: [16]u8
		crypto.rand_bytes(sess_bytes[:])
		now_secs := time.to_unix_seconds(time.now())

		ws_url, bok := build_signaling_ws_url(inv, &s.priv_key, s.local_id, sess_bytes, now_secs, context.temp_allocator, app_ver)
		if !bok { break }

		c_ws := new(Rtc_Ws_Client, s.allocator)
		c_ws.allocator = s.allocator
		c_ws.messages = make([dynamic]string, s.allocator)

		ws_cfg := Rtc_Ws_Configuration{
			tcpConnectionTimeoutMs = 8000,
			connectionTimeoutMs    = 8000,
			pingIntervalMs         = -1,
			maxMessageSize         = 65536,
		}
		proxy_c: cstring
		if use_ws_proxy {
			proxy_c = strings.clone_to_cstring(fmt.tprintf("%s://127.0.0.1:%d", "http", ws_proxy.port), context.temp_allocator)
			ws_cfg.proxyServer = proxy_c
		}
		url_c := strings.clone_to_cstring(ws_url, context.temp_allocator)
		ws := rtcCreateWebSocketEx(url_c, &ws_cfg)
		if ws <= 0 {
			session_log(s, "signaling_ws_create_failed", fmt.tprintf("transport=rtc_ws ws=%d backoff_ms=%d", ws, backoff_ms))
			delete(c_ws.messages)
			free(c_ws, s.allocator)
			if !sleep_interruptible(s, gen, backoff_ms) { break }
			backoff_ms = min(backoff_ms * 2, 8000)
			continue
		}
		c_ws.ws = ws
		rtcSetUserPointer(ws, c_ws)
		_ = rtcSetOpenCallback(ws, on_rtc_ws_open)
		_ = rtcSetClosedCallback(ws, on_rtc_ws_closed)
		_ = rtcSetErrorCallback(ws, on_rtc_ws_error)
		_ = rtcSetMessageCallback(ws, on_rtc_ws_message)
		if rtcIsOpen(ws) {
			sync.mutex_lock(&c_ws.mu)
			c_ws.opened = true
			sync.mutex_unlock(&c_ws.mu)
		}
		if rtcIsClosed(ws) {
			sync.mutex_lock(&c_ws.mu)
			c_ws.closed = true
			sync.mutex_unlock(&c_ws.mu)
		}

		sync.mutex_lock(&s.mu)
		still_gen := s.running && s.generation == gen && s.has_invite
		sync.mutex_unlock(&s.mu)
		if !still_gen {
			_ = rtcClose(ws)
			_ = rtcDeleteWebSocket(ws)
			for m in c_ws.messages { delete(m, s.allocator) }
			delete(c_ws.messages)
			delete(c_ws.error_text, s.allocator)
			free(c_ws, s.allocator)
			break
		}

		sync.mutex_lock(&s.ws_mu)
		s.ws_gen = gen
		s.rtc_ws = c_ws
		sync.mutex_unlock(&s.ws_mu)

		// Wait for async TLS + WebSocket upgrade to open or fail.
		connect_start := time.tick_now()
		opened := false
		closed := false
		timed_out := false
		for {
			sync.mutex_lock(&c_ws.mu)
			if !c_ws.opened && !c_ws.closed {
				_ = sync.cond_wait_with_timeout(&c_ws.cond, &c_ws.mu, 50 * time.Millisecond)
			}
			opened = c_ws.opened
			closed = c_ws.closed
			sync.mutex_unlock(&c_ws.mu)
			if opened || closed { break }
			if time.tick_diff(connect_start, time.tick_now()) >= 9 * time.Second {
				timed_out = true
				rtc_ws_close(c_ws)
				break
			}
			sync.mutex_lock(&s.mu)
			keep := s.running && s.generation == gen && s.has_invite
			sync.mutex_unlock(&s.mu)
			if !keep {
				rtc_ws_close(c_ws)
				break
			}
		}

		if !opened {
			sync.mutex_lock(&s.ws_mu)
			if s.rtc_ws == c_ws { s.rtc_ws = nil }
			sync.mutex_unlock(&s.ws_mu)
			_ = rtcClose(ws)
			_ = rtcDeleteWebSocket(ws)
			err_copy := strings.clone(c_ws.error_text, context.temp_allocator)
			session_log(s, "signaling_connect_failed", fmt.tprintf(
				"transport=rtc_ws timed_out=%v closed=%v err=%s backoff_ms=%d",
				timed_out, closed, err_copy, backoff_ms,
			))
			for m in c_ws.messages { delete(m, s.allocator) }
			delete(c_ws.messages)
			delete(c_ws.error_text, s.allocator)
			free(c_ws, s.allocator)

			rejected := strings.contains(err_copy, "401") || strings.contains(err_copy, "403") ||
				strings.contains(err_copy, "404") || strings.contains(err_copy, "410")
			if rejected {
				sync.mutex_lock(&s.mu)
				if s.generation == gen {
					s.busy = false
					set_status_locked(s, fmt.tprintf("Signaling rejected (%s)", err_copy))
				}
				sync.mutex_unlock(&s.mu)
				session_wake(s)
				break
			}
			if !sleep_interruptible(s, gen, backoff_ms) { break }
			backoff_ms = min(backoff_ms * 2, 8000)
			continue
		}

		backoff_ms = 500
		last_rx := time.tick_now()
		last_ping := last_rx
		hb_timeout := false
		ping_failed := false
		batch := make([dynamic]string, s.allocator)

		for {
			defer free_all(context.temp_allocator)
			clear(&batch)

			sync.mutex_lock(&c_ws.mu)
			if len(c_ws.messages) == 0 && !c_ws.closed {
				_ = sync.cond_wait_with_timeout(&c_ws.cond, &c_ws.mu, 100 * time.Millisecond)
			}
			for m in c_ws.messages {
				append(&batch, m)
			}
			clear(&c_ws.messages)
			closed := c_ws.closed
			sync.mutex_unlock(&c_ws.mu)

			now := time.tick_now()
			for text in batch {
				last_rx = now
				if text != "pong" {
					handle_signaling_text(s, gen, text)
				}
				delete(text, s.allocator)
			}
			if closed { break }

			if time.tick_diff(last_rx, now) > 25 * time.Second {
				hb_timeout = true
				rtc_ws_close(c_ws)
				break
			}
			if time.tick_diff(last_ping, now) >= 10 * time.Second {
				last_ping = now
				if !rtc_ws_send_text(c_ws, "ping") {
					ping_failed = true
					rtc_ws_close(c_ws)
					break
				}
			}
		}
		delete(batch)

		sync.mutex_lock(&s.ws_mu)
		if s.rtc_ws == c_ws { s.rtc_ws = nil }
		sync.mutex_unlock(&s.ws_mu)
		_ = rtcClose(ws)
		_ = rtcDeleteWebSocket(ws)

		err_copy := strings.clone(c_ws.error_text, context.temp_allocator)
		for m in c_ws.messages { delete(m, s.allocator) }
		delete(c_ws.messages)
		delete(c_ws.error_text, s.allocator)
		free(c_ws, s.allocator)

		session_log(s, "signaling_disconnected", fmt.tprintf(
			"transport=rtc_ws err=%s hb_timeout=%v ping_failed=%v",
			err_copy, hb_timeout, ping_failed,
		))

		sync.mutex_lock(&s.mu)
		still_active := s.running && s.generation == gen && s.has_invite
		if still_active {
			// Mirror Rust: stay in_room and keep existing P2P streams alive while reconnecting signaling.
			s.busy = false
			if s.in_room {
				set_status_locked(s, "Signaling disconnected • retrying; existing video can continue")
			} else {
				set_status_locked(s, "Reconnecting to Cloudflare signaling...")
			}
		}
		sync.mutex_unlock(&s.mu)
		session_wake(s)

		if !still_active { break }
		if !sleep_interruptible(s, gen, backoff_ms) { break }
		backoff_ms = min(backoff_ms * 2, 8000)
	}
}
