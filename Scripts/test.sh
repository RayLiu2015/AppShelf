#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build
swiftc Sources/Library.swift Sources/Discovery.swift Sources/TaskStore.swift Tests/Checks.swift -o .build/checks
.build/checks

python="$(./Scripts/task-runner --python-path)"
"$python" -B Tests/test_tasks.py
"$python" -B Tests/test_discovery.py
"$python" -B Tests/test_site_sync.py
swiftc Sources/Library.swift Sources/Discovery.swift Tests/DiscoveryChecks.swift -o .build/discovery-checks
.build/discovery-checks

swiftc Sources/Library.swift Sources/Discovery.swift Sources/WebsiteIcon.swift Tests/WebsiteIconChecks.swift -o .build/website-icon-checks
.build/website-icon-checks
