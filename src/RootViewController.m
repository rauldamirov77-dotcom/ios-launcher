// TODO: fix logic if you use import ipa, and delete Geode.ios.dylib, you cant tap Download because it expects gd to be verified
#import "EnterpriseCompare.h"
#import "GeodeInstaller.h"
#import "LCUtils/GCSharedUtils.h"
#import "LCUtils/LCUtils.h"
#import "LCUtils/Shared.h"
#include "LCUtils/unarchive.h"
#import "LCUtils/utils.h"
#import "Patcher.h"
#import "RootViewController.h"
#import "SettingsVC.h"
#import "Theming.h"
#import "Utils.h"
#import "VerifyInstall.h"
#import "components/LogUtils.h"
#import "components/ProgressBar.h"
#import "src/LCUtils/LCAppInfo.h"
#import <CommonCrypto/CommonCrypto.h>
#import <Foundation/Foundation.h>
#import <MobileCoreServices/MobileCoreServices.h>
#import <Security/SecKey.h>
#include <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <objc/runtime.h>

extern NSString* g_commitHash;

#define LOCAL_BUILD 0
#define LOCAL_URL "http://192.168.1.22:3000/Geometry-2.209.ipa"

@interface RootViewController () <NSURLSessionDownloadDelegate>

@property(nonatomic, strong) ProgressBar* progressBar;
@property(nonatomic, strong) NSTimer* launchTimer;
@property(nonatomic, assign) NSInteger countdown;
@property(nonatomic, strong) NSArray* icons;

- (void)launchGame;
- (void)loadFishAnimation;
- (void)startFishRain;

@end

@implementation RootViewController {
	NSURLSessionDownloadTask* downloadTask;
}

+ (BOOL)isLCTweakLoaded {
	NSString* name = @"TweakLoader.dylib";
	int dyld_count = _dyld_image_count();
	for (int i = 0; i < dyld_count; i++) {
		const char* imageName = _dyld_get_image_name(i);
		NSString* res = [NSString stringWithUTF8String:imageName];
		if ([res hasSuffix:name]) {
			return YES;
		}
	}
	return NO;
}

- (BOOL)hasLocalGDBundle {
	NSURL* bundlePath = [[LCPath bundlePath] URLByAppendingPathComponent:[Utils gdBundleName]];
	NSFileManager* fm = [NSFileManager defaultManager];
	BOOL isDir = NO;
	if (![fm fileExistsAtPath:bundlePath.path isDirectory:&isDir] || !isDir) {
		return NO;
	}
	NSString* jumpPath = [bundlePath URLByAppendingPathComponent:@"GeometryJump"].path;
	NSString* origPath = [bundlePath URLByAppendingPathComponent:@"GeometryOriginal"].path;
	return [fm fileExistsAtPath:jumpPath] || [fm fileExistsAtPath:origPath];
}

- (void)refreshTheme {
	self.titleLabel.textColor = [Theming getWhiteColor];
	self.settingsButton.backgroundColor = [Theming getDarkColor];
	[self.settingsButton setTintColor:[Theming getWhiteColor]];
	self.optionalTextLabel.textColor = [Theming getFooterColor];
}

- (BOOL)progressVisible {
	return ![self.progressBar isHidden];
}

- (void)progressVisibility:(BOOL)hidden {
	if (self.progressBar != nil) {
		[self.progressBar setHidden:hidden];
		[self.progressBar setCancelHidden:NO];
	}
}

- (void)progressText:(NSString*)text {
	if (self.progressBar != nil) {
		[self.progressBar setProgressText:text];
	}
}

- (void)progressCancelVisibility:(BOOL)hidden {
	if (self.progressBar != nil) {
		[self.progressBar setHidden:hidden];
		[self.progressBar setCancelHidden:YES];
	}
}

- (void)barProgress:(CGFloat)value {
	if (self.progressBar != nil) {
		[self.progressBar setProgress:value];
	}
}

- (void)countdownUpdate {
	self.countdown--;
	if (self.countdown < 0) {
		if (self.launchTimer != nil) {
			[self.launchTimer invalidate];
			self.launchTimer = nil;
			[self.launchButton addTarget:self action:@selector(launchGame) forControlEvents:UIControlEventTouchUpInside];
			[self.optionalTextLabel setHidden:YES];
			self.launchButton.frame = CGRectMake(self.view.center.x - 95, CGRectGetMaxY(self.titleLabel.frame) + 15, 140, 45);
			self.settingsButton.frame = CGRectMake(self.view.center.x + 50, CGRectGetMaxY(self.titleLabel.frame) + 15, 45, 45);
		}
	}
	if (self.countdown == 0) {
		self.optionalTextLabel.text = @"launcher.status.automatic-launch.end".loc;
		[self launchGame];
	} else if (self.countdown > 0) {
		self.optionalTextLabel.text = [@"launcher.status.automatic-launch" localizeWithFormat:[NSString stringWithFormat:@"%ld", (long)self.countdown]];
	}
}

- (void)updateState {
	[self updatePatchStatus];
	self.logoImageView.frame = CGRectMake(self.view.center.x - 75, self.view.center.y - 130, 150, 150);
	self.titleLabel.frame = CGRectMake(0, CGRectGetMaxY(self.logoImageView.frame) + 15, self.view.bounds.size.width, 35);
	self.optionalTextLabel.frame = CGRectMake(0, CGRectGetMaxY(self.titleLabel.frame) + 10, self.view.bounds.size.width, 40);
	self.launchButton.frame = CGRectMake(self.view.center.x - 95, CGRectGetMaxY(self.titleLabel.frame) + 15, 140, 45);
	self.settingsButton.frame = CGRectMake(self.view.center.x + 50, CGRectGetMaxY(self.titleLabel.frame) + 15, 45, 45);

	NSString* errStr = [[Utils getPrefs] stringForKey:@"error"];
	if (errStr != nil) {
		AppLog(@"Found error: %@", errStr);
		[Utils showError:self title:[@"launcher.error.gd" localizeWithFormat:errStr] error:nil];
		[[Utils getPrefs] setObject:nil forKey:@"error"];
	}

	self.launchButton.backgroundColor = [Theming getAccentColor];
	[self.launchButton setTitleColor:[Theming getTextColor:[Theming getAccentColor]] forState:UIControlStateNormal];
	[self.launchButton setTintColor:[Theming getTextColor:[Theming getAccentColor]]];

	[self.progressBar setProgressText:@"launcher.progress.download.text".loc];

	[self.optionalTextLabel setHidden:YES];
	[self.launchButton setEnabled:YES];
	[self.launchButton removeTarget:nil action:nil forControlEvents:UIControlEventTouchUpInside];

	BOOL gdPresent = [VerifyInstall verifyGDInstalled] || [self hasLocalGDBundle];
	BOOL geodePresent = [VerifyInstall verifyGeodeInstalled];

	if ([VerifyInstall verifyAll] || (gdPresent && geodePresent)) {
		[UIApplication sharedApplication].idleTimerDisabled = NO;
		[self.launchButton setTitle:@"launcher.launch".loc forState:UIControlStateNormal];
		[self.launchButton setImage:[[UIImage systemImageNamed:@"play.fill"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
		if ([[Utils getPrefs] boolForKey:@"LOAD_AUTOMATICALLY"] && self.countdown != -5 && ![[Utils getPrefs] boolForKey:@"ENTERPRISE_MODE"]) {
			[self.optionalTextLabel setHidden:NO];
			self.launchButton.frame = CGRectMake(self.view.center.x - 95, CGRectGetMaxY(self.optionalTextLabel.frame) + 15, 140, 45);
			self.settingsButton.frame = CGRectMake(self.view.center.x + 50, CGRectGetMaxY(self.optionalTextLabel.frame) + 15, 45, 45);
			self.countdown = 4;
			[self countdownUpdate];
			self.launchTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(countdownUpdate) userInfo:nil repeats:YES];
		}
		[self.launchButton addTarget:self action:@selector(launchGame) forControlEvents:UIControlEventTouchUpInside];
	} else {
		[self.optionalTextLabel setHidden:NO];
		if (!gdPresent && ![VerifyInstall verifyGDAuthenticity]) {
			self.launchButton.frame = CGRectMake(self.view.center.x - 85, CGRectGetMaxY(self.optionalTextLabel.frame) + 15, 110, 45);
			self.settingsButton.frame = CGRectMake(self.view.center.x + 30, CGRectGetMaxY(self.optionalTextLabel.frame) + 15, 45, 45);
			self.optionalTextLabel.text = @"launcher.status.not-verified".loc;
			[self.launchButton setTitle:@"launcher.verify-gd".loc forState:UIControlStateNormal];
			[self.launchButton setImage:[[UIImage systemImageNamed:@"checkmark.circle"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
			[self.launchButton addTarget:self action:@selector(verifyGame) forControlEvents:UIControlEventTouchUpInside];
		} else if (!gdPresent || !geodePresent) {
			self.launchButton.frame = CGRectMake(self.launchButton.frame.origin.x, CGRectGetMaxY(self.optionalTextLabel.frame) + 10, 140, 45);
			self.settingsButton.frame = CGRectMake(self.settingsButton.frame.origin.x, CGRectGetMaxY(self.optionalTextLabel.frame) + 10, 45, 45);
			self.optionalTextLabel.text = gdPresent ? @"launcher.status.download-geode".loc : @"launcher.status.not-installed".loc;
			[self.launchButton setTitle:@"launcher.download".loc forState:UIControlStateNormal];
			[self.launchButton setImage:[[UIImage systemImageNamed:@"tray.and.arrow.down"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
							   forState:UIControlStateNormal];
			[self.launchButton addTarget:self action:@selector(downloadGame) forControlEvents:UIControlEventTouchUpInside];
		}
	}
}

// TODO: Add another "patching" function which will patch but not write, that way it knows ahead of time whether it will need patching
- (void)updatePatchStatus {
	self.patchStatus.backgroundColor = [UIColor systemGreenColor];
	[self.patchStatus setHidden:![[Utils getPrefs] boolForKey:@"ENTERPRISE_MODE"]];
	NSString* patchChecksum = [[Utils getPrefs] stringForKey:@"PATCH_CHECKSUM"];

	NSURL* bundlePath = [[LCPath bundlePath] URLByAppendingPathComponent:[Utils gdBundleName]];
	NSString* checksum = [Patcher getPatchChecksum:[bundlePath URLByAppendingPathComponent:@"GeometryOriginal"] withSafeMode:NO];
	if ((checksum != nil && ![checksum isEqualToString:patchChecksum])) {
		AppLog(@"Patch diff: %@ vs %@", checksum, patchChecksum);
		self.patchStatus.backgroundColor = [UIColor systemYellowColor];
	}
	if ([patchChecksum isEqualToString:@"NO"]) {
		self.patchStatus.backgroundColor = [UIColor systemRedColor];
	}
	if ([[Utils getPrefs] boolForKey:@"IS_COMPRESSING_IPA"]) {
		self.patchStatus.backgroundColor = [UIColor systemOrangeColor];
	}
}

- (void)showPatchStatusMsg:(UITapGestureRecognizer*)gestureRecognizer {
	if (gestureRecognizer.state == UIGestureRecognizerStateEnded) {
		[self updatePatchStatus];
		[Utils showNotice:self title:@"launcher.notice.enterprise.status".loc];
	}
}

- (void)updateLogoImage:(NSInteger)index {
	if (self.icons[index]) {
		[self.logoImageView setImage:[Utils imageViewFromPDF:self.icons[index][@"Logo"]].image];
	}
}

- (void)viewDidLoad {
	[super viewDidLoad];
	AppLog(@"== Geode Launcher - %@ (%@) ==", [NSString stringWithFormat:@"v%@", [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleVersion"]], [g_commitHash isEqualToString:@"__COMMIT_HASH__"] ? @"Local" : g_commitHash)
	[Utils increaseLaunchCount];

	_icons = @[
		@{ @"name" : @"Default", @"Logo" : [Utils isSapphireDay] ? @"sapphire_logo" : @"geode_logo", @"iconName" : @"AppIcon" },
		@{ @"name" : @"Geode", @"Logo" : @"new_geode_logo", @"iconName" : @"Geode" },
		@{ @"name" : @"Pride", @"Logo" : @"pride_logo", @"iconName" : @"Pride" },
		@{ @"name" : @"Lesbian", @"Logo" : @"lesbian_logo", @"iconName" : @"Lesbian" },
		@{ @"name" : @"Gay", @"Logo" : @"gay_logo", @"iconName" : @"Gay" },
		@{ @"name" : @"Bi", @"Logo" : @"bi_logo", @"iconName" : @"Bi" },
		@{ @"name" : @"Trans", @"Logo" : @"trans_logo", @"iconName" : @"Trans" },
		@{ @"name" : @"Pan", @"Logo" : @"pan_logo", @"iconName" : @"Pan" },
		@{ @"name" : @"Nonbinary", @"Logo" : @"nonbinary_logo", @"iconName" : @"Nonbinary" },
		@{ @"name" : @"Asexual", @"Logo" : @"asexual_logo", @"iconName" : @"Asexual" },
		@{ @"name" : @"Genderfluid", @"Logo" : @"genderfluid_logo", @"iconName" : @"Genderfluid" },
		@{ @"name" : @"Perfection.", @"Logo" : @"pride_logo", @"iconName" : @"Perfection" },
		@{ @"name" : @"Sapphire", @"Logo" : @"sapphire_logo", @"iconName" : @"Sapphire" }
	];

	self.impactFeedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
	[self.impactFeedback prepare];
	[LogUtils clearLogs:NO];
	NSError* err;
	[LCPath ensureAppGroupPaths:&err];
	if (err) {
		AppLog(@"error while making app paths: %@", err);
	}
	NSString* iconKey = [[Utils getPrefs] stringForKey:@"CURRENT_ICON"];
	NSString* currentIcon = [UIApplication sharedApplication].alternateIconName;
	if (currentIcon == nil) {
		if (iconKey == nil) {
			[[Utils getPrefs] setValue:@"Default" forKey:@"CURRENT_ICON"];
		}
	} else {
		if (iconKey == nil) {
			NSString* foundName = nil;
			for (NSDictionary* dict in _icons) {
				if ([dict[@"iconName"] isEqualToString:currentIcon]) {
					foundName = dict[@"name"];
					break;
				}
			}
			if (foundName) {
				[[Utils getPrefs] setValue:foundName forKey:@"CURRENT_ICON"];
				iconKey = foundName;
			}
		}
	}
	NSString* logoFile = nil;
	if (iconKey) {
		for (NSDictionary* dict in _icons) {
			if ([dict[@"name"] isEqualToString:iconKey]) {
				logoFile = dict[@"Logo"];
				break;
			}
		}
	}
	if (logoFile) {
		self.logoImageView = [Utils imageViewFromPDF:logoFile];
	} else {
		self.logoImageView = [Utils imageViewFromPDF:[Utils isSapphireDay] ? @"sapphire_logo" : @"geode_logo"];
	}
	if (self.logoImageView) {
		self.logoImageView.layer.cornerRadius = 50;
		self.logoImageView.clipsToBounds = YES;
		[self.view addSubview:self.logoImageView];
	} else {
		AppLog(@"Image is null");
	}

	self.logoImageView.userInteractionEnabled = YES;
	UILongPressGestureRecognizer* longPressGR = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(fish:)];
	[self.logoImageView addGestureRecognizer:longPressGR];

	self.titleLabel = [[UILabel alloc] init];
	self.titleLabel.text = [Utils isSapphireDay] ? @"Sapphire" : @"Geode";
	self.titleLabel.textColor = [Theming getWhiteColor];
	self.titleLabel.textAlignment = NSTextAlignmentCenter;
	self.titleLabel.font = [UIFont systemFontOfSize:35 weight:UIFontWeightRegular];
	[self.view addSubview:self.titleLabel];

	self.optionalTextLabel = [[UILabel alloc] init];
	self.optionalTextLabel.numberOfLines = 2;
	self.optionalTextLabel.text = @"launcher.status.not-installed".loc;
	self.optionalTextLabel.textColor = [Theming getFooterColor];
	self.optionalTextLabel.textAlignment = NSTextAlignmentCenter;
	self.optionalTextLabel.font = [UIFont systemFontOfSize:16];
	[self.optionalTextLabel setHidden:YES];
	[self.view addSubview:self.optionalTextLabel];

	CGFloat dotSize = 20.0;
	self.patchStatus = [[UIView alloc] initWithFrame:CGRectMake(CGRectGetWidth(self.view.frame) - dotSize - 20.0, 60.0, dotSize, dotSize)];
	self.patchStatus.backgroundColor = [UIColor systemGreenColor];
	self.patchStatus.layer.cornerRadius = dotSize / 2;
	self.patchStatus.layer.masksToBounds = YES;
	[self.view addSubview:self.patchStatus];
	self.patchStatus.userInteractionEnabled = YES;
	UITapGestureRecognizer* pressGR = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showPatchStatusMsg:)];
	[self.patchStatus addGestureRecognizer:pressGR];
	[self updatePatchStatus];

	self.launchButton = [UIButton buttonWithType:UIButtonTypeSystem];
	self.launchButton.layer.cornerRadius = 22.5;
	self.launchButton.titleEdgeInsets = UIEdgeInsetsMake(0, 8, 0, 0);
	self.launchButton.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 8);
	[self.view addSubview:self.launchButton];

	self.settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
	self.settingsButton.backgroundColor = [Theming getDarkColor];
	self.settingsButton.clipsToBounds = YES;
	self.settingsButton.layer.cornerRadius = 22.5;
	[self.settingsButton setImage:[[UIImage systemImageNamed:@"gearshape.fill"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
	[self.settingsButton setTintColor:[Theming getWhiteColor]];
	[self.settingsButton addTarget:self action:@selector(showSettings) forControlEvents:UIControlEventTouchUpInside];
	[self.view addSubview:self.settingsButton];

	self.progressBar = [[ProgressBar alloc] initWithFrame:CGRectMake(self.view.center.x - 140, self.view.center.y + 200, 280, 68)
											 progressText:@"launcher.progress.download.text".loc
										 showCancelButton:YES
													 root:self];
	[self.progressBar setHidden:YES];
	[self.view addSubview:self.progressBar];

	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		if ([RootViewController isLCTweakLoaded]) {
			[Utils showNotice:self title:@"In LiveContainer, please enable \"Launch with JIT\", \"Don't Inject TweakLoader\" & \"Don't Load TweakLoader\", otherwise Geode will "
										 @"not launch properly. JIT-Less mode may NOT work on LiveContainer."];
		} else if (![Utils isSandboxed]) {
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
				if (![Utils getGDDocPath]) {
					[Utils showNotice:self
								title:@"Couldn't find Geometry Dash's documents directory! Please ensure that Geometry Dash is installed, otherwise Geode cannot not install."];
				}
			});
		} else if (!NSClassFromString(@"LCSharedUtils") && [Utils isSandboxed]) {
			int flags;
			csops(getpid(), 0, &flags, sizeof(flags));
			if ((flags & CS_DEBUGGED) != 0) {
				AppLog(@"User tried running launcher with JIT but didn't know they had to press the launch button... Let's warn them about that.");
				if (![[Utils getPrefs] boolForKey:@"DONT_WARN_JIT"]) {
					[Utils showNotice:self title:@"jit.warning".loc];
				}
			}
		}
	});

	NSFileManager* fm = NSFileManager.defaultManager;
	NSURL* gdPath = [[LCPath bundlePath] URLByAppendingPathComponent:[Utils gdBundleName]];
	NSURL* emptyFile = [gdPath URLByAppendingPathComponent:@"Geode"];
	if ([fm fileExistsAtPath:emptyFile.path]) {
		[fm removeItemAtURL:emptyFile error:nil];
	}
}

- (void)viewDidLayoutSubviews {
	[super viewDidLayoutSubviews];
	[self updateState];
}

- (void)verifyGame {
	[VerifyInstall startVerifyGDAuth:self];
}

- (void)showSettings {
	[self updatePatchStatus];
	self.countdown = -1;
	SettingsVC* settings = [[SettingsVC alloc] initWithNibName:nil bundle:nil];
	settings.root = self;
	UINavigationController* navController = [[UINavigationController alloc] initWithRootViewController:settings];
	[self presentViewController:navController animated:YES completion:nil];
}

- (void)fish:(UILongPressGestureRecognizer*)gestureRecognizer {
	if (gestureRecognizer.state != UIGestureRecognizerStateCancelled && !self.hasTappedFish) {
		self.processOfTappedFish = NO;
	}
	if (gestureRecognizer.state == UIGestureRecognizerStateBegan && !self.hasTappedFish) {
		self.processOfTappedFish = YES;
		[self loadFishAnimation];
		[self.impactFeedback impactOccurredWithIntensity:0.25];
		[self.impactFeedback prepare];
		[UIView animateWithDuration:0.5 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{ self.logoImageView.transform = CGAffineTransformMakeRotation(M_PI); }
			completion:^(BOOL finished) {
				if (finished && self.processOfTappedFish) {
					[self.impactFeedback impactOccurredWithIntensity:0.5];
					[self.impactFeedback prepare];
					[UIView animateWithDuration:0.5 delay:0 options:UIViewAnimationOptionCurveEaseOut
						animations:^{ self.logoImageView.transform = CGAffineTransformMakeRotation(M_PI_2); } completion:^(BOOL finished2) {
							if (finished2 && self.processOfTappedFish) {
								self.hasTappedFish = YES;
								self.processOfTappedFish = NO;
								[self.impactFeedback impactOccurredWithIntensity:1.0];
								[self.impactFeedback prepare];

								UIImageView* fishImageView = [[UIImageView alloc] init];
								fishImageView.image = self.cachedFishAnimation;
								fishImageView.contentMode = UIViewContentModeCenter;
								fishImageView.clipsToBounds = YES;
								fishImageView.alpha = 0.f;
								fishImageView.frame = self.logoImageView.frame;
								fishImageView.contentScaleFactor /= 3;

								[self.view addSubview:fishImageView];

								[UIView animateWithDuration:0.5 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
									self.logoImageView.alpha = 0.f;
									fishImageView.alpha = 1.f;
									self.titleLabel.text = @"fish";
								} completion:^(BOOL finished3) {
									if (finished3) {
										self.fishes = [[NSMutableArray alloc] init];
										[self startFishRain];
									}
								}];
							}
						}];
				}
			}];
	}
}

- (void)loadFishAnimation {
}

- (void)startFishRain {
}

- (void)launchGame {
	if (self.launchTimer != nil) {
		[self.launchTimer invalidate];
		self.launchTimer = nil;
	}
	[self.launchButton setEnabled:NO];
	[UIApplication sharedApplication].idleTimerDisabled = YES;

	NSURL* bundlePath = [[LCPath bundlePath] URLByAppendingPathComponent:[Utils gdBundleName]];
	NSString* jumpPath = [bundlePath URLByAppendingPathComponent:@"GeometryJump"].path;
	NSString* origPath = [bundlePath URLByAppendingPathComponent:@"GeometryOriginal"].path;
	NSFileManager* fm = [NSFileManager defaultManager];

	if ([Utils isSandboxed] && ![fm fileExistsAtPath:jumpPath] && ![fm fileExistsAtPath:origPath]) {
		[self.launchButton setEnabled:YES];
		[UIApplication sharedApplication].idleTimerDisabled = NO;
		[Utils showError:self title:@"Бинарник GD не найден. Импортируйте IPA в настройках." error:nil];
		return;
	}

	if ([[Utils getPrefs] boolForKey:@"JITLESS"]) {
		[self signAppWithSafeMode:^(BOOL success, NSString* error) {
			[self.launchButton setEnabled:YES];
			[UIApplication sharedApplication].idleTimerDisabled = NO;
			if (!success) {
				[Utils showError:self title:error ?: @"Ошибка подписи" error:nil];
				return;
			}
			[self launchHelper:YES];
		}];
		return;
	}

	[self launchHelper:NO];
}

- (void)updateGeode {
	[[GeodeInstaller alloc] checkUpdates:self download:YES];
}

- (void)downloadGame {
	if (![Utils isSandboxed]) {
		if (![VerifyInstall verifyGeodeInstalled]) {
			self.optionalTextLabel.text = @"launcher.status.download-geode".loc;
			[[[GeodeInstaller alloc] init] startInstall:self ignoreRoot:NO];
		} else {
			[Utils showNotice:self title:@"launcher.notice.ts.install".loc];
		}
		return;
	}
	if ([self hasLocalGDBundle] && ![VerifyInstall verifyGeodeInstalled]) {
		[self.launchButton setEnabled:NO];
		[UIApplication sharedApplication].idleTimerDisabled = YES;
		self.optionalTextLabel.text = @"launcher.status.download-geode".loc;
		[[[GeodeInstaller alloc] init] startInstall:self ignoreRoot:NO];
		return;
	}
	if (![VerifyInstall verifyGDAuthenticity]) {
		[Utils showError:self title:@"launcher.status.not-verified".loc error:nil];
		return;
	}
	[self.launchButton setEnabled:NO];
	[UIApplication sharedApplication].idleTimerDisabled = YES;
	if ([VerifyInstall verifyGDInstalled] && ![VerifyInstall verifyGeodeInstalled]) {
		[[[GeodeInstaller alloc] init] startInstall:self ignoreRoot:NO];
	} else {
		if (LOCAL_BUILD == 1) {
			AppLog(@"Downloading locally");
			NSURL* localURL = [NSURL URLWithString:@LOCAL_URL];
			if (!localURL || !localURL.scheme) {
				[self.progressBar setHidden:YES];
				[self.launchButton setEnabled:YES];
				[UIApplication sharedApplication].idleTimerDisabled = NO;
				[self updateState];
				AppLog(@"Invalid LOCAL_URL: %s", LOCAL_URL);
				[Utils showError:self title:@"launcher.error.req-failed".loc error:nil];
				return;
			}
			NSURLSession* session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration] delegate:self delegateQueue:nil];
			downloadTask = [session downloadTaskWithURL:localURL];
			[downloadTask resume];
			return;
		}
		NSData* b64Data = [[NSData alloc] initWithBase64EncodedString:@"__KEY_PART2__" options:0];
		NSString* b64 = b64Data ? [[NSString alloc] initWithData:b64Data encoding:NSUTF8StringEncoding] : nil;
		NSURL* keyURL = (b64.length > 0) ? [NSURL URLWithString:b64] : nil;
		if (!keyURL || !keyURL.scheme) {
			[self.progressBar setHidden:YES];
			[self.launchButton setEnabled:YES];
			[UIApplication sharedApplication].idleTimerDisabled = NO;
			[self updateState];
			AppLog(@"Invalid or empty download key URL (placeholder not replaced).");
			[Utils showNotice:self title:@"В локальной сборке нет ключа загрузки. Импортируйте IPA через настройки."];
			[self showSettings];
			return;
		}
		[self.progressBar setHidden:NO];
		NSURLRequest* request2 = [NSURLRequest requestWithURL:keyURL];
		NSURLSession* session2 = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]];
		NSURLSessionDataTask* dataTask = [session2 dataTaskWithRequest:request2 completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
			if (error) {
				return dispatch_async(dispatch_get_main_queue(), ^{
					[Utils showError:self title:@"launcher.error.req-failed".loc error:error];
					[self updateState];
					AppLog(@"Error during request: %@", error);
				});
			}
			if (data) {
				NSString* keyData = [[NSString stringWithFormat:@"%@__KEY_PART1__", [[NSString alloc] initWithData:data
																										  encoding:NSUTF8StringEncoding]] stringByReplacingOccurrencesOfString:@"\n"
																																									withString:@""];
				NSString* eStr = @"__DOWNLOAD_LINK__";
				NSData* dataToDecrypt = [[NSData alloc] initWithBase64EncodedString:eStr options:0];
				NSString* decoded = [[NSString alloc] initWithData:[Utils decryptData:dataToDecrypt withKey:keyData] encoding:NSUTF8StringEncoding];

				NSData* decodedb64Data = [[NSData alloc] initWithBase64EncodedString:decoded options:0];
				if (!decodedb64Data) {
					dispatch_async(dispatch_get_main_queue(), ^{
						[Utils showError:self title:@"launcher.error.req-failed".loc error:nil];
						[self updateState];
						AppLog(@"Error during decoding, data is invalid.");
					});
					return;
				}
				NSString* decb64 = [[NSString alloc] initWithData:decodedb64Data encoding:NSUTF8StringEncoding];
				NSURL* downloadURL = (decb64.length > 0) ? [NSURL URLWithString:decb64] : nil;
				if (!downloadURL || !downloadURL.scheme) {
					dispatch_async(dispatch_get_main_queue(), ^{
						[self.progressBar setHidden:YES];
						[Utils showError:self title:@"launcher.error.req-failed".loc error:nil];
						[self updateState];
						AppLog(@"Decoded download URL is invalid or empty.");
					});
					return;
				}
				dispatch_async(dispatch_get_main_queue(), ^{
					NSURLSession* session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration] delegate:self delegateQueue:nil];
					downloadTask = [session downloadTaskWithURL:downloadURL];
					[downloadTask resume];
				});
			} else {
				dispatch_async(dispatch_get_main_queue(), ^{
					[Utils showError:self title:@"launcher.error.req-failed".loc error:nil];
					[self updateState];
					AppLog(@"Error during request, data is invalid.");
				});
			}
		}];
		[dataTask resume];
	}
}

- (void)cancelDownload {
	if (downloadTask) {
		[downloadTask cancel];
		downloadTask = nil;
	}
	[self.progressBar setHidden:YES];
	[self.launchButton setEnabled:YES];
	[UIApplication sharedApplication].idleTimerDisabled = NO;
	[self updateState];
}

- (void)signApp:(BOOL)force completionHandler:(void (^)(BOOL success, NSString* error))completionHandler {
	if (completionHandler) {
		completionHandler(NO, @"signApp is not available in this build.");
	}
}

- (void)signAppWithSafeMode:(void (^)(BOOL success, NSString* error))completionHandler {
	NSURL* bundlePath = [[LCPath bundlePath] URLByAppendingPathComponent:[Utils gdBundleName]];
	if ([[Utils getPrefs] boolForKey:@"JITLESS"]) {
		[Patcher patchGDBinary:[bundlePath URLByAppendingPathComponent:@"GeometryOriginal"] to:[bundlePath URLByAppendingPathComponent:@"GeometryJump"] withHandlerAddress:0xa4c000
						 force:NO
				  withSafeMode:YES
			  withEntitlements:NO completionHandler:^(BOOL success, NSString* error) {
				  dispatch_async(dispatch_get_main_queue(), ^{
					  if (success) {
						  if (![[Utils getPrefs] boolForKey:@"JITLESS"])
							  return completionHandler(YES, nil);
						  BOOL force = NO;
						  if ([error isEqualToString:@"force"]) {
							  AppLog(@"Signing is forced!");
							  force = YES;
						  }
						  self.optionalTextLabel.text = @"launcher.status.signing".loc;
						  if ([LCUtils certificateData]) {
							  [LCUtils validateCertificate:^(int status, NSDate* expirationDate, NSString* errorC) {
								  if (errorC) {
									  return completionHandler(NO, [NSString stringWithFormat:@"launcher.error.sign.invalidcert".loc, errorC]);
								  }
								  if (status != 0) {
									  return completionHandler(NO, @"launcher.error.sign.invalidcert2".loc);
								  }
								  LCAppInfo* app = [[LCAppInfo alloc] initWithBundlePath:[[LCPath bundlePath] URLByAppendingPathComponent:@"com.robtop.geometryjump.app"].path];
								  [app patchExecAndSignIfNeedWithCompletionHandler:^(BOOL signSuccess, NSString* signError) {
									  if (signError)
										  return completionHandler(NO, signError);
									  [LCUtils signTweaks:[LCPath tweakPath] force:force progressHandler:^(NSProgress* progress) {} completion:^(NSError* error) {
										  if (error != nil) {
											  AppLog(@"Detailed error for signing tweaks: %@", error);
											  return completionHandler(NO, @"Couldn't sign tweaks. Please make sure that you imported a certificate in settings.");
										  }
										  completionHandler(YES, nil);
									  }];
								  } progressHandler:^(NSProgress* signProgress) {} forceSign:force blockMainThread:YES];
							  }];
						  } else {
							  return completionHandler(NO, @"No certificate found. Please go to settings to import a certificate.");
						  }
					  } else {
						  completionHandler(NO, error);
					  }
				  });
			  }];
	} else if ([[Utils getPrefs] integerForKey:@"FORCE_CERT_JIT"]) {
		[Utils copyOrigBinary:^(BOOL success, NSString* error) {
			dispatch_async(dispatch_get_main_queue(), ^{
				if (success) {
					self.optionalTextLabel.text = @"launcher.status.signing".loc;
					if ([LCUtils certificateData]) {
						[LCUtils validateCertificate:^(int status, NSDate* expirationDate, NSString* errorC) {
							if (errorC) {
								return completionHandler(NO, [NSString stringWithFormat:@"launcher.error.sign.invalidcert".loc, errorC]);
							}
							if (status != 0) {
								return completionHandler(NO, @"launcher.error.sign.invalidcert2".loc);
							}
							LCAppInfo* app = [[LCAppInfo alloc] initWithBundlePath:[[LCPath bundlePath] URLByAppendingPathComponent:@"com.robtop.geometryjump.app"].path];
							[Patcher patchGeode:^(BOOL success, NSString* error) {
								AppLog(@"Patched Geode (Success: %@, Error: %@)", (success) ? @"YES" : @"NO", error);
								[app patchExecAndSignIfNeedWithCompletionHandler:^(BOOL signSuccess, NSString* signError) {
									if (signError)
										return completionHandler(NO, signError);
									[LCUtils signTweaks:[LCPath tweakPath] force:NO progressHandler:^(NSProgress* progress) {} completion:^(NSError* error) {
										if (error != nil) {
											AppLog(@"Detailed error for signing tweaks: %@", error);
											return completionHandler(NO, @"Couldn't sign tweaks. Please make sure that you imported a certificate in settings.");
										}
										completionHandler(YES, nil);
									}];
								} progressHandler:^(NSProgress* signProgress) {} forceSign:NO blockMainThread:YES];
							}];
						}];
					} else {
						return completionHandler(NO, @"No certificate found. Please go to settings to import a certificate.");
					}
				} else {
					completionHandler(NO, error);
				}
			});
		}];
	} else if (@available(iOS 26.0, *)) {
		[Utils copyOrigBinary:^(BOOL success, NSString* error) {
			dispatch_async(dispatch_get_main_queue(), ^{
				if (success) {
					self.optionalTextLabel.text = @"launcher.status.signing".loc;
					if (completionHandler) {
						completionHandler(YES, nil);
					}
				} else if (completionHandler) {
					completionHandler(NO, error);
				}
			});
		}];
	} else {
		if (completionHandler) {
			completionHandler(NO, @"Unsupported iOS configuration");
		}
	}
}

- (BOOL)bundleIPAWithPatch:(BOOL)safeMode withLaunch:(BOOL)launch {
	return NO;
}

- (void)launchHelper2:(BOOL)safeMode patchCheck:(BOOL)patchCheck {
	AppLog(@"launchHelper2 called (safeMode=%d, patchCheck=%d)", safeMode, patchCheck);
}

- (void)launchHelper:(BOOL)safeMode {
	AppLog(@"launchHelper called (safeMode=%d)", safeMode);
	[self.launchButton setEnabled:YES];
	[UIApplication sharedApplication].idleTimerDisabled = NO;
	[Utils showNotice:self title:@"Проверки и подпись прошли, но гостевой запуск в этом форке пуст — проверьте src/main.m."];
}

- (void)URLSession:(NSURLSession*)session downloadTask:(NSURLSessionDownloadTask*)task didFinishDownloadingToURL:(NSURL*)location {
	dispatch_async(dispatch_get_main_queue(), ^{
		[self.progressBar setHidden:YES];
		[self.launchButton setEnabled:YES];
		[UIApplication sharedApplication].idleTimerDisabled = NO;
		[self updateState];
	});
}

@end
