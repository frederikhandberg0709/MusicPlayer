#import "ios_document_picker.h"

#import <Foundation/Foundation.h>
#import <TargetConditionals.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString* const kBookmarksDefaultsKey = @"MusicPlayer.SecurityScopedBookmarks.v1";

static NSMutableArray<NSURL*>* active_scoped_urls(void) {
    static NSMutableArray<NSURL*>* urls = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        urls = [[NSMutableArray alloc] init];
    });
    return urls;
}

static void retain_and_access_url(NSURL* url, BOOL persistBookmark) {
    if (!url) return;

    [url startAccessingSecurityScopedResource];

    @synchronized(active_scoped_urls()) {
        if (![active_scoped_urls() containsObject:url]) {
            [active_scoped_urls() addObject:url];
        }
    }

    if (persistBookmark) {
        NSError* error = nil;
        NSData* bookmark = [url bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
                         includingResourceValuesForKeys:nil
                                          relativeToURL:nil
                                                  error:&error];
        if (bookmark && url.path.length > 0) {
            NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
            NSDictionary<NSString*, NSData*>* existing = [defaults dictionaryForKey:kBookmarksDefaultsKey];
            NSMutableDictionary<NSString*, NSData*>* updated = existing
                ? [existing mutableCopy]
                : [[NSMutableDictionary alloc] init];
            updated[url.path] = bookmark;
            [defaults setObject:updated forKey:kBookmarksDefaultsKey];
            [defaults synchronize];
        }
    }
}

static UIViewController* find_top_view_controller(void) {
    UIWindow* keyWindow = nil;
    for (UIScene* scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene* windowScene = (UIWindowScene*)scene;
        for (UIWindow* w in windowScene.windows) {
            if (w.isKeyWindow) {
                keyWindow = w;
                break;
            }
        }
        if (!keyWindow && windowScene.windows.count > 0 &&
            scene.activationState == UISceneActivationStateForegroundActive) {
            keyWindow = windowScene.windows.firstObject;
        }
        if (keyWindow) break;
    }
    UIViewController* vc = keyWindow.rootViewController;
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

@interface MusicPlayerDocumentPickerDelegate : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, assign) IosDocumentPickedCallback callback;
@property (nonatomic, assign) void* userData;
@property (nonatomic, assign) BOOL isFolder;
@end

static MusicPlayerDocumentPickerDelegate* g_active_delegate = nil;

@implementation MusicPlayerDocumentPickerDelegate

- (void)documentPicker:(UIDocumentPickerViewController*)controller
    didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
    (void)controller;
    NSURL* url = urls.firstObject;
    if (url) {
        retain_and_access_url(url, self.isFolder);
        NSString* path = url.path;
        if (path.length > 0 && self.callback) {
            self.callback(path.UTF8String, self.isFolder ? 1 : 0, self.userData);
        }
    }
    g_active_delegate = nil;
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller {
    (void)controller;
    g_active_delegate = nil;
}

@end

extern "C" void ios_restore_security_scoped_bookmarks(void) {
    @autoreleasepool {
        NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
        NSDictionary<NSString*, NSData*>* saved = [defaults dictionaryForKey:kBookmarksDefaultsKey];
        if (!saved || saved.count == 0) return;

        NSMutableDictionary<NSString*, NSData*>* refreshed = [saved mutableCopy];
        BOOL changed = NO;

        for (NSString* key in saved) {
            NSData* data = saved[key];
            if (![data isKindOfClass:[NSData class]]) continue;
            BOOL stale = NO;
            NSError* error = nil;
            NSURL* url = [NSURL URLByResolvingBookmarkData:data
                                                   options:NSURLBookmarkResolutionWithoutUI
                                             relativeToURL:nil
                                       bookmarkDataIsStale:&stale
                                                     error:&error];
            if (!url) continue;
            retain_and_access_url(url, NO);
            if (stale) {
                NSData* newData = [url bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark
                                includingResourceValuesForKeys:nil
                                                 relativeToURL:nil
                                                         error:nil];
                if (newData) {
                    refreshed[key] = newData;
                    changed = YES;
                }
            }
        }

        if (changed) {
            [defaults setObject:refreshed forKey:kBookmarksDefaultsKey];
            [defaults synchronize];
        }
    }
}

static void present_picker_on_main(NSArray<UTType*>* types,
                                   BOOL isFolder,
                                   IosDocumentPickedCallback callback,
                                   void* user_data) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController* presenter = find_top_view_controller();
        if (!presenter) return;

        UIDocumentPickerViewController* picker =
            [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types
                                                                        asCopy:NO];
        picker.allowsMultipleSelection = NO;

        MusicPlayerDocumentPickerDelegate* delegate = [[MusicPlayerDocumentPickerDelegate alloc] init];
        delegate.callback = callback;
        delegate.userData = user_data;
        delegate.isFolder = isFolder;
        g_active_delegate = delegate;
        picker.delegate = delegate;

        [presenter presentViewController:picker animated:YES completion:nil];
    });
}

extern "C" void ios_present_folder_picker(IosDocumentPickedCallback callback, void* user_data) {
    @autoreleasepool {
        present_picker_on_main(@[UTTypeFolder], YES, callback, user_data);
    }
}

extern "C" void ios_present_audio_file_picker(IosDocumentPickedCallback callback, void* user_data) {
    @autoreleasepool {
        present_picker_on_main(@[UTTypeAudio], NO, callback, user_data);
    }
}

extern "C" void ios_trigger_haptic_impact(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIImpactFeedbackGenerator* generator =
            [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [generator prepare];
        [generator impactOccurred];
    });
}

#else

extern "C" void ios_restore_security_scoped_bookmarks(void) {}
extern "C" void ios_present_folder_picker(IosDocumentPickedCallback callback, void* user_data) {
    (void)callback;
    (void)user_data;
}
extern "C" void ios_present_audio_file_picker(IosDocumentPickedCallback callback, void* user_data) {
    (void)callback;
    (void)user_data;
}
extern "C" void ios_trigger_haptic_impact(void) {}

#endif
