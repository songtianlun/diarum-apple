// swift-tools-version: 5.10
import PackageDescription

// Everything in the app that is not user interface: the local database, the
// entry format, merging, syncing and the media cache. It has no third-party
// dependencies and also builds on Linux, so it can be tested without a Mac.
#if os(Linux)
let sqlite: [Target] = [.systemLibrary(name: "CSQLite", pkgConfig: "sqlite3")]
let sqliteDependency: [Target.Dependency] = ["CSQLite"]
#else
let sqlite: [Target] = []
let sqliteDependency: [Target.Dependency] = []
#endif

let package = Package(
    name: "DiarumCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "DiarumCore", targets: ["DiarumCore"])],
    targets: sqlite + [
        .target(name: "DiarumCore", dependencies: sqliteDependency),
        .testTarget(name: "DiarumCoreTests", dependencies: ["DiarumCore"]),
    ]
)
