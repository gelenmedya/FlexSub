import AppKit
import Combine
import SwiftUI

let projectURL = URL(string: "https://github.com/gelenmedya/FlexSub")!
let sponsorURL = URL(string: "https://github.com/sponsors/gelenmedya")!
let coffeeURL = URL(string: "https://buymeacoffee.com/ozerguzel")!

enum Theme {
    static let amber = Color(red: 0.96, green: 0.55, blue: 0.13)       // #F58C21: the sub, same orange as the icon
    static let panelWidth: CGFloat = 360
    static let pageHeight: CGFloat = 342
    static let footerHeight: CGFloat = 40
    static let rowHeight: CGFloat = 24
    static let padding: CGFloat = 14
    static let gap: CGFloat = 12
    // Header 32 + picker 24 + page + footer, with three gaps and padding. Every part has a
    // fixed height, so the panel is the same size in every state and never moves.
    static let panelHeight: CGFloat = padding * 2 + 32 + 24 + pageHeight + footerHeight + gap * 3
}

@main
struct FlexSubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene { SwiftUI.Settings { EmptyView() } }
}

/// Status item + NSPopover with a constant content size.
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let controller = Controller()
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private var bag: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ n: Notification) {
        let host = NSHostingController(rootView: PanelView(c: controller))
        host.sizingOptions = []   // SwiftUI never resizes the popover
        popover.contentViewController = host
        popover.contentSize = NSSize(width: Theme.panelWidth, height: Theme.panelHeight)
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        controller.$subActive.combineLatest(controller.$status).receive(on: DispatchQueue.main).sink { [weak self] active, status in
            self?.item.button?.image = StatusIcon.image(active: active)
            self?.item.button?.appearsDisabled = status == .disconnected
        }.store(in: &bag)
        #if LAYOUT_TEST
        LayoutTest.run(popover: popover, button: item.button!, controller: controller)
        #endif
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverWillShow(_ n: Notification) { controller.metersVisible = true }
    func popoverDidClose(_ n: Notification) { controller.metersVisible = false; controller.test = .off; controller.bypass = false }

    func applicationWillTerminate(_ n: Notification) { controller.shutdown() }
}

/// Menu bar glyph: a woofer (ring + dust cap); while the sub plays, a bass ring around it.
/// Always 18×18 so the status item never changes width.
enum StatusIcon {
    static func image(active: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let c = NSPoint(x: 9, y: 9)
            func circle(_ r: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }
            NSColor.black.set()
            let surround = circle(active ? 5.6 : 6.6); surround.lineWidth = 1.6; surround.stroke()
            circle(active ? 2.0 : 2.3).fill()
            if active { let wave = circle(8.2); wave.lineWidth = 1.1; wave.stroke() }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "FlexSub"
        return img
    }
}

/// Standard About panel with the support scope and disclaimer.
func showAbout() {
    let text = """
    Turns a Bose SoundLink Flex (1st generation, firmware 1.0.20 only) into a subwoofer for your \
    MacBook's speakers.

    Disclaimer: FlexSub is a personal project, provided as is, without warranty of any kind. It uses \
    an undocumented USB audio mode that Bose does not support. Use it at your own risk; the authors \
    accept no responsibility for any damage to your speaker, your Mac or anything else.

    USB audio mode by bose-usb-bridge (MIT). Bose and SoundLink are trademarks of Bose Corporation; \
    FlexSub is not affiliated with or endorsed by Bose.
    """
    let credits = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
        .foregroundColor: NSColor.secondaryLabelColor,
    ])
    NSApp.activate(ignoringOtherApps: true)
    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
}

// MARK: - Panel

struct PanelView: View {
    @ObservedObject var c: Controller

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gap) {
            Header(c: c).frame(height: 32)
            Picker("Output", selection: $c.settings.mode) {
                Text("Subwoofer").tag(OutputMode.sub)
                Text("Speaker Only").tag(OutputMode.bose)
                Text("MacBook Only").tag(OutputMode.mac)
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(c.status != .ready)
            .frame(height: 24)

            page.frame(width: Theme.panelWidth - Theme.padding * 2, height: Theme.pageHeight, alignment: .top)

            Footer(c: c).frame(height: Theme.footerHeight)
        }
        .padding(Theme.padding)
        .frame(width: Theme.panelWidth, height: Theme.panelHeight, alignment: .top)
        .tint(Theme.amber)
    }

    @ViewBuilder private var page: some View {
        switch c.status {
        case .ready:
            switch c.settings.mode {
            case .sub: SubPage(c: c)
            case .bose: SpeakerPage(c: c)
            case .mac:
                EmptyState(symbol: "laptopcomputer", title: "MacBook speakers only",
                           text: "The speaker stays connected but silent. Switch back to Subwoofer any time.")
            }
        case .disconnected:
            EmptyState(symbol: "cable.connector", title: "Connect your SoundLink Flex",
                       text: "Use a USB-C data cable. FlexSub switches the speaker to USB audio and adds it under your MacBook speakers. Until then, your Mac's sound is untouched.")
        case .switching(let m):
            EmptyState(symbol: nil, title: m, text: "This takes a few seconds.")
        case .normalMode:
            EmptyState(symbol: "hifispeaker", title: "Speaker in normal mode",
                       text: c.settings.autoUSB ? "Bluetooth and the speaker's own controls work as usual."
                                                : "Automatic switching is off. Bluetooth works as usual.",
                       action: ("Use USB Audio", c.resume))
        case .failed(let m):
            EmptyState(symbol: "exclamationmark.triangle", title: "Couldn't connect", text: m,
                       action: ("Try Again", c.resume), tint: .red)
        }
    }
}

// MARK: - Pages

struct SubPage: View {
    @ObservedObject var c: Controller

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CrossoverGraph(c: c, meters: c.meters).frame(height: 104)
            SliderRow(label: "Sub level", value: $c.settings.gainDb, range: -24...12, step: 0.5, format: "%+.1f dB")
            SliderRow(label: "Crossover", value: $c.settings.freq, range: 60...200, step: 5, format: "%.0f Hz")
            SliderRow(label: "MacBook", value: $c.settings.macGainDb, range: -24...6, step: 0.5, format: "%+.1f dB")
            HStack(spacing: 8) {
                Toggle("Follow Mac volume", isOn: $c.settings.followVolume)
                    .help("The sub gets louder and quieter with the Mac volume, relative to the reference.")
                Spacer(minLength: 4)
                Text(referenceText).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Button("Set") { c.saveReferenceVolume() }.controlSize(.small).fixedSize()
                    .help("At the current Mac volume the sub plays at exactly the set sub level.")
            }
            .frame(height: Theme.rowHeight)
            Divider()
            HStack(spacing: 8) {
                Text("Alignment").fontWeight(.semibold)
                Spacer()
                Picker("Test sound", selection: $c.test) {
                    Text("Off").tag(TestSignal.off)
                    Text("Click").tag(TestSignal.click)
                    Text("Kick").tag(TestSignal.kick)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                .help("Click: hear one click when aligned. Kick: check the bass feels tight.")
            }
            .frame(height: Theme.rowHeight)
            HStack(spacing: 6) {
                Button { c.nudgeDelay(-0.5) } label: { StepIcon(name: "minus") }.controlSize(.small)
                    .help("Sub earlier by 0.5 ms")
                Slider(value: stepped($c.settings.delayMs, 0.5), in: -80...80).controlSize(.small)
                Button { c.nudgeDelay(0.5) } label: { StepIcon(name: "plus") }.controlSize(.small)
                    .help("Sub later by 0.5 ms")
                Value(String(format: "%+.1f ms", c.settings.delayMs))
            }
            .frame(height: Theme.rowHeight)
            HStack {
                Text("Double click? Move right if the sub is late, left if early.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Toggle("Invert", isOn: $c.settings.invert).controlSize(.small).fixedSize()
                    .help("Flip the sub's polarity. Use it if the bass gets thinner instead of fuller.")
            }
            .frame(height: Theme.rowHeight)
        }
    }

    private var referenceText: String {
        "Reference " + (c.settings.refMac.map { String(format: "%.0f%%", $0 * 100) } ?? "not set")
    }
}

struct SpeakerPage: View {
    @ObservedObject var c: Controller

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "hifispeaker.fill").font(.system(size: 26)).foregroundStyle(Theme.amber)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Everything plays on the speaker").font(.headline)
                    Text("The MacBook speakers stay silent.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 8)
            SliderRow(label: "Level", value: $c.settings.speakerGainDb, range: -36...0, step: 0.5, format: "%+.1f dB")
            Text("Your Mac's volume keys control the speaker. Its own + and – buttons set the maximum, so keep them where they're comfortable.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

struct EmptyState: View {
    let symbol: String?
    let title: String
    let text: String
    var action: (String, () -> Void)? = nil
    var tint: Color = .secondary

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if let symbol { Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(tint) }
                else { ProgressView().controlSize(.regular) }
            }
            .frame(height: 44)
            Text(title).font(.headline).multilineTextAlignment(.center).lineLimit(2)
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .lineLimit(5).frame(maxWidth: 280)
            if let action {
                Button(action.0, action: action.1).controlSize(.large).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Crossover graph

/// The sub (amber) and MacBook (grey) bands on a log frequency axis. Drag to set the
/// crossover (left/right) and the sub level (up/down). The sub band brightens with the bass.
struct CrossoverGraph: View {
    @ObservedObject var c: Controller
    @ObservedObject var meters: Meters
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let fMin = 20.0, fMax = 20000.0, dbTop = 15.0, dbBottom = -33.0

    var body: some View {
        GeometryReader { g in
            let size = g.size
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in draw(&ctx, size) }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in drag(v.location, size) })
                    .onHover { inside in if inside { NSCursor.crosshair.push() } else { NSCursor.pop() } }
                HStack(spacing: 10) {
                    Legend(color: Theme.amber, text: "Sub")
                    Legend(color: .secondary, text: "MacBook")
                }
                .padding(6)
                .allowsHitTesting(false)
                Button(action: {}) {
                    Text("Hold to compare").font(.caption2)
                }
                .buttonStyle(HoldButtonStyle(onPress: { c.bypass = $0 }))
                .help("Hold to hear the MacBook speakers without the sub.")
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.35)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .help("Drag the dot: left and right set the crossover, up and down set the sub level.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: "Crossover %.0f hertz, sub level %+.1f decibels", c.settings.freq, c.settings.gainDb))
    }

    private func x(_ f: Double, _ w: Double) -> Double { Darwin.log(f / fMin) / Darwin.log(fMax / fMin) * w }
    private func y(_ db: Double, _ h: Double) -> Double { (dbTop - db) / (dbTop - dbBottom) * h }

    private func subDb(_ f: Double) -> Double {
        let lp = 1 / (1 + pow(f / c.settings.freq, 4))                         // LR4 low-pass
        let r = pow(f / c.settings.hpf, 2), hp = r / sqrt(1 + r * r)            // subsonic high-pass
        return c.settings.gainDb + 20 * log10(max(lp * hp, 1e-6))
    }

    private func macDb(_ f: Double) -> Double {
        let r = pow(f / 180, 4)                                                 // illustrative small-speaker roll-off
        return c.settings.macGainDb + 20 * log10(max(r / sqrt(1 + r * r), 1e-6))
    }

    private func band(_ db: (Double) -> Double, _ size: CGSize) -> (fill: Path, line: Path) {
        var line = Path(), fill = Path()
        let w = size.width, h = size.height
        for i in 0...120 {
            let f = fMin * pow(fMax / fMin, Double(i) / 120)
            let p = CGPoint(x: x(f, w), y: min(y(db(f), h), h))
            if i == 0 { line.move(to: p); fill.move(to: CGPoint(x: p.x, y: h)); fill.addLine(to: p) }
            else { line.addLine(to: p); fill.addLine(to: p) }
        }
        fill.addLine(to: CGPoint(x: w, y: h)); fill.closeSubpath()
        return (fill, line)
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let w = size.width, h = size.height
        // Grid: 0 dB line and decade marks.
        var grid = Path()
        grid.move(to: CGPoint(x: 0, y: y(0, h))); grid.addLine(to: CGPoint(x: w, y: y(0, h)))
        for f in [100.0, 1000, 10000] { grid.move(to: CGPoint(x: x(f, w), y: 0)); grid.addLine(to: CGPoint(x: x(f, w), y: h)) }
        ctx.stroke(grid, with: .color(.secondary.opacity(0.18)), lineWidth: 0.5)
        for (f, label) in [(100.0, "100"), (1000, "1k"), (10000, "10k")] {
            ctx.draw(Text(label).font(.system(size: 9)).foregroundStyle(.tertiary),
                     at: CGPoint(x: x(f, w) + 3, y: h - 7), anchor: .leading)
        }

        let mac = band(macDb, size)
        ctx.fill(mac.fill, with: .color(.secondary.opacity(0.14)))
        ctx.stroke(mac.line, with: .color(.secondary.opacity(0.6)), lineWidth: 1.2)

        // The sub band glows with the live sub level.
        let level = reduceMotion ? 0.5 : min(max((meters.subDb + 48) / 48, 0), 1)
        let active = c.subActive && !c.bypass
        let sub = band(subDb, size)
        ctx.fill(sub.fill, with: .color(Theme.amber.opacity(active ? 0.18 + 0.42 * level : 0.12)))
        ctx.stroke(sub.line, with: .color(Theme.amber.opacity(active ? 1 : 0.5)), lineWidth: 1.8)

        // Handle at (crossover, level).
        let hx = x(c.settings.freq, w), hy = y(c.settings.gainDb, h)
        var guide = Path(); guide.move(to: CGPoint(x: hx, y: 0)); guide.addLine(to: CGPoint(x: hx, y: h))
        ctx.stroke(guide, with: .color(Theme.amber.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        let dot = Path(ellipseIn: CGRect(x: hx - 5, y: hy - 5, width: 10, height: 10))
        ctx.fill(dot, with: .color(Theme.amber))
        ctx.stroke(dot, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
    }

    private func drag(_ p: CGPoint, _ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let f = fMin * pow(fMax / fMin, Double(p.x / size.width))
        let db = dbTop - Double(p.y / size.height) * (dbTop - dbBottom)
        let freq = (min(max(f, 60), 200) / 5).rounded() * 5
        let gain = (min(max(db, -24), 12) * 2).rounded() / 2
        if freq != c.settings.freq { c.settings.freq = freq }
        if gain != c.settings.gainDb { c.settings.gainDb = gain }
    }
}

struct Legend: View {
    let color: Color, text: String
    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 10, height: 3)
            Text(text).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Reports press and release, for momentary A/B listening.
struct HoldButtonStyle: ButtonStyle {
    let onPress: (Bool) -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(configuration.isPressed ? Theme.amber.opacity(0.35) : Color.primary.opacity(0.08)))
            .onChange(of: configuration.isPressed) { _, pressed in onPress(pressed) }
    }
}

// MARK: - Chrome

struct Header: View {
    @ObservedObject var c: Controller

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                .padding(-2)
            VStack(alignment: .leading, spacing: 1) {
                Text("FlexSub").font(.headline)
                HStack(spacing: 5) {
                    Circle().fill(dotColor).frame(width: 7, height: 7)
                    Text(c.statusText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Menu {
                Toggle("Switch to USB Audio Automatically", isOn: $c.settings.autoUSB)
                Toggle("Launch at Login", isOn: Binding(get: { c.launchAtLogin }, set: { c.setLaunchAtLogin($0) }))
                Divider()
                switch c.status {
                case .ready: Button("Return Speaker to Normal Mode") { c.returnToNormal() }
                case .normalMode, .failed: Button("Use USB Audio") { c.resume() }
                default: Button("Return Speaker to Normal Mode") {}.disabled(true)
                }
                Divider()
                Button("Copy Diagnostics") { c.copyDiagnostics() }
                Button("About FlexSub") { showAbout() }
                Button("FlexSub on GitHub") { NSWorkspace.shared.open(projectURL) }
                Menu("Support FlexSub") {
                    Button("Sponsor on GitHub") { NSWorkspace.shared.open(sponsorURL) }
                    Button("Buy Me a Coffee") { NSWorkspace.shared.open(coffeeURL) }
                }
                Divider()
                Button("Quit FlexSub") { NSApplication.shared.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Settings")
        }
    }

    private var dotColor: Color {
        switch c.status {
        case .ready: return c.subActive || c.settings.mode == .mac ? .green : .yellow
        case .switching: return .yellow
        case .failed: return .red
        default: return .gray
        }
    }
}

/// Fixed-height strip: a notice when something needs attention, otherwise the level meters.
struct Footer: View {
    @ObservedObject var c: Controller

    var body: some View {
        if let n = c.notice {
            NoticeBar(notice: n, perform: c.perform)
        } else if c.status == .ready && c.settings.mode != .mac {
            MeterPanel(m: c.meters, subLabel: c.settings.mode == .sub ? "Sub" : "Speaker")
        } else {
            Color.clear
        }
    }
}

struct NoticeBar: View {
    let notice: Notice
    let perform: (Notice.Action) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(notice.text).font(.caption).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let action = notice.action {
                Button(label(action)) { perform(action) }.controlSize(.small).fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.12)))
        .help(notice.text)
    }

    private var icon: String {
        switch notice.kind {
        case .error: return "exclamationmark.triangle.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var tint: Color {
        switch notice.kind {
        case .error: return .red
        case .warning: return .orange
        case .info: return .blue
        }
    }

    private func label(_ a: Notice.Action) -> String {
        switch a {
        case .openPrivacy: return "Open Settings"
        case .retry, .retryEngine: return "Try Again"
        case .useUSB: return "Use USB Audio"
        }
    }
}

struct SliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>, step: Double, format: String

    var body: some View {
        HStack(spacing: 8) {
            Text(label).lineLimit(1).frame(width: 72, alignment: .leading)
            Slider(value: stepped($value, step), in: range).controlSize(.small)
            Value(String(format: format, value))
        }
        .frame(height: Theme.rowHeight)
    }
}

/// Same-size glyph for the − and + step buttons ("minus" is narrower than "plus" otherwise).
struct StepIcon: View {
    let name: String
    var body: some View {
        Image(systemName: name).font(.system(size: 10, weight: .semibold)).frame(width: 14, height: 12)
    }
}

/// Rounds slider values to a step without the tick marks that `Slider(step:)` draws on macOS.
func stepped(_ b: Binding<Double>, _ step: Double) -> Binding<Double> {
    Binding(get: { b.wrappedValue }, set: { v in
        let r = (v / step).rounded() * step
        if r != b.wrappedValue { b.wrappedValue = r }
    })
}

/// Fixed-width numeric readout: changing values never move neighbouring controls.
struct Value: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).monospacedDigit().lineLimit(1).frame(width: 64, alignment: .trailing)
    }
}

struct MeterPanel: View {
    @ObservedObject var m: Meters
    let subLabel: String
    var body: some View {
        VStack(spacing: 6) {
            Meter(label: "Input", db: m.inDb, color: .secondary)
            Meter(label: subLabel, db: m.subDb, color: Theme.amber)
        }
        .frame(maxHeight: .infinity)
    }
}

struct Meter: View {
    let label: String, db: Double, color: Color
    var body: some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 46, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(db > -3 ? Color.red : color)
                        .frame(width: g.size.width * min(max((db + 60) / 60, 0), 1))
                }
            }.frame(height: 5)
            Text(db <= -60 ? "–" : String(format: "%.0f dB", db)).monospacedDigit()
                .lineLimit(1).frame(width: 44, alignment: .trailing)
        }.font(.caption2)
    }
}
