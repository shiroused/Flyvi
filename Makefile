export THEOS_PACKAGE_SCHEME = rootless

TARGET := iphone:clang:15.6:15.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Flyvi

Flyvi_FILES = Tweak.x
Flyvi_CFLAGS = -fobjc-arc -fno-modules -Wno-deprecated-declarations -Wno-unused-variable
Flyvi_FRAMEWORKS = UIKit Foundation AVFoundation AudioToolbox IOKit

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += flyviprefs
include $(THEOS_MAKE_PATH)/aggregate.mk
