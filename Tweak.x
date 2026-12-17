#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <notify.h>

// SolariaProbe 0.3.0
//
// Writes the layer tree of every UIKit process, enriched with view state, so we can see what
// Liquid Glass / focus highlights are actually made of, and what Frost changed.
//
// WHEN it dumps (a periodic dump would overwrite the interesting moment, so it is opt-in):
//   - 5 s after launch ("boot")
//   - 0.5 s after every focus change ("focus", debounced so the highlight has settled)
//   - on demand:  notifyutil -p cc.local.solariaprobe.dump   ("manual", every probed process)
//   - every 8 s if /var/tmp/solariaprobe.periodic exists
// Off switch: /var/tmp/solariaprobe.off
//
// WHERE:
//   /var/tmp/solaria_tree_<proc>.txt          latest dump
//   /var/tmp/solaria_tree_<proc>_<0-5>.txt    ring of the last 6 dumps (header has reason + time)
//
// FILE LAYOUT: header, focus info, every _UIMaterialDefinitionView with its superview chain,
// the focused item's surrounding subtree (4 levels up), then the full window trees.
// Label text is truncated to 40 characters.

static NSString * const kOffFile      = @"/var/tmp/solariaprobe.off";
static NSString * const kPeriodicFile = @"/var/tmp/solariaprobe.periodic";
static const char *kNotifyName = "cc.local.solariaprobe.dump";
static const NSInteger kFrostTag = 0x5F0A;          // SolariaFrost's blur view tag
static const NSTimeInterval kFocusDelay = 0.5;
static const int kRing = 6;

static int dumpSeq = 0;
static NSUInteger focusToken = 0;
static NSString *lastFocusMove = @"-";

static NSString *cls(id o) { return o ? NSStringFromClass([o class]) : @"-"; }

static NSString *colorStr(UIColor *c, UITraitCollection *tc) {
    if (!c) return @"nil";
    if (tc) c = [c resolvedColorWithTraitCollection:tc];
    CGFloat r, g, b, a, w;
    if ([c getRed:&r green:&g blue:&b alpha:&a]) return [NSString stringWithFormat:@"rgba(%.2f,%.2f,%.2f,%.2f)", r, g, b, a];
    if ([c getWhite:&w alpha:&a]) return [NSString stringWithFormat:@"w(%.2f,%.2f)", w, a];
    return @"other";
}

static NSString *filterNames(NSArray *fs) {
    if (!fs.count) return @"-";
    NSMutableArray *n = [NSMutableArray array];
    for (id f in fs) {
        NSString *s = nil;
        @try { s = [f valueForKey:@"name"]; } @catch (NSException *e) {}
        [n addObject:s ?: cls(f)];
    }
    return [n componentsJoinedByString:@","];
}

static NSString *chainOf(UIView *v, BOOL *anyFocused) {
    NSMutableArray *a = [NSMutableArray array];
    BOOL f = NO;
    int n = 0;
    for (UIView *p = v.superview; p && n < 16; p = p.superview, n++) {
        [a addObject:cls(p)];
        if ([p isFocused]) f = YES;
    }
    if (anyFocused) *anyFocused = f;
    return [a componentsJoinedByString:@" < "];
}

static UIView *focusedView(void) {
    UIApplication *app = [UIApplication sharedApplication];
    for (UIScene *s in app.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        if (@available(tvOS 15.0, *)) {
            id<UIFocusItem> it = ((UIWindowScene *)s).focusSystem.focusedItem;
            if ([it isKindOfClass:[UIView class]]) return (UIView *)it;
        }
    }
    return nil;
}

static void walkLayer(CALayer *l, int depth, NSMutableString *out, NSMutableArray<UIView *> *glass) {
    if (depth > 60 || out.length > 600000) return;
    NSString *indent = [@"" stringByPaddingToLength:depth * 2 withString:@" " startingAtIndex:0];
    id d = l.delegate;
    UIView *dv = [d isKindOfClass:[UIView class]] ? d : nil;
    UIView *v = (dv && dv.layer == l) ? dv : nil;

    [out appendFormat:@"%@%@ d=%@ f=%@ op=%.2f h=%d", indent, cls(l), d ? cls(d) : @"-",
        NSStringFromCGRect(l.frame), l.opacity, l.hidden];
    if (l.cornerRadius > 0) [out appendFormat:@" cr=%.1f", l.cornerRadius];
    if (l.masksToBounds) [out appendString:@" clip"];
    if (l.mask) [out appendFormat:@" mask=%@", cls(l.mask)];
    if (l.filters.count) [out appendFormat:@" filters=[%@]", filterNames(l.filters)];
    if (l.backgroundFilters.count) [out appendFormat:@" bgf=[%@]", filterNames(l.backgroundFilters)];
    if (l.compositingFilter) [out appendFormat:@" comp=%@", filterNames(@[l.compositingFilter])];
    if (l.backgroundColor) [out appendFormat:@" lbg=%@", colorStr([UIColor colorWithCGColor:l.backgroundColor], nil)];

    if (v) {
        UITraitCollection *tc = v.traitCollection;
        [out appendFormat:@" | a=%.2f vh=%d tag=%ld foc=%d ui=%ld ovr=%ld",
            v.alpha, v.isHidden, (long)v.tag, [v isFocused],
            (long)tc.userInterfaceStyle, (long)v.overrideUserInterfaceStyle];
        if (v.backgroundColor) [out appendFormat:@" vbg=%@", colorStr(v.backgroundColor, tc)];
        if ([v isKindOfClass:[UILabel class]]) {
            UILabel *lb = (UILabel *)v;
            NSString *t = lb.text ?: @"";
            if (t.length > 40) t = [[t substringToIndex:40] stringByAppendingString:@"…"];
            [out appendFormat:@" text=\"%@\" col=%@ hcol=%@ hl=%d", t,
                colorStr(lb.textColor, tc), colorStr(lb.highlightedTextColor, tc), [lb isHighlighted]];
        } else if ([v isKindOfClass:[UIVisualEffectView class]]) {
            [out appendFormat:@" effect=%@", cls(((UIVisualEffectView *)v).effect)];
        } else if ([v isKindOfClass:[UIImageView class]]) {
            UIImageView *iv = (UIImageView *)v;
            [out appendFormat:@" tint=%@ rm=%ld", colorStr(iv.tintColor, tc), (long)iv.image.renderingMode];
        }
        if ([cls(v) containsString:@"MaterialDefinitionView"]) [glass addObject:v];
    }
    [out appendString:@"\n"];
    for (CALayer *s in l.sublayers) walkLayer(s, depth + 1, out, glass);
}

static void dumpTree(NSString *reason) {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return;

    NSMutableString *body = [NSMutableString string];
    NSMutableArray<UIView *> *glass = [NSMutableArray array];
    int windows = 0;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            windows++;
            [body appendFormat:@"=== WINDOW %@ level=%.0f key=%d ===\n", cls(w), w.windowLevel, w.isKeyWindow];
            walkLayer(w.layer, 0, body, glass);
        }
    }
    if (windows == 0) return;

    NSString *name = [[NSProcessInfo processInfo] processName];
    int seq = dumpSeq++ % kRing;
    NSMutableString *text = [NSMutableString string];
    [text appendFormat:@"# SolariaProbe 0.3.0 | reason=%@ | seq=%d | %@ | pid=%d | tvOS %@ | %@\n",
        reason, seq, name, [[NSProcessInfo processInfo] processIdentifier],
        [[UIDevice currentDevice] systemVersion], [NSDate date]];
    [text appendFormat:@"# last focus move: %@\n", lastFocusMove];

    UIView *fv = focusedView();
    if (fv) {
        BOOL dummy;
        [text appendFormat:@"# FOCUSED: %@ win-frame=%@ chain: %@\n", cls(fv),
            NSStringFromCGRect([fv convertRect:fv.bounds toView:nil]), chainOf(fv, &dummy)];
    } else {
        [text appendString:@"# FOCUSED: none\n"];
    }

    [text appendFormat:@"# GLASS views (_UIMaterialDefinitionView): %lu\n", (unsigned long)glass.count];
    for (NSUInteger i = 0; i < glass.count && i < 60; i++) {
        UIView *g = glass[i];
        BOOL anyFoc = NO;
        NSString *chain = chainOf(g, &anyFoc);
        NSUInteger hiddenKids = 0;
        BOOL frostBlur = NO;
        for (UIView *s in g.subviews) {
            if (s.isHidden) hiddenKids++;
            if (s.tag == kFrostTag) frostBlur = YES;
        }
        [text appendFormat:@"#  glass[%lu] win-frame=%@ vh=%d a=%.2f kids=%lu hiddenKids=%lu frostBlur=%d ancestorFocused=%d\n#     chain: %@\n",
            (unsigned long)i, NSStringFromCGRect([g convertRect:g.bounds toView:nil]), g.isHidden, g.alpha,
            (unsigned long)g.subviews.count, (unsigned long)hiddenKids, frostBlur, anyFoc, chain];
    }

    if (fv) {
        UIView *root = fv;
        for (int i = 0; i < 4 && root.superview; i++) root = root.superview;
        [text appendFormat:@"\n=== FOCUSED SUBTREE (rooted 4 levels above %@: %@) ===\n", cls(fv), cls(root)];
        NSMutableArray *ignore = [NSMutableArray array];
        walkLayer(root.layer, 0, text, ignore);
    }

    [text appendString:@"\n=== FULL TREE ===\n"];
    [text appendString:body];

    [text writeToFile:[NSString stringWithFormat:@"/var/tmp/solaria_tree_%@.txt", name]
           atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [text writeToFile:[NSString stringWithFormat:@"/var/tmp/solaria_tree_%@_%d.txt", name, seq]
           atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void schedulePeriodic(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        dumpTree(@"periodic");
        schedulePeriodic();
    });
}

%ctor {
    @autoreleasepool {
        if ([[NSFileManager defaultManager] fileExistsAtPath:kOffFile]) return;

        [[NSNotificationCenter defaultCenter] addObserverForName:UIFocusDidUpdateNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *n) {
            UIFocusUpdateContext *ctx = n.userInfo[UIFocusUpdateContextKey];
            lastFocusMove = [NSString stringWithFormat:@"%@ -> %@",
                cls(ctx.previouslyFocusedItem), cls(ctx.nextFocusedItem)];
            NSUInteger t = ++focusToken;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFocusDelay * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (t == focusToken) dumpTree(@"focus");
            });
        }];

        static int notifyToken;
        notify_register_dispatch(kNotifyName, &notifyToken, dispatch_get_main_queue(), ^(int t) {
            dumpTree(@"manual");
        });

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            NSLog(@"[SolariaProbe] running in %@", [[NSProcessInfo processInfo] processName]);
            dumpTree(@"boot");
            if ([[NSFileManager defaultManager] fileExistsAtPath:kPeriodicFile]) schedulePeriodic();
        });
    }
}
