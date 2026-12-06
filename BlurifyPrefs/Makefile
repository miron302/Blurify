ifneq ($(ROOTFUL),1)
THEOS_PACKAGE_SCHEME = rootless
endif

export ARCHS = arm64 arm64e
export TARGET := iphone:clang:latest:16.0

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = BlurifyPrefs

BlurifyPrefs_FILES = BlurifyRootListController.m BlurifyExclusionsListController.m
BlurifyPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
BlurifyPrefs_FRAMEWORKS = UIKit
# Preferences.framework is private and not in every SDK; PSListController is resolved at
# load time from the Settings process (the only host for this bundle).
BlurifyPrefs_LDFLAGS = -undefined dynamic_lookup
BlurifyPrefs_INSTALL_PATH = /Library/PreferenceBundles

include $(THEOS_MAKE_PATH)/bundle.mk

internal-stage::
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences$(ECHO_END)
	$(ECHO_NOTHING)cp BlurifyPrefs.plist $(THEOS_STAGING_DIR)/Library/PreferenceLoader/Preferences/Blurify.plist$(ECHO_END)
