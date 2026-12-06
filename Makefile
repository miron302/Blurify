# Blurify - system-wide blur intensity tweak
#
#   make package              -> rootless (Dopamine / palera1n rootless), arm64 + arm64e
#   make package ROOTFUL=1    -> rootful  (palera1n rootful / checkra1n / unc0ver), arm64 + arm64e
#
# arm64e needs a toolchain that can emit arm64e (Xcode 12+ clang or the Theos
# Linux toolchain). Both slices are built into one fat binary.

ifneq ($(ROOTFUL),1)
THEOS_PACKAGE_SCHEME = rootless
endif

export ARCHS = arm64 arm64e
export TARGET := iphone:clang:latest:16.0

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Blurify

Blurify_FILES = Tweak.xm BlurifyBlurEngine.m
Blurify_CFLAGS = -fobjc-arc -I. -Wno-deprecated-declarations
Blurify_FRAMEWORKS = UIKit QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += BlurifyPrefs
include $(THEOS_MAKE_PATH)/aggregate.mk
