// swift-tools-version:5.3
import PackageDescription

let package = Package(
    name: "Greenpack",
    products: [
        .library(name: "Greenpack", targets: ["Greenpack"]),
        .executable(name: "greenpack-gen", targets: ["GreenpackGen"])
    ],
    targets: [.target(name: "Greenpack"), .target(name: "GreenpackGen")]
)
