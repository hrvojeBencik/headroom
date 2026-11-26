.PHONY: project test build

project:
	xcodegen generate

test:
	cd Packages/HeadroomKit && swift test

build: project
	xcodebuild -project Headroom.xcodeproj -scheme Headroom -configuration Debug build
