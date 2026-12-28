// macOS side of Panemia: window access, menu bar, and an event queue that main.blood drains.
// Coordinates are global with a top-left origin, as the Accessibility API uses.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <ServiceManagement/ServiceManagement.h>

extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *out);

static NSMutableArray<NSString *> *queue;
static NSMutableDictionary<NSNumber *, id> *observers; // pid -> AXObserver
static NSMutableDictionary<NSNumber *, id> *elements;  // window id -> AXUIElement, from the last pan_windows
static NSMenuItem *appItem, *spotItem, *tileItem, *floatItem;
static NSStatusItem *statusItem;

static void push(NSString *event) {
    if ([queue containsObject:event]) return;
    [queue addObject:event];
    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint
                                  modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0];
    [NSApp postEvent:wake atStart:NO];
}

static void onAX(AXObserverRef o, AXUIElementRef e, CFStringRef n, void *ctx);

@interface Host : NSObject
@end

@implementation Host
- (void)emit:(NSString *)event { push(event); }

- (void)debounce:(NSString *)event after:(NSTimeInterval)delay {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(emit:) object:event];
    [self performSelector:@selector(emit:) withObject:event afterDelay:delay inModes:@[NSRunLoopCommonModes]];
}

- (void)command:(NSMenuItem *)item { push(item.representedObject); }
- (void)displaysChanged:(NSNotification *)n { [self debounce:@"displays" after:1.5]; }
- (void)spaceChanged:(NSNotification *)n { [self debounce:@"windows" after:0.4]; }
- (void)appChanged:(NSNotification *)n { [self debounce:@"windows" after:0.2]; }

- (void)appLaunched:(NSNotification *)n {
    [self observe:n.userInfo[NSWorkspaceApplicationKey] tries:20];
}

- (void)appQuit:(NSNotification *)n {
    NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
    [observers removeObjectForKey:@(app.processIdentifier)];
}

// A launching app refuses observers until its Accessibility server is up, hence the retries.
- (void)observe:(NSRunningApplication *)app tries:(int)tries {
    if (app.terminated || app.activationPolicy == NSApplicationActivationPolicyProhibited) return;
    pid_t pid = app.processIdentifier;
    if (pid == getpid() || observers[@(pid)]) return;

    AXObserverRef raw = NULL;
    if (AXObserverCreate(pid, onAX, &raw) != kAXErrorSuccess) return;
    id observer = CFBridgingRelease(raw);
    id element = CFBridgingRelease(AXUIElementCreateApplication(pid));
    AXError err = AXObserverAddNotification(raw, (__bridge AXUIElementRef)element, kAXWindowCreatedNotification, NULL);
    if (err != kAXErrorSuccess) {
        if (tries > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
                [self observe:app tries:tries - 1];
            });
        }
        return;
    }
    AXObserverAddNotification(raw, (__bridge AXUIElementRef)element, kAXFocusedWindowChangedNotification, NULL);
    AXObserverAddNotification(raw, (__bridge AXUIElementRef)element, kAXWindowDeminiaturizedNotification, NULL);
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(raw), kCFRunLoopCommonModes);
    observers[@(pid)] = observer;
    [self debounce:@"windows" after:0.2];
}

- (void)start {
    AXUIElementRef system = AXUIElementCreateSystemWide();
    AXUIElementSetMessagingTimeout(system, 0.5);
    CFRelease(system);

    NSNotificationCenter *ws = NSWorkspace.sharedWorkspace.notificationCenter;
    [ws addObserver:self selector:@selector(appLaunched:) name:NSWorkspaceDidLaunchApplicationNotification object:nil];
    [ws addObserver:self selector:@selector(appQuit:) name:NSWorkspaceDidTerminateApplicationNotification object:nil];
    [ws addObserver:self selector:@selector(appChanged:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [ws addObserver:self selector:@selector(appChanged:) name:NSWorkspaceDidUnhideApplicationNotification object:nil];
    [ws addObserver:self selector:@selector(spaceChanged:) name:NSWorkspaceActiveSpaceDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(displaysChanged:)
                                               name:NSApplicationDidChangeScreenParametersNotification object:nil];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) [self observe:app tries:0];
    push(@"start");
}

- (void)waitForTrust {
    if (AXIsProcessTrusted()) { [self start]; return; }
    [self performSelector:@selector(waitForTrust) withObject:nil afterDelay:1];
}
@end

static Host *host;

static void onAX(AXObserverRef o, AXUIElementRef e, CFStringRef n, void *ctx) {
    [host debounce:@"windows" after:0.2];
}

static OSStatus onHotKey(EventHandlerCallRef next, EventRef event, void *ctx) {
    push(@"reset");
    return noErr;
}

static NSMenuItem *addItem(NSMenu *menu, NSString *title, NSString *command) {
    NSMenuItem *item = [menu addItemWithTitle:title action:command ? @selector(command:) : nil keyEquivalent:@""];
    item.target = host;
    item.representedObject = command;
    return item;
}

static void buildMenu(void) {
    NSMenu *menu = [NSMenu new];
    addItem(menu, @"Save This Window’s Spot", @"save");
    addItem(menu, @"Save Whole Layout", @"save-all");
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *reset = addItem(menu, @"Reset Layout", @"reset");
    reset.keyEquivalent = @"r";
    reset.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagOption;
    addItem(menu, @"Tile These", @"tile");
    [menu addItem:NSMenuItem.separatorItem];
    appItem = addItem(menu, @"No App", nil);
    spotItem = addItem(menu, @"Spot", @"mode-spot");
    tileItem = addItem(menu, @"Tile", @"mode-tile");
    floatItem = addItem(menu, @"Float", @"mode-float");
    [menu addItem:NSMenuItem.separatorItem];
    addItem(menu, @"Quit Panemia", @"quit");

    statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    statusItem.button.image = [NSImage imageWithSystemSymbolName:@"macwindow.on.rectangle"
                                        accessibilityDescription:@"Panemia"];
    statusItem.button.imagePosition = NSImageLeft;
    statusItem.menu = menu;
}

void pan_init(void) {
    [NSApplication sharedApplication];
    NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
    queue = [NSMutableArray new];
    observers = [NSMutableDictionary new];
    elements = [NSMutableDictionary new];
    host = [Host new];
    buildMenu();

    EventTypeSpec pressed = { kEventClassKeyboard, kEventHotKeyPressed };
    InstallApplicationEventHandler(onHotKey, 1, &pressed, NULL, NULL);
    EventHotKeyRef ref;
    RegisterEventHotKey(kVK_ANSI_R, controlKey | optionKey, (EventHotKeyID){ 'PANE', 1 }, GetApplicationEventTarget(), 0, &ref);

    if (NSBundle.mainBundle.bundleIdentifier) {
        SMAppService *login = SMAppService.mainAppService;
        if (login.status == SMAppServiceStatusNotRegistered || login.status == SMAppServiceStatusNotFound) {
            [login registerAndReturnError:nil];
        }
    }
    [NSApp finishLaunching];
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt: @YES});
    [host waitForTrust];
}

static size_t copyOut(NSData *data, uint8_t *buf, size_t cap) {
    if (data.length > cap) return 0;
    memcpy(buf, data.bytes, data.length);
    return data.length;
}

static size_t copyJSON(id value, uint8_t *buf, size_t cap) {
    return copyOut([NSJSONSerialization dataWithJSONObject:value options:0 error:nil], buf, cap);
}

/// Runs the app until an event is queued, then writes its name.
size_t pan_next_event(uint8_t *buf, size_t cap) {
    while (queue.count == 0) {
        @autoreleasepool {
            NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:NSDate.distantFuture
                                                   inMode:NSDefaultRunLoopMode dequeue:YES];
            if (event) [NSApp sendEvent:event];
        }
    }
    NSString *name = queue.firstObject;
    [queue removeObjectAtIndex:0];
    return copyOut([name dataUsingEncoding:NSUTF8StringEncoding], buf, cap);
}

/// Usable display areas (without menu bar and Dock) as JSON.
size_t pan_displays(uint8_t *buf, size_t cap) {
    @autoreleasepool {
        NSMutableArray *out = [NSMutableArray new];
        CGFloat top = NSMaxY(NSScreen.screens.firstObject.frame);
        for (NSScreen *screen in NSScreen.screens) {
            CGDirectDisplayID number = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
            id uuid = CFBridgingRelease(CGDisplayCreateUUIDFromDisplayID(number));
            if (!uuid) continue;
            NSString *name = CFBridgingRelease(CFUUIDCreateString(NULL, (__bridge CFUUIDRef)uuid));
            NSRect r = screen.visibleFrame;
            [out addObject:@{@"id": name, @"x": @(NSMinX(r)), @"y": @(top - NSMaxY(r)),
                             @"w": @(NSWidth(r)), @"h": @(NSHeight(r))}];
        }
        return copyJSON(out, buf, cap);
    }
}

static id attribute(id element, CFStringRef name) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, name, &value) != kAXErrorSuccess) return nil;
    return CFBridgingRelease(value);
}

static BOOL isMainWindow(id window) {
    return [attribute(window, kAXSubroleAttribute) isEqual:(__bridge id)kAXStandardWindowSubrole]
        && ![attribute(window, kAXMinimizedAttribute) boolValue]
        && ![attribute(window, CFSTR("AXFullScreen")) boolValue];
}

/// Main windows on the visible Spaces, front to back, as JSON.
size_t pan_windows(uint8_t *buf, size_t cap) {
    @autoreleasepool {
        [elements removeAllObjects];
        NSArray *onScreen = CFBridgingRelease(CGWindowListCopyWindowInfo(
            kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
        NSMutableSet *seen = [NSMutableSet new];
        NSMutableDictionary *bundles = [NSMutableDictionary new];
        NSMutableArray *out = [NSMutableArray new];
        for (NSDictionary *info in onScreen) {
            if ([info[(__bridge id)kCGWindowLayer] intValue] != 0) continue;
            NSNumber *pid = info[(__bridge id)kCGWindowOwnerPID];
            if (![seen containsObject:pid]) {
                [seen addObject:pid];
                NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid.intValue];
                if (!app.bundleIdentifier || app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
                bundles[pid] = app.bundleIdentifier;
                id element = CFBridgingRelease(AXUIElementCreateApplication(pid.intValue));
                for (id window in attribute(element, kAXWindowsAttribute)) {
                    CGWindowID number = 0;
                    if (_AXUIElementGetWindow((__bridge AXUIElementRef)window, &number) != kAXErrorSuccess) continue;
                    if (isMainWindow(window)) elements[@(number)] = window;
                }
            }
            NSNumber *number = info[(__bridge id)kCGWindowNumber];
            if (!elements[number]) continue;
            CGRect r;
            if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)info[(__bridge id)kCGWindowBounds], &r)) continue;
            [out addObject:@{@"id": number, @"app": bundles[pid], @"x": @(r.origin.x), @"y": @(r.origin.y),
                             @"w": @(r.size.width), @"h": @(r.size.height)}];
        }
        return copyJSON(out, buf, cap);
    }
}

/// Bundle id of the active app.
size_t pan_front(uint8_t *buf, size_t cap) {
    NSString *bundle = NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier ?: @"";
    return copyOut([bundle dataUsingEncoding:NSUTF8StringEncoding], buf, cap);
}

/// Moves a window listed by the last pan_windows.
void pan_move(uint64_t number, double x, double y, double w, double h) {
    id window = elements[@((CGWindowID)number)];
    if (!window) return;
    CGPoint origin = CGPointMake(x, y);
    CGSize size = CGSizeMake(w, h);
    id position = CFBridgingRelease(AXValueCreate(kAXValueTypeCGPoint, &origin));
    id extent = CFBridgingRelease(AXValueCreate(kAXValueTypeCGSize, &size));
    AXUIElementRef e = (__bridge AXUIElementRef)window;
    // macOS clamps the size to the display the window is on, so size it again after the move.
    AXUIElementSetAttributeValue(e, kAXSizeAttribute, (__bridge CFTypeRef)extent);
    AXUIElementSetAttributeValue(e, kAXPositionAttribute, (__bridge CFTypeRef)position);
    AXUIElementSetAttributeValue(e, kAXSizeAttribute, (__bridge CFTypeRef)extent);
}

static NSString *text(const uint8_t *bytes, size_t len) {
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding] ?: @"";
}

/// Shows the active app and ticks its mode: 0 spot, 1 tile, 2 float.
void pan_menu(const uint8_t *app, size_t len, int32_t mode) {
    NSString *bundle = text(app, len);
    NSString *name = [NSRunningApplication runningApplicationsWithBundleIdentifier:bundle].firstObject.localizedName;
    appItem.title = name ?: @"No App";
    spotItem.state = mode == 0;
    tileItem.state = mode == 1;
    floatItem.state = mode == 2;
}

/// Shows a short message beside the menu bar icon.
void pan_flash(const uint8_t *bytes, size_t len) {
    static int turn;
    int mine = ++turn;
    statusItem.button.title = text(bytes, len);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (turn == mine) statusItem.button.title = @"";
    });
}

void pan_alert(const uint8_t *bytes, size_t len) {
    [NSApplication sharedApplication];
    NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Panemia";
    alert.informativeText = text(bytes, len);
    [NSApp activateIgnoringOtherApps:YES];
    [alert runModal];
}
