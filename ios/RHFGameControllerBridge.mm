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
  if (@available(iOS 14.0, macOS 11.0, *))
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
    controller.microGamepad.valueChangedHandler = nil;
  if (controller.physicalInputProfile)
    controller.physicalInputProfile.valueDidChangeHandler = nil;
  controller.playerIndex = GCControllerPlayerIndexUnset;
}
}  // namespace

@interface RHFGameControllerBridge ()
@property(nonatomic, strong, nullable) GCController* activeController;
@property(nonatomic, assign) BOOL observing;
@property(nonatomic, assign) RHFControllerFamily connectedControllerFamily;
@property(nonatomic, copy, nullable) NSString* connectedControllerName;
@end

@implementation RHFGameControllerBridge
{
  dispatch_queue_t _inputQueue;
  std::atomic<bool> _applicationActive;
  std::atomic<bool> _requireActiveApp;
  std::atomic<bool> _useNintendoFaceLayout;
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
    _useNintendoFaceLayout.store(false, std::memory_order_relaxed);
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

- (BOOL)hasConnectedController
{
  return self.activeController != nil;
}

+ (BOOL)isSupportedGamepadController:(GCController*)controller
{
  if (!controller || IsRemoteControlDevice(controller))
    return NO;
  return controller.extendedGamepad != nil || UsesSingleJoyConOrMicroProfile(controller);
}

+ (RHFControllerFamily)classifyController:(GCController*)controller
{
  if (!controller)
    return RHFControllerFamilyNone;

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
  default:
    return @"Game Controller";
  }
}

+ (RHFWiiButtonMask)sampleMaskForController:(GCController*)controller
                       useNintendoFaceLayout:(BOOL)useNintendoFaceLayout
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
  self.connectedControllerFamily = RHFControllerFamilyNone;
  self.connectedControllerName = nil;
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
  if (_requireActiveApp.load(std::memory_order_relaxed) && self.onControllerMaskChanged)
    self.onControllerMaskChanged(RHFWiiButtonNone);
}
#endif

- (void)detachCurrentController
{
  ClearHandlersOnController(self.activeController);
  self.activeController = nil;
  _useNintendoFaceLayout.store(false, std::memory_order_relaxed);
}

- (nullable GCController*)selectPrimaryController
{
  // 1P-only selection: prefer the most recently interacted gamepad (GCController.current)
  // if it is a supported controller; otherwise prefer an extended gamepad over a micro gamepad.
  GCController* current = [GCController current];
  if (current && [RHFGameControllerBridge isSupportedGamepadController:current] &&
      current.extendedGamepad != nil)
    return current;

  GCController* firstExtended = nil;
  GCController* firstMicro = nil;
  for (GCController* c in [GCController controllers])
  {
    if (![RHFGameControllerBridge isSupportedGamepadController:c])
      continue;
    if (c.extendedGamepad)
    {
      firstExtended = c;
      break;
    }
    if (!firstMicro)
      firstMicro = c;
  }

  if (firstExtended)
    return firstExtended;
  if (current && [RHFGameControllerBridge isSupportedGamepadController:current])
    return current;
  return firstMicro;
}

- (void)reconcileControllers
{
  GCController* candidate = [self selectPrimaryController];
  if (candidate == self.activeController)
  {
    if (candidate && candidate.playerIndex != GCControllerPlayerIndex1)
      candidate.playerIndex = GCControllerPlayerIndex1;
    return;
  }

  const BOOL wasConnected = (self.activeController != nil);
  [self detachCurrentController];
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
      DisableSystemGestureDelay(candidate.physicalInputProfile.buttons[GCInputButtonOptions]);
      DisableSystemGestureDelay(candidate.physicalInputProfile.buttons[GCInputButtonHome]);

      // Single Joy-Con reports stick/A/X/Menu via microGamepad and B/Y/SL/SR via
      // physicalInputProfile; attach handlers to both so no press is missed.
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

  const BOOL nowConnected = (self.activeController != nil);
  if (nowConnected != wasConnected || nowConnected)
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
  const RHFWiiButtonMask mask =
      [RHFGameControllerBridge sampleMaskForController:controller
                                 useNintendoFaceLayout:nintendoLayout];
  if (self.onControllerMaskChanged)
    self.onControllerMaskChanged(mask);
}

@end
