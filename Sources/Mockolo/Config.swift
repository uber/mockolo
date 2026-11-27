import ArgumentParser
import Foundation
import MockoloFramework

struct Config: Decodable {
    var sources: [String]?
    var destination: String?
    var module: String?
    var dependencies: [String: [String]]?
    var annotation: String?
    var header: String?
    var macro: String?
    var concurrencyLimit: Int?
    var loggingLevel: Int?
    var mockFinal: Bool?
    var enableArgsHistory: Bool?
    var mockAll: Bool?
    var allowSetCallCount: Bool?
    var disableCombineDefaultValues: Bool?
    var useTemplateFunc: Bool?
    var customImports: [String]?
    var testableImports: [String]?
    var excludeImports: [String]?
    var excludeSuffixes: [String]?
    var mockfiles: [String]?
}

struct ConfigFile {
    var path: String
    var config: Config

    private var directory: String {
        URL(fileURLWithPath: path).deletingLastPathComponent().path
    }

    var destinationPath: String? {
        config.destination.map { resolvePath($0, relativeTo: directory) }
    }

    static func load(from path: String) throws -> ConfigFile {
        guard let data = FileManager.default.contents(atPath: path) else {
            throw ValidationError("\(path): could not read file")
        }
        let decoder = JSONDecoder()
        #if canImport(Darwin) || compiler(>=6.0)
        decoder.allowsJSON5 = true
        #endif
        let config: Config
        do {
            config = try decoder.decode(Config.self, from: data)
        } catch let error as DecodingError {
            throw ValidationError("\(path): \(message(for: error))")
        }
        if config.module?.isEmpty == true {
            throw ValidationError("\(path): module: must not be empty")
        }
        if config.dependencies?.keys.contains("") == true {
            throw ValidationError("\(path): dependencies: module name must not be empty")
        }
        if let loggingLevel = config.loggingLevel, !Executor.validLoggingLevels.contains(loggingLevel) {
            throw ValidationError("\(path): loggingLevel: expected 0, 1, 2 or 3")
        }
        return ConfigFile(path: path, config: config)
    }

    func sourceFiles() throws -> [String] {
        try files(config.sources ?? [], keyPath: "sources")
    }

    func dependencyFiles() throws -> [String] {
        try (config.dependencies ?? [:]).sorted { $0.key < $1.key }.flatMap { module, paths in
            try files(paths, keyPath: "dependencies.\(module)")
        }
    }

    func mockFiles() throws -> [String] {
        try files(config.mockfiles ?? [], keyPath: "mockfiles")
    }

    /// Resolves `paths` against the config file's directory and expands directories to the files they contain.
    private func files(_ paths: [String], keyPath: String) throws -> [String] {
        var result = [String]()
        for (index, entry) in paths.enumerated() {
            let resolved = resolvePath(entry, relativeTo: directory)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory) else {
                throw ValidationError("\(path): \(keyPath)[\(index)]: no such file or directory: \(resolved)")
            }
            if isDirectory.boolValue {
                var contents = [String]()
                scanDirs([resolved]) { contents.append($0) }
                result.append(contentsOf: contents.sorted())
            } else {
                result.append(resolved)
            }
        }
        return result
    }

    private static func message(for error: DecodingError) -> String {
        let context: DecodingError.Context
        switch error {
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .keyNotFound(_, let c), .dataCorrupted(let c):
            context = c
        @unknown default:
            return "\(error)"
        }
        let keyPath = context.codingPath
            .map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }
            .joined(separator: "")
            .drop { $0 == "." }
        let underlying = context.underlyingError.map {
            ($0 as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? "\($0)"
        }
        let detail = [context.debugDescription, underlying].compactMap { $0 }.joined(separator: " ")
        return keyPath.isEmpty ? detail : "\(keyPath): \(detail)"
    }
}

func resolvePath(_ path: String, relativeTo base: String) -> String {
    if path.hasPrefix("/") {
        return path
    }
    if path.hasPrefix("~") {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.replacingOccurrences(of: "~", with: home, range: path.range(of: "~"))
    }
    return base + "/" + path
}
