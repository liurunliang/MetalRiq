#import "RHFRhythmTouchView.h"

#include <map>
#include <vector>

typedef NS_ENUM(NSInteger, RHFPadKind) {
  RHFPadKindNone = 0,
  RHFPadKindA,
  RHFPadKindABChord,
  RHFPadKindB,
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

@interface RHFPadElement : NSObject
@property(nonatomic, assign) RHFPadKind kind;
@property(nonatomic, assign) CGRect frame;
@property(nonatomic, assign) CGFloat cornerRadius;
@property(nonatomic, copy) NSString* title;
@property(nonatomic, copy, nullable) NSString* subtitle;
@property(nonatomic, strong) UIColor* accentColor;
@property(nonatomic, strong) UIView* containerView;
@property(nonatomic, strong) UILabel* titleLabel;
@property(nonatomic, strong, nullable) UILabel* subtitleLabel;
@property(nonatomic, assign) BOOL highlighted;
@property(nonatomic, assign) BOOL isPrimaryRhythmPad;
@end

@implementation RHFPadElement
@end

@implementation RHFRhythmTouchView
{
  NSMutableArray<RHFPadElement*>* _pads;
  std::map<UITouch*, RHFPadKind> _activeTouches;
  UIImpactFeedbackGenerator* _hapticPrimary;
  UIImpactFeedbackGenerator* _hapticSecondary;
  RHFWiiButtonMask _lastMask;
}

- (instancetype)initWithFrame:(CGRect)frame
{
  self = [super initWithFrame:frame];
  if (self)
  {
    self.backgroundColor = [UIColor clearColor];
    self.multipleTouchEnabled = YES;
    self.exclusiveTouch = NO;

    _hapticsEnabled = YES;
    _showDPadInOverlay = YES;
    _physicalControllerConnected = NO;
    _overlayOpacity = 0.72;
    _lastMask = RHFWiiButtonNone;
    _pads = [NSMutableArray array];

    _hapticPrimary = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    _hapticSecondary = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [_hapticPrimary prepare];
    [_hapticSecondary prepare];

    [self buildPadElements];
  }
  return self;
}

- (RHFPadElement*)makePad:(RHFPadKind)kind
                    title:(NSString*)title
                 subtitle:(nullable NSString*)subtitle
                    color:(UIColor*)color
                  primary:(BOOL)primary
{
  RHFPadElement* pad = [[RHFPadElement alloc] init];
  pad.kind = kind;
  pad.title = title;
  pad.subtitle = subtitle;
  pad.accentColor = color;
  pad.isPrimaryRhythmPad = primary;

  UIView* v = [[UIView alloc] initWithFrame:CGRectZero];
  v.userInteractionEnabled = NO;
  v.layer.borderWidth = primary ? 2.0 : 1.25;
  v.layer.masksToBounds = YES;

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
  [_pads addObject:pad];
  return pad;
}

- (void)buildPadElements
{
  UIColor* redAccent = [UIColor colorWithRed:0.96 green:0.32 blue:0.34 alpha:1.0];
  UIColor* amberAccent = [UIColor colorWithRed:0.98 green:0.68 blue:0.18 alpha:1.0];
  UIColor* cyanAccent = [UIColor colorWithRed:0.22 green:0.68 blue:0.96 alpha:1.0];
  UIColor* neutral = [UIColor colorWithWhite:0.78 alpha:1.0];

  [self makePad:RHFPadKindA title:@"A" subtitle:@"轻拍 / 长按" color:redAccent primary:YES];
  [self makePad:RHFPadKindABChord title:@"A + B" subtitle:@"一键齐按" color:amberAccent primary:YES];
  [self makePad:RHFPadKindB title:@"B" subtitle:@"辅助" color:cyanAccent primary:NO];

  [self makePad:RHFPadKindDPadUp title:@"▲" subtitle:nil color:neutral primary:NO];
  [self makePad:RHFPadKindDPadDown title:@"▼" subtitle:nil color:neutral primary:NO];
  [self makePad:RHFPadKindDPadLeft title:@"◀" subtitle:nil color:neutral primary:NO];
  [self makePad:RHFPadKindDPadRight title:@"▶" subtitle:nil color:neutral primary:NO];

  [self makePad:RHFPadKindPlus title:@"+" subtitle:nil color:neutral primary:NO];
  [self makePad:RHFPadKindMinus title:@"-" subtitle:nil color:neutral primary:NO];
  [self makePad:RHFPadKindOne title:@"1" subtitle:nil color:neutral primary:NO];
  [self makePad:RHFPadKindTwo title:@"2" subtitle:nil color:neutral primary:NO];
  [self makePad:RHFPadKindDPadToggle title:@"方向" subtitle:nil color:neutral primary:NO];
  [self makePad:RHFPadKindSettings title:@"⚙" subtitle:nil color:neutral primary:NO];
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

- (void)setShowDPadInOverlay:(BOOL)showDPadInOverlay
{
  _showDPadInOverlay = showDPadInOverlay;
  [self setNeedsLayout];
}

- (void)setPhysicalControllerConnected:(BOOL)connected
{
  if (_physicalControllerConnected == connected)
    return;
  _physicalControllerConnected = connected;
  if (connected)
    [self clearActiveTouches];
  [self setNeedsLayout];
  if (self.bounds.size.width >= 10.0 && self.bounds.size.height >= 10.0)
    [self layoutIfNeeded];
}

- (void)setOverlayOpacity:(CGFloat)overlayOpacity
{
  _overlayOpacity = MAX(0.20, MIN(1.0, overlayOpacity));
  [self refreshPadStyles];
}

- (void)layoutSubviews
{
  [super layoutSubviews];

  const UIEdgeInsets safe = self.safeAreaInsets;
  const CGRect bounds = self.bounds;
  const CGRect safeRect = UIEdgeInsetsInsetRect(bounds, safe);
  if (safeRect.size.width < 10.0 || safeRect.size.height < 10.0)
    return;

  // Hide gameplay pads when a physical GCController is active (keep settings pill reachable).
  const BOOL hideGameplayPads = self.physicalControllerConnected;
  [self layoutLandscapeOverlayInSafeRect:safeRect hideGameplayPads:hideGameplayPads];

  for (RHFPadElement* pad in _pads)
  {
    pad.containerView.frame = pad.frame;
    pad.containerView.layer.cornerRadius = pad.cornerRadius;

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

  [self refreshPadStyles];
}

// Wide landscape layout: translucent pads anchored cleanly inside safeAreaLayoutGuide
- (void)layoutLandscapeOverlayInSafeRect:(CGRect)safeRect hideGameplayPads:(BOOL)hideGameplayPads
{
  const CGFloat x0 = safeRect.origin.x + 10.0;
  const CGFloat y0 = safeRect.origin.y + 8.0;
  const CGFloat maxX = CGRectGetMaxX(safeRect) - 10.0;
  const CGFloat maxY = CGRectGetMaxY(safeRect) - 10.0;
  const CGFloat w = maxX - x0;
  const CGFloat h = maxY - y0;

  // Top bar pills
  const CGFloat pillH = 30.0;
  const CGFloat pillW = 44.0;
  const CGFloat gap = 6.0;

  [self placePad:RHFPadKindMinus frame:CGRectMake(x0, y0, pillW, pillH) radius:15.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindPlus frame:CGRectMake(x0 + (pillW + gap), y0, pillW, pillH) radius:15.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindOne frame:CGRectMake(x0 + (pillW + gap) * 2, y0, 36.0, pillH) radius:15.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindTwo frame:CGRectMake(x0 + (pillW + gap) * 2 + 42.0, y0, 36.0, pillH) radius:15.0 hidden:hideGameplayPads];
  [self placePad:RHFPadKindDPadToggle frame:CGRectMake(x0 + (pillW + gap) * 2 + 86.0, y0, 48.0, pillH) radius:15.0 hidden:hideGameplayPads];

  [self placePad:RHFPadKindSettings
           frame:CGRectMake(maxX - 36.0, y0, 36.0, 36.0)
          radius:18.0
          hidden:NO];

  // Right thumb: Oversized A rhythm pad
  const CGFloat aSize = MIN(156.0, MAX(112.0, MIN(w * 0.21, h * 0.44)));
  [self placePad:RHFPadKindA
           frame:CGRectMake(maxX - aSize, maxY - aSize, aSize, aSize)
          radius:aSize * 0.5
          hidden:hideGameplayPads];

  // Lower-left: Dedicated A+B chord pad + B button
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

  // Mid-left collapsible D-Pad
  const BOOL hideDPad = hideGameplayPads || !self.showDPadInOverlay;
  const CGFloat dBtn = MIN(42.0, MAX(34.0, h * 0.11));
  const CGFloat dCenterX = x0 + dBtn * 1.55;
  const CGFloat dCenterY = y0 + pillH + 14.0 + dBtn * 1.35;

  [self placePad:RHFPadKindDPadUp
           frame:CGRectMake(dCenterX - dBtn * 0.5, dCenterY - dBtn * 1.25, dBtn, dBtn)
          radius:10.0
          hidden:hideDPad];
  [self placePad:RHFPadKindDPadDown
           frame:CGRectMake(dCenterX - dBtn * 0.5, dCenterY + dBtn * 0.25, dBtn, dBtn)
          radius:10.0
          hidden:hideDPad];
  [self placePad:RHFPadKindDPadLeft
           frame:CGRectMake(dCenterX - dBtn * 1.55, dCenterY - dBtn * 0.5, dBtn, dBtn)
          radius:10.0
          hidden:hideDPad];
  [self placePad:RHFPadKindDPadRight
           frame:CGRectMake(dCenterX + dBtn * 0.55, dCenterY - dBtn * 0.5, dBtn, dBtn)
          radius:10.0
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

- (void)refreshPadStyles
{
  const CGFloat baseAlpha = self.overlayOpacity;

  for (RHFPadElement* pad in _pads)
  {
    if (self.physicalControllerConnected && pad.kind == RHFPadKindSettings)
    {
      pad.containerView.backgroundColor = [pad.accentColor colorWithAlphaComponent:0.10];
      pad.containerView.layer.borderColor = [pad.accentColor colorWithAlphaComponent:0.28].CGColor;
      pad.titleLabel.alpha = 0.42;
      continue;
    }

    const CGFloat bgAlpha =
        pad.highlighted ? MIN(0.95, baseAlpha * 0.65) : (pad.isPrimaryRhythmPad ? baseAlpha * 0.26 : baseAlpha * 0.18);
    const CGFloat borderAlpha = pad.highlighted ? 1.0 : baseAlpha * 0.85;
    pad.containerView.backgroundColor = [pad.accentColor colorWithAlphaComponent:bgAlpha];
    pad.containerView.layer.borderColor = [pad.accentColor colorWithAlphaComponent:borderAlpha].CGColor;
    pad.titleLabel.alpha = pad.highlighted ? 1.0 : MAX(0.75, baseAlpha);
    pad.subtitleLabel.alpha = pad.highlighted ? 0.95 : MAX(0.55, baseAlpha * 0.85);
  }
}

- (RHFPadKind)hitTestPadAtPoint:(CGPoint)pt
{
  // Generous hit slop (+6pt) on rhythm pads for thumb ergonomics without overlap.
  for (RHFPadElement* pad in _pads)
  {
    if (pad.containerView.hidden)
      continue;
    const CGFloat slop = pad.isPrimaryRhythmPad ? -6.0 : -3.0;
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

- (void)recomputeMaskAndNotify
{
  RHFWiiButtonMask mask = RHFWiiButtonNone;
  for (RHFPadElement* pad in _pads)
    pad.highlighted = NO;

  for (const auto& [touch, kind] : _activeTouches)
  {
    (void)touch;
    mask |= [self maskForPadKind:kind];
    RHFPadElement* pad = [self padForKind:kind];
    if (pad)
      pad.highlighted = YES;
  }

  [self refreshPadStyles];

  if (mask != _lastMask)
  {
    _lastMask = mask;
    if (self.onTouchMaskChanged)
      self.onTouchMaskChanged(mask);
  }
}

- (void)clearActiveTouches
{
  _activeTouches.clear();
  [self recomputeMaskAndNotify];
}

// Raw UIResponder touch callbacks: zero UIGestureRecognizer / UIControl latency!
- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  (void)event;
  for (UITouch* touch in touches)
  {
    const CGPoint pt = [touch locationInView:self];
    const RHFPadKind kind = [self hitTestPadAtPoint:pt];
    if (kind == RHFPadKindSettings)
    {
      if (self.onSettingsButtonTapped)
        self.onSettingsButtonTapped();
      continue;
    }
    if (kind == RHFPadKindDPadToggle)
    {
      self.showDPadInOverlay = !self.showDPadInOverlay;
      continue;
    }
    if (kind != RHFPadKindNone)
    {
      _activeTouches[touch] = kind;
      if (self.hapticsEnabled)
      {
        if (kind == RHFPadKindA || kind == RHFPadKindABChord)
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
    }
  }
  [self recomputeMaskAndNotify];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  (void)event;
  BOOL changed = NO;
  for (UITouch* touch in touches)
  {
    auto it = _activeTouches.find(touch);
    if (it == _activeTouches.end())
      continue;
    // Allow smooth sliding between D-pad directions; keep A / A+B / B latched while finger stays down.
    const RHFPadKind current = it->second;
    if (current == RHFPadKindDPadUp || current == RHFPadKindDPadDown ||
        current == RHFPadKindDPadLeft || current == RHFPadKindDPadRight)
    {
      const RHFPadKind hit = [self hitTestPadAtPoint:[touch locationInView:self]];
      if (hit == RHFPadKindDPadUp || hit == RHFPadKindDPadDown ||
          hit == RHFPadKindDPadLeft || hit == RHFPadKindDPadRight)
      {
        if (hit != current)
        {
          it->second = hit;
          changed = YES;
        }
      }
    }
  }
  if (changed)
    [self recomputeMaskAndNotify];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  (void)event;
  for (UITouch* touch in touches)
    _activeTouches.erase(touch);
  [self recomputeMaskAndNotify];
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event
{
  (void)event;
  for (UITouch* touch in touches)
    _activeTouches.erase(touch);
  [self recomputeMaskAndNotify];
}

@end
