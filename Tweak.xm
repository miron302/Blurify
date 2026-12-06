#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "BlurifyBlurEngine.h"

// Hooks every view class that hosts a CABackdropLayer blur. Each hook only re-applies our
// intensity; all state and filter handling lives in BlurifyBlurEngine.

%group UIKitEffects

%hook UIVisualEffectView
- (void)layoutSubviews {
    %orig;
    [BlurifyBlurEngine applyToView:self];
}
- (void)setEffect:(UIVisualEffect *)effect {
    %orig;
    [BlurifyBlurEngine applyToView:self];
}
- (void)didMoveToSuperview {
    %orig;
    [BlurifyBlurEngine invalidateView:self];
}
- (void)didMoveToWindow {
    %orig;
    [BlurifyBlurEngine invalidateView:self];
    [BlurifyBlurEngine applyToView:self];
}
%end

%end // UIKitEffects

// SpringBoard's Dock, folders, Control Center, notifications and switcher mostly use MaterialKit,
// not UIVisualEffectView. Only layoutSubviews/didMoveTo* are hooked (inherited from UIView) so
// nothing here depends on private selectors, and the group is only initialised if the class exists.
%group MaterialKitEffects

%hook MTMaterialView
- (void)layoutSubviews {
    %orig;
    [BlurifyBlurEngine applyToView:(UIView *)self];
}
- (void)didMoveToSuperview {
    %orig;
    [BlurifyBlurEngine invalidateView:(UIView *)self];
}
- (void)didMoveToWindow {
    %orig;
    [BlurifyBlurEngine invalidateView:(UIView *)self];
    [BlurifyBlurEngine applyToView:(UIView *)self];
}
%end

%end // MaterialKitEffects

%group LegacyBackdropEffects

%hook _UIBackdropView
- (void)layoutSubviews {
    %orig;
    [BlurifyBlurEngine applyToView:(UIView *)self];
}
- (void)didMoveToSuperview {
    %orig;
    [BlurifyBlurEngine invalidateView:(UIView *)self];
}
- (void)didMoveToWindow {
    %orig;
    [BlurifyBlurEngine invalidateView:(UIView *)self];
    [BlurifyBlurEngine applyToView:(UIView *)self];
}
%end

%end // LegacyBackdropEffects

static BOOL BlurifyShouldInject(void) {
    NSString *processName = [[NSProcessInfo processInfo] processName];
    if ([processName isEqualToString:@"SpringBoard"]) return YES;

    // Real apps only. Skip app extensions (widgets, keyboards, share sheets...), daemons and
    // anything else that merely links UIKit.
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    return [bundlePath hasSuffix:@".app"];
}

%ctor {
    // The injection filter is com.apple.UIKit, which also matches UIKit-linked daemons.
    // Bail out before touching anything unless we are in SpringBoard or an app.
    if (!BlurifyShouldInject()) return;

    %init(UIKitEffects);
    if (objc_getClass("MTMaterialView"))  %init(MaterialKitEffects);
    if (objc_getClass("_UIBackdropView")) %init(LegacyBackdropEffects);
}
