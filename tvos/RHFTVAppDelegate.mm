#import "RHFTVAppDelegate.h"

#import "RHFAudioSessionManager.h"

@implementation RHFTVAppDelegate

- (BOOL)application:(UIApplication*)application
    didFinishLaunchingWithOptions:(NSDictionary*)launchOptions
{
  (void)application;
  (void)launchOptions;

  [[RHFAudioSessionManager sharedManager] configureForLowLatency];

  return YES;
}

@end
