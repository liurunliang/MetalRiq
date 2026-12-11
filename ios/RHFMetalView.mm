#import "RHFMetalView.h"

#import <Metal/Metal.h>
#import <TargetConditionals.h>

@interface RHFMetalView ()
@property(nonatomic, assign) CGSize lastNotifiedPixelSize;
@property(nonatomic, assign) CGFloat lastNotifiedScale;
@end

@implementation RHFMetalView

+ (Class)layerClass
{
  return [CAMetalLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self)
  {
    self.backgroundColor = [UIColor blackColor];
    self.opaque = YES;
    self.userInteractionEnabled = NO;
    CAMetalLayer* layer = self.metalLayer;
    layer.device = MTLCreateSystemDefaultDevice();
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    layer.framebufferOnly = YES;
    layer.opaque = YES;
#if TARGET_OS_TV
    layer.contentsScale = 1.0;
#else
    layer.contentsScale = UIScreen.mainScreen.nativeScale;
#endif
  }
  return self;
}

- (CAMetalLayer*)metalLayer
{
  return (CAMetalLayer*)self.layer;
}

- (void)didMoveToWindow
{
  [super didMoveToWindow];
  [self updateDrawableMetrics];
}

- (void)layoutSubviews
{
  [super layoutSubviews];
  [self updateDrawableMetrics];
}

- (void)updateDrawableMetrics
{
  const CGSize boundsSize = self.bounds.size;
  if (boundsSize.width < 1.0 || boundsSize.height < 1.0)
    return;

#if TARGET_OS_TV
  // Cap tvOS drawable to 1080p (1920x1080); Wii EFB is 640x528 and tvOS hardware
  // upscales 1080p -> 4K at near-zero GPU power, avoiding 4x fillrate heat.
  CGFloat scale = 1.0;
#else
  CGFloat scale = self.window.screen.nativeScale;
  if (scale <= 0.0)
    scale = UIScreen.mainScreen.nativeScale;
  if (scale <= 0.0)
    scale = 2.0;
  // Cap iOS CAMetalLayer width to 1920px (1080p, 3x Wii 640px XFB width) so wide 3x displays
  // (e.g. unfolded foldable / Pro Max / iPad Pro) do not allocate 4.5M-pixel drawables that
  // contend with ProMotion 120Hz WindowServer compositing on touch.
  constexpr CGFloat kMaxDrawableWidthPx = 1920.0;
  if (boundsSize.width * scale > kMaxDrawableWidthPx)
    scale = kMaxDrawableWidthPx / boundsSize.width;
#endif

  CAMetalLayer* layer = self.metalLayer;
  if (layer.contentsScale != scale)
    layer.contentsScale = scale;

  const CGSize pixelSize =
      CGSizeMake(floor(boundsSize.width * scale), floor(boundsSize.height * scale));
  if (CGSizeEqualToSize(pixelSize, self.lastNotifiedPixelSize) && scale == self.lastNotifiedScale)
    return;

  layer.drawableSize = pixelSize;
  self.lastNotifiedPixelSize = pixelSize;
  self.lastNotifiedScale = scale;

  if (self.onDrawableLayoutChanged)
    self.onDrawableLayoutChanged(pixelSize, scale);
}

@end
