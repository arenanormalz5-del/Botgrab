#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <sys/time.h>

#pragma mark - Configuration & Persistence

static NSString *gb_config_path(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES);
    NSString *libDir = paths.firstObject ?: NSTemporaryDirectory();
    return [libDir stringByAppendingPathComponent:@"Preferences/.gb_bot_cfg.plist"];
}

static NSString *gb_log_file_path(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docDir = paths.firstObject ?: NSTemporaryDirectory();
    return [docDir stringByAppendingPathComponent:@"GrabBot_log.txt"];
}

#pragma mark - High-Precision Logger

@interface GBLogger : NSObject
@property (nonatomic, strong) NSMutableArray<NSString *> *lines;
@property (nonatomic, strong) NSDateFormatter *timeFmt;
+ (instancetype)shared;
- (void)log:(NSString *)format, ... NS_FORMAT_FUNCTION(1,2);
- (void)clear;
- (NSString *)fullLogText;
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
    }
    return self;
}

- (void)log:(NSString *)format, ... {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSString *ts = [self.timeFmt stringFromDate:[NSDate date]];
    NSString *entry = [NSString stringWithFormat:@"[%@] %@", ts, msg];

    @synchronized(self) {
        [self.lines addObject:entry];
        if (self.lines.count > 600) {
            [self.lines removeObjectAtIndex:0];
        }
        NSString *lineWithNL = [entry stringByAppendingString:@"\n"];
        NSData *data = [lineWithNL dataUsingEncoding:NSUTF8StringEncoding];
        NSString *path = gb_log_file_path();
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [data writeToFile:path atomically:YES];
        } else {
            NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
            if (fh) {
                [fh seekToEndOfFile];
                [fh writeData:data];
                [fh closeFile];
            }
        }
    }
}

- (void)clear {
    @synchronized(self) {
        [self.lines removeAllObjects];
        [[NSFileManager defaultManager] removeItemAtPath:gb_log_file_path() error:nil];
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

@end

#define GBLog(fmt, ...) [[GBLogger shared] log:fmt, ##__VA_ARGS__]

#pragma mark - UI Inspection & Multi-Layer Tap Engine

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
        NSString *clsName = NSStringFromClass([w class]);
        if ([clsName containsString:@"OverlayWindow"]) continue;
        [res addObject:w];
    }
    return res;
}

static BOOL gb_view_is_actually_visible(UIView *v) {
    UIView *cur = v;
    while (cur) {
        if (cur.hidden || cur.alpha < 0.05) return NO;
        cur = cur.superview;
    }
    UIWindow *win = v.window;
    if (!win) return NO;
    CGRect rectInWin = [v convertRect:v.bounds toView:win];
    if (CGRectIsEmpty(rectInWin)) return NO;
    return CGRectIntersectsRect(rectInWin, win.bounds);
}

static void gb_collect_views(UIView *root, NSMutableArray<UIView *> *outList) {
    if (!root || root.hidden || root.alpha < 0.05) return;
    [outList addObject:root];
    for (UIView *sub in root.subviews) {
        gb_collect_views(sub, outList);
    }
}

static NSArray<UIView *> *gb_all_visible_views(void) {
    NSMutableArray<UIView *> *list = [NSMutableArray array];
    for (UIWindow *w in gb_app_windows()) {
        gb_collect_views(w, list);
    }
    return list;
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
    // Active promo title in Grab is near-black (brightness < 0.35); disabled is grey (brightness > 0.50)
    return (maxDiff < 0.08 && brightness > 0.48);
}

static BOOL gb_color_is_green(UIColor *color) {
    if (!color) return NO;
    CGColorRef cg = color.CGColor;
    size_t count = CGColorGetNumberOfComponents(cg);
    const CGFloat *c = CGColorGetComponents(cg);
    if (!c || count < 4) return NO;
    CGFloat r = c[0], g = c[1], b = c[2], a = c[3];
    return (a > 0.7 && g > 0.45 && g > (r * 1.35) && g > (b * 1.25));
}

static BOOL gb_trigger_tap_on_view(UIView *target, NSString *tag) {
    if (!target || !target.window) {
        GBLog(@"TAP FAIL [%@]: target or window nil", tag);
        return NO;
    }
    UIWindow *win = target.window;
    CGRect rect = [target convertRect:target.bounds toView:win];
    CGPoint pt = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    GBLog(@"TAP [%@] -> <%@> @ (%.1f, %.1f)", tag, NSStringFromClass([target class]), pt.x, pt.y);

    // Layer 1: Walk responder/superview chain for UIControl, Table/Collection cell, or TapGesture
    UIView *cur = target;
    while (cur) {
        if ([cur isKindOfClass:[UIControl class]]) {
            UIControl *ctrl = (UIControl *)cur;
            if (ctrl.enabled) {
                [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside];
                GBLog(@"  -> Fired UIControlEventTouchUpInside on <%@>", NSStringFromClass([ctrl class]));
                return YES;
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
                    GBLog(@"  -> Fired tableView:didSelectRowAtIndexPath: [%ld-%ld]", (long)ip.section, (long)ip.row);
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
                    GBLog(@"  -> Fired collectionView:didSelectItemAtIndexPath: [%ld-%ld]", (long)ip.section, (long)ip.item);
                    return YES;
                }
            }
        }

        for (UIGestureRecognizer *gr in cur.gestureRecognizers) {
            if ([gr isKindOfClass:[UITapGestureRecognizer class]] && gr.enabled) {
                // Attempt private _targets invocation safely via KVC
                @try {
                    NSArray *targets = [gr valueForKey:@"_targets"];
                    for (id pair in targets) {
                        id tObj = [pair valueForKey:@"_target"];
                        SEL act = NSSelectorFromString([pair valueForKey:@"_action"]);
                        if (tObj && act && [tObj respondsToSelector:act]) {
                            ((void (*)(id, SEL, id))objc_msgSend)(tObj, act, gr);
                            GBLog(@"  -> Fired UITapGestureRecognizer target <%@>", NSStringFromClass([tObj class]));
                            return YES;
                        }
                    }
                } @catch (NSException *ex) {}
            }
        }
        cur = cur.superview;
    }

    // Layer 2: Hit-test deepest view at center point and retry
    UIView *hit = [win hitTest:pt withEvent:nil];
    if (hit && hit != target) {
        if ([hit isKindOfClass:[UIControl class]] && ((UIControl *)hit).enabled) {
            [(UIControl *)hit sendActionsForControlEvents:UIControlEventTouchUpInside];
            GBLog(@"  -> Fired hitTest UIControl <%@>", NSStringFromClass([hit class]));
            return YES;
        }
    }

    GBLog(@"  -> WARN: No direct handler bound on <%@>", NSStringFromClass([target class]));
    return NO;
}

#pragma mark - Grab-Specific Screen Automation

static double gb_extract_price_from_string(NSString *str) {
    if (!str || str.length == 0) return -1.0;
    // Look for digits near Baht symbol or standalone currency number
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"0123456789."];
    NSScanner *scanner = [NSScanner scannerWithString:str];
    double best = -1.0;
    while (!scanner.isAtEnd) {
        [scanner scanUpToCharactersFromSet:allowed intoString:nil];
        double val = 0;
        if ([scanner scanDouble:&val] && val > 0 && val < 100000) {
            best = val;
            break;
        }
    }
    return best;
}

static double gb_read_checkout_total_price(void) {
    NSArray<UIView *> *views = gb_all_visible_views();
    for (UIView *v in views) {
        if (![v isKindOfClass:[UILabel class]]) continue;
        UILabel *lbl = (UILabel *)v;
        NSString *txt = lbl.text ?: @"";
        if (![txt containsString:@"฿"]) continue;
        UIWindow *win = lbl.window;
        CGRect r = [lbl convertRect:lbl.bounds toView:win];
        // Bottom-left price area in Grab checkout
        if (r.origin.y > win.bounds.size.height * 0.78 && r.origin.x < win.bounds.size.width * 0.5) {
            double p = gb_extract_price_from_string(txt);
            if (p >= 0) return p;
        }
    }
    return -1.0;
}

static BOOL gb_is_on_promo_screen(void) {
    for (UIView *v in gb_all_visible_views()) {
        if ([v isKindOfClass:[UILabel class]]) {
            NSString *t = ((UILabel *)v).text ?: @"";
            if ([t isEqualToString:@"โปรโมชัน"] || [t containsString:@"กรอกรหัสโปรโมชัน"]) {
                UIWindow *win = v.window;
                CGRect r = [v convertRect:v.bounds toView:win];
                if (r.origin.y < win.bounds.size.height * 0.25) {
                    return YES;
                }
            }
        }
    }
    return NO;
}

static BOOL gb_tap_back_from_promo(void) {
    NSArray<UIView *> *views = gb_all_visible_views();
    UIView *bestBack = nil;
    CGFloat bestScore = 9999.0;

    for (UIView *v in views) {
        UIWindow *win = v.window;
        if (!win) continue;
        CGRect r = [v convertRect:v.bounds toView:win];
        // Top-left back arrow region (x < 68, y between 35 and 115)
        if (r.origin.x >= 0 && r.origin.x < 68 && r.origin.y >= 35 && r.origin.y < 115 &&
            r.size.width >= 16 && r.size.width <= 64 && r.size.height >= 16 && r.size.height <= 64) {
            BOOL interactive = ([v isKindOfClass:[UIControl class]] ||
                                v.gestureRecognizers.count > 0 ||
                                [v isKindOfClass:[UIImageView class]]);
            if (interactive) {
                CGFloat score = r.origin.x + fabs(r.origin.y - 68.0);
                if (score < bestScore) {
                    bestScore = score;
                    bestBack = v;
                }
            }
        }
    }

    if (bestBack) {
        return gb_trigger_tap_on_view(bestBack, @"BackFromPromo");
    }

    // Fallback: pop active UINavigationController directly
    for (UIWindow *w in gb_app_windows()) {
        UIViewController *vc = w.rootViewController;
        while (vc.presentedViewController) vc = vc.presentedViewController;
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UINavigationController *nav = (UINavigationController *)vc;
            if (nav.viewControllers.count > 1) {
                [nav popViewControllerAnimated:NO];
                GBLog(@"POPPED UINavigationController directly (no animation)");
                return YES;
            }
        }
    }
    GBLog(@"ERR: Could not find Back button on Promo screen");
    return NO;
}

static BOOL gb_tap_promo_row_on_checkout(void) {
    NSArray<UIView *> *views = gb_all_visible_views();
    for (UIView *v in views) {
        if (![v isKindOfClass:[UILabel class]]) continue;
        UILabel *lbl = (UILabel *)v;
        NSString *t = [lbl.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        // Match exact "โปรโมชัน" row label (not header "ใช้โปรโมชันและอื่นๆ")
        if ([t isEqualToString:@"โปรโมชัน"]) {
            UIWindow *win = lbl.window;
            CGRect r = [lbl convertRect:lbl.bounds toView:win];
            if (r.origin.y > win.bounds.size.height * 0.25 && r.origin.y < win.bounds.size.height * 0.85) {
                return gb_trigger_tap_on_view(lbl, @"OpenPromoRow");
            }
        }
    }
    GBLog(@"ERR: Could not find 'โปรโมชัน' row on Checkout screen");
    return NO;
}

static NSInteger gb_select_active_promo_with_keyword(NSString *keyword) {
    // Returns: 1 = tapped active promo, 0 = found matching promo but still greyed out, -1 = not found yet
    NSString *kw = [keyword stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSArray<UIView *> *views = gb_all_visible_views();

    BOOL sawGreyMatch = NO;
    for (UIView *v in views) {
        if (![v isKindOfClass:[UILabel class]]) continue;
        UILabel *lbl = (UILabel *)v;
        NSString *txt = lbl.text ?: @"";
        if (txt.length == 0) continue;

        UIWindow *win = lbl.window;
        CGRect r = [lbl convertRect:lbl.bounds toView:win];
        if (r.origin.y < win.bounds.size.height * 0.16) continue; // skip header/search bar

        BOOL matches = (kw.length == 0)
            ? (![txt containsString:@"Cashback"] && ![txt containsString:@"GrabGifts"] && [txt containsString:@"%"])
            : ([txt rangeOfString:kw options:NSCaseInsensitiveSearch].location != NSNotFound);

        if (!matches) continue;

        BOOL grey = gb_color_is_greyed_out(lbl.textColor) || (lbl.alpha < 0.75) || (lbl.superview.alpha < 0.75);
        if (grey) {
            sawGreyMatch = YES;
            GBLog(@"PROMO MATCH (GREYED OUT): '%@'", txt);
            continue;
        }

        GBLog(@"PROMO MATCH (ACTIVE!): '%@' @ y=%.1f", txt, r.origin.y);
        // Look for checkbox control on the right side of the same horizontal row
        UIView *checkboxTarget = nil;
        for (UIView *cand in views) {
            if (!cand.window) continue;
            CGRect cr = [cand convertRect:cand.bounds toView:win];
            if (cr.origin.x > win.bounds.size.width * 0.78 &&
                fabs(CGRectGetMidY(cr) - CGRectGetMidY(r)) < 36.0 &&
                cr.size.width >= 16 && cr.size.width <= 60) {
                if ([cand isKindOfClass:[UIControl class]] || cand.gestureRecognizers.count > 0) {
                    checkboxTarget = cand;
                    break;
                }
            }
        }

        if (checkboxTarget && gb_trigger_tap_on_view(checkboxTarget, @"PromoCheckbox")) {
            return 1;
        }
        if (gb_trigger_tap_on_view(lbl, @"PromoRowLabel")) {
            return 1;
        }
    }
    return sawGreyMatch ? 0 : -1;
}

static BOOL gb_tap_checkout_cta_button(void) {
    NSArray<UIView *> *views = gb_all_visible_views();
    UIView *bestBtn = nil;

    for (UIView *v in views) {
        UIWindow *win = v.window;
        if (!win) continue;
        CGRect r = [v convertRect:v.bounds toView:win];
        // Bottom-right green CTA button area
        if (r.origin.y > win.bounds.size.height * 0.80 &&
            r.origin.x > win.bounds.size.width * 0.42 &&
            r.size.width > 110 && r.size.height >= 36) {
            if (gb_color_is_green(v.backgroundColor) || [v isKindOfClass:[UIControl class]]) {
                bestBtn = v;
                if (gb_color_is_green(v.backgroundColor)) break;
            }
        }
    }

    if (bestBtn) {
        return gb_trigger_tap_on_view(bestBtn, @"CheckoutGreenCTA");
    }
    GBLog(@"ERR: Could not find green Checkout CTA button");
    return NO;
}

static void gb_dump_current_screen_tree(void) {
    GBLog(@"================ UI TREE DUMP START ================");
    NSArray<UIView *> *views = gb_all_visible_views();
    GBLog(@"Total visible views: %lu | OnPromoScreen: %@ | BottomPrice: %.2f",
          (unsigned long)views.count,
          gb_is_on_promo_screen() ? @"YES" : @"NO",
          gb_read_checkout_total_price());

    NSInteger interestingCount = 0;
    for (UIView *v in views) {
        UIWindow *win = v.window;
        if (!win) continue;
        CGRect r = [v convertRect:v.bounds toView:win];
        NSString *cls = NSStringFromClass([v class]);

        NSString *labelTxt = nil;
        BOOL isGrey = NO;
        if ([v isKindOfClass:[UILabel class]]) {
            UILabel *l = (UILabel *)v;
            labelTxt = l.text;
            isGrey = gb_color_is_greyed_out(l.textColor);
        } else if ([v isKindOfClass:[UIButton class]]) {
            labelTxt = ((UIButton *)v).currentTitle;
        }

        BOOL isInteractive = ([v isKindOfClass:[UIControl class]] ||
                              v.gestureRecognizers.count > 0 ||
                              [v isKindOfClass:[UITableViewCell class]] ||
                              [v isKindOfClass:[UICollectionViewCell class]]);

        if (labelTxt.length > 0 || isInteractive || gb_color_is_green(v.backgroundColor)) {
            interestingCount++;
            GBLog(@"#%ld <%@> frame=(%.0f,%.0f,%.0f,%.0f) inter=%d grey=%d green=%d text='%@'",
                  (long)interestingCount, cls,
                  r.origin.x, r.origin.y, r.size.width, r.size.height,
                  isInteractive ? 1 : 0, isGrey ? 1 : 0, gb_color_is_green(v.backgroundColor) ? 1 : 0,
                  labelTxt ?: @"");
        }
    }
    GBLog(@"================ UI TREE DUMP END (%ld items) ================", (long)interestingCount);
}

#pragma mark - Bot Controller & Precision Scheduler

typedef NS_ENUM(NSInteger, GBBotState) {
    GBBotStateIdle = 0,
    GBBotStateArmed,
    GBBotStateRunning,
    GBBotStateDone,
    GBBotStateAborted
};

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
@property (nonatomic, strong) UILabel *hudLabel;

@property (nonatomic, assign) GBBotState state;
@property (nonatomic, copy) NSString *targetTimeStr;   // e.g. "11:00:00"
@property (nonatomic, assign) NSInteger offsetMs;      // e.g. -150
@property (nonatomic, copy) NSString *promoKeyword;    // e.g. "50%"
@property (nonatomic, assign) double maxAllowedPrice;  // 0 = any reduced price
@property (nonatomic, assign) BOOL autoOrderEnabled;   // YES = tap green order button after discount verified

@property (nonatomic, strong) NSDate *fireDate;
@property (nonatomic, assign) double baselinePrice;
@property (nonatomic, strong) dispatch_source_t clockTimer;

+ (instancetype)shared;
- (void)attachUIWithRetries:(NSInteger)retries;
@end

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
        NSDictionary *saved = [NSDictionary dictionaryWithContentsOfFile:gb_config_path()];
        _targetTimeStr = saved[@"targetTime"] ?: @"11:00:00";
        _offsetMs = saved[@"offsetMs"] ? [saved[@"offsetMs"] integerValue] : -150;
        _promoKeyword = saved[@"promoKeyword"] ?: @"50%";
        _maxAllowedPrice = saved[@"maxPrice"] ? [saved[@"maxPrice"] doubleValue] : 0.0;
        _autoOrderEnabled = saved[@"autoOrder"] ? [saved[@"autoOrder"] boolValue] : YES;
        _state = GBBotStateIdle;
    }
    return self;
}

- (void)saveConfig {
    NSDictionary *d = @{
        @"targetTime": self.targetTimeStr ?: @"11:00:00",
        @"offsetMs": @(self.offsetMs),
        @"promoKeyword": self.promoKeyword ?: @"",
        @"maxPrice": @(self.maxAllowedPrice),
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
    if ([target timeIntervalSinceDate:now] <= 0.5) {
        target = [target dateByAddingTimeInterval:86400.0];
    }
    return target;
}

- (void)armBot {
    [self disarmBot];
    self.baselinePrice = gb_read_checkout_total_price();
    self.fireDate = [self computeNextFireDate];
    self.state = GBBotStateArmed;
    self.hudLabel.hidden = NO;

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"HH:mm:ss.SSS";
    GBLog(@"ARMED -> Fire at %@ (offset %ldms) | Keyword='%@' | BaselinePrice=%.2f | MaxPrice=%.2f | AutoOrder=%@",
          [df stringFromDate:self.fireDate], (long)self.offsetMs, self.promoKeyword,
          self.baselinePrice, self.maxAllowedPrice, self.autoOrderEnabled ? @"ON" : @"OFF");

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0), 10 * NSEC_PER_MSEC, 1 * NSEC_PER_MSEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        [weakSelf onClockTick];
    });
    self.clockTimer = timer;
    dispatch_resume(timer);
    [self updateButtonAppearance];
}

- (void)disarmBot {
    if (self.clockTimer) {
        dispatch_source_cancel(self.clockTimer);
        self.clockTimer = nil;
    }
    if (self.state == GBBotStateArmed) {
        GBLog(@"DISARMED by user");
    }
    self.state = GBBotStateIdle;
    self.hudLabel.hidden = YES;
    [self updateButtonAppearance];
}

- (void)onClockTick {
    if (self.state != GBBotStateArmed || !self.fireDate) return;
    NSTimeInterval rem = [self.fireDate timeIntervalSinceNow];
    if (rem > 0) {
        self.hudLabel.text = [NSString stringWithFormat:@" ARMED -%.2fs | '%@' ", rem, self.promoKeyword];
        return;
    }
    dispatch_source_cancel(self.clockTimer);
    self.clockTimer = nil;
    self.state = GBBotStateRunning;
    self.hudLabel.text = @" FIRING NOW! ";
    [self updateButtonAppearance];
    [self executeSniperSequenceWithRetry:0];
}

- (void)executeSniperSequenceWithRetry:(NSInteger)attempt {
    if (self.state != GBBotStateRunning) return;
    GBLog(@"--- SEQUENCE START (Attempt %ld) ---", (long)(attempt + 1));

    BOOL onPromo = gb_is_on_promo_screen();
    GBLog(@"Step 1: OnPromoScreen = %@", onPromo ? @"YES" : @"NO");

    if (onPromo) {
        gb_tap_back_from_promo();
    }

    // Wait 70ms for Checkout screen transition, then tap "โปรโมชัน" row
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(70 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        if (self.state != GBBotStateRunning) return;
        if (self.baselinePrice <= 0) {
            double p = gb_read_checkout_total_price();
            if (p > 0) {
                self.baselinePrice = p;
                GBLog(@"Captured BaselinePrice on Checkout: %.2f", self.baselinePrice);
            }
        }
        GBLog(@"Step 2: Tapping 'โปรโมชัน' row to refresh server promos...");
        gb_tap_promo_row_on_checkout();

        // Poll Promo list up to 1200ms (every 25ms) for active matching promo
        [self pollPromoSelectionRemainingMs:1200 attempt:attempt];
    });
}

- (void)pollPromoSelectionRemainingMs:(NSInteger)remMs attempt:(NSInteger)attempt {
    if (self.state != GBBotStateRunning) return;
    NSInteger res = gb_select_active_promo_with_keyword(self.promoKeyword);

    if (res == 1) {
        GBLog(@"Step 3: Active promo selected! Verifying price drop...");
        [self pollPriceAndOrderRemainingMs:2200];
        return;
    }

    if (remMs > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [self pollPromoSelectionRemainingMs:(remMs - 25) attempt:attempt];
        });
        return;
    }

    // Timeout waiting for active promo on this attempt -> retry refresh up to 3 extra times
    if (attempt < 3) {
        GBLog(@"Step 3 Timeout (res=%ld). Retrying back+enter refresh...", (long)res);
        [self executeSniperSequenceWithRetry:(attempt + 1)];
    } else {
        self.state = GBBotStateAborted;
        self.hudLabel.text = @" ABORT: No Active Promo ";
        GBLog(@"ABORTED: Promo did not unlock after %ld attempts. Dumping screen:", (long)(attempt + 1));
        gb_dump_current_screen_tree();
        [self updateButtonAppearance];
    }
}

- (void)pollPriceAndOrderRemainingMs:(NSInteger)remMs {
    if (self.state != GBBotStateRunning) return;
    double curPrice = gb_read_checkout_total_price();

    if (curPrice > 0) {
        BOOL dropped = (self.baselinePrice > 0) ? (curPrice < self.baselinePrice - 0.01) : YES;
        BOOL underMax = (self.maxAllowedPrice <= 0.0) ? YES : (curPrice <= self.maxAllowedPrice + 0.01);

        if (dropped && underMax) {
            GBLog(@"Step 4: PRICE VERIFIED! Old=%.2f -> New=%.2f (Max=%.2f)",
                  self.baselinePrice, curPrice, self.maxAllowedPrice);
            if (self.autoOrderEnabled) {
                gb_tap_checkout_cta_button();
                self.state = GBBotStateDone;
                self.hudLabel.text = [NSString stringWithFormat:@" DONE! ฿%.0f ", curPrice];
                GBLog(@"SUCCESS: Order button triggered at ฿%.2f", curPrice);
            } else {
                self.state = GBBotStateDone;
                self.hudLabel.text = [NSString stringWithFormat:@" PROMO APPLIED ฿%.0f ", curPrice];
                GBLog(@"SUCCESS: Promo applied (AutoOrder OFF), stopped at ฿%.2f", curPrice);
            }
            [self updateButtonAppearance];
            return;
        }
    }

    if (remMs > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [self pollPriceAndOrderRemainingMs:(remMs - 20)];
        });
    } else {
        self.state = GBBotStateAborted;
        self.hudLabel.text = [NSString stringWithFormat:@" ABORT: Price ฿%.0f ", curPrice];
        GBLog(@"ABORTED (Full-Price Guard): Price did not drop (Old=%.2f, Cur=%.2f, Max=%.2f)",
              self.baselinePrice, curPrice, self.maxAllowedPrice);
        gb_dump_current_screen_tree();
        [self updateButtonAppearance];
    }
}

#pragma mark - Overlay UI & Menu

- (void)updateButtonAppearance {
    if (!self.floatingBtn) return;
    UIColor *accent = [UIColor colorWithRed:1.0 green:0.75 blue:0.15 alpha:1.0]; // Amber default
    if (self.state == GBBotStateArmed) {
        accent = [UIColor colorWithRed:1.0 green:0.25 blue:0.25 alpha:1.0]; // Red armed
    } else if (self.state == GBBotStateDone) {
        accent = [UIColor colorWithRed:0.35 green:1.0 blue:0.6 alpha:1.0]; // Green done
    }
    self.floatingBtn.layer.borderColor = accent.CGColor;
    [self.floatingBtn setTitleColor:accent forState:UIControlStateNormal];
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
    [btn addTarget:self action:@selector(openControlMenu) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
    [btn addGestureRecognizer:pan];
    [rootVC.view addSubview:btn];

    UILabel *hud = [[UILabel alloc] initWithFrame:CGRectMake(60, win.safeAreaInsets.top + 8, win.bounds.size.width - 120, 24)];
    hud.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.86];
    hud.textColor = [UIColor colorWithRed:1.0 green:0.85 blue:0.2 alpha:1.0];
    hud.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
    hud.textAlignment = NSTextAlignmentCenter;
    hud.layer.cornerRadius = 12;
    hud.layer.masksToBounds = YES;
    hud.hidden = YES;
    [rootVC.view addSubview:hud];

    win.hidden = NO;
    self.floatingBtn = btn;
    self.hudLabel = hud;
    self.overlayWindow = win;
    [self updateButtonAppearance];
    GBLog(@"GrabBot UI attached (screen %.0fx%.0f)", win.bounds.size.width, win.bounds.size.height);
}

- (void)handleDrag:(UIPanGestureRecognizer *)pan {
    UIView *v = pan.view;
    if (!v || !self.overlayWindow) return;
    CGPoint t = [pan translationInView:self.overlayWindow];
    v.center = CGPointMake(v.center.x + t.x, v.center.y + t.y);
    [pan setTranslation:CGPointZero inView:self.overlayWindow];
}

- (void)openControlMenu {
    UIViewController *vc = self.overlayWindow.rootViewController;
    if (!vc || vc.presentedViewController) return;

    NSString *status = [NSString stringWithFormat:
                        @"Target: %@ (Offset: %ldms)\n"
                        @"Promo Keyword: '%@'\n"
                        @"Max Price: %@ | Auto-Order: %@\n"
                        @"Screen Price Now: ฿%.2f",
                        self.targetTimeStr, (long)self.offsetMs,
                        self.promoKeyword,
                        self.maxAllowedPrice > 0 ? [NSString stringWithFormat:@"฿%.0f", self.maxAllowedPrice] : @"Any Drop",
                        self.autoOrderEnabled ? @"ON" : @"OFF",
                        gb_read_checkout_total_price()];

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"GrabBot Sniper & Logger"
                                                                   message:status
                                                            preferredStyle:UIAlertControllerStyleAlert];

    if (self.state == GBBotStateArmed) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"DISARM (หยุดนับถอยหลัง)" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [self disarmBot];
        }]];
    } else {
        [sheet addAction:[UIAlertAction actionWithTitle:@"ARM TIMER (เริ่มรอเวลา 11:00)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self armBot];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"Test Fire Now (ทดสอบยิงทันที)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        self.baselinePrice = gb_read_checkout_total_price();
        self.state = GBBotStateRunning;
        self.hudLabel.hidden = NO;
        [self executeSniperSequenceWithRetry:0];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"Configure (ตั้งเวลา / คำค้น / ราคา)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openConfigDialog];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"Dump UI Tree (สแกนหน้าจอลง Log)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        gb_dump_current_screen_tree();
        [UIPasteboard generalPasteboard].string = [[GBLogger shared] fullLogText];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"Copy Log to Clipboard" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [UIPasteboard generalPasteboard].string = [[GBLogger shared] fullLogText];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"Clear Log" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [[GBLogger shared] clear];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:sheet animated:YES completion:nil];
}

- (void)openConfigDialog {
    UIViewController *vc = self.overlayWindow.rootViewController;
    if (!vc || vc.presentedViewController) return;

    UIAlertController *cfg = [UIAlertController alertControllerWithTitle:@"Bot Settings"
                                                                 message:@"ตั้งเวลา (HH:mm:ss), ชดเชย ms, คำค้นคูปอง, ราคาสูงสุด (0=ลดเท่าไหร่ก็ซื้อ)"
                                                          preferredStyle:UIAlertControllerStyleAlert];

    [cfg addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Time e.g. 11:00:00";
        tf.text = self.targetTimeStr;
    }];
    [cfg addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Offset ms e.g. -150";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        tf.text = [NSString stringWithFormat:@"%ld", (long)self.offsetMs];
    }];
    [cfg addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Promo keyword e.g. 50%";
        tf.text = self.promoKeyword;
    }];
    [cfg addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Max price (0 = any drop)";
        tf.keyboardType = UIKeyboardTypeDecimalPad;
        tf.text = [NSString stringWithFormat:@"%.0f", self.maxAllowedPrice];
    }];

    [cfg addAction:[UIAlertAction actionWithTitle:@"Save (Auto-Order ON)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        self.targetTimeStr = cfg.textFields[0].text.length > 0 ? cfg.textFields[0].text : @"11:00:00";
        self.offsetMs = [cfg.textFields[1].text integerValue];
        self.promoKeyword = cfg.textFields[2].text ?: @"";
        self.maxAllowedPrice = [cfg.textFields[3].text doubleValue];
        self.autoOrderEnabled = YES;
        [self saveConfig];
        GBLog(@"Config saved: Time=%@ Offset=%ldms KW='%@' Max=%.2f AutoOrder=ON",
              self.targetTimeStr, (long)self.offsetMs, self.promoKeyword, self.maxAllowedPrice);
    }]];

    [cfg addAction:[UIAlertAction actionWithTitle:@"Save (Promo Only - ไม่กดสั่งซื้อ)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        self.targetTimeStr = cfg.textFields[0].text.length > 0 ? cfg.textFields[0].text : @"11:00:00";
        self.offsetMs = [cfg.textFields[1].text integerValue];
        self.promoKeyword = cfg.textFields[2].text ?: @"";
        self.maxAllowedPrice = [cfg.textFields[3].text doubleValue];
        self.autoOrderEnabled = NO;
        [self saveConfig];
        GBLog(@"Config saved: Time=%@ Offset=%ldms KW='%@' Max=%.2f AutoOrder=OFF",
              self.targetTimeStr, (long)self.offsetMs, self.promoKeyword, self.maxAllowedPrice);
    }]];

    [cfg addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:cfg animated:YES completion:nil];
}

@end

#pragma mark - Constructor

__attribute__((constructor))
static void GrabBotBoot(void) {
    GBLog(@"=== GrabBot.dylib Loaded ===");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[GrabBotEngine shared] attachUIWithRetries:10];
    });
}
