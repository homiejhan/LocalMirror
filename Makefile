# Builds the Mac app and runs the tests with only Apple's Command Line Tools.
# AirPlay also needs two Homebrew libraries: brew install libplist openssl@3
# The iPhone app needs Xcode: open LocalMirror.xcodeproj.

BUILD := build
APP := $(BUILD)/LocalMirror.app
OVERLAY := $(BUILD)/overlay.yaml
# Homebrew builds its libraries for the macOS they are installed on.
TARGET := arm64-apple-macosx26.0

BREW ?= /opt/homebrew/opt
AIRPLAY_SOURCES := $(wildcard Vendor/uxplay/*.c Vendor/uxplay/*/*.c)
AIRPLAY_OBJECTS := $(AIRPLAY_SOURCES:Vendor/%.c=$(BUILD)/%.o)
AIRPLAY := $(BUILD)/libairplay.a $(BREW)/libplist/lib/libplist-2.0.a $(BREW)/openssl@3/lib/libcrypto.a
# The settings UxPlay's own build uses on a Mac, with direct Wi-Fi on. Its warnings aren't ours to fix.
AIRPLAY_CC := clang -O2 -w -target $(TARGET) \
	-DNOHOLD -DPLIST_210 -DPLIST_230 -DEXTERNAL_DNS_SD -DUXPLAY_HAVE_APPLE_P2P \
	-IVendor/uxplay -IVendor/uxplay/playfair -IVendor/uxplay/fairplay_v2 -IVendor/uxplay/llhttp \
	-I$(BREW)/libplist/include -I$(BREW)/openssl@3/include
SWIFTC := swiftc -swift-version 5 -strict-concurrency=complete -warnings-as-errors \
	-target $(TARGET) -I Vendor -Xcc -DUXPLAY_HAVE_APPLE_P2P \
	-vfsoverlay $(OVERLAY) -Xcc -ivfsoverlay -Xcc $(OVERLAY)
SHARED := $(wildcard Shared/*.swift)
MAC := $(wildcard MacApp/*.swift)
PHONE := $(wildcard iPhoneApp/*.swift)
TEST_GROUPS := pairing messages connection wrong-key vanishing
MAC_TESTABLE := $(filter-out MacApp/LocalMirrorMacApp.swift,$(MAC))

.PHONY: all app run test check-iphone lint clean test-mirror $(TEST_GROUPS:%=test-%)

all: app

app: $(APP)/Contents/MacOS/LocalMirror

run: app
	open $(APP)

$(OVERLAY): toolchain/make-overlay.sh
	@mkdir -p $(BUILD)
	@toolchain/make-overlay.sh $(abspath $(BUILD))

$(AIRPLAY_OBJECTS): $(BUILD)/%.o: Vendor/%.c $(wildcard Vendor/uxplay/*.h Vendor/uxplay/*/*.h)
	@mkdir -p $(@D)
	@$(AIRPLAY_CC) -c $< -o $@

$(BUILD)/libairplay.a: $(AIRPLAY_OBJECTS)
	@rm -f $@
	@ar -rcs $@ $^

$(APP)/Contents/MacOS/LocalMirror: $(SHARED) $(MAC) Config/Mac-Info.plist $(AIRPLAY) $(OVERLAY)
	@mkdir -p $(@D)
	$(SWIFTC) -O -parse-as-library $(SHARED) $(MAC) $(AIRPLAY) -o $@
	@cp Config/Mac-Info.plist $(APP)/Contents/Info.plist
	@codesign --force --sign - $(APP)
	@# macOS keeps using an app's old Info.plist until the date of its folder changes.
	@touch $(APP)

$(BUILD)/fake-phone: $(SHARED) Tests/FakePhone/main.swift $(OVERLAY)
	$(SWIFTC) $(SHARED) Tests/FakePhone/main.swift -o $@

$(BUILD)/link-tests: $(SHARED) Tests/LinkTests/main.swift $(OVERLAY)
	$(SWIFTC) $(SHARED) Tests/LinkTests/main.swift -o $@

# Each group is its own process with its own pairing. `make -j test` runs them side by side.
test: test-mirror $(TEST_GROUPS:%=test-%)

$(TEST_GROUPS:%=test-%): test-%: $(BUILD)/link-tests $(BUILD)/fake-phone
	@$(BUILD)/link-tests $* > $(BUILD)/$*.log 2>&1; result=$$?; \
		echo "== $*"; cat $(BUILD)/$*.log; exit $$result

$(BUILD)/mirror-tests: $(SHARED) $(MAC_TESTABLE) Tests/MirrorTests/main.swift $(AIRPLAY) $(OVERLAY)
	$(SWIFTC) $(SHARED) $(MAC_TESTABLE) Tests/MirrorTests/main.swift $(AIRPLAY) -o $@

test-mirror: $(BUILD)/mirror-tests
	@$(BUILD)/mirror-tests > $(BUILD)/mirror.log 2>&1; result=$$?; \
		echo "== mirror"; cat $(BUILD)/mirror.log; exit $$result

# Type-checks the iPhone app's code against the Mac SDK. Only Xcode can build the real thing.
check-iphone: $(OVERLAY)
	$(SWIFTC) -typecheck -parse-as-library $(SHARED) $(PHONE)

lint:
	swift format lint --strict --recursive Shared MacApp iPhoneApp Tests

clean:
	rm -rf $(BUILD)
