// The program inside every phone app that Phone Mirror adds to the Mac ("Add to Mac").
//
// A click on it hands Phone Mirror the small document that lies next to it, and ends. The document holds nothing but
// a random number that Phone Mirror gave this launcher; Phone Mirror knows which app belongs to it. This program
// doesn't talk to the phone, doesn't use the network, takes no orders and doesn't stay in the background.
//
// build.sh compiles it into Phone Mirror.app/Contents/Helpers/phone-app; DockApps.swift copies it into the launchers.
#import <AppKit/AppKit.h>

static NSString *const appID = @"in.phonemirror.app";

static NSURL *findPhoneMirror(void) {
    // The copy that is running; the one that made this launcher; any other copy macOS knows of.
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:appID]) {
        if (app.bundleURL) return app.bundleURL;
    }
    id path = [NSBundle.mainBundle objectForInfoDictionaryKey:@"PMAppPath"];
    if ([path isKindOfClass:NSString.class]) {
        NSURL *app = [NSURL fileURLWithPath:path isDirectory:YES];
        if ([[NSBundle bundleWithURL:app].bundleIdentifier isEqualToString:appID]) return app;
    }
    return [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:appID];
}

static int say(NSString *title, NSString *text) {
    [NSApplication sharedApplication];
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = text;
    [alert runModal];
    return 1;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSURL *document = [NSBundle.mainBundle URLForResource:@"open" withExtension:@"phoneapp"];
        NSURL *app = findPhoneMirror();
        if (argc == 2 && strcmp(argv[1], "--print") == 0) { // says what it would do; for tests
            printf("%s\n%s\n", document.path.UTF8String ?: "-", app.path.UTF8String ?: "-");
            return 0;
        }
        if (!document) return say(@"This phone app is damaged.", @"Move it to the Trash, then add the app again in Phone Mirror.");
        if (!app) return say(@"Phone Mirror isn’t on this Mac.", @"This app opens through Phone Mirror. Put Phone Mirror back into your Applications folder, then try again.");

        NSWorkspaceOpenConfiguration *how = [NSWorkspaceOpenConfiguration configuration];
        how.addsToRecentItems = NO;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSError *problem = nil;
        [NSWorkspace.sharedWorkspace openURLs:@[document] withApplicationAtURL:app configuration:how
                            completionHandler:^(NSRunningApplication *opened, NSError *error) {
            problem = error;
            dispatch_semaphore_signal(done);
        }];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
        return problem ? say(@"Phone Mirror didn’t open.", problem.localizedDescription) : 0;
    }
}
