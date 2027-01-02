.PHONY: all build install test clean run

all: build

build:
	@chmod +x scripts/build.sh scripts/generate_icon.swift
	@./scripts/build.sh

install:
	@chmod +x scripts/build.sh scripts/generate_icon.swift
	@./scripts/build.sh --install

test:
	@cd agent && go test -v ./...

run: install
	@open /Applications/TabGlide.app

clean:
	@rm -rf build
