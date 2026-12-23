#include <gtest/gtest.h>

#include <chrono>
#include <filesystem>
#include <sstream>
#include <thread>
#include <vector>

#include "engine.h"
#include "export/export_job.h"
#include "io/audio_file.h"
#include "io/wav_writer.h"
#include "platform/fake_capture.h"
#include "test_dir.h"

// Paths past 260 characters, as every reader and writer of the engine meets them.
#ifdef _WIN32
namespace fs = std::filesystem;
using musian::Engine;
using musian::osPath;

namespace {
constexpr int kRate = 48000;

std::string u8(const fs::path& p) {
  const auto s = p.u8string();
  return std::string(s.begin(), s.end());
}
struct LongDir {
  LongDir() : root(processTempDir() / "long") {
    path = root;
    while (path.native().size() < 300) path /= fs::path(u8"uma pasta comprida com ação 0123456789");
    ok = musian::makeFolders(path);
  }
  ~LongDir() {
    std::error_code ec;
    fs::remove_all(osPath(path).parent_path(), ec);
    for (fs::path p = path; p != root.parent_path(); p = p.parent_path()) fs::remove(osPath(p), ec);
  }
  fs::path root, path;
  bool ok = false;
};
bool writeDc(const fs::path& p, int frames) {
  musian::WavWriter w;
  const std::vector<float> v(static_cast<size_t>(frames), 0.5f);
  return w.open(p, kRate, 2, musian::WavWriter::kFloat32) && w.write(v.data(), v.data(), frames) && w.finish();
}
bool there(const fs::path& p) {
  std::error_code ec;
  return fs::is_regular_file(osPath(p), ec);
}
int waitExport(Engine& e) {
  const auto t0 = std::chrono::steady_clock::now();
  while (e.exportState() == musian::ExportJob::kRunning && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(60))
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  return e.exportState();
}
}  // namespace

TEST(LongPath, TheSystemForm) {
  EXPECT_EQ(osPath(L"C:\\a\\b.wav"), fs::path(L"C:\\a\\b.wav"));
  EXPECT_EQ(osPath(L"b.wav"), fs::path(L"b.wav"));
  const std::wstring deep(300, L'x');
  EXPECT_EQ(osPath(L"C:/a/./c/../" + deep).native(), L"\\\\?\\C:\\a\\" + deep);
  EXPECT_EQ(osPath(L"\\\\nas\\som\\" + deep).native(), L"\\\\?\\UNC\\nas\\som\\" + deep);
  EXPECT_EQ(osPath(L"//nas/som/" + deep).native(), L"\\\\?\\UNC\\nas\\som\\" + deep);
  EXPECT_EQ(osPath(L"\\\\?\\C:\\" + deep).native(), L"\\\\?\\C:\\" + deep);
  EXPECT_EQ(osPath(deep).native(), L"\\\\?\\" + (fs::current_path() / deep).native());
}

TEST(LongPath, ReadEverywhere) {
  LongDir d;
  ASSERT_TRUE(d.ok);
  const fs::path p = d.path / L"som.wav";
  ASSERT_TRUE(writeDc(p, 9600));
  ASSERT_TRUE(there(p));
  EXPECT_FALSE(there(p.native() + L".tmp"));
  Engine e(kRate, nullptr);
  EXPECT_GT(e.addChannel(u8(p)), 0);
  EXPECT_GT(e.loadClip(e.addTrack(), u8(p), 0), 0);
  EXPECT_GT(e.editOpen(u8(p)), 0);
  float pk[2] = {};
  EXPECT_EQ(musian::fileOverview(u8(p), pk, 1, nullptr, nullptr, nullptr, nullptr), 1);
  EXPECT_FLOAT_EQ(pk[1], 0.5f);
  ASSERT_EQ(e.previewFile(u8(p), 1.f), 0);
  std::vector<float> o(960);
  for (int i = 0; i < 5000 && o[0] == 0.f && e.previewFilePos() >= 0; ++i) {
    e.renderOffline(o.data(), 480);
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  EXPECT_NE(o[0], 0.f);
  // Relative to a short folder, long as a whole.
  const fs::path before = fs::current_path();
  fs::current_path(d.root);
  EXPECT_GT(e.addChannel(u8(fs::relative(p, d.root))), 0);
  fs::current_path(before);
}

TEST(LongPath, ExportAndEditorSave) {
  LongDir d;
  ASSERT_TRUE(d.ok);
  const fs::path src = processTempDir() / "short.wav";
  ASSERT_TRUE(writeDc(src, 4800));
  Engine e(kRate, nullptr);
  const int ch = e.addChannel(u8(src));
  ASSERT_GT(ch, 0);
  ASSERT_EQ(e.setStep(ch, 0, true), 0);
  ASSERT_EQ(e.routeChannel(ch, 1), 0);
  ASSERT_EQ(e.exportStart(u8(d.path / L"mix.wav"), 2, 2, 1, 1, false), 0);
  ASSERT_EQ(waitExport(e), musian::ExportJob::kDone);
  EXPECT_TRUE(there(d.path / L"mix.wav"));
  EXPECT_EQ(e.exportFiles(), u8(d.path / L"mix.wav"));  // plain, not the system form
  ASSERT_EQ(e.exportStart(u8(d.path / L"split.wav"), 2, 2, 1, 1, true), 0);
  ASSERT_EQ(waitExport(e), musian::ExportJob::kDone);
  EXPECT_TRUE(there(d.path / L"split_Master.wav"));
  EXPECT_TRUE(there(d.path / L"split_Insert 1.wav"));
  const int h = e.editOpen(u8(src));
  ASSERT_GT(h, 0);
  EXPECT_EQ(e.editSave(h, u8(d.path / L"edit.wav")), 0);
  EXPECT_TRUE(there(d.path / L"edit.wav"));
}

TEST(LongPath, TakesAndTheirNumbers) {
  LongDir d;
  ASSERT_TRUE(d.ok);
  Engine e(kRate, nullptr);
  auto b = std::make_unique<musian::FakeCaptureBackend>(kRate, 1, 0);
  auto* mic = b.get();
  e.setCaptureBackend(std::move(b));
  const fs::path folder = d.path / L"tomadas";  // made by the engine
  ASSERT_EQ(e.setRecordFolder(u8(folder)), 0);
  const std::string id = "fake-1";
  ASSERT_EQ(e.insertSetInput(1, &id, 0), 0);
  ASSERT_EQ(e.insertArm(1, true), 0);
  std::vector<float> o(960);
  for (int pass = 1; pass <= 2; ++pass) {
    ASSERT_EQ(e.recordSet(true, false), 0);
    e.play();
    for (int i = 0; i < 20; ++i) {
      mic->last->feed(480);
      e.renderOffline(o.data(), 480);
    }
    e.stop();
    e.renderOffline(o.data(), 480);
    for (int i = 0; i < 10000 && e.recordState() == 2; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    EXPECT_EQ(e.recordState(), 3);
    const fs::path take = folder / ("Insert 1_" + std::to_string(pass) + ".wav");
    EXPECT_TRUE(there(take));
    EXPECT_NE(e.recordTakes().find("|" + u8(take) + "|"), std::string::npos);
  }
}
#endif
