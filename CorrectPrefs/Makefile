TARGET = iphone:clang:16.5:16.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless
include $(THEOS)/makefiles/common.mk
BUNDLE_NAME = CorrectPrefs
CorrectPrefs_FILES = CRRootController.m
CorrectPrefs_CFLAGS = -fobjc-arc
CorrectPrefs_FRAMEWORKS = UIKit
CorrectPrefs_PRIVATE_FRAMEWORKS = Preferences
CorrectPrefs_INSTALL_PATH = /Library/PreferenceBundles
include $(THEOS_MAKE_PATH)/bundle.mk
