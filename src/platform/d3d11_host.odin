package platform

import "core:fmt"
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"
import sdl3 "vendor:sdl3"

// Defined locally because vendor:directx/d3d11 omits d3d11_4.h's ID3D11Multithread.
IMultithread_UUID := &d3d11.IID{0x9B7E4E00, 0x342C, 0x4106, {0xA1, 0x9F, 0x4F, 0x27, 0x04, 0xF6, 0x89, 0xF0}}

IMultithread :: struct #raw_union {
	#subtype iunknown: d3d11.IUnknown,
	using imultithread_vtable: ^IMultithread_VTable,
}

IMultithread_VTable :: struct {
	using iunknown_vtable: d3d11.IUnknown_VTable,
	Enter:                  proc "system" (this: ^IMultithread),
	Leave:                  proc "system" (this: ^IMultithread),
	SetMultithreadProtected: proc "system" (this: ^IMultithread, bMTProtect: d3d11.BOOL) -> d3d11.BOOL,
	GetMultithreadProtected: proc "system" (this: ^IMultithread) -> d3d11.BOOL,
}

D3D11_Host :: struct {
	device:    ^d3d11.IDevice,
	ctx:       ^d3d11.IDeviceContext,
	swapchain: ^dxgi.ISwapChain1,
	width:     i32,
	height:    i32,
}

detect_gpu_vendors :: proc() -> (has_nv, has_amd, has_intel: bool) {
	factory: ^dxgi.IFactory1
	if dxgi.CreateDXGIFactory1(dxgi.IFactory1_UUID, (^rawptr)(&factory)) < 0 || factory == nil {
		return
	}
	defer factory->Release()

	for i := u32(0); i < 16; i += 1 {
		adapter: ^dxgi.IAdapter1
		if factory->EnumAdapters1(i, &adapter) < 0 || adapter == nil {
			break
		}
		desc: dxgi.ADAPTER_DESC1
		if adapter->GetDesc1(&desc) >= 0 {
			is_sw := (.SOFTWARE in desc.Flags) || desc.VendorId == 0x1414
			if !is_sw {
				switch desc.VendorId {
				case 0x10DE: has_nv = true
				case 0x1002: has_amd = true
				case 0x8086: has_intel = true
				}
			}
		}
		adapter->Release()
	}
	return
}

d3d11_host_init :: proc(window: ^sdl3.Window) -> (D3D11_Host, bool) {
	if window == nil {
		return {}, false
	}

	props := sdl3.GetWindowProperties(window)
	hwnd := dxgi.HWND(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd == nil {
		fmt.eprintln("Failed to obtain Win32 HWND from SDL3 window")
		return {}, false
	}

	pw, ph: i32
	_ = sdl3.GetWindowSizeInPixels(window, &pw, &ph)
	pw = max(pw, 1)
	ph = max(ph, 1)

	host := D3D11_Host{
		width  = pw,
		height = ph,
	}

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
		&host.device,
		&created_level,
		&host.ctx,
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
			&host.device,
			&created_level,
			&host.ctx,
		)
	}
	if hr < 0 || host.device == nil || host.ctx == nil {
		fmt.eprintln("D3D11CreateDevice failed")
		d3d11_host_destroy(&host)
		return {}, false
	}

	// Background decode and WGC capture share this ID3D11Device with the UI thread.
	mt: ^IMultithread
	if host.device->QueryInterface(IMultithread_UUID, (^rawptr)(&mt)) >= 0 && mt != nil {
		_ = mt->SetMultithreadProtected(true)
		mt->Release()
	}

	dxgi_init: ^dxgi.IDevice
	if host.device->QueryInterface(dxgi.IDevice_UUID, (^rawptr)(&dxgi_init)) >= 0 && dxgi_init != nil {
		dxgi_device1: ^dxgi.IDevice1
		if dxgi_init->QueryInterface(dxgi.IDevice1_UUID, (^rawptr)(&dxgi_device1)) >= 0 && dxgi_device1 != nil {
			_ = dxgi_device1->SetMaximumFrameLatency(1)
			dxgi_device1->Release()
		}
		dxgi_init->Release()
	}

	sc, sc_w, sc_h, sc_ok := d3d11_create_window_swapchain(&host, window)
	if !sc_ok {
		d3d11_host_destroy(&host)
		return {}, false
	}
	host.swapchain = sc
	host.width = sc_w
	host.height = sc_h

	return host, true
}

// Creates an isolated D3D11 device without a swapchain for background capture & hardware encoding
// so GPU driver stalls or multithread lock contention never block the UI swapchain thread.
d3d11_headless_init :: proc() -> (D3D11_Host, bool) {
	feature_levels := [?]d3d11.FEATURE_LEVEL{._11_0, ._10_1}
	created_level: d3d11.FEATURE_LEVEL
	host: D3D11_Host

	hr := d3d11.CreateDevice(
		nil,
		.HARDWARE,
		nil,
		{.BGRA_SUPPORT, .VIDEO_SUPPORT},
		raw_data(feature_levels[:]),
		u32(len(feature_levels)),
		d3d11.SDK_VERSION,
		&host.device,
		&created_level,
		&host.ctx,
	)
	if hr < 0 {
		hr = d3d11.CreateDevice(
			nil,
			.HARDWARE,
			nil,
			{.BGRA_SUPPORT},
			raw_data(feature_levels[:]),
			u32(len(feature_levels)),
			d3d11.SDK_VERSION,
			&host.device,
			&created_level,
			&host.ctx,
		)
	}
	if hr < 0 || host.device == nil || host.ctx == nil {
		d3d11_host_destroy(&host)
		return {}, false
	}

	mt: ^IMultithread
	if host.device->QueryInterface(IMultithread_UUID, (^rawptr)(&mt)) >= 0 && mt != nil {
		_ = mt->SetMultithreadProtected(true)
		mt->Release()
	}
	return host, true
}

d3d11_headless_destroy :: proc(host: ^D3D11_Host) {
	d3d11_host_destroy(host)
}

d3d11_create_window_swapchain :: proc(host: ^D3D11_Host, window: ^sdl3.Window) -> (swapchain: ^dxgi.ISwapChain1, pw, ph: i32, ok: bool) {
	if host == nil || host.device == nil || window == nil {
		return nil, 1, 1, false
	}
	props := sdl3.GetWindowProperties(window)
	hwnd := dxgi.HWND(sdl3.GetPointerProperty(props, sdl3.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd == nil { return nil, 1, 1, false }

	_ = sdl3.GetWindowSizeInPixels(window, &pw, &ph)
	pw = max(pw, 1)
	ph = max(ph, 1)

	dxgi_device: ^dxgi.IDevice
	if host.device->QueryInterface(dxgi.IDevice_UUID, (^rawptr)(&dxgi_device)) < 0 || dxgi_device == nil {
		return nil, 1, 1, false
	}
	defer dxgi_device->Release()

	adapter: ^dxgi.IAdapter
	if dxgi_device->GetAdapter(&adapter) < 0 || adapter == nil {
		return nil, 1, 1, false
	}
	defer adapter->Release()

	factory: ^dxgi.IFactory2
	if adapter->GetParent(dxgi.IFactory2_UUID, (^rawptr)(&factory)) < 0 || factory == nil {
		return nil, 1, 1, false
	}
	defer factory->Release()

	sc_desc := dxgi.SWAP_CHAIN_DESC1{
		Width       = u32(pw),
		Height      = u32(ph),
		Format      = .B8G8R8A8_UNORM,
		SampleDesc  = {Count = 1, Quality = 0},
		BufferUsage = {.RENDER_TARGET_OUTPUT},
		BufferCount = 2,
		Scaling     = .NONE,
		SwapEffect  = .FLIP_DISCARD,
		AlphaMode   = .UNSPECIFIED,
	}
	if factory->CreateSwapChainForHwnd((^dxgi.IUnknown)(host.device), hwnd, &sc_desc, nil, nil, &swapchain) < 0 || swapchain == nil {
		fmt.eprintln("CreateSwapChainForHwnd failed")
		return nil, 1, 1, false
	}
	_ = factory->MakeWindowAssociation(hwnd, {.NO_ALT_ENTER})
	return swapchain, pw, ph, true
}

d3d11_host_destroy :: proc(host: ^D3D11_Host) {
	if host == nil { return }
	if host.ctx != nil {
		host.ctx->ClearState()
	}
	if host.swapchain != nil {
		host.swapchain->Release()
		host.swapchain = nil
	}
	if host.ctx != nil {
		host.ctx->Release()
		host.ctx = nil
	}
	if host.device != nil {
		host.device->Release()
		host.device = nil
	}
}
