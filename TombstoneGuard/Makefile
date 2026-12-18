export THEOS_PACKAGE_SCHEME ?= roothide

TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := TombstoneGuard
TombstoneGuard_FILES := SpringBoard.xm ../Shared/BTCommon.m
TombstoneGuard_CFLAGS := -fobjc-arc -I../Shared
TombstoneGuard_FRAMEWORKS := UIKit

include $(THEOS)/makefiles/tweak.mk

TOOL_NAME := TombstoneGuardRecovery
TombstoneGuardRecovery_FILES := Recovery.m
TombstoneGuardRecovery_CFLAGS := -fobjc-arc -I../Shared
TombstoneGuardRecovery_FRAMEWORKS := Foundation
TombstoneGuardRecovery_INSTALL_PATH := /Library/TombstoneGuard

include $(THEOS)/makefiles/tool.mk

BUNDLE_NAME := TombstoneGuardPrefs
TombstoneGuardPrefs_FILES := Prefs/TGRootListController.m
TombstoneGuardPrefs_CFLAGS := -fobjc-arc -IPrefs
TombstoneGuardPrefs_FRAMEWORKS := UIKit
TombstoneGuardPrefs_EXTRA_FRAMEWORKS := Preferences
TombstoneGuardPrefs_LDFLAGS := -F$(THEOS_PROJECT_DIR)/Prefs/stubs
TombstoneGuardPrefs_INSTALL_PATH := /Library/PreferenceBundles
TombstoneGuardPrefs_RESOURCE_DIRS := Prefs/Resources
TombstoneGuardPrefs_INFOPLIST_FILE := Prefs/Resources/Info.plist

include $(THEOS)/makefiles/bundle.mk

before-package::
	@set -euo pipefail; \
	chmod 0755 .theos/_/DEBIAN/postinst .theos/_/DEBIAN/prerm; \
	for BIN in .theos/obj/debug/TombstoneGuard.dylib \
	           .theos/obj/debug/TombstoneGuardRecovery \
	           .theos/obj/debug/TombstoneGuardPrefs.bundle/TombstoneGuardPrefs \
	           .theos/obj/TombstoneGuard.dylib \
	           .theos/obj/TombstoneGuardRecovery \
	           .theos/obj/TombstoneGuardPrefs.bundle/TombstoneGuardPrefs; do \
	  [ -f "$$BIN" ] || continue; \
	  INFO=$$(lipo -info "$$BIN"); echo "$$INFO"; \
	  case "$$INFO" in *arm64e*) ;; *) echo "!! $$BIN missing arm64e"; exit 1;; esac; \
	done
