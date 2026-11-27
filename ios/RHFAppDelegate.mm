#import "RHFAppDelegate.h"
#import "RHFAudioSessionManager.h"

@implementation RHFAppDelegate

- (BOOL)application:(UIApplication*)application
    didFinishLaunchingWithOptions:(NSDictionary*)launchOptions
{
  (void)application;
  (void)launchOptions;
  [[RHFAudioSessionManager sharedManager] configureForLowLatency];
  return YES;
}

- (UISceneConfiguration*)application:(UIApplication*)application
    configurationForConnectingSceneSession:(UISceneSession*)connectingSceneSession
                                   options:(UISceneConnectionOptions*)options
{
  (void)application;
  (void)options;
  return [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                        sessionRole:connectingSceneSession.role];
}

- (UIInterfaceOrientationMask)application:(UIApplication*)application
    supportedInterfaceOrientationsForWindow:(UIWindow*)window
{
  (void)application;
  (void)window;
  return UIInterfaceOrientationMaskLandscape;
}

@end
