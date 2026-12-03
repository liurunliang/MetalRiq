#import "RHFSceneDelegate.h"

#import "RHFDiscImporter.h"
#import "RHFGameViewController.h"
#import "RHFOnboardingViewController.h"

@interface RHFSceneDelegate () <RHFOnboardingDelegate, RHFGameViewControllerDelegate>
@property(nonatomic, strong) RHFGameViewController* gameViewController;
@end

static NSString* RHFOrientationName(UIInterfaceOrientation orientation)
{
  switch (orientation)
  {
  case UIInterfaceOrientationPortrait:
    return @"Portrait";
  case UIInterfaceOrientationPortraitUpsideDown:
    return @"PortraitUpsideDown";
  case UIInterfaceOrientationLandscapeLeft:
    return @"LandscapeLeft";
  case UIInterfaceOrientationLandscapeRight:
    return @"LandscapeRight";
  default:
    return @"Unknown";
  }
}

@implementation RHFSceneDelegate

- (void)scene:(UIScene*)scene
    willConnectToSession:(UISceneSession*)session
                 options:(UISceneConnectionOptions*)connectionOptions
{
  (void)session;
  (void)connectionOptions;
  if (![scene isKindOfClass:[UIWindowScene class]])
    return;

  UIWindowScene* windowScene = (UIWindowScene*)scene;
  self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
  self.window.backgroundColor = [UIColor blackColor];

  [RHFDiscImporter recoverInterruptedImportIfNeeded];
  if ([RHFDiscImporter hasValidInstalledGameData])
    [self showGameViewController];
  else
    [self showOnboardingViewController];

  [self.window makeKeyAndVisible];
  [self refreshOrientationPreferences];
  [self requestLandscapeOrientationForWindowScene:windowScene reason:@"willConnect"];
}

- (void)refreshOrientationPreferences
{
  UIViewController* rootVC = self.window.rootViewController;
  if (!rootVC)
    return;
  [rootVC setNeedsUpdateOfSupportedInterfaceOrientations];
  if (@available(iOS 26.0, *))
  {
    [rootVC setNeedsUpdateOfPrefersInterfaceOrientationLocked];
  }
}

- (void)requestLandscapeOrientationForWindowScene:(UIWindowScene*)windowScene
                                           reason:(NSString*)reason
{
  if (!windowScene)
    return;
  const UIInterfaceOrientation current = windowScene.effectiveGeometry.interfaceOrientation;
  if (UIInterfaceOrientationIsLandscape(current))
    return;

  UIWindowSceneGeometryPreferencesIOS* prefs = [[UIWindowSceneGeometryPreferencesIOS alloc]
      initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
  [windowScene
      requestGeometryUpdateWithPreferences:prefs
                              errorHandler:^(NSError* error) {
                                NSLog(@"[RHF] Landscape request (%@) rejected: %@", reason,
                                      error.localizedDescription);
                              }];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientationsForWindowScene:
    (UIWindowScene*)windowScene
{
  (void)windowScene;
  return UIInterfaceOrientationMaskLandscape;
}

- (void)windowScene:(UIWindowScene*)windowScene
    didUpdateEffectiveGeometry:(UIWindowSceneGeometry*)previousEffectiveGeometry
{
  if (@available(iOS 26.0, *))
  {
    const UIInterfaceOrientation current = windowScene.effectiveGeometry.interfaceOrientation;
    const UIInterfaceOrientation previous = previousEffectiveGeometry.interfaceOrientation;
    const CGSize currentSize = windowScene.effectiveGeometry.coordinateSpace.bounds.size;
    const CGSize previousSize = previousEffectiveGeometry.coordinateSpace.bounds.size;
    const BOOL locked = windowScene.effectiveGeometry.isInterfaceOrientationLocked;

    NSLog(@"[RHF] Geometry updated: %@ (prev=%@) locked=%d size=%.0fx%.0f (prev=%.0fx%.0f)",
          RHFOrientationName(current), RHFOrientationName(previous), locked ? 1 : 0,
          currentSize.width, currentSize.height, previousSize.width, previousSize.height);

    [self refreshOrientationPreferences];

    if (!UIInterfaceOrientationIsLandscape(current) &&
        (current != previous || !CGSizeEqualToSize(currentSize, previousSize)))
    {
      [self requestLandscapeOrientationForWindowScene:windowScene
                                               reason:@"didUpdateEffectiveGeometry"];
    }
  }
}

- (void)showOnboardingViewController
{
  self.gameViewController = nil;
  RHFOnboardingViewController* onboarding = [[RHFOnboardingViewController alloc] init];
  onboarding.delegate = self;
  self.window.rootViewController = onboarding;
  if (!self.window.hidden)
  {
    [self refreshOrientationPreferences];
    [self requestLandscapeOrientationForWindowScene:self.window.windowScene
                                             reason:@"showOnboarding"];
  }
}

- (void)showGameViewController
{
  RHFGameViewController* gameVC = [[RHFGameViewController alloc] init];
  gameVC.delegate = self;
  self.gameViewController = gameVC;
  self.window.rootViewController = gameVC;
  if (!self.window.hidden)
  {
    [self refreshOrientationPreferences];
    [self requestLandscapeOrientationForWindowScene:self.window.windowScene reason:@"showGame"];
  }
}

- (void)onboardingDidCompleteImport:(RHFOnboardingViewController*)controller
{
  (void)controller;
  [self showGameViewController];
}

- (void)gameViewControllerDidRequestReimport:(RHFGameViewController*)controller
{
  (void)controller;
  [self.gameViewController stopRuntimeSynchronously];
  [self showOnboardingViewController];
}

- (void)sceneWillResignActive:(UIScene*)scene
{
  (void)scene;
  [self.gameViewController handleWillResignActive];
}

- (void)sceneDidEnterBackground:(UIScene*)scene
{
  (void)scene;
  [self.gameViewController handleDidEnterBackground];
}

- (void)sceneDidBecomeActive:(UIScene*)scene
{
  if ([scene isKindOfClass:[UIWindowScene class]])
  {
    UIWindowScene* windowScene = (UIWindowScene*)scene;
    [self refreshOrientationPreferences];
    [self requestLandscapeOrientationForWindowScene:windowScene reason:@"didBecomeActive"];
  }
  [self.gameViewController handleDidBecomeActive];
}

@end
