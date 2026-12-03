#import "RHFOnboardingViewController.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import "RHFDiscImporter.h"

@interface RHFOnboardingViewController () <UIDocumentPickerDelegate>
@property(nonatomic, strong) UILabel* titleLabel;
@property(nonatomic, strong) UILabel* subtitleLabel;
@property(nonatomic, strong) UIButton* documentsImportButton;
@property(nonatomic, strong) UIButton* pickDiscButton;
@property(nonatomic, strong) UIButton* pickFolderButton;
@property(nonatomic, strong) UIProgressView* progressView;
@property(nonatomic, strong) UILabel* statusLabel;
@property(nonatomic, strong, nullable) NSURL* detectedDocumentsURL;
@property(nonatomic, assign) BOOL importing;
@end

@implementation RHFOnboardingViewController

- (void)viewDidLoad
{
  [super viewDidLoad];
  self.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.07 blue:0.10 alpha:1.0];

  UIStackView* stack = [[UIStackView alloc] init];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.alignment = UIStackViewAlignmentFill;
  stack.spacing = 14.0;
  stack.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:stack];

  NSString* appName = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleDisplayName"];
  if (![appName isKindOfClass:[NSString class]] || appName.length == 0)
    appName = @"MetalRiq";

  self.titleLabel = [[UILabel alloc] init];
  self.titleLabel.text = [NSString stringWithFormat:@"%@ · iOS", appName];
  self.titleLabel.textColor = [UIColor whiteColor];
  self.titleLabel.font = [UIFont systemFontOfSize:26.0 weight:UIFontWeightHeavy];
  self.titleLabel.textAlignment = NSTextAlignmentCenter;
  self.titleLabel.numberOfLines = 0;

  self.subtitleLabel = [[UILabel alloc] init];
  self.subtitleLabel.text =
      @"零 JIT 原生静态重编译运行时 (SOMJ01)\n"
      @"请导入你合法备份的日版 SOMJ01 光盘镜像（.rvz / .iso / .wbfs）或已解包目录。\n"
      @"你也可以通过「文件」App 或 Finder 将镜像拖入本应用的文稿目录。";
  self.subtitleLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.78];
  self.subtitleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightRegular];
  self.subtitleLabel.textAlignment = NSTextAlignmentCenter;
  self.subtitleLabel.numberOfLines = 0;

  self.documentsImportButton =
      [self makeActionButtonWithTitle:@"一键导入「文件」目录中检测到的镜像"
                                color:[UIColor colorWithRed:0.18 green:0.72 blue:0.45 alpha:1.0]
                               action:@selector(importFromDocumentsTapped)];
  self.documentsImportButton.hidden = YES;

  self.pickDiscButton =
      [self makeActionButtonWithTitle:@"选择 Wii 镜像文件 (.rvz / .iso / .wbfs)"
                                color:[UIColor colorWithRed:0.94 green:0.33 blue:0.35 alpha:1.0]
                               action:@selector(pickDiscTapped)];

  self.pickFolderButton =
      [self makeActionButtonWithTitle:@"选择已解包的 SOMJ01 文件夹"
                                color:[UIColor colorWithRed:0.20 green:0.48 blue:0.86 alpha:1.0]
                               action:@selector(pickFolderTapped)];

  self.progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
  self.progressView.progressTintColor = [UIColor colorWithRed:0.98 green:0.68 blue:0.18 alpha:1.0];
  self.progressView.trackTintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.16];
  self.progressView.hidden = YES;

  self.statusLabel = [[UILabel alloc] init];
  self.statusLabel.text = @"";
  self.statusLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.86];
  self.statusLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
  self.statusLabel.textAlignment = NSTextAlignmentCenter;
  self.statusLabel.numberOfLines = 0;

  [stack addArrangedSubview:self.titleLabel];
  [stack addArrangedSubview:self.subtitleLabel];
  [stack setCustomSpacing:22.0 afterView:self.subtitleLabel];
  [stack addArrangedSubview:self.documentsImportButton];
  [stack addArrangedSubview:self.pickDiscButton];
  [stack addArrangedSubview:self.pickFolderButton];
  [stack addArrangedSubview:self.progressView];
  [stack addArrangedSubview:self.statusLabel];

  UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
  [NSLayoutConstraint activateConstraints:@[
    [stack.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
    [stack.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
    [stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:24.0],
    [stack.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-24.0],
    [stack.widthAnchor constraintLessThanOrEqualToConstant:460.0],
  ]];

  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(refreshDocumentsCandidate)
                                               name:UIApplicationDidBecomeActiveNotification
                                             object:nil];
}

- (void)viewDidAppear:(BOOL)animated
{
  [super viewDidAppear:animated];
  [self setNeedsUpdateOfSupportedInterfaceOrientations];
  if (@available(iOS 26.0, *))
  {
    [self setNeedsUpdateOfPrefersInterfaceOrientationLocked];
  }
  [self refreshDocumentsCandidate];
}

- (void)dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (UIButton*)makeActionButtonWithTitle:(NSString*)title color:(UIColor*)color action:(SEL)sel
{
  UIButton* btn = [UIButton buttonWithType:UIButtonTypeSystem];
  [btn setTitle:title forState:UIControlStateNormal];
  [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
  btn.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightBold];
  btn.titleLabel.adjustsFontSizeToFitWidth = YES;
  btn.titleLabel.minimumScaleFactor = 0.75;
  btn.backgroundColor = color;
  btn.layer.cornerRadius = 14.0;
  btn.contentEdgeInsets = UIEdgeInsetsMake(14.0, 18.0, 14.0, 18.0);
  [btn addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
  return btn;
}

- (void)refreshDocumentsCandidate
{
  if (self.importing)
    return;
  self.detectedDocumentsURL = [RHFDiscImporter findCandidateInDocumentsDirectory];
  if (self.detectedDocumentsURL)
  {
    NSString* name = self.detectedDocumentsURL.lastPathComponent;
    [self.documentsImportButton
        setTitle:[NSString stringWithFormat:@"一键导入：%@", name]
        forState:UIControlStateNormal];
    self.documentsImportButton.hidden = NO;
  }
  else
  {
    self.documentsImportButton.hidden = YES;
  }
}

- (void)setButtonsEnabled:(BOOL)enabled
{
  self.documentsImportButton.enabled = enabled;
  self.pickDiscButton.enabled = enabled;
  self.pickFolderButton.enabled = enabled;
  const CGFloat alpha = enabled ? 1.0 : 0.45;
  self.documentsImportButton.alpha = alpha;
  self.pickDiscButton.alpha = alpha;
  self.pickFolderButton.alpha = alpha;
}

- (void)importFromDocumentsTapped
{
  if (!self.detectedDocumentsURL || self.importing)
    return;
  [self beginImportFromURL:self.detectedDocumentsURL];
}

- (void)pickDiscTapped
{
  if (self.importing)
    return;
  // Separate file picker (not mixed with UTTypeFolder) to avoid iOS document picker quirks.
  NSArray<UTType*>* types = @[ UTTypeItem, UTTypeData, UTTypeDiskImage ];
  UIDocumentPickerViewController* picker =
      [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:NO];
  picker.delegate = self;
  picker.allowsMultipleSelection = NO;
  [self presentViewController:picker animated:YES completion:nil];
}

- (void)pickFolderTapped
{
  if (self.importing)
    return;
  UIDocumentPickerViewController* picker =
      [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeFolder ]
                                                                  asCopy:NO];
  picker.delegate = self;
  picker.allowsMultipleSelection = NO;
  [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls
{
  (void)controller;
  NSURL* selected = urls.firstObject;
  if (!selected)
    return;
  [self beginImportFromURL:selected];
}

- (void)beginImportFromURL:(NSURL*)url
{
  self.importing = YES;
  [self setButtonsEnabled:NO];
  self.progressView.hidden = NO;
  self.progressView.progress = 0.02f;
  self.statusLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.9];
  self.statusLabel.text = @"准备导入…";

  __weak RHFOnboardingViewController* weakSelf = self;
  [RHFDiscImporter importFromURL:url
      progress:^(double fraction, NSString* statusText) {
        RHFOnboardingViewController* strongSelf = weakSelf;
        if (!strongSelf)
          return;
        [strongSelf.progressView setProgress:(float)fraction animated:YES];
        strongSelf.statusLabel.text = statusText;
      }
      completion:^(BOOL success, NSString* _Nullable errorMessage) {
        RHFOnboardingViewController* strongSelf = weakSelf;
        if (!strongSelf)
          return;
        strongSelf.importing = NO;
        [strongSelf setButtonsEnabled:YES];
        if (success)
        {
          [strongSelf.delegate onboardingDidCompleteImport:strongSelf];
        }
        else
        {
          strongSelf.progressView.hidden = YES;
          strongSelf.statusLabel.textColor =
              [UIColor colorWithRed:1.0 green:0.45 blue:0.45 alpha:1.0];
          strongSelf.statusLabel.text = errorMessage ?: @"导入失败。";
        }
      }];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
  return UIInterfaceOrientationMaskLandscape;
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation
{
  return UIInterfaceOrientationLandscapeRight;
}

- (BOOL)prefersInterfaceOrientationLocked
{
  UIWindowScene* windowScene = self.viewIfLoaded.window.windowScene;
  if (!windowScene)
    return NO;
  return UIInterfaceOrientationIsLandscape(windowScene.effectiveGeometry.interfaceOrientation);
}

- (UIStatusBarStyle)preferredStatusBarStyle
{
  return UIStatusBarStyleLightContent;
}

@end
