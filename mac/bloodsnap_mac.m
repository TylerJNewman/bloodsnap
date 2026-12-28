#import "mac/bloodsnap_abi.h"

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <dispatch/dispatch.h>
#import <math.h>
#import <signal.h>
#import <unistd.h>

_Static_assert(cmdKey == 256, "cmdKey mismatch");
_Static_assert(shiftKey == 512, "shiftKey mismatch");
_Static_assert(optionKey == 2048, "optionKey mismatch");
_Static_assert(controlKey == 4096, "controlKey mismatch");
_Static_assert(kVK_ANSI_A == 0, "kVK_ANSI_A mismatch");
_Static_assert(kVK_ANSI_Z == 6, "kVK_ANSI_Z mismatch");
_Static_assert(kVK_ANSI_X == 7, "kVK_ANSI_X mismatch");
_Static_assert(kVK_ANSI_W == 13, "kVK_ANSI_W mismatch");
_Static_assert(kVK_Return == 36, "kVK_Return mismatch");
_Static_assert(kVK_LeftArrow == 123, "kVK_LeftArrow mismatch");
_Static_assert(kVK_RightArrow == 124, "kVK_RightArrow mismatch");
_Static_assert(kVK_DownArrow == 125, "kVK_DownArrow mismatch");
_Static_assert(kVK_UpArrow == 126, "kVK_UpArrow mismatch");

enum {
    BS_MAX_DISPLAYS = 32,
    BS_MAX_HOTKEYS = 256,
};

static const float BS_AX_TIMEOUT_SECONDS = 0.5f;
static const useconds_t BS_SETTLE_MICROSECONDS = 60000;
static const int BS_SETTLE_POLLS = 5;
static const int BS_WATCH_POLLS = 10;
static AXUIElementRef g_target_app = NULL;
static AXUIElementRef g_target_win = NULL;
static bs_rect_t g_displays[BS_MAX_DISPLAYS];
static uint32_t g_display_count = 0;

static EventHotKeyRef g_hotkeys[BS_MAX_HOTKEYS];
static uint32_t g_hotkey_count = 0;

static EventHandlerRef g_event_handler = NULL;
static volatile uint32_t g_last_hotkey_id = 0;
static volatile int g_should_stop = 0;
static int g_initialized = 0;

static dispatch_source_t g_sigterm_src = nil;
static dispatch_source_t g_sigint_src = nil;

static void bs_wake_app(void) {
    @autoreleasepool {
        NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                           location:NSZeroPoint
                                      modifierFlags:0
                                          timestamp:0
                                       windowNumber:0
                                            context:nil
                                            subtype:0
                                              data1:0
                                              data2:0];
        if (wake != nil) {
            [NSApp postEvent:wake atStart:YES];
        }
    }
}

static OSStatus bs_hotkey_handler(EventHandlerCallRef next_handler, EventRef event, void *user_data) {
    (void)next_handler;
    (void)user_data;
    EventHotKeyID hk_id;
    OSStatus st = GetEventParameter(
        event,
        kEventParamDirectObject,
        typeEventHotKeyID,
        NULL,
        sizeof(hk_id),
        NULL,
        &hk_id
    );
    if (st == noErr && hk_id.signature == 'BSNP') {
        g_last_hotkey_id = hk_id.id;
        bs_wake_app();
    }
    return noErr;
}

static dispatch_source_t bs_install_signal(int sig) {
    signal(sig, SIG_IGN);
    dispatch_source_t src = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_SIGNAL,
        (uintptr_t)sig,
        0,
        dispatch_get_main_queue()
    );
    if (src != nil) {
        dispatch_source_set_event_handler(src, ^{
            g_should_stop = 1;
            g_last_hotkey_id = 0;
            bs_wake_app();
        });
        dispatch_resume(src);
    }
    return src;
}

int32_t bs_init(void) {
    if (g_initialized) {
        return 0;
    }
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyProhibited];
        [app finishLaunching];
    }

    EventTypeSpec spec;
    spec.eventClass = kEventClassKeyboard;
    spec.eventKind = kEventHotKeyPressed;
    OSStatus st = InstallEventHandler(
        GetApplicationEventTarget(),
        bs_hotkey_handler,
        1,
        &spec,
        NULL,
        &g_event_handler
    );
    if (st != noErr) {
        return (int32_t)st;
    }

    g_sigterm_src = bs_install_signal(SIGTERM);
    g_sigint_src = bs_install_signal(SIGINT);
    g_initialized = 1;
    return 0;
}

uint32_t bs_is_trusted(uint32_t prompt) {
    @autoreleasepool {
        if (prompt != 0) {
            NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt: @YES };
            return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts) ? 1u : 0u;
        }
        return AXIsProcessTrusted() ? 1u : 0u;
    }
}

uint32_t bs_snapshot_displays(void) {
    @autoreleasepool {
        NSArray<NSScreen *> *screens = [NSScreen screens];
        if (screens == nil || screens.count == 0) {
            g_display_count = 0;
            return 0;
        }
        CGFloat primary_h = screens[0].frame.size.height;
        uint32_t count = 0;
        for (NSScreen *screen in screens) {
            if (count >= BS_MAX_DISPLAYS) {
                break;
            }
            NSRect vf = screen.visibleFrame;
            g_displays[count].x = (double)vf.origin.x;
            g_displays[count].y = (double)(primary_h - (vf.origin.y + vf.size.height));
            g_displays[count].w = (double)vf.size.width;
            g_displays[count].h = (double)vf.size.height;
            count++;
        }
        g_display_count = count;
        return count;
    }
}

int32_t bs_get_snapshot_display(uint32_t index, bs_rect_t *out) {
    if (out == NULL || index >= g_display_count) {
        return -1;
    }
    *out = g_displays[index];
    return 0;
}

static int bs_copy_front_app_and_window(AXUIElementRef *out_app, AXUIElementRef *out_win) {
    *out_app = NULL;
    *out_win = NULL;
    @autoreleasepool {
        NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
        if (front == nil) {
            return -1;
        }
        AXUIElementRef app = AXUIElementCreateApplication(front.processIdentifier);
        if (app == NULL) {
            return -2;
        }
        AXUIElementSetMessagingTimeout(app, BS_AX_TIMEOUT_SECONDS);
        CFTypeRef win_ref = NULL;
        AXError err = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute, &win_ref);
        if (err != kAXErrorSuccess || win_ref == NULL || CFGetTypeID(win_ref) != AXUIElementGetTypeID()) {
            if (win_ref != NULL) {
                CFRelease(win_ref);
                win_ref = NULL;
            }
            err = AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute, &win_ref);
            if (err != kAXErrorSuccess || win_ref == NULL || CFGetTypeID(win_ref) != AXUIElementGetTypeID()) {
                if (win_ref != NULL) {
                    CFRelease(win_ref);
                }
                CFRelease(app);
                return (err != kAXErrorSuccess) ? (int)err : -3;
            }
        }
        AXUIElementSetMessagingTimeout((AXUIElementRef)win_ref, BS_AX_TIMEOUT_SECONDS);
        *out_app = app;
        *out_win = (AXUIElementRef)win_ref;
        return 0;
    }
}

void bs_release_target(void) {
    if (g_target_win != NULL) {
        CFRelease(g_target_win);
        g_target_win = NULL;
    }
    if (g_target_app != NULL) {
        CFRelease(g_target_app);
        g_target_app = NULL;
    }
}

static int32_t bs_read_target_frame(bs_rect_t *out) {
    CFTypeRef pos_val = NULL;
    CFTypeRef size_val = NULL;
    CGPoint pt = CGPointZero;
    CGSize sz = CGSizeZero;
    int32_t status = 0;

    if (AXUIElementCopyAttributeValue(g_target_win, kAXPositionAttribute, &pos_val) != kAXErrorSuccess ||
        pos_val == NULL ||
        CFGetTypeID(pos_val) != AXValueGetTypeID() ||
        !AXValueGetValue((AXValueRef)pos_val, kAXValueTypeCGPoint, &pt)) {
        status = -4;
    }
    if (status == 0 &&
        (AXUIElementCopyAttributeValue(g_target_win, kAXSizeAttribute, &size_val) != kAXErrorSuccess ||
         size_val == NULL ||
         CFGetTypeID(size_val) != AXValueGetTypeID() ||
         !AXValueGetValue((AXValueRef)size_val, kAXValueTypeCGSize, &sz))) {
        status = -5;
    }

    if (status == 0) {
        out->x = (double)pt.x;
        out->y = (double)pt.y;
        out->w = (double)sz.width;
        out->h = (double)sz.height;
    }

    if (pos_val != NULL) {
        CFRelease(pos_val);
    }
    if (size_val != NULL) {
        CFRelease(size_val);
    }
    return status;
}

// Picks the front window as the target. The calls below keep acting on that
// same window, even if another one comes to the front during the snap.
int32_t bs_target_front_window(bs_rect_t *out) {
    if (out == NULL) {
        return -1;
    }
    bs_release_target();
    int rc = bs_copy_front_app_and_window(&g_target_app, &g_target_win);
    if (rc != 0) {
        return (int32_t)rc;
    }
    return bs_read_target_frame(out);
}

static int bs_same_frame(bs_rect_t a, bs_rect_t b) {
    return fabs(a.x - b.x) <= 1.0 && fabs(a.y - b.y) <= 1.0 &&
           fabs(a.w - b.w) <= 1.0 && fabs(a.h - b.h) <= 1.0;
}

// Reads where the target ended up after asking for x, y, w, h. Returns at once
// if it is there. Otherwise some apps are still resizing, so wait until two
// reads in a row agree, for at most BS_SETTLE_POLLS polls.
int32_t bs_settled_target_frame(double x, double y, double w, double h, bs_rect_t *out) {
    if (out == NULL) {
        return -1;
    }
    if (g_target_win == NULL) {
        return -3;
    }
    bs_rect_t wanted = { x, y, w, h };
    bs_rect_t last;
    int32_t rc = bs_read_target_frame(&last);
    for (int i = 0; rc == 0 && !bs_same_frame(last, wanted); i++) {
        if (i == BS_SETTLE_POLLS) {
            return -8;
        }
        usleep(BS_SETTLE_MICROSECONDS);
        bs_rect_t now;
        rc = bs_read_target_frame(&now);
        if (rc == 0 && bs_same_frame(now, last)) {
            break;
        }
        last = now;
    }
    if (rc == 0) {
        *out = last;
    }
    return rc;
}

// Moves the target without touching its size.
int32_t bs_move_target(double x, double y) {
    if (g_target_win == NULL) {
        return -3;
    }
    CGPoint pt = CGPointMake((CGFloat)x, (CGFloat)y);
    AXValueRef pos_val = AXValueCreate(kAXValueTypeCGPoint, &pt);
    if (pos_val == NULL) {
        return -7;
    }
    AXError err = AXUIElementSetAttributeValue(g_target_win, kAXPositionAttribute, pos_val);
    CFRelease(pos_val);
    return (int32_t)err;
}

// Waits up to BS_WATCH_POLLS polls for the target's size to stop being w, h.
// Returns 1 if it changed, 0 if it held, or a negative status. Always leaves
// the last frame read in out.
int32_t bs_watch_target_resize(double w, double h, bs_rect_t *out) {
    if (out == NULL) {
        return -1;
    }
    if (g_target_win == NULL) {
        return -3;
    }
    for (int i = 0; i < BS_WATCH_POLLS; i++) {
        usleep(BS_SETTLE_MICROSECONDS);
        int32_t rc = bs_read_target_frame(out);
        if (rc != 0) {
            return rc;
        }
        if (fabs(out->w - w) > 1.0 || fabs(out->h - h) > 1.0) {
            return 1;
        }
    }
    return 0;
}

int32_t bs_set_target_frame(double x, double y, double w, double h) {
    AXUIElementRef app = g_target_app;
    AXUIElementRef win = g_target_win;
    if (app == NULL || win == NULL) {
        return -3;
    }

    CFTypeRef fs_val = NULL;
    if (AXUIElementCopyAttributeValue(win, CFSTR("AXFullScreen"), &fs_val) == kAXErrorSuccess && fs_val != NULL) {
        int is_fs = (fs_val == kCFBooleanTrue);
        CFRelease(fs_val);
        if (is_fs) {
            return -6;
        }
    }

    int restore_enhanced = 0;
    CFTypeRef enhanced_val = NULL;
    if (AXUIElementCopyAttributeValue(app, CFSTR("AXEnhancedUserInterface"), &enhanced_val) == kAXErrorSuccess &&
        enhanced_val != NULL) {
        if (enhanced_val == kCFBooleanTrue) {
            AXError off = AXUIElementSetAttributeValue(app, CFSTR("AXEnhancedUserInterface"), kCFBooleanFalse);
            restore_enhanced = (off == kAXErrorSuccess || off == kAXErrorCannotComplete);
        }
        CFRelease(enhanced_val);
    }

    CGPoint pt = CGPointMake((CGFloat)x, (CGFloat)y);
    CGSize sz = CGSizeMake((CGFloat)w, (CGFloat)h);
    AXValueRef pos_val = AXValueCreate(kAXValueTypeCGPoint, &pt);
    AXValueRef size_val = AXValueCreate(kAXValueTypeCGSize, &sz);

    int32_t status = 0;
    if (pos_val == NULL || size_val == NULL) {
        status = -7;
    } else {
        AXError e1 = AXUIElementSetAttributeValue(win, kAXPositionAttribute, pos_val);
        AXError e2 = AXUIElementSetAttributeValue(win, kAXSizeAttribute, size_val);
        AXError e3 = AXUIElementSetAttributeValue(win, kAXPositionAttribute, pos_val);
        if (e1 != kAXErrorSuccess && e2 != kAXErrorSuccess && e3 != kAXErrorSuccess) {
            status = (int32_t)e3;
        }
    }

    if (restore_enhanced) {
        AXUIElementSetAttributeValue(app, CFSTR("AXEnhancedUserInterface"), kCFBooleanTrue);
    }
    if (pos_val != NULL) {
        CFRelease(pos_val);
    }
    if (size_val != NULL) {
        CFRelease(size_val);
    }
    return status;
}

int32_t bs_close_and_mission_control(void) {
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStatePrivate);
    CGEventRef key_down = CGEventCreateKeyboardEvent(src, (CGKeyCode)kVK_ANSI_W, true);
    CGEventRef key_up = CGEventCreateKeyboardEvent(src, (CGKeyCode)kVK_ANSI_W, false);
    if (key_down != NULL && key_up != NULL) {
        CGEventSetFlags(key_down, kCGEventFlagMaskCommand);
        CGEventSetFlags(key_up, kCGEventFlagMaskCommand);
        CGEventPost(kCGSessionEventTap, key_down);
        CGEventPost(kCGSessionEventTap, key_up);
    }
    if (key_down != NULL) {
        CFRelease(key_down);
    }
    if (key_up != NULL) {
        CFRelease(key_up);
    }
    if (src != NULL) {
        CFRelease(src);
    }

    usleep(150000);

    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithPath:@"/System/Applications/Mission Control.app"];
        NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:url configuration:cfg completionHandler:nil];
    }
    return 0;
}

int32_t bs_register_hotkey(uint32_t id, uint32_t keycode, uint32_t mods) {
    if (g_hotkey_count >= BS_MAX_HOTKEYS) {
        return -1;
    }
    EventHotKeyID hk_id;
    hk_id.signature = 'BSNP';
    hk_id.id = id;
    EventHotKeyRef ref = NULL;
    OSStatus st = RegisterEventHotKey(
        keycode,
        mods,
        hk_id,
        GetApplicationEventTarget(),
        0,
        &ref
    );
    if (st != noErr) {
        return (int32_t)st;
    }
    g_hotkeys[g_hotkey_count++] = ref;
    return 0;
}

void bs_unregister_all_hotkeys(void) {
    for (uint32_t i = 0; i < g_hotkey_count; i++) {
        if (g_hotkeys[i] != NULL) {
            UnregisterEventHotKey(g_hotkeys[i]);
            g_hotkeys[i] = NULL;
        }
    }
    g_hotkey_count = 0;
}

uint32_t bs_wait_next_hotkey(void) {
    if (g_should_stop) {
        return 0;
    }
    g_last_hotkey_id = 0;
    @autoreleasepool {
        while (!g_should_stop && g_last_hotkey_id == 0) {
            NSEvent *ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                             untilDate:[NSDate distantFuture]
                                                inMode:NSDefaultRunLoopMode
                                               dequeue:YES];
            if (ev != nil && ev.type != NSEventTypeApplicationDefined) {
                [NSApp sendEvent:ev];
            }
        }
    }
    if (g_should_stop) {
        return 0;
    }
    return g_last_hotkey_id;
}
