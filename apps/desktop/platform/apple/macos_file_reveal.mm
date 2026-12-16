#include "macos_file_reveal.h"

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(__APPLE__) && !TARGET_OS_IPHONE

#import <AppKit/AppKit.h>

bool macos_reveal_in_finder(const char *utf8_path)
{
    if (utf8_path == nullptr || utf8_path[0] == '\0')
        return false;

    @autoreleasepool {
        NSString *path = [NSString stringWithUTF8String:utf8_path];
        if (path == nil || ![[NSFileManager defaultManager] fileExistsAtPath:path])
            return false;

        NSURL *url = [NSURL fileURLWithPath:path];
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[ url ]];
        return true;
    }
}

#else

bool macos_reveal_in_finder(const char *)
{
    return false;
}

#endif
