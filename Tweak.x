#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static NSString * const kClassesPath = @"/var/tmp/solaria_classes.txt";
static NSString * const kViewsPath   = @"/var/tmp/solaria_views.txt";

static BOOL nameLooksGlassy(const char *n) {
    NSString *s = [NSString stringWithUTF8String:n];
    for (NSString *k in @[@"Glass", @"Solarium", @"SDF", @"Lensing", @"Backdrop", @"VisualEffect"]) {
        if ([s rangeOfString:k options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}

// One-time dump: every runtime class whose name looks glass-related, with superclass + instance methods
static void dumpClasses(void) {
    NSMutableString *out = [NSMutableString string];
    unsigned int count = 0;
    __unsafe_unretained Class *list = objc_copyClassList(&count);
    for (unsigned int i = 0; i < count; i++) {
        const char *name = class_getName(list[i]);
        if (!nameLooksGlassy(name)) continue;
        Class sup = class_getSuperclass(list[i]);
        [out appendFormat:@"%s : %s\n", name, sup ? class_getName(sup) : "(root)"];
        unsigned int mc = 0;
        Method *ms = class_copyMethodList(list[i], &mc);
        for (unsigned int m = 0; m < mc; m++) {
            [out appendFormat:@"    - %s\n", sel_getName(method_getName(ms[m]))];
        }
        free(ms);
    }
    free(list);
    [out writeToFile:kClassesPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void walk(UIView *v, int depth, NSMutableString *out) {
    if (depth > 30) return;
    NSString *indent = [@"" stringByPaddingToLength:depth * 2 withString:@" " startingAtIndex:0];
    [out appendFormat:@"%@%@ layer=%@ frame=%@ alpha=%.2f hidden=%d\n",
        indent, NSStringFromClass([v class]), NSStringFromClass([v.layer class]),
        NSStringFromCGRect(v.frame), v.alpha, v.hidden];
    // Show non-view-backed sublayers one level down (glass is often a bare CALayer subclass)
    for (CALayer *l in v.layer.sublayers) {
        if (l.delegate == nil || ![l.delegate isKindOfClass:[UIView class]]) {
            [out appendFormat:@"%@  [layer] %@ frame=%@\n", indent,
                NSStringFromClass([l class]), NSStringFromCGRect(l.frame)];
        }
    }
    for (UIView *s in v.subviews) walk(s, depth + 1, out);
}

// Repeating dump of the live view tree. Overwrites the file, so it always holds the latest snapshot.
static void dumpViews(void) {
    NSMutableString *out = [NSMutableString string];
    NSMutableSet *seen = [NSMutableSet set];
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            NSValue *key = [NSValue valueWithNonretainedObject:w];
            if ([seen containsObject:key]) continue;
            [seen addObject:key];
            [out appendFormat:@"=== WINDOW %@ level=%.0f ===\n", NSStringFromClass([w class]), w.windowLevel];
            walk(w, 0, out);
        }
    }
    [out writeToFile:kViewsPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void scheduleViewDump(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        dumpViews();
        scheduleViewDump();
    });
}

%ctor {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        dumpClasses();
        scheduleViewDump();
        NSLog(@"[SolariaProbe] running");
    });
}
