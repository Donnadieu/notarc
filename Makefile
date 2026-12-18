# NotArc's everyday commands. The app itself builds with CMake and Ninja (see CONTRIBUTING.md); this file only names
# the commands so people, agents, the pre-commit hook and CI run the same ones. See AGENTS.md.
#
#   make check      fast guardrails, no build (CI's lint job)
#   make format     format the lines you changed since $(BASE), never whole files
#   make hooks      one time per clone: run the guardrails before every commit
#   make build      build build/Release/NotArc.app
#   make test       the hidden self-test suite (under 3 minutes)
#   make test-relaunch  quit or crash with tabs open, start again: one window

# What "changed" means: since the merge base with BASE. CI passes the pull request's base.
BASE ?= origin/main
APP ?= build/Release/NotArc.app

.PHONY: check lint format-check format prove verify-base hooks build test test-relaunch

check: format-check lint prove verify-base

format-check:
	python3 scripts/lint/check-format.py --base $(BASE)

lint:
	python3 scripts/lint/notarc-lint.py

prove:
	python3 scripts/lint/check-format.py --prove
	python3 scripts/lint/notarc-lint.py --prove

verify-base:
	python3 scripts/lint/notarc-lint.py --verify-base $(BASE)

format:
	python3 scripts/lint/check-format.py --base $(BASE) --fix

hooks:
	git config core.hooksPath .githooks
	@echo "pre-commit hook on: .githooks/pre-commit runs before every commit in this clone"

build:
	cmake -G Ninja -DCMAKE_BUILD_TYPE=Release -S . -B build
	ninja -C build

test:
	scripts/selftest.sh $(APP)

test-relaunch:
	scripts/test-relaunch.sh $(APP)
