#if canImport(Testing)
import Foundation
import Testing

@Suite struct ConfigTests {
    @Test func resolvesPathsRelativeToConfigFile() throws {
        let result = try runMockolo(
            config: #"{ sources: ["Sources", "B.swift"], destination: "Mocks.swift", }"#,
            files: ["Sources/A.swift": mockable("protocol A {}"), "B.swift": mockable("protocol B {}")]
        )

        #expect(result.status == 0)
        #expect(result.mocks.contains("class AMock"))
        #expect(result.mocks.contains("class BMock"))
    }

    @Test func commandLineOverridesSourcesAndDestination() throws {
        let result = try runMockolo(
            config: #"{ sources: ["Sources"], destination: "Mocks.swift" }"#,
            files: ["Sources/A.swift": mockable("protocol A {}"), "Other/C.swift": mockable("protocol C {}")],
            arguments: { dir in
                ["--sourcedirs", dir.appendingPathComponent("Other").path,
                 "--destination", dir.appendingPathComponent("OtherMocks.swift").path]
            },
            destination: "OtherMocks.swift"
        )

        #expect(result.status == 0)
        #expect(result.mocks.contains("class CMock"))
        #expect(!result.mocks.contains("class AMock"))
    }

    @Test func dependenciesResolveInheritedTypes() throws {
        let result = try runMockolo(
            config: #"{ sources: ["Sources"], destination: "Mocks.swift", dependencies: { ModuleA: ["ModuleA"] } }"#,
            files: [
                "Sources/Bar.swift": mockable("protocol Bar: Foo {}"),
                "ModuleA/Foo.swift": mockable("public protocol Foo { func reset() }"),
            ]
        )

        #expect(result.status == 0)
        #expect(result.mocks.contains("func reset()"))
        #expect(!result.mocks.contains("class FooMock"))
    }

    @Test func configValueAppliesUnlessCommandLineOverrides() throws {
        let result = try runMockolo(
            config: #"{ sources: ["Sources"], destination: "Mocks.swift", annotation: "@custom", header: "// config header" }"#,
            files: [
                "Sources/A.swift": mockable("protocol A {}", annotation: "@custom"),
                "Sources/B.swift": mockable("protocol B {}"),
            ],
            arguments: { _ in ["--header", "// cli header"] }
        )

        #expect(result.status == 0)
        #expect(result.mocks.hasPrefix("// cli header"))
        #expect(result.mocks.contains("class AMock"))
        #expect(!result.mocks.contains("BMock"))
    }

    @Test func eitherCommandLineOrConfigTurnsFlagOn() throws {
        let result = try runMockolo(
            config: #"{ sources: ["Sources"], destination: "Mocks.swift", mockFinal: false, allowSetCallCount: true }"#,
            files: ["Sources/A.swift": mockable("protocol A { func a() }")],
            arguments: { _ in ["--mock-final"] }
        )

        #expect(result.status == 0)
        #expect(result.mocks.contains("final class AMock"))
        #expect(result.mocks.contains("    var aCallCount = 0"))
        #expect(!result.mocks.contains("private(set) var aCallCount"))
    }

    @Test func commandLineListReplacesConfigList() throws {
        let result = try runMockolo(
            config: #"{ sources: ["Sources"], destination: "Mocks.swift", customImports: ["A"] }"#,
            files: ["Sources/P.swift": mockable("protocol P {}")],
            arguments: { _ in ["--custom-imports", "B"] }
        )

        #expect(result.status == 0)
        #expect(result.mocks.contains("import B"))
        #expect(!result.mocks.contains("import A"))
    }

    @Test func mockfilesProvideParentMocks() throws {
        let result = try runMockolo(
            config: #"{ sources: ["Sources"], destination: "Mocks.swift", mockfiles: ["ParentMocks"] }"#,
            files: [
                "Sources/Bar.swift": mockable("protocol Bar: Foo {}"),
                "ParentMocks/FooMock.swift": """
                public class FooMock: Foo {
                    public init() { }
                    public var resetCallCount = 0
                    public func reset() {
                        resetCallCount += 1
                    }
                }
                """,
            ]
        )

        #expect(result.status == 0)
        #expect(result.mocks.contains("class BarMock"))
        #expect(result.mocks.contains("resetCallCount"))
    }

    @Test(arguments: [
        (#"{ dependencies: { A: [1] } }"#, "dependencies.A[0]: Expected to decode String"),
        (#"{ sources: ["Missing"], destination: "Mocks.swift" }"#, "sources[0]: no such file or directory"),
        (#"{ dependencies: { "": [] } }"#, "dependencies: module name must not be empty"),
        (#"{ loggingLevel: 5 }"#, "loggingLevel: expected 0, 1, 2 or 3"),
        (#"{ sources: [ }"#, "The given data was not valid JSON."),
    ])
    func invalidConfigFails(config: String, message: String) throws {
        let result = try runMockolo(config: config)

        #expect(result.status == 64)
        #expect(result.stderr.contains("\(result.configPath): \(message)"))
    }
}

private struct Run {
    let status: Int32
    let stderr: String
    let configPath: String
    let mocks: String
}

private final class BundleMarker {}

/// Writes `config` and `files` into a new temporary directory, runs mockolo with `--config` followed by
/// `arguments(directory)`, and reads `destination` from that directory.
private func runMockolo(
    config: String,
    files: [String: String] = [:],
    arguments: (URL) -> [String] = { _ in [] },
    destination: String = "Mocks.swift"
) throws -> Run {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    for (path, content) in files.merging(["config.json5": config], uniquingKeysWith: { $1 }) {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }
    let configPath = dir.appendingPathComponent("config.json5").path

    #if os(macOS)
    let productsDirectory = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
    #else
    let productsDirectory = Bundle.main.bundleURL
    #endif
    let process = Process()
    process.executableURL = productsDirectory.appendingPathComponent("mockolo")
    process.arguments = ["--config", configPath] + arguments(dir)
    process.standardOutput = FileHandle.nullDevice
    let stderr = Pipe()
    process.standardError = stderr
    try process.run()
    let output = stderr.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    let mocks = (try? String(contentsOf: dir.appendingPathComponent(destination), encoding: .utf8)) ?? ""
    return Run(status: process.terminationStatus, stderr: String(decoding: output, as: UTF8.self), configPath: configPath, mocks: mocks)
}

private func mockable(_ declaration: String, annotation: String = "@mockable") -> String {
    "/// \(annotation)\n\(declaration)"
}
#endif
