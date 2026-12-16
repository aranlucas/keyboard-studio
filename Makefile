SHELL := /bin/bash
# Git hooks can inherit the Command Line Tools SDK while Swift uses Xcode.
export SDKROOT := $(shell xcrun --sdk macosx --show-sdk-path)
secret_pattern := BEGIN (RSA|OPENSSH|EC|PGP) PRIVATE KEY|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-[A-Za-z0-9_-]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|glpat-[A-Za-z0-9_-]{20,}|(cfp_|cf_)[A-Za-z0-9_-]{20,}|npm_[A-Za-z0-9_-]{20,}|(CLOUDFLARE_API_TOKEN|CLOUDFLARE_API_KEY|CF_API_TOKEN)[[:space:]]*[:=][[:space:]]*[A-Za-z0-9_-]{20,}|NPM_TOKEN[[:space:]]*[:=][[:space:]]*[A-Za-z0-9_-]{20,}

.PHONY: ci current secrets lint analyze test release

# The two Swift configurations use independent build databases.
ci: current

current:
	$(MAKE) -k -j2 secrets lint analyze test release

secrets:
	@git grep -IlE '$(secret_pattern)'; case $$? in 0) echo "Potential credential material in the tracked files above"; exit 1;; 1) exit 0;; *) exit 2;; esac

lint:
	git diff --check HEAD^1 HEAD --
	git diff --check
	git diff --cached --check
	swift package --scratch-path .build/ci-graph show-dependencies

analyze:
	clang --analyze -Xanalyzer -analyzer-werror -Xanalyzer -analyzer-output=text -I Sources/CHIDBridge/include Sources/CHIDBridge/CHIDBridge.c

test:
	swift test -j 1

release:
	swift build --scratch-path .build/ci-release -c release -j 1 -Xswiftc -num-threads -Xswiftc 1
	swift run --scratch-path .build/ci-release -c release --skip-build protocol-check
