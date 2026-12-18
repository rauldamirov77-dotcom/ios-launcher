#import "GeodeInstaller.h"
#import "LCUtils/LCAppInfo.h"
#import "LCUtils/LCAppModel.h"
#import "LCUtils/LCUtils.h"
#import "LCUtils/Shared.h"
#import "LCUtils/unarchive.h"
#import "Utils.h"
#import "VerifyInstall.h"
#import "components/LogUtils.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

BOOL hasDoneUpdate = NO;

@implementation VerifyInstall

+ (BOOL)verifyGDAuthenticity {
	if (![Utils isSandboxed])
		return YES;
	return [[Utils getPrefs] boolForKey:@"GDVerified"];
}

+ (BOOL)canLaunchAppWithBundleID:(NSString*)bundleID {
	Class LSApplicationWorkspace_class = objc_getClass("LSApplicationWorkspace");
	if (!LSApplicationWorkspace_class)
		return NO;
	id workspace = [LSApplicationWorkspace_class performSelector:@selector(defaultWorkspace)];
	if (!workspace)
		return NO;
	SEL selector = NSSelectorFromString(@"openApplicationWithBundleID:");
	if (![workspace respondsToSelector:selector])
		return NO;
	NSInvocation* invocation = [NSInvocation invocationWithMethodSignature:[workspace methodSignatureForSelector:selector]];
	[invocation setTarget:workspace];
	[invocation setSelector:selector];
	[invocation setArgument:&bundleID atIndex:2];
	[invocation invoke];
	[NSThread sleepForTimeInterval:1.0];
	return YES;
}

+ (void)startVerifyGDAuth:(RootViewController*)root {
	UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"launcher.verify-gd.title".loc
																  message:@"launcher.verify-gd.msg".loc
														   preferredStyle:UIAlertControllerStyleAlert];

	UIAlertAction* launchAction = [UIAlertAction actionWithTitle:@"common.ok".loc
														   style:UIAlertActionStyleDefault
														 handler:^(UIAlertAction* _Nonnull action) {
		BOOL canLaunch = [VerifyInstall canLaunchAppWithBundleID:@"com.robtop.geometryjump"];
		if (!canLaunch) {
			UIAlertController* resultAlert = [UIAlertController alertControllerWithTitle:@"Error"
																				 message:@"launcher.verify-gd.error".loc
																		  preferredStyle:UIAlertControllerStyleAlert];
			UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"common.ok".loc style:UIAlertActionStyleDefault handler:nil];
			[resultAlert addAction:okAction];
			[root presentViewController:resultAlert animated:YES completion:nil];
			return;
		}
		NSUserDefaults* prefs = [Utils getPrefs];
		[prefs setBool:YES forKey:@"UPDATE_AUTOMATICALLY"];
		[prefs setBool:YES forKey:@"GDVerified"];
		[prefs synchronize];
		[root updateState];
	}];

	UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"common.cancel".loc style:UIAlertActionStyleCancel handler:nil];
	[alert addAction:launchAction];
	[alert addAction:cancelAction];
	[root presentViewController:alert animated:YES completion:nil];
}

+ (BOOL)verifyGDInstalled {
	BOOL res = NO;
	if (![Utils isSandboxed])
		return YES;
	NSString* path = [[LCPath bundlePath] URLByAppendingPathComponent:[Utils gdBundleName] isDirectory:YES].path;
	if ([[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&res]) {
		if ([[Utils getPrefs] boolForKey:@"GDNeedsUpdate"])
			return NO;
		return res;
	}
	return NO;
}

+ (void)startGDInstall:(RootViewController*)root url:(NSURL*)url {
	@autoreleasepool {
		[[Utils getPrefs] setBool:NO forKey:@"GDNeedsUpdate"];
		[[Utils getPrefs] setObject:@"NO" forKey:@"PATCH_CHECKSUM"];

		NSFileManager* fm = [NSFileManager defaultManager];
		[fm removeItemAtURL:[[LCPath bundlePath] URLByAppendingPathComponent:[Utils gdBundleName]] error:nil];
		[fm createDirectoryAtURL:[LCPath bundlePath] withIntermediateDirectories:YES attributes:nil error:nil];
		NSURL* payloadPath = [[fm temporaryDirectory] URLByAppendingPathComponent:@"Payload"];
		NSError* error = nil;
		if ([fm fileExistsAtPath:[payloadPath path]]) {
			[fm removeItemAtURL:payloadPath error:&error];
			if (error) {
				[root updateState];
				return AppLog(@"Error removing item from payload: %@", error);
			}
		}

		dispatch_async(dispatch_get_main_queue(), ^{
			[root barProgress:0];
			[NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer* _Nonnull timer) {
				dispatch_async(dispatch_get_main_queue(), ^{
					if (getProgress() < 100) {
						[root barProgress:getProgress()];
					} else {
						[root progressVisibility:YES];
						[timer invalidate];
					}
				});
			}];
		});

		[Utils decompress:url.path extractionPath:[[fm temporaryDirectory] path] completion:^(int decompError) {
			if (decompError != 0) {
				return dispatch_async(dispatch_get_main_queue(), ^{
					[root updateState];
					[Utils showError:root
							   title:[NSString stringWithFormat:
												   @"Decompressing IPA failed. (Outdated launcher or incomplete download?)\nStatus Code: %d\nView app logs for more information.",
												   decompError]
							   error:nil];
					AppLog(@"Error trying to decompress IPA (Code %d)", decompError);
				});
			}

			NSError* err = nil;
			NSArray<NSString*>* payloadContents = [fm contentsOfDirectoryAtPath:payloadPath.path error:&err];
			if (err) {
				return dispatch_async(dispatch_get_main_queue(), ^{
					[Utils showError:root title:@"Retrieving contents failed" error:err];
					[root updateState];
					AppLog(@"Error retrieving contents of directory: %@", err);
				});
			}

			NSString* appBundleName = nil;
			for (NSString* fileName in payloadContents) {
				if ([fileName hasSuffix:@".app"]) {
					appBundleName = fileName;
					break;
				}
			}
			if (!appBundleName) {
				return dispatch_async(dispatch_get_main_queue(), ^{
					[root updateState];
					AppLog(@"No .app bundle found in Payload");
				});
			}

			NSURL* appFolderPath = [payloadPath URLByAppendingPathComponent:appBundleName];
			LCAppInfo* newAppInfo = [[LCAppInfo alloc] initWithBundlePath:appFolderPath.path];
			NSString* appRelativePath = [NSString stringWithFormat:@"%@.app", [newAppInfo bundleIdentifier]];
			NSURL* outputFolder = [[LCPath bundlePath] URLByAppendingPathComponent:appRelativePath];
			LCAppModel* appToReplace = nil;
			SharedModel* sharedModel = [[SharedModel alloc] init];

			NSArray<LCAppModel*>* sameBundleIdApp = [sharedModel.apps filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LCAppModel* app, NSDictionary* bindings) {
				return [app.appInfo.bundleIdentifier isEqualToString:newAppInfo.bundleIdentifier];
			}]];
			if (sameBundleIdApp.count == 0) {
				sameBundleIdApp = [sharedModel.hiddenApps filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LCAppModel* app, NSDictionary* bindings) {
					return [app.appInfo.bundleIdentifier isEqualToString:newAppInfo.bundleIdentifier];
				}]];
			}

			if ([fm fileExistsAtPath:outputFolder.path] || sameBundleIdApp.count > 0) {
				appRelativePath = [NSString stringWithFormat:@"%@_%ld.app", [newAppInfo bundleIdentifier], (long)CFAbsoluteTimeGetCurrent()];
				outputFolder = [LCPath.bundlePath URLByAppendingPathComponent:appRelativePath];
				if (![fm removeItemAtURL:outputFolder error:&err]) {
					AppLog(@"Error removing item: %@", err);
				}
			}

			[fm moveItemAtURL:appFolderPath toURL:outputFolder error:&err];
			if (err) {
				return dispatch_async(dispatch_get_main_queue(), ^{
					[Utils showError:root title:@"Moving items failed" error:err];
					[root updateState];
					AppLog(@"Error moving item from url: %@", err);
				});
			}

			LCAppInfo* finalNewApp = [[LCAppInfo alloc] initWithBundlePath:outputFolder.path];
			if (finalNewApp == nil) {
				return dispatch_async(dispatch_get_main_queue(), ^{
					[root updateState];
					AppLog(@"Error getting new app from LCAppInfo");
				});
			}
			finalNewApp.relativeBundlePath = appRelativePath;

			[finalNewApp patchExecAndSignIfNeedWithCompletionHandler:^(BOOL success, NSString* errorInfo) {
				dispatch_async(dispatch_get_main_queue(), ^{
					if (![VerifyInstall verifyGeodeInstalled]) {
						root.optionalTextLabel.text = @"launcher.status.download-geode".loc;
						[[[GeodeInstaller alloc] init] startInstall:root ignoreRoot:NO];
					} else {
						[root progressVisibility:YES];
						[root updateState];
					}
				});
				if (success) {
					LCAppModel* newAppModel = [[LCAppModel alloc] initWithAppInfo:finalNewApp delegate:nil];
					if (newAppModel) {
						if (appToReplace != nil) {
							finalNewApp.autoSaveDisabled = YES;
							finalNewApp.isShared = appToReplace.appInfo.isShared;
							finalNewApp.doSymlinkInbox = appToReplace.appInfo.doSymlinkInbox;
							finalNewApp.dataUUID = appToReplace.appInfo.dataUUID;
							finalNewApp.autoSaveDisabled = NO;

							[sharedModel.apps removeObject:appToReplace];
							[sharedModel.apps addObject:newAppModel];
						} else {
							[sharedModel.apps addObject:newAppModel];
						}
					}
				} else {
					AppLog(@"error with signing: %@", errorInfo);
				}
			} progressHandler:^(NSProgress* signProgress) {
			} forceSign:NO blockMainThread:YES];
		}];
	}
}

+ (BOOL)verifyGeodeInstalled {
	if (![Utils isSandboxed]) {
		NSString* applicationSupportDirectory = [[Utils getGDDocPath] stringByAppendingString:@"Library/Application Support"];
		if (applicationSupportDirectory != nil) {
			return [[NSFileManager defaultManager] fileExistsAtPath:[applicationSupportDirectory stringByAppendingString:@"/GeometryDash/game/geode/Geode.ios.dylib"]];
		}
		return NO;
	}
	return [[NSFileManager defaultManager] fileExistsAtPath:[[LCPath tweakPath] URLByAppendingPathComponent:@"Geode.ios.dylib"].path];
}

+ (BOOL)verifyAll {
	if (!hasDoneUpdate && [[Utils getPrefs] boolForKey:@"UPDATE_AUTOMATICALLY"]) {
		hasDoneUpdate = YES;
		return NO;
	}
	return [VerifyInstall verifyGDInstalled] && [VerifyInstall verifyGeodeInstalled];
}

@end
