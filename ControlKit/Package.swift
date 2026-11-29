// swift-tools-version: 6.2
import PackageDescription

// ★これは公開用（Team Trackpad の GitHub）の ControlKit/Package.swift の元。tools/team_public_export.sh が、書き出す先で Package.swift の名前にして置く。
//   ここ（正本）の Package.swift は Control と分け合う全部入り。公開版には Team Trackpad の部品だけを入れる：
//     ControlCore（つなぎ・暗号・指の動き）・PadUI（iPhone の画面）・MacReceiver（Mac の受け手）・TeamTrackpadMac（Mac の受け手の実行物）
//   書き出す部品を変えたら、ここと tools/team_public_export.sh の「書き出す部品」を一緒に直す。
//   外部のパッケージは swift-crypto だけ。

let package = Package(
    name: "ControlKit",
    platforms: [.iOS("17.0"), .macOS("14.0")],
    products: [
        .library(name: "ControlCore", targets: ["ControlCore"]),
        .library(name: "PadUI", targets: ["PadUI"]),
        .executable(name: "TeamTrackpadMac", targets: ["TeamTrackpadMac"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto", "3.0.0"..<"6.0.0"),
    ],
    targets: [
        .target(
            name: "ControlCore",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PadUI",
            dependencies: ["ControlCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Mac の受け手の中身
        .target(
            name: "MacReceiver",
            dependencies: ["ControlCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "TeamTrackpadMac",
            dependencies: ["MacReceiver"],
            exclude: ["Info.plist"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "ControlCoreTests", dependencies: ["ControlCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
