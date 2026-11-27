#import <UIKit/UIKit.h>

#import "RHFRhythmInputMixer.h"

NS_ASSUME_NONNULL_BEGIN

@interface RHFRhythmTouchView : UIView

@property(nonatomic, assign) BOOL hapticsEnabled;
@property(nonatomic, assign) BOOL showDPadInOverlay;
@property(nonatomic, assign) BOOL physicalControllerConnected;
@property(nonatomic, assign) CGFloat overlayOpacity;

@property(nonatomic, copy, nullable) void (^onTouchMaskChanged)(RHFWiiButtonMask mask);
@property(nonatomic, copy, nullable) void (^onSettingsButtonTapped)(void);

- (void)clearActiveTouches;

@end

NS_ASSUME_NONNULL_END
