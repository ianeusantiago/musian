cmake_minimum_required(VERSION 3.22)
project(musian_engine LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(WIN32)
  add_compile_definitions(NOMINMAX)  # windows.h min/max macros break std::min
endif()

option(MUSIAN_BUILD_TESTS "Build engine unit tests" ON)
option(MUSIAN_ENGINE_SHARED "Build musian_engine as a shared library (Windows DLL for the app)" OFF)

include(FetchContent)
# Third-party audio libs (needed by the engine itself).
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
add_library(musian_engine ${MUSIAN_ENGINE_KIND} src/core/transport.cpp src/core/timeline.cpp src/core/automation.cpp src/core/metronome.cpp src/core/tempo_map.cpp src/core/ins_mod.cpp src/core/sampler.cpp src/core/note_fx.cpp src/core/sequencer.cpp src/core/stretcher.cpp src/core/stretch_cache.cpp src/core/mixer.cpp src/core/scope_tap.cpp src/core/spectrum.cpp src/core/loudness.cpp src/core/load_meter.cpp src/synth/synth_engine.cpp src/instruments/instrument.cpp src/instruments/instrument_base.cpp src/instruments/kick.cpp src/instruments/wavetables.cpp src/instruments/tri_osc.cpp src/instruments/drum_pads.cpp src/fx/filter.cpp src/fx/delay.cpp src/fx/reverb.cpp
  src/fx/compressor.cpp src/fx/limiter.cpp src/fx/distortion.cpp
  src/fx/param_eq.cpp src/fx/multiband.cpp src/fx/gate.cpp src/fx/transient.cpp
  src/fx/chorus.cpp src/fx/flanger.cpp src/fx/phaser.cpp src/fx/saturation.cpp src/fx/bitcrusher.cpp src/fx/utility.cpp src/fx/visualizer.cpp
  src/fx/fx_factory.cpp src/io/audio_file.cpp
  src/io/dr_libs_impl.cpp src/io/wav_writer.cpp src/export/export_job.cpp src/core/input_bus.cpp src/core/live_notes.cpp src/core/file_preview.cpp src/record/recorder.cpp src/edit/edit_buffer.cpp src/engine.cpp src/engine_output.cpp src/engine_c_api.cpp)
target_link_libraries(musian_engine PRIVATE musian_r8brain musian_dr_libs)
# Vendored Signalsmith Stretch 1.4.0 + Signalsmith Linear 0.6.4 (header-only; see third_party/README.md).
target_include_directories(musian_engine SYSTEM PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}/third_party/signalsmith-stretch/include
  ${CMAKE_CURRENT_SOURCE_DIR}/third_party/signalsmith-linear/include)
if(MSVC)
  set_source_files_properties(src/core/stretcher.cpp PROPERTIES COMPILE_OPTIONS "/bigobj;/W0")
else()
  set_source_files_properties(src/core/stretcher.cpp PROPERTIES COMPILE_OPTIONS "-w")
endif()
if(WIN32)
  target_sources(musian_engine PRIVATE src/platform/wasapi_device.cpp src/platform/wasapi_capture.cpp src/platform/winmm_midi.cpp)
  target_link_libraries(musian_engine PRIVATE ole32 avrt shell32 winmm cfgmgr32)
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
    tests/audio_file_test.cpp tests/timeline_test.cpp tests/engine_api_test.cpp tests/metronome_test.cpp
    tests/sequencer_test.cpp tests/sampler_test.cpp tests/stretch_test.cpp tests/notes_test.cpp tests/mixer_test.cpp tests/fx_test.cpp tests/synth_test.cpp
    tests/wav_writer_test.cpp tests/export_test.cpp tests/automation_test.cpp tests/automation_replay_test.cpp tests/recording_test.cpp tests/edit_test.cpp
    tests/sampler_params_test.cpp tests/sampler_ins_test.cpp tests/note_fx_test.cpp tests/note_props_test.cpp
    tests/step_props_test.cpp tests/layer_test.cpp tests/tempo_map_test.cpp tests/fx_part1_test.cpp tests/fx_part2_test.cpp tests/tempo_sync_test.cpp tests/file_preview_test.cpp tests/long_path_test.cpp tests/mixer_extras_test.cpp
    tests/instrument_refactor_test.cpp tests/kick_test.cpp tests/triosc_test.cpp tests/drumpads_test.cpp tests/note_order_test.cpp tests/output_device_test.cpp tests/pan_law_test.cpp
    tests/scope_test.cpp tests/loudness_test.cpp tests/live_notes_test.cpp tests/midi_in_test.cpp)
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
