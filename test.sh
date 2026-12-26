#!/bin/bash
# 纯逻辑自测：不依赖 AppKit 界面，编译并运行 Tests/main.swift
set -euo pipefail
cd "$(dirname "$0")"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/usagewidgets-tests.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

swiftc -O -swift-version 5 \
    Tests/main.swift \
    Core/Logging.swift \
    Core/Models.swift \
    Core/WidgetLayout.swift \
    Core/Network.swift \
    Plugins/OpenCode/OpenCodeModels.swift \
    Plugins/OpenCode/OpenCodeForecast.swift \
    Plugins/OpenCode/OpenCodeNetworking.swift \
    Core/Formatting.swift \
    Plugins/JMS/JMSModels.swift \
    Plugins/JMS/JMSAccount.swift \
    Plugins/JMS/JMSNetworking.swift \
    Plugins/Peripheral/PeripheralModels.swift \
    Plugins/Peripheral/HIDBatteryReader.swift \
    -framework IOKit \
    -o "$TMP/usagewidgets-tests"

"$TMP/usagewidgets-tests"
