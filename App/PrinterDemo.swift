import SwiftUI

enum PrinterDemoModel: String, CaseIterable, Identifiable {
    case x2d = "Bambu Lab X2D"
    case h2d = "Bambu Lab H2D"
    case p1s = "Bambu Lab P1S"
    case a1 = "Bambu Lab A1"
    case a1mini = "Bambu Lab A1 mini"

    var id: Self { self }

    var name: String { String(rawValue.dropFirst("Bambu Lab ".count)) }

    private var twoToolheads: Bool { self == .x2d || self == .h2d }
    private var enclosed: Bool { twoToolheads || self == .p1s }

    func status(activity: PrinterDemoActivity) -> PrinterStatus? {
        let printing = activity != .idle
        var report: [String: Any] = [
            "gcode_state": activity.rawValue,
            "bed_temper": printing ? 59.5 : 24.0,
            "bed_target_temper": printing ? 60 : 0,
            "cooling_fan_speed": printing ? "12" : "0",
            "ams": ["ams": amsUnits, "tray_now": printing ? (self == .a1mini ? 254 : 1) : 255],
            "sound_enable": true
        ]
        if printing {
            report["subtask_name"] = "Workshop organizer"
            report["mc_percent"] = 42
            report["mc_remaining_time"] = 96
            report["spd_lvl"] = 2
        }
        if activity == .paused { report["print_error"] = 0x07FF8030 }
        if enclosed {
            report["chamber_temper"] = printing ? 34 : 24
            report["big_fan1_speed"] = printing ? "5" : "0"
            report["big_fan2_speed"] = printing ? "8" : "0"
            report["lights_report"] = [["node": "chamber_light", "mode": "on"]]
        }
        if twoToolheads {
            let left = printing ? 220 * 65536 + 219 : 25
            let right = printing ? 48 : 25
            report["device"] = ["extruder": ["info": [
                ["id": 1, "temp": left, "snow": printing ? 259 : 65535],
                ["id": 0, "temp": right, "snow": printing ? (self == .x2d ? PrinterAMSSlot.externalRight << 8 : 1) : 65535]
            ]]]
            report["chamber_target_temper"] = printing ? 35 : 0
            report["vir_slot"] = [
                Self.tray(PrinterAMSSlot.externalRight, material: "PLA", color: "D8DDE5"),
                Self.tray(PrinterAMSSlot.externalLeft, material: "TPU", color: "656B74")
            ]
        } else {
            report["nozzle_temper"] = printing ? 219 : 25
            report["nozzle_target_temper"] = printing ? 220 : 0
            report["vt_tray"] = Self.tray(254, material: "PLA", color: "D8DDE5")
        }
        guard let data = try? JSONSerialization.data(withJSONObject: report),
              let telemetry = try? JSONDecoder().decode(PrinterReport.self, from: data) else { return nil }
        var status = PrinterStatus()
        status.apply(telemetry)
        return status
    }

    private var amsUnits: [[String: Any]] {
        let first = [
            Self.tray(0, material: "PLA", color: "22252A", remaining: 22),
            Self.tray(1, material: "PLA", color: "306CFF"),
            Self.tray(2, material: "PETG", color: "F8B32A", remaining: 71),
            Self.tray(3, material: "PLA", color: "F3EDE2")
        ]
        let second = [
            Self.tray(0, material: "PETG", color: "E85D75", remaining: 38),
            Self.tray(1, material: "PLA", color: "BBA5EF"),
            Self.tray(3, material: "PLA", color: "47A885", remaining: 92)
        ]
        let highTemp = [Self.tray(0, material: "PA", color: "40454C", remaining: 57)]
        switch self {
        case .x2d:
            return [
                Self.unit(0, trays: first, type: 3, degrees: 24, humidity: 12),
                Self.unit(1, trays: second, type: 3, degrees: 28, humidity: 31),
                Self.unit(128, trays: highTemp, type: 4, degrees: 65, humidity: 8, drying: true)
            ]
        case .h2d:
            return [
                Self.unit(0, trays: first, type: 3, degrees: 25, humidity: 11),
                Self.unit(128, trays: highTemp, type: 4, degrees: 55, humidity: 13, drying: true),
                Self.unit(129, trays: [Self.tray(0, material: "ABS", color: "E6E4DE")], type: 4, degrees: 23, humidity: 25)
            ]
        case .p1s:
            return [Self.unit(0, trays: first, type: 1), Self.unit(1, trays: second, type: 1)]
        case .a1:
            return [Self.unit(0, trays: first, type: 2)]
        case .a1mini:
            return []
        }
    }

    private static func unit(_ id: Int, trays: [[String: Any]], type: Int,
                             degrees: Int? = nil, humidity: Int? = nil, drying: Bool = false) -> [String: Any] {
        var fields: [String: Any] = ["id": String(id), "tray": trays,
                                     "info": type + (drying ? 16 : 0), "tray_read_option": true]
        fields["temp"] = degrees
        fields["humidity_raw"] = humidity
        if drying { fields["dry_time"] = 125 }
        return fields
    }

    private static func tray(_ id: Int, material: String, color: String, remaining: Int? = nil) -> [String: Any] {
        var fields: [String: Any] = ["id": String(id), "tray_type": material, "tray_color": color + "FF"]
        if let remaining {
            fields["remain"] = remaining
            fields["tag_uid"] = String(id + 1)
        }
        return fields
    }
}

enum PrinterDemoActivity: String, CaseIterable, Identifiable {
    case printing = "RUNNING"
    case paused = "PAUSE"
    case idle = "IDLE"

    var id: Self { self }

    var title: String {
        switch self {
        case .printing: L("Print bezig")
        case .paused: L("Gepauzeerd")
        case .idle: L("Gereed")
        }
    }
}

struct PrinterDemoView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var connection = PrinterConnection.demo()
    @State private var model: PrinterDemoModel = .x2d
    @State private var activity: PrinterDemoActivity = .printing
    @State private var defaults = PrinterStartOptions()

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(L("Printerdemo"), systemImage: "testtube.2")
                        .font(.headline)
                    Spacer()
                    Button(L("Sluiten")) { dismiss() }
                        .buttonStyle(.bordered)
                }
                HStack {
                    Picker(L("Printermodel"), selection: $model) {
                        ForEach(PrinterDemoModel.allCases) { model in
                            Text(model.name).tag(model)
                        }
                    }
                    .labelsHidden()
                    .buttonStyle(.bordered)
                    .accessibilityLabel(L("Printermodel"))
                    Picker(L("Printerstatus"), selection: $activity) {
                        ForEach(PrinterDemoActivity.allCases) { activity in
                            Text(activity.title).tag(activity)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel(L("Printerstatus"))
                }
                Text(L("Voorbeeldgegevens. Er worden geen opdrachten naar een printer verstuurd."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            PrinterView(job: .constant(nil), connection: connection, printOptions: .constant(nil),
                        printDefaults: $defaults, assignments: .constant([:]), useAMS: .constant(false),
                        demoModel: model.rawValue)
                .id(model)
        }
        .background(PrintLANTheme.canvas)
        .onChange(of: model, initial: true) { _, _ in applyScene() }
        .onChange(of: activity) { _, _ in applyScene() }
    }

    private func applyScene() {
        connection.setDemoStatus(model.status(activity: activity))
    }
}
