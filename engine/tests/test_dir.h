#pragma once

#include <filesystem>
#include <random>
#include <string>
#include <system_error>

// A temp folder of this process alone (ctest runs one process per test, and
// other checkouts may run the same tests at once). Deleted when it exits.
inline const std::filesystem::path& processTempDir() {
  struct Dir {
    std::filesystem::path path;
    Dir() {
      std::random_device rd;
      path = std::filesystem::temp_directory_path() /
             ("musian_test_" + std::to_string(rd()) + "_" + std::to_string(rd()));
      std::filesystem::create_directories(path);
    }
    ~Dir() {
      std::error_code ec;
      std::filesystem::remove_all(path, ec);
    }
  };
  static const Dir dir;
  return dir.path;
}
