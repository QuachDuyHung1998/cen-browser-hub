#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build
products=$(swift build --show-bin-path)
# The Command Line Tools on a standalone Mac include swiftc but omit XCTest.
# Link the same Core and Bridge objects and compile the worker sources into the test runner.
swiftc -g -parse-as-library -I "$products/Modules" -I "$products/Bridge.build" \
    "$products"/Core.build/*.swift.o "$products"/Bridge.build/*.c.o \
    Sources/Worker/Chrome.swift Sources/Worker/Relay.swift Sources/Worker/Storage.swift \
    Sources/Worker/Coordinator.swift Tests/CoreTests/*.swift Tests/WorkerTests/*.swift Tests/Runner.swift \
    -o "$products/CenProxyChecks"
"$products/CenProxyChecks"

/usr/bin/python3 Tests/check_probe.py
