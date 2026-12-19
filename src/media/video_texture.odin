package media

import "vendor:directx/d3d11"
import "vendor:directx/dxgi"
import ui "customui:ui"
import "../platform"

Video_Texture :: struct {
	texture: ^d3d11.ITexture2D,
	srv:     ^d3d11.IShaderResourceView,
	handle:  ui.Texture_Handle,
	width:   u32,
	height:  u32,
	format:  dxgi.FORMAT,
}

@(private)
ensure_slot :: proc(vt: ^Video_Texture, host: ^platform.D3D11_Host, backend: ^ui.Renderer_Backend, w, h: u32, fmt_dxgi: dxgi.FORMAT) -> bool {
	if vt.texture != nil && vt.width == w && vt.height == h && vt.format == fmt_dxgi {
		return true
	}
	video_texture_destroy(vt, backend)

	desc := d3d11.TEXTURE2D_DESC{
		Width      = w,
		Height     = h,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = fmt_dxgi,
		SampleDesc = {Count = 1, Quality = 0},
		Usage      = .DEFAULT,
		BindFlags  = {.SHADER_RESOURCE},
	}
	tex: ^d3d11.ITexture2D
	if host.device->CreateTexture2D(&desc, nil, &tex) < 0 || tex == nil {
		return false
	}
	srv: ^d3d11.IShaderResourceView
	if host.device->CreateShaderResourceView(tex, nil, &srv) < 0 || srv == nil {
		tex->Release()
		return false
	}
	handle := ui.d3d11_wrap_external_srv(backend, srv, i32(w), i32(h))
	if handle == ui.TEXTURE_INVALID {
		srv->Release()
		tex->Release()
		return false
	}

	vt.texture = tex
	vt.srv = srv
	vt.handle = handle
	vt.width = w
	vt.height = h
	vt.format = fmt_dxgi
	return true
}

video_texture_upload :: proc(vt: ^Video_Texture, host: ^platform.D3D11_Host, backend: ^ui.Renderer_Backend, frame: ^Decoded_Frame) -> (ui.Texture_Handle, bool) {
	if vt == nil || host == nil || backend == nil || frame == nil || frame.width == 0 || frame.height == 0 {
		return ui.TEXTURE_INVALID, false
	}

	if frame.lease != nil {
		if !ensure_slot(vt, host, backend, frame.width, frame.height, .B8G8R8A8_UNORM) {
			return ui.TEXTURE_INVALID, false
		}
		src_tex := ps_ff_display_texture(frame.lease)
		if src_tex == nil {
			return ui.TEXTURE_INVALID, false
		}
		host.ctx->CopyResource(vt.texture, src_tex)
		return vt.handle, true
	}

	row_pitch := frame.width * 4
	if len(frame.rgba) < int(row_pitch * frame.height) {
		return ui.TEXTURE_INVALID, false
	}
	if !ensure_slot(vt, host, backend, frame.width, frame.height, .R8G8B8A8_UNORM) {
		return ui.TEXTURE_INVALID, false
	}
	host.ctx->UpdateSubresource(vt.texture, 0, nil, raw_data(frame.rgba), row_pitch, 0)
	return vt.handle, true
}

video_texture_upload_d3d11_bgra :: proc(vt: ^Video_Texture, host: ^platform.D3D11_Host, backend: ^ui.Renderer_Backend, src_tex: ^d3d11.ITexture2D, w, h: u32) -> (ui.Texture_Handle, bool) {
	if vt == nil || host == nil || backend == nil || src_tex == nil || w == 0 || h == 0 {
		return ui.TEXTURE_INVALID, false
	}
	if !ensure_slot(vt, host, backend, w, h, .B8G8R8A8_UNORM) {
		return ui.TEXTURE_INVALID, false
	}
	host.ctx->CopyResource(vt.texture, src_tex)
	return vt.handle, true
}

video_texture_destroy :: proc(vt: ^Video_Texture, backend: ^ui.Renderer_Backend) {
	if vt == nil { return }
	if backend != nil && vt.handle != ui.TEXTURE_INVALID {
		ui.d3d11_unwrap_external_srv(backend, vt.handle)
	}
	if vt.srv != nil { vt.srv->Release() }
	if vt.texture != nil { vt.texture->Release() }
	vt^ = {}
}
