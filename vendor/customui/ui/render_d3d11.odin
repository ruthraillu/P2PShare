package ui

import "core:fmt"
import "core:mem"
import "core:os"
import win "core:sys/windows"
import "vendor:directx/d3d11"
import "vendor:directx/d3d_compiler"
import "vendor:directx/dxgi"
import sdl3 "vendor:sdl3"

INITIAL_INST_VB_BYTES     :: 65536 // 64 KB = 512 Rect2D_Inst instances
INITIAL_EXTERNAL_TEXTURES :: 64

D3D11_Globals :: struct #align(16) {
	viewport_size: [2]f32,
	opacity:       f32,
	_pad0:         f32,
	tex_size:      [2]f32,
	_pad1:         [2]f32,
}

External_Texture :: struct {
	tex:       ^d3d11.ITexture2D,
	srv:       ^d3d11.IShaderResourceView,
	width:     i32,
	height:    i32,
	occupied:  bool,
	owns_res:  bool,
}

D3D11_State :: struct {
	device:       ^d3d11.IDevice,
	ctx:          ^d3d11.IDeviceContext,
	swapchain:          ^dxgi.ISwapChain1,
	swapchain_flags:    dxgi.SWAP_CHAIN,
	frame_waitable:     win.HANDLE,
	hwnd:               win.HWND,
	pace_timer:         win.HANDLE,
	last_present_ticks: u64,
	last_wake_ticks:    u64,
	bg_pace_ms:         f64,
	bg_slow_streak:     int,
	bg_fast_streak:     int,
	owns_device:        bool,
	owns_pipeline:      bool,
	owns_swapchain:     bool,
	rtv:             ^d3d11.IRenderTargetView,
	vs:              ^d3d11.IVertexShader,
	ps:              ^d3d11.IPixelShader,
	input_layout:    ^d3d11.IInputLayout,
	vb:              ^d3d11.IBuffer,
	vb_capacity:     u32,
	vb_cursor:       u32,
	cb:           ^d3d11.IBuffer,
	blend_state:  ^d3d11.IBlendState,
	rast_state:   ^d3d11.IRasterizerState,
	sampler:      ^d3d11.ISamplerState,
	atlas_tex:    ^d3d11.ITexture2D,
	atlas_srv:    ^d3d11.IShaderResourceView,
	ext_textures: [dynamic]External_Texture,
	bound_tex:    Texture_Handle,
	width:        i32,
	height:       i32,
	atlas_size:   i32,
	staging_tex:  ^d3d11.ITexture2D,
	staging_w:    i32,
	staging_h:    i32,
	sync_query:   ^d3d11.IQuery,
}

@(private)
EMBEDDED_HLSL := #load("../shaders/rect_sdf.hlsl")

@(private)
d3d11_create_rtv :: proc(s: ^D3D11_State) -> bool {
	backbuffer: ^d3d11.ITexture2D
	hr := s.swapchain->GetBuffer(0, d3d11.ITexture2D_UUID, (^rawptr)(&backbuffer))
	if hr < 0 || backbuffer == nil {
		return false
	}
	defer backbuffer->Release()

	rtv_desc := d3d11.RENDER_TARGET_VIEW_DESC{
		Format        = .B8G8R8A8_UNORM_SRGB,
		ViewDimension = .TEXTURE2D,
		Texture2D     = {MipSlice = 0},
	}
	hr = s.device->CreateRenderTargetView(backbuffer, &rtv_desc, &s.rtv)
	return hr >= 0 && s.rtv != nil
}

@(private)
d3d11_create_inst_vb :: proc(s: ^D3D11_State, instance_cap: u32) -> bool {
	if s.vb != nil {
		s.vb->Release()
		s.vb = nil
	}
	byte_width := instance_cap * size_of(Rect2D_Inst)
	desc := d3d11.BUFFER_DESC{
		ByteWidth      = byte_width,
		Usage          = .DYNAMIC,
		BindFlags      = {.VERTEX_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	hr := s.device->CreateBuffer(&desc, nil, &s.vb)
	if hr < 0 || s.vb == nil {
		return false
	}
	s.vb_capacity = instance_cap
	return true
}

@(private)
d3d11_load_or_compile_shader :: proc(rel_path, parent_path: string, entry, target: cstring) -> (bytecode: []u8, owned: bool, ok: bool) {
	paths := [2]string{rel_path, parent_path}
	for path in paths {
		if data, err := os.read_entire_file(path, context.allocator); err == nil && len(data) > 0 {
			return data, true, true
		}
	}

	blob: ^d3d11.IBlob
	err_blob: ^d3d11.IBlob
	hr := d3d_compiler.Compile(
		raw_data(EMBEDDED_HLSL),
		len(EMBEDDED_HLSL),
		"shaders/rect_sdf.hlsl",
		nil,
		nil,
		entry,
		target,
		1 << 15, // D3DCOMPILE_OPTIMIZATION_LEVEL3
		0,
		&blob,
		&err_blob,
	)
	if err_blob != nil {
		if hr < 0 {
			msg := cstring(err_blob->GetBufferPointer())
			fmt.eprintln("HLSL compile error:", msg)
		}
		err_blob->Release()
	}
	if hr < 0 || blob == nil {
		return nil, false, false
	}
	defer blob->Release()

	sz := int(blob->GetBufferSize())
	out := make([]u8, sz)
	mem.copy(raw_data(out), blob->GetBufferPointer(), sz)
	return out, true, true
}

@(private)
d3d11_create_sync_query :: proc(s: ^D3D11_State) {
	if s == nil || s.device == nil || s.sync_query != nil { return }
	qdesc := d3d11.QUERY_DESC{Query = .EVENT}
	_ = s.device->CreateQuery(&qdesc, &s.sync_query)
}

@(private)
d3d11_create_pipeline :: proc(s: ^D3D11_State) -> bool {
	if !d3d11_create_rtv(s) {
		return false
	}
	d3d11_create_sync_query(s)

	vs_bc, vs_owned, vs_ok := d3d11_load_or_compile_shader("shaders/rect_sdf_vs.dxbc", "../shaders/rect_sdf_vs.dxbc", "vs_main", "vs_5_0")
	if !vs_ok { return false }
	defer if vs_owned { delete(vs_bc) }

	ps_bc, ps_owned, ps_ok := d3d11_load_or_compile_shader("shaders/rect_sdf_ps.dxbc", "../shaders/rect_sdf_ps.dxbc", "ps_main", "ps_5_0")
	if !ps_ok { return false }
	defer if ps_owned { delete(ps_bc) }

	if s.device->CreateVertexShader(raw_data(vs_bc), len(vs_bc), nil, &s.vs) < 0 { return false }
	if s.device->CreatePixelShader(raw_data(ps_bc), len(ps_bc), nil, &s.ps) < 0 { return false }

	ied := [?]d3d11.INPUT_ELEMENT_DESC{
		{SemanticName = "DST_RECT",     Format = .R32G32B32A32_FLOAT, AlignedByteOffset = u32(offset_of(Rect2D_Inst, dst)),          InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		{SemanticName = "SRC_RECT",     Format = .R32G32B32A32_FLOAT, AlignedByteOffset = u32(offset_of(Rect2D_Inst, src)),          InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		{SemanticName = "COLOR",        SemanticIndex = 0, Format = .R32G32B32A32_FLOAT, AlignedByteOffset = u32(offset_of(Rect2D_Inst, colors)) + 0,  InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		{SemanticName = "COLOR",        SemanticIndex = 1, Format = .R32G32B32A32_FLOAT, AlignedByteOffset = u32(offset_of(Rect2D_Inst, colors)) + 16, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		{SemanticName = "COLOR",        SemanticIndex = 2, Format = .R32G32B32A32_FLOAT, AlignedByteOffset = u32(offset_of(Rect2D_Inst, colors)) + 32, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		{SemanticName = "COLOR",        SemanticIndex = 3, Format = .R32G32B32A32_FLOAT, AlignedByteOffset = u32(offset_of(Rect2D_Inst, colors)) + 48, InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		{SemanticName = "CORNER_RADII", Format = .R32G32B32A32_FLOAT, AlignedByteOffset = u32(offset_of(Rect2D_Inst, corner_radii)), InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
		{SemanticName = "STYLE_PARAMS", Format = .R32G32B32A32_FLOAT, AlignedByteOffset = u32(offset_of(Rect2D_Inst, style_params)), InputSlotClass = .INSTANCE_DATA, InstanceDataStepRate = 1},
	}
	if s.device->CreateInputLayout(raw_data(ied[:]), u32(len(ied)), raw_data(vs_bc), len(vs_bc), &s.input_layout) < 0 {
		return false
	}

	if !d3d11_create_inst_vb(s, INITIAL_INST_VB_BYTES / size_of(Rect2D_Inst)) {
		return false
	}

	cb_desc := d3d11.BUFFER_DESC{
		ByteWidth      = size_of(D3D11_Globals),
		Usage          = .DYNAMIC,
		BindFlags      = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if s.device->CreateBuffer(&cb_desc, nil, &s.cb) < 0 { return false }

	blend_desc := d3d11.BLEND_DESC{}
	blend_desc.RenderTarget[0] = d3d11.RENDER_TARGET_BLEND_DESC{
		BlendEnable           = true,
		SrcBlend              = .SRC_ALPHA,
		DestBlend             = .INV_SRC_ALPHA,
		BlendOp               = .ADD,
		SrcBlendAlpha         = .ONE,
		DestBlendAlpha        = .INV_SRC_ALPHA,
		BlendOpAlpha          = .ADD,
		RenderTargetWriteMask = 0x0F,
	}
	if s.device->CreateBlendState(&blend_desc, &s.blend_state) < 0 { return false }

	rast_desc := d3d11.RASTERIZER_DESC{
		FillMode        = .SOLID,
		CullMode        = .NONE,
		DepthClipEnable = true,
		ScissorEnable   = true,
	}
	if s.device->CreateRasterizerState(&rast_desc, &s.rast_state) < 0 { return false }

	samp_desc := d3d11.SAMPLER_DESC{
		Filter         = .MIN_MAG_MIP_LINEAR,
		AddressU       = .CLAMP,
		AddressV       = .CLAMP,
		AddressW       = .CLAMP,
		ComparisonFunc = .ALWAYS,
		MaxLOD         = 3.402823466e+38,
	}
	if s.device->CreateSamplerState(&samp_desc, &s.sampler) < 0 { return false }

	tex_desc := d3d11.TEXTURE2D_DESC{
		Width      = u32(s.atlas_size),
		Height     = u32(s.atlas_size),
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R8_UNORM,
		SampleDesc = {Count = 1, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.SHADER_RESOURCE},
	}
	if s.device->CreateTexture2D(&tex_desc, nil, &s.atlas_tex) < 0 { return false }

	srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{
		Format        = .R8_UNORM,
		ViewDimension = .TEXTURE2D,
		Texture2D     = {MostDetailedMip = 0, MipLevels = 1},
	}
	if s.device->CreateShaderResourceView(s.atlas_tex, &srv_desc, &s.atlas_srv) < 0 { return false }

	s.ext_textures = make([dynamic]External_Texture, 0, INITIAL_EXTERNAL_TEXTURES)
	return true
}

d3d11_make_backend :: proc() -> Renderer_Backend {
	return Renderer_Backend{
		init                  = d3d11_init,
		shutdown              = d3d11_shutdown,
		resize                = d3d11_resize,
		update_texture_region = d3d11_update_texture_region,
		get_texture_size      = d3d11_get_texture_size,
		begin_frame           = d3d11_begin_frame,
		draw_instances        = d3d11_draw_instances,
		end_frame             = d3d11_end_frame,
		read_backbuffer       = d3d11_read_backbuffer,
	}
}

d3d11_init_standalone :: proc(window: ^sdl3.Window, atlas_size: i32 = DEFAULT_ATLAS_SIZE) -> (Renderer_Backend, bool) {
	b := d3d11_make_backend()
	pw, ph: i32
	_ = sdl3.GetWindowSizeInPixels(window, &pw, &ph)
	if !b->init(window, max(pw, 1), max(ph, 1), atlas_size) {
		b->shutdown()
		return {}, false
	}
	return b, true
}

d3d11_init_with_device :: proc(
	device: ^d3d11.IDevice,
	dev_ctx: ^d3d11.IDeviceContext,
	swapchain: ^dxgi.ISwapChain1,
	width, height: i32,
	atlas_size: i32 = DEFAULT_ATLAS_SIZE,
) -> (Renderer_Backend, bool) {
	if device == nil || dev_ctx == nil || swapchain == nil {
		return {}, false
	}
	b := d3d11_make_backend()
	s := new(D3D11_State)
	s.device = device
	s.ctx = dev_ctx
	s.swapchain = swapchain
	s.owns_device = false
	s.owns_pipeline = true
	s.owns_swapchain = false
	s.width = max(width, 1)
	s.height = max(height, 1)
	s.atlas_size = max(atlas_size, 256)
	b.impl = s

	if !d3d11_create_pipeline(s) {
		d3d11_shutdown(&b)
		return {}, false
	}
	return b, true
}

d3d11_wrap_external_srv :: proc(b: ^Renderer_Backend, srv: ^d3d11.IShaderResourceView, width, height: i32) -> Texture_Handle {
	s := (^D3D11_State)(b.impl)
	if s == nil || srv == nil {
		return TEXTURE_INVALID
	}
	entry := External_Texture{
		srv      = srv,
		width    = max(width, 1),
		height   = max(height, 1),
		occupied = true,
	}
	for i := 0; i < len(s.ext_textures); i += 1 {
		if !s.ext_textures[i].occupied {
			s.ext_textures[i] = entry
			return Texture_Handle(i + 2)
		}
	}
	append(&s.ext_textures, entry)
	return Texture_Handle(len(s.ext_textures) - 1 + 2)
}

d3d11_create_rgba_texture :: proc(b: ^Renderer_Backend, width, height: i32, rgba: []u8) -> Texture_Handle {
	s := (^D3D11_State)(b.impl)
	if s == nil || s.device == nil || width <= 0 || height <= 0 {
		return TEXTURE_INVALID
	}
	if len(rgba) < int(width * height * 4) {
		return TEXTURE_INVALID
	}

	tex_desc := d3d11.TEXTURE2D_DESC{
		Width      = u32(width),
		Height     = u32(height),
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.SHADER_RESOURCE},
	}
	init_data := d3d11.SUBRESOURCE_DATA{
		pSysMem     = raw_data(rgba),
		SysMemPitch = u32(width * 4),
	}
	tex: ^d3d11.ITexture2D
	if s.device->CreateTexture2D(&tex_desc, &init_data, &tex) < 0 {
		return TEXTURE_INVALID
	}

	srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{
		Format        = .R8G8B8A8_UNORM,
		ViewDimension = .TEXTURE2D,
		Texture2D     = {MostDetailedMip = 0, MipLevels = 1},
	}
	srv: ^d3d11.IShaderResourceView
	if s.device->CreateShaderResourceView(tex, &srv_desc, &srv) < 0 {
		tex->Release()
		return TEXTURE_INVALID
	}

	entry := External_Texture{
		tex      = tex,
		srv      = srv,
		width    = width,
		height   = height,
		occupied = true,
		owns_res = true,
	}
	for i := 0; i < len(s.ext_textures); i += 1 {
		if !s.ext_textures[i].occupied {
			s.ext_textures[i] = entry
			return Texture_Handle(i + 2)
		}
	}
	append(&s.ext_textures, entry)
	return Texture_Handle(len(s.ext_textures) - 1 + 2)
}

d3d11_destroy_texture :: proc(b: ^Renderer_Backend, handle: Texture_Handle) {
	s := (^D3D11_State)(b.impl)
	if s == nil || handle < Texture_Handle(2) {
		return
	}
	idx := int(handle) - 2
	if idx >= 0 && idx < len(s.ext_textures) && s.ext_textures[idx].occupied {
		if s.ext_textures[idx].owns_res {
			if s.ext_textures[idx].srv != nil { s.ext_textures[idx].srv->Release() }
			if s.ext_textures[idx].tex != nil { s.ext_textures[idx].tex->Release() }
		}
		s.ext_textures[idx] = {}
	}
}

d3d11_unwrap_external_srv :: proc(b: ^Renderer_Backend, handle: Texture_Handle) {
	d3d11_destroy_texture(b, handle)
}

d3d11_init :: proc(b: ^Renderer_Backend, window: ^sdl3.Window, width, height: i32, atlas_size: i32) -> bool {
	props := sdl3.GetWindowProperties(window)
	hwnd := dxgi.HWND(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd == nil {
		fmt.eprintln("Failed to obtain Win32 HWND from SDL3 window")
		return false
	}

	s := new(D3D11_State)
	s.width = max(width, 1)
	s.height = max(height, 1)
	s.atlas_size = max(atlas_size, 256)
	s.owns_device = true
	s.owns_pipeline = true
	s.owns_swapchain = true
	b.impl = s

	feature_levels := [?]d3d11.FEATURE_LEVEL{._11_0, ._10_1}
	created_level: d3d11.FEATURE_LEVEL
	flags := d3d11.CREATE_DEVICE_FLAGS{.BGRA_SUPPORT}

	hr := d3d11.CreateDevice(
		nil,
		.HARDWARE,
		nil,
		flags,
		raw_data(feature_levels[:]),
		u32(len(feature_levels)),
		d3d11.SDK_VERSION,
		&s.device,
		&created_level,
		&s.ctx,
	)
	if hr < 0 {
		hr = d3d11.CreateDevice(
			nil,
			.WARP,
			nil,
			flags,
			raw_data(feature_levels[:]),
			u32(len(feature_levels)),
			d3d11.SDK_VERSION,
			&s.device,
			&created_level,
			&s.ctx,
		)
	}
	if hr < 0 || s.device == nil || s.ctx == nil {
		fmt.eprintln("D3D11CreateDevice failed")
		return false
	}

	dxgi_device: ^dxgi.IDevice
	if s.device->QueryInterface(dxgi.IDevice_UUID, (^rawptr)(&dxgi_device)) < 0 || dxgi_device == nil {
		return false
	}
	defer dxgi_device->Release()

	adapter: ^dxgi.IAdapter
	if dxgi_device->GetAdapter(&adapter) < 0 || adapter == nil {
		return false
	}
	defer adapter->Release()

	factory: ^dxgi.IFactory2
	if adapter->GetParent(dxgi.IFactory2_UUID, (^rawptr)(&factory)) < 0 || factory == nil {
		return false
	}
	defer factory->Release()

	// Blt-model DISCARD presents into the HWND redirection surface so DWM synchronizes
	// geometry and backbuffer pixels atomically during live resize (avoids FLIP lag/gaps).
	sc_desc := dxgi.SWAP_CHAIN_DESC1{
		Width       = u32(s.width),
		Height      = u32(s.height),
		Format      = .B8G8R8A8_UNORM,
		SampleDesc  = {Count = 1, Quality = 0},
		BufferUsage = {.RENDER_TARGET_OUTPUT},
		BufferCount = 2,
		Scaling     = .STRETCH,
		SwapEffect  = .DISCARD,
		AlphaMode   = .UNSPECIFIED,
	}
	hr = factory->CreateSwapChainForHwnd((^dxgi.IUnknown)(s.device), hwnd, &sc_desc, nil, nil, &s.swapchain)
	if hr < 0 || s.swapchain == nil {
		fmt.eprintln("CreateSwapChainForHwnd failed")
		return false
	}
	s.swapchain_flags = sc_desc.Flags

	dxgi_device1: ^dxgi.IDevice1
	if dxgi_device->QueryInterface(dxgi.IDevice1_UUID, (^rawptr)(&dxgi_device1)) >= 0 && dxgi_device1 != nil {
		_ = dxgi_device1->SetMaximumFrameLatency(1)
		dxgi_device1->Release()
	}

	s.hwnd = win.HWND(hwnd)
	s.pace_timer = win.CreateWaitableTimerExW(nil, nil, win.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, win.TIMER_ALL_ACCESS)
	if s.pace_timer == nil {
		s.pace_timer = win.CreateWaitableTimerExW(nil, nil, 0, win.TIMER_ALL_ACCESS)
	}

	return d3d11_create_pipeline(s)
}

d3d11_init_shared_window :: proc(parent: ^Renderer_Backend, window: ^sdl3.Window) -> (Renderer_Backend, bool) {
	if parent == nil || parent.impl == nil || window == nil {
		return {}, false
	}
	ps := (^D3D11_State)(parent.impl)
	if ps.device == nil || ps.ctx == nil {
		return {}, false
	}

	props := sdl3.GetWindowProperties(window)
	hwnd := dxgi.HWND(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd == nil {
		return {}, false
	}
	pw, ph: i32
	_ = sdl3.GetWindowSizeInPixels(window, &pw, &ph)

	b := d3d11_make_backend()
	s := new(D3D11_State)
	s.device = ps.device
	s.ctx = ps.ctx
	s.vs = ps.vs
	s.ps = ps.ps
	s.input_layout = ps.input_layout
	s.blend_state = ps.blend_state
	s.rast_state = ps.rast_state
	s.sampler = ps.sampler
	s.atlas_tex = ps.atlas_tex
	s.atlas_srv = ps.atlas_srv
	s.atlas_size = ps.atlas_size
	s.owns_device = false
	s.owns_pipeline = false
	s.owns_swapchain = true
	s.hwnd = win.HWND(hwnd)
	s.width = max(pw, 1)
	s.height = max(ph, 1)
	b.impl = s

	dxgi_device: ^dxgi.IDevice
	if s.device->QueryInterface(dxgi.IDevice_UUID, (^rawptr)(&dxgi_device)) < 0 || dxgi_device == nil {
		d3d11_shutdown(&b)
		return {}, false
	}
	defer dxgi_device->Release()

	adapter: ^dxgi.IAdapter
	if dxgi_device->GetAdapter(&adapter) < 0 || adapter == nil {
		d3d11_shutdown(&b)
		return {}, false
	}
	defer adapter->Release()

	factory: ^dxgi.IFactory2
	if adapter->GetParent(dxgi.IFactory2_UUID, (^rawptr)(&factory)) < 0 || factory == nil {
		d3d11_shutdown(&b)
		return {}, false
	}
	defer factory->Release()

	sc_desc := dxgi.SWAP_CHAIN_DESC1{
		Width       = u32(s.width),
		Height      = u32(s.height),
		Format      = .B8G8R8A8_UNORM,
		SampleDesc  = {Count = 1, Quality = 0},
		BufferUsage = {.RENDER_TARGET_OUTPUT},
		BufferCount = 2,
		Scaling     = .STRETCH,
		SwapEffect  = .DISCARD,
		AlphaMode   = .UNSPECIFIED,
	}
	if factory->CreateSwapChainForHwnd((^dxgi.IUnknown)(s.device), hwnd, &sc_desc, nil, nil, &s.swapchain) < 0 || s.swapchain == nil {
		d3d11_shutdown(&b)
		return {}, false
	}
	d3d11_create_sync_query(s)
	if !d3d11_create_rtv(s) || !d3d11_create_inst_vb(s, 256) {
		d3d11_shutdown(&b)
		return {}, false
	}
	cb_desc := d3d11.BUFFER_DESC{
		ByteWidth      = size_of(D3D11_Globals),
		Usage          = .DYNAMIC,
		BindFlags      = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if s.device->CreateBuffer(&cb_desc, nil, &s.cb) < 0 {
		d3d11_shutdown(&b)
		return {}, false
	}
	return b, true
}

d3d11_shutdown :: proc(b: ^Renderer_Backend) {
	s := (^D3D11_State)(b.impl)
	if s == nil { return }
	if s.ctx != nil && s.owns_device { s.ctx->ClearState() }
	for i := 0; i < len(s.ext_textures); i += 1 {
		if s.ext_textures[i].occupied && s.ext_textures[i].owns_res {
			if s.ext_textures[i].srv != nil { s.ext_textures[i].srv->Release() }
			if s.ext_textures[i].tex != nil { s.ext_textures[i].tex->Release() }
		}
	}
	delete(s.ext_textures)
	if s.owns_pipeline {
		if s.atlas_srv != nil { s.atlas_srv->Release() }
		if s.atlas_tex != nil { s.atlas_tex->Release() }
		if s.sampler != nil { s.sampler->Release() }
		if s.rast_state != nil { s.rast_state->Release() }
		if s.blend_state != nil { s.blend_state->Release() }
		if s.input_layout != nil { s.input_layout->Release() }
		if s.ps != nil { s.ps->Release() }
		if s.vs != nil { s.vs->Release() }
	}
	if s.cb != nil { s.cb->Release() }
	if s.vb != nil { s.vb->Release() }
	if s.staging_tex != nil { s.staging_tex->Release() }
	if s.sync_query != nil {
		s.sync_query->Release()
		s.sync_query = nil
	}
	if s.rtv != nil { s.rtv->Release() }
	if s.owns_swapchain && s.swapchain != nil {
		s.swapchain->Release()
	}
	if s.owns_device {
		if s.pace_timer != nil {
			win.CloseHandle(s.pace_timer)
			s.pace_timer = nil
		}
		if s.frame_waitable != nil {
			win.CloseHandle(s.frame_waitable)
			s.frame_waitable = nil
		}
		if s.ctx != nil { s.ctx->Release() }
		if s.device != nil { s.device->Release() }
	}
	free(s)
	b.impl = nil
}

d3d11_resize :: proc(b: ^Renderer_Backend, width, height: i32) {
	s := (^D3D11_State)(b.impl)
	if s == nil || width <= 0 || height <= 0 { return }
	if s.width == width && s.height == height { return }

	s.ctx->OMSetRenderTargets(0, nil, nil)
	if s.rtv != nil {
		s.rtv->Release()
		s.rtv = nil
	}

	hr := s.swapchain->ResizeBuffers(2, u32(width), u32(height), .B8G8R8A8_UNORM, s.swapchain_flags)
	if hr >= 0 {
		s.width = width
		s.height = height
		d3d11_create_rtv(s)
	}
}

d3d11_update_texture_region :: proc(b: ^Renderer_Backend, tex: Texture_Handle, x, y, w, h: i32, pixels: []u8, stride: i32) {
	s := (^D3D11_State)(b.impl)
	if s == nil || len(pixels) == 0 || w <= 0 || h <= 0 {
		return
	}
	if tex >= Texture_Handle(2) {
		idx := int(tex) - 2
		if idx < 0 || idx >= len(s.ext_textures) { return }
		et := &s.ext_textures[idx]
		if !et.occupied || !et.owns_res || et.tex == nil { return }
		cx := clamp(x, 0, et.width - 1)
		cy := clamp(y, 0, et.height - 1)
		cw := clamp(w, 1, et.width - cx)
		ch := clamp(h, 1, et.height - cy)
		box := d3d11.BOX{
			left   = u32(cx),
			top    = u32(cy),
			front  = 0,
			right  = u32(cx + cw),
			bottom = u32(cy + ch),
			back   = 1,
		}
		s.ctx->UpdateSubresource(et.tex, 0, &box, raw_data(pixels), u32(stride), 0)
		return
	}
	if tex != TEXTURE_ATLAS || s.atlas_tex == nil {
		return
	}
	cx := clamp(x, 0, s.atlas_size - 1)
	cy := clamp(y, 0, s.atlas_size - 1)
	cw := clamp(w, 1, s.atlas_size - cx)
	ch := clamp(h, 1, s.atlas_size - cy)

	if cx == 0 && cy == 0 && cw == s.atlas_size && ch == s.atlas_size {
		s.ctx->UpdateSubresource(s.atlas_tex, 0, nil, raw_data(pixels), u32(stride), 0)
		return
	}

	box := d3d11.BOX{
		left   = u32(cx),
		top    = u32(cy),
		front  = 0,
		right  = u32(cx + cw),
		bottom = u32(cy + ch),
		back   = 1,
	}
	offset := int(cy) * int(stride) + int(cx)
	if offset >= 0 && offset < len(pixels) {
		s.ctx->UpdateSubresource(s.atlas_tex, 0, &box, &pixels[offset], u32(stride), 0)
	}
}

d3d11_get_texture_size :: proc(b: ^Renderer_Backend, tex: Texture_Handle) -> (i32, i32, bool) {
	s := (^D3D11_State)(b.impl)
	if s == nil {
		return 0, 0, false
	}
	if tex == TEXTURE_ATLAS {
		return s.atlas_size, s.atlas_size, true
	}
	idx := int(tex) - 2
	if idx >= 0 && idx < len(s.ext_textures) && s.ext_textures[idx].occupied {
		return s.ext_textures[idx].width, s.ext_textures[idx].height, true
	}
	return 0, 0, false
}

@(private)
d3d11_write_globals :: proc(s: ^D3D11_State, tex_w, tex_h: f32) {
	mapped: d3d11.MAPPED_SUBRESOURCE
	if s.ctx->Map(s.cb, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
		g := (^D3D11_Globals)(mapped.pData)
		g^ = D3D11_Globals{
			viewport_size = {f32(s.width), f32(s.height)},
			opacity       = 1.0,
			tex_size      = {max(tex_w, 1.0), max(tex_h, 1.0)},
		}
		s.ctx->Unmap(s.cb, 0)
	}
}

d3d11_begin_frame :: proc(b: ^Renderer_Backend, clear_linear: [4]f32) {
	s := (^D3D11_State)(b.impl)
	if s == nil || s.rtv == nil { return }

	if s.owns_device && s.frame_waitable != nil {
		_ = win.WaitForSingleObjectEx(s.frame_waitable, 1000, true)
	}

	clear := clear_linear
	s.ctx->OMSetRenderTargets(1, &s.rtv, nil)
	s.ctx->ClearRenderTargetView(s.rtv, &clear)

	vp := d3d11.VIEWPORT{
		TopLeftX = 0,
		TopLeftY = 0,
		Width    = f32(s.width),
		Height   = f32(s.height),
		MinDepth = 0,
		MaxDepth = 1,
	}
	s.ctx->RSSetViewports(1, &vp)
	s.ctx->RSSetState(s.rast_state)

	blend_factor := [4]f32{0, 0, 0, 0}
	s.ctx->OMSetBlendState(s.blend_state, &blend_factor, 0xFFFFFFFF)

	d3d11_write_globals(s, f32(s.atlas_size), f32(s.atlas_size))
	s.bound_tex = TEXTURE_ATLAS

	s.ctx->IASetInputLayout(s.input_layout)
	s.ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
	s.ctx->VSSetShader(s.vs, nil, 0)
	s.ctx->VSSetConstantBuffers(0, 1, &s.cb)
	s.ctx->PSSetShader(s.ps, nil, 0)
	s.ctx->PSSetConstantBuffers(0, 1, &s.cb)
	s.ctx->PSSetShaderResources(0, 1, &s.atlas_srv)
	s.ctx->PSSetSamplers(0, 1, &s.sampler)

	s.vb_cursor = 0
	stride := u32(size_of(Rect2D_Inst))
	offset := u32(0)
	s.ctx->IASetVertexBuffers(0, 1, &s.vb, &stride, &offset)
}

d3d11_draw_instances :: proc(b: ^Renderer_Backend, instances: []Rect2D_Inst, scissor: Scissor_Rect, tex: Texture_Handle = TEXTURE_ATLAS) {
	s := (^D3D11_State)(b.impl)
	if s == nil || len(instances) == 0 || s.rtv == nil { return }

	rect := d3d11.RECT{
		left   = clamp(scissor.x0, 0, s.width),
		top    = clamp(scissor.y0, 0, s.height),
		right  = clamp(scissor.x1, 0, s.width),
		bottom = clamp(scissor.y1, 0, s.height),
	}
	if rect.right <= rect.left || rect.bottom <= rect.top {
		return
	}

	target_tex := tex
	target_srv := s.atlas_srv
	tex_w := f32(s.atlas_size)
	tex_h := f32(s.atlas_size)

	if target_tex >= Texture_Handle(2) {
		idx := int(target_tex) - 2
		if idx >= 0 && idx < len(s.ext_textures) && s.ext_textures[idx].occupied {
			target_srv = s.ext_textures[idx].srv
			tex_w = f32(s.ext_textures[idx].width)
			tex_h = f32(s.ext_textures[idx].height)
		} else {
			target_tex = TEXTURE_ATLAS
		}
	} else {
		target_tex = TEXTURE_ATLAS
	}

	if target_tex != s.bound_tex {
		d3d11_write_globals(s, tex_w, tex_h)
		s.ctx->PSSetShaderResources(0, 1, &target_srv)
		s.bound_tex = target_tex
	}

	count := u32(len(instances))
	if count > s.vb_capacity {
		new_cap := s.vb_capacity
		for new_cap < count {
			new_cap *= 2
		}
		if !d3d11_create_inst_vb(s, new_cap) {
			return
		}
		s.vb_cursor = 0
		stride := u32(size_of(Rect2D_Inst))
		offset := u32(0)
		s.ctx->IASetVertexBuffers(0, 1, &s.vb, &stride, &offset)
	}

	map_type := d3d11.MAP.WRITE_DISCARD
	if s.vb_cursor > 0 && s.vb_cursor + count <= s.vb_capacity {
		map_type = .WRITE_NO_OVERWRITE
	} else {
		s.vb_cursor = 0
	}

	mapped: d3d11.MAPPED_SUBRESOURCE
	if s.ctx->Map(s.vb, 0, map_type, {}, &mapped) < 0 {
		return
	}
	dst := rawptr(uintptr(mapped.pData) + uintptr(s.vb_cursor) * size_of(Rect2D_Inst))
	mem.copy(dst, raw_data(instances), int(count) * size_of(Rect2D_Inst))
	s.ctx->Unmap(s.vb, 0)

	s.ctx->RSSetScissorRects(1, &rect)
	s.ctx->DrawInstanced(4, count, 0, s.vb_cursor)
	s.vb_cursor += count
}

@(private)
d3d11_sleep_unfocused :: proc(s: ^D3D11_State, ms: f64) {
	if ms < 1.0 { return }
	wait_ms := min(ms, 200.0)
	if s.pace_timer != nil {
		// Negative value selects a relative interval in 100 ns units.
		due := win.LARGE_INTEGER(-i64(wait_ms * 10000.0))
		if win.SetWaitableTimerEx(s.pace_timer, &due, 0, nil, nil, nil, 0) {
			h := s.pace_timer
			_ = win.MsgWaitForMultipleObjects(1, &h, false, u32(wait_ms) + 20, win.QS_KEY | win.QS_MOUSEBUTTON)
			return
		}
	}
	win.Sleep(u32(wait_ms))
}

d3d11_end_frame :: proc(b: ^Renderer_Backend, vsync: bool) {
	s := (^D3D11_State)(b.impl)
	if s == nil || s.swapchain == nil { return }
	if !vsync || !s.owns_device || s.hwnd == nil {
		s.swapchain->Present(vsync ? 1 : 0, {})
		return
	}

	fg := win.GetForegroundWindow()
	fg_pid: win.DWORD
	if fg != nil {
		_ = win.GetWindowThreadProcessId(fg, &fg_pid)
	}
	unfocused := fg_pid != win.GetCurrentProcessId()
	if !unfocused {
		s.bg_pace_ms = 0
		s.bg_slow_streak = 0
		s.bg_fast_streak = 0
		s.swapchain->Present(1, {})
		t_now := sdl3.GetPerformanceCounter()
		s.last_present_ticks = t_now
		s.last_wake_ticks = t_now
		return
	}

	freq := f64(sdl3.GetPerformanceFrequency())
	t_before := sdl3.GetPerformanceCounter()
	work_ms := f64(1.5)
	if freq > 0 && s.last_wake_ticks > 0 && t_before > s.last_wake_ticks {
		work_ms = clamp(f64(t_before - s.last_wake_ticks) * 1000.0 / freq, 0.5, 16.0)
	}
	if freq > 0 && s.last_present_ticks > 0 {
		if f64(t_before - s.last_present_ticks) * 1000.0 / freq > 250.0 {
			s.bg_pace_ms = 0
			s.bg_slow_streak = 0
			s.bg_fast_streak = 0
		}
	}

	// Sleep after Present so driver-side background FPS limiters do not busy-spin in user mode.
	s.swapchain->Present(1, {})
	t_after := sdl3.GetPerformanceCounter()
	if freq > 0 && s.last_present_ticks > 0 {
		present_block_ms := f64(t_after - t_before) * 1000.0 / freq
		frame_interval_ms := f64(t_after - s.last_present_ticks) * 1000.0 / freq
		if s.bg_pace_ms <= 0 {
			if present_block_ms > 10.0 && frame_interval_ms > 22.0 && frame_interval_ms < 200.0 {
				s.bg_slow_streak += 1
				if s.bg_slow_streak >= 2 {
					s.bg_pace_ms = frame_interval_ms
					s.bg_fast_streak = 0
				}
			} else {
				s.bg_slow_streak = 0
			}
		} else {
			if present_block_ms > 0.5 && frame_interval_ms > 22.0 && frame_interval_ms < 200.0 {
				s.bg_pace_ms = s.bg_pace_ms * 0.75 + frame_interval_ms * 0.25
				s.bg_fast_streak = 0
			} else if present_block_ms <= 0.5 {
				s.bg_fast_streak += 1
				if s.bg_fast_streak >= 3 {
					s.bg_pace_ms = max(s.bg_pace_ms - 4.0, 0.0)
					if s.bg_pace_ms < 22.0 {
						s.bg_pace_ms = 0
					}
					s.bg_fast_streak = 0
				}
			}
		}
	}
	s.last_present_ticks = t_after
	if s.bg_pace_ms > 22.0 {
		sleep_ms := s.bg_pace_ms - work_ms - 1.5
		if sleep_ms >= 2.0 {
			d3d11_sleep_unfocused(s, sleep_ms)
		}
	}
	s.last_wake_ticks = sdl3.GetPerformanceCounter()
}

// Waits for the GPU to finish blt-model Present into the HWND redirection surface (5 ms cap).
d3d11_wait_gpu_idle :: proc(b: ^Renderer_Backend) {
	if b == nil || b.impl == nil { return }
	s := (^D3D11_State)(b.impl)
	if s.ctx == nil || s.sync_query == nil { return }
	s.ctx->End((^d3d11.IAsynchronous)(s.sync_query))
	s.ctx->Flush()

	freq := sdl3.GetPerformanceFrequency()
	start := sdl3.GetPerformanceCounter()
	timeout_ticks := freq > 0 ? (freq * 5) / 1000 : 0
	done: d3d11.BOOL = false
	for {
		hr := s.ctx->GetData((^d3d11.IAsynchronous)(s.sync_query), &done, size_of(done), 0)
		if hr == 0 || hr != 1 {
			break
		}
		if timeout_ticks > 0 && sdl3.GetPerformanceCounter() - start >= timeout_ticks {
			break
		}
		_ = win.SwitchToThread()
	}
}

d3d11_read_backbuffer :: proc(b: ^Renderer_Backend, out_rgba: ^[dynamic]u8, width, height: ^i32) -> bool {
	s := (^D3D11_State)(b.impl)
	if s == nil || s.swapchain == nil || s.device == nil || s.ctx == nil || out_rgba == nil || width == nil || height == nil {
		return false
	}
	bb: ^d3d11.ITexture2D
	if s.swapchain->GetBuffer(0, d3d11.ITexture2D_UUID, (^rawptr)(&bb)) < 0 || bb == nil {
		return false
	}
	defer bb->Release()

	desc: d3d11.TEXTURE2D_DESC
	bb->GetDesc(&desc)
	if desc.Width == 0 || desc.Height == 0 {
		return false
	}
	w := i32(desc.Width)
	h := i32(desc.Height)

	if s.staging_tex == nil || s.staging_w != w || s.staging_h != h {
		if s.staging_tex != nil {
			s.staging_tex->Release()
			s.staging_tex = nil
		}
		st_desc := d3d11.TEXTURE2D_DESC{
			Width          = desc.Width,
			Height         = desc.Height,
			MipLevels      = 1,
			ArraySize      = 1,
			Format         = desc.Format,
			SampleDesc     = {Count = 1, Quality = 0},
			Usage          = .STAGING,
			BindFlags      = {},
			CPUAccessFlags = {.READ},
		}
		if s.device->CreateTexture2D(&st_desc, nil, &s.staging_tex) < 0 || s.staging_tex == nil {
			return false
		}
		s.staging_w = w
		s.staging_h = h
	}

	s.ctx->CopyResource(s.staging_tex, bb)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if s.ctx->Map(s.staging_tex, 0, .READ, {}, &mapped) < 0 || mapped.pData == nil {
		return false
	}
	defer s.ctx->Unmap(s.staging_tex, 0)

	resize(out_rgba, int(w) * int(h) * 4)
	is_bgra := desc.Format == .B8G8R8A8_UNORM || desc.Format == .B8G8R8A8_UNORM_SRGB
	for y := 0; y < int(h); y += 1 {
		src_row := ([^]u8)(uintptr(mapped.pData) + uintptr(y) * uintptr(mapped.RowPitch))
		dst_off := y * int(w) * 4
		if is_bgra {
			for x := 0; x < int(w); x += 1 {
				si := x * 4
				di := dst_off + si
				out_rgba[di + 0] = src_row[si + 2]
				out_rgba[di + 1] = src_row[si + 1]
				out_rgba[di + 2] = src_row[si + 0]
				out_rgba[di + 3] = 255
			}
		} else {
			for x := 0; x < int(w); x += 1 {
				si := x * 4
				di := dst_off + si
				out_rgba[di + 0] = src_row[si + 0]
				out_rgba[di + 1] = src_row[si + 1]
				out_rgba[di + 2] = src_row[si + 2]
				out_rgba[di + 3] = 255
			}
		}
	}
	width^ = w
	height^ = h
	return true
}
