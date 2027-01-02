import ImageIO
import Security
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct PrinterView: View {
    @Binding var job: PrinterJob?
    @ObservedObject var connection: PrinterConnection
    @Binding var printOptions: PrinterStartOptions?
    @Binding var printDefaults: PrinterStartOptions
    @Binding var assignments: [Int: Int]
    @Binding var useAMS: Bool
    var isActiveTab = true
    var waitingToUpload = false
    var demoModel: String? = nil
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var settingRowHeight: CGFloat = 44
    @Environment(\.printLANAccent) private var accent
    @AppStorage("printLANAccent") private var selectedAccent: PrintLANAccent = .iceBlue
    @AppStorage("printerHost") private var host = ""
    @AppStorage("printerSerial") private var serial = ""
    @AppStorage("printerModel") private var model = ""
    @AppStorage("printerAutoConnect") private var autoConnect = true
    @AppStorage("printerAutoPlayCamera") private var autoPlayCamera = false
    @AppStorage("printLANLiveActivity") private var liveActivity = true
    @AppStorage("printLANPrintAlerts") private var printAlerts = false
    @State private var alertsDenied = false
    @State private var diagnosticLogToClear: String?
    @State private var autoPlayDismissed = false
    @State private var dashboardWidth: CGFloat = 0
    @State private var externalCamera: ExternalCameraStream?
    @State private var cameraAddress = ""
    @State private var cameraUsername = ""
    @State private var cameraPassword = ""
    @State private var cameraSourceRevision = UUID()
    @State private var cameraSettingsError: String?
    @AppStorage("printLANSavedPrinters") private var savedPrintersData = Data()
    @State private var accessCode = ""
    @State private var credentialWarning = false
    @State private var restoredConnection = false
    @State private var savedConnectionSerial: String?
    @State private var restoredPanel = false
    @AppStorage("printLANLastPrinterPanel") private var lastPanel = ""
    @State private var stopJobID: UUID?
    @State private var nozzleConfirmed = false
    @State private var showCamera = false
    @State private var snapshot: UIImage?
    @State private var snapshotTime: Date?
    @State private var snapshotAttempt = 0
    @State private var showSettings = false
    @State private var openingDemo = false
    @State private var showDemo = false
    @State private var skippedParts: Set<Int> = []
    @State private var skipJobID: UUID?
    @State private var showSkipParts = false
    @State private var showSkipPartList = false
    @State private var selectedHeater: HeaterSelection?
    @State private var selectedSlot: PrinterAMSSlot?
    @State private var selectedDryer: DryerSelection?
    @AppStorage("printLANLanguage") private var language = "en"

    private var safetySection: some View {
        let status = connection.status
        let detectors = PrinterDetection.allCases.filter { status?.detection($0) != nil }
        return Section {
            if let status {
                if let doorCheck = status.doorCheck {
                    Picker(L("Bij open deur"), selection: Binding(
                        get: { doorCheck }, set: connection.setDoorCheck
                    )) {
                        ForEach(PrinterDoorCheck.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    .disabled(!status.isReadyForNewJob)
                }
                if let enabled = status.idleHeatingProtection {
                    Toggle(L("Bescherming tegen doorverwarmen"), isOn: Binding(
                        get: { enabled }, set: connection.setIdleHeatingProtection
                    ))
                    .disabled(!status.isReadyForNewJob)
                }
                if let enabled = status.filamentTangleProtection {
                    Toggle(PrinterSetting.tangleDetection.title, isOn: Binding(
                        get: { enabled }, set: { connection.setPrinterSetting(.tangleDetection, enabled: $0, model: displayModel) }
                    ))
                    .disabled(!status.isReadyForNewJob)
                }
                if let mode = status.smartNozzleClumpingMode {
                    Picker(L("Nozzle-inspectie door aftasten"), selection: Binding(
                        get: { mode }, set: connection.setSmartNozzleClumpingMode
                    )) {
                        Text(L("Uit")).tag(0)
                        Text(L("Aan")).tag(1)
                        Text(L("Automatisch")).tag(2)
                    }
                    .disabled(!status.isReadyForNewJob)
                }
                ForEach(detectors) { feature in
                    if let reading = status.detection(feature) {
                        Toggle(feature.title, isOn: Binding(
                            get: { reading.enabled },
                            set: { connection.setDetection(feature, enabled: $0, sensitivity: reading.sensitivity) }
                        ))
                        .disabled(!status.isReadyForNewJob)
                        if reading.enabled, let sensitivity = reading.sensitivity {
                            Picker(L("Gevoeligheid"), selection: Binding(
                                get: { sensitivity },
                                set: { connection.setDetection(feature, enabled: true, sensitivity: $0) }
                            )) {
                                ForEach(PrinterDetection.Sensitivity.allCases) { level in Text(level.title).tag(level) }
                            }
                            .accessibilityLabel(feature.title + " · " + L("Gevoeligheid"))
                            .disabled(!status.isReadyForNewJob)
                        }
                    }
                }
                if detectors.isEmpty && status.doorCheck == nil && status.idleHeatingProtection == nil &&
                    status.filamentTangleProtection == nil && status.smartNozzleClumpingMode == nil {
                    Text(L("Deze printer meldt geen veiligheidsopties via LAN."))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(L("Verbind je printer om de veiligheidsopties te bekijken."))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L("Veiligheid"))
        } footer: {
            Text(L("De opties hangen af van je printer en firmware. Wijzigen kan als de printer gereed is."))
        }
    }

    private var displayModel: String { demoModel ?? model }

    private struct SavedPrinter: Codable, Identifiable {
        let host: String
        let serial: String
        let model: String

        var id: String { serial.uppercased() }
        var name: String { model.isEmpty ? host : model }
    }

    private var savedPrinters: [SavedPrinter] {
        (try? JSONDecoder().decode([SavedPrinter].self, from: savedPrintersData)) ?? []
    }

    private var usesJPEGCamera: Bool {
        ["Bambu Lab A1", "Bambu Lab A1 mini", "Bambu Lab A2L",
         "Bambu Lab P1P", "Bambu Lab P1S"].contains(displayModel)
    }

    private var showingDashboard: Bool {
        connection.status != nil && (connection.phase == .connected || connection.phase == .reconnecting)
    }

    private var wideDashboard: Bool { dashboardWidth >= 690 && !dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                Group {
                    if showingDashboard, let status = connection.status {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                if let prompt = status.filamentPrompt {
                                    filamentPromptCard(prompt)
                                }
                                if let job {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Text(L("Klaargezet printpakket")).font(.headline)
                                        preparedPrintDetails(job)
                                            .disabled(connection.phase == .reconnecting)
                                    }
                                    .padding(12)
                                    .background(PrintLANTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                                    .id(job.id)
                                }
                                connectionMessage
                                dashboard(status)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: wideDashboard ? 1100 : 700)
                            .frame(maxWidth: .infinity)
                            .background {
                                PrinterScrollBoundary().allowsHitTesting(false)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                            dashboardWidth = $0
                        }
                    } else if connection.isDemo {
                        ContentUnavailableView(L("Voorbeeldgegevens konden niet worden geladen."), systemImage: "printer")
                    } else {
                        List {
                            if let job {
                                Section(L("Klaargezet printpakket")) {
                                    preparedPrintDetails(job)
                                }
                                .id(job.id)
                            }
                            latestFailureSummary
                            if connection.phase == .connecting || connection.phase == .reconnecting {
                                Section {
                                    ProgressView(PrinterConnection.connectingTitle(model: model, host: host))
                                    Button(L("Annuleer"), role: .cancel, action: disconnect)
                                }
                            } else {
                                connectionForm
                            }
                            connectionMessage
                        }
                        .listSectionSpacing(.compact)
                    }
                }
                .task(id: isActiveTab ? job?.id : nil) {
                    guard isActiveTab, let jobID = job?.id else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    reader.scrollTo(jobID, anchor: .top)
                }
            }
            .background(PrintLANTheme.canvas)
            .navigationTitle(showingDashboard ? "" : L("Printer"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar(showingDashboard ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                if !showingDashboard {
                    if !connection.isDemo {
                        ToolbarItem(placement: .cancellationAction) {
                            printerSwitcher {
                                Label(L("Printers"), systemImage: "list.bullet")
                            }
                        }
                    }
                    ToolbarItem(placement: .primaryAction) { optionsButton }
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: {
                if openingDemo {
                    openingDemo = false
                    showDemo = true
                }
            }) {
                NavigationStack {
                    Form {
                        if !connection.isDemo {
                            Section(L("App")) {
                                Picker(L("Taal"), selection: $language) {
                                    Text(L("Systeem")).tag("system")
                                    Text(verbatim: "English").tag("en")
                                    Text(verbatim: "Nederlands").tag("nl")
                                }
                                NavigationLink {
                                    accentChoices
                                } label: {
                                    LabeledContent(L("Accentkleur")) {
                                        accentSwatch(selectedAccent)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Button(L("Printerdemo"), systemImage: "testtube.2") {
                                    openingDemo = true
                                    showSettings = false
                                }
                            }
                            notificationSettings
                            Section(L("Over Madake Slicer")) {
                                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !version.isEmpty {
                                    LabeledContent(L("Versie"), value: version)
                                }
                                NavigationLink(L("Privacybeleid")) {
                                    MadakeLegalText(title: L("Privacybeleid"), filename: "Privacy.txt")
                                }
                                if let url = legalURL("MadakePrivacyURL") {
                                    Link(L("Privacybeleid online"), destination: url)
                                }
                                NavigationLink(L("Opensourcelicenties")) {
                                    licenseList
                                }
                                if let url = legalURL("MadakeSourceURL") {
                                    Link(L("Broncode van deze versie"), destination: url)
                                }
                            }
                        }
                        if !connection.isDemo {
                            Section(L("Verbinding")) {
                                PrinterLANHelpLink(model: displayModel)
                                diagnosticsLogLink
                                NavigationLink {
                                    SavedPrintsView(connection: connection) { savedJob in
                                        var choices: [Int: Int] = [:]
                                        AMSAssignmentPicker.suggest(types: savedJob.filamentTypes, colors: savedJob.filamentColors,
                                                                    indices: savedJob.usedFilaments,
                                                                    slots: [], sourcesByFilament: connection.amsPrintSources(for: savedJob),
                                                                    assignments: &choices)
                                        printOptions = nil
                                        assignments = choices
                                        useAMS = connection.status?.hasAMS == true
                                        job = savedJob
                                        showSettings = false
                                    }
                                } label: {
                                    Label(L("Bestanden op printer"), systemImage: "folder")
                                }
                                .disabled(connection.uploadingJobID != nil)
                            }
                            cameraSettings
                        }
                        Section {
                            PrintStartOptionsFields(options: $printDefaults)
                        } header: {
                            Text(L("Standaard printopties"))
                        } footer: {
                            Text(L("Geldt voor projecten die de standaardinstellingen gebruiken."))
                        }
                        safetySection.disabled(connection.phase == .reconnecting)
                        if let status = connection.status {
                            settings(status).disabled(connection.phase == .reconnecting)
                            climateSettings(status).disabled(connection.phase == .reconnecting)
                            amsSettings(status)
                            printerSettingsSection(status)
                            Section {
                                if !connection.isDemo {
                                    LabeledContent("Firmware", value: connection.firmware ?? L("Onbekend"))
                                    Button(L("Vernieuw status"), systemImage: "arrow.clockwise", action: connection.refresh)
                                    Button(L("Verbreek verbinding"), role: .destructive) {
                                        disconnect()
                                        showSettings = false
                                    }
                                }
                            }
                        }
                        if let message = connection.message {
                            Section { Text(message).foregroundStyle(.secondary) }
                        }
                    }
                    .navigationTitle(L("Opties"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L("Klaar")) { showSettings = false }
                        }
                    }
                }
            }
            .fullScreenCover(isPresented: $showDemo) { PrinterDemoView() }
            .sheet(item: $selectedHeater) { selection in
                NavigationStack {
                    Group {
                        if let limit = connection.status?.temperatureLimit(selection.heater, model: displayModel) {
                            PrinterValueEditor(title: selection.heater.title, unit: "°C", initial: selection.target,
                                               limit: limit, step: 5) { degrees in
                                connection.setTemperature(selection.heater, degrees: degrees, model: displayModel)
                            }
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L("Annuleer")) { selectedHeater = nil }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $selectedSlot) { slot in
                NavigationStack {
                    AMSFilamentEditor(connection: connection, slot: slot, model: displayModel)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(L("Sluiten")) { selectedSlot = nil }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $selectedDryer) { selection in
                NavigationStack {
                    AMSDryerEditor(connection: connection, unit: selection.id)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(L("Sluiten")) { selectedDryer = nil }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showSkipParts, onDismiss: {
                skippedParts.removeAll()
                showSkipPartList = false
            }) {
                NavigationStack {
                    Form {
                        if let status = connection.status {
                            LabeledContent(L("Printerstatus")) { statusLabel(status) }
                        }
                        if connection.loadingParts {
                            ProgressView(L("Onderdelen ophalen…"))
                        } else if connection.skippableParts.isEmpty {
                            ContentUnavailableView(L("Onderdelen overslaan"), systemImage: "square.dashed",
                                description: Text(connection.partsMessage ??
                                    L("Madake Slicer heeft geen objectgegevens voor deze lopende print.")))
                            Button(L("Probeer opnieuw"), systemImage: "arrow.clockwise") {
                                Task { await connection.loadActiveParts() }
                            }
                        } else {
                            let plate = connection.activePartPlate
                            if plate?.mask != nil {
                                Picker(L("Onderdelen kiezen"), selection: $showSkipPartList) {
                                    Label(L("Bouwplaat"), systemImage: "square.grid.3x3").tag(false)
                                    Label(L("Lijst"), systemImage: "list.bullet").tag(true)
                                }
                                .pickerStyle(.segmented)
                            }
                            if let plate, !showSkipPartList {
                                SkipPlateMap(plate: plate, selected: skippedParts,
                                             available: Set(connection.skippableParts.map(\.id))) { part in
                                    if skippedParts.contains(part) { skippedParts.remove(part) }
                                    else { skippedParts.insert(part) }
                                }
                                .id(plate.mask?.id)
                                .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 8, trailing: 8))
                            }
                            if showSkipPartList || plate?.mask == nil {
                                skipPartChoices(connection.skippableParts)
                            }
                        }
                        if let feedback = connection.skipMessage {
                            Text(feedback).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if !connection.loadingParts, !connection.skippableParts.isEmpty {
                            skipSelectionFooter(total: connection.skippableParts.count)
                        }
                    }
                    .onChange(of: connection.status?.activePartJob) { _, _ in
                        skippedParts.removeAll()
                        skipJobID = nil
                    }
                    .onChange(of: connection.skippableParts.map(\.id)) { _, ids in
                        skippedParts.formIntersection(ids)
                    }
                    .task(id: connection.endpoint == nil ? nil : connection.status?.activePartJob) {
                        await connection.loadActiveParts()
                    }
                    .navigationTitle(L("Onderdelen overslaan"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L("Wis selectie")) { skippedParts.removeAll() }
                                .disabled(skippedParts.isEmpty)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L("Klaar")) { showSkipParts = false }
                        }
                    }
                    .confirmationDialog(L("Geselecteerde onderdelen overslaan?"), isPresented: Binding(
                        get: { skipJobID != nil },
                        set: { if !$0 { skipJobID = nil } }
                    ), titleVisibility: .visible, presenting: skipJobID) { jobID in
                        Button(L("Onderdelen overslaan"), role: .destructive) {
                            if connection.skipParts(skippedParts, jobID: jobID) { skippedParts.removeAll() }
                        }
                    }
                }
                .presentationDetents([.large])
            }
            .task {
                guard !connection.isDemo, !restoredConnection else { return }
                restoredConnection = true
                loadCode()
                if savedPrinters.isEmpty, !accessCode.isEmpty {
                    rememberPrinter(host: host, serial: serial)
                }
                restorePanelIfReady()
            }
            .onReceive(connection.$status) { status in restorePanelIfReady(status) }
            .onChange(of: visiblePanel) { _, panel in
                if panel.isEmpty, connection.phase == .disconnected, lastPanel != "options" { return }
                if restoredPanel || !panel.isEmpty {
                    restoredPanel = true
                    lastPanel = panel
                }
            }
            .onChange(of: serial) { _, _ in if !connection.isDemo { loadCode() } }
            .onChange(of: cameraAccount, initial: true) { _, account in
                guard !connection.isDemo else { return }
                let stored = PrinterCodeStore.read(serial: account, service: .camera)
                applyCameraStream(ExternalCameraStream(storedValue: stored))
                cameraSettingsError = nil
                autoPlayDismissed = false
            }
            .onChange(of: isActiveTab) { _, active in
                if active { autoPlayDismissed = false }
            }
            .onChange(of: autoPlayCamera) { _, _ in
                autoPlayDismissed = false
            }
            .onChange(of: job?.id) { _, _ in
                nozzleConfirmed = false
                skippedParts.removeAll()
            }
            .onChange(of: connection.status?.controlJobID) { _, id in
                if stopJobID != id { stopJobID = nil }
            }
            .onChange(of: connection.status?.hasAMS == true) { hadAMS, hasAMS in
                guard !hadAMS, hasAMS, let job, assignments.isEmpty else { return }
                useAMS = true
                AMSAssignmentPicker.suggest(types: job.filamentTypes, colors: job.filamentColors,
                                            indices: job.usedFilaments,
                                            slots: [], sourcesByFilament: connection.amsPrintSources(for: job),
                                            assignments: &assignments)
            }
            .onChange(of: connection.confirmedStartedJobID, initial: true) { _, startedID in
                if let startedID, job?.id == startedID {
                    job = nil
                }
            }
            .onChange(of: connection.phase, initial: true) { previous, phase in
                guard !connection.isDemo else { return }
                if phase == .disconnected {
                    guard previous != phase else { return }
                    savedConnectionSerial = nil
                    restoredPanel = false
                    resetPrinterControls()
                } else if phase == .connected, let endpoint = connection.endpoint {
                    if savedConnectionSerial != endpoint.serial {
                        rememberPrinter(host: endpoint.host, serial: endpoint.serial)
                        credentialWarning = !PrinterCodeStore.save(endpoint.code, serial: endpoint.serial)
                        if !credentialWarning { savedConnectionSerial = endpoint.serial }
                    }
                    restorePanelIfReady()
                }
            }
            .alert(L("LAN-code kon niet worden bewaard"), isPresented: $credentialWarning) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(L("Je kunt de printer nu gebruiken. Na een herstart moet je de code mogelijk opnieuw invoeren."))
            }
            .confirmationDialog(L("Lopende print stoppen?"), isPresented: Binding(
                get: { stopJobID != nil },
                set: { if !$0 { stopJobID = nil } }
            ), titleVisibility: .visible, presenting: stopJobID) { jobID in
                Button(L("Stop print"), role: .destructive) { connection.stop(jobID: jobID) }
            } message: { _ in
                Text(L("Een gestopte print kan niet worden hervat."))
            }
        }
    }

    private func skipPartChoices(_ parts: [PrinterJob.Part]) -> some View {
        ForEach(parts) { part in
            Toggle(isOn: Binding(
                get: { skippedParts.contains(part.id) },
                set: { enabled in
                    if enabled { skippedParts.insert(part.id) }
                    else { skippedParts.remove(part.id) }
                }
            )) {
                Text(part.displayName)
            }
        }
    }

    private func skipSelectionFooter(total: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(format: L("%@ van %@ geselecteerd"), String(skippedParts.count), String(total)))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Button(L("Selectie overslaan"), systemImage: "forward", role: .destructive) {
                skipJobID = connection.status?.controlJobID
            }
            .buttonStyle(PrintLANPrimaryButton())
            .disabled(skippedParts.isEmpty || skippedParts.count >= total)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
    }

    private var visiblePanel: String {
        if showSettings { return "options" }
        if showSkipParts { return "parts" }
        if let dryer = selectedDryer { return "dryer:\(dryer.id)" }
        if let slot = selectedSlot { return "slot:\(slot.id)" }
        if let selection = selectedHeater {
            switch selection.heater {
            case .nozzle(let tool): return "heater:" + (tool.map(String.init) ?? "nozzle")
            case .bed: return "heater:bed"
            case .chamber: return "heater:chamber"
            }
        }
        if showCamera { return "camera" }
        return ""
    }

    private func restorePanelIfReady(_ newStatus: PrinterStatus? = nil) {
        guard !restoredPanel else { return }
        if lastPanel.isEmpty || lastPanel == "options" {
            restoredPanel = true
            showSettings = lastPanel == "options"
            return
        }
        guard let status = newStatus ?? connection.status, connection.phase == .connected else { return }
        let route = lastPanel.split(separator: ":", maxSplits: 1).map(String.init)
        let parameter = route.count == 2 ? route[1] : ""
        switch route.first {
        case "parts":
            showSkipParts = status.isPrinting || status.isPaused
        case "camera":
            showCamera = externalCamera != nil || usesJPEGCamera || !status.rtspDisabled
        case "slot":
            selectedSlot = (status.amsSlots + status.externalSpools).first { $0.id == Int(parameter) }
        case "dryer":
            if let unit = Int(parameter), status.amsUnits.contains(where: { $0.unitID == unit && $0.canDry }) {
                selectedDryer = DryerSelection(id: unit)
            }
        case "heater":
            let heater: PrinterHeater?
            switch parameter {
            case "bed": heater = status.bed == nil ? nil : .bed
            case "chamber":
                heater = status.chamber != nil && status.temperatureLimit(.chamber, model: displayModel) != nil ?
                    .chamber : nil
            case "nozzle": heater = status.nozzle == nil ? nil : .nozzle(nil)
            default:
                if let tool = Int(parameter), let reading = status.toolTemperatures[tool] {
                    selectedHeater = HeaterSelection(heater: .nozzle(tool), target: reading.target)
                }
                heater = nil
            }
            if let heater { selectedHeater = HeaterSelection(heater: heater, target: status.targets[heater]) }
        default:
            restoredPanel = true
            lastPanel = ""
            return
        }
        if !visiblePanel.isEmpty {
            restoredPanel = true
            lastPanel = visiblePanel
        }
    }

    private func printerSettingsSection(_ status: PrinterStatus) -> some View {
        let options = PrinterSetting.allCases.filter { $0 != .tangleDetection && (!$0.needsAMS || !status.amsUnits.isEmpty) }
        return Section {
            VStack(spacing: 0) {
                ForEach(options, id: \.rawValue) { option in
                    if option != options.first { Divider() }
                    printerSettingRow(option, status: status)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        } header: {
            Text(L("Printer"))
        } footer: {
            Text(L("Beschikbaarheid hangt af van de firmware. Wijzigen kan als de printer gereed is."))
        }
        .disabled(connection.phase == .reconnecting)
    }

    @ViewBuilder
    private func printerSettingRow(_ option: PrinterSetting, status: PrinterStatus) -> some View {
        if let enabled = status.settingValue(option, model: displayModel) {
            Button {
                connection.setPrinterSetting(option, enabled: !enabled, model: displayModel)
            } label: {
                HStack(spacing: 12) {
                    Text(option.title)
                    Spacer(minLength: 0)
                    Image(systemName: enabled ? "checkmark.square.fill" : "square")
                        .font(.title3)
                        .foregroundStyle(enabled ? accent.tint : Color.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: settingRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(L(enabled ? "Aan" : "Uit"))
            .disabled(!status.isReadyForNewJob)
        } else {
            unknownSettingRow(option.title)
        }
    }

    private func unknownSettingRow(_ title: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 0)
            Text(L("Onbekend"))
                .font(.subheadline)
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(height: settingRowHeight)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var connectionMessage: some View {
        if let message = connection.message {
            HStack(spacing: 4) {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                dismissMessageButton(action: connection.dismissConnectionMessage)
            }
        }
    }

    private var connectionForm: some View {
        Section {
            Picker(L("Printermodel"), selection: $model) {
                Text(L("Kies model")).tag("")
                ForEach(Self.printerModels, id: \.self) { Text($0).tag($0) }
            }
            TextField(L("IP-adres of hostnaam"), text: $host)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField(L("Serienummer"), text: $serial)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            TextField(L("LAN-toegangscode"), text: $accessCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(L("Verbind"), systemImage: "wifi") {
                autoConnect = true
                connect()
            }
            .buttonStyle(PrintLANPrimaryButton())
            .disabled(host.isEmpty || serial.isEmpty || accessCode.isEmpty)
            PrinterLANHelpLink(model: displayModel)
        } header: {
            Text(L("Verbind via LAN"))
        } footer: {
            Text(L("Je iPhone moet de printer via het netwerk kunnen bereiken. De toegangscode staat in het LAN-only-menu op de printer."))
        }
    }

    private func loadCode() {
        accessCode = PrinterCodeStore.read(serial: serial)
    }

    private func legalURL(_ key: String) -> URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    private var licenseList: some View {
        List {
            NavigationLink(L("Licentievermeldingen")) {
                MadakeLegalText(title: L("Licentievermeldingen"), filename: "Notices.txt")
            }
            NavigationLink("GNU AGPL v3") {
                MadakeLegalText(title: "GNU AGPL v3", filename: "AGPL-3.0.txt")
            }
            let notices = Bundle.main.urls(forResourcesWithExtension: "txt", subdirectory: "Legal/Notices") ?? []
            ForEach(notices.sorted { $0.lastPathComponent < $1.lastPathComponent }, id: \.self) { url in
                let name = url.deletingPathExtension().lastPathComponent
                NavigationLink(name) {
                    MadakeLegalText(title: name, filename: url.lastPathComponent, folder: "Legal/Notices")
                }
            }
        }
        .navigationTitle(L("Opensourcelicenties"))
    }

    private func reconnectIfEnabled() {
        guard autoConnect, connection.phase == .disconnected,
              !host.isEmpty, !serial.isEmpty, !accessCode.isEmpty else { return }
        connect()
    }

    private func connect() {
        savedConnectionSerial = nil
        connection.connect(host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                           serial: serial.trimmingCharacters(in: .whitespacesAndNewlines),
                           accessCode: accessCode.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func disconnect() {
        autoConnect = false
        connection.disconnect()
    }

    private func rememberPrinter(host: String, serial: String) {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let serial = serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !host.isEmpty, !serial.isEmpty else { return }
        let printer = SavedPrinter(host: host, serial: serial, model: model)
        var printers = savedPrinters
        if let index = printers.firstIndex(where: { $0.id == printer.id }) {
            printers[index] = printer
        } else {
            printers.append(printer)
        }
        if let data = try? JSONEncoder().encode(printers) { savedPrintersData = data }
    }

    private func selectPrinter(_ printer: SavedPrinter?) {
        guard connection.uploadingJobID == nil else { return }
        if let printer, connection.endpoint?.serial.uppercased() == printer.id { return }
        connection.disconnect()
        resetPrinterControls()
        lastPanel = ""
        restoredPanel = true
        host = printer?.host ?? ""
        model = printer?.model ?? ""
        serial = printer?.serial ?? ""
        loadCode()
        autoConnect = printer != nil
        reconnectIfEnabled()
    }

    private func printerSwitcher<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Menu {
            if connection.phase == .connected {
                Button(L("Vernieuw status"), systemImage: "arrow.clockwise", action: connection.refresh)
            }
            ForEach(savedPrinters) { printer in
                Button {
                    selectPrinter(printer)
                } label: {
                    Text(printer.name)
                    if !printer.model.isEmpty {
                        Text(printer.host + " · " + printer.serial.suffix(4))
                    }
                    if printer.id == serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
                        Image(systemName: "checkmark")
                    }
                }
            }
            Button(L("Printer toevoegen"), systemImage: "plus") { selectPrinter(nil) }
        } label: {
            label()
        }
        .disabled(connection.uploadingJobID != nil)
    }

    private static let printerModels: [String] = {
        struct Catalog: Decodable {
            struct Model: Decodable { let name: String }
            let machine_model_list: [Model]
        }
        guard let url = Bundle.main.url(forResource: "BBL", withExtension: "json",
                                        subdirectory: "OrcaProfiles/profiles"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { return [] }
        return Array(Set(catalog.machine_model_list.map(\.name))).sorted()
    }()

    @ViewBuilder
    private func preparedPrintDetails(_ job: PrinterJob) -> some View {
        LabeledContent(L("Bouwplaat"), value: job.name)
        LabeledContent(L("Doelprinter"), value: job.model)
        if let profile = job.nozzleProfile {
            LabeledContent(L("Nozzleprofiel"), value: profile)
        }
        DisclosureGroup(L("Printopties")) {
            PrintStartOptionsFields(options: Binding(
                get: { printOptions ?? printDefaults },
                set: { printOptions = $0 == printDefaults ? nil : $0 }
            ))
            if printOptions != nil {
                Button(L("Gebruik standaardinstellingen")) { printOptions = nil }
            }
        }
        if connection.startingJobID == job.id {
            ProgressView(L("Wachten tot de printer reageert…"))
        } else if connection.uploadingJobID == job.id {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                if let progress = connection.uploadProgress, progress.totalUnitCount > 0 {
                    ProgressView(value: progress.fractionCompleted) {
                        Text(progress.isFinished ? L("Upload controleren…") : L("Pakket uploaden…"))
                    }
                } else {
                    ProgressView(L("Pakket uploaden…"))
                }
            }
            Button(L("Annuleer upload"), role: .cancel, action: connection.cancelUpload)
        } else if connection.uploadedJobID == job.id {
            if connection.usesPrinterCopy(job) {
                HStack {
                    Label(L("Opgeslagen op deze printer"), systemImage: "checkmark.circle")
                    Spacer()
                    Menu {
                        Button(L("Upload een nieuwe kopie"), systemImage: "square.and.arrow.up") {
                            connection.upload(job, configuredModel: model, reusePrinterCopy: false)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel(L("Bestandsopties"))
                    }
                    .disabled(connection.phase != .connected || connection.uploadingJobID != nil)
                }
            } else {
                Label(L("Upload gecontroleerd"), systemImage: "checkmark.circle")
            }
            filamentControls(job)
        } else if !FTPSBridge.isAvailable {
            Text(L("De FTPS-bibliotheek ontbreekt in deze build.")).foregroundStyle(.secondary)
        } else if model != job.model {
            Text(String(format: L("Kies %@ bij het koppelen van de printer."), job.model)).foregroundStyle(.secondary)
        } else if waitingToUpload {
            ProgressView(L("Wachten op de printerverbinding…"))
        } else if connection.phase == .connected {
            let storedHere = job.printerCopy?.serial == connection.selectedPrinterSerial && job.printerCopy != nil
            let uploadTitle = connection.uploadAttemptJobID == job.id ? "Upload opnieuw" : "Upload naar printer"
            Button(L(storedHere ? "Gebruik opgeslagen print" : uploadTitle),
                   systemImage: storedHere ? "shippingbox" : "square.and.arrow.up") {
                connection.upload(job, configuredModel: model)
            }
            .buttonStyle(PrintLANPrimaryButton())
            .disabled(connection.uploadingJobID != nil || connection.startingJobID != nil)
        }
    }

    private var cameraAccount: String {
        connection.endpoint?.serial ?? serial.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var notificationSettings: some View {
        Section {
            if PrintUpdates.supportsLiveActivities {
                Toggle("Live Activities", isOn: $liveActivity)
            } else {
                LabeledContent("Live Activities", value: L("Niet beschikbaar in deze versie"))
            }
            Toggle(L("Printmeldingen"), isOn: Binding(get: { printAlerts }, set: { enabled in
                if enabled {
                    Task {
                        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
                        printAlerts = granted
                        alertsDenied = !granted
                    }
                } else {
                    printAlerts = false
                    alertsDenied = false
                }
            }))
            if alertsDenied, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                Link(L("Open iOS-instellingen voor meldingen"), destination: settingsURL)
            }
        } header: {
            Text(L("Meldingen"))
        } footer: {
            Text(L("Updates zijn beschikbaar zolang Madake status van de printer ontvangt."))
        }
    }

    private var cameraSettings: some View {
        Section(L("Camera")) {
            Toggle(isOn: $autoPlayCamera) {
                Label(L("Speel livebeeld automatisch af"), systemImage: "play.rectangle")
            }
            if !cameraAccount.isEmpty {
                TextField(L("URL van camerastream"), text: $cameraAddress)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()
                TextField(L("Gebruikersnaam camera (optioneel)"), text: $cameraUsername)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()
                SecureField(L("Camerawachtwoord (optioneel)"), text: $cameraPassword)
                    .textContentType(.password)
                    .privacySensitive()
                Button(L("Bewaar camerastream"), systemImage: "video") {
                    saveCameraStream()
                }
                .disabled(cameraAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if externalCamera != nil {
                    Button(L("Gebruik printercamera"), systemImage: "arrow.uturn.backward") {
                        saveCameraStream(usePrinterCamera: true)
                    }
                }
                Text(L("Gebruik een RTSP(H.264)- of HTTP(S)-HLS-stream.")).font(.footnote)
                    .foregroundStyle(.secondary)
                if let cameraSettingsError {
                    Text(cameraSettingsError).font(.footnote).foregroundStyle(.red)
                }
            }
        }
    }

    private func saveCameraStream(usePrinterCamera: Bool = false) {
        guard !cameraAccount.isEmpty else { return }
        let stream: ExternalCameraStream?
        let storedValue: String
        if usePrinterCamera {
            stream = nil
            storedValue = ""
        } else {
            guard let configured = ExternalCameraStream(cameraAddress, username: cameraUsername, password: cameraPassword)
            else {
                cameraSettingsError = L("Voer een geldige URL voor de camerastream in.")
                return
            }
            guard !configured.username.isEmpty || configured.password.isEmpty else {
                cameraSettingsError = L("Vul ook de gebruikersnaam van de camera in.")
                return
            }
            guard let encoded = try? JSONEncoder().encode(configured) else {
                cameraSettingsError = L("De camerastream kon niet worden bewaard.")
                return
            }
            stream = configured
            storedValue = String(decoding: encoded, as: UTF8.self)
        }

        guard PrinterCodeStore.save(storedValue, serial: cameraAccount, service: .camera) else {
            cameraSettingsError = L("De camerastream kon niet worden bewaard.")
            return
        }
        cameraSettingsError = nil
        applyCameraStream(stream)
    }

    private func applyCameraStream(_ stream: ExternalCameraStream?) {
        externalCamera = stream
        cameraAddress = stream?.url.absoluteString ?? ""
        cameraUsername = stream?.username ?? ""
        cameraPassword = stream?.password ?? ""
        cameraSourceRevision = UUID()
    }

    private func resetPrinterControls() {
        assignments = [:]
        useAMS = false
        stopJobID = nil
        nozzleConfirmed = false
        showCamera = false
        autoPlayDismissed = false
        snapshot = nil
        snapshotTime = nil
        selectedHeater = nil
        selectedSlot = nil
        selectedDryer = nil
        skippedParts.removeAll()
        showSkipParts = false
    }

    private func camera(_ status: PrinterStatus) -> some View {
        let canPlay = externalCamera != nil || usesJPEGCamera || !status.rtspDisabled
        let live = isActiveTab && scenePhase == .active && canPlay &&
            (showCamera || (autoPlayCamera && !autoPlayDismissed))
        let canSnapshot = isActiveTab && scenePhase == .active && !live && canPlay && externalCamera == nil
        return VStack(spacing: 0) {
            if connection.isDemo {
                Label(L("Cameravoorbeeld"), systemImage: "video")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PrintLANTheme.surface)
            } else if live, let endpoint = connection.endpoint {
                PrinterCameraView(endpoint: endpoint, useJPEG: usesJPEGCamera, stream: externalCamera)
                    .id(CameraSource(serial: endpoint.serial, revision: cameraSourceRevision))
            } else if let snapshot, externalCamera == nil {
                ZStack(alignment: .bottomLeading) {
                    Color.black
                    Image(uiImage: snapshot)
                        .resizable()
                        .scaledToFit()
                        .accessibilityLabel(L("Stilstaand camerabeeld"))
                    VStack(alignment: .leading, spacing: 5) {
                        if let snapshotTime {
                            Text("Snapshot · \(snapshotTime.formatted(date: .omitted, time: .shortened))")
                                .font(.caption.weight(.medium))
                        }
                        if canPlay {
                            HStack {
                                Button(L("Livebeeld"), systemImage: "play.fill") { showCamera = true }
                                Button(L("Vernieuw snapshot"), systemImage: "arrow.clockwise") { snapshotAttempt += 1 }
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(9)
                    .printLANGlassSurface(in: RoundedRectangle(cornerRadius: 12),
                                          tint: .black.opacity(0.28), fallback: .black.opacity(0.75))
                    .padding(8)
                    .environment(\.colorScheme, .dark)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "video")
                        .font(.system(size: 28, weight: .light))
                        .accessibilityHidden(true)
                    if canPlay {
                        Button(L("Bekijk livebeeld"), systemImage: "play.fill") { showCamera = true }
                            .buttonStyle(.bordered)
                    } else {
                        Text(L("LAN-livebeeld staat uit"))
                            .font(.headline)
                        Text(displayModel == "Bambu Lab X2D"
                             ? L("Zet LAN Only Liveview aan via Instellingen → LAN Only op de X2D.")
                             : L("Zet LAN Only Liveview aan via Instellingen → Algemeen op de printer."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(L("Vernieuw status"), systemImage: "arrow.clockwise", action: connection.refresh)
                            .buttonStyle(.borderless)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(.white)
                .background {
                    LinearGradient(colors: [Color(white: 0.17), .black],
                                   startPoint: .topTrailing, endPoint: .bottomLeading)
                }
                .environment(\.colorScheme, .dark)
            }
        }
        .task(id: SnapshotRequest(serial: connection.endpoint?.serial,
                                  enabled: canSnapshot,
                                  attempt: snapshotAttempt)) {
            guard canSnapshot, let endpoint = connection.endpoint else { return }
            await loadSnapshot(endpoint)
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(alignment: .topTrailing) {
            if live {
                Button(L("Sluit livebeeld"), systemImage: "xmark.circle.fill") {
                    autoPlayDismissed = true
                    showCamera = false
                }
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .foregroundStyle(.white)
                    .buttonStyle(.plain)
                    .frame(width: 44, height: 44)
                    .printLANGlassSurface(in: Circle(), interactive: true,
                                          tint: .black.opacity(0.28), fallback: .black.opacity(0.65))
                    .padding(8)
                    .environment(\.colorScheme, .dark)
            }
        }
    }

    private struct CameraSource: Hashable {
        let serial: String
        let revision: UUID
    }

    private struct SnapshotRequest: Equatable {
        let serial: String?
        let enabled: Bool
        let attempt: Int
    }

    private func loadSnapshot(_ endpoint: PrinterLANEndpoint) async {
        do {
            if usesJPEGCamera {
                for try await data in try BambuJPEGCamera.frames(from: endpoint, snapshotOnly: true) {
                    guard !Task.isCancelled else { return }
                    if let image = UIImage(data: data) {
                        snapshot = image
                        snapshotTime = .now
                        return
                    }
                }
            } else {
                for try await picture in try BambuRTSPCamera.pictures(from: endpoint, snapshotOnly: true) {
                    guard !Task.isCancelled else { return }
                    let image = await Task.detached(priority: .utility) {
                        H264CameraDisplay.stillImage(picture)
                    }.value
                    guard !Task.isCancelled else { return }
                    if let image {
                        snapshot = image
                        snapshotTime = .now
                        return
                    }
                }
            }
        } catch {
            // Live view can show the detailed error when opened explicitly.
        }
    }

    @ViewBuilder
    private func filamentControls(_ job: PrinterJob) -> some View {
        if connection.nozzleCheck(for: job) == .unknown {
            Toggle(L("De gemonteerde nozzlemaat komt overeen met dit printpakket"), isOn: $nozzleConfirmed)
        }
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let restriction = connection.startRestriction(for: job, configuredModel: model,
                                                          nozzleConfirmed: nozzleConfirmed, now: context.date)
            VStack(alignment: .leading, spacing: 8) {
                startControls(job, restriction: restriction)
                if let restriction {
                    Text(restriction).font(.footnote).foregroundStyle(.secondary)
                    if connection.phase == .connected,
                       let status = connection.status, context.date.timeIntervalSince(status.updatedAt) >= 30 {
                        Button(L("Vernieuw status"), systemImage: "arrow.clockwise", action: connection.refresh)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func startControls(_ job: PrinterJob, restriction: String?) -> some View {
        let hasAMS = connection.status?.hasAMS == true
        if hasAMS && job.canStartWithoutAMS {
            Toggle(L("Gebruik AMS"), isOn: Binding(
                get: { useAMS },
                set: { enabled in
                    useAMS = enabled
                    if enabled {
                        assignments = assignments.filter { $0.value >= 0 && !PrinterAMSSlot.isExternalID($0.value) }
                        AMSAssignmentPicker.suggest(types: job.filamentTypes, colors: job.filamentColors,
                                                    indices: job.usedFilaments, slots: [],
                                                    sourcesByFilament: connection.amsPrintSources(for: job),
                                                    assignments: &assignments)
                    }
                }
            ))
        }

        if job.canStartWithoutAMS && (!useAMS || !hasAMS) {
            let externalRestriction = connection.externalPrintRestriction(for: job)
            if let target = connection.externalPrintTarget(for: job) {
                let dualHead = PrinterConnection.supportsTwoTools(job.model)
                let location = dualHead ? PrinterAMSSlot.externalLocation(target.id, for: job.model) : L("Externe spoel")
                let nozzle = PrinterHeater.nozzle(target.id == PrinterAMSSlot.externalLeft ? 1 : 0)
                LabeledContent(location) {
                    if dualHead {
                        Text("\(nozzle.title) · \(target.material)")
                    } else {
                        Text(target.material)
                    }
                }
            }
            if let externalRestriction {
                Text(externalRestriction).font(.footnote).foregroundStyle(.secondary)
                if job.model == "Bambu Lab X2D" {
                    Text(L("Kies bij het slicen een andere nozzle om de andere externe spoel te gebruiken."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Button(L("Start vanaf externe spoel"), systemImage: "play") {
                connection.start(job, configuredModel: model, assignments: [:],
                                 options: printOptions ?? printDefaults, nozzleConfirmed: nozzleConfirmed)
            }
            .buttonStyle(PrintLANPrimaryButton())
            .disabled(restriction != nil || externalRestriction != nil)
        } else if job.usedFilaments.isEmpty {
            Text(L("Het filamentverbruik van dit pakket kon niet worden vastgesteld.")).foregroundStyle(.secondary)
        } else {
            let sources = Dictionary(uniqueKeysWithValues: job.usedFilaments.map { index in
                (index, connection.printSources(for: job, filament: index))
            })
            if !job.canStartWithoutAMS, connection.status?.externalSpools.isEmpty == false,
               !sources.values.contains(where: { $0.contains(where: \.isExternal) }) {
                Text(L("Een externe spoel is beschikbaar als het pakket één filament aan die nozzle toewijst."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(job.usedFilaments, id: \.self) { index in
                let material = job.filamentTypes.indices.contains(index) ? job.filamentTypes[index] : ""
                AMSAssignmentPicker(index: index, material: material, model: displayModel,
                                    slots: sources[index] ?? [], assignments: $assignments,
                                    filamentColor: job.filamentColors.indices.contains(index) ? job.filamentColors[index] : nil,
                                    nozzle: job.nozzleTitle(for: index),
                                    amount: job.filamentAmounts[index]?.label,
                                    allowsExternal: job.canStartWithoutAMS,
                                    onExternal: {
                                        assignments = [index: AMSAssignmentPicker.externalSpool]
                                        useAMS = false
                                    })
            }
            Button(L("Start print"), systemImage: "play") {
                connection.start(job, configuredModel: model, assignments: assignments,
                                 options: printOptions ?? printDefaults, nozzleConfirmed: nozzleConfirmed)
            }
            .buttonStyle(PrintLANPrimaryButton())
            .disabled(restriction != nil || !connection.canStartWithAssignments(job, assignments: assignments))
        }
    }

    private func accentSwatch(_ choice: PrintLANAccent) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(choice.fill)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            Text(choice.name)
        }
    }

    private var accentChoices: some View {
        List(PrintLANAccent.allCases) { choice in
            Button { selectedAccent = choice } label: {
                HStack {
                    accentSwatch(choice)
                    Spacer()
                    if selectedAccent == choice {
                        Image(systemName: "checkmark").foregroundStyle(choice.fill)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedAccent == choice ? .isSelected : [])
        }
        .navigationTitle(L("Accentkleur"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var optionsButton: some View {
        Button {
            if connection.phase == .connected { connection.refresh() }
            showSettings = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .printLANGlassSurface(in: RoundedRectangle(cornerRadius: 13), interactive: true,
                                      fallback: PrintLANTheme.surface)
        }
        .buttonStyle(.plain)
        .foregroundStyle(accent.tint)
        .accessibilityLabel(L("Opties"))
    }

    private func dashboard(_ status: PrinterStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if connection.isDemo {
                            deviceName
                        } else {
                            printerSwitcher {
                                HStack(spacing: 4) {
                                    deviceName
                                    Image(systemName: "chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .accessibilityHidden(true)
                                }
                            }
                            .accessibilityHint(L("Wissel van printer of voeg er een toe"))
                        }
                        statusLabel(status)
                    }
                    if let file = status.file, !file.isEmpty {
                        Text(file)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityLabel(Text(file))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                optionsButton
            }
            if let feedback = connection.stopFeedback {
                Label(feedback.message, systemImage: feedback == .waiting ? "clock" :
                    feedback == .ended ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(feedback == .ended ? PrintLANTheme.status :
                        feedback == .waiting ? Color.secondary : Color.red)
                if feedback == .rejected { PrinterLANHelpLink(model: displayModel).font(.footnote) }
            }
            if connection.phase == .reconnecting {
                Label(L("Opnieuw verbinden · laatst bekende status"), systemImage: "arrow.clockwise")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            latestFailureSummary
            printerDiagnostics(status)
            if status.isPrinting || status.isPaused { printProgress(status) }
            let layout = wideDashboard
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            layout {
                VStack(alignment: .leading, spacing: 10) {
                    camera(status).disabled(connection.phase == .reconnecting)
                    if status.isPrintInProgress {
                        printActions(status).disabled(connection.phase == .reconnecting)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 10) {
                    filamentAndTemperatures(status)
                        .disabled(connection.phase == .reconnecting)
                    if let message = connection.bedTemperatureMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                        if let rejection = connection.bedTemperatureRejection {
                            PrinterReplyDetails(rejection: rejection)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            TimelineView(.periodic(from: .now, by: 5)) { context in
                if !connection.isDemo, connection.phase == .connected,
                   context.date.timeIntervalSince(status.updatedAt) >= 30 {
                    Text(L("Status ouder dan 30 seconden. Vernieuw voor bediening."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var diagnosticsLogLink: some View {
        NavigationLink {
            let entries = connection.diagnosticLog(for: diagnosticSerial)
            let failures = connection.failureLog(for: diagnosticSerial)
            List {
                if entries.isEmpty && failures.isEmpty {
                    ContentUnavailableView(L("Geen printermeldingen"), systemImage: "list.bullet.clipboard")
                } else {
                    if !failures.isEmpty {
                        Section(L("Mislukte prints")) {
                            ForEach(failures) { failure in
                                VStack(alignment: .leading, spacing: 5) {
                                    failureDetails(failure)
                                    if let fault = failure.fault {
                                        Text(fault.displayCode).font(.footnote.monospaced())
                                            .textSelection(.enabled)
                                    }
                                    if !failure.relatedErrors.isEmpty {
                                        DisclosureGroup(L("Meldingen rond de mislukte print")) {
                                            ForEach(failure.relatedErrors) { issue in
                                                VStack(alignment: .leading, spacing: 3) {
                                                    if let message = diagnosticMessage(issue, deviceType: diagnosticDeviceType) {
                                                        Text(message).font(.footnote)
                                                    }
                                                    Text(issue.displayCode).font(.footnote.monospaced())
                                                        .textSelection(.enabled)
                                                }
                                            }
                                        }
                                        .font(.footnote)
                                    }
                                }
                            }
                        }
                    }
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(diagnosticTitle(entry.diagnostic.severity))
                                .font(.subheadline.weight(.semibold))
                            if let text = diagnosticMessage(entry.diagnostic, deviceType: diagnosticDeviceType) {
                                Text(text).font(.footnote)
                            }
                            Text(entry.diagnostic.displayCode)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                            Text(entry.firstSeen, format: .dateTime.day().month().hour().minute())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(L("Diagnoselogboek"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(L("Wis logboek"), systemImage: "trash") { diagnosticLogToClear = diagnosticSerial }
                        .disabled(entries.isEmpty && failures.isEmpty)
                }
            }
            .confirmationDialog(L("Diagnoselogboek wissen?"), isPresented: Binding(
                get: { diagnosticLogToClear != nil },
                set: { if !$0 { diagnosticLogToClear = nil } }
            ), titleVisibility: .visible, presenting: diagnosticLogToClear) { printer in
                Button(L("Wis logboek"), role: .destructive) { connection.clearDiagnosticLog(for: printer) }
                Button(L("Annuleer"), role: .cancel) {}
            } message: { _ in
                Text(L("Dit wist de opgeslagen meldingen en mislukte prints voor deze printer."))
            }
        } label: {
            Label(L("Diagnoselogboek"), systemImage: "list.bullet.clipboard")
        }
    }

    private var diagnosticSerial: String { connection.endpoint?.serial ?? serial }

    @ViewBuilder
    private var latestFailureSummary: some View {
        if let latest = connection.failureLog(for: diagnosticSerial).first, !latest.dismissed {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("Laatste mislukte print")).font(.subheadline.weight(.semibold))
                    failureDetails(latest)
                    diagnosticsLogLink.font(.footnote)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                dismissMessageButton { connection.dismissFailure(latest.id, for: diagnosticSerial) }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PrintLANTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func failureDetails(_ failure: PrinterFailureLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let filename = failure.filename {
                Text(filename).font(.footnote.weight(.medium)).lineLimit(2)
            }
            if let activity = PrinterStatus.activity(forStage: failure.stage) {
                Text(String(format: L("Laatste activiteit: %@"), activity)).font(.footnote)
            }
            if let description = failure.relatedErrors.sorted(by: {
                $0.isInvalidSliceAlert && !$1.isInvalidSliceAlert
            }).lazy.compactMap({ diagnosticMessage($0, deviceType: diagnosticDeviceType) }).first {
                Text(description).font(.footnote)
            } else if let fault = failure.fault {
                Text(diagnosticMessage(fault, deviceType: diagnosticDeviceType) ??
                     L("De printer gaf een foutcode zonder beschrijving."))
                    .font(.footnote)
            } else {
                Text(L("De printer gaf geen reden. Dit kan ook een gestopte print zijn."))
                    .font(.footnote)
            }
            Text(failure.firstSeen, format: .dateTime.day().month().hour().minute())
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var diagnosticDeviceType: String {
        connection.isDemo ? "20P" : String(diagnosticSerial.prefix(3))
    }

    private func filamentPromptCard(_ prompt: PrinterFilamentPrompt) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(prompt.title, systemImage: "info.circle")
                .font(.headline)
            Text(prompt.message)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("Open printermelding"), systemImage: "arrow.up.right.square", action: connection.showCurrentFilamentNotice)
                .disabled(connection.isDemo)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PrintLANTheme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func printerDiagnostics(_ status: PrinterStatus) -> some View {
        let deviceType = diagnosticDeviceType
        let unconfirmed = status.unconfirmedDiagnostics(deviceType: deviceType)
        let detailIDs = Set(unconfirmed.map(\.id))
        let current = status.diagnostics.filter { !detailIDs.contains($0.id) && $0.filamentPrompt == nil }
        let diagnostics = current.compactMap { issue -> (issue: PrinterDiagnostic, message: String)? in
            let description = diagnosticMessage(issue, deviceType: deviceType)
            let screenNotice = !issue.isHMS && status.isPrintInProgress
                ? L("De printer vraagt om aandacht. Bekijk de aanwijzingen op het printerscherm.") : nil
            guard status.showsDiagnostic(issue), let message = description ?? screenNotice
            else { return nil }
            return (issue, message)
        }
        let details = unconfirmed.compactMap { issue -> (issue: PrinterDiagnostic, message: String)? in
            guard status.showsDiagnostic(issue), let message = diagnosticMessage(issue, deviceType: deviceType)
            else { return nil }
            return (issue, message)
        }
        let lastCleared = status.lastClearedDiagnostic.flatMap { issue -> (issue: PrinterDiagnostic, message: String)? in
            guard status.showsDiagnostic(issue, historical: true),
                  let message = diagnosticMessage(issue, deviceType: deviceType) else { return nil }
            return (issue, message)
        }
        if !diagnostics.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(diagnostics, id: \.issue.id) { row in
                    let issue = row.issue
                    let title = issue.isHMS ? diagnosticTitle(issue.severity) : L("Actieve printfout")
                    let tint: Color = issue.severity == .error ? .red : issue.severity == .warning ? .orange : accent.tint
                    diagnosticCodeDisclosure(issue) {
                        HStack(alignment: .top, spacing: 9) {
                            Image(systemName: issue.severity == .information ? "info.circle" : "exclamationmark.triangle")
                                .foregroundStyle(tint)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.message)
                                    .font(.subheadline.weight(.semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(title).font(.caption.weight(.medium)).foregroundStyle(tint)
                            }
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PrintLANTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        } else if status.isPaused, status.filamentPrompt == nil {
            if current.isEmpty {
                Text(L("De printer meldt geen reden voor deze pauze."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if current.contains(where: {
                status.showsDiagnostic($0) && diagnosticMessage($0, deviceType: deviceType) == nil
            }) {
                diagnosticsLogLink.font(.footnote)
            }
        }
        if !details.isEmpty || lastCleared != nil {
            DisclosureGroup(L("Overige printermeldingen")) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(details, id: \.issue.id) { row in
                        let issue = row.issue
                        let label = issue.isCommandVerificationFailure ? L("Laatste verificatiefout") :
                            status.resumedAfter(issue) ? L("Print hervat") : L("Nog gemeld, activiteit onbekend")
                        diagnosticDetail(issue, message: row.message, label: label)
                    }
                    if let lastCleared {
                        diagnosticDetail(lastCleared.issue, message: lastCleared.message, label: L("Niet meer gemeld"))
                    }
                }
                .padding(.top, 6)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private func diagnosticDetail(_ issue: PrinterDiagnostic, message: String, label: String) -> some View {
        diagnosticCodeDisclosure(issue) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption.weight(.semibold))
                Text(message).font(.footnote)
            }
        }
    }

    private func diagnosticMessage(_ issue: PrinterDiagnostic, deviceType: String) -> String? {
        issue.message(deviceType: deviceType)
    }

    private func diagnosticCodeDisclosure<Label: View>(
        _ issue: PrinterDiagnostic, @ViewBuilder label: () -> Label
    ) -> some View {
        HStack(alignment: .top, spacing: 4) {
            DisclosureGroup {
                Text(issue.displayCode)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if issue.isCommandVerificationFailure { PrinterLANHelpLink(model: displayModel).font(.footnote) }
            } label: {
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            dismissMessageButton { connection.dismissDiagnostic(issue) }
        }
    }

    private func dismissMessageButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(L("Melding verbergen"))
        .accessibilityHint(L("Verbergt deze melding in Madake."))
    }

    private func diagnosticTitle(_ severity: PrinterDiagnostic.Severity) -> String {
        switch severity {
        case .error: L("Printerfout")
        case .warning: L("Printerwaarschuwing")
        case .information: L("Printermelding")
        }
    }

    private enum FilamentPoint: Hashable {
        case amsOutlet(Int)
        case nozzle(PrinterHeater)
    }

    private struct FilamentAnchors: PreferenceKey {
        static var defaultValue: [FilamentPoint: Anchor<CGPoint>] { [:] }

        static func reduce(value: inout [FilamentPoint: Anchor<CGPoint>], nextValue: () -> [FilamentPoint: Anchor<CGPoint>]) {
            value.merge(nextValue()) { _, new in new }
        }
    }

    private struct FilamentRoute {
        let slot: PrinterAMSSlot
        let nozzle: PrinterHeater
    }

    private func filamentAndTemperatures(_ status: PrinterStatus) -> some View {
        let routes = routesToNozzles(status)
        let amsRoutes = routes.filter { !$0.slot.isExternal }
        let externalByNozzle = Dictionary(routes.filter { $0.slot.isExternal }.map { ($0.nozzle, $0.slot) },
                                          uniquingKeysWith: { first, _ in first })
        let mainExternalID = PrinterAMSSlot.mainExternalID(for: displayModel)
        let unattachedSpools = status.externalSpools.filter { spool in
            !externalByNozzle.values.contains { $0.id == spool.id }
        }.sorted { first, second in
            first.id == mainExternalID && second.id != mainExternalID
        }
        let destinations = Dictionary(grouping: amsRoutes, by: { $0.slot.id })
            .mapValues { $0.map(\.nozzle) }
        let lastAMS = status.amsUnits.compactMap(\.unitID).max()
        let sideRoutes = amsRoutes.filter { $0.slot.unit != lastAMS }
        let gutter: CGFloat = sideRoutes.isEmpty ? 0 : (amsRoutes.count > 1 ? 12 : 8)

        return VStack(spacing: 10) {
            if !status.amsUnits.isEmpty {
                spoolOverview(status, destinations: destinations)
                    .padding(.trailing, gutter)
            }
            temperatures(status, externalByNozzle: externalByNozzle)
                .padding(.top, amsRoutes.count > 1 ? 6 : 0)
            if !unattachedSpools.isEmpty {
                externalSpoolOverview(unattachedSpools, showLocation: status.externalSpools.count > 1)
            }
        }
        .overlayPreferenceValue(FilamentAnchors.self) { anchors in
            GeometryReader { geometry in
                Canvas { context, size in
                    for (index, route) in amsRoutes.enumerated() {
                        guard let outlet = anchors[.amsOutlet(route.slot.unit)],
                              let nozzle = anchors[.nozzle(route.nozzle)] else { continue }
                        let start = geometry[outlet]
                        let end = geometry[nozzle]
                        let path = Path { path in
                            path.move(to: start)
                            if route.slot.unit == lastAMS {
                                let trackY = (start.y + end.y) / 2 - CGFloat(index) * 3
                                let direction: CGFloat = end.x < start.x ? -1 : 1
                                let radius = max(0, min(4, abs(end.x - start.x) / 2, trackY - start.y, end.y - trackY))
                                path.addLine(to: CGPoint(x: start.x, y: trackY - radius))
                                path.addQuadCurve(to: CGPoint(x: start.x + direction * radius, y: trackY),
                                                  control: CGPoint(x: start.x, y: trackY))
                                path.addLine(to: CGPoint(x: end.x - direction * radius, y: trackY))
                                path.addQuadCurve(to: CGPoint(x: end.x, y: trackY + radius),
                                                  control: CGPoint(x: end.x, y: trackY))
                                path.addLine(to: end)
                            } else {
                                let lane = size.width - 3 - CGFloat(index) * 5
                                let sourceY = start.y + 12
                                let destinationY = end.y - 5 - CGFloat(index) * 4
                                path.addLine(to: CGPoint(x: start.x, y: sourceY))
                                path.addLine(to: CGPoint(x: lane, y: sourceY))
                                path.addLine(to: CGPoint(x: lane, y: destinationY))
                                path.addLine(to: CGPoint(x: end.x, y: destinationY))
                                path.addLine(to: end)
                            }
                        }
                        context.stroke(path, with: .color(accent.tint),
                                       style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func routesToNozzles(_ status: PrinterStatus) -> [FilamentRoute] {
        let slots = status.amsSlots + status.externalSpools
        if status.hasPerToolSlotReport {
            return status.loadedSlotsByTool.keys.sorted(by: >).compactMap { tool in
                guard let slot = slots.first(where: { $0.id == status.loadedSlotsByTool[tool] }) else { return nil }
                if status.toolTemperatures[tool] != nil {
                    return FilamentRoute(slot: slot, nozzle: .nozzle(tool))
                }
                if !PrinterConnection.supportsTwoTools(displayModel), status.toolTemperatures.isEmpty, status.nozzle != nil {
                    return FilamentRoute(slot: slot, nozzle: .nozzle(nil))
                }
                return nil
            }
        }
        guard !PrinterConnection.supportsTwoTools(displayModel),
              let slot = slots.first(where: { $0.id == status.currentLegacySlot })
        else { return [] }
        if status.toolTemperatures.count == 1, let tool = status.toolTemperatures.keys.first {
            return [FilamentRoute(slot: slot, nozzle: .nozzle(tool))]
        }
        return status.toolTemperatures.isEmpty && status.nozzle != nil
            ? [FilamentRoute(slot: slot, nozzle: .nozzle(nil))] : []
    }

    private func printProgress(_ status: PrinterStatus) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { progressLabels(status) }
                VStack(alignment: .leading, spacing: 3) { progressLabels(status) }
            }
            if let progress = status.progress {
                ProgressView(value: Double(progress), total: 100)
                    .accessibilityLabel(L("Printvoortgang"))
                    .accessibilityValue(String(format: L("%@ procent"), String(progress)))
            }
        }
        .font(.caption.monospacedDigit())
    }

    @ViewBuilder
    private func progressLabels(_ status: PrinterStatus) -> some View {
        if let progress = status.progress {
            Text("\(progress)%").font(.subheadline.monospacedDigit().weight(.semibold))
        }
        if let minutes = status.minutesRemaining {
            Text(String(format: L("%@ resterend"), remainingTime(minutes)))
                .foregroundStyle(.secondary)
        }
        if let finish = status.estimatedFinishLabel {
            Text(finish).foregroundStyle(.secondary)
        }
        if let layer = status.layerLabel {
            Text(layer).foregroundStyle(.secondary)
        }
    }

    private func printActions(_ status: PrinterStatus) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let stale = !connection.isDemo && context.date.timeIntervalSince(status.updatedAt) >= 30
            let columns = Array(repeating: GridItem(.flexible(), spacing: 6),
                                count: dynamicTypeSize.isAccessibilitySize ? 2 : 4)
            LazyVGrid(columns: columns, spacing: 6) {
                Button {
                    connection.send(status.isPaused ? .resume : .pause)
                } label: {
                    actionLabel(status.isPaused ? L("Hervat") : L("Pauze"),
                                icon: status.isPaused ? "play.fill" : "pause.fill")
                }
                .disabled(stale || status.isPreparing || status.filamentPrompt != nil)
                Button { showSkipParts = true } label: {
                    actionLabel(L("Onderdelen overslaan"), icon: "forward")
                }
                .disabled(status.isPreparing)
                Button(role: .destructive) { stopJobID = status.controlJobID } label: {
                    actionLabel(L("Stop"), icon: "stop.fill")
                }
                .tint(.red)
                .disabled(stale || status.controlJobID == nil || connection.stopFeedback == .waiting)
                Menu {
                    ForEach(PrinterSpeed.allCases, id: \.rawValue) { option in
                        Button {
                            connection.setSpeed(option)
                        } label: {
                            if status.speed == option {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    actionLabel(status.speed?.label ?? L("Snelheid"), icon: "speedometer")
                }
                .accessibilityLabel(L("Printsnelheid"))
                .accessibilityValue(status.speed?.label ?? L("Onbekend"))
                .disabled(stale || !status.isPrinting || status.speed == nil)
            }
            .printLANGlassControls()
            .buttonBorderShape(.roundedRectangle(radius: 12))
        }
    }

    private func actionLabel(_ title: String, icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.subheadline.weight(.semibold))
            Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private struct DryerSelection: Identifiable {
        let id: Int
    }

    private func externalSpoolOverview(_ spools: [PrinterAMSSlot], showLocation: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Externe spoelen"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(spools) { spool in
                Button {
                    selectedSlot = spool
                } label: {
                    HStack(spacing: 10) {
                        externalSwatch(spool)
                            .frame(width: 23, height: 30)
                        Text(showLocation ? spool.shortLocation(for: displayModel) : L("Externe spoel"))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(spool.material.isEmpty ? L("Stel filament in") : spool.material)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PrintLANTheme.surface, in: RoundedRectangle(cornerRadius: 13))
    }

    private func externalSwatch(_ spool: PrinterAMSSlot) -> some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(spool.color.flatMap(Color.init(filamentHex:)) ?? .secondary.opacity(0.25))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.2)) }
            .accessibilityHidden(true)
    }

    private func attachedExternalSpool(_ spool: PrinterAMSSlot, nozzle: PrinterHeater) -> some View {
        Button {
            selectedSlot = spool
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Externe spoel"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    externalSwatch(spool)
                        .frame(width: 12, height: 16)
                    Text(spool.material.isEmpty ? "—" : spool.material)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 8)
            .background(PrintLANTheme.surface, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spool.label(for: displayModel))
        .accessibilityValue([nozzle.title, spool.material].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private func spoolOverview(_ status: PrinterStatus, destinations: [Int: [PrinterHeater]]) -> some View {
        let units = status.amsUnits.sorted { ($0.unitID ?? 0) < ($1.unitID ?? 0) }
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return VStack(spacing: 8) {
            ForEach(units, id: \.id) { data in
                if let unit = data.unitID {
                    let heading = unit >= 128 ? "AMS HT" : "AMS"
                    let displayNumber = unit >= 128 ? unit - 127 : unit + 1
                    let slots = status.amsSlots.filter { $0.unit == unit }
                    layout {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(units.count > 1 ? "\(heading) \(displayNumber)" : heading)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                            if data.canDry {
                                Button { selectedDryer = DryerSelection(id: unit) } label: {
                                    HStack(spacing: 4) {
                                        AMSClimateReadings(unit: data, stacked: true)
                                        Image(systemName: "chevron.right")
                                            .font(.caption2.weight(.semibold))
                                            .accessibilityHidden(true)
                                    }
                                    .frame(minHeight: 44, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(accent.tint)
                                .accessibilityHint(L("Opent de droogbediening."))
                            } else {
                                AMSClimateReadings(unit: data, stacked: true)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(minWidth: 70, alignment: .leading)
                        .layoutPriority(1)
                        let count = unit >= 128 ? 1 : 4
                        let loaded = status.loadedFilamentSlots
                        VStack(spacing: 2) {
                            HStack(spacing: 4) {
                                ForEach(0..<count, id: \.self) { position in
                                    let slot = slots.first { $0.slot == position }
                                    spoolTile(slot, position: position, loaded: slot.map { loaded.contains($0.id) } == true,
                                              destinations: slot.flatMap { destinations[$0.id] } ?? [])
                                }
                            }
                            let current = slots.filter { loaded.contains($0.id) }
                            let extendsToNozzle = current.contains { destinations[$0.id] != nil }
                            filamentRoutes(count: count, activePositions: Set(current.map(\.slot)),
                                           extendsToNozzle: extendsToNozzle)
                                .anchorPreference(key: FilamentAnchors.self, value: .bottom) { [.amsOutlet(unit): $0] }
                        }
                        .frame(maxWidth: unit >= 128 ? 64 : .infinity)
                        if unit >= 128 { Spacer(minLength: 0) }
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PrintLANTheme.surface, in: RoundedRectangle(cornerRadius: 13))
                }
            }
        }
    }

    private func filamentRoutes(count: Int, activePositions: Set<Int>, extendsToNozzle: Bool) -> some View {
        Canvas { context, size in
            let cell = (size.width - CGFloat(count - 1) * 4) / CGFloat(count)
            guard cell > 0 else { return }
            let outlet = CGPoint(x: size.width / 2, y: size.height - 4)
            let stroke = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            let positions = Array(0..<count)
            for position in positions.filter({ !activePositions.contains($0) }) + positions.filter({ activePositions.contains($0) }) {
                let x = cell / 2 + CGFloat(position) * (cell + 4)
                let line = Path { path in
                    path.move(to: CGPoint(x: x, y: 1))
                    path.addQuadCurve(to: CGPoint(x: x + (outlet.x - x) * 0.1, y: outlet.y),
                                      control: CGPoint(x: x, y: outlet.y))
                    path.addLine(to: outlet)
                }
                let active = activePositions.contains(position)
                context.stroke(line, with: .color(active ? accent.tint : .secondary.opacity(0.35)),
                               style: active ? StrokeStyle(lineWidth: 1.9, lineCap: .round) : stroke)
            }
            let port = CGRect(x: outlet.x - 2, y: outlet.y - 2, width: 4, height: 4)
            context.fill(Path(ellipseIn: port), with: .color(activePositions.isEmpty ? .secondary : accent.tint))
            if extendsToNozzle {
                let stem = Path { path in
                    path.move(to: outlet)
                    path.addLine(to: CGPoint(x: outlet.x, y: size.height))
                }
                context.stroke(stem, with: .color(accent.tint), style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
            }
        }
        .frame(height: 15)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func spoolTile(_ slot: PrinterAMSSlot?, position: Int, loaded: Bool, destinations: [PrinterHeater]) -> some View {
        let paint = slot?.color.flatMap(Color.init(filamentHex:)) ?? .secondary
        let remaining = slot?.remainingPercent
        let tile = VStack(spacing: 3) {
            Text(String(position + 1))
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(loaded ? accent.tint : .secondary)
                .accessibilityHidden(true)
            ZStack {
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(paint.opacity(slot == nil ? 0.08 : 0.23))
                    if slot != nil {
                        Rectangle().fill(paint)
                            .frame(height: 56 * CGFloat(remaining ?? 100) / 100)
                    }
                }
                VStack(spacing: 2) {
                    Text(slot?.material ?? "—")
                        .font(.caption2.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.64)
                    if let remaining {
                        Text("\(remaining)%")
                            .font(.caption2.monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(slot == nil ? Color.secondary : .white)
                .shadow(color: .black.opacity(slot == nil ? 0 : 0.6), radius: 1, y: 1)
                .padding(.horizontal, 3)
                .padding(.vertical, 3)
                .background(.black.opacity(slot == nil ? 0 : 0.38), in: RoundedRectangle(cornerRadius: 5))
                .padding(.horizontal, 1)
            }
            .frame(width: 42, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(loaded ? accent.tint : .primary.opacity(0.18), lineWidth: loaded ? 2 : 1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        if let slot {
            Button { selectedSlot = slot } label: { tile }
                .buttonStyle(.plain)
                .accessibilityLabel(slot.label(for: displayModel))
                .accessibilityValue((destinations.map(\.title) + [
                    loaded && destinations.isEmpty ? L("Geladen") : nil,
                    remaining.map { String(format: L("%@ procent resterend"), String($0)) }
                ].compactMap { $0 }).joined(separator: ", "))
                .accessibilityHint(L("Opent de opties van dit AMS-slot."))
        } else {
            tile.accessibilityLabel(L("Leeg slot") + " " + String(position + 1))
        }
    }

    private func remainingTime(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        return String(format: L("%@ u %@ min"), String(minutes / 60), String(minutes % 60))
    }

    private var deviceName: some View {
        let name = displayModel.isEmpty ? "Bambu-printer" : displayModel.replacingOccurrences(of: "Bambu Lab ", with: "")
        let hasMatchingModels = !connection.isDemo && savedPrinters.filter { $0.model == model }.count > 1
        let suffix = connection.endpoint?.serial.suffix(4)
        return Text(hasMatchingModels ? name + (suffix.map { " · " + $0 } ?? "") : name)
            .font(.headline.weight(.bold))
            .accessibilityAddTraits(.isHeader)
    }

    private func statusLabel(_ status: PrinterStatus) -> some View {
        Label {
            Text(status.activityLabel)
                .font(.subheadline.weight(.semibold))
        } icon: {
            Image(systemName: status.isPaused ? "pause.fill" : "circle.fill")
                .font(.caption2)
        }
        .labelStyle(.titleAndIcon)
        .foregroundStyle(status.isPrinting || status.isReadyForNewJob ? PrintLANTheme.status : accent.tint)
        .fixedSize(horizontal: false, vertical: true)
    }

    private struct HeaterSelection: Identifiable {
        let heater: PrinterHeater
        let target: Int?
        var id: PrinterHeater { heater }
    }

    private func temperatures(_ status: PrinterStatus, externalByNozzle: [PrinterHeater: PrinterAMSSlot]) -> some View {
        let nozzleCount = status.toolTemperatures.isEmpty ? (status.nozzle == nil ? 0 : 1) : status.toolTemperatures.count
        let count = nozzleCount + (status.chamber == nil ? 0 : 1) + (status.bed == nil ? 0 : 1)
        let columns: [GridItem]
        if dynamicTypeSize.isAccessibilitySize {
            columns = [GridItem(.flexible(), spacing: 6, alignment: .top)]
        } else if count > 4 || count == 0 {
            columns = [GridItem(.adaptive(minimum: 88), spacing: 6, alignment: .top)]
        } else {
            columns = Array(repeating: GridItem(count == 4 ? .flexible() : .fixed(88), spacing: 6, alignment: .top),
                            count: count)
        }
        return LazyVGrid(columns: columns, alignment: .center, spacing: 6) {
            if let chamber = status.chamber {
                let adjustable = status.temperatureLimit(.chamber, model: displayModel) != nil
                temperatureTile(adjustable ? .chamber : nil, title: L("Kamer"), current: chamber,
                                target: status.targets[.chamber])
            }
            if status.toolTemperatures.isEmpty, let nozzle = status.nozzle {
                nozzleTile(.nozzle(nil), current: nozzle, target: status.targets[.nozzle(nil)],
                           externalSpool: externalByNozzle[.nozzle(nil)])
            } else {
                ForEach(status.toolTemperatures.keys.sorted(by: >), id: \.self) { tool in
                    if let reading = status.toolTemperatures[tool] {
                        nozzleTile(.nozzle(tool), current: Double(reading.current), target: reading.target,
                                   externalSpool: externalByNozzle[.nozzle(tool)])
                    }
                }
            }
            if let bed = status.bed {
                temperatureTile(.bed, title: L("Bed"), current: bed, target: status.targets[.bed])
            }
        }
    }

    private func nozzleTile(_ nozzle: PrinterHeater, current: Double, target: Int?, externalSpool: PrinterAMSSlot?) -> some View {
        VStack(spacing: 0) {
            temperatureTile(nozzle, title: nozzle.title, current: current, target: target)
            if let externalSpool {
                Capsule()
                    .fill(accent.tint)
                    .frame(width: 2, height: 8)
                    .accessibilityHidden(true)
                attachedExternalSpool(externalSpool, nozzle: nozzle)
            }
        }
    }

    @ViewBuilder
    private func temperatureTile(_ heater: PrinterHeater?, title: String, current: Double, target: Int?) -> some View {
        let editableHeater = heater.flatMap { candidate -> PrinterHeater? in
            connection.status?.temperatureLimit(candidate, model: displayModel) == nil ? nil : candidate
        }
        let value = current.formatted(.number.precision(.fractionLength(0)))
        let tile = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).minimumScaleFactor(0.75)
                if editableHeater != nil {
                    Spacer(minLength: 0)
                    Image(systemName: "pencil").accessibilityHidden(true)
                }
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            Text(target.map { "\(value)/\($0)°" } ?? "\(value)°")
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(PrintLANTheme.surface, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
        if let heater = editableHeater {
            Button { selectedHeater = HeaterSelection(heater: heater, target: target) } label: { tile }
                .buttonStyle(.plain)
                .anchorPreference(key: FilamentAnchors.self, value: .top) { [.nozzle(heater): $0] }
        } else {
            tile
        }
    }

    @ViewBuilder
    private func settings(_ status: PrinterStatus) -> some View {
        if !status.lights.isEmpty || (status.isPrinting && status.speed != nil) {
            Section(L("Bediening")) {
                ForEach(status.lights) { light in
                    Toggle(isOn: Binding(get: { light.isOn }, set: { connection.setLight(light, enabled: $0) })) {
                        Label(light.node == "work_light" ? L("Werklamp") : L("Kamerlamp"), systemImage: "lightbulb")
                    }
                }
                if let speed = status.speed, status.isPrinting {
                    Picker(L("Printsnelheid"), selection: Binding(get: { speed }, set: connection.setSpeed)) {
                        ForEach(PrinterSpeed.allCases, id: \.rawValue) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
    }

    @ViewBuilder
    private func climateSettings(_ status: PrinterStatus) -> some View {
        Section(L("Temperaturen")) {
            if !status.toolTemperatures.isEmpty {
                ForEach(status.toolTemperatures.keys.sorted(by: >), id: \.self) { tool in
                    if let reading = status.toolTemperatures[tool] {
                        temperatureControl(.nozzle(tool), target: reading.target, current: reading.current)
                    }
                }
            } else if let nozzle = status.nozzle, (0...500).contains(nozzle) {
                temperatureControl(.nozzle(nil), target: status.targets[.nozzle(nil)], current: Int(nozzle))
                if PrinterConnection.supportsTwoTools(displayModel) {
                    Text(L("De printer meldt nog geen temperatuur per toolhead."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if status.bed != nil { temperatureControl(.bed, target: status.targets[.bed]) }
            if let chamber = status.chamber { temperatureControl(.chamber, target: status.targets[.chamber], current: Int(chamber)) }
        }
        if !status.fans.isEmpty {
            Section(L("Ventilatoren")) {
                ForEach(PrinterFan.allCases.filter { status.fans[$0] != nil }, id: \.rawValue) { fan in
                    NavigationLink {
                        PrinterValueEditor(title: fan.title, unit: "%", initial: status.fans[fan],
                                           limit: 100, step: 5) { connection.setFan(fan, percent: $0) }
                    } label: {
                        LabeledContent(fan.title, value: status.fans[fan].map { "\($0)%" } ?? "—")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func temperatureControl(_ heater: PrinterHeater, target: Int?, current: Int? = nil) -> some View {
        let values = [current.map(String.init), target.map(String.init)].compactMap { $0 }
        let reading = LabeledContent(heater.title, value: values.isEmpty ? "—" : values.joined(separator: " / ") + " °C")
        if let limit = connection.status?.temperatureLimit(heater, model: displayModel) {
            NavigationLink {
                PrinterValueEditor(title: heater.title, unit: "°C", initial: target, limit: limit, step: 5) {
                    connection.setTemperature(heater, degrees: $0, model: displayModel)
                }
            } label: {
                reading
            }
        } else {
            reading
        }
    }

    @ViewBuilder
    private func amsSettings(_ status: PrinterStatus) -> some View {
        ForEach(status.amsUnits, id: \.id) { unit in
            if let id = unit.unitID {
                let slots = status.amsSlots.filter { $0.unit == id }
                Section(id >= 128 ? "AMS HT \(id - 127)" : "AMS \(id + 1)") {
                    if let scan = unit.tray_read_option?.value {
                        Toggle(L("Scan nieuwe spoelen"), isOn: Binding(get: { scan },
                            set: { connection.setAMSScan(unit: id, enabled: $0) }))
                            .disabled(!status.isReadyForNewJob)
                    } else {
                        unknownSettingRow(L("Scan nieuwe spoelen"))
                    }
                    if unit.canDry {
                        NavigationLink {
                            AMSDryerEditor(connection: connection, unit: id)
                        } label: {
                            Label(L("Filament drogen"), systemImage: "humidity")
                        }
                    } else {
                        Label(L("Geen ondersteunde droger gemeld"), systemImage: "humidity")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(slots) { slot in
                        NavigationLink {
                            AMSFilamentEditor(connection: connection, slot: slot, model: displayModel)
                        } label: {
                            AMSSpoolLabel(slot: slot, model: displayModel)
                        }
                    }
                }
            }
        }
    }


}


private struct MadakeLegalText: View {
    let title: String
    let filename: String
    var folder = "Legal"

    var body: some View {
        ScrollView {
            if let url = Bundle.main.url(forResource: filename, withExtension: nil, subdirectory: folder),
               let data = try? Data(contentsOf: url) {
                Text(verbatim: String(decoding: data, as: UTF8.self))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum PrinterCodeStore {
    enum Service: String {
        case accessCode = "nl.printlan.printer-lan"
        case camera = "nl.printlan.printer-camera"
    }

    private static func query(serial: String, service: Service) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service.rawValue,
            kSecAttrAccount as String: serial.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        ]
    }

    static func read(serial: String, service: Service = .accessCode) -> String {
        var request = query(serial: serial, service: service)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ code: String, serial: String, service: Service = .accessCode) -> Bool {
        let request = query(serial: serial, service: service)
        if service == .camera, code.isEmpty {
            let status = SecItemDelete(request as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(code.utf8)
        let status = SecItemUpdate(request as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        var item = request
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}


private struct PrinterValueEditor: View {
    let title: String
    let unit: String
    let initial: Int?
    let limit: Int
    let step: Int
    let apply: (Int) -> Void
    @State private var input = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField(unit, text: $input).keyboardType(.numberPad)
            Text(String(format: L("Maximum: %@ %@"), String(limit), unit))
                .font(.footnote)
                .foregroundStyle(.secondary)
            Stepper(L("Waarde") + " " + input + " " + unit, onIncrement: { adjust(step) },
                    onDecrement: { adjust(-step) })
            Button(L("Toepassen"), systemImage: "checkmark") {
                guard let value = Int(input), (0...limit).contains(value) else { return }
                apply(value)
                dismiss()
            }
            .disabled(Int(input).map { !(0...limit).contains($0) } ?? true)
        }
        .navigationTitle(title)
        .onAppear { input = initial.map(String.init) ?? "" }
    }

    private func adjust(_ amount: Int) {
        let value = min(limit, max(0, Int(input) ?? 0))
        input = String(min(limit, max(0, value + amount)))
    }
}

private struct PrinterScrollBoundary: UIViewRepresentable {
    final class Marker: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView {
                    if #available(iOS 17.4, *) { scroll.bouncesVertically = false }
                    else { scroll.bounces = false }
                    return
                }
                ancestor = view.superview
            }
        }
    }

    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ uiView: Marker, context: Context) {}
}

private struct PrinterLANHelpLink: View {
    let model: String

    var body: some View {
        NavigationLink {
            List {
                Section(L("Verbind via LAN")) {
                    Label(L(model == "Bambu Lab X2D" ? "Open op de X2D Instellingen → LAN Only en schakel LAN Only in."
                            : "Schakel LAN Only in via de instellingen op je printer. De locatie van het menu hangt af van het model."),
                          systemImage: "1.circle")
                    Label(L(model == "Bambu Lab X2D" ? "Schakel in hetzelfde menu Developer Mode in om LAN-opdrachten toe te staan."
                            : "Schakel Developer Mode in het LAN Only-menu in als die optie beschikbaar is. Zo kan Madake LAN-opdrachten sturen."),
                          systemImage: "2.circle")
                    Label(L("Zorg dat je iPhone de printer kan bereiken. Noteer IP en Access Code uit het LAN Only-menu."),
                          systemImage: "3.circle")
                    Label(L(model == "Bambu Lab X2D" ? "Ga op de X2D naar Instellingen → Device and Serial Number. Gebruik het nummer bij Bambu Lab X2D."
                            : "Kopieer het serienummer van de printer uit de apparaatinformatie op het scherm."),
                          systemImage: "4.circle")
                    Label(L("Open de tab Printer in Madake, kies je printermodel, vul deze gegevens in en tik op Verbind."),
                          systemImage: "5.circle")
                }
            }
            .navigationTitle(L("Hulp bij LAN-bediening"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
        } label: {
            Label(L("Hulp bij LAN-bediening"), systemImage: "questionmark.circle")
        }
    }
}

private struct PrinterReplyDetails: View {
    let rejection: PrinterConnection.CommandRejection

    var body: some View {
        DisclosureGroup(L("Reactie van de printer")) {
            VStack(alignment: .leading, spacing: 4) {
                if let reason = rejection.reason { Text(verbatim: reason) }
                if let code = rejection.code {
                    Text(String(format: L("Foutcode %@"), String(code)))
                }
                if let result = rejection.result {
                    Text(String(format: L("Resultaat %@"), result))
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
    }
}

private struct AMSFilamentEditor: View {
    @ObservedObject var connection: PrinterConnection
    let slot: PrinterAMSSlot
    let model: String

    private var settingsRestriction: String? { connection.spoolSettingsRestriction(for: slot) }
    @State private var selected = ""
    @State private var color: Color = .white
    @State private var confirmScan = false
    @State private var confirmLoad = false
    @State private var confirmUnload = false
    @State private var saveFeedback: String?
    @State private var saveSequence: String?

    private var filamentActions: [PrinterFilamentAction] { connection.filamentActions(for: slot) }
    private var loadActions: [PrinterFilamentAction] { filamentActions.filter { $0 != .unload } }
    @Environment(\.dismiss) private var dismiss

    private var profiles: [AMSFilamentProfile] {
        guard let maximum = connection.status?.temperatureLimit(.nozzle(nil), model: model) else { return [] }
        let known = AMSFilamentProfile.presets.filter { $0.high <= maximum }
        guard let id = slot.profileID, !id.isEmpty, !known.contains(where: { $0.id == id }),
              let low = slot.low, let high = slot.high, low >= 130, high >= low, high <= maximum
        else { return known }
        let name = [slot.brand, slot.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return [AMSFilamentProfile(id: id, name: name.isEmpty ? slot.material : name,
                                   type: slot.material, low: low, high: high)] + known
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Button {
                        confirmLoad = true
                    } label: {
                        Label(L("Laden"), systemImage: "arrow.down.to.line")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(loadActions.isEmpty)
                    Button {
                        confirmUnload = true
                    } label: {
                        Label(L("Ontladen"), systemImage: "arrow.up.to.line")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(!filamentActions.contains(.unload))
                }
                .printLANGlassControls()
                if connection.filamentMessageSlot == slot.id, let message = connection.filamentMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                    if let rejection = connection.filamentRejection {
                        PrinterReplyDetails(rejection: rejection)
                    }
                }
            } footer: {
                if slot.isExternal {
                    Text(L("Volg voor een externe spoel de aanwijzingen op de printer om filament in te voeren of te verwijderen."))
                }
            }
            Section(L("Spoel")) {
                Picker(L("Merk en materiaal"), selection: $selected) {
                    Text(L("Kies filament")).tag("")
                    ForEach(profiles) { profile in Text(profile.name).tag(profile.id) }
                }
                ColorPicker(L("Kleur"), selection: $color, supportsOpacity: false)
                Button {
                    guard let profile = profiles.first(where: { $0.id == selected }),
                          let hex = color.filamentHex else { return }
                    saveFeedback = nil
                    saveSequence = connection.setFilament(slot, profile: profile, color: hex, model: model)
                    if saveSequence == nil {
                        saveFeedback = settingsRestriction ?? L("Instelling kon niet worden verstuurd.")
                        connection.refresh()
                    }
                } label: {
                    if saveSequence != nil { ProgressView() }
                    else { Label(L("Bewaar filament"), systemImage: "checkmark") }
                }
                .disabled(selected.isEmpty || color.filamentHex == nil)
            }
            .disabled(settingsRestriction != nil || saveSequence != nil)
            if !slot.isExternal {
                Section {
                    Button(L("Lees RFID opnieuw"), systemImage: "wave.3.right") { confirmScan = true }
                }
                .disabled(settingsRestriction != nil || connection.status?.isChangingFilament != false)
            }
            if let feedback = saveFeedback ?? settingsRestriction {
                Text(feedback)
                    .foregroundStyle(.secondary)
                if !connection.isDemo, connection.phase == .connected {
                    Button(L("Vernieuw status"), systemImage: "arrow.clockwise") {
                        saveFeedback = nil
                        connection.refresh()
                    }
                }
            }
        }
        .navigationTitle(slot.label(for: model))
        .onChange(of: connection.spoolSaveReply?.sequence) {
            guard let reply = connection.spoolSaveReply, reply.sequence == saveSequence else { return }
            saveSequence = nil
            if let error = reply.error { saveFeedback = error }
            else { dismiss() }
        }
        .onAppear {
            selected = profiles.first { $0.id == slot.profileID }?.id ?? ""
            color = slot.color.flatMap(Color.init(filamentHex:)) ?? .white
        }
        .task {
            guard !connection.isDemo else { return }
            while !Task.isCancelled, connection.phase == .connected {
                connection.refresh()
                do { try await Task.sleep(for: .seconds(20)) }
                catch { return }
            }
        }
        .confirmationDialog(L("Laden?"), isPresented: $confirmLoad, titleVisibility: .visible) {
            ForEach(loadActions, id: \.self) { action in
                Button(action.title) { connection.changeFilament(slot, action: action, model: model) }
            }
        } message: {
            Text(slot.label(for: model))
        }
        .confirmationDialog(L("Ontladen?"), isPresented: $confirmUnload, titleVisibility: .visible) {
            Button(L("Ontladen")) { connection.changeFilament(slot, action: .unload, model: model) }
                .disabled(!filamentActions.contains(.unload))
        } message: {
            Text(slot.label(for: model))
        }
        .confirmationDialog(L("Spoel opnieuw scannen?"), isPresented: $confirmScan, titleVisibility: .visible) {
            Button(L("Scan spoel")) { connection.scanRFID(slot) }
        }
    }
}

private struct AMSClimateReadings: View {
    let unit: PrinterAMSReport.Unit
    var stacked = false

    var body: some View {
        let temperature = unit.measuredTemperature.map {
            "\($0.formatted(.number.precision(.fractionLength(0)))) °C"
        } ?? "—"
        let humidity = unit.relativeHumidity.map { "\($0)%" } ??
            unit.humidityLevel.map { "\($0)/5" } ?? "—"

        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Label(temperature, systemImage: "thermometer")
                .accessibilityLabel(L("Temperatuur") + " " + temperature)
            Label(humidity, systemImage: "humidity")
                .accessibilityLabel(L("Luchtvochtigheid") + " " + humidity)
            if unit.dryingInProgress {
                Image(systemName: "fan")
                    .accessibilityLabel(L("Drogen actief"))
            }
        }
        .font(.caption.monospacedDigit())
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

private struct AMSDryerEditor: View {
    @ObservedObject var connection: PrinterConnection
    let unit: Int
    @State private var material = ""
    @State private var temperature: Int?
    @State private var hours = AMSDryingPreset.defaultHours
    @State private var rotate = true
    @State private var confirmStart = false

    private var materials: [String] {
        Array(Set((connection.status?.amsSlots ?? []).filter { $0.unit == unit }.map(\.material))).sorted()
    }

    private var dryer: PrinterAMSReport.Unit? {
        connection.status?.amsUnits.first { $0.unitID == unit && $0.canDry }
    }

    private var suggestedTemperature: Int? {
        guard let dryer else { return nil }
        return AMSDryingPreset.temperature(for: material, dryer: dryer)
    }

    private var temperatureLimit: Int? {
        guard let dryer, let status = connection.status else { return nil }
        return AMSDryingPreset.temperatureLimit(for: dryer, slots: status.amsSlots,
                                               occupancy: status.amsOccupancy)
    }

    private func changeTemperature(_ difference: Int) {
        guard let temperatureLimit else { return }
        temperature = max(35, min(temperatureLimit, (temperature ?? 40) + difference))
    }

    private var startRestriction: String? {
        if let restriction = connection.dryingRestriction(unit: unit, starting: true) { return restriction }
        if materials.isEmpty { return L("De AMS heeft nog geen materiaal gemeld. Controleer het filamentprofiel of lees de spoel opnieuw.") }
        if !materials.contains(material) { return L("Kies een materiaal om te drogen.") }
        guard let temperature, let temperatureLimit, (35...temperatureLimit).contains(temperature) else {
            return L("Stel de droogtemperatuur in.")
        }
        return nil
    }

    var body: some View {
        Form {
            if let dryer {
                Section {
                    AMSClimateReadings(unit: dryer)
                }
            }
            if let remaining = dryer?.dry_time?.value, (0...10_000).contains(remaining), remaining > 0 {
                LabeledContent(L("Resterende droogtijd"), value: "\(Int(remaining)) min")
            }
            Section {
                Picker(L("Materiaal"), selection: $material) {
                    Text(L("Kies filament")).tag("")
                    ForEach(materials, id: \.self) { Text($0).tag($0) }
                }
                Stepper(L("Temperatuur") + " " + (temperature.map { "\($0) °C" } ?? "—"),
                        onIncrement: { changeTemperature(5) }, onDecrement: { changeTemperature(-5) })
                    .disabled(material.isEmpty || temperatureLimit == nil)
                Stepper(L("Duur in uren") + " \(hours)", value: $hours, in: AMSDryingPreset.allowedHours)
                Toggle(L("Spoelen draaien"), isOn: $rotate)
                HStack(spacing: 12) {
                    Button {
                        confirmStart = true
                    } label: {
                        Label(L("Start drogen"), systemImage: "play.fill")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(startRestriction != nil)
                    Button(role: .destructive) {
                        connection.setDrying(unit: unit, material: "", temperature: 0,
                                             hours: hours, rotate: rotate, enabled: false)
                    } label: {
                        Label(L("Stop drogen"), systemImage: "stop.fill")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(connection.dryingRestriction(unit: unit, starting: false) != nil)
                }
                .printLANGlassControls()
            } footer: {
                if let startRestriction { Text(startRestriction) }
                if let suggestedTemperature, let temperatureLimit, suggestedTemperature > temperatureLimit {
                    Text(L("Een andere spoel in deze AMS heeft een lagere droogtemperatuur."))
                }
            }
            if let message = connection.message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(L("Filament drogen"))
        .onChange(of: materials, initial: true) { _, available in
            if !available.contains(material) { material = available.count == 1 ? available[0] : "" }
        }
        .onChange(of: material, initial: true) { _, _ in
            temperature = suggestedTemperature.flatMap { suggested in temperatureLimit.map { min(suggested, $0) } }
        }
        .onChange(of: temperatureLimit) { _, limit in
            temperature = limit.flatMap { limit in (temperature ?? suggestedTemperature).map { min($0, limit) } }
        }
        .confirmationDialog(L("Filament drogen starten?"), isPresented: $confirmStart, titleVisibility: .visible) {
            Button(L("Start drogen")) {
                guard startRestriction == nil, let temperature else { return }
                connection.setDrying(unit: unit, material: material, temperature: temperature,
                                     hours: hours, rotate: rotate, enabled: true)
            }
        }
    }
}


struct SavedPrintsView: View {
    @ObservedObject var connection: PrinterConnection
    let prepare: (PrinterJob) -> Void
    @State private var files: [PrinterConnection.SavedPrint]?
    @State private var selected: PrinterConnection.SavedPrint?
    @State private var error: String?
    @State private var visibleIDs = Set<String>()
    @State private var thumbnails: [String: CGImage] = [:]
    @State private var unavailableThumbnails = Set<String>()

    private var visibleFiles: [PrinterConnection.SavedPrint] {
        guard selected == nil, connection.endpoint != nil else { return [] }
        return (files ?? []).filter { visibleIDs.contains($0.id) }
    }

    var body: some View {
        List {
            if connection.endpoint == nil {
                ContentUnavailableView(L("Verbind met je printer"), systemImage: "printer")
            } else if let files {
                if let error { Label(error, systemImage: "exclamationmark.circle") }
                if files.isEmpty {
                    Text(L("Geen opgeslagen printbestanden gevonden."))
                        .foregroundStyle(.secondary)
                }
                ForEach(files) { file in
                    Button {
                        error = nil
                        selected = file
                    } label: {
                        HStack {
                            thumbnail(file)
                            Text(file.name)
                            Spacer(minLength: 4)
                            if selected?.id == file.id { ProgressView() }
                        }
                    }
                    .disabled(selected != nil)
                    .onAppear { visibleIDs.insert(file.id) }
                    .onDisappear { visibleIDs.remove(file.id) }
                }
            } else if let error {
                Label(error, systemImage: "exclamationmark.circle")
                Button(L("Probeer opnieuw")) { Task { await load() } }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(L("Bestanden op printer"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: connection.endpoint?.serial) { await load() }
        .refreshable { if selected == nil { await load() } }
        .task(id: visibleFiles.map(\.id)) { await loadThumbnails() }
        .task(id: selected?.id) {
            guard let selected else { return }
            do {
                prepare(try await connection.openSavedPrint(selected))
            } catch is CancellationError {
                // The user left the list or disconnected.
            } catch {
                self.error = (error as? PrinterJob.JobError)?.errorDescription ??
                    L("Dit printbestand kon niet worden geopend.")
            }
            self.selected = nil
        }
    }

    private func load() async {
        error = nil
        files = nil
        thumbnails.removeAll()
        unavailableThumbnails.removeAll()
        guard connection.endpoint != nil else { return }
        do {
            files = try await connection.savedPrints()
        } catch is CancellationError {
            return
        } catch {
            files = nil
            self.error = L("De opgeslagen prints konden niet worden opgehaald.")
        }
    }

    private func thumbnail(_ file: PrinterConnection.SavedPrint) -> some View {
        Group {
            if let image = thumbnails[file.id] {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .padding(3)
            } else {
                Image(systemName: "doc.zipper")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 54, height: 48)
        .background(.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private func loadThumbnails() async {
        for file in visibleFiles where thumbnails[file.id] == nil && !unavailableThumbnails.contains(file.id) {
            guard !Task.isCancelled else { return }
            let image = try? await connection.savedPrintThumbnail(file)
            guard !Task.isCancelled else { return }
            if let image {
                if thumbnails.count >= 64, let offscreen = thumbnails.keys.first(where: { !visibleIDs.contains($0) }) {
                    thumbnails[offscreen] = nil
                }
                thumbnails[file.id] = image
            } else {
                unavailableThumbnails.insert(file.id)
            }
        }
    }
}

struct AMSAssignmentPicker: View {
    static let externalSpool = -2

    static func suggest(types: [String], colors: [String] = [], indices: [Int], slots: [PrinterAMSSlot],
                        sourcesByFilament: [Int: [PrinterAMSSlot]]? = nil,
                        assignments: inout [Int: Int]) {
        func rgb(_ value: String?) -> String? {
            guard let value else { return nil }
            let hex = value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "#")))
            guard [6, 8].contains(hex.count), hex.allSatisfy(\.isHexDigit) else { return nil }
            return hex.prefix(6).uppercased()
        }
        var assignedSlots = Set(indices.compactMap { assignments[$0] })
        // Reserve exact color matches before filling slots by material.
        for requireColor in [true, false] {
            for index in indices where assignments[index] == nil && types.indices.contains(index) && !types[index].isEmpty {
                let color = colors.indices.contains(index) ? rgb(colors[index]) : nil
                if let slot = (sourcesByFilament?[index] ?? slots).first(where: {
                    !assignedSlots.contains($0.id) && $0.material.caseInsensitiveCompare(types[index]) == .orderedSame &&
                        (!requireColor || (color != nil && rgb($0.color) == color))
                }) {
                    assignments[index] = slot.id
                    assignedSlots.insert(slot.id)
                }
            }
        }
    }
    let index: Int
    let material: String
    let model: String
    let slots: [PrinterAMSSlot]
    @Binding var assignments: [Int: Int]
    var filamentColor: String? = nil
    var nozzle: String? = nil
    var amount: String? = nil
    var allowsExternal = false
    var onExternal: (() -> Void)? = nil
    var onSelection: ((Int?) -> Void)? = nil
    @State private var choosing = false

    private var matching: [PrinterAMSSlot] {
        slots.filter { $0.material.caseInsensitiveCompare(material) == .orderedSame }
    }

    private var title: String {
        String(format: L("Filament %@ %@"), String(index + 1), material)
    }

    var body: some View {
        Button {
            choosing = true
        } label: {
            LabeledContent {
                HStack(spacing: 8) {
                    if assignments[index] == Self.externalSpool, allowsExternal {
                        Text(L("Externe spoel"))
                    } else if let slot = matching.first(where: { $0.id == assignments[index] }) {
                        AMSSpoolLabel(slot: slot, model: model, compact: true)
                    } else {
                        Text(assignments[index] == nil ? L("Kies spoel") : L("Spoel niet beschikbaar"))
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    PrintFilamentLabel(index: index, material: material, hexColor: filamentColor)
                    let details = [nozzle, amount].compactMap { $0 }
                    if !details.isEmpty {
                        Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $choosing) {
            NavigationStack {
                List {
                    if allowsExternal && !slots.contains(where: \.isExternal) {
                        choice(Self.externalSpool) {
                            Label(L("Externe spoel"), systemImage: "circle.dotted")
                        }
                    }
                    ForEach(matching) { slot in
                        choice(slot.id) { AMSSpoolLabel(slot: slot, model: model) }
                    }
                    if matching.isEmpty {
                        Text(L("Geen geschikte spoel met dit materiaal."))
                            .foregroundStyle(.secondary)
                    }
                    if assignments[index] != nil {
                        Button(L("Wis spoelkeuze")) { select(nil) }
                    }
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("Sluiten")) { choosing = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func choice<Content: View>(_ id: Int, @ViewBuilder label: () -> Content) -> some View {
        Button { select(id) } label: {
            HStack {
                label()
                Spacer()
                if id == assignments[index] {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            .frame(minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(id == assignments[index] ? .isSelected : [])
    }

    private func select(_ id: Int?) {
        choosing = false
        if id == Self.externalSpool, let onExternal {
            onExternal()
        } else {
            assignments[index] = id
            onSelection?(id)
        }
    }
}

struct PrintFilamentLabel: View {
    let index: Int
    let material: String
    let hexColor: String?

    var body: some View {
        HStack(spacing: 7) {
            if let color = hexColor.flatMap(Color.init(filamentHex:)) {
                Circle()
                    .fill(color)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.25)) }
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)
            }
            Text(String(format: L("Filament %@ %@"), String(index + 1), material))
        }
    }
}

struct PrinterNoticeSheet: View {
    @ObservedObject var connection: PrinterConnection
    let deviceType: String
    @State private var confirmingStop = false

    var body: some View {
        NavigationStack {
            if let notice = connection.nextPrinterNotice {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Label(notice.filamentPrompt?.title ?? L("Printermelding"),
                              systemImage: notice.severity == .information ? "info.circle" : "exclamationmark.triangle")
                            .font(.title3.weight(.semibold))
                        Text(notice.message(deviceType: deviceType)
                             ?? L("De printer vraagt om aandacht. Bekijk de aanwijzingen op het printerscherm."))
                            .fixedSize(horizontal: false, vertical: true)
                        DisclosureGroup(L("Details")) {
                            Text(notice.displayCode)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                        }
                        if let feedback = connection.noticeFeedback(for: notice) {
                            Text(feedback).font(.footnote).foregroundStyle(.secondary)
                        }
                        if connection.isAnsweringPrinterNotice {
                            ProgressView(L("Wachten tot de printer reageert…"))
                        } else {
                            noticeButtons(notice)
                                .disabled(connection.phase != .connected || connection.stopFeedback == .waiting)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("Sluiten")) { connection.dismissPrinterNotice(notice) }
                    }
                }
                .confirmationDialog(L("Print stoppen?"), isPresented: $confirmingStop, titleVisibility: .visible) {
                    Button(L("Stop"), role: .destructive) {
                        connection.answerPrinterNotice(notice, action: .stopPrint)
                    }
                }
            }
        }
    }

    private func noticeButtons(_ notice: PrinterDiagnostic) -> some View {
        VStack(spacing: 8) {
            ForEach(connection.noticeActions(for: notice), id: \.self) { action in
                if action == .help, let url = URL(string: "https://wiki.bambulab.com/en/hms") {
                    Link(action.title, destination: url)
                } else if action == .stopPrint || action == .abortFilament {
                    Button(action.title, role: .destructive) {
                        if action == .stopPrint { confirmingStop = true }
                        else { connection.answerPrinterNotice(notice, action: action) }
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button(action.title) { connection.answerPrinterNotice(notice, action: action) }
                        .buttonStyle(PrintLANPrimaryButton())
                }
            }
        }
    }
}

private struct AMSSpoolLabel: View {
    let slot: PrinterAMSSlot
    let model: String
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(slot.color.flatMap(Color.init(filamentHex:)) ?? Color.secondary.opacity(0.25))
                .overlay { Circle().strokeBorder(.primary.opacity(0.25)) }
                .frame(width: compact ? 12 : 22, height: compact ? 12 : 22)
                .accessibilityHidden(true)
            Text(compact ? slot.material + " · " + slot.shortLocation(for: model) : slot.label(for: model))
                .lineLimit(1)
        }
        .accessibilityLabel(Text(slot.label(for: model)))
    }
}

private extension Color {
    init?(filamentHex: String) {
        let rgb = filamentHex.prefix(6)
        guard rgb.count == 6, let value = UInt32(rgb, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 255) / 255,
                  green: Double((value >> 8) & 255) / 255,
                  blue: Double(value & 255) / 255)
    }

    var filamentHex: String? {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: nil) else { return nil }
        return [red, green, blue].map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }
            .joined()
    }
}


private struct SkipPlateMap: View {
    @Environment(\.printLANAccent) private var accent
    let plate: PrinterJob.ActivePlate
    let selected: Set<Int>
    let available: Set<Int>
    let toggle: (Int) -> Void
    @State private var showsNames = false
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @GestureState private var pinch: MagnifyGesture.Value?
    @GestureState private var drag: CGSize = .zero
    @State private var maskImage: CGImage?
    @State private var nearbyParts: Set<Int> = []
    @State private var choosingNearbyPart = false

    private struct MaskRenderKey: Hashable {
        let mask: UUID
        let selected: Set<Int>
        let available: Set<Int>
        let accent: PrintLANAccent
    }

    var body: some View {
        if let mask = plate.mask {
            VStack(alignment: .leading, spacing: 6) {
                zoomControls
                GeometryReader { proxy in
                    let size = proxy.size
                    let focal = pinch?.startAnchor ?? .center
                    let scale = boundedZoom(zoom * (pinch?.magnification ?? 1))
                    let proposed = zoomedPan(scale, around: focal, in: size)
                    let offset = boundedPan(CGSize(width: proposed.width + drag.width,
                                                   height: proposed.height + drag.height), scale: scale, in: size)

                    ZStack {
                        plateBackground
                            .overlay {
                                if let maskImage {
                                    Image(decorative: maskImage, scale: 1)
                                        .resizable()
                                        .interpolation(.none)
                                }
                            }
                            .frame(width: size.width, height: size.height)
                            .scaleEffect(scale)
                            .offset(offset)
                        if showsNames {
                            let anchors = visibleAnchors(mask.anchors, scale: scale, offset: offset, size: size)
                            labels(placeLabels(anchors, in: size))
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        let position = CGPoint(x: (tap.location.x - size.width / 2 - offset.width) / scale + size.width / 2,
                                               y: (tap.location.y - size.height / 2 - offset.height) / scale + size.height / 2)
                        let matches = mask.objects(near: position, in: size, radius: 16 / scale, available: available)
                        if let id = matches.first, matches.count == 1 {
                            toggle(id)
                        } else if matches.count > 1 {
                            nearbyParts = matches
                            choosingNearbyPart = true
                        }
                    })
                    .simultaneousGesture(
                        MagnifyGesture()
                            .updating($pinch) { value, state, _ in state = value }
                            .onEnded { value in
                                let newZoom = boundedZoom(zoom * value.magnification)
                                pan = zoomedPan(newZoom, around: value.startAnchor, in: size)
                                zoom = newZoom
                            }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12)
                            .updating($drag) { value, state, _ in
                                if zoom > 1 { state = value.translation }
                            }
                            .onEnded { value in
                                guard zoom > 1 else { return }
                                pan = boundedPan(CGSize(width: pan.width + value.translation.width,
                                                        height: pan.height + value.translation.height),
                                                 scale: zoom, in: size)
                            },
                        including: zoom > 1 ? .all : .none
                    )
                    .accessibilityHidden(true)
                }
                .aspectRatio(CGFloat(mask.width) / CGFloat(mask.height), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                Text(L("Tik op een onderdeel. Knijp om te zoomen."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .confirmationDialog(L("Welk onderdeel bedoel je?"), isPresented: $choosingNearbyPart,
                                titleVisibility: .visible) {
                ForEach(plate.parts.filter { nearbyParts.contains($0.id) && available.contains($0.id) }) { part in
                    Button(part.displayName) { toggle(part.id) }
                }
            }
            .task(id: MaskRenderKey(mask: mask.id, selected: selected, available: available, accent: accent)) {
                let rgb = accent.rgb
                let selected = selected
                let available = available
                let image = await Task.detached(priority: .userInitiated) {
                    mask.image(selected: selected, available: available, highlight: rgb)
                }.value
                if !Task.isCancelled { maskImage = image }
            }
        } else if let image = preview {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .background { plateBackground.clipShape(RoundedRectangle(cornerRadius: 12)) }
                .accessibilityHidden(true)
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 4) {
            Button(showsNames ? L("Verberg namen") : L("Toon namen"), systemImage: "tag") {
                showsNames.toggle()
            }
            .font(.caption.weight(.medium))
            .buttonStyle(.bordered)
            Spacer()
            Button(L("Uitzoomen"), systemImage: "minus.magnifyingglass") { stepZoom(by: 0.75) }
                .disabled(zoom == 1)
                .labelStyle(.iconOnly)
                .frame(minWidth: 42, minHeight: 44)
            Button {
                zoom = 1
                pan = .zero
            } label: {
                Text("\(Int((zoom * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 42, minHeight: 44)
            }
            .accessibilityLabel(L("Zoom herstellen"))
            .accessibilityValue("\(Int((zoom * 100).rounded()))%")
            .disabled(zoom == 1)
            Button(L("Inzoomen"), systemImage: "plus.magnifyingglass") { stepZoom(by: 1.35) }
                .disabled(zoom >= 4)
                .labelStyle(.iconOnly)
                .frame(minWidth: 42, minHeight: 44)
        }
        .buttonStyle(.borderless)
    }

    private func stepZoom(by factor: CGFloat) {
        let newZoom = boundedZoom(zoom * factor)
        let ratio = newZoom / zoom
        pan = newZoom == 1 ? .zero : CGSize(width: pan.width * ratio, height: pan.height * ratio)
        zoom = newZoom
    }

    private func boundedZoom(_ value: CGFloat) -> CGFloat { min(4, max(1, value)) }

    private func boundedPan(_ value: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let x = size.width * (scale - 1) / 2
        let y = size.height * (scale - 1) / 2
        return CGSize(width: min(x, max(-x, value.width)), height: min(y, max(-y, value.height)))
    }

    private func zoomedPan(_ scale: CGFloat, around anchor: UnitPoint, in size: CGSize) -> CGSize {
        let ratio = scale / zoom
        let x = size.width * (anchor.x - 0.5)
        let y = size.height * (anchor.y - 0.5)
        return boundedPan(CGSize(width: x + (pan.width - x) * ratio, height: y + (pan.height - y) * ratio),
                          scale: scale, in: size)
    }

    private func visibleAnchors(_ anchors: [Int: CGPoint], scale: CGFloat, offset: CGSize, size: CGSize) -> [Int: CGPoint] {
        var visible: [Int: CGPoint] = [:]
        for (id, point) in anchors where available.contains(id) {
            let x = (point.x - 0.5) * scale + 0.5 + offset.width / size.width
            let y = (point.y - 0.5) * scale + 0.5 + offset.height / size.height
            if (0...1).contains(x), (0...1).contains(y) {
                visible[id] = CGPoint(x: x, y: y)
            }
        }
        return visible
    }

    private func labels(_ labels: [PlateLabel]) -> some View {
        ZStack {
            Canvas { context, _ in
                var lines = Path()
                for label in labels where !label.frame.contains(label.anchor) {
                    lines.move(to: label.anchor)
                    lines.addLine(to: CGPoint(x: label.frame.midX, y: label.frame.midY))
                }
                context.stroke(lines, with: .color(.white.opacity(0.55)), lineWidth: 0.75)
            }
            ForEach(labels, id: \.part.id) { label in
                Text(label.title)
                    .font(.system(size: 11, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 4)
                    .frame(width: label.frame.width, height: label.frame.height)
                    .foregroundStyle(selected.contains(label.part.id) ? PrintLANTheme.actionText : .white)
                    .background(selected.contains(label.part.id) ? accent.fill.opacity(0.76) : .black.opacity(0.50),
                                in: RoundedRectangle(cornerRadius: 5))
                    .position(x: label.frame.midX, y: label.frame.midY)
            }
        }
    }

    private struct PlateLabel {
        let part: PrinterJob.Part
        let title: String
        let anchor: CGPoint
        let frame: CGRect
    }

    private func placeLabels(_ anchors: [Int: CGPoint], in size: CGSize) -> [PlateLabel] {
        let inset: CGFloat = 4
        guard size.width > 24, size.height > 32 else { return [] }
        let maxWidth = min(116, size.width * 0.34)
        let font = UIFont.systemFont(ofSize: 11, weight: .semibold)
        var labels: [PlateLabel] = []
        for part in plate.parts {
            guard let position = anchors[part.id] else { continue }
            let title = part.displayName
            let measured = (title as NSString).size(withAttributes: [.font: font]).width + 9
            let width = min(maxWidth, max(28, ceil(measured)))
            let height: CGFloat = measured > maxWidth ? 31 : 21
            let anchor = CGPoint(x: position.x * size.width, y: position.y * size.height)
            func frame(at point: CGPoint) -> CGRect {
                CGRect(x: min(size.width - width - inset, max(inset, point.x - width / 2)),
                       y: min(size.height - height - inset, max(inset, point.y - height / 2)),
                       width: width, height: height)
            }
            var candidates = [frame(at: anchor)]
            for ring in 1...8 {
                let radius = CGFloat(ring) * 18
                for direction in 0..<12 {
                    let angle = Double(direction) * .pi / 6
                    candidates.append(frame(at: CGPoint(x: anchor.x + CGFloat(cos(angle)) * radius,
                                                        y: anchor.y + CGFloat(sin(angle)) * radius)))
                }
            }
            let chosen = candidates.first { candidate in
                !labels.contains { $0.frame.insetBy(dx: -3, dy: -3).intersects(candidate) }
            } ?? candidates[0]
            labels.append(PlateLabel(part: part, title: title, anchor: anchor, frame: chosen))
        }
        return labels
    }

    private var plateBackground: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.145)))
            var grid = Path()
            for index in 1..<12 {
                let x = size.width * CGFloat(index) / 12
                let y = size.height * CGFloat(index) / 12
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(.white.opacity(0.10)), lineWidth: 0.5)
        }
    }

    private var preview: CGImage? {
        guard let png = plate.preview, let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 720
        ] as CFDictionary)
    }
}
