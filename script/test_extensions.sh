#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/Checks
xcrun swiftc -swift-version 6 -parse-as-library \
    Shared/GroupContainer.swift Shared/SharedDraft.swift Shared/WidgetSnapshot.swift \
    ShareExtension/ShareInput.swift script/ExtensionChecks.swift -o .build/Checks/ExtensionChecks
.build/Checks/ExtensionChecks
