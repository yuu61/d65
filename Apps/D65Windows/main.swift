#if os(Windows)
import D65WindowsRuntime
import Foundation
import WinSDK

MainActor.assumeIsolated {
    WindowsHost.prepare()
    guard TrayApp.claimSingleInstance() else { exit(0) }
    TrayApp.shared.start()
}
WindowsHost.runMessageLoop { TrayApp.shared.loopWaitMilliseconds }
#else
print("D65Windows is the Windows app. On macOS, D65Mac is built with Xcode (see project.yml).")
#endif
