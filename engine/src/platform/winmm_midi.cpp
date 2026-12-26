#ifdef _WIN32

// CM_Register_Notification needs Windows 8 or later; the app needs 10.
#undef _WIN32_WINNT
#undef NTDDI_VERSION
#define _WIN32_WINNT 0x0A00
#define NTDDI_VERSION 0x0A000000
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mmsystem.h>
#include <cfgmgr32.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <mutex>
#include <thread>

#include "platform/midi_in.h"
#include "platform/midi_port_path.h"

#ifndef DRV_QUERYDEVICEINTERFACE
#define DRV_QUERYDEVICEINTERFACE (DRV_RESERVED + 12)
#define DRV_QUERYDEVICEINTERFACESIZE (DRV_RESERVED + 13)
#endif

namespace musian {
namespace {

std::string utf8(const wchar_t* w) {
  const int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
  if (n <= 1) return {};
  std::string s(static_cast<size_t>(n), '\0');
  WideCharToMultiByte(CP_UTF8, 0, w, -1, s.data(), n, nullptr, nullptr);
  s.resize(static_cast<size_t>(n) - 1);
  return s;
}

// What a winmm callback sees. Owned by the backend and reused, never freed
// while it lives: a callback that comes late finds it closed.
struct Port {
  std::atomic<bool> open{false}, lost{false};
  std::atomic<int> busy{0};
  MidiSource::Callback cb;  // written only while closed
  std::wstring path;        // device interface, tells namesakes apart
  std::string id;
};

void CALLBACK onMidi(HMIDIIN, UINT msg, DWORD_PTR user, DWORD_PTR p1, DWORD_PTR) {
  Port* p = reinterpret_cast<Port*>(user);
  if (!p) return;
  p->busy.fetch_add(1, std::memory_order_seq_cst);
  if (p->open.load(std::memory_order_seq_cst)) {
    if (msg == MIM_DATA) {
      const uint8_t status = static_cast<uint8_t>(p1 & 0xFF);
      if (status >= 0x80 && status < 0xF0) {
        const auto now = std::chrono::steady_clock::now().time_since_epoch();
        p->cb(status, static_cast<uint8_t>((p1 >> 8) & 0x7F), static_cast<uint8_t>((p1 >> 16) & 0x7F),
              std::chrono::duration_cast<std::chrono::nanoseconds>(now).count());
      }
    } else if (msg == MIM_CLOSE) {  // not asked for: the device left
      p->lost.store(true, std::memory_order_release);
    }
  }
  p->busy.fetch_sub(1, std::memory_order_seq_cst);
}

class WinmmSource final : public MidiSource {
 public:
  WinmmSource(Port* port, HMIDIIN h) : port_(port), h_(h) {}
  ~WinmmSource() override { close(); }
  void close() override {
    if (!h_) return;
    port_->open.store(false, std::memory_order_seq_cst);
    midiInStop(h_);  // errors ignored: the device may be gone
    midiInReset(h_);
    midiInClose(h_);
    h_ = nullptr;
    while (port_->busy.load(std::memory_order_seq_cst) > 0) std::this_thread::yield();
    port_ = nullptr;
  }
  bool healthy() const override { return port_ && !port_->lost.load(std::memory_order_acquire); }

 private:
  Port* port_;
  HMIDIIN h_;
};

class WinmmBackend final : public MidiInBackend {
 public:
  WinmmBackend() {
    // Many drivers send no MIM_CLOSE when the device leaves, and one plugged in
    // again at once has the same path: Windows itself tells when it goes.
    CM_NOTIFY_FILTER f{};
    f.cbSize = sizeof(f);
    f.Flags = CM_NOTIFY_FILTER_FLAG_ALL_INTERFACE_CLASSES;
    f.FilterType = CM_NOTIFY_FILTER_TYPE_DEVICEINTERFACE;
    if (CM_Register_Notification(&f, this, &onDevice, &notify_) != CR_SUCCESS) notify_ = nullptr;
  }
  ~WinmmBackend() override {
    if (notify_) CM_Unregister_Notification(notify_);  // waits for a running callback
  }
  std::vector<MidiInInfo> devices() override {
    const std::vector<Entry> now = read();
    std::lock_guard lk(mu_);
    for (auto& p : ports_) {
      if (!p->open.load(std::memory_order_acquire)) continue;
      const bool there = std::any_of(now.begin(), now.end(), [&](const Entry& e) {
        return p->path.empty() || e.path.empty() ? e.info.id == p->id : e.path == p->path;
      });
      if (!there) p->lost.store(true, std::memory_order_release);
    }
    std::vector<MidiInInfo> out;
    for (const Entry& e : now) out.push_back(e.info);
    return out;
  }

  std::unique_ptr<MidiSource> open(const MidiInInfo& device, MidiSource::Callback cb, int* err) override {
    const std::vector<Entry> now = read();
    const auto it = std::find_if(now.begin(), now.end(), [&](const Entry& e) { return e.info.id == device.id && e.info.port == device.port; });
    if (it == now.end()) {
      *err = kMissing;
      return nullptr;
    }
    Port* port = nullptr;
    {
      std::lock_guard lk(mu_);
      for (auto& p : ports_)
        if (!p->open.load(std::memory_order_acquire) && p->busy.load(std::memory_order_acquire) == 0) port = p.get();
      if (!port) port = ports_.emplace_back(std::make_unique<Port>()).get();
      port->cb = std::move(cb);
      port->path = it->path;
      port->id = device.id;
      port->lost.store(false, std::memory_order_release);  // from here on a removal is seen
    }
    HMIDIIN h = nullptr;
    const MMRESULT r = midiInOpen(&h, static_cast<UINT>(it - now.begin()), reinterpret_cast<DWORD_PTR>(&onMidi),
                                  reinterpret_cast<DWORD_PTR>(port), CALLBACK_FUNCTION);
    if (r != MMSYSERR_NOERROR) {
      *err = r == MMSYSERR_ALLOCATED ? kBusy : r == MMSYSERR_BADDEVICEID || r == MMSYSERR_NODRIVER ? kMissing : kFailed;
      return nullptr;
    }
    port->open.store(true, std::memory_order_seq_cst);
    auto src = std::make_unique<WinmmSource>(port, h);
    if (midiInStart(h) != MMSYSERR_NOERROR) {
      *err = kFailed;
      return nullptr;  // src closes it
    }
    return src;
  }

 private:
  static DWORD CALLBACK onDevice(HCMNOTIFICATION, PVOID self, CM_NOTIFY_ACTION action, PCM_NOTIFY_EVENT_DATA data, DWORD) {
    if (action != CM_NOTIFY_ACTION_DEVICEINTERFACEREMOVAL || !data) return ERROR_SUCCESS;
    auto* b = static_cast<WinmmBackend*>(self);
    std::lock_guard lk(b->mu_);
    for (auto& p : b->ports_)
      if (sameMidiDevice(p->path, data->u.DeviceInterface.SymbolicLink)) p->lost.store(true, std::memory_order_release);
    return ERROR_SUCCESS;
  }
  struct Entry {
    MidiInInfo info;
    std::wstring path;
  };
  // Every device, in winmm's order.
  static std::vector<Entry> read() {
    std::vector<Entry> out;
    const UINT n = midiInGetNumDevs();
    for (UINT i = 0; i < n; ++i) {
      Entry e;
      MIDIINCAPSW caps{};
      if (midiInGetDevCapsW(i, &caps, sizeof(caps)) == MMSYSERR_NOERROR) {
        caps.szPname[MAXPNAMELEN - 1] = 0;
        e.info.name = utf8(caps.szPname);
      }
      if (e.info.name.empty()) e.info.name = "MIDI " + std::to_string(i + 1);
      const auto same = std::count_if(out.begin(), out.end(), [&](const Entry& o) { return o.info.name == e.info.name; });
      e.info.id = same ? e.info.name + "#" + std::to_string(same + 1) : e.info.name;
      ULONG bytes = 0;
      const HMIDIIN dev = reinterpret_cast<HMIDIIN>(static_cast<UINT_PTR>(i));
      if (midiInMessage(dev, DRV_QUERYDEVICEINTERFACESIZE, reinterpret_cast<DWORD_PTR>(&bytes), 0) == MMSYSERR_NOERROR &&
          bytes >= sizeof(wchar_t)) {
        std::vector<wchar_t> buf(bytes / sizeof(wchar_t) + 1, L'\0');
        if (midiInMessage(dev, DRV_QUERYDEVICEINTERFACE, reinterpret_cast<DWORD_PTR>(buf.data()), bytes) ==
            MMSYSERR_NOERROR)
          e.path = buf.data();
        e.info.port = utf8(e.path.c_str());
      }
      out.push_back(std::move(e));
    }
    return out;
  }
  std::mutex mu_;  // ports_ and their paths; never held while a driver is called
  std::vector<std::unique_ptr<Port>> ports_;
  HCMNOTIFICATION notify_ = nullptr;
};

}  // namespace

std::unique_ptr<MidiInBackend> createWinmmMidiBackend() { return std::make_unique<WinmmBackend>(); }

}  // namespace musian

#endif  // _WIN32
