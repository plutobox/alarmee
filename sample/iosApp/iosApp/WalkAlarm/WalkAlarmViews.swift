//
//  WalkAlarmViews.swift
//  iosApp
//

import MapKit
import SwiftUI
import UIKit

struct WalkAlarmRootView: View {
    @ObservedObject private var controller = WalkAlarmController.shared

    var body: some View {
        Group {
            if controller.walkPending {
                WalkView(controller: controller)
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

// MARK: - Setup

struct WalkAlarmSetupView: View {
    @ObservedObject var controller: WalkAlarmController
    @State private var showLibraryDemo = false
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Alarm") {
                    DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                    Toggle("Repeat every day", isOn: $controller.draft.repeatsDaily)
                }

                Section {
                    Stepper(value: $controller.draft.requiredMeters, in: 20...500, step: 10) {
                        Text("Walk \(Int(controller.draft.requiredMeters)) m")
                    }
                } header: {
                    Text("To turn it off")
                } footer: {
                    Text("There's no snooze. When the alarm rings, tap Start walking and walk at least this far with your phone (measured by GPS along the path you walk). While you walk it stays quiet as long as you keep moving. Tapping Stop only silences it for \(Int(WalkAlarmController.ringAgainDelay)) seconds.")
                }

                Section {
                    Button(controller.scheduled == nil ? "Turn alarm on" : "Save changes") {
                        run { await controller.saveAlarm() }
                    }
                    .disabled(isWorking || !controller.hasUnsavedChanges)

                    if controller.scheduled != nil {
                        Button("Turn alarm off", role: .destructive) {
                            controller.turnOff()
                        }
                    }
                } footer: {
                    Text(statusText)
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
            .navigationTitle("Walk Alarm")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Library demo") { showLibraryDemo = true }
                }
            }
            .sheet(isPresented: $showLibraryDemo) {
                ComposeView().ignoresSafeArea()
            }
        }
    }

    private var statusText: String {
        guard let scheduled = controller.scheduled else { return "The alarm is off." }
        let s = scheduled.settings
        let time = String(format: "%02d:%02d", s.hour, s.minute)
        let repeats = s.repeatsDaily ? "every day" : "once"
        let unsaved = controller.hasUnsavedChanges ? " You have unsaved changes." : ""
        return "Rings at \(time), \(repeats). Walk \(Int(s.requiredMeters)) m to turn it off.\(unsaved)"
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(from: DateComponents(hour: controller.draft.hour, minute: controller.draft.minute)) ?? Date()
            },
            set: { newValue in
                let components = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                controller.draft.hour = components.hour ?? 7
                controller.draft.minute = components.minute ?? 0
            }
        )
    }

    private func run(_ action: @escaping () async -> Void) {
        isWorking = true
        Task {
            await action()
            isWorking = false
        }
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
                ringerBanner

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

                Text("The alarm goes quiet while you're moving. It rings again if you stop, or if you haven't gained any distance for \(Int(WalkAlarmRinger.progressGrace)) seconds.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true // Keep the screen on while walking.
            lastExtendedAtMeters = 0
            tracker.start(requiredMeters: required)
            ringer.start()
            Task { await controller.walkScreenOpened() }
        }
        .onDisappear {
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

    /// Shows why the alarm is ringing, or that it's quiet because you're moving.
    private var ringerBanner: some View {
        let icon: String
        let text: String
        let color: Color
        switch ringer.state {
        case .ringingNoProgress:
            (icon, text, color) = ("bell.and.waves.left.and.right.fill", "No distance gained. Keep walking!", .red)
        case .ringingStill:
            (icon, text, color) = ("bell.and.waves.left.and.right.fill", "Get up and walk", .red)
        case .quiet:
            (icon, text, color) = ("figure.walk", "Quiet while you walk", .green)
        case .stopped:
            (icon, text, color) = ("figure.walk", "Get up and walk", .orange)
        }
        return Label(text, systemImage: icon)
            .font(.title2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(color, in: RoundedRectangle(cornerRadius: 14))
            .animation(.easeInOut, value: ringer.state)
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
