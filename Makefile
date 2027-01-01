.PHONY: all build test clean run

all: build

build:
	@chmod +x scripts/build.sh
	@./scripts/build.sh

test:
	@cd agent && go test -v ./...

run: build
	@open build/TabGlide.app

clean:
	@rm -rf build
