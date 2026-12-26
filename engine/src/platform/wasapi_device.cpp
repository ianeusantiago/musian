// WASAPI event-driven output device (Windows only): shared, low latency
// (IAudioClient3) and exclusive. The stream's COM objects live on its render
// thread; questions about the machine run on a short-lived MTA thread, so the
// caller's COM apartment is never touched.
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
#include <cmath>
#include <cstring>
#include <future>
#include <thread>
#include <utility>
#include <vector>

#include "core/background_answer.h"
#include "platform/audio_device.h"
#include "platform/output_format.h"
#include "platform/wasapi_util.h"

namespace musian {
namespace {

constexpr REFERENCE_TIME kSecond = 10000000;        // 100-ns units
constexpr REFERENCE_TIME kBufferDuration = 100000;  // 10 ms
constexpr DWORD kWaitTimeoutMs = 2000;              // device stalled -> unhealthy
constexpr int kExclusiveStep = 32;  // frames; HD Audio wants multiples of 128 bytes
constexpr int kExclusiveMax = 4096;
constexpr int kRates[] = {44100, 48000, 88200, 96000};  // OutputCaps::rates bits
constexpr GUID kSubtypeFloat = {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
constexpr GUID kSubtypePcm = {0x00000001, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

int framesOf(REFERENCE_TIME t, int rate) { return static_cast<int>((t * rate + kSecond / 2) / kSecond); }
REFERENCE_TIME durationOf(int frames, int rate) {
  return (static_cast<REFERENCE_TIME>(frames) * kSecond + rate / 2) / rate;
}
// v rounded up to a multiple of step, in lo..hi (multiples too); any v.
int fit(int v, int step, int lo, int hi) { return (std::clamp(v, lo, hi) + step - 1) / step * step; }
int roundUp(int v, int step) { return (v + step - 1) / step * step; }

int errOf(HRESULT hr) {
  if (hr == E_NOTFOUND || hr == HRESULT_FROM_WIN32(ERROR_NOT_FOUND) || hr == AUDCLNT_E_DEVICE_INVALIDATED)
    return OutputError::kMissing;
  if (hr == AUDCLNT_E_DEVICE_IN_USE || hr == AUDCLNT_E_ENGINE_PERIODICITY_LOCKED || hr == AUDCLNT_E_ENGINE_FORMAT_LOCKED)
    return OutputError::kInUse;
  if (hr == AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED || hr == E_ACCESSDENIED) return OutputError::kNotAllowed;
  if (hr == AUDCLNT_E_UNSUPPORTED_FORMAT) return OutputError::kRate;
  return OutputError::kFailed;
}

WAVEFORMATEX floatStereo(int rate) {
  WAVEFORMATEX f{};
  f.wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
  f.nChannels = 2;
  f.nSamplesPerSec = static_cast<DWORD>(rate);
  f.wBitsPerSample = 32;
  f.nBlockAlign = static_cast<WORD>(2 * sizeof(float));
  f.nAvgBytesPerSec = f.nSamplesPerSec * f.nBlockAlign;
  return f;
}

WAVEFORMATEXTENSIBLE exclusiveFormat(int rate, const OutputFormat& of, DWORD mask) {
  WAVEFORMATEXTENSIBLE f{};
  f.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
  f.Format.nChannels = static_cast<WORD>(of.channels);
  f.Format.nSamplesPerSec = static_cast<DWORD>(rate);
  f.Format.wBitsPerSample = static_cast<WORD>(of.bytesPerSample() * 8);
  f.Format.nBlockAlign = static_cast<WORD>(of.channels * of.bytesPerSample());
  f.Format.nAvgBytesPerSec = f.Format.nSamplesPerSec * f.Format.nBlockAlign;
  f.Format.cbSize = sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX);
  f.Samples.wValidBitsPerSample = static_cast<WORD>(of.validBits);
  f.dwChannelMask = of.channels == 2 ? (SPEAKER_FRONT_LEFT | SPEAKER_FRONT_RIGHT) : mask;
  f.SubFormat = of.sample == OutputSample::Float32 ? kSubtypeFloat : kSubtypePcm;
  return f;
}

DWORD maskOf(const WAVEFORMATEX* f) {
  return f->wFormatTag == WAVE_FORMAT_EXTENSIBLE && f->cbSize >= 22
             ? reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(f)->dwChannelMask
             : 0;
}

// Best format the driver takes at `rate` without Windows in between.
HRESULT findExclusive(IAudioClient* client, int rate, const WAVEFORMATEX* mix, OutputFormat* out) {
  static constexpr struct {
    OutputSample sample;
    int bits;
  } kSamples[] = {{OutputSample::Float32, 32}, {OutputSample::Int32, 32}, {OutputSample::Int32, 24},
                  {OutputSample::Int24, 24},   {OutputSample::Int16, 16}};
  HRESULT last = AUDCLNT_E_UNSUPPORTED_FORMAT;
  const int mixChannels = mix->nChannels;
  for (int pass = 0; pass < 2; ++pass) {
    const int channels = pass == 0 ? 2 : mixChannels;  // some interfaces only take all their channels
    if (channels < 1 || (pass == 1 && channels == 2)) continue;
    for (const auto& s : kSamples) {
      const OutputFormat of{s.sample, channels, s.bits};
      const WAVEFORMATEXTENSIBLE f = exclusiveFormat(rate, of, maskOf(mix));
      const HRESULT hr = client->IsFormatSupported(AUDCLNT_SHAREMODE_EXCLUSIVE, &f.Format, nullptr);
      if (hr == S_OK) {
        *out = of;
        return S_OK;
      }
      // Other errors only say that this format is not for it (E_INVALIDARG).
      if (hr == AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED || hr == AUDCLNT_E_DEVICE_IN_USE || hr == AUDCLNT_E_DEVICE_INVALIDATED)
        last = hr;
    }
  }
  return last;
}

struct Com {
  IMMDeviceEnumerator* enumerator = nullptr;
  IMMDevice* device = nullptr;
  IAudioClient* client = nullptr;
  IAudioRenderClient* render = nullptr;
  IAudioClock* clock = nullptr;
  WAVEFORMATEX* mix = nullptr;
  HANDLE audioEvent = nullptr;
  ~Com() {
    safeRelease(clock);
    safeRelease(render);
    safeRelease(client);
    safeRelease(device);
    safeRelease(enumerator);
    if (mix) CoTaskMemFree(mix);
    if (audioEvent) CloseHandle(audioEvent);
  }
  // The endpoint (empty id: the default one) with a fresh client. mix stays null
  // when it does not tell its format: shared mode does without.
  int find(const std::string& id) {
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                reinterpret_cast<void**>(&enumerator))))
      return OutputError::kFailed;
    if (id.empty()) {
      if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device))) return OutputError::kMissing;
    } else {
      DWORD state = 0;
      if (FAILED(enumerator->GetDevice(toWide(id).c_str(), &device)) || FAILED(device->GetState(&state)) ||
          state != DEVICE_STATE_ACTIVE)
        return OutputError::kMissing;
      IMMEndpoint* ep = nullptr;  // an input's id is no output
      EDataFlow flow = eCapture;
      if (SUCCEEDED(device->QueryInterface(__uuidof(IMMEndpoint), reinterpret_cast<void**>(&ep)))) ep->GetDataFlow(&flow);
      safeRelease(ep);
      if (flow != eRender) return OutputError::kMissing;
    }
    const HRESULT hr = activate();
    if (FAILED(hr)) return errOf(hr);
    if (FAILED(client->GetMixFormat(&mix))) mix = nullptr;
    return 0;
  }
  HRESULT activate() {
    safeRelease(client);
    return device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&client));
  }
};

struct Client3 {
  IAudioClient3* p = nullptr;
  UINT32 def = 0, step = 0, min = 0, max = 0;
  ~Client3() { safeRelease(p); }
  // 0 when the endpoint has the low-latency mode at `rate`.
  int find(const Com& c, int rate) {
    if (FAILED(c.client->QueryInterface(__uuidof(IAudioClient3), reinterpret_cast<void**>(&p)))) return OutputError::kMode;
    if (!c.mix) return OutputError::kMode;
    if (static_cast<int>(c.mix->nSamplesPerSec) != rate) return OutputError::kRate;
    if (FAILED(p->GetSharedModeEnginePeriod(c.mix, &def, &step, &min, &max)) || !step || !min) return OutputError::kMode;
    return 0;
  }
};

HRESULT initShared(IAudioClient* client, int rate, int frames) {
  const WAVEFORMATEX fmt = floatStereo(rate);
  const DWORD flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                      AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
  const REFERENCE_TIME d = frames > 0 ? std::clamp(durationOf(frames, rate), kBufferDuration, 20 * kBufferDuration)
                                      : kBufferDuration;
  return client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, d, 0, &fmt, nullptr);
}

int queryCaps(const std::string& id, OutputMode mode, int rate, OutputCaps* out) {
  Com c;
  if (const int r = c.find(id)) return r;
  if (!c.mix && mode != OutputMode::Shared) return OutputError::kMode;
  REFERENCE_TIME def = 0, min = 0;
  c.client->GetDevicePeriod(&def, &min);
  if (mode == OutputMode::Shared) {
    out->rates = 0xf;  // Windows converts
    const int step = std::max(1, framesOf(def, rate));
    const HRESULT hr = initShared(c.client, rate, 0);  // never started: silent
    UINT32 frames = 0;
    if (FAILED(hr) || FAILED(c.client->GetBufferSize(&frames)) || !frames) frames = static_cast<UINT32>(2 * step);  // a guess
    out->minFrames = out->defaultFrames = static_cast<int>(frames);
    out->stepFrames = step;
    out->maxFrames = out->minFrames + std::max(0, (rate / 10 - out->minFrames) / step) * step;  // ~100 ms
    return FAILED(hr) ? errOf(hr) : 0;
  }
  if (mode == OutputMode::LowLatency) {
    for (int i = 0; i < 4; ++i)
      if (kRates[i] == static_cast<int>(c.mix->nSamplesPerSec)) out->rates |= 1 << i;
    Client3 c3;
    if (const int r = c3.find(c, rate)) return r;
    out->minFrames = static_cast<int>(c3.min);
    out->maxFrames = static_cast<int>(c3.max);
    out->stepFrames = c3.min == c3.max ? 0 : static_cast<int>(c3.step);
    out->defaultFrames = static_cast<int>(c3.min);
    return 0;
  }
  OutputFormat f;
  for (int i = 0; i < 4; ++i)
    if (findExclusive(c.client, kRates[i], c.mix, &f) == S_OK) out->rates |= 1 << i;
  const HRESULT hr = findExclusive(c.client, rate, c.mix, &f);
  if (hr != S_OK) return hr == AUDCLNT_E_UNSUPPORTED_FORMAT && !out->rates ? OutputError::kMode : errOf(hr);
  out->minFrames = roundUp(std::max(1, framesOf(min, rate)), kExclusiveStep);
  out->maxFrames = std::max(kExclusiveMax, out->minFrames);
  out->stepFrames = kExclusiveStep;
  out->defaultFrames = std::max(out->minFrames, roundUp(framesOf(def, rate), kExclusiveStep));
  return 0;
}

std::vector<OutputDeviceInfo> listOutputs() {
  std::vector<OutputDeviceInfo> out;
  IMMDeviceEnumerator* en = nullptr;
  IMMDeviceCollection* col = nullptr;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                              reinterpret_cast<void**>(&en))))
    return out;
  std::string defId;
  IMMDevice* def = nullptr;
  if (SUCCEEDED(en->GetDefaultAudioEndpoint(eRender, eConsole, &def))) defId = endpointId(def);
  safeRelease(def);
  UINT count = 0;
  if (SUCCEEDED(en->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &col)) && SUCCEEDED(col->GetCount(&count))) {
    for (UINT i = 0; i < count; ++i) {
      IMMDevice* d = nullptr;
      if (FAILED(col->Item(i, &d))) continue;
      OutputDeviceInfo info;
      info.id = endpointId(d);
      info.name = endpointName(d);
      if (info.name.empty()) info.name = info.id;
      info.isDefault = !defId.empty() && info.id == defId;
      IAudioClient* ac = nullptr;
      if (SUCCEEDED(d->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&ac)))) {
        WAVEFORMATEX* f = nullptr;
        if (SUCCEEDED(ac->GetMixFormat(&f)) && f) info.mixRate = static_cast<int>(f->nSamplesPerSec);
        if (f) CoTaskMemFree(f);
        safeRelease(ac);
      }
      if (!info.id.empty()) out.push_back(std::move(info));
      safeRelease(d);
    }
  }
  safeRelease(col);
  safeRelease(en);
  return out;
}

// Every output with the format Windows gives it, and the default one.
// Nothing when any of it cannot be read: half a list would look like outputs gone.
std::optional<OutputsNow> listFormats() {
  constexpr PROPERTYKEY kDeviceFormat = {{0xf19f064d, 0x082c, 0x4e27, {0xbc, 0x73, 0x68, 0x82, 0xa1, 0xbb, 0x8e, 0x4c}}, 0};
  OutputsNow out;
  Com c;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                              reinterpret_cast<void**>(&c.enumerator))))
    return std::nullopt;
  const HRESULT hr = c.enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &c.device);
  if (SUCCEEDED(hr)) out.def = endpointId(c.device);
  else if (hr != E_NOTFOUND && hr != HRESULT_FROM_WIN32(ERROR_NOT_FOUND)) return std::nullopt;
  IMMDeviceCollection* col = nullptr;
  UINT count = 0;
  bool ok = SUCCEEDED(c.enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &col)) && SUCCEEDED(col->GetCount(&count));
  for (UINT i = 0; ok && i < count; ++i) {
    IMMDevice* d = nullptr;
    if (FAILED(col->Item(i, &d))) {
      ok = false;
      break;
    }
    const std::string id = endpointId(d);
    ok = !id.empty();
    std::string& format = out.formats[id];
    IPropertyStore* ps = nullptr;
    if (SUCCEEDED(d->OpenPropertyStore(STGM_READ, &ps))) {
      PROPVARIANT v;
      PropVariantInit(&v);
      if (SUCCEEDED(ps->GetValue(kDeviceFormat, &v)) && v.vt == VT_BLOB && v.blob.pBlobData)
        format.assign(reinterpret_cast<const char*>(v.blob.pBlobData), v.blob.cbSize);
      PropVariantClear(&v);
      safeRelease(ps);
    }
    safeRelease(d);
  }
  safeRelease(col);
  if (!ok) return std::nullopt;
  return out;
}

// Runs f() on a thread of its own in the MTA; `fail` when COM does not start.
template <class R, class F>
R onMta(R fail, F f) {
  R r = std::move(fail);
  std::thread([&] {
    if (FAILED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) return;
    r = f();
    CoUninitialize();
  }).join();
  return r;
}

class WasapiDevice final : public AudioDevice {
 public:
  ~WasapiDevice() override { close(); }

  bool open(int rate, Callback cb) override { return openWith({}, rate, std::move(cb)) == 0; }

  // On an already-open healthy device this returns 0 and keeps the existing
  // stream (the arguments are ignored). An exited (failed) render thread is
  // joined and the device is reopened.
  int openWith(const OutputConfig& config, int rate, Callback cb) override {
    if (thread_.joinable()) {
      if (healthy()) return 0;
      close();
    }
    cb_ = std::move(cb);
    config_ = config;
    rate_ = rate;
    failed_.store(false, std::memory_order_release);
    latency_.store(0, std::memory_order_relaxed);
    stopEvent_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!stopEvent_) {
      cb_ = nullptr;
      return OutputError::kFailed;
    }
    std::promise<int> ready;  // moved into the thread: no reference to this stack
    auto fut = ready.get_future();
    thread_ = std::thread([this, p = std::move(ready)]() mutable { run(p); });
    const int r = fut.get();
    if (r == 0) return 0;
    thread_.join();
    CloseHandle(stopEvent_);
    stopEvent_ = nullptr;
    cb_ = nullptr;
    return r;
  }

  // Blocks until the render thread (the only callback caller) has exited.
  void close() override {
    if (!thread_.joinable()) return;
    SetEvent(stopEvent_);
    thread_.join();
    CloseHandle(stopEvent_);
    stopEvent_ = nullptr;
    cb_ = nullptr;
  }

  int bufferFrames() const override { return queued_; }
  int chosenFrames() const override { return chosen_; }
  int blockFrames() const override { return block_ > 0 ? block_ : chosen_; }
  int latencyFrames() const override { return latency_.load(std::memory_order_relaxed); }
  bool healthy() const override { return !failed_.load(std::memory_order_acquire); }
  std::string deviceId() const override { return id_; }
  std::string deviceName() const override { return name_; }

  std::vector<OutputDeviceInfo> outputs() override {
    return onMta(std::vector<OutputDeviceInfo>(), [] { return listOutputs(); });
  }
  std::string defaultId() override {
    return onMta(std::string(), [] {
      Com c;
      if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                  reinterpret_cast<void**>(&c.enumerator))) ||
          FAILED(c.enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &c.device)))
        return std::string();
      return endpointId(c.device);
    });
  }
  std::optional<OutputsNow> outputsNow() override {
    lately_.outdate();
    return onMta(std::optional<OutputsNow>(), listFormats);
  }
  std::optional<OutputsNow> outputsLately() override { return lately_.next(); }
  bool present(const std::string& id) override {
    return onMta(false, [&id] {
      Com c;
      DWORD state = 0;
      return SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                        reinterpret_cast<void**>(&c.enumerator))) &&
             SUCCEEDED(c.enumerator->GetDevice(toWide(id).c_str(), &c.device)) &&
             SUCCEEDED(c.device->GetState(&state)) && state == DEVICE_STATE_ACTIVE;
    });
  }
  int caps(const std::string& id, OutputMode mode, int rate, OutputCaps* out) override {
    return onMta(OutputError::kFailed, [&] { return queryCaps(id, mode, rate, out); });
  }

 private:
  int setupLowLatency(Com& c) {
    Client3 c3;
    if (const int r = c3.find(c, rate_)) return r;
    SampleKind kind;
    if (!kindOf(c.mix, &kind) || kind != SampleKind::Float32) return OutputError::kMode;
    const int step = static_cast<int>(c3.step);
    const int least = static_cast<int>(c3.min), most = static_cast<int>(c3.max);
    const int period = config_.bufferFrames > 0 ? std::min(fit(config_.bufferFrames, step, least, most), most) : least;
    const HRESULT hr =
        c3.p->InitializeSharedAudioStream(AUDCLNT_STREAMFLAGS_EVENTCALLBACK, static_cast<UINT32>(period), c.mix, nullptr);
    if (FAILED(hr)) return errOf(hr);
    format_ = {OutputSample::Float32, c.mix->nChannels, 32};
    chosen_ = period;
    return 0;
  }

  int setupExclusive(Com& c) {
    if (!c.mix) return OutputError::kMode;
    HRESULT hr = findExclusive(c.client, rate_, c.mix, &format_);
    if (hr != S_OK) return errOf(hr);
    REFERENCE_TIME def = 0, min = 0;
    if (FAILED(hr = c.client->GetDevicePeriod(&def, &min))) return errOf(hr);
    const int frames = config_.bufferFrames > 0 ? config_.bufferFrames : framesOf(def, rate_);
    const int least = roundUp(std::max(1, framesOf(min, rate_)), kExclusiveStep);  // as queryCaps() offers
    REFERENCE_TIME d = durationOf(fit(frames, kExclusiveStep, least, std::max(kExclusiveMax, least)), rate_);
    const WAVEFORMATEXTENSIBLE f = exclusiveFormat(rate_, format_, maskOf(c.mix));
    for (int attempt = 0;; ++attempt) {
      hr = c.client->Initialize(AUDCLNT_SHAREMODE_EXCLUSIVE, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, d, d, &f.Format, nullptr);
      if (hr != AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED || attempt > 0) break;
      UINT32 aligned = 0;  // the size the driver would take; it needs a fresh client
      if (FAILED(hr = c.client->GetBufferSize(&aligned)) || FAILED(hr = c.activate())) break;
      d = durationOf(static_cast<int>(aligned), rate_);
    }
    return FAILED(hr) ? errOf(hr) : 0;
  }

  int setup(Com& c, UINT32& maxFrames) {
    if (const int r = c.find(config_.id)) return r;
    id_ = endpointId(c.device);
    name_ = endpointName(c.device);
    int r = 0;
    chosen_ = block_ = 0;
    if (config_.mode == OutputMode::LowLatency) {
      r = setupLowLatency(c);
    } else if (config_.mode == OutputMode::Exclusive) {
      r = setupExclusive(c);
    } else {
      const HRESULT hr = initShared(c.client, rate_, config_.bufferFrames);
      if (FAILED(hr)) r = errOf(hr);
      REFERENCE_TIME def = 0;
      if (SUCCEEDED(c.client->GetDevicePeriod(&def, nullptr))) block_ = framesOf(def, rate_);
      format_ = {OutputSample::Float32, 2, 32};
    }
    if (r != 0) return r;
    c.audioEvent = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (!c.audioEvent || FAILED(c.client->SetEventHandle(c.audioEvent))) return OutputError::kFailed;
    if (FAILED(c.client->GetBufferSize(&maxFrames)) || maxFrames == 0) return OutputError::kFailed;
    if (FAILED(c.client->GetService(__uuidof(IAudioRenderClient), reinterpret_cast<void**>(&c.render))))
      return OutputError::kFailed;
    if (FAILED(c.client->GetService(__uuidof(IAudioClock), reinterpret_cast<void**>(&c.clock))) ||
        FAILED(c.clock->GetFrequency(&clockFreq_)))
      safeRelease(c.clock);  // no latency then
    if (config_.mode != OutputMode::LowLatency) chosen_ = static_cast<int>(maxFrames);
    queued_ = outputQueueFrames(config_.mode, chosen_, static_cast<int>(maxFrames));
    return 0;
  }

  // Fills `frames` frames at the device buffer from the callback. False on device error.
  bool fill(Com& c, UINT32 frames) {
    if (frames == 0) return true;
    BYTE* data = nullptr;
    if (FAILED(c.render->GetBuffer(frames, &data))) return false;
    cb_(scratch_.data(), static_cast<int>(frames));
    writeOutput(format_, scratch_.data(), static_cast<int>(frames), data);
    written_ += frames;
    return SUCCEEDED(c.render->ReleaseBuffer(frames, 0));
  }

  // How long the next frame written will wait to be heard.
  void measure(Com& c) {
    if (!c.clock || clockFreq_ == 0) return;
    UINT64 pos = 0, at = 0;
    LARGE_INTEGER now{}, freq{};
    if (c.clock->GetPosition(&pos, &at) != S_OK || pos == 0) return;
    QueryPerformanceCounter(&now);
    QueryPerformanceFrequency(&freq);
    const double age = static_cast<double>(now.QuadPart) / static_cast<double>(freq.QuadPart) - static_cast<double>(at) * 1e-7;
    const double played = static_cast<double>(pos) / static_cast<double>(clockFreq_) + std::clamp(age, 0.0, 0.1);
    const double wait = static_cast<double>(written_) - played * rate_;
    if (wait < 0 || wait > 10.0 * rate_) return;
    smooth_ = smooth_ > 0 ? smooth_ + 0.05 * (wait - smooth_) : wait;
    latency_.store(std::max(1, static_cast<int>(std::lround(smooth_))), std::memory_order_relaxed);
  }

  void run(std::promise<int>& ready) {
    const HRESULT coHr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    {
      Com c;
      UINT32 maxFrames = 0;
      int r = SUCCEEDED(coHr) ? setup(c, maxFrames) : OutputError::kFailed;
      if (r == 0) {
        scratch_.assign(static_cast<size_t>(maxFrames) * 2, 0.f);  // preallocated
        written_ = 0;
        smooth_ = 0;
        // The prefill avoids a glitch.
        const UINT32 first = std::min(maxFrames, static_cast<UINT32>(queued_));
        HRESULT hr = S_OK;
        if (!fill(c, first)) r = OutputError::kFailed;
        else if (FAILED(hr = c.client->Start())) r = errOf(hr);
      }
      ready.set_value(r);  // `ready` must not be touched after this
      if (r == 0) {
        DWORD taskIndex = 0;
        HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &taskIndex);
        loop(c, maxFrames);
        c.client->Stop();
        if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
      }
    }
    if (SUCCEEDED(coHr)) CoUninitialize();
  }

  // Audio thread. Exits on stop or on device error (e.g. AUDCLNT_E_DEVICE_INVALIDATED):
  // the device turns unhealthy and the engine looks for another.
  void loop(Com& c, UINT32 maxFrames) {
    HANDLE events[2] = {stopEvent_, c.audioEvent};
    const bool exclusive = config_.mode == OutputMode::Exclusive;
    const UINT32 full = std::min(maxFrames, static_cast<UINT32>(queued_));
    for (;;) {
      const DWORD w = WaitForMultipleObjects(2, events, FALSE, kWaitTimeoutMs);
      if (w == WAIT_OBJECT_0) return;
      if (w != WAIT_OBJECT_0 + 1) break;
      measure(c);
      UINT32 padding = 0;  // exclusive: every event asks for one whole buffer
      if (!exclusive && FAILED(c.client->GetCurrentPadding(&padding))) break;
      if (!fill(c, full - std::min(padding, full))) break;
    }
    failed_.store(true, std::memory_order_release);
  }

  std::thread thread_;
  HANDLE stopEvent_ = nullptr;
  // Written only while no render thread runs, or by it before open returns.
  Callback cb_;
  OutputConfig config_;
  OutputFormat format_;
  std::string id_, name_;
  std::vector<float> scratch_;
  int rate_ = 48000;
  int chosen_ = 0, queued_ = 0;
  int block_ = 0;  // frames per event in shared mode; 0: chosen_
  BackgroundAnswer<OutputsNow> lately_{[] { return onMta(std::optional<OutputsNow>(), listFormats); }};
  UINT64 clockFreq_ = 0;
  // Render thread.
  UINT64 written_ = 0;
  double smooth_ = 0;
  std::atomic<int> latency_{0};
  std::atomic<bool> failed_{false};
};

}  // namespace

std::unique_ptr<AudioDevice> createWasapiDevice() { return std::make_unique<WasapiDevice>(); }

}  // namespace musian

#endif  // _WIN32
