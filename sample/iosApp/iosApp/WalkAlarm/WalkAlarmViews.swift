//
//  WalkAlarmViews.swift
//  iosApp
//

import MapKit
import MediaPlayer
import SwiftUI
import UIKit

struct WalkAlarmRootView: View {
    @ObservedObject private var controller = WalkAlarmController.shared

    var body: some View {
        Group {
            if controller.walkPending {
                if controller.requiresScan {
                    ScanView(controller: controller)
                } else {
                    WalkView(controller: controller)
                }
            } else if controller.showWakeUpMessage {
                WakeUpDoneView(controller: controller)
            } else {
                WalkAlarmSetupView(controller: controller)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            controller.refresh()
        }
    }
}

// MARK: - Alarm list

struct WalkAlarmSetupView: View {
    @ObservedObject var controller: WalkAlarmController
    @State private var editing: WalkAlarm?
    @State private var showLibraryDemo = false
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            List {
                if controller.alarms.isEmpty {
                    Section {
                        Text("No alarms yet. Tap + to add one.")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    ForEach(controller.alarms) { alarm in
                        AlarmRow(alarm: alarm) { isOn in
                            run { await controller.setEnabled(alarm, isOn) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { editing = alarm }
                    }
                    .onDelete { offsets in
                        let doomed = offsets.map { controller.alarms[$0] }
                        run { for alarm in doomed { await controller.delete(alarm) } }
                    }
                } footer: {
                    if !controller.alarms.isEmpty {
                        Text("There's no snooze. When an alarm rings, either walk the distance with your phone or scan your QR code, depending on the alarm. It stays quiet while you keep moving and rings again when you stop. Stop only silences it for \(Int(WalkAlarmController.ringAgainDelay)) seconds. It keeps ringing until you've done it.")
                    }
                }

                Section {
                    NavigationLink {
                        ScanCodeView(controller: controller)
                    } label: {
                        Label("Your QR code", systemImage: "qrcode")
                    }
                } footer: {
                    Text("For alarms set to Scan QR code. Print it and put it somewhere away from bed.")
                }

                Section {
                    Button("Test: ring in 10 seconds") {
                        run { await controller.scheduleTestAlarm() }
                    }
                    .disabled(isWorking)
                } footer: {
                    Text("Lock the phone after tapping. You'll have to walk the distance to stop the test too.")
                }

                if let error = controller.errorMessage {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Walk Alarms")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Library demo") { showLibraryDemo = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editing = WalkAlarm()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add alarm")
                }
            }
            .sheet(item: $editing) { alarm in
                AlarmEditorView(
                    alarm: alarm,
                    isNew: !controller.alarms.contains { $0.id == alarm.id },
                    onSave: { edited in run { await controller.save(edited) } },
                    onDelete: { run { await controller.delete(alarm) } }
                )
            }
            .sheet(isPresented: $showLibraryDemo) {
                ComposeView().ignoresSafeArea()
            }
        }
    }

    private func run(_ action: @escaping () async -> Void) {
        isWorking = true
        Task {
            await action()
            isWorking = false
        }
    }
}

struct AlarmRow: View {
    let alarm: WalkAlarm
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(alarm.timeText)
                    .font(.system(size: 40, weight: .light, design: .rounded).monospacedDigit())
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .opacity(alarm.isEnabled ? 1 : 0.5)

            Spacer()

            Toggle("Alarm on", isOn: Binding(get: { alarm.isEnabled }, set: onToggle))
                .labelsHidden()
                .tint(.orange)
        }
    }

    private var subtitle: String {
        let parts = [alarm.label.isEmpty ? nil : alarm.label, alarm.repeatText, alarm.turnOffText]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Alarm editor

struct AlarmEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var alarm: WalkAlarm
    let isNew: Bool
    let onSave: (WalkAlarm) -> Void
    let onDelete: () -> Void

    init(alarm: WalkAlarm, isNew: Bool, onSave: @escaping (WalkAlarm) -> Void, onDelete: @escaping () -> Void) {
        _alarm = State(initialValue: alarm)
        self.isNew = isNew
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)

                Section {
                    WeekdayPicker(selection: $alarm.weekdays)
                    HStack {
                        presetButton("Every day", WalkAlarm.everyDay)
                        presetButton("Weekdays", WalkAlarm.weekdaysOnly)
                        presetButton("Weekends", WalkAlarm.weekendsOnly)
                        presetButton("Once", [])
                    }
                } header: {
                    Text("Repeat")
                } footer: {
                    Text(alarm.weekdays.isEmpty ? "Rings once, at the next \(alarm.timeText)." : "Rings \(alarm.repeatText.lowercased()).")
                }

                Section {
                    Picker("Turn off by", selection: $alarm.dismissMethod) {
                        Text("Walking").tag(DismissMethod.walk)
                        Text("Scan QR code").tag(DismissMethod.scan)
                    }
                    .pickerStyle(.segmented)

                    if alarm.dismissMethod == .walk {
                        Stepper(value: $alarm.requiredMeters, in: 20...500, step: 10) {
                            Text("Walk \(Int(alarm.requiredMeters)) m")
                        }
                    }
                } header: {
                    Text("To turn it off")
                } footer: {
                    switch alarm.dismissMethod {
                    case .walk:
                        Text("Walk this far with your phone, measured by GPS along the path you walk.")
                    case .scan:
                        Text("Scan the app's QR code. Print it from Your QR code on the alarm list and put it somewhere away from bed.")
                    }
                }

                Section("Label") {
                    TextField("e.g. Work", text: $alarm.label)
                }

                if !isNew {
                    Section {
                        Button("Delete alarm", role: .destructive) {
                            onDelete()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "New alarm" : "Edit alarm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var saved = alarm
                        saved.isEnabled = true // Saving an alarm turns it on.
                        onSave(saved)
                        dismiss()
                    }
                }
            }
        }
    }

    private func presetButton(_ title: String, _ days: Set<Int>) -> some View {
        Button(title) { alarm.weekdays = days }
            .buttonStyle(.bordered)
            .tint(alarm.weekdays == days ? .orange : .gray)
            .font(.caption)
            .frame(maxWidth: .infinity)
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(from: DateComponents(hour: alarm.hour, minute: alarm.minute)) ?? Date()
            },
            set: { newValue in
                let components = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                alarm.hour = components.hour ?? 7
                alarm.minute = components.minute ?? 0
            }
        )
    }
}

/// Seven round day buttons (S M T W T F S), in the order of the user's locale.
struct WeekdayPicker: View {
    @Binding var selection: Set<Int>

    var body: some View {
        let symbols = Calendar.current.veryShortWeekdaySymbols
        HStack(spacing: 6) {
            ForEach(WalkAlarm.orderedWeekdays, id: \.self) { day in
                let isOn = selection.contains(day)
                Button {
                    if isOn { selection.remove(day) } else { selection.insert(day) }
                } label: {
                    Text(symbols[day - 1])
                        .font(.headline)
                        .frame(width: 38, height: 38)
                        .background(isOn ? Color.orange : Color(.tertiarySystemFill), in: Circle())
                        .foregroundStyle(isOn ? .white : .primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Walking

struct WalkView: View {
    @ObservedObject var controller: WalkAlarmController
    @StateObject private var tracker = WalkTracker()
    @StateObject private var ringer = WalkAlarmRinger()
    @State private var lastExtendedAtMeters: Double = 0
    @State private var cameraPosition: MapCameraPosition = .userLocation(fallback: .automatic)

    private var required: Double { controller.requiredMeters }

    var body: some View {
        VStack(spacing: 0) {
            Map(position: $cameraPosition) {
                UserAnnotation()
                if tracker.path.count >= 2 {
                    MapPolyline(coordinates: tracker.path)
                        .stroke(.orange, lineWidth: 6)
                }
                if let start = tracker.path.first {
                    Annotation("Start", coordinate: start) {
                        Image(systemName: "bed.double.fill")
                            .padding(6)
                            .background(.orange, in: Circle())
                            .foregroundStyle(.white)
                    }
                }
            }
            .mapControls { MapCompass() }
            .overlay(alignment: .topTrailing) { signalBadge.padding(12) }
            .frame(maxHeight: .infinity)

            VStack(spacing: 16) {
                RingerBanner(state: ringer.state, noProgressText: "No distance gained. Keep walking!")

                ProgressView(value: min(tracker.metersWalked / required, 1))
                    .tint(.orange)
                    .scaleEffect(x: 1, y: 3)

                Text("\(Int(tracker.metersWalked)) of \(Int(required)) m")
                    .font(.title.monospacedDigit().bold())

                Text(statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if tracker.status == .denied {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                Text("The alarm goes quiet while you're moving. It rings again if you stop, or if you haven't gained any distance for \(Int(WalkAlarmRinger.walkProgressGrace)) seconds.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        }
        .background(VolumeControlView(volumeView: ringer.volumeView).frame(width: 1, height: 1).opacity(0.01))
        .onAppear {
            controller.isWalkScreenVisible = true
            UIApplication.shared.isIdleTimerDisabled = true // Keep the screen on while walking.
            lastExtendedAtMeters = 0
            tracker.start(requiredMeters: required)
            ringer.start()
            Task { await controller.walkScreenOpened() }
        }
        .onDisappear {
            controller.isWalkScreenVisible = false
            UIApplication.shared.isIdleTimerDisabled = false
            tracker.stop()
            ringer.stop()
        }
        .onChange(of: tracker.metersWalked) { _, meters in
            ringer.noteProgress()
            if meters - lastExtendedAtMeters >= WalkAlarmController.backupExtendStepMeters {
                lastExtendedAtMeters = meters
                Task { await controller.walkProgressed() }
            }
        }
        .onChange(of: tracker.status) { _, status in
            if status == .done {
                ringer.stop()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                controller.completeWalk()
            }
        }
    }

    /// GPS signal strength, like a cell-signal indicator.
    private var signalBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "cellularbars", variableValue: Double(tracker.signalLevel) / 6)
            Text(tracker.currentAccuracy.map { "GPS ±\(Int($0)) m" } ?? "GPS ±···")
                .font(.caption.monospacedDigit())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
    }

    private var statusMessage: String {
        switch tracker.status {
        case .idle, .needsPermission:
            return "Allow location access so the app can measure your walk."
        case .denied:
            return "Location access is off, so the walk can't be measured. Turn it on in Settings > Apps > Alarmee sample > Location."
        case .reducedAccuracy:
            return "Precise location is off. Allow precise location so the walk can be measured."
        case .searching:
            return "Waiting for a precise GPS fix. Move toward a window or outside."
        case .walking:
            if let accuracy = tracker.currentAccuracy, accuracy > WalkTracker.maxAcceptedAccuracy {
                return "GPS signal is weak. Keep moving toward a window or outside."
            }
            return "Keep going. Small movements and GPS drift don't count."
        case .done:
            return "Done!"
        }
    }
}

// MARK: - Done

struct WakeUpDoneView: View {
    @ObservedObject var controller: WalkAlarmController

    var body: some View {
        ZStack {
            LinearGradient(colors: [.orange, .yellow], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 24) {
                Spacer()
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 110))
                    .foregroundStyle(.white)
                    .symbolEffect(.pulse)
                Text("Good Morning :)")
                    .font(.system(size: 44, weight: .heavy, design: .rounded))
                    .multilineTextAlignment(.center)
                Text("Alarm off. Do not get back into bed. :)")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Spacer()
                Button {
                    controller.dismissWakeUpMessage()
                } label: {
                    Text("I'm up").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.white)
                .foregroundStyle(.orange)
            }
            .foregroundStyle(.white)
            .padding(32)
        }
    }
}

/// Hosts the ringer's (hidden) system volume control, so it can turn the volume up while ringing.
struct VolumeControlView: UIViewRepresentable {
    let volumeView: MPVolumeView

    func makeUIView(context: Context) -> MPVolumeView { volumeView }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
