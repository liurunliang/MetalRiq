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

constexpr int kMaxPorts = 2;

// 18 ms (~1 Wii 60 Hz poll interval) minimum pulse width guarantees ultra-brief taps
// are never missed between polls while preserving 0 ms release latency on hold cues.
constexpr auto kMinTapPulseDuration = std::chrono::milliseconds(18);

struct PortState
{
  RHFWiiButtonMask touchMask = RHFWiiButtonNone;
  RHFWiiButtonMask controllerMask = RHFWiiButtonNone;
  RHFWiiButtonMask pulseMask = RHFWiiButtonNone;
  RHFWiiButtonMask lastAppliedMask = RHFWiiButtonNone;
  std::array<std::chrono::steady_clock::time_point, 11> pressTimestamps{};
  std::array<bool, 11> releasePending{};
  std::array<uint64_t, 11> pulseGenerations{};
  double pointerX = 0.0;
  double pointerY = 0.0;
  bool pointerVisible = false;
};
}  // namespace

@implementation RHFRhythmInputMixer
{
  std::mutex _mutex;
  moderngekko::Runtime* _runtime;
  std::array<PortState, kMaxPorts> _ports;
  dispatch_queue_t _latchQueue;
}

- (instancetype)init
{
  self = [super init];
  if (self)
  {
    _runtime = nullptr;
    for (auto& p : _ports)
    {
      p.releasePending.fill(false);
      p.pulseGenerations.fill(0);
    }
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
  for (int port = 0; port < kMaxPorts; ++port)
  {
    _ports[port].lastAppliedMask = RHFWiiButtonNone;
    if (_runtime)
    {
      [self applyCurrentStateLockedForPort:port forceAll:YES];
      _runtime->SetWiiPointerState(port, _ports[port].pointerX, -_ports[port].pointerY,
                                   _ports[port].pointerVisible);
    }
  }
}

- (void)setTouchMask:(RHFWiiButtonMask)mask
{
  [self setTouchMask:mask forPort:0];
}

- (void)setControllerMask:(RHFWiiButtonMask)mask
{
  [self setControllerMask:mask forPort:0];
}

- (void)pulseButtons:(RHFWiiButtonMask)mask durationMs:(uint32_t)durationMs
{
  [self pulseButtons:mask durationMs:durationMs forPort:0];
}

- (void)clearControllerInputsImmediately
{
  for (int port = 0; port < kMaxPorts; ++port)
    [self clearControllerInputsImmediatelyForPort:port];
}

- (void)setTouchMask:(RHFWiiButtonMask)mask forPort:(int)port
{
  if (port < 0 || port >= kMaxPorts)
    return;
  std::lock_guard lock(_mutex);
  _ports[port].touchMask = mask;
  [self applyCurrentStateLockedForPort:port forceAll:NO];
}

- (void)setControllerMask:(RHFWiiButtonMask)mask forPort:(int)port
{
  if (port < 0 || port >= kMaxPorts)
    return;
  std::lock_guard lock(_mutex);
  _ports[port].controllerMask = mask;
  [self applyCurrentStateLockedForPort:port forceAll:NO];
}

- (void)pulseButtons:(RHFWiiButtonMask)mask durationMs:(uint32_t)durationMs forPort:(int)port
{
  if (mask == RHFWiiButtonNone || port < 0 || port >= kMaxPorts)
    return;

  std::array<uint64_t, 11> capturedGenerations{};
  {
    std::lock_guard lock(_mutex);
    auto& state = _ports[port];
    state.pulseMask |= mask;
    for (size_t i = 0; i < kButtonMappings.size(); ++i)
    {
      if ((mask & kButtonMappings[i].mask) != 0)
        capturedGenerations[i] = ++state.pulseGenerations[i];
    }
    [self applyCurrentStateLockedForPort:port forceAll:NO];
  }

  const int64_t delayNs = static_cast<int64_t>(durationMs > 0 ? durationMs : 18) * NSEC_PER_MSEC;
  __weak RHFRhythmInputMixer* weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delayNs), _latchQueue, ^{
    RHFRhythmInputMixer* strongSelf = weakSelf;
    if (!strongSelf)
      return;
    std::lock_guard innerLock(strongSelf->_mutex);
    auto& state = strongSelf->_ports[port];
    bool changed = false;
    for (size_t i = 0; i < kButtonMappings.size(); ++i)
    {
      const auto& m = kButtonMappings[i];
      if ((mask & m.mask) != 0 && state.pulseGenerations[i] == capturedGenerations[i])
      {
        state.pulseMask &= ~m.mask;
        changed = true;
      }
    }
    if (changed)
      [strongSelf applyCurrentStateLockedForPort:port forceAll:NO];
  });
}

- (void)clearControllerInputsImmediatelyForPort:(int)port
{
  if (port < 0 || port >= kMaxPorts)
    return;
  std::lock_guard lock(_mutex);
  auto& state = _ports[port];
  state.controllerMask = RHFWiiButtonNone;
  if (!_runtime)
  {
    state.releasePending.fill(false);
    state.lastAppliedMask = state.touchMask | state.pulseMask;
    return;
  }

  const RHFWiiButtonMask otherSources = state.touchMask | state.pulseMask;
  for (size_t i = 0; i < kButtonMappings.size(); ++i)
  {
    const auto& m = kButtonMappings[i];
    const bool stillHeldByOther = (otherSources & m.mask) != 0;
    const bool wasPressed = (state.lastAppliedMask & m.mask) != 0;
    if (!stillHeldByOther && (wasPressed || state.releasePending[i]))
    {
      state.releasePending[i] = false;
      _runtime->SetWiiControlState(port, m.control, 0.0);
      state.lastAppliedMask &= ~m.mask;
    }
  }
}

- (void)clearAllTransientInputs
{
  std::lock_guard lock(_mutex);
  for (int port = 0; port < kMaxPorts; ++port)
  {
    auto& state = _ports[port];
    state.touchMask = RHFWiiButtonNone;
    state.controllerMask = RHFWiiButtonNone;
    state.pulseMask = RHFWiiButtonNone;
    for (auto& gen : state.pulseGenerations)
      ++gen;
    state.releasePending.fill(false);
    state.pointerVisible = false;
    if (_runtime)
    {
      for (const auto& m : kButtonMappings)
        _runtime->SetWiiControlState(port, m.control, 0.0);
      _runtime->SetWiiPointerState(port, 0.0, 0.0, false);
    }
    state.lastAppliedMask = RHFWiiButtonNone;
  }
}

- (void)setPointerNormalizedX:(double)normX
                  normalizedY:(double)normY
                      visible:(BOOL)visible
                      forPort:(int)port
{
  if (port < 0 || port >= kMaxPorts)
    return;
  std::lock_guard lock(_mutex);
  auto& state = _ports[port];
  state.pointerX = normX;
  state.pointerY = normY;
  state.pointerVisible = visible ? true : false;
  if (_runtime)
    _runtime->SetWiiPointerState(port, normX, -normY, state.pointerVisible);
}

- (void)hidePointerForPort:(int)port
{
  [self setPointerNormalizedX:0.0 normalizedY:0.0 visible:NO forPort:port];
}

- (void)applyCurrentStateLockedForPort:(int)port forceAll:(BOOL)forceAll
{
  if (!_runtime)
    return;

  auto& state = _ports[port];
  const auto now = std::chrono::steady_clock::now();
  const RHFWiiButtonMask desired = state.touchMask | state.controllerMask | state.pulseMask;

  for (size_t i = 0; i < kButtonMappings.size(); ++i)
  {
    const auto& m = kButtonMappings[i];
    const bool wantPressed = (desired & m.mask) != 0;
    const bool wasPressed = (state.lastAppliedMask & m.mask) != 0;

    if (wantPressed)
    {
      state.releasePending[i] = false;
      if (!wasPressed || forceAll)
      {
        state.pressTimestamps[i] = now;
        _runtime->SetWiiControlState(port, m.control, 1.0);
        state.lastAppliedMask |= m.mask;
      }
      continue;
    }

    // Button released: if held >= 18 ms (normal hold/release cue), release immediately (0 ms lag).
    // If tapped faster than 18 ms, finish the remaining milliseconds so 60 Hz WPAD catches it.
    if (wasPressed)
    {
      const auto elapsed = now - state.pressTimestamps[i];
      if (elapsed >= kMinTapPulseDuration || forceAll)
      {
        state.releasePending[i] = false;
        _runtime->SetWiiControlState(port, m.control, 0.0);
        state.lastAppliedMask &= ~m.mask;
      }
      else if (!state.releasePending[i])
      {
        state.releasePending[i] = true;
        const auto remainingNs =
            std::chrono::duration_cast<std::chrono::nanoseconds>(kMinTapPulseDuration - elapsed)
                .count();
        __weak RHFRhythmInputMixer* weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, remainingNs), _latchQueue, ^{
          RHFRhythmInputMixer* strongSelf = weakSelf;
          if (!strongSelf)
            return;
          std::lock_guard innerLock(strongSelf->_mutex);
          auto& innerState = strongSelf->_ports[port];
          if (!innerState.releasePending[i])
            return;
          const RHFWiiButtonMask latest =
              innerState.touchMask | innerState.controllerMask | innerState.pulseMask;
          if ((latest & m.mask) == 0)
          {
            innerState.releasePending[i] = false;
            if (strongSelf->_runtime)
              strongSelf->_runtime->SetWiiControlState(port, m.control, 0.0);
            innerState.lastAppliedMask &= ~m.mask;
          }
        });
      }
    }
    else if (forceAll)
    {
      _runtime->SetWiiControlState(port, m.control, 0.0);
    }
  }
}

@end
