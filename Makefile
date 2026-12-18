TARGET = iphone:clang:16.5:15.0
# 只注入 SpringBoard，arm64e 单切片
ARCHS = arm64e

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = VitreuxPopupOpaque

VitreuxPopupOpaque_FILES = VitreuxPopupOpaque.m
VitreuxPopupOpaque_CFLAGS = -fno-objc-arc -fno-stack-protector -Wno-deprecated-declarations -Os
VitreuxPopupOpaque_LDFLAGS = -install_name @loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/VitreuxPopupOpaque.dylib -dead_strip -Wl,-no_data_const

include $(THEOS_MAKE_PATH)/tweak.mk

after-install::
	install.exec "killall -9 SpringBoard"
