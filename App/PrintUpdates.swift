import ActivityKit
import Foundation
import UserNotifications

@MainActor
final class PrintUpdates {
    static var supportsLiveActivities: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool == true
    }

    private var previousState: String?
    private var previousSerial: String?
    private var previousDiagnostics: Set<String> = []
    private var lastContent: ActivityContent<PrintActivityAttributes.ContentState>?
    private var delivery: Task<Void, Never>?

    func receive(_ status: PrinterStatus, serial: String, printer: String, canStartActivity: Bool,
                 liveActivity: Bool, alerts: Bool, stoppedByUser: Bool) {
        let previous = previousSerial == serial ? previousState : nil
        let freshDiagnostics = status.diagnostics.filter { !previousDiagnostics.contains($0.id) }
        previousSerial = serial
        previousState = status.state
        previousDiagnostics = Set(status.diagnostics.map(\.id))
        if alerts, let previous, previous != status.state {
            sendAlert(for: status, previous: previous, serial: serial, printer: printer,
                      freshDiagnostics: freshDiagnostics, stoppedByUser: stoppedByUser)
        }
        let state = activityState(for: status, deviceType: String(serial.prefix(3)))
        let active = status.isPrintInProgress && liveActivity && Self.supportsLiveActivities &&
            ActivityAuthorizationInfo().areActivitiesEnabled
        let content = ActivityContent(state: state, staleDate: active ? Date().addingTimeInterval(120) : nil)
        let previousDelivery = delivery
        delivery = Task {
            await previousDelivery?.value
            let activities = Activity<PrintActivityAttributes>.activities
            let existing = activities.first { $0.attributes.serial == serial }
            for activity in activities where activity.id != existing?.id {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            if active {
                if let existing {
                    if lastContent?.state != state || (lastContent?.staleDate ?? .distantPast) < Date().addingTimeInterval(60) {
                        await existing.update(content)
                        lastContent = content
                    }
                } else if canStartActivity {
                    if (try? Activity.request(attributes: PrintActivityAttributes(printer: printer, serial: serial),
                                              content: content, pushType: nil)) != nil {
                        lastContent = content
                    }
                }
            } else if let existing {
                let showResult = liveActivity && (status.state == "FINISH" || status.state == "FAILED")
                await existing.end(content, dismissalPolicy: showResult ? .after(Date().addingTimeInterval(300)) : .immediate)
                lastContent = nil
            }
        }
    }

    private func activityState(for status: PrinterStatus, deviceType: String) -> PrintActivityAttributes.ContentState {
        let pauseReason = status.isPaused
            ? status.pauseReason(deviceType: deviceType) ?? L("De printer meldt geen reden voor deze pauze.") : nil
        return .init(status: status.activityLabel, progress: status.progress.map { min(max($0, 0), 100) },
                     finishAt: status.estimatedFinish, staleLabel: L("Open Madake om de status te vernieuwen"),
                     layerLabel: status.layerLabel, finishLabel: status.estimatedFinishLabel, pauseReason: pauseReason)
    }

    private func sendAlert(for status: PrinterStatus, previous: String, serial: String, printer: String,
                           freshDiagnostics: [PrinterDiagnostic], stoppedByUser: Bool) {
        guard ["RUNNING", "PREPARE", "PAUSE", "SLICING"].contains(previous) else { return }
        let deviceType = String(serial.prefix(3))
        let reason = status.filamentPrompt?.message ?? status.printFault?.message(deviceType: deviceType)
            ?? freshDiagnostics.lazy.compactMap { $0.message(deviceType: deviceType) }.first
        let body: String
        switch status.state {
        case "PAUSE": body = reason ?? L("Print gepauzeerd. Bekijk de printer voor meer informatie.")
        case "FINISH": body = L("De print is klaar.")
        case "FAILED" where status.printWasCanceled || (stoppedByUser && status.printFault == nil): return
        case "FAILED": body = reason ?? L("De print is mislukt. Bekijk het diagnoselogboek.")
        default: return
        }
        let content = UNMutableNotificationContent()
        content.title = printer
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}
