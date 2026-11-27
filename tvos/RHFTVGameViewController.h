#import <GameController/GameController.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface RHFTVGameViewController : GCEventViewController

- (void)handleWillResignActive;
- (void)handleDidEnterBackground;
- (void)handleDidBecomeActive;
- (void)stopRuntimeSynchronously;

@end

NS_ASSUME_NONNULL_END
