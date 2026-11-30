// Vendored from Harley's shared sideload runtime (HarleyTelemetry.m, version 1).
// Keep in sync with that copy; reports are read with the same pull tool.
// Compiled into the app target so it installs itself at launch (constructor).
//
// Shared performance telemetry for Harley's sideloaded apps (compiled into the
// shared HarleySDR.dylib runtime, so every sideload build carries it).
//
// Records only numbers, timestamps, fixed labels and view/controller CLASS
// names. Never text, media, URLs, account data or network content.
//
// Cost model: nothing runs per frame unless the UI is "armed" (a touch, a
// screen appearing, the keyboard or a text change within the last ~2 s).
// While armed a display link measures frame gaps and diffs a bounded view
// tree (<=160 views, no descent into scroll views) to catch layout jumps.
// The tracker measures its own cost and disables the tree diff if it ever
// averages above 0.4 ms per frame. Hangs come from one run-loop observer.
// Files: Library/Caches/HarleyTelemetry/<start>-<pid>.json (newest 12) and
// MetricKit payloads beside them.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <MetricKit/MetricKit.h>
#import <objc/runtime.h>
#import <sys/utsname.h>

#define HT_VERSION 1
static const double HTHitchMs = 34;      // frame gap that counts as a hitch
static const double HTBigHitchMs = 100;  // logged individually
static const double HTHangMs = 250;      // main run loop busy without waiting
static const CFTimeInterval HTTouchArm = 2.5, HTAppearArm = 1.6, HTKeyboardArm = 1.2;
#define HTMaxWalk 160
static const NSUInteger HTMaxEvents = 400, HTMaxShiftsPerVisit = 30;

static CFTimeInterval HTStart;
static NSString *HTScreen = @"(launch)";
static CFTimeInterval HTScreenSince;
static NSUInteger HTShiftsThisVisit;
static NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSNumber *> *> *HTScreens;
static NSMutableArray<NSDictionary *> *HTEvents;
static NSMutableArray<NSArray *> *HTCrumbs;     // [time, label], newest last, ring of 16
static NSString *HTDir, *HTPath;
static BOOL HTDirty, HTFlushQueued;
static dispatch_queue_t HTIO;
static CADisplayLink *HTLink;
static CFTimeInterval HTArmedUntil, HTPrevTick, HTLastActivity;
static CFRunLoopActivity HTLastActivityKind;
static NSInteger HTTouchesDown;
static double HTSelfMs; static NSUInteger HTSelfTicks;
static BOOL HTWalkDisabled;
static NSUInteger HTDroppedEvents;

// Class name without runtime-subclass decoration (KVO, TikTok's Heimdallr).
static NSString *HTName(id object) {
    NSString *name = NSStringFromClass([object class]) ?: @"?";
    if ([name hasPrefix:@"NSKVONotifying_"]) name = [name substringFromIndex:15];
    NSRange r = [name rangeOfString:@"_hmd_subfix_"];
    if (r.location != NSNotFound && r.location > 0) name = [name substringToIndex:r.location];
    return name;
}
static double HTRel(CFTimeInterval t) { return round((t - HTStart) * 1000) / 1000; }
static NSMutableDictionary<NSString *, NSNumber *> *HTStats(void) {
    NSMutableDictionary *s = HTScreens[HTScreen];
    if (!s) { s = [NSMutableDictionary dictionary]; HTScreens[HTScreen] = s; }
    return s;
}
static void HTAdd(NSString *key, double value) {
    NSMutableDictionary *s = HTStats();
    s[key] = @([s[key] doubleValue] + value);
    HTDirty = YES;
}
static void HTMax(NSString *key, double value) {
    NSMutableDictionary *s = HTStats();
    if (value > [s[key] doubleValue]) s[key] = @(round(value * 10) / 10);
}
static NSArray *HTRecentCrumbs(NSUInteger count, CFTimeInterval now) {
    NSMutableArray *out = [NSMutableArray array];
    NSUInteger start = HTCrumbs.count > count ? HTCrumbs.count - count : 0;
    for (NSUInteger i = start; i < HTCrumbs.count; i++)
        [out addObject:[NSString stringWithFormat:@"-%.0fms %@", ([HTCrumbs[i][0] doubleValue] - now) * -1000, HTCrumbs[i][1]]];
    return out;
}
static void HTEvent(NSString *kind, CFTimeInterval now, NSDictionary *fields) {
    NSMutableDictionary *e = [@{@"t": @(HTRel(now)), @"kind": kind, @"screen": HTScreen,
                                @"since-appear-ms": @(round((now - HTScreenSince) * 1000)),
                                @"touching": @(HTTouchesDown > 0),
                                @"crumbs": HTRecentCrumbs(5, now)} mutableCopy];
    [e addEntriesFromDictionary:fields];
    if (HTEvents.count >= HTMaxEvents) { [HTEvents removeObjectAtIndex:0]; HTDroppedEvents++; }
    [HTEvents addObject:e];
    HTDirty = YES;
}
static void HTCrumb(NSString *label) {
    if (HTCrumbs.count >= 16) [HTCrumbs removeObjectAtIndex:0];
    [HTCrumbs addObject:@[@(CACurrentMediaTime()), label]];
}

// ---- persistence -------------------------------------------------------------
static NSString *HTDevice(void) {
    struct utsname u; uname(&u); return @(u.machine);
}
static void HTFlush(void) {
    if (!HTDirty || !HTPath) return;
    HTDirty = NO;
    NSMutableDictionary *screens = [NSMutableDictionary dictionary];
    [HTScreens enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSMutableDictionary *v, BOOL *stop) {
        (void)stop; NSMutableDictionary *copy = [v mutableCopy];
        double armed = [v[@"armed-ms"] doubleValue];
        if (armed > 500) copy[@"hitch-ms-per-s"] = @(round([v[@"hitch-ms"] doubleValue] / armed * 10000) / 10);
        screens[k] = copy;
    }];
    NSBundle *b = NSBundle.mainBundle;
    NSDictionary *report = @{@"version": @HT_VERSION, @"bundle": b.bundleIdentifier ?: @"",
        @"app-version": [b objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"",
        @"app-build": [b objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"",
        @"device": HTDevice(), @"os": UIDevice.currentDevice.systemVersion ?: @"",
        @"pid": @(getpid()), @"uptime-s": @(round(CACurrentMediaTime() - HTStart)),
        @"updated": @(round(NSDate.date.timeIntervalSince1970)),
        @"self-cost-ms-per-frame": @(HTSelfTicks ? round(HTSelfMs / HTSelfTicks * 1000) / 1000 : 0),
        @"layout-diff-disabled": @(HTWalkDisabled), @"events-dropped": @(HTDroppedEvents),
        @"screens": screens, @"events": [HTEvents copy]};
    NSString *path = HTPath;
    dispatch_async(HTIO, ^{
        NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
        [json writeToFile:path atomically:YES];
    });
}
static void HTScheduleFlush(void) {
    if (HTFlushQueued) return;
    HTFlushQueued = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        HTFlushQueued = NO; HTFlush();
    });
}

// ---- layout-jump diff ----------------------------------------------------------
typedef struct {
    const void *view; CGRect rect; CGPoint offset; CGSize content;
    uint8_t hidden, scroll, moving, streak;
} HTBox;
static HTBox HTPrev[HTMaxWalk], HTCur[HTMaxWalk];
static NSUInteger HTPrevCount;
static int HTBoxCompare(const void *a, const void *b) {
    const void *x = ((const HTBox *)a)->view, *y = ((const HTBox *)b)->view;
    return x < y ? -1 : x > y;
}
static UIWindow *HTKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in [(UIWindowScene *)scene windows]) if (w.isKeyWindow) return w;
    }
    return nil;
}
static BOOL HTDiff(CGFloat a, CGFloat b) { return fabs(a - b) > 1.0; }
static void HTWalkLayout(CFTimeInterval now) {
    UIWindow *window = HTKeyWindow();
    if (!window) { HTPrevCount = 0; return; }
    // Breadth-first: top-level structure first; children placed by frame
    // offsets (transforms ignored), never descending into scroll content.
    __unsafe_unretained UIView *queue[HTMaxWalk]; CGPoint origin[HTMaxWalk];
    NSUInteger head = 0, tail = 0, count = 0;
    queue[tail] = window; origin[tail++] = CGPointZero;
    while (head < tail && count < HTMaxWalk) {
        UIView *v = queue[head]; CGPoint o = origin[head++];
        CGRect f = v == window ? window.bounds : v.frame;
        CGRect r = CGRectMake(o.x + f.origin.x, o.y + f.origin.y, f.size.width, f.size.height);
        HTBox *box = &HTCur[count++];
        box->view = (__bridge const void *)v; box->rect = r;
        box->hidden = v.hidden || v.alpha < 0.01; box->streak = 0;
        box->scroll = [v isKindOfClass:UIScrollView.class];
        if (box->scroll) {
            UIScrollView *s = (UIScrollView *)v;
            box->offset = s.contentOffset; box->content = s.contentSize;
            box->moving = s.isTracking || s.isDragging || s.isDecelerating;
            continue;
        }
        if (box->hidden) continue;
        CGPoint base = CGPointMake(r.origin.x - v.bounds.origin.x, r.origin.y - v.bounds.origin.y);
        for (UIView *child in v.subviews) {
            if (tail >= HTMaxWalk) break;
            queue[tail] = child; origin[tail++] = base;
        }
    }
    qsort(HTCur, count, sizeof(HTBox), HTBoxCompare);
    NSMutableArray *moved = [NSMutableArray array], *jumps = [NSMutableArray array], *toggled = [NSMutableArray array];
    NSUInteger movedCount = 0, toggles = 0, reflows = 0, i = 0, j = 0;
    while (i < count && j < HTPrevCount) {
        HTBox *c = &HTCur[i], *p = &HTPrev[j];
        if (c->view < p->view) { i++; continue; }
        if (c->view > p->view) { j++; continue; }
        BOOL changed = NO;
        if (c->hidden != p->hidden) {
            toggles++; changed = YES;
            if (toggled.count < 4) {
                __unsafe_unretained UIView *v = (__bridge UIView *)c->view;
                [toggled addObject:[NSString stringWithFormat:@"%@ %@ at(%.0f,%.0f %.0fx%.0f)", HTName(v), c->hidden ? @"hid" : @"shown",
                    c->rect.origin.x, c->rect.origin.y, c->rect.size.width, c->rect.size.height]];
            }
        }
        else if (!c->hidden && (HTDiff(c->rect.origin.x, p->rect.origin.x) || HTDiff(c->rect.origin.y, p->rect.origin.y) ||
                                HTDiff(c->rect.size.width, p->rect.size.width) || HTDiff(c->rect.size.height, p->rect.size.height))) {
            changed = YES;
            // A view changing on consecutive frames is an animation or a
            // progress bar; report only the first frame of a change.
            if (p->streak == 0) {
                movedCount++;
                if (moved.count < 5) {
                    __unsafe_unretained UIView *v = (__bridge UIView *)c->view;
                    [moved addObject:[NSString stringWithFormat:@"%@ d(%.0f,%.0f,%.0f,%.0f) at(%.0f,%.0f %.0fx%.0f)",
                        HTName(v),
                        c->rect.origin.x - p->rect.origin.x, c->rect.origin.y - p->rect.origin.y,
                        c->rect.size.width - p->rect.size.width, c->rect.size.height - p->rect.size.height,
                        c->rect.origin.x, c->rect.origin.y, c->rect.size.width, c->rect.size.height]];
                }
            }
        }
        if (c->scroll && p->scroll && !c->hidden) {
            // Offset change while nobody touches or flings it = content jump.
            if (!c->moving && !p->moving && (HTDiff(c->offset.y, p->offset.y) || HTDiff(c->offset.x, p->offset.x)) && p->streak == 0) {
                changed = YES;
                if (jumps.count < 4) {
                    __unsafe_unretained UIView *v = (__bridge UIView *)c->view;
                    [jumps addObject:[NSString stringWithFormat:@"%@ offset d(%.0f,%.0f)", HTName(v),
                        c->offset.x - p->offset.x, c->offset.y - p->offset.y]];
                }
            }
            if (HTDiff(c->content.height, p->content.height) || HTDiff(c->content.width, p->content.width)) reflows++;
        }
        c->streak = changed ? (uint8_t)MIN(p->streak + 1, 250) : 0;
        i++; j++;
    }
    memcpy(HTPrev, HTCur, count * sizeof(HTBox)); HTPrevCount = count;
    if (!movedCount && !toggles && !jumps.count) { if (reflows) HTAdd(@"content-reflows", reflows); return; }
    HTAdd(@"layout-shifts", movedCount); HTAdd(@"visibility-toggles", toggles); HTAdd(@"offset-jumps", jumps.count);
    if (reflows) HTAdd(@"content-reflows", reflows);
    if (HTShiftsThisVisit >= HTMaxShiftsPerVisit) return;
    HTShiftsThisVisit++;
    NSMutableDictionary *fields = [@{@"moved": @(movedCount), @"toggles": @(toggles)} mutableCopy];
    if (moved.count) fields[@"views"] = moved;
    if (toggled.count) fields[@"toggled"] = toggled;
    if (jumps.count) fields[@"offset-jumps"] = jumps;
    if (reflows) fields[@"reflows"] = @(reflows);
    HTEvent(@"shift", now, fields);
}

// ---- frame pacing ----------------------------------------------------------------
@interface HTTicker : NSObject
@end
@implementation HTTicker
- (void)tick:(CADisplayLink *)link {
    CFTimeInterval now = CACurrentMediaTime();
    // Measure the gap before the disarm check so a stall that outlasts the
    // armed window is still counted.
    BOOL expired = now > HTArmedUntil;
    if (HTPrevTick > 0) {
        double frame = MAX((link.targetTimestamp - link.timestamp) * 1000, 4);
        double gap = (link.timestamp - HTPrevTick) * 1000;
        HTAdd(@"armed-ms", gap); HTAdd(@"frames", 1);
        if (gap > MAX(HTHitchMs, frame * 2)) {
            HTAdd(@"hitches", 1); HTAdd(@"hitch-ms", gap - frame); HTMax(@"worst-frame-ms", gap);
            if (gap >= HTBigHitchMs) HTEvent(@"hitch", now, @{@"ms": @(round(gap))});
        }
    }
    if (expired) { link.paused = YES; HTPrevTick = 0; HTPrevCount = 0; HTScheduleFlush(); return; }
    HTPrevTick = link.timestamp;
    if (!HTWalkDisabled) HTWalkLayout(now);
    HTSelfMs += (CACurrentMediaTime() - now) * 1000; HTSelfTicks++;
    if (HTSelfTicks > 600 && HTSelfMs / HTSelfTicks > 0.4) { HTWalkDisabled = YES; HTCrumb(@"telemetry:layout-diff-disabled"); }
}
@end
static HTTicker *HTTickerTarget;
static void HTArm(CFTimeInterval seconds) {
    CFTimeInterval until = CACurrentMediaTime() + seconds;
    if (until > HTArmedUntil) HTArmedUntil = until;
    if (HTLink.paused && UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) HTLink.paused = NO;
}

// ---- hangs -------------------------------------------------------------------------
static void HTRunLoopObserver(CFRunLoopObserverRef observer, CFRunLoopActivity activity, void *info) {
    (void)observer; (void)info;
    CFTimeInterval now = CACurrentMediaTime();
    if (HTLastActivity > 0 && HTLastActivityKind != kCFRunLoopBeforeWaiting) {
        double busy = (now - HTLastActivity) * 1000;
        if (busy >= HTHangMs && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            HTAdd(@"hangs", 1); HTAdd(@"hang-ms", busy); HTMax(@"worst-hang-ms", busy);
            HTEvent(@"hang", now, @{@"ms": @(round(busy))});
            HTScheduleFlush();
        }
    }
    HTLastActivity = now; HTLastActivityKind = activity;
}

// ---- MetricKit (hang/crash stacks, daily metrics; delivered by iOS) --------------
@interface HTMetrics : NSObject <MXMetricManagerSubscriber>
@end
@implementation HTMetrics
static void HTSavePayload(NSString *kind, NSData *json) {
    if (!json.length || !HTDir) return;
    NSString *name = [NSString stringWithFormat:@"metrickit-%@-%.0f-%u.json", kind, NSDate.date.timeIntervalSince1970, arc4random_uniform(1000)];
    [json writeToFile:[HTDir stringByAppendingPathComponent:name] atomically:YES];
}
- (void)didReceiveMetricPayloads:(NSArray<MXMetricPayload *> *)payloads {
    for (MXMetricPayload *p in payloads) HTSavePayload(@"metrics", p.JSONRepresentation);
}
- (void)didReceiveDiagnosticPayloads:(NSArray<MXDiagnosticPayload *> *)payloads API_AVAILABLE(ios(14.0)) {
    for (MXDiagnosticPayload *p in payloads) HTSavePayload(@"diagnostics", p.JSONRepresentation);
}
@end
static HTMetrics *HTMetricsSubscriber;

// ---- public hooks for app-specific modules (looked up with dlsym) ----------------
// Breadcrumb label: fixed, content-free strings only. Any thread.
__attribute__((visibility("default"))) void HarleyTelemetryMark(const char *label) {
    if (!label) return;
    NSString *copy = @(label);
    if (NSThread.isMainThread) { if (HTCrumbs) HTCrumb(copy); return; }
    dispatch_async(dispatch_get_main_queue(), ^{ if (HTCrumbs) HTCrumb(copy); });
}
// Adds `value` to a per-screen counter "x-<key>" (e.g. time spent in a hook).
__attribute__((visibility("default"))) void HarleyTelemetryCount(const char *key, double value) {
    if (!key) return;
    NSString *name = [@"x-" stringByAppendingString:@(key)];
    void (^apply)(void) = ^{ if (HTScreens) HTAdd(name, value); };
    if (NSThread.isMainThread) apply(); else dispatch_async(dispatch_get_main_queue(), apply);
}
// Records a notable app-specific event (e.g. a slow hook) with context.
__attribute__((visibility("default"))) void HarleyTelemetryEvent(const char *kind, double ms) {
    if (!kind) return;
    NSString *name = @(kind); CFTimeInterval now = CACurrentMediaTime();
    void (^apply)(void) = ^{ if (HTEvents) HTEvent(name, now, @{@"ms": @(round(ms * 10) / 10)}); };
    if (NSThread.isMainThread) apply(); else dispatch_async(dispatch_get_main_queue(), apply);
}

// ---- install -----------------------------------------------------------------------
static BOOL HTIsContainer(UIViewController *vc) {
    return [vc isKindOfClass:UINavigationController.class] || [vc isKindOfClass:UITabBarController.class] ||
           [vc isKindOfClass:UIPageViewController.class] || [vc isKindOfClass:UISplitViewController.class];
}
// A "screen" is a full-size controller in a normal-level window that is not
// a child of another content controller (keyboard/tracking windows and
// embedded child pages are breadcrumbs, not screens).
static BOOL HTIsScreen(UIViewController *vc) {
    if (!vc.isViewLoaded || !vc.view.window || HTIsContainer(vc)) return NO;
    if (vc.view.window.windowLevel != UIWindowLevelNormal) return NO;
    UIViewController *parent = vc.parentViewController;
    if (parent && !HTIsContainer(parent)) return NO;
    CGSize s = vc.view.bounds.size, w = vc.view.window.bounds.size;
    return s.width >= w.width * 0.9 && s.height >= w.height * 0.6;
}
static char HTWillAppearKey;
static void HTHookAppearance(void) {
    Class cls = UIViewController.class;
    SEL will = @selector(viewWillAppear:), did = @selector(viewDidAppear:);
    Method wm = class_getInstanceMethod(cls, will), dm = class_getInstanceMethod(cls, did);
    if (!wm || !dm) return;
    IMP wOrig = method_getImplementation(wm), dOrig = method_getImplementation(dm);
    method_setImplementation(wm, imp_implementationWithBlock(^(UIViewController *self, BOOL animated) {
        ((void (*)(id, SEL, BOOL))wOrig)(self, will, animated);
        if (!NSThread.isMainThread || HTIsContainer(self)) return;
        objc_setAssociatedObject(self, &HTWillAppearKey, @(CACurrentMediaTime()), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        HTArm(HTAppearArm);
    }));
    method_setImplementation(dm, imp_implementationWithBlock(^(UIViewController *self, BOOL animated) {
        ((void (*)(id, SEL, BOOL))dOrig)(self, did, animated);
        if (!NSThread.isMainThread || HTIsContainer(self)) return;
        NSString *name = HTName(self);
        HTCrumb([@"appear:" stringByAppendingString:name]);
        if (!HTIsScreen(self)) return;
        CFTimeInterval now = CACurrentMediaTime();
        HTScreen = name; HTScreenSince = now; HTShiftsThisVisit = 0;
        HTAdd(@"appearances", 1);
        NSNumber *start = objc_getAssociatedObject(self, &HTWillAppearKey);
        if (start != nil) {
            double ms = (now - start.doubleValue) * 1000;
            HTAdd(@"appear-ms", ms); HTMax(@"worst-appear-ms", ms);
            if (ms > 700) HTEvent(@"slow-appear", now, @{@"ms": @(round(ms)), @"animated": @(animated)});
        }
    }));
}
static void HTHookTouches(void) {
    SEL sel = @selector(sendEvent:);
    Method m = class_getInstanceMethod(UIApplication.class, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(UIApplication *self, UIEvent *event) {
        if (event.type == UIEventTypeTouches) {
            NSInteger down = 0;
            for (UITouch *t in event.allTouches)
                if (t.phase != UITouchPhaseEnded && t.phase != UITouchPhaseCancelled) down++;
            if (down && !HTTouchesDown) HTCrumb(@"touch-down");
            HTTouchesDown = down;
            HTArm(HTTouchArm);
        }
        ((void (*)(id, SEL, id))orig)(self, sel, event);
    }));
}

__attribute__((constructor)) static void HTInstall(void) {
    @autoreleasepool {
        HTStart = CACurrentMediaTime(); HTScreenSince = HTStart;
        HTScreens = [NSMutableDictionary dictionary]; HTEvents = [NSMutableArray array]; HTCrumbs = [NSMutableArray array];
        HTIO = dispatch_queue_create("HarleyTelemetry.io", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        NSString *cache = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        HTDir = [cache stringByAppendingPathComponent:@"HarleyTelemetry"];
        NSString *dir = HTDir;
        NSDateFormatter *format = [NSDateFormatter new];
        format.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        format.dateFormat = @"yyyyMMdd-HHmmss";
        HTPath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%d.json", [format stringFromDate:NSDate.date], getpid()]];
        dispatch_async(HTIO, ^{
            NSFileManager *files = NSFileManager.defaultManager;
            [files createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            for (NSString *prefix in @[@"2", @"metrickit-"]) {
                NSMutableArray *matching = [NSMutableArray array];
                for (NSString *name in [files contentsOfDirectoryAtPath:dir error:nil])
                    if ([name hasPrefix:prefix]) [matching addObject:name];
                [matching sortUsingSelector:@selector(compare:)];
                for (NSInteger i = 0; i + 12 < (NSInteger)matching.count; i++)
                    [files removeItemAtPath:[dir stringByAppendingPathComponent:matching[i]] error:nil];
            }
        });
        HTHookAppearance();
        HTHookTouches();
        dispatch_async(dispatch_get_main_queue(), ^{
            HTTickerTarget = [HTTicker new];
            HTLink = [CADisplayLink displayLinkWithTarget:HTTickerTarget selector:@selector(tick:)];
            HTLink.paused = YES;
            [HTLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
            CFRunLoopObserverRef observer = CFRunLoopObserverCreate(NULL, kCFRunLoopAllActivities, true, LONG_MIN, HTRunLoopObserver, NULL);
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, kCFRunLoopCommonModes);
            CFRelease(observer);
            HTMetricsSubscriber = [HTMetrics new];
            [MXMetricManager.sharedManager addSubscriber:HTMetricsSubscriber];
            HTArm(HTAppearArm);
        });
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        NSDictionary<NSString *, NSString *> *crumbs = @{
            UIKeyboardWillShowNotification: @"keyboard-show", UIKeyboardWillHideNotification: @"keyboard-hide",
            UIApplicationDidBecomeActiveNotification: @"active", UIApplicationWillResignActiveNotification: @"resign-active",
            UIApplicationDidEnterBackgroundNotification: @"background", UIApplicationWillEnterForegroundNotification: @"foreground",
            UITextFieldTextDidChangeNotification: @"text-change", UITextViewTextDidChangeNotification: @"text-change"};
        [crumbs enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *label, BOOL *stop) {
            (void)stop;
            [nc addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                (void)note;
                HTCrumb(label);
                if ([label hasPrefix:@"keyboard"] || [label isEqualToString:@"text-change"] || [label isEqualToString:@"foreground"]) HTArm(HTKeyboardArm);
                if ([label isEqualToString:@"resign-active"] || [label isEqualToString:@"background"]) {
                    HTLink.paused = YES; HTPrevTick = 0; HTPrevCount = 0; HTLastActivity = 0;
                    HTDirty = YES; HTFlush();
                }
                if ([label isEqualToString:@"active"]) HTLastActivity = 0;
            }];
        }];
    }
}
