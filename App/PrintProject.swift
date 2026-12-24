import Foundation
import ZIPFoundation

struct PrintProject: Sendable {
    struct Plate: Identifiable, Sendable {
        let id: String
        let name: String
        let engineIndex: Int
        let partNames: [String]
        fileprivate let filamentMap: [Int]
        fileprivate let filamentMapMode: String?
        fileprivate let previewPaths: [String]
    }

    let name: String
    let printerModel: String?
    let nozzleProfile: String?
    let processProfile: String?
    let filamentTypes: [String]
    let filamentColors: [String]
    let filamentPresets: [String]
    let filamentMapMode: String?
    let filamentMap: [Int]
    let physicalExtruderMap: [Int]
    let plates: [Plate]
    let requiresGeometryProfile: Bool
    let previews: [String: Data]

    init(url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let extensionName = url.pathExtension.lowercased()
        guard ModelFiles.extensions.contains(extensionName) else { throw ImportError.unsupportedFormat }
        guard extensionName == "3mf" else {
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
                throw ImportError.emptyProject
            }
            self.init(geometryAt: url)
            return
        }

        let archive = try Archive(url: url, accessMode: .read)
        guard archive.contains(where: {
            $0.type == .file && $0.path.lowercased().hasPrefix("3d/") && $0.path.lowercased().hasSuffix(".model")
        }) else { throw ImportError.unsupportedProfile }
        guard let settings = archive["Metadata/model_settings.config"] else {
            self.init(geometryAt: url)
            return
        }
        guard settings.uncompressedSize <= 4 * 1024 * 1024 else { throw ImportError.unsupportedProfile }

        var xml = Data()
        _ = try archive.extract(settings) { xml.append($0) }
        let reader = PlateReader()
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        guard parser.parse() else { throw ImportError.unsupportedProfile }
        let importedPlates = reader.plates
        guard !importedPlates.isEmpty,
              Set(importedPlates.map(\.id)).count == importedPlates.count,
              importedPlates.allSatisfy({ (0..<importedPlates.count).contains($0.engineIndex) })
        else { throw ImportError.unsupportedProfile }

        let printerSettings = try Self.readPrinterSettings(from: archive)
        let plates = importedPlates.filter { !$0.partNames.isEmpty }.sorted { $0.engineIndex < $1.engineIndex }
        guard !plates.isEmpty else { throw ImportError.emptyProject }
        var previews: [String: Data] = [:]
        var remainingBytes: UInt64 = 8 * 1024 * 1024
        for plate in plates {
            for path in plate.previewPaths {
                guard path.hasPrefix("Metadata/"), path.lowercased().hasSuffix(".png"),
                      let entry = archive[path], entry.type == .file,
                      (1...2_097_152).contains(entry.uncompressedSize),
                      entry.uncompressedSize <= remainingBytes else { continue }
                var preview = Data()
                guard (try? archive.extract(entry, consumer: { preview.append($0) })) != nil else { continue }
                previews[plate.id] = preview
                remainingBytes -= entry.uncompressedSize
                break
            }
        }
        self.init(name: url.lastPathComponent, printerModel: printerSettings?.printer_model,
                  nozzleProfile: printerSettings?.printer_settings_id,
                  processProfile: printerSettings?.print_settings_id,
                  filamentTypes: printerSettings?.filament_type ?? [],
                  filamentColors: printerSettings?.filamentColors ?? [],
                  filamentPresets: printerSettings?.filament_settings_id ?? [],
                  filamentMapMode: printerSettings?.filament_map_mode,
                  filamentMap: printerSettings?.filamentMap ?? [],
                  physicalExtruderMap: printerSettings?.physicalExtruderMap ?? [], plates: plates,
                  previews: previews, requiresGeometryProfile: false)
    }

    private init(geometryAt url: URL) {
        let plate = Plate(id: "1", name: url.deletingPathExtension().lastPathComponent,
                          engineIndex: 0, partNames: [], filamentMap: [], filamentMapMode: nil, previewPaths: [])
        self.init(name: url.lastPathComponent, printerModel: nil, nozzleProfile: nil, processProfile: nil,
                  filamentTypes: [], filamentColors: [], filamentPresets: [], filamentMapMode: nil,
                  filamentMap: [], physicalExtruderMap: [],
                  plates: [plate], previews: [:], requiresGeometryProfile: true)
    }

    private init(name: String, printerModel: String?, nozzleProfile: String?, processProfile: String?,
                 filamentTypes: [String], filamentColors: [String], filamentPresets: [String],
                 filamentMapMode: String?, filamentMap: [Int], physicalExtruderMap: [Int], plates: [Plate],
                 previews: [String: Data], requiresGeometryProfile: Bool) {
        self.name = name
        self.printerModel = printerModel
        self.nozzleProfile = nozzleProfile
        self.processProfile = processProfile
        self.filamentTypes = filamentTypes
        self.filamentColors = filamentColors
        self.filamentPresets = filamentPresets
        self.filamentMapMode = filamentMapMode
        self.filamentMap = filamentMap
        self.physicalExtruderMap = physicalExtruderMap
        self.plates = plates
        self.previews = previews
        self.requiresGeometryProfile = requiresGeometryProfile
    }

    private static func readPrinterSettings(from archive: Archive) throws -> PrinterSettings? {
        guard let settings = archive["Metadata/project_settings.config"],
              settings.uncompressedSize <= 4 * 1024 * 1024 else { return nil }

        var json = Data()
        _ = try archive.extract(settings) { json.append($0) }
        return try? JSONDecoder().decode(PrinterSettings.self, from: json)
    }

    private struct PrinterSettings: Decodable {
        let printer_model: String?
        let printer_settings_id: String?
        let print_settings_id: String?
        let filament_type: [String]?
        let filament_settings_id: [String]?
        let filament_map_mode: String?
        let filamentMap: [Int]
        let physicalExtruderMap: [Int]
        let filamentColors: [String]?

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            printer_model = try? values.decode(String.self, forKey: .printer_model)
            printer_settings_id = try? values.decode(String.self, forKey: .printer_settings_id)
            print_settings_id = try? values.decode(String.self, forKey: .print_settings_id)
            filament_type = try? values.decode([String].self, forKey: .filament_type)
            filament_settings_id = try? values.decode([String].self, forKey: .filament_settings_id)
            filament_map_mode = try? values.decode(String.self, forKey: .filament_map_mode)
            func integers(_ key: CodingKeys) -> [Int] {
                if let numbers = try? values.decode([Int].self, forKey: key) { return numbers }
                guard let strings = try? values.decode([String].self, forKey: key) else { return [] }
                let numbers = strings.compactMap(Int.init)
                return numbers.count == strings.count ? numbers : []
            }
            filamentMap = integers(.filament_map)
            physicalExtruderMap = integers(.physical_extruder_map)
            filamentColors = (try? values.decode([String].self, forKey: .filament_colour))
                ?? (try? values.decode([String].self, forKey: .filament_color))
        }

        private enum CodingKeys: String, CodingKey {
            case printer_model, printer_settings_id, print_settings_id, filament_type, filament_colour, filament_color
            case filament_settings_id, filament_map_mode, filament_map, physical_extruder_map
        }
    }

    func nozzleMappingMode(plateID: String) -> String? {
        plates.first { $0.id == plateID }?.filamentMapMode ?? filamentMapMode
    }

    func projectExtruder(for filament: Int, plateID: String) -> Int? {
        let plateMap = plates.first { $0.id == plateID }?.filamentMap ?? []
        let map = plateMap.isEmpty ? filamentMap : plateMap
        guard map.indices.contains(filament), map[filament] > 0 else { return nil }
        let nozzle = map[filament] - 1
        guard physicalExtruderMap.indices.contains(nozzle), (0...1).contains(physicalExtruderMap[nozzle]) else { return nil }
        return physicalExtruderMap[nozzle]
    }

    private enum ImportError: LocalizedError {
        case unsupportedProfile, emptyProject, unsupportedFormat

        var errorDescription: String? {
            switch self {
            case .unsupportedProfile: L("Dit bestand bevat geen leesbaar Bambu-printprofiel met bouwplaten.")
            case .emptyProject: L("Geen bouwplaten met onderdelen gevonden.")
            case .unsupportedFormat: L("Dit bestandsformaat wordt niet ondersteund.")
            }
        }
    }
}

private final class PlateReader: NSObject, XMLParserDelegate {
    private struct PlateEntry {
        var metadata: [String: String] = [:]
        var objectIDs: [String] = []
    }

    private var elements: [String] = []
    private var objectNames: [String: String] = [:]
    private var objectID: String?
    private var plateEntries: [PlateEntry] = []
    private var plate: PlateEntry?
    private var instance: [String: String]?

    var plates: [PrintProject.Plate] {
        plateEntries.compactMap { plate in
            guard let rawID = plate.metadata["plater_id"], let number = Int(rawID), number > 0 else { return nil }
            let name = plate.metadata["plater_name"] ?? ""
            let previewPaths = [plate.metadata["top_file"], "Metadata/top_\(number).png",
                                plate.metadata["thumbnail_file"], "Metadata/plate_\(number).png"].compactMap { $0 }
            let names = plate.objectIDs.map { id in
                objectNames[id] ?? String(format: L("Onderdeel %@"), id)
            }
            return .init(id: String(number), name: name.isEmpty ? L("Bouwplaat") + " " + String(number) : name,
                         engineIndex: number - 1, partNames: names,
                         filamentMap: (plate.metadata["filament_maps"] ?? "").split(whereSeparator: \.isWhitespace).compactMap { Int($0) },
                         filamentMapMode: plate.metadata["filament_map_mode"],
                         previewPaths: previewPaths)
        }
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String,
        namespaceURI: String?, qualifiedName: String?, attributes: [String: String]
    ) {
        let parent = elements.last
        elements.append(elementName)
        switch elementName {
        case "object" where parent == "config":
            objectID = attributes["id"]
        case "plate" where parent == "config":
            plate = PlateEntry()
        case "model_instance" where parent == "plate":
            instance = [:]
        case "metadata":
            guard let key = attributes["key"], let value = attributes["value"] else { return }
            if parent == "plate" {
                plate?.metadata[key] = value
            } else if parent == "model_instance" {
                instance?[key] = value
            } else if parent == "object", key == "name", let objectID, !value.isEmpty {
                objectNames[objectID] = value
            }
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String,
        namespaceURI: String?, qualifiedName: String?
    ) {
        elements.removeLast()
        switch elementName {
        case "model_instance":
            if let object = instance?["object_id"], let id = Int(object), id > 0,
               let instanceID = instance?["instance_id"], let index = Int(instanceID), index >= 0 {
                plate?.objectIDs.append(object)
            }
            instance = nil
        case "plate":
            if let plate { plateEntries.append(plate) }
            plate = nil
        case "object":
            objectID = nil
        default:
            break
        }
    }
}
