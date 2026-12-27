SHELL := /bin/bash
.DEFAULT_GOAL := build

SWIFT ?= swift
SWIFTPM_FLAGS ?=
TEST_FLAGS ?=
APP_BUNDLE ?= $(CURDIR)/.build/MacDreamView.app
PACKAGE_VERSION ?=
# Ad hoc by default. A named certificate keeps Screen Recording access across updates.
CODESIGN_IDENTITY ?= -
DOCS_BASE_PATH ?=
export APP_BUNDLE CODESIGN_IDENTITY PACKAGE_VERSION DOCS_BASE_PATH

.PHONY: build release app package test coverage ci docs clean help
# SwiftPM builds and the coverage report share the scratch directory.
.NOTPARALLEL:

build:
	$(SWIFT) build $(SWIFTPM_FLAGS)

release:
	$(SWIFT) build -c release $(SWIFTPM_FLAGS)

app: release
	@set -eu; \
	products="$$($(SWIFT) build -c release --show-bin-path $(SWIFTPM_FLAGS))"; \
	app="$$APP_BUNDLE"; \
	mkdir -p "$$app/Contents/MacOS" "$$app/Contents/Resources"; \
	install -m 0755 "$$products/MacDreamView" "$$app/Contents/MacOS/MacDreamView"; \
	install -m 0644 Packaging/Info.plist "$$app/Contents/Info.plist"; \
	install -m 0644 Packaging/Branding/MacDreamView.icns "$$app/Contents/Resources/MacDreamView.icns"; \
	install -m 0644 LICENSE "$$app/Contents/Resources/LICENSE"; \
	ditto "$$products/MacDreamView_ColourEngine.bundle" "$$app/Contents/Resources/MacDreamView_ColourEngine.bundle"; \
	codesign --force --sign "$$CODESIGN_IDENTITY" "$$app"; \
	codesign --verify --strict "$$app"; \
	printf '%s\n' "$$app"

package: app
	@set -eu; \
	version="$${PACKAGE_VERSION:-$$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Packaging/Info.plist)}"; \
	if [[ ! "$$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$$ ]]; then \
		printf 'PACKAGE_VERSION must have three numeric components.\n' >&2; exit 1; \
	fi; \
	products="$$($(SWIFT) build -c release --show-bin-path $(SWIFTPM_FLAGS))"; \
	for binary in MacDreamView govee capture; do xcrun lipo "$$products/$$binary" -verify_arch arm64; done; \
	work="$$(mktemp -d "$${TMPDIR:-/tmp}/macdreamview-installer.XXXXXX")"; \
	trap 'rm -rf -- "$$work"' EXIT; \
	root="$$work/root"; \
	app="$$root/Applications/MacDreamView.app"; \
	libexec="$$root/usr/local/libexec/macdreamview"; \
	mkdir -p "$$root/Applications" "$$root/usr/local/bin" "$$libexec" .build/installers; \
	ditto "$$APP_BUNDLE" "$$app"; \
	plutil -replace CFBundleShortVersionString -string "$$version" "$$app/Contents/Info.plist"; \
	if [[ -n "$${GITHUB_RUN_NUMBER:-}" ]]; then \
		plutil -replace CFBundleVersion -string "$$GITHUB_RUN_NUMBER" "$$app/Contents/Info.plist"; \
	fi; \
	codesign --force --sign "$$CODESIGN_IDENTITY" "$$app"; \
	codesign --verify --strict "$$app"; \
	install -m 0755 "$$products/govee" "$$root/usr/local/bin/govee"; \
	install -m 0755 Packaging/capture "$$root/usr/local/bin/capture"; \
	install -m 0755 "$$products/capture" "$$libexec/capture"; \
	ditto "$$products/MacDreamView_ColourEngine.bundle" "$$libexec/MacDreamView_ColourEngine.bundle"; \
	pkgbuild --root "$$root" --install-location / --identifier org.macdreamview.installer \
		--version "$$version" --component-plist Packaging/InstallerComponents.plist "$$work/payload.pkg"; \
	productbuild --synthesize --product Packaging/InstallerRequirements.plist --package "$$work/payload.pkg" "$$work/Distribution"; \
	output="$(CURDIR)/.build/installers/MacDreamView-$$version-arm64.pkg"; \
	productbuild --distribution "$$work/Distribution" --package-path "$$work" "$$output"; \
	printf '%s\n' "$$output"

test:
	$(SWIFT) test $(SWIFTPM_FLAGS) $(TEST_FLAGS)

# Include coverage maps from the CLI and app binaries as well as the test bundles.
coverage:
	$(SWIFT) test --enable-code-coverage $(SWIFTPM_FLAGS) $(TEST_FLAGS)
	@set -eu; \
	coverage_json="$$($(SWIFT) test --show-codecov-path $(SWIFTPM_FLAGS))"; \
	coverage_dir="$$(dirname "$$coverage_json")"; \
	products="$$(dirname "$$coverage_dir")"; \
	objects=(); \
	for binary in "$$products"/*.xctest/Contents/MacOS/* "$$products"/{govee,capture,MacDreamView}; do \
		if [[ -f "$$binary" && -x "$$binary" ]]; then objects+=(-object "$$binary"); fi; \
	done; \
	xcrun llvm-cov export -summary-only -instr-profile "$$coverage_dir/default.profdata" "$${objects[@]}" \
		-sources "$(CURDIR)/Sources" > "$$coverage_dir/full-source-summary.json"; \
	xcrun llvm-cov report -instr-profile "$$coverage_dir/default.profdata" "$${objects[@]}" \
		-sources "$(CURDIR)/Sources"; \
	printf '\nCoverage JSON: %s\n' "$$coverage_dir/full-source-summary.json"

ci: coverage app

docs:
	@SWIFT="$(SWIFT)" /bin/bash Website/build-pages.sh $(SWIFTPM_FLAGS)

clean:
	rm -rf -- .build

help:
	@printf '%s\n' \
		'build     Build debug products (default)' \
		'release   Build release products' \
		'app       Package and verify the signed release app' \
		'package   Build the Apple Silicon macOS installer' \
		'test      Run the test suite' \
		'coverage  Run tests and report Swift line coverage' \
		'docs      Generate the DocC site in .build/pages' \
		'clean     Remove generated output under .build' \
		'ci        Run coverage, build release products and verify the app bundle'
