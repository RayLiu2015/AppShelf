#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build
swiftc Sources/Library.swift Sources/Discovery.swift Scripts/Verify.swift -o .build/verify
.build/verify
