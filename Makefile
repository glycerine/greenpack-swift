.PHONY: test
test:
	env node test/generate.mjs swift
	mkdir -p .build/tests
	rm -f .build/tests/libGreenpack.a
	swiftc -O -module-cache-path .build/cache -module-name Greenpack -emit-library -static -emit-module -emit-module-path .build/tests/Greenpack.swiftmodule Sources/Greenpack/*.swift -o .build/tests/libGreenpack.a
	swiftc -O -module-cache-path .build/cache -I .build/tests -L .build/tests -lGreenpack test/*.swift -o .build/tests/run
	gzip -dc test/vectors.gz | .build/tests/run
