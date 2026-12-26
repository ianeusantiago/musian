#pragma once
// Helpers shared by the WASAPI output and capture (Windows only).
#ifdef _WIN32

#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <mmdeviceapi.h>
#include <mmreg.h>

#include <string>

namespace musian {

// PKEY_Device_FriendlyName (functiondiscoverykeys_devpkey.h), defined here to avoid GUID linkage.
inline const PROPERTYKEY kFriendlyName = {{0xa45c254e, 0xdf1c, 0x4efd, {0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0}}, 14};

template <class T>
void safeRelease(T*& p) {
  if (p) {
    p->Release();
    p = nullptr;
  }
}

inline std::string toUtf8(const wchar_t* w) {
  if (!w) return {};
  const int n = WideCharToMultiByte(CP_UTF8, 0, w, -1, nullptr, 0, nullptr, nullptr);
  if (n <= 1) return {};
  std::string s(static_cast<size_t>(n - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, w, -1, s.data(), n, nullptr, nullptr);
  return s;
}
inline std::wstring toWide(const std::string& s) {
  const int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
  if (n <= 1) return {};
  std::wstring w(static_cast<size_t>(n - 1), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, w.data(), n);
  return w;
}

enum class SampleKind { Float32, Int16, Int24, Int32 };

inline bool kindOf(const WAVEFORMATEX* f, SampleKind* k) {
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

inline std::string endpointId(IMMDevice* d) {
  LPWSTR w = nullptr;
  std::string id;
  if (SUCCEEDED(d->GetId(&w))) id = toUtf8(w);
  if (w) CoTaskMemFree(w);
  return id;
}

inline std::string endpointName(IMMDevice* d) {
  std::string name;
  IPropertyStore* ps = nullptr;
  if (SUCCEEDED(d->OpenPropertyStore(STGM_READ, &ps))) {
    PROPVARIANT v;
    PropVariantInit(&v);
    if (SUCCEEDED(ps->GetValue(kFriendlyName, &v)) && v.vt == VT_LPWSTR) name = toUtf8(v.pwszVal);
    PropVariantClear(&v);
    safeRelease(ps);
  }
  return name;
}

}  // namespace musian

#endif  // _WIN32
