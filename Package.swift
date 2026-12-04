// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Fourier",
    platforms: [.macOS(.v14)],
    products: [.library(name: "FourierEngine", targets: ["FourierEngine"])],
    dependencies: [.package(url: "https://github.com/LebJe/TOMLKit.git", exact: "0.6.0")],
    targets: [
        .target(name: "CurlTransport"),
        .target(name: "FourierEngine", dependencies: ["TOMLKit", "CurlTransport"]),
        .executableTarget(name: "FourierIcon", dependencies: ["TOMLKit"], path: "Tools/FourierIcon"),
        .executableTarget(name: "Fourier", dependencies: ["FourierEngine"]),
        .testTarget(name: "FourierEngineTests", dependencies: ["FourierEngine"], path: "tests/FourierEngineTests")
    ]
)
