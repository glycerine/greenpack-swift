CACHE := $(shell pwd -P)/.build/modules

.PHONY: test generator
generator:
	mkdir -p .build
	swiftc -module-cache-path "$(CACHE)" Sources/GreenpackGen/*.swift -o .build/greenpack-gen

test: generator
	sh test/generate.sh swift
	mkdir -p .build/tests
	rm -f .build/tests/libGreenpack.a
	swiftc -O -module-cache-path "$(CACHE)" -module-name Greenpack -emit-library -static -emit-module -emit-module-path .build/tests/Greenpack.swiftmodule Sources/Greenpack/*.swift -o .build/tests/libGreenpack.a
	swiftc -O -module-cache-path "$(CACHE)" -I .build/tests -L .build/tests -lGreenpack test/*.swift -o .build/tests/run
	gzip -dc test/vectors.gz | .build/tests/run
	.build/tests/run 365 <test/maps.txt
