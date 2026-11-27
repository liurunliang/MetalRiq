#import "RHFMetalView.h"

#import <Metal/Metal.h>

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
    layer.contentsScale = UIScreen.mainScreen.nativeScale;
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
  CGFloat scale = self.window.screen.nativeScale;
  if (scale <= 0.0)
    scale = UIScreen.mainScreen.nativeScale;
  if (scale <= 0.0)
    scale = 2.0;

  CAMetalLayer* layer = self.metalLayer;
  if (layer.contentsScale != scale)
    layer.contentsScale = scale;

  const CGSize boundsSize = self.bounds.size;
  if (boundsSize.width < 1.0 || boundsSize.height < 1.0)
    return;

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
