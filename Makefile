.PHONY: test build run bench dmg release clean

test:
	swift test

build:
	./scripts/build.sh

dmg:
	./scripts/release.sh

release: dmg

run: build
	open build/Release/AgyUsageWidget.app

bench: build
	./scripts/measure_resources.sh

clean:
	rm -rf .build build dist AgyUsageWidget.xcodeproj
