ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:14.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = QingFengCam
QingFengCam_FILES = $(wildcard Sources/*.m)
QingFengCam_CFLAGS = -fobjc-arc -fobjc-exceptions -O2 -Wall -Wno-deprecated-declarations -Wno-unguarded-availability-new
QingFengCam_FRAMEWORKS = UIKit Foundation AVFoundation CoreMedia CoreVideo VideoToolbox AudioToolbox CoreImage CoreGraphics CoreFoundation QuartzCore Accelerate PhotosUI UniformTypeIdentifiers

include $(THEOS_MAKE_PATH)/tweak.mk
