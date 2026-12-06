#import <Foundation/Foundation.h>

@class UIView;

NS_ASSUME_NONNULL_BEGIN

extern NSString * const BlurifyPreferencesDomain;
extern NSString * const BlurifyPreferencesChangedNotification;

@interface BlurifyBlurEngine : NSObject

/// One-time startup: loads preferences and registers for Darwin prefs notifications. Idempotent.
+ (void)ensureStarted;

/// Reloads the cached preferences.
+ (void)loadPreferences;

/// Applies the configured intensity to a UIVisualEffectView / MTMaterialView / _UIBackdropView.
+ (void)applyToView:(UIView *)view;

/// Forget cached exclusion info for a view (call when it moves in the hierarchy).
+ (void)invalidateView:(UIView *)view;

/// Re-applies to every effect view currently on screen.
+ (void)refreshVisibleEffects;

@end

NS_ASSUME_NONNULL_END
