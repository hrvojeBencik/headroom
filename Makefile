.PHONY: project test build dmg

VERSION = $(shell sed -n 's/.*MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)

project:
	xcodegen generate

test:
	cd Packages/HeadroomKit && swift test

build: project
	xcodebuild -project Headroom.xcodeproj -scheme Headroom -configuration Debug build

# Local, unsigned Release DMG for a quick check. CI does the signed one.
dmg: project
	xcodebuild -project Headroom.xcodeproj -scheme Headroom -configuration Release \
		-derivedDataPath build/DerivedData CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual build
	scripts/make-dmg.sh build/DerivedData/Build/Products/Release/Headroom.app $(VERSION)
