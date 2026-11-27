#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class RHFOnboardingViewController;

@protocol RHFOnboardingDelegate <NSObject>
- (void)onboardingDidCompleteImport:(RHFOnboardingViewController*)controller;
@end

@interface RHFOnboardingViewController : UIViewController
@property(nonatomic, weak, nullable) id<RHFOnboardingDelegate> delegate;
@end

NS_ASSUME_NONNULL_END
