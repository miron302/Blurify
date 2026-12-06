#import "BlurifyBlurEngine.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <notify.h>
#import <math.h>

NSString * const BlurifyPreferencesDomain = @"com.miron302.blurify";
NSString * const BlurifyPreferencesChangedNotification = @"com.miron302.blurify/prefschanged";

#pragma mark - Preference keys / cached state

static NSString * const kEnabledKey              = @"enabled";
static NSString * const kIntensityKey            = @"intensity";
static NSString * const kExcludeSpringBoardKey   = @"excludeSpringBoard";
static NSString * const kExcludeControlCenterKey = @"excludeControlCenter";
static NSString * const kExcludeNotificationsKey = @"excludeNotificationCenter";
static NSString * const kExcludeSwitcherKey      = @"excludeSwitcher";
static NSString * const kExcludeFolderKey        = @"excludeFolder";
static NSString * const kExcludeDockKey          = @"excludeDock";
static NSString * const kExcludeKeyboardKey      = @"excludeKeyboard";
static NSString * const kExcludeSettingsKey      = @"excludeSettings";
static NSString * const kExcludeSystemAppsKey    = @"excludeSystemApps";
static NSString * const kExcludeThirdPartyKey    = @"excludeThirdPartyApps";

static BOOL    _enabled = YES;
static CGFloat _intensity = 1.0;
static BOOL    _excludeSpringBoard, _excludeControlCenter, _excludeNotifications, _excludeSwitcher;
static BOOL    _excludeFolder, _excludeDock, _excludeKeyboard, _excludeSettings;
static BOOL    _excludeSystemApps, _excludeThirdParty;

/// Bumped on every preference reload so per-view exclusion caches know they are stale.
static NSUInteger _generation = 1;
/// Set once we have ever changed a layer; lets the "restore" path bail out instantly otherwise.
static BOOL _everModified = NO;
static int  _preferenceToken = 0;

static id BlurifyPreferenceValue(NSString *key) {
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                       (__bridge CFStringRef)BlurifyPreferencesDomain));
}

static BOOL BlurifyBoolPreference(NSString *key, BOOL fallback) {
    id value = BlurifyPreferenceValue(key);
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : fallback;
}

static CGFloat BlurifyFloatPreference(NSString *key, CGFloat fallback) {
    id value = BlurifyPreferenceValue(key);
    return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : fallback;
}

#pragma mark - Filter bookkeeping

typedef struct {
    const char *type;      // CAFilter type
    const char *inputKey;  // the input we scale
    double      identity;  // value at which the filter does nothing
    BOOL        isBlur;
} BlurifyFilterSpec;

// The blur plus the companion filters UIKit pairs with it. Companions are scaled toward their
// identity value as the blur weakens so a weak blur doesn't keep the full material tint.
static const BlurifyFilterSpec kSpecs[] = {
    { "gaussianBlur",      "inputRadius", 0.0, YES },
    { "colorSaturate",     "inputAmount", 1.0, NO  },
    { "colorBrightness",   "inputAmount", 0.0, NO  },
    { "luminanceCurveMap", "inputAmount", 0.0, NO  },
    { "colorContrast",     "inputAmount", 1.0, NO  },
};

static const BlurifyFilterSpec *BlurifySpecForType(NSString *type) {
    const char *t = type.UTF8String;
    for (size_t i = 0; i < sizeof(kSpecs) / sizeof(kSpecs[0]); i++) {
        if (strcmp(kSpecs[i].type, t) == 0) return &kSpecs[i];
    }
    return NULL;
}

@interface BlurifyFilterEntry : NSObject
@property (nonatomic, copy)   NSString *type;
@property (nonatomic, copy)   NSString *name;      // may be empty
@property (nonatomic, copy)   NSString *inputKey;
@property (nonatomic)         CGFloat identity;
@property (nonatomic)         BOOL isBlur;
@property (nonatomic)         CGFloat value;        // snapshot: current value
@property (nonatomic)         CGFloat defaultValue; // state: what UIKit set
@property (nonatomic)         CGFloat appliedValue; // state: what we last wrote
@end
@implementation BlurifyFilterEntry
@end

@interface BlurifyLayerState : NSObject
@property (nonatomic, copy) NSArray<BlurifyFilterEntry *> *entries;
@property (nonatomic) BOOL hasScale;
@property (nonatomic) CGFloat defaultScale;
@property (nonatomic) BOOL modified;
@property (nonatomic) CGFloat appliedIntensity;
@end
@implementation BlurifyLayerState
@end

static char kLayerStateKey;
static char kViewInfoKey;

static Class BlurifyBackdropLayerClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"CABackdropLayer"); });
    return cls;
}

/// Reads the blur + companion filters currently on a layer. Works off CAFilter's `type`, not its
/// `name`, so it also copes with materials (MaterialKit) that name their filters differently.
static NSArray<BlurifyFilterEntry *> *BlurifySnapshot(CALayer *layer) {
    NSArray *filters = nil;
    @try { filters = layer.filters; } @catch (__unused NSException *e) { return @[]; }
    if (![filters isKindOfClass:[NSArray class]] || filters.count == 0) return @[];

    NSMutableArray<BlurifyFilterEntry *> *out = [NSMutableArray array];
    for (id filter in filters) {
        NSString *type = nil, *name = nil;
        id value = nil;
        const BlurifyFilterSpec *spec = NULL;
        @try {
            type = [filter valueForKey:@"type"];
            if (![type isKindOfClass:[NSString class]]) continue;
            spec = BlurifySpecForType(type);
            if (!spec) continue;
            name = [filter valueForKey:@"name"];
            value = [filter valueForKey:@(spec->inputKey)];
        } @catch (__unused NSException *e) { continue; }
        if (![value isKindOfClass:[NSNumber class]]) continue;

        BlurifyFilterEntry *entry = [BlurifyFilterEntry new];
        entry.type = type;
        entry.name = [name isKindOfClass:[NSString class]] ? name : @"";
        entry.inputKey = @(spec->inputKey);
        entry.identity = spec->identity;
        entry.isBlur = spec->isBlur;
        entry.value = [value doubleValue];
        entry.defaultValue = entry.value;
        entry.appliedValue = entry.value;
        [out addObject:entry];
    }
    return out;
}

static BlurifyFilterEntry *BlurifyMatch(BlurifyFilterEntry *entry, NSArray<BlurifyFilterEntry *> *list) {
    for (BlurifyFilterEntry *candidate in list) {
        if ([candidate.type isEqualToString:entry.type] && [candidate.name isEqualToString:entry.name]) {
            return candidate;
        }
    }
    return nil;
}

static void BlurifyWrite(CALayer *layer, BlurifyFilterEntry *entry, CGFloat value) {
    @try {
        if (entry.name.length) {
            NSString *keyPath = [NSString stringWithFormat:@"filters.%@.%@", entry.name, entry.inputKey];
            [layer removeAnimationForKey:keyPath];
            [layer setValue:@(value) forKeyPath:keyPath];
        } else {
            // Unnamed filter: mutate it and hand the array back so Core Animation notices.
            NSArray *filters = layer.filters;
            for (id filter in filters) {
                if ([[filter valueForKey:@"type"] isEqual:entry.type]) {
                    [filter setValue:@(value) forKey:entry.inputKey];
                }
            }
            layer.filters = filters;
        }
    } @catch (__unused NSException *e) {}
}

static void BlurifyWriteScale(CALayer *layer, CGFloat scale) {
    @try {
        [layer removeAnimationForKey:@"scale"];
        [layer setValue:@(scale) forKey:@"scale"];
    } @catch (__unused NSException *e) {}
}

/// True if the layer still carries exactly the values we last left on it (or UIKit's untouched
/// defaults), i.e. UIKit has not rebuilt the filters underneath us.
static BOOL BlurifyStateMatches(BlurifyLayerState *state, NSArray<BlurifyFilterEntry *> *current) {
    for (BlurifyFilterEntry *entry in state.entries) {
        BlurifyFilterEntry *now = BlurifyMatch(entry, current);
        if (!now) return NO;
        CGFloat expected = state.modified ? entry.appliedValue : entry.defaultValue;
        if (fabs(now.value - expected) > 0.01) return NO;
    }
    return YES;
}

static void BlurifyApplyLayer(CALayer *layer) {
    NSArray<BlurifyFilterEntry *> *current = BlurifySnapshot(layer);
    if (current.count == 0) return; // filters not resolved yet; layoutSubviews will call again

    BlurifyLayerState *state = objc_getAssociatedObject(layer, &kLayerStateKey);
    if (state && !BlurifyStateMatches(state, current)) {
        state = nil; // UIKit reset the effect (appearance/style change): relearn the defaults
    }

    if (!state) {
        BOOL hasBlur = NO;
        for (BlurifyFilterEntry *entry in current) {
            if (entry.isBlur && entry.value > 0.0) hasBlur = YES;
        }
        if (!hasBlur) return; // not a material with an active gaussian blur

        state = [BlurifyLayerState new];
        state.entries = current;
        @try {
            if ([layer respondsToSelector:NSSelectorFromString(@"setScale:")]) {
                id scale = [layer valueForKey:@"scale"];
                if ([scale respondsToSelector:@selector(doubleValue)]) {
                    state.hasScale = YES;
                    state.defaultScale = [scale doubleValue];
                }
            }
        } @catch (__unused NSException *e) {}
        objc_setAssociatedObject(layer, &kLayerStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (state.modified && fabs(state.appliedIntensity - _intensity) < 0.0001) {
        return; // already at the requested intensity
    }

    CGFloat fraction = MIN(_intensity, 1.0);
    for (BlurifyFilterEntry *entry in state.entries) {
        CGFloat target = entry.isBlur
            ? MAX(0.0, MIN(entry.defaultValue * _intensity, 120.0))
            : entry.identity + (entry.defaultValue - entry.identity) * fraction;
        BlurifyWrite(layer, entry, target);
        entry.appliedValue = target;
    }
    if (state.hasScale) {
        BlurifyWriteScale(layer, 1.0 - (1.0 - state.defaultScale) * fraction);
    }

    state.modified = YES;
    state.appliedIntensity = _intensity;
    _everModified = YES;
}

static void BlurifyRestoreLayer(CALayer *layer) {
    BlurifyLayerState *state = objc_getAssociatedObject(layer, &kLayerStateKey);
    if (!state || !state.modified) return;

    // Only write back if the layer still has our values; otherwise UIKit already reset it.
    if (BlurifyStateMatches(state, BlurifySnapshot(layer))) {
        for (BlurifyFilterEntry *entry in state.entries) {
            BlurifyWrite(layer, entry, entry.defaultValue);
        }
        if (state.hasScale) BlurifyWriteScale(layer, state.defaultScale);
    }
    for (BlurifyFilterEntry *entry in state.entries) entry.appliedValue = entry.defaultValue;
    state.modified = NO;
}

#pragma mark - Process / component identification

static BOOL BlurifyIsSpringBoard(void) {
    static BOOL result;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        result = [[[NSProcessInfo processInfo] processName] isEqualToString:@"SpringBoard"] ||
                 [[[NSBundle mainBundle] bundleIdentifier] isEqualToString:@"com.apple.springboard"];
    });
    return result;
}

static NSString *BlurifyProcessBundleIdentifier(void) {
    static NSString *bundleID;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bundleID = BlurifyIsSpringBoard() ? @"com.apple.springboard"
                                          : ([[NSBundle mainBundle] bundleIdentifier] ?: @"");
    });
    return bundleID;
}

static BOOL BlurifyProcessIsExcluded(void) {
    NSString *bundleID = BlurifyProcessBundleIdentifier();
    if ([bundleID isEqualToString:@"com.apple.springboard"]) return _excludeSpringBoard;
    if ([bundleID isEqualToString:@"com.apple.Preferences"]) return _excludeSettings;
    if ([bundleID hasPrefix:@"com.apple."])                  return _excludeSystemApps;
    return _excludeThirdParty;
}

typedef NS_ENUM(NSInteger, BlurifyComponent) {
    BlurifyComponentNone, BlurifyComponentControlCenter, BlurifyComponentNotifications,
    BlurifyComponentSwitcher, BlurifyComponentFolder, BlurifyComponentDock, BlurifyComponentKeyboard
};

static BOOL BlurifyNameContains(NSString *name, NSString *needle) {
    return [name rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static BlurifyComponent BlurifyComponentForClassName(NSString *name) {
    if (BlurifyNameContains(name, @"Keyboard")) return BlurifyComponentKeyboard;
    // The rest only make sense inside SpringBoard; matching "Folder"/"Dock" in apps would
    // wrongly catch things like a Files-app folder view controller.
    if (!BlurifyIsSpringBoard()) return BlurifyComponentNone;
    if (BlurifyNameContains(name, @"ControlCenter") || BlurifyNameContains(name, @"CCUI"))
        return BlurifyComponentControlCenter;
    if (BlurifyNameContains(name, @"NotificationCenter") || BlurifyNameContains(name, @"NCNotification"))
        return BlurifyComponentNotifications;
    if (BlurifyNameContains(name, @"Switcher")) return BlurifyComponentSwitcher;
    if (BlurifyNameContains(name, @"Folder"))   return BlurifyComponentFolder;
    if (BlurifyNameContains(name, @"Dock"))     return BlurifyComponentDock;
    return BlurifyComponentNone;
}

static BOOL BlurifyComponentIsExcluded(BlurifyComponent component) {
    switch (component) {
        case BlurifyComponentControlCenter: return _excludeControlCenter;
        case BlurifyComponentNotifications: return _excludeNotifications;
        case BlurifyComponentSwitcher:      return _excludeSwitcher;
        case BlurifyComponentFolder:        return _excludeFolder;
        case BlurifyComponentDock:          return _excludeDock;
        case BlurifyComponentKeyboard:      return _excludeKeyboard;
        default:                            return NO;
    }
}

@interface BlurifyViewInfo : NSObject
@property (nonatomic) NSUInteger generation;
@property (nonatomic) BOOL excluded;
@end
@implementation BlurifyViewInfo
@end

/// Exclusion for a view, cached per view so layoutSubviews doesn't re-walk the superview chain
/// with string searches on every pass. The cache is dropped when prefs change or the view moves.
static BOOL BlurifyViewIsExcluded(UIView *view) {
    BlurifyViewInfo *info = objc_getAssociatedObject(view, &kViewInfoKey);
    if (info && info.generation == _generation) return info.excluded;

    BOOL excluded = BlurifyProcessIsExcluded();
    if (!excluded) {
        // Innermost recognised component wins.
        for (UIView *current = view; current; current = current.superview) {
            BlurifyComponent component = BlurifyComponentForClassName(NSStringFromClass([current class]));
            if (component != BlurifyComponentNone) {
                excluded = BlurifyComponentIsExcluded(component);
                break;
            }
        }
    }
    info = [BlurifyViewInfo new];
    info.generation = _generation;
    info.excluded = excluded;
    objc_setAssociatedObject(view, &kViewInfoKey, info, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return excluded;
}

/// The CABackdropLayers that implement a view's blur: the view's own layer (MTMaterialView) and/or
/// the direct subviews' layers (UIVisualEffectView's _UIVisualEffectBackdropView). The effect
/// view's contentView is skipped so a nested effect view isn't treated as the parent's backdrop.
static NSArray<CALayer *> *BlurifyBackdropLayers(UIView *view) {
    Class backdropClass = BlurifyBackdropLayerClass();
    if (!backdropClass) return @[];

    NSMutableArray<CALayer *> *layers = [NSMutableArray array];
    if ([view.layer isKindOfClass:backdropClass]) [layers addObject:view.layer];

    UIView *contentView = [view isKindOfClass:[UIVisualEffectView class]]
        ? ((UIVisualEffectView *)view).contentView : nil;
    for (UIView *subview in view.subviews) {
        if (subview == contentView) continue;
        if ([subview.layer isKindOfClass:backdropClass]) [layers addObject:subview.layer];
    }
    return layers;
}

static BOOL BlurifyIsBlurHostView(UIView *view) {
    static Class material, backdrop;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        material = NSClassFromString(@"MTMaterialView");
        backdrop = NSClassFromString(@"_UIBackdropView");
    });
    return [view isKindOfClass:[UIVisualEffectView class]] ||
           (material && [view isKindOfClass:material]) ||
           (backdrop && [view isKindOfClass:backdrop]);
}

#pragma mark - BlurifyBlurEngine

@implementation BlurifyBlurEngine

+ (void)ensureStarted {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [self loadPreferences];
        notify_register_dispatch([BlurifyPreferencesChangedNotification UTF8String],
                                 &_preferenceToken, dispatch_get_main_queue(), ^(int token) {
            [self loadPreferences];
            [self refreshVisibleEffects];
        });
    });
}

+ (void)loadPreferences {
    CFPreferencesAppSynchronize((__bridge CFStringRef)BlurifyPreferencesDomain);

    _enabled = BlurifyBoolPreference(kEnabledKey, YES);

    CGFloat intensity = BlurifyFloatPreference(kIntensityKey, 1.0);
    if (isnan(intensity)) intensity = 1.0;
    _intensity = MAX(0.0, MIN(intensity, 2.0));

    _excludeSpringBoard   = BlurifyBoolPreference(kExcludeSpringBoardKey, NO);
    _excludeControlCenter = BlurifyBoolPreference(kExcludeControlCenterKey, NO);
    _excludeNotifications = BlurifyBoolPreference(kExcludeNotificationsKey, NO);
    _excludeSwitcher      = BlurifyBoolPreference(kExcludeSwitcherKey, NO);
    _excludeFolder        = BlurifyBoolPreference(kExcludeFolderKey, NO);
    _excludeDock          = BlurifyBoolPreference(kExcludeDockKey, NO);
    _excludeKeyboard      = BlurifyBoolPreference(kExcludeKeyboardKey, NO);
    _excludeSettings      = BlurifyBoolPreference(kExcludeSettingsKey, NO);
    _excludeSystemApps    = BlurifyBoolPreference(kExcludeSystemAppsKey, NO);
    _excludeThirdParty    = BlurifyBoolPreference(kExcludeThirdPartyKey, NO);

    _generation++;
}

+ (void)invalidateView:(UIView *)view {
    objc_setAssociatedObject(view, &kViewInfoKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

+ (void)applyToView:(UIView *)view {
    [self ensureStarted];

    BOOL active = _enabled && fabs(_intensity - 1.0) >= 0.001;
    if (!active && !_everModified) return; // nothing to apply, nothing to undo

    BOOL apply = active && !BlurifyViewIsExcluded(view);
    for (CALayer *layer in BlurifyBackdropLayers(view)) {
        if (apply) {
            BlurifyApplyLayer(layer);
        } else {
            // Disabled, back at 1.0 or excluded: undo our own changes (and only ours).
            BlurifyRestoreLayer(layer);
        }
    }
}

+ (void)refreshVisibleEffects {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshVisibleEffects]; });
        return;
    }

    UIApplication *application = [UIApplication sharedApplication];
    if (!application) return;

    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in application.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
    }
    // SpringBoard keeps some windows outside any scene.
    for (UIWindow *window in application.windows) {
        if (![windows containsObject:window]) [windows addObject:window];
    }
    for (UIWindow *window in windows) [self applyRecursivelyToView:window];
}

+ (void)applyRecursivelyToView:(UIView *)view {
    if (BlurifyIsBlurHostView(view)) [self applyToView:view];
    for (UIView *subview in view.subviews) [self applyRecursivelyToView:subview];
}

@end
