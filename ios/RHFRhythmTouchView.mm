#import "RHFRhythmTouchView.h"

#import <QuartzCore/QuartzCore.h>
#if __has_include(<UIKit/UIGlassEffect.h>)
#import <UIKit/UIGlassEffect.h>
#endif

#include <algorithm>
#include <cmath>
#include <map>
#include <vector>

typedef NS_ENUM(NSInteger, RHFPadKind) {
  RHFPadKindNone = 0,
  RHFPadKindA,
  RHFPadKindABChord,
  RHFPadKindB,
  RHFPadKindBackB,
  RHFPadKindDPadUp,
  RHFPadKindDPadDown,
  RHFPadKindDPadLeft,
  RHFPadKindDPadRight,
  RHFPadKindPlus,
  RHFPadKindMinus,
  RHFPadKindOne,
  RHFPadKindTwo,
  RHFPadKindDPadToggle,
  RHFPadKindSettings,
};

typedef NS_ENUM(NSInteger, RHFGlowTone) {
  RHFGlowToneCoralA = 0,
  RHFGlowToneAmberAB = 1,
  RHFGlowToneCyanB = 2,
  RHFGlowToneWhitePointer = 3,
};

namespace
{
constexpr CGFloat kMenuTapMaxDragPt = 18.0;
constexpr CGFloat kMenuPanStartDragPt = 14.0;
constexpr uint32_t kMenuTapPulseMs = 36;
constexpr CGFloat kGlowDiameter = 140.0;
constexpr CGFloat kPointerRippleDiameter = 74.0;
constexpr CGFloat k2PTopABFraction = 0.38;

UIImage* CachedRadialGlowImage(RHFGlowTone tone, CGFloat diameter)
{
  static NSMutableDictionary<NSString*, UIImage*>* s_cache = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    s_cache = [NSMutableDictionary dictionary];
  });

  NSString* key = [NSString stringWithFormat:@"%ld_%.0f", (long)tone, diameter];
  UIImage* existing = s_cache[key];
  if (existing)
    return existing;

  UIColor* coreColor = nil;
  UIColor* midColor = nil;
  switch (tone)
  {
  case RHFGlowToneCoralA:
    coreColor = [UIColor colorWithRed:1.00 green:0.94 blue:0.92 alpha:0.62];
    midColor = [UIColor colorWithRed:0.98 green:0.42 blue:0.40 alpha:0.28];
    break;
  case RHFGlowToneAmberAB:
    coreColor = [UIColor colorWithRed:1.00 green:0.96 blue:0.86 alpha:0.64];
    midColor = [UIColor colorWithRed:0.99 green:0.70 blue:0.20 alpha:0.30];
    break;
  case RHFGlowToneCyanB:
    coreColor = [UIColor colorWithRed:0.90 green:0.97 blue:1.00 alpha:0.62];
    midColor = [UIColor colorWithRed:0.24 green:0.72 blue:0.98 alpha:0.28];
    break;
  case RHFGlowToneWhitePointer:
    coreColor = [UIColor colorWithWhite:1.0 alpha:0.48];
    midColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    break;
  }

  UIGraphicsImageRendererFormat* fmt = [UIGraphicsImageRendererFormat defaultFormat];
  fmt.opaque = NO;
  UIGraphicsImageRenderer* renderer =
      [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(diameter, diameter) format:fmt];
  UIImage* img = [renderer imageWithActions:^(UIGraphicsImageRendererContext* ctx) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    NSArray* colors = @[
      (__bridge id)coreColor.CGColor,
      (__bridge id)midColor.CGColor,
      (__bridge id)[midColor colorWithAlphaComponent:0.0].CGColor,
    ];
    CGFloat locations[3] = {0.0, 0.42, 1.0};
    CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, locations);
    CGPoint center = CGPointMake(diameter * 0.5, diameter * 0.5);
    CGContextDrawRadialGradient(ctx.CGContext, grad, center, 0.0, center, diameter * 0.5,
                                kCGGradientDrawsAfterEndLocation);
    CGGradientRelease(grad);
    CGColorSpaceRelease(cs);
  }];
  s_cache[key] = img;
  return img;
}
}  // namespace

// Pass-through container hosting iOS 26 UIGlassEffect views inside a single UIGlassContainerEffect.
@interface RHFGlassContainerView : UIVisualEffectView
@end

@implementation RHFGlassContainerView
- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event
{
  (void)point;
  (void)event;
  // Raw UIResponder hit-testing is handled directly by RHFRhythmTouchView with 0 gesture delay.
  return nil;
}
@end

@interface RHFTouchGlowView : UIView
@property(nonatomic, strong) UIImageView* glowImageView;
@property(nonatomic, strong, nullable) UILabel* captionLabel;
@property(nonatomic, assign) RHFGlowTone currentTone;
@property(nonatomic, assign) CGFloat currentDiameter;
@property(nonatomic, assign) uint64_t animationToken;
- (instancetype)initWithTone:(RHFGlowTone)tone
                     caption:(nullable NSString*)caption
                    diameter:(CGFloat)diameter;
- (void)configureWithTone:(RHFGlowTone)tone
                  caption:(nullable NSString*)caption
                 diameter:(CGFloat)diameter;
- (void)positionAtPoint:(CGPoint)pt inHostBounds:(CGRect)bounds safeInsets:(UIEdgeInsets)safe;
@end

@implementation RHFTouchGlowView

- (instancetype)initWithTone:(RHFGlowTone)tone
                     caption:(nullable NSString*)caption
                    diameter:(CGFloat)diameter
{
  self = [super initWithFrame:CGRectMake(0, 0, diameter, diameter)];
  if (self)
  {
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor clearColor];
    self.clipsToBounds = NO;
    _currentTone = tone;
    _currentDiameter = diameter;
    _animationToken = 0;

    UIImageView* iv = [[UIImageView alloc] initWithImage:CachedRadialGlowImage(tone, diameter)];
    iv.frame = self.bounds;
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.userInteractionEnabled = NO;
    [self addSubview:iv];
    _glowImageView = iv;

    [self configureCaption:caption diameter:diameter];
  }
  return self;
}

- (void)configureCaption:(nullable NSString*)caption diameter:(CGFloat)diameter
{
  if (caption.length > 0)
  {
    if (!_captionLabel)
    {
      UILabel* lbl = [[UILabel alloc] initWithFrame:CGRectMake(-30, -28, diameter + 60, 24)];
      lbl.textAlignment = NSTextAlignmentCenter;
      lbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.94];
      lbl.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightBold];
      // Single-pass CoreText glyph shadow avoids expensive CoreAnimation offscreen shadow blur.
      lbl.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.65];
      lbl.shadowOffset = CGSizeMake(0.0, 1.0);
      lbl.userInteractionEnabled = NO;
      [self addSubview:lbl];
      _captionLabel = lbl;
    }
    if (![_captionLabel.text isEqualToString:caption])
      _captionLabel.text = caption;
    _captionLabel.bounds = CGRectMake(0, 0, diameter + 60, 24);
    _captionLabel.hidden = NO;
  }
  else if (_captionLabel)
  {
    _captionLabel.hidden = YES;
  }
}

- (void)configureWithTone:(RHFGlowTone)tone
                  caption:(nullable NSString*)caption
                 diameter:(CGFloat)diameter
{
  if (_currentTone != tone || fabs(_currentDiameter - diameter) > 0.5)
  {
    _currentTone = tone;
    _currentDiameter = diameter;
    self.bounds = CGRectMake(0, 0, diameter, diameter);
    _glowImageView.frame = self.bounds;
    _glowImageView.image = CachedRadialGlowImage(tone, diameter);
  }
  [self configureCaption:caption diameter:diameter];
}

- (void)positionAtPoint:(CGPoint)pt inHostBounds:(CGRect)bounds safeInsets:(UIEdgeInsets)safe
{
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  self.center = pt;
  if (self.captionLabel && !self.captionLabel.hidden)
  {
    const CGFloat clampedX = MAX(safe.left + 28.0, MIN(pt.x, bounds.size.width - safe.right - 28.0));
    const CGFloat clampedY = MAX(safe.top + 22.0, pt.y - 58.0);
    self.captionLabel.center =
        CGPointMake(clampedX - self.frame.origin.x, clampedY - self.frame.origin.y);
  }
  [CATransaction commit];
}

@end

@interface RHFPadElement : NSObject
@property(nonatomic, assign) RHFPadKind kind;
@property(nonatomic, assign) CGRect frame;
@property(nonatomic, assign) CGFloat cornerRadius;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy, nullable) NSString* subtitle;
@property(nonatomic, strong) UIColor* accentColor;
@property(nonatomic, strong) UIView* containerView;
@property(nonatomic, strong, nullable) UIVisualEffectView* glassEffectView;
@property(nonatomic, strong, nullable) UIView* glassPressHighlightView;
@property(nonatomic, strong) UILabel* titleLabel;
@property(nonatomic, strong, nullable) UILabel* subtitleLabel;
@property(nonatomic, assign) BOOL highlighted;
@property(nonatomic, assign) BOOL isPrimaryRhythmPad;
@property(nonatomic, assign) BOOL usesGlassChrome;
@end

@implementation RHFPadElement
@end

struct ActiveZoneTouch
{
  int port = 0;
  RHFWiiButtonMask mask = RHFWiiButtonNone;
  __strong RHFTouchGlowView* glowView = nil;
};

struct FadingGlowEntry
{
  __strong RHFTouchGlowView* glowView = nil;
  CFTimeInterval startTime = 0.0;
  CGFloat startAlpha = 1.0;
  uint64_t token = 0;
};

// Weak target proxy so CADisplayLink never forms a retain cycle with RHFRhythmTouchView.
@interface RHFGlowFadeDisplayLinkProxy : NSObject
@property(nonatomic, weak) id target;
@property(nonatomic, assign) SEL selector;
- (void)onDisplayLink:(CADisplayLink*)link;
@end

@implementation RHFGlowFadeDisplayLinkProxy
- (void)onDisplayLink:(CADisplayLink*)link
{
  id target = self.target;
  if (!target)
  {
    [link invalidate];
    return;
  }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
  [target performSelector:self.selector withObject:link];
#pragma clang diagnostic pop
}
@end

@implementation RHFRhythmTouchView
{
  // Zone visual hints (below glass pills)
  UIView* _zoneBackdropView;
  UIView* _verticalDivider;
  UIView* _leftHorizontalDivider;
  UIView* _rightHorizontalDivider;
  UILabel* _leftMainWatermark;
  UILabel* _leftTopWatermark;
  UILabel* _rightMainWatermark;
  UILabel* _rightTopWatermark;
  UILabel* _leftPlayerBadge;
  UILabel* _rightPlayerBadge;
  UIView* _glowLayerView;

  // Classic pads & iOS 26 Liquid Glass container
  RHFGlassContainerView* _glassContainer;
  NSMutableArray<RHFPadElement*>* _pads;
  NSMutableArray<RHFTouchGlowView*>* _glowPool;
  std::vector<FadingGlowEntry> _fadingGlows;
  CADisplayLink* _glowFadeDisplayLink;

  // Active raw touches
  std::map<UITouch*, RHFPadKind> _activePadTouches;
  std::map<UITouch*, ActiveZoneTouch> _activeZoneTouches;

  // Native direct menu touch & pan gesture state (zero Wii IR pointer)
  __weak UITouch* _menuPrimaryTouch;
  CGPoint _menuTouchStartPt;
  CGPoint _menuLastPanPt;
  BOOL _menuIsPanning;
  BOOL _menuTwoFingerPending;
  RHFTouchGlowView* _menuPointerGlow;

  // Haptics
  UIImpactFeedbackGenerator* _hapticPrimary;
  UIImpactFeedbackGenerator* _hapticSecondary;

  RHFWiiButtonMask _lastMask1P;
  RHFWiiButtonMask _lastMask2P;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self)
  {
    self.backgroundColor = [UIColor clearColor];
    self.multipleTouchEnabled = YES;
    self.exclusiveTouch = NO;

    _layoutStyle = RHFControlLayoutStyleTouchable;
    _sceneDescriptor = RHFDefaultMenuSceneDescriptor();
    _videoCanvasFrame = frame;
    _connectedControllerCount = 0;
    _hapticsEnabled = YES;
    _showDPadInOverlay = NO;
    _overlayOpacity = 0.72;
    _lastMask1P = RHFWiiButtonNone;
    _lastMask2P = RHFWiiButtonNone;
    _menuIsPanning = NO;
    _menuTwoFingerPending = NO;
    _pads = [NSMutableArray array];
    _glowPool = [NSMutableArray arrayWithCapacity:6];

    _hapticPrimary = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    _hapticSecondary = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [_hapticPrimary prepare];
    [_hapticSecondary prepare];

    [self buildZoneBackdrop];
    [self buildGlassContainer];
    [self buildPadElements];
  }
  return self;
}

- (void)dealloc
{
  [_glowFadeDisplayLink invalidate];
  _glowFadeDisplayLink = nil;
}

- (void)willMoveToWindow:(nullable UIWindow*)newWindow
{
  [super willMoveToWindow:newWindow];
  if (!newWindow)
  {
    [_glowFadeDisplayLink invalidate];
    _glowFadeDisplayLink = nil;
    _fadingGlows.clear();
  }
}

- (void)ensureGlowFadeDisplayLink
{
  if (_glowFadeDisplayLink)
    return;
  RHFGlowFadeDisplayLinkProxy* proxy = [[RHFGlowFadeDisplayLinkProxy alloc] init];
  proxy.target = self;
  proxy.selector = @selector(stepGlowFades:);
  CADisplayLink* link = [CADisplayLink displayLinkWithTarget:proxy
                                                    selector:@selector(onDisplayLink:)];
  if (@available(iOS 15.0, *))
  {
    // Explicitly request >=60 Hz so ProMotion DisplayTimingsControl never drops the panel
    // to 48 Hz during touch-glow opacity fades (which would throttle CAMetalLayer nextDrawable
    // and slow down the entire emulated Wii 60 Hz clock to 80% speed).
    link.preferredFrameRateRange = CAFrameRateRangeMake(60.0f, 120.0f, 60.0f);
  }
  link.paused = YES;
  [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
  _glowFadeDisplayLink = link;
}

- (void)removeGlowFromFadeList:(RHFTouchGlowView*)glow
{
  if (_fadingGlows.empty() || !glow)
    return;
  _fadingGlows.erase(std::remove_if(_fadingGlows.begin(), _fadingGlows.end(),
                                    [glow](const FadingGlowEntry& entry) {
                                      return entry.glowView == glow;
                                    }),
                     _fadingGlows.end());
  if (_fadingGlows.empty() && _glowFadeDisplayLink)
    _glowFadeDisplayLink.paused = YES;
}

- (void)stepGlowFades:(CADisplayLink*)link
{
  (void)link;
  if (_fadingGlows.empty())
  {
    _glowFadeDisplayLink.paused = YES;
    return;
  }

  constexpr CFTimeInterval kFadeDuration = 0.14;
  const CFTimeInterval now = CACurrentMediaTime();
  std::vector<RHFTouchGlowView*> completed;

  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  for (auto it = _fadingGlows.begin(); it != _fadingGlows.end();)
  {
    RHFTouchGlowView* glow = it->glowView;
    if (!glow || glow.animationToken != it->token)
    {
      it = _fadingGlows.erase(it);
      continue;
    }
    const CFTimeInterval elapsed = now - it->startTime;
    if (elapsed >= kFadeDuration)
    {
      completed.push_back(glow);
      it = _fadingGlows.erase(it);
      continue;
    }
    const CGFloat t = static_cast<CGFloat>(std::clamp(elapsed / kFadeDuration, 0.0, 1.0));
    glow.alpha = it->startAlpha * (1.0 - t);
    ++it;
  }
  [CATransaction commit];

  for (RHFTouchGlowView* glow : completed)
    [self recycleGlowImmediately:glow];

  if (_fadingGlows.empty() && _glowFadeDisplayLink)
    _glowFadeDisplayLink.paused = YES;
}

- (UILabel*)makeWatermarkLabelWithFontSize:(CGFloat)fontSize weight:(UIFontWeight)weight
{
  UILabel* lbl = [[UILabel alloc] initWithFrame:CGRectZero];
  lbl.textAlignment = NSTextAlignmentCenter;
  lbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.22];
  lbl.font = [UIFont systemFontOfSize:fontSize weight:weight];
  lbl.userInteractionEnabled = NO;
  // Use single-pass CoreText glyph shadow instead of offscreen CALayer Gaussian blur.
  lbl.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.42];
  lbl.shadowOffset = CGSizeMake(0.0, 1.0);
  return lbl;
}

- (void)buildZoneBackdrop
{
  _zoneBackdropView = [[UIView alloc] initWithFrame:self.bounds];
  _zoneBackdropView.userInteractionEnabled = NO;
  _zoneBackdropView.backgroundColor = [UIColor clearColor];
  [self addSubview:_zoneBackdropView];

  _verticalDivider = [[UIView alloc] initWithFrame:CGRectZero];
  _verticalDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
  _verticalDivider.userInteractionEnabled = NO;
  [_zoneBackdropView addSubview:_verticalDivider];

  _leftHorizontalDivider = [[UIView alloc] initWithFrame:CGRectZero];
  _leftHorizontalDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
  _leftHorizontalDivider.userInteractionEnabled = NO;
  [_zoneBackdropView addSubview:_leftHorizontalDivider];

  _rightHorizontalDivider = [[UIView alloc] initWithFrame:CGRectZero];
  _rightHorizontalDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
  _rightHorizontalDivider.userInteractionEnabled = NO;
  [_zoneBackdropView addSubview:_rightHorizontalDivider];

  _leftMainWatermark = [self makeWatermarkLabelWithFontSize:34.0 weight:UIFontWeightBold];
  _leftTopWatermark = [self makeWatermarkLabelWithFontSize:24.0 weight:UIFontWeightBold];
  _rightMainWatermark = [self makeWatermarkLabelWithFontSize:34.0 weight:UIFontWeightBold];
  _rightTopWatermark = [self makeWatermarkLabelWithFontSize:24.0 weight:UIFontWeightBold];
  _leftPlayerBadge = [self makeWatermarkLabelWithFontSize:13.0 weight:UIFontWeightHeavy];
  _rightPlayerBadge = [self makeWatermarkLabelWithFontSize:13.0 weight:UIFontWeightHeavy];

  [_zoneBackdropView addSubview:_leftMainWatermark];
  [_zoneBackdropView addSubview:_leftTopWatermark];
  [_zoneBackdropView addSubview:_rightMainWatermark];
  [_zoneBackdropView addSubview:_rightTopWatermark];
  [_zoneBackdropView addSubview:_leftPlayerBadge];
  [_zoneBackdropView addSubview:_rightPlayerBadge];

  _glowLayerView = [[UIView alloc] initWithFrame:self.bounds];
  _glowLayerView.userInteractionEnabled = NO;
  _glowLayerView.backgroundColor = [UIColor clearColor];
  _glowLayerView.clipsToBounds = NO;
  [self addSubview:_glowLayerView];
}

- (void)buildGlassContainer
{
  UIVisualEffect* containerEffect = nil;
#if __has_include(<UIKit/UIGlassEffect.h>)
  if (@available(iOS 26.0, *))
  {
    UIGlassContainerEffect* glassContainer = [[UIGlassContainerEffect alloc] init];
    glassContainer.spacing = 10.0;
    containerEffect = glassContainer;
  }
#endif
  _glassContainer = [[RHFGlassContainerView alloc] initWithEffect:containerEffect];
  _glassContainer.frame = self.bounds;
  _glassContainer.userInteractionEnabled = NO;
  _glassContainer.backgroundColor = [UIColor clearColor];
  [self addSubview:_glassContainer];
}

- (RHFPadElement*)makePad:(RHFPadKind)kind
                    title:(NSString*)title
                 subtitle:(nullable NSString*)subtitle
                    color:(UIColor*)color
                  primary:(BOOL)primary
               glassStyle:(BOOL)glassStyle
{
  RHFPadElement* pad = [[RHFPadElement alloc] init];
  pad.kind = kind;
  pad.title = title;
  pad.subtitle = subtitle;
  pad.accentColor = color;
  pad.isPrimaryRhythmPad = primary;
  pad.usesGlassChrome = glassStyle;

  if (glassStyle)
  {
    UIVisualEffect* effect = nil;
    BOOL isNativeLiquidGlass = NO;
#if __has_include(<UIKit/UIGlassEffect.h>)
    if (@available(iOS 26.0, *))
    {
      UIGlassEffect* glass = [UIGlassEffect effectWithStyle:UIGlassEffectStyleClear];
      // Raw UIResponder handles pill presses directly via glassPressHighlightView; disabling
      // UIKit's interactive glass tracking avoids extra compositor work on every touch.
      glass.interactive = NO;
      effect = glass;
      isNativeLiquidGlass = YES;
    }
#endif
    if (!effect)
    {
      effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    }

    UIVisualEffectView* ev = [[UIVisualEffectView alloc] initWithEffect:effect];
    ev.userInteractionEnabled = NO;
    ev.clipsToBounds = YES;
    ev.layer.cornerCurve = kCACornerCurveContinuous;
    if (!isNativeLiquidGlass)
    {
      ev.layer.borderWidth = 1.0;
      ev.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    }

    UIView* pressMark = [[UIView alloc] initWithFrame:CGRectZero];
    pressMark.userInteractionEnabled = NO;
    pressMark.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
    pressMark.hidden = YES;
    [ev.contentView addSubview:pressMark];
    pad.glassPressHighlightView = pressMark;

    UILabel* lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = title;
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    lbl.adjustsFontSizeToFitWidth = YES;
    lbl.minimumScaleFactor = 0.65;
    lbl.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.40];
    lbl.shadowOffset = CGSizeMake(0.0, 0.5);
    [ev.contentView addSubview:lbl];
    pad.titleLabel = lbl;

    pad.glassEffectView = ev;
    pad.containerView = ev;
    [_glassContainer.contentView addSubview:ev];
  }
  else
  {
    UIView* v = [[UIView alloc] initWithFrame:CGRectZero];
    v.userInteractionEnabled = NO;
    v.layer.borderWidth = primary ? 2.0 : 1.25;
    v.layer.masksToBounds = YES;
    v.layer.cornerCurve = kCACornerCurveContinuous;

    UILabel* lbl = [[UILabel alloc] initWithFrame:CGRectZero];
    lbl.text = title;
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:(primary ? 26.0 : 14.0)
                                 weight:(primary ? UIFontWeightHeavy : UIFontWeightSemibold)];
    lbl.adjustsFontSizeToFitWidth = YES;
    lbl.minimumScaleFactor = 0.6;
    [v addSubview:lbl];
    pad.titleLabel = lbl;

    if (subtitle.length > 0)
    {
      UILabel* sub = [[UILabel alloc] initWithFrame:CGRectZero];
      sub.text = subtitle;
      sub.textAlignment = NSTextAlignmentCenter;
      sub.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.78];
      sub.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
      [v addSubview:sub];
      pad.subtitleLabel = sub;
    }

    pad.containerView = v;
    [self addSubview:v];
  }

  [_pads addObject:pad];
  return pad;
}

- (void)buildPadElements
{
  UIColor* redAccent = [UIColor colorWithRed:0.96 green:0.32 blue:0.34 alpha:1.0];
  UIColor* amberAccent = [UIColor colorWithRed:0.98 green:0.68 blue:0.18 alpha:1.0];
  UIColor* cyanAccent = [UIColor colorWithRed:0.22 green:0.68 blue:0.96 alpha:1.0];
  UIColor* neutral = [UIColor colorWithWhite:0.86 alpha:1.0];

  // Classic large rhythm pads (only visible in RHFControlLayoutStyleClassic)
  [self makePad:RHFPadKindA title:@"A" subtitle:@"轻拍 / 长按" color:redAccent primary:YES glassStyle:NO];
  [self makePad:RHFPadKindABChord title:@"A + B" subtitle:@"一键齐按" color:amberAccent primary:YES glassStyle:NO];

  // Auxiliary Liquid Glass controls (shared cleanly across Touchable & Classic layouts)
  [self makePad:RHFPadKindBackB title:@"↩ B" subtitle:nil color:cyanAccent primary:NO glassStyle:YES];
  [self makePad:RHFPadKindB title:@"B" subtitle:nil color:cyanAccent primary:NO glassStyle:YES];
  [self makePad:RHFPadKindMinus title:@"−" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindPlus title:@"+" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindOne title:@"1" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindTwo title:@"2" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindDPadToggle title:@"✢" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindSettings title:@"⚙" subtitle:nil color:neutral primary:NO glassStyle:YES];

  [self makePad:RHFPadKindDPadUp title:@"▲" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindDPadDown title:@"▼" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindDPadLeft title:@"◀" subtitle:nil color:neutral primary:NO glassStyle:YES];
  [self makePad:RHFPadKindDPadRight title:@"▶" subtitle:nil color:neutral primary:NO glassStyle:YES];

  // Keep Liquid Glass container above classic pads, and place touch glows above the glass
  // container so canvas taps never invalidate the Liquid Glass backdrop underneath.
  [self bringSubviewToFront:_glassContainer];
  [self bringSubviewToFront:_glowLayerView];
}

- (RHFPadElement*)padForKind:(RHFPadKind)kind
{
  for (RHFPadElement* p in _pads)
  {
    if (p.kind == kind)
      return p;
  }
  return nil;
}

#pragma mark - Properties

- (BOOL)physicalControllerConnected
{
  return _connectedControllerCount > 0;
}

- (void)setPhysicalControllerConnected:(BOOL)connected
{
  self.connectedControllerCount = connected ? MAX(1, _connectedControllerCount) : 0;
}

- (void)setConnectedControllerCount:(NSInteger)count
{
  const NSInteger clamped = MAX(0, count);
  if (_connectedControllerCount == clamped)
    return;
  _connectedControllerCount = clamped;
  if (clamped > 0)
  {
    [self cancelDirectMenuGesture];
    [self clearZoneTouches];
  }
  [self setNeedsLayout];
  if (self.bounds.size.width >= 10.0 && self.bounds.size.height >= 10.0)
    [self layoutIfNeeded];
}

- (void)setLayoutStyle:(RHFControlLayoutStyle)layoutStyle
{
  if (_layoutStyle == layoutStyle)
    return;
  _layoutStyle = layoutStyle;
  if (layoutStyle == RHFControlLayoutStyleClassic)
  {
    _showDPadInOverlay = YES;
    [self cancelDirectMenuGesture];
  }
  else
  {
    _showDPadInOverlay = NO;
  }
  [self clearActiveTouches];
  [self setNeedsLayout];
}

- (void)setSceneDescriptor:(RHFSceneTouchDescriptor)sceneDescriptor
{
  const BOOL modeChanged = (_sceneDescriptor.mode != sceneDescriptor.mode);
  const BOOL layoutChanged = (_sceneDescriptor.leftZoneKind != sceneDescriptor.leftZoneKind ||
                              _sceneDescriptor.twoPlayerUsesABChord !=
                                  sceneDescriptor.twoPlayerUsesABChord ||
                              _sceneDescriptor.isPauseOverlay != sceneDescriptor.isPauseOverlay);
  if (RHFSceneTouchDescriptorsEqual(_sceneDescriptor, sceneDescriptor))
    return;

  _sceneDescriptor = sceneDescriptor;
  if (modeChanged || layoutChanged)
  {
    // Drop latched rhythm-zone touches so a held finger does not hold a button from the prior scene.
    [self clearZoneTouches];
    if (sceneDescriptor.mode != RHFSceneTouchModeDirectMenu)
      [self cancelDirectMenuGesture];
  }

  [self setNeedsLayout];
}

- (void)setVideoCanvasFrame:(CGRect)videoCanvasFrame
{
  if (CGRectEqualToRect(_videoCanvasFrame, videoCanvasFrame))
    return;
  _videoCanvasFrame = videoCanvasFrame;
  [self setNeedsLayout];
}

- (void)setShowDPadInOverlay:(BOOL)showDPadInOverlay
{
  if (_showDPadInOverlay == showDPadInOverlay)
    return;
  _showDPadInOverlay = showDPadInOverlay;
  [self setNeedsLayout];
}

- (void)setOverlayOpacity:(CGFloat)overlayOpacity
{
  _overlayOpacity = MAX(0.20, MIN(1.0, overlayOpacity));
  [self refreshStyles];
}

- (BOOL)isPauseMenuTouchActive
{
  return _sceneDescriptor.isPauseOverlay;
}

- (BOOL)isDirectMenuActive
{
  if (_layoutStyle != RHFControlLayoutStyleTouchable)
    return NO;
  if (_connectedControllerCount >= 1)
    return NO;
  return _sceneDescriptor.mode == RHFSceneTouchModeDirectMenu;
}

#pragma mark - Layout

- (void)layoutSubviews
{
  [super layoutSubviews];

  const CGRect bounds = self.bounds;
  const UIEdgeInsets safe = self.safeAreaInsets;
  const CGRect safeRect = UIEdgeInsetsInsetRect(bounds, safe);
  if (safeRect.size.width < 10.0 || safeRect.size.height < 10.0)
    return;

  _zoneBackdropView.frame = bounds;
  _glowLayerView.frame = bounds;
  _glassContainer.frame = bounds;

  if (_layoutStyle == RHFControlLayoutStyleClassic)
    [self layoutClassicOverlayInSafeRect:safeRect];
  else
    [self layoutTouchableOverlayInBounds:bounds safeRect:safeRect];

  for (RHFPadElement* pad in _pads)
  {
    pad.containerView.frame = pad.frame;
    pad.containerView.layer.cornerRadius = pad.cornerRadius;
    if (pad.glassPressHighlightView)
    {
      pad.glassPressHighlightView.frame = pad.containerView.bounds;
      pad.glassPressHighlightView.layer.cornerRadius = pad.cornerRadius;
    }

    const CGSize sz = pad.frame.size;
    if (pad.subtitleLabel)
    {
      pad.titleLabel.frame = CGRectMake(6, sz.height * 0.22, sz.width - 12, sz.height * 0.40);
      pad.subtitleLabel.frame = CGRectMake(6, sz.height * 0.62, sz.width - 12, sz.height * 0.24);
    }
    else
    {
      pad.titleLabel.frame = CGRectMake(4, 2, sz.width - 8, sz.height - 4);
    }
  }

  [self refreshStyles];
}

- (void)layoutTouchableOverlayInBounds:(CGRect)bounds safeRect:(CGRect)safeRect
{
  const BOOL isLoading = _sceneDescriptor.isTransitionLoading;
  const BOOL isTitleAB = (_sceneDescriptor.mode == RHFSceneTouchModeTitleAB);
  const BOOL isTapAdvance = (_sceneDescriptor.mode == RHFSceneTouchModeTapAdvanceA);
  const BOOL isDirectMenu = (_sceneDescriptor.mode == RHFSceneTouchModeDirectMenu);
  const BOOL is2P = (_sceneDescriptor.mode == RHFSceneTouchModeGameplay2P);
  const BOOL is1P = (_sceneDescriptor.mode == RHFSceneTouchModeGameplay1P);
  const BOOL hide1PControls = (_connectedControllerCount >= 1);
  const BOOL hideAll2PControls = (_connectedControllerCount >= 2);
  const BOOL isSingleControllerPlusTouch2P = is2P && (_connectedControllerCount == 1);

  // Classic large corner pads stay hidden in Touchable mode.
  [self placePad:RHFPadKindA frame:CGRectZero radius:0 hidden:YES];
  [self placePad:RHFPadKindABChord frame:CGRectZero radius:0 hidden:YES];

  // iPad letterbox bar placement: when >= 40 pt vertical letterbox room sits above the 16:9 canvas,
  // place all auxiliary Liquid Glass pills in that top bar so 0 pixels of the picture are covered.
  const CGFloat pillH = 34.0;
  const CGFloat topLetterboxHeight = _videoCanvasFrame.origin.y - safeRect.origin.y;
  const BOOL useTopLetterboxBar =
      (_videoCanvasFrame.size.height > 10.0 && topLetterboxHeight >= 40.0);
  const CGFloat barY = useTopLetterboxBar
                           ? floor(safeRect.origin.y + (topLetterboxHeight - pillH) * 0.5)
                           : (safeRect.origin.y + 8.0);
  const CGFloat x0 = safeRect.origin.x + 12.0;
  const CGFloat maxX = CGRectGetMaxX(safeRect) - 12.0;
  const CGFloat maxY = CGRectGetMaxY(safeRect) - 12.0;
  const CGFloat gap = 8.0;

  // Settings gear pill is always reachable (top-right).
  const CGFloat gearSize = 36.0;
  [self placePad:RHFPadKindSettings
           frame:CGRectMake(maxX - gearSize, barY - 1.0, gearSize, gearSize)
          radius:gearSize * 0.5
          hidden:NO];

  const BOOL hideAux = isLoading || (is2P ? hideAll2PControls : hide1PControls);

  if (isDirectMenu)
  {
    const BOOL isPause = _sceneDescriptor.isPauseOverlay;
    const CGFloat pausePillW = 44.0;
    // Pause overlay (CPauseLayout) accepts '-' to quit and '+' / 'A' to continue (B is ignored):
    // keep '-' and '+' in the exact same top-left slots as during gameplay so '-' never vanishes.
    [self placePad:RHFPadKindBackB
             frame:CGRectMake(x0, barY, 64.0, pillH)
            radius:pillH * 0.5
            hidden:hideAux || isPause || !_sceneDescriptor.showsBackButton];
    [self placePad:RHFPadKindB frame:CGRectZero radius:0 hidden:YES];
    [self placePad:RHFPadKindMinus
             frame:CGRectMake(x0, barY, pausePillW, pillH)
            radius:pillH * 0.5
            hidden:hideAux || !isPause];
    [self placePad:RHFPadKindPlus
             frame:CGRectMake(x0 + pausePillW + gap, barY, pausePillW, pillH)
            radius:pillH * 0.5
            hidden:hideAux || !isPause];

    const CGFloat toggleW = 40.0;
    [self placePad:RHFPadKindDPadToggle
             frame:CGRectMake(maxX - gearSize - gap - toggleW, barY, toggleW, pillH)
            radius:pillH * 0.5
            hidden:hideAux];

    const BOOL showExtraMenuKeys = !hideAux && (_showDPadInOverlay || _sceneDescriptor.showsPageOrToyControls);
    [self placePad:RHFPadKindOne
             frame:CGRectMake(maxX - gearSize - gap - toggleW - gap - 36.0 - gap - 36.0, barY, 36.0, pillH)
            radius:pillH * 0.5
            hidden:!(!hideAux && _showDPadInOverlay)];
    [self placePad:RHFPadKindTwo
             frame:CGRectMake(maxX - gearSize - gap - toggleW - gap - 36.0, barY, 36.0, pillH)
            radius:pillH * 0.5
            hidden:!(!hideAux && _showDPadInOverlay)];

    [self placeCompactGlassDPadAtOriginX:x0
                                 bottomY:maxY
                                   hidden:!showExtraMenuKeys];
  }
  else if (isTitleAB || isTapAdvance)
  {
    // Clean presentation bar: only Settings (plus Back B where relevant, e.g. Mail Rhythm Toy).
    [self placePad:RHFPadKindBackB
             frame:CGRectMake(x0, barY, 64.0, pillH)
            radius:pillH * 0.5
            hidden:hideAux || !_sceneDescriptor.showsBackButton];
    [self placePad:RHFPadKindB frame:CGRectZero radius:0 hidden:YES];
    [self placePad:RHFPadKindMinus frame:CGRectZero radius:0 hidden:YES];
    [self placePad:RHFPadKindPlus frame:CGRectZero radius:0 hidden:YES];
    [self placePad:RHFPadKindOne frame:CGRectZero radius:0 hidden:YES];
    [self placePad:RHFPadKindTwo frame:CGRectZero radius:0 hidden:YES];
    [self placePad:RHFPadKindDPadToggle frame:CGRectZero radius:0 hidden:YES];
    [self placeCompactGlassDPadAtOriginX:x0 bottomY:maxY hidden:YES];
  }
  else
  {
    // Gameplay minimal bar: B, − (skip practice), + (pause); 1/2/D-Pad only when toy needs them or toggled.
    [self placePad:RHFPadKindBackB frame:CGRectZero radius:0 hidden:YES];

    const CGFloat pillW = 44.0;
    [self placePad:RHFPadKindMinus
             frame:CGRectMake(x0, barY, pillW, pillH)
            radius:pillH * 0.5
            hidden:hideAux];
    [self placePad:RHFPadKindPlus
             frame:CGRectMake(x0 + pillW + gap, barY, pillW, pillH)
            radius:pillH * 0.5
            hidden:hideAux];
    [self placePad:RHFPadKindB
             frame:CGRectMake(x0 + (pillW + gap) * 2, barY, pillW, pillH)
            radius:pillH * 0.5
            hidden:hideAux || is2P];

    const BOOL showToyPills = !hideAux && is1P && _sceneDescriptor.showsPageOrToyControls;
    [self placePad:RHFPadKindOne
             frame:CGRectMake(x0 + (pillW + gap) * 3, barY, 38.0, pillH)
            radius:pillH * 0.5
            hidden:!(showToyPills || (!hideAux && _showDPadInOverlay))];
    [self placePad:RHFPadKindTwo
             frame:CGRectMake(x0 + (pillW + gap) * 3 + 38.0 + gap, barY, 38.0, pillH)
            radius:pillH * 0.5
            hidden:!(showToyPills || (!hideAux && _showDPadInOverlay))];

    const CGFloat toggleW = 38.0;
    [self placePad:RHFPadKindDPadToggle
             frame:CGRectMake(maxX - gearSize - gap - toggleW, barY, toggleW, pillH)
            radius:pillH * 0.5
            hidden:!(showToyPills || (!hideAux && _showDPadInOverlay))];

    [self placeCompactGlassDPadAtOriginX:x0
                                 bottomY:maxY
                                   hidden:!(showToyPills && _showDPadInOverlay)];
  }

  // Adaptive split-screen zone dividers & subtle watermarks.
  _verticalDivider.hidden = YES;
  _leftHorizontalDivider.hidden = YES;
  _rightHorizontalDivider.hidden = YES;
  _leftMainWatermark.hidden = YES;
  _leftTopWatermark.hidden = YES;
  _rightMainWatermark.hidden = YES;
  _rightTopWatermark.hidden = YES;
  _leftPlayerBadge.hidden = YES;
  _rightPlayerBadge.hidden = YES;

  if (isLoading || isDirectMenu || isTapAdvance)
    return;

  const CGFloat w = bounds.size.width;
  const CGFloat h = bounds.size.height;
  const CGFloat halfW = w * 0.5;
  const CGFloat divTop = MAX(safeRect.origin.y + pillH + 20.0, h * 0.14);
  const CGFloat bottomInset = self.safeAreaInsets.bottom;
  const CGFloat divH = MAX(0.0, h - divTop - MAX(bottomInset + 18.0, h * 0.10));

  if (isTitleAB)
  {
    if (!hide1PControls)
    {
      _rightMainWatermark.hidden = NO;
      _rightMainWatermark.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
      _rightMainWatermark.text = @"轻触屏幕 · A + B";
      _rightMainWatermark.frame = CGRectMake(halfW - 120.0, maxY - 56.0, 240.0, 40.0);
    }
    return;
  }

  _rightMainWatermark.font = [UIFont systemFontOfSize:34.0 weight:UIFontWeightBold];

  if (is1P && !hide1PControls)
  {
    if (_sceneDescriptor.leftZoneKind == RHFLeftZoneA)
    {
      // Pure-A stage: whole screen is A (unobstructed; single subtle lower watermark).
      _rightMainWatermark.hidden = NO;
      _rightMainWatermark.text = @"A";
      _rightMainWatermark.frame = CGRectMake(halfW - 60.0, maxY - 56.0, 120.0, 40.0);
    }
    else
    {
      _verticalDivider.hidden = NO;
      _verticalDivider.frame = CGRectMake(floor(halfW) - 0.5, divTop, 1.0, divH);

      _leftMainWatermark.hidden = NO;
      _leftMainWatermark.text =
          (_sceneDescriptor.leftZoneKind == RHFLeftZoneB) ? @"B" : @"A + B";
      _leftMainWatermark.frame = CGRectMake(0.0, maxY - 64.0, halfW, 44.0);

      _rightMainWatermark.hidden = NO;
      _rightMainWatermark.text = @"A";
      _rightMainWatermark.frame = CGRectMake(halfW, maxY - 64.0, halfW, 44.0);
    }
  }
  else if (is2P && !hideAll2PControls)
  {
    _verticalDivider.hidden = NO;
    _verticalDivider.frame = CGRectMake(floor(halfW) - 0.5, divTop, 1.0, divH);

    const CGFloat splitY = floor(h * k2PTopABFraction);
    if (!isSingleControllerPlusTouch2P)
    {
      _leftPlayerBadge.hidden = NO;
      _leftPlayerBadge.text = @"1P";
      _leftPlayerBadge.textColor = [UIColor colorWithRed:1.0 green:0.58 blue:0.55 alpha:0.55];
      _leftPlayerBadge.frame = CGRectMake(x0, maxY - 26.0, 44.0, 20.0);

      _leftMainWatermark.hidden = NO;
      _leftMainWatermark.text = @"A";
      _leftMainWatermark.frame = CGRectMake(0.0, maxY - 64.0, halfW, 44.0);

      if (_sceneDescriptor.twoPlayerUsesABChord)
      {
        _leftHorizontalDivider.hidden = NO;
        _leftHorizontalDivider.frame = CGRectMake(x0 + 16.0, splitY, halfW - x0 - 32.0, 1.0);
        _leftTopWatermark.hidden = NO;
        _leftTopWatermark.text = @"A + B";
        _leftTopWatermark.frame = CGRectMake(0.0, splitY - 46.0, halfW, 36.0);
      }
    }

    _rightPlayerBadge.hidden = NO;
    _rightPlayerBadge.text = @"2P";
    _rightPlayerBadge.textColor = [UIColor colorWithRed:0.48 green:0.84 blue:1.0 alpha:0.55];
    _rightPlayerBadge.frame = CGRectMake(maxX - 44.0, maxY - 26.0, 44.0, 20.0);

    _rightMainWatermark.hidden = NO;
    _rightMainWatermark.text = @"A";
    _rightMainWatermark.frame = CGRectMake(halfW, maxY - 64.0, halfW, 44.0);

    if (_sceneDescriptor.twoPlayerUsesABChord)
    {
      _rightHorizontalDivider.hidden = NO;
      _rightHorizontalDivider.frame = CGRectMake(halfW + 16.0, splitY, maxX - halfW - 32.0, 1.0);
      _rightTopWatermark.hidden = NO;
      _rightTopWatermark.text = @"A + B";
      _rightTopWatermark.frame = CGRectMake(halfW, splitY - 46.0, halfW, 36.0);
    }
  }
}

- (void)placeCompactGlassDPadAtOriginX:(CGFloat)x0 bottomY:(CGFloat)maxY hidden:(BOOL)hidden
{
  const CGFloat dBtn = 40.0;
  const CGFloat step = 42.0;
  const CGFloat cx = x0 + step + dBtn * 0.5;
  const CGFloat cy = maxY - step - dBtn * 0.5;

  [self placePad:RHFPadKindDPadUp
           frame:CGRectMake(cx - dBtn * 0.5, cy - step - dBtn * 0.5, dBtn, dBtn)
          radius:14.0
          hidden:hidden];
  [self placePad:RHFPadKindDPadDown
           frame:CGRectMake(cx - dBtn * 0.5, cy + step - dBtn * 0.5, dBtn, dBtn)
          radius:14.0
          hidden:hidden];
  [self placePad:RHFPadKindDPadLeft
           frame:CGRectMake(cx - step - dBtn * 0.5, cy - dBtn * 0.5, dBtn, dBtn)
          radius:14.0
          hidden:hidden];
  [self placePad:RHFPadKindDPadRight
           frame:CGRectMake(cx + step - dBtn * 0.5, cy - dBtn * 0.5, dBtn, dBtn)
          radius:14.0
          hidden:hidden];
}

// Legacy classic corner overlay layout (selectable in Quick Settings).
- (void)layoutClassicOverlayInSafeRect:(CGRect)safeRect
{
  _verticalDivider.hidden = YES;
  _leftHorizontalDivider.hidden = YES;
  _rightHorizontalDivider.hidden = YES;
  _leftMainWatermark.hidden = YES;
  _leftTopWatermark.hidden = YES;
  _rightMainWatermark.hidden = YES;
  _rightTopWatermark.hidden = YES;
  _leftPlayerBadge.hidden = YES;
  _rightPlayerBadge.hidden = YES;

  const BOOL hideGameplayPads = (_connectedControllerCount >= 1);
  const CGFloat x0 = safeRect.origin.x + 10.0;
  const CGFloat y0 = safeRect.origin.y + 8.0;
  const CGFloat maxX = CGRectGetMaxX(safeRect) - 10.0;
  const CGFloat maxY = CGRectGetMaxY(safeRect) - 10.0;
  const CGFloat w = maxX - x0;
  const CGFloat h = maxY - y0;

  const CGFloat pillH = 32.0;
  const CGFloat pillW = 44.0;
  const CGFloat gap = 6.0;

  [self placePad:RHFPadKindBackB frame:CGRectZero radius:0 hidden:YES];
  [self placePad:RHFPadKindMinus frame:CGRectMake(x0, y0, pillW, pillH) radius:16.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindPlus frame:CGRectMake(x0 + (pillW + gap), y0, pillW, pillH) radius:16.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindOne frame:CGRectMake(x0 + (pillW + gap) * 2, y0, 36.0, pillH) radius:16.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindTwo frame:CGRectMake(x0 + (pillW + gap) * 2 + 42.0, y0, 36.0, pillH) radius:16.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindDPadToggle frame:CGRectMake(x0 + (pillW + gap) * 2 + 86.0, y0, 42.0, pillH) radius:16.0 hidden:hideGameplayPads];

  [self placePad:RHFPadKindSettings
           frame:CGRectMake(maxX - 36.0, y0, 36.0, 36.0)
          radius:18.0
          hidden:NO];

  const CGFloat aSize = MIN(156.0, MAX(112.0, MIN(w * 0.21, h * 0.44)));
  [self placePad:RHFPadKindA
           frame:CGRectMake(maxX - aSize, maxY - aSize, aSize, aSize)
          radius:aSize * 0.5
          hidden:hideGameplayPads];

  const CGFloat abW = MIN(148.0, MAX(108.0, w * 0.19));
  const CGFloat abH = MIN(118.0, MAX(86.0, h * 0.32));
  [self placePad:RHFPadKindABChord
           frame:CGRectMake(x0, maxY - abH, abW, abH)
          radius:26.0
          hidden:hideGameplayPads];

  const CGFloat bSize = MIN(66.0, MAX(52.0, abH * 0.62));
  [self placePad:RHFPadKindB
           frame:CGRectMake(x0 + abW + 10.0, maxY - bSize, bSize, bSize)
          radius:bSize * 0.5
          hidden:hideGameplayPads];

  const BOOL hideDPad = hideGameplayPads || !_showDPadInOverlay;
  const CGFloat dBtn = MIN(42.0, MAX(34.0, h * 0.11));
  const CGFloat dCenterX = x0 + dBtn * 1.55;
  const CGFloat dCenterY = y0 + pillH + 14.0 + dBtn * 1.35;

  [self placePad:RHFPadKindDPadUp
           frame:CGRectMake(dCenterX - dBtn * 0.5, dCenterY - dBtn * 1.25, dBtn, dBtn)
          radius:12.0
          hidden:hideDPad];
  [self placePad:RHFPadKindDPadDown
           frame:CGRectMake(dCenterX - dBtn * 0.5, dCenterY + dBtn * 0.25, dBtn, dBtn)
          radius:12.0
          hidden:hideDPad];
  [self placePad:RHFPadKindDPadLeft
           frame:CGRectMake(dCenterX - dBtn * 1.55, dCenterY - dBtn * 0.5, dBtn, dBtn)
          radius:12.0
          hidden:hideDPad];
  [self placePad:RHFPadKindDPadRight
           frame:CGRectMake(dCenterX + dBtn * 0.55, dCenterY - dBtn * 0.5, dBtn, dBtn)
          radius:12.0
          hidden:hideDPad];
}

- (void)placePad:(RHFPadKind)kind frame:(CGRect)frame radius:(CGFloat)radius hidden:(BOOL)hidden
{
  RHFPadElement* pad = [self padForKind:kind];
  if (!pad)
    return;
  pad.frame = frame;
  pad.cornerRadius = radius;
  pad.containerView.hidden = hidden;
}

- (void)applyPadHighlightStyle:(RHFPadElement*)pad
{
  if (!pad)
    return;
  if (pad.usesGlassChrome)
  {
    if (pad.glassPressHighlightView)
      pad.glassPressHighlightView.hidden = !pad.highlighted;
    return;
  }

  const CGFloat baseAlpha = _overlayOpacity;
  const CGFloat bgAlpha =
      pad.highlighted ? MIN(0.95, baseAlpha * 0.65) : (pad.isPrimaryRhythmPad ? baseAlpha * 0.26 : baseAlpha * 0.18);
  const CGFloat borderAlpha = pad.highlighted ? 1.0 : baseAlpha * 0.85;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  pad.containerView.backgroundColor = [pad.accentColor colorWithAlphaComponent:bgAlpha];
  pad.containerView.layer.borderColor = [pad.accentColor colorWithAlphaComponent:borderAlpha].CGColor;
  pad.titleLabel.alpha = pad.highlighted ? 1.0 : MAX(0.75, baseAlpha);
  pad.subtitleLabel.alpha = pad.highlighted ? 0.95 : MAX(0.55, baseAlpha * 0.85);
  [CATransaction commit];
}

- (void)refreshStyles
{
  const CGFloat baseAlpha = _overlayOpacity;
  const CGFloat wmAlpha = MAX(0.08, MIN(0.36, baseAlpha * 0.30));
  UIColor* wmColor = [UIColor colorWithWhite:1.0 alpha:wmAlpha];
  _leftMainWatermark.textColor = wmColor;
  _leftTopWatermark.textColor = wmColor;
  _rightMainWatermark.textColor = wmColor;
  _rightTopWatermark.textColor = wmColor;

  const CGFloat divAlpha = MAX(0.05, MIN(0.20, baseAlpha * 0.16));
  UIColor* divColor = [UIColor colorWithWhite:1.0 alpha:divAlpha];
  _verticalDivider.backgroundColor = divColor;
  _leftHorizontalDivider.backgroundColor = divColor;
  _rightHorizontalDivider.backgroundColor = divColor;

  for (RHFPadElement* pad in _pads)
  {
    if (pad.usesGlassChrome)
    {
      // Keep UIVisualEffectView alpha == 1.0 so iOS 26 Liquid Glass refraction remains crisp.
      if (pad.containerView.alpha != 1.0)
        pad.containerView.alpha = 1.0;
      if (pad.glassPressHighlightView)
        pad.glassPressHighlightView.hidden = !pad.highlighted;
      const CGFloat targetTitleAlpha =
          (_connectedControllerCount >= 1 && pad.kind == RHFPadKindSettings) ? 0.55 : 0.94;
      if (fabs(pad.titleLabel.alpha - targetTitleAlpha) > 0.005)
        pad.titleLabel.alpha = targetTitleAlpha;
      continue;
    }

    [self applyPadHighlightStyle:pad];
  }
}

#pragma mark - Hit Testing & Mask Computation

- (RHFPadKind)hitTestPadAtPoint:(CGPoint)pt
{
  // Check top glass controls first so they always take precedence over background zones.
  for (NSInteger i = (NSInteger)_pads.count - 1; i >= 0; --i)
  {
    RHFPadElement* pad = _pads[i];
    if (pad.containerView.hidden)
      continue;
    const CGFloat slop = pad.isPrimaryRhythmPad ? -6.0 : -7.0;
    if (CGRectContainsPoint(CGRectInset(pad.frame, slop, slop), pt))
      return pad.kind;
  }
  return RHFPadKindNone;
}

- (RHFWiiButtonMask)maskForPadKind:(RHFPadKind)kind
{
  switch (kind)
  {
  case RHFPadKindA:
    return RHFWiiButtonA;
  case RHFPadKindABChord:
    return RHFWiiButtonA | RHFWiiButtonB;
  case RHFPadKindB:
  case RHFPadKindBackB:
    return RHFWiiButtonB;
  case RHFPadKindDPadUp:
    return RHFWiiButtonDPadUp;
  case RHFPadKindDPadDown:
    return RHFWiiButtonDPadDown;
  case RHFPadKindDPadLeft:
    return RHFWiiButtonDPadLeft;
  case RHFPadKindDPadRight:
    return RHFWiiButtonDPadRight;
  case RHFPadKindPlus:
    return RHFWiiButtonPlus;
  case RHFPadKindMinus:
    return RHFWiiButtonMinus;
  case RHFPadKindOne:
    return RHFWiiButtonOne;
  case RHFPadKindTwo:
    return RHFWiiButtonTwo;
  default:
    return RHFWiiButtonNone;
  }
}

- (BOOL)isDPadKind:(RHFPadKind)kind
{
  return kind == RHFPadKindDPadUp || kind == RHFPadKindDPadDown ||
         kind == RHFPadKindDPadLeft || kind == RHFPadKindDPadRight;
}

- (BOOL)resolveTouchableZoneAtPoint:(CGPoint)pt
                            outPort:(int*)outPort
                            outMask:(RHFWiiButtonMask*)outMask
                            outTone:(RHFGlowTone*)outTone
                         outCaption:(NSString* __autoreleasing*)outCaption
{
  if (_layoutStyle != RHFControlLayoutStyleTouchable)
    return NO;

  const CGFloat halfW = self.bounds.size.width * 0.5;
  const CGFloat h = self.bounds.size.height;
  const BOOL isLeft = (pt.x < halfW);

  if (_sceneDescriptor.mode == RHFSceneTouchModeTitleAB)
  {
    if (_connectedControllerCount >= 1)
      return NO;
    *outPort = 0;
    *outMask = RHFWiiButtonA | RHFWiiButtonB;
    *outTone = RHFGlowToneAmberAB;
    *outCaption = @"A + B";
    return YES;
  }

  if (_sceneDescriptor.mode == RHFSceneTouchModeTapAdvanceA)
  {
    if (_connectedControllerCount >= 1)
      return NO;
    *outPort = 0;
    *outMask = RHFWiiButtonA;
    *outTone = RHFGlowToneCoralA;
    *outCaption = @"A";
    return YES;
  }

  if (_sceneDescriptor.mode == RHFSceneTouchModeGameplay2P)
  {
    if (_connectedControllerCount >= 2)
      return NO;
    if (_connectedControllerCount == 1 && isLeft)
      return NO;  // Controller 1 owns 1P; right half touch drives 2P.

    const int port = isLeft ? 0 : 1;
    const BOOL isUpperAB =
        _sceneDescriptor.twoPlayerUsesABChord && (pt.y < h * k2PTopABFraction);
    *outPort = port;
    *outMask = isUpperAB ? (RHFWiiButtonA | RHFWiiButtonB) : RHFWiiButtonA;
    *outTone = isUpperAB ? RHFGlowToneAmberAB : (port == 0 ? RHFGlowToneCoralA : RHFGlowToneCyanB);
    *outCaption = isUpperAB ? (port == 0 ? @"1P · A+B" : @"2P · A+B")
                            : (port == 0 ? @"1P · A" : @"2P · A");
    return YES;
  }

  if (_sceneDescriptor.mode == RHFSceneTouchModeGameplay1P)
  {
    if (_connectedControllerCount >= 1)
      return NO;

    *outPort = 0;
    if (_sceneDescriptor.leftZoneKind == RHFLeftZoneA || !isLeft)
    {
      *outMask = RHFWiiButtonA;
      *outTone = RHFGlowToneCoralA;
      *outCaption = @"A";
      return YES;
    }
    if (_sceneDescriptor.leftZoneKind == RHFLeftZoneB)
    {
      *outMask = RHFWiiButtonB;
      *outTone = RHFGlowToneCyanB;
      *outCaption = @"B";
      return YES;
    }
    *outMask = RHFWiiButtonA | RHFWiiButtonB;
    *outTone = RHFGlowToneAmberAB;
    *outCaption = @"A + B";
    return YES;
  }

  return NO;
}

- (RHFTouchGlowView*)acquireGlowWithTone:(RHFGlowTone)tone
                                 caption:(nullable NSString*)caption
                                diameter:(CGFloat)diameter
{
  RHFTouchGlowView* glow = nil;
  if (_glowPool.count > 0)
  {
    glow = _glowPool.lastObject;
    [_glowPool removeLastObject];
    glow.animationToken += 1;
    [glow.layer removeAllAnimations];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    glow.alpha = 1.0;
    glow.hidden = NO;
    [glow configureWithTone:tone caption:caption diameter:diameter];
    [CATransaction commit];
    return glow;
  }

  glow = [[RHFTouchGlowView alloc] initWithTone:tone caption:caption diameter:diameter];
  [_glowLayerView addSubview:glow];
  return glow;
}

- (void)recycleGlowImmediately:(nullable RHFTouchGlowView*)glow
{
  if (!glow)
    return;
  [self removeGlowFromFadeList:glow];
  glow.animationToken += 1;
  [glow.layer removeAllAnimations];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  glow.hidden = YES;
  glow.alpha = 1.0;
  [CATransaction commit];
  if (_glowPool.count < 8 && ![_glowPool containsObject:glow])
    [_glowPool addObject:glow];
  else if (![_glowPool containsObject:glow])
    [glow removeFromSuperview];
}

- (void)fadeOutAndRemoveGlow:(nullable RHFTouchGlowView*)glow
{
  if (!glow)
    return;
  [self removeGlowFromFadeList:glow];
  const uint64_t token = ++glow.animationToken;
  [glow.layer removeAllAnimations];
  // Drive opacity fade on a 60-120 Hz CADisplayLink with CATransaction actions disabled instead of
  // [UIView animateWithDuration:], because UIKit/CoreAnimation classifies opacity animations as
  // 48 Hz on ProMotion panels and stalls CAMetalLayer nextDrawable to 48 Hz (80% Wii game speed).
  [self ensureGlowFadeDisplayLink];
  _fadingGlows.push_back(FadingGlowEntry{glow, CACurrentMediaTime(), glow.alpha, token});
  _glowFadeDisplayLink.paused = NO;
}

- (void)clearZoneTouches
{
  for (auto& [touch, active] : _activeZoneTouches)
  {
    (void)touch;
    [self recycleGlowImmediately:active.glowView];
  }
  _activeZoneTouches.clear();
  [self recomputeMasksAndNotify];
}

- (void)cancelDirectMenuGesture
{
  const BOOL wasPanning = _menuIsPanning;
  _menuPrimaryTouch = nil;
  _menuIsPanning = NO;
  _menuTwoFingerPending = NO;
  if (_menuPointerGlow)
  {
    [self recycleGlowImmediately:_menuPointerGlow];
    _menuPointerGlow = nil;
  }
  if (wasPanning && self.onDirectMenuPan)
    self.onDirectMenuPan(0.0, 0.0, YES);
}

- (BOOL)normalizedPointerForPoint:(CGPoint)pt outX:(double*)outX outY:(double*)outY
{
  const CGRect canvas =
      (_videoCanvasFrame.size.width > 10.0 && _videoCanvasFrame.size.height > 10.0)
          ? _videoCanvasFrame
          : self.bounds;
  if (canvas.size.width <= 1.0 || canvas.size.height <= 1.0)
    return NO;

  // Allow small edge slop around the 16:9 canvas so corner menu buttons are effortless to tap.
  const CGRect generous = CGRectInset(canvas, -24.0, -24.0);
  if (!CGRectContainsPoint(generous, pt))
    return NO;

  const double nx = (pt.x - CGRectGetMidX(canvas)) / (canvas.size.width * 0.5);
  const double ny = (pt.y - CGRectGetMidY(canvas)) / (canvas.size.height * 0.5);
  *outX = std::max(-1.0, std::min(1.0, nx));
  *outY = std::max(-1.0, std::min(1.0, ny));
  return YES;
}

- (void)recomputeMasksAndNotify
{
  RHFWiiButtonMask mask1P = RHFWiiButtonNone;
  RHFWiiButtonMask mask2P = RHFWiiButtonNone;

  uint32_t highlightedKindBits = 0u;
  for (const auto& [touch, kind] : _activePadTouches)
  {
    (void)touch;
    mask1P |= [self maskForPadKind:kind];
    if (kind > RHFPadKindNone && kind < 32)
      highlightedKindBits |= (1u << static_cast<uint32_t>(kind));
  }

  for (RHFPadElement* pad in _pads)
  {
    const BOOL wantHighlight =
        (pad.kind > RHFPadKindNone && pad.kind < 32) &&
        ((highlightedKindBits & (1u << static_cast<uint32_t>(pad.kind))) != 0u);
    if (pad.highlighted != wantHighlight)
    {
      pad.highlighted = wantHighlight;
      [self applyPadHighlightStyle:pad];
    }
  }

  for (const auto& [touch, active] : _activeZoneTouches)
  {
    (void)touch;
    if (active.port == 1)
      mask2P |= active.mask;
    else
      mask1P |= active.mask;
  }

  if (mask1P != _lastMask1P)
  {
    _lastMask1P = mask1P;
    if (self.onTouchMaskChanged)
      self.onTouchMaskChanged(mask1P);
  }
  if (mask2P != _lastMask2P)
  {
    _lastMask2P = mask2P;
    if (self.onSecondaryTouchMaskChanged)
      self.onSecondaryTouchMaskChanged(mask2P);
  }
}

- (void)clearActiveTouches
{
  _activePadTouches.clear();
  for (auto& [touch, active] : _activeZoneTouches)
  {
    (void)touch;
    [self recycleGlowImmediately:active.glowView];
  }
  _activeZoneTouches.clear();
  [self cancelDirectMenuGesture];
  [self recomputeMasksAndNotify];
}

- (void)triggerHapticPrimary:(BOOL)primary
{
  if (!_hapticsEnabled)
    return;
  if (primary)
  {
    [_hapticPrimary impactOccurred];
    [_hapticPrimary prepare];
  }
  else
  {
    [_hapticSecondary impactOccurred];
    [_hapticSecondary prepare];
  }
}

#pragma mark - Raw UIResponder Touch Callbacks (Zero Gesture Delay)

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  const BOOL directMenu = [self isDirectMenuActive];
  NSUInteger activeCanvasMenuTouches = 0;
  if (directMenu && event)
  {
    for (UITouch* t in [event touchesForView:self])
    {
      if (t.phase == UITouchPhaseBegan || t.phase == UITouchPhaseMoved ||
          t.phase == UITouchPhaseStationary)
      {
        if ([self hitTestPadAtPoint:[t locationInView:self]] == RHFPadKindNone)
          ++activeCanvasMenuTouches;
      }
    }
  }

  for (UITouch* touch in touches)
  {
    const CGPoint pt = [touch locationInView:self];
    const RHFPadKind kind = [self hitTestPadAtPoint:pt];
    if (kind == RHFPadKindSettings)
    {
      [self triggerHapticPrimary:NO];
      if (self.onSettingsButtonTapped)
        self.onSettingsButtonTapped();
      continue;
    }
    if (kind == RHFPadKindDPadToggle)
    {
      [self triggerHapticPrimary:NO];
      self.showDPadInOverlay = !self.showDPadInOverlay;
      continue;
    }
    if (kind != RHFPadKindNone)
    {
      _activePadTouches[touch] = kind;
      if ([self isDPadKind:kind])
        [self cancelDirectMenuGesture];

      [self triggerHapticPrimary:(kind == RHFPadKindA || kind == RHFPadKindABChord)];
      continue;
    }

    // Outside auxiliary pills: route to Zero-IR Direct Menu tap/pan or Adaptive Split Rhythm Zone.
    if (directMenu)
    {
      if (activeCanvasMenuTouches >= 2)
      {
        const BOOL wasPanning = _menuIsPanning;
        _menuTwoFingerPending = YES;
        _menuPrimaryTouch = nil;
        _menuIsPanning = NO;
        [self fadeOutAndRemoveGlow:_menuPointerGlow];
        _menuPointerGlow = nil;
        if (wasPanning && self.onDirectMenuPan)
          self.onDirectMenuPan(0.0, 0.0, YES);
        continue;
      }
      double nx = 0.0, ny = 0.0;
      if (!_menuPrimaryTouch && [self normalizedPointerForPoint:pt outX:&nx outY:&ny])
      {
        _menuPrimaryTouch = touch;
        _menuTouchStartPt = pt;
        _menuLastPanPt = pt;
        _menuIsPanning = NO;

        if (_menuPointerGlow)
          [self recycleGlowImmediately:_menuPointerGlow];
        _menuPointerGlow = [self acquireGlowWithTone:RHFGlowToneWhitePointer
                                             caption:nil
                                            diameter:kPointerRippleDiameter];
        [_menuPointerGlow positionAtPoint:pt
                             inHostBounds:self.bounds
                               safeInsets:self.safeAreaInsets];
        [self triggerHapticPrimary:NO];
      }
      continue;
    }

    int port = 0;
    RHFWiiButtonMask zoneMask = RHFWiiButtonNone;
    RHFGlowTone tone = RHFGlowToneCoralA;
    NSString* caption = nil;
    if ([self resolveTouchableZoneAtPoint:pt
                                  outPort:&port
                                  outMask:&zoneMask
                                  outTone:&tone
                               outCaption:&caption])
    {
      RHFTouchGlowView* glow = [self acquireGlowWithTone:tone
                                                 caption:caption
                                                diameter:kGlowDiameter];
      [glow positionAtPoint:pt inHostBounds:self.bounds safeInsets:self.safeAreaInsets];
      _activeZoneTouches[touch] = ActiveZoneTouch{port, zoneMask, glow};
      [self triggerHapticPrimary:YES];
    }
  }

  [self recomputeMasksAndNotify];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  (void)event;
  BOOL padChanged = NO;
  for (UITouch* touch in touches)
  {
    auto padIt = _activePadTouches.find(touch);
    if (padIt != _activePadTouches.end())
    {
      const RHFPadKind current = padIt->second;
      if ([self isDPadKind:current])
      {
        const RHFPadKind hit = [self hitTestPadAtPoint:[touch locationInView:self]];
        if ([self isDPadKind:hit] && hit != current)
        {
          padIt->second = hit;
          padChanged = YES;
        }
      }
      continue;
    }

    // Rhythm zone fingers stay latched to the button they pressed; only the visual glow follows.
    auto zoneIt = _activeZoneTouches.find(touch);
    if (zoneIt != _activeZoneTouches.end())
    {
      if (zoneIt->second.glowView)
      {
        [zoneIt->second.glowView positionAtPoint:[touch locationInView:self]
                                    inHostBounds:self.bounds
                                      safeInsets:self.safeAreaInsets];
      }
      continue;
    }

    if (touch == _menuPrimaryTouch && !_menuTwoFingerPending)
    {
      const CGPoint pt = [touch locationInView:self];
      if (_menuPointerGlow)
      {
        [_menuPointerGlow positionAtPoint:pt
                             inHostBounds:self.bounds
                               safeInsets:self.safeAreaInsets];
      }
      const CGFloat moved = hypot(pt.x - _menuTouchStartPt.x, pt.y - _menuTouchStartPt.y);
      if (!_menuIsPanning && moved > kMenuPanStartDragPt)
      {
        _menuIsPanning = YES;
        _menuLastPanPt = _menuTouchStartPt;
      }
      if (_menuIsPanning)
      {
        const CGRect canvas =
            (_videoCanvasFrame.size.width > 10.0 && _videoCanvasFrame.size.height > 10.0)
                ? _videoCanvasFrame
                : self.bounds;
        if (canvas.size.width > 1.0 && canvas.size.height > 1.0)
        {
          const double dx = (pt.x - _menuLastPanPt.x) / (canvas.size.width * 0.5);
          const double dy = (pt.y - _menuLastPanPt.y) / (canvas.size.height * 0.5);
          _menuLastPanPt = pt;
          if (self.onDirectMenuPan)
            self.onDirectMenuPan(dx, dy, NO);
        }
      }
    }
  }

  if (padChanged)
    [self recomputeMasksAndNotify];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  for (UITouch* touch in touches)
  {
    _activePadTouches.erase(touch);

    auto zoneIt = _activeZoneTouches.find(touch);
    if (zoneIt != _activeZoneTouches.end())
    {
      [self fadeOutAndRemoveGlow:zoneIt->second.glowView];
      _activeZoneTouches.erase(zoneIt);
    }

    if (touch == _menuPrimaryTouch)
    {
      const CGPoint endPt = [touch locationInView:self];
      const CGFloat moved = hypot(endPt.x - _menuTouchStartPt.x, endPt.y - _menuTouchStartPt.y);
      const BOOL wasPanning = _menuIsPanning;
      _menuPrimaryTouch = nil;
      _menuIsPanning = NO;
      [self fadeOutAndRemoveGlow:_menuPointerGlow];
      _menuPointerGlow = nil;

      if (wasPanning)
      {
        if (self.onDirectMenuPan)
          self.onDirectMenuPan(0.0, 0.0, YES);
      }
      else if (!_menuTwoFingerPending && moved <= kMenuTapMaxDragPt && [self isDirectMenuActive])
      {
        double nx = 0.0, ny = 0.0;
        if ([self normalizedPointerForPoint:endPt outX:&nx outY:&ny] && self.onDirectMenuTap)
          self.onDirectMenuTap(nx, ny);
      }
    }
  }

  if (_menuTwoFingerPending)
  {
    BOOL anyRemaining = NO;
    if (event)
    {
      for (UITouch* t in [event touchesForView:self])
      {
        if (t.phase == UITouchPhaseBegan || t.phase == UITouchPhaseMoved ||
            t.phase == UITouchPhaseStationary)
        {
          anyRemaining = YES;
          break;
        }
      }
    }
    if (!anyRemaining)
    {
      _menuTwoFingerPending = NO;
      [self fadeOutAndRemoveGlow:_menuPointerGlow];
      _menuPointerGlow = nil;
      if ([self isDirectMenuActive])
      {
        [self triggerHapticPrimary:NO];
        const RHFWiiButtonMask cancelMask =
            _sceneDescriptor.isPauseOverlay ? RHFWiiButtonMinus : RHFWiiButtonB;
        if (self.onPulseButtonsRequested)
          self.onPulseButtonsRequested(cancelMask, kMenuTapPulseMs, 0);
      }
    }
  }

  [self recomputeMasksAndNotify];
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  (void)event;
  for (UITouch* touch in touches)
  {
    _activePadTouches.erase(touch);
    auto zoneIt = _activeZoneTouches.find(touch);
    if (zoneIt != _activeZoneTouches.end())
    {
      [self fadeOutAndRemoveGlow:zoneIt->second.glowView];
      _activeZoneTouches.erase(zoneIt);
    }
    if (touch == _menuPrimaryTouch)
    {
      const BOOL wasPanning = _menuIsPanning;
      _menuPrimaryTouch = nil;
      _menuIsPanning = NO;
      [self fadeOutAndRemoveGlow:_menuPointerGlow];
      _menuPointerGlow = nil;
      if (wasPanning && self.onDirectMenuPan)
        self.onDirectMenuPan(0.0, 0.0, YES);
    }
  }
  _menuTwoFingerPending = NO;
  [self recomputeMasksAndNotify];
}

@end
