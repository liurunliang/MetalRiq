#import "RHFGameControllerBridge.h"

#import <GameController/GameController.h>
#import <TargetConditionals.h>
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#endif

#include <atomic>

namespace
{
constexpr float kTriggerChordThreshold = 0.35f;
constexpr float kStickDeadzone = 0.45f;

BOOL StringContainsInsensitive(NSString* _Nullable haystack, NSString* needle)
{
  if (haystack.length == 0)
    return NO;
  return [haystack rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound;
}

BOOL IsRemoteControlDevice(GCController* controller)
{
  NSString* category = controller.productCategory;
  if (category.length == 0)
    return NO;
  if ([category isEqualToString:GCProductCategorySiriRemote1stGen] ||
      [category isEqualToString:GCProductCategorySiriRemote2ndGen] ||
      [category isEqualToString:GCProductCategoryControlCenterRemote] ||
      [category isEqualToString:GCProductCategoryUniversalElectronicsRemote] ||
      [category isEqualToString:GCProductCategoryCoalescedRemote])
    return YES;
  return StringContainsInsensitive(category, @"Siri Remote") ||
         StringContainsInsensitive(category, @"Control Center Remote");
}

BOOL HasDirectionalClickpad(GCController* controller)
{
  GCPhysicalInputProfile* profile = controller.physicalInputProfile;
  if (!profile)
    return NO;
  if (@available(iOS 14.5, macOS 11.3, tvOS 14.5, *))
  {
    if (profile.dpads[GCInputDirectionalCardinalDpad] != nil)
      return YES;
  }
  return NO;
}

BOOL UsesSingleJoyConOrMicroProfile(GCController* controller)
{
  return controller.extendedGamepad == nil && controller.microGamepad != nil;
}

BOOL UsesNintendoPrintedFaceLayout(GCController* controller, GCExtendedGamepad* pad)
{
  // Prefer Apple's live SF Symbols name: it automatically reflects both physical Nintendo labels
  // (East = A, South = B) and any user-configured button swap in iOS/macOS System Settings.
  NSString* symA = pad.buttonA.sfSymbolsName;
  NSString* symB = pad.buttonB.sfSymbolsName;
  if ([symA isEqualToString:@"b.circle"] && [symB isEqualToString:@"a.circle"])
    return YES;
  if ([symA isEqualToString:@"a.circle"] && [symB isEqualToString:@"b.circle"])
    return NO;
  return [RHFGameControllerBridge classifyController:controller] == RHFControllerFamilySwitch;
}

BOOL ProfileButtonPressed(GCPhysicalInputProfile* _Nullable profile, NSString* name)
{
  if (!profile)
    return NO;
  GCControllerButtonInput* btn = profile.buttons[name];
  return btn != nil && btn.pressed;
}

void DisableSystemGestureDelay(GCControllerElement* _Nullable element)
{
  if (!element)
    return;
  if (@available(iOS 14.0, macOS 11.0, tvOS 14.0, *))
  {
    element.preferredSystemGestureState = GCSystemGestureStateDisabled;
  }
}

void ClearHandlersOnController(GCController* _Nullable controller)
{
  if (!controller)
    return;
  if (controller.extendedGamepad)
    controller.extendedGamepad.valueChangedHandler = nil;
  if (controller.microGamepad)
  {
    controller.microGamepad.valueChangedHandler = nil;
    controller.microGamepad.buttonMenu.pressedChangedHandler = nil;
  }
  if (controller.physicalInputProfile)
    controller.physicalInputProfile.valueDidChangeHandler = nil;
  controller.playerIndex = GCControllerPlayerIndexUnset;
}
}  // namespace

@interface RHFGameControllerBridge ()
@property(nonatomic, strong, nullable) GCController* activeController;
@property(nonatomic, strong, nullable) GCController* secondaryController;
@property(nonatomic, assign) BOOL observing;
@property(nonatomic, assign) RHFControllerFamily connectedControllerFamily;
@property(nonatomic, copy, nullable) NSString* connectedControllerName;
@property(nonatomic, copy, nullable) NSString* secondaryControllerName;
@end

@implementation RHFGameControllerBridge
{
  dispatch_queue_t _inputQueue;
  std::atomic<bool> _applicationActive;
  std::atomic<bool> _requireActiveApp;
  std::atomic<bool> _useNintendoFaceLayout;
  std::atomic<bool> _secondaryUseNintendoFaceLayout;
  std::atomic<bool> _allowRemoteControlDevices;
  std::atomic<int> _remotePlayPauseMode;
}

- (instancetype)init
{
  self = [super init];
  if (self)
  {
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
    _inputQueue = dispatch_queue_create("dev.rhf.gamecontroller.1p", attr);
    _applicationActive.store(true, std::memory_order_relaxed);
#if TARGET_OS_OSX
    _requireActiveApp.store(true, std::memory_order_relaxed);
#else
    _requireActiveApp.store(false, std::memory_order_relaxed);
#endif
#if TARGET_OS_TV
    _allowRemoteControlDevices.store(true, std::memory_order_relaxed);
#else
    _allowRemoteControlDevices.store(false, std::memory_order_relaxed);
#endif
    _remotePlayPauseMode.store(static_cast<int>(RHFRemotePlayPauseModeABChord),
                               std::memory_order_relaxed);
    _useNintendoFaceLayout.store(false, std::memory_order_relaxed);
    _secondaryUseNintendoFaceLayout.store(false, std::memory_order_relaxed);
  }
  return self;
}

- (BOOL)requireActiveApplication
{
  return _requireActiveApp.load(std::memory_order_relaxed) ? YES : NO;
}

- (void)setRequireActiveApplication:(BOOL)requireActiveApplication
{
  _requireActiveApp.store(requireActiveApplication ? true : false, std::memory_order_relaxed);
}

- (BOOL)allowRemoteControlDevices
{
  return _allowRemoteControlDevices.load(std::memory_order_relaxed) ? YES : NO;
}

- (void)setAllowRemoteControlDevices:(BOOL)allowRemoteControlDevices
{
  const bool next = allowRemoteControlDevices ? true : false;
  const bool prev = _allowRemoteControlDevices.exchange(next, std::memory_order_relaxed);
  if (prev != next && self.observing)
  {
    if ([NSThread isMainThread])
    {
      [self reconcileControllers];
    }
    else
    {
      __weak RHFGameControllerBridge* weakSelf = self;
      dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf reconcileControllers];
      });
    }
  }
}

- (RHFRemotePlayPauseMode)remotePlayPauseMode
{
  return static_cast<RHFRemotePlayPauseMode>(_remotePlayPauseMode.load(std::memory_order_relaxed));
}

- (void)setRemotePlayPauseMode:(RHFRemotePlayPauseMode)remotePlayPauseMode
{
  _remotePlayPauseMode.store(static_cast<int>(remotePlayPauseMode), std::memory_order_relaxed);
  GCController* active = self.activeController;
  if (active && IsRemoteControlDevice(active))
  {
    __weak RHFGameControllerBridge* weakSelf = self;
    dispatch_async(_inputQueue, ^{
      RHFGameControllerBridge* strongSelf = weakSelf;
      if (strongSelf && strongSelf.activeController == active)
        [strongSelf publishSampleForController:active];
    });
  }
}

- (BOOL)hasConnectedController
{
  return self.activeController != nil;
}

- (NSInteger)connectedControllerCount
{
  NSInteger count = 0;
  if (self.activeController)
    ++count;
  if (self.secondaryController)
    ++count;
  return count;
}

- (BOOL)isUsingAppleTVRemote
{
  return self.connectedControllerFamily == RHFControllerFamilyAppleTVRemote;
}

+ (BOOL)isRemoteControlController:(GCController*)controller
{
  return controller != nil && IsRemoteControlDevice(controller);
}

+ (BOOL)isSupportedGamepadController:(GCController*)controller
{
  return [self isSupportedGamepadController:controller allowRemotes:NO];
}

+ (BOOL)isSupportedGamepadController:(GCController*)controller allowRemotes:(BOOL)allowRemotes
{
  if (!controller)
    return NO;
  if (IsRemoteControlDevice(controller))
    return allowRemotes && controller.microGamepad != nil;
  return controller.extendedGamepad != nil || UsesSingleJoyConOrMicroProfile(controller);
}

+ (RHFControllerFamily)classifyController:(GCController*)controller
{
  if (!controller)
    return RHFControllerFamilyNone;

  if (IsRemoteControlDevice(controller))
    return RHFControllerFamilyAppleTVRemote;

  NSString* category = controller.productCategory;
  NSString* vendor = controller.vendorName;

  if ([category isEqualToString:GCProductCategoryXboxOne] ||
      StringContainsInsensitive(category, @"Xbox") ||
      StringContainsInsensitive(vendor, @"Xbox"))
    return RHFControllerFamilyXbox;

  if ([category isEqualToString:GCProductCategoryDualSense] ||
      [category isEqualToString:GCProductCategoryDualShock4] ||
      StringContainsInsensitive(category, @"DualSense") ||
      StringContainsInsensitive(category, @"DualShock") ||
      StringContainsInsensitive(vendor, @"DualSense") ||
      StringContainsInsensitive(vendor, @"DualShock") ||
      StringContainsInsensitive(vendor, @"PlayStation"))
    return RHFControllerFamilyPlayStation;

  if (StringContainsInsensitive(category, @"Switch") ||
      StringContainsInsensitive(category, @"Joy-Con") ||
      StringContainsInsensitive(category, @"Nintendo") ||
      StringContainsInsensitive(vendor, @"Switch") ||
      StringContainsInsensitive(vendor, @"Joy-Con") ||
      StringContainsInsensitive(vendor, @"Pro Controller") ||
      StringContainsInsensitive(vendor, @"Nintendo"))
    return RHFControllerFamilySwitch;

  return RHFControllerFamilyGeneric;
}

+ (NSString*)displayNameForController:(GCController*)controller
{
  if (!controller)
    return @"";
  if (IsRemoteControlDevice(controller))
  {
    if (HasDirectionalClickpad(controller) ||
        [controller.productCategory isEqualToString:GCProductCategorySiriRemote2ndGen])
      return @"Apple TV 遥控器（点按环）";
    if ([controller.productCategory isEqualToString:GCProductCategoryControlCenterRemote])
      return @"iPhone 控制中心遥控器";
    return @"Apple TV 遥控器";
  }
  if (controller.vendorName.length > 0)
    return controller.vendorName;
  if (controller.productCategory.length > 0)
    return controller.productCategory;
  switch ([self classifyController:controller])
  {
  case RHFControllerFamilyXbox:
    return @"Xbox Controller";
  case RHFControllerFamilyPlayStation:
    return @"PlayStation Controller";
  case RHFControllerFamilySwitch:
    return @"Nintendo Switch Controller";
  case RHFControllerFamilyAppleTVRemote:
    return @"Apple TV 遥控器";
  default:
    return @"Game Controller";
  }
}

+ (RHFWiiButtonMask)sampleMaskForController:(GCController*)controller
                       useNintendoFaceLayout:(BOOL)useNintendoFaceLayout
{
  return [self sampleMaskForController:controller
                  useNintendoFaceLayout:useNintendoFaceLayout
                    remotePlayPauseMode:RHFRemotePlayPauseModeABChord];
}

+ (RHFWiiButtonMask)sampleMaskForController:(GCController*)controller
                       useNintendoFaceLayout:(BOOL)useNintendoFaceLayout
                         remotePlayPauseMode:(RHFRemotePlayPauseMode)remotePlayPauseMode
{
  if (!controller)
    return RHFWiiButtonNone;

  if (GCExtendedGamepad* pad = controller.extendedGamepad)
  {
    const BOOL nintendoLayout = useNintendoFaceLayout;
    RHFWiiButtonMask mask = RHFWiiButtonNone;

    // Face buttons:
    // - Xbox: A -> Wii A, B -> Wii B, Y -> Wii 1, X -> Wii 2
    // - PS  : Cross -> Wii A, Circle -> Wii B, Triangle -> Wii 1, Square -> Wii 2
    // - Switch (default OS layout): physical A (East/buttonB) -> Wii A,
    //                               physical B (South/buttonA) -> Wii B,
    //                               physical X (North/buttonY) -> Wii 1,
    //                               physical Y (West/buttonX) -> Wii 2
    GCControllerButtonInput* primaryFace = nintendoLayout ? pad.buttonB : pad.buttonA;
    GCControllerButtonInput* secondaryFace = nintendoLayout ? pad.buttonA : pad.buttonB;

    if (primaryFace.pressed)
      mask |= RHFWiiButtonA;

    // Shoulder buttons (L1/R1, LB/RB, L/R) mirror Wii B for ergonomic thumb(A)+index(B) chords.
    if (secondaryFace.pressed || pad.leftShoulder.pressed || pad.rightShoulder.pressed)
      mask |= RHFWiiButtonB;

    // Triggers (L2/R2, LT/RT, ZL/ZR) act as a dedicated single-press A+B chord macro.
    // Analog triggers (Xbox/PS) require > 35% pull to avoid hair-trigger accidental inputs;
    // digital triggers (Switch ZL/ZR, analog == NO) also honor .pressed directly.
    const BOOL leftTriggerActive =
        pad.leftTrigger.value > kTriggerChordThreshold ||
        (!pad.leftTrigger.analog && pad.leftTrigger.pressed);
    const BOOL rightTriggerActive =
        pad.rightTrigger.value > kTriggerChordThreshold ||
        (!pad.rightTrigger.analog && pad.rightTrigger.pressed);
    if (leftTriggerActive || rightTriggerActive)
      mask |= (RHFWiiButtonA | RHFWiiButtonB);

    if (pad.buttonY.pressed)
      mask |= RHFWiiButtonOne;
    if (pad.buttonX.pressed)
      mask |= RHFWiiButtonTwo;

    if (pad.buttonMenu.pressed)
      mask |= RHFWiiButtonPlus;
    if (pad.buttonOptions.pressed)
      mask |= RHFWiiButtonMinus;
    if (pad.buttonHome.pressed)
      mask |= RHFWiiButtonHome;

    if (pad.dpad.up.pressed || pad.leftThumbstick.yAxis.value > kStickDeadzone)
      mask |= RHFWiiButtonDPadUp;
    if (pad.dpad.down.pressed || pad.leftThumbstick.yAxis.value < -kStickDeadzone)
      mask |= RHFWiiButtonDPadDown;
    if (pad.dpad.left.pressed || pad.leftThumbstick.xAxis.value < -kStickDeadzone)
      mask |= RHFWiiButtonDPadLeft;
    if (pad.dpad.right.pressed || pad.leftThumbstick.xAxis.value > kStickDeadzone)
      mask |= RHFWiiButtonDPadRight;

    return mask;
  }

  if (GCMicroGamepad* micro = controller.microGamepad)
  {
    GCPhysicalInputProfile* profile = controller.physicalInputProfile;
    RHFWiiButtonMask mask = RHFWiiButtonNone;

    if (IsRemoteControlDevice(controller))
    {
      // Apple TV Siri Remote (2nd/3rd gen silver Clickpad & 1st gen / Control Center fallback):
      // On 2nd/3rd gen remotes, micro.buttonA fires when pressing ANYWHERE on the clickpad
      // including the outer directional ring. Use GCInputDirectionalCenterButton for Wii A
      // and GCInputDirectionalCardinalDpad for physical outer-ring D-Pad clicks so directional
      // clicks never accidentally trigger A and capacitive resting never causes D-Pad drift.
      GCControllerButtonInput* centerBtn = nil;
      GCControllerDirectionPad* cardinalDpad = nil;
      if (@available(iOS 15.0, macOS 12.0, tvOS 15.0, *))
      {
        centerBtn = profile.buttons[GCInputDirectionalCenterButton];
      }
      if (@available(iOS 14.5, macOS 11.3, tvOS 14.5, *))
      {
        cardinalDpad = profile.dpads[GCInputDirectionalCardinalDpad];
      }

      if (centerBtn != nil)
      {
        if (centerBtn.pressed)
          mask |= RHFWiiButtonA;
      }
      else if (micro.buttonA.pressed)
      {
        mask |= RHFWiiButtonA;
      }

      if (micro.buttonX.pressed)
      {
        if (remotePlayPauseMode == RHFRemotePlayPauseModeABChord)
          mask |= (RHFWiiButtonA | RHFWiiButtonB);
        else
          mask |= RHFWiiButtonB;
      }

      if (cardinalDpad != nil)
      {
        if (cardinalDpad.up.pressed)
          mask |= RHFWiiButtonDPadUp;
        if (cardinalDpad.down.pressed)
          mask |= RHFWiiButtonDPadDown;
        if (cardinalDpad.left.pressed)
          mask |= RHFWiiButtonDPadLeft;
        if (cardinalDpad.right.pressed)
          mask |= RHFWiiButtonDPadRight;
      }
      else
      {
        if (micro.dpad.up.pressed || micro.dpad.yAxis.value > kStickDeadzone)
          mask |= RHFWiiButtonDPadUp;
        if (micro.dpad.down.pressed || micro.dpad.yAxis.value < -kStickDeadzone)
          mask |= RHFWiiButtonDPadDown;
        if (micro.dpad.left.pressed || micro.dpad.xAxis.value < -kStickDeadzone)
          mask |= RHFWiiButtonDPadLeft;
        if (micro.dpad.right.pressed || micro.dpad.xAxis.value > kStickDeadzone)
          mask |= RHFWiiButtonDPadRight;
      }

      // Note: Siri Remote Menu/Back (<) is delivered via micro.buttonMenu.pressedChangedHandler
      // -> onRemoteMenuPressed so single-press (Wii +) and double-press (toggle Play/Pause mode)
      // work reliably despite tvOS's brief Menu gesture-recognizer pulse.
      return mask;
    }

    if (micro.buttonA.pressed)
      mask |= RHFWiiButtonA;
    if (micro.buttonX.pressed || ProfileButtonPressed(profile, GCInputButtonB) ||
        ProfileButtonPressed(profile, GCInputLeftShoulder))
      mask |= RHFWiiButtonB;
    // Right shoulder (SR on a single sideways Joy-Con) provides single-press A+B chord.
    if (ProfileButtonPressed(profile, GCInputRightShoulder))
      mask |= (RHFWiiButtonA | RHFWiiButtonB);
    if (ProfileButtonPressed(profile, GCInputButtonY))
      mask |= RHFWiiButtonOne;
    if (micro.buttonMenu.pressed || ProfileButtonPressed(profile, GCInputButtonMenu))
      mask |= RHFWiiButtonPlus;
    if (ProfileButtonPressed(profile, GCInputButtonOptions))
      mask |= RHFWiiButtonMinus;
    if (ProfileButtonPressed(profile, GCInputButtonHome))
      mask |= RHFWiiButtonHome;

    if (micro.dpad.up.pressed || micro.dpad.yAxis.value > kStickDeadzone)
      mask |= RHFWiiButtonDPadUp;
    if (micro.dpad.down.pressed || micro.dpad.yAxis.value < -kStickDeadzone)
      mask |= RHFWiiButtonDPadDown;
    if (micro.dpad.left.pressed || micro.dpad.xAxis.value < -kStickDeadzone)
      mask |= RHFWiiButtonDPadLeft;
    if (micro.dpad.right.pressed || micro.dpad.xAxis.value > kStickDeadzone)
      mask |= RHFWiiButtonDPadRight;

    return mask;
  }

  return RHFWiiButtonNone;
}

- (void)startObserving
{
  if (self.observing)
    return;
  self.observing = YES;

#if TARGET_OS_OSX
  if (@available(macOS 11.3, *))
  {
    // Unbundled macOS executables launched from terminal need background monitoring enabled so
    // GameController delivers events reliably; we gate delivery ourselves on NSApp active state.
    GCController.shouldMonitorBackgroundEvents = YES;
  }
  _applicationActive.store(NSApp ? [NSApp isActive] : true, std::memory_order_relaxed);
#endif

  NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
  [nc addObserver:self
         selector:@selector(handleControllerListNotification:)
             name:GCControllerDidConnectNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(handleControllerListNotification:)
             name:GCControllerDidDisconnectNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(handleControllerListNotification:)
             name:GCControllerDidBecomeCurrentNotification
           object:nil];
  if (@available(iOS 16.0, macOS 13.0, *))
  {
    [nc addObserver:self
           selector:@selector(handleUserCustomizationsChanged:)
               name:GCControllerUserCustomizationsDidChangeNotification
             object:nil];
  }
#if TARGET_OS_OSX
  [nc addObserver:self
         selector:@selector(handleMacAppDidBecomeActive:)
             name:NSApplicationDidBecomeActiveNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(handleMacAppDidResignActive:)
             name:NSApplicationDidResignActiveNotification
           object:nil];
  [nc addObserver:self
         selector:@selector(handleMacAppDidBecomeActive:)
             name:NSWindowDidBecomeKeyNotification
           object:nil];
#endif

  [self reconcileControllers];
}

- (void)stopObserving
{
  if (!self.observing)
    return;
  self.observing = NO;
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [self detachCurrentController];
  [self detachSecondaryController];
  self.connectedControllerFamily = RHFControllerFamilyNone;
  self.connectedControllerName = nil;
  self.secondaryControllerName = nil;
}

- (void)dealloc
{
  [self stopObserving];
}

- (void)handleControllerListNotification:(NSNotification*)notification
{
  (void)notification;
  if ([NSThread isMainThread])
  {
    [self reconcileControllers];
  }
  else
  {
    __weak RHFGameControllerBridge* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
      [weakSelf reconcileControllers];
    });
  }
}

- (void)handleUserCustomizationsChanged:(NSNotification*)notification
{
  GCController* changed = notification.object;
  __weak RHFGameControllerBridge* weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    RHFGameControllerBridge* strongSelf = weakSelf;
    if (!strongSelf || !strongSelf.activeController)
      return;
    if (changed == nil || changed == strongSelf.activeController)
    {
      if (GCExtendedGamepad* pad = strongSelf.activeController.extendedGamepad)
      {
        strongSelf->_useNintendoFaceLayout.store(
            UsesNintendoPrintedFaceLayout(strongSelf.activeController, pad) ? true : false,
            std::memory_order_relaxed);
      }
    }
    if (strongSelf.secondaryController &&
        (changed == nil || changed == strongSelf.secondaryController))
    {
      if (GCExtendedGamepad* pad = strongSelf.secondaryController.extendedGamepad)
      {
        strongSelf->_secondaryUseNintendoFaceLayout.store(
            UsesNintendoPrintedFaceLayout(strongSelf.secondaryController, pad) ? true : false,
            std::memory_order_relaxed);
      }
    }
  });
}

#if TARGET_OS_OSX
- (void)handleMacAppDidBecomeActive:(NSNotification*)notification
{
  (void)notification;
  _applicationActive.store(true, std::memory_order_relaxed);
  GCController* active = self.activeController;
  if (active)
    [self publishSampleForController:active];
}

- (void)handleMacAppDidResignActive:(NSNotification*)notification
{
  (void)notification;
  _applicationActive.store(false, std::memory_order_relaxed);
  if (_requireActiveApp.load(std::memory_order_relaxed))
  {
    if (self.onControllerMaskChanged)
      self.onControllerMaskChanged(RHFWiiButtonNone);
    if (self.onSecondaryControllerMaskChanged)
      self.onSecondaryControllerMaskChanged(RHFWiiButtonNone);
  }
}
#endif

- (void)detachCurrentController
{
  ClearHandlersOnController(self.activeController);
  self.activeController = nil;
  _useNintendoFaceLayout.store(false, std::memory_order_relaxed);
}

- (void)detachSecondaryController
{
  ClearHandlersOnController(self.secondaryController);
  self.secondaryController = nil;
  _secondaryUseNintendoFaceLayout.store(false, std::memory_order_relaxed);
}

- (nullable GCController*)selectSecondaryControllerExcluding:(nullable GCController*)primary
{
  if (!primary)
    return nil;
  GCController* firstExtended = nil;
  GCController* firstMicro = nil;
  for (GCController* c in [GCController controllers])
  {
    if (c == primary)
      continue;
    if (![RHFGameControllerBridge isSupportedGamepadController:c allowRemotes:NO])
      continue;
    if (c.extendedGamepad)
    {
      firstExtended = c;
      break;
    }
    if (!firstMicro)
      firstMicro = c;
  }
  return firstExtended ?: firstMicro;
}

- (nullable GCController*)selectPrimaryController
{
  const BOOL allowRemotes = _allowRemoteControlDevices.load(std::memory_order_relaxed) ? YES : NO;

  // 1P-only selection priority:
  // 1. Extended gamepad (Xbox / PS5 / Switch Pro / Joy-Con L+R), preferring GCController.current
  // 2. Non-remote micro gamepad (single sideways Switch Joy-Con)
  // 3. (tvOS) Physical Siri Remote with directional clickpad (2nd/3rd gen)
  // 4. (tvOS) Any other Apple TV Remote (1st gen / Control Center)
  GCController* current = [GCController current];
  if (current &&
      [RHFGameControllerBridge isSupportedGamepadController:current allowRemotes:NO] &&
      current.extendedGamepad != nil)
    return current;

  GCController* firstExtended = nil;
  GCController* firstGamepadMicro = nil;
  GCController* firstClickpadRemote = nil;
  GCController* firstOtherRemote = nil;
  for (GCController* c in [GCController controllers])
  {
    if (![RHFGameControllerBridge isSupportedGamepadController:c allowRemotes:allowRemotes])
      continue;
    if (c.extendedGamepad)
    {
      firstExtended = c;
      break;
    }
    if (!IsRemoteControlDevice(c))
    {
      if (!firstGamepadMicro)
        firstGamepadMicro = c;
    }
    else if (HasDirectionalClickpad(c) ||
             [c.productCategory isEqualToString:GCProductCategorySiriRemote2ndGen])
    {
      if (!firstClickpadRemote)
        firstClickpadRemote = c;
    }
    else if (!firstOtherRemote)
    {
      firstOtherRemote = c;
    }
  }

  if (firstExtended)
    return firstExtended;
  if (current &&
      [RHFGameControllerBridge isSupportedGamepadController:current allowRemotes:NO])
    return current;
  if (firstGamepadMicro)
    return firstGamepadMicro;
  if (firstClickpadRemote)
    return firstClickpadRemote;
  if (current &&
      [RHFGameControllerBridge isSupportedGamepadController:current allowRemotes:allowRemotes])
    return current;
  return firstOtherRemote;
}

- (void)reconcileControllers
{
  GCController* candidate = [self selectPrimaryController];
  GCController* secondaryCandidate = [self selectSecondaryControllerExcluding:candidate];
  const BOOL primaryChanged = (candidate != self.activeController);
  const BOOL secondaryChanged = (secondaryCandidate != self.secondaryController);
  if (!primaryChanged && !secondaryChanged)
  {
    if (candidate && candidate.playerIndex != GCControllerPlayerIndex1)
      candidate.playerIndex = GCControllerPlayerIndex1;
    if (secondaryCandidate && secondaryCandidate.playerIndex != GCControllerPlayerIndex2)
      secondaryCandidate.playerIndex = GCControllerPlayerIndex2;
    return;
  }

  const BOOL wasConnected = (self.activeController != nil);
  const NSInteger prevCount = self.connectedControllerCount;

  if (primaryChanged)
  {
    [self detachCurrentController];
    if (candidate && candidate == self.secondaryController)
      [self detachSecondaryController];
    self.activeController = candidate;

    if (candidate)
    {
      candidate.playerIndex = GCControllerPlayerIndex1;
      candidate.handlerQueue = _inputQueue;
      self.connectedControllerFamily = [RHFGameControllerBridge classifyController:candidate];
      self.connectedControllerName = [RHFGameControllerBridge displayNameForController:candidate];

      __weak RHFGameControllerBridge* weakSelf = self;
      __weak GCController* weakController = candidate;

      if (GCExtendedGamepad* pad = candidate.extendedGamepad)
      {
        DisableSystemGestureDelay(pad.buttonOptions);
        DisableSystemGestureDelay(pad.buttonHome);
        _useNintendoFaceLayout.store(UsesNintendoPrintedFaceLayout(candidate, pad) ? true : false,
                                     std::memory_order_relaxed);

        pad.valueChangedHandler = ^(GCExtendedGamepad* gamepad, GCControllerElement* element) {
          (void)gamepad;
          (void)element;
          RHFGameControllerBridge* strongSelf = weakSelf;
          GCController* strongController = weakController;
          if (strongSelf && strongController)
            [strongSelf publishSampleForController:strongController];
        };
      }
      else if (GCMicroGamepad* micro = candidate.microGamepad)
      {
        const BOOL isRemote = IsRemoteControlDevice(candidate);
        if (isRemote)
        {
          DisableSystemGestureDelay(micro.buttonX);
          if (!HasDirectionalClickpad(candidate))
          {
            micro.reportsAbsoluteDpadValues = YES;
            micro.allowsRotation = NO;
          }
          micro.buttonMenu.pressedChangedHandler =
              ^(GCControllerButtonInput* button, float value, BOOL pressed) {
                (void)button;
                (void)value;
                if (!pressed)
                  return;
                RHFGameControllerBridge* strongSelf = weakSelf;
                if (!strongSelf)
                  return;
                void (^menuCallback)(void) = strongSelf.onRemoteMenuPressed;
                if (menuCallback)
                  menuCallback();
              };
        }
        else
        {
          DisableSystemGestureDelay(candidate.physicalInputProfile.buttons[GCInputButtonOptions]);
          DisableSystemGestureDelay(candidate.physicalInputProfile.buttons[GCInputButtonHome]);
        }

        // Single Joy-Con reports stick/A/X/Menu via microGamepad and B/Y/SL/SR via
        // physicalInputProfile; Siri Remote 2nd/3rd gen reports CenterButton and CardinalDpad
        // via physicalInputProfile. Attach handlers to both so no press is missed.
        micro.valueChangedHandler = ^(GCMicroGamepad* gamepad, GCControllerElement* element) {
          (void)gamepad;
          (void)element;
          RHFGameControllerBridge* strongSelf = weakSelf;
          GCController* strongController = weakController;
          if (strongSelf && strongController)
            [strongSelf publishSampleForController:strongController];
        };
        candidate.physicalInputProfile.valueDidChangeHandler =
            ^(GCPhysicalInputProfile* profile, GCControllerElement* element) {
              (void)profile;
              (void)element;
              RHFGameControllerBridge* strongSelf = weakSelf;
              GCController* strongController = weakController;
              if (strongSelf && strongController)
                [strongSelf publishSampleForController:strongController];
            };
      }

      [self publishSampleForController:candidate];
    }
    else
    {
      self.connectedControllerFamily = RHFControllerFamilyNone;
      self.connectedControllerName = nil;
      if (self.onControllerMaskChanged)
        self.onControllerMaskChanged(RHFWiiButtonNone);
    }
  }

  if (secondaryCandidate != self.secondaryController)
  {
    [self detachSecondaryController];
    self.secondaryController = secondaryCandidate;
    if (secondaryCandidate)
    {
      secondaryCandidate.playerIndex = GCControllerPlayerIndex2;
      secondaryCandidate.handlerQueue = _inputQueue;
      self.secondaryControllerName =
          [RHFGameControllerBridge displayNameForController:secondaryCandidate];

      __weak RHFGameControllerBridge* weakSelf = self;
      __weak GCController* weakSecondary = secondaryCandidate;

      if (GCExtendedGamepad* pad = secondaryCandidate.extendedGamepad)
      {
        DisableSystemGestureDelay(pad.buttonOptions);
        DisableSystemGestureDelay(pad.buttonHome);
        _secondaryUseNintendoFaceLayout.store(
            UsesNintendoPrintedFaceLayout(secondaryCandidate, pad) ? true : false,
            std::memory_order_relaxed);
        pad.valueChangedHandler = ^(GCExtendedGamepad* gamepad, GCControllerElement* element) {
          (void)gamepad;
          (void)element;
          RHFGameControllerBridge* strongSelf = weakSelf;
          GCController* strongController = weakSecondary;
          if (strongSelf && strongController)
            [strongSelf publishSampleForSecondaryController:strongController];
        };
      }
      else if (GCMicroGamepad* micro = secondaryCandidate.microGamepad)
      {
        DisableSystemGestureDelay(
            secondaryCandidate.physicalInputProfile.buttons[GCInputButtonOptions]);
        DisableSystemGestureDelay(
            secondaryCandidate.physicalInputProfile.buttons[GCInputButtonHome]);
        micro.valueChangedHandler = ^(GCMicroGamepad* gamepad, GCControllerElement* element) {
          (void)gamepad;
          (void)element;
          RHFGameControllerBridge* strongSelf = weakSelf;
          GCController* strongController = weakSecondary;
          if (strongSelf && strongController)
            [strongSelf publishSampleForSecondaryController:strongController];
        };
        secondaryCandidate.physicalInputProfile.valueDidChangeHandler =
            ^(GCPhysicalInputProfile* profile, GCControllerElement* element) {
              (void)profile;
              (void)element;
              RHFGameControllerBridge* strongSelf = weakSelf;
              GCController* strongController = weakSecondary;
              if (strongSelf && strongController)
                [strongSelf publishSampleForSecondaryController:strongController];
            };
      }
      [self publishSampleForSecondaryController:secondaryCandidate];
    }
    else
    {
      self.secondaryControllerName = nil;
      if (self.onSecondaryControllerMaskChanged)
        self.onSecondaryControllerMaskChanged(RHFWiiButtonNone);
    }
  }

  const BOOL nowConnected = (self.activeController != nil);
  const NSInteger nowCount = self.connectedControllerCount;
  if (nowConnected != wasConnected || nowCount != prevCount || (primaryChanged && nowConnected))
  {
    void (^notify)(BOOL) = self.onConnectionChanged;
    if (notify)
    {
      if ([NSThread isMainThread])
      {
        notify(nowConnected);
      }
      else
      {
        dispatch_async(dispatch_get_main_queue(), ^{
          notify(nowConnected);
        });
      }
    }
  }
}

- (void)publishSampleForSecondaryController:(GCController*)controller
{
  if (_requireActiveApp.load(std::memory_order_relaxed) &&
      !_applicationActive.load(std::memory_order_relaxed))
  {
    if (self.onSecondaryControllerMaskChanged)
      self.onSecondaryControllerMaskChanged(RHFWiiButtonNone);
    return;
  }

  const BOOL nintendoLayout = _secondaryUseNintendoFaceLayout.load(std::memory_order_relaxed);
  const RHFWiiButtonMask mask =
      [RHFGameControllerBridge sampleMaskForController:controller
                                 useNintendoFaceLayout:nintendoLayout
                                   remotePlayPauseMode:RHFRemotePlayPauseModeABChord];
  if (self.onSecondaryControllerMaskChanged)
    self.onSecondaryControllerMaskChanged(mask);
}

- (void)publishSampleForController:(GCController*)controller
{
  if (_requireActiveApp.load(std::memory_order_relaxed) &&
      !_applicationActive.load(std::memory_order_relaxed))
  {
    if (self.onControllerMaskChanged)
      self.onControllerMaskChanged(RHFWiiButtonNone);
    return;
  }

  const BOOL nintendoLayout = _useNintendoFaceLayout.load(std::memory_order_relaxed);
  const RHFRemotePlayPauseMode remoteMode =
      static_cast<RHFRemotePlayPauseMode>(_remotePlayPauseMode.load(std::memory_order_relaxed));
  const RHFWiiButtonMask mask =
      [RHFGameControllerBridge sampleMaskForController:controller
                                 useNintendoFaceLayout:nintendoLayout
                                   remotePlayPauseMode:remoteMode];
  if (self.onControllerMaskChanged)
    self.onControllerMaskChanged(mask);
}

@end
