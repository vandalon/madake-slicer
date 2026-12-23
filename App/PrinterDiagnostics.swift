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

struct PrinterDiagnostic: Identifiable, Codable, Equatable {
    enum Severity: Int, Codable { case error, warning, information }

    let code: String
    let severity: Severity
    let isHMS: Bool
    let eventTimestamp: String?

    var id: String { code }
    var isCommandVerificationFailure: Bool { isHMS && code == "0500050000010007" }
    var isInvalidSliceAlert: Bool { isHMS && code == "0300400000020003" }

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
        severity = .error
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
