#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sh scripts/prepare-ovpnlane.sh
swift build
products=$(swift build --show-bin-path)
install -m 755 .build/ovpnlane/ovpnlane "$products/ovpnlane"
# The Command Line Tools on a standalone Mac include swiftc but omit XCTest.
# Link the same Core and Bridge objects and compile the worker sources into the test runner.
swiftc -g -parse-as-library -I "$products/Modules" -I "$products/Bridge.build" \
    "$products"/Core.build/*.swift.o "$products"/Bridge.build/*.c.o \
    Sources/Worker/Chrome.swift Sources/Worker/Relay.swift Sources/Worker/Storage.swift \
    Sources/Worker/Coordinator.swift Sources/Worker/OpenVPNGateway.swift Sources/Worker/SOCKSTunnel.swift \
    Sources/Worker/AutomationServer.swift \
    Tests/CoreTests/*.swift Tests/WorkerTests/*.swift Tests/Runner.swift \
    -o "$products/CenBrowserHubChecks"
"$products/CenBrowserHubChecks" "$@"
swiftc -D DASHBOARD_CHECKS -parse-as-library -I "$products/Modules" -I "$products/Bridge.build" \
    "$products"/Core.build/*.swift.o "$products"/Bridge.build/*.c.o \
    Sources/Desktop/App.swift Sources/Desktop/Updates.swift Tests/DashboardChecks.swift \
    -o "$products/DashboardChecks"
"$products/DashboardChecks"

/usr/bin/python3 Tests/check_probe.py
/usr/bin/python3 Tests/check_http_upload.py "$products/CenBrowserHubChecks"
