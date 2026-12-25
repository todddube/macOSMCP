//
//  BridgeTraffic.swift
//  MacBridge (app) · MacBridge
//
//  The menu-bar icon: the bridge glyph and the calls that cross it.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import AppKit
import MacBridgeKit
import SwiftUI

/// What the menu-bar label observes: ticked by ``BridgeTraffic`` only when the icon
/// has something new to show.
@MainActor
final class MenuBarClock: ObservableObject {
    @Published private(set) var frame = 0
    func advance() { frame &+= 1 }
}

/// Tool calls drawn as cars crossing the bridge.
///
/// The activity list says what happened; this says that something is happening,
/// at a glance, without opening anything. Reads drive from the Mac (left) to the
/// assistant (right) on top of the deck, writes the other way beneath it, a destructive call is a heavier car,
/// and a failed one drops through the deck halfway across. A client connecting or
/// leaving rings the node on the cable.
///
/// The clock only runs while something is moving, so an idle app costs nothing: the
/// menu bar then shows one still frame of the bridge with no cars.
@MainActor
final class BridgeTraffic {

    /// The kind of call a packet represents, which picks its colour and direction.
    enum Flow: Sendable {
        case read
        case write
        case destructive
    }

    /// One car crossing the bridge, departing at `start`.
    struct Packet: Sendable {
        let start: Date
        let flow: Flow
        let ok: Bool
    }

    /// Everything one frame needs, copied out so an `NSImage` drawing handler —
    /// which AppKit may call later, off the current state — draws a consistent frame.
    struct Snapshot: Sendable {
        var now: Date
        var packets: [Packet]
        var pulseStart: Date?
        var reduceMotion: Bool
    }

    /// The time of the current frame.
    private var now = Date()
    /// Whether the clock is running. Not published: only the menu-bar image reads
    /// it, and ``menuBar`` already redraws that whenever it flips.
    private(set) var isActive = false

    /// Ticks once per frame while a call or a ring is moving. Each frame costs far more
    /// than drawing it: AppKit re-renders the status item for every menu bar (each
    /// display and Space), which at 30 fps measured about 40% CPU.
    let menuBar = MenuBarClock()

    private var packets: [Packet] = []
    private var pulseStart: Date?
    private var timer: Timer?

    nonisolated static let travelTime: TimeInterval = 0.8
    nonisolated static let pulseTime: TimeInterval = 0.9
    /// Minimum gap between cars, so a burst reads as a convoy rather than one blob.
    private static let spacing: TimeInterval = 0.12
    /// 10 fps: enough for a car to visibly cross in `travelTime`.
    private static let frameInterval: TimeInterval = 1.0 / 10.0
    /// Beyond this many queued cars the rest are dropped — the log still counts them,
    /// and a two-minute queue of animation would misrepresent what is happening now.
    private static let maxQueued = 8

    var snapshot: Snapshot {
        Snapshot(
            now: now, packets: packets, pulseStart: pulseStart,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
    }

    // MARK: Events

    /// Queue a packet for a completed call, spaced behind the previous one so a
    /// burst reads as a stream. Dropped when the queue is already full.
    func send(_ flow: Flow, ok: Bool) {
        let date = Date()
        guard packets.filter({ $0.start > date }).count < Self.maxQueued else { return }
        let start = max(date, (packets.last?.start ?? .distantPast) + Self.spacing)
        packets.append(Packet(start: start, flow: flow, ok: ok))
        run()
    }

    /// Ring the node once, for a client connecting or leaving.
    func pulse() {
        pulseStart = Date()
        run()
    }

    // MARK: Clock

    private func run() {
        now = Date()
        if !isActive { isActive = true }
        menuBar.advance()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.01
        // .common so the icon keeps moving while the menu is open and tracking.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let date = Date()
        packets.removeAll { date.timeIntervalSince($0.start) > Self.travelTime }
        if let start = pulseStart, date.timeIntervalSince(start) > Self.pulseTime {
            pulseStart = nil
        }
        now = date

        if packets.isEmpty && pulseStart == nil {
            timer?.invalidate()
            timer = nil
            isActive = false
        }
        // Including the last frame, so the icon settles on the still bridge.
        menuBar.advance()
    }

    // MARK: Rendering

    /// The menu-bar frame.
    ///
    /// Only a quiet bridge with no clients installed is a template image, which the
    /// system tints for the menu bar (light, dark, selected or wallpaper-tinted).
    /// Anything that carries meaning in colour (a client dot, cars crossing, an
    /// alert) needs the colour image instead, because a template can't carry
    /// colour. Its palette is resolved inside the drawing handler, which AppKit
    /// runs, and caches, once per appearance it's drawn in, so
    /// the bridge follows the menu bar's own appearance rather than the system's:
    /// seen drawing a light road on a dark, wallpaper-tinted bar while the system was
    /// in Light Mode.
    ///
    /// - Parameter dots: One level per known client, drawn under the bridge. Any
    ///   dot makes this the colour image, so a connected or standby client reads
    ///   green, one that needs a look yellow, and one that can't serve calls red; a template would draw
    ///   them all in the bar's one colour. The template is left for an installation
    ///   with no clients at all.
    /// - Parameter access: Whether clients may change data, shown as a corner badge:
    ///   while writes are allowed the whole bridge turns orange, with a white pencil
    ///   on an orange disc; a lock in Read-only. Read & write needs colour, so only a
    ///   Read-only installation with no clients is a template.
    func menuBarImage(alert: Bool, dots: [ClientHealth.Level], access: BridgeRenderer.AccessBadge) -> NSImage {
        let snapshot = snapshot
        let needsColour = alert || isActive || dots.contains { $0 != .absent } || access == .readWrite
        let image = NSImage(size: BridgeRenderer.menuBarSize, flipped: false) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            // Read & write paints the whole bridge orange, the colour of write
            // traffic, so the mode reads at a glance; Read-only keeps the bar's own
            // text colour. Resolved here, inside the handler, like the rest of the
            // palette.
            var palette: BridgeRenderer.Palette = needsColour ? .menuBar : .menuBarTemplate
            if access == .readWrite {
                // systemOrange is about 2:1 on a light bar, too faint for a 1pt
                // stroke; a deeper orange there. The current drawing appearance is
                // the status button's, so this follows the bar, not the system.
                let lightBar = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .aqua
                palette.structure = lightBar
                    ? NSColor(srgbRed: 0.80, green: 0.36, blue: 0.0, alpha: 1).cgColor
                    : NSColor.systemOrange.cgColor
                // The alert disc is orange too; on an orange bridge it would vanish,
                // and "not listening" is the state that most needs seeing.
                palette.alertBadge = NSColor.systemRed.cgColor
                palette.weight = 1.5
            }
            BridgeRenderer.draw(
                cg, in: rect, snapshot: snapshot,
                palette: palette, alert: alert, dots: dots, access: access
            )
            return true
        }
        image.isTemplate = !needsColour
        return image
    }
}

/// The bridge glyph's geometry, y-up.
///
/// The app icon's suspension span (Tools/generate-icons.swift), simplified for 18pt,
/// so the menu bar and the Dock read as one design. Heights and stroke come from the
/// rect's height, so a wider rect lengthens the span instead of stretching it.
struct BridgeGlyph {
    let box: CGRect
    let stroke: CGFloat
    let deckY: CGFloat
    let towerTop: CGFloat
    let towerLeftX: CGFloat
    let towerRightX: CGFloat
    let sagBottom: CGFloat
    let controlY: CGFloat

    init(in rect: CGRect) {
        let s = min(rect.width, rect.height)
        let inset = s * 0.08
        box = rect.insetBy(dx: inset, dy: inset)
        stroke = s * 0.062
        deckY = box.minY + box.height * 0.34
        towerTop = box.maxY
        towerLeftX = box.minX + box.width * 0.27
        towerRightX = box.maxX - box.width * 0.27
        sagBottom = deckY + (towerTop - deckY) * 0.66
        controlY = 2 * sagBottom - towerTop
    }

    var packetRadius: CGFloat { stroke * 1.15 }
    var node: CGPoint { CGPoint(x: box.midX, y: sagBottom) }

    /// Where a car sits at `progress` (0…1) along the deck.
    ///
    /// Two lanes: rightward cars ride on top of the deck, leftward ones underneath.
    /// One lane at 18pt turned busy two-way traffic into a single smear of dots.
    func carCenter(progress: CGFloat, rightward: Bool) -> CGPoint {
        let r = packetRadius
        let from = box.minX - r, to = box.maxX + r
        let t = rightward ? progress : 1 - progress
        let offset = stroke * 0.6 + r
        return CGPoint(x: from + (to - from) * t, y: rightward ? deckY + offset : deckY - offset)
    }

    /// True while a point is still on the road, so a tail never trails out past the
    /// end the car entered from.
    func isOnDeck(_ point: CGPoint) -> Bool {
        point.x >= box.minX - packetRadius && point.x <= box.maxX + packetRadius
    }
}

/// Draws the bridge and its traffic into a CoreGraphics context.
///
/// Tuned for an 18pt icon on a translucent bar.
enum BridgeRenderer {

    /// What the menu-bar icon's corner badge says about ``AccessPolicy/readOnly``.
    enum AccessBadge: Equatable, Sendable {
        /// Clients may add, change and delete: the bridge in orange, the write cars'
        /// colour, drawn heavier, with a white pencil on a disc of the same orange.
        case readWrite
        /// Read-only: a lock in the structure colour.
        case readOnly

        init(readOnly: Bool) { self = readOnly ? .readOnly : .readWrite }
    }

    /// The menu-bar icon: a bridge 21pt wide, and room at its right shoulder for the
    /// access badge. In an 18pt square the badge covered the right tower, and what was
    /// left no longer read as a bridge.
    static let menuBarSize = NSSize(width: 25, height: 18)
    private static let badgeOverhang: CGFloat = 4

    /// The colours and options for one kind of menu-bar image.
    struct Palette {
        /// The bridge itself: towers, cables and the deck the cars drive along.
        var structure: CGColor
        var read: CGColor
        var write: CGColor
        var destructive: CGColor
        var failed: CGColor
        /// The node and the ring it sends out when a client connects or leaves.
        var accent: CGColor
        /// Fills the gap an alert cuts in the deck; nil leaves the gap empty.
        var alertBadge: CGColor?
        /// Colours the client dots by health. False for the template, which can only
        /// say connected (filled) or not (absent); in practice the template is only
        /// drawn when there are no dots.
        var colouredDots: Bool
        /// Multiplies the structure's line widths. Read & write thickens the bridge so
        /// the orange holds its own against the client dots and a translucent bar.
        var weight: CGFloat = 1

        /// The menu bar: the whole bridge in the menu bar's text colour, so it reads
        /// white on a dark bar and black on a light one, with the cars, client dots
        /// and alert badge in colour. `menuBarImage(alert:dots:access:)` swaps the
        /// structure for orange in Read & write. Must be read while the status button's
        /// appearance is current, as `menuBarImage(alert:dots:access:)` does by reading it
        /// inside its drawing handler, or it resolves for the wrong bar.
        static var menuBar: Palette {
            Palette(
                structure: NSColor.labelColor.cgColor,
                read: NSColor.systemBlue.cgColor,
                write: NSColor.systemOrange.cgColor,
                destructive: NSColor.systemRed.cgColor,
                failed: NSColor.systemRed.cgColor,
                accent: NSColor.systemGreen.cgColor,
                alertBadge: NSColor.systemOrange.cgColor,
                colouredDots: true
            )
        }

        /// The idle menu bar: one opaque colour, since only the alpha of a template
        /// image is used.
        static var menuBarTemplate: Palette {
            Palette(
                structure: NSColor.black.cgColor,
                read: NSColor.black.cgColor,
                write: NSColor.black.cgColor,
                destructive: NSColor.black.cgColor,
                failed: NSColor.black.cgColor,
                accent: NSColor.black.cgColor,
                alertBadge: nil,
                colouredDots: false
            )
        }

        func color(for flow: BridgeTraffic.Flow) -> CGColor {
            switch flow {
            case .read: return read
            case .write: return write
            case .destructive: return destructive
            }
        }
    }

    /// Draw the glyph, its traffic and any pulse for one frame into `cg`.
    static func draw(
        _ cg: CGContext, in rect: CGRect, snapshot: BridgeTraffic.Snapshot,
        palette: Palette, alert: Bool, dots: [ClientHealth.Level], access: AccessBadge
    ) {
        // The badge hangs off the bridge's right end, so the span gives up that width.
        var span = rect
        span.size.width -= badgeOverhang * rect.height / menuBarSize.height
        let glyph = BridgeGlyph(in: span)
        cg.saveGState()
        defer { cg.restoreGState() }

        drawStructure(cg, glyph: glyph, palette: palette, alert: alert)
        drawPulse(cg, glyph: glyph, snapshot: snapshot, palette: palette)
        for packet in snapshot.packets {
            drawCar(cg, glyph: glyph, packet: packet, snapshot: snapshot, palette: palette)
        }
        drawDots(cg, in: span, levels: dots, palette: palette)
        drawAccessBadge(cg, in: rect, access: access, palette: palette)
    }

    // MARK: Access badge

    /// The badge in the top-right corner, over a cleared disc so the tower and cable
    /// behind it don't run through the symbol. Sized from the rect, so it scales with
    /// the icon; tuned for the menu bar, where it hangs off the bridge's right end.
    private static func drawAccessBadge(
        _ cg: CGContext, in rect: CGRect, access: AccessBadge, palette: Palette
    ) {
        let s = min(rect.width, rect.height)
        let r = s * 0.2
        let c = CGPoint(x: rect.maxX - r, y: rect.maxY - r)

        cg.saveGState()
        defer { cg.restoreGState() }
        cg.setBlendMode(.clear)
        cg.fillEllipse(in: CGRect(x: c.x - r - s * 0.03, y: c.y - r - s * 0.03,
                                  width: (r + s * 0.03) * 2, height: (r + s * 0.03) * 2))
        cg.setBlendMode(.normal)

        switch access {
        case .readOnly:
            // Body: a rounded rectangle in the lower part of the disc.
            let bodyW = r * 1.5, bodyH = r * 1.1
            let body = CGRect(x: c.x - bodyW / 2, y: c.y - r * 0.95, width: bodyW, height: bodyH)
            cg.setFillColor(palette.structure)
            cg.addPath(CGPath(roundedRect: body, cornerWidth: r * 0.18, cornerHeight: r * 0.18, transform: nil))
            cg.fillPath()
            // Shackle: an arch from the body's top.
            let shackleR = bodyW * 0.3
            cg.setStrokeColor(palette.structure)
            cg.setLineWidth(r * 0.32)
            cg.setLineCap(.butt)
            cg.move(to: CGPoint(x: c.x - shackleR, y: body.maxY))
            cg.addLine(to: CGPoint(x: c.x - shackleR, y: body.maxY + r * 0.3))
            cg.addArc(center: CGPoint(x: c.x, y: body.maxY + r * 0.3), radius: shackleR,
                      startAngle: .pi, endAngle: 0, clockwise: true)
            cg.addLine(to: CGPoint(x: c.x + shackleR, y: body.maxY))
            cg.strokePath()

        case .readWrite:
            // A solid disc in the bridge's own orange (the deeper one on a light bar,
            // where white on systemOrange is too faint) with a white pencil: a badge,
            // not just a glyph, so it stands out against the bridge behind it.
            fillCircle(cg, at: c, radius: r, color: palette.structure)
            // A pencil leaning right, tip at the bottom left: shaft, then point.
            cg.translateBy(x: c.x, y: c.y)
            cg.rotate(by: -.pi / 4)
            let w = r * 0.5, shaft = r * 1.0, tip = r * 0.45
            cg.setFillColor(NSColor.white.cgColor)
            cg.fill(CGRect(x: -w / 2, y: -shaft / 2 + tip / 2, width: w, height: shaft))
            cg.move(to: CGPoint(x: -w / 2, y: -shaft / 2 + tip / 2 - r * 0.08))
            cg.addLine(to: CGPoint(x: w / 2, y: -shaft / 2 + tip / 2 - r * 0.08))
            cg.addLine(to: CGPoint(x: 0, y: -shaft / 2 - tip / 2 - r * 0.08))
            cg.closePath()
            cg.fillPath()
        }
    }

    // MARK: Client dots

    private static let dotDiameter: CGFloat = 3.5
    private static let dotGap: CGFloat = 3.5

    /// One dot per client, centred along the bottom edge below the deck. Green is
    /// connected or on standby, yellow needs a look, red can't serve calls; a client
    /// that isn't installed gets none. `menuBarImage(alert:dots:access:)` only uses the
    /// template when there are no dots; if one ever gets here, only connected
    /// clients show, in the structure colour.
    private static func drawDots(
        _ cg: CGContext, in rect: CGRect, levels: [ClientHealth.Level], palette: Palette
    ) {
        let shown = levels.filter { $0 != .absent && (palette.colouredDots || $0 == .good) }
        guard !shown.isEmpty else { return }
        let count = CGFloat(shown.count)
        let total = count * dotDiameter + (count - 1) * dotGap
        var x = rect.midX - total / 2 + dotDiameter / 2
        for level in shown {
            let color: CGColor
            switch level {
            case .good, .standby: color = palette.colouredDots ? NSColor.systemGreen.cgColor : palette.structure
            case .warning: color = NSColor.systemYellow.cgColor
            case .problem: color = NSColor.systemRed.cgColor
            case .absent: continue
            }
            fillCircle(cg, at: CGPoint(x: x, y: rect.minY + 1.5 + dotDiameter / 2),
                       radius: dotDiameter / 2, color: color)
            x += dotDiameter + dotGap
        }
    }

    // MARK: Structure

    private static func drawStructure(_ cg: CGContext, glyph g: BridgeGlyph, palette: Palette, alert: Bool) {
        // The label colours are translucent, so crossing strokes would show darker
        // joints. Drawn opaque in one layer, the bridge fades as a single shape.
        cg.saveGState()
        cg.setAlpha(palette.structure.alpha)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        cg.setStrokeColor(palette.structure.copy(alpha: 1) ?? palette.structure)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)

        cg.setLineWidth(g.stroke * 0.9 * palette.weight)
        for (endX, towerX) in [(g.box.minX, g.towerLeftX), (g.box.maxX, g.towerRightX)] {
            cg.move(to: CGPoint(x: endX, y: g.deckY))
            cg.addQuadCurve(
                to: CGPoint(x: towerX, y: g.towerTop),
                control: CGPoint(x: (endX + towerX) / 2, y: g.deckY + (g.towerTop - g.deckY) * 0.25)
            )
            cg.strokePath()
        }
        cg.move(to: CGPoint(x: g.towerLeftX, y: g.towerTop))
        cg.addQuadCurve(to: CGPoint(x: g.towerRightX, y: g.towerTop),
                        control: CGPoint(x: g.box.midX, y: g.controlY))
        cg.strokePath()

        cg.setLineWidth(g.stroke * palette.weight)
        for x in [g.towerLeftX, g.towerRightX] {
            cg.move(to: CGPoint(x: x, y: g.deckY))
            cg.addLine(to: CGPoint(x: x, y: g.towerTop))
            cg.strokePath()
        }

        cg.setLineWidth(g.stroke * 1.2 * palette.weight)
        cg.move(to: CGPoint(x: g.box.minX, y: g.deckY))
        cg.addLine(to: CGPoint(x: g.box.maxX, y: g.deckY))
        cg.strokePath()
        cg.endTransparencyLayer()
        cg.restoreGState()

        if alert {
            // Scaled with the deck's weight, so the gap and disc keep their proportion
            // to a thicker deck.
            let k = g.stroke * palette.weight
            cg.setBlendMode(.clear)
            cg.fill(CGRect(x: g.box.midX - k * 1.3, y: g.deckY - k * 1.4,
                           width: k * 2.6, height: k * 2.8))
            cg.setBlendMode(.normal)
            if let badge = palette.alertBadge {
                // Raised out of the gap: level with the deck it touched the client dots.
                fillCircle(cg, at: CGPoint(x: g.box.midX, y: g.deckY + k * 0.9), radius: k * 1.1, color: badge)
            }
        }
    }

    // MARK: Traffic

    private static func drawPulse(
        _ cg: CGContext, glyph g: BridgeGlyph, snapshot: BridgeTraffic.Snapshot, palette: Palette
    ) {
        guard let start = snapshot.pulseStart else { return }
        let t = CGFloat(min(max(snapshot.now.timeIntervalSince(start) / BridgeTraffic.pulseTime, 0), 1))
        let eased = 1 - (1 - t) * (1 - t)

        fillCircle(cg, at: g.node, radius: g.stroke * 0.78, color: palette.accent)
        let radius = g.stroke * (1 + 3.2 * eased)
        cg.setStrokeColor(palette.accent.copy(alpha: 1 - t) ?? palette.accent)
        cg.setLineWidth(g.stroke * 0.7)
        cg.strokeEllipse(in: CGRect(x: g.node.x - radius, y: g.node.y - radius,
                                    width: radius * 2, height: radius * 2))
    }

    private static func drawCar(
        _ cg: CGContext, glyph g: BridgeGlyph, packet: BridgeTraffic.Packet,
        snapshot: BridgeTraffic.Snapshot, palette: Palette
    ) {
        let elapsed = snapshot.now.timeIntervalSince(packet.start)
        guard elapsed >= 0 else { return }  // still queued
        let t = CGFloat(min(elapsed / BridgeTraffic.travelTime, 1))

        let rightward = packet.flow == .read
        let color = packet.ok ? palette.color(for: packet.flow) : palette.failed
        var r = g.packetRadius * (packet.flow == .destructive ? 1.3 : 1)

        // Reduced motion: no driving, just a car that appears mid-span and fades.
        if snapshot.reduceMotion {
            let center = g.carCenter(progress: 0.5, rightward: rightward)
            car(cg, glyph: g, at: center, radius: r, color: color.copy(alpha: color.alpha * (1 - t)) ?? color)
            return
        }

        // Smoothstep, so cars pull away and arrive rather than slide at constant speed.
        func ease(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }

        if packet.ok {
            let head = g.carCenter(progress: ease(t), rightward: rightward)
            // A fading tail behind the car is what makes the motion read at 18pt. Its
            // gaps are in points and scale with speed — smoothstep's slope, 0 at the
            // ends and 1.5 mid-span — so it stretches out at speed and closes up as
            // the car pulls away or arrives, the same at any width.
            let speed = 6 * t * (1 - t)
            let gap = r * 1.2 * speed * (rightward ? -1 : 1)
            for (step, alpha) in [(3, 0.12), (2, 0.25), (1, 0.45)] as [(CGFloat, CGFloat)] {
                let ghost = CGPoint(x: head.x + gap * step, y: head.y)
                guard speed > 0.15, g.isOnDeck(ghost) else { continue }
                fillCircle(cg, at: ghost, radius: r * (1 - step * 0.18),
                           color: color.copy(alpha: color.alpha * alpha) ?? color)
            }
            car(cg, glyph: g, at: head, radius: r, color: color)
            return
        }

        // A failed call gets halfway, then drops through the deck and fades.
        if t < 0.5 {
            car(cg, glyph: g, at: g.carCenter(progress: ease(t), rightward: rightward), radius: r, color: color)
        } else {
            let fall = (t - 0.5) * 2
            var center = g.carCenter(progress: 0.5, rightward: rightward)
            center.y -= fall * fall * (g.deckY - g.box.minY + r * 3)
            r *= 1 - fall * 0.3
            car(cg, glyph: g, at: center, radius: r, color: color.copy(alpha: color.alpha * (1 - fall)) ?? color)
        }
    }

    /// A dot with a knocked-out ring, so it stays a separate shape where it passes a
    /// tower or the deck rather than merging into the line.
    private static func car(
        _ cg: CGContext, glyph g: BridgeGlyph, at center: CGPoint, radius: CGFloat, color: CGColor
    ) {
        cg.setBlendMode(.clear)
        fillCircle(cg, at: center, radius: radius + g.stroke * 0.55, color: .black)
        cg.setBlendMode(.normal)
        fillCircle(cg, at: center, radius: radius, color: color)
    }

    private static func fillCircle(_ cg: CGContext, at center: CGPoint, radius: CGFloat, color: CGColor) {
        cg.setFillColor(color)
        cg.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                  width: radius * 2, height: radius * 2))
    }
}
