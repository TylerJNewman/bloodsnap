// Live test: opens its own window, snaps it with a real bloodsnap binary, then
// reads where the window landed from AppKit. Only this window is ever moved.
// If it loses the front spot, the test stops before the next snap.
//
//   live <bloodsnap> [rounds]
//
// Exit: 0 all passed, 1 a check failed, 2 the test could not run.
#import <AppKit/AppKit.h>
#include <math.h>

typedef NS_ENUM(int, Kind) { Plain, Stubborn, Stepped, Slow };

static double Tolerance = 1.0;

static void Pump(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (until.timeIntervalSinceNow > 0) {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny
                                        untilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]
                                           inMode:NSDefaultRunLoopMode
                                          dequeue:YES];
        if (e) [NSApp sendEvent:e];
    }
}

static BOOL WaitFor(double seconds, BOOL (^test)(void)) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!test() && until.timeIntervalSinceNow > 0) Pump(0.005);
    return test();
}

@interface TestWindow : NSWindow
@property Kind kind;
@property double delay;
@property NSSize least;
@property BOOL direct;
@end

@implementation TestWindow {
    NSInteger _change;
}
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }

- (void)place:(NSRect)r {
    self.direct = YES;
    _change++;
    [super setFrame:r display:YES];
    self.direct = NO;
}

- (void)setFrame:(NSRect)r display:(BOOL)display {
    if (self.direct || (self.styleMask & NSWindowStyleMaskFullScreen)) {
        [super setFrame:r display:display];
        return;
    }
    double top = NSMaxY(r);
    if (self.kind == Stubborn) {
        r.size.width = fmax(r.size.width, self.least.width);
        r.size.height = fmax(r.size.height, self.least.height);
    } else if (self.kind == Stepped) {
        r.size.width = floor(r.size.width / 17) * 17;
        r.size.height = floor(r.size.height / 17) * 17;
    } else if (self.kind == Slow && !NSEqualSizes(r.size, self.frame.size)) {
        // Move now, resize later, the way some cross-process apps do.
        NSSize wanted = r.size;
        NSInteger change = ++_change;
        r.size = self.frame.size;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (change != self->_change) return;
            NSRect now = self.frame;
            NSRect next = NSMakeRect(now.origin.x, NSMaxY(now) - wanted.height, wanted.width, wanted.height);
            [super setFrame:next display:YES];
        });
    }
    r.origin.y = top - r.size.height;
    [super setFrame:r display:display];
}
@end

static NSString *Tool;
static TestWindow *Window;
static int Failures, Checks;

static BOOL InFront(void) {
    return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == getpid();
}

static void Stop(NSString *why) {
    fprintf(stderr, "live: %s\n", why.UTF8String);
    exit(2);
}

static int Run(NSArray<NSString *> *args, double *ms) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:Tool];
    task.arguments = args;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    NSDate *start = NSDate.date;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) Stop(error.localizedDescription);
    // Keep serving Accessibility requests while the tool runs.
    if (!WaitFor(10, ^BOOL { return !task.running; })) {
        [task terminate];
        Stop(@"bloodsnap did not finish in 10 seconds.");
    }
    if (ms) *ms = -start.timeIntervalSinceNow * 1000;
    return task.terminationStatus;
}

// Everything below uses top-left coordinates, like bloodsnap.
static NSRect Flip(NSRect r) {
    r.origin.y = NSMaxY(NSScreen.screens[0].frame) - NSMaxY(r);
    return r;
}

static BOOL Near(NSRect a, NSRect b, double slack) {
    return fabs(a.origin.x - b.origin.x) <= Tolerance && fabs(a.origin.y - b.origin.y) <= Tolerance &&
           fabs(a.size.width - b.size.width) <= slack && fabs(a.size.height - b.size.height) <= slack;
}

static BOOL Inside(NSRect a, NSRect s) {
    return NSMinX(a) >= NSMinX(s) - Tolerance && NSMinY(a) >= NSMinY(s) - Tolerance &&
           NSMaxX(a) <= NSMaxX(s) + Tolerance && NSMaxY(a) <= NSMaxY(s) + Tolerance;
}

static NSString *Show(NSRect r) {
    return [NSString stringWithFormat:@"%.0f,%.0f %.0fx%.0f", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

static NSRect Wanted(NSString *action, NSRect s) {
    double x = s.origin.x, y = s.origin.y, w = s.size.width, h = s.size.height;
    double l = floor(w / 2), t = floor(h / 2), a = floor(w / 3), b = floor(w * 2 / 3);
    if ([action isEqual:@"left_half"]) return NSMakeRect(x, y, l, h);
    if ([action isEqual:@"right_half"]) return NSMakeRect(x + l, y, w - l, h);
    if ([action isEqual:@"top_half"]) return NSMakeRect(x, y, w, t);
    if ([action isEqual:@"bottom_half"]) return NSMakeRect(x, y + t, w, h - t);
    if ([action isEqual:@"bottom_right"]) return NSMakeRect(x + l, y + t, w - l, h - t);
    if ([action isEqual:@"left_third"]) return NSMakeRect(x, y, a, h);
    if ([action isEqual:@"right_third"]) return NSMakeRect(x + b, y, w - b, h);
    if ([action isEqual:@"maximize"]) return s;
    Stop([@"No expected frame for " stringByAppendingString:action]);
    return NSZeroRect;
}

static NSRect Screen(void) { return Flip(NSScreen.screens[0].visibleFrame); }

static void Loose(int round) {
    NSRect v = NSScreen.screens[0].visibleFrame;
    double w = floor(v.size.width * 0.42) + round * 7, h = floor(v.size.height * 0.5) + round * 5;
    if (Window.kind == Stubborn) {
        w = fmax(w, Window.least.width);
        h = fmax(h, Window.least.height);
    }
    [Window place:NSMakeRect(v.origin.x + 40 + round * 11, v.origin.y + 60 + round * 9, w, h)];
    [Window makeKeyAndOrderFront:nil];
    Pump(0.1);
}

static double Median(NSMutableArray<NSNumber *> *a) {
    [a sortUsingSelector:@selector(compare:)];
    return a.count ? a[a.count / 2].doubleValue : 0;
}

typedef NSString * (^Judge)(NSRect landed, int code);

static void Case(NSString *name, NSString *action, int rounds, BOOL counts, Judge judge) {
    NSMutableArray *times = [NSMutableArray array];
    int good = 0;
    NSString *why = @"";
    for (int i = 0; i < rounds; i++) {
        Loose(i);
        if (!InFront()) Stop(@"Another app came to the front, so the test stopped. Nothing else was moved.");
        double ms = 0;
        int code = Run(@[ @"--action", action ], &ms);
        [times addObject:@(ms)];
        Pump(Window.kind == Slow ? Window.delay + 0.15 : 0.1);
        NSRect landed = Flip(Window.frame);
        NSString *problem = judge(landed, code);
        if (problem) why = [NSString stringWithFormat:@"%@; landed %@, exit %d", problem, Show(landed), code];
        else good++;
    }
    BOOL ok = good == rounds;
    if (counts) {
        Checks++;
        if (!ok) Failures++;
    }
    double middle = Median(times);
    printf("%-5s %-34s %d/%d  %4.0f ms median  %4.0f ms max  %s\n", ok ? "ok" : counts ? "FAIL" : "note",
           name.UTF8String, good, rounds, middle, [times.lastObject doubleValue], why.UTF8String);
    fflush(stdout);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) Stop(@"usage: live <bloodsnap> [rounds]");
        Tool = [NSURL fileURLWithPath:@(argv[1])].path;
        int rounds = argc > 2 ? MAX(1, atoi(argv[2])) : 5;
        if (Run(@[ @"--check-access" ], NULL) != 0)
            Stop(@"The app running this test has no Accessibility permission, so nothing was tested.");

        NSRunningApplication *before = NSWorkspace.sharedWorkspace.frontmostApplication;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp finishLaunching];
        Window = [[TestWindow alloc]
            initWithContentRect:NSMakeRect(100, 100, 600, 400)
                      styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                        backing:NSBackingStoreBuffered
                          defer:NO];
        Window.releasedWhenClosed = NO;
        Window.title = @"BloodSnap live test";
        Window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
        [Window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        if (!WaitFor(3, ^BOOL { return InFront() && Window.isKeyWindow; }))
            Stop(@"Could not bring the test window to the front, so nothing was tested.");

        NSRect s = Screen();
        NSMutableArray *launch = [NSMutableArray array];
        for (int i = 0; i < 9; i++) {
            double ms;
            Run(@[ @"--help" ], &ms);
            [launch addObject:@(ms)];
        }
        double base = Median(launch);
        printf("usable screen %s, %lu display(s), %d rounds each\n", Show(s).UTF8String,
               (unsigned long)NSScreen.screens.count, rounds);
        printf("starting the tool alone takes %.0f ms median, %.0f ms max\n", base, [launch.lastObject doubleValue]);

        for (NSString *a in @[ @"left_half", @"right_half", @"top_half", @"bottom_half", @"bottom_right",
                               @"left_third", @"right_third", @"maximize" ]) {
            NSRect want = Wanted(a, s);
            Case(a, a, rounds, YES, ^NSString *(NSRect r, int code) {
                if (code != 0) return @"should exit 0";
                return Near(r, want, Tolerance) ? nil : [@"wanted " stringByAppendingString:Show(want)];
            });
        }

        Window.kind = Stubborn;
        Window.least = NSMakeSize(floor(s.size.width * 0.6), floor(s.size.height * 0.6));
        for (NSString *a in @[ @"right_half", @"right_third", @"bottom_right" ]) {
            Case([a stringByAppendingString:@", won't shrink"], a, rounds, YES, ^NSString *(NSRect r, int code) {
                if (r.size.width < Window.least.width - 1) return @"test window shrank, so this proves nothing";
                if (!Inside(r, s)) return @"hangs off the screen";
                if (fabs(NSMaxX(r) - NSMaxX(s)) > Tolerance) return @"not against the right edge";
                return code == 0 ? nil : @"should exit 0";
            });
        }

        Window.kind = Stepped;
        Case(@"right_half, sizes in steps", @"right_half", rounds, YES, ^NSString *(NSRect r, int code) {
            if (code != 0) return @"should exit 0";
            return Near(r, Wanted(@"right_half", s), 17) ? nil : @"not within one step";
        });

        // BloodSnap watches for a late resize for about 0.6 seconds. Beyond that
        // it can't tell a slow app from one that refused, so only report it.
        Window.kind = Slow;
        for (NSNumber *delay in @[ @0.04, @0.1, @0.2, @0.4, @1.0 ]) {
            Window.delay = delay.doubleValue;
            Case([NSString stringWithFormat:@"right_third, resizes %.0f ms late", Window.delay * 1000], @"right_third",
                 rounds, Window.delay < 0.5, ^NSString *(NSRect r, int code) {
                NSRect want = Wanted(@"right_third", s);
                if (code != 0) return @"should exit 0";
                return Near(r, want, Tolerance) ? nil : [@"wanted " stringByAppendingString:Show(want)];
            });
        }

        Window.kind = Plain;
        BOOL alone = NSScreen.screens.count == 1;
        Case(@"next_display", @"next_display", rounds, YES, ^NSString *(NSRect r, int code) {
            if (alone) return code == 6 ? nil : @"only one display, should exit 6";
            if (code != 0) return @"should exit 0";
            return Inside(r, Flip(NSScreen.screens[1].visibleFrame)) ? nil : @"not on the next display";
        });

        Loose(0);
        [Window toggleFullScreen:nil];
        if (WaitFor(5, ^BOOL { return (Window.styleMask & NSWindowStyleMaskFullScreen) != 0; })) {
            Pump(1.5);
            Checks++;
            if (!InFront()) Stop(@"Another app came to the front, so the test stopped.");
            NSRect was = Window.frame;
            int code = Run(@[ @"--action", @"left_half" ], NULL);
            Pump(0.2);
            BOOL ok = code == 4 && NSEqualRects(was, Window.frame);
            if (!ok) Failures++;
            printf("%-5s %-34s exit %d\n", ok ? "ok" : "FAIL", "left_half, full screen", code);
            [Window toggleFullScreen:nil];
            WaitFor(5, ^BOOL { return (Window.styleMask & NSWindowStyleMaskFullScreen) == 0; });
            Pump(1.5);
        } else {
            printf("skip  full screen did not start\n");
        }

        [Window orderOut:nil];
        Pump(0.3);
        if (InFront()) {
            Checks++;
            int code = Run(@[ @"--action", @"left_half" ], NULL);
            BOOL ok = code == 5;
            if (!ok) Failures++;
            printf("%-5s %-34s exit %d\n", ok ? "ok" : "FAIL", "left_half, no window", code);
        } else {
            printf("skip  no window: the test app was not in front\n");
        }

        [before activateWithOptions:0];
        printf("%d of %d checks passed\n", Checks - Failures, Checks);
        return Failures ? 1 : 0;
    }
}
