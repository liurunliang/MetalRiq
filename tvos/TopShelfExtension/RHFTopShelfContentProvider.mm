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

  TVTopShelfCarouselItem* item =
      [[TVTopShelfCarouselItem alloc] initWithIdentifier:@"rhythm-heaven-fever-hero"];
  item.title = @"みんなのリズム天国";
  item.contextTitle = @"Rhythm Heaven Fever";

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
