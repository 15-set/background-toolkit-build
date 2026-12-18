export THEOS_PACKAGE_SCHEME ?= roothide

TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := TombstoneGuard MemoryBalance
TombstoneGuard_FILES := TombstoneGuard/SpringBoard.xm Shared/BTCommon.m
TombstoneGuard_CFLAGS := -fobjc-arc -IShared
TombstoneGuard_FRAMEWORKS := UIKit
MemoryBalance_FILES := MemoryBalance/Client.xm Shared/BTCommon.m
MemoryBalance_CFLAGS := -fobjc-arc -IShared
MemoryBalance_FRAMEWORKS := UIKit

include $(THEOS)/makefiles/tweak.mk

TOOL_NAME := TombstoneGuardRecovery
TombstoneGuardRecovery_FILES := TombstoneGuard/Recovery.m
TombstoneGuardRecovery_CFLAGS := -fobjc-arc -IShared
TombstoneGuardRecovery_FRAMEWORKS := Foundation
TombstoneGuardRecovery_INSTALL_PATH := /Library/TombstoneGuard

include $(THEOS)/makefiles/tool.mk

BUNDLE_NAME := BackgroundToolkitPrefs
BackgroundToolkitPrefs_FILES := Prefs/BTRootListController.m
BackgroundToolkitPrefs_CFLAGS := -fobjc-arc -IPrefs
BackgroundToolkitPrefs_FRAMEWORKS := UIKit
BackgroundToolkitPrefs_EXTRA_FRAMEWORKS := Preferences
BackgroundToolkitPrefs_LDFLAGS := -F$(THEOS_PROJECT_DIR)/Prefs/stubs
BackgroundToolkitPrefs_INSTALL_PATH := /Library/PreferenceBundles
BackgroundToolkitPrefs_RESOURCE_DIRS := Prefs/Resources
BackgroundToolkitPrefs_INFOPLIST_FILE := Prefs/Resources/Info.plist

include $(THEOS)/makefiles/bundle.mk

before-package::
	@set -euo pipefail; \
	chmod 0755 .theos/_/DEBIAN/postinst .theos/_/DEBIAN/prerm; \
	for BIN in .theos/obj/debug/TombstoneGuard.dylib \
	           .theos/obj/debug/MemoryBalance.dylib \
	           .theos/obj/debug/TombstoneGuardRecovery \
	           .theos/obj/debug/BackgroundToolkitPrefs.bundle/BackgroundToolkitPrefs \
	           .theos/obj/TombstoneGuard.dylib \
	           .theos/obj/MemoryBalance.dylib \
	           .theos/obj/TombstoneGuardRecovery \
	           .theos/obj/BackgroundToolkitPrefs.bundle/BackgroundToolkitPrefs; do \
	  [ -f "$$BIN" ] || continue; \
	  INFO=$$(lipo -info "$$BIN"); echo "$$INFO"; \
	  case "$$INFO" in *arm64e*) ;; *) echo "!! $$BIN missing arm64e"; exit 1;; esac; \
	done
