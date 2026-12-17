#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

// Writes /var/tmp/solaria_tree_<process>.txt for every UIKit process that has windows.
// Full CALayer tree (not just views), because Liquid Glass is built from layers
// such as CASDFLayer, SDFLayer, CAPortalLayer and CABackdropLayer.

static void walkLayer(CALayer *l, int depth, NSMutableString *out) {
    if (depth > 45 || out.length > 400000) return;
    NSString *indent = [@"" stringByPaddingToLength:depth * 2 withString:@" " startingAtIndex:0];
    id d = l.delegate;
    [out appendFormat:@"%@%@ delegate=%@ frame=%@ opacity=%.2f hidden=%d\n",
        indent, NSStringFromClass([l class]),
        d ? NSStringFromClass([d class]) : @"-",
        NSStringFromCGRect(l.frame), l.opacity, l.hidden];
    for (CALayer *s in l.sublayers) walkLayer(s, depth + 1, out);
}

static void dumpTree(void) {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return;
    NSMutableString *out = [NSMutableString string];
    int windows = 0;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            windows++;
            [out appendFormat:@"=== WINDOW %@ level=%.0f ===\n", NSStringFromClass([w class]), w.windowLevel];
            walkLayer(w.layer, 0, out);
        }
    }
    if (windows == 0) return;
    NSString *name = [[NSProcessInfo processInfo] processName];
    NSString *path = [NSString stringWithFormat:@"/var/tmp/solaria_tree_%@.txt", name];
    [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void schedule(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        dumpTree();
        schedule();
    });
}

%ctor {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSLog(@"[SolariaProbe] running in %@", [[NSProcessInfo processInfo] processName]);
        schedule();
    });
}
