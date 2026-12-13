TARGET := iphone:clang:15.6:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = FlyviPrefs

FlyviPrefs_FILES = FLVRootListController.m
FlyviPrefs_FRAMEWORKS = UIKit
FlyviPrefs_PRIVATE_FRAMEWORKS = Preferences
FlyviPrefs_INSTALL_PATH = /Library/PreferenceBundles
FlyviPrefs_CFLAGS = -fobjc-arc -fno-modules

include $(THEOS_MAKE_PATH)/bundle.mk
