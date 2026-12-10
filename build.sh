#!/bin/sh
# Builds ./joule. Needs the Xcode command line tools (xcode-select --install).
set -e
swiftc -O -swift-version 5 -parse-as-library joule.swift -o joule
echo "built ./joule"
