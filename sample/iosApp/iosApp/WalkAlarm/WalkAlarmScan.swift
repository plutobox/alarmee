//
//  WalkAlarmScan.swift
//  iosApp
//
//  "Scan QR code": an alternative to walking a GPS distance. The app makes one unique QR code.
//  You print it and put it somewhere away from bed (e.g. on the fridge downstairs).
//  An alarm set to "Scan QR code" only stops when that exact code is scanned.
//

import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import VisionKit

// MARK: - Ringing: scan to turn off

struct ScanView: View {
    @ObservedObject var controller: WalkAlarmController
    @StateObject private var ringer = WalkAlarmRinger()
    /// nil while we haven't asked yet.
    @State private var cameraAllowed: Bool?
    @State private var wrongCode = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black

                if cameraAllowed == true, DataScannerViewController.isSupported {
                    QRScannerView { code in handle(code) }
                    RoundedRectangle(cornerRadius: 24)
                        .stroke(.white.opacity(0.85), lineWidth: 4)
                        .frame(width: 240, height: 240)
                        .allowsHitTesting(false)
                } else if cameraAllowed == true {
                    Text("This iPhone can't scan codes with the camera. Set your alarms to Walk instead.")
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding()
                } else if cameraAllowed == false {
                    VStack(spacing: 16) {
                        Text("Camera access is off, so the code can't be scanned.")
                            .multilineTextAlignment(.center)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }
                    .foregroundStyle(.white)
                    .padding()
                }
            }
            .frame(maxHeight: .infinity)

            VStack(spacing: 16) {
                RingerBanner(state: ringer.state, noProgressText: "Not scanned yet. Go scan your code!")

                Text(wrongCode ? "That's not your alarm's code. Scan the one the app made." : "Go to where you put your QR code and scan it.")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(wrongCode ? .red : .primary)
                    .multilineTextAlignment(.center)

                Text("The alarm goes quiet while you're moving. It rings again if you stop, and nonstop if you haven't scanned within \(Int(WalkAlarmRinger.scanGrace / 60)) minutes.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        }
        .background(VolumeControlView(volumeView: ringer.volumeView).frame(width: 1, height: 1).opacity(0.01))
        .onAppear {
            controller.isWalkScreenVisible = true
            UIApplication.shared.isIdleTimerDisabled = true
            ringer.start(progressGrace: WalkAlarmRinger.scanGrace)
            Task { await controller.walkScreenOpened() }
            Task { await requestCamera() }
        }
        .onDisappear {
            controller.isWalkScreenVisible = false
            UIApplication.shared.isIdleTimerDisabled = false
            ringer.stop()
        }
    }

    private func handle(_ code: String) {
        if code == controller.scanCode {
            ringer.stop()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            controller.codeScanned(code)
        } else {
            wrongCode = true
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func requestCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraAllowed = true
        case .notDetermined:
            cameraAllowed = await AVCaptureDevice.requestAccess(for: .video)
        default:
            cameraAllowed = false
        }
    }
}

/// Live camera that reports every QR code it sees.
struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCode: onCode)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onCode = onCode
        if !scanner.isScanning {
            try? scanner.startScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onCode: (String) -> Void

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let payload = barcode.payloadStringValue {
                    onCode(payload)
                }
            }
        }
    }
}

// MARK: - Setup: your QR code

struct ScanCodeView: View {
    @ObservedObject var controller: WalkAlarmController
    @State private var printable: UIImage?
    @State private var confirmNewCode = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("Print this code and stick it somewhere away from your bed, like the fridge downstairs. Alarms set to **Scan QR code** only stop when you scan it.")
                    .multilineTextAlignment(.center)

                if let printable {
                    Image(uiImage: printable)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(maxWidth: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(radius: 4)

                    ShareLink(
                        item: Image(uiImage: printable),
                        preview: SharePreview("Walk Alarm QR code", image: Image(uiImage: printable))
                    ) {
                        Label("Print or save", systemImage: "printer")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(.orange)
                }

                Text("Keep a spare copy somewhere other than your bedroom, e.g. emailed to yourself or printed twice. If the code is lost while an alarm is ringing, nothing else turns that alarm off.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button("Make a new code", role: .destructive) {
                    confirmNewCode = true
                }
                .padding(.top, 8)
            }
            .padding(24)
        }
        .navigationTitle("Your QR code")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Make a new code?", isPresented: $confirmNewCode, titleVisibility: .visible) {
            Button("Make new code", role: .destructive) {
                controller.makeNewScanCode()
                render()
            }
        } message: {
            Text("The code you printed will stop working. You'll need to print the new one.")
        }
        .onAppear(perform: render)
    }

    private func render() {
        let renderer = ImageRenderer(content: PrintableScanCode(code: controller.scanCode))
        renderer.scale = 3
        printable = renderer.uiImage
    }
}

/// The printed page: the QR code with a caption.
struct PrintableScanCode: View {
    let code: String

    var body: some View {
        VStack(spacing: 16) {
            if let image = QRCodeImage.make(from: code) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 300, height: 300)
            }
            Text("Walk Alarm")
                .font(.title.bold())
            Text("Scan this to turn off the alarm.")
                .font(.headline)
        }
        .padding(40)
        .foregroundStyle(.black)
        .background(.white)
    }
}

enum QRCodeImage {
    static func make(from text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - Shared

/// Shows why the alarm is ringing, or that it's quiet because you're moving.
struct RingerBanner: View {
    let state: WalkAlarmRinger.State
    /// Shown when it rings because there's been no progress (no distance / no scan).
    let noProgressText: String

    var body: some View {
        let icon: String
        let text: String
        let color: Color
        switch state {
        case .ringingNoProgress:
            (icon, text, color) = ("bell.and.waves.left.and.right.fill", noProgressText, .red)
        case .ringingStill:
            (icon, text, color) = ("bell.and.waves.left.and.right.fill", "Get up!", .red)
        case .quiet:
            (icon, text, color) = ("figure.walk", "Quiet while you move", .green)
        case .stopped:
            (icon, text, color) = ("figure.walk", "Get up!", .orange)
        }
        return Label(text, systemImage: icon)
            .font(.title2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(color, in: RoundedRectangle(cornerRadius: 14))
            .animation(.easeInOut, value: state)
    }
}
