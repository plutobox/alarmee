//
//  WalkAlarmIntents.swift
//  iosApp
//
//  The buttons shown on the ringing alarm. They run inside the app process.
//

import AlarmKit
import AppIntents

/// The system-required Stop button. It only silences the alarm for a few seconds:
/// the alarm keeps coming back until the walk is done.
struct WalkAlarmStopIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop alarm"
    static var description = IntentDescription("Silences the alarm briefly. It rings again until you walk.")
    static var isDiscoverable: Bool = false

    @Parameter(title: "Alarm ID")
    var alarmID: String

    init() {}

    init(alarmID: String) {
        self.alarmID = alarmID
    }

    func perform() async throws -> some IntentResult {
        await WalkAlarmController.shared.alarmStopped(alarmID: alarmID)
        return .result()
    }
}

/// "Start walking": opens the app on the walk screen.
struct WalkAlarmStartWalkingIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start walking"
    static var description = IntentDescription("Opens the walk screen. Walk the required distance to turn the alarm off.")
    static var openAppWhenRun: Bool = true
    static var isDiscoverable: Bool = false

    @Parameter(title: "Alarm ID")
    var alarmID: String

    init() {}

    init(alarmID: String) {
        self.alarmID = alarmID
    }

    func perform() async throws -> some IntentResult {
        await WalkAlarmController.shared.startWalkingPressed(alarmID: alarmID)
        return .result()
    }
}
