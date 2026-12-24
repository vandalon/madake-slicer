import CocoaMQTT
import Foundation
import Security
import SwiftUI

enum PrinterCommand: String {
    case pause, resume, stop
}

enum PrinterSpeed: Int, CaseIterable {
    case silent = 1, standard, sport, ludicrous

    var label: String {
        switch self {
        case .silent: L("Stil")
        case .standard: L("Standaard")
        case .sport: L("Sport")
        case .ludicrous: L("Maximaal")
        }
    }
}

struct AMSFilamentProfile: Identifiable {
    let id: String
    let name: String
    let type: String
    let low: Int
    let high: Int

    static let presets = [
        Self(id: "GFL99", name: "Generic PLA", type: "PLA", low: 190, high: 230),
        Self(id: "GFG99", name: "Generic PETG", type: "PETG", low: 220, high: 260),
        Self(id: "GFB99", name: "Generic ABS", type: "ABS", low: 240, high: 280),
        Self(id: "GFL00", name: "Bambu PLA Basic", type: "PLA", low: 190, high: 230),
        Self(id: "GFG02", name: "Bambu PETG HF", type: "PETG", low: 230, high: 270)
    ]
}

enum AMSDryingPreset {
    static let defaultHours = 12
    static let allowedHours = 1...24

    private struct Profile: Decodable {
        let filament_dev_ams_drying_temperature: [String]?
    }

    private static let materialFiles = [
        "PLA": "pla", "PETG": "pet", "PET": "pet", "ABS": "abs", "ASA": "asa",
        "TPU": "tpu", "PA": "pa", "PC": "pc", "PVA": "pva", "BVOH": "bvoh",
        "HIPS": "hips", "PP": "pp", "PPA": "ppa", "PPS": "pps", "PHA": "pha",
        "PCTG": "pctg", "PE": "pe", "EVA": "eva"
    ]

    private static let temperatures: [String: [String]] = materialFiles.compactMapValues { file in
        guard let url = Bundle.main.url(forResource: "fdm_filament_" + file, withExtension: "json",
                                        subdirectory: "OrcaProfiles/profiles/BBL/filament"),
              let data = try? Data(contentsOf: url),
              let profile = try? JSONDecoder().decode(Profile.self, from: data) else { return nil }
        return profile.filament_dev_ams_drying_temperature
    }

    static func temperature(for material: String, dryer: PrinterAMSReport.Unit) -> Int? {
        let type = material.uppercased().split(separator: "-").first.map(String.init) ?? ""
        guard let values = temperatures[type], values.indices.contains(dryer.dryingPresetIndex),
              let reading = Double(values[dryer.dryingPresetIndex]),
              (35...Double(dryer.maxDryingTemperature)).contains(reading) else { return nil }
        return Int(reading)
    }

    static func temperatureLimit(for dryer: PrinterAMSReport.Unit, slots: [PrinterAMSSlot],
                                 occupancy: UInt32?) -> Int? {
        guard let unit = dryer.unitID else { return nil }
        let installed = slots.filter { $0.unit == unit }
        if let occupancy {
            let positions = switch unit {
            case 0...3: Array((unit * 4)..<(unit * 4 + 4))
            case 128...131: [16 + 4 * (unit - 128)]
            default: [Int]()
            }
            guard positions.enumerated().allSatisfy({ slot, bit in
                occupancy & (1 << bit) == 0 || installed.contains { $0.slot == slot }
            }) else { return nil }
        }
        let limits = installed.compactMap { temperature(for: $0.material, dryer: dryer) }
        return limits.count == installed.count ? limits.min() : nil
    }
}

enum PrinterFan: Int, CaseIterable {
    case part = 1, auxiliary = 2, exhaust = 3, secondary = 10

    var title: String {
        switch self {
        case .part: L("Printventilator")
        case .auxiliary: L("Hulpventilator")
        case .exhaust: L("Afzuigventilator")
        case .secondary: L("Tweede hulpventilator")
        }
    }
}

struct PrinterReading: Decodable {
    let value: Double?

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        value = (try? field.decode(Double.self)) ?? (try? field.decode(String.self)).flatMap(Double.init)
    }
}

struct PrinterSwitch: Decodable {
    let value: Bool?

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        if let flag = try? field.decode(Bool.self) { value = flag }
        else if let flag = try? field.decode(Int.self), (0...1).contains(flag) { value = flag == 1 }
        else {
            switch (try? field.decode(String.self))?.lowercased() {
            case "1", "on", "true": value = true
            case "0", "off", "false": value = false
            default: value = nil
            }
        }
    }
}

@propertyWrapper
private struct ReportedPrinterSwitch: Decodable {
    let wrappedValue: PrinterSwitch?

    init(wrappedValue: PrinterSwitch?) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws { wrappedValue = try PrinterSwitch(from: decoder) }
}

private extension KeyedDecodingContainer {
    func decode(_ type: ReportedPrinterSwitch.Type, forKey key: Key) throws -> ReportedPrinterSwitch {
        guard contains(key) else { return ReportedPrinterSwitch(wrappedValue: nil) }
        return try type.init(from: superDecoder(forKey: key))
    }
}

struct PrinterAMSInfo: Decodable {
    let bits: UInt32?

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        if let integer = try? field.decode(UInt32.self) { bits = integer }
        else if let hex = try? field.decode(String.self) {
            bits = UInt32(hex.lowercased().hasPrefix("0x") ? String(hex.dropFirst(2)) : hex, radix: 16)
        } else { bits = nil }
    }
}

struct PrinterDeviceReport: Decodable {
    struct Extruder: Decodable {
        struct Tool: Decodable {
            let id: PrinterReading?
            let temp: PrinterReading?
            let snow: PrinterReading?
            let info: PrinterConfigBits?
            let hnow: PrinterReading?

            var loadedSlot: Int? {
                guard let raw = snow?.value, (0...65535).contains(raw), raw.rounded() == raw else { return nil }
                let bits = Int(raw)
                let unit = bits >> 8
                let position = bits & 255
                if (0...25).contains(unit), (0...3).contains(position) { return unit * 4 + position }
                if (128...135).contains(unit), position == 0 { return unit }
                if position == 0, PrinterAMSSlot.isExternalID(unit) { return unit }
                return nil
            }
        }
        let info: [Tool]?
        let state: PrinterConfigBits?
    }
    struct Chamber: Decodable {
        struct Info: Decodable { let temp: PrinterReading? }
        let info: Info?
    }
    struct Nozzles: Decodable {
        struct Nozzle: Decodable {
            let id: PrinterReading?
            let diameter: PrinterReading?
        }
        let info: [Nozzle]?
        let exist: PrinterConfigBits?
    }
    let extruder: Extruder?
    let ctc: Chamber?
    let nozzle: Nozzles?
}

struct PrinterTemperature {
    let current: Int
    let target: Int

    init?(_ packed: Double?) {
        guard let packed, (0...Double(UInt32.max)).contains(packed),
              packed.rounded(.towardZero) == packed else { return nil }
        let raw = UInt32(packed)
        current = Int(raw & 0xFFFF)
        target = Int(raw >> 16)
        guard (0...500).contains(current), (0...500).contains(target) else { return nil }
    }
}

enum PrinterHeater: Hashable {
    case nozzle(Int?), bed, chamber

    static func printHeadTitle(_ head: Int, model: String) -> String {
        if model == "Bambu Lab X2D" {
            return L(head == 1 ? "Links (hoofd)" : "Rechts (hulp)")
        }
        return Self.nozzle(head).title
    }

    var title: String {
        switch self {
        case .nozzle(let tool): tool.map { $0 == 1 ? L("Links") : L("Rechts") } ?? L("Nozzle")
        case .bed: L("Bouwplaat")
        case .chamber: L("Kamer")
        }
    }

    func maximum(for model: String, highVoltage: Bool? = nil) -> Int? {
        // Bambu specifications and the pinned Orca DeviceManager printer profiles.
        let limits: (nozzle: Int, bed: Int, chamber: Int?)
        switch model {
        case "Bambu Lab A1", "Bambu Lab P1P", "Bambu Lab P1S": limits = (300, 100, nil)
        case "Bambu Lab A1 mini", "Bambu Lab A2L": limits = (300, 80, nil)
        case "Bambu Lab P2S": limits = (300, 110, nil)
        case "Bambu Lab X1", "Bambu Lab X1 Carbon": limits = (300, highVoltage == false ? 120 : 110, nil)
        case "Bambu Lab X1E": limits = (320, 110, 60)
        case "Bambu Lab X2D": limits = (300, 120, 65)
        case "Bambu Lab H2C", "Bambu Lab H2D", "Bambu Lab H2D Pro", "Bambu Lab H2S": limits = (350, 120, 65)
        default: return nil
        }
        switch self {
        case .nozzle: return limits.nozzle
        case .bed: return limits.bed
        case .chamber: return limits.chamber
        }
    }

    func command(for temperature: Int) -> String {
        switch self {
        case .nozzle(let tool): "M104 S\(temperature)" + (tool.map { " T\($0)" } ?? "")
        case .bed: "M140 S\(temperature)"
        case .chamber: "M141 S\(temperature)"
        }
    }
}

struct PrinterLight: Decodable, Identifiable {
    var id: String { node }
    let node: String
    let mode: String

    var isOn: Bool { mode == "on" || mode == "flashing" }
}

struct PrinterAMSSlot: Identifiable {
    let id: Int
    let unit: Int
    let slot: Int
    let material: String
    let color: String?
    let profileID: String?
    let name: String?
    let brand: String?
    let low: Int?
    let high: Int?
    let tagUID: String?
    let trayUUID: String?
    let reportedRemaining: Int?

    private static func validTag(_ value: String?) -> String? {
        guard let value else { return nil }
        let hex = value.filter { $0 != "-" }.uppercased()
        return !hex.isEmpty && hex.allSatisfy(\.isHexDigit) && hex.contains(where: { $0 != "0" }) ? hex : nil
    }

    var remainingPercent: Int? {
        guard Self.validTag(tagUID) != nil || Self.validTag(trayUUID) != nil else { return nil }
        return reportedRemaining
    }

    func matchesSpool(_ other: Self) -> Bool {
        let tags = [Self.validTag(tagUID), Self.validTag(trayUUID)]
        let otherTags = [Self.validTag(other.tagUID), Self.validTag(other.trayUUID)]
        if (tags + otherTags).contains(where: { $0 != nil }) {
            return tags == otherTags
        }
        return material == other.material && profileID == other.profileID &&
            color?.uppercased() == other.color?.uppercased()
    }

    static let externalRight = 255
    static let externalLeft = 254
    static let singleExternal = 255
    static let legacyExternalTray = 254
    var isExternal: Bool { Self.isExternalID(id) }

    static func isExternalID(_ id: Int) -> Bool { id == externalRight || id == externalLeft }

    static func mainExternalID(for model: String) -> Int {
        model == "Bambu Lab X2D" ? externalLeft : externalRight
    }

    static func externalLocation(_ id: Int, for model: String) -> String {
        L(id == mainExternalID(for: model) ? "Externe hoofdspoel" : "Externe hulpspoel")
    }

    func filamentChangeTemperature(maximum: Int?) -> Int {
        guard let maximum, let low, let high, low >= 130, low <= high, low <= maximum else { return -1 }
        return (low + min(high, maximum)) / 2
    }

    func shortLocation(for model: String) -> String {
        if isExternal { return Self.externalLocation(id, for: model) }
        return unit >= 128 ? "HT\(unit - 127)" : "A\(unit + 1)-\(slot + 1)"
    }

    func label(for model: String) -> String {
        if isExternal { return shortLocation(for: model) }
        let location = unit >= 128 ? "AMS HT \(unit - 127)" : "AMS \(unit + 1) · \(L("Slot")) \(slot + 1)"
        return "\(location) · \(material)"
    }
}

struct PrinterAMSReport: Decodable {
    struct Unit: Decodable {
        struct Tray: Decodable {
            let id: PrinterReading?
            let tray_type: String?
            let tray_color: String?
            let tray_info_idx: String?
            let tray_id_name: String?
            let tray_sub_brands: String?
            let nozzle_temp_min: PrinterReading?
            let nozzle_temp_max: PrinterReading?
            let remain: PrinterReading?
            let tag_uid: String?
            let tray_uuid: String?
            let state: PrinterReading?
        }
        let id: String
        let tray: [Tray]?
        let dry_time: PrinterReading?
        let dry_status: PrinterReading?
        let info: PrinterAMSInfo?
        let tray_read_option: PrinterSwitch?
        let temp: PrinterReading?
        let humidity_raw: PrinterReading?
        let humidity: PrinterReading?

        var measuredTemperature: Double? {
            temp?.value.flatMap { (-20...120).contains($0) ? $0 : nil }
        }

        var relativeHumidity: Int? {
            humidity_raw?.value.flatMap { (0...100).contains($0) ? Int($0.rounded()) : nil }
        }

        var humidityLevel: Int? {
            humidity?.value.flatMap { (1...5).contains($0) ? Int($0) : nil }
        }

        func retainingReadings(from previous: Self?) -> Self {
            Self(id: id, tray: tray, dry_time: dry_time ?? previous?.dry_time,
                 dry_status: dry_status ?? previous?.dry_status, info: info ?? previous?.info,
                 tray_read_option: tray_read_option ?? previous?.tray_read_option,
                 temp: temp ?? previous?.temp, humidity_raw: humidity_raw ?? previous?.humidity_raw,
                 humidity: humidity ?? previous?.humidity)
        }


        var unitID: Int? {
            guard let value = Int(id), (0...25).contains(value) || (128...135).contains(value) else { return nil }
            return value
        }

        var dryingPresetIndex: Int { info?.bits.map { $0 & 15 } == 4 || (unitID ?? 0) >= 128 ? 1 : 0 }
        var maxDryingTemperature: Int { dryingPresetIndex == 1 ? 85 : 65 }

        var dryerState: Int? { info?.bits.map { Int(($0 >> 4) & 15) } }

        var canDry: Bool {
            switch info?.bits.map({ $0 & 15 }) {
            case 3, 4: return true
            case 1, 2: return false
            default: return dry_time != nil || dry_status != nil || unitID.map { $0 >= 128 } == true
            }
        }

        var dryingInProgress: Bool {
            [1, 2, 3].contains(dryerState ?? -1) || (dry_time?.value ?? 0) > 0
        }
    }
    let ams: [Unit]?

    let tray_exist_bits: PrinterAMSInfo?
    let tray_reading_bits: PrinterAMSInfo?
    let tray_now: PrinterReading?

    func mergedSlots(_ previous: [PrinterAMSSlot]) -> [PrinterAMSSlot] {
        let units = ams?.compactMap(\.unitID)
        var slots = Dictionary(uniqueKeysWithValues: previous.filter { units?.contains($0.unit) ?? true }
            .map { ($0.id, $0) })
        for unit in ams ?? [] {
            guard let id = unit.unitID else { continue }
            let singleSlot = id >= 128
            for tray in unit.tray ?? [] {
                guard let rawSlot = tray.id?.value, (0...3).contains(rawSlot), rawSlot.rounded() == rawSlot,
                      !singleSlot || rawSlot == 0 else { continue }
                let slot = Int(rawSlot)
                let index = singleSlot ? id : id * 4 + slot
                if tray.tray_type == "" || tray.state?.value == 8 {
                    slots[index] = nil
                    continue
                }

                var prior = slots[index]
                if let uid = tray.tag_uid, uid != prior?.tagUID { prior = nil }
                if let uuid = tray.tray_uuid, uuid != prior?.trayUUID { prior = nil }
                if let material = tray.tray_type, material != prior?.material { prior = nil }
                guard let material = tray.tray_type ?? prior?.material else { continue }
                let remaining = tray.remain.map { reading in
                    reading.value.flatMap { (0...100).contains($0) ? Int($0) : nil }
                } ?? prior?.reportedRemaining

                slots[index] = PrinterAMSSlot(
                    id: index, unit: id, slot: slot, material: material,
                    color: tray.tray_color ?? prior?.color, profileID: tray.tray_info_idx ?? prior?.profileID,
                    name: tray.tray_id_name ?? prior?.name, brand: tray.tray_sub_brands ?? prior?.brand,
                    low: tray.nozzle_temp_min?.value.flatMap { (0...400).contains($0) ? Int($0) : nil } ?? prior?.low,
                    high: tray.nozzle_temp_max?.value.flatMap { (0...400).contains($0) ? Int($0) : nil } ?? prior?.high,
                    tagUID: tray.tag_uid ?? prior?.tagUID, trayUUID: tray.tray_uuid ?? prior?.trayUUID,
                    reportedRemaining: remaining)
            }
        }
        let occupancy = tray_exist_bits?.bits
        return slots.values.filter { slot in
            guard let occupancy else { return true }
            if (0...3).contains(slot.unit) { return occupancy & (1 << slot.id) != 0 }
            if (128...131).contains(slot.unit) { return occupancy & (1 << (16 + 4 * (slot.unit - 128))) != 0 }
            return true
        }.sorted { $0.id < $1.id }
    }

}

struct PrinterCameraReport: Decodable {
    let rtsp_url: String?
    let brtc_service: String?
}

struct ActivePartJob: Equatable, Sendable {
    let title: String?
    let gcodePath: String?
    let filePath: String?
    let subtaskID: String?

    var plate: String? {
        [gcodePath, filePath].compactMap { path -> String? in
            guard let name = path?.split(separator: "/").last,
                  name.range(of: #"^plate_[1-9][0-9]*\.gcode$"#, options: .regularExpression) != nil
            else { return nil }
            return "Metadata/" + name
        }.first
    }

    var archivePaths: [String] {
        var paths: [String] = []
        func add(_ path: String) {
            guard path.utf8.count <= 512,
                  !path.contains("\\"), !path.contains("\0"),
                  !path.contains("://"), !path.split(separator: "/").contains(".."),
                  path.lowercased().hasSuffix(".3mf") else { return }
            let relative = path.hasPrefix("/sdcard/") ? String(path.dropFirst("/sdcard/".count)) :
                String(path.drop(while: { $0 == "/" }))
            guard !relative.isEmpty, !paths.contains(relative) else { return }
            paths.append(relative)
        }
        for path in [filePath, gcodePath].compactMap({ $0 }) { add(path) }
        if let basename = title?.split(separator: "/").last.map(String.init), !basename.isEmpty {
            let names = basename.lowercased().hasSuffix(".3mf") ?
                [basename] : [basename + ".gcode.3mf", basename + ".3mf"]
            for name in names {
                add("cache/" + name)
                add(name)
            }
            if basename.contains(" ") {
                for name in names {
                    let stored = name.replacingOccurrences(of: " ", with: "_")
                    add("cache/" + stored)
                    add(stored)
                }
            }
        }
        return paths
    }
}

struct PrinterStatus {
    var state: String?
    var file: String?
    var progress: Int?
    var minutesRemaining: Int?
    private var finishEstimate: Date?
    var gcodeFile: String?
    var reportedFile: String?
    var subtaskID: String?
    var skippedIDs: Set<Int> = []
    var currentLayer: Int?
    private(set) var totalLayers: Int?
    private var alertsBeforePause: [PrinterDiagnostic] = []
    private var observedPauseTransition = false
    private(set) var printStage: Int?
    private(set) var controlJobID: UUID?
    private var nextJob: ActivePartJob?

    var activePartJob: ActivePartJob? {
        guard isPrinting || isPaused else { return nil }
        return ActivePartJob(title: file, gcodePath: gcodeFile, filePath: reportedFile, subtaskID: subtaskID)
    }
    private var printError: UInt32?
    private var motionError: UInt32?
    private var hmsDiagnostics: [PrinterDiagnostic] = []
    private var resumedErrorIDs: Set<String> = []
    private(set) var dismissedDiagnostics: [String: PrinterDiagnostic]
    private(set) var lastClearedDiagnostic: PrinterDiagnostic?

    init(dismissedDiagnostics: [String: PrinterDiagnostic] = [:]) {
        self.dismissedDiagnostics = dismissedDiagnostics
    }

    func isDismissed(_ issue: PrinterDiagnostic) -> Bool {
        guard let dismissed = dismissedDiagnostics[issue.id] else { return false }
        return dismissed.eventTimestamp == issue.eventTimestamp
    }

    func showsDiagnostic(_ issue: PrinterDiagnostic, historical: Bool = false) -> Bool {
        guard !isDismissed(issue) else { return false }
        guard issue.isForeignObjectAlert, detection(.foreignObjects)?.enabled == false else { return true }
        if historical { return false }
        // Keep job faults and paused-print diagnostics visible. Preparing alone does not establish a fault.
        return !issue.isHMS || isPaused
    }

    mutating func dismissDiagnostic(_ issue: PrinterDiagnostic) {
        if reportedDiagnostics.contains(where: {
            $0.id == issue.id && $0.eventTimestamp == issue.eventTimestamp
        }) {
            dismissedDiagnostics[issue.id] = issue
        } else if lastClearedDiagnostic?.id == issue.id {
            lastClearedDiagnostic = nil
        }
    }

    var diagnostics: [PrinterDiagnostic] {
        reportedDiagnostics.filter { !resumedErrorIDs.contains($0.id) }
    }

    func unconfirmedDiagnostics(deviceType: String) -> [PrinterDiagnostic] {
        reportedDiagnostics.filter { issue in
            // The X2D can retain this HMS entry while both print-error fields are clear.
            issue.isCommandVerificationFailure || resumedErrorIDs.contains(issue.id) ||
                (deviceType == "20P" && issue.code == "050001000002000B" &&
                 isPrinting && printError == 0 && motionError == 0)
        }
    }

    func resumedAfter(_ issue: PrinterDiagnostic) -> Bool {
        resumedErrorIDs.contains(issue.id)
    }

    private var printDiagnostic: PrinterDiagnostic? {
        [printError, motionError].compactMap { $0 }.first { $0 != 0 }
            .map { PrinterDiagnostic(printError: $0) }
    }

    var printFault: PrinterDiagnostic? {
        guard let issue = printDiagnostic, issue.severity == .error else { return nil }
        return issue
    }

    var printWasCanceled: Bool { state == "FAILED" && printDiagnostic?.isPrintCancellation == true }
    var filamentPrompt: PrinterFilamentPrompt? { printDiagnostic?.filamentPrompt }

    var reportedDiagnostics: [PrinterDiagnostic] {
        var issues = hmsDiagnostics.sorted { $0.severity.rawValue < $1.severity.rawValue }
        if let printDiagnostic, !printDiagnostic.isPrintCancellation { issues.insert(printDiagnostic, at: 0) }
        var seen = Set<String>()
        return issues.filter { seen.insert($0.id).inserted }
    }

    var nozzle: Double?
    var bed: Double?
    var chamber: Double?
    var speed: PrinterSpeed?
    var lights: [PrinterLight] = []
    var fans: [PrinterFan: Int] = [:]
    var targets: [PrinterHeater: Int] = [:]
    var toolTemperatures: [Int: PrinterTemperature] = [:]
    var nozzleDiameter: Double?
    private var mountedNozzleIDs: [Int: Int] = [:]
    private var nozzleSizesByID: [Int: Double] = [:]
    var toolNozzleDiameters: [Int: Double] {
        mountedNozzleIDs.compactMapValues { nozzleSizesByID[$0] }
    }
    var amsUnits: [PrinterAMSReport.Unit] = []
    var options: [PrinterSetting: Bool] = [:]
    private var capabilities: UInt64?
    private var configuration: UInt64?
    private var legacyFlags: UInt64?
    private var cameraConfiguration: UInt64?
    private var additionalCapabilities: UInt64?
    private var reportedBedLimit: Int?

    func temperatureLimit(_ heater: PrinterHeater, model: String) -> Int? {
        let packedVoltage = configuration == nil ? nil : capabilities.map { $0 & (1 << 2) != 0 }
        let highVoltage = packedVoltage ?? legacyFlags.map { $0 & (1 << 3) != 0 }
        guard let maximum = heater.maximum(for: model, highVoltage: highVoltage) else { return nil }
        if heater == .bed, let reportedBedLimit { return min(maximum, reportedBedLimit) }
        return maximum
    }

    func settingValue(_ setting: PrinterSetting, model: String) -> Bool? {
        if setting == .tangleDetection { return filamentTangleProtection }
        if let explicit = options[setting] { return explicit }
        switch setting {
        case .sound:
            if let capabilities, let configuration {
                return capabilities & (1 << 8) != 0 ? configuration & (1 << 22) != 0 : nil
            }
            guard let legacyFlags, legacyFlags & (1 << 18) != 0 else { return nil }
            return legacyFlags & (1 << 17) != 0
        case .filamentBackup:
            guard !amsUnits.isEmpty else { return nil }
            if let configuration { return configuration & (1 << 18) != 0 }
            return legacyFlags.map { $0 & (1 << 10) != 0 }
        case .recovery:
            guard PrinterHeater.bed.maximum(for: model) != nil else { return nil }
            if let configuration { return configuration & (1 << 16) != 0 }
            guard model != "Bambu Lab X1", model != "Bambu Lab X1 Carbon" else { return nil }
            return legacyFlags.map { $0 & (1 << 4) != 0 }
        case .tangleDetection: return nil
        }
    }

    func detection(_ feature: PrinterDetection) -> PrinterDetection.Reading? {
        let support = feature.usesAdditionalCapabilities ? additionalCapabilities : capabilities
        guard let support, support & (1 << feature.capabilityBit) != 0,
              let cameraConfiguration else { return nil }
        let bits = cameraConfiguration >> feature.configurationBit
        let sensitivity = feature.usesAdditionalCapabilities
            ? nil : PrinterDetection.Sensitivity(rawValue: Int((bits >> 1) & 3))
        return .init(enabled: bits & 1 != 0, sensitivity: sensitivity)
    }

    var doorCheck: PrinterDoorCheck? {
        guard let capabilities, capabilities & (1 << 12) != 0, let configuration else { return nil }
        return .init(rawValue: Int((configuration >> 20) & 3))
    }

    var filamentTangleProtection: Bool? {
        if let capabilities, capabilities & (1 << 9) != 0, let configuration {
            return configuration & (1 << 23) != 0
        }
        if let legacyFlags, legacyFlags & (1 << 19) != 0 {
            return legacyFlags & (1 << 20) != 0
        }
        return options[.tangleDetection]
    }

    var idleHeatingProtection: Bool? {
        guard let capabilities, capabilities & (1 << 62) != 0, let configuration else { return nil }
        return (configuration >> 32) & 3 != 0
    }

    var smartNozzleClumpingMode: Int? {
        guard let additionalCapabilities, additionalCapabilities & (1 << 15) != 0,
              let configuration else { return nil }
        let mode = Int((configuration >> 43) & 3)
        return mode <= 2 ? mode : nil
    }
    var amsSlots: [PrinterAMSSlot] = []
    var amsOccupancy: UInt32?
    var hasAMS: Bool { !amsUnits.isEmpty || !amsSlots.isEmpty }
    private(set) var currentLegacySlot: Int?
    private(set) var loadedSlotsByTool: [Int: Int] = [:]
    private(set) var hasPerToolSlotReport = false
    private var filamentPresentByTool: [Int: Bool] = [:]
    private var legacyFilamentPresent: Bool?
    private var packedExtruderBusy = false
    private var amsActivity: Int?
    private var amsReadingTrays = false
    private var amsProtocolFlags: UInt64?
    private var accessoryFlags: UInt64?
    private var newProtocol = false

    var usesNewFilamentProtocol: Bool {
        newProtocol || hasPerToolSlotReport || (amsProtocolFlags ?? 0) & (1 << 9) != 0
    }

    var hasFilamentTrackSwitch: Bool { (accessoryFlags ?? 0) & (1 << 29) != 0 }

    var filamentTrackSwitchReady: Bool {
        hasFilamentTrackSwitch && amsUnits.allSatisfy { unit in
            guard let bits = unit.info?.bits else { return false }
            return (bits >> 8) & 15 == 14 && [0, 1].contains((bits >> 24) & 15)
        }
    }

    func amsUnit(_ unit: Int, canFeedTool tool: Int) -> Bool {
        guard let bits = amsUnits.first(where: { $0.unitID == unit })?.info?.bits else { return true }
        let boundTool = Int((bits >> 8) & 15)
        if boundTool == 14 {
            return hasFilamentTrackSwitch && [0, 1].contains((bits >> 24) & 15)
        }
        return boundTool == tool
    }

    var isChangingFilament: Bool {
        packedExtruderBusy || [1, 2, 4, 7, 16].contains(amsActivity ?? 0)
    }

    var isLoadingOrScanningFilament: Bool {
        packedExtruderBusy || amsActivity == 0x01 || amsActivity == 0x02 || amsReadingTrays
    }

    func filamentInTool(_ tool: Int) -> Int? {
        filamentPresentByTool[tool] == false ? nil : loadedSlotsByTool[tool]
    }

    var currentFilamentSlot: Int? {
        if legacyFilamentPresent == false { return nil }
        if let currentLegacySlot { return currentLegacySlot }
        // Older single-extruder printers can report only the filament sensor with no AMS.
        return legacyFilamentPresent == true && amsUnits.isEmpty &&
            externalSpools.contains(where: { $0.id == PrinterAMSSlot.singleExternal })
            ? PrinterAMSSlot.singleExternal : nil
    }

    var loadedSpoolIDs: Set<Int> {
        if hasPerToolSlotReport { return Set(loadedSlotsByTool.keys.compactMap(filamentInTool)) }
        return currentFilamentSlot.map { [$0] } ?? []
    }

    var loadedFilamentSlots: Set<Int> {
        if hasPerToolSlotReport { return Set(loadedSlotsByTool.values) }
        return currentLegacySlot.map { [$0] } ?? []
    }
    var externalSpools: [PrinterAMSSlot] = []
    var rtspDisabled = false
    var brtcEnabled = false
    var updatedAt = Date.distantPast

    var stateLabel: String {
        switch state?.uppercased() {
        case "IDLE", "READY": L("Gereed")
        case "RUNNING": L("Print bezig")
        case "PREPARE": L("Voorbereiden")
        case "PAUSE": L("Gepauzeerd")
        case "FINISH": L("Afgerond")
        case "FAILED" where printWasCanceled: L("Print gestopt")
        case "FAILED": L(isReadyForNewJob ? "Gereed · vorige print mislukt" : "Mislukt")
        case .some(let state): state
        case nil: L("Status onbekend")
        }
    }

    var activityLabel: String {
        guard isPrinting || state?.uppercased() == "PREPARE" else { return stateLabel }
        return Self.activity(forStage: printStage) ?? stateLabel
    }

    var layerLabel: String? {
        guard isPrinting || isPaused, let layer = currentLayer, layer > 0 else { return nil }
        if let totalLayers, totalLayers >= layer {
            return String(format: L("Laag %@ / %@"), String(layer), String(totalLayers))
        }
        return String(format: L("Laag %@"), String(layer))
    }

    var estimatedFinish: Date? {
        isPrinting ? finishEstimate : nil
    }

    var estimatedFinishLabel: String? {
        guard let estimatedFinish else { return nil }
        let day: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(estimatedFinish) ? .omitted : .abbreviated
        return String(format: L("Verwacht klaar %@"), estimatedFinish.formatted(date: day, time: .shortened))
    }

    func pauseReason(deviceType: String) -> String? {
        guard isPaused else { return nil }
        let eligible = diagnostics.filter { issue in
            !issue.isCommandVerificationFailure && (!issue.isHMS ||
                (observedPauseTransition && issue.severity != .information && !alertsBeforePause.contains(issue)))
        }
        return filamentPrompt?.message ?? eligible.lazy.compactMap { $0.message(deviceType: deviceType) }.first
    }

    static func activity(forStage stage: Int?) -> String? {
        switch stage {
        case 1, 40, 47, 48: return L("Bouwplaat nivelleren")
        case 2: return L("Bouwplaat opwarmen")
        case 3: return L("Trillingen kalibreren")
        case 4: return L("Filament wisselen")
        case 7: return L("Nozzle opwarmen")
        case 8, 19: return L("Flow kalibreren")
        case 9: return L("Bouwplaat scannen")
        case 10: return L("Eerste laag inspecteren")
        case 13: return L("Printkop naar beginpositie")
        case 14: return L("Nozzle reinigen")
        case 22: return L("Filament ontladen")
        case 24: return L("Filament laden")
        default: return nil
        }
    }

    var isPrinting: Bool { state?.uppercased() == "RUNNING" }
    var isPaused: Bool { state?.uppercased() == "PAUSE" }
    var isPreparing: Bool { state == "PREPARE" || state == "SLICING" }
    var isPrintInProgress: Bool { isPrinting || isPaused || isPreparing }
    var isReadyForNewJob: Bool {
        switch state?.uppercased() {
        case "IDLE", "READY", "FINISH":
            return true
        case "FAILED":
            // FAILED is the previous job's terminal result. Its stage and faults can remain
            // in the report while the printer shows the notification.
            return !isChangingFilament
        default:
            return false
        }
    }

    mutating func apply(_ report: PrinterReport) {
        let nextState = report.state.flatMap { value -> String? in
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return normalized.isEmpty ? nil : normalized
        }
        let previousState = state?.uppercased()
        let beginPause = nextState == "PAUSE" && previousState != "PAUSE"
        let previouslyReported = beginPause ? reportedDiagnostics : []
        let wasInProgress = isPrintInProgress
        let currentID = subtaskID.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
        let reportedID = report.subtaskID.flatMap { $0 == "0" || $0.isEmpty ? nil : $0 }
        let changedName = [ (file, report.file), (reportedFile, report.reportedFile) ].contains { old, new in
            guard let old, !old.isEmpty, let new, !new.isEmpty else { return false }
            return old != new
        }
        let replacedJob = if let currentID, let reportedID {
            currentID != reportedID
        } else {
            changedName
        }
        if let nextState { state = nextState }
        let changedJob = isPrintInProgress && (!wasInProgress || replacedJob)
        let identityArrivedEarly = !isPrintInProgress && nextState == nil
        let newTitle = report.file.flatMap { $0.isEmpty ? nil : $0 }
        let newPath = report.reportedFile.flatMap { $0.isEmpty ? nil : $0 }
        let newGCode = report.gcodeFile.flatMap { $0.isEmpty ? nil : $0 }
        let staged = !wasInProgress ? nextJob : nil
        let matchesStagedTitle = newTitle == nil || staged?.title == nil || staged?.title == newTitle
        let matchesStagedPath = newPath == nil || staged?.filePath == nil || staged?.filePath == newPath
        let matchesStagedID = reportedID == nil || staged?.subtaskID == nil || staged?.subtaskID == reportedID
        let matching = matchesStagedTitle && matchesStagedPath && matchesStagedID ? staged : nil
        if identityArrivedEarly,
           replacedJob || previousState == nil || staged != nil ||
            (file?.isEmpty != false && newTitle != nil) || (reportedFile?.isEmpty != false && newPath != nil) {
            nextJob = ActivePartJob(title: newTitle ?? matching?.title,
                                    gcodePath: newGCode ?? matching?.gcodePath,
                                    filePath: newPath ?? matching?.filePath,
                                    subtaskID: reportedID ?? matching?.subtaskID)
        }
        let failedBeforeActive = nextState == "FAILED" && !wasInProgress &&
            (previousState != "FAILED" || replacedJob)
        if changedJob || failedBeforeActive {
            controlJobID = changedJob ? UUID() : nil
            file = matching?.title
            gcodeFile = matching?.gcodePath
            reportedFile = matching?.filePath
            subtaskID = matching?.subtaskID
            nextJob = nil
            skippedIDs = []
            currentLayer = nil
            totalLayers = nil
            progress = nil
            minutesRemaining = nil
            finishEstimate = nil
            printError = nil
            motionError = nil
            resumedErrorIDs.removeAll()
        } else if !isPrintInProgress {
            controlJobID = nil
            if let nextState, wasInProgress || nextState != previousState || replacedJob {
                nextJob = nil
            }
        }
        if beginPause || (changedJob && isPaused) {
            alertsBeforePause = previouslyReported.filter(\.isHMS)
            observedPauseTransition = previousState != nil
        } else if !isPaused {
            alertsBeforePause = []
            observedPauseTransition = false
        }
        let updatesDiagnostics = report.isFullStatus || report.printError?.value != nil ||
            report.motionError?.value != nil || report.hms?.diagnostics != nil
        let previousDiagnostics = updatesDiagnostics && !changedJob ? reportedDiagnostics : []
        let errorsBeforeResume = !changedJob && previousState == "PAUSE" && nextState == "RUNNING"
            ? reportedDiagnostics.filter { $0.severity == .error }.map(\.id) : []
        if previousState != "PAUSE", nextState == "PAUSE" {
            resumedErrorIDs.removeAll()
        }
        let newPause = previousState != nil && previousState != "PAUSE" && nextState == "PAUSE"
        let stage = report.printStage?.value.flatMap { Int(exactly: $0) }
        if stage != nil || report.isFullStatus || changedJob || (nextState != nil && nextState != previousState) {
            printStage = stage
        }
        if !identityArrivedEarly {
            if let file = report.file { self.file = file }
            if let gcodeFile = report.gcodeFile { self.gcodeFile = gcodeFile }
            if let reportedFile = report.reportedFile { self.reportedFile = reportedFile }
            if let reportedID { subtaskID = reportedID }
        }
        if report.isFullStatus {
            printError = report.printError?.value
            motionError = report.motionError?.value
            hmsDiagnostics = report.hms?.diagnostics ?? []
        } else {
            if let code = report.printError?.value { printError = code }
            if let code = report.motionError?.value { motionError = code }
            if let issues = report.hms?.diagnostics { hmsDiagnostics = issues }
        }
        if !errorsBeforeResume.isEmpty || !resumedErrorIDs.isEmpty {
            resumedErrorIDs.formUnion(errorsBeforeResume)
            let previousEvents = Dictionary(uniqueKeysWithValues: previousDiagnostics.compactMap { issue in
                issue.eventTimestamp.map { (issue.id, $0) }
            })
            let retained = reportedDiagnostics.filter { issue in
                guard issue.severity == .error else { return false }
                guard let previous = previousEvents[issue.id], let current = issue.eventTimestamp else { return true }
                return previous == current
            }
            resumedErrorIDs.formIntersection(retained.map(\.id))
        }
        if updatesDiagnostics {
            let current = reportedDiagnostics
            let currentIDs = Set(current.map(\.id))
            if let cleared = previousDiagnostics.first(where: { !currentIDs.contains($0.id) && !isDismissed($0) }) {
                lastClearedDiagnostic = cleared
            } else if let lastClearedDiagnostic, currentIDs.contains(lastClearedDiagnostic.id) {
                self.lastClearedDiagnostic = nil
            }
            let currentByID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
            dismissedDiagnostics = dismissedDiagnostics.filter { id, dismissed in
                if let issue = currentByID[id] {
                    return dismissed.eventTimestamp == issue.eventTimestamp
                }
                // Omitted fields on reconnect do not establish that the printer cleared a message.
                if dismissed.isHMS {
                    return dismissed.eventTimestamp != nil || report.hms?.diagnostics == nil
                }
                return report.printError?.value == nil && report.motionError?.value == nil
            }
        }
        if newPause || changedJob {
            dismissedDiagnostics = dismissedDiagnostics.filter { _, issue in
                issue.isHMS && (issue.severity != .error || (!newPause && issue.eventTimestamp != nil))
            }
        }
        if let skippedIDs = report.skippedIDs { self.skippedIDs = Set(skippedIDs) }
        if let layer = report.currentLayer { self.currentLayer = layer }
        if let count = report.totalLayerCount?.value.flatMap(Int.init(exactly:)) {
            totalLayers = count > 0 ? count : nil
        }
        if let progress = report.progress { self.progress = min(100, max(0, progress)) }
        if let minutes = report.minutesRemaining {
            let remaining = max(0, min(minutes, 525_600))
            let changed = remaining != minutesRemaining
            minutesRemaining = remaining
            if remaining == 0 {
                finishEstimate = nil
            } else {
                let now = Date()
                let candidate = now.addingTimeInterval(Double(remaining) * 60)
                // The printer rounds to minutes. Keep the deadline stable between reports.
                let drift = finishEstimate.map { abs(candidate.timeIntervalSince($0)) } ?? .infinity
                if changedJob || previousState != state || drift >= (changed ? 60 : 120) {
                    finishEstimate = candidate
                }
            }
        } else if isPrinting, previousState != "RUNNING", let remaining = minutesRemaining, remaining > 0 {
            finishEstimate = Date().addingTimeInterval(Double(remaining) * 60)
        }
        if let nozzle = report.nozzle { self.nozzle = nozzle }
        if let bed = report.bed { self.bed = bed }
        if let chamber = report.chamber { self.chamber = chamber }
        if let speedLevel = report.speedLevel { speed = PrinterSpeed(rawValue: speedLevel) }
        if let lights = report.lights {
            for light in lights where ["chamber_light", "work_light"].contains(light.node) {
                self.lights.removeAll { $0.node == light.node }
                self.lights.append(light)
            }
        }
        if report.isFullStatus { fans.removeAll(keepingCapacity: true) }
        for (fan, reading) in report.fanReadings {
            fans[fan] = reading.value.flatMap { (0...15).contains($0) ? Int(($0 * 100 / 15).rounded()) : nil }
        }
        for (heater, reading) in report.heaterReadings {
            targets[heater] = reading.value.flatMap { (0...500).contains($0) ? Int($0) : nil }
        }
        if let bits = report.device?.extruder?.state?.value {
            packedExtruderBusy = bits & (1 << 19) != 0
        }
        if let raw = report.amsStatus?.value, (0...65535).contains(raw) {
            amsActivity = Int(raw) >> 8
        }
        if let bits = report.ams?.tray_reading_bits?.bits {
            amsReadingTrays = bits != 0
        } else if report.isFullStatus {
            amsReadingTrays = false
        }
        if let reading = report.filamentSensor?.value { legacyFilamentPresent = reading != 0 }
        if let bits = report.amsProtocolFlags?.value { amsProtocolFlags = bits }
        if let bits = report.accessories?.value { accessoryFlags = bits }
        if report.configuration != nil && report.capabilities != nil &&
            report.accessories != nil && report.deviceStatus != nil {
            newProtocol = true
        }
        if report.isFullStatus {
            nozzleDiameter = nil
            mountedNozzleIDs.removeAll(keepingCapacity: true)
            nozzleSizesByID.removeAll(keepingCapacity: true)
        }
        for nozzle in report.device?.nozzle?.info ?? [] {
            // IDs 0x10 and up describe rack positions, not mounted nozzles.
            guard let raw = nozzle.id?.value, let id = Int(exactly: raw), (0...15).contains(id),
                  let reading = nozzle.diameter else { continue }
            nozzleSizesByID[id] = reading.value.flatMap { (0.1...2).contains($0) ? $0 : nil }
        }
        if let exists = report.device?.nozzle?.exist?.value {
            nozzleSizesByID = nozzleSizesByID.filter { exists & (UInt64(1) << $0.key) != 0 }
        }
        for tool in report.device?.extruder?.info ?? [] {
            guard let id = tool.id?.value, id == 0 || id == 1 else { continue }
            if let temperature = PrinterTemperature(tool.temp?.value) {
                toolTemperatures[Int(id)] = temperature
            }
            if let reading = tool.hnow {
                mountedNozzleIDs[Int(id)] = reading.value.flatMap { Int(exactly: $0) }
                    .flatMap { (0...15).contains($0) ? $0 : nil }
            }
            if let info = tool.info?.value, info & 8 == 0 { mountedNozzleIDs[Int(id)] = nil }
            if let bits = tool.info?.value { filamentPresentByTool[Int(id)] = bits & 2 != 0 }
            if tool.snow?.value != nil {
                hasPerToolSlotReport = true
                loadedSlotsByTool[Int(id)] = tool.loadedSlot
            }
        }
        if let reading = report.nozzleDiameter {
            nozzleDiameter = reading.value.flatMap { (0.1...2).contains($0) ? $0 : nil }
        }
        if let raw = report.ams?.tray_now?.value, raw.rounded() == raw {
            if raw == Double(PrinterAMSSlot.legacyExternalTray) {
                currentLegacySlot = PrinterAMSSlot.singleExternal
            } else {
                currentLegacySlot = (0...103).contains(raw) || (128...135).contains(raw) ? Int(raw) : nil
            }
        }
        if let temperature = PrinterTemperature(report.device?.ctc?.info?.temp?.value) {
            chamber = Double(temperature.current)
            targets[.chamber] = temperature.target
        }
        if let units = report.ams?.ams {
            let previous = amsUnits
            amsUnits = units.filter { $0.unitID != nil }.map { unit in
                unit.retainingReadings(from: previous.first { $0.unitID == unit.unitID })
            }
        }
        if let ams = report.ams {
            if let occupancy = ams.tray_exist_bits?.bits { amsOccupancy = occupancy }
            amsSlots = ams.mergedSlots(amsSlots)
        }
        if let external = report.externalSlots {
            externalSpools = external
        }

        if report.isFullStatus { options.removeAll(keepingCapacity: true) }
        for (setting, value) in report.optionReadings { options[setting] = value }
        if let rtsp = report.ipcam?.rtsp_url { rtspDisabled = rtsp.lowercased() == "disable" }
        if let brtc = report.ipcam?.brtc_service { brtcEnabled = brtc == "enable" }
        if let bits = report.capabilities?.value { capabilities = bits }
        if let bits = report.configuration?.value { configuration = bits }
        if let limit = report.bedTemperatureLimit?.value.flatMap(Int.init(exactly:)), (1...150).contains(limit) {
            reportedBedLimit = limit
        }
        if let bits = report.legacyFlags?.value { legacyFlags = bits }
        if let bits = report.cameraSettings?.cfg?.value { cameraConfiguration = bits }
        if let bits = report.additionalCapabilities?.value { additionalCapabilities = bits }
        if nextState != nil { updatedAt = Date() }
    }
}

enum PrinterDetection: String, CaseIterable, Identifiable {
    case spaghetti = "spaghetti_detector"
    case purgeBuildup = "pileup_detector"
    case nozzleClumping = "clump_detector"
    case airPrinting = "airprint_detector"
    case plateAlignment = "plate_offset_switch"
    case foreignObjects = "fod_check"
    case modelMovement = "model_movement_check"

    var id: Self { self }

    var title: String {
        switch self {
        case .spaghetti: L("Spaghettidetectie")
        case .purgeBuildup: L("Ophoping in de afvalgoot")
        case .nozzleClumping: L("Filamentophoping bij de nozzle")
        case .airPrinting: L("Printen zonder extrusie")
        case .plateAlignment: L("Positie van de bouwplaat")
        case .foreignObjects: L("Vreemde voorwerpen op de bouwplaat")
        case .modelMovement: L("Verplaatsing van het printobject")
        }
    }

    var capabilityBit: Int {
        switch self {
        case .spaghetti: 42
        case .purgeBuildup: 43
        case .nozzleClumping: 44
        case .airPrinting: 45
        case .plateAlignment: 2
        case .foreignObjects: 13
        case .modelMovement: 14
        }
    }

    var configurationBit: Int {
        switch self {
        case .spaghetti: 7
        case .purgeBuildup: 10
        case .nozzleClumping: 13
        case .airPrinting: 16
        case .plateAlignment: 20
        case .foreignObjects: 21
        case .modelMovement: 22
        }
    }

    var usesAdditionalCapabilities: Bool {
        switch self {
        case .plateAlignment, .foreignObjects, .modelMovement: true
        default: false
        }
    }

    enum Sensitivity: Int, CaseIterable, Identifiable {
        case low, medium, high
        var id: Self { self }

        var wireValue: String {
            switch self {
            case .low: "low"
            case .medium: "medium"
            case .high: "high"
            }
        }

        var title: String {
            switch self {
            case .low: L("Laag")
            case .medium: L("Normaal")
            case .high: L("Hoog")
            }
        }
    }

    struct Reading {
        let enabled: Bool
        let sensitivity: Sensitivity?
    }
}

enum PrinterDoorCheck: Int, CaseIterable, Identifiable {
    case off, warning, pause
    var id: Self { self }

    var title: String {
        switch self {
        case .off: L("Uit")
        case .warning: L("Waarschuwing")
        case .pause: L("Print pauzeren")
        }
    }
}

struct PrinterConfigBits: Decodable {
    let value: UInt64?

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        if let integer = try? field.decode(UInt64.self) {
            value = integer
        } else if let raw = try? field.decode(String.self) {
            let hex = raw.lowercased()
            let digits = hex.hasPrefix("0x") ? hex.dropFirst(2) : hex[...]
            value = digits.allSatisfy(\.isHexDigit) ? UInt64(digits.suffix(16), radix: 16) : nil
        } else {
            value = nil
        }
    }
}

struct PrinterReport: Decodable {
    struct CameraSettings: Decodable { let cfg: PrinterConfigBits? }

    struct CommandReason: Decodable {
        let text: String?

        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            let reason = (try? field.decode(String.self)) ?? (try? field.decode(Int.self)).map(String.init)
            let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            text = trimmed.isEmpty ? nil : String(trimmed.prefix(300))
        }
    }

    let cameraSettings: CameraSettings?
    let capabilities: PrinterConfigBits?
    let configuration: PrinterConfigBits?
    let bedTemperatureLimit: PrinterReading?
    let legacyFlags: PrinterConfigBits?
    let additionalCapabilities: PrinterConfigBits?
    let command: String?
    let statusMessageType: PrinterDiagnosticWord?
    private let commandSequence: CommandReason?
    var sequenceID: String? { commandSequence?.text }
    let result: String?
    let commandReason: CommandReason?
    let errorNumber: PrinterReading?
    let amsStatus: PrinterReading?
    let filamentSensor: PrinterReading?
    let amsProtocolFlags: PrinterConfigBits?
    let accessories: PrinterConfigBits?
    let deviceStatus: PrinterConfigBits?
    let printError: PrinterDiagnosticWord?
    let motionError: PrinterDiagnosticWord?
    let hms: PrinterHMSReport?
    let state: String?
    let file: String?
    let gcodeFile: String?
    let reportedFile: String?
    private let reportedSubtask: CommandReason?
    var subtaskID: String? { reportedSubtask?.text }
    let skippedIDs: [Int]?
    let currentLayer: Int?
    let totalLayerCount: PrinterReading?
    let printStage: PrinterReading?
    let progress: Int?
    let minutesRemaining: Int?
    let nozzle: Double?
    let nozzleDiameter: PrinterReading?
    let bed: Double?
    let chamber: Double?
    let speedLevel: Int?
    let lights: [PrinterLight]?
    let externalTray: PrinterAMSReport.Unit.Tray?
    let virtualTrays: [PrinterAMSReport.Unit.Tray]?

    var externalSlots: [PrinterAMSSlot]? {
        typealias Slot = PrinterAMSSlot
        let entries: [(Int, PrinterAMSReport.Unit.Tray)]
        if let virtualTrays {
            entries = virtualTrays.compactMap { tray in
                guard let reading = tray.id?.value, let raw = Int(exactly: reading),
                      (0...0xffff).contains(raw) else { return nil }
                let id = raw > 0xff && raw & 0xff == 0 ? raw >> 8 : raw
                return Slot.isExternalID(id) ? (id, tray) : nil
            }
        } else if let externalTray {
            entries = [(Slot.singleExternal, externalTray)]
        } else {
            return nil
        }

        var spools: [Int: PrinterAMSSlot] = [:]
        for (id, tray) in entries {
            spools[id] = Slot(id: id, unit: id, slot: 0, material: tray.tray_type ?? "",
                              color: tray.tray_color, profileID: tray.tray_info_idx, name: tray.tray_id_name,
                              brand: tray.tray_sub_brands,
                              low: tray.nozzle_temp_min?.value.flatMap { (0...400).contains($0) ? Int($0) : nil },
                              high: tray.nozzle_temp_max?.value.flatMap { (0...400).contains($0) ? Int($0) : nil },
                              tagUID: nil, trayUUID: nil, reportedRemaining: nil)
        }
        return spools.values.sorted { $0.id > $1.id }
    }

    let ams: PrinterAMSReport?
    let ipcam: PrinterCameraReport?
    let device: PrinterDeviceReport?

    let partFan: PrinterReading?
    let auxFan: PrinterReading?
    let exhaustFan: PrinterReading?
    let secondaryFan: PrinterReading?
    let nozzleTarget: PrinterReading?
    let bedTarget: PrinterReading?
    let chamberTarget: PrinterReading?
    @ReportedPrinterSwitch private var refill: PrinterSwitch?
    @ReportedPrinterSwitch private var recovery: PrinterSwitch?
    @ReportedPrinterSwitch private var sound: PrinterSwitch?
    @ReportedPrinterSwitch private var tangle: PrinterSwitch?

    var optionReadings: [(PrinterSetting, Bool?)] {
        let readings: [(PrinterSetting, PrinterSwitch?)] = [
            (.filamentBackup, refill), (.recovery, recovery), (.sound, sound), (.tangleDetection, tangle)
        ]
        return readings.compactMap { setting, reading in reading.map { (setting, $0.value) } }
    }

    var fanReadings: [(PrinterFan, PrinterReading)] {
        [(.part, partFan), (.auxiliary, auxFan), (.exhaust, exhaustFan), (.secondary, secondaryFan)]
            .compactMap { fan, reading in reading.map { (fan, $0) } }
    }

    var heaterReadings: [(PrinterHeater, PrinterReading)] {
        [(.nozzle(nil), nozzleTarget), (.bed, bedTarget), (.chamber, chamberTarget)]
            .compactMap { heater, reading in reading.map { (heater, $0) } }
    }

    enum CodingKeys: String, CodingKey {
        case command, result, ams, ipcam, device, hms
        case commandReason = "reason", errorNumber = "errno"
        case amsStatus = "ams_status", filamentSensor = "hw_switch_state"
        case amsProtocolFlags = "flag3", accessories = "aux", deviceStatus = "stat"
        case statusMessageType = "msg"
        case printError = "print_error", motionError = "mc_print_error_code"
        case commandSequence = "sequence_id"
        case state = "gcode_state"
        case file = "subtask_name"
        case gcodeFile = "gcode_file", reportedFile = "file", reportedSubtask = "subtask_id"
        case skippedIDs = "s_objs", currentLayer = "layer_num"
        case totalLayerCount = "total_layer_num"
        case printStage = "stg_cur"
        case progress = "mc_percent"
        case minutesRemaining = "mc_remaining_time"
        case nozzle = "nozzle_temper"
        case nozzleDiameter = "nozzle_diameter"
        case bed = "bed_temper"
        case chamber = "chamber_temper"
        case speedLevel = "spd_lvl"
        case lights = "lights_report"
        case partFan = "cooling_fan_speed", auxFan = "big_fan1_speed", exhaustFan = "big_fan2_speed"
        case secondaryFan = "secondary_aux_fan_speed"
        case nozzleTarget = "nozzle_target_temper", bedTarget = "bed_target_temper"
        case chamberTarget = "chamber_target_temper"
        case refill = "auto_switch_filament", recovery = "auto_recovery"
        case sound = "sound_enable", tangle = "filament_tangle_detect"
        case cameraSettings = "xcam", capabilities = "fun", configuration = "cfg"
        case bedTemperatureLimit = "bed_temperature_limit"
        case externalTray = "vt_tray", virtualTrays = "vir_slot"
        case legacyFlags = "home_flag", additionalCapabilities = "fun2"
    }

    // LAN status reports omit msg or use 0 for a full snapshot. A msg of 1 is a delta.
    var isFullStatus: Bool {
        command == "push_status" && (statusMessageType == nil || statusMessageType?.value == 0)
    }

    var hasTelemetry: Bool {
        isFullStatus || state != nil || printStage?.value != nil || file != nil || gcodeFile != nil || reportedFile != nil || skippedIDs != nil || currentLayer != nil || totalLayerCount?.value != nil || progress != nil || minutesRemaining != nil ||
            printError?.value != nil || motionError?.value != nil || hms?.diagnostics != nil ||
            capabilities?.value != nil || configuration?.value != nil || bedTemperatureLimit?.value != nil || cameraSettings?.cfg?.value != nil ||
            legacyFlags?.value != nil || additionalCapabilities?.value != nil ||
            externalTray != nil || virtualTrays != nil || amsStatus?.value != nil ||
            filamentSensor?.value != nil || amsProtocolFlags?.value != nil || accessories?.value != nil ||
            device?.extruder?.state?.value != nil || device?.nozzle != nil ||
            nozzle != nil || nozzleDiameter != nil || bed != nil || chamber != nil || speedLevel != nil || lights != nil || ams != nil || ipcam != nil || !fanReadings.isEmpty || !heaterReadings.isEmpty || !optionReadings.isEmpty || device?.extruder?.info != nil || device?.ctc?.info?.temp != nil
    }
}

struct PrinterStartOptions: RawRepresentable, Equatable {
    var bedLeveling = true
    var flowCalibration = true
    var vibrationCalibration = true
    var layerInspection = true
    var timelapse = false

    init() {}

    init(rawValue: Int) {
        bedLeveling = rawValue & 1 != 0
        flowCalibration = rawValue & 2 != 0
        vibrationCalibration = rawValue & 4 != 0
        layerInspection = rawValue & 8 != 0
        timelapse = rawValue & 16 != 0
    }

    var rawValue: Int {
        (bedLeveling ? 1 : 0) | (flowCalibration ? 2 : 0) | (vibrationCalibration ? 4 : 0)
            | (layerInspection ? 8 : 0) | (timelapse ? 16 : 0)
    }
}

enum PrinterSetting: String, CaseIterable {
    case recovery = "auto_recovery"
    case sound = "sound_enable"
    case filamentBackup = "auto_switch_filament"
    case tangleDetection = "filament_tangle_detect"

    var title: String {
        switch self {
        case .recovery: L("Automatisch herstellen bij stapverlies")
        case .sound: L("Printergeluiden")
        case .filamentBackup: L("Automatisch van spoel wisselen")
        case .tangleDetection: L("Filamentknoop detecteren")
        }
    }

    var needsAMS: Bool { self == .filamentBackup }
}

enum PrinterFilamentAction: Hashable {
    case load(tool: Int?)
    case unload

    var title: String {
        switch self {
        case .load(nil): L("Laden")
        case .load(let tool): String(format: L("Laad naar %@"), PrinterHeater.nozzle(tool).title)
        case .unload: L("Ontladen")
        }
    }
}

@MainActor
final class PrinterConnection: NSObject, ObservableObject, @preconcurrency CocoaMQTTDelegate {
    enum Phase { case disconnected, connecting, connected, reconnecting }

    static func connectingTitle(model: String, host: String) -> String {
        let modelName = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = modelName.isEmpty ? host.trimmingCharacters(in: .whitespacesAndNewlines) : modelName
        return name.isEmpty ? L("Verbinden met printer…") : String(format: L("Verbinden met %@…"), name)
    }

    enum StopFeedback {
        case waiting, rejected, unconfirmed, ended

        var message: String {
            switch self {
            case .waiting: L("Stopopdracht verstuurd. Wacht op de printer.")
            case .rejected: L("De printer weigerde de stopopdracht. Stop de print op het printerscherm.")
            case .unconfirmed: L("Stoppen is niet bevestigd. Stop de print op het printerscherm.")
            case .ended: L("De printer meldt dat de print niet meer loopt.")
            }
        }
    }

    @Published private(set) var stopFeedback: StopFeedback?
    private var stopSequenceID: String?
    private var stopTimeout: Task<Void, Never>?
    @Published private var pendingNoticeResponse: (sequence: String, command: String, issue: PrinterDiagnostic)?
    @Published private var noticeResponseFailure: (issue: PrinterDiagnostic, text: String)?
    private var promptTimeout: Task<Void, Never>?
    @Published private var printerNotices: [PrinterDiagnostic] = []

    var isAnsweringPrinterNotice: Bool { pendingNoticeResponse != nil }
    var nextPrinterNotice: PrinterDiagnostic? { printerNotices.first }

    func noticeFeedback(for issue: PrinterDiagnostic) -> String? {
        noticeResponseFailure?.issue == issue ? noticeResponseFailure?.text : nil
    }

    @Published private(set) var phase: Phase = .disconnected
    @Published private(set) var status: PrinterStatus?
    @Published private(set) var firmware: String?
    @Published private(set) var message: String?
    @Published private(set) var filamentMessage: String?
    @Published private(set) var filamentMessageSlot: Int?
    @Published private(set) var filamentRejection: CommandRejection?
    @Published private(set) var bedTemperatureMessage: String?
    @Published private(set) var bedTemperatureRejection: CommandRejection?
    private var pendingBedTemperature: (sequenceID: String, degrees: Int)?
    private var bedTemperatureTimeout: Task<Void, Never>?

    @Published private var pendingFilament: (request: FilamentRequest, slot: Int, action: PrinterFilamentAction)?
    private var filamentTimeout: Task<Void, Never>?
    @Published private(set) var spoolSaveReply: SpoolSaveReply?
    private var spoolSaveSequence: String?
    private var spoolSaveTimeout: Task<Void, Never>?

    struct SpoolSaveReply {
        let sequence: String
        let error: String?
    }

    @Published private(set) var uploadingJobID: UUID?
    @Published private(set) var uploadAttemptJobID: UUID?
    @Published private(set) var uploadProgress: Progress?
    @Published private(set) var uploadedJobID: UUID?
    @Published private(set) var startingJobID: UUID?
    private var startSequenceID: String?
    private var startTimeout: Task<Void, Never>?

    private var uploadedName: String?
    private var client: CocoaMQTT?
    private var deviceSerial = ""
    private static let diagnosticLogKey = "printLANDiagnosticLog"
    @Published private var diagnosticLogs: [String: [PrinterDiagnosticLogEntry]] = {
        guard let data = UserDefaults.standard.data(forKey: diagnosticLogKey) else { return [:] }
        return (try? JSONDecoder().decode([String: [PrinterDiagnosticLogEntry]].self, from: data)) ?? [:]
    }()
    private static let failureLogKey = "printLANFailureLog"
    @Published private var failureLogs: [String: [PrinterFailureLogEntry]] = {
        guard let data = UserDefaults.standard.data(forKey: failureLogKey) else { return [:] }
        return (try? JSONDecoder().decode([String: [PrinterFailureLogEntry]].self, from: data)) ?? [:]
    }()
    private struct ClearedLog: Codable, Equatable {
        struct Failure: Codable, Equatable {
            let jobID: String?
            let filename: String?

            func matches(jobID: String?, filename: String?) -> Bool {
                if let jobID, let recordedID = self.jobID { return jobID == recordedID }
                return filename == self.filename || filename == nil || self.filename == nil
            }
        }

        var reported: [PrinterDiagnostic]
        var failure: Failure?
    }

    private static let clearedLogKey = "printLANClearedDiagnosticLog"
    private var clearedLogs: [String: ClearedLog] = {
        guard let data = UserDefaults.standard.data(forKey: clearedLogKey) else { return [:] }
        return (try? JSONDecoder().decode([String: ClearedLog].self, from: data)) ?? [:]
    }()
    private static let diagnosticDismissalKey = "printLANDiagnosticDismissals"
    private lazy var savedDiagnosticDismissals: [String: [String: PrinterDiagnostic]] = {
        guard let data = UserDefaults.standard.data(forKey: Self.diagnosticDismissalKey) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: PrinterDiagnostic]].self, from: data)) ?? [:]
    }()
    private var trustRejected = false
    private var printerIntermediates: [Data] = []
    private var startedJob: (job: PrinterJob, remoteName: String)?
    @Published private(set) var loadingParts = false
    private var partRequestID: UUID?
    @Published private(set) var partsMessage: String?
    @Published private(set) var skipMessage: String?
    private var skipSequenceID: String?
    private var skipTimeout: Task<Void, Never>?
    @Published private var fetchedPlate: PrinterJob.ActivePlate?
    private var fetchedPartJob: ActivePartJob?
    private var activePartGeneration = 0
    private var sequence: UInt32 = 0
    private var firstReportTimeout: Task<Void, Never>?
    private var connectionTarget: (host: String, serial: String, code: String)?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectDelay = 1
    private var incomingStatus: PrinterStatus?

    private var reportTopic: String { "device/\(deviceSerial)/report" }
    private var requestTopic: String { "device/\(deviceSerial)/request" }

    private(set) var isDemo = false

    static func demo() -> PrinterConnection {
        let connection = PrinterConnection()
        connection.isDemo = true
        return connection
    }

    func setDemoStatus(_ status: PrinterStatus?) {
        guard isDemo else { return }
        self.status = status
        firmware = nil
        message = nil
        phase = status == nil ? .disconnected : .connected
    }

    func connect(host: String, serial: String, accessCode: String) {
        guard !isDemo else { return }
        disconnect()
        guard host.utf8.count <= 253,
              host.range(of: #"^[a-zA-Z0-9._:-]+$"#, options: .regularExpression) != nil,
              serial.range(of: #"^[a-zA-Z0-9]{6,32}$"#, options: .regularExpression) != nil,
              (1...32).contains(accessCode.utf8.count),
              accessCode.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else {
            message = L("Vul een IP-adres of hostnaam, serienummer en LAN-toegangscode in.")
            return
        }
        connectionTarget = (host, serial.uppercased(), accessCode)
        openTransport()
    }

    private func openTransport() {
        guard let target = connectionTarget else { return }
        let certificates = BambuTLS.certificates
        guard !certificates.isEmpty, FTPSBridge.isAvailable else {
            endConnection(L("De Bambu-certificaten konden niet worden geladen."))
            return
        }

        trustRejected = false
        deviceSerial = target.serial
        let mqtt = CocoaMQTT(clientID: "PrintLAN-\(UUID().uuidString.prefix(12))", host: target.host, port: 8883)
        mqtt.logLevel = .off
        mqtt.username = "bblp"
        mqtt.password = target.code
        mqtt.enableSSL = true
        mqtt.tlsServerName = target.serial
        mqtt.manuallyEvaluateTrust = true
        mqtt.trustedServerCertificates = certificates
        mqtt.usesSystemTrustStore = false
        mqtt.delegateQueue = .main
        mqtt.delegate = self
        client = mqtt
        if phase != .reconnecting { phase = .connecting }
        guard mqtt.connect(timeout: 10) else {
            retryTransport()
            return
        }
        firstReportTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, self.client === mqtt else { return }
            if self.phase == .reconnecting || self.phase == .connecting { self.retryTransport() }
        }
    }

    private func retryTransport() {
        closeTransport()
        guard connectionTarget != nil else {
            endConnection(L("De verbinding met de printer is verbroken."))
            return
        }
        phase = .reconnecting
        let delay = reconnectDelay
        reconnectDelay = min(delay * 2, 15)
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            guard !Task.isCancelled, let self else { return }
            self.reconnectTask = nil
            self.openTransport()
        }
    }

    func disconnect() {
        endConnection(nil)
    }

    func dismissDiagnostic(_ issue: PrinterDiagnostic) {
        guard var snapshot = status else { return }
        snapshot.dismissDiagnostic(issue)
        saveDiagnosticDismissals(from: snapshot)
        status = snapshot
    }

    func diagnosticLog(for serial: String) -> [PrinterDiagnosticLogEntry] {
        let entries = diagnosticLogs[serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()] ?? []
        return entries.filter { !$0.diagnostic.isPrintCancellation }
    }

    func failureLog(for serial: String) -> [PrinterFailureLogEntry] {
        guard !isDemo else { return [] }
        let entries = failureLogs[serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()] ?? []
        return entries.filter { entry in
            entry.fault?.isPrintCancellation != true &&
                (entry.fault?.filamentPrompt == nil || !entry.relatedErrors.isEmpty)
        }
    }

    func dismissFailure(_ id: UUID, for serial: String) {
        let printer = serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard var entries = failureLogs[printer], let index = entries.firstIndex(where: { $0.id == id })
        else { return }
        entries[index].dismissed = true
        saveFailures(entries, for: printer)
    }

    func clearDiagnosticLog(for serial: String) {
        let printer = serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !isDemo, !printer.isEmpty else { return }
        let snapshot = printer == deviceSerial ? status : nil
        let reported = snapshot?.reportedDiagnostics ?? diagnosticLog(for: printer).map(\.diagnostic)
        let failure: ClearedLog.Failure?
        if let snapshot, snapshot.state == "FAILED" {
            let identity = failureIdentity(snapshot)
            failure = .init(jobID: identity.jobID, filename: identity.filename)
        } else if snapshot == nil, let latest = failureLog(for: printer).first {
            failure = .init(jobID: latest.jobID, filename: latest.filename)
        } else {
            failure = nil
        }
        saveClearedLog(.init(reported: reported, failure: failure), for: printer)
        diagnosticLogs.removeValue(forKey: printer)
        persistDiagnosticLogs()
        saveFailures([], for: printer)
    }

    private func failureIdentity(_ snapshot: PrinterStatus) -> (jobID: String?, filename: String?) {
        let jobID = snapshot.subtaskID.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
        let filename = [snapshot.file, snapshot.gcodeFile, snapshot.reportedFile]
            .compactMap { $0 }.first { !$0.isEmpty }
        return (jobID, filename)
    }

    private func saveClearedLog(_ reset: ClearedLog, for printer: String) {
        let value = reset.reported.isEmpty && reset.failure == nil ? nil : reset
        guard clearedLogs[printer] != value else { return }
        clearedLogs[printer] = value
        if let data = try? JSONEncoder().encode(clearedLogs) {
            UserDefaults.standard.set(data, forKey: Self.clearedLogKey)
        }
    }

    private func recordFailedPrint(_ snapshot: PrinterStatus, previous: PrinterStatus?, isFullStatus: Bool) {
        let printer = deviceSerial.uppercased()
        guard !isDemo, !printer.isEmpty, snapshot.state == "FAILED", !snapshot.printWasCanceled,
              stopFeedback != .ended || snapshot.printFault != nil else { return }
        let (jobID, filename) = failureIdentity(snapshot)
        if var reset = clearedLogs[printer], let failure = reset.failure {
            if failure.matches(jobID: jobID, filename: filename) { return }
            reset.failure = nil
            saveClearedLog(reset, for: printer)
        }
        let wasActive = previous.map {
            $0.isPrinting || $0.isPaused || $0.state == "PREPARE" || $0.state == "SLICING"
        } == true
        let sameJob = previous.map {
            if let jobID, let previousID = $0.subtaskID { return jobID == previousID }
            guard let filename else { return false }
            return [$0.file, $0.gcodeFile, $0.reportedFile].compactMap { $0 }.contains(filename)
        } == true
        let sameRunningJob = wasActive && (sameJob || (jobID == nil && filename == nil))
        let fault = snapshot.printFault ?? (sameRunningJob ? previous?.printFault : nil)
        let related = snapshot.diagnostics.filter { issue in
            if fault?.code == "0300400B", issue.isInvalidSliceAlert { return true }
            let reportingFailure = previous == nil || sameRunningJob || (sameJob && previous?.state == "FAILED")
            return reportingFailure && issue.isHMS && issue.severity == .error &&
                !issue.isCommandVerificationFailure && !(previous?.reportedDiagnostics.contains(issue) ?? false)
        }
        guard isFullStatus || fault != nil || !related.isEmpty else { return }
        var entries = failureLog(for: printer)
        if !wasActive, let latest = entries.first, latest.matches(jobID: jobID, filename: filename) {
            let resolvedID = latest.jobID ?? jobID
            let resolvedFilename = latest.filename ?? filename
            let resolvedFault = latest.fault ?? fault
            let newRelated = related.filter { !latest.relatedErrors.contains($0) }
            guard resolvedID != latest.jobID || resolvedFilename != latest.filename ||
                    resolvedFault != latest.fault || !newRelated.isEmpty
            else { return }
            entries[0].jobID = resolvedID
            entries[0].filename = resolvedFilename
            entries[0].fault = resolvedFault
            entries[0].relatedErrors = Array((latest.relatedErrors + newRelated).prefix(8))
        } else {
            let stage = sameRunningJob ? previous?.printStage ?? snapshot.printStage : snapshot.printStage
            entries.insert(PrinterFailureLogEntry(jobID: jobID, filename: filename, stage: stage, fault: fault,
                                                  relatedErrors: Array(related.prefix(8))), at: 0)
        }
        saveFailures(Array(entries.prefix(50)), for: printer)
    }

    private func saveFailures(_ entries: [PrinterFailureLogEntry], for printer: String) {
        failureLogs[printer] = entries.isEmpty ? nil : entries
        if let data = try? JSONEncoder().encode(failureLogs) {
            UserDefaults.standard.set(data, forKey: Self.failureLogKey)
        }
    }

    private func recordDiagnostics(from snapshot: PrinterStatus, report: PrinterReport) {
        let printer = deviceSerial.uppercased()
        guard !isDemo, !printer.isEmpty else { return }
        let reported = snapshot.reportedDiagnostics
        if var reset = clearedLogs[printer] {
            let hasHMS = report.hms?.diagnostics != nil
            let hasPrintError = report.printError?.value != nil || report.motionError?.value != nil
            if report.isFullStatus || hasHMS || hasPrintError {
                reset.reported = reset.reported.filter { issue in
                    let updated = report.isFullStatus || (issue.isHMS ? hasHMS : hasPrintError)
                    return !updated || reported.contains(issue)
                }
            }
            if let state = snapshot.state, state != "FAILED" { reset.failure = nil }
            saveClearedLog(reset, for: printer)
        }
        let suppressed = clearedLogs[printer]?.reported ?? []
        let existing = diagnosticLogs[printer] ?? []
        let unseen = reported.filter { issue in
            !suppressed.contains(issue) && !existing.contains { entry in
                entry.diagnostic.id == issue.id && entry.diagnostic.eventTimestamp == issue.eventTimestamp
            }
        }
        guard !unseen.isEmpty else { return }
        let receivedAt = Date()
        let additions = unseen.map { PrinterDiagnosticLogEntry(diagnostic: $0, firstSeen: receivedAt) }
        diagnosticLogs[printer] = Array((additions + existing).prefix(50))
        persistDiagnosticLogs()
    }

    private func persistDiagnosticLogs() {
        if let data = try? JSONEncoder().encode(diagnosticLogs) {
            UserDefaults.standard.set(data, forKey: Self.diagnosticLogKey)
        }
    }

    func dismissPrinterNotice(_ issue: PrinterDiagnostic) {
        printerNotices.removeAll { $0 == issue }
    }

    func showCurrentFilamentNotice() {
        guard let status, let prompt = status.filamentPrompt,
              let notice = status.reportedDiagnostics.first(where: { $0.filamentPrompt == prompt }) else { return }
        printerNotices = [notice] + printerNotices.filter { $0 != notice }
    }

    private func capturePrinterNotices(_ snapshot: PrinterStatus, previous: PrinterStatus?) {
        let currentPrompt = snapshot.filamentPrompt
        let pending = printerNotices.filter { $0.filamentPrompt == nil || $0.filamentPrompt == currentPrompt }
        let deviceType = String(deviceSerial.prefix(3))
        let hasSpaghettiPrintNotice = snapshot.diagnostics.contains { $0.code == "03008003" }
        let fresh = snapshot.diagnostics.filter { issue in
            guard snapshot.showsDiagnostic(issue), !issue.isCommandVerificationFailure,
                  !(hasSpaghettiPrintNotice && issue.code == "0C00030000030008"),
                  issue.message(deviceType: deviceType) != nil,
                  !pending.contains(issue) else { return false }
            // Initial HMS reports can include retained events from before the app connected.
            guard !issue.isHMS || previous != nil else { return false }
            return !(previous?.reportedDiagnostics.contains(issue) ?? false)
        }
        let prompts = fresh.filter { $0.filamentPrompt != nil }
        let otherNotices = fresh.filter { $0.filamentPrompt == nil }
        let updated = Array((prompts + pending + otherNotices).prefix(50))
        if updated != printerNotices { printerNotices = updated }
    }

    private func saveDiagnosticDismissals(from snapshot: PrinterStatus) {
        let printer = deviceSerial.uppercased()
        let dismissals = snapshot.dismissedDiagnostics
        guard !isDemo, !printer.isEmpty, dismissals != (savedDiagnosticDismissals[printer] ?? [:]) else { return }
        savedDiagnosticDismissals[printer] = dismissals.isEmpty ? nil : dismissals
        if let data = try? JSONEncoder().encode(savedDiagnosticDismissals) {
            UserDefaults.standard.set(data, forKey: Self.diagnosticDismissalKey)
        }
    }

    func dismissConnectionMessage() {
        message = nil
    }

    func refresh() {
        guard phase != .disconnected else { return }
        publish(section: "pushing", command: "pushall")
    }

    func send(_ command: PrinterCommand) {
        guard let status = recentStatus() else { return }
        switch command {
        case .stop:
            return
        case .pause where !status.isPrinting, .resume where !status.isPaused || status.filamentPrompt != nil:
            return
        default:
            publish(section: "print", command: command.rawValue)
        }
    }

    func noticeActions(for issue: PrinterDiagnostic) -> [PrinterNoticeAction] {
        guard let status, status.diagnostics.contains(issue) else { return [] }
        return OrcaNoticeActions.actions(for: issue, deviceType: String(deviceSerial.prefix(3))).filter { action in
            if action.resumesPrint {
                return !issue.isHMS && status.isPaused && status.subtaskID.map { !$0.isEmpty && $0 != "0" } == true
            }
            if action == .stopPrint { return status.controlJobID != nil && status.isPrintInProgress }
            if action == .acknowledge { return !issue.isHMS }
            return true
        }
    }

    func answerPrinterNotice(_ issue: PrinterDiagnostic, action: PrinterNoticeAction) {
        guard !isDemo, stopFeedback != .waiting, pendingNoticeResponse == nil, action != .help,
              noticeActions(for: issue).contains(action) else { return }
        guard let status = recentStatus() else {
            noticeResponseFailure = message.map { (issue, $0) }
            refresh()
            return
        }
        noticeResponseFailure = nil
        if action == .stopPrint, let jobID = status.controlJobID {
            stop(jobID: jobID)
            dismissPrinterNotice(issue)
            return
        }
        sequence &+= 1
        let sequenceID = String(sequence)
        let request: NoticeRequest
        switch action {
        case .confirmExtrusion, .retryExtrusion, .continueFilament, .retry, .abortFilament:
            let parameter = action == .confirmExtrusion ? "done" : action == .abortFilament ? "abort" : "resume"
            request = NoticeRequest(command: "ams_control", sequence_id: sequenceID, param: parameter)
        case .acknowledge:
            guard let code = UInt32(issue.code, radix: 16) else { return }
            request = NoticeRequest(command: "clean_print_error", sequence_id: sequenceID,
                                    subtask_id: status.subtaskID ?? "", print_error: code)
        case .recheckNozzle:
            request = NoticeRequest(command: "refresh_nozzle", sequence_id: sequenceID)
        case .resumePrint, .resumeWithDefects, .problemSolved, .filamentLoaded:
            guard let code = UInt32(issue.code, radix: 16), let job = status.subtaskID else { return }
            request = NoticeRequest(command: "resume", sequence_id: sequenceID,
                                    param: "reserve", err: String(code), job_id: job)
        case .stopPrint, .help:
            return
        }
        guard publish(["print": request], qos: .qos1) else {
            noticeResponseFailure = message.map { (issue, $0) }
            return
        }
        pendingNoticeResponse = (sequenceID, request.command, issue)
        refresh()
        promptTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.pendingNoticeResponse?.sequence == sequenceID else { return }
            self.finishPromptAnswer(L("De printer heeft geen volgende stap gemeld. Controleer het printerscherm."))
            self.refresh()
        }
    }

    private struct NoticeRequest: Encodable {
        let command: String
        let sequence_id: String
        var param: String?
        var err: String?
        var job_id: String?
        var subtask_id: String?
        var print_error: UInt32?
    }

    private func finishPromptAnswer(_ error: String? = nil) {
        promptTimeout?.cancel()
        promptTimeout = nil
        if let error, let pending = pendingNoticeResponse {
            noticeResponseFailure = (pending.issue, error)
        } else {
            noticeResponseFailure = nil
        }
        pendingNoticeResponse = nil
    }

    func stop(jobID: UUID) {
        guard let status = recentStatus() else {
            finishStop(.unconfirmed)
            refresh()
            return
        }
        guard status.controlJobID == jobID, status.isPrintInProgress, stopFeedback != .waiting else { return }
        sendStop()
    }

    private func sendStop() {
        sequence &+= 1
        let sequenceID = String(sequence)
        let request = Request(command: PrinterCommand.stop.rawValue, sequenceID: sequenceID,
                              version: nil, pushTarget: nil, param: "")
        guard publish(["print": request], qos: .qos1) else {
            finishStop(.unconfirmed)
            return
        }
        stopSequenceID = sequenceID
        stopFeedback = .waiting
        stopTimeout?.cancel()
        stopTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, self?.stopSequenceID == sequenceID else { return }
            self?.finishStop(.unconfirmed)
            self?.refresh()
        }
    }

    private func finishStop(_ feedback: StopFeedback?) {
        stopTimeout?.cancel()
        stopTimeout = nil
        stopSequenceID = nil
        stopFeedback = feedback
    }

    func setSpeed(_ speed: PrinterSpeed) {
        guard let status = recentStatus(), status.isPrinting, status.speed != nil else { return }
        publish(section: "print", command: "print_speed", param: String(speed.rawValue))
    }

    func setLight(_ light: PrinterLight, enabled: Bool) {
        guard recentStatus()?.lights.contains(where: { $0.node == light.node }) == true else { return }
        sequence &+= 1
        publish(["system": LightRequest(sequenceID: String(sequence),
                                        node: light.node, mode: enabled ? "on" : "off")], qos: .qos1)
    }

    func setTemperature(_ heater: PrinterHeater, degrees: Int, model: String) {
        if heater == .bed {
            setBedTemperature(degrees, model: model)
            return
        }
        guard let status = recentStatus(), status.isReadyForNewJob || status.isPrinting || status.isPaused,
              let maximum = status.temperatureLimit(heater, model: model), (0...maximum).contains(degrees) else { return }
        let commandHeater: PrinterHeater
        switch heater {
        case .nozzle(let tool):
            if let tool {
                guard status.toolTemperatures[tool] != nil else { return }
                if Self.supportsTwoTools(model) {
                    commandHeater = heater
                } else {
                    guard status.toolTemperatures.count == 1 else { return }
                    commandHeater = .nozzle(nil)
                }
            } else {
                guard status.nozzle != nil else { return }
                commandHeater = heater
            }
        case .bed: return
        case .chamber:
            guard status.chamber != nil else { return }
            commandHeater = heater
        }
        publish(section: "print", command: "gcode_line", param: commandHeater.command(for: degrees) + "\n")
    }

    private func setBedTemperature(_ degrees: Int, model: String) {
        bedTemperatureRejection = nil
        guard let status = recentStatus(),
              status.isReadyForNewJob || status.isPrinting || status.isPaused,
              status.bed != nil, let maximum = status.temperatureLimit(.bed, model: model),
              (0...maximum).contains(degrees) else {
            finishBedTemperature(L("De bedtemperatuur kan nu niet worden aangepast. Vernieuw de printerstatus."))
            return
        }
        if pendingBedTemperature == nil, status.targets[.bed] == degrees {
            finishBedTemperature(String(format: L("Bouwplaat ingesteld op %@ °C."), String(degrees)))
            return
        }

        // Send the same bed temperature command and correlate the reply with this edit.
        sequence &+= 1
        let sequenceID = String(sequence)
        let request = Request(command: "gcode_line", sequenceID: sequenceID, version: nil,
                              pushTarget: nil, param: PrinterHeater.bed.command(for: degrees) + "\n")
        guard publish(["print": request], qos: .qos1) else {
            finishBedTemperature(L("De opdracht voor de bedtemperatuur kon niet worden verstuurd."))
            return
        }
        pendingBedTemperature = (sequenceID, degrees)
        bedTemperatureMessage = L("Wacht op bevestiging van de bedtemperatuur.")
        bedTemperatureTimeout?.cancel()
        bedTemperatureTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, self?.pendingBedTemperature?.sequenceID == sequenceID else { return }
            self?.refresh()
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, self?.pendingBedTemperature?.sequenceID == sequenceID else { return }
            self?.finishBedTemperature(L("De printer heeft de nieuwe bedtemperatuur niet bevestigd."))
        }
    }

    private func finishBedTemperature(_ message: String?) {
        bedTemperatureTimeout?.cancel()
        bedTemperatureTimeout = nil
        pendingBedTemperature = nil
        bedTemperatureMessage = message
    }

    nonisolated static func supportsTwoTools(_ model: String) -> Bool {
        model == "Bambu Lab X2D" || model.hasPrefix("Bambu Lab H2D") || model == "Bambu Lab H2C"
    }

    func setFan(_ fan: PrinterFan, percent: Int) {
        guard let status = recentStatus(), status.fans[fan] != nil,
              (status.isReadyForNewJob || status.isPrinting || status.isPaused), (0...100).contains(percent) else { return }
        let pwm = Int((Double(percent) * 255 / 100).rounded())
        publish(section: "print", command: "gcode_line", param: "M106 P\(fan.rawValue) S\(pwm)\n")
    }

    func setPrinterSetting(_ setting: PrinterSetting, enabled: Bool, model: String) {
        guard let status = recentStatus(), status.isReadyForNewJob,
              !setting.needsAMS || !status.amsUnits.isEmpty,
              status.settingValue(setting, model: model) != nil else { return }
        var fields: [String: Any] = [setting.rawValue: enabled]
        if setting == .recovery { fields["option"] = enabled ? 1 : 0 }
        sendSetting("print_option", fields)
    }

    func setDetection(_ feature: PrinterDetection, enabled: Bool, sensitivity: PrinterDetection.Sensitivity?) {
        guard let status = recentStatus(), status.isReadyForNewJob, status.detection(feature) != nil else { return }
        var fields: [String: Any] = [
            "module_name": feature.rawValue, "control": enabled, "enable": enabled, "print_halt": true
        ]
        if let sensitivity { fields["halt_print_sensitivity"] = sensitivity.wireValue }
        sendSetting("xcam_control_set", fields, section: "xcam")
    }

    func setDoorCheck(_ mode: PrinterDoorCheck) {
        guard let status = recentStatus(), status.isReadyForNewJob, status.doorCheck != nil else { return }
        sendSetting("set_door_stat", ["config": mode.rawValue], section: "system")
    }

    func setIdleHeatingProtection(_ enabled: Bool) {
        guard let status = recentStatus(), status.isReadyForNewJob, status.idleHeatingProtection != nil else { return }
        sendSetting("set_against_continued_heating_mode", ["enable": enabled])
    }

    func setSmartNozzleClumpingMode(_ mode: Int) {
        guard let status = recentStatus(), status.isReadyForNewJob,
              status.smartNozzleClumpingMode != nil, (0...2).contains(mode) else { return }
        sendSetting("print_option", ["nozzle_blob_detect_v2": mode])
    }

    func setAMSScan(unit: Int, enabled: Bool) {
        guard let status = recentStatus(), status.isReadyForNewJob,
              status.amsUnits.contains(where: { $0.unitID == unit && $0.tray_read_option?.value != nil }) else { return }
        sendSetting("ams_user_setting", ["ams_id": unit, "tray_read_option": enabled])
    }

    func scanRFID(_ slot: PrinterAMSSlot) {
        guard !slot.isExternal, spoolSettingsRestriction(for: slot) == nil,
              status?.isChangingFilament == false else { return }
        sendSetting("ams_get_rfid", ["ams_id": slot.unit, "slot_id": slot.slot])
    }

    func spoolSettingsRestriction(for slot: PrinterAMSSlot) -> String? {
        guard phase == .connected else { return L("De verbinding met de printer is verbroken.") }
        guard let status, status.state != nil,
              isDemo || Date().timeIntervalSince(status.updatedAt) < 30 else {
            return L("Vernieuw de printerstatus voordat je een opdracht stuurt.")
        }
        guard status.isReadyForNewJob else {
            return String(format: L("Spoelinstellingen zijn nu geblokkeerd. Printerstatus: %@."), status.stateLabel)
        }
        if pendingFilament != nil || status.isLoadingOrScanningFilament {
            return L("Wacht tot de AMS klaar is met filament laden of scannen.")
        }
        let slots = slot.isExternal ? status.externalSpools : status.amsSlots
        guard let current = slots.first(where: { $0.id == slot.id }), current.matchesSpool(slot) else {
            return L("De spoel is gewijzigd. Open de spoelinstellingen opnieuw.")
        }
        return nil
    }

    func filamentActions(for slot: PrinterAMSSlot) -> [PrinterFilamentAction] {
        guard !isDemo, phase == .connected, pendingFilament == nil,
              let status, status.isReadyForNewJob, !status.isChangingFilament,
              let current = (slot.isExternal ? status.externalSpools : status.amsSlots)
                .first(where: { $0.id == slot.id }),
              current.matchesSpool(slot),
              !status.amsUnits.contains(where: { $0.unitID == current.unit && $0.dryingInProgress })
        else { return [] }

        let loaded = status.loadedSpoolIDs
        if loaded.contains(current.id) {
            // The unload request addresses an AMS unit, so avoid an ambiguous route.
            let sameSource = (status.amsSlots + status.externalSpools).filter {
                $0.unit == current.unit && loaded.contains($0.id)
            }
            return sameSource.count == 1 ? [.unload] : []
        }
        if status.hasFilamentTrackSwitch {
            guard status.filamentTrackSwitchReady else { return [] }
            return [1, 0].filter { status.toolTemperatures[$0] != nil }.map { .load(tool: $0) }
        }
        return [.load(tool: nil)]
    }

    func changeFilament(_ slot: PrinterAMSSlot, action: PrinterFilamentAction, model: String) {
        filamentMessageSlot = slot.id
        filamentRejection = nil
        guard let status = recentStatus() else {
            filamentMessage = L("Vernieuw de printerstatus voordat je een opdracht stuurt.")
            refresh()
            return
        }
        guard filamentActions(for: slot).contains(action),
              let current = (slot.isExternal ? status.externalSpools : status.amsSlots)
                .first(where: { $0.id == slot.id }) else {
            filamentMessage = L("Deze filamentactie is nu niet beschikbaar.")
            return
        }

        let unit: Int
        let target: Int
        let position: Int
        let sourceTemperature: Int
        let targetTemperature: Int
        let tool: Int?
        let maximum = status.temperatureLimit(.nozzle(nil), model: model)
        switch action {
        case .load(let destination):
            tool = destination
            unit = current.isExternal && !status.usesNewFilamentProtocol
                ? PrinterAMSSlot.legacyExternalTray : current.unit
            target = unit < 16 ? unit * 4 + current.slot : unit
            position = current.slot
            let previous = destination.flatMap { status.filamentInTool($0) } ??
                (status.loadedSpoolIDs.count == 1 ? status.loadedSpoolIDs.first : nil)
            let previousSlot = (status.amsSlots + status.externalSpools).first { $0.id == previous }
            targetTemperature = current.filamentChangeTemperature(maximum: maximum)
            sourceTemperature = previousSlot?.filamentChangeTemperature(maximum: maximum) ?? (current.isExternal ? targetTemperature : -1)
        case .unload:
            tool = nil
            unit = current.unit
            target = 255
            position = 255
            sourceTemperature = current.filamentChangeTemperature(maximum: maximum)
            targetTemperature = sourceTemperature
        }

        sequence &+= 1
        let request = FilamentRequest(sequence_id: String(sequence), ams_id: unit, target: target,
                                      slot_id: position, curr_temp: sourceTemperature,
                                      tar_temp: targetTemperature, extruder_id: tool)
        guard publish(["print": request], qos: .qos1) else {
            filamentMessage = L("De filamentopdracht kon niet worden verstuurd.")
            return
        }
        pendingFilament = (request, current.id, action)
        filamentMessage = L("Filamentopdracht verstuurd. Volg de aanwijzingen op de printer.")
        filamentTimeout?.cancel()
        filamentTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, self?.pendingFilament?.request.sequence_id == request.sequence_id else { return }
            self?.finishFilamentChange(L("Geen voltooiing gemeld. Controleer de printer."))
            self?.refresh()
        }
    }

    private func finishFilamentChange(_ message: String) {
        filamentTimeout?.cancel()
        filamentTimeout = nil
        pendingFilament = nil
        filamentMessage = message
    }

    struct CommandRejection {
        let result: String?
        let code: Int?
        let reason: String?

        init(report: PrinterReport) {
            result = report.result
            code = report.errorNumber?.value.flatMap { Int(exactly: $0) }
            reason = report.commandReason?.text
        }
    }

    private struct FilamentRequest: Encodable {
        let command = "ams_change_filament"
        let sequence_id: String
        let ams_id: Int
        let target: Int
        let slot_id: Int
        let curr_temp: Int
        let tar_temp: Int
        let extruder_id: Int?
    }

    func setFilament(_ slot: PrinterAMSSlot, profile: AMSFilamentProfile, color: String, model: String) -> String? {
        let hex = color.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#")))
        guard spoolSaveSequence == nil, spoolSettingsRestriction(for: slot) == nil,
              let maximum = status?.temperatureLimit(.nozzle(nil), model: model),
              profile.low >= 130, profile.high >= profile.low, profile.high <= maximum,
              hex.range(of: "^[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else { return nil }
        var fields: [String: Any] = [
            "ams_id": slot.unit, "slot_id": slot.slot, "tray_id": slot.isExternal ? PrinterAMSSlot.legacyExternalTray : slot.slot,
            "tray_id_name": profile.name, "tray_info_idx": profile.id, "tray_type": profile.type,
            "tray_color": hex.uppercased() + "FF", "nozzle_temp_min": profile.low,
            "nozzle_temp_max": profile.high
        ]
        if slot.isExternal { fields["setting_id"] = "" }
        guard let sequence = sendSetting("ams_filament_setting", fields) else { return nil }
        spoolSaveSequence = sequence
        spoolSaveTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, self.spoolSaveSequence == sequence else { return }
            self.finishSpoolSave(L("De printer heeft het opslaan niet bevestigd."))
            self.refresh()
        }
        return sequence
    }

    private func finishSpoolSave(_ failure: String?) {
        guard let sequence = spoolSaveSequence else { return }
        spoolSaveSequence = nil
        spoolSaveTimeout?.cancel()
        spoolSaveTimeout = nil
        spoolSaveReply = SpoolSaveReply(sequence: sequence, error: failure)
    }

    func dryingRestriction(unit: Int, starting: Bool) -> String? {
        guard phase == .connected, let status,
              let sensor = status.amsUnits.first(where: { $0.unitID == unit && $0.canDry }) else {
            return L("De printer meldt geen ondersteunde AMS-droger.")
        }
        if pendingFilament != nil || status.isLoadingOrScanningFilament {
            return L("Wacht tot de AMS klaar is met filament laden of scannen.")
        }
        if starting, sensor.dryingInProgress {
            return L("De AMS is bezig met drogen of afkoelen.")
        }
        if starting, AMSDryingPreset.temperatureLimit(for: sensor, slots: status.amsSlots,
                                                        occupancy: status.amsOccupancy) == nil {
            return L("Het materiaal van elke bezette spoel moet bekend zijn voordat je kunt drogen.")
        }
        return nil
    }

    func setDrying(unit: Int, material: String, temperature: Int, hours: Int, rotate: Bool, enabled: Bool) {
        if let restriction = dryingRestriction(unit: unit, starting: enabled) {
            message = restriction
            return
        }
        if enabled {
            guard let status = recentStatus(),
                  let sensor = status.amsUnits.first(where: { $0.unitID == unit && $0.canDry }) else {
                refresh()
                return
            }
            let materials = status.amsSlots.filter { $0.unit == unit }.map(\.material)
            guard materials.contains(material) else {
                message = L("Kies eerst een materiaal dat de AMS voor deze unit meldt.")
                return
            }
            guard let limit = AMSDryingPreset.temperatureLimit(for: sensor, slots: status.amsSlots,
                                                               occupancy: status.amsOccupancy),
                  (35...limit).contains(temperature),
                  AMSDryingPreset.allowedHours.contains(hours) else {
                message = L("Controleer de droogtemperatuur en duur voor deze AMS.")
                return
            }
        }
        sendSetting("ams_filament_drying", [
            "ams_id": unit, "mode": enabled ? 1 : 0, "filament": enabled ? material : "",
            "temp": enabled ? temperature : 0, "cooling_temp": enabled ? min(temperature, 40) : 40,
            "duration": enabled ? hours : 0, "humidity": 0,
            "rotate_tray": enabled && rotate, "close_power_conflict": false
        ])
    }

    var activePartPlate: PrinterJob.ActivePlate? {
        guard let key = status?.activePartJob else { return nil }
        if fetchedPartJob == key, let fetchedPlate { return fetchedPlate }
        return startedJob(matching: key)?.activePlate
    }

    var confirmedStartedJobID: UUID? {
        guard let status, let key = startJobIdentity(in: status) else { return nil }
        return startedJob(matching: key)?.id
    }

    private func startJobIdentity(in status: PrinterStatus) -> ActivePartJob? {
        if status.state == "PREPARE" || status.state == "SLICING" {
            return ActivePartJob(title: status.file, gcodePath: status.gcodeFile,
                                 filePath: status.reportedFile, subtaskID: status.subtaskID)
        }
        return status.activePartJob
    }

    private func startedJob(matching key: ActivePartJob) -> PrinterJob? {
        guard let startedJob else { return nil }
        let expected = startedJob.remoteName
        let stem = URL(fileURLWithPath: expected).deletingPathExtension().lastPathComponent
        let names = [key.title, key.gcodePath, key.filePath]
            .compactMap { $0?.split(separator: "/").last.map(String.init) }
        let projectName = stem.hasSuffix(".gcode") ? String(stem.dropLast(".gcode".count)) : stem
        guard names.contains(expected) || names.contains(stem) || names.contains(projectName) else { return nil }
        return startedJob.job
    }

    var skippableParts: [PrinterJob.Part] {
        let skipped = status?.skippedIDs ?? []
        return (activePartPlate?.parts ?? []).filter { !skipped.contains($0.id) }
    }

    struct SavedPrint: Identifiable, Sendable {
        let name: String
        let directory: String
        let serial: String
        var id: String { directory + name }
    }

    func savedPrints() async throws -> [SavedPrint] {
        try await fetchSavedPrint { endpoint, ca, progress in
            let listing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: listing) }
            var files: [SavedPrint] = []
            var listedDirectory = false
            var lastError: Error?
            for directory in ["", "cache/"] {
                guard !progress.isCancelled else { throw CancellationError() }
                do {
                    try FTPSBridge.list(directory: directory, to: listing, host: endpoint.host,
                                        serial: endpoint.serial, code: endpoint.code, ca: ca, progress: progress)
                    let data = try Data(contentsOf: listing)
                    let names = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
                    for entry in names {
                        let name = entry.hasPrefix(directory) ? entry.dropFirst(directory.count) : entry
                        guard name.lowercased().hasSuffix(".3mf"), name.utf8.count <= 255,
                              !name.contains("/"), !name.contains("\\"),
                              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { continue }
                        files.append(SavedPrint(name: String(name), directory: directory, serial: endpoint.serial))
                    }
                    listedDirectory = true
                } catch {
                    lastError = error
                }
            }
            if !listedDirectory, let lastError { throw lastError }
            var seen = Set<String>()
            return files.filter { seen.insert($0.id).inserted }.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
    }

    func openSavedPrint(_ print: SavedPrint) async throws -> PrinterJob {
        let file = try ModelFile.temporary(named: print.name)
        return try await fetchSavedPrint { endpoint, ca, progress in
            guard endpoint.serial == print.serial else { throw CancellationError() }
            try FTPSBridge.download(path: print.id, to: file.url, host: endpoint.host, serial: endpoint.serial,
                                    code: endpoint.code, ca: ca, maximumBytes: 0, progress: progress)
            return try PrinterJob(file: file.url, name: print.name, retainedFile: file,
                                  printerCopy: .init(serial: endpoint.serial, path: print.id))
        }
    }

    func savedPrintThumbnail(_ print: SavedPrint) async throws -> CGImage? {
        try await fetchSavedPrint { endpoint, ca, progress in
            guard endpoint.serial == print.serial else { throw CancellationError() }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".3mf")
            defer { try? FileManager.default.removeItem(at: file) }
            try FTPSBridge.download(path: print.id, to: file, host: endpoint.host, serial: endpoint.serial,
                                    code: endpoint.code, ca: ca, maximumBytes: 8 * 1024 * 1024, progress: progress)
            guard !progress.isCancelled else { throw CancellationError() }
            return try PrinterJob.savedThumbnail(file: file)
        }
    }

    private func fetchSavedPrint<T: Sendable>(
        _ operation: @escaping @Sendable (PrinterLANEndpoint, URL, Progress) throws -> T
    ) async throws -> T {
        guard let endpoint, let activeClient = client, FTPSBridge.isAvailable,
              let ca = Bundle.main.url(forResource: "BambuPrinterCA", withExtension: "pem")
        else { throw CocoaError(.fileReadNoPermission) }
        let progress = Progress(totalUnitCount: -1)
        let result = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                Result { try operation(endpoint, ca, progress) }
            }.value
        } onCancel: {
            progress.cancel()
        }
        guard !Task.isCancelled, client === activeClient else { throw CancellationError() }
        return try result.get()
    }

    func loadActiveParts() async {
        guard skippableParts.isEmpty, let key = status?.activePartJob,
              let endpoint, let activeClient = client,
              let ca = Bundle.main.url(forResource: "BambuPrinterCA", withExtension: "pem") else { return }
        let paths = key.archivePaths
        guard !paths.isEmpty else { return }
        let requestID = UUID()
        partRequestID = requestID
        loadingParts = true
        partsMessage = nil
        let generation = activePartGeneration
        defer {
            if partRequestID == requestID {
                partRequestID = nil
                loadingParts = false
            }
        }

        let progress = Progress(totalUnitCount: -1)
        let result = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { () -> (plate: PrinterJob.ActivePlate?, downloaded: Bool, errorCode: Int?) in
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".3mf")
                defer { try? FileManager.default.removeItem(at: file) }
                var downloaded = false
                var errorCode: Int?
                for path in paths {
                    guard !progress.isCancelled else { break }
                    do {
                        try FTPSBridge.download(path: path, to: file, host: endpoint.host,
                                                serial: endpoint.serial, code: endpoint.code,
                                                ca: ca, maximumBytes: 0, progress: progress)
                    } catch {
                        let code = (error as NSError).code
                        if errorCode == nil || errorCode == 78 { errorCode = code }
                        continue
                    }
                    downloaded = true
                    if let plate = try? PrinterJob.readActivePlate(file: file, reportedPlate: key.plate), !plate.parts.isEmpty {
                        return (plate, true, nil)
                    }
                }
                return (nil, downloaded, errorCode)
            }.value
        } onCancel: {
            progress.cancel()
        }
        guard !Task.isCancelled, partRequestID == requestID, client === activeClient, activePartGeneration == generation,
              status?.activePartJob == key else { return }
        fetchedPartJob = key
        fetchedPlate = result.plate
        if result.plate == nil {
            if result.downloaded {
                partsMessage = L("Het bestand is opgehaald, maar de actieve bouwplaat heeft geen leesbare objectlijst.")
            } else if let code = result.errorCode, code != 78 {
                partsMessage = String(format: L("Het printbestand kon niet worden opgehaald via FTPS (%@)."), String(code))
            } else {
                partsMessage = L("De printer stelt het actieve printbestand niet beschikbaar via LAN.")
            }
        }
    }

    @discardableResult
    func skipParts(_ ids: Set<Int>, jobID: UUID) -> Bool {
        guard let status = recentStatus(), !ids.isEmpty else {
            skipMessage = L("Vernieuw de printerstatus voordat je een opdracht stuurt.")
            return false
        }
        guard status.controlJobID == jobID, status.activePartJob != nil else { return false }
        guard let layer = status.currentLayer, layer >= 2 else {
            skipMessage = L("Onderdelen overslaan kan vanaf laag 2.")
            return false
        }
        let allowed = Set(skippableParts.map(\.id))
        guard ids.isStrictSubset(of: allowed) else {
            skipMessage = L("Kies onderdelen en laat minstens één onderdeel actief.")
            return false
        }
        sequence &+= 1
        let sequenceID = String(sequence)
        let request = SkipPartsRequest(sequence_id: sequenceID, obj_list: ids.union(status.skippedIDs).sorted())
        guard publish(["print": request], qos: .qos1) else {
            skipMessage = message
            return false
        }
        skipSequenceID = sequenceID
        skipMessage = L("Skip-opdracht verstuurd. Wacht op bevestiging van de printer.")
        skipTimeout?.cancel()
        skipTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, self?.skipSequenceID == sequenceID else { return }
            self?.skipMessage = L("Geen bevestiging van de skip-opdracht ontvangen.")
            self?.skipSequenceID = nil
        }
        return true
    }

    private struct SkipPartsRequest: Encodable {
        let command = "skip_objects"
        let sequence_id: String
        let obj_list: [Int]
    }

    @discardableResult
    private func sendSetting(_ name: String, _ fields: [String: Any], section: String = "print") -> String? {
        guard phase == .connected, let client else { return nil }
        sequence &+= 1
        let sequenceID = String(sequence)
        var command = fields
        command["command"] = name
        command["sequence_id"] = sequenceID
        guard let data = try? JSONSerialization.data(withJSONObject: [section: command]),
              let body = String(data: data, encoding: .utf8) else { return nil }
        let sent = client.publish(requestTopic, withString: body, qos: .qos1, retained: false) >= 0
        message = sent ? L("Instelling verstuurd. Wacht op bevestiging van de printer.") : L("Instelling kon niet worden verstuurd.")
        return sent ? sequenceID : nil
    }

    func upload(_ job: PrinterJob, configuredModel: String, reusePrinterCopy: Bool = true) {
        guard uploadingJobID == nil, startingJobID == nil, let endpoint else { return }
        guard job.model == configuredModel else {
            message = L("Kies het printermodel dat bij dit printpakket hoort.")
            return
        }
        guard let ca = Bundle.main.url(forResource: "BambuPrinterCA", withExtension: "pem") else {
            message = L("Het printercertificaat ontbreekt in deze build.")
            return
        }

        if reusePrinterCopy, let copy = job.printerCopy, copy.serial == endpoint.serial {
            uploadedJobID = job.id
            uploadedName = copy.path
            message = nil
            refresh()
            return
        }

        let name = "PrintLAN-\(job.id.uuidString).gcode.3mf"
        let progress = Progress(totalUnitCount: -1)
        uploadAttemptJobID = job.id
        uploadProgress = progress
        uploadingJobID = job.id
        uploadedJobID = nil
        uploadedName = nil
        message = nil
        Task {
            defer {
                uploadingJobID = nil
                uploadProgress = nil
            }
            guard !progress.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try FTPSBridge.upload(file: job.file, name: name, host: endpoint.host,
                                          serial: endpoint.serial, code: endpoint.code, ca: ca, progress: progress)
                }
            }.value
            guard !progress.isCancelled else { return }
            switch result {
            case .success:
                uploadedJobID = job.id
                uploadedName = name
                refresh()
            case .failure(let error):
                message = L(error.localizedDescription)
            }
        }
    }

    func usesPrinterCopy(_ job: PrinterJob) -> Bool {
        guard uploadedJobID == job.id, let copy = job.printerCopy else { return false }
        return copy.serial == deviceSerial && copy.path == uploadedName
    }

    func cancelUpload() { uploadProgress?.cancel() }

    enum NozzleCheck { case matches, mismatch, unknown }

    func nozzleCheck(for job: PrinterJob) -> NozzleCheck {
        nozzleCheck(for: job.nozzleDiameters)
    }

    func nozzleCheck(for diameters: [Double]) -> NozzleCheck {
        guard let status, !diameters.isEmpty else { return .unknown }
        var readings = status.toolNozzleDiameters
        if diameters.count == 1, let diameter = status.nozzleDiameter {
            readings[0] = diameter
        }
        let expected = Array(diameters.enumerated())
        if expected.contains(where: { index, diameter in
            readings[index].map { abs($0 - diameter) > 0.001 } == true
        }) { return .mismatch }
        return expected.allSatisfy { readings[$0.offset] != nil } ? .matches : .unknown
    }

    func startRestriction(for job: PrinterJob, configuredModel: String, nozzleConfirmed: Bool, now: Date) -> String? {
        guard phase == .connected, let status, now.timeIntervalSince(status.updatedAt) < 30 else {
            return L("Vernieuw de printerstatus voordat je een opdracht stuurt.")
        }
        guard job.model == configuredModel else { return L("Kies het printermodel dat bij dit printpakket hoort.") }
        if pendingFilament != nil || status.isChangingFilament {
            return L("Wacht tot de printer klaar is met filament wisselen.")
        }
        guard status.isReadyForNewJob else {
            return String(format: L("Printen kan nu niet starten. Printerstatus: %@."), status.activityLabel)
        }
        switch nozzleCheck(for: job) {
        case .matches: return nil
        case .mismatch: return L("De gemonteerde nozzlemaat komt niet overeen met dit printpakket.")
        case .unknown: return nozzleConfirmed ? nil : L("Controleer de gemonteerde nozzlemaat voordat je start.")
        }
    }

    func start(_ job: PrinterJob, configuredModel: String, assignments: [Int: Int], options: PrinterStartOptions,
               nozzleConfirmed: Bool) {
        guard startingJobID == nil, uploadedJobID == job.id, let name = uploadedName else { return }
        if let restriction = startRestriction(for: job, configuredModel: configuredModel,
                                              nozzleConfirmed: nozzleConfirmed, now: Date()) {
            message = restriction
            refresh()
            return
        }
        let resolved: [Int: Int]
        if assignments.isEmpty {
            guard job.canStartWithoutAMS, let filament = job.usedFilaments.first else {
                message = L("Controleer de filamenttoewijzing voordat je start.")
                return
            }
            if let restriction = externalPrintRestriction(for: job) {
                message = restriction
                return
            }
            guard let target = externalPrintTarget(for: job) else { return }
            resolved = [filament: target.id]
        } else {
            guard canStartWithAssignments(job, assignments: assignments) else {
                message = L("Controleer de filamenttoewijzing voordat je start.")
                return
            }
            resolved = assignments
        }
        let useAMS = resolved.values.contains { !PrinterAMSSlot.isExternalID($0) }
        let mapping = (0..<job.filamentCount).map { resolved[$0] ?? -1 }
        let suffix = configuredModel.dropFirst("Bambu Lab ".count)
        let usesSDURL = suffix.hasPrefix("A1") || suffix.hasPrefix("P1")
        let usesIntegerFlags = suffix.hasPrefix("H2") || suffix == "X2D"
        sequence &+= 1
        let basename = name.split(separator: "/").last.map(String.init) ?? name
        var path = URLComponents()
        path.path = "/" + name
        let encodedPath = path.percentEncodedPath
        let request = PrintStartRequest(sequenceID: String(sequence), param: job.platePath,
                                        url: usesSDURL ? "file:///sdcard\(encodedPath)" : "ftp://\(encodedPath)",
                                        file: path.path,
                                        name: basename, md5: job.checksum, useAMS: useAMS,
                                        mapping: mapping, usesIntegerFlags: usesIntegerFlags, options: options)
        if publish(["print": request], qos: .qos1) {
            startedJob = (job, basename)
            startingJobID = job.id
            startSequenceID = request.sequenceID
            message = L("Startopdracht verstuurd. Wacht op de status van de printer.")
            startTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard let self, !Task.isCancelled, self.startSequenceID == request.sequenceID else { return }
                self.finishStart()
                self.message = L("De printer heeft de start niet bevestigd. Controleer de printerstatus.")
                self.refresh()
            }
        }
    }

    private func finishStart() {
        startTimeout?.cancel()
        startTimeout = nil
        startSequenceID = nil
        startingJobID = nil
    }

    private func defaultExternalSpool(for job: PrinterJob, filament: Int) -> Int? {
        if Self.supportsTwoTools(job.model) {
            return job.externalSpoolID(for: filament)
        }
        return job.canStartWithoutAMS ? PrinterAMSSlot.singleExternal : nil
    }

    func externalPrintTarget(for job: PrinterJob) -> (id: Int, spool: PrinterAMSSlot?, material: String)? {
        guard job.canStartWithoutAMS, let filament = job.usedFilaments.first,
              let id = defaultExternalSpool(for: job, filament: filament),
              job.filamentTypes.indices.contains(filament) else { return nil }
        return (id, status?.externalSpools.first { $0.id == id }, job.filamentTypes[filament])
    }

    func externalPrintRestriction(for job: PrinterJob) -> String? {
        guard let target = externalPrintTarget(for: job) else {
            return L("Het printpakket geeft niet aan welke externe spoel bij de nozzle hoort. Slice de bouwplaat opnieuw.")
        }
        guard let spool = target.spool, !spool.material.isEmpty,
              spool.material.caseInsensitiveCompare(target.material) != .orderedSame else { return nil }
        let location = PrinterAMSSlot.externalLocation(target.id, for: job.model)
        return String(format: L("%@ meldt %@. Het printpakket vraagt om %@."), location, spool.material, target.material)
    }

    func printSources(for job: PrinterJob, filament: Int) -> [PrinterAMSSlot] {
        guard let status else { return [] }
        let externalID = defaultExternalSpool(for: job, filament: filament)
        let external = status.externalSpools.filter { $0.id == externalID }
        return external + amsPrintSources(for: job, filament: filament)
    }

    func amsPrintSources(for job: PrinterJob) -> [Int: [PrinterAMSSlot]] {
        Dictionary(uniqueKeysWithValues: job.usedFilaments.map { ($0, amsPrintSources(for: job, filament: $0)) })
    }

    private func amsPrintSources(for job: PrinterJob, filament: Int) -> [PrinterAMSSlot] {
        let tool = Self.supportsTwoTools(job.model) ? job.physicalExtruder(for: filament) : nil
        return amsSlots(feeding: tool)
    }

    func amsSlots(feeding tool: Int?) -> [PrinterAMSSlot] {
        guard let status else { return [] }
        guard let tool else { return status.amsSlots }
        return status.amsSlots.filter { status.amsUnit($0.unit, canFeedTool: tool) }
    }

    func canStartWithAssignments(_ job: PrinterJob, assignments: [Int: Int]) -> Bool {
        guard !job.usedFilaments.isEmpty, Set(assignments.keys) == Set(job.usedFilaments) else { return false }
        return job.usedFilaments.allSatisfy { index in
            guard job.filamentTypes.indices.contains(index),
                  let slot = printSources(for: job, filament: index).first(where: { $0.id == assignments[index] }) else {
                return false
            }
            return slot.material.caseInsensitiveCompare(job.filamentTypes[index]) == .orderedSame
        }
    }

    private struct PrintStartRequest: Encodable {
        let command = "project_file"
        let sequenceID: String
        let param: String
        let url: String
        let file: String
        let name: String
        let md5: String
        let projectID = "0"
        let profileID = "0"
        let taskID = "0"
        let subtaskID = "0"
        let bedType = "auto"
        let useAMS: Bool
        let mapping: [Int]?
        let usesIntegerFlags: Bool
        let options: PrinterStartOptions

        private struct Tray: Encodable {
            let ams_id: Int
            let slot_id: Int
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(command, forKey: .command)
            try values.encode(sequenceID, forKey: .sequenceID)
            try values.encode(param, forKey: .param)
            try values.encode(url, forKey: .url)
            try values.encode(file, forKey: .file)
            try values.encode(name, forKey: .name)
            try values.encode(md5, forKey: .md5)
            try values.encode(projectID, forKey: .projectID)
            try values.encode(profileID, forKey: .profileID)
            try values.encode(taskID, forKey: .taskID)
            try values.encode(subtaskID, forKey: .subtaskID)
            try values.encode(bedType, forKey: .bedType)
            try values.encode(useAMS, forKey: .useAMS)
            try values.encode(options.timelapse, forKey: .timelapse)
            try values.encodeIfPresent(mapping?.map { PrinterAMSSlot.isExternalID($0) ? -1 : $0 }, forKey: .mapping)
            try values.encodeIfPresent(mapping?.map {
                if $0 < 0 { return Tray(ams_id: 255, slot_id: 255) }
                if PrinterAMSSlot.isExternalID($0) { return Tray(ams_id: $0, slot_id: 0) }
                if $0 >= 128 { return Tray(ams_id: $0, slot_id: 0) }
                return Tray(ams_id: $0 / 4, slot_id: $0 % 4)
            }, forKey: .mapping2)
            let flags: [(CodingKeys, Bool)] = [
                (.bedLeveling, options.bedLeveling), (.flowCalibration, options.flowCalibration),
                (.vibrationCalibration, options.vibrationCalibration), (.layerInspection, options.layerInspection)
            ]
            for (key, enabled) in flags {
                if usesIntegerFlags { try values.encode(enabled ? 1 : 0, forKey: key) }
                else { try values.encode(enabled, forKey: key) }
            }
        }

        enum CodingKeys: String, CodingKey {
            case command, param, url, file, md5, timelapse
            case mapping = "ams_mapping", mapping2 = "ams_mapping2"
            case sequenceID = "sequence_id", name = "subtask_name"
            case projectID = "project_id", profileID = "profile_id"
            case taskID = "task_id", subtaskID = "subtask_id"
            case bedType = "bed_type", useAMS = "use_ams", bedLeveling = "bed_leveling"
            case flowCalibration = "flow_cali", vibrationCalibration = "vibration_cali"
            case layerInspection = "layer_inspect"
        }
    }

    private func recentStatus() -> PrinterStatus? {
        guard phase == .connected, let status, Date().timeIntervalSince(status.updatedAt) < 30 else {
            message = L("Vernieuw de printerstatus voordat je een opdracht stuurt.")
            return nil
        }
        return status
    }

    private func publish(section: String, command: String, param: String = "") {
        guard client != nil else { return }
        sequence &+= 1
        let requestingStatus = section == "pushing"
        let request = [section: Request(
            command: command, sequenceID: String(sequence),
            version: requestingStatus ? 1 : nil,
            pushTarget: requestingStatus ? 1 : nil,
            param: requestingStatus || section == "info" ? nil : param
        )]
        publish(request, qos: requestingStatus ? .qos0 : .qos1,
                duringConnection: requestingStatus || section == "info")
    }

    @discardableResult
    private func publish<T: Encodable>(_ request: T, qos: CocoaMQTTQoS, duringConnection: Bool = false) -> Bool {
        guard phase == .connected || duringConnection,
              let client, let data = try? JSONEncoder().encode(request),
              let body = String(data: data, encoding: .utf8) else { return false }
        let sent = client.publish(requestTopic, withString: body, qos: qos, retained: false) >= 0
        if !duringConnection { message = sent ? nil : L("De opdracht kon niet worden verstuurd.") }
        return sent
    }

    private struct Request: Encodable {
        let command: String
        let sequenceID: String
        let version: Int?
        let pushTarget: Int?
        let param: String?

        enum CodingKeys: String, CodingKey {
            case command, version, param
            case sequenceID = "sequence_id"
            case pushTarget = "push_target"
        }
    }

    private struct LightRequest: Encodable {
        let command = "ledctrl"
        let sequenceID: String
        let node: String
        let mode: String
        let onTime = 500
        let offTime = 500
        let loopCount = 1
        let interval = 1000

        enum CodingKeys: String, CodingKey {
            case command
            case sequenceID = "sequence_id"
            case node = "led_node"
            case mode = "led_mode"
            case onTime = "led_on_time"
            case offTime = "led_off_time"
            case loopCount = "loop_times"
            case interval = "interval_time"
        }
    }

    private func closeTransport() {
        finishSpoolSave(L("De verbinding met de printer is verbroken."))
        incomingStatus = nil
        firstReportTimeout?.cancel()
        firstReportTimeout = nil
        let previous = client
        client = nil
        previous?.delegate = nil
        previous?.disconnect()
        previous?.password = nil
        printerIntermediates = []
    }

    private func endConnection(_ message: String?) {
        cancelUpload()
        finishPromptAnswer()
        printerNotices = []
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectDelay = 1
        connectionTarget = nil
        finishStart()
        finishStop(nil)
        finishBedTemperature(nil)
        bedTemperatureRejection = nil
        closeTransport()
        status = nil
        startedJob = nil
        fetchedPlate = nil
        fetchedPartJob = nil
        skipTimeout?.cancel()
        skipSequenceID = nil
        skipMessage = nil
        filamentTimeout?.cancel()
        filamentTimeout = nil
        pendingFilament = nil
        filamentMessage = nil
        filamentMessageSlot = nil
        filamentRejection = nil
        activePartGeneration &+= 1
        firmware = nil
        uploadedJobID = nil
        uploadedName = nil
        phase = .disconnected
        uploadAttemptJobID = nil
        self.message = message
    }

    var endpoint: PrinterLANEndpoint? {
        guard phase == .connected, let client, let password = client.password else { return nil }
        return PrinterLANEndpoint(host: client.host, serial: deviceSerial, code: password,
                                  intermediates: printerIntermediates)
    }

    var selectedPrinterSerial: String? { connectionTarget?.serial }

    func mqtt(_ mqtt: CocoaMQTT, didReceive trust: SecTrust, completionHandler: @escaping (Bool) -> Void) {
        guard mqtt === client else {
            completionHandler(false)
            return
        }
        let chain = BambuTLS.certificateChain(trust)
        let verified = BambuTLS.verify(chain, serial: deviceSerial)
        // The camera service may omit intermediates. Reuse those from this authenticated session,
        // as chain inputs only. The bundled Bambu certificates remain the trust anchors.
        if verified { printerIntermediates = Array(chain.dropFirst()) }
        trustRejected = !verified
        completionHandler(verified)
    }

    func mqtt(_ mqtt: CocoaMQTT, didConnectAck ack: CocoaMQTTConnAck) {
        guard mqtt === client else { return }
        guard ack == .accept else {
            endConnection(L("De printer weigerde de verbinding. Controleer de LAN-toegangscode."))
            return
        }
        mqtt.subscribe(reportTopic, qos: .qos0)
    }

    func mqtt(_ mqtt: CocoaMQTT, didSubscribeTopics success: NSDictionary, failed: [String]) {
        guard mqtt === client else { return }
        guard !failed.contains(reportTopic), success[reportTopic] != nil else {
            endConnection(L("De printer gaf geen toegang tot statusmeldingen."))
            return
        }
        refresh()
        publish(section: "info", command: "get_version")
    }

    func mqtt(_ mqtt: CocoaMQTT, didReceiveMessage message: CocoaMQTTMessage, id: UInt16) {
        guard mqtt === client, message.topic == reportTopic,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: Data(message.payload)) else { return }
        if let version = envelope.info?.module?.first(where: { $0.name == "ota" })?.sw_ver {
            firmware = version
        }
        guard let report = envelope.print ?? envelope.system ?? envelope.xcam else { return }
        if report.command == "stop", let pending = stopSequenceID, report.sequenceID == pending,
           (report.errorNumber?.value ?? 0) != 0 ||
            report.result.map({ $0.lowercased() != "success" }) == true {
            finishStop(.rejected)
        }
        if let pending = pendingNoticeResponse, report.command == pending.command, report.sequenceID == pending.sequence,
           (report.errorNumber?.value ?? 0) != 0 ||
            report.result.map({ $0.lowercased() != "success" }) == true {
            finishPromptAnswer(L("De printer heeft het antwoord op de melding geweigerd."))
        }
        if report.command == "gcode_line", let pending = pendingBedTemperature,
           report.sequenceID == pending.sequenceID,
           (report.errorNumber?.value ?? 0) != 0 ||
            report.result.map({ $0.lowercased() != "success" }) == true {
            bedTemperatureRejection = CommandRejection(report: report)
            finishBedTemperature(L("De printer heeft de wijziging van de bedtemperatuur geweigerd."))
        }
        if report.command == "skip_objects", let pending = skipSequenceID,
           report.sequenceID == nil || report.sequenceID == pending, let result = report.result {
            skipTimeout?.cancel()
            skipSequenceID = nil
            skipMessage = result.lowercased() == "success" ? L("De printer heeft de skip-opdracht geaccepteerd.") :
                L("De printer heeft de skip-opdracht geweigerd.")
        }
        if report.command == "ams_change_filament", let request = pendingFilament?.request,
           report.sequenceID == request.sequence_id {
            if (report.errorNumber?.value ?? 0) != 0 ||
                report.result.map({ $0.lowercased() != "success" }) == true {
                filamentRejection = CommandRejection(report: report)
                finishFilamentChange(L("De printer heeft de filamentopdracht geweigerd."))
            }
        }
        if report.command == "ams_filament_setting", let pending = spoolSaveSequence,
           report.sequenceID == pending {
            if (report.errorNumber?.value ?? 0) != 0 ||
                report.result.map({ $0.lowercased() != "success" }) == true {
                finishSpoolSave(L("De printer heeft de spoelinstellingen geweigerd."))
            } else if report.result != nil || report.errorNumber?.value == 0 {
                finishSpoolSave(nil)
            }
        }
        let settingCommands = ["print_option", "ams_user_setting", "ams_get_rfid",
                               "ams_filament_drying", "skip_objects", "gcode_line", "xcam_control_set",
                               "set_door_stat", "set_against_continued_heating_mode"]
        if let command = report.command,
           PrinterCommand(rawValue: command) != nil || settingCommands.contains(command) ||
                ["print_speed", "ledctrl"].contains(command),
           let result = report.result, result.lowercased() != "success" {
            self.message = L("De printer heeft de opdracht geweigerd. Controleer welke bediening je firmware lokaal toestaat.")
        }
        if let command = report.command,
           settingCommands.contains(command),
           report.result?.lowercased() == "success" {
            self.message = L("De printer heeft de instelling geaccepteerd.")
        }
        if report.command == "project_file",
           let sequence = startSequenceID, report.sequenceID == nil || report.sequenceID == sequence {
            if (report.errorNumber?.value ?? 0) != 0 ||
                report.result.map({ $0.lowercased() != "success" }) == true {
                let rejection = CommandRejection(report: report)
                finishStart()
                startedJob = nil
                if let reason = rejection.reason {
                    self.message = String(format: L("De printer heeft de startopdracht geweigerd: %@"), reason)
                } else if let code = rejection.code {
                    self.message = String(format: L("De printer heeft de startopdracht geweigerd (fout %@)."), String(code))
                } else {
                    self.message = L("De printer heeft de startopdracht geweigerd. Controleer het printerscherm.")
                }
            } else if report.result?.lowercased() == "success" {
                self.message = L("De printer heeft het printpakket geaccepteerd.")
            }
        }
        guard report.hasTelemetry else { return }
        let collecting = phase == .connecting || phase == .reconnecting
        var snapshot = (collecting ? incomingStatus : status) ?? PrinterStatus(
            dismissedDiagnostics: savedDiagnosticDismissals[deviceSerial.uppercased()] ?? [:]
        )
        let previousJob = status?.activePartJob
        let previousControlJob = status?.controlJobID
        let previousVerificationFailure = status?.diagnostics.first(where: \.isCommandVerificationFailure)
        snapshot.apply(report)
        if collecting {
            incomingStatus = snapshot
            guard snapshot.state != nil else { return }
            incomingStatus = nil
        }
        if let pending = pendingNoticeResponse, !snapshot.diagnostics.contains(pending.issue) {
            finishPromptAnswer()
        }
        if let pending = pendingBedTemperature, report.bedTarget?.value == Double(pending.degrees) {
            finishBedTemperature(String(format: L("Bouwplaat ingesteld op %@ °C."), String(pending.degrees)))
        }
        if let feedback = stopFeedback {
            let printActive = snapshot.isPrintInProgress
            if (feedback == .ended && printActive) ||
                (printActive && previousControlJob != nil && previousControlJob != snapshot.controlJobID) {
                finishStop(nil)
            } else if feedback != .ended, let state = report.state?.uppercased(),
                      ["IDLE", "READY", "FINISH", "FAILED"].contains(state) {
                finishStop(.ended)
            } else if feedback == .waiting,
                      let verificationFailure = report.hms?.diagnostics?.first(where: \.isCommandVerificationFailure),
                      previousVerificationFailure == nil ||
                        (verificationFailure.eventTimestamp != nil &&
                         verificationFailure.eventTimestamp != previousVerificationFailure?.eventTimestamp) {
                finishStop(.rejected)
            }
        }
        if let pending = pendingFilament, !snapshot.isChangingFilament {
            switch pending.action {
            case .load(let tool):
                let loaded = tool.map { snapshot.filamentInTool($0) == pending.slot } ??
                    snapshot.loadedSpoolIDs.contains(pending.slot)
                if loaded { finishFilamentChange(L("De printer meldt dat het filament is geladen.")) }
            case .unload:
                if !snapshot.loadedSpoolIDs.contains(pending.slot) {
                    finishFilamentChange(L("De printer meldt dat het filament is ontladen."))
                }
            }
        }
        if previousJob != snapshot.activePartJob || previousControlJob != snapshot.controlJobID {
            fetchedPlate = nil
            fetchedPartJob = nil
            partsMessage = nil
            activePartGeneration &+= 1
            if previousControlJob != nil, !snapshot.isPrintInProgress {
                startedJob = nil
                snapshot.skippedIDs = []
                snapshot.currentLayer = nil
            }
        }
        if let key = startJobIdentity(in: snapshot), let job = startedJob(matching: key),
           uploadedJobID == job.id {
            finishStart()
            uploadedJobID = nil
            uploadedName = nil
            self.message = nil
        } else if startingJobID != nil, snapshot.state == "FAILED", status?.state != "FAILED",
                  startedJob(matching: ActivePartJob(title: snapshot.file, gcodePath: snapshot.gcodeFile,
                                                      filePath: snapshot.reportedFile, subtaskID: snapshot.subtaskID)) != nil {
            finishStart()
        }
        saveDiagnosticDismissals(from: snapshot)
        recordDiagnostics(from: snapshot, report: report)
        capturePrinterNotices(snapshot, previous: status)
        recordFailedPrint(snapshot, previous: status, isFullStatus: report.isFullStatus)
        status = snapshot
        reconnectDelay = 1
        phase = .connected
        firstReportTimeout?.cancel()
        firstReportTimeout = nil
    }

    func mqttDidDisconnect(_ mqtt: CocoaMQTT, withError error: Error?) {
        guard mqtt === client else { return }
        if trustRejected {
            endConnection(L("Het certificaat van de printer kon niet worden gecontroleerd. Controleer het serienummer en de datum op je iPhone."))
            return
        }
        if phase == .connected || phase == .reconnecting || phase == .connecting {
            retryTransport()
            return
        }
        endConnection(phase == .connecting
            ? L("De printerverbinding werd afgebroken. Controleer of lokaal netwerk is toegestaan voor Madake Slicer en of de printer bereikbaar is.")
            : L("De verbinding met de printer is verbroken."))
    }

    func mqtt(_ mqtt: CocoaMQTT, didPublishMessage message: CocoaMQTTMessage, id: UInt16) {}
    func mqtt(_ mqtt: CocoaMQTT, didPublishAck id: UInt16) {}
    func mqtt(_ mqtt: CocoaMQTT, didUnsubscribeTopics topics: [String]) {}
    func mqttDidPing(_ mqtt: CocoaMQTT) {}
    func mqttDidReceivePong(_ mqtt: CocoaMQTT) {}

    private struct Envelope: Decodable {
        let print: PrinterReport?
        let system: PrinterReport?
        let xcam: PrinterReport?
        let info: VersionReport?

        struct VersionReport: Decodable {
            struct Module: Decodable {
                let name: String?
                let sw_ver: String?
            }
            let module: [Module]?
        }
    }
}
