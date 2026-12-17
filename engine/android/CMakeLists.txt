# Android shared library: libmusian_engine.so (loaded by the Flutter app via dart:ffi).
cmake_minimum_required(VERSION 3.22)
project(musian_engine_android LANGUAGES C CXX)

set(MUSIAN_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(MUSIAN_ENGINE_SHARED ON CACHE BOOL "" FORCE)

# Oboe 1.9.3 declares cmake_minimum_required < 3.5, rejected by CMake 4.
set(CMAKE_POLICY_VERSION_MINIMUM 3.5)
include(FetchContent)
FetchContent_Declare(oboe
  GIT_REPOSITORY https://github.com/google/oboe.git
  GIT_TAG 1.9.3)
FetchContent_MakeAvailable(oboe)
# Treat Oboe headers as system headers (engine builds with -Werror).
get_target_property(_oboe_inc oboe INTERFACE_INCLUDE_DIRECTORIES)
set_target_properties(oboe PROPERTIES INTERFACE_SYSTEM_INCLUDE_DIRECTORIES "${_oboe_inc}")

# Reuses the engine's own target and source list.
add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/.. ${CMAKE_BINARY_DIR}/engine)
