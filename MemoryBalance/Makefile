export THEOS_PACKAGE_SCHEME ?= roothide

TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := MemoryBalance
MemoryBalance_FILES := Client.xm ../Shared/BTCommon.m
MemoryBalance_CFLAGS := -fobjc-arc -I../Shared
MemoryBalance_FRAMEWORKS := UIKit

include $(THEOS)/makefiles/tweak.mk

BUNDLE_NAME := MemoryBalancePrefs
MemoryBalancePrefs_FILES := Prefs/MBRootListController.m
MemoryBalancePrefs_CFLAGS := -fobjc-arc -IPrefs
MemoryBalancePrefs_FRAMEWORKS := UIKit
MemoryBalancePrefs_EXTRA_FRAMEWORKS := Preferences
MemoryBalancePrefs_LDFLAGS := -F$(THEOS_PROJECT_DIR)/Prefs/stubs
MemoryBalancePrefs_INSTALL_PATH := /Library/PreferenceBundles
MemoryBalancePrefs_RESOURCE_DIRS := Prefs/Resources
MemoryBalancePrefs_INFOPLIST_FILE := Prefs/Resources/Info.plist

include $(THEOS)/makefiles/bundle.mk

before-package::
	@set -euo pipefail; \
	chmod 0755 .theos/_/DEBIAN/postinst; \
	for BIN in .theos/obj/debug/MemoryBalance.dylib \
	           .theos/obj/debug/MemoryBalancePrefs.bundle/MemoryBalancePrefs \
	           .theos/obj/MemoryBalance.dylib \
	           .theos/obj/MemoryBalancePrefs.bundle/MemoryBalancePrefs; do \
	  [ -f "$$BIN" ] || continue; \
	  INFO=$$(lipo -info "$$BIN"); echo "$$INFO"; \
	  case "$$INFO" in *arm64e*) ;; *) echo "!! $$BIN missing arm64e"; exit 1;; esac; \
	done
