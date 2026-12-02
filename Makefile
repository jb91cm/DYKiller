#
#  DYKiller —— 抖音 UI 增强插件（模块化 hook 框架）
#

TARGET = iphone:clang:latest:14.0
ARCHS = arm64 arm64e

INSTALL_TARGET_PROCESSES = Aweme

DK_VERSION := $(shell awk -F': *' '$$1 == "Version" { print $$2; exit }' control)
DYKILLER_PACKAGE_SCHEME ?= $(if $(THEOS_PACKAGE_SCHEME),$(THEOS_PACKAGE_SCHEME),rootful)

ifeq ($(strip $(DK_VERSION)),)
$(error Missing Version in control)
endif

ifeq ($(DYKILLER_PACKAGE_SCHEME),rootful)
unexport THEOS_PACKAGE_SCHEME
DYKILLER_PACKAGE_SUFFIX = arm-rootful
else ifeq ($(DYKILLER_PACKAGE_SCHEME),rootless)
export THEOS_PACKAGE_SCHEME = rootless
DYKILLER_PACKAGE_SUFFIX = arm64-rootless
else ifeq ($(DYKILLER_PACKAGE_SCHEME),roothide)
export THEOS_PACKAGE_SCHEME = roothide
DYKILLER_PACKAGE_SUFFIX = arm64e-roothide
else
$(error Unsupported DYKILLER_PACKAGE_SCHEME: $(DYKILLER_PACKAGE_SCHEME))
endif

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = DYKiller DKDuoTab
# DYKiller 是原版插件（不含 Duo 侧栏适配）。
# DKDuoAvoidance.xm 是旧的 DYKiller 依赖版侧栏适配，
# 已被独立的 DKDuoTab 取代，不再编进任何 tweak，
# 所以从 DYKiller 的文件列表里排除它（留着当参考，不删）。
DYKiller_FILES = $(filter-out src/Features/TabBar/DKDuoAvoidance.xm,$(shell find src -type f \( -name '*.m' -o -name '*.mm' -o -name '*.x' -o -name '*.xm' -o -name '*.c' -o -name '*.cc' -o -name '*.cpp' \) | sort))
# DKDuoTab：Duo 侧栏适配的独立插件，不依赖 DYKiller。
# 源码在 duotab/（不在 src/ 下），不会混进 DYKiller；
# 自己建桥（隐藏的 UITabBarController）让系统生成侧栏，
# 自己藏抖音底栏、自己转发票按。单独的 dylib，
# 只装它就能用，不用装 DYKiller。
DKDuoTab_FILES = duotab/DKDuoTab.xm
DKDuoTab_INCLUDE_DIRS = $(shell find src -type d | sort)
DKDuoTab_CFLAGS = -fobjc-arc -w -fmodules-cache-path=$(CURDIR)/debug/details/cache/module-cache $(addprefix -I,$(DKDuoTab_INCLUDE_DIRS))
DKDuoTab_FRAMEWORKS = UIKit Foundation
DKDuoTab_LOGOS_DEFAULT_GENERATOR = internal
DYKiller_INCLUDE_DIRS = $(shell find src -type d | sort)
DYKiller_CFLAGS = -fobjc-arc -w -fmodules-cache-path=$(CURDIR)/debug/details/cache/module-cache $(addprefix -I,$(DYKiller_INCLUDE_DIRS)) -DDK_VERSION=@\"$(DK_VERSION)\"
DYKiller_FRAMEWORKS = UIKit Foundation QuartzCore CoreGraphics Photos PhotosUI ImageIO UniformTypeIdentifiers AudioToolbox AVFAudio AVFoundation CoreMedia MediaToolbox Accelerate
DYKiller_LDFLAGS += -lz
DYKiller_LOGOS_DEFAULT_GENERATOR = internal

export THEOS_STRICT_LOGOS = 0
export ERROR_ON_WARNINGS = 0
export LOGOS_DEFAULT_GENERATOR = internal

include $(THEOS_MAKE_PATH)/tweak.mk

clean::
	@rm -rf .theos packages

package-rootful::
	@rm -rf .theos
	@$(MAKE) all package DYKILLER_PACKAGE_SCHEME=rootful FINALPACKAGE=1

package-rootless::
	@rm -rf .theos
	@$(MAKE) all package DYKILLER_PACKAGE_SCHEME=rootless FINALPACKAGE=1

package-roothide::
	@if [ -d "$(THEOS_VENDOR_MODULE_PATH)/roothide" ] || [ -d "$(THEOS_MODULE_PATH)/roothide" ]; then \
		rm -rf .theos; \
		$(MAKE) all package DYKILLER_PACKAGE_SCHEME=roothide FINALPACKAGE=1; \
	elif [ "$$GITHUB_ACTIONS" = "true" ]; then \
		echo "error: roothide Theos package scheme is required in CI."; \
		exit 1; \
	else \
		echo "warning: roothide Theos package scheme not found; skipped roothide package."; \
	fi

all-packages::
	@rm -rf packages
	@mkdir -p packages
	@$(MAKE) package-rootful FINALPACKAGE=1
	@$(MAKE) package-rootless FINALPACKAGE=1
	@$(MAKE) package-roothide FINALPACKAGE=1

before-package::
ifneq ($(THEOS_PACKAGE_INSTALL_PREFIX),)
	@mkdir -p "$(_THEOS_SCHEME_STAGE)"
endif

after-package::
	@mkdir -p packages
	@DEB=$$(cat "$(_THEOS_LOCAL_DATA_DIR)/last_package" 2>/dev/null || true); \
	 OUT="packages/DYKiller_$(DK_VERSION)_$(DYKILLER_PACKAGE_SUFFIX).deb"; \
	 if [ -n "$$DEB" ] && [ -f "$$DEB" ]; then mv -f "$$DEB" "$$OUT"; fi
	@if [ "$(DYKILLER_PACKAGE_SCHEME)" = "rootful" ]; then \
		DYLIB="$(THEOS_OBJ_DIR)/DYKiller.dylib"; \
		if [ -n "$$DYLIB" ]; then cp -f "$$DYLIB" packages/DYKiller.dylib; fi; \
		PKDYLIB="$(THEOS_OBJ_DIR)/DKDuoTab.dylib"; \
		if [ -f "$$PKDYLIB" ]; then cp -f "$$PKDYLIB" packages/DKDuoTab.dylib; fi; \
	fi
	@echo "==> 成品: packages/DYKiller_$(DK_VERSION)_$(DYKILLER_PACKAGE_SUFFIX).deb"
