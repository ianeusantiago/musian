// WASAPI shared-mode, event-driven capture (Windows only). Each source owns
// its capture thread and COM objects; device listing runs on a short-lived
// MTA thread so the caller's COM apartment is never touched.
#ifdef _WIN32

#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <audioclient.h>
#include <avrt.h>
#include <mmdeviceapi.h>
#include <mmreg.h>

#include <algorithm>
#include <atomic>
#include <cstring>
#include <future>
#include <thread>
#include <vector>

#include "platform/wasapi_capture.h"

namespace musian {
namespace {

constexpr REFERENCE_TIME kBufferDuration = 100000;  // 10 ms
constexpr DWORD kWaitTimeoutMs = 2000;              // stalled -> unhealthy
// PKEY_Device_FriendlyName (functiondiscoverykeys_devpkey.h), defined here to avoid GUID linkage.
const PROPERTYKEY kFriendlyName = {{0xa45c254e, 0xdf1c, 0x4efd, {0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0}}, 14};

template <class T>
void safeRelease(T*& p) {
  if (p) {
    p->Release();
    p = nullptr;
  }
}

std::string toUtf8(const wchar_t* w) {
  if (!w) return {};
  const int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
  if (n <= 1) return {};
  std::string s(static_cast<size_t>(n - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, w, -1, s.data(), n, nullptr, nullptr);
  return s;
}
std::wstring toWide(const std::string& s) {
  const int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
  if (n <= 1) return {};
  std::wstring w(static_cast<size_t>(n - 1), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, w.data(), n);
  return w;
}

enum class SampleKind { Float32, Int16, Int24, Int32 };

bool kindOf(const WAVEFORMATEX* f, SampleKind* k) {
  WORD tag = f->wFormatTag;
  if (tag == WAVE_FORMAT_EXTENSIBLE && f->cbSize >= 22)
    tag = static_cast<WORD>(reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(f)->SubFormat.Data1);
  if (tag == WAVE_FORMAT_IEEE_FLOAT && f->wBitsPerSample == 32) *k = SampleKind::Float32;
  else if (tag == WAVE_FORMAT_PCM && f->wBitsPerSample == 16) *k = SampleKind::Int16;
  else if (tag == WAVE_FORMAT_PCM && f->wBitsPerSample == 24) *k = SampleKind::Int24;
  else if (tag == WAVE_FORMAT_PCM && f->wBitsPerSample == 32) *k = SampleKind::Int32;
  else return false;
  return true;
}

int errOf(HRESULT hr) {
  if (hr == E_ACCESSDENIED) return CaptureBackend::kDenied;
  if (hr == E_NOTFOUND || hr == HRESULT_FROM_WIN32(ERROR_NOT_FOUND) || hr == AUDCLNT_E_DEVICE_INVALIDATED)
    return CaptureBackend::kMissing;
  return CaptureBackend::kFailed;
}

class WasapiCaptureSource final : public CaptureSource {
 public:
  ~WasapiCaptureSource() override { close(); }

  int open(const std::string& id, Callback cb) {
    cb_ = std::move(cb);
    stopEvent_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!stopEvent_) return CaptureBackend::kFailed;
    std::promise<int> ready;
    auto fut = ready.get_future();
    thread_ = std::thread([this, id, p = std::move(ready)]() mutable { run(id, p); });
    const int r = fut.get();
    if (r == 0) return 0;
    thread_.join();
    CloseHandle(stopEvent_);
    stopEvent_ = nullptr;
    return r;
  }

  void close() override {
    if (!thread_.joinable()) return;
    SetEvent(stopEvent_);
    thread_.join();
    CloseHandle(stopEvent_);
    stopEvent_ = nullptr;
  }
  int sampleRate() const override { return rate_; }
  int channels() const override { return channels_; }
  int latencyFrames() const override { return latency_; }
  bool healthy() const override { return !failed_.load(std::memory_order_acquire); }

 private:
  struct Com {
    IMMDeviceEnumerator* enumerator = nullptr;
    IMMDevice* device = nullptr;
    IAudioClient* client = nullptr;
    IAudioCaptureClient* capture = nullptr;
    WAVEFORMATEX* fmt = nullptr;
    HANDLE audioEvent = nullptr;
    ~Com() {
      safeRelease(capture);
      safeRelease(client);
      safeRelease(device);
      safeRelease(enumerator);
      if (fmt) CoTaskMemFree(fmt);
      if (audioEvent) CloseHandle(audioEvent);
    }
  };

  int setup(Com& c, const std::string& id) {
    HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                  reinterpret_cast<void**>(&c.enumerator));
    if (FAILED(hr)) return CaptureBackend::kFailed;
    const std::wstring wid = toWide(id);
    hr = c.enumerator->GetDevice(wid.c_str(), &c.device);
    if (FAILED(hr)) return CaptureBackend::kMissing;
    DWORD st = 0;
    if (FAILED(c.device->GetState(&st)) || st != DEVICE_STATE_ACTIVE) return CaptureBackend::kMissing;
    hr = c.device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&c.client));
    if (FAILED(hr)) return errOf(hr);
    if (FAILED(hr = c.client->GetMixFormat(&c.fmt))) return errOf(hr);
    if (!kindOf(c.fmt, &kind_) || c.fmt->nChannels < 1) return CaptureBackend::kFailed;
    hr = c.client->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, kBufferDuration, 0, c.fmt,
                              nullptr);
    if (FAILED(hr)) return errOf(hr);
    c.audioEvent = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (!c.audioEvent || FAILED(c.client->SetEventHandle(c.audioEvent))) return CaptureBackend::kFailed;
    if (FAILED(hr = c.client->GetService(__uuidof(IAudioCaptureClient), reinterpret_cast<void**>(&c.capture))))
      return errOf(hr);
    rate_ = static_cast<int>(c.fmt->nSamplesPerSec);
    channels_ = c.fmt->nChannels;
    REFERENCE_TIME lat = 0, period = 0;
    c.client->GetStreamLatency(&lat);
    c.client->GetDevicePeriod(&period, nullptr);
    latency_ = static_cast<int>((static_cast<long long>(lat) + period) * rate_ / 10000000LL);
    if (FAILED(hr = c.client->Start())) return errOf(hr);
    return 0;
  }

  void run(std::string id, std::promise<int>& ready) {
    const HRESULT coHr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    {
      Com c;
      const int r = SUCCEEDED(coHr) ? setup(c, id) : CaptureBackend::kFailed;
      ready.set_value(r);  // `ready` must not be touched after this
      if (r == 0) {
        DWORD taskIndex = 0;
        HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &taskIndex);
        loop(c);
        c.client->Stop();
        if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
      }
    }
    if (SUCCEEDED(coHr)) CoUninitialize();
  }

  void convert(const BYTE* d, UINT32 frames, DWORD flags) {
    const size_t n = static_cast<size_t>(frames) * static_cast<size_t>(channels_);
    buf_.resize(n);
    if ((flags & AUDCLNT_BUFFERFLAGS_SILENT) || !d) {
      std::fill(buf_.begin(), buf_.end(), 0.f);
      return;
    }
    switch (kind_) {
      case SampleKind::Float32: std::memcpy(buf_.data(), d, n * sizeof(float)); break;
      case SampleKind::Int16:
        for (size_t i = 0; i < n; ++i) {
          int16_t v;
          std::memcpy(&v, d + i * 2, 2);
          buf_[i] = static_cast<float>(v) / 32768.f;
        }
        break;
      case SampleKind::Int24:
        for (size_t i = 0; i < n; ++i) {
          const BYTE* p = d + i * 3;
          int32_t v = p[0] | (p[1] << 8) | (p[2] << 16);
          if (v & 0x800000) v -= 0x1000000;
          buf_[i] = static_cast<float>(v) / 8388608.f;
        }
        break;
      case SampleKind::Int32:
        for (size_t i = 0; i < n; ++i) {
          int32_t v;
          std::memcpy(&v, d + i * 4, 4);
          buf_[i] = static_cast<float>(static_cast<double>(v) / 2147483648.0);
        }
        break;
    }
  }

  // Capture thread. Exits on stop or device error (unplugged -> unhealthy).
  void loop(Com& c) {
    HANDLE events[2] = {stopEvent_, c.audioEvent};
    for (;;) {
      const DWORD w = WaitForMultipleObjects(2, events, FALSE, kWaitTimeoutMs);
      if (w == WAIT_OBJECT_0) return;
      if (w != WAIT_OBJECT_0 + 1) break;
      UINT32 packet = 0;
      bool ok = true;
      while (ok && SUCCEEDED(c.capture->GetNextPacketSize(&packet)) && packet > 0) {
        BYTE* data = nullptr;
        UINT32 frames = 0;
        DWORD flags = 0;
        if (FAILED(c.capture->GetBuffer(&data, &frames, &flags, nullptr, nullptr))) {
          ok = false;
          break;
        }
        convert(data, frames, flags);
        if (cb_ && frames > 0)
          cb_(buf_.data(), static_cast<int>(frames), channels_, rate_, (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY) != 0);
        ok = SUCCEEDED(c.capture->ReleaseBuffer(frames));
      }
      if (!ok) break;
      UINT32 probe = 0;
      if (FAILED(c.capture->GetNextPacketSize(&probe))) break;  // e.g. AUDCLNT_E_DEVICE_INVALIDATED
    }
    failed_.store(true, std::memory_order_release);
  }

  std::thread thread_;
  HANDLE stopEvent_ = nullptr;
  Callback cb_;
  std::vector<float> buf_;
  SampleKind kind_ = SampleKind::Float32;
  int rate_ = 48000, channels_ = 0, latency_ = 0;
  std::atomic<bool> failed_{false};
};

std::vector<InputDeviceInfo> listDevices() {
  std::vector<InputDeviceInfo> out;
  IMMDeviceEnumerator* en = nullptr;
  IMMDeviceCollection* col = nullptr;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                              reinterpret_cast<void**>(&en))))
    return out;
  std::string defId;
  IMMDevice* def = nullptr;
  if (SUCCEEDED(en->GetDefaultAudioEndpoint(eCapture, eConsole, &def))) {
    LPWSTR w = nullptr;
    if (SUCCEEDED(def->GetId(&w))) defId = toUtf8(w);
    if (w) CoTaskMemFree(w);
    safeRelease(def);
  }
  UINT count = 0;
  if (SUCCEEDED(en->EnumAudioEndpoints(eCapture, DEVICE_STATE_ACTIVE, &col)) && SUCCEEDED(col->GetCount(&count))) {
    for (UINT i = 0; i < count; ++i) {
      IMMDevice* d = nullptr;
      if (FAILED(col->Item(i, &d))) continue;
      InputDeviceInfo info;
      LPWSTR w = nullptr;
      if (SUCCEEDED(d->GetId(&w))) info.id = toUtf8(w);
      if (w) CoTaskMemFree(w);
      IPropertyStore* ps = nullptr;
      if (SUCCEEDED(d->OpenPropertyStore(STGM_READ, &ps))) {
        PROPVARIANT v;
        PropVariantInit(&v);
        if (SUCCEEDED(ps->GetValue(kFriendlyName, &v)) && v.vt == VT_LPWSTR) info.name = toUtf8(v.pwszVal);
        PropVariantClear(&v);
        safeRelease(ps);
      }
      IAudioClient* ac = nullptr;
      info.channels = 1;  // unknown (e.g. no microphone access): channel 1 only
      if (SUCCEEDED(d->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&ac)))) {
        WAVEFORMATEX* f = nullptr;
        if (SUCCEEDED(ac->GetMixFormat(&f)) && f) info.channels = f->nChannels;
        if (f) CoTaskMemFree(f);
        safeRelease(ac);
      }
      if (info.name.empty()) info.name = info.id;
      info.isDefault = !defId.empty() && info.id == defId;
      if (!info.id.empty()) out.push_back(std::move(info));
      safeRelease(d);
    }
  }
  safeRelease(col);
  safeRelease(en);
  return out;
}

class WasapiCaptureBackend final : public CaptureBackend {
 public:
  std::vector<InputDeviceInfo> devices() override {
    std::vector<InputDeviceInfo> out;
    std::thread t([&out] {
      const HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
      if (SUCCEEDED(hr)) {
        out = listDevices();
        CoUninitialize();
      }
    });
    t.join();
    return out;
  }
  std::unique_ptr<CaptureSource> open(const std::string& id, CaptureSource::Callback cb, int* err) override {
    auto s = std::make_unique<WasapiCaptureSource>();
    const int r = s->open(id, std::move(cb));
    if (r != 0) {
      *err = r;
      return nullptr;
    }
    return s;
  }
};

}  // namespace

std::unique_ptr<CaptureBackend> createWasapiCaptureBackend() { return std::make_unique<WasapiCaptureBackend>(); }

}  // namespace musian

#endif  // _WIN32
