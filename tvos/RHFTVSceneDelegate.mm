#import "RHFTVSceneDelegate.h"

#import "RHFTVGameViewController.h"

@interface RHFTVSceneDelegate ()
@property(nonatomic, strong) RHFTVGameViewController* gameViewController;
@end

@implementation RHFTVSceneDelegate

- (void)scene:(UIScene*)scene
    willConnectToSession:(UISceneSession*)session
                 options:(UISceneConnectionOptions*)connectionOptions
{
  if (![scene isKindOfClass:[UIWindowScene class]])
    return;

  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
  self.window.backgroundColor = [UIColor blackColor];
  self.gameViewController = [[RHFTVGameViewController alloc] init];
  self.window.rootViewController = self.gameViewController;
  [self.window makeKeyAndVisible];
}

- (void)sceneWillResignActive:(UIScene*)scene
{
  [self.gameViewController handleWillResignActive];
}

- (void)sceneDidEnterBackground:(UIScene*)scene
{
  [self.gameViewController handleDidEnterBackground];
}

- (void)sceneDidBecomeActive:(UIScene*)scene
{
  [self.gameViewController handleDidBecomeActive];
}

- (void)sceneDidDisconnect:(UIScene*)scene
{
  [self.gameViewController stopRuntimeSynchronously];
  self.window.rootViewController = nil;
  self.window = nil;
  self.gameViewController = nil;
}

@end
