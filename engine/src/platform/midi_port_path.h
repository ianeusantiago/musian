#pragma once

#include <cwctype>
#include <string_view>

namespace musian {

// Two device interface paths of one plugged-in device. The part before the last
// '#' names the device; the class and the reference string after it differ
// between winmm's path and the one a removal notice carries.
inline bool sameMidiDevice(std::wstring_view a, std::wstring_view b) {
  const auto device = [](std::wstring_view p) {
    const size_t at = p.rfind(L"#{");
    return at == std::wstring_view::npos ? p : p.substr(0, at);
  };
  a = device(a);
  b = device(b);
  if (a.empty() || a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); ++i)
    if (std::towlower(static_cast<std::wint_t>(a[i])) != std::towlower(static_cast<std::wint_t>(b[i]))) return false;
  return true;
}

}  // namespace musian
