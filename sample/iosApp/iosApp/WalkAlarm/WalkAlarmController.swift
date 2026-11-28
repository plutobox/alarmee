//
//  WalkAlarmController.swift
//  iosApp
//
//  Walk-to-dismiss alarm built on AlarmKit (iOS 26+).
//
//  How it works:
//  - The alarm is a real AlarmKit alarm: it breaks through silent mode and Focus and shows
//    on the lock screen. There is no snooze button.
//  - AlarmKit always shows a Stop button. Pressing it does NOT turn the alarm off: the
//    stop intent immediately schedules the alarm to ring again a few seconds later.
//  - The only way to end it is to walk `requiredMeters` (straight-line GPS distance from
//    where you started). Then every pending re-ring is cancelled and the app shows
//    "Do not get back into bed. :)".
//  - While you're walking, a backup alarm is kept armed a few minutes out, so stopping
//    or going back to bed makes it ring again.
//

import ActivityKit
import AlarmKit
import Foundation
import SwiftUI

struct WalkAlarmMetadata: AlarmMetadata {}

struct WalkAlarmSettings: Codable, Equatable {
    var hour: Int
    var minute: Int
    var repeatsDaily: Bool
    var requiredMeters: Double

    static let `default` = WalkAlarmSettings(hour: 7, minute: 0, repeatsDaily: true, requiredMeters: 50)
}

struct ScheduledWalkAlarm: Codable, Equatable {
    let id: UUID
    let settings: WalkAlarmSettings
}

@MainActor
final class WalkAlarmController: ObservableObject {

    static let shared = WalkAlarmController()

    /// After pressing Stop, the alarm rings again after this many seconds.
    static let ringAgainDelay: TimeInterval = 15
    /// While walking, the alarm rings again if the walk isn't finished within this time.
    static let backupDelay: TimeInterval = 3 * 60
    /// Every this many meters of progress, the backup alarm is pushed back.
    static let backupExtendStepMeters: Double = 10

    /// What the user is editing on the setup screen.
    @Published var draft: WalkAlarmSettings {
        didSet { Self.save(draft, key: Keys.draft) }
    }

    /// What is actually scheduled with AlarmKit (nil = alarm off).
    @Published private(set) var scheduled: ScheduledWalkAlarm? {
        didSet { Self.save(scheduled, key: Keys.scheduled) }
    }

    /// True from the moment an alarm rings until the walk is completed.
    @Published private(set) var walkPending: Bool {
        didSet { Self.defaults.set(walkPending, forKey: Keys.walkPending) }
    }

    @Published var showWakeUpMessage = false
    @Published var errorMessage: String?

    var requiredMeters: Double { scheduled?.settings.requiredMeters ?? draft.requiredMeters }
    var hasUnsavedChanges: Bool { scheduled?.settings != draft }

    private let manager = AlarmManager.shared
    private var backupAlarmID: UUID? {
        get { Self.defaults.string(forKey: Keys.backupAlarmID).flatMap(UUID.init(uuidString:)) }
        set { Self.defaults.set(newValue?.uuidString, forKey: Keys.backupAlarmID) }
    }
    /// Stops and "alerting" updates caused by our own cleanup are ignored until this time.
    private var ignoreOwnChangesUntil: Date?
    private var isArmingBackup = false
    private var updatesTask: Task<Void, Never>?

    private init() {
        draft = Self.load(WalkAlarmSettings.self, key: Keys.draft) ?? .default
        scheduled = Self.load(ScheduledWalkAlarm.self, key: Keys.scheduled)
        walkPending = Self.defaults.bool(forKey: Keys.walkPending)

        updatesTask = Task {
            for await alarms in AlarmManager.shared.alarmUpdates {
                self.handle(alarms: alarms)
            }
        }
    }

    // MARK: - Setup screen

    func saveAlarm() async {
        errorMessage = nil
        guard await ensureAuthorized() else { return }

        if let old = scheduled {
            try? manager.cancel(id: old.id)
            scheduled = nil
        }

        let settings = draft
        let id = UUID()
        let recurrence: Alarm.Schedule.Relative.Recurrence = settings.repeatsDaily
            ? .weekly([.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday])
            : .never
        let schedule = Alarm.Schedule.relative(
            Alarm.Schedule.Relative(
                time: Alarm.Schedule.Relative.Time(hour: settings.hour, minute: settings.minute),
                repeats: recurrence
            )
        )

        do {
            _ = try await manager.schedule(id: id, configuration: configuration(alarmID: id, schedule: schedule, meters: settings.requiredMeters))
            scheduled = ScheduledWalkAlarm(id: id, settings: settings)
        } catch {
            errorMessage = "Couldn't schedule the alarm: \(error.localizedDescription)"
        }
    }

    func turnOff() {
        if let old = scheduled {
            try? manager.cancel(id: old.id)
        }
        scheduled = nil
    }

    func scheduleTestAlarm() async {
        errorMessage = nil
        guard await ensureAuthorized() else { return }
        await scheduleOneShot(after: 10)
    }

    func refresh() {
        if let alarms = try? manager.alarms {
            handle(alarms: alarms)
        }
    }

    // MARK: - Alarm buttons (called from the App Intents)

    /// The Stop button on the ringing alarm. It never ends the alarm: it rings again shortly.
    func alarmStopped() async {
        if isIgnoringOwnChanges {
            return // Caused by our own cancel/stop, not by the user pressing Stop.
        }
        walkPending = true
        showWakeUpMessage = false
        await scheduleOneShot(after: Self.ringAgainDelay)
    }

    /// The "Start walking" button on the ringing alarm. Opens the app on the walk screen.
    func startWalkingPressed() async {
        walkPending = true
        showWakeUpMessage = false
        await walkScreenOpened()
    }

    // MARK: - Walk screen

    /// Replaces any pending quick re-rings with a single backup alarm a few minutes out.
    func walkScreenOpened() async {
        cancelExtraAlarms(stopAlerting: false)
        await armBackupAlarm()
    }

    /// Called as the user makes progress, to push the backup alarm back.
    func walkProgressed() async {
        guard !isArmingBackup else { return }
        await armBackupAlarm()
    }

    func completeWalk() {
        guard walkPending else { return }
        ignoreOwnChangesUntil = Date().addingTimeInterval(10)
        walkPending = false
        backupAlarmID = nil
        cancelExtraAlarms(stopAlerting: true)
        showWakeUpMessage = true
    }

    func dismissWakeUpMessage() {
        showWakeUpMessage = false
    }

    // MARK: - Private

    private func armBackupAlarm() async {
        guard walkPending else { return }
        isArmingBackup = true
        defer { isArmingBackup = false }

        if let old = backupAlarmID {
            cancelQuietly(old)
            backupAlarmID = nil
        }
        let id = await scheduleOneShot(after: Self.backupDelay)

        if walkPending {
            backupAlarmID = id
        } else if let id {
            // The walk was completed while we were scheduling: don't leave it behind.
            cancelQuietly(id)
        }
    }

    @discardableResult
    private func scheduleOneShot(after seconds: TimeInterval) async -> UUID? {
        let id = UUID()
        do {
            _ = try await manager.schedule(
                id: id,
                configuration: configuration(alarmID: id, schedule: .fixed(Date().addingTimeInterval(seconds)), meters: requiredMeters)
            )
            return id
        } catch {
            errorMessage = "Couldn't schedule the alarm: \(error.localizedDescription)"
            return nil
        }
    }

    /// Cancels every alarm except the main (daily) one.
    private func cancelExtraAlarms(stopAlerting: Bool) {
        guard let alarms = try? manager.alarms else { return }
        for alarm in alarms {
            if alarm.id == scheduled?.id {
                if stopAlerting, alarm.state == .alerting {
                    extendIgnoreWindow()
                    try? manager.stop(id: alarm.id)
                }
            } else {
                cancelQuietly(alarm.id)
            }
        }
    }

    private func cancelQuietly(_ id: UUID) {
        extendIgnoreWindow()
        try? manager.cancel(id: id)
    }

    private func extendIgnoreWindow() {
        let until = Date().addingTimeInterval(3)
        if let current = ignoreOwnChangesUntil, current > until { return }
        ignoreOwnChangesUntil = until
    }

    private var isIgnoringOwnChanges: Bool {
        guard let until = ignoreOwnChangesUntil else { return false }
        return Date() < until
    }

    private func handle(alarms: [Alarm]) {
        if !isIgnoringOwnChanges, alarms.contains(where: { $0.state == .alerting }) {
            walkPending = true
            showWakeUpMessage = false
        }
        // A one-off alarm disappears from AlarmKit once it has rung.
        if let current = scheduled, !current.settings.repeatsDaily, !alarms.contains(where: { $0.id == current.id }) {
            scheduled = nil
        }
    }

    private func ensureAuthorized() async -> Bool {
        switch manager.authorizationState {
        case .authorized:
            return true
        case .notDetermined:
            do {
                let state = try await manager.requestAuthorization()
                if state != .authorized {
                    errorMessage = "Alarms aren't allowed. Turn them on in Settings > Apps > Alarmee sample."
                }
                return state == .authorized
            } catch {
                errorMessage = "Couldn't ask for alarm permission: \(error.localizedDescription)"
                return false
            }
        case .denied:
            errorMessage = "Alarms aren't allowed. Turn them on in Settings > Apps > Alarmee sample."
            return false
        @unknown default:
            return false
        }
    }

    private func configuration(alarmID: UUID, schedule: Alarm.Schedule, meters: Double) -> AlarmManager.AlarmConfiguration<WalkAlarmMetadata> {
        // No snooze: the secondary button opens the walk screen instead of a repeat countdown.
        let alert = AlarmPresentation.Alert(
            title: LocalizedStringResource(stringLiteral: "Walk \(Int(meters)) m to turn this off"),
            stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle"),
            secondaryButton: AlarmButton(text: "Start walking", textColor: .white, systemImageName: "figure.walk"),
            secondaryButtonBehavior: .custom
        )
        let attributes = AlarmAttributes<WalkAlarmMetadata>(
            presentation: AlarmPresentation(alert: alert),
            metadata: WalkAlarmMetadata(),
            tintColor: .orange
        )
        return AlarmManager.AlarmConfiguration(
            countdownDuration: nil,
            schedule: schedule,
            attributes: attributes,
            stopIntent: WalkAlarmStopIntent(alarmID: alarmID.uuidString),
            secondaryIntent: WalkAlarmStartWalkingIntent(alarmID: alarmID.uuidString),
            sound: .default
        )
    }

    // MARK: - Persistence

    private enum Keys {
        static let draft = "walkAlarm.draft"
        static let scheduled = "walkAlarm.scheduled"
        static let walkPending = "walkAlarm.walkPending"
        static let backupAlarmID = "walkAlarm.backupAlarmID"
    }

    private static let defaults = UserDefaults.standard

    private static func save<T: Encodable>(_ value: T?, key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
