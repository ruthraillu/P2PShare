#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <d3d11.h>
#include <dwmapi.h>
#include <dxgi1_2.h>
#include <roapi.h>
#include <winstring.h>
#include <wrl/client.h>
#include <wrl/implements.h>
#include <windows.graphics.capture.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <stdio.h>
#include <stdint.h>
#include <atomic>
#include <mutex>
#include <vector>
#include <d3dcompiler.h>

using Microsoft::WRL::ComPtr;
namespace WGC = ABI::Windows::Graphics::Capture;
namespace WGD = ABI::Windows::Graphics::DirectX;
namespace WGD3D = ABI::Windows::Graphics::DirectX::Direct3D11;
using ABI::Windows::Foundation::ITypedEventHandler;

static constexpr int WGC_POOL_BUFFERS = 3;

static void write_err(char *err, int cap, const char *msg, HRESULT hr = S_OK) {
    if (!err || cap <= 0) return;
    if (hr != S_OK) {
        snprintf(err, cap, "%s (HRESULT 0x%08X)", msg, (unsigned)hr);
    } else {
        snprintf(err, cap, "%s", msg);
    }
    err[cap - 1] = 0;
}

static bool usable_capture_size(int w, int h) {
    return w >= 64 && h >= 64;
}

class ClosedHandler : public Microsoft::WRL::RuntimeClass<
    Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
    ITypedEventHandler<WGC::GraphicsCaptureItem*, IInspectable*>> {
public:
    explicit ClosedHandler(std::atomic<bool> *flag) : m_flag(flag) {}
    IFACEMETHODIMP Invoke(WGC::IGraphicsCaptureItem*, IInspectable*) override {
        if (m_flag) m_flag->store(true, std::memory_order_release);
        return S_OK;
    }
private:
    std::atomic<bool> *m_flag;
};

struct FrameDrainState {
    std::atomic<bool> closed{false};
    std::mutex pool_mu;
    std::mutex latest_mu;
    ComPtr<WGC::IDirect3D11CaptureFrame> latest_frame;
};

class FrameArrivedHandler : public Microsoft::WRL::RuntimeClass<
    Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
    ITypedEventHandler<WGC::Direct3D11CaptureFramePool*, IInspectable*>> {
public:
    explicit FrameArrivedHandler(FrameDrainState *state) : m_state(state) {}
    IFACEMETHODIMP Invoke(WGC::IDirect3D11CaptureFramePool *pool, IInspectable*) override {
        if (!m_state || !pool || m_state->closed.load(std::memory_order_acquire)) {
            return S_OK;
        }
        std::unique_lock<std::mutex> pool_lock(m_state->pool_mu, std::try_to_lock);
        if (!pool_lock.owns_lock()) {
            return S_OK;
        }
        ComPtr<WGC::IDirect3D11CaptureFrame> newest;
        for (int i = 0; i < 8; ++i) {
            ComPtr<WGC::IDirect3D11CaptureFrame> next;
            HRESULT hr = pool->TryGetNextFrame(&next);
            if (FAILED(hr) || !next) break;
            if (newest) {
                ComPtr<ABI::Windows::Foundation::IClosable> prev_c;
                if (SUCCEEDED(newest.As(&prev_c))) prev_c->Close();
            }
            newest = next;
        }
        if (newest) {
            std::lock_guard<std::mutex> latest_lock(m_state->latest_mu);
            if (m_state->latest_frame) {
                ComPtr<ABI::Windows::Foundation::IClosable> prev_c;
                if (SUCCEEDED(m_state->latest_frame.As(&prev_c))) prev_c->Close();
            }
            m_state->latest_frame = newest;
        }
        return S_OK;
    }
private:
    FrameDrainState *m_state;
};

struct WgcSession {
    ComPtr<ID3D11Device> device;
    ComPtr<ID3D11DeviceContext> ctx;

    // DXGI Desktop Duplication state (preferred on AMD to avoid WGC exclusive-fullscreen
    // freeze & disappearing hardware cursor; fallback for non-AMD monitors and fullscreen windows).
    bool use_dxgi = false;
    HMONITOR monitor = nullptr;
    RECT monitor_rect{};
    ComPtr<IDXGIOutputDuplication> dupl;
    int dupl_lost_retries = 0;
    std::atomic<bool> show_cursor{true};

    // GPU cursor composite state for DXGI Desktop Duplication (avoids GDI GetDC pipeline stalls).
    bool cursor_visible = false;
    bool cursor_has_shape = false;
    int cursor_x = 0;
    int cursor_y = 0;
    int cursor_w = 0;
    int cursor_h = 0;
    int cursor_mode = 0; // 0 = COLOR, 1 = MONOCHROME, 2 = MASKED_COLOR
    std::vector<uint8_t> cursor_shape_buf;
    std::vector<uint8_t> cursor_rgba_buf;
    ComPtr<ID3D11Texture2D> cursor_tex;
    ComPtr<ID3D11ShaderResourceView> cursor_srv;
    ComPtr<ID3D11Texture2D> cursor_bg;
    ComPtr<ID3D11ShaderResourceView> cursor_bg_srv;
    ComPtr<ID3D11VertexShader> cursor_vs;
    ComPtr<ID3D11PixelShader> cursor_ps;
    ComPtr<ID3D11Buffer> cursor_cb;
    bool cursor_gpu_init_tried = false;
    bool cursor_gpu_ready = false;

    // WGC state (used for window capture and monitor capture on non-AMD GPUs).
    ComPtr<WGD3D::IDirect3DDevice> graphics_device;
    ComPtr<WGC::IGraphicsCaptureItem> item;
    ComPtr<WGC::IDirect3D11CaptureFramePool> pool;
    ComPtr<WGC::IGraphicsCaptureSession> session;
    ComPtr<ClosedHandler> closed_handler;
    ComPtr<FrameArrivedHandler> frame_handler;
    EventRegistrationToken closed_token{};
    EventRegistrationToken frame_token{};
    FrameDrainState drain;
    ABI::Windows::Graphics::SizeInt32 pool_size{};

    ComPtr<ID3D11Texture2D> gpu_copy;
    ComPtr<ID3D11RenderTargetView> gpu_copy_rtv;
    int copy_w = 0;
    int copy_h = 0;
    bool copy_gdi_compat = false;

    // Window capture lifecycle and safe foreground-only exclusive-fullscreen DXGI fallback.
    bool is_window = false;
    HWND target_hwnd = nullptr;
    bool paused_pending = false;
    bool closed_event_seen = false;
    int64_t hidden_since_ms = 0;
    int64_t restore_ready_ms = 0;
    int64_t last_probe_ms = 0;
    int64_t opened_ms = 0;
    uint64_t frame_count = 0;
    bool saw_non_black = false;
    int64_t black_since_ms = 0;
    int64_t last_black_probe_ms = 0;
    ComPtr<ID3D11Texture2D> black_probe;
    bool fullscreen_dxgi_fallback = false;
};

static int64_t now_ms() {
    return (int64_t)GetTickCount64();
}

static bool rect_covers_monitor(const RECT &w, const RECT &m) {
    constexpr int TOL = 2;
    if ((m.right - m.left) < 64 || (m.bottom - m.top) < 64) return false;
    return w.left <= m.left + TOL && w.top <= m.top + TOL &&
           w.right >= m.right - TOL && w.bottom >= m.bottom - TOL;
}

static HMONITOR foreground_fullscreen_monitor(HWND hwnd) {
    if (!hwnd || !IsWindow(hwnd) || IsIconic(hwnd)) return nullptr;
    if (GetForegroundWindow() != hwnd) return nullptr;
    HMONITOR mon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONULL);
    if (!mon) return nullptr;
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(mon, &info)) return nullptr;
    RECT wr{};
    if (!GetWindowRect(hwnd, &wr)) return nullptr;
    return rect_covers_monitor(wr, info.rcMonitor) ? mon : nullptr;
}

static bool window_is_hidden_or_cloaked(HWND hwnd) {
    if (!hwnd || !IsWindow(hwnd)) return true;
    if (!IsWindowVisible(hwnd)) return true;
    DWORD cloaked = 0;
    if (SUCCEEDED(DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) && cloaked != 0) return true;
    return false;
}

static bool window_usable_for_capture(HWND hwnd) {
    if (!hwnd || !IsWindow(hwnd) || IsIconic(hwnd) || window_is_hidden_or_cloaked(hwnd)) return false;
    RECT wr{};
    if (!GetWindowRect(hwnd, &wr)) return false;
    int w = wr.right > wr.left ? (wr.right - wr.left) : 0;
    int h = wr.bottom > wr.top ? (wr.bottom - wr.top) : 0;
    return usable_capture_size(w, h);
}

static int probe_non_black_samples(WgcSession *s, ID3D11Texture2D *tex, int w, int h) {
    static constexpr int COORDS[16][2] = {
        {8, 8}, {36, 8}, {64, 8}, {92, 8},
        {8, 36}, {36, 36}, {64, 36}, {92, 36},
        {8, 64}, {36, 64}, {64, 64}, {92, 64},
        {8, 92}, {36, 92}, {64, 92}, {92, 92},
    };
    if (!s || !s->device || !s->ctx || !tex || !usable_capture_size(w, h)) return -1;
    if (!s->black_probe) {
        D3D11_TEXTURE2D_DESC desc{};
        desc.Width = 16;
        desc.Height = 1;
        desc.MipLevels = 1;
        desc.ArraySize = 1;
        desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        desc.SampleDesc.Count = 1;
        desc.Usage = D3D11_USAGE_STAGING;
        desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        if (FAILED(s->device->CreateTexture2D(&desc, nullptr, &s->black_probe)) || !s->black_probe) {
            return -1;
        }
    }
    for (int i = 0; i < 16; ++i) {
        UINT x = (UINT)(((uint64_t)w * (uint64_t)COORDS[i][0]) / 100);
        UINT y = (UINT)(((uint64_t)h * (uint64_t)COORDS[i][1]) / 100);
        if (x >= (UINT)w) x = (UINT)(w - 1);
        if (y >= (UINT)h) y = (UINT)(h - 1);
        D3D11_BOX box{x, y, 0, x + 1, y + 1, 1};
        s->ctx->CopySubresourceRegion(s->black_probe.Get(), 0, (UINT)i, 0, 0, tex, 0, &box);
    }
    D3D11_MAPPED_SUBRESOURCE mapped{};
    if (FAILED(s->ctx->Map(s->black_probe.Get(), 0, D3D11_MAP_READ, 0, &mapped)) || !mapped.pData) {
        return -1;
    }
    const uint8_t *px = (const uint8_t *)mapped.pData;
    int non_black = 0;
    for (int i = 0; i < 16; ++i) {
        if (px[i * 4 + 0] > 4 || px[i * 4 + 1] > 4 || px[i * 4 + 2] > 4) {
            non_black += 1;
        }
    }
    s->ctx->Unmap(s->black_probe.Get(), 0);
    return non_black;
}

static void release_wgc_objects(WgcSession *s) {
    if (!s) return;
    s->drain.closed.store(true, std::memory_order_release);
    {
        std::lock_guard<std::mutex> pool_lock(s->drain.pool_mu);
        std::lock_guard<std::mutex> latest_lock(s->drain.latest_mu);
        if (s->drain.latest_frame) {
            ComPtr<ABI::Windows::Foundation::IClosable> fc;
            if (SUCCEEDED(s->drain.latest_frame.As(&fc))) fc->Close();
            s->drain.latest_frame.Reset();
        }
        if (s->item && s->closed_token.value != 0) {
            s->item->remove_Closed(s->closed_token);
            s->closed_token.value = 0;
        }
        if (s->pool && s->frame_token.value != 0) {
            s->pool->remove_FrameArrived(s->frame_token);
            s->frame_token.value = 0;
        }
        if (s->session) {
            ComPtr<ABI::Windows::Foundation::IClosable> c;
            if (SUCCEEDED(s->session.As(&c))) c->Close();
            s->session.Reset();
        }
        if (s->pool) {
            ComPtr<ABI::Windows::Foundation::IClosable> c;
            if (SUCCEEDED(s->pool.As(&c))) c->Close();
            s->pool.Reset();
        }
    }
    s->item.Reset();
    s->closed_handler.Reset();
    s->frame_handler.Reset();
    s->graphics_device.Reset();
    s->pool_size = {};
    s->drain.closed.store(false, std::memory_order_release);
}

static HRESULT make_hstring_ref(const wchar_t *s, HSTRING *out, HSTRING_HEADER *hdr) {
    return WindowsCreateStringReference(s, (UINT32)wcslen(s), hdr, out);
}

static UINT device_vendor_id(ID3D11Device *device) {
    if (!device) return 0;
    ComPtr<IDXGIDevice> dxgi_dev;
    if (FAILED(device->QueryInterface(IID_PPV_ARGS(&dxgi_dev))) || !dxgi_dev) return 0;
    ComPtr<IDXGIAdapter> adapter;
    if (FAILED(dxgi_dev->GetAdapter(&adapter)) || !adapter) return 0;
    DXGI_ADAPTER_DESC desc{};
    if (FAILED(adapter->GetDesc(&desc))) return 0;
    return desc.VendorId;
}

static void reset_dxgi_cursor_state(WgcSession *s) {
    if (!s) return;
    s->cursor_visible = false;
    s->cursor_has_shape = false;
}

static bool init_dxgi_duplication(WgcSession *s) {
    if (!s || !s->device || !s->monitor) return false;
    s->dupl.Reset();
    reset_dxgi_cursor_state(s);

    ComPtr<IDXGIDevice> dxgi_dev;
    if (FAILED(s->device.As(&dxgi_dev)) || !dxgi_dev) return false;

    ComPtr<IDXGIAdapter> adapter;
    if (FAILED(dxgi_dev->GetAdapter(&adapter)) || !adapter) return false;

    for (UINT i = 0; i < 16; ++i) {
        ComPtr<IDXGIOutput> output;
        if (FAILED(adapter->EnumOutputs(i, &output)) || !output) break;
        DXGI_OUTPUT_DESC desc{};
        if (FAILED(output->GetDesc(&desc))) continue;
        if (desc.Monitor != s->monitor) continue;

        ComPtr<IDXGIOutput1> output1;
        if (FAILED(output.As(&output1)) || !output1) return false;

        ComPtr<IDXGIOutputDuplication> dupl;
        HRESULT hr = output1->DuplicateOutput(s->device.Get(), &dupl);
        if (FAILED(hr) || !dupl) return false;

        s->dupl = dupl;
        s->monitor_rect = desc.DesktopCoordinates;
        s->use_dxgi = true;
        return true;
    }
    return false;
}

static bool ensure_gpu_copy(WgcSession *s, int w, int h, bool gdi_compat) {
    if (s->gpu_copy && s->copy_w == w && s->copy_h == h && s->copy_gdi_compat == gdi_compat) {
        return true;
    }
    D3D11_TEXTURE2D_DESC dst_desc{};
    dst_desc.Width = (UINT)w;
    dst_desc.Height = (UINT)h;
    dst_desc.MipLevels = 1;
    dst_desc.ArraySize = 1;
    dst_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    dst_desc.SampleDesc.Count = 1;
    dst_desc.Usage = D3D11_USAGE_DEFAULT;
    dst_desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET;
    dst_desc.MiscFlags = gdi_compat ? D3D11_RESOURCE_MISC_GDI_COMPATIBLE : 0;
    s->gpu_copy_rtv.Reset();
    s->gpu_copy.Reset();
    if (FAILED(s->device->CreateTexture2D(&dst_desc, nullptr, &s->gpu_copy))) {
        return false;
    }
    (void)s->device->CreateRenderTargetView(s->gpu_copy.Get(), nullptr, &s->gpu_copy_rtv);
    s->copy_w = w;
    s->copy_h = h;
    s->copy_gdi_compat = gdi_compat;
    return true;
}

struct CursorCB {
    float src_x0;
    float src_y0;
    float copy_w;
    float copy_h;
    int32_t mode;
    int32_t _pad[3];
};

static bool ensure_cursor_gpu_pipeline(WgcSession *s) {
    if (s->cursor_gpu_init_tried) return s->cursor_gpu_ready;
    s->cursor_gpu_init_tried = true;

    // Load d3dcompiler_47.dll dynamically to avoid adding a link-time dependency.
    HMODULE mod = LoadLibraryW(L"d3dcompiler_47.dll");
    if (!mod) return false;
    auto compile_fn = (pD3DCompile)GetProcAddress(mod, "D3DCompile");
    if (!compile_fn) return false;

    static const char *VS_SRC =
        "struct VSOut { float4 pos : SV_POSITION; float2 uv : TEXCOORD0; };"
        "VSOut main(uint id : SV_VertexID) {"
        "  VSOut o;"
        "  float2 uv = float2((id << 1) & 2, id & 2);"
        "  o.uv = uv;"
        "  o.pos = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);"
        "  return o;"
        "}";

    static const char *PS_SRC =
        "Texture2D<float4> bg_tex : register(t0);"
        "Texture2D<float4> cur_tex : register(t1);"
        "cbuffer CursorCB : register(b0) {"
        "  float src_x0; float src_y0; float copy_w; float copy_h;"
        "  int mode; int3 _pad;"
        "};"
        "float4 main(float4 pos : SV_POSITION, float2 uv : TEXCOORD0) : SV_TARGET {"
        "  int2 p = int2(floor(float2(src_x0, src_y0) + uv * float2(copy_w, copy_h)));"
        "  float4 bg = bg_tex.Load(int3(p, 0));"
        "  float4 cur = cur_tex.Load(int3(p, 0));"
        "  if (mode == 0) {"
        "    return float4(lerp(bg.rgb, cur.rgb, cur.a), 1.0);"
        "  } else if (mode == 1) {"
        "    float and_v = cur.r;"
        "    float xor_v = cur.g;"
        "    float3 rgb = (bg.rgb * and_v) + xor_v - 2.0 * (bg.rgb * and_v * xor_v);"
        "    return float4(rgb, 1.0);"
        "  } else {"
        "    if (cur.a < 0.5) return float4(cur.rgb, 1.0);"
        "    uint3 a = uint3(round(bg.rgb * 255.0));"
        "    uint3 b = uint3(round(cur.rgb * 255.0));"
        "    return float4(float3(a ^ b) / 255.0, 1.0);"
        "  }"
        "}";

    ComPtr<ID3DBlob> vs_blob, ps_blob;
    if (FAILED(compile_fn(VS_SRC, strlen(VS_SRC), nullptr, nullptr, nullptr, "main", "vs_4_0", 0, 0, &vs_blob, nullptr)) || !vs_blob) {
        return false;
    }
    if (FAILED(compile_fn(PS_SRC, strlen(PS_SRC), nullptr, nullptr, nullptr, "main", "ps_4_0", 0, 0, &ps_blob, nullptr)) || !ps_blob) {
        return false;
    }
    if (FAILED(s->device->CreateVertexShader(vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), nullptr, &s->cursor_vs))) {
        return false;
    }
    if (FAILED(s->device->CreatePixelShader(ps_blob->GetBufferPointer(), ps_blob->GetBufferSize(), nullptr, &s->cursor_ps))) {
        return false;
    }

    D3D11_BUFFER_DESC cb_desc{};
    cb_desc.ByteWidth = sizeof(CursorCB);
    cb_desc.Usage = D3D11_USAGE_DEFAULT;
    cb_desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    if (FAILED(s->device->CreateBuffer(&cb_desc, nullptr, &s->cursor_cb))) {
        return false;
    }

    s->cursor_gpu_ready = true;
    return true;
}

static bool update_dxgi_cursor_shape(WgcSession *s, UINT shape_bytes) {
    if (!s || !s->dupl || shape_bytes == 0 || shape_bytes > (16u * 1024u * 1024u)) return false;
    if (s->cursor_shape_buf.size() < shape_bytes) {
        s->cursor_shape_buf.resize(shape_bytes);
    }
    UINT req_size = 0;
    DXGI_OUTDUPL_POINTER_SHAPE_INFO shape_info{};
    HRESULT hr = s->dupl->GetFramePointerShape(shape_bytes, s->cursor_shape_buf.data(), &req_size, &shape_info);
    if (FAILED(hr) || shape_info.Width == 0 || shape_info.Height == 0) {
        return false;
    }

    int cw = (int)shape_info.Width;
    int ch = (int)shape_info.Height;
    int mode = 0;
    if (shape_info.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MONOCHROME) {
        ch /= 2;
        mode = 1;
    } else if (shape_info.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_MASKED_COLOR) {
        mode = 2;
    } else if (shape_info.Type == DXGI_OUTDUPL_POINTER_SHAPE_TYPE_COLOR) {
        mode = 0;
    } else {
        return false;
    }
    if (cw <= 0 || ch <= 0 || cw > 1024 || ch > 1024) return false;

    const size_t rgba_bytes = (size_t)cw * (size_t)ch * 4u;
    if (s->cursor_rgba_buf.size() < rgba_bytes) {
        s->cursor_rgba_buf.resize(rgba_bytes);
    }

    const uint8_t *src = s->cursor_shape_buf.data();
    uint8_t *dst = s->cursor_rgba_buf.data();
    if (mode == 1) {
        const size_t pitch = shape_info.Pitch;
        if (pitch * (size_t)(ch * 2) > req_size) return false;
        for (int y = 0; y < ch; ++y) {
            const uint8_t *and_row = src + (size_t)y * pitch;
            const uint8_t *xor_row = src + (size_t)(y + ch) * pitch;
            uint8_t *out_row = dst + (size_t)y * (size_t)cw * 4u;
            for (int x = 0; x < cw; ++x) {
                uint8_t mask = (uint8_t)(0x80u >> (x & 7));
                uint8_t and_v = (and_row[x >> 3] & mask) ? 255u : 0u;
                uint8_t xor_v = (xor_row[x >> 3] & mask) ? 255u : 0u;
                // BGRA layout: r=and_v (byte 2), g=xor_v (byte 1)
                out_row[x * 4 + 0] = 0;
                out_row[x * 4 + 1] = xor_v;
                out_row[x * 4 + 2] = and_v;
                out_row[x * 4 + 3] = 255;
            }
        }
    } else {
        const size_t row_bytes = (size_t)cw * 4u;
        const size_t pitch = shape_info.Pitch;
        if (pitch < row_bytes || pitch * (size_t)ch > req_size) return false;
        for (int y = 0; y < ch; ++y) {
            memcpy(dst + (size_t)y * row_bytes, src + (size_t)y * pitch, row_bytes);
        }
    }

    if (!s->cursor_tex || s->cursor_w != cw || s->cursor_h != ch) {
        s->cursor_srv.Reset();
        s->cursor_tex.Reset();
        s->cursor_bg_srv.Reset();
        s->cursor_bg.Reset();

        D3D11_TEXTURE2D_DESC td{};
        td.Width = (UINT)cw;
        td.Height = (UINT)ch;
        td.MipLevels = 1;
        td.ArraySize = 1;
        td.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        td.SampleDesc.Count = 1;
        td.Usage = D3D11_USAGE_DEFAULT;
        td.BindFlags = D3D11_BIND_SHADER_RESOURCE;

        D3D11_SUBRESOURCE_DATA init_data{};
        init_data.pSysMem = dst;
        init_data.SysMemPitch = (UINT)(cw * 4);
        if (FAILED(s->device->CreateTexture2D(&td, &init_data, &s->cursor_tex))) return false;
        if (FAILED(s->device->CreateShaderResourceView(s->cursor_tex.Get(), nullptr, &s->cursor_srv))) return false;
        if (FAILED(s->device->CreateTexture2D(&td, nullptr, &s->cursor_bg))) return false;
        if (FAILED(s->device->CreateShaderResourceView(s->cursor_bg.Get(), nullptr, &s->cursor_bg_srv))) return false;
    } else {
        s->ctx->UpdateSubresource(s->cursor_tex.Get(), 0, nullptr, dst, (UINT)(cw * 4), 0);
    }

    s->cursor_w = cw;
    s->cursor_h = ch;
    s->cursor_mode = mode;
    s->cursor_has_shape = true;
    return true;
}

static void draw_cursor_gpu(WgcSession *s, int w, int h) {
    if (!s || !s->show_cursor.load(std::memory_order_acquire)) return;
    if (!s->cursor_visible || !s->cursor_has_shape || !s->gpu_copy || !s->gpu_copy_rtv) return;
    if (!s->cursor_srv || !s->cursor_bg || !s->cursor_bg_srv) return;
    if (!ensure_cursor_gpu_pipeline(s)) return;

    int cx = s->cursor_x;
    int cy = s->cursor_y;
    int dst_x0 = cx < 0 ? 0 : cx;
    int dst_y0 = cy < 0 ? 0 : cy;
    int dst_x1 = (cx + s->cursor_w) > w ? w : (cx + s->cursor_w);
    int dst_y1 = (cy + s->cursor_h) > h ? h : (cy + s->cursor_h);
    if (dst_x0 >= dst_x1 || dst_y0 >= dst_y1) return;

    int src_x0 = dst_x0 - cx;
    int src_y0 = dst_y0 - cy;
    int copy_w = dst_x1 - dst_x0;
    int copy_h = dst_y1 - dst_y0;

    D3D11_BOX box{(UINT)dst_x0, (UINT)dst_y0, 0, (UINT)dst_x1, (UINT)dst_y1, 1};
    s->ctx->CopySubresourceRegion(s->cursor_bg.Get(), 0, (UINT)src_x0, (UINT)src_y0, 0, s->gpu_copy.Get(), 0, &box);

    CursorCB cb{};
    cb.src_x0 = (float)src_x0;
    cb.src_y0 = (float)src_y0;
    cb.copy_w = (float)copy_w;
    cb.copy_h = (float)copy_h;
    cb.mode = s->cursor_mode;
    s->ctx->UpdateSubresource(s->cursor_cb.Get(), 0, nullptr, &cb, 0, 0);

    D3D11_VIEWPORT vp{};
    vp.TopLeftX = (float)dst_x0;
    vp.TopLeftY = (float)dst_y0;
    vp.Width = (float)copy_w;
    vp.Height = (float)copy_h;
    vp.MinDepth = 0.0f;
    vp.MaxDepth = 1.0f;

    ID3D11RenderTargetView *rtv = s->gpu_copy_rtv.Get();
    ID3D11ShaderResourceView *srvs[2] = {s->cursor_bg_srv.Get(), s->cursor_srv.Get()};
    ID3D11Buffer *cbuf = s->cursor_cb.Get();

    s->ctx->IASetInputLayout(nullptr);
    s->ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    s->ctx->VSSetShader(s->cursor_vs.Get(), nullptr, 0);
    s->ctx->PSSetShader(s->cursor_ps.Get(), nullptr, 0);
    s->ctx->PSSetConstantBuffers(0, 1, &cbuf);
    s->ctx->PSSetShaderResources(0, 2, srvs);
    s->ctx->RSSetViewports(1, &vp);
    s->ctx->RSSetState(nullptr);
    s->ctx->OMSetBlendState(nullptr, nullptr, 0xFFFFFFFFu);
    s->ctx->OMSetDepthStencilState(nullptr, 0);
    s->ctx->OMSetRenderTargets(1, &rtv, nullptr);
    s->ctx->Draw(3, 0);

    ID3D11ShaderResourceView *null_srvs[2] = {nullptr, nullptr};
    ID3D11RenderTargetView *null_rtv = nullptr;
    s->ctx->PSSetShaderResources(0, 2, null_srvs);
    s->ctx->OMSetRenderTargets(1, &null_rtv, nullptr);
}

static bool init_wgc_capture(WgcSession *s, bool is_monitor, void *handle, int show_cursor, char *err, int cap, bool *out_unusable_size = nullptr, bool *out_access_denied = nullptr) {
    if (out_unusable_size) *out_unusable_size = false;
    if (out_access_denied) *out_access_denied = false;
    HRESULT hr = RoInitialize(RO_INIT_MULTITHREADED);
    if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) {
        write_err(err, cap, "RoInitialize failed", hr);
        return false;
    }

    HSTRING item_cls = nullptr;
    HSTRING_HEADER item_hdr{};
    hr = make_hstring_ref(RuntimeClass_Windows_Graphics_Capture_GraphicsCaptureItem, &item_cls, &item_hdr);
    if (FAILED(hr)) { write_err(err, cap, "WGC runtime class init failed", hr); return false; }

    ComPtr<IGraphicsCaptureItemInterop> interop;
    hr = RoGetActivationFactory(item_cls, IID_PPV_ARGS(&interop));
    if (FAILED(hr)) { write_err(err, cap, "IGraphicsCaptureItemInterop unavailable", hr); return false; }

    if (is_monitor) {
        hr = interop->CreateForMonitor((HMONITOR)handle, IID_PPV_ARGS(&s->item));
    } else {
        hr = interop->CreateForWindow((HWND)handle, IID_PPV_ARGS(&s->item));
    }
    if (FAILED(hr) || !s->item) {
        if (out_access_denied && hr == E_ACCESSDENIED) *out_access_denied = true;
        write_err(err, cap, "CreateForMonitor/Window failed", hr);
        return false;
    }

    hr = s->item->get_Size(&s->pool_size);
    if (FAILED(hr) || !usable_capture_size(s->pool_size.Width, s->pool_size.Height)) {
        if (out_unusable_size) *out_unusable_size = true;
        s->item.Reset();
        write_err(err, cap, "Capture target has unusable size", hr);
        return false;
    }

    ComPtr<IDXGIDevice> dxgi;
    hr = s->device->QueryInterface(IID_PPV_ARGS(&dxgi));
    if (FAILED(hr)) { write_err(err, cap, "IDXGIDevice query failed", hr); return false; }

    ComPtr<IInspectable> insp;
    hr = CreateDirect3D11DeviceFromDXGIDevice(dxgi.Get(), &insp);
    if (FAILED(hr) || FAILED(insp.As(&s->graphics_device))) {
        write_err(err, cap, "CreateDirect3D11DeviceFromDXGIDevice failed", hr);
        return false;
    }

    HSTRING pool_cls = nullptr;
    HSTRING_HEADER pool_hdr{};
    hr = make_hstring_ref(RuntimeClass_Windows_Graphics_Capture_Direct3D11CaptureFramePool, &pool_cls, &pool_hdr);
    if (FAILED(hr)) { write_err(err, cap, "FramePool runtime class failed", hr); return false; }

    ComPtr<WGC::IDirect3D11CaptureFramePoolStatics2> statics2;
    hr = RoGetActivationFactory(pool_cls, IID_PPV_ARGS(&statics2));
    if (FAILED(hr)) { write_err(err, cap, "Direct3D11CaptureFramePoolStatics2 unavailable", hr); return false; }

    hr = statics2->CreateFreeThreaded(
        s->graphics_device.Get(),
        WGD::DirectXPixelFormat_B8G8R8A8UIntNormalized,
        WGC_POOL_BUFFERS,
        s->pool_size,
        &s->pool);
    if (FAILED(hr) || !s->pool) {
        write_err(err, cap, "CreateFreeThreaded failed", hr);
        return false;
    }

    s->closed_handler = Microsoft::WRL::Make<ClosedHandler>(&s->drain.closed);
    (void)s->item->add_Closed(s->closed_handler.Get(), &s->closed_token);

    s->frame_handler = Microsoft::WRL::Make<FrameArrivedHandler>(&s->drain);
    (void)s->pool->add_FrameArrived(s->frame_handler.Get(), &s->frame_token);

    hr = s->pool->CreateCaptureSession(s->item.Get(), &s->session);
    if (FAILED(hr) || !s->session) {
        write_err(err, cap, "CreateCaptureSession failed", hr);
        return false;
    }

    ComPtr<WGC::IGraphicsCaptureSession2> session2;
    if (SUCCEEDED(s->session.As(&session2))) {
        session2->put_IsCursorCaptureEnabled(show_cursor ? TRUE : FALSE);
    }

    ComPtr<WGC::IGraphicsCaptureSession3> session3;
    if (SUCCEEDED(s->session.As(&session3))) {
        session3->put_IsBorderRequired(FALSE);
    }

#ifdef __ABI_Windows_Graphics_Capture_IGraphicsCaptureSession5_INTERFACE_DEFINED__
    ComPtr<WGC::IGraphicsCaptureSession5> session5;
    if (SUCCEEDED(s->session.As(&session5))) {
        ABI::Windows::Foundation::TimeSpan interval{};
        interval.Duration = 166667; // ~60 Hz cap to avoid saturating low-end GPUs
        session5->put_MinUpdateInterval(interval);
    }
#endif

    hr = s->session->StartCapture();
    if (FAILED(hr)) {
        write_err(err, cap, "StartCapture failed", hr);
        return false;
    }

    return true;
}

static WgcSession *open_item(ID3D11Device *d3d_device, bool is_monitor, void *handle, int show_cursor, char *err, int cap) {
    if (!d3d_device || !handle) {
        write_err(err, cap, "Null D3D11 device or capture handle");
        return nullptr;
    }

    auto *s = new WgcSession();
    s->device = d3d_device;
    d3d_device->GetImmediateContext(&s->ctx);
    s->show_cursor.store(show_cursor != 0, std::memory_order_release);

    if (is_monitor) {
        s->monitor = (HMONITOR)handle;
        // AMD GPUs suffer from disappearing local hardware cursors under WGC monitor capture,
        // whereas NVIDIA + Win11 24H2 can hide the local cursor under DXGI DuplicateOutput.
        bool prefer_dxgi = (device_vendor_id(d3d_device) == 0x1002);
        if (prefer_dxgi) {
            if (init_dxgi_duplication(s)) {
                return s;
            }
            if (!init_wgc_capture(s, true, handle, show_cursor, err, cap)) {
                delete s;
                return nullptr;
            }
            return s;
        }
        if (init_wgc_capture(s, true, handle, show_cursor, err, cap)) {
            return s;
        }
        if (init_dxgi_duplication(s)) {
            if (err && cap > 0) err[0] = 0;
            return s;
        }
        delete s;
        return nullptr;
    }

    s->is_window = true;
    s->target_hwnd = (HWND)handle;
    s->opened_ms = now_ms();
    if (!IsWindow(s->target_hwnd)) {
        write_err(err, cap, "Selected window is no longer open");
        delete s;
        return nullptr;
    }
    if (IsIconic(s->target_hwnd) || !window_usable_for_capture(s->target_hwnd)) {
        s->paused_pending = true;
        return s;
    }
    bool unusable_size = false;
    bool access_denied = false;
    if (!init_wgc_capture(s, false, handle, show_cursor, err, cap, &unusable_size, &access_denied)) {
        if (!access_denied && unusable_size) {
            release_wgc_objects(s);
            s->paused_pending = true;
            return s;
        }
        delete s;
        return nullptr;
    }
    return s;
}

extern "C" WgcSession *ps_wgc_open_monitor(ID3D11Device *device, HMONITOR monitor, int show_cursor, char *err, int cap) {
    return open_item(device, true, (void *)monitor, show_cursor, err, cap);
}

extern "C" WgcSession *ps_wgc_open_window(ID3D11Device *device, HWND hwnd, int show_cursor, char *err, int cap) {
    return open_item(device, false, (void *)hwnd, show_cursor, err, cap);
}

extern "C" int ps_wgc_set_cursor(WgcSession *s, int show_cursor) {
    if (!s) return -1;
    s->show_cursor.store(show_cursor != 0, std::memory_order_release);
    if (s->use_dxgi) return 0;
    if (!s->session) return -1;
    ComPtr<WGC::IGraphicsCaptureSession2> session2;
    if (SUCCEEDED(s->session.As(&session2))) {
        return SUCCEEDED(session2->put_IsCursorCaptureEnabled(show_cursor ? TRUE : FALSE)) ? 0 : -1;
    }
    return -1;
}

static int poll_dxgi_frame(
    WgcSession *s,
    ID3D11Texture2D **out_tex,
    int *out_w,
    int *out_h,
    int64_t *out_qpc,
    int *closed
) {
    if (!s->dupl) {
        if (!init_dxgi_duplication(s)) {
            s->dupl_lost_retries += 1;
            if (s->dupl_lost_retries > 20) {
                if (s->fullscreen_dxgi_fallback) {
                    // Never fall back to monitor-wide WGC when capturing a window/group.
                    s->dupl.Reset();
                    s->use_dxgi = false;
                    s->fullscreen_dxgi_fallback = false;
                    s->paused_pending = true;
                    s->restore_ready_ms = 0;
                    s->dupl_lost_retries = 0;
                    return 0;
                }
                // Fall back to WGC if DXGI duplication cannot be re-acquired.
                s->use_dxgi = false;
                char err[128]{};
                if (!init_wgc_capture(s, true, (void *)s->monitor, s->show_cursor.load() ? 1 : 0, err, sizeof(err))) {
                    if (closed) *closed = 1;
                    return -1;
                }
            }
            return 0;
        }
        s->dupl_lost_retries = 0;
    }

    DXGI_OUTDUPL_FRAME_INFO info{};
    ComPtr<IDXGIResource> desktop_res;
    HRESULT hr = s->dupl->AcquireNextFrame(0, &info, &desktop_res);
    if (hr == DXGI_ERROR_WAIT_TIMEOUT) {
        return 0;
    }
    if (hr == DXGI_ERROR_ACCESS_LOST || hr == DXGI_ERROR_INVALID_CALL) {
        s->dupl.Reset();
        return 0;
    }
    if (FAILED(hr) || !desktop_res) {
        s->dupl.Reset();
        return 0;
    }

    if (info.LastMouseUpdateTime.QuadPart != 0) {
        s->cursor_visible = (info.PointerPosition.Visible != FALSE);
        s->cursor_x = info.PointerPosition.Position.x;
        s->cursor_y = info.PointerPosition.Position.y;
    }
    if (info.PointerShapeBufferSize > 0) {
        (void)update_dxgi_cursor_shape(s, info.PointerShapeBufferSize);
    }

    ComPtr<ID3D11Texture2D> src_tex;
    hr = desktop_res.As(&src_tex);
    if (FAILED(hr) || !src_tex) {
        s->dupl->ReleaseFrame();
        return 0;
    }

    D3D11_TEXTURE2D_DESC desc{};
    src_tex->GetDesc(&desc);
    int w = (int)desc.Width;
    int h = (int)desc.Height;
    if (!usable_capture_size(w, h)) {
        s->dupl->ReleaseFrame();
        return 0;
    }

    if (!ensure_gpu_copy(s, w, h, false)) {
        s->dupl->ReleaseFrame();
        return -1;
    }

    s->ctx->CopyResource(s->gpu_copy.Get(), src_tex.Get());
    s->dupl->ReleaseFrame();

    draw_cursor_gpu(s, w, h);

    if (out_qpc) {
        LARGE_INTEGER now{};
        QueryPerformanceCounter(&now);
        *out_qpc = now.QuadPart;
    }
    if (out_w) *out_w = w;
    if (out_h) *out_h = h;
    if (out_tex) {
        *out_tex = s->gpu_copy.Get();
        s->gpu_copy->AddRef();
    }
    return 1;
}

extern "C" int ps_wgc_poll_frame(
    WgcSession *s,
    ID3D11Texture2D **out_tex,
    int *out_w,
    int *out_h,
    int64_t *out_qpc,
    int *closed
) {
    if (closed) *closed = 0;
    if (!s) return -1;

    if (s->is_window) {
        if (!IsWindow(s->target_hwnd)) {
            if (closed) *closed = 1;
            return 0;
        }
        if (s->drain.closed.load(std::memory_order_acquire)) {
            s->closed_event_seen = true;
        }
        if (window_is_hidden_or_cloaked(s->target_hwnd)) {
            int64_t t = now_ms();
            if (s->hidden_since_ms == 0) {
                s->hidden_since_ms = t;
            }
            // If WGC already fired Closed on a now-hidden/cloaked window, or the window stays
            // hidden/cloaked past the brief mode-switch grace period, treat the target as closed.
            if ((s->closed_event_seen && (t - s->hidden_since_ms) >= 500) || (t - s->hidden_since_ms) >= 2500) {
                if (closed) *closed = 1;
                return 0;
            }
            if (!s->paused_pending) {
                release_wgc_objects(s);
                s->dupl.Reset();
                s->use_dxgi = false;
                s->fullscreen_dxgi_fallback = false;
                s->paused_pending = true;
                s->restore_ready_ms = 0;
            }
            return 0;
        } else {
            s->hidden_since_ms = 0;
        }
        if (s->fullscreen_dxgi_fallback) {
            HMONITOR mon = foreground_fullscreen_monitor(s->target_hwnd);
            if (!mon) {
                // Target left foreground fullscreen: immediately stop DXGI so desktop is never leaked.
                s->dupl.Reset();
                s->use_dxgi = false;
                s->fullscreen_dxgi_fallback = false;
                s->paused_pending = true;
                s->restore_ready_ms = 0;
                s->dupl_lost_retries = 0;
                return 0;
            }
            s->monitor = mon;
            return poll_dxgi_frame(s, out_tex, out_w, out_h, out_qpc, closed);
        }
        if (!s->paused_pending && (IsIconic(s->target_hwnd) || s->drain.closed.load(std::memory_order_acquire))) {
            release_wgc_objects(s);
            s->paused_pending = true;
            s->restore_ready_ms = 0;
            return 0;
        }
        if (s->paused_pending) {
            if (!window_usable_for_capture(s->target_hwnd)) {
                s->restore_ready_ms = 0;
                return 0;
            }
            int64_t t = now_ms();
            if (s->restore_ready_ms == 0) {
                s->restore_ready_ms = t;
                return 0;
            }
            if ((t - s->restore_ready_ms) < 200) {
                return 0;
            }
            if (s->last_probe_ms != 0 && (t - s->last_probe_ms) < 200) {
                return 0;
            }
            s->last_probe_ms = t;
            char err[256]{};
            bool unusable_size = false;
            bool access_denied = false;
            if (init_wgc_capture(s, false, (void *)s->target_hwnd, s->show_cursor.load(std::memory_order_acquire) ? 1 : 0, err, sizeof(err), &unusable_size, &access_denied)) {
                s->paused_pending = false;
                s->closed_event_seen = false;
                s->hidden_since_ms = 0;
                s->restore_ready_ms = 0;
                s->opened_ms = t;
                s->frame_count = 0;
                s->saw_non_black = false;
                s->black_since_ms = 0;
                s->last_black_probe_ms = 0;
            } else {
                release_wgc_objects(s);
                if (access_denied) {
                    return -1;
                }
            }
            return 0;
        }
    }

    if (s->use_dxgi) {
        return poll_dxgi_frame(s, out_tex, out_w, out_h, out_qpc, closed);
    }

    if (!s->pool) return -1;
    if (s->drain.closed.load(std::memory_order_acquire)) {
        if (closed) *closed = 1;
        return 0;
    }

    ComPtr<WGC::IDirect3D11CaptureFrame> frame;
    {
        std::lock_guard<std::mutex> latest_lock(s->drain.latest_mu);
        frame = s->drain.latest_frame;
        s->drain.latest_frame.Reset();
    }
    {
        std::lock_guard<std::mutex> pool_lock(s->drain.pool_mu);
        for (int i = 0; i < 8; ++i) {
            ComPtr<WGC::IDirect3D11CaptureFrame> next;
            HRESULT hr = s->pool->TryGetNextFrame(&next);
            if (FAILED(hr)) {
                if (frame) {
                    ComPtr<ABI::Windows::Foundation::IClosable> fc;
                    if (SUCCEEDED(frame.As(&fc))) fc->Close();
                }
                return -1;
            }
            if (!next) break;
            if (frame) {
                ComPtr<ABI::Windows::Foundation::IClosable> prev_c;
                if (SUCCEEDED(frame.As(&prev_c))) prev_c->Close();
            }
            frame = next;
        }
    }
    if (!frame) {
        if (s->is_window && s->frame_count == 0 && (now_ms() - s->opened_ms) >= 2000) {
            HMONITOR mon = foreground_fullscreen_monitor(s->target_hwnd);
            if (mon) {
                release_wgc_objects(s);
                s->monitor = mon;
                s->dupl_lost_retries = 0;
                if (init_dxgi_duplication(s)) {
                    s->fullscreen_dxgi_fallback = true;
                } else {
                    s->paused_pending = true;
                    s->restore_ready_ms = 0;
                }
            }
        }
        return 0;
    }

    ABI::Windows::Graphics::SizeInt32 sz{};
    if (FAILED(frame->get_ContentSize(&sz)) || !usable_capture_size(sz.Width, sz.Height)) {
        ComPtr<ABI::Windows::Foundation::IClosable> fc;
        if (SUCCEEDED(frame.As(&fc))) fc->Close();
        if (s->is_window) {
            release_wgc_objects(s);
            s->paused_pending = true;
            s->restore_ready_ms = 0;
        }
        return 0;
    }
    if (sz.Width != s->pool_size.Width || sz.Height != s->pool_size.Height) {
        std::lock_guard<std::mutex> pool_lock(s->drain.pool_mu);
        s->pool->Recreate(s->graphics_device.Get(), WGD::DirectXPixelFormat_B8G8R8A8UIntNormalized, WGC_POOL_BUFFERS, sz);
        s->pool_size = sz;
    }

    ComPtr<WGD3D::IDirect3DSurface> surf;
    HRESULT hr = frame->get_Surface(&surf);
    if (FAILED(hr) || !surf) {
        ComPtr<ABI::Windows::Foundation::IClosable> fc;
        if (SUCCEEDED(frame.As(&fc))) fc->Close();
        return -1;
    }

    ComPtr<Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess> access;
    ComPtr<ID3D11Texture2D> src_tex;
    if (FAILED(surf.As(&access)) || FAILED(access->GetInterface(IID_PPV_ARGS(&src_tex))) || !src_tex) {
        ComPtr<ABI::Windows::Foundation::IClosable> fc;
        if (SUCCEEDED(frame.As(&fc))) fc->Close();
        return -1;
    }

    D3D11_TEXTURE2D_DESC src_desc{};
    src_tex->GetDesc(&src_desc);
    int w = sz.Width < (int)src_desc.Width ? sz.Width : (int)src_desc.Width;
    int h = sz.Height < (int)src_desc.Height ? sz.Height : (int)src_desc.Height;
    if (!usable_capture_size(w, h)) {
        ComPtr<ABI::Windows::Foundation::IClosable> fc;
        if (SUCCEEDED(frame.As(&fc))) fc->Close();
        return 0;
    }

    if (!ensure_gpu_copy(s, w, h, false)) {
        ComPtr<ABI::Windows::Foundation::IClosable> fc;
        if (SUCCEEDED(frame.As(&fc))) fc->Close();
        return -1;
    }

    D3D11_BOX box{0, 0, 0, (UINT)w, (UINT)h, 1};
    s->ctx->CopySubresourceRegion(s->gpu_copy.Get(), 0, 0, 0, 0, src_tex.Get(), 0, &box);

    ComPtr<ABI::Windows::Foundation::IClosable> fc;
    if (SUCCEEDED(frame.As(&fc))) fc->Close();

    s->frame_count += 1;
    if (s->is_window && !s->saw_non_black) {
        int64_t t = now_ms();
        if (s->last_black_probe_ms == 0 || (t - s->last_black_probe_ms) >= 250) {
            s->last_black_probe_ms = t;
            HMONITOR mon = foreground_fullscreen_monitor(s->target_hwnd);
            if (mon) {
                int non_black = probe_non_black_samples(s, s->gpu_copy.Get(), w, h);
                if (non_black >= 2) {
                    s->saw_non_black = true;
                    s->black_probe.Reset();
                    s->black_since_ms = 0;
                } else if (non_black >= 0) {
                    if (s->black_since_ms == 0) s->black_since_ms = t;
                    if ((t - s->black_since_ms) >= 2000) {
                        release_wgc_objects(s);
                        s->monitor = mon;
                        s->dupl_lost_retries = 0;
                        if (init_dxgi_duplication(s)) {
                            s->fullscreen_dxgi_fallback = true;
                            return 0;
                        }
                        s->paused_pending = true;
                        s->restore_ready_ms = 0;
                        return 0;
                    }
                }
            } else {
                s->black_since_ms = 0;
            }
        }
    }

    if (out_qpc) {
        LARGE_INTEGER now{};
        QueryPerformanceCounter(&now);
        *out_qpc = now.QuadPart;
    }
    if (out_w) *out_w = w;
    if (out_h) *out_h = h;
    if (out_tex) {
        *out_tex = s->gpu_copy.Get();
        s->gpu_copy->AddRef();
    }
    return 1;
}

extern "C" int ps_wgc_is_paused(WgcSession *s) {
    return (s && s->paused_pending) ? 1 : 0;
}

extern "C" int ps_wgc_is_fullscreen_fallback(WgcSession *s) {
    return (s && s->fullscreen_dxgi_fallback) ? 1 : 0;
}

extern "C" int ps_wgc_is_dxgi(WgcSession *s) {
    return (s && s->use_dxgi) ? 1 : 0;
}

extern "C" void ps_wgc_close(WgcSession *s) {
    if (!s) return;
    release_wgc_objects(s);
    s->dupl.Reset();
    s->black_probe.Reset();
    s->gpu_copy_rtv.Reset();
    s->gpu_copy.Reset();
    s->cursor_srv.Reset();
    s->cursor_tex.Reset();
    s->cursor_bg_srv.Reset();
    s->cursor_bg.Reset();
    s->cursor_vs.Reset();
    s->cursor_ps.Reset();
    s->cursor_cb.Reset();
    delete s;
}
