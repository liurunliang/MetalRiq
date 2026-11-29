#import "RHFRhythmInputMixer.h"

#include "moderngekko/runtime.hpp"

#include <array>
#include <chrono>
#include <mutex>

namespace
{
struct ButtonMapping
{
  RHFWiiButtonMask mask;
  moderngekko::WiiControl control;
};

constexpr std::array<ButtonMapping, 11> kButtonMappings = {{
    {RHFWiiButtonA, moderngekko::WiiControl::A},
    {RHFWiiButtonB, moderngekko::WiiControl::B},
    {RHFWiiButtonOne, moderngekko::WiiControl::One},
    {RHFWiiButtonTwo, moderngekko::WiiControl::Two},
    {RHFWiiButtonPlus, moderngekko::WiiControl::Plus},
    {RHFWiiButtonMinus, moderngekko::WiiControl::Minus},
    {RHFWiiButtonHome, moderngekko::WiiControl::Home},
    {RHFWiiButtonDPadUp, moderngekko::WiiControl::DPadUp},
    {RHFWiiButtonDPadDown, moderngekko::WiiControl::DPadDown},
    {RHFWiiButtonDPadLeft, moderngekko::WiiControl::DPadLeft},
    {RHFWiiButtonDPadRight, moderngekko::WiiControl::DPadRight},
}};

// 18 ms (~1 Wii 60 Hz poll interval) minimum pulse width guarantees ultra-brief taps
// are never missed between polls while preserving 0 ms release latency on hold cues.
constexpr auto kMinTapPulseDuration = std::chrono::milliseconds(18);
}  // namespace

@implementation RHFRhythmInputMixer
{
  std::mutex _mutex;
  moderngekko::Runtime* _runtime;
  RHFWiiButtonMask _touchMask;
  RHFWiiButtonMask _controllerMask;
  RHFWiiButtonMask _pulseMask;
  RHFWiiButtonMask _lastAppliedMask;
  std::array<std::chrono::steady_clock::time_point, 11> _pressTimestamps;
  std::array<bool, 11> _releasePending;
  std::array<uint64_t, 11> _pulseGenerations;
  dispatch_queue_t _latchQueue;
}

- (instancetype)init
{
  self = [super init];
  if (self)
  {
    _runtime = nullptr;
    _touchMask = RHFWiiButtonNone;
    _controllerMask = RHFWiiButtonNone;
    _pulseMask = RHFWiiButtonNone;
    _lastAppliedMask = RHFWiiButtonNone;
    _releasePending.fill(false);
    _pulseGenerations.fill(0);
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
    _latchQueue = dispatch_queue_create("dev.rhf.input.latch", attr);
  }
  return self;
}

- (void)attachRuntime:(moderngekko::Runtime*)runtime
{
  std::lock_guard lock(_mutex);
  _runtime = runtime;
  _lastAppliedMask = RHFWiiButtonNone;
  if (_runtime)
    [self applyCurrentStateLocked:YES];
}

- (void)setTouchMask:(RHFWiiButtonMask)mask
{
  std::lock_guard lock(_mutex);
  _touchMask = mask;
  [self applyCurrentStateLocked:NO];
}

- (void)setControllerMask:(RHFWiiButtonMask)mask
{
  std::lock_guard lock(_mutex);
  _controllerMask = mask;
  [self applyCurrentStateLocked:NO];
}

- (void)pulseButtons:(RHFWiiButtonMask)mask durationMs:(uint32_t)durationMs
{
  if (mask == RHFWiiButtonNone)
    return;

  std::array<uint64_t, 11> capturedGenerations{};
  {
    std::lock_guard lock(_mutex);
    _pulseMask |= mask;
    for (size_t i = 0; i < kButtonMappings.size(); ++i)
    {
      if ((mask & kButtonMappings[i].mask) != 0)
        capturedGenerations[i] = ++_pulseGenerations[i];
    }
    [self applyCurrentStateLocked:NO];
  }

  const int64_t delayNs = static_cast<int64_t>(durationMs > 0 ? durationMs : 18) * NSEC_PER_MSEC;
  __weak RHFRhythmInputMixer* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delayNs), _latchQueue, ^{
    RHFRhythmInputMixer* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    std::lock_guard innerLock(strongSelf->_mutex);
    bool changed = false;
    for (size_t i = 0; i < kButtonMappings.size(); ++i)
    {
      const auto& m = kButtonMappings[i];
      if ((mask & m.mask) != 0 && strongSelf->_pulseGenerations[i] == capturedGenerations[i])
      {
        strongSelf->_pulseMask &= ~m.mask;
        changed = true;
      }
    }
    if (changed)
      [strongSelf applyCurrentStateLocked:NO];
  });
}

- (void)clearControllerInputsImmediately
{
  std::lock_guard lock(_mutex);
  _controllerMask = RHFWiiButtonNone;
  if (!_runtime)
  {
    _releasePending.fill(false);
    _lastAppliedMask = _touchMask | _pulseMask;
    return;
  }

  const RHFWiiButtonMask otherSources = _touchMask | _pulseMask;
  for (size_t i = 0; i < kButtonMappings.size(); ++i)
  {
    const auto& m = kButtonMappings[i];
    const bool stillHeldByOther = (otherSources & m.mask) != 0;
    const bool wasPressed = (_lastAppliedMask & m.mask) != 0;
    if (!stillHeldByOther && (wasPressed || _releasePending[i]))
    {
      _releasePending[i] = false;
      _runtime->SetWiiControlState(0, m.control, 0.0);
      _lastAppliedMask &= ~m.mask;
    }
  }
}

- (void)clearAllTransientInputs
{
  std::lock_guard lock(_mutex);
  _touchMask = RHFWiiButtonNone;
  _controllerMask = RHFWiiButtonNone;
  _pulseMask = RHFWiiButtonNone;
  for (auto& gen : _pulseGenerations)
    ++gen;
  _releasePending.fill(false);
  if (_runtime)
  {
    for (const auto& m : kButtonMappings)
      _runtime->SetWiiControlState(0, m.control, 0.0);
  }
  _lastAppliedMask = RHFWiiButtonNone;
}

- (void)applyCurrentStateLocked:(BOOL)forceAll
{
  if (!_runtime)
    return;

  const auto now = std::chrono::steady_clock::now();
  const RHFWiiButtonMask desired = _touchMask | _controllerMask | _pulseMask;

  for (size_t i = 0; i < kButtonMappings.size(); ++i)
  {
    const auto& m = kButtonMappings[i];
    const bool wantPressed = (desired & m.mask) != 0;
    const bool wasPressed = (_lastAppliedMask & m.mask) != 0;

    if (wantPressed)
    {
      _releasePending[i] = false;
      if (!wasPressed || forceAll)
      {
        _pressTimestamps[i] = now;
        _runtime->SetWiiControlState(0, m.control, 1.0);
        _lastAppliedMask |= m.mask;
      }
      continue;
    }

    // Button released: if held >= 18 ms (normal hold/release cue), release immediately (0 ms lag).
    // If tapped faster than 18 ms, finish the remaining milliseconds so 60 Hz WPAD catches it.
    if (wasPressed)
    {
      const auto elapsed = now - _pressTimestamps[i];
      if (elapsed >= kMinTapPulseDuration || forceAll)
      {
        _releasePending[i] = false;
        _runtime->SetWiiControlState(0, m.control, 0.0);
        _lastAppliedMask &= ~m.mask;
      }
      else if (!_releasePending[i])
      {
        _releasePending[i] = true;
        const auto remainingNs =
            std::chrono::duration_cast<std::chrono::nanoseconds>(kMinTapPulseDuration - elapsed)
                .count();
        __weak RHFRhythmInputMixer* weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, remainingNs), _latchQueue, ^{
          RHFRhythmInputMixer* strongSelf = weakSelf;
          if (!strongSelf)
            return;
          std::lock_guard innerLock(strongSelf->_mutex);
          if (!strongSelf->_releasePending[i])
            return;
          const RHFWiiButtonMask latest =
              strongSelf->_touchMask | strongSelf->_controllerMask | strongSelf->_pulseMask;
          if ((latest & m.mask) == 0)
          {
            strongSelf->_releasePending[i] = false;
            if (strongSelf->_runtime)
              strongSelf->_runtime->SetWiiControlState(0, m.control, 0.0);
            strongSelf->_lastAppliedMask &= ~m.mask;
          }
        });
      }
    }
    else if (forceAll)
    {
      _runtime->SetWiiControlState(0, m.control, 0.0);
    }
  }
}

@end
