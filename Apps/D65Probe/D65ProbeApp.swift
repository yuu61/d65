import D65Core
import D65Link
import D65ProbeSupport
import SwiftUI

/// Same visual language as the Mac: neutral surfaces, one accent, the ring-and-dot mark.
enum ProbeTheme {
    static let accent = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.55, green: 0.71, blue: 0.93, alpha: 1) : UIColor(
                red: 0.12,
                green: 0.34,
                blue: 0.66,
                alpha: 1,
            )
    })
    static let success = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.42, green: 0.78, blue: 0.56, alpha: 1) : UIColor(
                red: 0.17,
                green: 0.48,
                blue: 0.29,
                alpha: 1,
            )
    })
    static let warn = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.89, green: 0.66, blue: 0.28, alpha: 1) : UIColor(
                red: 0.60,
                green: 0.36,
                blue: 0.0,
                alpha: 1,
            )
    })
}

/// The same motion vocabulary as the Mac app and the guide: a 700 ms (.32, .72, 0, 1) ease for a
/// discrete change, nothing under Reduce Motion.
enum Motion {
    static func change(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.32, 0.72, 0, 1, duration: 0.7)
    }
}

@main
struct D65ProbeApp: App {
    @StateObject private var model = ProbeModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ProbeView(model: model)
                .onAppear { launch() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        model.didBecomeActive()
                    } else {
                        model.didLeaveForeground()
                    }
                    if phase == .background {
                        model.didEnterBackground()
                    }
                }
                .onDisappear { model.stop() }
                #if DEBUG
                .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("-light") ? .light : nil)
                #endif
        }
    }

    /// Runs when the window appears. In a Debug build, launch arguments can start a recording and run a
    /// showcase, a check or the demo in place of a session; otherwise the first run shows the guide and
    /// later runs start the link.
    private func launch() {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        // Showcase, demo, recording and haptic-check runs never call start(), which is what
        // normally holds the screen on; keep it on so a capture or test isn't cut by auto-lock.
        if
            arguments
                .contains(where: { argument in
                    ["-showcase", "-demo", "-record", "-hapticCheck", "-sensorCheck"].contains(argument)
                })
        {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        if let index = arguments.firstIndex(of: "-showcase"), index + 1 < arguments.count {
            model.showcase(arguments[index + 1])
            return
        }
        if arguments.contains("-hapticCheck") {
            model.hapticCheck()
            return
        }
        #if !targetEnvironment(simulator)
        if arguments.contains("-sensorCheck") {
            SensorCheck.run(seconds: 8)
            return
        }
        #endif
        if
            let index = arguments.firstIndex(of: "-record"), index + 2 < arguments.count,
            let seconds = Double(arguments[index + 1])
        {
            DemoRecorder.start(seconds: seconds, name: arguments[index + 2], width: 360, fps: 24)
        }
        if let index = arguments.firstIndex(of: "-demo") {
            let part = index + 1 < arguments.count ? arguments[index + 1] : ""
            model.startDemo(guide: part != "session", session: part != "guide")
            return
        }
        #endif
        if ProbeModel.hasSeenGuide {
            model.start()
        } else {
            model.showingGuide = true
        }
    }
}
