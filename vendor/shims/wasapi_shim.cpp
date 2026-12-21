#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <audioclientactivationparams.h>
#include <audiopolicy.h>
#include <wrl/client.h>
#include <wrl/implements.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>

using Microsoft::WRL::ComPtr;

static void write_err(char *err, int cap, const char *msg, HRESULT hr = S_OK) {
    if (!err || cap <= 0) return;
    if (hr != S_OK) {
        snprintf(err, cap, "%s (HRESULT 0x%08X)", msg, (unsigned)hr);
    } else {
        snprintf(err, cap, "%s", msg);
    }
    err[cap - 1] = 0;
}

static void make_48k_stereo_float(WAVEFORMATEX *wfx) {
    memset(wfx, 0, sizeof(*wfx));
    wfx->wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
    wfx->nChannels = 2;
    wfx->nSamplesPerSec = 48000;
    wfx->wBitsPerSample = 32;
    wfx->nBlockAlign = (wfx->nChannels * wfx->wBitsPerSample) / 8;
    wfx->nAvgBytesPerSec = wfx->nSamplesPerSec * wfx->nBlockAlign;
}

static bool init_com_mta() {
    HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    return hr == S_OK || hr == S_FALSE || hr == RPC_E_CHANGED_MODE;
}

struct WasapiPlayer {
    ComPtr<IAudioClient> client;
    ComPtr<IAudioRenderClient> render;
    UINT32 buffer_frames = 0;
};

struct WasapiCapture {
    ComPtr<IAudioClient> client;
    ComPtr<IAudioCaptureClient> capture;
    HANDLE event = nullptr;
};

extern "C" WasapiPlayer *ps_wasapi_play_open(char *err, int cap) {
    init_com_mta();

    ComPtr<IMMDeviceEnumerator> en;
    HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&en));
    if (FAILED(hr)) { write_err(err, cap, "MMDeviceEnumerator failed", hr); return nullptr; }

    ComPtr<IMMDevice> dev;
    hr = en->GetDefaultAudioEndpoint(eRender, eConsole, &dev);
    if (FAILED(hr)) { write_err(err, cap, "No default audio render device", hr); return nullptr; }

    auto *p = new WasapiPlayer();
    hr = dev->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, &p->client);
    if (FAILED(hr)) { write_err(err, cap, "IAudioClient activate failed", hr); delete p; return nullptr; }

    WAVEFORMATEX wfx{};
    make_48k_stereo_float(&wfx);
    DWORD flags = AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
    REFERENCE_TIME dur = 400000; // 40 ms
    hr = p->client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, dur, 0, &wfx, nullptr);
    if (FAILED(hr)) { write_err(err, cap, "IAudioClient Initialize playback failed", hr); delete p; return nullptr; }

    hr = p->client->GetBufferSize(&p->buffer_frames);
    if (FAILED(hr)) { write_err(err, cap, "GetBufferSize failed", hr); delete p; return nullptr; }

    hr = p->client->GetService(IID_PPV_ARGS(&p->render));
    if (FAILED(hr)) { write_err(err, cap, "IAudioRenderClient failed", hr); delete p; return nullptr; }

    hr = p->client->Start();
    if (FAILED(hr)) { write_err(err, cap, "Audio playback Start failed", hr); delete p; return nullptr; }
    return p;
}

extern "C" int ps_wasapi_play_write(WasapiPlayer *p, const float *stereo_48k, int frames) {
    if (!p || !p->client || !p->render || !stereo_48k || frames <= 0) return -1;
    UINT32 padding = 0;
    HRESULT hr = p->client->GetCurrentPadding(&padding);
    if (FAILED(hr)) return -1;
    if (p->buffer_frames <= padding || (UINT32)frames > p->buffer_frames - padding || padding > (UINT32)frames * 2) {
        return 0;
    }
    BYTE *data = nullptr;
    hr = p->render->GetBuffer((UINT32)frames, &data);
    if (FAILED(hr) || !data) return -1;
    memcpy(data, stereo_48k, (size_t)frames * 2 * sizeof(float));
    hr = p->render->ReleaseBuffer((UINT32)frames, 0);
    return SUCCEEDED(hr) ? frames : -1;
}

extern "C" void ps_wasapi_play_close(WasapiPlayer *p) {
    if (!p) return;
    if (p->client) p->client->Stop();
    delete p;
}

extern "C" int ps_wasapi_default_render_id(char *out_id, int cap) {
    init_com_mta();
    if (!out_id || cap <= 1) return 0;
    out_id[0] = 0;

    ComPtr<IMMDeviceEnumerator> en;
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&en)))) return 0;

    ComPtr<IMMDevice> dev;
    if (FAILED(en->GetDefaultAudioEndpoint(eRender, eConsole, &dev)) || !dev) return 0;

    LPWSTR wid = nullptr;
    if (FAILED(dev->GetId(&wid)) || !wid) return 0;

    int written = WideCharToMultiByte(CP_UTF8, 0, wid, -1, out_id, cap, nullptr, nullptr);
    CoTaskMemFree(wid);
    if (written <= 1) {
        out_id[0] = 0;
        return 0;
    }
    out_id[cap - 1] = 0;
    return written - 1;
}

extern "C" WasapiCapture *ps_wasapi_cap_open_desktop(char *err, int cap) {
    init_com_mta();

    ComPtr<IMMDeviceEnumerator> en;
    HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&en));
    if (FAILED(hr)) { write_err(err, cap, "MMDeviceEnumerator failed", hr); return nullptr; }

    ComPtr<IMMDevice> dev;
    hr = en->GetDefaultAudioEndpoint(eRender, eConsole, &dev);
    if (FAILED(hr)) { write_err(err, cap, "No default audio loopback device", hr); return nullptr; }

    auto *c = new WasapiCapture();
    hr = dev->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, &c->client);
    if (FAILED(hr)) { write_err(err, cap, "IAudioClient activate failed", hr); delete c; return nullptr; }

    WAVEFORMATEX wfx{};
    make_48k_stereo_float(&wfx);
    DWORD flags = AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
    hr = c->client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 200000, 0, &wfx, nullptr);
    if (FAILED(hr)) { write_err(err, cap, "Desktop loopback Initialize failed", hr); delete c; return nullptr; }

    hr = c->client->GetService(IID_PPV_ARGS(&c->capture));
    if (FAILED(hr)) { write_err(err, cap, "IAudioCaptureClient failed", hr); delete c; return nullptr; }

    hr = c->client->Start();
    if (FAILED(hr)) { write_err(err, cap, "Desktop loopback Start failed", hr); delete c; return nullptr; }
    return c;
}

class ActivateCompletion : public Microsoft::WRL::RuntimeClass<
    Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
    IActivateAudioInterfaceCompletionHandler,
    Microsoft::WRL::FtmBase> {
public:
    HANDLE event = nullptr;
    HRESULT result = E_FAIL;
    ComPtr<IAudioClient> client;

    ActivateCompletion() : event(CreateEventW(nullptr, TRUE, FALSE, nullptr)) {}
    ~ActivateCompletion() { if (event) CloseHandle(event); }

    IFACEMETHODIMP ActivateCompleted(IActivateAudioInterfaceAsyncOperation *op) override {
        HRESULT hr_act = E_FAIL;
        ComPtr<IUnknown> unk;
        if (op && SUCCEEDED(op->GetActivateResult(&hr_act, &unk)) && SUCCEEDED(hr_act) && unk) {
            hr_act = unk.As(&client);
        }
        result = hr_act;
        if (event) SetEvent(event);
        return S_OK;
    }
};

extern "C" WasapiCapture *ps_wasapi_cap_open_process(uint32_t pid, int include_tree, char *err, int cap) {
    init_com_mta();
    if (pid == 0) {
        write_err(err, cap, "Process loopback requires non-zero PID");
        return nullptr;
    }

    AUDIOCLIENT_ACTIVATION_PARAMS params{};
    params.ActivationType = AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK;
    params.ProcessLoopbackParams.TargetProcessId = pid;
    params.ProcessLoopbackParams.ProcessLoopbackMode = include_tree
        ? PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE
        : PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE;

    PROPVARIANT prop{};
    prop.vt = VT_BLOB;
    prop.blob.cbSize = sizeof(params);
    prop.blob.pBlobData = (BYTE *)&params;

    auto completion = Microsoft::WRL::Make<ActivateCompletion>();
    if (!completion->event) {
        write_err(err, cap, "CreateEvent failed");
        return nullptr;
    }

    ComPtr<IActivateAudioInterfaceAsyncOperation> op;
    HRESULT hr = ActivateAudioInterfaceAsync(
        VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK,
        __uuidof(IAudioClient),
        &prop,
        completion.Get(),
        &op);
    if (FAILED(hr)) {
        write_err(err, cap, "ActivateAudioInterfaceAsync failed", hr);
        return nullptr;
    }

    if (WaitForSingleObject(completion->event, 3000) != WAIT_OBJECT_0 || FAILED(completion->result) || !completion->client) {
        write_err(err, cap, "Process loopback activation failed", completion->result);
        return nullptr;
    }

    auto *c = new WasapiCapture();
    c->client = completion->client;

    WAVEFORMATEX wfx{};
    make_48k_stereo_float(&wfx);
    DWORD flags = AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY | AUDCLNT_STREAMFLAGS_EVENTCALLBACK;
    c->event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (!c->event) {
        write_err(err, cap, "Process loopback CreateEvent failed");
        delete c;
        return nullptr;
    }
    hr = c->client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 400000, 0, &wfx, nullptr);
    if (FAILED(hr)) {
        hr = c->client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 0, 0, &wfx, nullptr);
    }
    if (FAILED(hr)) {
        write_err(err, cap, "Process loopback Initialize failed", hr);
        CloseHandle(c->event);
        c->event = nullptr;
        delete c;
        return nullptr;
    }

    hr = c->client->SetEventHandle(c->event);
    if (FAILED(hr)) {
        write_err(err, cap, "Process loopback SetEventHandle failed", hr);
        CloseHandle(c->event);
        c->event = nullptr;
        delete c;
        return nullptr;
    }

    hr = c->client->GetService(IID_PPV_ARGS(&c->capture));
    if (FAILED(hr)) {
        write_err(err, cap, "Process IAudioCaptureClient failed", hr);
        CloseHandle(c->event);
        c->event = nullptr;
        delete c;
        return nullptr;
    }

    hr = c->client->Start();
    if (FAILED(hr)) {
        write_err(err, cap, "Process loopback Start failed", hr);
        CloseHandle(c->event);
        c->event = nullptr;
        delete c;
        return nullptr;
    }
    return c;
}

extern "C" int ps_wasapi_cap_read(WasapiCapture *c, float *out_stereo_48k, int max_frames, int *silent, int64_t *qpc, uint32_t *out_flags) {
    if (silent) *silent = 0;
    if (out_flags) *out_flags = 0;
    if (!c || !c->capture || !out_stereo_48k || max_frames <= 0) return -1;

    UINT32 packet_len = 0;
    HRESULT hr = c->capture->GetNextPacketSize(&packet_len);
    if (FAILED(hr)) return -1;
    if (packet_len == 0) return 0;

    BYTE *data = nullptr;
    UINT32 frames = 0;
    DWORD flags = 0;
    UINT64 dev_pos = 0;
    UINT64 qpc_pos = 0;
    hr = c->capture->GetBuffer(&data, &frames, &flags, &dev_pos, &qpc_pos);
    if (hr == AUDCLNT_S_BUFFER_EMPTY) return 0;
    if (FAILED(hr)) return -1;

    if (out_flags) *out_flags = (uint32_t)flags;

    int copy_frames = (int)frames < max_frames ? (int)frames : max_frames;
    if ((flags & AUDCLNT_BUFFERFLAGS_SILENT) || !data) {
        memset(out_stereo_48k, 0, (size_t)copy_frames * 2 * sizeof(float));
        if (silent) *silent = 1;
    } else {
        memcpy(out_stereo_48k, data, (size_t)copy_frames * 2 * sizeof(float));
    }
    c->capture->ReleaseBuffer(frames);

    if (qpc) *qpc = (flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR) ? 0 : (int64_t)qpc_pos;
    return copy_frames;
}

extern "C" void ps_wasapi_cap_close(WasapiCapture *c) {
    if (!c) return;
    if (c->client) c->client->Stop();
    if (c->event) {
        CloseHandle(c->event);
        c->event = nullptr;
    }
    delete c;
}

static void append_active_sessions_for_device(IMMDevice *dev, uint32_t *out_pids, int cap, int *written) {
    if (!dev || !out_pids || !written || *written >= cap) return;

    ComPtr<IAudioSessionManager2> mgr;
    if (FAILED(dev->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr, &mgr)) || !mgr) return;

    ComPtr<IAudioSessionEnumerator> list;
    if (FAILED(mgr->GetSessionEnumerator(&list)) || !list) return;

    int count = 0;
    if (FAILED(list->GetCount(&count)) || count <= 0) return;

    for (int i = 0; i < count && *written < cap; ++i) {
        ComPtr<IAudioSessionControl> ctrl;
        if (FAILED(list->GetSession(i, &ctrl)) || !ctrl) continue;
        AudioSessionState st = AudioSessionStateInactive;
        if (FAILED(ctrl->GetState(&st)) || st != AudioSessionStateActive) continue;
        ComPtr<IAudioSessionControl2> ctrl2;
        if (FAILED(ctrl.As(&ctrl2)) || !ctrl2) continue;
        DWORD pid = 0;
        // Strict S_OK rejects AUDCLNT_S_NO_SINGLE_PROCESS (0x0889000D).
        if (ctrl2->GetProcessId(&pid) == S_OK && pid != 0) {
            bool dup = false;
            for (int j = 0; j < *written; ++j) {
                if (out_pids[j] == pid) { dup = true; break; }
            }
            if (!dup) out_pids[(*written)++] = (uint32_t)pid;
        }
    }
}

extern "C" int ps_wasapi_active_audio_pids(uint32_t *out_pids, int cap) {
    init_com_mta();
    if (!out_pids || cap <= 0) return 0;

    ComPtr<IMMDeviceEnumerator> en;
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, IID_PPV_ARGS(&en)))) return 0;

    int written = 0;
    ComPtr<IMMDeviceCollection> col;
    if (SUCCEEDED(en->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &col)) && col) {
        UINT dev_count = 0;
        if (SUCCEEDED(col->GetCount(&dev_count))) {
            if (dev_count > 64) dev_count = 64;
            for (UINT d = 0; d < dev_count && written < cap; ++d) {
                ComPtr<IMMDevice> dev;
                if (SUCCEEDED(col->Item(d, &dev)) && dev) {
                    append_active_sessions_for_device(dev.Get(), out_pids, cap, &written);
                }
            }
        }
        return written;
    }

    ComPtr<IMMDevice> dev;
    if (FAILED(en->GetDefaultAudioEndpoint(eRender, eConsole, &dev)) || !dev) return 0;
    append_active_sessions_for_device(dev.Get(), out_pids, cap, &written);
    return written;
}
