export TARGET = iphone:clang:16.5:15.0
export ARCHS = arm64 arm64e
# roothide（隐根）包：安装到 roothide 的随机根前缀，普通 dpkg 路径不可见
export THEOS_PACKAGE_SCHEME = roothide
export DEBUG = 0

INSTALL_TARGET_PROCESSES = HBuilder

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CourseSkip

CourseSkip_FILES = Tweak.x SkipEngine.mm
CourseSkip_CFLAGS = -fobjc-arc
CourseSkip_FRAMEWORKS = UIKit Foundation WebKit
CourseSkip_PRIVATE_FRAMEWORKS =

include $(THEOS)/makefiles/tweak.mk

after-install::
	install.exec "killall -9 SpringBoard"
