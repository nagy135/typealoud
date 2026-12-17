APP := .build/TypeAloud.app
INSTALL_DIR ?= $(HOME)/Applications
SIGN_IDENTITY ?= -
SWIFTC := xcrun swiftc -swift-version 6 -target $(shell uname -m)-apple-macos26.0
SOURCES := $(wildcard Sources/*.swift)

.PHONY: build test install
build: $(APP)/Contents/MacOS/TypeAloud

.build/AppIcon.icns: Resources/Icon.swift
	mkdir -p .build/AppIcon.iconset
	xcrun swift $<
	iconutil -c icns .build/AppIcon.iconset -o $@

$(APP)/Contents/MacOS/TypeAloud: $(SOURCES) Resources/Info.plist .build/AppIcon.icns Makefile
	mkdir -p $(APP)/Contents/{MacOS,Resources}
	cp Resources/Info.plist $(APP)/Contents/
	cp .build/AppIcon.icns $(APP)/Contents/Resources/
	$(SWIFTC) -O -whole-module-optimization $(SOURCES) -o $@
	codesign --force --sign "$(SIGN_IDENTITY)" $(APP)
	codesign --verify --strict $(APP)

install: build
	mkdir -p "$(INSTALL_DIR)"
	ditto $(APP) "$(INSTALL_DIR)/TypeAloud.app"
	codesign --verify --strict "$(INSTALL_DIR)/TypeAloud.app"
	/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$(INSTALL_DIR)/TypeAloud.app"

test:
	mkdir -p .build
	$(SWIFTC) $(filter-out Sources/TypeAloud.swift,$(SOURCES)) Tests/Checks.swift -o .build/checks
	say -v Samantha -o .build/voice.aiff "Please move the meeting to Friday at three. Send the updated agenda to the entire team."
	.build/checks .build/voice.aiff
