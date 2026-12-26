#ifdef _WIN32

#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <thread>

#include "musian/musian_engine.h"
#include "platform/audio_device.h"

namespace {

TEST(WasapiDevice, OpensDefaultEndpointAndCallsBack) {
  auto dev = musian::createWasapiDevice();
  std::atomic<int> calls{0};
  if (!dev->open(48000, [&](float* out, int n) { std::fill(out, out + 2 * n, 0.f); calls++; }))
    GTEST_SKIP() << "no output device on this machine";
  std::this_thread::sleep_for(std::chrono::milliseconds(200));
  dev->close();
  int after = calls.load();
  EXPECT_GT(after, 0);
  EXPECT_GT(dev->bufferFrames(), 0);
  std::this_thread::sleep_for(std::chrono::milliseconds(50));
  EXPECT_EQ(calls.load(), after);  // no callback after close()
}

TEST(WasapiDevice, CloseWithoutOpenAndDoubleCloseAreSafe) {
  auto d = musian::createWasapiDevice();
  d->close();
  d->close();
}

TEST(WasapiDevice, ReopenAfterClose) {
  auto d = musian::createWasapiDevice();
  auto silence = [](float* out, int n) { std::fill(out, out + 2 * n, 0.f); };
  if (!d->open(48000, silence)) GTEST_SKIP() << "no output device on this machine";
  d->close();
  EXPECT_TRUE(d->open(48000, silence));
  d->close();
}

// Nothing is opened here: any answer is fine with or without a device.
TEST(WasapiDevice, QuestionsNeedNoOpenStream) {
  auto d = musian::createWasapiDevice();
  const auto list = d->outputs();
  int defaults = 0;
  for (const auto& o : list) {
    EXPECT_FALSE(o.id.empty());
    EXPECT_FALSE(o.name.empty());
    EXPECT_TRUE(d->present(o.id));
    defaults += o.isDefault;
  }
  EXPECT_LE(defaults, 1);
  EXPECT_FALSE(d->present("no such device"));
  musian::OutputCaps c;
  EXPECT_NE(d->caps("no such device", musian::OutputMode::Shared, 48000, &c), 0);
  EXPECT_NE(d->openWith({"no such device", musian::OutputMode::Shared, 0}, 48000, [](float*, int) {}), 0);
  EXPECT_TRUE(d->deviceId().empty());
}

TEST(WasapiDevice, EngineStartStopViaCApi) {
  MusianEngine* e = musian_create(48000);
  ASSERT_NE(e, nullptr);
  int rc = musian_start_device(e);
  if (rc == -1 || rc == -2) {
    musian_destroy(e);
    GTEST_SKIP() << "no output device (rc=" << rc << ")";
  }
  EXPECT_EQ(rc, 0);
  std::this_thread::sleep_for(std::chrono::milliseconds(100));
  EXPECT_EQ(musian_device_healthy(e), 1);
  EXPECT_EQ(musian_start_device(e), 0);  // healthy: no-op
  musian_stop_device(e);
  musian_destroy(e);
}

}  // namespace

#endif  // _WIN32
