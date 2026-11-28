//
//  WalkAlarmController.swift
//  iosApp
//
//  Walk-to-dismiss alarms built on AlarmKit (iOS 26+).
//
//  The alarm never stops until you've walked the distance:
//  - Each alarm is a real AlarmKit alarm: it rings through silent mode and Focus and shows
//    on the lock screen. There is no snooze button.
//  - AlarmKit always shows a Stop button. Pressing it doesn't turn anything off: it rings
//    again `ringAgainDelay` seconds later.
//  - A safety net of extra alarms is scheduled ahead of time, after the next alarm and again
//    after every ring: every 3 minutes for an hour, then every 10 minutes for 4 more hours.
//    These ring even if the app never gets to run again (force-quit, killed, crashed).
//    Each time an alarm rings or Stop is pressed, the net is moved forward again.
//  - While the walk screen is open, the app rings by itself whenever you stop moving
//    (WalkAlarmRinger), and keeps a backup alarm a few minutes out.
//  - The only thing that ends all of it is doing what the alarm asks: walking the distance
//    (WalkTracker), or scanning the app's QR code (ScanView). Then every re-ring is
//    cancelled and the app shows "Good Morning :)".
//

import ActivityKit
import AlarmKit
import Foundation
import SwiftUI
import UIKit

struct WalkAlarmMetadata: AlarmMetadata {}

/// How an alarm is turned off.
enum DismissMethod: String, Codable, CaseIterable, Identifiable {
    /// Walk a GPS distance.
    case walk
    /// Scan the app's QR code, kept somewhere away from bed (e.g. on the fridge).
    case scan

    var id: String { rawValue }
}

/// What a ringing alarm requires before it stops.
struct TurnOffRule: Equatable {
    var method: DismissMethod
    var meters: Double

    var alarmTitle: String {
        switch method {
        case .walk: return "Walk \(Int(meters)) m to turn this off"
        case .scan: return "Scan your QR code to turn this off"
        }
    }
}

// MARK: - Model

struct WalkAlarm: Codable, Equatable, Identifiable {
    var id = UUID()
    var hour = 7
    var minute = 0
    /// Days it rings on, as Calendar weekdays (1 = Sunday … 7 = Saturday). Empty = rings once.
    var weekdays: Set<Int> = Set(1...7)
    var requiredMeters: Double = 50
    var label = ""
    var isEnabled = true
    /// The AlarmKit alarm currently scheduled for this alarm, if any.
    var alarmKitID: UUID?
    /// Stored as optional so alarms saved before this field existed still load (as `.walk`).
    var turnOffBy: DismissMethod?

    var dismissMethod: DismissMethod {
        get { turnOffBy ?? .walk }
        set { turnOffBy = newValue }
    }

    var turnOffRule: TurnOffRule { TurnOffRule(method: dismissMethod, meters: requiredMeters) }

    var turnOffText: String {
        switch dismissMethod {
        case .walk: return "walk \(Int(requiredMeters)) m"
        case .scan: return "scan QR code"
        }
    }

    static let everyDay: Set<Int> = Set(1...7)
    static let weekdaysOnly: Set<Int> = Set(2...6)
    static let weekendsOnly: Set<Int> = [1, 7]

    var timeText: String {
        let date = Calendar.current.date(from: DateComponents(hour: hour, minute: minute)) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    var repeatText: String {
        if weekdays.isEmpty { return "Once" }
        if weekdays == Self.everyDay { return "Every day" }
        if weekdays == Self.weekdaysOnly { return "Weekdays" }
        if weekdays == Self.weekendsOnly { return "Weekends" }
        let symbols = Calendar.current.shortWeekdaySymbols
        return Self.orderedWeekdays.filter { weekdays.contains($0) }.map { symbols[$0 - 1] }.joined(separator: ", ")
    }

    /// Weekdays in the order of the user's locale (e.g. Monday first).
    static var orderedWeekdays: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    func nextOccurrence(after date: Date) -> Date? {
        let calendar = Calendar.current
        if weekdays.isEmpty {
            return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime)
        }
        return weekdays.compactMap { weekday in
            calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: weekday), matchingPolicy: .nextTime)
        }.min()
    }
}

/// Which AlarmKit alarms the app has scheduled, besides each alarm's main one.
private struct Bookkeeping: Codable {
    /// Quick re-rings (after Stop) and the walk backup alarm.
    var nagIDs: Set<UUID> = []
    var backupID: UUID?
    /// The safety net and the time it starts from.
    var netIDs: Set<UUID> = []
    var netStart: Date?
    /// Required walking distance for every AlarmKit alarm we scheduled.
    var meters: [UUID: Double] = [:]
}

// MARK: - Controller

@MainActor
final class WalkAlarmController: ObservableObject {

    static let shared = WalkAlarmController()

    /// After pressing Stop, the alarm rings again after this many seconds.
    static let ringAgainDelay: TimeInterval = 15
    /// While walking, the alarm rings again if the walk isn't finished within this time.
    static let backupDelay: TimeInterval = 3 * 60
    /// Every this many meters of progress, the backup alarm is pushed back.
    static let backupExtendStepMeters: Double = 10
    /// The safety net: every 3 minutes for the first hour, then every 10 minutes for 4 more hours.
    static let safetyNetOffsets: [TimeInterval] =
        (1...20).map { Double($0) * 3 * 60 } + (1...24).map { 3600 + Double($0) * 10 * 60 }
    /// While a walk is pending, the safety net is moved forward at most this often.
    static let safetyNetRefreshInterval: TimeInterval = 10 * 60
    static let defaultMeters: Double = 50

    @Published private(set) var alarms: [WalkAlarm] {
        didSet { Self.save(alarms, key: Keys.alarms) }
    }

    /// True from the moment an alarm rings until the walk is completed.
    @Published private(set) var walkPending: Bool {
        didSet { Self.defaults.set(walkPending, forKey: Keys.walkPending) }
    }

    /// The distance the pending walk requires.
    @Published private(set) var requiredMeters: Double {
        didSet { Self.defaults.set(requiredMeters, forKey: Keys.requiredMeters) }
    }

    /// True if the pending alarm is turned off by scanning the QR code instead of walking.
    @Published private(set) var requiresScan: Bool {
        didSet { Self.defaults.set(requiresScan, forKey: Keys.requiresScan) }
    }

    var pendingRule: TurnOffRule { TurnOffRule(method: requiresScan ? .scan : .walk, meters: requiredMeters) }

    /// The text inside the app's QR code. Only this exact code turns a scan alarm off.
    @Published private(set) var scanCode: String {
        didSet { Self.defaults.set(scanCode, forKey: Keys.scanCode) }
    }

    @Published var showWakeUpMessage = false
    @Published var errorMessage: String?

    /// Set by the walk screen. While it's open in the foreground, the app rings by itself.
    var isWalkScreenVisible = false

    private let manager = AlarmManager.shared
    private var book: Bookkeeping {
        didSet { Self.save(book, key: Keys.bookkeeping) }
    }
    /// AlarmKit alarms that are turned off by scanning (all others: by walking).
    private var scanAlarmIDs: Set<UUID> {
        didSet { Self.save(scanAlarmIDs, key: Keys.scanAlarmIDs) }
    }
    /// Stops and "alerting" updates caused by our own cancel/stop calls are ignored until then.
    private var ignoreOwnChangesUntil: Date?
    private var isArmingBackup = false
    /// Safety-net changes run one after another, never interleaved.
    private var netQueue: Task<Void, Never>?
    private var updatesTask: Task<Void, Never>?

    private init() {
        alarms = Self.load([WalkAlarm].self, key: Keys.alarms) ?? []
        walkPending = Self.defaults.bool(forKey: Keys.walkPending)
        let storedMeters = Self.defaults.double(forKey: Keys.requiredMeters)
        requiredMeters = storedMeters > 0 ? storedMeters : Self.defaultMeters
        book = Self.load(Bookkeeping.self, key: Keys.bookkeeping) ?? Bookkeeping()
        requiresScan = Self.defaults.bool(forKey: Keys.requiresScan)
        scanAlarmIDs = Self.load(Set<UUID>.self, key: Keys.scanAlarmIDs) ?? []
        scanCode = Self.defaults.string(forKey: Keys.scanCode) ?? Self.newScanCode()
        Self.defaults.set(scanCode, forKey: Keys.scanCode)

        migrateSingleAlarmIfNeeded()

        updatesTask = Task {
            for await alarms in AlarmManager.shared.alarmUpdates {
                self.handle(alarmKitAlarms: alarms)
            }
        }
    }

    // MARK: - Alarm list

    func save(_ alarm: WalkAlarm) async {
        errorMessage = nil
        var alarm = alarm

        if alarm.isEnabled {
            guard await ensureAuthorized() else { return }
        }

        if let old = alarm.alarmKitID {
            cancelQuietly(old)
            forget(old)
            alarm.alarmKitID = nil
        }

        if alarm.isEnabled {
            let id = UUID()
            do {
                try await schedule(id: id, schedule: mainSchedule(for: alarm), rule: alarm.turnOffRule)
                alarm.alarmKitID = id
            } catch {
                alarm.isEnabled = false
                errorMessage = "Couldn't schedule the alarm: \(error.localizedDescription)"
            }
        }

        if let index = alarms.firstIndex(where: { $0.id == alarm.id }) {
            alarms[index] = alarm
        } else {
            alarms.append(alarm)
        }
        alarms.sort { ($0.hour, $0.minute) < ($1.hour, $1.minute) }

        await updateSafetyNetForNextAlarm()
    }

    func setEnabled(_ alarm: WalkAlarm, _ isEnabled: Bool) async {
        var alarm = alarm
        alarm.isEnabled = isEnabled
        await save(alarm)
    }

    func delete(_ alarm: WalkAlarm) async {
        if let old = alarm.alarmKitID {
            cancelQuietly(old)
            forget(old)
        }
        alarms.removeAll { $0.id == alarm.id }
        await updateSafetyNetForNextAlarm()
    }

    func scheduleTestAlarm() async {
        errorMessage = nil
        guard await ensureAuthorized() else { return }
        let rule = alarms.first(where: \.isEnabled)?.turnOffRule ?? TurnOffRule(method: .walk, meters: Self.defaultMeters)
        let ringAt = Date().addingTimeInterval(10)
        if let id = await scheduleOneShot(at: ringAt, rule: rule) {
            book.nagIDs.insert(id)
            // The test gets the full safety net too, so it never stops either.
            await serializedNet { await self.rebuildSafetyNet(from: ringAt, rule: rule) }
        }
    }

    // MARK: - QR code

    /// Called by the scanner with every code it reads. Returns true if it was the right one.
    @discardableResult
    func codeScanned(_ code: String) -> Bool {
        guard walkPending, code == scanCode else { return false }
        completeWalk()
        return true
    }

    /// Makes a new code. The old printed code stops working.
    func makeNewScanCode() {
        scanCode = Self.newScanCode()
    }

    private static func newScanCode() -> String {
        "walkalarm:" + UUID().uuidString
    }

    func refresh() {
        if let current = try? manager.alarms {
            handle(alarmKitAlarms: current)
            disableFinishedOneOffAlarms(current)
        }
        Task { await updateSafetyNetForNextAlarm() }
    }

    // MARK: - Alarm buttons (called from the App Intents)

    /// The Stop button on the ringing alarm. It never ends the alarm: it rings again shortly.
    func alarmStopped(alarmID: String) async {
        guard !isIgnoringOwnChanges else { return } // Caused by our own cancel/stop.
        markWalkPending(rule: rule(forAlarmID: alarmID))
        if let id = await scheduleOneShot(at: Date().addingTimeInterval(Self.ringAgainDelay), rule: pendingRule) {
            book.nagIDs.insert(id)
        }
        await serializedNet { await self.moveSafetyNetForwardWhilePending() }
    }

    /// The "Start walking" button on the ringing alarm. Opens the app on the walk screen.
    func startWalkingPressed(alarmID: String) async {
        markWalkPending(rule: rule(forAlarmID: alarmID))
        await walkScreenOpened()
    }

    // MARK: - Walk screen

    /// Replaces pending quick re-rings with one backup alarm a few minutes out.
    /// The safety net stays in place.
    func walkScreenOpened() async {
        for id in book.nagIDs {
            cancelQuietly(id)
            forget(id)
        }
        book.nagIDs = []
        book.backupID = nil
        await armBackupAlarm()
        await serializedNet { await self.moveSafetyNetForwardWhilePending() }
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

        // Cancel everything except each alarm's own main alarm (needed for its next ring).
        let mainIDs = Set(alarms.compactMap(\.alarmKitID))
        if let current = try? manager.alarms {
            for alarm in current {
                if mainIDs.contains(alarm.id) {
                    if alarm.state == .alerting { try? manager.stop(id: alarm.id) }
                } else {
                    try? manager.cancel(id: alarm.id)
                    forget(alarm.id)
                }
            }
            disableFinishedOneOffAlarms(current)
        }
        book.nagIDs = []
        book.backupID = nil
        book.netIDs = []
        book.netStart = nil
        requiresScan = false
        showWakeUpMessage = true

        Task { await updateSafetyNetForNextAlarm() }
    }

    func dismissWakeUpMessage() {
        showWakeUpMessage = false
    }

    // MARK: - Safety net

    /// When no walk is pending, keeps the safety net right behind the soonest upcoming alarm.
    private func updateSafetyNetForNextAlarm() async {
        await serializedNet {
            // While a walk is pending, or a test alarm is about to ring, the net stays where it is.
            guard !self.walkPending, self.book.nagIDs.isEmpty else { return }
            let now = Date()
            let upcoming = self.alarms
                .filter(\.isEnabled)
                .compactMap { alarm in alarm.nextOccurrence(after: now).map { (alarm, $0) } }
                .min { $0.1 < $1.1 }

            guard let upcoming else {
                self.cancelSafetyNet()
                return
            }
            let (alarm, ringsAt) = upcoming
            if self.book.netStart == ringsAt, !self.book.netIDs.isEmpty { return } // Already in place.
            await self.rebuildSafetyNet(from: ringsAt, rule: alarm.turnOffRule)
        }
    }

    /// While a walk is pending, keeps the safety net covering the next 5 hours from now.
    private func moveSafetyNetForwardWhilePending() async {
        guard walkPending else { return }
        let now = Date()
        if let start = book.netStart, start <= now, now.timeIntervalSince(start) < Self.safetyNetRefreshInterval, !book.netIDs.isEmpty {
            return // Recent enough.
        }
        await rebuildSafetyNet(from: now, rule: pendingRule)
    }

    private func rebuildSafetyNet(from start: Date, rule: TurnOffRule) async {
        cancelSafetyNet()
        book.netStart = start
        for offset in Self.safetyNetOffsets {
            guard let id = await scheduleOneShot(at: start.addingTimeInterval(offset), rule: rule, reportErrors: false) else {
                break // E.g. a system limit on alarms: keep what we have.
            }
            book.netIDs.insert(id)
        }
    }

    private func cancelSafetyNet() {
        for id in book.netIDs {
            cancelQuietly(id)
            forget(id)
        }
        book.netIDs = []
        book.netStart = nil
    }

    private func serializedNet(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = netQueue
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        netQueue = task
        await task.value
    }

    // MARK: - Private

    /// If several alarms are pending at once, the strictest wins: scanning beats walking,
    /// and the longest distance counts.
    private func markWalkPending(rule: TurnOffRule) {
        if walkPending {
            requiredMeters = max(requiredMeters, rule.meters)
            requiresScan = requiresScan || rule.method == .scan
        } else {
            requiredMeters = rule.meters
            requiresScan = rule.method == .scan
        }
        walkPending = true
        showWakeUpMessage = false
    }

    private func rule(forAlarmID alarmID: String) -> TurnOffRule {
        guard let id = UUID(uuidString: alarmID), let meters = book.meters[id] else {
            return walkPending ? pendingRule : TurnOffRule(method: .walk, meters: Self.defaultMeters)
        }
        return TurnOffRule(method: scanAlarmIDs.contains(id) ? .scan : .walk, meters: meters)
    }

    private func rule(forAlarmKitID id: UUID) -> TurnOffRule? {
        guard let meters = book.meters[id] else { return nil }
        return TurnOffRule(method: scanAlarmIDs.contains(id) ? .scan : .walk, meters: meters)
    }

    /// Drops what we recorded about an AlarmKit alarm that no longer exists.
    private func forget(_ id: UUID) {
        book.meters[id] = nil
        scanAlarmIDs.remove(id)
    }

    private func armBackupAlarm() async {
        guard walkPending else { return }
        isArmingBackup = true
        defer { isArmingBackup = false }

        if let old = book.backupID {
            cancelQuietly(old)
            book.nagIDs.remove(old)
            forget(old)
            book.backupID = nil
        }
        guard let id = await scheduleOneShot(at: Date().addingTimeInterval(Self.backupDelay), rule: pendingRule) else { return }

        if walkPending {
            book.backupID = id
            book.nagIDs.insert(id)
        } else {
            cancelQuietly(id) // The walk was completed while we were scheduling.
        }
    }

    private func schedule(id: UUID, schedule: Alarm.Schedule, rule: TurnOffRule) async throws {
        _ = try await manager.schedule(id: id, configuration: configuration(alarmID: id, schedule: schedule, rule: rule))
        book.meters[id] = rule.meters
        if rule.method == .scan {
            scanAlarmIDs.insert(id)
        }
    }

    private func scheduleOneShot(at date: Date, rule: TurnOffRule, reportErrors: Bool = true) async -> UUID? {
        let id = UUID()
        do {
            try await schedule(id: id, schedule: .fixed(date), rule: rule)
            return id
        } catch {
            if reportErrors {
                errorMessage = "Couldn't schedule the alarm: \(error.localizedDescription)"
            }
            return nil
        }
    }

    private func mainSchedule(for alarm: WalkAlarm) -> Alarm.Schedule {
        let days: [Locale.Weekday] = WalkAlarm.orderedWeekdays.filter { alarm.weekdays.contains($0) }.compactMap(Self.localeWeekday)
        let recurrence: Alarm.Schedule.Relative.Recurrence = days.isEmpty ? .never : .weekly(days)
        return .relative(
            Alarm.Schedule.Relative(
                time: Alarm.Schedule.Relative.Time(hour: alarm.hour, minute: alarm.minute),
                repeats: recurrence
            )
        )
    }

    private static func localeWeekday(_ weekday: Int) -> Locale.Weekday? {
        switch weekday {
        case 1: return .sunday
        case 2: return .monday
        case 3: return .tuesday
        case 4: return .wednesday
        case 5: return .thursday
        case 6: return .friday
        case 7: return .saturday
        default: return nil
        }
    }

    private func handle(alarmKitAlarms: [Alarm]) {
        guard !isIgnoringOwnChanges else { return }
        let alerting = alarmKitAlarms.filter { $0.state == .alerting }
        guard !alerting.isEmpty else { return }

        let rules = alerting.compactMap { rule(forAlarmKitID: $0.id) }
        markWalkPending(rule: TurnOffRule(
            method: rules.contains { $0.method == .scan } ? .scan : .walk,
            meters: rules.map(\.meters).max() ?? requiredMeters
        ))

        // On the open walk screen the app rings by itself (quiet only while you move),
        // so the system alarm doesn't need to cover the screen.
        if isWalkScreenVisible, UIApplication.shared.applicationState == .active {
            for alarm in alerting {
                extendIgnoreWindow()
                try? manager.stop(id: alarm.id)
            }
        }

        Task { await serializedNet { await self.moveSafetyNetForwardWhilePending() } }
    }

    /// A one-off alarm disappears from AlarmKit once it has rung: show it as off.
    private func disableFinishedOneOffAlarms(_ current: [Alarm]) {
        let liveIDs = Set(current.map(\.id))
        for index in alarms.indices where alarms[index].weekdays.isEmpty && alarms[index].isEnabled {
            if let id = alarms[index].alarmKitID, !liveIDs.contains(id) {
                alarms[index].isEnabled = false
                alarms[index].alarmKitID = nil
                forget(id)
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

    private func configuration(alarmID: UUID, schedule: Alarm.Schedule, rule: TurnOffRule) -> AlarmManager.AlarmConfiguration<WalkAlarmMetadata> {
        // No snooze: the secondary button opens the walk screen instead of a repeat countdown.
        let alert = AlarmPresentation.Alert(
            title: LocalizedStringResource(stringLiteral: rule.alarmTitle),
            stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle"),
            secondaryButton: rule.method == .scan
                ? AlarmButton(text: "Scan code", textColor: .white, systemImageName: "qrcode.viewfinder")
                : AlarmButton(text: "Start walking", textColor: .white, systemImageName: "figure.walk"),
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
        static let alarms = "walkAlarm.alarms"
        static let walkPending = "walkAlarm.walkPending"
        static let requiredMeters = "walkAlarm.requiredMeters"
        static let bookkeeping = "walkAlarm.bookkeeping"
        static let requiresScan = "walkAlarm.requiresScan"
        static let scanAlarmIDs = "walkAlarm.scanAlarmIDs"
        static let scanCode = "walkAlarm.scanCode"
        // From the single-alarm version.
        static let legacyScheduled = "walkAlarm.scheduled"
    }

    private struct LegacyScheduled: Codable {
        struct Settings: Codable { var hour: Int; var minute: Int; var repeatsDaily: Bool; var requiredMeters: Double }
        let id: UUID
        let settings: Settings
    }

    /// Keeps the alarm set up with the earlier single-alarm version.
    private func migrateSingleAlarmIfNeeded() {
        guard let legacy = Self.load(LegacyScheduled.self, key: Keys.legacyScheduled) else { return }
        Self.defaults.removeObject(forKey: Keys.legacyScheduled)
        guard alarms.isEmpty else { return }
        alarms = [WalkAlarm(
            hour: legacy.settings.hour,
            minute: legacy.settings.minute,
            weekdays: legacy.settings.repeatsDaily ? WalkAlarm.everyDay : [],
            requiredMeters: legacy.settings.requiredMeters,
            alarmKitID: legacy.id
        )]
        book.meters[legacy.id] = legacy.settings.requiredMeters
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
