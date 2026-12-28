SHELL = /bin/bash
SWIFT_FLAGS ?=
APP = .build/Alcove.app
CONTENTS = $(APP)/Contents
.PHONY: app run test benchmark

app:
	swift build -c release -debug-info-format none $(SWIFT_FLAGS)
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources
	cp Assets/Info.plist $(CONTENTS)
	cp Assets/Mark.svg $(CONTENTS)/Resources/
	cp .build/release/{AlcoveApp,alcove} $(CONTENTS)/MacOS/
	sips -s format icns Assets/AppIcon.png --out $(CONTENTS)/Resources/Alcove.icns >/dev/null
	codesign --force --sign - $(CONTENTS)/MacOS/alcove
	codesign --force --sign - $(APP)
	codesign --verify --strict $(APP)

run: app
	open $(APP)

test:
	swift test $(SWIFT_FLAGS)

benchmark: app
	python3 Scripts/benchmark.py .build/release/alcove

.PHONY: mcp-config
mcp-config:
	@python3 -c 'import json, os; print(json.dumps({"mcpServers":{"alcove":{"command":os.path.abspath("$(CONTENTS)/MacOS/alcove"),"args":["mcp"]}}}, indent=2))'
