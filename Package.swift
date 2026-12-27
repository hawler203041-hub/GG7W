// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "TendieMaker",
    defaultLocalization: .init("en"),
    platforms: [.iOS(.v16)],
    products: [.library(name: "TendieMaker", targets: ["TendieMaker"])],
    targets: [
        .target(name: "TendieMaker", path: "TendieMaker")
    ]
)
