import SwiftUI

enum SliceOption: String, CaseIterable {
    case layerHeight = "layer_height"
    case walls = "wall_loops"
    case infill = "sparse_infill_density"
    case supports = "enable_support"
    case brim = "brim_type"
    case bedType = "curr_bed_type"

    var title: String {
        switch self {
        case .layerHeight: L("Laaghoogte")
        case .walls: L("Wanden")
        case .infill: L("Vulling")
        case .supports: L("Ondersteuning")
        case .brim: L("Brim")
        case .bedType: L("Bouwplaattype")
        }
    }

    func choices(nozzle: Double?) -> [String] {
        switch self {
        case .layerHeight:
            ["0.06", "0.08", "0.10", "0.12", "0.16", "0.20", "0.24", "0.28", "0.32", "0.36", "0.40", "0.48", "0.56", "0.64"]
                .filter { nozzle == nil || (Double($0) ?? 0) <= (nozzle ?? 0.4) * 0.8 + 0.001 }
        case .walls: (1...8).map(String.init)
        case .infill: [0, 5, 10, 15, 20, 25, 30, 40, 50, 75, 100].map { "\($0)%" }
        case .supports: ["0", "normal(auto)", "tree(auto)"]
        case .brim: ["auto_brim", "outer_only", "no_brim"]
        case .bedType:
            ["Textured PEI Plate", "High Temp Plate", "Cool Plate", "Engineering Plate", "Textured Cool Plate", "Supertack Plate"]
        }
    }

    func label(_ value: String) -> String {
        switch (self, value) {
        case (.layerHeight, _): value + " mm"
        case (.supports, "0"), (.supports, "false"), (.brim, "no_brim"): L("Uit")
        case (.supports, "normal(auto)"): L("Normaal")
        case (.supports, "tree(auto)"): L("Boom")
        case (.supports, "normal(manual)"): L("Normaal (handmatig)")
        case (.supports, "tree(manual)"): L("Boom (handmatig)")
        case (.supports, "1"), (.supports, "true"): L("Aan")
        case (.brim, "auto_brim"): L("Automatisch")
        case (.brim, "outer_only"): L("Alleen buitenkant")
        default: value
        }
    }

    func sameValue(_ choice: String, as value: String?) -> Bool {
        guard let value else { return false }
        switch self {
        case .layerHeight: return Double(choice) == Double(value)
        case .supports: return choice == value || (choice == "0" && value == "false")
        default: return choice == value
        }
    }

    static func orcaOptions(_ overrides: [Self: String]) -> [String: String] {
        var options: [String: String] = [:]
        for (setting, value) in overrides {
            if setting == .supports, value != "0" {
                options[setting.rawValue] = "1"
                options["support_type"] = value
            } else {
                options[setting.rawValue] = value
            }
        }
        return options
    }
}

struct SliceSettingsSummary: View {
    let job: PrinterJob

    var body: some View {
        DisclosureGroup(L("Instellingen van deze slice")) {
            if let preset = job.processProfile, !preset.isEmpty {
                LabeledContent(L("Printprofiel"), value: preset)
            }
            ForEach(SliceOption.allCases, id: \.self) { option in
                if let value = job.processSettings[option.rawValue] {
                    let effective = option == .supports && ["1", "true"].contains(value)
                        ? job.processSettings["support_type"] ?? value : value
                    LabeledContent(option.title, value: option.label(effective))
                }
            }
        }
    }
}

struct ToolpathReview: View {
    var job: PrinterJob?
    var previewURL: URL?
    @State private var toolpath: Toolpath?
    @State private var layer = 0
    @State private var showTravel = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            if let toolpath {
                VStack(alignment: .leading, spacing: 14) {
                    Canvas { context, size in
                        let scale = min((size.width - 22) / toolpath.bounds.width,
                                        (size.height - 22) / toolpath.bounds.height)
                        let offset = CGPoint(x: size.width / 2, y: size.height / 2)
                        let palette = PlatePreviewPalette(filaments: job?.filamentColors ?? [])
                        let paths = toolpath.paths(at: layer, showTravel: showTravel) { x, y in
                            CGPoint(x: offset.x + (CGFloat(x) - toolpath.bounds.midX) * scale,
                                    y: offset.y - (CGFloat(y) - toolpath.bounds.midY) * scale)
                        }
                        for (style, path) in paths.sorted(by: { $0.key.kind > $1.key.kind }) {
                            let color = switch style.kind {
                            case 1: Color.teal
                            case 2: Color.purple
                            case 3: Color.gray.opacity(0.55)
                            default: Color(uiColor: palette.color(for: style.filament))
                            }
                            if style.kind != 3 {
                                context.stroke(path, with: .color(.gray.opacity(0.6)), lineWidth: 1.65)
                            }
                            context.stroke(path, with: .color(color), style: StrokeStyle(
                                lineWidth: style.kind == 3 ? 0.6 : 1,
                                dash: style.kind == 3 ? [3, 3] : []
                            ))
                        }
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .background(Color(white: 0.94), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                    LabeledContent(L("Laag"), value: "\(layer + 1) / \(toolpath.layers.count)")
                    if toolpath.layers.count > 1 {
                        Slider(value: Binding(get: { Double(layer) }, set: { layer = Int($0) }),
                               in: 0...Double(toolpath.layers.count - 1), step: 1)
                            .accessibilityLabel(L("Laag"))
                    }
                    Toggle(L("Toon verplaatsingen"), isOn: $showTravel)
                    LabeledContent(L("Ondersteuning")) { Circle().fill(.teal).frame(width: 11, height: 11) }
                    LabeledContent(L("Spoeltoren")) { Circle().fill(.purple).frame(width: 11, height: 11) }
                    if toolpath.sampled {
                        Text(L("Deze grote slice toont een vereenvoudigde laagweergave."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let job {
                        ForEach(job.usedFilaments, id: \.self) { index in
                            LabeledContent {
                                Text(job.nozzleTitle(for: index) ?? L("Nozzle"))
                            } label: {
                                PrintFilamentLabel(index: index,
                                                  material: job.filamentTypes.indices.contains(index) ? job.filamentTypes[index] : "",
                                                  hexColor: job.filamentColors.indices.contains(index) ? job.filamentColors[index] : nil)
                            }
                        }
                    }
                }
                .padding()
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            } else if let error {
                ContentUnavailableView(L("Laagweergave niet beschikbaar"), systemImage: "square.stack.3d.up.slash",
                                       description: Text(error))
            } else {
                ProgressView(L("Laagweergave laden…")).padding()
            }
        }
        .navigationTitle(L("Laagweergave"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard toolpath == nil else { return }
            let job = job
            let preview = previewURL
            do {
                toolpath = try await Task.detached(priority: .userInitiated) {
                    if let preview { return try Toolpath(url: preview) }
                    guard let job else { throw CocoaError(.fileReadNoSuchFile) }
                    let gcode = try ModelFile.temporary(named: "preview.gcode")
                    let output = gcode.url.appendingPathExtension("layers")
                    defer { withExtendedLifetime(gcode) {} }
                    try job.extractGCode(to: gcode.url)
                    try OrcaBridge.readPreview(gcode: gcode.url, output: output)
                    return try Toolpath(url: output, retaining: gcode)
                }.value
            } catch {
                self.error = L(error.localizedDescription)
            }
        }
    }
}

private struct Toolpath: Sendable {
    struct Style: Hashable {
        let filament: Int
        let kind: Int
    }

    private static let recordLength = 28
    private let data: Data
    private let retainedFile: ModelFile?
    private let offsets: [UInt32: [Range<Int>]]
    let layers: [UInt32]
    let bounds: CGRect
    let sampled: Bool

    init(url: URL, retaining: ModelFile? = nil) throws {
        retainedFile = retaining
        data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 8, (data.count - 8).isMultiple(of: Self.recordLength),
              data.prefix(4).elementsEqual("MTP1".utf8) else { throw CocoaError(.fileReadCorruptFile) }
        sampled = data[4] != 0
        var groups: [UInt32: [Range<Int>]] = [:]
        var drawnLayers: Set<UInt32> = []
        var minX = Float.infinity, minY = Float.infinity
        var maxX = -Float.infinity, maxY = -Float.infinity
        data.withUnsafeBytes { bytes in
            var groupStart = 8
            var previous: UInt32?
            for offset in stride(from: 8, to: bytes.count, by: Self.recordLength) {
                let id = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                if let previous, id != previous {
                    groups[previous, default: []].append(groupStart..<offset)
                    groupStart = offset
                }
                previous = id
                let flags = bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
                guard (flags >> 8) != 3 else { continue }
                let x0 = bytes.loadUnaligned(fromByteOffset: offset + 8, as: Float.self)
                let y0 = bytes.loadUnaligned(fromByteOffset: offset + 12, as: Float.self)
                let x1 = bytes.loadUnaligned(fromByteOffset: offset + 16, as: Float.self)
                let y1 = bytes.loadUnaligned(fromByteOffset: offset + 20, as: Float.self)
                guard x0.isFinite, y0.isFinite, x1.isFinite, y1.isFinite else { continue }
                drawnLayers.insert(id)
                minX = min(minX, x0, x1)
                minY = min(minY, y0, y1)
                maxX = max(maxX, x0, x1)
                maxY = max(maxY, y0, y1)
            }
            if let previous { groups[previous, default: []].append(groupStart..<bytes.count) }
        }
        guard !drawnLayers.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        layers = drawnLayers.sorted()
        offsets = groups
        bounds = CGRect(x: Double(minX), y: Double(minY), width: max(1, Double(maxX - minX)),
                        height: max(1, Double(maxY - minY)))
    }

    func paths(at layer: Int, showTravel: Bool, transform: (Float, Float) -> CGPoint) -> [Style: Path] {
        guard layers.indices.contains(layer), let ranges = offsets[layers[layer]] else { return [:] }
        var paths: [Style: Path] = [:]
        data.withUnsafeBytes { bytes in
            for range in ranges {
                for offset in stride(from: range.lowerBound, to: range.upperBound, by: Self.recordLength) {
                    let flags = bytes.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
                    let style = Style(filament: Int(flags & 255), kind: Int(flags >> 8))
                    guard showTravel || style.kind != 3 else { continue }
                    let x0 = bytes.loadUnaligned(fromByteOffset: offset + 8, as: Float.self)
                    let y0 = bytes.loadUnaligned(fromByteOffset: offset + 12, as: Float.self)
                    let x1 = bytes.loadUnaligned(fromByteOffset: offset + 16, as: Float.self)
                    let y1 = bytes.loadUnaligned(fromByteOffset: offset + 20, as: Float.self)
                    guard x0.isFinite, y0.isFinite, x1.isFinite, y1.isFinite else { continue }
                    paths[style, default: Path()].move(to: transform(x0, y0))
                    paths[style, default: Path()].addLine(to: transform(x1, y1))
                }
            }
        }
        return paths
    }
}
