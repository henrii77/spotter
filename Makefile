# Command Line Tools ship Swift Testing, and its macros, outside the default search paths.
FW := $(shell xcode-select -p)/Library/Developer/Frameworks
TESTFLAGS := -Xswiftc -F -Xswiftc $(FW) -Xlinker -F -Xlinker $(FW) -Xlinker -rpath -Xlinker $(FW) \
	-Xlinker -rpath -Xlinker $(FW)/../usr/lib \
	-Xswiftc -plugin-path -Xswiftc $(shell xcode-select -p)/usr/lib/swift/host/plugins/testing

.PHONY: build run test bench check app install watch uninstall release
build:
	swift build -c release
run:
	swift run -c release spotter
test:
	swift test $(TESTFLAGS)
bench:      # time searching, typing, moving the selection and opening, on your own apps
	swift run -c release spotter --bench
check:
	swift run spotter --check
app:        # build .build/Spotter.app
	scripts/bundle.sh
install:    # build, replace ~/Applications/Spotter.app and restart it
	scripts/install.sh
release:    # publish a GitHub release and update the Homebrew tap (sylvanfranklin/raymarch)
	scripts/release.sh
watch:      # reinstall on every source change
	scripts/watch.sh
uninstall:
	-pkill -f "$(HOME)/Applications/Spotter.app/Contents/MacOS/spotter"
	rm -rf "$(HOME)/Applications/Spotter.app"
