// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FaceUnlock",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "faceunlock",
            path: "Sources/faceunlock",
            linkerSettings: [
                // Embed an Info.plist (with a camera usage string) into the binary.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", Context.packageDirectory + "/Support/Info.plist",
                ])
            ]
        )
    ]
)
