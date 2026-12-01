# Standardized local dev entrypoint for dbuskariol macOS apps.

APP_NAME  ?= Relief
SCHEME    ?= $(APP_NAME)
XCODEPROJ ?= $(APP_NAME).xcodeproj
DERIVED   := $(HOME)/Library/Developer/Xcode/DerivedData/$(APP_NAME)
ARCH      := $(shell uname -m)

.PHONY: generate build test run verify clean install-dev

generate:
	@if [ -f project.yml ]; then xcodegen generate --spec project.yml; fi

build: generate
	xcodebuild \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration Debug \
	  -destination "platform=macOS,arch=$(ARCH)" \
	  -derivedDataPath "$(DERIVED)/Debug" \
	  build

test: generate
	xcodebuild \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration Debug \
	  -destination "platform=macOS,arch=$(ARCH)" \
	  -derivedDataPath "$(DERIVED)/Test" \
	  CODE_SIGNING_ALLOWED=NO \
	  test

run: build
	open "$(DERIVED)/Debug/Build/Products/Debug/$(APP_NAME).app"

verify: test
	git diff --check
	xcodebuild \
	  -project "$(XCODEPROJ)" \
	  -scheme "$(SCHEME)" \
	  -configuration Release \
	  -derivedDataPath "$(DERIVED)/ReleaseVerify" \
	  ARCHS="arm64 x86_64" \
	  ONLY_ACTIVE_ARCH=NO \
	  CODE_SIGNING_ALLOWED=NO \
	  CODE_SIGNING_REQUIRED=NO \
	  CODE_SIGN_IDENTITY="" \
	  build

# App-specific: build and atomically install a stably signed Debug app into
# /Applications/Relief.app so macOS Full Disk Access grants persist across rebuilds.
install-dev:
	Scripts/install-development.sh

clean:
	rm -rf "$(DERIVED)" dist
