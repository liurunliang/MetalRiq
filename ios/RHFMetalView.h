#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface RHFMetalView : UIView

@property(nonatomic, readonly) CAMetalLayer* metalLayer;
@property(nonatomic, copy, nullable) void (^onDrawableLayoutChanged)(CGSize pixelSize, CGFloat scale);

@end

NS_ASSUME_NONNULL_END
