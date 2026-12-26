// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Luar",
    platforms: [.macOS(.v14)],
    dependencies: [
        // SwiftTerm, vendored in-tree at the commit the M0.5 spike verified (c563232) plus Mochi's
        // patches: Vendor/SwiftTerm/UPSTREAM.md lists them and how to bump. Its own dependencies
        // (swift-png, swift-argument-parser) still resolve from Package.resolved as before.
        .package(path: "Vendor/SwiftTerm")
    ],
    targets: [
        .executableTarget(name: "Luar", dependencies: ["SwiftTerm", "PtydProto"], path: "Sources/Luar"),
        // M6 (spec 7.1, docs/M6-design.md): the helper that owns the terminals so they outlive Mochi. No
        // AppKit, no SwiftTerm. Its Info.plist (bundle id, microphone usage string) is linked into the binary.
        .executableTarget(name: "mochi-ptyd", dependencies: ["PtydProto"], path: "Sources/mochi-ptyd",
                          exclude: ["Info.plist"],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                                         "-Xlinker", "__info_plist", "-Xlinker", "Sources/mochi-ptyd/Info.plist"])]),
        // The status line of the Claude sessions the app starts (StatusLine.swift): tells the app what is left of the plan,
        // then becomes the person's own status line. Runs often, so no Foundation and no dependencies.
        .executableTarget(name: "mochi-status", path: "Sources/mochi-status",
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-dead_strip_dylibs"])]),
        .target(name: "PtydProto", path: "Sources/PtydProto")
    ]
)
