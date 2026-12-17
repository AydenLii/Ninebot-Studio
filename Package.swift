// swift-tools-version: 5.9
import PackageDescription

// Foundation-only sources shared directly with the iOS target. No copied
// protocol implementation and no CoreBluetooth or network access in tests.
let package = Package(
    name: "NinebotStudio",
    products: [.library(name: "StudioProtocolCore", targets: ["StudioProtocolCore"])],
    targets: [
        .target(
            name: "StudioProtocolCore",
            path: "App",
            exclude: [
                "Dashboard.swift", "DirectWiFi.swift", "DISRestore.swift",
                "FirmwareCatalog.swift", "FirmwareHub.swift", "Inspection.swift",
                "LocalAccess.swift", "PairingKeyStore.swift", "StudioDiagnostics.swift",
                "TFTStockRestore.swift", "ThemePanel.swift", "ThemeProtocol.swift",
                "VehicleBleClient.swift", "VehicleHandshakeModel.swift", "VehicleMetrics.swift",
                "VehiclePanel.swift", "VehicleScanner.swift", "WifiOTA.swift", "WifiPanel.swift",
            ],
            sources: [
                "AES128.swift", "FirmwareLibrary.swift", "MD5.swift", "NinebotEncryption2.swift",
                "NinebotFrames.swift", "SHA1.swift", "VehicleModelCatalog.swift",
            ]
        ),
        .testTarget(name: "StudioProtocolCoreTests", dependencies: ["StudioProtocolCore"]),
    ]
)
