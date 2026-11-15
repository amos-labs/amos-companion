import SwiftUI
import AVFoundation

@main
struct AMOSMeetingCompanionApp: App {
    @State private var model = CompanionModel()
    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in
                    guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                          raw == AVAudioSession.InterruptionType.began.rawValue else { return }
                    model.conversation.handleInterruption()
                    if model.session.isOpen, model.session.capture != .paused { model.systemInterruption() }
                }
                .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in model.checkDeviceHealth() }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in model.checkDeviceHealth() }
                .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in model.checkDeviceHealth() }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { notification in
                    let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    if raw == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue ||
                        raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                        model.conversation.handleInterruption()
                        model.routeChanged()
                    }
                }
                .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true }
        }
    }
}
