#include "macos_window_menu.h"

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(__APPLE__) && !TARGET_OS_IPHONE

#import <AppKit/AppKit.h>

namespace {

static bool gInstalled = false;
static bool gSyncing = false;
static NSMenu *gWindowsMenu = nil;
static NSMenuItem *gWindowMenuItem = nil;
static NSMutableArray *gObserverTokens = nil;

void ensureNativeWindowMenuCreated()
{
    if (gWindowsMenu != nil && gWindowMenuItem != nil)
        return;

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Window"];

    NSMenuItem *minimizeItem = [[NSMenuItem alloc] initWithTitle:@"Minimize"
                                                          action:@selector(performMiniaturize:)
                                                   keyEquivalent:@"m"];
    [minimizeItem setKeyEquivalentModifierMask:NSEventModifierFlagCommand];
    [menu addItem:minimizeItem];

    NSMenuItem *zoomItem = [[NSMenuItem alloc] initWithTitle:@"Zoom"
                                                      action:@selector(performZoom:)
                                               keyEquivalent:@""];
    [menu addItem:zoomItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *bringAllItem = [[NSMenuItem alloc] initWithTitle:@"Bring All to Front"
                                                          action:@selector(arrangeInFront:)
                                                   keyEquivalent:@""];
    [menu addItem:bringAllItem];

    NSMenuItem *topItem = [[NSMenuItem alloc] initWithTitle:@"Window"
                                                     action:nil
                                              keyEquivalent:@""];
    [topItem setSubmenu:menu];

    gWindowsMenu = menu;
    gWindowMenuItem = topItem;
}

NSMenu *findHelpSubmenu(NSMenu *mainMenu)
{
    const NSInteger count = [mainMenu numberOfItems];
    for (NSInteger i = 0; i < count; ++i) {
        NSMenuItem *item = [mainMenu itemAtIndex:i];
        if (item == gWindowMenuItem)
            continue;
        NSMenu *sub = [item submenu];
        NSString *title = sub ? [sub title] : [item title];
        if ([title isEqualToString:@"Help"])
            return sub;
    }
    return nil;
}

NSInteger targetInsertIndex(NSMenu *mainMenu)
{
    const NSInteger count = [mainMenu numberOfItems];
    for (NSInteger i = 0; i < count; ++i) {
        NSMenuItem *item = [mainMenu itemAtIndex:i];
        if (item == gWindowMenuItem)
            continue;
        NSMenu *sub = [item submenu];
        NSString *title = sub ? [sub title] : [item title];
        if ([title isEqualToString:@"Help"])
            return i;
    }
    return count;
}

void syncNativeWindowMenu()
{
    if (NSApp == nil || gSyncing)
        return;

    gSyncing = true;
    @autoreleasepool {
        ensureNativeWindowMenuCreated();

        NSMenu *mainMenu = [NSApp mainMenu];
        if (mainMenu != nil && [mainMenu numberOfItems] > 0) {
            NSMenu *currentParent = [gWindowMenuItem menu];
            if (currentParent != nil && currentParent != mainMenu)
                [currentParent removeItem:gWindowMenuItem];

            const NSInteger desiredIndex = targetInsertIndex(mainMenu);
            if ([gWindowMenuItem menu] != mainMenu) {
                [mainMenu insertItem:gWindowMenuItem atIndex:desiredIndex];
            } else {
                const NSInteger currentIndex = [mainMenu indexOfItem:gWindowMenuItem];
                const NSInteger adjustedTarget =
                    (currentIndex < desiredIndex) ? (desiredIndex - 1) : desiredIndex;
                if (currentIndex != adjustedTarget) {
                    [mainMenu removeItem:gWindowMenuItem];
                    [mainMenu insertItem:gWindowMenuItem atIndex:adjustedTarget];
                }
            }

            if ([NSApp windowsMenu] != gWindowsMenu)
                [NSApp setWindowsMenu:gWindowsMenu];

            NSMenu *helpMenu = findHelpSubmenu(mainMenu);
            if (helpMenu != nil && [NSApp helpMenu] != helpMenu)
                [NSApp setHelpMenu:helpMenu];
        }
    }
    gSyncing = false;
}

void scheduleDeferredSync()
{
    dispatch_async(dispatch_get_main_queue(), ^{
        syncNativeWindowMenu();
    });
}

} // namespace

extern "C" void macos_install_window_menu(void)
{
    if (gInstalled)
        return;
    gInstalled = true;

    @autoreleasepool {
        ensureNativeWindowMenuCreated();
        gObserverTokens = [[NSMutableArray alloc] init];

        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        NSArray<NSNotificationName> *names = @[
            NSApplicationDidFinishLaunchingNotification,
            NSApplicationDidBecomeActiveNotification,
            NSWindowDidBecomeKeyNotification,
            NSWindowDidBecomeMainNotification,
            NSWindowDidMiniaturizeNotification,
            NSWindowDidDeminiaturizeNotification,
            NSWindowWillCloseNotification,
        ];
        for (NSNotificationName name in names) {
            id token = [center addObserverForName:name
                                           object:nil
                                            queue:[NSOperationQueue mainQueue]
                                       usingBlock:^(NSNotification *) {
                                           syncNativeWindowMenu();
                                           scheduleDeferredSync();
                                       }];
            if (token != nil)
                [gObserverTokens addObject:token];
        }
    }

    syncNativeWindowMenu();
    scheduleDeferredSync();
}

#else

extern "C" void macos_install_window_menu(void) {}

#endif
