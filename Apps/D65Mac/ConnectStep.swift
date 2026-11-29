import SwiftUI

struct ConnectStep: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        Text("Open D65 Probe on your iPhone").font(.title2.weight(.semibold))
        Text("Your Mac is advertising on the local network as “D65”. The iPhone connects as soon as the app is open.")
            .foregroundStyle(.secondary)
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Waiting for the probe…")
        }
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let since = model.waitingSince, context.date.timeIntervalSince(since) > 15 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Still looking. Check these on the iPhone:").font(.headline)
                    Guide("D65 Probe is open and in the foreground.")
                    Guide("Both devices are on the same Wi-Fi network.")
                    Guide("Settings → Privacy & Security → Local Network allows D65 Probe.")
                    Guide(
                        "If the app won’t open, its 7-day development signature has expired. Run it again from Xcode.",
                    )
                }
                .card()
            }
        }
    }
}
