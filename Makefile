# k8stoolbox 的构建入口。不依赖 make 也能跑：bash tests/run.sh

SHELL := /bin/bash

# 工程自带的 shellkit 副本。工程可能被 vendor 到别的机器上，
# 那时 PATH 上不一定有 shellkit —— 有自带副本就用它。
#
# VENDOR_DIR 是生成工程时按**实际落点**写进来的（默认 vendor/shellkit；
# Go 模块仓的仓根不能放 vendor/，那种仓用 third_party/shellkit —— 见 issue #143）。
VENDOR_DIR := vendor/shellkit
VENDOR_CLI := $(VENDOR_DIR)/shellkit

.PHONY: help test lint fmt upgrade completion version vendor

help:
	@printf '%s\n' \
	  'make test        run all tests' \
	  'make lint        shellcheck static analysis' \
	  'make fmt         shfmt format check (check only)' \
	  'make upgrade     upgrade the project to the current template' \
	  'make completion  print the bash completion script' \
	  'make version     print the library version used by the project' \
	  'make vendor      mirror the library into vendor/shellkit'

test:
	@bash tests/run.sh

lint:
	@if command -v shellcheck >/dev/null 2>&1; then \
	  shellcheck -S warning -x bin/*k8stoolbox lib/*.sh commands/*.sh tests/*.sh install.sh; \
	  else echo "shellcheck not installed, skipping"; fi

fmt:
	@if command -v shfmt >/dev/null 2>&1; then \
	  shfmt -d -i 2 -ci bin/*k8stoolbox lib/*.sh commands/*.sh tests/*.sh install.sh; \
	  else echo "shfmt not installed, skipping"; fi

# 升级与镜像的逻辑在 shellkit 这个命令里，不在库里，所以要一个能跑的 shellkit：
# 先用工程自带的副本，没有就退回 PATH 上的 shellkit，都没有就报前置条件错。
# 找不到 shellkit 时库恰恰不可用 —— 这条文案没法在运行期翻译，
# 是生成工程时按生成器的语言塞进 MSG_* 变量的（--set 可覆盖）。
upgrade:
	@if [ -f "$(VENDOR_CLI)" ]; then \
	  bash "$(VENDOR_CLI)" upgrade "$(CURDIR)"; \
	elif command -v shellkit >/dev/null 2>&1; then \
	  shellkit upgrade "$(CURDIR)"; \
	else \
	  printf '%s\n' "shellkit not found: install one first (shellkit install-self), or keep vendor/shellkit/shellkit in this project" >&2; \
	  exit 3; \
	fi

# 把库镜像进工程。镜像落在 $(VENDOR_DIR)/，就是工程自带副本的位置。
vendor:
	@if [ -f "$(VENDOR_CLI)" ]; then \
	  bash "$(VENDOR_CLI)" vendor "$(CURDIR)"; \
	elif command -v shellkit >/dev/null 2>&1; then \
	  shellkit vendor "$(CURDIR)"; \
	else \
	  printf '%s\n' "shellkit not found: install one first (shellkit install-self), or keep vendor/shellkit/shellkit in this project" >&2; \
	  exit 3; \
	fi

# 补全脚本：优先用工程自己的入口生成 —— 程序名与子命令都取自本工程，
# 新增子命令后重跑一次即可。工程入口不在时再退回 shellkit 副本或 PATH 上的 shellkit。
completion:
	@if [ -f "bin/k8stoolbox" ]; then \
	  bash "bin/k8stoolbox" --completion bash; \
	elif [ -f "$(VENDOR_CLI)" ]; then \
	  bash "$(VENDOR_CLI)" completion bash; \
	elif command -v shellkit >/dev/null 2>&1; then \
	  shellkit completion bash; \
	else \
	  printf '%s\n' "cannot generate the completion script: bin/k8stoolbox is missing and no shellkit is available" >&2; \
	  exit 3; \
	fi
	@printf '%s\n' \
	  "install to /etc/bash_completion.d/k8stoolbox (system-wide)" \
	  "or ~/.local/share/bash-completion/completions/k8stoolbox (current user only)" >&2

# 工程用的库版本：库副本在 $(VENDOR_DIR)/ 里，版本号写在 VERSION 文件里。
version:
	@if [ ! -r $(VENDOR_DIR)/VERSION ]; then \
	  printf '%s\n' "no library copy in this project: run make vendor first" >&2; \
	  exit 3; \
	fi; \
	printf 'library %s\n' "$$(tr -d '[:space:]' <$(VENDOR_DIR)/VERSION)"; \
	__tpl=$$(sed -n 's/^template_version=//p' .shellkit-manifest 2>/dev/null | tr -d '[:space:]'); \
	if [ -n "$$__tpl" ]; then printf 'template %s\n' "$$__tpl"; fi
