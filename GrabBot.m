#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach/mach_time.h>
#import <string.h>
#import <math.h>

#pragma mark - Exact Grab Accessibility Identifiers (Verified from Dump)

static NSString * const kAIDCheckoutPage       = @"food_basket_page_view";
static NSString * const kAIDCheckoutPromoRow   = @"food_basket_promo_view_identifier";
static NSString * const kAIDCheckoutPromoTitle = @"food_basket_promo_view_title_identifier";
static NSString * const kAIDCheckoutTotalPrice = @"food_basket_totalPrice_label";
static NSString * const kAIDCheckoutPlaceOrder = @"food_basket_place_order_button";

static NSString * const kAIDPromoTopBar        = @"a11y_id_stackable_offer_list_topbarView";
static NSString * const kAIDPromoCellPrefix    = @"a11y_id_stackable_offer_list_cell_";
static NSString * const kAIDPromoHeading       = @"duxton_listitem_content_heading";
static NSString * const kAIDPromoBody          = @"duxton_listitem_content_body";
static NSString * const kAIDPromoCheckbox      = @"duxton_checkbox";
static NSString * const kAIDPromoSearchCtrl    = @"a11y_id_stackable_offer_list_searchTextField";
static NSString * const kAIDPromoSearchTF      = @"a11y_id_duxton_search_field_text_field_";

#pragma mark - Paths & Monotonic Clock

static NSString *gb_config_path(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES);
    NSString *libDir = paths.firstObject ?: NSTemporaryDirectory();
    return [libDir stringByAppendingPathComponent:@"Preferences/.gb_bot_v4_cfg.plist"];
}

static NSString *gb_log_file_path(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docDir = paths.firstObject ?: NSTemporaryDirectory();
    return [docDir stringByAppendingPathComponent:@"GrabBot_log.txt"];
}

static double gb_now_monotonic_ms(void) {
    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) {
        mach_timebase_info(&tb);
    }
    uint64_t t = mach_absolute_time();
    return ((double)t * (double)tb.numer / (double)tb.denom) / 1e6;
}

#pragma mark - Telemetry Logger

@interface GBLogger : NSObject
@property (nonatomic, strong) NSMutableArray<NSString *> *lines;
@property (nonatomic, strong) NSDateFormatter *timeFmt;
@property (nonatomic, assign) double sessionOriginMs;
@property (nonatomic, copy) void (^onLogUpdated)(void);
+ (instancetype)shared;
- (void)markSessionOrigin;
- (void)log:(NSString *)format, ... NS_FORMAT_FUNCTION(1,2);
- (void)clear;
- (NSString *)fullLogText;
- (NSString *)tailLogText:(NSUInteger)maxLines;
@end

@implementation GBLogger

+ (instancetype)shared {
    static GBLogger *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [GBLogger new]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lines = [NSMutableArray array];
        _timeFmt = [[NSDateFormatter alloc] init];
        _timeFmt.dateFormat = @"HH:mm:ss.SSS";
        _timeFmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        _sessionOriginMs = 0.0;
    }
    return self;
}

- (void)markSessionOrigin {
    @synchronized(self) {
        self.sessionOriginMs = gb_now_monotonic_ms();
    }
}

- (void)log:(NSString *)format, ... {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSString *ts = [self.timeFmt stringFromDate:[NSDate date]];
    @synchronized(self) {
        NSString *deltaStr = @"";
        if (self.sessionOriginMs > 0.0) {
            double d = gb_now_monotonic_ms() - self.sessionOriginMs;
            if (d >= 0.0 && d < 600000.0) {
                deltaStr = [NSString stringWithFormat:@" +%04.0fms", d];
            }
        }
        NSString *entry = [NSString stringWithFormat:@"[%@%@] %@", ts, deltaStr, msg];
        [self.lines addObject:entry];
        if (self.lines.count > 1500) {
            [self.lines removeObjectAtIndex:0];
        }

        NSData *data = [[entry stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
        NSString *path = gb_log_file_path();
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [data writeToFile:path atomically:YES];
        } else {
            NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
            if (fh) {
                [fh seekToEndReturningOffset:NULL error:nil];
                [fh writeData:data error:nil];
                [fh closeAndReturnError:nil];
            }
        }
    }

    if (self.onLogUpdated) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.onLogUpdated) self.onLogUpdated();
        });
    }
}

- (void)clear {
    @synchronized(self) {
        [self.lines removeAllObjects];
        self.sessionOriginMs = 0.0;
        [[NSFileManager defaultManager] removeItemAtPath:gb_log_file_path() error:nil];
    }
    if (self.onLogUpdated) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.onLogUpdated) self.onLogUpdated();
        });
    }
}

- (NSString *)fullLogText {
    @synchronized(self) {
        if (self.lines.count == 0) {
            NSString *disk = [NSString stringWithContentsOfFile:gb_log_file_path() encoding:NSUTF8StringEncoding error:nil];
            return disk.length > 0 ? disk : @"(Log empty)";
        }
        return [self.lines componentsJoinedByString:@"\n"];
    }
}

- (NSString *)tailLogText:(NSUInteger)maxLines {
    @synchronized(self) {
        if (self.lines.count == 0) return @"(No logs yet)";
        NSUInteger start = (self.lines.count > maxLines) ? (self.lines.count - maxLines) : 0;
        NSArray *sub = [self.lines subarrayWithRange:NSMakeRange(start, self.lines.count - start)];
        return [sub componentsJoinedByString:@"\n"];
    }
}

@end

#define GBLog(fmt, ...) [[GBLogger shared] log:fmt, ##__VA_ARGS__]

#pragma mark - Server Clock Sync & Ping

@interface GBClockSync : NSObject
@property (nonatomic, assign) double lastRttMs;
@property (nonatomic, assign) double estimatedDriftMs;
@property (nonatomic, assign) BOOL synced;
+ (instancetype)shared;
- (void)syncWithCompletion:(void (^)(double rttMs, double driftMs, BOOL ok))completion;
@end

@implementation GBClockSync

+ (instancetype)shared {
    static GBClockSync *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [GBClockSync new]; });
    return inst;
}

- (void)syncWithCompletion:(void (^)(double, double, BOOL))completion {
    NSURL *url = [NSURL URLWithString:@"https://www.grab.com/"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:3.5];
    req.HTTPMethod = @"HEAD";

    double t0 = gb_now_monotonic_ms();
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        double t1 = gb_now_monotonic_ms();
        double rtt = t1 - t0;
        double drift = 0.0;
        BOOL ok = NO;

        if (!error && [response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
            NSString *dateHdr = http.allHeaderFields[@"Date"] ?: http.allHeaderFields[@"date"];
            if (dateHdr.length > 0) {
                NSDateFormatter *rfc = [[NSDateFormatter alloc] init];
                rfc.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
                rfc.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"GMT"];
                rfc.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss zzz";
                NSDate *srvDate = [rfc dateFromString:dateHdr];
                if (srvDate) {
                    NSTimeInterval srvEpoch = [srvDate timeIntervalSince1970] + 0.5 + (rtt / 2000.0);
                    NSTimeInterval localEpoch = [[NSDate date] timeIntervalSince1970];
                    drift = (srvEpoch - localEpoch) * 1000.0;
                }
            }
            ok = YES;
        }

        self.lastRttMs = rtt;
        self.estimatedDriftMs = drift;
        self.synced = ok;

        GBLog(@"CLOCK SYNC: ok=%@ RTT=%.1fms EstDrift=%+.0fms (suggest offset ~%.0fms)",
              ok ? @"YES" : @"NO", rtt, drift, -(rtt * 0.65));

        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(rtt, drift, ok);
        });
    }] resume];
}

@end

#pragma mark - UI Scanner & Multi-Layer Tap Engine

static UIWindowScene *gb_active_scene(void) {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] &&
            scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
    }
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

static NSArray<UIWindow *> *gb_app_windows(void) {
    UIWindowScene *scene = gb_active_scene();
    if (!scene) return @[];
    NSMutableArray<UIWindow *> *res = [NSMutableArray array];
    for (UIWindow *w in scene.windows) {
        if (w.hidden || w.alpha < 0.05) continue;
        NSString *cls = NSStringFromClass([w class]);
        if ([cls containsString:@"OverlayWindow"] ||
            [cls containsString:@"DSOverlay"] ||
            [cls containsString:@"GBOverlay"] ||
            [cls containsString:@"IGG"] ||
            [cls containsString:@"iGameGod"]) {
            continue;
        }
        [res addObject:w];
    }
    return res;
}

static void gb_collect_visible_views(UIView *root, UIWindow *win, NSMutableArray<UIView *> *outList) {
    if (!root || root.hidden || root.alpha < 0.05) return;
    CGRect r = [root convertRect:root.bounds toView:win];
    if (r.size.width > 0.5 && r.size.height > 0.5 && CGRectIntersectsRect(r, win.bounds)) {
        [outList addObject:root];
    }
    for (UIView *sub in root.subviews) {
        gb_collect_visible_views(sub, win, outList);
    }
}

static NSArray<UIView *> *gb_all_visible_views(void) {
    NSMutableArray<UIView *> *list = [NSMutableArray array];
    for (UIWindow *w in gb_app_windows()) {
        gb_collect_visible_views(w, w, list);
    }
    return list;
}

static UIView *gb_find_view_by_aid(NSArray<UIView *> *views, NSString *aid) {
    // Search in reverse so topmost presented views win over background Home views
    for (NSInteger i = (NSInteger)views.count - 1; i >= 0; i--) {
        UIView *v = views[i];
        if ([v.accessibilityIdentifier isEqualToString:aid]) {
            return v;
        }
    }
    return nil;
}

static UIView *gb_find_descendant_by_aid(UIView *root, NSString *aid) {
    if (!root || root.hidden || root.alpha < 0.05) return nil;
    if ([root.accessibilityIdentifier isEqualToString:aid]) return root;
    for (UIView *sub in root.subviews) {
        UIView *found = gb_find_descendant_by_aid(sub, aid);
        if (found) return found;
    }
    return nil;
}

static UIView *gb_find_interactive_descendant(UIView *root) {
    if (!root || root.hidden || root.alpha < 0.05) return nil;
    for (UIView *sub in root.subviews) {
        UIView *deeper = gb_find_interactive_descendant(sub);
        if (deeper) return deeper;
    }
    if ([root isKindOfClass:[UIControl class]] && ((UIControl *)root).enabled) {
        return root;
    }
    for (UIGestureRecognizer *gr in root.gestureRecognizers) {
        if ([gr isKindOfClass:[UITapGestureRecognizer class]] && gr.enabled) {
            return root;
        }
    }
    return nil;
}

static NSString *gb_label_text(UILabel *lbl) {
    if (!lbl) return @"";
    if (lbl.text.length > 0) return lbl.text;
    if (lbl.attributedText.length > 0) return lbl.attributedText.string ?: @"";
    return @"";
}

static BOOL gb_label_is_strikethrough(UILabel *lbl) {
    if (!lbl || lbl.attributedText.length == 0) return NO;
    id strike = [lbl.attributedText attribute:NSStrikethroughStyleAttributeName atIndex:0 effectiveRange:NULL];
    return ([strike isKindOfClass:[NSNumber class]] && [strike integerValue] != 0);
}

static BOOL gb_color_is_greyed_out(UIColor *color) {
    if (!color) return NO;
    CGColorRef cg = color.CGColor;
    size_t count = CGColorGetNumberOfComponents(cg);
    const CGFloat *c = CGColorGetComponents(cg);
    if (!c) return NO;

    CGFloat r = 0, g = 0, b = 0, a = 1;
    if (count == 2) {
        r = g = b = c[0];
        a = c[1];
    } else if (count >= 4) {
        r = c[0]; g = c[1]; b = c[2]; a = c[3];
    } else {
        return NO;
    }

    if (a < 0.55) return YES;
    CGFloat maxDiff = MAX(fabs(r - g), MAX(fabs(g - b), fabs(r - b)));
    CGFloat brightness = (r + g + b) / 3.0;
    return (maxDiff < 0.08 && brightness > 0.46);
}

static BOOL gb_color_is_green(UIColor *color) {
    if (!color) return NO;
    CGColorRef cg = color.CGColor;
    size_t count = CGColorGetNumberOfComponents(cg);
    const CGFloat *c = CGColorGetComponents(cg);
    if (!c || count < 4) return NO;
    CGFloat r = c[0], g = c[1], b = c[2], a = c[3];
    return (a > 0.70 && g > 0.42 && g > (r * 1.30) && g > (b * 1.20));
}

static BOOL gb_invoke_tap_gesture(UIGestureRecognizer *gr) {
    if (!gr || !gr.enabled) return NO;
    @try {
        id targetsObj = [gr valueForKey:@"_targets"];
        if (![targetsObj isKindOfClass:[NSArray class]]) return NO;
        for (id pair in (NSArray *)targetsObj) {
            Ivar targetIvar = class_getInstanceVariable([pair class], "_target");
            Ivar actionIvar = class_getInstanceVariable([pair class], "_action");
            if (!targetIvar || !actionIvar) continue;

            id tObj = object_getIvar(pair, targetIvar);
            const uint8_t *base = (const uint8_t *)(__bridge const void *)pair;
            SEL act = NULL;
            memcpy(&act, base + ivar_getOffset(actionIvar), sizeof(SEL));

            if (tObj && act && [tObj respondsToSelector:act]) {
                NSMethodSignature *sig = [tObj methodSignatureForSelector:act];
                if (sig && sig.numberOfArguments == 2) {
                    ((void (*)(id, SEL))objc_msgSend)(tObj, act);
                } else {
                    ((void (*)(id, SEL, id))objc_msgSend)(tObj, act, gr);
                }
                GBLog(@"  -> Invoked TapGesture <%@ %s>", NSStringFromClass([tObj class]), sel_getName(act));
                return YES;
            }
        }
    } @catch (NSException *ex) {
        GBLog(@"  -> Gesture exception: %@", ex.reason);
    }
    return NO;
}

static BOOL gb_fire_control(UIControl *ctrl) {
    if (!ctrl || !ctrl.enabled || !ctrl.userInteractionEnabled) return NO;
    UIControlEvents evs = ctrl.allControlEvents;
    if (evs == 0) return NO;

    UIControlEvents toFire = UIControlEventTouchUpInside;
    if (evs & UIControlEventTouchUpInside) {
        toFire = UIControlEventTouchUpInside;
    } else if (evs & UIControlEventPrimaryActionTriggered) {
        toFire = UIControlEventPrimaryActionTriggered;
    } else if (evs & UIControlEventValueChanged) {
        toFire = UIControlEventValueChanged;
    } else if (evs & UIControlEventTouchDown) {
        toFire = UIControlEventTouchDown;
    }
    [ctrl sendActionsForControlEvents:toFire];
    GBLog(@"  -> Fired UIControl <%@> ev=0x%lx", NSStringFromClass([ctrl class]), (unsigned long)toFire);
    return YES;
}

static BOOL gb_trigger_tap_on_view(UIView *target, NSString *tag) {
    if (!target || !target.window) {
        GBLog(@"TAP FAIL [%@]: nil target/window", tag);
        return NO;
    }

    UIWindow *win = target.window;
    CGRect rect = [target convertRect:target.bounds toView:win];
    CGPoint pt = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    GBLog(@"TAP [%@] <%@> aid='%@' @ (%.1f, %.1f)", tag, NSStringFromClass([target class]), target.accessibilityIdentifier ?: @"", pt.x, pt.y);

    // Layer 1: Check target and superview chain
    UIView *cur = target;
    while (cur) {
        if ([cur isKindOfClass:[UIControl class]]) {
            if (gb_fire_control((UIControl *)cur)) return YES;
        }

        for (UIGestureRecognizer *gr in cur.gestureRecognizers) {
            if ([gr isKindOfClass:[UITapGestureRecognizer class]] && gr.enabled) {
                if (gb_invoke_tap_gesture(gr)) return YES;
            }
        }

        if ([cur isKindOfClass:[UITableViewCell class]]) {
            UITableViewCell *cell = (UITableViewCell *)cur;
            UIView *sv = cell.superview;
            while (sv && ![sv isKindOfClass:[UITableView class]]) sv = sv.superview;
            if ([sv isKindOfClass:[UITableView class]]) {
                UITableView *tv = (UITableView *)sv;
                NSIndexPath *ip = [tv indexPathForCell:cell];
                if (ip && [tv.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) {
                    [tv.delegate tableView:tv didSelectRowAtIndexPath:ip];
                    GBLog(@"  -> Fired tableView:didSelectRowAtIndexPath: [%ld,%ld]", (long)ip.section, (long)ip.row);
                    return YES;
                }
            }
        }

        if ([cur isKindOfClass:[UICollectionViewCell class]]) {
            UICollectionViewCell *cell = (UICollectionViewCell *)cur;
            UIView *sv = cell.superview;
            while (sv && ![sv isKindOfClass:[UICollectionView class]]) sv = sv.superview;
            if ([sv isKindOfClass:[UICollectionView class]]) {
                UICollectionView *cv = (UICollectionView *)sv;
                NSIndexPath *ip = [cv indexPathForCell:cell];
                if (ip && [cv.delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]) {
                    [cv.delegate collectionView:cv didSelectItemAtIndexPath:ip];
                    GBLog(@"  -> Fired collectionView:didSelectItemAtIndexPath: [%ld,%ld]", (long)ip.section, (long)ip.item);
                    return YES;
                }
            }
        }
        cur = cur.superview;
    }

    // Layer 2: Hit-test deepest interactive view at screen coordinates
    UIView *hit = [win hitTest:pt withEvent:nil];
    if (hit && hit != target) {
        UIView *hc = hit;
        while (hc) {
            if ([hc isKindOfClass:[UIControl class]]) {
                if (gb_fire_control((UIControl *)hc)) return YES;
            }
            for (UIGestureRecognizer *gr in hc.gestureRecognizers) {
                if ([gr isKindOfClass:[UITapGestureRecognizer class]] && gr.enabled) {
                    if (gb_invoke_tap_gesture(gr)) return YES;
                }
            }
            hc = hc.superview;
        }
    }

    GBLog(@"  -> WARN: No interactive handler found for [%@]", tag);
    return NO;
}

static UINavigationController *gb_find_active_nav(UIViewController *vc) {
    if (!vc) return nil;
    if (vc.presentedViewController) {
        UINavigationController *found = gb_find_active_nav(vc.presentedViewController);
        if (found) return found;
    }
    if ([vc isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)vc;
        if (nav.topViewController.presentedViewController) {
            UINavigationController *sub = gb_find_active_nav(nav.topViewController.presentedViewController);
            if (sub) return sub;
        }
        if (nav.viewControllers.count > 1) return nav;
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        return gb_find_active_nav(((UITabBarController *)vc).selectedViewController);
    }
    for (UIViewController *child in vc.childViewControllers) {
        UINavigationController *found = gb_find_active_nav(child);
        if (found) return found;
    }
    return nil;
}

static UIViewController *gb_topmost_vc(void) {
    for (UIWindow *w in gb_app_windows()) {
        UIViewController *vc = w.rootViewController;
        while (vc) {
            if (vc.presentedViewController) {
                vc = vc.presentedViewController;
            } else if ([vc isKindOfClass:[UINavigationController class]]) {
                vc = ((UINavigationController *)vc).topViewController;
            } else if ([vc isKindOfClass:[UITabBarController class]]) {
                vc = ((UITabBarController *)vc).selectedViewController;
            } else {
                return vc;
            }
        }
    }
    return nil;
}

#pragma mark - Exact-ID Grab Screen Detectors & Actions

static NSString *gb_collect_descendant_text(UIView *root) {
    if (!root || !root.window) return @"";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSMutableArray<UIView *> *all = [NSMutableArray array];
    gb_collect_visible_views(root, root.window, all);
    for (UIView *v in all) {
        if ([v isKindOfClass:[UILabel class]]) {
            NSString *t = gb_label_text((UILabel *)v);
            if (t.length > 0) [parts addObject:t];
        } else if ([v isKindOfClass:[UIButton class]]) {
            NSString *t = ((UIButton *)v).currentTitle;
            if (t.length > 0) [parts addObject:t];
        }
    }
    return [parts componentsJoinedByString:@" "];
}

static double gb_parse_baht_string(NSString *raw) {
    if (!raw || raw.length == 0) return -1.0;
    NSString *clean = [raw stringByReplacingOccurrencesOfString:@"," withString:@""];
    clean = [clean stringByReplacingOccurrencesOfString:@" " withString:@""];
    NSRange bahtRange = [clean rangeOfString:@"฿"];
    if (bahtRange.location != NSNotFound) {
        clean = [clean substringFromIndex:bahtRange.location + 1];
    }
    NSScanner *sc = [NSScanner scannerWithString:clean];
    double val = -1.0;
    if ([sc scanDouble:&val] && val >= 0.0 && val < 200000.0) {
        return val;
    }
    return -1.0;
}

static BOOL gb_is_on_promo_screen(void) {
    UIViewController *top = gb_topmost_vc();
    if (top && [NSStringFromClass([top class]) containsString:@"OfferList"]) {
        return YES;
    }
    NSArray<UIView *> *views = gb_all_visible_views();
    return (gb_find_view_by_aid(views, kAIDPromoTopBar) != nil ||
            gb_find_view_by_aid(views, kAIDPromoSearchCtrl) != nil);
}

static BOOL gb_is_on_checkout_screen(void) {
    if (gb_is_on_promo_screen()) return NO;
    NSArray<UIView *> *views = gb_all_visible_views();
    return (gb_find_view_by_aid(views, kAIDCheckoutPage) != nil ||
            gb_find_view_by_aid(views, kAIDCheckoutPlaceOrder) != nil);
}

static double gb_read_checkout_total_price(void) {
    if (gb_is_on_promo_screen()) return -1.0;
    NSArray<UIView *> *views = gb_all_visible_views();

    // Primary: Exact Grab ID (food_basket_totalPrice_label)
    UIView *exact = gb_find_view_by_aid(views, kAIDCheckoutTotalPrice);
    if ([exact isKindOfClass:[UILabel class]]) {
        double p = gb_parse_baht_string(gb_label_text((UILabel *)exact));
        if (p >= 0.0) return p;
    }

    // Fallback: Bottom-left non-strikethrough Baht label
    for (NSInteger i = (NSInteger)views.count - 1; i >= 0; i--) {
        UIView *v = views[i];
        if (![v isKindOfClass:[UILabel class]]) continue;
        UILabel *lbl = (UILabel *)v;
        if (gb_label_is_strikethrough(lbl)) continue;
        NSString *txt = gb_label_text(lbl);
        if (![txt containsString:@"฿"]) continue;
        UIWindow *win = lbl.window;
        CGRect r = [lbl convertRect:lbl.bounds toView:win];
        if (r.origin.y > win.bounds.size.height * 0.78 && r.origin.x < win.bounds.size.width * 0.45) {
            double p = gb_parse_baht_string(txt);
            if (p >= 0.0) return p;
        }
    }
    return -1.0;
}

static UIView *gb_find_checkout_place_order_button(NSString **outTitle) {
    NSArray<UIView *> *views = gb_all_visible_views();
    UIView *exact = gb_find_view_by_aid(views, kAIDCheckoutPlaceOrder);
    if (exact) {
        if (outTitle) *outTitle = gb_collect_descendant_text(exact);
        return exact;
    }
    if (outTitle) *outTitle = @"";
    return nil;
}

static UIView *gb_find_promo_bottom_apply_button(NSString **outTitle) {
    NSArray<UIView *> *views = gb_all_visible_views();
    for (NSInteger i = (NSInteger)views.count - 1; i >= 0; i--) {
        UIView *v = views[i];
        // Never accidentally touch Checkout's Place Order button from Promo screen
        if ([v.accessibilityIdentifier isEqualToString:kAIDCheckoutPlaceOrder]) continue;
        UIWindow *win = v.window;
        if (!win) continue;
        CGRect r = [v convertRect:v.bounds toView:win];
        if (r.origin.y > win.bounds.size.height * 0.78 && r.size.width >= 100 && r.size.height >= 36) {
            if (gb_color_is_green(v.backgroundColor) ||
                ([NSStringFromClass([v class]) containsString:@"GDSButton"] && [v isKindOfClass:[UIControl class]])) {
                if (outTitle) *outTitle = gb_collect_descendant_text(v);
                return v;
            }
        }
    }
    if (outTitle) *outTitle = @"";
    return nil;
}

static BOOL gb_tap_back_from_promo(void) {
    NSArray<UIView *> *views = gb_all_visible_views();

    // Strategy 1: Exact Back Button inside a11y_id_stackable_offer_list_topbarView (never hits Checkout X)
    UIView *topBar = gb_find_view_by_aid(views, kAIDPromoTopBar);
    if (topBar && topBar.window) {
        NSMutableArray<UIView *> *barViews = [NSMutableArray array];
        gb_collect_visible_views(topBar, topBar.window, barViews);
        for (UIView *v in barViews) {
            CGRect r = [v convertRect:v.bounds toView:topBar.window];
            if (r.origin.x < 72 && r.size.width >= 20 && r.size.width <= 64) {
                if ([v isKindOfClass:[UIControl class]] || v.gestureRecognizers.count > 0) {
                    if (gb_trigger_tap_on_view(v, @"PromoTopBarBack")) {
                        return YES;
                    }
                }
            }
        }
    }

    // Strategy 2: Direct UINavigationController pop (0ms animation)
    for (UIWindow *w in gb_app_windows()) {
        UINavigationController *nav = gb_find_active_nav(w.rootViewController);
        if (nav && nav.viewControllers.count > 1) {
            [nav popViewControllerAnimated:NO];
            GBLog(@"BACK -> Popped UINavigationController directly (0ms)");
            return YES;
        }
    }

    // Strategy 3: Dismiss modal if presented modally
    UIViewController *top = gb_topmost_vc();
    if (top && top.presentingViewController) {
        [top dismissViewControllerAnimated:NO completion:nil];
        GBLog(@"BACK -> Dismissed modal VC directly");
        return YES;
    }

    GBLog(@"BACK FAIL: Could not exit Promo screen");
    return NO;
}

static BOOL gb_tap_promo_row_on_checkout(void) {
    NSArray<UIView *> *views = gb_all_visible_views();

    // Strategy 1: Exact Promo Row container (food_basket_promo_view_identifier)
    UIView *row = gb_find_view_by_aid(views, kAIDCheckoutPromoRow);
    if (row && gb_trigger_tap_on_view(row, @"ExactPromoRow")) {
        return YES;
    }

    // Strategy 2: Exact Promo Title label (food_basket_promo_view_title_identifier)
    UIView *titleLbl = gb_find_view_by_aid(views, kAIDCheckoutPromoTitle);
    if (titleLbl && gb_trigger_tap_on_view(titleLbl, @"ExactPromoTitle")) {
        return YES;
    }

    GBLog(@"ERR: '%@' not visible on checkout", kAIDCheckoutPromoRow);
    return NO;
}

static BOOL gb_text_matches_csv_list(NSString *text, NSString *csv) {
    if (text.length == 0 || csv.length == 0) return NO;
    NSArray<NSString *> *parts = [csv componentsSeparatedByString:@","];
    for (NSString *raw in parts) {
        NSString *tok = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (tok.length > 0 && [text rangeOfString:tok options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

// Returns: 1 = tapped active promo checkbox, 0 = matched keyword but locked (no checkbox/grey), -1 = no match
static NSInteger gb_select_active_promo(NSString *keyword, NSString *blacklistCsv) {
    NSString *kw = [keyword stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray<UIView *> *views = gb_all_visible_views();
    BOOL sawLockedMatch = NO;

    // Collect all Grab offer cells (a11y_id_stackable_offer_list_cell_...) sorted top-to-bottom
    NSMutableArray<UIView *> *cells = [NSMutableArray array];
    for (UIView *v in views) {
        if ([v.accessibilityIdentifier hasPrefix:kAIDPromoCellPrefix] ||
            [NSStringFromClass([v class]) containsString:@"StackableOfferList"]) {
            if ([v isKindOfClass:[UITableViewCell class]]) {
                [cells addObject:v];
            }
        }
    }

    [cells sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ya = [a convertRect:a.bounds toView:a.window].origin.y;
        CGFloat yb = [b convertRect:b.bounds toView:b.window].origin.y;
        if (ya < yb) return NSOrderedAscending;
        if (ya > yb) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    for (UIView *cell in cells) {
        UIView *headV = gb_find_descendant_by_aid(cell, kAIDPromoHeading);
        UIView *bodyV = gb_find_descendant_by_aid(cell, kAIDPromoBody);
        NSString *heading = [headV isKindOfClass:[UILabel class]] ? gb_label_text((UILabel *)headV) : @"";
        NSString *body = [bodyV isKindOfClass:[UILabel class]] ? gb_label_text((UILabel *)bodyV) : @"";
        if (heading.length == 0) continue;

        if (gb_text_matches_csv_list(heading, blacklistCsv)) continue;

        BOOL matches = (kw.length == 0)
            ? ([heading containsString:@"%"] || [heading containsString:@"ลด"])
            : ([heading rangeOfString:kw options:NSCaseInsensitiveSearch].location != NSNotFound ||
               [body rangeOfString:kw options:NSCaseInsensitiveSearch].location != NSNotFound);
        if (!matches) continue;

        // Exact Grab rule: Unlocked offers render duxton_checkbox; locked offers do NOT!
        UIView *checkbox = gb_find_descendant_by_aid(cell, kAIDPromoCheckbox);
        BOOL grey = [headV isKindOfClass:[UILabel class]] && gb_color_is_greyed_out(((UILabel *)headV).textColor);

        if (!checkbox || grey) {
            sawLockedMatch = YES;
            GBLog(@"PROMO LOCKED [%@]: '%@' (checkbox=%d grey=%d)",
                  cell.accessibilityIdentifier ?: @"cell", heading, checkbox != nil, grey ? 1 : 0);
            continue;
        }

        GBLog(@"PROMO UNLOCKED! [%@]: '%@' -> Tapping duxton_checkbox",
              cell.accessibilityIdentifier ?: @"cell", heading);

        // Inside duxton_checkbox, the interactive child UIView holds the UITapGestureRecognizer
        UIView *tapTarget = gb_find_interactive_descendant(checkbox) ?: checkbox;
        if (gb_trigger_tap_on_view(tapTarget, @"DuxtonCheckbox")) {
            return 1;
        }
        if (gb_trigger_tap_on_view(cell, @"OfferCellFallback")) {
            return 1;
        }
    }

    return sawLockedMatch ? 0 : -1;
}

static BOOL gb_inject_text_promo_code(NSString *code) {
    if (code.length == 0) return NO;
    NSArray<UIView *> *views = gb_all_visible_views();

    UIView *tfView = gb_find_view_by_aid(views, kAIDPromoSearchTF);
    UITextField *tf = [tfView isKindOfClass:[UITextField class]] ? (UITextField *)tfView : nil;

    if (!tf) {
        UIView *ctrl = gb_find_view_by_aid(views, kAIDPromoSearchCtrl);
        if (ctrl) gb_trigger_tap_on_view(ctrl, @"FocusPromoSearchCtrl");
        return NO;
    }

    [tf becomeFirstResponder];
    tf.text = code;
    [tf sendActionsForControlEvents:UIControlEventEditingChanged];
    [[NSNotificationCenter defaultCenter] postNotificationName:UITextFieldTextDidChangeNotification object:tf];
    GBLog(@"CODE INJECTED: '%@' into %@", code, kAIDPromoSearchTF);

    for (UIView *v in views) {
        if ([v isKindOfClass:[UIButton class]] || [v isKindOfClass:[UILabel class]]) {
            NSString *t = [v isKindOfClass:[UIButton class]] ? (((UIButton *)v).currentTitle ?: @"") : gb_label_text((UILabel *)v);
            t = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([t isEqualToString:@"ใช้"] || [t isEqualToString:@"ใช้เลย"] || [t isEqualToString:@"Apply"] || [t isEqualToString:@"Use"]) {
                gb_trigger_tap_on_view(v, @"ApplyCodeBtn");
                return YES;
            }
        }
    }
    return YES;
}

static void gb_dump_current_screen_tree(void) {
    UIViewController *topVC = gb_topmost_vc();
    NSString *ctaTitle = @"";
    if (gb_is_on_promo_screen()) {
        gb_find_promo_bottom_apply_button(&ctaTitle);
    } else {
        gb_find_checkout_place_order_button(&ctaTitle);
    }

    GBLog(@"================ UI TREE DUMP START ================");
    GBLog(@"TopVC: <%@> | OnPromo=%@ | OnCheckout=%@ | Price=฿%.2f | CTA='%@'",
          topVC ? NSStringFromClass([topVC class]) : @"nil",
          gb_is_on_promo_screen() ? @"YES" : @"NO",
          gb_is_on_checkout_screen() ? @"YES" : @"NO",
          gb_read_checkout_total_price(),
          ctaTitle);

    NSArray<UIView *> *views = gb_all_visible_views();
    NSInteger idx = 0;
    for (UIView *v in views) {
        UIWindow *win = v.window;
        if (!win) continue;
        CGRect r = [v convertRect:v.bounds toView:win];
        NSString *cls = NSStringFromClass([v class]);
        NSString *txt = @"";
        BOOL grey = NO;
        BOOL strike = NO;

        if ([v isKindOfClass:[UILabel class]]) {
            UILabel *l = (UILabel *)v;
            txt = gb_label_text(l);
            grey = gb_color_is_greyed_out(l.textColor);
            strike = gb_label_is_strikethrough(l);
        } else if ([v isKindOfClass:[UIButton class]]) {
            txt = ((UIButton *)v).currentTitle ?: @"";
        } else if ([v isKindOfClass:[UITextField class]]) {
            UITextField *tf = (UITextField *)v;
            txt = [NSString stringWithFormat:@"[TF ph='%@' val='%@']", tf.placeholder ?: @"", tf.text ?: @""];
        }

        BOOL inter = ([v isKindOfClass:[UIControl class]] ||
                      v.gestureRecognizers.count > 0 ||
                      [v isKindOfClass:[UITableViewCell class]] ||
                      [v isKindOfClass:[UICollectionViewCell class]]);
        BOOL green = gb_color_is_green(v.backgroundColor);

        if (txt.length > 0 || inter || green || v.accessibilityIdentifier.length > 0) {
            idx++;
            GBLog(@"#%ld <%@> f=(%.0f,%.0f,%.0f,%.0f) i=%d g=%d grn=%d stk=%d aid='%@' txt='%@'",
                  (long)idx, cls,
                  r.origin.x, r.origin.y, r.size.width, r.size.height,
                  inter ? 1 : 0, grey ? 1 : 0, green ? 1 : 0, strike ? 1 : 0,
                  v.accessibilityIdentifier ?: @"",
                  txt);
        }
    }
    GBLog(@"================ UI TREE DUMP END (%ld nodes / %lu total) ================",
          (long)idx, (unsigned long)views.count);
}

#pragma mark - Finite State Machine (FSM) Sniper Engine

typedef NS_ENUM(NSInteger, GBFSMState) {
    GBFSMIdle = 0,
    GBFSMArmed,
    GBFSMBackToCheckout,
    GBFSMWaitCheckoutReady,
    GBFSMOpenPromo,
    GBFSMWaitPromoAndSelect,
    GBFSMVerifyApplyButton,
    GBFSMWaitPriceDrop,
    GBFSMDone,
    GBFSMAborted
};

static NSString *gb_state_name(GBFSMState st) {
    switch (st) {
        case GBFSMIdle: return @"IDLE";
        case GBFSMArmed: return @"ARMED";
        case GBFSMBackToCheckout: return @"BACK_TO_CHECKOUT";
        case GBFSMWaitCheckoutReady: return @"WAIT_CHECKOUT";
        case GBFSMOpenPromo: return @"OPEN_PROMO";
        case GBFSMWaitPromoAndSelect: return @"SELECT_PROMO";
        case GBFSMVerifyApplyButton: return @"VERIFY_APPLY";
        case GBFSMWaitPriceDrop: return @"WAIT_PRICE_DROP";
        case GBFSMDone: return @"DONE";
        case GBFSMAborted: return @"ABORTED";
    }
    return @"UNKNOWN";
}

@interface GBOverlayWindow : UIWindow
@end

@implementation GBOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}
@end

@interface GrabBotEngine : NSObject
@property (nonatomic, strong) GBOverlayWindow *overlayWindow;
@property (nonatomic, strong) UIButton *floatingBtn;
@property (nonatomic, strong) UIButton *hudButton;

@property (nonatomic, copy) NSString *targetTimeStr;
@property (nonatomic, assign) NSInteger offsetMs;
@property (nonatomic, assign) NSInteger botMode;
@property (nonatomic, copy) NSString *promoKeyword;
@property (nonatomic, copy) NSString *blacklistCsv;
@property (nonatomic, assign) double minDiscount;
@property (nonatomic, assign) double maxAllowedPrice;
@property (nonatomic, assign) NSInteger maxRetries;
@property (nonatomic, assign) BOOL autoOrderEnabled;

@property (nonatomic, assign) GBFSMState state;
@property (nonatomic, strong) NSDate *fireDate;
@property (nonatomic, assign) double stateEnteredMs;
@property (nonatomic, assign) double baselinePrice;
@property (nonatomic, assign) NSInteger retryCount;
@property (nonatomic, assign) BOOL tappedApplyCTA;
@property (nonatomic, strong) dispatch_source_t fsmTimer;

+ (instancetype)shared;
- (void)attachUIWithRetries:(NSInteger)retries;
- (void)saveConfig;
- (void)armBot;
- (void)startImmediateTest;
- (void)abortOrDisarm:(NSString *)reason;
- (void)openControlPanel;
@end

#pragma mark - Mobile-First Dark Control Panel

@interface GBControlPanelVC : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) UILabel *statusBanner;
@property (nonatomic, strong) UIButton *btnArm;
@property (nonatomic, strong) UITextField *tfTime;
@property (nonatomic, strong) UITextField *tfOffset;
@property (nonatomic, strong) UISegmentedControl *segMode;
@property (nonatomic, strong) UITextField *tfKeyword;
@property (nonatomic, strong) UITextField *tfBlacklist;
@property (nonatomic, strong) UITextField *tfMinDiscount;
@property (nonatomic, strong) UITextField *tfMaxPrice;
@property (nonatomic, strong) UITextField *tfRetries;
@property (nonatomic, strong) UISwitch *swAutoOrder;
@property (nonatomic, strong) UITextView *logPreview;
@end

@implementation GBControlPanelVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.07 green:0.08 blue:0.10 alpha:0.98];

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-28]
    ]];

    UIStackView *hdr = [[UIStackView alloc] init];
    hdr.axis = UILayoutConstraintAxisHorizontal;
    hdr.alignment = UIStackViewAlignmentCenter;

    UILabel *title = [[UILabel alloc] init];
    title.text = @"GrabBot v4 (Exact-ID)";
    title.textColor = [UIColor colorWithRed:1.0 green:0.78 blue:0.18 alpha:1.0];
    title.font = [UIFont monospacedSystemFontOfSize:17 weight:UIFontWeightBold];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [closeBtn setTitle:@"Close ✕" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor lightGrayColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];

    [hdr addArrangedSubview:title];
    [hdr addArrangedSubview:closeBtn];
    [stack addArrangedSubview:hdr];

    UIView *bannerWrap = [[UIView alloc] init];
    bannerWrap.backgroundColor = [UIColor colorWithWhite:0.13 alpha:1.0];
    bannerWrap.layer.cornerRadius = 8;
    self.statusBanner = [[UILabel alloc] init];
    self.statusBanner.numberOfLines = 0;
    self.statusBanner.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    self.statusBanner.textColor = [UIColor colorWithRed:0.35 green:1.0 blue:0.6 alpha:1.0];
    self.statusBanner.translatesAutoresizingMaskIntoConstraints = NO;
    [bannerWrap addSubview:self.statusBanner];
    [NSLayoutConstraint activateConstraints:@[
        [self.statusBanner.topAnchor constraintEqualToAnchor:bannerWrap.topAnchor constant:8],
        [self.statusBanner.bottomAnchor constraintEqualToAnchor:bannerWrap.bottomAnchor constant:-8],
        [self.statusBanner.leadingAnchor constraintEqualToAnchor:bannerWrap.leadingAnchor constant:10],
        [self.statusBanner.trailingAnchor constraintEqualToAnchor:bannerWrap.trailingAnchor constant:-10]
    ]];
    [stack addArrangedSubview:bannerWrap];

    UIStackView *row1 = [self makeBtnRow];
    self.btnArm = [self makeBtn:@"SAVE & ARM" color:[UIColor colorWithRed:0.12 green:0.65 blue:0.35 alpha:1.0] action:@selector(armOrStopTapped)];
    [row1 addArrangedSubview:self.btnArm];
    [row1 addArrangedSubview:[self makeBtn:@"TEST NOW" color:[UIColor colorWithRed:0.85 green:0.55 blue:0.10 alpha:1.0] action:@selector(testNowTapped)]];
    [stack addArrangedSubview:row1];

    UIStackView *row2 = [self makeBtnRow];
    [row2 addArrangedSubview:[self makeBtn:@"DUMP UI" color:[UIColor colorWithWhite:0.22 alpha:1.0] action:@selector(dumpUITapped)]];
    [row2 addArrangedSubview:[self makeBtn:@"SYNC PING" color:[UIColor colorWithWhite:0.22 alpha:1.0] action:@selector(syncPingTapped)]];
    [stack addArrangedSubview:row2];

    UIStackView *row3 = [self makeBtnRow];
    [row3 addArrangedSubview:[self makeBtn:@"COPY LOG" color:[UIColor colorWithWhite:0.22 alpha:1.0] action:@selector(copyLogTapped)]];
    [row3 addArrangedSubview:[self makeBtn:@"EXPORT .TXT" color:[UIColor colorWithWhite:0.22 alpha:1.0] action:@selector(exportLogTapped)]];
    [row3 addArrangedSubview:[self makeBtn:@"CLEAR" color:[UIColor colorWithRed:0.45 green:0.16 blue:0.16 alpha:1.0] action:@selector(clearLogTapped)]];
    [stack addArrangedSubview:row3];

    GrabBotEngine *eng = [GrabBotEngine shared];

    self.segMode = [[UISegmentedControl alloc] initWithItems:@[@"Saved Voucher (เลือกคูปอง)", @"Type Code (พิมพ์รหัส)"]];
    self.segMode.selectedSegmentIndex = eng.botMode;
    self.segMode.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
    self.segMode.selectedSegmentTintColor = [UIColor colorWithRed:0.20 green:0.55 blue:0.35 alpha:1.0];
    [self.segMode setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor], NSFontAttributeName: [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]} forState:UIControlStateNormal];
    [stack addArrangedSubview:self.segMode];

    UIStackView *swRow = [[UIStackView alloc] init];
    swRow.axis = UILayoutConstraintAxisHorizontal;
    swRow.alignment = UIStackViewAlignmentCenter;
    UILabel *swLbl = [[UILabel alloc] init];
    swLbl.text = @"Auto-Order (กดสั่งซื้อเมื่อราคาลดจริง)";
    swLbl.textColor = [UIColor whiteColor];
    swLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.swAutoOrder = [[UISwitch alloc] init];
    self.swAutoOrder.on = eng.autoOrderEnabled;
    self.swAutoOrder.onTintColor = [UIColor colorWithRed:0.2 green:0.8 blue:0.45 alpha:1.0];
    [swRow addArrangedSubview:swLbl];
    [swRow addArrangedSubview:self.swAutoOrder];
    [stack addArrangedSubview:swRow];

    UIStackView *timeRow = [self makeBtnRow];
    self.tfTime = [self makeFieldIn:timeRow label:@"Target (HH:mm:ss)" value:eng.targetTimeStr kb:UIKeyboardTypeNumbersAndPunctuation];
    self.tfOffset = [self makeFieldIn:timeRow label:@"Offset (ms)" value:[NSString stringWithFormat:@"%ld", (long)eng.offsetMs] kb:UIKeyboardTypeNumbersAndPunctuation];
    [stack addArrangedSubview:timeRow];

    self.tfKeyword = [self makeFieldIn:stack label:@"Promo Keyword / Code" value:eng.promoKeyword kb:UIKeyboardTypeDefault];
    self.tfBlacklist = [self makeFieldIn:stack label:@"Ignore Keywords (CSV)" value:eng.blacklistCsv kb:UIKeyboardTypeDefault];

    UIStackView *guardRow = [self makeBtnRow];
    self.tfMinDiscount = [self makeFieldIn:guardRow label:@"Min Discount (฿)" value:[NSString stringWithFormat:@"%.0f", eng.minDiscount] kb:UIKeyboardTypeDecimalPad];
    self.tfMaxPrice = [self makeFieldIn:guardRow label:@"Max Price (0=Any)" value:[NSString stringWithFormat:@"%.0f", eng.maxAllowedPrice] kb:UIKeyboardTypeDecimalPad];
    self.tfRetries = [self makeFieldIn:guardRow label:@"Retries" value:[NSString stringWithFormat:@"%ld", (long)eng.maxRetries] kb:UIKeyboardTypeNumberPad];
    [stack addArrangedSubview:guardRow];

    UILabel *logHdr = [[UILabel alloc] init];
    logHdr.text = @"Live Telemetry Log (Documents/GrabBot_log.txt):";
    logHdr.textColor = [UIColor lightGrayColor];
    logHdr.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    [stack addArrangedSubview:logHdr];

    self.logPreview = [[UITextView alloc] init];
    self.logPreview.editable = NO;
    self.logPreview.backgroundColor = [UIColor blackColor];
    self.logPreview.textColor = [UIColor colorWithRed:0.75 green:0.95 blue:0.80 alpha:1.0];
    self.logPreview.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    self.logPreview.layer.cornerRadius = 8;
    [self.logPreview.heightAnchor constraintEqualToConstant:190].active = YES;
    [stack addArrangedSubview:self.logPreview];

    [self refreshStatusAndLog];
    __weak typeof(self) weakSelf = self;
    [GBLogger shared].onLogUpdated = ^{
        [weakSelf refreshStatusAndLog];
    };
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [GBLogger shared].onLogUpdated = nil;
}

- (UITextField *)makeFieldIn:(UIStackView *)parent label:(NSString *)lblTxt value:(NSString *)val kb:(UIKeyboardType)kb {
    UIStackView *box = [[UIStackView alloc] init];
    box.axis = UILayoutConstraintAxisVertical;
    box.spacing = 3;

    UILabel *l = [[UILabel alloc] init];
    l.text = lblTxt;
    l.textColor = [UIColor colorWithWhite:0.72 alpha:1.0];
    l.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];

    UITextField *tf = [[UITextField alloc] init];
    tf.text = val;
    tf.textColor = [UIColor whiteColor];
    tf.backgroundColor = [UIColor colorWithWhite:0.15 alpha:1.0];
    tf.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    tf.layer.cornerRadius = 6;
    tf.keyboardType = kb;
    tf.returnKeyType = UIReturnKeyDone;
    tf.delegate = self;
    tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 8, 10)];
    tf.leftViewMode = UITextFieldViewModeAlways;
    [tf.heightAnchor constraintEqualToConstant:34].active = YES;

    [box addArrangedSubview:l];
    [box addArrangedSubview:tf];
    [parent addArrangedSubview:box];
    return tf;
}

- (UIStackView *)makeBtnRow {
    UIStackView *r = [[UIStackView alloc] init];
    r.axis = UILayoutConstraintAxisHorizontal;
    r.distribution = UIStackViewDistributionFillEqually;
    r.spacing = 8;
    return r;
}

- (UIButton *)makeBtn:(NSString *)title color:(UIColor *)bg action:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.backgroundColor = bg;
    b.titleLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold];
    b.layer.cornerRadius = 8;
    [b.heightAnchor constraintEqualToConstant:38].active = YES;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)applyInputsToEngine {
    [self.view endEditing:YES];
    GrabBotEngine *eng = [GrabBotEngine shared];
    eng.targetTimeStr = self.tfTime.text.length > 0 ? self.tfTime.text : @"11:00:00";
    eng.offsetMs = [self.tfOffset.text integerValue];
    eng.botMode = self.segMode.selectedSegmentIndex;
    eng.promoKeyword = self.tfKeyword.text ?: @"";
    eng.blacklistCsv = self.tfBlacklist.text ?: @"";
    eng.minDiscount = [self.tfMinDiscount.text doubleValue];
    eng.maxAllowedPrice = [self.tfMaxPrice.text doubleValue];
    NSInteger r = [self.tfRetries.text integerValue];
    eng.maxRetries = (r >= 0 && r <= 15) ? r : 4;
    eng.autoOrderEnabled = self.swAutoOrder.on;
    [eng saveConfig];
}

- (void)refreshStatusAndLog {
    GrabBotEngine *eng = [GrabBotEngine shared];
    NSString *cta = @"";
    BOOL onPromo = gb_is_on_promo_screen();
    if (onPromo) {
        gb_find_promo_bottom_apply_button(&cta);
    } else {
        gb_find_checkout_place_order_button(&cta);
    }
    double price = gb_read_checkout_total_price();
    NSString *scr = onPromo ? @"PROMO" : (gb_is_on_checkout_screen() ? @"CHECKOUT" : @"OTHER");
    GBClockSync *clk = [GBClockSync shared];

    BOOL isActive = (eng.state == GBFSMArmed || (eng.state >= GBFSMBackToCheckout && eng.state <= GBFSMWaitPriceDrop));
    [self.btnArm setTitle:isActive ? @"STOP / DISARM" : @"SAVE & ARM" forState:UIControlStateNormal];
    self.btnArm.backgroundColor = isActive ? [UIColor systemRedColor] : [UIColor colorWithRed:0.12 green:0.65 blue:0.35 alpha:1.0];

    NSString *addrWarn = [cta containsString:@"ตรวจสอบที่อยู่"] ? @"\nWARN: กดยืนยันที่อยู่ก่อนเริ่ม!" : @"";
    self.statusBanner.text = [NSString stringWithFormat:
                              @"State: %@ | Screen: %@ | Price: ฿%.2f\n"
                              @"CTA: [%@] | Ping: %.0fms (Drift %+.0fms)%@",
                              gb_state_name(eng.state), scr, price,
                              cta.length > 0 ? cta : @"none",
                              clk.lastRttMs, clk.estimatedDriftMs, addrWarn];

    self.logPreview.text = [[GBLogger shared] tailLogText:80];
    if (self.logPreview.text.length > 0) {
        NSRange endRange = NSMakeRange(self.logPreview.text.length - 1, 1);
        [self.logPreview scrollRangeToVisible:endRange];
    }
}

- (void)armOrStopTapped {
    GrabBotEngine *eng = [GrabBotEngine shared];
    BOOL isActive = (eng.state == GBFSMArmed || (eng.state >= GBFSMBackToCheckout && eng.state <= GBFSMWaitPriceDrop));
    if (isActive) {
        [eng abortOrDisarm:@"Stopped from panel"];
        [self refreshStatusAndLog];
    } else {
        [self applyInputsToEngine];
        [eng armBot];
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)testNowTapped {
    [self applyInputsToEngine];
    [self dismissViewControllerAnimated:YES completion:^{
        [[GrabBotEngine shared] startImmediateTest];
    }];
}

- (void)syncPingTapped {
    [[GBClockSync shared] syncWithCompletion:^(double rtt, double drift, BOOL ok) {
        [self refreshStatusAndLog];
    }];
}

- (void)dumpUITapped {
    [self dismissViewControllerAnimated:YES completion:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            gb_dump_current_screen_tree();
            [UIPasteboard generalPasteboard].string = [[GBLogger shared] fullLogText];
            [[GrabBotEngine shared] openControlPanel];
        });
    }];
}

- (void)copyLogTapped {
    NSString *full = [[GBLogger shared] fullLogText];
    [UIPasteboard generalPasteboard].string = full;
    GBLog(@"Log copied to Clipboard (%lu chars)", (unsigned long)full.length);
}

- (void)exportLogTapped {
    NSString *path = gb_log_file_path();
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [[[GBLogger shared] fullLogText] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    NSURL *url = [NSURL fileURLWithPath:path];
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    [self presentViewController:share animated:YES completion:nil];
}

- (void)clearLogTapped {
    [[GBLogger shared] clear];
    [self refreshStatusAndLog];
}

- (void)closeTapped {
    [self applyInputsToEngine];
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

#pragma mark - GrabBotEngine Implementation

@implementation GrabBotEngine

+ (instancetype)shared {
    static GrabBotEngine *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [GrabBotEngine new]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSDictionary *s = [NSDictionary dictionaryWithContentsOfFile:gb_config_path()];
        _targetTimeStr = s[@"targetTime"] ?: @"11:00:00";
        _offsetMs = s[@"offsetMs"] ? [s[@"offsetMs"] integerValue] : -150;
        _botMode = s[@"botMode"] ? [s[@"botMode"] integerValue] : 0;
        _promoKeyword = s[@"promoKeyword"] ?: @"50%";
        _blacklistCsv = s[@"blacklistCsv"] ?: @"Cashback,GrabCoins,GrabGifts";
        _minDiscount = s[@"minDiscount"] ? [s[@"minDiscount"] doubleValue] : 10.0;
        _maxAllowedPrice = s[@"maxPrice"] ? [s[@"maxPrice"] doubleValue] : 0.0;
        _maxRetries = s[@"maxRetries"] ? [s[@"maxRetries"] integerValue] : 4;
        _autoOrderEnabled = s[@"autoOrder"] ? [s[@"autoOrder"] boolValue] : NO;
        _state = GBFSMIdle;
    }
    return self;
}

- (void)saveConfig {
    NSDictionary *d = @{
        @"targetTime": self.targetTimeStr ?: @"11:00:00",
        @"offsetMs": @(self.offsetMs),
        @"botMode": @(self.botMode),
        @"promoKeyword": self.promoKeyword ?: @"",
        @"blacklistCsv": self.blacklistCsv ?: @"",
        @"minDiscount": @(self.minDiscount),
        @"maxPrice": @(self.maxAllowedPrice),
        @"maxRetries": @(self.maxRetries),
        @"autoOrder": @(self.autoOrderEnabled)
    };
    NSString *dir = [gb_config_path() stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [d writeToFile:gb_config_path() atomically:YES];
}

- (NSDate *)computeNextFireDate {
    NSArray<NSString *> *parts = [self.targetTimeStr componentsSeparatedByString:@":"];
    NSInteger hr = (parts.count > 0) ? [parts[0] integerValue] : 11;
    NSInteger mn = (parts.count > 1) ? [parts[1] integerValue] : 0;
    NSInteger sc = (parts.count > 2) ? [parts[2] integerValue] : 0;

    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *now = [NSDate date];
    NSDateComponents *comps = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:now];
    comps.hour = hr;
    comps.minute = mn;
    comps.second = sc;

    NSDate *target = [cal dateFromComponents:comps];
    target = [target dateByAddingTimeInterval:(self.offsetMs / 1000.0)];
    if ([target timeIntervalSinceDate:now] <= 0.3) {
        target = [target dateByAddingTimeInterval:86400.0];
    }
    return target;
}

- (void)transitionTo:(GBFSMState)newState {
    self.state = newState;
    self.stateEnteredMs = gb_now_monotonic_ms();
    if (newState == GBFSMVerifyApplyButton) {
        self.tappedApplyCTA = NO;
    }
    GBLog(@"FSM -> %@", gb_state_name(newState));
    [self updateHUDAppearance];
}

- (void)startFSMTimer {
    [self stopFSMTimer];
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0), 15 * NSEC_PER_MSEC, 2 * NSEC_PER_MSEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        [weakSelf onFSMTick];
    });
    self.fsmTimer = timer;
    dispatch_resume(timer);
}

- (void)stopFSMTimer {
    if (self.fsmTimer) {
        dispatch_source_cancel(self.fsmTimer);
        self.fsmTimer = nil;
    }
}

- (void)armBot {
    [self stopFSMTimer];
    self.retryCount = 0;
    self.baselinePrice = gb_read_checkout_total_price();
    self.fireDate = [self computeNextFireDate];

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"HH:mm:ss.SSS";
    GBLog(@"================ ARMED (v4 Exact-ID) ================");
    GBLog(@"Fire=%@ (offset=%ldms) Mode=%ld KW='%@' Ignore='%@' MinDisc=฿%.0f MaxPrice=฿%.0f AutoOrder=%@",
          [df stringFromDate:self.fireDate], (long)self.offsetMs, (long)self.botMode,
          self.promoKeyword, self.blacklistCsv, self.minDiscount, self.maxAllowedPrice,
          self.autoOrderEnabled ? @"ON" : @"OFF");

    [[GBClockSync shared] syncWithCompletion:nil];
    [self transitionTo:GBFSMArmed];
    self.hudButton.hidden = NO;
    [self startFSMTimer];
}

- (void)startImmediateTest {
    [self stopFSMTimer];
    self.retryCount = 0;
    self.baselinePrice = gb_read_checkout_total_price();
    [[GBLogger shared] markSessionOrigin];
    GBLog(@"================ TEST FIRE START (v4) ================");
    GBLog(@"BaselinePrice=฿%.2f Mode=%ld KW='%@' AutoOrder=%@",
          self.baselinePrice, (long)self.botMode, self.promoKeyword,
          self.autoOrderEnabled ? @"ON" : @"OFF");

    self.hudButton.hidden = NO;
    [self transitionTo:GBFSMBackToCheckout];
    [self startFSMTimer];
}

- (void)abortOrDisarm:(NSString *)reason {
    [self stopFSMTimer];
    GBLog(@"STOPPED: %@", reason);
    [self transitionTo:(self.state == GBFSMArmed ? GBFSMIdle : GBFSMAborted)];
    if (self.state == GBFSMIdle) {
        self.hudButton.hidden = YES;
    } else {
        [self.hudButton setTitle:[NSString stringWithFormat:@" ABORT: %@ ", reason] forState:UIControlStateNormal];
    }
}

- (void)onFSMTick {
    double elapsed = gb_now_monotonic_ms() - self.stateEnteredMs;

    switch (self.state) {
        case GBFSMArmed: {
            NSTimeInterval rem = [self.fireDate timeIntervalSinceNow];
            if (rem > 0.0) {
                NSString *hudTxt = [NSString stringWithFormat:@" ARMED -%.2fs (Tap=STOP) ", rem];
                [self.hudButton setTitle:hudTxt forState:UIControlStateNormal];
                return;
            }
            [[GBLogger shared] markSessionOrigin];
            GBLog(@"T0 TRIGGERED!");
            [self transitionTo:GBFSMBackToCheckout];
            break;
        }

        case GBFSMBackToCheckout: {
            [self.hudButton setTitle:[NSString stringWithFormat:@" RUNNING #%ld ", (long)(self.retryCount + 1)] forState:UIControlStateNormal];
            if (gb_is_on_promo_screen()) {
                gb_tap_back_from_promo();
                [self transitionTo:GBFSMWaitCheckoutReady];
            } else if (gb_is_on_checkout_screen()) {
                [self transitionTo:GBFSMOpenPromo];
            } else {
                [self transitionTo:GBFSMWaitCheckoutReady];
            }
            break;
        }

        case GBFSMWaitCheckoutReady: {
            if (gb_is_on_checkout_screen()) {
                double p = gb_read_checkout_total_price();
                if (p > 0.0 && self.baselinePrice <= 0.0) {
                    self.baselinePrice = p;
                    GBLog(@"Captured BaselinePrice=฿%.2f on Checkout", p);
                }
                [self transitionTo:GBFSMOpenPromo];
            } else if (elapsed > 900.0) {
                GBLog(@"WARN: Checkout wait timed out (%.0fms), forcing OpenPromo", elapsed);
                [self transitionTo:GBFSMOpenPromo];
            }
            break;
        }

        case GBFSMOpenPromo: {
            if (gb_tap_promo_row_on_checkout()) {
                [self transitionTo:GBFSMWaitPromoAndSelect];
            } else if (elapsed > 600.0) {
                [self retryOrAbort:@"Cannot open Promo row"];
            }
            break;
        }

        case GBFSMWaitPromoAndSelect: {
            if (!gb_is_on_promo_screen()) {
                if (elapsed > 1500.0) {
                    [self retryOrAbort:@"Promo screen did not load"];
                }
                return;
            }

            if (self.botMode == 1) {
                if (gb_inject_text_promo_code(self.promoKeyword)) {
                    [self transitionTo:GBFSMVerifyApplyButton];
                } else if (elapsed > 1500.0) {
                    [self retryOrAbort:@"Promo input field not found"];
                }
            } else {
                NSInteger res = gb_select_active_promo(self.promoKeyword, self.blacklistCsv);
                if (res == 1) {
                    [self transitionTo:GBFSMVerifyApplyButton];
                } else if (elapsed > 1300.0) {
                    NSString *why = (res == 0) ? @"Promo still locked (no checkbox)" : @"Promo keyword not found";
                    [self retryOrAbort:why];
                }
            }
            break;
        }

        case GBFSMVerifyApplyButton: {
            if (gb_is_on_checkout_screen()) {
                [self transitionTo:GBFSMWaitPriceDrop];
                return;
            }
            // In StackableOfferListViewController, check immediately if a bottom Apply/Confirm CTA appears
            if (!self.tappedApplyCTA && gb_is_on_promo_screen()) {
                NSString *ctaTxt = @"";
                UIView *btn = gb_find_promo_bottom_apply_button(&ctaTxt);
                if (btn) {
                    GBLog(@"Promo bottom Apply CTA appeared ['%@'] -> Tapping immediately!", ctaTxt);
                    gb_trigger_tap_on_view(btn, @"PromoApplyCTA");
                    self.tappedApplyCTA = YES;
                    [self transitionTo:GBFSMWaitPriceDrop];
                    return;
                }
            }
            // If ticking checkbox applied promo live without popping, press Back after 450ms
            if (elapsed > 450.0 && gb_is_on_promo_screen()) {
                GBLog(@"Still on Promo after 450ms (no Apply button) -> Tapping Back to Checkout");
                gb_tap_back_from_promo();
                [self transitionTo:GBFSMWaitPriceDrop];
            }
            break;
        }

        case GBFSMWaitPriceDrop: {
            if (!gb_is_on_checkout_screen()) {
                if (elapsed > 2500.0) {
                    [self abortAndDump:@"Did not return to Checkout"];
                }
                return;
            }

            double curPrice = gb_read_checkout_total_price();
            if (curPrice >= 0.0) {
                double discount = (self.baselinePrice > 0.0) ? (self.baselinePrice - curPrice) : 0.0;
                BOOL discountOK = (self.baselinePrice > 0.0)
                    ? (discount >= MAX(0.01, self.minDiscount - 0.01))
                    : YES;
                BOOL maxOK = (self.maxAllowedPrice <= 0.0) || (curPrice <= self.maxAllowedPrice + 0.01);

                if (discountOK && maxOK) {
                    NSString *ctaTitle = @"";
                    UIView *ctaBtn = gb_find_checkout_place_order_button(&ctaTitle);
                    GBLog(@"PRICE VERIFIED! Old=฿%.2f -> New=฿%.2f (Saved=฿%.2f) | CTA='%@'",
                          self.baselinePrice, curPrice, discount, ctaTitle);

                    if ([ctaTitle containsString:@"ตรวจสอบที่อยู่"]) {
                        [self abortAndDump:@"CTA is 'ตรวจสอบที่อยู่' (confirm address first)"];
                        return;
                    }

                    if (self.autoOrderEnabled && ctaBtn) {
                        gb_trigger_tap_on_view(ctaBtn, @"PlaceOrderCTA");
                        [self stopFSMTimer];
                        [self transitionTo:GBFSMDone];
                        [self.hudButton setTitle:[NSString stringWithFormat:@" ORDERED ฿%.0f (-฿%.0f) ", curPrice, discount] forState:UIControlStateNormal];
                        GBLog(@"================ SUCCESS (ORDERED) ================");
                    } else {
                        [self stopFSMTimer];
                        [self transitionTo:GBFSMDone];
                        [self.hudButton setTitle:[NSString stringWithFormat:@" APPLIED ฿%.0f (AutoOrder OFF) ", curPrice] forState:UIControlStateNormal];
                        GBLog(@"================ SUCCESS (PROMO APPLIED, AUTO-ORDER OFF) ================");
                    }
                    return;
                }
            }

            if (elapsed > 2800.0) {
                NSString *msg = [NSString stringWithFormat:@"Price Guard (Old %.0f -> Cur %.0f)", self.baselinePrice, curPrice];
                [self abortAndDump:msg];
            }
            break;
        }

        default:
            [self stopFSMTimer];
            break;
    }
}

- (void)retryOrAbort:(NSString *)reason {
    if (self.retryCount < self.maxRetries) {
        self.retryCount++;
        GBLog(@"RETRY %ld/%ld (%@)", (long)self.retryCount, (long)self.maxRetries, reason);
        [self transitionTo:GBFSMBackToCheckout];
    } else {
        [self abortAndDump:reason];
    }
}

- (void)abortAndDump:(NSString *)reason {
    [self stopFSMTimer];
    GBLog(@"================ ABORTED: %@ ================", reason);
    gb_dump_current_screen_tree();
    [self transitionTo:GBFSMAborted];
    [self.hudButton setTitle:[NSString stringWithFormat:@" ABORT: %@ ", reason] forState:UIControlStateNormal];
}

#pragma mark - Overlay UI

- (void)updateHUDAppearance {
    if (!self.floatingBtn) return;
    UIColor *accent = [UIColor colorWithRed:1.0 green:0.78 blue:0.18 alpha:1.0];
    if (self.state == GBFSMArmed) {
        accent = [UIColor colorWithRed:1.0 green:0.25 blue:0.25 alpha:1.0];
    } else if (self.state == GBFSMDone) {
        accent = [UIColor colorWithRed:0.30 green:1.0 blue:0.55 alpha:1.0];
    } else if (self.state == GBFSMAborted) {
        accent = [UIColor colorWithRed:1.0 green:0.45 blue:0.20 alpha:1.0];
    }
    self.floatingBtn.layer.borderColor = accent.CGColor;
    [self.floatingBtn setTitleColor:accent forState:UIControlStateNormal];
    [self.hudButton setTitleColor:accent forState:UIControlStateNormal];
}

- (void)attachUIWithRetries:(NSInteger)retries {
    if (self.overlayWindow) return;
    UIWindowScene *scene = gb_active_scene();
    if (!scene) {
        if (retries > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self attachUIWithRetries:retries - 1];
            });
        }
        return;
    }

    GBOverlayWindow *win = [[GBOverlayWindow alloc] initWithWindowScene:scene];
    win.windowLevel = UIWindowLevelAlert + 60;
    win.backgroundColor = [UIColor clearColor];

    UIViewController *rootVC = [UIViewController new];
    rootVC.view.backgroundColor = [UIColor clearColor];
    win.rootViewController = rootVC;

    CGFloat btnSize = 40.0;
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.frame = CGRectMake(12, 140, btnSize, btnSize);
    btn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.86];
    btn.layer.cornerRadius = btnSize / 2.0;
    btn.layer.borderWidth = 1.5;
    [btn setTitle:@"GB" forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold];
    [btn addTarget:self action:@selector(openControlPanel) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
    [btn addGestureRecognizer:pan];
    [rootVC.view addSubview:btn];

    UIButton *hud = [UIButton buttonWithType:UIButtonTypeCustom];
    hud.frame = CGRectMake(58, win.safeAreaInsets.top + 8, win.bounds.size.width - 116, 26);
    hud.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.88];
    hud.titleLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
    hud.layer.cornerRadius = 13;
    hud.layer.masksToBounds = YES;
    hud.hidden = YES;
    [hud addTarget:self action:@selector(hudTapped) forControlEvents:UIControlEventTouchUpInside];
    [rootVC.view addSubview:hud];

    win.hidden = NO;
    self.floatingBtn = btn;
    self.hudButton = hud;
    self.overlayWindow = win;
    [self updateHUDAppearance];
    GBLog(@"GrabBot v4 (Exact-ID) ready (%.0fx%.0f)", win.bounds.size.width, win.bounds.size.height);
}

- (void)handleDrag:(UIPanGestureRecognizer *)pan {
    UIView *v = pan.view;
    if (!v || !self.overlayWindow) return;
    CGPoint t = [pan translationInView:self.overlayWindow];
    v.center = CGPointMake(v.center.x + t.x, v.center.y + t.y);
    [pan setTranslation:CGPointZero inView:self.overlayWindow];
}

- (void)hudTapped {
    if (self.state == GBFSMArmed || (self.state >= GBFSMBackToCheckout && self.state <= GBFSMWaitPriceDrop)) {
        [self abortOrDisarm:@"User tapped HUD"];
    } else {
        self.hudButton.hidden = YES;
    }
}

- (void)openControlPanel {
    UIViewController *vc = self.overlayWindow.rootViewController;
    if (!vc || vc.presentedViewController) return;
    GBControlPanelVC *panel = [GBControlPanelVC new];
    panel.modalPresentationStyle = UIModalPresentationPageSheet;
    [vc presentViewController:panel animated:YES completion:nil];
}

@end

#pragma mark - Constructor

__attribute__((constructor))
static void GrabBotBoot(void) {
    GBLog(@"=== GrabBot v4.0 Loaded ===");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[GrabBotEngine shared] attachUIWithRetries:10];
    });
}
