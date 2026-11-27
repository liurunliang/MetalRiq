#import "RHFMacControllerHost.h"

#import "RHFGameControllerBridge.h"
#import "RHFRhythmInputMixer.h"

#import <Foundation/Foundation.h>

#include <iostream>

namespace rhf
{
namespace
{
const char* FamilyLabel(RHFControllerFamily family)
{
  switch (family)
  {
  case RHFControllerFamilyXbox:
    return "Xbox";
  case RHFControllerFamilyPlayStation:
    return "PlayStation";
  case RHFControllerFamilySwitch:
    return "Nintendo Switch";
  case RHFControllerFamilyGeneric:
    return "Gamepad";
  case RHFControllerFamilyNone:
  default:
    return "None";
  }
}
}  // namespace

struct MacControllerHost::Impl
{
  RHFRhythmInputMixer* mixer = nil;
  RHFGameControllerBridge* bridge = nil;
  bool started = false;
};

MacControllerHost::MacControllerHost(bool allow_background_input)
    : m_impl(std::make_unique<Impl>())
{
  @autoreleasepool
  {
    m_impl->mixer = [[RHFRhythmInputMixer alloc] init];
    m_impl->bridge = [[RHFGameControllerBridge alloc] init];
    m_impl->bridge.requireActiveApplication = allow_background_input ? NO : YES;

    RHFRhythmInputMixer* mixer = m_impl->mixer;
    __weak RHFGameControllerBridge* weakBridge = m_impl->bridge;

    m_impl->bridge.onControllerMaskChanged = ^(RHFWiiButtonMask mask) {
      [mixer setControllerMask:mask];
    };

    m_impl->bridge.onConnectionChanged = ^(BOOL connected) {
      RHFGameControllerBridge* strongBridge = weakBridge;
      if (connected && strongBridge)
      {
        const char* family = FamilyLabel(strongBridge.connectedControllerFamily);
        NSString* name = strongBridge.connectedControllerName ?: @"Controller";
        std::cout << "[controller] 1P connected: " << name.UTF8String << " (" << family
                  << ") | L2/R2=A+B, L1/R1=B\n";
        std::cout.flush();
      }
      else
      {
        [mixer clearControllerInputsImmediately];
        std::cout << "[controller] 1P disconnected (keyboard input active)\n";
        std::cout.flush();
      }
    };
  }
}

MacControllerHost::~MacControllerHost()
{
  Stop();
}

void MacControllerHost::AttachRuntime(moderngekko::Runtime* runtime)
{
  @autoreleasepool
  {
    if (m_impl && m_impl->mixer)
      [m_impl->mixer attachRuntime:runtime];
  }
}

void MacControllerHost::Start()
{
  @autoreleasepool
  {
    if (!m_impl || m_impl->started)
      return;
    m_impl->started = true;
    [m_impl->bridge startObserving];
  }
}

void MacControllerHost::Stop()
{
  @autoreleasepool
  {
    if (!m_impl)
      return;
    if (m_impl->started)
    {
      m_impl->started = false;
      [m_impl->bridge stopObserving];
    }
    if (m_impl->mixer)
    {
      [m_impl->mixer clearAllTransientInputs];
      [m_impl->mixer attachRuntime:nullptr];
    }
  }
}

bool MacControllerHost::IsConnected() const
{
  @autoreleasepool
  {
    return m_impl && m_impl->bridge && m_impl->bridge.hasConnectedController;
  }
}
}  // namespace rhf
