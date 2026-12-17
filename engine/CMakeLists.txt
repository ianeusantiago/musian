cmake_minimum_required(VERSION 3.22)
project(musian_engine LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(WIN32)
  add_compile_definitions(NOMINMAX)  # windows.h min/max macros break std::min
endif()

option(MUSIAN_BUILD_TESTS "Build engine unit tests" ON)
option(MUSIAN_ENGINE_SHARED "Build musian_engine as a shared library (Android)" OFF)

include(FetchContent)
# Third-party audio libs (needed by the engine itself, also on Android).
FetchContent_Declare(dr_libs
  GIT_REPOSITORY https://github.com/mackron/dr_libs.git
  GIT_TAG dfbebc36e7a17a0f9511798c1bd77d96f0e74413)
FetchContent_Declare(r8brain
  GIT_REPOSITORY https://github.com/avaneev/r8brain-free-src.git
  GIT_TAG 3c930bf6825c0cfea4a813210c83b1a650c820b5) # version-6.5
FetchContent_MakeAvailable(dr_libs r8brain)

# r8brain support code, built without our -Werror flags.
add_library(musian_r8brain STATIC ${r8brain_SOURCE_DIR}/r8bbase.cpp)
target_include_directories(musian_r8brain SYSTEM PUBLIC ${r8brain_SOURCE_DIR})
add_library(musian_dr_libs INTERFACE)
target_include_directories(musian_dr_libs SYSTEM INTERFACE ${dr_libs_SOURCE_DIR})

if(MUSIAN_ENGINE_SHARED)
  set(MUSIAN_ENGINE_KIND SHARED)
else()
  set(MUSIAN_ENGINE_KIND STATIC)
endif()
add_library(musian_engine ${MUSIAN_ENGINE_KIND} src/core/transport.cpp src/core/timeline.cpp src/io/audio_file.cpp
  src/io/dr_libs_impl.cpp src/engine.cpp src/engine_c_api.cpp)
target_link_libraries(musian_engine PRIVATE musian_r8brain musian_dr_libs)
if(ANDROID)
  # Oboe target comes from engine/android/CMakeLists.txt (FetchContent, 1.9.3).
  target_sources(musian_engine PRIVATE src/platform/oboe_device.cpp)
  target_link_libraries(musian_engine PRIVATE oboe log)
  set_target_properties(musian_engine musian_r8brain PROPERTIES POSITION_INDEPENDENT_CODE ON)
  # Only MUSIAN_API (C API) symbols are exported.
  set_target_properties(musian_engine PROPERTIES CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN ON)
  target_link_options(musian_engine PRIVATE -Wl,--exclude-libs,ALL)
endif()
if(WIN32)
  target_sources(musian_engine PRIVATE src/platform/wasapi_device.cpp)
  target_link_libraries(musian_engine PRIVATE ole32 avrt)
  if(MUSIAN_ENGINE_SHARED)
    target_compile_definitions(musian_engine PRIVATE MUSIAN_BUILDING_DLL)
  endif()
endif()
# dr_libs implementations live in one TU of ours; silence third-party warnings there.
if(MSVC)
  set_source_files_properties(src/io/dr_libs_impl.cpp PROPERTIES COMPILE_OPTIONS "/W0")
else()
  set_source_files_properties(src/io/dr_libs_impl.cpp PROPERTIES COMPILE_OPTIONS "-w")
endif()
target_include_directories(musian_engine PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/src)
target_include_directories(musian_engine PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
if(MSVC)
  target_compile_options(musian_engine PRIVATE /W4 /WX /wd4324)  # C4324: intentional alignas padding
else()
  target_compile_options(musian_engine PRIVATE -Wall -Wextra -Werror)
endif()

if(MUSIAN_BUILD_TESTS)
  FetchContent_Declare(googletest
    URL https://github.com/google/googletest/archive/refs/tags/v1.15.2.zip
    DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
  set(gtest_force_shared_crt ON CACHE BOOL "" FORCE)
  set(INSTALL_GTEST OFF CACHE BOOL "" FORCE)
  FetchContent_MakeAvailable(googletest)

  enable_testing()
  include(GoogleTest)
  add_executable(musian_tests tests/smoke_test.cpp tests/spsc_queue_test.cpp tests/transport_test.cpp
    tests/audio_file_test.cpp tests/timeline_test.cpp tests/engine_api_test.cpp)
  target_include_directories(musian_tests PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
  target_link_libraries(musian_tests PRIVATE musian_engine musian_dr_libs GTest::gtest_main)
  if(MSVC)
    target_compile_options(musian_tests PRIVATE /W4 /WX /wd4324)
  else()
    target_compile_options(musian_tests PRIVATE -Wall -Wextra -Werror)
  endif()
  if(WIN32)
    target_sources(musian_tests PRIVATE tests/wasapi_device_test.cpp)
  endif()
  gtest_discover_tests(musian_tests)
endif()
