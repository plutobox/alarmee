//
//  WalkAlarmRinger.swift
//  iosApp
//
//  Rings inside the app while the walk screen is open:
//  - quiet while the phone feels you moving (accelerometer),
//  - rings again once you've been still for `stillGrace` seconds,
//  - rings again, even while you're moving, if there's been no progress for a while:
//    walking: no distance gained for `walkProgressGrace` seconds (e.g. shaking the phone
//    in bed, or pacing on the spot); scanning: no scan within `scanGrace` seconds.
//
//  The sound plays through silent mode and keeps going with the screen locked
//  (the "audio" background mode). While ringing, it turns the volume all the way up
//  through a hidden system volume control (MPVolumeView). Apple doesn't document that
//  trick and may reject it in App Store review; it's fine for an app you install yourself.
//

import AVFoundation
import AudioToolbox
import CoreMotion
import Foundation
import MediaPlayer
import UIKit

final class WalkAlarmRinger: ObservableObject {

    enum State: Equatable {
        /// Ringing because the phone has been still.
        case ringingStill
        /// Ringing because the walk hasn't gained distance recently (or no scan in time).
        case ringingNoProgress
        /// Quiet: you're moving and making progress.
        case quiet
        case stopped
    }

    /// Quiet for this many seconds after the last movement.
    static let stillGrace: TimeInterval = 8
    /// Walking: rings again if no distance was gained for this many seconds.
    static let walkProgressGrace: TimeInterval = 90
    /// Scanning: rings nonstop if the code isn't scanned within this many seconds.
    static let scanGrace: TimeInterval = 120
    /// Acceleration (in g, gravity removed) that counts as "the phone is moving".
    static let movementThreshold: Double = 0.08

    @Published private(set) var state: State = .stopped

    /// Must be placed in the view hierarchy (hidden) for the volume trick to work.
    let volumeView = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 1, height: 1))

    var isRinging: Bool { state == .ringingStill || state == .ringingNoProgress }

    private let motion = CMMotionManager()
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var lastMovedAt = Date.distantPast
    private var lastProgressAt = Date()
    private var vibrationTick = 0
    private var progressGrace = WalkAlarmRinger.walkProgressGrace

    /// - Parameter progressGrace: how long without progress (see `noteProgress()`) before it rings
    ///   even while you're moving.
    func start(progressGrace: TimeInterval = WalkAlarmRinger.walkProgressGrace) {
        self.progressGrace = progressGrace
        lastMovedAt = .distantPast
        lastProgressAt = Date()
        setUpAudio()
        startMotionUpdates()

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.update()
        }
        update()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        motion.stopDeviceMotionUpdates()
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .stopped
    }

    /// Call whenever the walked distance increases.
    func noteProgress() {
        lastProgressAt = Date()
    }

    // MARK: - Private

    private func update() {
        let now = Date()
        let newState: State
        if now.timeIntervalSince(lastProgressAt) > progressGrace {
            newState = .ringingNoProgress
        } else if now.timeIntervalSince(lastMovedAt) > Self.stillGrace {
            newState = .ringingStill
        } else {
            newState = .quiet
        }

        if newState != state {
            state = newState
        }

        if isRinging {
            forceMaxVolume()
            if player?.isPlaying != true { player?.play() }
            // Vibrate every 2 seconds too, in case the volume is down.
            vibrationTick += 1
            if vibrationTick % 4 == 1 {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            }
        } else {
            player?.pause()
            vibrationTick = 0
        }
    }

    private func forceMaxVolume() {
        guard AVAudioSession.sharedInstance().outputVolume < 0.99 else { return }
        let slider = volumeView.subviews.compactMap { $0 as? UISlider }.first
        slider?.setValue(1, animated: false)
        slider?.sendActions(for: .valueChanged)
    }

    private func setUpAudio() {
        let session = AVAudioSession.sharedInstance()
        // .playback ignores the silent switch.
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)

        guard player == nil,
              let url = Bundle.main.url(forResource: "walk_alarm", withExtension: "wav") else { return }
        player = try? AVAudioPlayer(contentsOf: url)
        player?.numberOfLoops = -1
        player?.volume = 1
        player?.prepareToPlay()
    }

    private func startMotionUpdates() {
        guard motion.isDeviceMotionAvailable else { return } // Treated as always still: it rings.
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let self, let a = data?.userAcceleration else { return }
            let magnitude = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            if magnitude > Self.movementThreshold {
                self.lastMovedAt = Date()
            }
        }
    }
}
