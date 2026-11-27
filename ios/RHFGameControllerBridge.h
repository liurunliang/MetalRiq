#import <Foundation/Foundation.h>

#import "RHFRhythmInputMixer.h"

@class GCController;

typedef NS_ENUM(NSInteger, RHFControllerFamily) {
  RHFControllerFamilyNone = 0,
  RHFControllerFamilyXbox,
  RHFControllerFamilyPlayStation,
  RHFControllerFamilySwitch,
  RHFControllerFamilyGeneric,
};

NS_ASSUME_NONNULL_BEGIN

// 1P-only Apple GameController bridge shared across iOS and macOS.
// Supports Xbox (One / Series), PlayStation (DualShock 4 / DualSense),
// Nintendo Switch (Pro Controller / Joy-Con L+R / single Joy-Con), and MFi/HID gamepads.
@interface RHFGameControllerBridge : NSObject

@property(nonatomic, readonly) BOOL hasConnectedController;
@property(nonatomic, readonly) RHFControllerFamily connectedControllerFamily;
@property(nonatomic, readonly, copy, nullable) NSString* connectedControllerName;

// When YES (default on macOS), controller inputs are gated while the app is inactive.
@property(nonatomic, assign) BOOL requireActiveApplication;

@property(nonatomic, copy, nullable) void (^onControllerMaskChanged)(RHFWiiButtonMask mask);
@property(nonatomic, copy, nullable) void (^onConnectionChanged)(BOOL connected);

- (void)startObserving;
- (void)stopObserving;

// Pure sampling/classification helpers (also exercised directly by unit tests).
+ (BOOL)isSupportedGamepadController:(GCController*)controller;
+ (RHFControllerFamily)classifyController:(GCController*)controller;
+ (NSString*)displayNameForController:(GCController*)controller;
+ (RHFWiiButtonMask)sampleMaskForController:(GCController*)controller
                       useNintendoFaceLayout:(BOOL)useNintendoFaceLayout;

@end

NS_ASSUME_NONNULL_END
