#if os(Windows)
import D65Agent
import D65Desktop
import D65Display

// MARK: Page

/// The flyout's page: each display's correction and its DDC/CI hardware controls.
extension FlyoutWindow {
    private static func base(_ row: Int) -> Int32 {
        1_000 + Int32(row) * 10
    }

    func makePage() -> PageView.Page {
        var rows: [PageView.Row] = []
        let displays = agent.rows
        for (index, row) in displays.enumerated() {
            rows += displayRows(row, base: Self.base(index))
        }
        if displays.isEmpty {
            rows.append(.text("No displays", .secondary))
        }
        return PageView.Page(
            rows: rows,
            buttons: [PageView.Button(id: Self.calibrate, title: "Calibrate Display…", isDefault: true)],
        )
    }

    /// One display's rows, its ids from `base`: its name and state, its correction switch, and for an
    /// external display its monitor controls.
    private func displayRows(_ row: DisplayStatus, base: Int32) -> [PageView.Row] {
        var rows: [PageView.Row] = []
        rows.append(.text(row.display.name, .strong))
        rows.append(.text(row.statusLine, row.error != nil ? .warning : .secondary))
        if let note = row.note {
            rows.append(.text(note, .warning))
        }
        if row.correction != nil {
            rows.append(.check(
                id: base,
                title: "Correction on",
                checked: row.hold == .held || row.hold == .previewing,
                enabled: row.hold != .previewing,
            ))
        }
        guard !row.display.isBuiltin else {
            return rows
        }
        if agent.controlsPaused {
            rows.append(.text("Monitor controls pause during calibration.", .secondary))
            return rows
        }
        return rows + hardwareRows(agent.hardwareControls[row.id], base: base)
    }

    /// A display's DDC/CI controls as sliders (or what stands in for them while they are read, or when
    /// none answered), then the last message about them.
    private func hardwareRows(_ state: CorrectionAgent.HardwareControls?, base: Int32) -> [PageView.Row] {
        var rows: [PageView.Row] = []
        if state == nil || (state?.loading == true && state?.values.isEmpty == true) {
            rows.append(.text("Reading monitor controls…", .secondary))
        } else if let state, state.values.isEmpty {
            rows.append(.text("No monitor controls answered. Enable DDC/CI in the monitor’s menu.", .secondary))
        } else if let state {
            for (offset, control) in MonitorAdjustment.allCases.enumerated() {
                guard let value = state.values[control] else {
                    continue
                }
                rows.append(.slider(PageView.Slider(
                    id: base + 1 + Int32(offset),
                    label: control.title,
                    maximum: Int(value.maximum),
                    position: Int(value.current),
                    enabled: !state.writing,
                )))
            }
        }
        if let message = state?.message {
            rows.append(.text(message, .warning))
        }
        return rows
    }
}
#endif
