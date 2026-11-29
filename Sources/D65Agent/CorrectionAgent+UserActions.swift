public extension CorrectionAgent {
    /// Turn a display's held correction off or back on. Off shows the original table and keeps the
    /// stored correction. The choice isn't saved: after a relaunch the correction is held again.
    func setEnabled(_ enabled: Bool, for identity: String) {
        guard let entry = holds[identity] else {
            refresh()
            return
        }
        do {
            try entry.hold.setPaused(!enabled)
            if enabled {
                userPaused.remove(identity)
            } else {
                userPaused.insert(identity)
            }
            log(.notice, .correction, "correction on \(name(of: identity)) turned \(enabled ? "on" : "off")")
            setError(nil, for: identity)
        } catch { setError("Couldn’t change the correction: \(error)", for: identity) }
        refresh()
    }

    /// Show the original table while comparing, without changing the stored state.
    func compare(original: Bool, identity: String) {
        try? holds[identity]?.hold.showOriginal(original)
    }

    /// Restore the display's original table and delete every correction stored for it.
    func removeCorrection(for identity: String) {
        let name = name(of: identity)
        try? holds[identity]?.hold.release()
        holds[identity] = nil
        userPaused.remove(identity)
        do {
            try store.remove(displayIdentity: identity)
            log(.notice, .correction, "removed the stored correction for \(name)")
        } catch {
            log(.error, .store, "couldn’t remove the correction for \(name): \(String(describing: error))")
        }
        refresh()
    }

    /// Reset the system colour tables, for the one state where D65 can't vouch for the display.
    func resetDisplayColours() {
        log(
            .notice,
            .correction,
            "resetting the system colour tables on every display; releasing \(holds.count) hold(s)",
        )
        for entry in holds.values {
            try? entry.hold.release()
        }
        holds.removeAll()
        platform.resetSystemColours()
        for index in rows.indices {
            rows[index].error = nil
        }
        refresh()
    }
}
