SHELL = /bin/bash
empty :=
space := $(empty) $(empty)
SWIFT_FLAGS ?=
VERSION ?=
# A certificate gives every build one identity, so macOS keeps alcove's permissions. "-" signs without one.
SIGN ?= -
# "--options runtime" stops other programs from loading their code into alcove and using its permissions.
BUILD = swift build -c release -debug-info-format none $(SWIFT_FLAGS)
APP = .build/alcove.app
CONTENTS = $(APP)/Contents
.PHONY: app sign zip run install dist test benchmark mcp-config

app:
	$(BUILD)
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources
	cp Assets/Info.plist $(CONTENTS)
	$(if $(VERSION),plutil -replace CFBundleShortVersionString -string "$(VERSION)" $(CONTENTS)/Info.plist)
	$(if $(VERSION),plutil -replace CFBundleVersion -string "$(firstword $(subst -, ,$(VERSION)))" $(CONTENTS)/Info.plist)
	cp Assets/Mark.svg $(CONTENTS)/Resources/
	bin="$$($(BUILD) --show-bin-path)" && cp "$$bin"/{AlcoveApp,alcove} $(CONTENTS)/MacOS/
	sips -s format icns Assets/AppIcon.png --out $(CONTENTS)/Resources/alcove.icns >/dev/null
	$(MAKE) sign

sign:
	codesign --force --options runtime --sign "$(SIGN)" $(CONTENTS)/MacOS/alcove
	codesign --force --options runtime --sign "$(SIGN)" $(APP)
	codesign --verify --deep --strict $(APP)

run: app
	open $(APP)

# Universal build, zipped with a checksum for install.sh.
dist:
	$(MAKE) app SWIFT_FLAGS="--arch arm64 --arch x86_64"
	$(MAKE) zip

zip:
	cd .build && ditto -ck --keepParent alcove.app alcove.zip && shasum -a 256 alcove.zip > alcove.zip.sha256

# Build from source and install it the way a release installs.
install: dist
	ALCOVE_RELEASE_URL="file://$(subst $(space),%20,$(CURDIR))/.build" ./install.sh

test:
	swift test --parallel $(SWIFT_FLAGS)

benchmark: app
	python3 Scripts/benchmark.py $(CONTENTS)/MacOS/alcove

mcp-config:
	@helper="$$HOME/Applications/alcove.app/Contents/MacOS/alcove"; \
	if [ ! -x "$$helper" ]; then helper="$(CURDIR)/$(CONTENTS)/MacOS/alcove"; fi; \
	if [ ! -x "$$helper" ]; then echo "Build or install alcove first." >&2; exit 1; fi; \
	"$$helper" config
