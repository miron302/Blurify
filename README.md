# Blurify

Customise blur system-wide on iOS 16+. Scales the gaussian blur behind `UIVisualEffectView`,
MaterialKit (`MTMaterialView`, used by the Dock, folders, Control Center, notifications and the
switcher) and legacy `_UIBackdropView`, with a slider (0.0 = no blur, 1.0 = stock, 2.0 = double),
an enable switch and per-component exclusions. Builds for **arm64 and arm64e**.

## Build

Needs [Theos](https://theos.dev) with `THEOS` set. arm64e needs a toolchain that can emit it
(Xcode 12+ clang or the Theos Linux toolchain).

```sh
make package               # rootless (Dopamine, palera1n rootless), arm64 + arm64e
make package ROOTFUL=1     # rootful  (palera1n rootful, checkra1n, unc0ver), arm64 + arm64e
make package FINALPACKAGE=1  # release build (no +debug suffix)
```

Install the `.deb` that matches your jailbreak's scheme, then respring from Settings > Blurify.

## How it works

1. `Blurify.plist` injects into every UIKit process; `%ctor` then only hooks SpringBoard and real
   `.app` bundles (no daemons, no app extensions).
2. Blur hosts are hooked at `layoutSubviews` / `didMoveToWindow` (and `setEffect:` for
   `UIVisualEffectView`). The engine finds the `CABackdropLayer`s, reads their filters by `type`
   (`gaussianBlur`, `colorSaturate`, `colorBrightness`, `luminanceCurveMap`, `colorContrast`),
   remembers UIKit's original values, and writes scaled ones.
3. Weakening the blur also lowers the capture `scale` and eases the companion filters toward
   neutral; strengthening only raises the radius.
4. If UIKit rebuilds the filters (appearance change) the engine notices the mismatch and relearns.
5. Going back to 1.0, disabling, or excluding a view restores UIKit's original values.
6. Preference changes arrive via the `com.miron302.blurify/prefschanged` Darwin notification and
   re-apply to everything on screen.

## Exclusions

SpringBoard, Control Center, Notification Center, App Switcher, Folders, Dock, Keyboard,
Settings, other system apps, third-party apps. Component detection matches class names up the
superview chain (heuristic). Excluding SpringBoard overrides the individual components.

## Files

```text
Makefile  control  Blurify.plist
Tweak.xm                 hooks
BlurifyBlurEngine.h/.m   prefs, exclusions, filter rewriting
BlurifyPrefs/            PreferenceLoader bundle (root + exclusions panes)
```
