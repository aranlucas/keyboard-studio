SHELL := /bin/bash
# Git hooks can inherit the Command Line Tools SDK while Swift uses Xcode.
export SDKROOT := $(shell xcrun --sdk macosx --show-sdk-path)
baseline := e676e65555366958fa08e55d20d6681771e37e56
audit := .build/ci-audit
regressions := splitCompletionAcrossPollsUpdatesLifecycleCache deviceNameRoundTripsUTF16 releasingOneChordKeyPreventsBothHold
secret_pattern := BEGIN (RSA|OPENSSH|EC|PGP) PRIVATE KEY|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-[A-Za-z0-9_-]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|glpat-[A-Za-z0-9_-]{20,}|(cfp_|cf_)[A-Za-z0-9_-]{20,}|npm_[A-Za-z0-9_-]{20,}|(CLOUDFLARE_API_TOKEN|CLOUDFLARE_API_KEY|CF_API_TOKEN)[[:space:]]*[:=][[:space:]]*[A-Za-z0-9_-]{20,}|NPM_TOKEN[[:space:]]*[:=][[:space:]]*[A-Za-z0-9_-]{20,}

.PHONY: ci current secrets lint analyze test release regression-baseline

# The two Swift configurations use independent build databases.
ci: current regression-baseline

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

# Project the candidate core tests onto the audited code, leaving the checkout
# intact. Sync by content so SwiftPM can safely reuse unchanged local inputs.
regression-baseline:
	@set -euo pipefail; \
	  snapshot=$$(mktemp -d); trap 'rm -rf "$$snapshot"' EXIT; \
	  git archive $(baseline) -- Package.swift Sources Tests ':!Tests/KeyboardCoreTests' | tar -x -C "$$snapshot"; \
	  git archive HEAD -- Tests/KeyboardCoreTests | tar -x -C "$$snapshot"; \
	  mkdir -p $(audit)/source $(audit)/logs; \
	  rsync -rlpc --delete "$$snapshot/" $(audit)/source/
	swift build --package-path $(audit)/source --scratch-path "$(CURDIR)/$(audit)/build" --build-tests -j 2
	@set -eu; for regression in $(regressions); do \
	  log="$(audit)/logs/$$regression.log"; \
	  if swift test --package-path $(audit)/source --scratch-path "$(CURDIR)/$(audit)/build" --skip-build --filter "$$regression" > "$$log" 2>&1; then \
	    cat "$$log"; echo "Expected baseline failure: $$regression"; exit 1; \
	  fi; \
	  cat "$$log"; \
	  grep -F "Test $$regression(" "$$log" | grep -E 'recorded an issue .*: (Expectation failed|Caught error)' >/dev/null; \
	done
