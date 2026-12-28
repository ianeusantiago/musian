#pragma once

#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "core/output_choice.h"
#include "core/auto_value.h"
#include "core/automation.h"
#include "core/file_preview.h"
#include "core/metronome.h"
#include "core/mixer.h"
#include "core/note_fx.h"
#include "core/pan_law.h"
#include "core/sampler.h"
#include "core/spsc_queue.h"
#include "core/stretch_cache.h"
#include "core/timeline.h"
#include "core/transport.h"
#include "export/export_job.h"
#include "instruments/instrument.h"
#include "core/input_bus.h"
#include "core/live_notes.h"
#include "edit/edit_buffer.h"
#include "platform/audio_device.h"
#include "platform/midi_in.h"
#include "platform/wasapi_capture.h"
#include "record/recorder.h"

namespace musian {

class DrumPads;

// The output as it is now.
struct OutputInfo {
  enum State { kStopped = 0, kRunning = 1, kSubstitute = 2, kLost = 3 };
  int state = kStopped;
  int reason = 0;  // OutputError: why the chosen output is not the one playing
  OutputMode mode = OutputMode::Shared;
  int bufferFrames = 0;
  int latencyFrames = 0;  // measured, 0 = not yet
  std::string id, name;
};

// Engine facade. Control-thread methods are serialized by the caller and also
// guarded by a mutex the audio thread never touches. render() is real-time
// safe and is shared by the device callback and offline rendering.
class Engine : private ExportJob::Host, private LiveNotes::Host {
 public:
  static constexpr int kMaxBlock = 4096;
  static_assert(Mixer::kMaxBlock >= kMaxBlock, "mixer buses must hold a full engine block");
  static constexpr int kUnknownTrack = -100;

  using DeviceFactory = std::function<std::unique_ptr<AudioDevice>()>;
  explicit Engine(int sampleRate, DeviceFactory factory = createAudioDevice);
  ~Engine() override;
  Engine(const Engine&) = delete;
  Engine& operator=(const Engine&) = delete;

  // Control thread.
  int startDevice();
  void stopDevice();
  // Choosing the output (engine_output.cpp; codes in OutputError).
  // The list as last read by outputDeviceCount() (the C API indexes it).
  int outputDeviceCount();
  int outputDeviceInfo(int index, OutputDeviceInfo* out);
  int outputCaps(const std::string& id, OutputMode mode, OutputCaps* out);
  // Stopped: kept for startDevice(). Running: switches now; when refused, the
  // device that was playing goes on and the choice does not change.
  int setOutput(const OutputConfig& c);
  // Lost device -> substitute, chosen device back, new Windows default. Call
  // about once a second. 1 when the output changed.
  int pollOutput();
  OutputInfo outputInfo();
  int sampleRate() const { return sampleRate_; }
  int addTrack();
  int loadClip(int trackId, const std::string& path, int64_t start);
  int moveClip(int clipId, int trackId, int64_t start);
  int removeClip(int clipId);
  int64_t clipLength(int clipId);
  int clipRegion(int clipId, int64_t* offset, int64_t* length, int64_t* bufferFrames);
  int clipPeaks(int clipId, float* outMinMax, int bins);
  void setTrackVolume(int trackId, float v);
  void setTrackPan(int trackId, float p);
  void setTrackMute(int trackId, bool m);
  void setTrackSolo(int trackId, bool s);
  // 0, or kStillWriting: Record is on and the last take is still being written.
  // Then nothing begins (it would play without recording) and nothing changes.
  static constexpr int kStillWriting = -2;
  int play();
  void stop();
  void pause();  // stop, and the playhead stays
  int setBpm(double bpm);
  int setLoop(int64_t s, int64_t e, bool enabled);
  // Tempo map (SONG timeline): sorted points, bpm 10..522, curve 0 linear /
  // 1 step; empty = constant project BPM. 0 ok, -1 invalid.
  int setTempoMap(const TempoMap::Point* pts, int n);
  // Sorted ticks >= 0, num 1..32, den 1/2/4/8/16/32; empty = 4/4. 0 / -1.
  int setTimeSignatures(const TimeSigMap::Sig* sigs, int n);
  // Loop region in ticks through the tempo map (0, 0 = none). 0 / -1.
  int setLoopRegion(int64_t startTick, int64_t endTick);
  int placeClipTicks(int clipId, int trackId, double startTick, double lengthTicks);
  int clipTicks(int clipId, double* startTick, double* lengthTicks);
  double tickToFrame(double tick);
  double frameToTick(double frame);
  int64_t barAtTick(int64_t tick);
  int seek(int64_t frame);
  void setMetronome(bool on) { metronome_on_.store(on, std::memory_order_release); }
  void setMasterVolume(float v);
  int setClipRegion(int clipId, int64_t offset, int64_t length);
  int setClipGain(int clipId, float gain);
  int setClipMute(int clipId, bool muted);
  int duplicateClip(int clipId, int trackId, int64_t start);
  // Channel rack (0 ok; -1 invalid argument; kUnknownTrack unknown channel).
  int addChannel(const std::string& path);  // id > 0, or -LoadError
  int setChannelSample(int ch, const std::string& path);  // 0, -LoadError, -1 synth
  // Channel played by an instrument (Instrument::Type): id > 0, -1 unknown type.
  int addInstrumentChannel(int type);
  int addSynthChannel() { return addInstrumentChannel(Instrument::kSynth); }  // "Musian Synth"
  // Normalised synth parameter (synth/synth_params.h). -1 bad index/value or
  // not a synth channel; kUnknownTrack unknown channel.
  int synthParam(int ch, int param, float value01);
  // Any instrument channel (the synth too): 0, -1 bad index/value or no
  // instrument, kUnknownTrack. Get: the live automated value while automation
  // targets it; NaN if invalid.
  int instrumentParam(int ch, int param, float value01);
  float instrumentGet(int ch, int param);
  // Drum Pads: pad 0..15, layer 0..3, velocities lo < hi in 0..1. The file is
  // decoded here (off mu_) and handed to the audio thread lock-free. path null
  // = only the range of a loaded layer. 0, -1/-2/-3 load errors, -4 bad
  // arguments / no Drum Pads channel / empty layer, kUnknownTrack.
  int padSetLayer(int ch, int pad, int layer, const std::string* path, float velLo, float velHi);
  int padClearLayer(int ch, int pad, int layer);  // 0, -1, kUnknownTrack
  int padSetInsert(int ch, int pad, int insert);  // insert -1 = the channel's; same codes
  int previewPad(int ch, int pad, float velocity);
  int instrumentType(int ch);  // Instrument::Type, 0 sampler / layer, kUnknownTrack
  int removeChannel(int ch);
  int setChannelVolume(int ch, float v);  // 0..1.25
  int setChannelPan(int ch, float p);     // -1..1
  int setChannelMute(int ch, bool m);
  int setChannelSolo(int ch, bool s);
  // Sampler channel settings (param ids/ranges in musian_engine.h): 0 ok,
  // -1 unknown channel, -2 bad param, -3 out of range. Get: NaN if invalid.
  int setSamplerParam(int ch, int param, float v);
  float samplerParam(int ch, int param);
  // INS tab (see musian_channel_ins_param).
  int setInsParam(int ch, int target, int param, float v);
  float insParam(int ch, int target, int param);
  // Misc tab (see musian_channel_misc_param), both channel kinds.
  int setMiscParam(int ch, int param, float v);
  float miscParam(int ch, int param);
  int noteFxDropped(int ch);  // -1 unknown channel
  // Patterns (Pattern::kDefaultId = 1 exists from the start). The step/notes/
  // length setters without a pattern id act on the current pattern.
  int createPattern();               // new id (> 0, empty, 16 steps) or -1 (999 exist)
  int deletePattern(int id);         // also removes its clips; -1 unknown or last one
  int selectPattern(int id);         // current pattern (PAT mode, setters); -1 unknown
  int setPatternLengthOf(int id, int steps);  // 1..512; -1 invalid
  int setStepIn(int pattern, int ch, int step, bool on);
  // Step with properties (pattern < 0: current). Validated by the C API.
  int setStepExIn(int pattern, int ch, int step, bool on, const StepProps& p);
  int stepExIn(int pattern, int ch, int step, bool* on, StepProps* p);  // any step 0..511
  // Layer channels (see musian_add_layer_channel).
  int addLayerChannel();
  int setLayerChildren(int layer, const int* ids, int count);
  int layerChildren(int layer, int* out, int cap);
  int setChannelNotesIn(int pattern, int ch, const int32_t* start, const int32_t* length,
                        const uint8_t* pitch, const float* velocity, const uint8_t* muted, int count);
  // Pattern clip on a track (timeline frames; offset = pattern-local frame at
  // the clip start). Clip id, -1 invalid/unknown pattern, kUnknownTrack.
  int addPatternClip(int trackId, int pattern, int64_t start, int64_t length, int64_t offset);
  int setStep(int ch, int step, bool on);  // 0 <= step < pattern length
  int setPatternLength(int steps);         // 1..512
  int setSwing(float swing);               // 0..1
  int setPanLaw(int law);                  // PanLaw; 0 / -1
  int setSongMode(bool song);              // false = PAT (default)
  // Automation clips (SONG only; target kinds in core/automation.h). Values
  // are applied every kAutoTick timeline frames (ticks aligned to multiples
  // of kAutoTick, also cut at the loop end), at the tick start.
  static constexpr int kAutoTick = 64;
  int automationCreate(AutoTarget t);  // id > 0, -1 bad target
  // Replaces the points (ticks >= 0, value 0..1, tension -1..1, type
  // 0..kCurveCount-1; tension/type may be null = 0). count 0..65536. -1 bad args.
  int automationSetPoints(int id, const float* ticks, const float* v, const float* tension, const int* type,
                          int count);
  int automationDelete(int id);  // also removes its clips; -1 unknown
  // Clip id, -1 bad args/unknown automation, kUnknownTrack.
  int addAutomationClip(int trackId, int id, int64_t start, int64_t length, int64_t offset);
  float automationValue(AutoTarget t);  // last applied 0..1, -1 never automated
  int previewChannel(int ch);
  // Piano roll: replaces the channel's notes (count 0..4096; start >= 0,
  // length >= 1, pitch <= 127, velocity 0..1; muted may be null). -1 and no
  // change on any invalid note.
  int setChannelNotes(int ch, const int32_t* start, const int32_t* length, const uint8_t* pitch,
                      const float* velocity, const uint8_t* muted, int count);
  // Same with per-note properties (already validated; pattern < 0 = current).
  int setChannelNoteList(int pattern, int ch, std::vector<Note> notes);
  int previewNote(int ch, int pitch, float velocity);  // one-shot, now
  // Live playing and MIDI input (core/live_notes.h). 0 ok, -1 bad argument,
  // kUnknownTrack, -2 queue full (nothing renders).
  static constexpr int kMidiInputs = LiveNotes::kSlots - 1;
  int liveNoteOn(int ch, int pitch, float velocity);
  int liveNoteOff(int ch, int pitch);
  int livePanic();
  void setMidiBackend(std::unique_ptr<MidiInBackend> b);  // replaces winmm (tests)
  int midiInCount();  // reads the devices again; lost ones are closed
  int midiInInfo(int index, MidiInInfo* out, int* handle);  // handle 0 = not open
  // Handle > 0 (the same while it stays open), MidiInBackend's codes, -5 all inputs taken.
  int midiInOpen(const std::string& id);
  int midiInClose(int handle);
  int midiInState(int handle);  // 1 open, 0 closed or unplugged
  int midiInConfig(int handle, int curve, float bendSemis);
  int midiSetTarget(int ch);  // 0 = none
  int midiPoll(LiveStamp* out, int cap);
  int64_t midiDropped() const { return live_->dropped(); }
  int recordSetNotes(bool on);
  int recordSetAudio(bool on);  // off: a pass takes no input
  int midiInRescan();           // midiInCount() on a thread of its own; midiInScans() so far
  int midiInScans() const { return midiScans_.load(std::memory_order_acquire); }
  int midiInListed();
  int liveHeldForTest() const { return live_->heldForTest(); }
  void setLiveClockForTest(std::function<int64_t()> ns) { liveNow_ = std::move(ns); }  // before startDevice
  // Time-stretch to the project BPM (on by default). A clip/channel with an
  // original BPM keeps its current buffer until the worker has the stretched
  // one, then swaps it in (clip offset/length rescaled to the new buffer).
  int setStretchEnabled(bool on);
  int setOriginalBpm(int id, bool isChannel, double bpm);  // 0 or 20..999
  // Bumped after each swap made by the worker (poll to refresh clip lengths).
  uint64_t stretchGeneration() const { return stretchGen_.load(std::memory_order_acquire); }
  // Tests.
  void pauseStretchWorker(bool paused) { stretch_.setPaused(paused); }
  bool waitStretchIdle(int timeoutMs) { return stretch_.waitIdle(timeoutMs); }
  int stretchJobsRun() const { return stretch_.jobsRun(); }
  int stretchCachedForClip(int clipId);
  const Pattern* patternForTest(int id) {
    std::lock_guard lk(mu_);
    return findPattern(id);
  }
  int64_t position() const { return position_.load(std::memory_order_acquire); }
  void masterPeak(float* l, float* r);
  // Mixer (insert 0 = Master, 1..64). 0 ok, -1 invalid argument; routing an
  // unknown channel/track returns kUnknownTrack.
  int setInsertVolume(int i, float v) { return mixer_.setVolume(i, v); }
  int setInsertPan(int i, float p) { return mixer_.setPan(i, p); }
  int setInsertMute(int i, bool m) { return mixer_.setMute(i, m); }
  int setInsertSolo(int i, bool s) { return mixer_.setSolo(i, s); }
  int setInsertStereoSep(int i, float s) { return mixer_.setStereoSep(i, s); }
  int setInsertPhaseInvert(int i, bool on) { return mixer_.setPhaseInvert(i, on); }
  int setInsertSwap(int i, bool on) { return mixer_.setSwap(i, on); }
  int setInsertEq(int i, int band, float freq, float gainDb);
  int setInsertEqQ(int i, int band, float q);  // 0.3..8
  int setInsertDelay(int i, float ms);         // 0..500
  int routeChannel(int ch, int insert);
  int routeTrack(int trackId, int insert);
  int mixerPeaks(float* out) { return mixer_.peaks(out); }
  // Effect slots (mixer control state is single-writer: guarded by mu_).
  int fxSet(int i, int slot, int type);
  int fxParam(int i, int slot, int param, float v01);
  int fxMix(int i, int slot, float mix);
  int fxEnable(int i, int slot, bool on);
  int fxSlotsEnable(int i, bool on);
  int fxMove(int i, int from, int to);
  int mixerSend(int src, int dst, float level, bool sidechain);
  int mixerSendPre(int src, int dst, bool pre);  // -1 without a link
  int mixerToMaster(int i, bool on);
  // Visualizers: see musian_scope_watch and what follows it. slot -1 = the
  // insert's output.
  int scopeWatch(int i, int slot, bool on);
  int scopeRead(int i, int slot, int64_t* pos, float* lr, int frames);
  int scopeSpectrum(int i, int slot, float* db, int bins, int fftSize);
  int loudness(int i, int slot, LoudnessMeter::Values* out);  // 1 live, 0 at rest, -1 not watched
  int loudnessReset(int i, int slot);
  // Load (see musian_cpu_load, musian_cpu_items).
  LoadMeter::Cpu cpuLoad() const { return load_.cpu(); }
  void setCpuDetail(bool on) { load_.setDetail(on); }
  struct LoadItem {
    enum Kind { kChannel, kInsert, kEffect } kind = kChannel;
    int id = 0, slot = -1;
    float load = 0.f;
  };
  std::vector<LoadItem> cpuItems();  // the costliest first
  void setClockForTest(LoadMeter::Clock c) { load_.setClockForTest(c); }  // before the first render
  float fxSmoothedForTest(int i, int slot, int k);  // renderer state; call between renders

  // Export (Ctrl+R). format 0 = 16-bit, 1 = 24-bit, 2 = 32-bit float;
  // channels 1|2; range 0 song, 1 pattern; tail 0 leave, 1 cut. 0 started,
  // -1 bad args, -2 already exporting, -3 I/O (folder missing). While it
  // runs the live output is silent and the worker is the only renderer.
  int exportStart(const std::string& pathUtf8, int format, int channels, int range, int tail, bool split);
  float exportProgress();
  int exportState();  // ExportJob::State (0 idle .. 4 error)
  int exportCancel();  // 0 cancelled a running export, -1 none running
  std::string exportFiles();  // newline-separated UTF-8 paths of the last finished export
  size_t exportPeakBufferBytes();  // tests: bytes held by the writers at most
  int setInsertName(int i, const std::string& nameUtf8);  // 1..64 (split file names)

  // Audio input and recording (plan 14). Inserts 1..64 (Master refused).
  void setCaptureBackend(std::unique_ptr<CaptureBackend> b);  // replaces the WASAPI backend (tests)
  std::vector<InputDeviceInfo> inputDevices();
  // Device list as last read by inputDeviceCount() (C API indexes it).
  int inputDeviceCount();
  int inputDeviceInfo(int index, InputDeviceInfo* out);
  // id null = no input; mode 0 channel 1, 1 channel 2, 2 stereo. 0 ok, -1 bad
  // insert/mode, -2 device missing, -3 access denied, -4 other failure.
  int insertSetInput(int insert, const std::string* id, int mode);
  int insertArm(int insert, bool armed);
  int insertMonitor(int insert, bool on);  // default on (heard while armed)
  int recordSet(bool on, bool countIn);
  int recordState();          // Recorder::State
  int recordTrouble() const { return recTrouble_.load(std::memory_order_acquire); }  // Recorder::Trouble bits
  static constexpr int kLostAudio = 4;
  int recordTroubleBefore() const { return recTroubleBefore_.load(std::memory_order_acquire); }  // of the pass before, kLostAudio too
  int recordCheckFolder();    // recordFolderTrouble of the folder in use
  // "insert|path|startFrame|offsetFrames|channels" lines of every finished pass
  // not read yet. The queue is cleared when clearIfFits > its length (the
  // caller's buffer holds it all), so a size query (0) only peeks.
  std::string recordTakes(size_t clearIfFits = 0);
  int64_t recordDropped();    // frames lost (input + record rings) in the current/last pass
  int setLatencyCompMs(int ms);  // -200..200
  // Drops the takes of the live pass (when it ends) and of the queue; files stay.
  void discardRecording();
  int setRecordFolder(const std::string& utf8);  // empty = Documents\Musian\Gravações
  // Tests.
  void pauseRecordWriterForTest(bool p);
  void setSpareRecordFolderForTest(const std::filesystem::path& p) { recSpareForTest_ = p; }
  void setOutputSteadyFramesForTest(int64_t n) { outputSteadyForTest_ = n; }
  size_t recordRingFillForTest();
  size_t recordPeakBufferBytesForTest();
  size_t inputFillForTest(int insert) { return inputs_.lastFill(insert); }
  int inputTargetForTest(int insert) { return inputs_.targetFill(insert); }

  // Audio editor (plan 15). Buffers live on the control thread (editMu_).
  int editOpen(const std::string& pathUtf8);  // handle > 0, -1 unreadable, -2 too long
  int editClose(int h);                       // 0 / -1 unknown handle
  int64_t editLength(int h);                  // frames, -1 unknown handle
  int editInfo(int h, int* rate, int* channels);
  int editPeaks(int h, int64_t from, int64_t to, float* outMinMax, int bins);
  int editApply(int h, int op, int64_t from, int64_t to, float param);
  int editUndo(int h);
  int editRedo(int h);
  int editCanUndo(int h);  // 1 / 0, -1 unknown handle
  int editCanRedo(int h);
  int editSave(int h, const std::string& pathUtf8);
  // Plays [from, to) of the buffer (a copy taken now) on Master at unity,
  // resampled to the engine rate; stops the song transport. loop: wraps.
  int editPreview(int h, int64_t from, int64_t to, bool loop);
  int editPreviewStop();
  // Buffer frame under the preview (from at publish, then per rendered
  // block), -1 none. Also frees retired preview copies when it can.
  int64_t editPreviewPos();
  bool editPreviewSharesForTest(int h);  // a voice holds h's planes (no copy)
  // Audio file preview (Browser): core/file_preview.h. -2 while exporting.
  int previewFile(const std::string& pathUtf8, float gain);
  int previewFileStop();
  int previewFileGain(float gain);
  double previewFilePos();
  size_t previewFileHeldForTest() { return filePreview_.heldForTest(); }
  size_t previewFileBytesForTest() { return filePreview_.bytesForTest(); }
  size_t editPreviewHeldForTest();  // voices not yet freed (queued/current/retired)
  size_t editOpenCountForTest();
  size_t editUndoDepthForTest(int h);

  // Audio thread (device callback). Any frame count.
  void render(float* outInterleaved, int frames);
  // Offline caller: writes zeros and does nothing while a device is running
  // (the queues are single-consumer).
  void renderOffline(float* outInterleaved, int frames);
  // True when a device is open and still healthy (control thread).
  bool deviceHealthy();
  bool deviceRunning() const { return deviceRunning_.load(std::memory_order_acquire); }

 private:
  enum class CmdType { Play, Stop, Bpm, Loop, Seek, SongMode, Preview, PreviewNote, PreviewPad };
  struct Command {
    CmdType type = CmdType::Play;
    double bpm = 0;
    int64_t s = 0, e = 0;
    bool enabled = false;
  };

  Track* findTrack(int id);
  Clip* findClip(int id, Track** owner = nullptr);
  Channel* findChannel(int id);
  // 0 and *out set, -1 not a Drum Pads channel, kUnknownTrack.
  int findPadsLocked(int ch, DrumPads** out);
  const Pattern* findPattern(int id) const { return pattern_.find(id); }
  Pattern* editPattern(int id);  // clone-on-write of one pattern; nullptr unknown
  static PatternChannel* patternData(Pattern& p, int ch);  // created if missing
  void publishLocked();  // copy model_ into a new snapshot and try to publish
  void publishPatternLocked();  // same for pattern_
  void flushLocked();    // free retired snapshots, retry pending publish
  void pushCommand(const Command& c);
  void pushCommandLocked(const Command& c);  // mu_ held
  int renderBlock(float* out, int frames);  // frames rendered (<= frames)
  bool validTargetLocked(const AutoTarget& t);
  // Renderer: applies automation at a control tick; returns the frames to
  // render before the next one (<= n).
  int automationTick(int n, double fpb);
  // Tempo map: the tempo that synced devices use (synced delay, sampler INS,
  // synth LFO). Held in localFpb_ and re-read at multiples of kAutoTick song
  // frames and wherever playback starts, jumps or wraps; returns n cut there,
  // so a render piece has one tempo and the block size does not matter. No
  // map: the project tempo, n unchanged.
  int tempoTick(int n, double fpb);
  void setRenderTempoAt(int64_t frame);
  double tempoFpbAt(int64_t frame) const;  // audio thread: map tempo at a start frame, or the project's
  int rendered_ = 0;  // audio thread: frames of the running render() done before this block
  void endCountIn();  // count-in over: play and record from the original position
  int applyAutomation(int64_t pos, double fpb, int frames);  // targets written, in appliedTargets_
  // Clips ending at frame `end`: their targets get the curve's value there,
  // unless a clip plays on at `pos` (= end, or the loop start after a wrap).
  void landAutomation(int64_t end, int64_t pos, double fpb);
  // The curve of an automation clip that can sound, else null.
  const Automation* clipAutomation(const Clip& c) const;
  double clipTick(const Clip& c, int64_t frame, double fpb) const;  // clip-local
  void writeAutomation(const Automation& a, float v, int frames);
  // The song goes on at `pos` without having played up to it: automated values
  // return to their knobs, and a target gets what its last clip before `pos`
  // left it at. applyAutomation() then writes those with a clip there.
  void chaseAutomation(int64_t pos, double fpb, int frames);
  void releaseAutomation(bool rest);
  // Around a jump: channel volume and pan (with their Misc levels) and the
  // master volume go from what they were to what they are in 10 ms, where no
  // clip that plays there wrote them (it steps, as in an export).
  void noteLevels();
  void rampLevels(int applied, bool rest);
  void writeTarget(const AutoTarget& t, float v, int frames);
  struct ChanAuto;
  ChanAuto* chanAuto(int ch, bool create);
  void resolveChannelMods();
  void adoptSnapshots();  // renderer: take the newest published snapshots
  void applyCommands();   // renderer: drain cmdQ_
  // LiveNotes::Host (renderer).
  bool liveChannel(int ch) const override;
  void liveStart(int ch, int pitch, float velocity, uint32_t tag) override;
  void liveStop(int ch, uint32_t tag) override;
  void liveNoteEnded(int ch, uint32_t note, int64_t frames) override;
  void liveSilence() override;
  double liveTick(int64_t frame) const override;
  double liveFpb(int64_t frame) const override { return tempoFpbAt(frame); }
  void traceSong(int64_t frame, int off, int len, int state, double fpb);
  void reapMidiLocked();
  void closeMidiLocked(int slot);
  // timed: called by the device now.
  void renderGuarded(float* out, int frames, bool timed);  // device / offline entry: silence while exporting
  // ExportJob::Host (worker thread, sole renderer between begin and end).
  int exportSampleRate() override { return sampleRate_; }
  void exportPrepare(int range, const std::atomic<bool>& cancel) override;
  int64_t exportBegin(int range) override;
  void exportRender(int n, bool events, float* masterL, float* masterR, const float** insL,
                    const float** insR) override;
  Tail exportTail() override;
  bool channelHeard(const Channel& c, bool anySolo, const std::array<bool, Mixer::kInserts>& audible);
  void exportEnd() override;
  std::string exportInsertName(int insert) override;
  void hardResetVoices();
  void quiesce();  // control: wait until no render that predates the last seq_cst store is in flight
  void reapRecorderLocked();  // recMu_: delete a finished recorder, keep its takes
  void prepareRecorderLocked();
  bool startRecordOnPlay();  // audio thread; true when it handled Play
  void beginRecording(Recorder& r);
  void renderInputs(int n, float* clickL, float* clickR);
  // Audio thread: note to the channel's instrument or the sampler, by kind.
  // fx false (previews): bypasses the NoteFx stage.
  // np: the piano-roll note (per-note properties; null = defaults). Slide
  // notes bypass the NoteFx stage and start no voice.
  void noteOnChannel(int ch, int offset, int pitch, float velocity, int64_t lengthFrames, bool isStep,
                     bool fx = true, const Note* np = nullptr, const StepProps* sp = nullptr,
                     int64_t hitLen = 0, int depth = 0, uint32_t live = 0);
  void emitNote(const Channel& c, int offset, const FxNote& n);  // tracking + generator
  NoteFx* noteFxSlot(int ch, bool create);
  // Notes in time order. The sequencer events of a stretch are collected and
  // sorted; then every frame where something happens is played on its own:
  // the sources render up to it, its sequencer events fire (in the order
  // collected: track, clip, steps before notes), then the NoteFx events due,
  // by channel id. Every decision (porta memory, mono, cuts, stealing, arp)
  // so sees the state of its own frame, whatever the block size.
  struct SeqEvent {
    int offset = 0;    // in the block
    uint32_t seq = 0;  // order collected
    int ch = 0, pitch = 0;
    float vel = 0.f;
    bool step = false;
    int64_t len = 0, hitLen = 0;
    const Note* note = nullptr;
    const StepProps* props = nullptr;
  };
  static constexpr int kMaxSeqEvents = 2048;
  void queueEvent(int ch, int offset, int pitch, float vel, int64_t len, bool step, const Note* note,
                  const StepProps* props, int64_t hitLen);
  void playSegment(int64_t t0, int len, int off, const Pattern* pat, double fpb);  // pat null = SONG
  void playEvents(int to, double fpb);  // the collected events and the NoteFx, up to block frame `to`
  void renderSources(int to);           // sampler and instruments, up to block frame `to`
  void collectPattern(const Pattern& p, int64_t t0, int len, int off, double fpb);
  void settleNoteFx();  // frees the slots of removed channels and of stages back to defaults
  // PAT mode: a block rendered / the pattern wrapped since play, seek or export.
  bool patRendered_ = false, patLooped_ = false;
  // stop / seek / export: pending events dropped. keepLive: held live keys go on arpeggiating.
  void resetNoteFx(bool keepLive = false);
  float swingOf(int ch, float patternSwing) const;
  void collectPatternClips(int64_t t0, int len, int bufOff, double fpb);  // SONG mode
  Instrument::RenderContext contextOf(const Channel& c, double fpb) const;
  bool renderInstruments(float* const* busL, float* const* busR, int n, double fpb);  // true: needs patPrev_
  double stretchRatioLocked(double originalBpm, double bpm = 0.0) const;  // bpm 0 = project
  bool refreshClipLocked(Clip& c);
  bool refreshChannelLocked(Channel& c);
  void refreshStretchLocked();  // all clips/channels; publishes what changed
  double clipStretchRatioLocked(const Clip& c) const;  // tempo at the clip start
  std::vector<StretchCache::Use> stretchUsesLocked(bool clips) const;  // channels, + timeline clips
  void syncStretchUseLocked();  // tells the cache which ratios the model needs
  void onStretchReady();        // worker thread

  int sampleRate_;
  std::mutex mu_;
  TimelineSnapshot model_;
  int nextTrackId_ = 1;
  int nextClipId_ = 1;
  TimelineSnapshot* pending_ = nullptr;
  uint64_t autoHash_ = 0, autoRevMade_ = 0;  // of the last snapshot made
  PatternSnapshot pattern_;
  int nextChannelId_ = 1;
  int nextPatternId_ = Pattern::kDefaultId + 1;
  PatternSnapshot* patPending_ = nullptr;
  std::vector<Command> pendingCmds_;
  DeviceFactory factory_;
  std::unique_ptr<AudioDevice> device_;
  // Output choice (mu_), see engine_output.cpp.
  AudioDevice* outputQueryLocked();
  std::string outputTargetLocked(const OutputConfig& c);
  void closeOutputLocked();
  void beforeOutputRendersLocked();
  void stopAt(bool stay);  // Stop; stay: the playhead does
  void endPassWithoutOutputLocked();  // recMu_ held too
  void passNeedsOutput();             // recMu_ held, mu_ not
  bool outputStalledLocked() const;
  int openOutputLocked(const OutputConfig& c);
  int switchOutputLocked(const OutputConfig& c, const std::string& target);
  void lookAtOutputsLocked(bool wait);
  OutputScene outputSceneLocked() const;
  void recoverOutputLocked();
  int improveOutputLocked();
  std::unique_ptr<AudioDevice> outputQuery_;  // never opened: answers questions
  std::vector<OutputDeviceInfo> outputList_;
  OutputConfig wish_, active_;
  bool outputWanted_ = false;  // between startDevice() and stopDevice()
  int outputReason_ = 0;       // why active_ is not wish_
  int64_t outputSteadyForTest_ = 0;
  // Played for so long, a stream is sound: 2 s.
  int64_t outputSteadyFrames() const { return outputSteadyForTest_ ? outputSteadyForTest_ : 2 * int64_t{sampleRate_}; }
  std::map<OutputKey, OutputTrouble> outputTrouble_;
  OutputsNow outputsNow_;                 // when last looked at
  std::set<std::string> outputFresh_;     // endpoints plugged or changed since they were last tried
  std::atomic<int64_t> outputFrames_{0};  // rendered by the open output
  std::atomic<int64_t> outputBeat_{0};    // steady_clock ns when it last called back
  bool outputMended_ = false;             // replaced between two polls: the next one tells
  static constexpr int kPassEndMs = 1500;  // Play waits so long for the pass before, at most
  int outputSerial_ = 0;
  std::atomic<int> liveOutput_{0};  // the one device whose callbacks render
  std::atomic<bool> deviceRunning_{false};

  SpscQueue<TimelineSnapshot*, 64> publishQ_;
  SpscQueue<TimelineSnapshot*, 128> retireQ_;
  SpscQueue<Command, 256> cmdQ_;
  SpscQueue<PatternSnapshot*, 64> patPublishQ_;
  SpscQueue<PatternSnapshot*, 128> patRetireQ_;

  // Audio-thread state.
  TimelineSnapshot* current_ = nullptr;
  TimelineSnapshot* waiting_ = nullptr;  // popped, awaiting room in retireQ_
  PatternSnapshot* patCurrent_ = nullptr;
  PatternSnapshot* patWaiting_ = nullptr;
  PatternSnapshot* patPrev_ = nullptr;  // replaced, kept while removed voices fade
  Sampler sampler_;
  // NoteFx (audio thread): slots bound to channels on first use.
  static constexpr int kNoteFxSlots = 64;
  std::unique_ptr<NoteFx[]> noteFx_;
  std::unique_ptr<FxNote[]> fxDue_;  // shared due-event scratch (kRing)
  std::unique_ptr<SeqEvent[]> seqEvents_;
  int nSeqEvents_ = 0;
  bool seqFull_ = false;
  float* srcL_[Mixer::kInserts] = {};  // the block's buses
  float* srcR_[Mixer::kInserts] = {};
  int srcPos_ = 0;           // block frame the sources are rendered up to
  bool srcNeedPrev_ = false;  // the last renderSources() still needs patPrev_
  // Channel ids refused a slot because every slot was bound (dropped -> -2);
  // 0 = empty entry. Full ids, preallocated; when full the oldest is replaced.
  static constexpr int kNoSlotIds = 64;
  std::array<std::atomic<int>, kNoSlotIds> fxNoSlot_{};
  int fxNoSlotNext_ = 0;  // audio thread
  void markNoSlot(int ch, bool refused);  // audio thread
  bool noSlot(int ch) const;
  int64_t fxClock_ = 0;      // render clock (frames since creation)
  double fxFpb_ = 0.0;       // tempo of the last block (pending events rescale on change)
  int64_t fxSongBase_ = 0;   // song position of buffer frame 0 of the current segment
  // Porta notes: last note-on pitch (semitones, fine included) per channel
  // and color group; cleared on stop / seek / export (kept across loop wraps).
  struct LastPitch {
    int channel = 0;
    uint16_t has = 0;  // bit per color
    std::array<double, Note::kColors> semis{};
  };
  static constexpr int kLastPitchSlots = 128;
  std::array<LastPitch, kLastPitchSlots> lastPitch_{};
  LastPitch* lastPitchOf(int ch);
  bool songMode_ = false;
  Transport transport_;
  Metronome metronome_;
  std::atomic<bool> metronome_on_{false};
  AutoValue masterVolume_{1.0f};
  Mixer mixer_;
  bool scopeLive(const ScopeSource& s) const { return load_.running() && mixer_.scopeFed(s); }  // mu_
  void measure(ScopeSource& s);  // mu_: loudness of what came since the last call
  LoadMeter load_;
  std::array<SpectrumAnalyzer, 3> spectrum_;  // mu_; one per FFT size: each keeps its tables
  std::vector<float> scopeBuf_;  // mu_
  std::vector<float> scratchL_, scratchR_;
  // Automation (renderer state). Channel volume/pan/pitch overrides live
  // here (the channel snapshot is immutable); a volume/pan override is dropped
  // once the snapshot value differs from the one it replaced (knob moved).
  struct ChanAuto {
    int ch = 0;
    bool hasVol = false, hasPan = false, hasPitch = false, hasModX = false, hasModY = false;
    float vol = 0.f, pan = 0.f, baseVol = 0.f, basePan = 0.f, modX = 0.f, modY = 0.f;
    double semis = 0.0;
    bool hasLvl[4] = {false, false, false, false};  // Misc levels pan, vol, Mod X, Mod Y
    float lvl[4] = {0.f, 1.f, 0.f, 0.f};
  };
  static constexpr int kMaxAutoChannels = 256;
  // Distinct targets applied per control tick; beyond it the extra (lower)
  // clips are skipped, so an overlap never lets a lower track win.
  static constexpr int kMaxAutoTargets = 512;
  std::array<ChanAuto, kMaxAutoChannels> chanAuto_{}, liveChanAuto_{};  // live*: kept during an export
  int nChanAuto_ = 0, nLiveChanAuto_ = 0;
  std::array<Sampler::ChannelMod, kMaxAutoChannels> mods_{};
  struct ChanLevels {
    float v[4] = {};  // volume, pan, Misc level volume, Misc level pan
  };
  static constexpr int kLevelTargets[4] = {kAutoChannelVolume, kAutoChannelPan, kAutoChannelLevelVol, kAutoChannelLevelPan};
  struct ChanRamp {
    int ch = 0, left = 0;
    ChanLevels from;
    bool on[4] = {};
  };
  ChanLevels levelsOf(const Channel& c);  // now, a running ramp included
  std::array<ChanRamp, kMaxAutoChannels> chanRamps_{}, levelsWere_{};
  std::array<Sampler::Ramp, kMaxAutoChannels> sampRamps_{};  // of the running block
  int nChanRamps_ = 0, nLevelsWere_ = 0;
  float masterFrom_ = 0.f, masterWas_ = 0.f;
  int masterLeft_ = 0;
  std::array<AutoTarget, kMaxAutoTargets> appliedTargets_{};
  uint64_t autoStamp_ = 0;
  static constexpr int64_t kAutoReleased = -1, kAutoElsewhere = -2;
  int64_t autoAt_ = kAutoReleased;  // the song place the automated values are of
  // Stop went back to the start: the values stay, so that what rings out does
  // not get louder, until something is played or sought.
  bool autoHold_ = false;
  uint64_t autoRev_ = 0;         // of the snapshot last seen
  bool autoWasPlaying_ = false;  // in the block before
  int64_t autoLastPos_ = -1;
  int64_t autoNextPos_ = -1;
  double localFpb_ = 0.0, localBpm_ = 0.0;
  double heldBpm_ = 0.0;  // last playing tempo, kept while stopped until a tempo edit or play (0 = none)
  int64_t tempoNextPos_ = -1;  // where localFpb_ stays valid if playback continues
  const TimelineSnapshot* tempoLastSnap_ = nullptr;
  bool autoJump_ = true;  // next playing evaluation jumps (fresh engine / export start)  // where the current control tick continues
  const TimelineSnapshot* autoLastSnap_ = nullptr;
  int nextAutomationId_ = 1;  // control thread (mu_)

  // Export handover: the worker sets exportOwns_ then waits until no render
  // is in flight (audioBusy_); renders seeing exportOwns_ output silence.
  std::atomic<bool> exportOwns_{false};
  std::atomic<bool> audioBusy_{false};
  int exportDone_ = 0, exportEchoAt_ = -1;  // frame of the running exportRender(); its last channel echo
  bool exportActive_ = false;  // renderer state: no commands, no metronome
  bool exportEvents_ = true;   // false in the tail: transport not advanced
  struct Saved {
    int64_t position = 0;
    bool playing = false, songMode = false, loop = false;
    int64_t autoLastPos = -1, autoNextPos = -1;
    bool autoSettled = false;  // the automation had seen the current snapshot
  } saved_;
  std::vector<float> exportOut_;
  std::vector<float> exportIns_;  // inserts 1..64 (L, R) for one export block
  std::array<std::string, Mixer::kInserts> insertNames_;  // guarded by mu_
  std::mutex exportMu_;  // control thread: export_ lifetime
  std::unique_ptr<ExportJob> export_;

  // Live notes and MIDI inputs. live_ outlives the sources that push into it.
  std::unique_ptr<LiveNotes> live_;
  std::function<int64_t()> liveNow_;
  int liveAt_ = 0;  // audio thread: block frame of the event being applied
  // midiScanMu_ (first): the backend; held while the devices are read, which may
  // take long. midiMu_: the list and the open inputs; whoever holds it is the
  // producer of a closed input's queue.
  std::mutex midiScanMu_, midiMu_;
  std::thread midiScanner_;  // control thread
  std::atomic<bool> midiScanning_{false};
  std::atomic<int> midiScans_{0};
  std::unique_ptr<MidiInBackend> midiBackend_;
  std::vector<MidiInInfo> midiList_;
  struct MidiInput {
    int handle = 0;
    MidiInInfo device;
    std::unique_ptr<MidiSource> source;
  };
  // Is `in` open on the listed device d? By port and name: ids move
  // among namesakes, and the inputs of one device may share its port.
  static bool isOn(const MidiInput& in, const MidiInInfo& d);
  std::array<MidiInput, kMidiInputs> midiIn_;  // LiveNotes slot i + 1
  int nextMidiHandle_ = 1;
  std::atomic<bool> recNotes_{false}, recAudio_{true};

  // Inputs / recording.
  InputBus inputs_;
  std::vector<InputDeviceInfo> deviceList_;  // guarded by mu_
  std::mutex recMu_;  // control: recorder_ lifetime (taken before mu_)
  std::unique_ptr<Recorder> recorder_;
  std::atomic<Recorder*> recLive_{nullptr};  // read by the audio thread
  std::atomic<bool> recOn_{false}, countIn_{false};
  std::atomic<int> compMs_{0};
  std::atomic<int> recState_{0};
  std::atomic<int64_t> recDropped_{0};
  std::string recFolder_, lastTakes_;  // recMu_
  bool recPaused_ = false;             // recMu_ (tests)
  std::filesystem::path recSpareForTest_;
  std::filesystem::path spareRecordFolder() const { return recSpareForTest_.empty() ? defaultRecordFolder() : recSpareForTest_; }
  std::atomic<int> recTrouble_{0}, recTroubleBefore_{0};
  bool recDiscard_ = false;            // recMu_: the live pass's takes are dropped at reap
  size_t lastPeak_ = 0;                // recMu_ (tests)

  // Audio editor.
  struct PreviewVoice {
    std::shared_ptr<const AudioBuffer> buf;  // null = stop; freed on the control thread
    int64_t from = 0, to = 0;  // played range of buf (shared with the editor, copy-on-write)
    bool loop = false;
    double step = 1.0;  // buffer frames per output frame
  };
  void editFlushLocked();  // editMu_: free retired voices, retry the pending publish
  void publishPreviewLocked(PreviewVoice* v);
  void renderPreview(float* L, float* R, int n);  // audio thread
  std::mutex editMu_;
  std::map<int, std::unique_ptr<EditBuffer>> edits_;
  int nextEditId_ = 1;
  PreviewVoice* prevPending_ = nullptr;
  SpscQueue<PreviewVoice*, 16> prevPublishQ_;
  SpscQueue<PreviewVoice*, 32> prevRetireQ_;
  PreviewVoice* prevCur_ = nullptr;      // audio thread
  PreviewVoice* prevWaiting_ = nullptr;  // audio thread
  double prevPos_ = 0.0;                 // audio thread
  bool prevEnded_ = true;                // audio thread
  std::atomic<int64_t> prevPosOut_{-1};
  std::atomic<int> prevLive_{0};  // voices allocated and not yet deleted (tests)
  FilePreview filePreview_;

  std::atomic<int64_t> position_{0};
  std::atomic<float> peakL_{0.f}, peakR_{0.f};

  // Control-thread stretch state (guarded by mu_).
  bool stretchEnabled_ = true;
  double bpm_ = 120.0;  // mirrors the transport (default 120)
  int64_t loopRegion_[2] = {0, 0};  // ticks; 0, 0 = none
  // mu_: model_ tempo, or the constant project BPM (constMap_, no copy).
  const TempoMap& mapLocked();
  TempoMap constMap_{48000, 120.0};
  // Nominal frames (constant project tempo, fpb) <-> real frames via a map.
  struct Warp {
    const TempoMap* map;
    double fpb;
    double nom(int64_t f) const { return map->frameToTick(static_cast<double>(f)) * fpb / TempoMap::kPpq; }
    int64_t real(int64_t n) const {
      return std::llround(map->tickToFrame(static_cast<double>(n) * TempoMap::kPpq / fpb));
    }
  };
  int64_t patLoopFrames(const Pattern* p, double fpb) const;  // audio thread / export start
  double eventFpb(int offset) const;  // audio thread: tempo at the event's frame (fxSongBase_ + offset)
  const TimeSigMap fourFour_;  // default 4/4 (built off the audio thread)
  void applyLoopRegionLocked();
  std::atomic<uint64_t> stretchGen_{0};
  StretchCache stretch_;  // last: its worker calls back into this object
};

}  // namespace musian
