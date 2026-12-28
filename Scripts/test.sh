#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build
swiftc Sources/Library.swift Tests/Checks.swift -o .build/checks
.build/checks
