# aries rootfs / TWRP 刷机包。用法见 README.md。

SHELL := /bin/bash
.SUFFIXES:
.DEFAULT_GOAL := all

SRC := $(patsubst %/,%,$(dir $(realpath $(lastword $(MAKEFILE_LIST)))))
RUN := sudo -n
# stamp 由 make 用普通用户写，work/ 需保持开发者属主
DEV_UID := $(shell id -u)
DEV_GID := $(shell id -g)

empty :=
space := $(empty) $(empty)

ALPINE_RELEASE ?=
ARCH           ?= armv7
MIRROR         ?= https://dl-cdn.alpinelinux.org/alpine

CONFIG_DIR   := $(SRC)/config
RESOLVE_LAYERS := $(SRC)/scripts/resolve-layers.sh

# 分层：base 永远叠加；PROFILE 里的层按各自的 requires 展开
PROFILE        ?= base
PROFILE_LIST   := $(strip $(shell SRC_DIR='$(SRC)' CONFIG_DIR='$(CONFIG_DIR)' bash $(RESOLVE_LAYERS) $(PROFILE) 2>/dev/null))
EXTRA_PROFILES := $(filter-out base,$(PROFILE_LIST))
PROFILE_SLUG   := $(if $(EXTRA_PROFILES),$(subst $(space),-,$(EXTRA_PROFILES)),base)

BASE_DIR     := $(CONFIG_DIR)/base
PROFILE_DIRS := $(foreach p,$(EXTRA_PROFILES),$(CONFIG_DIR)/profiles/$(p))
LAYER_DIRS   := $(BASE_DIR) $(PROFILE_DIRS)
LAYERS       := $(strip base $(EXTRA_PROFILES))

OUT       := $(SRC)/out
WORK_ROOT := $(SRC)/work
WORK      := $(WORK_ROOT)/$(PROFILE_SLUG)

MINIROOTFS := $(WORK_ROOT)/.minirootfs
# 记录里指向的 tarball 被删了（distclean、手删）就让 fetch 重新解析
$(shell t=$$(cat $(MINIROOTFS) 2>/dev/null); \
	[ -z "$$t" ] || [ -f "$$t" ] || { \
		echo "==> $(patsubst $(SRC)/%,%,$(MINIROOTFS)) 指向的 $(notdir $$t) 不见了，重新取" >&2; \
		rm -f $(MINIROOTFS); })

ROOTFS_DIR := $(WORK)/rootfs
ROOTFS_TAR ?= $(OUT)/rootfs-$(PROFILE_SLUG).tar.gz

APK_BRANCH ?=
# 包名跟随具体分支；TARBALL 留空让脚本查镜像，网络不通再退回本地 tarball
APK_BRANCH_RESOLVED := $(shell APK_BRANCH='$(APK_BRANCH)' ARCH='$(ARCH)' MIRROR='$(MIRROR)' SRC_DIR='$(SRC)' bash $(SRC)/scripts/apk-branch.sh 2>/dev/null || echo latest-stable)

TARGET_DIR ?= /data/rootfs
DATE       ?= $(shell date +%Y%m%d)
ZIP_NAME   ?= aries-alpine-$(PROFILE_SLUG)-$(APK_BRANCH_RESOLVED)-$(DATE).zip
ZIP        ?= $(OUT)/$(ZIP_NAME)

APK_UPGRADE   ?= yes
ROOT_PASSWORD ?= alpine
TIMEZONE      ?= Asia/Shanghai
HOSTNAME      ?= aries
KERNEL_MODULES ?=
APK_CACHE     ?= $(WORK_ROOT)/apkcache
COMPRESS      ?= gzip
SOURCE_DATE_EPOCH ?= 0

# 桌面层 post-install.sh 用的普通用户
DESKTOP_USER     ?= aries
DESKTOP_PASSWORD ?= 123456

# PACKAGES 替换各层清单，ADD_PACKAGES 追加（服务同理）
PACKAGES     ?=
ADD_PACKAGES ?=
SERVICES     ?=
ADD_SERVICES ?=

# 本地包清单，格式见 README.md
ADD_LOCAL_PKGS ?=
LOCAL_PKG_FILES := $(foreach d,$(LAYER_DIRS),$(d)/packages_local.list)
local_pkg_entries = $(shell for f in $(LOCAL_PKG_FILES); do [ -f "$$f" ] || continue; sed -e 's/#.*//' "$$f"; done | awk 'NF && !seen[$$0]++ { printf "%s ", $$0 }')
ifeq ($(origin LOCAL_PKGS),undefined)
LOCAL_PKG_OVERRIDE := $(local_pkg_entries)
else
LOCAL_PKG_OVERRIDE :=
endif
LOCAL_PKG_ENTRIES := $(strip $(LOCAL_PKGS) $(LOCAL_PKG_OVERRIDE) $(ADD_LOCAL_PKGS))
local_recipes = $(shell printf '%s\n' $(LOCAL_PKG_ENTRIES) | sed 's/:.*//' | awk 'NF && !seen[$$1]++ { printf "%s ", $$1 }')
local_pkg_names = $(shell printf '%s\n' $(LOCAL_PKG_ENTRIES) | awk -F: '{ if (NF > 1) { n = split($$2, a, ","); for (i = 1; i <= n; i++) if (a[i] != "") print a[i] } else print $$1 }' | awk 'NF && !seen[$$0]++ { printf "%s ", $$0 }')
LOCAL_RECIPES   := $(strip $(local_recipes))
LOCAL_PKG_NAMES := $(strip $(local_pkg_names))

PKG          ?= adbd
JOBS         ?= 6
PACKAGES_OUT   ?= $(OUT)/packages
PKGBUILD_ROOT  ?= $(WORK_ROOT)/pkgbuild

# 每个配方按内容 hash 单独记 stamp：注释变动不重编，切 profile 也不会漏编
LOCAL_STAMP_DIR := $(WORK_ROOT)/.local-pkgs
pkg_hash        = $(shell find $(SRC)/packages/$(1) -type f -print0 2>/dev/null | sort -z | xargs -0 sha256sum | sha256sum | cut -c1-12)
local_stamp     = $(LOCAL_STAMP_DIR)/$(1)-$(call pkg_hash,$(1))
LOCAL_STAMPS    := $(foreach p,$(LOCAL_RECIPES),$(call local_stamp,$(p)))

FETCH_MINIROOTFS := $(SRC)/scripts/fetch-minirootfs.sh
BUILD_ROOTFS  := $(SRC)/scripts/build-rootfs.sh
BUILD_PACKAGE := $(SRC)/scripts/build-package.sh
PACK_ZIP      := $(SRC)/scripts/mk-flashable-zip.sh
MKZIP         := $(SRC)/scripts/mkzip.py
UPDATE_BINARY_IN := $(SRC)/scripts/recovery/update-binary.in
UPDATER_SCRIPT   := $(SRC)/scripts/recovery/updater-script

REPOS_FILE := $(BASE_DIR)/repositories

LAYER_FILES := $(shell find $(LAYER_DIRS) -type f 2>/dev/null)
HOOK_LIB    := $(CONFIG_DIR)/lib/hooks.sh
HOOK_LIB_FILES := $(shell find $(CONFIG_DIR)/lib -type f 2>/dev/null)

# sudo 会吃掉环境，显式用 env 带过去
define BUILD_ENV
	SRC_DIR='$(SRC)' CONFIG_DIR='$(CONFIG_DIR)' LAYERS='$(LAYERS)' \
	PROFILE='$(PROFILE_SLUG)' WORK_DIR='$(WORK_ROOT)' ROOTFS_DIR='$(ROOTFS_DIR)' \
	OUT_DIR='$(OUT)' TARBALL='$(shell cat $(MINIROOTFS) 2>/dev/null)' \
	REPOS_FILE='$(REPOS_FILE)' APK_BRANCH='$(APK_BRANCH)' \
	APK_UPGRADE='$(APK_UPGRADE)' PACKAGES='$(PACKAGES)' \
	ADD_PACKAGES='$(ADD_PACKAGES)' SERVICES='$(SERVICES)' \
	ADD_SERVICES='$(ADD_SERVICES)' ROOT_PASSWORD='$(ROOT_PASSWORD)' \
	TIMEZONE='$(TIMEZONE)' HOSTNAME='$(HOSTNAME)' \
	DESKTOP_USER='$(DESKTOP_USER)' DESKTOP_PASSWORD='$(DESKTOP_PASSWORD)' \
	KERNEL_MODULES='$(KERNEL_MODULES)' APK_CACHE='$(APK_CACHE)' \
	SOURCE_DATE_EPOCH='$(SOURCE_DATE_EPOCH)' COMPRESS='$(COMPRESS)' \
	ROOTFS_TAR='$(ROOTFS_TAR)' LOCAL_PKGS='$(LOCAL_PKG_NAMES)' \
	HOOK_LIB='$(HOOK_LIB)' PACKAGES_OUT='$(PACKAGES_OUT)'
endef

define PACKAGE_ENV
	SRC_DIR='$(SRC)' WORK_DIR='$(WORK_ROOT)' OUT_DIR='$(OUT)' \
	TARBALL='$(shell cat $(MINIROOTFS) 2>/dev/null)' REPOS_FILE='$(REPOS_FILE)' \
	APK_BRANCH='$(APK_BRANCH)' APK_CACHE='$(APK_CACHE)' ARCH='$(ARCH)' \
	JOBS='$(JOBS)' PKG_DIR='$(SRC)/packages/$(PKG)' \
	BUILD_ROOT='$(PKGBUILD_ROOT)' OUT_PACKAGES='$(PACKAGES_OUT)'
endef

.PHONY: all fetch package rootfs zip shell check show profiles check-profile \
        ensure-work clean distclean help FORCE

all: $(ZIP)

ensure-work:
	@$(RUN) mkdir -p $(WORK_ROOT)
	@$(RUN) chown $(DEV_UID):$(DEV_GID) $(WORK_ROOT)

check-profile:
	@SRC_DIR='$(SRC)' CONFIG_DIR='$(CONFIG_DIR)' bash $(RESOLVE_LAYERS) $(PROFILE) >/dev/null

profiles:
	@printf '%-14s %s\n' base '纯基础系统'
	@for d in $(CONFIG_DIR)/profiles/*/; do \
		[ -d "$$d" ] || continue; \
		n=$$(basename "$$d"); \
		desc=$$(head -1 "$$d/packages.list" 2>/dev/null | sed 's/^#[[:space:]]*//'); \
		req=$$(sed -e 's/#.*//' "$$d/requires" 2>/dev/null | awk 'NF { printf "%s ", $$1 }'); \
		printf '%-14s %s%s\n' "$$n" "$${desc:-（无描述）}" "$${req:+  <- $$req}"; \
	done

show: check-profile
	@printf '%-13s : %s\n' 'profile' '$(PROFILE)'
	@printf '%-13s : %s\n' 'layers' '$(LAYERS)'
	@printf '%-13s : %s\n' 'local recipes' '$(LOCAL_RECIPES)'
	@printf '%-13s : %s\n' 'local pkgs' '$(LOCAL_PKG_NAMES)'
	@printf '%-13s : %s\n' 'work' '$(patsubst $(SRC)/%,%,$(ROOTFS_DIR))'
	@printf '%-13s : %s\n' 'tar' '$(patsubst $(SRC)/%,%,$(ROOTFS_TAR))'
	@printf '%-13s : %s\n' 'zip' '$(ZIP_NAME)'
	@for f in packages.list services.list; do \
		echo "--- $$f ---"; \
		for l in $(LAYERS); do \
			case $$l in \
				base) d='$(BASE_DIR)' ;; \
				*)    d='$(CONFIG_DIR)/profiles/'$$l ;; \
			esac; \
			[ -f "$$d/$$f" ] || continue; \
			sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$$//' "$$d/$$f" | grep -v '^$$' \
				| sed "s|^|$$l: |"; \
		done | awk '{ k = $$2; if (seen[k]++) { sub(/^[^ ]+ /, "      + "); } print }'; \
	done

FETCH_ENV = ALPINE_RELEASE='$(ALPINE_RELEASE)' ARCH='$(ARCH)' MIRROR='$(MIRROR)'

fetch:
	@$(FETCH_ENV) bash $(FETCH_MINIROOTFS)

FORCE:

# 每次解析最新版本；只在路径变化时更新 stamp，避免旧包挡道或无谓重编。
$(MINIROOTFS): $(FETCH_MINIROOTFS) FORCE | ensure-work
	@if [ -z '$(MINIROOTFS_SKIP_FETCH)' ] || [ ! -s '$@' ] || [ ! -f "$$(cat '$@' 2>/dev/null)" ]; then \
		$(FETCH_ENV) bash $(FETCH_MINIROOTFS) > $@.tmp; \
		if cmp -s "$@" "$@.tmp" 2>/dev/null; then rm -f "$@.tmp"; else mv -f "$@.tmp" "$@"; fi; \
	fi

package: $(MINIROOTFS) | check-profile
	$(RUN) env $(PACKAGE_ENV) bash $(BUILD_PACKAGE) $(PKG)

$(LOCAL_STAMP_DIR): | ensure-work
	@mkdir -p $@

define LOCAL_PKG_RULE
$(call local_stamp,$(1)): $(BUILD_PACKAGE) | $(LOCAL_STAMP_DIR)
	@$(MAKE) --no-print-directory package PKG=$(1) MINIROOTFS_SKIP_FETCH=1
	@touch $$@
endef
$(foreach p,$(LOCAL_RECIPES),$(eval $(call LOCAL_PKG_RULE,$(p))))

rootfs: $(ROOTFS_TAR)

# 目录本身也是依赖：检测从 overlay 里删掉文件的情形
$(ROOTFS_TAR): $(MINIROOTFS) $(BUILD_ROOTFS) $(RESOLVE_LAYERS) $(SRC)/Makefile $(LAYER_DIRS) \
               $(LAYER_FILES) $(HOOK_LIB_FILES) $(LOCAL_STAMPS) | check-profile
	$(RUN) env $(BUILD_ENV) bash $(BUILD_ROOTFS) build

zip: $(ZIP)

$(ZIP): $(ROOTFS_TAR) $(PACK_ZIP) $(MKZIP) $(SRC)/Makefile $(UPDATE_BINARY_IN) $(UPDATER_SCRIPT)
	$(RUN) env SRC_DIR='$(SRC)' WORK_DIR='$(WORK_ROOT)' OUT_DIR='$(OUT)' \
	    ROOTFS_TAR='$(ROOTFS_TAR)' TARGET_DIR='$(TARGET_DIR)' \
	    ZIP_NAME='$(ZIP_NAME)' ZIP='$(ZIP)' \
	    UPDATE_BINARY_IN='$(UPDATE_BINARY_IN)' UPDATER_SCRIPT='$(UPDATER_SCRIPT)' \
	    MKZIP='$(MKZIP)' bash $(PACK_ZIP)

shell: | check-profile
	$(RUN) env $(BUILD_ENV) bash $(BUILD_ROOTFS) shell

check:
	@test -f $(ZIP) || { echo "ERROR: 缺 $(ZIP)，先 make" >&2; exit 1; }
	@unzip -l $(ZIP)
	@for f in update-binary updater-script; do \
		unzip -p $(ZIP) META-INF/com/google/android/$$f | grep -q '@@' \
			&& { echo "ERROR: $$f 占位没替换" >&2; exit 1; } \
			|| echo "==> $$f 占位已替换"; \
	done

clean:
	@for d in $(WORK_ROOT)/*/rootfs $(WORK_ROOT)/rootfs; do \
		[ -d "$$d" ] || continue; \
		$(RUN) env ROOTFS_DIR="$$d" bash $(BUILD_ROOTFS) umount || exit 1; \
	done
	$(RUN) env BUILD_ROOT='$(PKGBUILD_ROOT)' bash $(BUILD_PACKAGE) umount
	$(RUN) rm -rf $(WORK_ROOT) $(OUT)

distclean: clean
	rm -f $(SRC)/alpine-minirootfs-*.tar.gz

help:
	@echo '用法: make [目标] [变量=值 ...]；详见 README.md'
	@echo '目标: all profiles show package fetch rootfs zip shell check clean distclean'
	@echo '  make PROFILE=phosh          基础 + 共用桌面层 + Phosh'
	@echo '  make PROFILE=plasma-mobile  基础 + 共用桌面层 + Plasma Mobile'
	@echo '常用变量: PROFILE PACKAGES ADD_PACKAGES SERVICES ADD_SERVICES ROOT_PASSWORD'
	@echo '          LOCAL_PKGS ADD_LOCAL_PKGS（本地包，见 config/*/packages_local.list）'
	@echo '          KERNEL_MODULES APK_BRANCH ALPINE_RELEASE TARGET_DIR COMPRESS'
