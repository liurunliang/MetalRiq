#import <UIKit/UIKit.h>

#import "RHFRhythmInputMixer.h"
#import "RHFSceneTouchClassifier.h"

typedef NS_ENUM(NSInteger, RHFControlLayoutStyle) {
  RHFControlLayoutStyleTouchable = 0,
  RHFControlLayoutStyleClassic = 1,
};

NS_ASSUME_NONNULL_BEGIN

// Low-latency raw UIResponder touch overlay supporting:
// - Touchable mode (default): per-stage adaptive full-screen split zones with finger glow,
//   direct 16:9 native Wii IR menu touch, 2P shared-screen touch, iOS 26 Liquid Glass pills,
//   iPad top-letterbox bar placement, and loading-transition control hiding.
// - Classic mode: traditional translucent corner button overlay.
@interface RHFRhythmTouchView : UIView

@property(nonatomic, assign) RHFControlLayoutStyle layoutStyle;
@property(nonatomic, assign) RHFSceneTouchDescriptor sceneDescriptor;
@property(nonatomic, assign) CGRect videoCanvasFrame;
@property(nonatomic, assign) NSInteger connectedControllerCount;
@property(nonatomic, assign) BOOL physicalControllerConnected;
@property(nonatomic, assign) BOOL hapticsEnabled;
@property(nonatomic, assign) BOOL showDPadInOverlay;
@property(nonatomic, assign) CGFloat overlayOpacity;
@property(nonatomic, readonly) BOOL isPauseMenuTouchActive;

@property(nonatomic, copy, nullable) void (^onTouchMaskChanged)(RHFWiiButtonMask mask);
@property(nonatomic, copy, nullable) void (^onSecondaryTouchMaskChanged)(RHFWiiButtonMask mask);
@property(nonatomic, copy, nullable) void (^onMenuPointerUpdated)(double normX, double normY,
                                                                  BOOL visible);
@property(nonatomic, copy, nullable) void (^onPulseButtonsRequested)(RHFWiiButtonMask mask,
                                                                     uint32_t durationMs, int port);
@property(nonatomic, copy, nullable) void (^onSettingsButtonTapped)(void);

- (void)clearActiveTouches;

@end

NS_ASSUME_NONNULL_END
