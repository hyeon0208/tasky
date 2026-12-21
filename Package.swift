// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Tasky",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0")],
    targets: [
        .executableTarget(name: "Tasky", dependencies: [.product(name: "Sparkle", package: "Sparkle")],
                          path: "Sources/Tasky", resources: [.process("Resources")],
                          // .app 안의 Contents/Frameworks/Sparkle.framework를 찾게 한다(scripts/make-app.sh)
                          // Swift 6.4 빌드는 실행 파일 옆 경로를 넣지 않아 .build/debug/Tasky용으로 따로 넣는다
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                                                         "-Xlinker", "-rpath", "-Xlinker", "@executable_path"])])
    ]
)
