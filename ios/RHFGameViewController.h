#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class RHFGameViewController;

@protocol RHFGameViewControllerDelegate <NSObject>
- (void)gameViewControllerDidRequestReimport:(RHFGameViewController*)controller;
@end

@interface RHFGameViewController : UIViewController

@property(nonatomic, weak, nullable) id<RHFGameViewControllerDelegate> delegate;

- (void)handleWillResignActive;
- (void)handleDidEnterBackground;
- (void)handleDidBecomeActive;
- (void)stopRuntimeSynchronously;

@end

NS_ASSUME_NONNULL_END
