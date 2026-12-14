BUNDLE_NAME = HerculesDJControlMP3.plugin
EXEC_NAME   = HerculesDJControlMP3
VERSION    ?= 1.1.0
DIST_NAME   = hercules-dj-control-mp3-mk1-macos-v$(VERSION)

BUILD_DIR   = build
BUNDLE_DIR  = $(BUILD_DIR)/$(BUNDLE_NAME)
DIST_DIR    = $(BUILD_DIR)/dist/$(DIST_NAME)
DIST_ZIP    = $(BUILD_DIR)/dist/$(DIST_NAME).zip

INSTALL_DIR = $(HOME)/Library/Audio/MIDI Drivers
APP_NAME    = Hercules DJ Control Panel.app
APP_EXEC    = HerculesDJControlPanel
APP_DIR     = $(BUILD_DIR)/HerculesDJControlPanel.app
APP_INSTALL = $(HOME)/Applications
VDJ_DIR     = $(HOME)/Library/Application Support/VirtualDJ
DJAY_DIR    = $(HOME)/Music/djay/MIDI Mappings

CXX         = clang++
CXXFLAGS    = -std=c++17 -O2 -Wall -Wextra -fblocks -fvisibility=hidden -mmacosx-version-min=12.0
TOOL_FLAGS  = -std=c++17 -O2 -Wall -Wextra -mmacosx-version-min=12.0
LDFLAGS     = -bundle -framework CoreFoundation -framework CoreMIDI -framework IOKit
TOOL_LIBS   = -framework CoreFoundation -framework CoreMIDI
APP_FLAGS   = -std=c++17 -O2 -Wall -Wextra -fobjc-arc -mmacosx-version-min=12.0
APP_LIBS    = -framework Cocoa -framework ApplicationServices -framework CoreMIDI -framework ServiceManagement -framework QuartzCore -framework IOKit

TARGET      = $(BUNDLE_DIR)/Contents/MacOS/$(EXEC_NAME)
TOOLS       = $(BUILD_DIR)/inspect_midi $(BUILD_DIR)/test_leds $(BUILD_DIR)/monitor_midi

.PHONY: all panel tools dist install install-vdj uninstall restart-midi check clean

all: $(TARGET)

tools: $(TOOLS)

panel: $(APP_DIR)/Contents/MacOS/$(APP_EXEC)

$(APP_DIR)/Contents/MacOS/$(APP_EXEC): panel/ControlPanel.mm panel/Info.plist
	@mkdir -p "$(APP_DIR)/Contents/MacOS"
	$(CXX) $(APP_FLAGS) -arch arm64  $(APP_LIBS) panel/ControlPanel.mm -o "$(BUILD_DIR)/$(APP_EXEC).arm64"
	$(CXX) $(APP_FLAGS) -arch x86_64 $(APP_LIBS) panel/ControlPanel.mm -o "$(BUILD_DIR)/$(APP_EXEC).x86_64"
	lipo -create "$(BUILD_DIR)/$(APP_EXEC).arm64" "$(BUILD_DIR)/$(APP_EXEC).x86_64" -output "$@"
	rm -f "$(BUILD_DIR)/$(APP_EXEC).arm64" "$(BUILD_DIR)/$(APP_EXEC).x86_64"
	cp panel/Info.plist "$(APP_DIR)/Contents/Info.plist"
	printf 'APPL????' > "$(APP_DIR)/Contents/PkgInfo"
	codesign --force --sign - --timestamp=none "$(APP_DIR)"
	@echo "Built: $(APP_DIR)"

$(TARGET): src/HerculesMP3Driver.mm Info.plist
	@mkdir -p "$(BUNDLE_DIR)/Contents/MacOS"
	$(CXX) $(CXXFLAGS) -arch arm64  $(LDFLAGS) src/HerculesMP3Driver.mm -o "$(BUILD_DIR)/$(EXEC_NAME).arm64"
	$(CXX) $(CXXFLAGS) -arch x86_64 $(LDFLAGS) src/HerculesMP3Driver.mm -o "$(BUILD_DIR)/$(EXEC_NAME).x86_64"
	lipo -create "$(BUILD_DIR)/$(EXEC_NAME).arm64" "$(BUILD_DIR)/$(EXEC_NAME).x86_64" -output "$(TARGET)"
	rm -f "$(BUILD_DIR)/$(EXEC_NAME).arm64" "$(BUILD_DIR)/$(EXEC_NAME).x86_64"
	cp Info.plist "$(BUNDLE_DIR)/Contents/Info.plist"
	printf 'BNDL????' > "$(BUNDLE_DIR)/Contents/PkgInfo"
	codesign --force --sign - --timestamp=none "$(BUNDLE_DIR)"
	@echo "Built: $(BUNDLE_DIR)"

$(BUILD_DIR)/inspect_midi: tools/inspect_midi.cpp
	@mkdir -p "$(BUILD_DIR)"
	$(CXX) $(TOOL_FLAGS) -arch arm64  $(TOOL_LIBS) tools/inspect_midi.cpp -o "$(BUILD_DIR)/inspect_midi.arm64"
	$(CXX) $(TOOL_FLAGS) -arch x86_64 $(TOOL_LIBS) tools/inspect_midi.cpp -o "$(BUILD_DIR)/inspect_midi.x86_64"
	lipo -create "$(BUILD_DIR)/inspect_midi.arm64" "$(BUILD_DIR)/inspect_midi.x86_64" -output "$@"
	rm -f "$(BUILD_DIR)/inspect_midi.arm64" "$(BUILD_DIR)/inspect_midi.x86_64"
	codesign --force --sign - --timestamp=none "$@"
	@echo "Built: $@"

$(BUILD_DIR)/monitor_midi: tools/monitor_midi.cpp
	@mkdir -p "$(BUILD_DIR)"
	$(CXX) $(TOOL_FLAGS) -fblocks -arch arm64  $(TOOL_LIBS) tools/monitor_midi.cpp -o "$(BUILD_DIR)/monitor_midi.arm64"
	$(CXX) $(TOOL_FLAGS) -fblocks -arch x86_64 $(TOOL_LIBS) tools/monitor_midi.cpp -o "$(BUILD_DIR)/monitor_midi.x86_64"
	lipo -create "$(BUILD_DIR)/monitor_midi.arm64" "$(BUILD_DIR)/monitor_midi.x86_64" -output "$@"
	rm -f "$(BUILD_DIR)/monitor_midi.arm64" "$(BUILD_DIR)/monitor_midi.x86_64"
	codesign --force --sign - --timestamp=none "$@"
	@echo "Built: $@"

$(BUILD_DIR)/test_leds: tools/test_leds.cpp
	@mkdir -p "$(BUILD_DIR)"
	$(CXX) $(TOOL_FLAGS) -arch arm64  $(TOOL_LIBS) tools/test_leds.cpp -o "$(BUILD_DIR)/test_leds.arm64"
	$(CXX) $(TOOL_FLAGS) -arch x86_64 $(TOOL_LIBS) tools/test_leds.cpp -o "$(BUILD_DIR)/test_leds.x86_64"
	lipo -create "$(BUILD_DIR)/test_leds.arm64" "$(BUILD_DIR)/test_leds.x86_64" -output "$@"
	rm -f "$(BUILD_DIR)/test_leds.arm64" "$(BUILD_DIR)/test_leds.x86_64"
	codesign --force --sign - --timestamp=none "$@"
	@echo "Built: $@"

check: $(TARGET) $(TOOLS) panel
	lipo -info "$(TARGET)"
	codesign --verify --deep --strict --verbose=2 "$(BUNDLE_DIR)"
	codesign --verify --deep --strict --verbose=2 "$(APP_DIR)"
	xmllint --noout "panel/Info.plist"
	xmllint --noout "djay/Hercules DJ Control MP3.djayMidiMapping"
	xmllint --noout "Info.plist"
	xmllint --noout "virtualdj/force-Hercules DJ Control MP3.xml"
	xmllint --noout "virtualdj/Hercules DJ Control MP3 - Default.xml"

dist: check
	rm -rf "$(DIST_DIR)" "$(DIST_ZIP)"
	mkdir -p "$(DIST_DIR)/tools" "$(DIST_DIR)/virtualdj" "$(DIST_DIR)/docs" "$(DIST_DIR)/djay"
	cp -R "$(BUNDLE_DIR)" "$(DIST_DIR)/$(BUNDLE_NAME)"
	cp -R "$(APP_DIR)" "$(DIST_DIR)/$(APP_NAME)"
	cp "$(BUILD_DIR)/inspect_midi" "$(BUILD_DIR)/test_leds" "$(BUILD_DIR)/monitor_midi" "$(DIST_DIR)/tools/"
	cp "djay/Hercules DJ Control MP3.djayMidiMapping" "$(DIST_DIR)/djay/"
	cp "virtualdj/force-Hercules DJ Control MP3.xml" "$(DIST_DIR)/virtualdj/"
	cp "virtualdj/Hercules DJ Control MP3 - Default.xml" "$(DIST_DIR)/virtualdj/"
	cp "docs/PROTOCOL.md" "$(DIST_DIR)/docs/"
	cp install.sh uninstall.sh cleanup-legacy-driver.sh README.md LICENSE CHANGELOG.md "$(DIST_DIR)/"
	chmod +x "$(DIST_DIR)/install.sh" "$(DIST_DIR)/uninstall.sh" "$(DIST_DIR)/cleanup-legacy-driver.sh"
	cd "$(BUILD_DIR)/dist" && ditto -c -k --sequesterRsrc --keepParent "$(DIST_NAME)" "$(DIST_NAME).zip"
	@echo "Packaged: $(DIST_ZIP)"

install: $(TARGET) panel
	@mkdir -p "$(INSTALL_DIR)"
	rm -rf "$(INSTALL_DIR)/$(BUNDLE_NAME)"
	cp -R "$(BUNDLE_DIR)" "$(INSTALL_DIR)/$(BUNDLE_NAME)"
	@if [ -d "$(VDJ_DIR)" ]; then \
		mkdir -p "$(VDJ_DIR)/Devices" "$(VDJ_DIR)/Mappers"; \
		cp "virtualdj/force-Hercules DJ Control MP3.xml" "$(VDJ_DIR)/Devices/"; \
		cp "virtualdj/Hercules DJ Control MP3 - Default.xml" "$(VDJ_DIR)/Mappers/"; \
		echo "Installed VirtualDJ Device + Mapper XMLs into $(VDJ_DIR)"; \
	fi
	@if [ -d "$(HOME)/Music/djay" ] || [ -d "/Applications/djay Pro.app" ]; then \
		mkdir -p "$(DJAY_DIR)"; \
		cp "djay/Hercules DJ Control MP3.djayMidiMapping" "$(DJAY_DIR)/"; \
		rm -f "$(DJAY_DIR)/Hercules DJ Control MP3 (Cue-Loop Layers).djayMidiMapping"; \
		echo "Installed djay Pro MIDI mapping into $(DJAY_DIR)"; \
	fi
	@mkdir -p "$(APP_INSTALL)"
	rm -rf "$(APP_INSTALL)/$(APP_NAME)"
	cp -R "$(APP_DIR)" "$(APP_INSTALL)/$(APP_NAME)"
	@echo "Installed CoreMIDI driver to $(INSTALL_DIR)/$(BUNDLE_NAME)"
	@echo "Installed Control Panel to $(APP_INSTALL)/$(APP_NAME)"

install-vdj:
	mkdir -p "$(VDJ_DIR)/Devices" "$(VDJ_DIR)/Mappers"
	cp "virtualdj/force-Hercules DJ Control MP3.xml" "$(VDJ_DIR)/Devices/"
	cp "virtualdj/Hercules DJ Control MP3 - Default.xml" "$(VDJ_DIR)/Mappers/"
	@echo "Installed VirtualDJ Device + Mapper XMLs into $(VDJ_DIR)"

uninstall:
	-osascript -e 'tell application id "io.github.m0nst3rkill.hercules-djcontrol-mp3.panel" to quit' 2>/dev/null
	rm -rf "$(INSTALL_DIR)/$(BUNDLE_NAME)"
	rm -rf "$(APP_INSTALL)/$(APP_NAME)"
	rm -f "$(VDJ_DIR)/Devices/force-Hercules DJ Control MP3.xml"
	rm -f "$(VDJ_DIR)/Mappers/Hercules DJ Control MP3 - Default.xml"
	rm -f "$(DJAY_DIR)/Hercules DJ Control MP3.djayMidiMapping"
	rm -f "$(DJAY_DIR)/Hercules DJ Control MP3 (Cue-Loop Layers).djayMidiMapping"
	@echo "Uninstalled Hercules DJ Control MP3 driver and DJ mappings."

restart-midi:
	killall MIDIServer 2>/dev/null || true

clean:
	rm -rf "$(BUILD_DIR)"
