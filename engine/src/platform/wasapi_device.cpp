// WASAPI shared-mode, event-driven output device (Windows only).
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

#include "platform/audio_device.h"

namespace musian {
namespace {

constexpr int kChannels = 2;
constexpr REFERENCE_TIME kBufferDuration = 100000;  // 10 ms in 100-ns units
constexpr DWORD kWaitTimeoutMs = 2000;              // device stalled -> unhealthy

template <class T>
void safeRelease(T*& p) {
  if (p) {
    p->Release();
    p = nullptr;
  }
}

class WasapiDevice final : public AudioDevice {
 public:
  ~WasapiDevice() override { close(); }

  // On an already-open healthy device this returns true and keeps the existing
  // callback (`cb` is ignored). An exited (failed) render thread is joined and the
  // device is reopened.
  bool open(int rate, std::function<void(float*, int)> cb) override {
    if (thread_.joinable()) {
      if (healthy()) return true;
      close();
    }
    cb_ = std::move(cb);
    rate_ = rate;
    failed_.store(false, std::memory_order_release);
    stopEvent_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!stopEvent_) {
      cb_ = nullptr;
      return false;
    }
    std::promise<bool> ready;  // moved into the thread: no reference to open()'s stack
    auto fut = ready.get_future();
    thread_ = std::thread([this, p = std::move(ready)]() mutable { run(p); });
    if (fut.get()) return true;
    thread_.join();
    CloseHandle(stopEvent_);
    stopEvent_ = nullptr;
    cb_ = nullptr;
    return false;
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

  int bufferFrames() const override { return bufferFrames_.load(std::memory_order_relaxed); }
  bool healthy() const override { return !failed_.load(std::memory_order_acquire); }

 private:
  struct Com {
    IMMDeviceEnumerator* enumerator = nullptr;
    IMMDevice* device = nullptr;
    IAudioClient* client = nullptr;
    IAudioRenderClient* render = nullptr;
    HANDLE audioEvent = nullptr;
    ~Com() {
      safeRelease(render);
      safeRelease(client);
      safeRelease(device);
      safeRelease(enumerator);
      if (audioEvent) CloseHandle(audioEvent);
    }
  };

  bool setup(Com& c, UINT32& maxFrames) {
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                                __uuidof(IMMDeviceEnumerator), reinterpret_cast<void**>(&c.enumerator))))
      return false;
    if (FAILED(c.enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &c.device))) return false;
    if (FAILED(c.device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                                  reinterpret_cast<void**>(&c.client))))
      return false;
    WAVEFORMATEX fmt{};
    fmt.wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
    fmt.nChannels = kChannels;
    fmt.nSamplesPerSec = static_cast<DWORD>(rate_);
    fmt.wBitsPerSample = 32;
    fmt.nBlockAlign = static_cast<WORD>(kChannels * sizeof(float));
    fmt.nAvgBytesPerSec = fmt.nSamplesPerSec * fmt.nBlockAlign;
    const DWORD flags = AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                        AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
    if (FAILED(c.client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, kBufferDuration, 0, &fmt, nullptr)))
      return false;
    c.audioEvent = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (!c.audioEvent || FAILED(c.client->SetEventHandle(c.audioEvent))) return false;
    if (FAILED(c.client->GetBufferSize(&maxFrames)) || maxFrames == 0) return false;
    if (FAILED(c.client->GetService(__uuidof(IAudioRenderClient), reinterpret_cast<void**>(&c.render))))
      return false;
    return true;
  }

  // Fills `frames` frames at the device buffer from the callback. False on device error.
  bool fill(Com& c, UINT32 frames) {
    if (frames == 0) return true;
    BYTE* data = nullptr;
    HRESULT hr = c.render->GetBuffer(frames, &data);
    if (FAILED(hr)) return false;
    cb_(scratch_.data(), static_cast<int>(frames));
    std::memcpy(data, scratch_.data(), static_cast<size_t>(frames) * kChannels * sizeof(float));
    return SUCCEEDED(c.render->ReleaseBuffer(frames, 0));
  }

  void run(std::promise<bool>& ready) {
    const HRESULT coHr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    {
      Com c;
      UINT32 maxFrames = 0;
      bool ok = SUCCEEDED(coHr) && setup(c, maxFrames);
      if (ok) {
        scratch_.assign(static_cast<size_t>(maxFrames) * kChannels, 0.f);  // preallocated
        bufferFrames_.store(static_cast<int>(maxFrames), std::memory_order_relaxed);
        ok = fill(c, maxFrames) && SUCCEEDED(c.client->Start());  // prefill avoids a glitch
      }
      ready.set_value(ok);  // `ready` must not be touched after this
      if (ok) {
        DWORD taskIndex = 0;
        HANDLE mmcss = AvSetMmThreadCharacteristicsW(L"Pro Audio", &taskIndex);
        loop(c, maxFrames);
        c.client->Stop();
        if (mmcss) AvRevertMmThreadCharacteristics(mmcss);
      }
    }
    if (SUCCEEDED(coHr)) CoUninitialize();
  }

  // Audio thread. Exits on stop or on device error (e.g. AUDCLNT_E_DEVICE_INVALIDATED);
  // no reopen yet, the device just turns unhealthy.
  void loop(Com& c, UINT32 maxFrames) {
    HANDLE events[2] = {stopEvent_, c.audioEvent};
    for (;;) {
      const DWORD w = WaitForMultipleObjects(2, events, FALSE, kWaitTimeoutMs);
      if (w == WAIT_OBJECT_0) return;
      if (w != WAIT_OBJECT_0 + 1) break;
      UINT32 padding = 0;
      if (FAILED(c.client->GetCurrentPadding(&padding))) break;
      if (!fill(c, maxFrames - std::min(padding, maxFrames))) break;
    }
    failed_.store(true, std::memory_order_release);
  }

  std::thread thread_;
  HANDLE stopEvent_ = nullptr;
  std::function<void(float*, int)> cb_;  // written only while no render thread runs
  std::vector<float> scratch_;
  int rate_ = 48000;
  std::atomic<int> bufferFrames_{0};
  std::atomic<bool> failed_{false};
};

}  // namespace

std::unique_ptr<AudioDevice> createWasapiDevice() { return std::make_unique<WasapiDevice>(); }

}  // namespace musian

#endif  // _WIN32
