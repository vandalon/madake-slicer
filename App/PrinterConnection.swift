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

    static func temperatureLimit(for dryer: PrinterAMSReport.Unit, materials: [String]) -> Int {
        materials.compactMap { temperature(for: $0, dryer: dryer) }.min() ?? dryer.maxDryingTemperature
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
        else { value = nil }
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

            var loadedSlot: Int? {
                guard let raw = snow?.value, (0...65535).contains(raw), raw.rounded() == raw else { return nil }
                let bits = Int(raw)
                let unit = bits >> 8
                let position = bits & 255
                if (0...25).contains(unit), (0...3).contains(position) { return unit * 4 + position }
                if (128...135).contains(unit), position == 0 { return unit }
                if position == 0, unit == PrinterAMSSlot.externalMain || unit == PrinterAMSSlot.externalAuxiliary { return unit }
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
    let extruder: Extruder?
    let ctc: Chamber?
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

    var title: String {
        switch self {
        case .nozzle(let tool): tool.map { $0 == 1 ? L("Links") : L("Rechts") } ?? L("Nozzle")
        case .bed: L("Bouwplaat")
        case .chamber: L("Kamer")
        }
    }

    var max: Int {
        switch self {
        case .nozzle: 300
        case .bed: 100
        case .chamber: 60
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

    var remainingPercent: Int? {
        guard [tagUID, trayUUID].compactMap({ $0 }).contains(where: { value in
            let hex = value.filter { $0 != "-" }
            return !hex.isEmpty && hex.allSatisfy(\.isHexDigit) && hex.contains(where: { $0 != "0" })
        }) else { return nil }
        return reportedRemaining
    }

    static let externalMain = 255
    static let externalAuxiliary = 254
    var isExternal: Bool { id == Self.externalMain || id == Self.externalAuxiliary }

    var filamentChangeTemperature: Int {
        guard let low, let high, (130...350).contains(low), (low...350).contains(high) else { return -1 }
        return (low + high) / 2
    }

    var shortLocation: String {
        if isExternal { return L(id == Self.externalMain ? "Externe hoofdspoel" : "Externe hulpspoel") }
        return unit >= 128 ? "HT\(unit - 127)" : "A\(unit + 1)-\(slot + 1)"
    }

    var label: String {
        if isExternal { return shortLocation }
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
    var remainingReportedAt = Date()
    var gcodeFile: String?
    var reportedFile: String?
    var subtaskID: String?
    var skippedIDs: Set<Int> = []
    var currentLayer: Int?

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

    var reportedDiagnostics: [PrinterDiagnostic] {
        var issues = hmsDiagnostics.sorted { $0.severity.rawValue < $1.severity.rawValue }
        if let code = printError ?? motionError, code != 0 {
            issues.insert(PrinterDiagnostic(printError: code), at: 0)
        }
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
    var amsUnits: [PrinterAMSReport.Unit] = []
    var options: [PrinterSetting: Bool] = [:]
    private var capabilities: UInt64?
    private var configuration: UInt64?
    private var legacyFlags: UInt64?
    private var cameraConfiguration: UInt64?
    private var additionalCapabilities: UInt64?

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
    private(set) var currentLegacySlot: Int?
    private(set) var loadedSlotsByTool: [Int: Int] = [:]
    private(set) var hasPerToolSlotReport = false
    private var filamentPresentByTool: [Int: Bool] = [:]
    private var legacyFilamentPresent: Bool?
    private var packedExtruderBusy = false
    private var amsActivity: Int?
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

    var isChangingFilament: Bool {
        packedExtruderBusy || [1, 2, 4, 7, 16].contains(amsActivity ?? 0)
    }

    func filamentInTool(_ tool: Int) -> Int? {
        filamentPresentByTool[tool] == false ? nil : loadedSlotsByTool[tool]
    }

    var currentFilamentSlot: Int? {
        if legacyFilamentPresent == false { return nil }
        if let currentLegacySlot { return currentLegacySlot }
        // Older single-extruder printers can report only the filament sensor with no AMS.
        return legacyFilamentPresent == true && amsUnits.isEmpty &&
            externalSpools.contains(where: { $0.id == PrinterAMSSlot.externalMain })
            ? PrinterAMSSlot.externalMain : nil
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
    var updatedAt = Date()

    var stateLabel: String {
        switch state?.uppercased() {
        case "IDLE", "READY": L("Gereed")
        case "RUNNING": L("Print bezig")
        case "PREPARE": L("Voorbereiden")
        case "PAUSE": L("Gepauzeerd")
        case "FINISH": L("Afgerond")
        case "FAILED": L("Mislukt")
        case .some(let state): state
        case nil: L("Status onbekend")
        }
    }

    var isPrinting: Bool { state?.uppercased() == "RUNNING" }
    var isPaused: Bool { state?.uppercased() == "PAUSE" }
    var isReadyForNewJob: Bool {
        guard let state else { return false }
        return ["IDLE", "READY", "FINISH"].contains(state.uppercased())
    }

    mutating func apply(_ report: PrinterReport) {
        let nextState = report.state?.uppercased()
        let previousState = state?.uppercased()
        let changedJob = subtaskID != nil && report.subtaskID != nil && report.subtaskID != subtaskID
        let updatesDiagnostics = report.isFullStatus || report.printError?.value != nil ||
            report.motionError?.value != nil || report.hms?.diagnostics != nil
        let previousDiagnostics = updatesDiagnostics && !changedJob ? reportedDiagnostics : []
        let errorsBeforeResume = !changedJob && previousState == "PAUSE" && nextState == "RUNNING"
            ? reportedDiagnostics.filter { $0.severity == .error }.map(\.id) : []
        if previousState != "PAUSE", nextState == "PAUSE" {
            resumedErrorIDs.removeAll()
        }
        let newPause = previousState != nil && previousState != "PAUSE" && nextState == "PAUSE"
        if let state = report.state { self.state = state }
        if let file = report.file { self.file = file }
        if let gcodeFile = report.gcodeFile { self.gcodeFile = gcodeFile }
        if let reportedFile = report.reportedFile { self.reportedFile = reportedFile }
        if let subtaskID = report.subtaskID {
            if let previous = self.subtaskID, previous != subtaskID {
                printError = nil
                motionError = nil
                resumedErrorIDs.removeAll()
            }
            self.subtaskID = subtaskID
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
        if let progress = report.progress { self.progress = min(100, max(0, progress)) }
        if let minutesRemaining = report.minutesRemaining {
            self.minutesRemaining = max(0, min(minutesRemaining, 525_600))
            remainingReportedAt = Date()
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
        for (fan, reading) in report.fanReadings {
            if let value = reading.value, (0...15).contains(value) {
                fans[fan] = Int((value * 100 / 15).rounded())
            }
        }
        for (heater, reading) in report.heaterReadings {
            if let value = reading.value, (0...500).contains(value) { targets[heater] = Int(value) }
        }
        if let bits = report.device?.extruder?.state?.value {
            packedExtruderBusy = bits & (1 << 19) != 0
        }
        if let raw = report.amsStatus?.value, (0...65535).contains(raw) {
            amsActivity = Int(raw) >> 8
        }
        if let reading = report.filamentSensor?.value { legacyFilamentPresent = reading != 0 }
        if let bits = report.amsProtocolFlags?.value { amsProtocolFlags = bits }
        if let bits = report.accessories?.value { accessoryFlags = bits }
        if report.configuration != nil && report.capabilities != nil &&
            report.accessories != nil && report.deviceStatus != nil {
            newProtocol = true
        }
        for tool in report.device?.extruder?.info ?? [] {
            guard let id = tool.id?.value, id == 0 || id == 1 else { continue }
            if let temperature = PrinterTemperature(tool.temp?.value) {
                toolTemperatures[Int(id)] = temperature
            }
            if let bits = tool.info?.value { filamentPresentByTool[Int(id)] = bits & 2 != 0 }
            if tool.snow?.value != nil {
                hasPerToolSlotReport = true
                loadedSlotsByTool[Int(id)] = tool.loadedSlot
            }
        }
        if let raw = report.ams?.tray_now?.value, raw.rounded() == raw {
            if raw == Double(PrinterAMSSlot.externalAuxiliary) {
                currentLegacySlot = PrinterAMSSlot.externalMain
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
        if let ams = report.ams { amsSlots = ams.mergedSlots(amsSlots) }
        if let external = report.externalSlots {
            externalSpools = external
        }

        for (setting, value) in report.optionReadings { options[setting] = value }
        if let rtsp = report.ipcam?.rtsp_url { rtspDisabled = rtsp.lowercased() == "disable" }
        if let brtc = report.ipcam?.brtc_service { brtcEnabled = brtc == "enable" }
        if let bits = report.capabilities?.value { capabilities = bits }
        if let bits = report.configuration?.value { configuration = bits }
        if let bits = report.legacyFlags?.value { legacyFlags = bits }
        if let bits = report.cameraSettings?.cfg?.value { cameraConfiguration = bits }
        if let bits = report.additionalCapabilities?.value { additionalCapabilities = bits }
        if report.state != nil { updatedAt = Date() }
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
    let legacyFlags: PrinterConfigBits?
    let additionalCapabilities: PrinterConfigBits?
    let command: String?
    let statusMessageType: PrinterDiagnosticWord?
    let sequenceID: String?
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
    let subtaskID: String?
    let skippedIDs: [Int]?
    let currentLayer: Int?
    let progress: Int?
    let minutesRemaining: Int?
    let nozzle: Double?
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
                switch tray.id?.value {
                case Double(Slot.externalMain): return (Slot.externalMain, tray)
                case Double(Slot.externalAuxiliary): return (Slot.externalAuxiliary, tray)
                default: return nil
                }
            }
        } else if let externalTray {
            entries = [(Slot.externalMain, externalTray)]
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
    let refill: PrinterSwitch?
    let recovery: PrinterSwitch?
    let sound: PrinterSwitch?
    let tangle: PrinterSwitch?

    var optionReadings: [(PrinterSetting, Bool)] {
        let readings: [(PrinterSetting, PrinterSwitch?)] = [
            (.filamentBackup, refill), (.recovery, recovery), (.sound, sound), (.tangleDetection, tangle)
        ]
        return readings.compactMap { setting, reading in reading?.value.map { (setting, $0) } }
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
        case sequenceID = "sequence_id"
        case state = "gcode_state"
        case file = "subtask_name"
        case gcodeFile = "gcode_file", reportedFile = "file", subtaskID = "subtask_id"
        case skippedIDs = "s_objs", currentLayer = "layer_num"
        case progress = "mc_percent"
        case minutesRemaining = "mc_remaining_time"
        case nozzle = "nozzle_temper"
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
        case externalTray = "vt_tray", virtualTrays = "vir_slot"
        case legacyFlags = "home_flag", additionalCapabilities = "fun2"
    }

    // LAN status reports omit msg or use 0 for a full snapshot. A msg of 1 is a delta.
    var isFullStatus: Bool {
        command == "push_status" && (statusMessageType == nil || statusMessageType?.value == 0)
    }

    var hasTelemetry: Bool {
        isFullStatus || state != nil || file != nil || gcodeFile != nil || reportedFile != nil || skippedIDs != nil || currentLayer != nil || progress != nil || minutesRemaining != nil ||
            printError?.value != nil || motionError?.value != nil || hms?.diagnostics != nil ||
            capabilities?.value != nil || configuration?.value != nil || cameraSettings?.cfg?.value != nil ||
            legacyFlags?.value != nil || additionalCapabilities?.value != nil ||
            externalTray != nil || virtualTrays != nil || amsStatus?.value != nil ||
            filamentSensor?.value != nil || amsProtocolFlags?.value != nil || accessories?.value != nil ||
            device?.extruder?.state?.value != nil ||
            nozzle != nil || bed != nil || chamber != nil || speedLevel != nil || lights != nil || ams != nil || ipcam != nil || !fanReadings.isEmpty || !heaterReadings.isEmpty || !optionReadings.isEmpty || device?.extruder?.info != nil || device?.ctc?.info?.temp != nil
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
        case .recovery: L("Hervatten na stroomuitval")
        case .sound: L("Meldingsgeluiden")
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
    enum Phase { case disconnected, connecting, connected }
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

    @Published private(set) var uploadingJobID: UUID?
    @Published private(set) var uploadProgress: Progress?
    @Published private(set) var uploadedJobID: UUID?

    private var uploadedName: String?
    private var client: CocoaMQTT?
    private var deviceSerial = ""
    private static let diagnosticLogKey = "printLANDiagnosticLog"
    @Published private var diagnosticLogs: [String: [PrinterDiagnosticLogEntry]] = {
        guard let data = UserDefaults.standard.data(forKey: diagnosticLogKey) else { return [:] }
        return (try? JSONDecoder().decode([String: [PrinterDiagnosticLogEntry]].self, from: data)) ?? [:]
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
    @Published private(set) var partsMessage: String?
    @Published private(set) var skipMessage: String?
    private var skipSequenceID: String?
    private var skipTimeout: Task<Void, Never>?
    @Published private var fetchedPlate: PrinterJob.ActivePlate?
    private var fetchedPartJob: ActivePartJob?
    private var activePartGeneration = 0
    private var sequence: UInt32 = 0
    private var firstReportTimeout: Task<Void, Never>?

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
        let certificates = BambuTLS.certificates
        guard !certificates.isEmpty, FTPSBridge.isAvailable else {
            message = L("De Bambu-certificaten konden niet worden geladen.")
            return
        }

        trustRejected = false
        deviceSerial = serial
        let mqtt = CocoaMQTT(clientID: "PrintLAN-\(UUID().uuidString.prefix(12))", host: host, port: 8883)
        mqtt.logLevel = .off
        mqtt.username = "bblp"
        mqtt.password = accessCode
        mqtt.enableSSL = true
        mqtt.tlsServerName = serial
        mqtt.manuallyEvaluateTrust = true
        mqtt.trustedServerCertificates = certificates
        mqtt.usesSystemTrustStore = false
        mqtt.delegateQueue = .main
        mqtt.delegate = self
        client = mqtt
        phase = .connecting
        guard mqtt.connect(timeout: 10) else {
            endConnection(L("De printerverbinding kon niet worden gestart."))
            return
        }
        firstReportTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, self?.phase == .connecting else { return }
            self?.endConnection(L("Geen status ontvangen. Controleer LAN-modus, serienummer en toegangscode."))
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
        diagnosticLogs[serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()] ?? []
    }

    private func recordDiagnostics(from snapshot: PrinterStatus) {
        let printer = deviceSerial.uppercased()
        guard !isDemo, !printer.isEmpty else { return }
        let existing = diagnosticLogs[printer] ?? []
        let unseen = snapshot.reportedDiagnostics.filter { issue in
            !existing.contains { entry in
                entry.diagnostic.id == issue.id && entry.diagnostic.eventTimestamp == issue.eventTimestamp
            }
        }
        guard !unseen.isEmpty else { return }
        let receivedAt = Date()
        let additions = unseen.map { PrinterDiagnosticLogEntry(diagnostic: $0, firstSeen: receivedAt) }
        diagnosticLogs[printer] = Array((additions + existing).prefix(50))
        if let data = try? JSONEncoder().encode(diagnosticLogs) {
            UserDefaults.standard.set(data, forKey: Self.diagnosticLogKey)
        }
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
        guard let status = recentStatus() else {
            if command == .stop { finishStop(.unconfirmed) }
            return
        }
        switch command {
        case .pause where !status.isPrinting, .resume where !status.isPaused:
            return
        case .stop:
            guard status.isPrinting || status.isPaused, stopFeedback != .waiting else { return }
            sendStop()
        default:
            publish(section: "print", command: command.rawValue)
        }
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
            setBedTemperature(degrees)
            return
        }
        guard let status = recentStatus(), status.isReadyForNewJob || status.isPrinting || status.isPaused,
              (0...heater.max).contains(degrees) else { return }
        switch heater {
        case .nozzle(let tool):
            if let tool {
                guard Self.supportsTwoTools(model), status.toolTemperatures[tool] != nil else { return }
            } else {
                guard status.nozzle != nil else { return }
            }
        case .bed: return
        case .chamber:
            guard status.chamber != nil, model == "Bambu Lab X2D" || model.hasPrefix("Bambu Lab H2") else { return }
        }
        publish(section: "print", command: "gcode_line", param: heater.command(for: degrees) + "\n")
    }

    private func setBedTemperature(_ degrees: Int) {
        bedTemperatureRejection = nil
        guard let status = recentStatus(),
              status.isReadyForNewJob || status.isPrinting || status.isPaused,
              status.bed != nil, (0...PrinterHeater.bed.max).contains(degrees) else {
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

    static func supportsTwoTools(_ model: String) -> Bool {
        model == "Bambu Lab X2D" || model.hasPrefix("Bambu Lab H2D") || model == "Bambu Lab H2C"
    }

    func setFan(_ fan: PrinterFan, percent: Int) {
        guard let status = recentStatus(), status.fans[fan] != nil,
              (status.isReadyForNewJob || status.isPrinting || status.isPaused), (0...100).contains(percent) else { return }
        let pwm = Int((Double(percent) * 255 / 100).rounded())
        publish(section: "print", command: "gcode_line", param: "M106 P\(fan.rawValue) S\(pwm)\n")
    }

    func setPrinterSetting(_ setting: PrinterSetting, enabled: Bool) {
        guard let status = recentStatus(), status.isReadyForNewJob,
              !setting.needsAMS || !status.amsUnits.isEmpty,
              (setting == .tangleDetection ? status.filamentTangleProtection : status.options[setting]) != nil else { return }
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
        guard let status = recentStatus(), status.isReadyForNewJob,
              status.amsSlots.contains(where: { $0.id == slot.id }) else { return }
        sendSetting("ams_get_rfid", ["ams_id": slot.unit, "slot_id": slot.slot])
    }

    func filamentActions(for slot: PrinterAMSSlot) -> [PrinterFilamentAction] {
        guard !isDemo, phase == .connected, pendingFilament == nil,
              let status, status.isReadyForNewJob, !status.isChangingFilament,
              let current = (slot.isExternal ? status.externalSpools : status.amsSlots)
                .first(where: { $0.id == slot.id }),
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

    func changeFilament(_ slot: PrinterAMSSlot, action: PrinterFilamentAction) {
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
        switch action {
        case .load(let destination):
            tool = destination
            unit = current.isExternal && !status.usesNewFilamentProtocol
                ? PrinterAMSSlot.externalAuxiliary : current.unit
            target = unit < 16 ? unit * 4 + current.slot : unit
            position = current.slot
            let previous = destination.flatMap { status.filamentInTool($0) } ??
                (status.loadedSpoolIDs.count == 1 ? status.loadedSpoolIDs.first : nil)
            let previousSlot = (status.amsSlots + status.externalSpools).first { $0.id == previous }
            sourceTemperature = previousSlot?.filamentChangeTemperature ?? (current.isExternal ? current.filamentChangeTemperature : -1)
            targetTemperature = current.filamentChangeTemperature
        case .unload:
            tool = nil
            unit = current.unit
            target = 255
            position = 255
            sourceTemperature = current.filamentChangeTemperature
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

    func setFilament(_ slot: PrinterAMSSlot, profile: AMSFilamentProfile, color: String) {
        let hex = color.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#")))
        guard let status = recentStatus(), status.isReadyForNewJob,
              (slot.isExternal ? status.externalSpools : status.amsSlots).contains(where: { $0.id == slot.id }),
              hex.range(of: "^[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else { return }
        var fields: [String: Any] = [
            "ams_id": slot.unit, "slot_id": slot.slot, "tray_id": slot.isExternal ? PrinterAMSSlot.externalAuxiliary : slot.slot,
            "tray_id_name": profile.name, "tray_info_idx": profile.id, "tray_type": profile.type,
            "tray_color": hex.uppercased() + "FF", "nozzle_temp_min": profile.low,
            "nozzle_temp_max": profile.high
        ]
        if slot.isExternal { fields["setting_id"] = "" }
        sendSetting("ams_filament_setting", fields)
    }

    func setDrying(unit: Int, material: String, temperature: Int, hours: Int, rotate: Bool, enabled: Bool) {
        guard phase == .connected, let sensor = status?.amsUnits.first(where: { $0.unitID == unit && $0.canDry }) else {
            message = L("De printer meldt geen ondersteunde AMS-droger.")
            return
        }
        if enabled {
            guard let status = recentStatus() else { return }
            guard status.isReadyForNewJob, !sensor.dryingInProgress else {
                message = L("Start drogen wanneer de printer gereed is en de AMS niet al droogt.")
                return
            }
            let materials = status.amsSlots.filter { $0.unit == unit }.map(\.material)
            guard materials.contains(material) else {
                message = L("Kies eerst een materiaal dat de AMS voor deze unit meldt.")
                return
            }
            guard (35...AMSDryingPreset.temperatureLimit(for: sensor, materials: materials)).contains(temperature),
                  (1...12).contains(hours) else {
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
        guard let startedJob else { return nil }
        let expected = startedJob.remoteName
        let names = [key.title, key.gcodePath, key.filePath]
            .compactMap { $0?.split(separator: "/").last.map(String.init) }
        guard names.contains(expected) ||
                names.contains(expected.replacingOccurrences(of: ".gcode.3mf", with: "")) else { return nil }
        return startedJob.job.activePlate
    }

    var skippableParts: [PrinterJob.Part] {
        let skipped = status?.skippedIDs ?? []
        return (activePartPlate?.parts ?? []).filter { !skipped.contains($0.id) }
    }

    func loadActiveParts() async {
        guard !loadingParts, skippableParts.isEmpty, let key = status?.activePartJob,
              let endpoint, let activeClient = client,
              let ca = Bundle.main.url(forResource: "BambuPrinterCA", withExtension: "pem") else { return }
        let paths = key.archivePaths
        guard !paths.isEmpty else { return }
        loadingParts = true
        partsMessage = nil
        let generation = activePartGeneration
        defer { loadingParts = false }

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
                                                ca: ca, progress: progress)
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
        guard !Task.isCancelled, client === activeClient, activePartGeneration == generation,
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

    func importActiveParts(_ url: URL) async {
        guard !loadingParts, let key = status?.activePartJob else { return }
        loadingParts = true
        partsMessage = nil
        let generation = activePartGeneration
        defer { loadingParts = false }
        let plate = await Task.detached(priority: .userInitiated) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            return try? PrinterJob.readActivePlate(file: url, reportedPlate: key.plate)
        }.value
        guard activePartGeneration == generation, status?.activePartJob == key else { return }
        fetchedPartJob = key
        fetchedPlate = plate
        if plate?.parts.isEmpty != false { partsMessage = L("Het gekozen bestand bevat geen leesbare objectlijst voor de actieve bouwplaat.") }
    }

    @discardableResult
    func skipParts(_ ids: Set<Int>) -> Bool {
        guard let status = recentStatus(), !ids.isEmpty else {
            skipMessage = L("Vernieuw de printerstatus voordat je een opdracht stuurt.")
            return false
        }
        guard status.currentLayer.map({ $0 >= 2 }) ?? true else {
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

    private func sendSetting(_ name: String, _ fields: [String: Any], section: String = "print") {
        guard let client else { return }
        sequence &+= 1
        var command = fields
        command["command"] = name
        command["sequence_id"] = String(sequence)
        guard let data = try? JSONSerialization.data(withJSONObject: [section: command]),
              let body = String(data: data, encoding: .utf8) else { return }
        let sent = client.publish(requestTopic, withString: body, qos: .qos1, retained: false) >= 0
        message = sent ? L("Instelling verstuurd. Wacht op bevestiging van de printer.") : L("Instelling kon niet worden verstuurd.")
    }

    func upload(_ job: PrinterJob, configuredModel: String) {
        guard uploadingJobID == nil, let endpoint, let activeClient = client else { return }
        guard job.model == configuredModel else {
            message = L("Kies het printermodel dat bij dit printpakket hoort.")
            return
        }
        guard let status = recentStatus(), status.isReadyForNewJob,
              let ca = Bundle.main.url(forResource: "BambuPrinterCA", withExtension: "pem") else {
            message = L("De printer moet gereed zijn voordat je een pakket uploadt.")
            return
        }

        let name = "PrintLAN-\(job.id.uuidString).gcode.3mf"
        let progress = Progress(totalUnitCount: -1)
        uploadProgress = progress
        uploadingJobID = job.id
        uploadedJobID = nil
        uploadedName = nil
        message = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try FTPSBridge.upload(file: job.file, name: name, host: endpoint.host,
                                          serial: endpoint.serial, code: endpoint.code, ca: ca, progress: progress)
                }
            }.value
            uploadingJobID = nil
            uploadProgress = nil
            guard client === activeClient else { return }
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

    func cancelUpload() { uploadProgress?.cancel() }

    func start(_ job: PrinterJob, configuredModel: String, assignments: [Int: Int], options: PrinterStartOptions) {
        guard job.model == configuredModel,
              uploadedJobID == job.id, let name = uploadedName else { return }
        guard let status = recentStatus(), status.isReadyForNewJob else {
            message = L("De printer meldt zich nog niet als gereed voor een nieuwe print.")
            return
        }
        let useAMS = !assignments.isEmpty
        guard useAMS ? canStartWithAMS(job, assignments: assignments) : job.canStartWithoutAMS else {
            message = L("Controleer de filamenttoewijzing voordat je start.")
            return
        }
        let mapping = useAMS ? job.filamentUsage.indices.map { assignments[$0] ?? -1 } : nil
        let suffix = configuredModel.dropFirst("Bambu Lab ".count)
        let usesSDURL = suffix.hasPrefix("A1") || suffix.hasPrefix("P1")
        let usesIntegerFlags = suffix.hasPrefix("H2") || suffix == "X2D"
        sequence &+= 1
        let request = PrintStartRequest(sequenceID: String(sequence), param: job.platePath,
                                        url: usesSDURL ? "file:///sdcard/\(name)" : "ftp:///\(name)",
                                        file: "/\(name)",
                                        name: name, md5: job.checksum, useAMS: useAMS,
                                        mapping: mapping, usesIntegerFlags: usesIntegerFlags, options: options)
        if publish(["print": request], qos: .qos1) {
            startedJob = (job, name)
            uploadedJobID = nil
            uploadedName = nil
            message = L("Startopdracht verstuurd. Wacht op de status van de printer.")
        }
    }

    func canStartWithAMS(_ job: PrinterJob, assignments: [Int: Int]) -> Bool {
        guard let status, !job.usedFilaments.isEmpty,
              Set(assignments.keys) == Set(job.usedFilaments) else { return false }
        return job.usedFilaments.allSatisfy { index in
            guard job.filamentTypes.indices.contains(index),
                  let slot = status.amsSlots.first(where: { $0.id == assignments[index] }) else { return false }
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
            try values.encodeIfPresent(mapping, forKey: .mapping)
            try values.encodeIfPresent(mapping?.map {
                if $0 < 0 { return Tray(ams_id: 255, slot_id: 255) }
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
        publish(request, qos: requestingStatus ? .qos0 : .qos1)
    }

    @discardableResult
    private func publish<T: Encodable>(_ request: T, qos: CocoaMQTTQoS) -> Bool {
        guard let client, let data = try? JSONEncoder().encode(request),
              let body = String(data: data, encoding: .utf8) else { return false }
        let sent = client.publish(requestTopic, withString: body, qos: qos, retained: false) >= 0
        message = sent ? nil : L("De opdracht kon niet worden verstuurd.")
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

    private func endConnection(_ message: String?) {
        finishStop(nil)
        finishBedTemperature(nil)
        bedTemperatureRejection = nil
        cancelUpload()
        firstReportTimeout?.cancel()
        firstReportTimeout = nil
        let previous = client
        client = nil
        previous?.delegate = nil
        previous?.disconnect()
        previous?.password = nil
        status = nil
        printerIntermediates = []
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
        self.message = message
    }

    var endpoint: PrinterLANEndpoint? {
        guard phase == .connected, let client, let password = client.password else { return nil }
        return PrinterLANEndpoint(host: client.host, serial: deviceSerial, code: password,
                                  intermediates: printerIntermediates)
    }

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
        let settingCommands = ["print_option", "ams_user_setting", "ams_get_rfid", "ams_filament_setting",
                               "ams_filament_drying", "skip_objects", "gcode_line", "xcam_control_set",
                               "set_door_stat", "set_against_continued_heating_mode"]
        if let command = report.command,
           PrinterCommand(rawValue: command) != nil || settingCommands.contains(command) ||
                ["print_speed", "ledctrl", "project_file"].contains(command),
           let result = report.result, result.lowercased() != "success" {
            self.message = L("De printer heeft de opdracht geweigerd. Controleer welke bediening je firmware lokaal toestaat.")
        }
        if let command = report.command,
           settingCommands.contains(command),
           report.result?.lowercased() == "success" {
            self.message = L("De printer heeft de instelling geaccepteerd.")
        }
        if report.command == "project_file", report.result?.lowercased() == "success" {
            self.message = L("De printer heeft het printpakket geaccepteerd.")
        }
        guard report.hasTelemetry else { return }
        var snapshot = status ?? PrinterStatus(
            dismissedDiagnostics: savedDiagnosticDismissals[deviceSerial.uppercased()] ?? [:]
        )
        let previousJob = snapshot.activePartJob
        let previousVerificationFailure = snapshot.diagnostics.first(where: \.isCommandVerificationFailure)
        snapshot.apply(report)
        if let pending = pendingBedTemperature, report.bedTarget?.value == Double(pending.degrees) {
            finishBedTemperature(String(format: L("Bouwplaat ingesteld op %@ °C."), String(pending.degrees)))
        }
        if let feedback = stopFeedback {
            let printActive = snapshot.isPrinting || snapshot.isPaused
            if (feedback == .ended && printActive) ||
                (printActive && previousJob != nil && previousJob != snapshot.activePartJob) {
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
        if previousJob != snapshot.activePartJob {
            fetchedPlate = nil
            fetchedPartJob = nil
            partsMessage = nil
            activePartGeneration &+= 1
            if previousJob != nil, snapshot.activePartJob == nil {
                startedJob = nil
                snapshot.skippedIDs = []
                snapshot.currentLayer = nil
            }
        }
        saveDiagnosticDismissals(from: snapshot)
        recordDiagnostics(from: snapshot)
        status = snapshot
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
