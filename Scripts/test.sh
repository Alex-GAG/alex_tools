#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p .build/test-tools/module-cache
swiftc -parse-as-library -module-cache-path .build/test-tools/module-cache \
    Sources/AlexTools/SSHTunnels/SSHTunnelConfiguration.swift Tests/SSHTunnelConfigurationTests.swift \
    -o .build/test-tools/SSHTunnelConfigurationTests
.build/test-tools/SSHTunnelConfigurationTests

thermal_dir=.build/test-tools/thermal
mkdir -p "$thermal_dir"
printf 'module ThermalSensors { header "%s/Sources/ThermalSensors/include/ThermalSensors.h" export * }\n' "$PWD" \
    > "$thermal_dir/module.modulemap"
for sensor in ThermalSensors GPUSampler; do
    xcrun clang -I Sources/ThermalSensors/include -c "Sources/ThermalSensors/$sensor.c" -o "$thermal_dir/$sensor.o"
done
swiftc -parse-as-library -module-cache-path .build/test-tools/module-cache -I "$thermal_dir" \
    -framework IOKit -framework CoreFoundation "$thermal_dir/ThermalSensors.o" "$thermal_dir/GPUSampler.o" \
    Sources/AlexTools/MenuBar/SystemMetrics.swift Sources/AlexTools/MenuBar/MenuMetricPreferences.swift \
    Sources/AlexTools/MenuBar/MetricConditions.swift Sources/AlexTools/MenuBar/MetricBadge.swift \
    Sources/AlexTools/MenuBar/MetricProcessNames.swift \
    Tests/MetricConditionsTests.swift -o .build/test-tools/MetricConditionsTests
.build/test-tools/MetricConditionsTests

swiftc -parse-as-library -module-cache-path .build/test-tools/module-cache \
    Sources/RelayCore/*.swift Tests/RelayCoreTests/RelayTests.swift -o .build/test-tools/RelayTests
.build/test-tools/RelayTests
swiftc -parse-as-library -module-cache-path .build/test-tools/module-cache \
    Sources/AlexTools/LocalNetworkAccess.swift Tests/LocalNetworkTests.swift \
    -o .build/test-tools/LocalNetworkTests
.build/test-tools/LocalNetworkTests
swiftc -parse-as-library -module-cache-path .build/test-tools/module-cache \
    Sources/AlexTools/Screenshots/ScreenRecordingPermission.swift \
    Sources/AlexTools/Screenshots/ScreenshotAnnotations.swift Sources/AlexTools/Screenshots/ScreenshotEditorModel.swift \
    Sources/AlexTools/Screenshots/ScreenshotFiles.swift Sources/AlexTools/Screenshots/ScreenshotEditorView.swift \
    Sources/AlexTools/Screenshots/ScreenshotPalette.swift Sources/AlexTools/Screenshots/ScreenshotHotKeys.swift \
    Sources/AlexTools/Appearance.swift Tests/ScreenshotTests.swift \
    -o .build/test-tools/ScreenshotTests
.build/test-tools/ScreenshotTests

swiftc -parse-as-library -module-cache-path .build/test-tools/module-cache \
    Sources/AlexTools/Mouse/KeyboardShortcut.swift Sources/AlexTools/Mouse/MouseEventTap.swift \
    Tests/MouseTests.swift -o .build/test-tools/MouseTests
.build/test-tools/MouseTests

swiftc -emit-library -static -emit-module -module-name RelayCore -module-cache-path .build/test-tools/module-cache \
    Sources/RelayCore/ProxyAddress.swift -o .build/test-tools/libRelayCore.a
swiftc -parse-as-library -module-cache-path .build/test-tools/module-cache -I .build/test-tools -L .build/test-tools -lRelayCore \
    Sources/AlexTools/Storage.swift Sources/AlexTools/ProxyVault.swift Sources/AlexTools/LegacyProxyCredentials.swift \
    Tests/ProxyVaultTests.swift -o .build/test-tools/ProxyVaultTests
exec .build/test-tools/ProxyVaultTests
