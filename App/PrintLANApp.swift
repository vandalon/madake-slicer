import Metal
import ImageIO
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

func L(_ key: String) -> String {
    let choice = UserDefaults.standard.string(forKey: "printLANLanguage") ?? "en"
    let language = choice == "system" ? Locale.preferredLanguages.first ?? "en" : choice
    if language.hasPrefix("nl") { return key }
    guard let path = Bundle.main.path(forResource: "en", ofType: "lproj"),
          let bundle = Bundle(path: path) else { return key }
    return bundle.localizedString(forKey: key, value: nil, table: nil)
}

@main
struct PrintLANApp: App {
    @AppStorage("printLANLanguage") private var language = "en"
    @AppStorage("printLANAccent") private var accent: PrintLANAccent = .iceBlue
    var body: some Scene {
        WindowGroup {
            PrintLANHome()
                .environment(\.printLANAccent, accent)
                .environment(\.locale, language == "system" ? .autoupdatingCurrent : Locale(identifier: language))
        }
    }
}

private struct PrintLANHome: View {
    private enum Tab: String { case projects, printer }
    private struct QueuedUpload {
        let jobID: UUID
        let printerSerial: String
    }

    @Environment(\.printLANAccent) private var accent
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("printLANLastTab") private var tab: Tab = .projects
    @AppStorage("printerSerial") private var printerSerial = ""
    @AppStorage("printerModel") private var printerModel = ""
    @AppStorage("printerHost") private var printerHost = ""
    @AppStorage("printerAutoConnect") private var autoConnect = true
    @State private var incomingFile: ModelFile?
    @StateObject private var connection = PrinterConnection()
    @State private var printUpdates = PrintUpdates()
    @AppStorage("printLANLiveActivity") private var liveActivity = true
    @AppStorage("printLANPrintAlerts") private var printAlerts = false
    @State private var showingPrinterNotice = false
    @State private var pendingJob: PrinterJob?
    @State private var queuedUpload: QueuedUpload?
    @AppStorage("printLANPrintDefaults") private var printDefaults = PrinterStartOptions()
    @State private var pendingOptions: PrinterStartOptions?
    @State private var pendingAssignments: [Int: Int] = [:]
    @State private var pendingUseAMS = false

    var body: some View {
        TabView(selection: $tab) {
            ImportView(incomingFile: $incomingFile, connection: connection, printDefaults: printDefaults,
                       connectingTitle: PrinterConnection.connectingTitle(model: printerModel, host: printerHost)) { job, options, assignments in
                pendingJob = job
                pendingOptions = options
                pendingAssignments = assignments
                let usesSingleExternalSpool = job.canStartWithoutAMS && assignments.values.contains {
                    $0 == AMSAssignmentPicker.externalSpool || PrinterAMSSlot.isExternalID($0)
                }
                pendingUseAMS = !usesSingleExternalSpool &&
                    (!pendingAssignments.isEmpty || connection.status?.hasAMS == true)
                queuedUpload = QueuedUpload(jobID: job.id, printerSerial: connection.selectedPrinterSerial ?? selectedSerial)
                tab = .printer
                uploadWhenReady()
            }
                .tabItem { Label(L("Projecten"), systemImage: "square.stack.3d.up") }
                .tag(Tab.projects)
            PrinterView(job: $pendingJob, connection: connection, printOptions: $pendingOptions,
                        printDefaults: $printDefaults, assignments: $pendingAssignments, useAMS: $pendingUseAMS,
                        isActiveTab: tab == .printer, waitingToUpload: pendingJob.map { $0.id == queuedUpload?.jobID } ?? false)
                .tabItem {
                    Label {
                        Text(L("Printer"))
                    } icon: {
                        Image("PrinterTab")
                    }
                }
                .tag(Tab.printer)
                .badge(connection.failureLog(for: printerSerial).first?.dismissed == false ? Text("!") : nil)
        }
        .tint(accent.tint)
        .task { reconnectIfEnabled() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, !connection.isDemo else { return }
            updatePrintActivity(connection.status)
            if connection.phase == .connected { connection.refresh() }
            else { reconnectIfEnabled() }
        }
        .onReceive(connection.$status) { status in updatePrintActivity(status) }
        .onChange(of: liveActivity) { _, _ in updatePrintActivity(connection.status) }
        .onChange(of: connection.nextPrinterNotice, initial: true) { _, notice in
            showingPrinterNotice = notice != nil
        }
        .sheet(isPresented: $showingPrinterNotice) {
            PrinterNoticeSheet(connection: connection, deviceType: String(selectedSerial.prefix(3)))
                .presentationDetents([.medium, .large])
                .interactiveDismissDisabled()
        }
        .onChange(of: canUploadQueuedJob) { _, ready in
            if ready { uploadWhenReady() }
        }
        .onChange(of: selectedSerial) { _, serial in
            if let queuedUpload, !queuedUpload.printerSerial.isEmpty, queuedUpload.printerSerial != serial {
                self.queuedUpload = nil
            }
        }
        .onChange(of: pendingJob?.id) { _, id in
            if queuedUpload?.jobID != id { queuedUpload = nil }
        }
        .onOpenURL {
            incomingFile = ModelFile($0)
            tab = .projects
        }
    }

    private var selectedSerial: String {
        printerSerial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private func updatePrintActivity(_ status: PrinterStatus?) {
        guard let status, let serial = connection.selectedPrinterSerial else { return }
        let printer = printerModel.isEmpty ? printerHost : printerModel
        printUpdates.receive(status, serial: serial, printer: printer, canStartActivity: scenePhase == .active,
                             liveActivity: liveActivity, alerts: printAlerts, stoppedByUser: connection.stopFeedback == .ended)
    }

    private func reconnectIfEnabled() {
        guard autoConnect, !connection.isDemo, connection.phase == .disconnected else { return }
        let host = printerHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let serial = printerSerial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !serial.isEmpty else { return }
        let code = PrinterCodeStore.read(serial: serial)
        guard !code.isEmpty else { return }
        connection.connect(host: host, serial: serial, accessCode: code)
    }

    private var canUploadQueuedJob: Bool {
        guard let queuedUpload, let pendingJob, queuedUpload.jobID == pendingJob.id,
              pendingJob.model == printerModel, let serial = connection.endpoint?.serial,
              connection.uploadingJobID == nil, connection.startingJobID == nil else { return false }
        return queuedUpload.printerSerial.isEmpty || queuedUpload.printerSerial == serial
    }

    private func uploadWhenReady() {
        guard canUploadQueuedJob, let job = pendingJob else { return }
        queuedUpload = nil
        if connection.uploadedJobID != job.id {
            connection.upload(job, configuredModel: printerModel)
        }
    }
}

private struct ImportView: View {
    @Binding var incomingFile: ModelFile?
    @ObservedObject var connection: PrinterConnection
    let printDefaults: PrinterStartOptions
    let connectingTitle: String
    let prepareJob: (PrinterJob, PrinterStartOptions?, [Int: Int]) -> Void
    @State private var showSavedPrints = false
    @State private var savedModels: [URL] = []
    @State private var cacheNotice: String?
    @AppStorage("printerModel") private var pairedModel = ""
    @AppStorage("printLANCustomModelSites") private var customModelSitesData = Data()
    @State private var browsingSite: ModelSite?
    @State private var showWebsiteEditor = false
    @State private var editingWebsite: ModelSite?
    @State private var geometryMachine: GeometryMachine?
    @State private var geometryMaterials: [GeometryMaterial] = []
    @State private var geometryMaterial: GeometryMaterial?
    @State private var showImporter = false
    @State private var project: PrintProject?
    @State private var selectedPlate = ""
    @State private var error: String?
    @State private var importTask: Task<Void, Never>?
    @State private var projectFile: ModelFile?
    @State private var generated: SliceOutput?
    @State private var importedJob: PrinterJob?
    @State private var slicing = false
    @State private var placing = false
    @State private var printOptions: PrinterStartOptions?
    @State private var assignments: [Int: Int] = [:]
    @State private var layouts: [String: (mode: ProjectPlacement, preview: ProjectPlateLayout)] = [:]
    @State private var excludedParts: [String: Set<Int>] = [:]
    @State private var filamentOverrides: [Int: GeometryMaterial] = [:]
    @State private var sliceHeads: [String: [Int: SliceHead]] = [:]
    @State private var processPreset: String?
    @State private var processOverrides: [SliceOption: String] = [:]
    @State private var processDefaults: [String: String] = [:]

    @State private var projectID = UUID()
    @State private var renderedPlate: (id: String, preview: ProjectPlateRender, excluded: Set<Int>)?
    @State private var plateOutlines: [String: ProjectPlateLayout] = [:]
    @State private var plateThumbnails: [String: PlateThumbnail] = [:]

    private struct PlateRequest: Hashable {
        let projectID: UUID
        let plateID: String
        let excluded: Set<Int>
    }

    private struct ProcessOptionsRequest: Hashable {
        let projectID: UUID
        let plateID: String
        let preset: String?
    }

    private enum SliceHead: Int, CaseIterable {
        case project = -1, main = 1, auxiliary = 0

        func title(for model: String) -> String {
            switch self {
            case .project: L("Projecttoewijzing behouden")
            case .main, .auxiliary: PrinterHeater.printHeadTitle(rawValue, model: model)
            }
        }
    }

    private var geometryProfile: GeometrySliceProfile? {
        guard project?.requiresGeometryProfile == true, let geometryMachine, let geometryMaterial else { return nil }
        return GeometrySliceProfile(machine: geometryMachine, material: geometryMaterial)
    }

    private static let previewProfile: GeometrySliceProfile? = {
        let machines = GeometryMachine.all
        let preferred = machines.first { $0.name == "Bambu Lab A1 0.4 nozzle" }
        for machine in [preferred].compactMap({ $0 }) + machines {
            if let material = GeometryMaterial.choices(for: machine).first {
                return GeometrySliceProfile(machine: machine, material: material)
            }
        }
        return nil
    }()

    private var canPlace: Bool {
        project?.requiresGeometryProfile != true || geometryProfile != nil
    }

    private var canSlice: Bool {
        if !(excludedParts[selectedPlate] ?? []).isEmpty || renderedPlate?.id == selectedPlate {
            guard renderedPlate?.id == selectedPlate,
                  renderedPlate?.excluded == (excludedParts[selectedPlate] ?? []) else { return false }
        }
        guard canPlace, layouts[selectedPlate]?.preview.fits != false else { return false }
        if renderedPlate?.id == selectedPlate, renderedPlate?.preview.layout.fits == false { return false }
        if project?.requiresGeometryProfile == true {
            return renderedPlate?.id == selectedPlate && renderedPlate?.preview.layout.fits == true
        }
        return true
    }

    private var busy: Bool { slicing || placing || importTask != nil }

    var body: some View {
        NavigationStack {
            List {
                if importTask != nil {
                    Section {
                        ProgressView(L("Model importeren…"))
                        Button(L("Annuleer import"), role: .cancel, action: cancelImport)
                    }
                }
                if project == nil && importedJob == nil && importTask == nil {
                    importHome
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                }
                if let cacheNotice {
                    Text(cacheNotice).foregroundStyle(.secondary)
                }
                if let importedJob {
                    Section {
                        Label(importedJob.name, systemImage: "shippingbox")
                            .font(.headline)
                        LabeledContent(L("Printerprofiel"), value: importedJob.model)
                    }
                    printOptionsSection
                    SliceSettingsSummary(job: importedJob)
                    layerReviewLink(job: importedJob)
                    filamentSection(types: importedJob.filamentTypes, colors: importedJob.filamentColors,
                                    indices: importedJob.usedFilaments, job: importedJob)
                    Section {
                        Button(L("Naar printer"), systemImage: "printer") { sendToPrinter(importedJob) }
                            .buttonStyle(PrintLANPrimaryButton())
                            .disabled(!canSendToPrinter)
                    }
                } else if let project {
                    Section {
                        Text(project.name).font(.headline)
                        if let printerModel = project.printerModel {
                            LabeledContent(L("Printerprofiel"), value: printerModel)
                        }
                    }
                    if project.plates.count > 1 {
                        platePicker(project)
                    }
                    if project.requiresGeometryProfile {
                        placementSection(project)
                        geometryProfileSection
                    }
                    printOptionsSection
                    sliceSettingsSection(project)
                    let activeFilaments = projectFilaments(project)
                    if !project.requiresGeometryProfile {
                        placementSection(project)
                        projectFilamentSection(project, indices: activeFilaments)
                    }
                    if let model = projectPrinterModel(project), PrinterConnection.supportsTwoTools(model) {
                        nozzleSection(project, indices: activeFilaments, model: model)
                    }
                    if let job = generated?.job {
                        SliceSettingsSummary(job: job)
                        filamentSection(types: job.filamentTypes, colors: job.filamentColors, indices: job.usedFilaments, job: job)
                    } else if let geometryProfile {
                        filamentSection(types: [geometryProfile.material.type], indices: [0])
                    } else if !project.requiresGeometryProfile {
                        let types = project.filamentTypes.enumerated().map { index, type in
                            filamentOverrides[index]?.type ?? type
                        }
                        if !activeFilaments.isEmpty {
                            filamentSection(types: types, colors: project.filamentColors, indices: activeFilaments)
                        }
                    }
                    Section {
                        if slicing {
                            ProgressView(L("Bouwplaat slicen…"))
                        } else if let generated {
                            if let estimate = generated.estimatedPrintTime {
                                LabeledContent(L("Geschatte printtijd"), value: estimate)
                            }
                            ForEach(generated.warnings, id: \.self) { warning in
                                Label(warning, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                            }
                            if generated.layerPreview != nil || generated.job != nil {
                                layerReviewLink(job: generated.job, preview: generated.layerPreview)
                            }
                            if let job = generated.job {
                                Button(L("Naar printer"), systemImage: "printer") { sendToPrinter(job) }
                                    .buttonStyle(PrintLANPrimaryButton())
                                    .disabled(!canSendToPrinter)
                                ShareLink(item: job.file) { Label(L("Exporteer printpakket"), systemImage: "square.and.arrow.up") }
                            }
                            ShareLink(item: generated.gcode.url) {
                                Label(L("Exporteer G-code"), systemImage: "square.and.arrow.up")
                            }
                            if let message = generated.packageError {
                                Text(message).foregroundStyle(.secondary)
                            }
                        } else if OrcaBridge.isAvailable {
                            Button(L("Slice bouwplaat"), systemImage: "square.stack.3d.up", action: slice)
                                .buttonStyle(PrintLANPrimaryButton())
                                .disabled(busy || !canSlice)
                        } else {
                            Text(L("Deze build bevat de Orca-engine nog niet."))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(PrintLANTheme.canvas)
            .navigationTitle(L("Projecten"))
            .toolbar {
                if project != nil || importedJob != nil || importTask != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("Terug naar import"), systemImage: "chevron.left", action: closeProject)
                    }
                }
                if project != nil || importedJob != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(L("Importeer model"), systemImage: "plus") {
                            showImporter = true
                        }
                        .disabled(busy)
                    }
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: ModelFiles.contentTypes) { result in
                switch result {
                case .success(let url): incomingFile = ModelFile(url)
                case .failure(let failure): error = L(failure.localizedDescription)
                }
            }
            .navigationDestination(item: $browsingSite) { site in
                ModelBrowser(site: site) { incomingFile = $0 }
            }
            .sheet(isPresented: $showWebsiteEditor) {
                ModelSiteEditor(site: editingWebsite) { site in
                    var sites = customModelSites
                    if let index = sites.firstIndex(where: { $0.id == site.id }) {
                        sites[index] = site
                    } else {
                        sites.append(site)
                    }
                    saveModelSites(sites)
                }
            }
            .navigationDestination(isPresented: $showSavedPrints) {
                List {
                    if savedModels.isEmpty {
                        ContentUnavailableView(L("Geen lokaal opgeslagen prints"), systemImage: "clock",
                                               description: Text(L("Modelimport wordt automatisch bewaard.")))
                    }
                    ForEach(savedModels, id: \.self) { file in
                        Button(file.lastPathComponent, systemImage: "doc") {
                            showSavedPrints = false
                            open(ModelFile(file), saved: true)
                        }
                        .disabled(busy)
                    }
                }
                .navigationTitle(L("Opgeslagen prints"))
                .navigationBarTitleDisplayMode(.inline)
                .task { await loadSavedModels() }
            }
            .onChange(of: incomingFile, initial: true) { _, _ in
                consumeIncomingFile()
            }
            .task(id: PlateRequest(projectID: projectID, plateID: selectedPlate,
                                   excluded: excludedParts[selectedPlate] ?? [])) {
                await loadPlatePreview()
            }
            .task(id: projectID) {
                await loadPlateThumbnails()
            }
            .task(id: ProcessOptionsRequest(projectID: projectID, plateID: selectedPlate, preset: processPreset)) {
                await loadProcessDefaults()
            }
            .task { await loadSavedModels() }
            .onChange(of: busy) { _, active in
                if !active { consumeIncomingFile() }
            }
            .onChange(of: connection.selectedPrinterSerial) { _, _ in
                assignments.removeAll()
            }
        }
    }

    @ViewBuilder
    private var importHome: some View {
        Section {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(L("Open een printproject")).font(.title2.bold())
                Text(L("Open een 3MF-, STL-, OBJ-, STEP-, AMF- of PLY-bestand.")).foregroundStyle(.secondary)
                Button(L("Importeer model"), systemImage: "folder") { showImporter = true }
                    .buttonStyle(PrintLANPrimaryButton())
            }
            .padding(.vertical, 12)
        }
        Section {
            Button(L("Opgeslagen prints"), systemImage: "clock.arrow.circlepath") { showSavedPrints = true }
        }
        Section(L("Zoek 3D-modellen")) {
            ForEach(customModelSites) { site in
                modelSiteLink(site)
                    .contextMenu {
                        Button(L("Website bewerken"), systemImage: "pencil") { editModelSite(site) }
                        Button(L("Website verwijderen"), systemImage: "trash", role: .destructive) {
                            removeModelSite(site)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(L("Website verwijderen"), systemImage: "trash", role: .destructive) {
                            removeModelSite(site)
                        }
                    }
            }
            Button(L("Website toevoegen"), systemImage: "plus") { editModelSite(nil) }
        }
    }

    private var customModelSites: [ModelSite] {
        (try? JSONDecoder().decode([ModelSite].self, from: customModelSitesData)) ?? []
    }

    private func saveModelSites(_ sites: [ModelSite]) {
        if let data = try? JSONEncoder().encode(sites) { customModelSitesData = data }
    }

    private func removeModelSite(_ site: ModelSite) {
        saveModelSites(customModelSites.filter { $0.id != site.id })
    }

    private func editModelSite(_ site: ModelSite?) {
        editingWebsite = site
        showWebsiteEditor = true
    }

    private func modelSiteLink(_ site: ModelSite) -> some View {
        Button {
            browsingSite = site
        } label: {
            LabeledContent(site.name) {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }

    private var geometryProfileSection: some View {
        Section(L("Sliceprofiel")) {
            Picker(L("Printer en nozzle"), selection: Binding(
                get: { geometryMachine?.id ?? "" },
                set: { id in
                    selectGeometryMachine(GeometryMachine.all.first { $0.id == id })
                    invalidateGeometryLayout()
                }
            )) {
                Text(L("Kies printer en nozzle")).tag("")
                ForEach(GeometryMachine.all) { machine in
                    Text(machine.title).tag(machine.id)
                }
            }
            if geometryMachine != nil {
                Picker(L("Filamentprofiel"), selection: Binding(
                    get: { geometryMaterial?.id ?? "" },
                    set: { id in
                        geometryMaterial = geometryMaterials.first { $0.id == id }
                        invalidateGeometryLayout()
                    }
                )) {
                    if geometryMaterials.isEmpty { Text(L("Geen filamentprofiel gevonden")).tag("") }
                    ForEach(geometryMaterials) { material in Text(material.title).tag(material.id) }
                }
            }
        }
        .disabled(busy)
    }

    private func selectGeometryMachine(_ machine: GeometryMachine?) {
        processPreset = nil
        processOverrides = [:]
        geometryMachine = machine
        geometryMaterials = machine.map(GeometryMaterial.choices) ?? []
        geometryMaterial = geometryMaterials.first
    }

    private func sliceSettingsSection(_ project: PrintProject) -> some View {
        let machine = geometryMachine ?? GeometryMachine.all.first { $0.name == project.nozzleProfile }
        let presets = machine.map { GeometryProcessPreset.choices(for: $0) } ?? []
        let originalPreset = project.processProfile ?? machine?.default_print_profile ?? L("Projectprofiel behouden")
        let smallestNozzle = machine?.nozzle_diameter.compactMap(Double.init).min()
        return Section(L("Slice-instellingen")) {
            if !presets.isEmpty {
                Picker(L("Printprofiel"), selection: Binding(
                    get: { processPreset ?? "" },
                    set: { choice in
                        processPreset = choice.isEmpty ? nil : choice
                        generated = nil
                        error = nil
                    }
                )) {
                    Text(originalPreset).tag("")
                    ForEach(presets, id: \.self) { preset in Text(preset).tag(preset) }
                }
            } else {
                LabeledContent(L("Printprofiel"), value: originalPreset)
            }
            DisclosureGroup(L("Proces aanpassen")) {
                ForEach(SliceOption.allCases, id: \.self) { option in
                    let value = processDefaults[option.rawValue]
                    let effective = option == .supports && ["1", "true"].contains(value ?? "")
                        ? processDefaults["support_type"] ?? value : value
                    Picker(option.title, selection: Binding(
                        get: { processOverrides[option] ?? "" },
                        set: { value in
                            processOverrides[option] = value.isEmpty ? nil : value
                            generated = nil
                            error = nil
                        }
                    )) {
                        Text(effective.map { option.label($0) } ?? L("Onbekend")).tag("")
                        ForEach(option.choices(nozzle: smallestNozzle).filter {
                            $0 == processOverrides[option] || !option.sameValue($0, as: effective)
                        }, id: \.self) { value in
                            Text(option.label(value)).tag(value)
                        }
                    }
                }
            }
        }
        .disabled(busy || (project.requiresGeometryProfile && machine == nil))
    }

    private func loadProcessDefaults() async {
        processDefaults = [:]
        guard OrcaBridge.isAvailable, let project, let projectFile,
              let plate = project.plates.first(where: { $0.id == selectedPlate }),
              !project.requiresGeometryProfile || geometryProfile != nil,
              let profiles = Bundle.main.resourceURL?.appendingPathComponent("OrcaProfiles") else { return }
        let profile = geometryProfile
        let preset = processPreset
        let worker = Task.detached(priority: .userInitiated) {
            let data = FileManager.default.temporaryDirectory.appendingPathComponent("PrintLANPreview", isDirectory: true)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            let url = projectFile.url
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            return try OrcaBridge.options(project: url, plateIndex: plate.engineIndex, geometryProfile: profile?.bridge,
                                          processPreset: preset, resources: profiles, data: data)
        }
        do {
            let values = try await worker.value
            guard !Task.isCancelled else { return }
            processDefaults = values
        } catch {
            guard !Task.isCancelled else { return }
            processDefaults = [:]
        }
    }

    private func layerReviewLink(job: PrinterJob?, preview: URL? = nil) -> some View {
        NavigationLink {
            ToolpathReview(job: job, previewURL: preview)
        } label: {
            Label(L("Bekijk geslicete lagen"), systemImage: "square.stack.3d.up")
        }
    }

    private func invalidateGeometryLayout() {
        projectID = UUID()
        renderedPlate = nil
        generated = nil
        layouts = [:]
        assignments = [:]
        error = nil
    }

    private var printOptionsSection: some View {
        Section(L("Printopties")) {
            PrintStartOptionsFields(options: Binding(
                get: { printOptions ?? printDefaults },
                set: { printOptions = $0 == printDefaults ? nil : $0 }
            ))
            if printOptions != nil {
                Button(L("Gebruik standaardinstellingen")) { printOptions = nil }
            }
        }
    }

    private func filamentSection(types: [String], colors: [String] = [], indices: [Int], job: PrinterJob? = nil) -> some View {
        let model = project.flatMap(projectPrinterModel) ?? pairedModel
        let hasTwoTools = PrinterConnection.supportsTwoTools(model)
        let sources = Dictionary(uniqueKeysWithValues: indices.map { index in
            let tool = sliceHeads[selectedPlate]?[index]?.rawValue
            let available = job.map { connection.printSources(for: $0, filament: index) } ??
                (connection.amsSlots(feeding: tool) + (hasTwoTools ? (connection.status?.externalSpools ?? []) : []))
            return (index, available)
        })
        let matchingSlots = indices.flatMap { index in
            (sources[index] ?? []).map { "\(index):\($0.id):\($0.material):\($0.color ?? "")" }
        }
        let requestedMaterials = indices.map { "\($0):\(types.indices.contains($0) ? types[$0] : "")" }
        return Section(L("Filament en AMS")) {
            if indices.isEmpty {
                Text(L("Geen filamentprofielen gevonden.")).foregroundStyle(.secondary)
            } else {
                let allowsExternal = indices.count == 1 && (job != nil || !hasTwoTools)
                let hasSources = sources.values.contains { !$0.isEmpty }
                if hasSources || allowsExternal || job != nil {
                    ForEach(indices, id: \.self) { index in
                        let material = types.indices.contains(index) ? types[index] : ""
                        AMSAssignmentPicker(index: index, material: material, model: job?.model ?? pairedModel,
                                            slots: sources[index] ?? [],
                                            assignments: $assignments,
                                            filamentColor: colors.indices.contains(index) ? colors[index] : nil,
                                            nozzle: job?.nozzleTitle(for: index),
                                            amount: job?.filamentAmounts[index]?.label, allowsExternal: allowsExternal,
                                            onSelection: { id in
                                                guard job == nil, hasTwoTools, let id, PrinterAMSSlot.isExternalID(id) else { return }
                                                sliceHeads[selectedPlate, default: [:]][index] = id == PrinterAMSSlot.externalLeft ? .main : .auxiliary
                                                generated = nil
                                                error = nil
                                            })
                            .disabled(job != nil && !hasSources)
                    }
                }
                if !hasSources && !allowsExternal {
                    if connection.phase == .connecting || connection.phase == .reconnecting {
                        ProgressView(connectingTitle)
                    } else if connection.phase == .connected {
                        Text(L("Geen spoelen beschikbaar voor deze nozzle.")).foregroundStyle(.secondary)
                    } else {
                        Text(L("Verbind je printer om spoelen te kiezen.")).foregroundStyle(.secondary)
                    }
                }
                if job == nil && indices.count > 1 && !hasTwoTools {
                    Text(L("Slice de bouwplaat om de beschikbare externe spoelen te zien."))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: [matchingSlots, requestedMaterials, colors], initial: true) {
            if let job, connection.status != nil {
                assignments = spoolAssignments(for: job, sources: sources)
            } else if job == nil {
                let amsSources = sources.mapValues { $0.filter { !$0.isExternal } }
                AMSAssignmentPicker.suggest(types: types, colors: colors, indices: indices, slots: [], sourcesByFilament: amsSources,
                                            assignments: &assignments)
            }
        }
        .disabled(busy)
    }

    private func projectFilaments(_ project: PrintProject) -> [Int] {
        if let job = generated?.job { return job.usedFilaments }
        if project.requiresGeometryProfile { return geometryProfile == nil ? [] : [0] }
        let excluded = excludedParts[selectedPlate] ?? []
        if let renderedPlate, renderedPlate.id == selectedPlate, renderedPlate.excluded == excluded {
            return renderedPlate.preview.layout.usedFilaments
        }
        if excluded.isEmpty, let outline = plateOutlines[selectedPlate] { return outline.usedFilaments }
        return OrcaBridge.isAvailable && error == nil ? [] : Array(project.filamentTypes.indices)
    }

    @ViewBuilder
    private func nozzleSection(_ project: PrintProject, indices: [Int], model: String) -> some View {
        if !indices.isEmpty {
            Section(L("Nozzle per filament")) {
                ForEach(indices, id: \.self) { index in
                    let material = filamentOverrides[index]?.type ?? geometryProfile?.material.type ??
                        (project.filamentTypes.indices.contains(index) ? project.filamentTypes[index] : "")
                    let color = project.filamentColors.indices.contains(index) ? project.filamentColors[index] : nil
                    let hasOverrides = !(sliceHeads[selectedPlate] ?? [:]).isEmpty
                    let defaultTitle = projectNozzleTitle(project, index: index, model: model, hasOverrides: hasOverrides)
                    Picker(selection: Binding(
                        get: { sliceHeads[selectedPlate]?[index] ?? .project },
                        set: { head in
                            sliceHeads[selectedPlate, default: [:]][index] = head == .project ? nil : head
                            assignments[index] = nil
                            generated = nil
                            error = nil
                        }
                    )) {
                        Text(defaultTitle).tag(SliceHead.project)
                        ForEach([SliceHead.main, .auxiliary], id: \.self) { head in
                            Text(head.title(for: model)).tag(head)
                        }
                    } label: {
                        PrintFilamentLabel(index: index, material: material, hexColor: color)
                    }
                }
            }
            .disabled(busy)
        }
    }

    private func projectNozzleTitle(_ project: PrintProject, index: Int, model: String, hasOverrides: Bool) -> String {
        if let job = generated?.job {
            return job.nozzleTitle(for: index) ?? L("Nozzle onbekend")
        }
        let mode = project.nozzleMappingMode(plateID: selectedPlate)
        let automatic = !hasOverrides && ["Auto", "Auto For Flush", "Auto For Match"].contains(mode ?? "")
        if let head = project.projectExtruder(for: index, plateID: selectedPlate) {
            let title = PrinterHeater.printHeadTitle(head, model: model)
            return automatic ? String(format: L("%@ · Automatisch"), title) : title
        }
        return automatic ? L("Automatisch") : L("Nozzle onbekend")
    }

    @ViewBuilder
    private func projectFilamentSection(_ project: PrintProject, indices: [Int]) -> some View {
        let available = indices.filter { project.filamentTypes.indices.contains($0) }
        if let machine = GeometryMachine.all.first(where: { $0.name == project.nozzleProfile }),
           !available.isEmpty {
            let presets = GeometryMaterial.choices(for: machine)
            if !presets.isEmpty {
                Section(L("Filamentprofielen")) {
                    ForEach(available, id: \.self) { index in
                        let label = String(format: L("Filament %@ %@"), String(index + 1), project.filamentTypes[index])
                        let presetName = project.filamentPresets.indices.contains(index) ? project.filamentPresets[index] : ""
                        let originalTitle = presetName.isEmpty ? L("Onbekend filamentprofiel") :
                            (presetName.components(separatedBy: " @").first ?? presetName)
                        Picker(label, selection: Binding(
                            get: { filamentOverrides[index]?.name ?? "" },
                            set: { name in
                                filamentOverrides[index] = presets.first { $0.name == name }
                                assignments[index] = nil
                                generated = nil
                                error = nil
                            }
                        )) {
                            Text(originalTitle).tag("")
                            ForEach(presets.filter { $0.name != presetName }) { preset in
                                Text(preset.title).tag(preset.name)
                            }
                        }
                    }
                }
                .disabled(busy)
            }
        }
    }

    private func partSelection(plateID: String, names: [String]) -> some View {
        let excluded = excludedParts[plateID] ?? []
        return DisclosureGroup(L("Onderdelen kiezen")) {
            ForEach(names.indices, id: \.self) { index in
                Toggle(names[index], isOn: Binding(
                    get: { !(excludedParts[plateID] ?? []).contains(index) },
                    set: { included in
                        var selection = excludedParts[plateID] ?? []
                        if included {
                            selection.remove(index)
                        } else {
                            guard selection.count < names.count - 1 else { return }
                            selection.insert(index)
                        }
                        excludedParts[plateID] = selection
                        generated = nil
                        error = nil
                    }
                ))
                .disabled(busy || (!excluded.contains(index) && excluded.count == names.count - 1))
            }
        }
    }

    private func platePicker(_ project: PrintProject) -> some View {
        let palette = PlatePreviewPalette(filaments: project.filamentColors)
        return Section(L("Kies een bouwplaat")) {
            ForEach(project.plates) { plate in
                Button {
                    if selectedPlate != plate.id {
                        selectedPlate = plate.id
                        renderedPlate = nil
                        generated = nil
                        error = nil
                    }
                } label: {
                    HStack(spacing: 12) {
                        Group {
                            if let thumbnail = plateThumbnails[plate.id] {
                                PlatePreview(data: nil, height: 90, thumbnail: thumbnail, palette: palette)
                            } else if let outline = plateOutlines[plate.id] {
                                PlateLayoutPreview(layout: outline, palette: palette, compact: true)
                            } else {
                                PlatePreview(data: nil, height: 90, palette: palette)
                            }
                        }
                        .frame(width: 108)
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(plate.name).font(.subheadline.weight(.semibold))
                            Text(plate.partNames.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: selectedPlate == plate.id ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selectedPlate == plate.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedPlate == plate.id ? .isSelected : [])
                .disabled(busy)
            }
        }
    }

    private func loadPlateThumbnails() async {
        guard let project, !project.requiresGeometryProfile, project.plates.count > 1, let projectFile else { return }
        let request = projectID
        let palette = PlatePreviewPalette(filaments: project.filamentColors)
        for plate in project.plates {
            guard !Task.isCancelled, request == projectID else { return }
            if plateThumbnails[plate.id] != nil { continue }
            let embedded = PlateThumbnail.load(project.previews[plate.id], forPicker: true)
            if let embedded { plateThumbnails[plate.id] = embedded }
            guard OrcaBridge.isAvailable, embedded?.needsMesh != false else { continue }

            let existing = renderedPlate
            let preview: ProjectPlateRender?
            if existing?.id == plate.id, existing?.excluded.isEmpty == true, layouts[plate.id] == nil {
                preview = existing?.preview
            } else {
                preview = try? await Self.loadPreview(projectFile, index: plate.engineIndex, mode: .original)
            }
            guard !Task.isCancelled, request == projectID else { return }
            if let preview, let image = PlateThumbnail.render(preview, palette: palette) {
                plateThumbnails[plate.id] = image
            } else if embedded == nil {
                plateOutlines[plate.id] = preview?.layout
            }
        }
    }

    private func loadPlatePreview() async {
        guard OrcaBridge.isAvailable, let project, let projectFile,
              let plate = project.plates.first(where: { $0.id == selectedPlate })
        else { return }
        let requestID = projectID
        let mode = layouts[plate.id]?.mode.bridge ?? .original
        let excluded = excludedParts[plate.id] ?? []
        let profile = geometryProfile ?? (project.requiresGeometryProfile ? Self.previewProfile : nil)
        if project.requiresGeometryProfile, profile == nil { return }
        do {
            let preview = try await Self.loadPreview(projectFile, index: plate.engineIndex, mode: mode,
                                                     geometryProfile: profile, excluded: excluded)
            guard !Task.isCancelled, !placing, projectID == requestID, selectedPlate == plate.id,
                  mode == (layouts[plate.id]?.mode.bridge ?? .original),
                  excluded == (excludedParts[plate.id] ?? []) else { return }
            renderedPlate = (plate.id, preview, excluded)
            if let placement = layouts[plate.id]?.mode {
                layouts[plate.id] = (placement, preview.layout)
            }
            if mode == .original, excluded.isEmpty, project.previews[plate.id] == nil {
                plateOutlines[plate.id] = preview.layout
            }
        } catch {
            guard !Task.isCancelled, !placing, projectID == requestID, selectedPlate == plate.id else { return }
            self.error = L(error.localizedDescription)
        }
    }

    nonisolated private static func loadPreview(
        _ projectFile: ModelFile, index: Int, mode: OrcaPlacementMode, geometryProfile: GeometrySliceProfile? = nil,
        excluded: Set<Int> = [], includeMesh: Bool = true
    ) async throws -> ProjectPlateRender {
        guard let profiles = Bundle.main.resourceURL?.appendingPathComponent("OrcaProfiles")
        else { throw CocoaError(.fileNoSuchFile) }
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let data = FileManager.default.temporaryDirectory.appendingPathComponent("PrintLANPreview", isDirectory: true)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            return try Self.renderPlate(projectFile, index: index, mode: mode, geometryProfile: geometryProfile,
                                        excluded: excluded, includeMesh: includeMesh, resources: profiles, data: data)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    nonisolated private static func renderPlate(
        _ projectFile: ModelFile, index: Int, mode: OrcaPlacementMode, geometryProfile: GeometrySliceProfile?,
        excluded: Set<Int> = [], includeMesh: Bool = true, resources: URL, data: URL
    ) throws -> ProjectPlateRender {
        defer { withExtendedLifetime(projectFile) {} }
        let projectURL = projectFile.url
        let accessing = projectURL.startAccessingSecurityScopedResource()
        defer { if accessing { projectURL.stopAccessingSecurityScopedResource() } }
        let preview = try OrcaBridge.preview(project: projectURL, plateIndex: index, geometryProfile: geometryProfile?.bridge,
                                             placement: mode, excludedObjects: excluded.sorted().map { NSNumber(value: $0) },
                                             includeMesh: includeMesh, resources: resources, data: data)
        let layout = try JSONDecoder().decode(ProjectPlateLayout.self, from: preview.layoutJSON)
        return ProjectPlateRender(layout: layout, positions: preview.positions, normals: preview.normals)
    }

    private func placementSection(_ project: PrintProject) -> some View {
        let status = connection.status
        let palette = PlatePreviewPalette(filaments: project.filamentColors,
                                         assignments: assignments, slots: (status?.amsSlots ?? []) + (status?.externalSpools ?? []))
        return Section(L("Onderdelen op de bouwplaat")) {
            if let renderedPlate, renderedPlate.id == selectedPlate {
                ProjectSpatialPreview(preview: renderedPlate.preview, palette: palette)
                    .id(renderedPlate.preview.id)
            } else if project.requiresGeometryProfile, OrcaBridge.isAvailable, Self.previewProfile != nil, error == nil {
                ProgressView(L("3D-weergave laden…"))
            } else if let saved = layouts[selectedPlate] {
                PlateLayoutPreview(layout: saved.preview, palette: palette)
            } else {
                PlatePreview(data: project.previews[selectedPlate],
                             palette: PlatePreviewPalette(filaments: project.filamentColors))
            }
            if !canPlace {
                Text(L("Voorbeeldplaat. Kies een printer en filament voor plaatsing en slicing."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let saved = layouts[selectedPlate] {
                Label(
                    L(saved.preview.fits ? "Deze indeling wordt gebruikt bij het slicen." : "De onderdelen passen niet samen op de bouwplaat."),
                    systemImage: saved.preview.fits ? "checkmark.circle" : "exclamationmark.triangle"
                )
                .font(.subheadline)
                .foregroundStyle(saved.preview.fits ? Color.secondary : Color.red)
            } else if renderedPlate?.id == selectedPlate, renderedPlate?.preview.layout.fits == false {
                Label(L("Gebruik ‘Zorg dat alles op het bed ligt’ of pas de indeling aan voordat je slicet."),
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else {
                Text(L(project.requiresGeometryProfile ? "Model op de gekozen bouwplaat" : "Oorspronkelijke indeling uit het 3MF-bestand"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if placing {
                ProgressView(L("Onderdelen plaatsen…"))
            }
            if let renderedPlate, renderedPlate.id == selectedPlate, renderedPlate.preview.layout.partNames.count > 1 {
                partSelection(plateID: selectedPlate, names: renderedPlate.preview.layout.partNames)
            }
            if canPlace && OrcaBridge.isAvailable {
                ForEach(ProjectPlacement.allCases) { mode in
                    Button { place(mode) } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: mode.icon)
                                .foregroundStyle(.tint)
                                .frame(width: 22)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L(mode.title)).font(.subheadline.weight(.semibold))
                                Text(L(mode.description)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if layouts[selectedPlate]?.mode == mode {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(layouts[selectedPlate]?.mode == mode ? .isSelected : [])
                    .disabled(busy)
                }
                if layouts[selectedPlate] != nil {
                    Button(L("Herstel oorspronkelijke plaatsing"), systemImage: "arrow.uturn.backward") {
                        layouts[selectedPlate] = nil
                        renderedPlate = nil
                        projectID = UUID()
                        generated = nil
                        error = nil
                    }
                    .disabled(busy)
                }
            }
        }
    }

    private func cancelImport() {
        importTask?.cancel()
        importTask = nil
        error = nil
    }

    private func closeProject() {
        cancelImport()
        projectID = UUID()
        renderedPlate = nil
        incomingFile = nil
        project = nil
        importedJob = nil
        projectFile = nil
        selectedPlate = ""
        generated = nil
        error = nil
        cacheNotice = nil
        resetProjectOptions()
    }

    private func resetProjectOptions() {
        printOptions = nil
        assignments = [:]
        layouts = [:]
        excludedParts = [:]
        filamentOverrides = [:]
        sliceHeads = [:]
        plateOutlines = [:]
        plateThumbnails = [:]
        selectGeometryMachine(nil)
    }

    private func projectPrinterModel(_ project: PrintProject) -> String? {
        project.requiresGeometryProfile ? geometryMachine?.printer_model : project.printerModel
    }

    private var canSendToPrinter: Bool {
        !busy && connection.uploadingJobID == nil && connection.startingJobID == nil
    }

    private func sendToPrinter(_ job: PrinterJob) {
        guard canSendToPrinter else { return }
        let sources = Dictionary(uniqueKeysWithValues: job.usedFilaments.map {
            ($0, connection.printSources(for: job, filament: $0))
        })
        prepareJob(job, printOptions, spoolAssignments(for: job, sources: sources))
    }

    private func spoolAssignments(for job: PrinterJob, sources: [Int: [PrinterAMSSlot]]) -> [Int: Int] {
        var choices = assignments.filter { index, id in
            guard job.usedFilaments.contains(index) else { return false }
            if id == AMSAssignmentPicker.externalSpool { return job.canStartWithoutAMS }
            guard connection.status != nil else { return true }
            return job.filamentTypes.indices.contains(index) && (sources[index] ?? []).contains {
                $0.id == id && $0.material.caseInsensitiveCompare(job.filamentTypes[index]) == .orderedSame
            }
        }
        let amsSources = sources.mapValues { $0.filter { !$0.isExternal } }
        AMSAssignmentPicker.suggest(types: job.filamentTypes, colors: job.filamentColors, indices: job.usedFilaments,
                                    slots: [], sourcesByFilament: amsSources, assignments: &choices)
        return choices
    }

    private func place(_ mode: ProjectPlacement) {
        guard !busy, canPlace, let projectFile,
              let plate = project?.plates.first(where: { $0.id == selectedPlate }),
              let profiles = Bundle.main.resourceURL?.appendingPathComponent("OrcaProfiles")
        else { return }
        let requestID = projectID
        let profile = geometryProfile
        let excluded = excludedParts[plate.id] ?? []
        placing = true
        error = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    let engine = try ModelFile.temporary(named: "Data")
                    defer { withExtendedLifetime(engine) {} }
                    try FileManager.default.createDirectory(at: engine.url, withIntermediateDirectories: false)
                    return try Self.renderPlate(projectFile, index: plate.engineIndex, mode: mode.bridge,
                                                geometryProfile: profile, excluded: excluded,
                                                resources: profiles, data: engine.url)
                }
            }.value
            placing = false
            guard requestID == projectID else { return }
            switch result {
            case .success(let preview):
                layouts[plate.id] = (mode, preview.layout)
                renderedPlate = (plate.id, preview, excluded)
                generated = nil
            case .failure(let failure):
                error = L(failure.localizedDescription)
            }
        }
    }

    private func consumeIncomingFile() {
        guard !busy, let file = incomingFile else { return }
        incomingFile = nil
        browsingSite = nil
        showSavedPrints = false
        open(file)
    }

    private func open(_ file: ModelFile, saved: Bool = false) {
        guard !slicing, !placing else { return }
        importTask?.cancel()
        error = nil
        importTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Self.importFile(file) }
            }.value
            var source = file
            var cacheNotice: String?
            if !Task.isCancelled, !saved, case .success = result {
                do {
                    if let copy = try await ImportCache.shared.store(file.url) {
                        source = ModelFile(copy)
                    } else {
                        cacheNotice = L("Dit bestand is groter dan 500 MB en wordt niet bewaard.")
                    }
                } catch {
                    cacheNotice = L("Het model kon niet worden bewaard.")
                }
            }
            guard !Task.isCancelled else { return }
            importTask = nil
            self.cacheNotice = cacheNotice
            switch result {
            case .success(.project(let imported)):
                resetProjectOptions()
                projectID = UUID()
                renderedPlate = nil
                selectedPlate = imported.plates.first?.id ?? ""
                project = imported
                if imported.requiresGeometryProfile {
                    let machines = GeometryMachine.all.filter { $0.printer_model == pairedModel }
                    let match = machines.first {
                        connection.nozzleCheck(for: $0.nozzle_diameter.compactMap(Double.init)) == .matches
                    }
                    let fallback = machines.first {
                        $0.nozzle_diameter.allSatisfy { $0 == "0.4" } &&
                            connection.nozzleCheck(for: $0.nozzle_diameter.compactMap(Double.init)) == .unknown
                    }
                    selectGeometryMachine(match ?? fallback)
                }
                projectFile = source
                generated = nil
                importedJob = nil
            case .success(.job(let job)):
                resetProjectOptions()
                projectID = UUID()
                renderedPlate = nil
                importedJob = job
                project = nil
                projectFile = nil
                generated = nil
            case .failure(let failure):
                error = L(failure.localizedDescription)
            }
        }
    }

    private func loadSavedModels() async {
        let files = try? await ImportCache.shared.files()
        guard !Task.isCancelled else { return }
        savedModels = files ?? []
    }

    private actor ImportCache {
        static let shared = ImportCache()
        private let limit: Int64 = 500_000_000

        private struct Entry {
            let folder: URL
            let file: URL
            let added: Date
            let size: Int64
        }

        func files() throws -> [URL] {
            let entries = try entries(in: library())
            return try evictOldest(in: entries, keepingAtMost: limit).reversed().map(\.file)
        }

        func store(_ url: URL) throws -> URL? {
            try Task.checkCancellation()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize else {
                throw CocoaError(.fileReadUnknown)
            }
            guard size <= limit else { return nil }

            let files = FileManager.default
            let library = try library()
            let id = UUID().uuidString
            let staging = files.temporaryDirectory.appendingPathComponent("MadakeImport-" + id, isDirectory: true)
            let folder = library.appendingPathComponent(id, isDirectory: true)
            let name = url.lastPathComponent
            let stagedFile = staging.appendingPathComponent(name)
            try files.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: staging) }
            try files.copyItem(at: url, to: stagedFile)
            try Task.checkCancellation()

            let stagedValues = try stagedFile.resourceValues(forKeys: [.fileSizeKey])
            guard let copiedSize = stagedValues.fileSize else { throw CocoaError(.fileReadUnknown) }
            guard copiedSize <= limit else { return nil }
            _ = try evictOldest(in: entries(in: library), keepingAtMost: limit - Int64(copiedSize))
            try files.moveItem(at: staging, to: folder)
            return folder.appendingPathComponent(name)
        }

        private func library() throws -> URL {
            let files = FileManager.default
            var folder = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: true)
                .appendingPathComponent("SavedModels", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            return folder
        }

        private func entries(in library: URL) throws -> [Entry] {
            let files = FileManager.default
            let folders = try files.contentsOfDirectory(at: library, includingPropertiesForKeys: [.creationDateKey],
                                                         options: .skipsHiddenFiles)
            return try folders.compactMap { folder in
                guard UUID(uuidString: folder.lastPathComponent) != nil else { return nil }
                let contents = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
                guard let file = contents.first, contents.count == 1,
                      let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
                let added = try folder.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast
                return Entry(folder: folder, file: file, added: added, size: Int64(size))
            }.sorted {
                $0.added == $1.added ? $0.folder.path < $1.folder.path : $0.added < $1.added
            }
        }

        private func evictOldest(in entries: [Entry], keepingAtMost capacity: Int64) throws -> ArraySlice<Entry> {
            var total = entries.reduce(Int64(0)) { $0 + $1.size }
            var remaining = entries[...]
            while total > capacity, let oldest = remaining.first {
                try FileManager.default.removeItem(at: oldest.folder)
                total -= oldest.size
                remaining = remaining.dropFirst()
            }
            return remaining
        }
    }

    private func slice() {
        guard !busy, canSlice,
              let projectFile, let project,
              let plate = project.plates.first(where: { $0.id == selectedPlate }),
              let profiles = Bundle.main.resourceURL?.appendingPathComponent("OrcaProfiles")
        else { return }

        let placement = layouts[selectedPlate]?.mode.bridge ?? .original
        let profile = geometryProfile
        let excluded = excludedParts[plate.id] ?? []
        let filamentPresets = filamentOverrides.mapValues(\.name)
        let preset = processPreset
        let options = SliceOption.orcaOptions(processOverrides)
        let physicalExtruders: [Int: Int]
        if let model = projectPrinterModel(project), PrinterConnection.supportsTwoTools(model) {
            physicalExtruders = (sliceHeads[plate.id] ?? [:]).mapValues(\.rawValue)
        } else {
            physicalExtruders = [:]
        }
        let requestID = projectID
        slicing = true
        error = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try Self.slice(projectFile, plateIndex: plate.engineIndex, placement: placement,
                                   geometryProfile: profile, excluded: excluded, filamentPresets: filamentPresets,
                                   physicalExtruders: physicalExtruders, processPreset: preset, processOptions: options,
                                   profiles: profiles, name: plate.name,
                                   producePackage: profile != nil || project.printerModel?.hasPrefix("Bambu Lab ") == true)
                }
            }.value
            slicing = false
            guard requestID == projectID else { return }
            switch result {
            case .success(let output): generated = output
            case .failure(let failure): error = L(failure.localizedDescription)
            }
        }
    }

    private enum ImportedFile { case project(PrintProject), job(PrinterJob) }

    private struct SliceOutput {
        let gcode: ModelFile
        let job: PrinterJob?
        let layerPreview: URL?
        let packageError: String?
        let warnings: [String]
        let estimatedSeconds: Double

        var estimatedPrintTime: String? {
            guard estimatedSeconds > 0, let minutes = Int(exactly: (estimatedSeconds / 60).rounded(.up)) else {
                return nil
            }
            if minutes < 60 { return "\(minutes) min" }
            return String(format: L("%@ u %@ min"), String(minutes / 60), String(minutes % 60))
        }
    }

    nonisolated private static func importFile(_ input: ModelFile) throws -> ImportedFile {
        defer { withExtendedLifetime(input) {} }
        let url = input.url
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let explicitPackage = url.lastPathComponent.lowercased().hasSuffix(".gcode.3mf")
        guard explicitPackage ||
                (url.pathExtension.lowercased() == "3mf" && (try? PrinterJob.containsSingleSlicedPlate(at: url)) == true) else {
            return .project(try PrintProject(url: url))
        }
        let copy = try ModelFile.temporary(named: url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: copy.url)
        let stem = url.deletingPathExtension()
        let name = (explicitPackage ? stem.deletingPathExtension() : stem).lastPathComponent
        return .job(try PrinterJob(file: copy.url, name: name, retainedFile: copy))
    }

    nonisolated private static func slice(
        _ projectFile: ModelFile, plateIndex: Int, placement: OrcaPlacementMode, geometryProfile: GeometrySliceProfile?,
        excluded: Set<Int>, filamentPresets: [Int: String],
        physicalExtruders: [Int: Int], processPreset: String?, processOptions: [String: String],
        profiles: URL, name: String, producePackage: Bool
    ) throws -> SliceOutput {
        defer { withExtendedLifetime(projectFile) {} }
        let projectURL = projectFile.url
        let accessing = projectURL.startAccessingSecurityScopedResource()
        defer { if accessing { projectURL.stopAccessingSecurityScopedResource() } }
        let files = FileManager.default
        let outputFile = try ModelFile.temporary(named: "Bouwplaat-\(plateIndex + 1).gcode")
        let output = outputFile.url
        let data = output.deletingLastPathComponent().appendingPathComponent("Data", isDirectory: true)
        try files.createDirectory(at: data, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: data) }
        let package = producePackage ? output.appendingPathExtension("3mf") : nil
        let layerPreview = output.appendingPathExtension("layers")
        var packagingFailure: String?
        var warnings: NSArray?
        var estimatedSeconds: Double = 0
        do {
            try OrcaBridge.slice(project: projectURL, plateIndex: plateIndex, geometryProfile: geometryProfile?.bridge,
                                 placement: placement, excludedObjects: excluded.sorted().map { NSNumber(value: $0) },
                                 filamentPresets: Dictionary(uniqueKeysWithValues: filamentPresets.map { (NSNumber(value: $0.key), $0.value) }),
                                 physicalExtruders: Dictionary(uniqueKeysWithValues: physicalExtruders.map {
                                     (NSNumber(value: $0.key), NSNumber(value: $0.value))
                                 }),
                                 processPreset: processPreset, processOptions: processOptions,
                                 resources: profiles,
                                 data: data, output: output, package: package, layerPreview: layerPreview,
                                 estimatedSeconds: &estimatedSeconds, warnings: &warnings)
        } catch {
            guard files.fileExists(atPath: output.path), package != nil else { throw error }
            packagingFailure = L(error.localizedDescription)
        }
        let messages = warnings as? [String] ?? []
        let preview = files.fileExists(atPath: layerPreview.path) ? layerPreview : nil
        let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        guard let package, packagingFailure == nil else {
            if let package { try? files.removeItem(at: package) }
            return SliceOutput(gcode: outputFile, job: nil, layerPreview: preview,
                               packageError: packagingFailure, warnings: messages, estimatedSeconds: estimatedSeconds)
        }
        do {
            try PrinterJob.completeExportMetadata(at: package, profiles: profiles)
            let job = try PrinterJob(file: package, name: name, retainedFile: outputFile)
            if !job.matchesPhysicalExtruders(physicalExtruders) {
                try? files.removeItem(at: package)
                return SliceOutput(gcode: outputFile, job: nil, layerPreview: preview,
                                   packageError: L("Orca gebruikte de gekozen nozzle niet. Kies een andere nozzle en slice opnieuw."),
                                   warnings: messages, estimatedSeconds: estimatedSeconds)
            }
            return SliceOutput(gcode: outputFile, job: job, layerPreview: preview,
                               packageError: nil, warnings: messages, estimatedSeconds: estimatedSeconds)
        } catch {
            try? files.removeItem(at: package)
            return SliceOutput(gcode: outputFile, job: nil, layerPreview: preview,
                               packageError: L(error.localizedDescription), warnings: messages, estimatedSeconds: estimatedSeconds)
        }
    }
}


struct PrintStartOptionsFields: View {
    @Binding var options: PrinterStartOptions

    var body: some View {
        Toggle(L("Bouwplaat nivelleren"), isOn: $options.bedLeveling)
        Toggle(L("Flowkalibratie"), isOn: $options.flowCalibration)
        Toggle(L("Trillingskalibratie"), isOn: $options.vibrationCalibration)
        Toggle(L("Laaginspectie"), isOn: $options.layerInspection)
        Toggle("Timelapse", isOn: $options.timelapse)
    }
}

private enum ProjectPlacement: CaseIterable, Identifiable {
    case automatic, fitOnBed, optimized

    var id: Self { self }

    var bridge: OrcaPlacementMode {
        switch self {
        case .automatic: .automatic
        case .fitOnBed: .fitOnBed
        case .optimized: .optimized
        }
    }

    var title: String {
        switch self {
        case .automatic: "Automatisch plaatsen"
        case .fitOnBed: "Zorg dat alles op het bed ligt"
        case .optimized: "Optimaal verdelen"
        }
    }

    var description: String {
        switch self {
        case .automatic: "Rangschik de onderdelen zonder ze te draaien."
        case .fitOnBed: "Behoud de indeling waar het past en leg de onderdelen vlak op het bed."
        case .optimized: "Draai onderdelen waar nodig om ze dichter bij elkaar te plaatsen."
        }
    }

    var icon: String {
        switch self {
        case .automatic: "wand.and.stars"
        case .fitOnBed: "arrow.down.to.line"
        case .optimized: "square.grid.2x2"
        }
    }
}

private struct ProjectPlateLayout: Decodable, Sendable {
    let bed: [[Double]]
    let excluded: [[[Double]]]
    let objects: [[[Double]]]
    let partNames: [String]
    let fits: Bool
    let usedFilaments: [Int]
    let plateFilaments: [Int]
    let meshFilaments: [Int]
}

struct PlatePreviewPalette: Equatable {
    private let colors: [Int: UInt32]

    init(filaments: [String], assignments: [Int: Int] = [:], slots: [PrinterAMSSlot] = []) {
        var colors: [Int: UInt32] = [:]
        for (index, color) in filaments.enumerated() {
            colors[index] = Self.rgb(color)
        }
        for (index, slotID) in assignments {
            if let hex = slots.first(where: { $0.id == slotID })?.color, let rgb = Self.rgb(hex) {
                colors[index] = rgb
            }
        }
        self.colors = colors
    }

    private static func rgb(_ hex: String) -> UInt32? {
        let hex = hex.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "#")))
        guard hex.count == 6 || hex.count == 8 else { return nil }
        return UInt32(hex.prefix(6), radix: 16)
    }

    func color(for filament: Int) -> UIColor {
        guard let rgb = colors[filament] else {
            return UIColor(red: 0.32, green: 0.65, blue: 0.81, alpha: 1)
        }
        return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                       green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    func backdrop(for filaments: [Int] = [], lightGray: CGFloat = 0.92) -> CGFloat? {
        let indices = filaments.isEmpty ? Array(colors.keys) : filaments
        let luminances = Set(indices).compactMap { colors[$0] }.map { rgb in
            0.2126 * Self.linear(Double((rgb >> 16) & 255) / 255)
                + 0.7152 * Self.linear(Double((rgb >> 8) & 255) / 255)
                + 0.0722 * Self.linear(Double(rgb & 255) / 255)
        }
        return Self.contrastingGray(for: luminances, lightGray: lightGray)
    }

    static func contrastingGray(for luminances: [Double], lightGray: CGFloat = 0.92) -> CGFloat? {
        guard !luminances.isEmpty else { return nil }
        func minimumContrast(_ gray: CGFloat) -> Double {
            let light = Self.linear(Double(gray))
            return luminances.map { (max(light, $0) + 0.05) / (min(light, $0) + 0.05) }.min() ?? 1
        }
        return [CGFloat(0.13), 0.48, lightGray].max { minimumContrast($0) < minimumContrast($1) }
    }

    static func linear(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
}

private struct ProjectPlateRender: Sendable {
    let id = UUID()
    let layout: ProjectPlateLayout
    let positions: [Data]
    let normals: [Data]

    func meshNodes(palette: PlatePreviewPalette) -> [SCNNode] {
        zip(positions, normals).enumerated().compactMap { index, mesh in
            let (positions, normals) = mesh
            let count = positions.count / (3 * MemoryLayout<Float>.size)
            guard count > 0, normals.count == positions.count else { return nil }
            let filament = layout.meshFilaments.indices.contains(index) ? layout.meshFilaments[index] : 0
            let stride = 3 * MemoryLayout<Float>.size
            let vertices = SCNGeometrySource(data: positions, semantic: .vertex, vectorCount: count,
                                             usesFloatComponents: true, componentsPerVector: 3,
                                             bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: stride)
            let faces = SCNGeometrySource(data: normals, semantic: .normal, vectorCount: count,
                                          usesFloatComponents: true, componentsPerVector: 3,
                                          bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0, dataStride: stride)
            let indices = SCNGeometryElement(data: nil, primitiveType: .triangles,
                                             primitiveCount: count / 3, bytesPerIndex: 4)
            let geometry = SCNGeometry(sources: [vertices, faces], elements: [indices])
            let material = SCNMaterial()
            material.diffuse.contents = palette.color(for: filament)
            geometry.materials = [material]
            return SCNNode(geometry: geometry)
        }
    }
}

private struct ProjectSpatialPreview: View {
    let preview: ProjectPlateRender
    let palette: PlatePreviewPalette
    @State private var topView = false
    @State private var scene: SCNScene?
    @State private var camera: SCNNode?
    @State private var previewHeight: CGFloat = 280

    var body: some View {
        VStack(spacing: 8) {
            if let scene, let camera, !topView {
                SceneView(scene: scene, pointOfView: camera, options: [.allowsCameraControl, .autoenablesDefaultLighting],
                          antialiasingMode: .multisampling4X)
                    .frame(height: previewHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel(L("Driedimensionale bouwplaat"))
                    .accessibilityHint(L("Sleep om te draaien en knijp om te zoomen."))
            } else {
                PlateLayoutPreview(layout: preview.layout, palette: palette, height: previewHeight - 30)
            }
            if scene != nil {
                Button(topView ? L("3D-weergave") : L("Bovenaanzicht"),
                       systemImage: topView ? "cube" : "viewfinder") {
                    topView.toggle()
                }
                .buttonStyle(.bordered)
            } else if preview.positions.isEmpty {
                Text(L("3D-weergave is niet beschikbaar voor deze bouwplaat."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { geometry in
            min(520, max(280, (geometry.size.width * 0.65).rounded()))
        } action: {
            previewHeight = $0
        }
        .onChange(of: palette, initial: true) { _, _ in
            if !preview.positions.isEmpty { buildScene() }
        }
    }

    private func buildScene() {
        let points = preview.layout.bed.filter { $0.count == 2 }
            .map { CGPoint(x: $0[0], y: $0[1]) }
        guard let first = points.first, points.count >= 3 else { return }
        let outline = UIBezierPath()
        outline.move(to: first)
        for point in points.dropFirst() { outline.addLine(to: point) }
        outline.close()
        let bounds = outline.bounds
        let span = max(bounds.width, bounds.height)
        guard span.isFinite, span > 0 else { return }

        let scene = SCNScene()
        let backdrop = palette.backdrop(for: preview.layout.plateFilaments) ?? 0.13
        scene.background.contents = UIColor(white: backdrop, alpha: 1)
        let model = SCNNode()
        // The printer's Z axis is SceneKit's vertical Y axis.
        model.eulerAngles.x = -.pi / 2
        scene.rootNode.addChildNode(model)

        let bedDepth: CGFloat = 3
        let bed = SCNShape(path: outline, extrusionDepth: bedDepth)
        bed.chamferMode = .both
        bed.chamferRadius = 1

        let surface = SCNMaterial()
        surface.lightingModel = .constant
        surface.diffuse.contents = UIColor(white: backdrop > 0.7 ? 0.78 : backdrop + 0.12, alpha: 1)

        let edge = SCNMaterial()
        edge.lightingModel = .constant
        edge.diffuse.contents = UIColor(white: backdrop < 0.4 ? 0.53 : 0.27, alpha: 1)
        // The faces, side wall, and both bevels follow SceneKit's geometry element order.
        bed.materials = [surface, surface, edge, edge, edge]

        let bedNode = SCNNode(geometry: bed)
        bedNode.position.z = -Float(bedDepth / 2) - 0.1
        model.addChildNode(bedNode)

        var minExtent = SCNVector3(Float(bounds.minX), Float(bounds.minY), 0)
        var maxExtent = SCNVector3(Float(bounds.maxX), Float(bounds.maxY), 0)
        for node in preview.meshNodes(palette: palette) {
            let (low, high) = node.boundingBox
            minExtent = SCNVector3(min(minExtent.x, low.x), min(minExtent.y, low.y), min(minExtent.z, low.z))
            maxExtent = SCNVector3(max(maxExtent.x, high.x), max(maxExtent.y, high.y), max(maxExtent.z, high.z))
            model.addChildNode(node)
        }

        let center = SCNVector3((minExtent.x + maxExtent.x) / 2, (minExtent.z + maxExtent.z) / 2,
                                -(minExtent.y + maxExtent.y) / 2)
        let size = max(maxExtent.x - minExtent.x, maxExtent.y - minExtent.y, maxExtent.z - minExtent.z)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zFar = Double(size) * 20
        camera.position = SCNVector3(center.x + size, center.y + size * 0.9, center.z + size * 1.3)
        camera.look(at: center)
        scene.rootNode.addChildNode(camera)
        self.camera = camera
        self.scene = scene
    }
}

private struct PlateLayoutPreview: View {
    let layout: ProjectPlateLayout
    let palette: PlatePreviewPalette
    var compact = false
    var height: CGFloat = 250

    var body: some View {
        VStack(spacing: 4) {
            drawing
                .frame(height: compact ? 90 : height)
                .clipped()
                .accessibilityLabel(L("Bovenaanzicht bouwplaat"))
            if !compact {
                Label(L("Voorkant"), systemImage: "chevron.up")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
            }
        }
    }

    private var drawing: some View {
        Canvas { context, size in
            let xs = layout.bed.compactMap { $0.first }
            let ys = layout.bed.compactMap { $0.count == 2 ? $0[1] : nil }
            guard let minX = xs.min(), let maxX = xs.max(), maxX > minX,
                  let minY = ys.min(), let maxY = ys.max(), maxY > minY else { return }
            let inset: CGFloat = compact ? 8 : 20
            let scale = min((size.width - inset) / (maxX - minX), (size.height - inset) / (maxY - minY))
            guard scale > 0 else { return }

            func outline(_ points: [[Double]]) -> Path {
                let coordinates = points.compactMap { point -> CGPoint? in
                    guard point.count == 2 else { return nil }
                    return CGPoint(x: size.width / 2 + (point[0] - (minX + maxX) / 2) * scale,
                                   y: size.height / 2 - (point[1] - (minY + maxY) / 2) * scale)
                }
                guard let first = coordinates.first else { return Path() }
                return Path { path in
                    path.move(to: first)
                    path.addLines(Array(coordinates.dropFirst()))
                    path.closeSubpath()
                }
            }

            let bed = outline(layout.bed)
            let backdrop = palette.backdrop(for: layout.plateFilaments) ?? 0.13
            let edge: Color = backdrop > 0.6 ? .black : .white
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: backdrop)))
            context.stroke(bed, with: .color(edge.opacity(0.55)))
            for zone in layout.excluded {
                context.fill(outline(zone), with: .color(.red.opacity(0.24)))
            }
            let filament = layout.plateFilaments.first ?? 0
            let isSingleFilament = Set(layout.plateFilaments).count <= 1
            let tint = isSingleFilament ? Color(uiColor: palette.color(for: filament)) : edge
            for object in layout.objects {
                let shape = outline(object)
                context.fill(shape, with: .color(tint.opacity(0.85)))
                context.stroke(shape, with: .color(layout.fits ? edge.opacity(0.55) : .red), lineWidth: 1.2)
            }
        }
    }
}

enum PrintLANAccent: String, CaseIterable, Identifiable {
    case iceBlue, mint, lavender, silver, orange

    var id: String { rawValue }

    var name: String {
        switch self {
        case .iceBlue: L("IJsblauw")
        case .mint: L("Mint")
        case .lavender: L("Lavendel")
        case .silver: L("Zilver")
        case .orange: L("Oranje")
        }
    }

    var rgb: (red: UInt8, green: UInt8, blue: UInt8) {
        switch self {
        case .iceBlue: (112, 191, 255)
        case .mint: (89, 217, 192)
        case .lavender: (183, 161, 255)
        case .silver: (210, 216, 224)
        case .orange: (255, 135, 43)
        }
    }

    var fill: Color {
        let color = rgb
        return Color(red: Double(color.red) / 255, green: Double(color.green) / 255,
                     blue: Double(color.blue) / 255)
    }

    var tint: Color {
        let light: UIColor
        switch self {
        case .iceBlue: light = UIColor(red: 0.10, green: 0.35, blue: 0.58, alpha: 1)
        case .mint: light = UIColor(red: 0.04, green: 0.40, blue: 0.32, alpha: 1)
        case .lavender: light = UIColor(red: 0.36, green: 0.25, blue: 0.62, alpha: 1)
        case .silver: light = UIColor(red: 0.32, green: 0.36, blue: 0.41, alpha: 1)
        case .orange: light = UIColor(red: 0.60, green: 0.22, blue: 0.04, alpha: 1)
        }
        let dark = UIColor(fill)
        return Color(uiColor: UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light })
    }
}

private struct PrintLANAccentKey: EnvironmentKey {
    static let defaultValue = PrintLANAccent.iceBlue
}

extension EnvironmentValues {
    var printLANAccent: PrintLANAccent {
        get { self[PrintLANAccentKey.self] }
        set { self[PrintLANAccentKey.self] = newValue }
    }
}

enum PrintLANTheme {
    static let actionText = Color(white: 0.10)
    static let canvas = adaptive(light: UIColor(white: 0.97, alpha: 1),
                                 dark: UIColor(white: 0.095, alpha: 1))
    static let surface = adaptive(light: UIColor(white: 0.92, alpha: 1),
                                   dark: UIColor(white: 0.16, alpha: 1))
    static let status = adaptive(light: UIColor(red: 0.25, green: 0.39, blue: 0.24, alpha: 1),
                                  dark: UIColor(red: 0.66, green: 0.78, blue: 0.58, alpha: 1))

    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in traits.userInterfaceStyle == .dark ? dark : light })
    }
}

extension View {
    @ViewBuilder
    func printLANGlassControls() -> some View {
        if #available(iOS 26, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    func printLANGlassSurface<S: Shape>(in shape: S, interactive: Bool = false,
                                      tint: Color? = nil, fallback: Color) -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            self.background(fallback, in: shape)
        }
    }
}

struct PrintLANPrimaryButton: ButtonStyle {
    @Environment(\.printLANAccent) private var accent
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .foregroundStyle(PrintLANTheme.actionText)
            .background(accent.fill.opacity(isEnabled ? (configuration.isPressed ? 0.76 : 1) : 0.45),
                        in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct PlateThumbnail {
    let image: CGImage
    let backdrop: CGFloat?
    let needsMesh: Bool

    static func load(_ data: Data?, forPicker: Bool = false) -> Self? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 480
        ] as CFDictionary) else { return nil }
        return prepare(image, forPicker: forPicker)
    }

    private static func prepare(_ image: CGImage, forPicker: Bool) -> Self {
        let width = image.width
        let height = image.height
        let rgba = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: rgba),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self)
        else { return Self(image: image, backdrop: nil, needsMesh: true) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // An opaque thumbnail can have its own baked-in background. Leave its framing intact.
        let corners = [0, width - 1, (height - 1) * width, width * height - 1]
        guard corners.contains(where: { pixels[$0 * 4 + 3] < 32 }) else { return Self(image: image, backdrop: nil, needsMesh: true) }

        let linear = (0...255).map { PlatePreviewPalette.linear(Double($0) / 255) }
        var bins = [Int](repeating: 0, count: 100)
        var count = 0
        var left = width
        var right = -1
        var top = height
        var bottom = -1
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let alpha = Int(pixels[offset + 3])
                guard alpha >= 96 else { continue }
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
                let red = linear[min(255, Int(pixels[offset]) * 255 / alpha)]
                let green = linear[min(255, Int(pixels[offset + 1]) * 255 / alpha)]
                let blue = linear[min(255, Int(pixels[offset + 2]) * 255 / alpha)]
                let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
                bins[min(99, Int(luminance * 100))] += 1
                count += 1
            }
        }
        guard count > 0 else { return Self(image: image, backdrop: nil, needsMesh: true) }

        var cumulative = 0
        let low = (count - 1) / 10
        let high = (count - 1) * 9 / 10
        let luminances = bins.enumerated().compactMap { bin, number -> Double? in
            let first = cumulative
            cumulative += number
            guard number > 0, cumulative > low, first <= high else { return nil }
            return (Double(bin) + 0.5) / 100
        }
        let backdrop = PlatePreviewPalette.contrastingGray(for: luminances, lightGray: forPicker ? 0.80 : 0.92)
        guard forPicker else { return Self(image: image, backdrop: backdrop, needsMesh: false) }
        let bounds = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        let needsMesh = max(bounds.width, bounds.height) < 120
        // Avoid enlarging a tiny cluster to fill the whole tile while the mesh loads.
        let margin = max(2, (120 - max(bounds.width, bounds.height)) / 2)
        let crop = bounds.insetBy(dx: -margin, dy: -margin).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        return Self(image: context.makeImage()?.cropping(to: crop) ?? image,
                    backdrop: backdrop, needsMesh: needsMesh)
    }

    private static let metalDevice = MTLCreateSystemDefaultDevice()

    static func render(_ preview: ProjectPlateRender, palette: PlatePreviewPalette) -> Self? {
        guard let metalDevice else { return nil }
        let nodes = preview.meshNodes(palette: palette)
        guard !nodes.isEmpty else { return nil }
        let scene = SCNScene()
        let gray = palette.backdrop(for: preview.layout.plateFilaments, lightGray: 0.80) ?? 0.13
        scene.background.contents = UIColor(white: gray, alpha: 1)
        let model = SCNNode()
        scene.rootNode.addChildNode(model)
        for node in nodes { model.addChildNode(node) }

        let (low, high) = model.boundingBox
        let span = max(high.x - low.x, (high.y - low.y) * 1.2)
        guard span.isFinite, span > 0 else { return nil }
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.projectionDirection = .horizontal
        camera.camera?.orthographicScale = Double(span) * 1.25
        camera.camera?.zNear = 0.1
        camera.camera?.zFar = Double(high.z - low.z + span) + 2
        camera.position = SCNVector3((low.x + high.x) / 2, (low.y + high.y) / 2, high.z + span + 1)
        scene.rootNode.addChildNode(camera)

        let renderer = SCNRenderer(device: metalDevice, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer.autoenablesDefaultLighting = true
        let snapshot = renderer.snapshot(atTime: 0, with: CGSize(width: 324, height: 270),
                                         antialiasingMode: .multisampling4X)
        guard let image = snapshot.cgImage else { return nil }
        return Self(image: image, backdrop: gray, needsMesh: false)
    }
}

private struct PlatePreview: View {
    let data: Data?
    var height: CGFloat = 180
    var thumbnail: PlateThumbnail?
    var palette = PlatePreviewPalette(filaments: [])

    var body: some View {
        let prepared = thumbnail ?? PlateThumbnail.load(data)
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .fill(prepared.map { preview in
                    Color(white: preview.backdrop ?? palette.backdrop() ?? 0.13)
                } ?? PrintLANTheme.surface)
            if let prepared {
                Image(decorative: prepared.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .padding(thumbnail == nil ? 5 : 8)
            } else {
                Image(systemName: "square.dashed")
                    .font(.system(size: 42, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityHidden(true)
    }
}
