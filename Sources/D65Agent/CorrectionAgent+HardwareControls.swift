import D65Display

public extension CorrectionAgent {
    /// Read the display's DDC/CI controls into `hardwareControls`. It does nothing for a built-in
    /// display, while the controls are paused, or while that display is already being read or
    /// written. A result that arrives after `controlGeneration` has changed is dropped.
    func loadHardwareControls(for display: DisplayInfo) async {
        guard
            !display.isBuiltin, !controlsPaused,
            hardwareControls[display.identity]?.loading != true,
            hardwareControls[display.identity]?.writing != true
        else {
            return
        }
        let generation = controlGeneration
        hardwareControls[display.identity, default: HardwareControls()].loading = true
        let values = await platform.readAdjustments(displayID: display.id, identity: display.identity)
        guard
            generation == controlGeneration, !controlsPaused,
            rows.contains(where: { $0.display == display })
        else {
            return
        }
        if values.isEmpty {
            log(.info, .ddc, "no DDC/CI controls answered on \(display.name)")
        } else {
            let readout = values.sorted { $0.key.title < $1.key.title }
                .map { "\($0.key.title) \($0.value.current)/\($0.value.maximum)" }
                .joined(separator: ", ")
            log(.info, .ddc, "read \(display.name): \(readout)")
        }
        hardwareControls[display.identity] = HardwareControls(values: values)
    }

    /// Write one control and keep what the monitor reports afterwards; when the write fails, the
    /// display's `HardwareControls.message` says why. The control must have been loaded first, and
    /// nothing is written while the controls are paused or another read or write is running.
    func adjust(_ control: MonitorAdjustment, to value: UInt16, for display: DisplayInfo) async {
        guard
            holdsDisplays, !controlsPaused,
            var state = hardwareControls[display.identity], !state.writing, !state.loading,
            let previous = state.values[control]
        else {
            return
        }
        let generation = controlGeneration
        state.writing = true
        state.message = nil
        hardwareControls[display.identity] = state
        do {
            let actual = try await platform.setAdjustment(
                control,
                value: value,
                maximum: previous.maximum,
                displayID: display.id,
                identity: display.identity,
            )
            state.values[control] = actual
            log(.notice, .ddc, """
            set \(control.title) on \(display.name) \
            to \(actual.current)/\(actual.maximum) (requested \(value))
            """)
        } catch {
            log(.error, .ddc, """
            \(control.title) write to \(value) on \(display.name) \
            failed: \(String(describing: error))
            """)
            recordFailedWrite(of: control, error: error, in: &state)
        }
        guard
            generation == controlGeneration, !controlsPaused,
            rows.contains(where: { $0.display == display })
        else {
            return
        }
        state.writing = false
        hardwareControls[display.identity] = state
        // Contrast is a guarded calibration setting; reflect the new verdict immediately.
        if control == .contrast {
            pollMonitorSettings()
        }
    }

    /// What a failed write leaves in `state`: the value the monitor reports, when the error carries
    /// one or makes the old one unknown, and the message that says why.
    private func recordFailedWrite(
        of control: MonitorAdjustment,
        error: any Error,
        in state: inout HardwareControls,
    ) {
        switch error {
        case let AdjustmentError.notAccepted(actual):
            state.values[control] = actual
            state.message = "The monitor did not accept the \(control.title.lowercased()) setting."

        case AdjustmentError.unverified:
            state.values[control] = nil
            state.message = "Couldn’t verify \(control.title.lowercased()). Refresh to read the monitor."

        default:
            state.message = "Couldn’t change \(control.title.lowercased()). "
                + "Check that DDC/CI is enabled in the monitor’s menu."
        }
    }
}
