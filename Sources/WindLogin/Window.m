#import <AppKit/AppKit.h>

// WindPy creates its own Qt/NSWindow from a command-line child process.
// Bring that window into the current Space only for an explicit login.
void FourierPresentWindLogin(void) {
    NSApplication *app = NSApplication.sharedApplication;
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSString *priorName = NSProcessInfo.processInfo.processName;
    if ([priorName hasPrefix:@"python"]) {
        NSProcessInfo.processInfo.processName = @"Fourier · Wind 登录";
    }
    __block NSUInteger attempts = 0;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) {
        if (++attempts > 120) { [t invalidate]; return; }
        for (NSWindow *window in app.windows) {
            if (!window.isVisible || window.frame.size.width < 200 || window.frame.size.height < 100) continue;
            window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
            window.level = NSModalPanelWindowLevel;
            if (NSScreen.mainScreen) [window center];
            [app activateIgnoringOtherApps:YES];
            [window makeKeyAndOrderFront:nil];
            [window orderFrontRegardless];
            if (window.isKeyWindow && app.isActive) [t invalidate];
            break;
        }
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}
