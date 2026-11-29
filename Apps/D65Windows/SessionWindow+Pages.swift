#if os(Windows)
import D65Calibration
import D65Core
import D65Desktop
import D65Display
import Foundation

/// The page the session window shows for each step of the flow, and what Esc does on it.
extension SessionWindow {
    private typealias Row = PageView.Row
    private typealias Button = PageView.Button
    /// A step's page and what Esc does on it.
    private typealias StepPage = (page: PageView.Page, escape: Control?)

    private static func cct(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 1_000 else {
            return "–"
        }
        return "≈\(Int((value / 10).rounded()) * 10) K"
    }

    func makePage() -> (page: PageView.Page, escape: Control?) {
        let header: [Row] = [.text("Step \(flow.step.rawValue + 1) of 5 · \(flow.step.title)", .secondary)]
        switch flow.step {
        case .prepare:
            return preparePage(header)

        case .connect:
            return connectPage(header)

        case .place:
            return placePage(header)

        case .measure:
            return measurePage(header)

        case .review:
            return reviewPage(header)
        }
    }

    private func button(_ control: Control, _ title: String, isDefault: Bool = false, enabled: Bool = true) -> Button {
        Button(id: control.rawValue, title: title, isDefault: isDefault, enabled: enabled)
    }

    private func preparePage(_ header: [Row]) -> StepPage {
        var rows = header
        rows.append(.heading("Calibrate a display"))
        let names = flow.displays.map { display in
            "\(display.name) — \(display.width) × \(display.height) · \(Int(display.refreshRate.rounded())) Hz"
                + (display.isBuiltin ? " · built-in" : "")
        }
        rows.append(.picker(
            id: Control.display.rawValue,
            label: "Display",
            items: names,
            selected: flow.displays.firstIndex { $0.id == flow.selectedID },
        ))
        rows.append(.text("Monitor controls: \(flow.monitorSettingsText). Takes about 40 seconds.", .secondary))
        rows.append(.text(
            "Dim the room. Strong ambient light makes the blue patch unmeasurable. Leave contrast and the picture "
                + "preset as they are: D65 records them, and changing either later makes the correction stale. "
                + "You’ll press the iPhone face-down against the screen, inside an outline.",
            .primary,
        ))
        rows.append(.picker(
            id: Control.metric.rawValue,
            label: "Colour difference",
            items: ["CIEDE2000", "CAM16-UCS"],
            selected: flow.metric == .ciede2000 ? 0 : 1,
        ))
        rows.append(.text(flow.metricExplanation, .secondary))
        rows += whiteTargetRows()
        rows.append(.check(
            id: Control.measureOnly.rawValue,
            title: "Measure only, without correcting",
            checked: flow.measureOnly,
            enabled: true,
        ))
        if let notice = flow.notice {
            rows.append(.text(notice, .warning))
        }
        let buttons = [
            button(.cancel, "Cancel"),
            button(.next, "Continue", isDefault: true, enabled: flow.selected != nil && flow.whiteTarget != nil),
        ]
        let hint = "Built-in displays are listed but not suggested"
        return (PageView.Page(rows: rows, buttons: buttons, hint: hint), .cancel)
    }

    /// The white target on the Prepare page: the observer it is for, the primary spectra an observer
    /// other than the CIE 1931 2° one needs, and what the choice means.
    private func whiteTargetRows() -> [Row] {
        var rows: [Row] = []
        rows.append(.picker(
            id: Control.viewer.rawValue,
            label: "White target",
            items: Observer.allCases.map { "D65 for \($0.rawValue)" },
            selected: Observer.allCases.firstIndex(of: flow.viewer),
        ))
        if flow.viewer != .cie1931TwoDegree {
            rows.append(.text(flow.spectraText, .secondary))
            rows.append(.link(id: Control.importSpectra.rawValue, title: "Import Spectra…"))
            if
                flow
                    .spectra != nil
            {
                rows.append(.link(id: Control.removeSpectra.rawValue, title: "Remove Spectra"))
            }
        }
        if let explanation = flow.whiteTargetExplanation {
            rows.append(.text(explanation.text, explanation.isWarning ? .warning : .secondary))
        }
        return rows
    }

    private func connectPage(_ header: [Row]) -> StepPage {
        var rows = header
        rows.append(.heading("Open D65 Probe on your iPhone"))
        rows.append(.text(
            "This PC is advertising on the local network as “D65”. The iPhone connects as soon as the app is open.",
            .secondary,
        ))
        rows.append(.text("Waiting for the probe…", .primary))
        if let since = flow.waitingSince, Date().timeIntervalSince(since) > 15 {
            rows.append(.text(
                "Still looking. Check these:\n"
                    + "• D65 Probe is open and in the foreground on the iPhone.\n"
                    + "• Both devices are on the same Wi-Fi network.\n"
                    + "• On the iPhone, Settings → Privacy & Security → Local Network allows D65 Probe.\n"
                    + "• On this PC, Windows Defender Firewall allows D65 on private networks.",
                .primary,
            ))
        }
        if let notice = flow.notice {
            rows.append(.text(notice, .warning))
        }
        return (
            PageView
                .Page(rows: rows, buttons: [button(.back, "Back")], hint: "Connects on its own when the app opens"),
            .back,
        )
    }

    private func placePage(_ header: [Row]) -> StepPage {
        var rows = header
        rows.append(.heading("Place the phone on the outline"))
        rows.append(.text(
            "Press the front of the iPhone flat against \(flow.selected?.name ?? "the display"), inside the "
                + "outline, top edge up. Measuring starts when the readings settle.",
            .secondary,
        ))
        let probe = flow.probe.map { "\($0.model) · \($0.build)" } ?? "–"
        let reading = flow.placement.luminance.map { String(format: "Y %.1f", $0) } ?? "No reading yet"
        rows.append(.text("Probe: \(probe)    Reading: \(reading)", .primary))
        if let alignment = flow.placement.alignment {
            rows.append(.text(alignment.summary, .primary))
        }
        rows.append(.progress(flow.placement.steadyFraction))
        rows.append(.text(flow.placementText, .secondary))
        if let notice = flow.notice {
            rows.append(.text(notice, .warning))
        }
        let blocked = flow.placement.alignment?.blocksColourSampling == true
        let buttons = [button(.back, "Back"), button(.startNow, "Start Now", isDefault: true, enabled: !blocked)]
        let hint = blocked ? "Finish depth alignment on the iPhone" : "Return starts now · Esc goes back"
        return (PageView.Page(rows: rows, buttons: buttons, hint: hint), .back)
    }

    private func measurePage(_ header: [Row]) -> StepPage {
        var rows = header
        rows.append(.heading(flow.measureTitle))
        rows.append(.progress(Double(min(flow.patchIndex, flow.patchCount)) / Double(max(flow.patchCount, 1))))
        for pass in flow.passes {
            let white = Self.cct(pass.measured.chromaticity?.correlatedColorTemperature())
            let deltaE = String(format: "%.2f", pass.deltaE)
            rows.append(.text("Pass \(pass.number) · white \(white) · \(flow.metric.label) \(deltaE)", .primary))
        }
        if let pass = flow.verifyingPass {
            rows.append(.text("Pass \(pass) · measuring white…", .secondary))
        }
        rows.append(.text(flow.measureFootnote, .secondary))
        return (
            PageView
                .Page(
                    rows: rows,
                    buttons: [button(.cancel, "Cancel")],
                    hint: "Esc cancels and restores the display",
                ),
            .cancel,
        )
    }

    private func reviewPage(_ header: [Row]) -> StepPage {
        guard let summary = flow.summary, let record = flow.record else {
            return (PageView.Page(rows: header, buttons: [button(.done, "Done", isDefault: true)]), .done)
        }
        var rows = header + reviewRows(summary, record)
        if summary.tone == .critical {
            let reset = button(.resetColours, "Reset Display Colours", isDefault: true)
            return (PageView.Page(rows: rows, buttons: [reset]), nil)
        }
        if summary.canKeep {
            rows.append(.check(
                id: Control.compare.rawValue,
                title: "Show the original",
                checked: flow.comparing,
                enabled: true,
            ))
            let choices = [button(.discard, "Discard"), button(.keep, "Keep Correction", isDefault: true)]
            let hint = "Tick “Show the original” to compare"
            return (PageView.Page(rows: rows, buttons: choices, hint: hint), .discard)
        }
        var buttons: [Button] = []
        if summary.canRetry {
            buttons.append(button(.tryAgain, "Try Again"))
        }
        buttons.append(button(.done, "Done", isDefault: true))
        return (PageView.Page(rows: rows, buttons: buttons), .done)
    }

    /// What the session found, on the Review page: its outcome, the white error before and after,
    /// the change the best pass makes, and the record it was saved to.
    private func reviewRows(_ summary: SessionSummary, _ record: ExperimentRecord) -> [Row] {
        var rows: [Row] = []
        rows.append(.heading(summary.title))
        rows.append(.text(flow.reviewDetail ?? summary.detail, summary.tone == .critical ? .warning : .primary))
        if let saveError = flow.saveError {
            rows.append(.text("The session record couldn’t be saved: \(saveError)", .warning))
        }
        let viewer = record.viewerObserver.map { " (\($0.rawValue))" } ?? ""
        let unit = "\(record.configuration.metric.label) to D65\(viewer)"
        if record.bestGains?.isIdentity == false {
            rows.append(.text(
                "\(unit): \(StatusText.deltaE(record.baselineDeltaE)) → \(StatusText.deltaE(record.bestDeltaE))",
                .primary,
            ))
        } else {
            rows.append(.text("\(unit): \(StatusText.deltaE(record.baselineDeltaE))", .primary))
        }
        if let gains = record.bestGains, !gains.isIdentity {
            let change = String(
                format: "Brightness %+.0f %% · gains R %.3f G %.3f B %.3f",
                (gains.luminanceScale - 1) * 100,
                gains.r,
                gains.g,
                gains.b,
            )
            rows.append(.text(change, .secondary))
        }
        if let suggestion = summary.suggestion {
            rows.append(.text(suggestion, .primary))
        }
        rows.append(.text(
            "Measured in this session with the phone in place. Record: \(record.id.uuidString.prefix(8))….json",
            .secondary,
        ))
        return rows
    }
}
#endif
