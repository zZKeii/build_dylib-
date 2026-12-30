# ============================================================
#  VSProBypass - Makefile
#
#  Cach 1: Theos (GitHub Actions / Linux / macOS co Theos)
#          export THEOS=/opt/theos   (hoac ~/theos)
#          make
#  Cach 2: macOS co Xcode (xcrun clang + iOS SDK) - khong can Theos
#          make
#
#  Ket qua: VSProBypass.dylib (arm64)
# ============================================================

NAME := VSProBypass
SRC  := VSProBypass.m

ifneq ($(strip $(THEOS)),)

# ---------------- Theos mode ----------------
TARGET  := iphone:clang:latest:15.0
ARCHS   := arm64
include $(THEOS)/makefiles/common.mk

LIBRARY_NAME        := $(NAME)
$(NAME)_FILES       := $(SRC)
$(NAME)_CFLAGS      := -fno-objc-arc -O2 -Wall -Wno-deprecated-declarations -Wno-unused-function
$(NAME)_FRAMEWORKS  := Foundation UIKit
$(NAME)_INSTALL_PATH = /usr/lib

include $(THEOS_MAKE_PATH)/library.mk

else

# ---------------- plain xcrun (macOS) ----------------
SDK     := $(shell xcrun --sdk iphoneos --show-sdk-path)
CC      := xcrun --sdk iphoneos clang
CFLAGS  := -arch arm64 -miphoneos-version-min=15.0 -isysroot $(SDK) \
           -dynamiclib -fno-objc-arc -O2 -Wall \
           -Wno-deprecated-declarations -Wno-unused-function
LDFLAGS := -framework Foundation -framework UIKit \
           -install_name @executable_path/Frameworks/$(NAME).dylib

all: $(NAME).dylib

$(NAME).dylib: $(SRC)
	$(CC) $(CFLAGS) $(LDFLAGS) $(SRC) -o $(NAME).dylib

clean:
	rm -f $(NAME).dylib

.PHONY: all clean

endif
