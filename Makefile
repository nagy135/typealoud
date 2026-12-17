APP := .build/TypeAloud.app
INSTALL_DIR ?= $(HOME)/Applications
export SIGN_IDENTITY
SWIFT := xcrun swift
SOURCES := $(wildcard Sources/*.swift)
LICENSES := $(APP)/Contents/Resources/Licenses

.PHONY: build test install
build: $(APP)/Contents/MacOS/TypeAloud
	/bin/sh Scripts/sign.sh "$(APP)"

.build/AppIcon.icns: Resources/Icon.swift
	mkdir -p .build/AppIcon.iconset
	xcrun swift $<
	iconutil -c icns .build/AppIcon.iconset -o $@

$(APP)/Contents/MacOS/TypeAloud: $(SOURCES) Package.swift Package.resolved Resources/NOTICE Resources/Info.plist .build/AppIcon.icns Makefile
	mkdir -p $(APP)/Contents/{MacOS,Resources}
	cp Resources/Info.plist $(APP)/Contents/
	cp .build/AppIcon.icns $(APP)/Contents/Resources/
	$(SWIFT) build -c release --product TypeAloud
	cp .build/release/TypeAloud $@
	set -e; for bundle in .build/release/*.bundle; do \
		if [ -d "$$bundle" ]; then ditto "$$bundle" "$(APP)/Contents/Resources/$$(basename "$$bundle")"; fi; \
	done
	mkdir -p $(LICENSES)
	cp Resources/NOTICE $(LICENSES)/
	set -e; for package in AnySpeechRecognizer swift-huggingface EventSource swift-crypto swift-asn1; do \
		for file in .build/checkouts/$$package/LICENSE* .build/checkouts/$$package/NOTICE*; do \
			if [ -f "$$file" ]; then cp -f "$$file" "$(LICENSES)/$$package-$$(basename "$$file")"; fi; \
		done; \
	done

install: build
	/bin/sh Scripts/check-update.sh "$(INSTALL_DIR)/TypeAloud.app" "$(APP)"
	mkdir -p "$(INSTALL_DIR)"
	ditto $(APP) "$(INSTALL_DIR)/TypeAloud.app"
	codesign --verify --strict "$(INSTALL_DIR)/TypeAloud.app"
	/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$(INSTALL_DIR)/TypeAloud.app"

test:
	$(SWIFT) test
