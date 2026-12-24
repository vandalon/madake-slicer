import Foundation
import UniformTypeIdentifiers
import ZIPFoundation

final class ModelFile: Equatable, Sendable {
    let url: URL
    private let cleanup: URL?

    init(_ url: URL, cleanup: URL? = nil) {
        self.url = url
        self.cleanup = cleanup
    }

    static func == (lhs: ModelFile, rhs: ModelFile) -> Bool { lhs.url == rhs.url }

    static func temporary(named name: String) throws -> ModelFile {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        return ModelFile(folder.appendingPathComponent(name), cleanup: folder)
    }

    deinit {
        if let cleanup { try? FileManager.default.removeItem(at: cleanup) }
    }
}

enum ModelFiles {
    static let extensions = Set(["3mf", "stl", "obj", "step", "stp", "amf", "ply"])

    static let contentTypes: [UTType] = {
        let declared = ["org.3mf.3mf", "nl.printlan.stl", "nl.printlan.obj", "nl.printlan.step",
                        "nl.printlan.amf", "nl.printlan.ply"].map { UTType(importedAs: $0) }
        let known = extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        return declared + known.filter { !declared.contains($0) }
    }()

    static func inferredDownloadExtension(_ url: URL) throws -> String? {
        if let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) {
            var contentTypes = false
            var model = false
            var modelsInZip = false
            for entry in archive.prefix(4096) where entry.type == .file && entry.uncompressedSize > 0 {
                let path = entry.path.lowercased()
                contentTypes = contentTypes || path == "[content_types].xml"
                model = model || (path.hasPrefix("3d/") && path.hasSuffix(".model")) ||
                    PrinterJob.isSlicedPlate(entry)
                modelsInZip = modelsInZip || extensions.contains(URL(fileURLWithPath: path).pathExtension)
                if contentTypes && model { return "3mf" }
            }
            return modelsInZip ? "zip" : nil
        }
        return try hasSTLHeader(url) ? "stl" : nil
    }

    private static func hasSTLHeader(_ url: URL) throws -> Bool {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: 1024) ?? Data()
        if prefix.count >= 84 {
            let triangles = prefix[80..<84].enumerated().reduce(UInt64(0)) { count, byte in
                count | (UInt64(byte.element) << (byte.offset * 8))
            }
            if triangles > 0, UInt64(size) == 84 + 50 * triangles { return true }
        }
        let tokens = String(decoding: prefix, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            .split(whereSeparator: \.isWhitespace)
        return tokens.first?.lowercased() == "solid" && zip(tokens, tokens.dropFirst()).contains {
            $0.0.lowercased() == "facet" && $0.1.lowercased() == "normal"
        }
    }
}

struct DownloadedModelArchive: Identifiable, Sendable {
    struct Model: Identifiable, Sendable {
        let path: String
        let name: String
        var id: String { path }
    }

    let url: URL
    let models: [Model]
    var id: URL { url }

    private static let maximumFileSize: UInt64 = 256 * 1024 * 1024

    nonisolated init(url: URL) throws {
        self.url = url
        let archive = try Archive(url: url, accessMode: .read)
        var seen = Set<String>()
        var models: [Model] = []
        for entry in archive.prefix(4096) {
            guard entry.type == .file, (1...Self.maximumFileSize).contains(entry.uncompressedSize),
                  !entry.path.split(separator: "/").contains(where: { $0 == "__MACOSX" || $0.hasPrefix(".") }),
                  seen.insert(entry.path).inserted else { continue }
            let name = URL(fileURLWithPath: entry.path).lastPathComponent
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            guard ModelFiles.extensions.contains(ext) else { continue }
            models.append(Model(path: entry.path, name: name))
        }
        guard !models.isEmpty else { throw ArchiveError.noModels }
        self.models = models
    }

    nonisolated func extract(_ model: Model) throws -> URL {
        let archive = try Archive(url: url, accessMode: .read)
        guard let entry = archive[model.path], entry.type == .file,
              (1...Self.maximumFileSize).contains(entry.uncompressedSize) else { throw ArchiveError.noModels }
        // Use the display name only. The archive path never becomes a path on disk.
        let folder = url.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let output = folder.appendingPathComponent(model.name)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            guard files.createFile(atPath: output.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let handle = try FileHandle(forWritingTo: output)
            defer { try? handle.close() }
            var written: UInt64 = 0
            let checksum = try archive.extract(entry) { chunk in
                written += UInt64(chunk.count)
                guard written <= entry.uncompressedSize else { throw ArchiveError.invalidModel }
                try Task.checkCancellation()
                try handle.write(contentsOf: chunk)
            }
            guard written == entry.uncompressedSize, checksum == entry.checksum else {
                throw ArchiveError.invalidModel
            }
            return output
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    private enum ArchiveError: LocalizedError {
        case noModels, invalidModel

        var errorDescription: String? {
            switch self {
            case .noModels: L("Dit ZIP-bestand bevat geen ondersteunde modellen.")
            case .invalidModel: L("Het model kon niet veilig uit het ZIP-bestand worden gelezen.")
            }
        }
    }
}

struct GeometryMachine: Identifiable, Sendable {
    let name: String
    let printer_model: String
    let nozzle_diameter: [String]
    let default_print_profile: String
    let default_filament_profile: [String]

    private struct Preset: Decodable {
        let name: String
        let printer_model: String?
        let nozzle_diameter: [String]?
        let default_print_profile: String?
        let default_filament_profile: [String]?
        let inherits: String?

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try fields.decode(String.self, forKey: .name)
            printer_model = try fields.decodeIfPresent(String.self, forKey: .printer_model)
            nozzle_diameter = try? fields.decode([String].self, forKey: .nozzle_diameter)
            default_print_profile = try fields.decodeIfPresent(String.self, forKey: .default_print_profile)
            default_filament_profile = try fields.decodeIfPresent([String].self, forKey: .default_filament_profile)
            inherits = try fields.decodeIfPresent(String.self, forKey: .inherits)
        }

        private enum CodingKeys: String, CodingKey {
            case name, printer_model, nozzle_diameter, default_print_profile, default_filament_profile, inherits
        }
    }

    var id: String { name }
    var title: String {
        let model = printer_model.replacingOccurrences(of: "Bambu Lab ", with: "")
        let diameters = nozzle_diameter.allSatisfy { $0 == nozzle_diameter[0] }
            ? nozzle_diameter[0] : nozzle_diameter.joined(separator: " / ")
        return "\(model) · \(diameters) mm"
    }

    static let all: [Self] = {
        guard let machineRoot = Bundle.main.resourceURL?
                  .appendingPathComponent("OrcaProfiles/profiles/BBL/machine", isDirectory: true),
              let urls = try? FileManager.default.contentsOfDirectory(at: machineRoot, includingPropertiesForKeys: nil)
        else { return [] }
        var entries: [String: Preset] = [:]
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let entry = try? JSONDecoder().decode(Preset.self, from: data) else { continue }
            entries[entry.name] = entry
        }

        return entries.values.compactMap { entry -> Self? in
            guard let model = entry.printer_model, let nozzle = entry.nozzle_diameter, !nozzle.isEmpty else { return nil }
            var process = entry.default_print_profile
            var filament = entry.default_filament_profile
            var parent = entry.inherits
            var visited: Set<String> = [entry.name]
            while process == nil || filament == nil {
                guard let name = parent, visited.insert(name).inserted, let inherited = entries[name] else { break }
                process = process ?? inherited.default_print_profile
                filament = filament ?? inherited.default_filament_profile
                parent = inherited.inherits
            }
            guard let process, !process.isEmpty, let filament, !filament.isEmpty else { return nil }
            return Self(name: entry.name, printer_model: model, nozzle_diameter: nozzle,
                        default_print_profile: process, default_filament_profile: filament)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }()
}

struct GeometryProcessPreset: Decodable, Sendable {
    let name: String
    let compatible_printers: [String]?
    let instantiation: String?

    private static let installed: [Self] = {
        guard let directory = Bundle.main.resourceURL?.appendingPathComponent("OrcaProfiles/profiles/BBL/process"),
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file),
                  let preset = try? JSONDecoder().decode(Self.self, from: data), preset.instantiation == "true"
            else { return nil }
            return preset
        }
    }()

    static func choices(for machine: GeometryMachine) -> [String] {
        let compatible = installed.filter { $0.compatible_printers?.contains(machine.name) == true }.map(\.name)
        return Set(compatible + [machine.default_print_profile]).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

struct GeometryMaterial: Identifiable, Sendable {
    let name: String
    let type: String

    var id: String { name }
    var title: String { name.components(separatedBy: " @").first ?? name }

    private struct Filament: Decodable {
        let name: String
        let inherits: String?
        let compatible_printers: [String]?
        let filament_type: [String]?
        let instantiation: String?
    }

    private static let filamentRoot = Bundle.main.resourceURL?
        .appendingPathComponent("OrcaProfiles/profiles/BBL/filament", isDirectory: true)

    private static func filament(named name: String) -> Filament? {
        guard let url = filamentRoot?.appendingPathComponent(name).appendingPathExtension("json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Filament.self, from: data)
    }

    private static func material(for filament: Filament) -> Self? {
        var next = filament
        var visited = Set<String>()
        while visited.insert(next.name).inserted {
            if let type = next.filament_type?.first, !type.isEmpty {
                return .init(name: filament.name, type: type)
            }
            guard let parent = next.inherits.flatMap(Self.filament(named:)) else { return nil }
            next = parent
        }
        return nil
    }

    private static let installed: [Filament] = {
        guard let filamentRoot,
              let urls = try? FileManager.default.contentsOfDirectory(at: filamentRoot, includingPropertiesForKeys: nil)
        else { return [] }
        return urls.compactMap { url in
            guard url.pathExtension == "json",
                  let preset = filament(named: url.deletingPathExtension().lastPathComponent),
                  preset.instantiation == "true" else { return nil }
            return preset
        }
    }()

    static func choices(for machine: GeometryMachine) -> [Self] {
        let defaults = machine.default_filament_profile.compactMap(filament(named:)).compactMap(material(for:))
        let others = installed.filter { $0.compatible_printers?.contains(machine.name) == true }
            .compactMap(material(for:))
            .sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        var seen = Set<String>()
        return (defaults + others).filter { seen.insert($0.id).inserted }
    }
}

struct GeometrySliceProfile: Sendable {
    let machine: GeometryMachine
    let material: GeometryMaterial

    var bridge: OrcaGeometryProfile {
        OrcaGeometryProfile(printer: machine.name, process: machine.default_print_profile, filament: material.name)
    }
}
