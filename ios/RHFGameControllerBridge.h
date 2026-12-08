#import <Foundation/Foundation.h>

#import "RHFRhythmInputMixer.h"

@class GCController;

typedef NS_ENUM(NSInteger, RHFControllerFamily) {
  RHFControllerFamilyNone = 0,
  RHFControllerFamilyXbox,
  RHFControllerFamilyPlayStation,
  RHFControllerFamilySwitch,
  RHFControllerFamilyAppleTVRemote,
  RHFControllerFamilyGeneric,
};

typedef NS_ENUM(NSInteger, RHFRemotePlayPauseMode) {
  RHFRemotePlayPauseModeABChord = 0,
  RHFRemotePlayPauseModeB = 1,
};

NS_ASSUME_NONNULL_BEGIN

// 1P-only Apple GameController bridge shared across iOS, tvOS, and macOS.
// Supports Xbox (One / Series), PlayStation (DualShock 4 / DualSense),
// Nintendo Switch (Pro Controller / Joy-Con L+R / single Joy-Con), MFi/HID gamepads,
// and (when enabled on tvOS) Apple TV Siri Remote (2nd/3rd gen Clickpad & 1st gen fallback).
@interface RHFGameControllerBridge : NSObject

@property(nonatomic, readonly) BOOL hasConnectedController;
@property(nonatomic, readonly) NSInteger connectedControllerCount;
@property(nonatomic, readonly) RHFControllerFamily connectedControllerFamily;
@property(nonatomic, readonly, copy, nullable) NSString* connectedControllerName;
@property(nonatomic, readonly, copy, nullable) NSString* secondaryControllerName;
@property(nonatomic, readonly) BOOL isUsingAppleTVRemote;

// When YES (default on macOS), controller inputs are gated while the app is inactive.
@property(nonatomic, assign) BOOL requireActiveApplication;

// When YES (default on tvOS), allows Apple TV Siri Remote as a fallback 1P controller
// whenever no physical Bluetooth gamepad is connected.
@property(nonatomic, assign) BOOL allowRemoteControlDevices;

// Mapping for Siri Remote Play/Pause (buttonX): default is single-press A+B chord.
@property(nonatomic, assign) RHFRemotePlayPauseMode remotePlayPauseMode;

@property(nonatomic, copy, nullable) void (^onControllerMaskChanged)(RHFWiiButtonMask mask);
@property(nonatomic, copy, nullable) void (^onSecondaryControllerMaskChanged)(RHFWiiButtonMask mask);
@property(nonatomic, copy, nullable) void (^onConnectionChanged)(BOOL connected);
@property(nonatomic, copy, nullable) void (^onRemoteMenuPressed)(void);

- (void)startObserving;
- (void)stopObserving;

// Pure sampling/classification helpers (also exercised directly by unit tests).
+ (BOOL)isRemoteControlController:(GCController*)controller;
+ (BOOL)isSupportedGamepadController:(GCController*)controller;
+ (BOOL)isSupportedGamepadController:(GCController*)controller allowRemotes:(BOOL)allowRemotes;
+ (RHFControllerFamily)classifyController:(GCController*)controller;
+ (NSString*)displayNameForController:(GCController*)controller;
+ (RHFWiiButtonMask)sampleMaskForController:(GCController*)controller
                       useNintendoFaceLayout:(BOOL)useNintendoFaceLayout;
+ (RHFWiiButtonMask)sampleMaskForController:(GCController*)controller
                       useNintendoFaceLayout:(BOOL)useNintendoFaceLayout
                         remotePlayPauseMode:(RHFRemotePlayPauseMode)remotePlayPauseMode;

@end

NS_ASSUME_NONNULL_END
