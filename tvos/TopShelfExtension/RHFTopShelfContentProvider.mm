#import "RHFTopShelfContentProvider.h"

@implementation RHFTopShelfContentProvider

- (void)loadTopShelfContentWithCompletionHandler:
    (void (^)(id<TVTopShelfContent> _Nullable content))completionHandler
{
  NSBundle* bundle = [NSBundle bundleForClass:[self class]];
  NSURL* hero1x = [bundle URLForResource:@"TopShelfHero-1x" withExtension:@"png"];
  NSURL* hero2x = [bundle URLForResource:@"TopShelfHero-2x" withExtension:@"png"];

  if (!hero1x && !hero2x)
  {
    completionHandler(nil);
    return;
  }

  NSString* title = [bundle objectForInfoDictionaryKey:@"RHFTopShelfTitle"];
  if (![title isKindOfClass:[NSString class]] || title.length == 0)
    title = @"MetalRiq";
  NSString* subtitle = [bundle objectForInfoDictionaryKey:@"RHFTopShelfSubtitle"];
  if (![subtitle isKindOfClass:[NSString class]] || subtitle.length == 0)
    subtitle = @"SOMJ01 · Native Metal";

  TVTopShelfCarouselItem* item =
      [[TVTopShelfCarouselItem alloc] initWithIdentifier:@"metalriq-hero"];
  item.title = title;
  item.contextTitle = subtitle;

  if (hero1x)
    [item setImageURL:hero1x forTraits:TVTopShelfItemImageTraitScreenScale1x];
  if (hero2x)
    [item setImageURL:hero2x forTraits:TVTopShelfItemImageTraitScreenScale2x];

  NSURL* launchURL = [NSURL URLWithString:@"rhf://play"];
  if (launchURL)
    item.playAction = [[TVTopShelfAction alloc] initWithURL:launchURL];

  TVTopShelfCarouselContent* content =
      [[TVTopShelfCarouselContent alloc] initWithStyle:TVTopShelfCarouselContentStyleActions
                                                 items:@[ item ]];
  completionHandler(content);
}

@end
