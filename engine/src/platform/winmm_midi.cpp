#ifdef _WIN32

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <mmsystem.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <thread>

#include "platform/midi_in.h"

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
  std::vector<MidiInInfo> devices() override {
    const std::vector<Entry> now = read();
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

  std::unique_ptr<MidiSource> open(const std::string& id, MidiSource::Callback cb, int* err) override {
    const std::vector<Entry> now = read();
    const auto it = std::find_if(now.begin(), now.end(), [&](const Entry& e) { return e.info.id == id; });
    if (it == now.end()) {
      *err = kMissing;
      return nullptr;
    }
    Port* port = nullptr;
    for (auto& p : ports_)
      if (!p->open.load(std::memory_order_acquire) && p->busy.load(std::memory_order_acquire) == 0) port = p.get();
    if (!port) port = ports_.emplace_back(std::make_unique<Port>()).get();
    port->cb = std::move(cb);
    port->path = it->path;
    port->id = id;
    port->lost.store(false, std::memory_order_release);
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
      }
      out.push_back(std::move(e));
    }
    return out;
  }
  std::vector<std::unique_ptr<Port>> ports_;
};

}  // namespace

std::unique_ptr<MidiInBackend> createWinmmMidiBackend() { return std::make_unique<WinmmBackend>(); }

}  // namespace musian

#endif  // _WIN32
