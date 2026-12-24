import Foundation

struct PrinterDiagnosticWord: Decodable {
    let value: UInt32?

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        if let integer = try? field.decode(UInt32.self) {
            value = integer
        } else if let signed = try? field.decode(Int32.self) {
            value = UInt32(bitPattern: signed)
        } else if let string = try? field.decode(String.self) {
            let code = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if code.hasPrefix("0x") {
                value = UInt32(code.dropFirst(2), radix: 16)
            } else if code.count == 9, code.dropFirst(4).first == "-" {
                value = UInt32(code.replacingOccurrences(of: "-", with: ""), radix: 16)
            } else {
                value = UInt32(code) ?? Int32(code).map(UInt32.init(bitPattern:)) ?? UInt32(code, radix: 16)
            }
        } else {
            value = nil
        }
    }
}

struct PrinterFilamentPrompt: Equatable {
    enum Head { case left, right, single }
    enum Step { case feed, checkExtrusion, remove, replace }
    let code: UInt32
    let head: Head
    let step: Step

    init?(code: UInt32) {
        switch code {
        case 0x07FEC006, 0x07FEC009, 0x07FE8006:
            (head, step) = (.left, .feed)
        case 0x07FFC006, 0x07FFC009, 0x07FF8006:
            (head, step) = (.right, .feed)
        case 0x07FEC00A, 0x07FE8007, 0x18FE8007:
            (head, step) = (.left, .checkExtrusion)
        case 0x07FFC00A, 0x07FF8007, 0x18FF8007:
            (head, step) = (.right, .checkExtrusion)
        case 0x12FF8007:
            (head, step) = (.single, .checkExtrusion)
        case 0x07FEC003, 0x07FEC008:
            (head, step) = (.left, .remove)
        case 0x07FFC003, 0x07FFC008:
            (head, step) = (.right, .remove)
        case 0x07FE8030:
            (head, step) = (.left, .replace)
        case 0x07FF8030:
            (head, step) = (.right, .replace)
        default: return nil
        }
        self.code = code
    }

    var title: String {
        switch step {
        case .feed: L("Laad extern filament")
        case .checkExtrusion: L("Controleer de extrusie")
        case .remove: L("Verwijder extern filament")
        case .replace: L("Vervang filament")
        }
    }

    var message: String {
        switch (step, head) {
        case (.feed, .left):
            L("De printer detecteert geen filament van de externe spoel. Voer filament in de PTFE-buis van de linker extruder tot je weerstand voelt.")
        case (.feed, .right):
            L("De printer detecteert geen filament van de externe spoel. Voer filament in de PTFE-buis van de rechter extruder tot je weerstand voelt.")
        case (.checkExtrusion, .left):
            L("Komt er filament uit de linker nozzle? Zo niet, duw het filament iets verder en kies Opnieuw proberen.")
        case (.checkExtrusion, .right):
            L("Komt er filament uit de rechter nozzle? Zo niet, duw het filament iets verder en kies Opnieuw proberen.")
        case (.checkExtrusion, .single):
            L("Komt er filament uit de nozzle? Zo niet, duw het filament iets verder en kies Opnieuw proberen.")
        case (.remove, .left):
            L("Trek het filament uit de externe filamentinvoer van de linker extruder. Kies Doorgaan zodra het filament eruit is.")
        case (.remove, .right):
            L("Trek het filament uit de externe filamentinvoer van de rechter extruder. Kies Doorgaan zodra het filament eruit is.")
        case (.replace, _):
            L("Het filament is op. Vervang het filament op de printer en kies daarna Doorgaan.")
        case (.feed, .single), (.remove, .single):
            L("De printer vraagt om aandacht. Bekijk de aanwijzingen op het printerscherm.")
        }
    }
}

enum PrinterNoticeAction: Int {
    case resumePrint = 2, resumeWithDefects = 3, problemSolved = 4, stopPrint = 5, help = 6
    case confirmExtrusion = 7, retryExtrusion = 8, continueFilament = 9, acknowledge = 11
    case filamentLoaded = 12, recheckNozzle = 24, retry = 34, abortFilament = 51

    var title: String {
        switch self {
        case .resumePrint: L("Hervat")
        case .resumeWithDefects: L("Hervat met printdefecten")
        case .problemSolved: L("Probleem opgelost · hervat")
        case .stopPrint: L("Stop")
        case .help: L("Hulp bij deze melding")
        case .confirmExtrusion: L("Filament komt eruit")
        case .retryExtrusion, .retry: L("Opnieuw proberen")
        case .continueFilament: L("Doorgaan")
        case .acknowledge: "OK"
        case .filamentLoaded: L("Filament geladen · hervat")
        case .recheckNozzle: L("Controleer de nozzle opnieuw")
        case .abortFilament: L("Stop filamentwissel")
        }
    }

    var resumesPrint: Bool {
        switch self {
        case .resumePrint, .resumeWithDefects, .problemSolved, .filamentLoaded: true
        default: false
        }
    }
}

enum OrcaNoticeActions {
    private static let tables: [String: [String: [Int]]] = {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("OrcaProfiles/NoticeActions.json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: [Int]]].self, from: data)) ?? [:]
    }()

    static func actions(for issue: PrinterDiagnostic, deviceType: String) -> [PrinterNoticeAction] {
        if let model = tables[deviceType.uppercased()] {
            return (model[issue.code] ?? []).compactMap(PrinterNoticeAction.init(rawValue:))
        }
        // The confirmation codes below are also reported by LAN clients for older
        // printers that Orca's bundled action tables don't cover.
        if ["07FF8007", "07FE8007", "07FFC00A", "12FF8007"].contains(issue.code),
           issue.filamentPrompt?.step == .checkExtrusion {
            return [.confirmExtrusion, .retryExtrusion]
        }
        return []
    }
}

struct PrinterDiagnostic: Identifiable, Codable, Equatable {
    enum Severity: Int, Codable { case error, warning, information }

    let code: String
    let severity: Severity
    let isHMS: Bool
    let eventTimestamp: String?

    var id: String { code }
    var isCommandVerificationFailure: Bool { isHMS && code == "0500050000010007" }
    var isInvalidSliceAlert: Bool { isHMS && code == "0300400000020003" }
    var isPrintCancellation: Bool {
        guard !isHMS, let value = UInt32(code, radix: 16) else { return false }
        return Self.isCancellationCode(value)
    }

    private static func isCancellationCode(_ code: UInt32) -> Bool {
        code == 0x0300400C || code == 0x400C || code == 0x0500400E
    }

    var filamentPrompt: PrinterFilamentPrompt? {
        guard !isHMS, let value = UInt32(code, radix: 16) else { return nil }
        return PrinterFilamentPrompt(code: value)
    }

    func message(deviceType: String) -> String? {
        if let prompt = filamentPrompt { return prompt.message }
        if isInvalidSliceAlert { return L("De printer heeft het geslicete bestand afgewezen.") }
        if code == "0300400B" { return L("De printer meldt een interne communicatiefout.") }
        if isCommandVerificationFailure {
            return L("De printer kon een opdracht niet verifiëren. Gebruik het printerscherm of Bambu Studio.")
        }
        if isForeignObjectAlert {
            return L("De printer meldt een probleem met de detectie van vreemde voorwerpen.")
        }
        if deviceType == "20P", code == "0501040000030002" { return L("De Z-assen zijn toe aan smering.") }
        switch code {
        case "03008003", "0C00030000030008": return L("Mogelijke spaghetti gedetecteerd. Controleer de print voordat je hervat.")
        case "050003000001000A": return L("De printer meldt een systeemfout. Bekijk de herstelstappen op het printerscherm.")
        case "07FE200000020002": return L("Geen filament van de externe spoel in de linker extruder. Laad filament.")
        case "07FE700000020008", "07FE8012": return L("De printer kon de filamenttoewijzing niet lezen. Kies Hervat om opnieuw te proberen.")
        case "07FE700000020003": return L("Controleer of er filament uit de linker nozzle komt.")
        case "0300120000020001": return L("De voorkap van de printkop is losgeraakt.")
        case "03001E0000010009": return L("Temperatuurregeling van de linker nozzle werkt niet. Controleer of de hotend is geplaatst.")
        case "0300960000030001": return L("De voordeur van de printer staat open.")
        case "05004004": return L("De printer is bezig. Wacht tot de huidige taak klaar is.")
        case "0500040000030057": return L("De print is klaar. De printer zuivert de lucht.")
        default: return nil
        }
    }

    var isForeignObjectAlert: Bool {
        switch code {
        case "0C00030000020010", "0C00030000020012", "03008017", "0500806E": true
        default: false
        }
    }

    var displayCode: String {
        stride(from: 0, to: code.count, by: 4).map { String(code.dropFirst($0).prefix(4)) }
            .joined(separator: isHMS ? " " : "-")
    }

    init(printError: UInt32) {
        code = String(format: "%08X", printError)
        severity = Self.isCancellationCode(printError) || PrinterFilamentPrompt(code: printError) != nil ? .information : .error
        isHMS = false
        eventTimestamp = nil
    }

    init(attribute: UInt32, hmsCode: UInt32, eventTimestamp: String?) {
        code = String(format: "%08X%08X", attribute & 0xFFFFFF00, hmsCode)
        switch hmsCode >> 16 {
        case 1, 2: severity = .error
        case 4: severity = .information
        default: severity = .warning
        }
        isHMS = true
        self.eventTimestamp = eventTimestamp
    }
}

struct PrinterDiagnosticLogEntry: Identifiable, Codable {
    let id: UUID
    let diagnostic: PrinterDiagnostic
    let firstSeen: Date

    init(diagnostic: PrinterDiagnostic, firstSeen: Date) {
        id = UUID()
        self.diagnostic = diagnostic
        self.firstSeen = firstSeen
    }
}

struct PrinterFailureLogEntry: Identifiable, Codable {
    let id: UUID
    var jobID: String?
    var filename: String?
    let firstSeen: Date
    let stage: Int?
    var fault: PrinterDiagnostic?
    var relatedErrors: [PrinterDiagnostic]
    var dismissed = false

    init(jobID: String?, filename: String?, stage: Int?, fault: PrinterDiagnostic?, relatedErrors: [PrinterDiagnostic]) {
        id = UUID()
        self.jobID = jobID
        self.filename = filename
        firstSeen = Date()
        self.stage = stage
        self.fault = fault
        self.relatedErrors = relatedErrors
    }

    func matches(jobID: String?, filename: String?) -> Bool {
        if let jobID, let recordedID = self.jobID { return jobID == recordedID }
        return filename == self.filename || filename == nil || self.filename == nil
    }
}

struct PrinterHMSReport: Decodable {
    private struct Item: Decodable {
        let attr: PrinterDiagnosticWord?
        let code: PrinterDiagnosticWord?
        let eventTimestamp: String?

        private enum CodingKeys: String, CodingKey {
            case attr, code
            case eventTimestamp = "ts_unix"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            attr = try values.decodeIfPresent(PrinterDiagnosticWord.self, forKey: .attr)
            code = try values.decodeIfPresent(PrinterDiagnosticWord.self, forKey: .code)
            let timestamp = (try? values.decode(String.self, forKey: .eventTimestamp))
                ?? (try? values.decode(UInt64.self, forKey: .eventTimestamp)).map(String.init)
            eventTimestamp = timestamp.flatMap { $0.count == 14 && $0.allSatisfy(\.isNumber) ? $0 : nil }
        }
    }

    let diagnostics: [PrinterDiagnostic]?

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        diagnostics = (try? field.decode([Item].self))?.compactMap { item in
            guard let attribute = item.attr?.value, let code = item.code?.value, code != 0 else { return nil }
            return PrinterDiagnostic(attribute: attribute, hmsCode: code, eventTimestamp: item.eventTimestamp)
        }
    }
}
