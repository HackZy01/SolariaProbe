TARGET := appletv:clang:latest:13.0
INSTALL_TARGET_PROCESSES = PineBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SolariaProbe

SolariaProbe_FILES = Tweak.x
SolariaProbe_CFLAGS = -fobjc-arc
SolariaProbe_FRAMEWORKS = UIKit QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk
