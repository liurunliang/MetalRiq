#import <UIKit/UIKit.h>

#import "RHFRhythmInputMixer.h"
#import "RHFSceneTouchClassifier.h"

typedef NS_ENUM(NSInteger, RHFControlLayoutStyle) {
  RHFControlLayoutStyleTouchable = 0,
  RHFControlLayoutStyleClassic = 1,
};

NS_ASSUME_NONNULL_BEGIN

// Low-latency raw UIResponder touch overlay supporting:
// - Touchable mode (default): Title screen full-screen A+B chord, tap-to-advance presentation,
//   zero-IR native direct 16:9 menu tap & drag scrolling, per-stage adaptive split zones with
//   finger glow, 2P shared-screen touch, iOS 26 Liquid Glass pills, iPad top-letterbox bar
//   placement, and loading-transition control hiding.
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
@property(nonatomic, copy, nullable) void (^onDirectMenuTap)(double normX, double normY);
@property(nonatomic, copy, nullable) void (^onDirectMenuPan)(double deltaNormX,
                                                             double deltaNormY, BOOL ended);
@property(nonatomic, copy, nullable) void (^onPulseButtonsRequested)(RHFWiiButtonMask mask,
                                                                     uint32_t durationMs, int port);
@property(nonatomic, copy, nullable) void (^onSettingsButtonTapped)(void);

- (void)clearActiveTouches;

@end

NS_ASSUME_NONNULL_END
