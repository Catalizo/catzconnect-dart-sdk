// swift-tools-version:5.7
// The Catz Connect Notification Service Extension: opens end-to-end
// encrypted (sealed) push before iOS shows it. Add this folder to the app's
// Xcode project as a local package and link the library to the Notification
// Service Extension target — or copy Sources/CatzNotificationService/*.swift
// into that target. See README.md.
import PackageDescription

let package = Package(
    name: "CatzNotificationService",
    platforms: [
        .iOS(.v13),
        // For `swift test` on a Mac.
        .macOS(.v10_15),
    ],
    products: [
        .library(name: "CatzNotificationService", targets: ["CatzNotificationService"]),
    ],
    targets: [
        .target(name: "CatzNotificationService", path: "Sources/CatzNotificationService"),
        .testTarget(
            name: "CatzNotificationServiceTests",
            dependencies: ["CatzNotificationService"],
            path: "Tests/CatzNotificationServiceTests"
        ),
    ]
)
