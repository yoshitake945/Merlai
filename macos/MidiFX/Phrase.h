#pragma once
#include <array>
#include <cstddef>
#include <cstdint>
struct Note {
  double start, end;
  uint8_t pitch, velocity, channel;
};
constexpr size_t Capacity = 2048;
struct Phrase {
  std::array<Note, Capacity> notes{};
  uint32_t count = 0;
  double start = 0, end = 0;
};
enum CaptureState : uint32_t { Idle, Armed, Capturing, Ready, Failed };
struct CaptureInfo {
  uint32_t state = Idle;
  uint32_t count = 0;
  double start = 0, end = 0, position = 0;
};
struct MusicalContext {
  double tempo = 0;
  float numerator = 4;
  uint32_t denominator = 4;
};
extern "C" int32_t merlai_edit(const Note *, size_t, double, const char *,
                               Note *);
extern "C" int32_t merlai_generate(const Note *, size_t, double, uint32_t,
                                   Note *);
extern "C" int32_t merlai_generate_context(const Note *, size_t, const Note *,
                                              size_t, double, uint32_t, double,
                                              uint32_t, uint32_t, uint32_t, Note *);
struct Onset {
  uint32_t frame;
  float strength;
  float brightness;
};
struct AudioAnalyzerState {
  float envelope, high_envelope, baseline, previous, previous_sample;
  uint32_t cooldown;
};
extern "C" size_t merlai_detect_onsets(AudioAnalyzerState *, const float *,
                                       size_t, double, Onset *, size_t);
extern "C" void merlai_analyzer_reset(AudioAnalyzerState *);
// Custom AU properties. The host marshals data between the Cocoa view and
// component.
enum : unsigned {
  Arm = 65000,
  ReadPhrase,
  ReservedSubmit,
  ReservedPlaybackMode,
  Status,
  CaptureProgress,
  InstanceID,
  CurrentMusicalContext,
  EditorSnapshot,
  AnalysisLevel
};
struct AnalysisLevelInfo {
  float peak = 0;
  float rms = 0;
  float stereoWidth = -1; // Negative when no valid stereo energy was measured.
};
constexpr size_t EditorSnapshotLimit = 2 * 1024 * 1024;
