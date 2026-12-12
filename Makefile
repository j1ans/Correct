TARGET = iphone:clang:16.5:16.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless
INSTALL_TARGET_PROCESSES = Music Preferences

include $(THEOS)/makefiles/common.mk
TWEAK_NAME = Correct
Correct_FILES = Tweak.xm CRCatalog.m CRNames.m CRHeader.m CRHeader.swift
Correct_CFLAGS = -fobjc-arc
Correct_FRAMEWORKS = UIKit Foundation MediaPlayer
ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
Correct_CFLAGS += -DCR_ROOTLESS=1
else ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
Correct_CFLAGS += -DCR_ROOTHIDE=1
endif
include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += CorrectPrefs
include $(THEOS_MAKE_PATH)/aggregate.mk

# PreferenceLoader reads its entries when Settings starts. Match the shell
# path to the installed environment when Sileo configures the package.
ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
before-package::
	sed '1s|/bin/sh|$(THEOS_PACKAGE_INSTALL_PREFIX)/bin/sh|' "$(THEOS_LAYOUT_DIR)/DEBIAN/postinst" > "$(THEOS_STAGING_DIR)/DEBIAN/postinst"
endif
