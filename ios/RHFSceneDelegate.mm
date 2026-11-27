#import "RHFSceneDelegate.h"

#import "RHFDiscImporter.h"
#import "RHFGameViewController.h"
#import "RHFOnboardingViewController.h"

@interface RHFSceneDelegate () <RHFOnboardingDelegate, RHFGameViewControllerDelegate>
@property(nonatomic, strong) RHFGameViewController* gameViewController;
@end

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
  UIWindowSceneGeometryPreferencesIOS* prefs = [[UIWindowSceneGeometryPreferencesIOS alloc]
      initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
  [windowScene requestGeometryUpdateWithPreferences:prefs errorHandler:nil];

  self.window = [[UIWindow alloc] initWithWindowScene:windowScene];
  self.window.backgroundColor = [UIColor blackColor];

  [RHFDiscImporter recoverInterruptedImportIfNeeded];
  if ([RHFDiscImporter hasValidInstalledGameData])
    [self showGameViewController];
  else
    [self showOnboardingViewController];

  [self.window makeKeyAndVisible];
}

- (void)showOnboardingViewController
{
  self.gameViewController = nil;
  RHFOnboardingViewController* onboarding = [[RHFOnboardingViewController alloc] init];
  onboarding.delegate = self;
  self.window.rootViewController = onboarding;
}

- (void)showGameViewController
{
  RHFGameViewController* gameVC = [[RHFGameViewController alloc] init];
  gameVC.delegate = self;
  self.gameViewController = gameVC;
  self.window.rootViewController = gameVC;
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
  (void)scene;
  [self.gameViewController handleDidBecomeActive];
}

@end
