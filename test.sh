#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p build/cache
export CLANG_MODULE_CACHE_PATH="$PWD/build/cache"
xcrun swiftc -swift-version 5 App/{Inspection,FirmwareLibrary,VehicleModelCatalog,NinebotFrames,WifiOTA,DirectWiFi,ThemeProtocol,AES128,MD5,SHA1,NinebotEncryption2,VehicleMetrics,StudioDiagnostics,FirmwareCatalog,DISRestore,TFTStockRestore}.swift Checks/*.swift -o build/test
if [ -f Resources/mios-tft.bin ]; then build/test Resources/mios-tft.bin; else build/test; fi
