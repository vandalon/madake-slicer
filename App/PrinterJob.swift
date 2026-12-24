import CoreGraphics
import CryptoKit
import ImageIO
import Foundation
import ZIPFoundation

struct PrinterJob: Identifiable, Sendable {
    struct Part: Identifiable, Decodable, Sendable {
        let id: Int
        let name: String?

        var displayName: String {
            name.flatMap { $0.isEmpty ? nil : $0 } ?? (L("Onderdeel") + " " + String(id))
        }
    }

    private struct PlateParts: Decodable {
        let bbox_objects: [Part]
    }

    struct ActivePlate: Sendable {
        let parts: [Part]
        let mask: PlateMask?
        let preview: Data?
    }

    struct PlateMask: Sendable {
        let id = UUID()
        let width: Int
        let height: Int
        let objectIDs: [UInt32]
        let anchors: [Int: CGPoint]

        init?(png: Data, ids: Set<Int>) {
            guard !ids.isEmpty, let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  (1...1024).contains(width), (1...1024).contains(height),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }

            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = bytes.withUnsafeMutableBytes { storage -> Bool in
                let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
                guard let context = CGContext(data: storage.baseAddress, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue |
                                                CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            let valid = Set(ids.map(UInt32.init))
            var pixels = [UInt32](repeating: 0, count: width * height)
            for index in pixels.indices {
                let rgb = index * 4
                // The Bambu pick image stores the object ID in RGB, low byte first.
                let id = UInt32(bytes[rgb]) | UInt32(bytes[rgb + 1]) << 8 | UInt32(bytes[rgb + 2]) << 16
                if valid.contains(id) { pixels[index] = id }
            }
            let anchors = Self.labelAnchors(for: pixels, width: width, height: height)
            guard !anchors.isEmpty else { return nil }
            self.width = width
            self.height = height
            self.objectIDs = pixels
            self.anchors = anchors
        }

        private static func labelAnchors(for pixels: [UInt32], width: Int, height: Int) -> [Int: CGPoint] {
            var bounds: [UInt32: CGRect] = [:]
            for (index, id) in pixels.enumerated() where id != 0 {
                let pixel = CGRect(x: index % width, y: index / width, width: 1, height: 1)
                bounds[id] = bounds[id]?.union(pixel) ?? pixel
            }
            var nearest: [Int: (point: CGPoint, distance: CGFloat)] = [:]
            for (index, id) in pixels.enumerated() where id != 0 {
                guard let bounds = bounds[id] else { continue }
                let point = CGPoint(x: CGFloat(index % width) + 0.5, y: CGFloat(index / width) + 0.5)
                let dx = point.x - bounds.midX
                let dy = point.y - bounds.midY
                let distance = dx * dx + dy * dy
                if distance < (nearest[Int(id)]?.distance ?? .infinity) {
                    nearest[Int(id)] = (point, distance)
                }
            }
            return nearest.mapValues {
                CGPoint(x: $0.point.x / CGFloat(width), y: $0.point.y / CGFloat(height))
            }
        }

        func objects(near point: CGPoint, in size: CGSize, radius: CGFloat, available: Set<Int>) -> Set<Int> {
            guard size.width > 0, size.height > 0,
                  (0..<size.width).contains(point.x), (0..<size.height).contains(point.y) else { return [] }

            let pixelWidth = size.width / CGFloat(width)
            let pixelHeight = size.height / CGFloat(height)
            let column = min(width - 1, Int(point.x / pixelWidth))
            let row = min(height - 1, Int(point.y / pixelHeight))
            let directHit = Int(objectIDs[row * width + column])
            if directHit != 0 { return available.contains(directHit) ? [directHit] : [] }

            let columns = max(0, Int((point.x - radius) / pixelWidth))...min(width - 1, Int((point.x + radius) / pixelWidth))
            let rows = max(0, Int((point.y - radius) / pixelHeight))...min(height - 1, Int((point.y + radius) / pixelHeight))
            var matches = Set<Int>()
            for y in rows {
                for x in columns {
                    let id = Int(objectIDs[y * width + x])
                    guard available.contains(id) else { continue }
                    let dx = (CGFloat(x) + 0.5) * pixelWidth - point.x
                    let dy = (CGFloat(y) + 0.5) * pixelHeight - point.y
                    if dx * dx + dy * dy <= radius * radius { matches.insert(id) }
                }
            }
            return matches
        }

        func image(selected: Set<Int>, available: Set<Int>,
                   highlight: (red: UInt8, green: UInt8, blue: UInt8)) -> CGImage? {
            let active = Set(available.map(UInt32.init))
            let highlighted = Set(selected.map(UInt32.init))
            var pixels = Data(count: width * height * 4)
            pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for index in objectIDs.indices {
                    let id = objectIDs[index]
                    guard id != 0 else { continue }
                    let pixel = index * 4
                    if highlighted.contains(id) {
                        bytes[pixel] = highlight.red
                        bytes[pixel + 1] = highlight.green
                        bytes[pixel + 2] = highlight.blue
                    } else if active.contains(id) {
                        bytes[pixel] = 194
                        bytes[pixel + 1] = 194
                        bytes[pixel + 2] = 194
                    } else {
                        bytes[pixel] = 107
                        bytes[pixel + 1] = 116
                        bytes[pixel + 2] = 123
                    }
                    bytes[pixel + 3] = 255
                }
            }
            guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue |
                                                    CGBitmapInfo.byteOrder32Big.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }

    let activePlate: ActivePlate
    var parts: [Part] { activePlate.parts }
    struct PrinterCopy: Sendable {
        let serial: String
        let path: String
    }

    struct FilamentAmount: Sendable {
        var meters: Double?
        var grams: Double?

        var label: String? {
            let values = [
                grams.map { $0.formatted(.number.precision(.fractionLength(0...1))) + " g" },
                meters.map { $0.formatted(.number.precision(.fractionLength(0...2))) + " m" }
            ].compactMap { $0 }
            return values.isEmpty ? nil : values.joined(separator: " · ")
        }
    }

    let id = UUID()
    let file: URL
    let printerCopy: PrinterCopy?
    private let retainedFile: ModelFile?
    let name: String
    let model: String
    let platePath: String
    let checksum: String
    let nozzleProfile: String?
    let processProfile: String?
    let processSettings: [String: String]
    let nozzleDiameters: [Double]
    let filamentCount: Int
    let usedFilaments: [Int]
    let filamentTypes: [String]
    let filamentColors: [String]
    let filamentAmounts: [Int: FilamentAmount]
    private let filamentNozzleMap: [Int]
    private let physicalExtruderMap: [Int]
    var canStartWithoutAMS: Bool { usedFilaments.count == 1 }

    func externalSpoolID(for filament: Int) -> Int? {
        let routes = usedFilaments.compactMap { index -> (filament: Int, extruder: Int)? in
            physicalExtruder(for: index).map { (index, $0) }
        }
        guard routes.count == usedFilaments.count,
              let extruder = routes.first(where: { $0.filament == filament })?.extruder,
              routes.filter({ $0.extruder == extruder }).count == 1 else { return nil }
        return extruder == 0 ? PrinterAMSSlot.externalRight : PrinterAMSSlot.externalLeft
    }

    func matchesPhysicalExtruders(_ assignments: [Int: Int]) -> Bool {
        assignments.allSatisfy { index, physicalHead in
            !usedFilaments.contains(index) || physicalExtruder(for: index) == physicalHead
        }
    }

    func nozzleTitle(for filament: Int) -> String? {
        guard PrinterConnection.supportsTwoTools(model) else { return nil }
        guard let head = physicalExtruder(for: filament) else { return L("Nozzle onbekend") }
        return PrinterHeater.printHeadTitle(head, model: model)
    }

    func physicalExtruder(for filament: Int) -> Int? {
        // The slice metadata names a logical nozzle. The G-code maps it to a physical head.
        guard filamentNozzleMap.indices.contains(filament), filamentNozzleMap[filament] > 0 else { return nil }
        let nozzle = filamentNozzleMap[filament] - 1
        guard physicalExtruderMap.indices.contains(nozzle) else { return nil }
        let extruder = physicalExtruderMap[nozzle]
        return [0, 1].contains(extruder) ? extruder : nil
    }

    init(file: URL, name: String, retainedFile: ModelFile? = nil, printerCopy: PrinterCopy? = nil) throws {
        let archive = try Archive(url: file, accessMode: .read)
        guard let settings = archive["Metadata/project_settings.config"],
              (1...4_194_304).contains(settings.uncompressedSize) else {
            throw JobError.missingProfile
        }

        var json = Data()
        _ = try archive.extract(settings) { json.append($0) }
        let profile = try JSONDecoder().decode(Profile.self, from: json)
        guard let model = profile.printer_model, model.hasPrefix("Bambu Lab ") else {
            throw JobError.missingProfile
        }

        let plates = Self.slicedPlates(in: archive)
        guard plates.count == 1, let plate = plates.first else {
            throw JobError.singlePlateRequired
        }

        let plateMetadata = Self.sliceMetadata(archive: archive, platePath: plate.path)
        activePlate = Self.readPlate(archive: archive, platePath: plate.path, metadataParts: plateMetadata.parts)
        filamentNozzleMap = plateMetadata.filamentMap ?? profile.filamentMap

        var hash = Insecure.MD5()
        var header = Data()
        var tail = Data()
        _ = try archive.extract(plate) { chunk in
            hash.update(data: chunk)
            let remainingHeaderBytes = 512 * 1024 - header.count
            if remainingHeaderBytes > 0 { header.append(chunk.prefix(remainingHeaderBytes)) }
            tail.append(chunk)
            if tail.count > 16_384 { tail.removeFirst(tail.count - 16_384) }
        }

        let configLines = String(decoding: header, as: UTF8.self).split(whereSeparator: \.isNewline)
        let configuredKeys: Set<String> = ["layer_height", "wall_loops", "sparse_infill_density",
                                            "enable_support", "support_type", "brim_type", "curr_bed_type"]
        var effectiveSettings: [String: String] = [:]
        for line in configLines.prefix(while: { !$0.contains("CONFIG_BLOCK_END") }) where line.hasPrefix("; ") {
            guard let separator = line.range(of: " = ") else { continue }
            let key = String(line[line.index(line.startIndex, offsetBy: 2)..<separator.lowerBound])
            if configuredKeys.contains(key) {
                effectiveSettings[key] = String(line[separator.upperBound...])
            }
        }
        let mapPrefix = "; physical_extruder_map = "
        let fields = configLines.prefix { !$0.contains("CONFIG_BLOCK_END") }
            .first { $0.hasPrefix(mapPrefix) }?.dropFirst(mapPrefix.count)
            .split(separator: ",", omittingEmptySubsequences: false) ?? []
        let extruders = fields.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        physicalExtruderMap = extruders.count == fields.count ? extruders : []

        let lines = String(decoding: tail, as: UTF8.self).split(whereSeparator: \.isNewline)
        func usage(_ unit: String) -> [Double] {
            let prefix = "; filament used [\(unit)] = "
            let values = lines.last { $0.hasPrefix(prefix) }?.dropFirst(prefix.count)
                .split(separator: ",", omittingEmptySubsequences: false) ?? []
            guard values.count <= 64 else { return [] }
            let quantities = values.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return quantities.count == values.count && quantities.allSatisfy { $0.isFinite && $0 >= 0 }
                ? quantities : []
        }
        let length = usage("mm")
        let weight = usage("g")

        self.file = file
        self.printerCopy = printerCopy
        self.retainedFile = retainedFile
        self.name = name
        self.model = model
        self.nozzleProfile = profile.printer_settings_id
        self.processProfile = profile.print_settings_id
        self.processSettings = effectiveSettings
        if profile.nozzleDiameters.isEmpty, let profileName = profile.printer_settings_id,
           let preset = GeometryMachine.all.first(where: { $0.name == profileName && $0.printer_model == model }) {
            self.nozzleDiameters = preset.nozzle_diameter.compactMap(Double.init)
        } else {
            self.nozzleDiameters = profile.nozzleDiameters
        }
        self.platePath = plate.path
        self.checksum = hash.finalize().map { String(format: "%02x", $0) }.joined()
        // Studio packages can omit per-filament G-code totals. Their plate metadata
        // still identifies each filament that the slice actually consumes.
        let measuredCount = max(length.count, weight.count)
        let measuredFilaments = (0..<measuredCount).filter { index in
            (length.indices.contains(index) && length[index] > 0) ||
                (weight.indices.contains(index) && weight[index] > 0)
        }
        let used = measuredFilaments.isEmpty ? plateMetadata.usedFilaments.sorted() : measuredFilaments
        self.usedFilaments = used
        self.filamentAmounts = Dictionary(uniqueKeysWithValues: used.map { index in
            let meters = length.indices.contains(index) && length[index] > 0
                ? length[index] / 1000 : plateMetadata.filamentAmounts[index]?.meters
            let grams = weight.indices.contains(index) && weight[index] > 0
                ? weight[index] : plateMetadata.filamentAmounts[index]?.grams
            return (index, FilamentAmount(meters: meters, grams: grams))
        })
        self.filamentCount = measuredFilaments.isEmpty
            ? max(measuredCount, min(64, profile.filament_type?.count ?? 0), (used.last ?? -1) + 1)
            : measuredCount
        self.filamentTypes = profile.filament_type ?? []
        self.filamentColors = profile.filamentColors
    }

    static func readActivePlate(file: URL, reportedPlate: String?) throws -> ActivePlate? {
        let archive = try Archive(url: file, accessMode: .read)
        let plates = slicedPlates(in: archive)
        let plate = if let reportedPlate {
            plates.first { $0.path == reportedPlate }
        } else {
            plates.count == 1 ? plates.first : nil
        }
        guard let plate else { return nil }
        let metadata = sliceMetadata(archive: archive, platePath: plate.path)
        return readPlate(archive: archive, platePath: plate.path, metadataParts: metadata.parts)
    }

    func extractGCode(to destination: URL) throws {
        let archive = try Archive(url: file, accessMode: .read)
        guard let entry = archive[platePath], Self.isSlicedPlate(entry) else { throw CocoaError(.fileReadCorruptFile) }
        guard entry.uncompressedSize <= 160 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        _ = try archive.extract(entry, to: destination)
    }

    static func savedThumbnail(file: URL) throws -> CGImage? {
        let archive = try Archive(url: file, accessMode: .read)
        let plates = slicedPlates(in: archive)
        guard let plate = plates.first else { return nil }
        let number = plate.path.dropFirst("Metadata/plate_".count).dropLast(".gcode".count)
        let candidates = ["Metadata/plate_\(number).png", "Metadata/top_\(number).png"]
        for path in candidates {
            guard let png = readMetadata(archive, path: path),
                  let source = CGImageSourceCreateWithData(png as CFData, nil) else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 160
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return image
            }
        }
        return nil
    }

    static func completeExportMetadata(at file: URL, profiles: URL) throws {
        let archive = try Archive(url: file, accessMode: .update)
        let path = "Metadata/slice_info.config"
        let marker = #"key="printer_model_id" value="""#
        guard let entry = archive[path], let data = readMetadata(archive, path: path),
              let xml = String(data: data, encoding: .utf8) else { throw JobError.missingProfile }
        guard xml.contains(marker) else { return }

        guard let settings = readMetadata(archive, path: "Metadata/project_settings.config"),
              let model = try JSONDecoder().decode(Profile.self, from: settings).printer_model,
              model.hasPrefix("Bambu Lab "), !model.contains("/"), !model.contains("\\") else {
            throw JobError.missingProfile
        }
        let preset = profiles.appendingPathComponent("profiles/BBL/machine", isDirectory: true)
            .appendingPathComponent(model).appendingPathExtension("json")
        let modelID = try JSONDecoder().decode(PrinterModelPreset.self, from: Data(contentsOf: preset)).model_id
        guard modelID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
        else { throw JobError.missingProfile }
        let updated = Data(xml.replacingOccurrences(of: marker,
                                                   with: #"key="printer_model_id" value="\#(modelID)""#).utf8)

        // The mobile exporter leaves this field blank. The desktop exporter writes the vendor model ID.
        try archive.remove(entry)
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(updated.count),
                             compressionMethod: .deflate) { position, size in
            let start = Int(position)
            return updated.subdata(in: start..<(start + size))
        }
    }

    private struct PrinterModelPreset: Decodable {
        let model_id: String
    }

    static func isSlicedPlate(_ entry: Entry) -> Bool {
        entry.type == .file && entry.uncompressedSize > 0 &&
            entry.path.range(of: #"^Metadata/plate_[1-9][0-9]*\.gcode$"#, options: .regularExpression) != nil
    }

    static func containsSingleSlicedPlate(at file: URL) throws -> Bool {
        let archive = try Archive(url: file, accessMode: .read)
        return archive.lazy.filter(isSlicedPlate).prefix(2).count == 1
    }

    private static func slicedPlates(in archive: Archive) -> [Entry] {
        archive.filter(isSlicedPlate)
    }

    private static func readPlate(archive: Archive, platePath: String, metadataParts: [Part]) -> ActivePlate {
        let parts = metadataParts.isEmpty ? readPartBounds(archive: archive, platePath: platePath) : metadataParts
        let number = platePath.dropFirst("Metadata/plate_".count).dropLast(".gcode".count)
        let mask = readMetadata(archive, path: "Metadata/pick_\(number).png")
            .flatMap { PlateMask(png: $0, ids: Set(parts.map(\.id))) }
        let preview: Data? = if mask == nil {
            readMetadata(archive, path: "Metadata/top_\(number).png") ??
                readMetadata(archive, path: "Metadata/plate_\(number).png")
        } else {
            nil
        }
        return ActivePlate(parts: parts, mask: mask, preview: preview)
    }

    private struct SlicePlateMetadata {
        var parts: [Part] = []
        var filamentMap: [Int]?
        var usedFilaments: Set<Int> = []
        var filamentAmounts: [Int: FilamentAmount] = [:]
    }

    private static func sliceMetadata(archive: Archive, platePath: String) -> SlicePlateMetadata {
        guard let plate = Int(platePath.dropFirst("Metadata/plate_".count).dropLast(".gcode".count)),
              let xml = readMetadata(archive, path: "Metadata/slice_info.config") else { return .init() }
        let parser = XMLParser(data: xml)
        let reader = SlicePartReader()
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), var metadata = reader.plates[plate] else { return .init() }
        metadata.parts = validated(metadata.parts)
        return metadata
    }

    private static func readPartBounds(archive: Archive, platePath: String) -> [Part] {
        let jsonPath = platePath.replacingOccurrences(of: ".gcode", with: ".json")
        guard let json = readMetadata(archive, path: jsonPath),
              let data = try? JSONDecoder().decode(PlateParts.self, from: json) else { return [] }
        return validated(data.bbox_objects)
    }

    private static func readMetadata(_ archive: Archive, path: String) -> Data? {
        guard let entry = archive[path], (1...4_194_304).contains(entry.uncompressedSize) else { return nil }
        var contents = Data()
        guard (try? archive.extract(entry, consumer: { contents.append($0) })) != nil else { return nil }
        return contents
    }

    private static func validated(_ parts: [Part]) -> [Part] {
        guard (1...256).contains(parts.count), parts.allSatisfy({ (1...Int(Int32.max)).contains($0.id) }),
              Set(parts.map(\.id)).count == parts.count else { return [] }
        return parts
    }

    private final class SlicePartReader: NSObject, XMLParserDelegate {
        var plates: [Int: SlicePlateMetadata] = [:]
        private var plate: Int?
        private var current = SlicePlateMetadata()
        private var inPlate = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            if name == "plate" {
                inPlate = true
                plate = nil
                current = .init()
            } else if inPlate, name == "metadata", attributes["key"] == "index" {
                plate = attributes["value"].flatMap(Int.init)
            } else if inPlate, name == "metadata", attributes["key"] == "filament_maps",
                      let value = attributes["value"] {
                let fields = value.split(whereSeparator: { $0 == "," || $0.isWhitespace })
                let map = fields.compactMap { Int($0) }
                if !map.isEmpty && map.count == fields.count { current.filamentMap = map }
            } else if inPlate, name == "object", let id = attributes["identify_id"].flatMap(Int.init) {
                current.parts.append(Part(id: id, name: attributes["name"]))
            } else if inPlate, name == "filament", let id = attributes["id"].flatMap(Int.init), (1...64).contains(id) {
                let meters = attributes["used_m"].flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                let grams = attributes["used_g"].flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                let markedUsed = ["used_for_object", "used_for_support", "directly_used"]
                    .contains { attributes[$0] == "true" }
                if meters != nil || grams != nil || markedUsed {
                    current.usedFilaments.insert(id - 1)
                    current.filamentAmounts[id - 1] = FilamentAmount(meters: meters, grams: grams)
                }
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                    qualifiedName: String?) {
            if name == "plate" {
                if let plate { plates[plate] = current }
                inPlate = false
            }
        }
    }

    private struct Profile: Decodable {
        let printer_model: String?
        let printer_settings_id: String?
        let print_settings_id: String?
        let filament_type: [String]?
        let filamentColors: [String]
        let nozzleDiameters: [Double]
        let filamentMap: [Int]
        private enum Keys: String, CodingKey {
            case printer_model, printer_settings_id, print_settings_id, filament_type, filament_colour, filament_color, nozzle_diameter, filament_map
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            printer_model = try container.decodeIfPresent(String.self, forKey: .printer_model)
            printer_settings_id = try container.decodeIfPresent(String.self, forKey: .printer_settings_id)
            print_settings_id = try? container.decode(String.self, forKey: .print_settings_id)
            filament_type = try? container.decode([String].self, forKey: .filament_type)
            filamentColors = (try? container.decode([String].self, forKey: .filament_colour))
                ?? (try? container.decode([String].self, forKey: .filament_color)) ?? []
            let wireMap = try? container.decode([String].self, forKey: .filament_map)
            filamentMap = (try? container.decode([Int].self, forKey: .filament_map))
                ?? wireMap.flatMap { fields in
                    let map = fields.compactMap(Int.init)
                    return map.count == fields.count ? map : nil
                } ?? []
            let list = (try? container.decode([Double].self, forKey: .nozzle_diameter))
                ?? (try? container.decode([String].self, forKey: .nozzle_diameter)).flatMap { strings in
                    let sizes = strings.compactMap { Double($0) }
                    return sizes.count == strings.count ? sizes : nil
                }
            let single = (try? container.decode(Double.self, forKey: .nozzle_diameter))
                ?? (try? container.decode(String.self, forKey: .nozzle_diameter)).flatMap(Double.init)
            let numbers = list ?? single.map { [$0] } ?? []
            nozzleDiameters = numbers.allSatisfy { (0.1...2).contains($0) } ? numbers : []
        }
    }

    enum JobError: LocalizedError {
        case missingProfile, singlePlateRequired

        var errorDescription: String? {
            switch self {
            case .missingProfile: L("Dit bestand heeft geen herkenbaar Bambu-printerprofiel.")
            case .singlePlateRequired: L("Gebruik een gesliced 3MF-bestand met precies één bouwplaat.")
            }
        }
    }
}
