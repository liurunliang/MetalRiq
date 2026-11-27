#import "RHFTVAppDelegate.h"

#import "RHFAudioSessionManager.h"
#import "RHFTVGameViewController.h"

@interface RHFTVAppDelegate ()
@property(nonatomic, strong) RHFTVGameViewController* gameViewController;
@end

@implementation RHFTVAppDelegate

- (BOOL)application:(UIApplication*)application
    didFinishLaunchingWithOptions:(NSDictionary*)launchOptions
{
  (void)application;
  (void)launchOptions;

  [[RHFAudioSessionManager sharedManager] configureForLowLatency];

  self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
  self.window.backgroundColor = [UIColor blackColor];
  self.gameViewController = [[RHFTVGameViewController alloc] init];
  self.window.rootViewController = self.gameViewController;
  [self.window makeKeyAndVisible];
  return YES;
}

- (void)applicationWillResignActive:(UIApplication*)application
{
  (void)application;
  [self.gameViewController handleWillResignActive];
}

- (void)applicationDidEnterBackground:(UIApplication*)application
{
  (void)application;
  [self.gameViewController handleDidEnterBackground];
}

- (void)applicationDidBecomeActive:(UIApplication*)application
{
  (void)application;
  [self.gameViewController handleDidBecomeActive];
}

- (void)applicationWillTerminate:(UIApplication*)application
{
  (void)application;
  [self.gameViewController handleWillTerminate];
}

@end
