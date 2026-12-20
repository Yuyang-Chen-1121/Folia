// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FoliaKit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "FoliaCore", targets: ["FoliaCore"]),
        .library(name: "FoliaStorage", targets: ["FoliaStorage"]),
        .library(name: "FoliaMetadata", targets: ["FoliaMetadata"]),
        .library(name: "FoliaReader", targets: ["FoliaReader"]),
        .library(name: "FoliaLibrary", targets: ["FoliaLibrary"]),
        .library(name: "FoliaSync", targets: ["FoliaSync"]),
        .library(
            name: "FoliaKit",
            targets: [
                "FoliaCore",
                "FoliaStorage",
                "FoliaMetadata",
                "FoliaReader",
                "FoliaLibrary",
                "FoliaSync",
            ]
        ),
    ],
    targets: [
        .target(
            name: "FoliaCore",
            dependencies: []
        ),
        .target(
            name: "FoliaStorage",
            dependencies: ["FoliaCore"],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "FoliaMetadata",
            dependencies: ["FoliaCore"]
        ),
        .target(
            name: "FoliaReader",
            dependencies: ["FoliaCore", "FoliaStorage"]
        ),
        .target(
            name: "FoliaLibrary",
            dependencies: ["FoliaCore", "FoliaStorage", "FoliaMetadata", "FoliaReader"]
        ),
        .target(
            name: "FoliaSync",
            dependencies: ["FoliaCore", "FoliaStorage"]
        ),
        .testTarget(
            name: "FoliaCoreTests",
            dependencies: ["FoliaCore"]
        ),
        .testTarget(
            name: "FoliaStorageTests",
            dependencies: ["FoliaCore", "FoliaStorage"]
        ),
        .testTarget(
            name: "FoliaMetadataTests",
            dependencies: ["FoliaCore", "FoliaMetadata"]
        ),
        .testTarget(
            name: "FoliaReaderTests",
            dependencies: ["FoliaCore", "FoliaStorage", "FoliaReader"]
        ),
        .testTarget(
            name: "FoliaLibraryTests",
            dependencies: ["FoliaCore", "FoliaStorage", "FoliaMetadata", "FoliaReader", "FoliaLibrary"]
        ),
        .testTarget(
            name: "FoliaSyncTests",
            dependencies: ["FoliaCore", "FoliaStorage", "FoliaSync"]
        ),
    ]
)
