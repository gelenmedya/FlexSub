#if LAYOUT_TEST
import AppKit

/// Development check (build with FLEXSUB_LAYOUT_TEST=1): opens the panel, walks through
/// every mode and sweeps the controls, and logs any change of the panel's window frame.
/// Settings are restored afterwards.
enum LayoutTest {
    static func run(popover: NSPopover, button: NSStatusBarButton, controller c: Controller) {
        let saved = c.settings
        var steps: [(String, () -> Void)] = [("open", {})]
        // Mode steps hold for 2.5 s so an outside screenshot can catch each page.
        for mode in [OutputMode.sub, .bose, .mac, .sub] {
            steps.append(("mode-\(mode.rawValue)", { c.settings.mode = mode }))
            for _ in 0..<9 { steps.append(("hold", {})) }
        }
        for v in stride(from: -80.0, through: 80, by: 7.5) { steps.append(("delay", { c.settings.delayMs = v })) }
        for v in stride(from: 60.0, through: 200, by: 20) { steps.append(("freq", { c.settings.freq = v })) }
        for v in [-24.0, -6, 0, 3] { steps.append(("gain", { c.settings.gainDb = v })) }
        steps.append(("follow-off", { c.settings.followVolume = false }))
        steps.append(("follow-on", { c.settings.followVolume = true }))
        steps.append(("test-click", { c.test = .click }))
        steps.append(("test-off", { c.test = .off }))
        steps.append(("restore", { c.settings = saved }))

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            var first: NSRect?
            var moves = 0
            for (i, step) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.25) {
                    step.1()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        guard let view = popover.contentViewController?.view, let frame = view.window?.frame else { return }
                        if first == nil { first = frame; log.notice("LAYOUT window \(view.window?.windowNumber ?? 0)") }
                        if frame != first { moves += 1; log.notice("LAYOUT moved at \(step.0, privacy: .public): \(NSStringFromRect(frame), privacy: .public)") }
                        if i == steps.count - 1 { log.notice("LAYOUT done: \(moves) moves, frame \(NSStringFromRect(frame), privacy: .public)") }
                    }
                }
            }
        }
    }
}
#endif
