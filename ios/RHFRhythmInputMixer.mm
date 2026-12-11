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

// 28 ms (~1.7 Wii 60 Hz poll intervals) minimum pulse width guarantees ultra-brief taps
// (including simultaneous A+B on Title screen) are never missed on 120 Hz displays while
// preserving 0 ms release latency on hold cues.
constexpr auto kMinTapPulseDuration = std::chrono::milliseconds(28);

struct PortState
{
  RHFWiiButtonMask touchMask = RHFWiiButtonNone;
  RHFWiiButtonMask controllerMask = RHFWiiButtonNone;
  RHFWiiButtonMask pulseMask = RHFWiiButtonNone;
  RHFWiiButtonMask menuBridgeMask = RHFWiiButtonNone;
  RHFWiiButtonMask lastAppliedMask = RHFWiiButtonNone;
  std::array<std::chrono::steady_clock::time_point, 11> pressTimestamps{};
  std::array<bool, 11> pressedByHuman{};
  std::array<bool, 11> releasePending{};
  std::array<uint64_t, 11> pulseGenerations{};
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
      p.pressedByHuman.fill(false);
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
      _runtime->SetWiiPointerState(port, 0.0, 0.0, false);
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

- (void)setMenuBridgeMask:(RHFWiiButtonMask)mask forPort:(int)port
{
  if (port < 0 || port >= kMaxPorts)
    return;
  std::lock_guard lock(_mutex);
  _ports[port].menuBridgeMask = mask;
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
    state.pressedByHuman.fill(false);
    state.releasePending.fill(false);
    state.lastAppliedMask = state.touchMask | state.pulseMask | state.menuBridgeMask;
    return;
  }

  const RHFWiiButtonMask otherSources = state.touchMask | state.pulseMask | state.menuBridgeMask;
  for (size_t i = 0; i < kButtonMappings.size(); ++i)
  {
    const auto& m = kButtonMappings[i];
    const bool stillHeldByOther = (otherSources & m.mask) != 0;
    const bool wasPressed = (state.lastAppliedMask & m.mask) != 0;
    if ((state.touchMask & m.mask) == 0)
      state.pressedByHuman[i] = false;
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
    state.menuBridgeMask = RHFWiiButtonNone;
    for (auto& gen : state.pulseGenerations)
      ++gen;
    state.pressedByHuman.fill(false);
    state.releasePending.fill(false);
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
  (void)normX;
  (void)normY;
  (void)visible;
  if (port < 0 || port >= kMaxPorts)
    return;
  std::lock_guard lock(_mutex);
  if (_runtime)
    _runtime->SetWiiPointerState(port, 0.0, 0.0, false);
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
  const RHFWiiButtonMask humanHoldMask = state.touchMask | state.controllerMask;
  const RHFWiiButtonMask desired = humanHoldMask | state.pulseMask | state.menuBridgeMask;

  for (size_t i = 0; i < kButtonMappings.size(); ++i)
  {
    const auto& m = kButtonMappings[i];
    const bool wantPressed = (desired & m.mask) != 0;
    const bool heldByHuman = (humanHoldMask & m.mask) != 0;
    const bool wasPressed = (state.lastAppliedMask & m.mask) != 0;

    if (wantPressed)
    {
      state.releasePending[i] = false;
      if (heldByHuman && !state.pressedByHuman[i])
      {
        state.pressedByHuman[i] = true;
        state.pressTimestamps[i] = now;
      }
      if (!wasPressed || forceAll)
      {
        if (heldByHuman)
          state.pressTimestamps[i] = now;
        _runtime->SetWiiControlState(port, m.control, 1.0);
        state.lastAppliedMask |= m.mask;
      }
      continue;
    }

    // Button released:
    // - Frame-exact menu bridge pulses and timed pulseButtons release immediately (0 delay).
    // - Human touch/controller taps shorter than kMinTapPulseDuration latch briefly so 60 Hz WPAD catches them.
    if (wasPressed)
    {
      const bool needsHumanLatch = state.pressedByHuman[i];
      const auto elapsed = now - state.pressTimestamps[i];
      if (!needsHumanLatch || elapsed >= kMinTapPulseDuration || forceAll)
      {
        state.pressedByHuman[i] = false;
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
          const RHFWiiButtonMask latest = innerState.touchMask | innerState.controllerMask |
                                          innerState.pulseMask | innerState.menuBridgeMask;
          if ((latest & m.mask) == 0)
          {
            innerState.pressedByHuman[i] = false;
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
      state.pressedByHuman[i] = false;
      _runtime->SetWiiControlState(port, m.control, 0.0);
    }
  }
}

@end
