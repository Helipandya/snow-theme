// WinterIsComing — snow on your Mac desktop.
// Snow piles up on top of windows, the Dock and the bottom of the screen and flies off when you drag a
// window. Hover over the snow to roll snowballs, push them into each other, drag them with the mouse and
// stack three of them into a snowman. See README.md for the full list.
// Build: swiftc -O WinterIsComing.swift -o WinterIsComing
// Run:   ./WinterIsComing   (a ❄︎ icon appears in the menu bar: pause / snow amount / quit)

import Cocoa
import SpriteKit

// MARK: - Settings (feel free to tweak)

enum Cfg {
    static var targetFlakes = 260            // number of flakes falling at the same time
    static let colW: CGFloat = 3             // width of one column of the snow height map (px)
    static let windowPileMax: CGFloat = 16   // max snow height on top of a window
    static let groundPileMax: CGFloat = 34   // max snow height at the bottom of the screen
    static let gravity: CGFloat = 900        // gravity for snow sliding off
    static let pollInterval = 1.0 / 30.0     // how often window positions are checked (s)
    static let maxClumps = 900               // max number of falling snow clumps at once
    static let dockPileMax: CGFloat = 18     // max snow height on the Dock
    static let dockPad: CGFloat = 4          // extra width of the Dock pile on each side of the icon area
    static let dockTopOffset: CGFloat = -1   // lower it if the snow floats above the Dock, raise it if it sinks in
    static let fallSpeed: CGFloat = 1.5      // falling speed multiplier (1 = original, bigger = faster)
    static let flakesInFront = true          // some of the smallest flakes fall in front of windows, so they can reach the Dock
    static let inFrontFraction: CGFloat = 0.4 // share of the smallest layer that falls in front (0...1)
    static let ballStartRadius: CGFloat = 3  // a new snowball starts this small
    static let ballMaxRadius: CGFloat = 28   // and stops growing at this size
    static let maxBalls = 20                 // oldest resting snowballs are removed beyond this
    static let lightSpacing: CGFloat = 22    // distance between fairy light bulbs
    static let lightSpan: CGFloat = 120      // distance between the points where the wire is "hooked"
    static let lightSag: CGFloat = 9         // how far the wire droops between hooks
    static let lightInset: CGFloat = 14      // keep clear of the window's rounded corners
    static let bulbGlow: CGFloat = 19        // size of a bulb's soft glow
    static let bulbCore: CGFloat = 5.5       // size of a bulb's bright center
    static let dockGain: CGFloat = 3.0       // snow landing on the Dock counts this many times more, so it builds up
    static let plowSpeed: CGFloat = 55       // how fast the snowplow drives (px per second)
    static let plowScale: CGFloat = 1.2      // size of the snowplow
}

// MARK: - Find the Dock (needs Accessibility permission)

@MainActor final class DockTracker {
    private var trusted = false
    private var warned = false
    var lastError = ""

    init() {
        // On first run macOS shows a prompt asking you to grant the permission
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        trusted = AXIsProcessTrustedWithOptions(opts)
    }

    /// Frame of the Dock icon area (global macOS coordinates, origin top-left); nil if unavailable
    func frame() -> CGRect? {
        if !trusted {
            trusted = AXIsProcessTrusted()
            if !trusted {
                if !warned {
                    warned = true
                    print("❄︎ For snow on the Dock: System Settings → Privacy & Security → Accessibility, enable Terminal (or whichever app you run this from), then restart.")
                }
                lastError = "no Accessibility permission"
                return nil
            }
        }
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            lastError = "Dock process not found"
            return nil
        }
        let axApp = AXUIElementCreateApplication(dock.processIdentifier)
        var childrenRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(axApp, kAXChildrenAttribute as CFString, &childrenRef)
        guard err == .success, let children = childrenRef as? [AXUIElement] else {
            lastError = "could not read Dock children (AXError \(err.rawValue))"
            return nil
        }
        var roles: [String] = []
        for child in children {
            var roleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef)
            let role = (roleRef as? String) ?? "?"
            roles.append(role)
            guard role == kAXListRole else { continue }
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &posRef) == .success,
                  AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &sizeRef) == .success,
                  let pv = posRef, let sv = sizeRef,
                  CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { continue }
            var pos = CGPoint.zero
            var sz = CGSize.zero
            AXValueGetValue(pv as! AXValue, .cgPoint, &pos)
            AXValueGetValue(sv as! AXValue, .cgSize, &sz)
            return CGRect(origin: pos, size: sz)
        }
        lastError = "no AXList among Dock children (roles: \(roles))"
        return nil
    }
}

// Three depth layers: far = small, faint, slow; near = big, bright, fast
struct Layer {
    let size: ClosedRange<CGFloat>
    let speed: ClosedRange<CGFloat>
    let alpha: ClosedRange<CGFloat>
    let sway: ClosedRange<CGFloat>
    let wind: CGFloat
    let z: CGFloat
}

let layers: [Layer] = [
    Layer(size: 1.8...3.0, speed: 22...38,  alpha: 0.30...0.50, sway: 5...10,  wind: 0.5, z: 1),
    Layer(size: 3.0...4.8, speed: 40...65,  alpha: 0.60...0.80, sway: 9...16,  wind: 0.8, z: 2),
    Layer(size: 4.8...7.5, speed: 70...105, alpha: 0.85...1.00, sway: 14...24, wind: 1.1, z: 7),
]

@inline(__always) func rnd(_ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat.random(in: a...b) }

// Soft round flake texture: solid center, fading edge
@MainActor func makeFlakeTexture() -> SKTexture {
    let s: CGFloat = 64
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        let colors = [
            CGColor(red: 1, green: 1, blue: 1, alpha: 1.0),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.6),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
        ] as CFArray
        let locs: [CGFloat] = [0, 0.45, 1]
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) else { return false }
        let c = CGPoint(x: s / 2, y: s / 2)
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: s / 2, options: [])
        return true
    }
    return SKTexture(image: img)
}

// Snowball body: lit from the top-left, bluish shade at the bottom-right (this part never rotates)
@MainActor func makeSnowballTexture() -> SKTexture {
    let s: CGFloat = 128
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.addEllipse(in: CGRect(x: 1, y: 1, width: s - 2, height: s - 2))
        ctx.clip()
        let colors = [
            CGColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1),
            CGColor(red: 0.94, green: 0.96, blue: 1.00, alpha: 1),
            CGColor(red: 0.68, green: 0.75, blue: 0.88, alpha: 1),
        ] as CFArray
        let locs: [CGFloat] = [0, 0.55, 1]
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) else { return false }
        ctx.drawRadialGradient(grad,
                               startCenter: CGPoint(x: s * 0.38, y: s * 0.64), startRadius: 0,
                               endCenter: CGPoint(x: s * 0.5, y: s * 0.5), endRadius: s * 0.55,
                               options: [.drawsAfterEndLocation])
        return true
    }
    return SKTexture(image: img)
}

// Little grey-blue specks on top of the body; this layer rotates so you can see the ball roll
@MainActor func makeSpeckTexture() -> SKTexture {
    let s: CGFloat = 128
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.addEllipse(in: CGRect(x: 6, y: 6, width: s - 12, height: s - 12))
        ctx.clip()
        for _ in 0..<30 {
            let d = rnd(3, 8)
            ctx.setFillColor(CGColor(red: 0.66, green: 0.73, blue: 0.87, alpha: rnd(0.25, 0.55)))
            ctx.fillEllipse(in: CGRect(x: rnd(6, s - 14), y: rnd(6, s - 14), width: d, height: d))
        }
        return true
    }
    return SKTexture(image: img)
}

// MARK: - Snowman outfits

/// What a snowman wears: one choice (an index into the names below) for each tab of the dress-up panel
struct Outfit: Equatable {
    var choices = [0, 0, 0, 0]
    static let tabs = ["Hat", "Face", "Body", "Clothes"]
    static let names = [
        ["No hat", "Top hat", "Bobble hat", "Crown", "Cowboy hat", "Party hat", "Earmuffs",
         "Viking", "Santa hat", "Elf hat", "Antlers", "Headphones", "Pirate hat"],
        ["Classic", "Happy", "Wink", "Surprised", "Sunglasses", "Glasses", "Mustache", "Rosy"],
        ["Stick arms", "Waving", "Mittens", "Broom", "No arms"],
        ["Red scarf", "Green scarf", "Blue scarf", "Bow tie", "Necktie", "Vest", "Nothing"],
    ]
    var hat: Int { choices[0] }
    var face: Int { choices[1] }
    var arms: Int { choices[2] }
    var clothes: Int { choices[3] }

    /// The last outfit picked, used for the next new snowman
    static var saved: Outfit {
        get {
            guard let a = UserDefaults.standard.array(forKey: "outfit") as? [Int], a.count == 4 else { return Outfit() }
            return Outfit(choices: a.enumerated().map { max(0, min($1, names[$0].count - 1)) })
        }
        set { UserDefaults.standard.set(newValue.choices, forKey: "outfit") }
    }

    static func random() -> Outfit { Outfit(choices: names.map { Int.random(in: 0..<$0.count) }) }
}

private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(calibratedRed: r, green: g, blue: b, alpha: 1) }

/// Draws shapes in units of the ball's radius (center 0,0, y up). Later shapes are drawn on top.
@MainActor struct Painter {
    let node = SKNode()
    let R: CGFloat
    private var z: CGFloat = 0
    static let coal = rgb(0.08, 0.08, 0.08)
    static let red = rgb(0.82, 0.16, 0.18)
    static let green = rgb(0.13, 0.60, 0.28)
    static let blue = rgb(0.16, 0.40, 0.82)
    static let gold = rgb(1.00, 0.78, 0.15)
    static let brown = rgb(0.42, 0.28, 0.16)
    static let white = rgb(0.97, 0.98, 1.00)

    init(R: CGFloat) {
        self.R = R
        node.zPosition = 0.2
    }

    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * R, y: y * R) }

    mutating func add(_ s: SKShapeNode) {
        z += 0.001
        s.zPosition = z
        node.addChild(s)
    }
    mutating func fill(_ path: CGPath, _ color: NSColor) {
        let s = SKShapeNode(path: path)
        s.fillColor = color
        s.strokeColor = .clear
        add(s)
    }
    mutating func poly(_ color: NSColor, _ points: [(CGFloat, CGFloat)]) {
        let p = CGMutablePath()
        p.addLines(between: points.map { pt($0.0, $0.1) })
        p.closeSubpath()
        fill(p, color)
    }
    mutating func oval(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) {
        fill(CGPath(ellipseIn: CGRect(x: (x - rx) * R, y: (y - ry) * R, width: 2 * rx * R, height: 2 * ry * R),
                    transform: nil), color)
    }
    mutating func dot(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
        let rr = max(0.7, r * R) / R
        oval(color, x, y, rr, rr)
    }
    mutating func box(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ corner: CGFloat = 0.05) {
        let c = min(corner, min(w, h) / 2) * R
        fill(CGPath(roundedRect: CGRect(x: x * R, y: y * R, width: w * R, height: h * R),
                    cornerWidth: c, cornerHeight: c, transform: nil), color)
    }
    mutating func stroke(_ color: NSColor, _ width: CGFloat, _ path: CGPath) {
        let s = SKShapeNode(path: path)
        s.strokeColor = color
        s.fillColor = .clear
        s.lineWidth = max(1, width * R)
        s.lineCap = .round
        add(s)
    }
    mutating func line(_ color: NSColor, _ width: CGFloat, _ points: [(CGFloat, CGFloat)]) {
        let p = CGMutablePath()
        p.addLines(between: points.map { pt($0.0, $0.1) })
        stroke(color, width, p)
    }
    mutating func curve(_ color: NSColor, _ width: CGFloat, _ a: (CGFloat, CGFloat), _ ctrl: (CGFloat, CGFloat),
                        _ b: (CGFloat, CGFloat)) {
        let p = CGMutablePath()
        p.move(to: pt(a.0, a.1))
        p.addQuadCurve(to: pt(b.0, b.1), control: pt(ctrl.0, ctrl.1))
        stroke(color, width, p)
    }
    /// Upper half of an ellipse (a cap or dome)
    mutating func dome(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) {
        let p = CGMutablePath()
        let t = CGAffineTransform(translationX: x * R, y: y * R).scaledBy(x: rx * R, y: ry * R)
        p.addArc(center: .zero, radius: 1, startAngle: 0, endAngle: .pi, clockwise: false, transform: t)
        p.closeSubpath()
        fill(p, color)
    }

    // MARK: Head: face, neck clothes and hat

    static func head(R: CGFloat, outfit o: Outfit) -> SKNode {
        var d = Painter(R: R)
        d.face(o.face)
        d.neck(o.clothes)
        d.hat(o.hat)
        return d.node
    }

    mutating func face(_ kind: Int) {
        let coal = Painter.coal
        // eyes
        for sx in [-1.0, 1.0] as [CGFloat] {
            if kind == 2 && sx > 0 {
                curve(coal, 0.08, (0.18, 0.21), (0.30, 0.33), (0.43, 0.21))     // wink
            } else if kind == 1 {
                curve(coal, 0.08, (sx * 0.3 - 0.12, 0.18), (sx * 0.3, 0.36), (sx * 0.3 + 0.12, 0.18))
            } else {
                dot(coal, sx * 0.3, 0.22, kind == 3 ? 0.12 : 0.09)
            }
        }
        if kind == 7 {
            for sx in [-1.0, 1.0] as [CGFloat] { oval(rgb(1.0, 0.62, 0.68), sx * 0.55, -0.08, 0.17, 0.11) }
        }
        poly(rgb(0.96, 0.52, 0.13), [(0.02, 0.06), (0.75, -0.04), (0.02, -0.12)])      // carrot nose
        // mouth
        if kind == 3 {
            oval(coal, 0, -0.38, 0.12, 0.15)
        } else if kind == 1 {
            let p = CGMutablePath()
            p.move(to: pt(-0.36, -0.25))
            p.addQuadCurve(to: pt(0.36, -0.25), control: pt(0, -0.82))
            p.closeSubpath()
            fill(p, coal)
        } else if kind != 6 {
            for k in 0..<5 {
                let a = CGFloat.pi * (1.2 + 0.15 * CGFloat(k))
                dot(coal, cos(a) * 0.42, sin(a) * 0.42 - 0.05, 0.05)
            }
        }
        switch kind {
        case 4:     // sunglasses
            line(coal, 0.07, [(-0.75, 0.30), (0.75, 0.30)])
            for sx in [-1.0, 1.0] as [CGFloat] { box(coal, sx * 0.32 - 0.24, 0.07, 0.48, 0.28, 0.13) }
        case 5:     // round glasses
            for sx in [-1.0, 1.0] as [CGFloat] {
                stroke(rgb(0.25, 0.18, 0.12), 0.06,
                       CGPath(ellipseIn: CGRect(x: (sx * 0.31 - 0.22) * R, y: 0, width: 0.44 * R, height: 0.44 * R),
                              transform: nil))
            }
            line(rgb(0.25, 0.18, 0.12), 0.06, [(-0.09, 0.24), (0.09, 0.24)])
        case 6:     // mustache
            for sx in [-1.0, 1.0] as [CGFloat] {
                curve(Painter.brown, 0.15, (0, -0.24), (sx * 0.3, -0.42), (sx * 0.52, -0.18))
            }
        default: break
        }
    }

    mutating func neck(_ kind: Int) {
        switch kind {
        case 0, 1, 2:   // scarf
            let color = [Painter.red, Painter.green, Painter.blue][kind]
            box(color, -0.85, -0.98, 1.7, 0.3, 0.12)
            poly(color, [(0.28, -0.8), (0.56, -0.85), (0.68, -1.55), (0.40, -1.58)])
        case 3:         // bow tie
            for sx in [-1.0, 1.0] as [CGFloat] {
                poly(Painter.red, [(0, -0.88), (sx * 0.5, -0.65), (sx * 0.5, -1.12)])
            }
            dot(rgb(0.55, 0.08, 0.10), 0, -0.88, 0.11)
        case 4:         // necktie
            poly(Painter.blue, [(-0.16, -0.78), (0.16, -0.78), (0.09, -0.98), (-0.09, -0.98)])
            poly(Painter.blue, [(-0.09, -0.98), (0.09, -0.98), (0.22, -1.6), (0, -1.85), (-0.22, -1.6)])
        default: break  // vest is drawn on the body; "Nothing" is nothing
        }
    }

    mutating func hat(_ kind: Int) {
        let coal = Painter.coal, red = Painter.red, white = Painter.white, gold = Painter.gold
        switch kind {
        case 1:     // top hat
            box(coal, -0.55, 0.78, 1.1, 0.9)
            box(red, -0.55, 0.88, 1.1, 0.2, 0)
            box(coal, -0.85, 0.7, 1.7, 0.18, 0.08)
        case 2:     // bobble hat
            dome(Painter.blue, 0, 0.66, 0.76, 0.75)
            box(white, -0.62, 1.02, 1.24, 0.12)
            box(rgb(0.10, 0.28, 0.62), -0.82, 0.55, 1.64, 0.25, 0.1)
            dot(white, 0, 1.5, 0.22)
        case 3:     // crown
            poly(gold, [(-0.6, 0.72), (-0.72, 1.5), (-0.35, 1.12), (0, 1.62), (0.35, 1.12), (0.72, 1.5), (0.6, 0.72)])
            dot(red, 0, 0.95, 0.1)
            for sx in [-1.0, 1.0] as [CGFloat] { dot(Painter.blue, sx * 0.34, 0.93, 0.07) }
        case 4:     // cowboy hat
            let tan = rgb(0.66, 0.45, 0.24)
            dome(tan, 0, 0.8, 0.55, 0.72)
            box(Painter.brown, -0.55, 0.85, 1.1, 0.15, 0)
            curve(tan, 0.2, (-1.15, 1.02), (0, 0.45), (1.15, 1.02))
        case 5:     // party hat
            poly(rgb(0.62, 0.30, 0.80), [(-0.52, 0.76), (0.52, 0.76), (0, 1.85)])
            line(gold, 0.1, [(-0.36, 1.08), (0.24, 1.33)])
            line(gold, 0.1, [(-0.18, 1.45), (0.10, 1.57)])
            dot(gold, 0, 1.87, 0.15)
        case 6:     // earmuffs
            curve(coal, 0.09, (-0.95, 0.15), (0, 1.9), (0.95, 0.15))
            for sx in [-1.0, 1.0] as [CGFloat] { oval(rgb(0.95, 0.45, 0.65), sx * 0.95, 0.12, 0.25, 0.34) }
        case 7:     // viking helmet
            let horn = rgb(0.96, 0.90, 0.74)
            for sx in [-1.0, 1.0] as [CGFloat] {
                poly(horn, [(sx * 0.62, 0.82), (sx * 1.2, 1.05), (sx * 1.25, 1.65), (sx * 0.98, 1.24), (sx * 0.58, 1.12)])
            }
            dome(rgb(0.55, 0.60, 0.68), 0, 0.66, 0.72, 0.72)
            box(Painter.brown, -0.76, 0.58, 1.52, 0.2)
            box(Painter.brown, -0.07, 0.7, 0.14, 0.66)
        case 8:     // santa hat
            poly(red, [(-0.65, 0.72), (-0.25, 1.35), (0.35, 1.5), (0.95, 0.95), (0.5, 1.08), (0.65, 0.72)])
            box(white, -0.8, 0.58, 1.6, 0.27, 0.13)
            dot(white, 0.97, 0.9, 0.2)
        case 9:     // elf hat
            poly(Painter.green, [(-0.65, 0.72), (-0.2, 1.4), (0.45, 1.65), (1.0, 1.45), (0.45, 1.25), (0.65, 0.72)])
            dot(gold, 1.04, 1.43, 0.15)
            for i in -2...2 {
                let x = CGFloat(i) * 0.3
                poly(red, [(x - 0.16, 0.76), (x + 0.16, 0.76), (x, 0.5)])
            }
            box(red, -0.78, 0.7, 1.56, 0.17)
        case 10:    // antlers
            let antler = rgb(0.58, 0.38, 0.20)
            for sx in [-1.0, 1.0] as [CGFloat] {
                curve(antler, 0.14, (sx * 0.3, 0.85), (sx * 0.5, 1.4), (sx * 1.05, 1.65))
                line(antler, 0.11, [(sx * 0.48, 1.25), (sx * 0.30, 1.68)])
                line(antler, 0.11, [(sx * 0.72, 1.47), (sx * 1.15, 1.25)])
            }
        case 11:    // headphones
            curve(rgb(0.25, 0.27, 0.32), 0.15, (-0.95, 0.15), (0, 2.0), (0.95, 0.15))
            for sx in [-1.0, 1.0] as [CGFloat] {
                box(coal, sx * 0.97 - 0.19, -0.22, 0.38, 0.68, 0.16)
                box(red, sx * 1.07 - 0.07, -0.08, 0.14, 0.4, 0.07)
            }
        case 12:    // pirate hat
            let p = CGMutablePath()
            p.move(to: pt(-1.15, 0.72))
            p.addQuadCurve(to: pt(0, 1.72), control: pt(-0.75, 1.0))
            p.addQuadCurve(to: pt(1.15, 0.72), control: pt(0.75, 1.0))
            p.addQuadCurve(to: pt(-1.15, 0.72), control: pt(0, 0.95))
            p.closeSubpath()
            fill(p, coal)
            line(white, 0.07, [(-0.22, 0.98), (0.22, 1.2)])
            line(white, 0.07, [(-0.22, 1.2), (0.22, 0.98)])
            dot(white, 0, 1.24, 0.14)
        default: break
        }
    }

    // MARK: Body: vest, buttons and arms

    static func body(R: CGFloat, outfit o: Outfit) -> SKNode {
        var d = Painter(R: R)
        if o.clothes == 5 {     // vest
            for sx in [-1.0, 1.0] as [CGFloat] {
                d.poly(rgb(0.45, 0.16, 0.22), [(sx * 0.12, 0.2), (sx * 0.38, 0.72), (sx * 0.74, 0.5),
                                               (sx * 0.82, -0.35), (sx * 0.5, -0.62), (sx * 0.12, -0.55)])
            }
        }
        for k in 0..<3 { d.dot(coal, 0, 0.35 - 0.33 * CGFloat(k), 0.07) }
        if o.arms != 4 {
            for sx in [-1.0, 1.0] as [CGFloat] {
                let up = o.arms == 1 && sx > 0          // waving
                let hand: (CGFloat, CGFloat) = up ? (1.45, 1.15) : (1.75, 0.65)
                d.line(brown, 0.09, [(sx * 0.85, 0.15), (sx * hand.0, hand.1)])
                if o.arms == 2 {
                    d.dot(red, sx * hand.0, hand.1, 0.24)
                    d.dot(red, sx * (hand.0 - 0.22), hand.1 + 0.08, 0.11)
                } else if up {
                    d.line(brown, 0.08, [(1.3, 0.9), (1.7, 0.98)])
                } else {
                    d.line(brown, 0.08, [(sx * 1.4, 0.45), (sx * 1.55, 0.85)])
                }
            }
        }
        if o.arms == 3 {        // broom
            d.line(rgb(0.60, 0.42, 0.22), 0.1, [(1.5, 1.35), (1.62, -0.35)])
            d.poly(gold, [(1.48, -0.3), (1.76, -0.3), (2.0, -0.95), (1.28, -0.95)])
            d.line(red, 0.09, [(1.46, -0.38), (1.78, -0.38)])
        }
        return d.node
    }
}

// MARK: - Snowball

@MainActor final class Snowball {
    let node = SKNode()
    let body: SKSpriteNode
    let specks: SKSpriteNode
    var x: CGFloat = 0
    var y: CGFloat = 0
    var r: CGFloat = Cfg.ballStartRadius
    weak var pile: Pile?         // the surface it rests on (nil while falling, dragged or stacked)
    weak var below: Snowball?    // the ball it is stacked on (snowman), if any
    var falling = false
    var dragging = false
    var vel = CGVector.zero
    var decor: SKNode?           // snowman face / scarf / buttons drawn on this ball
    var outfit: Outfit?          // set on a snowman's head, kept if the snowman is taken apart

    init(body bodyTex: SKTexture, specks speckTex: SKTexture) {
        body = SKSpriteNode(texture: bodyTex)
        specks = SKSpriteNode(texture: speckTex)
        specks.zPosition = 0.1
        specks.zRotation = rnd(0, 6.28)
        node.zPosition = 6.5
        node.addChild(body)
        node.addChild(specks)
    }

    func layout() {
        node.position = CGPoint(x: x, y: y)
        let d = CGSize(width: r * 2, height: r * 2)
        body.size = d
        specks.size = d
    }

    func drop(vel v: CGVector) {
        falling = true
        dragging = false
        pile = nil
        below = nil
        vel = v
    }
}

// MARK: - Flake

@MainActor final class Flake {
    let node: SKSpriteNode
    var vel = CGVector.zero
    var size: CGFloat = 4
    var swayAmp: CGFloat = 0
    var swayFreq: CGFloat = 1
    var phase: CGFloat = 0
    var windFactor: CGFloat = 1
    var inFront = false          // true = falls in front of windows (ignores them), lands on Dock / ground
    var isClump = false          // true = clump sliding off a surface (affected by gravity)
    var ignoreID = -1            // don't land right back on the surface it came from
    var ignoreUntil: CGFloat = 0

    init(texture: SKTexture) { node = SKSpriteNode(texture: texture) }
}

// MARK: - Snow pile (a height map drawn as a smooth white mound)

@MainActor final class Pile {
    var minX: CGFloat
    var topY: CGFloat
    let width: CGFloat
    let maxH: CGFloat
    var h: [CGFloat]
    var caps: [CGFloat]          // max height per column, tapering at both ends so it looks rounded
    var occ: [Bool]              // whether this column is hidden behind a window in front
    let body = SKShapeNode()
    let shade = SKShapeNode()
    var dirty = false

    init(minX: CGFloat, topY: CGFloat, width: CGFloat, maxH: CGFloat, parent: SKNode) {
        self.minX = minX
        self.topY = topY
        self.width = width
        self.maxH = maxH
        let n = max(1, Int((width / Cfg.colW).rounded(.up)))
        h = Array(repeating: 0, count: n)
        occ = Array(repeating: false, count: n)
        caps = (0..<n).map { i in
            let edgeDist = min(CGFloat(i) + 0.5, CGFloat(n - i) - 0.5) * Cfg.colW
            let t = min(1, edgeDist / (maxH * 2.2))
            return maxH * t.squareRoot()
        }
        body.fillColor = NSColor(calibratedWhite: 1, alpha: 0.97)
        body.strokeColor = .clear
        body.lineWidth = 0
        body.zPosition = 5
        // light blue-grey layer underneath, like a shadow
        shade.fillColor = NSColor(calibratedRed: 0.70, green: 0.78, blue: 0.92, alpha: 0.9)
        shade.strokeColor = .clear
        shade.lineWidth = 0
        shade.zPosition = 4
        shade.position = CGPoint(x: 0, y: -1.5)
        parent.addChild(shade)
        parent.addChild(body)
    }

    var count: Int { h.count }
    var total: CGFloat { h.reduce(0, +) }

    func col(at x: CGFloat) -> Int? {
        let c = Int((x - minX) / Cfg.colW)
        return (c >= 0 && c < count) ? c : nil
    }
    func colX(_ c: Int) -> CGFloat { minX + (CGFloat(c) + 0.5) * Cfg.colW }
    func surface(_ c: Int) -> CGFloat { topY + h[c] }

    func add(at c: Int, amount: CGFloat) {
        let spread: [(Int, CGFloat)] = [(0, 1), (-1, 0.75), (1, 0.75), (-2, 0.45), (2, 0.45), (-3, 0.2), (3, 0.2)]
        for (o, w) in spread {
            let i = c + o
            guard i >= 0, i < count, !occ[i] else { continue }
            h[i] = min(caps[i], h[i] + amount * w)
        }
        dirty = true
    }

    // let snow slump sideways where the slope is too steep
    func relax() -> Bool {
        guard count > 1 else { return false }
        var moved = false
        for i in 0..<(count - 1) where !occ[i] && !occ[i + 1] {
            let d = h[i] - h[i + 1]
            if abs(d) > 1.0 {
                let m = (abs(d) - 1.0) * 0.3 * (d > 0 ? 1 : -1)
                h[i] = max(0, min(caps[i], h[i] - m))
                h[i + 1] = max(0, min(caps[i + 1], h[i + 1] + m))
                if abs(m) > 0.02 { moved = true }
            }
        }
        return moved
    }

    func clear() {
        for i in 0..<count { h[i] = 0 }
        dirty = true
    }

    func redraw() {
        guard dirty else { return }
        dirty = relax()
        if total < 0.5 {
            body.path = nil
            shade.path = nil
            return
        }
        let p = CGMutablePath()
        p.move(to: CGPoint(x: minX, y: topY))
        for c in 0..<count { p.addLine(to: CGPoint(x: colX(c), y: topY + h[c])) }
        p.addLine(to: CGPoint(x: minX + width, y: topY))
        p.closeSubpath()
        body.path = p
        shade.path = p
    }

    func remove() {
        body.removeFromParent()
        shade.removeFromParent()
    }
}

// MARK: - Fairy lights

/// One glowing bulb: a soft colored glow with a brighter center that twinkles
@MainActor final class Bulb {
    let glow: SKSpriteNode
    let core: SKSpriteNode
    let phase = rnd(0, 6.28)
    let speed = rnd(1.2, 3.0)
    var pos = CGPoint.zero

    init(texture: SKTexture, color: NSColor) {
        glow = SKSpriteNode(texture: texture)
        glow.color = color
        glow.colorBlendFactor = 1
        glow.size = CGSize(width: Cfg.bulbGlow, height: Cfg.bulbGlow)
        core = SKSpriteNode(texture: texture)
        core.color = color.blended(withFraction: 0.2, of: .white) ?? color   // keep the center colorful
        core.colorBlendFactor = 1
        core.size = CGSize(width: Cfg.bulbCore, height: Cfg.bulbCore)
        core.zPosition = 0.1
    }

    /// reveal goes 0 → 1 as the bulb lights up after being hung
    func twinkle(_ t: CGFloat, reveal: CGFloat) {
        let k = 0.75 + 0.25 * sin(t * speed + phase)
        glow.alpha = 0.8 * k * reveal
        core.alpha = (0.85 + 0.15 * k) * reveal
    }
}

/// A string of fairy lights hanging just below the top edge of one window
@MainActor final class LightString {
    static let colors: [NSColor] = [
        NSColor(calibratedRed: 1.00, green: 0.10, blue: 0.12, alpha: 1),   // red
        NSColor(calibratedRed: 1.00, green: 0.62, blue: 0.00, alpha: 1),   // amber
        NSColor(calibratedRed: 0.05, green: 0.95, blue: 0.20, alpha: 1),   // green
        NSColor(calibratedRed: 0.10, green: 0.42, blue: 1.00, alpha: 1),   // blue
        NSColor(calibratedRed: 1.00, green: 0.15, blue: 0.62, alpha: 1),   // pink
    ]
    let node = SKNode()
    let wire = SKShapeNode()
    var bulbs: [Bulb] = []
    var rect = CGRect.null
    var hungAt: CGFloat = 0      // when this string was hung up
    var swing: CGFloat = 0       // extra droop while it bounces
    var sway: CGFloat = 0        // sideways swing of the bulbs
    static let swingTime: CGFloat = 1.4

    func animating(_ t: CGFloat) -> Bool { t - hungAt < LightString.swingTime }

    /// Just after being hung, the string bounces and the bulbs swing, then settle down (a damped wobble)
    func updateSwing(_ t: CGFloat) {
        let tau = t - hungAt
        guard tau < LightString.swingTime else { swing = 0; sway = 0; return }
        let e = exp(-4.0 * tau)
        swing = 0.9 * e * sin(13 * tau)
        sway = 3.5 * e * sin(9.5 * tau)
    }

    /// Bulbs light up one after another from left to right as the string is hung
    func reveal(_ i: Int, _ t: CGFloat) -> CGFloat {
        max(0, min(1, (t - hungAt - CGFloat(i) * 0.015) / 0.08))
    }

    init(parent: SKNode) {
        wire.strokeColor = NSColor(calibratedWhite: 0.12, alpha: 0.85)
        wire.lineWidth = 1.2
        node.zPosition = 5.5
        node.addChild(wire)
        parent.addChild(node)
    }

    /// Height of the wire at x: it droops between hooks like a real string of lights
    func wireY(_ x: CGFloat) -> CGFloat {
        let x0 = rect.minX + Cfg.lightInset
        let w = max(1, rect.width - 2 * Cfg.lightInset)
        let span = w / max(1, (w / Cfg.lightSpan).rounded())
        let f = max(0, min(1, ((x - x0) / span).truncatingRemainder(dividingBy: 1)))
        return rect.maxY - 3 - Cfg.lightSag * (1 + swing) * sin(.pi * f)
    }

    /// Follow the window; new bulbs are only made when its width changes
    func place(in r: CGRect, texture: SKTexture) {
        let w = max(0, r.width - 2 * Cfg.lightInset)
        let count = max(2, Int(w / Cfg.lightSpacing))
        rect = r
        if bulbs.count != count {
            for b in bulbs { b.glow.removeFromParent(); b.core.removeFromParent() }
            bulbs = (0..<count).map { Bulb(texture: texture, color: LightString.colors[$0 % LightString.colors.count]) }
            for b in bulbs { node.addChild(b.glow); node.addChild(b.core) }
        }
        for (i, b) in bulbs.enumerated() {
            let x = r.minX + Cfg.lightInset + (CGFloat(i) + 0.5) * w / CGFloat(bulbs.count)
            let dx = sway * (0.6 + 0.4 * sin(b.phase))      // each bulb swings a little differently
            b.pos = CGPoint(x: x + dx, y: wireY(x) - 4)     // bulbs hang just under the wire
            b.glow.position = b.pos
            b.core.position = b.pos
        }
    }

    /// Redraw the wire and hide the parts that are behind a window in front
    func applyVisibility(hidden: (CGPoint) -> Bool) {
        let p = CGMutablePath()
        var pen = false
        var x = rect.minX + Cfg.lightInset * 0.5
        while x <= rect.maxX - Cfg.lightInset * 0.5 {
            let pt = CGPoint(x: x, y: wireY(x))
            if hidden(pt) { pen = false }
            else if pen { p.addLine(to: pt) }
            else { p.move(to: pt); pen = true }
            x += 4
        }
        wire.path = p
        for b in bulbs {
            let h = hidden(b.pos)
            b.glow.isHidden = h
            b.core.isHidden = h
        }
    }

    func remove() { node.removeFromParent() }
}

// MARK: - Snowplow

/// A little yellow tracked snowplow, drawn facing right (it is mirrored when it drives left)
@MainActor final class Snowplow {
    static let reach: CGFloat = 40 * Cfg.plowScale     // from the center to the blade
    let node = SKNode()
    var wheels: [SKNode] = []
    let beacon: SKShapeNode
    var x: CGFloat = -60
    var dir: CGFloat = 1
    var spill: CGFloat = 0                             // collected snow not yet thrown

    init() {
        let yellow = NSColor(calibratedRed: 1.00, green: 0.78, blue: 0.08, alpha: 1)
        let dark = NSColor(calibratedWhite: 0.15, alpha: 1)
        let steel = NSColor(calibratedRed: 0.62, green: 0.67, blue: 0.75, alpha: 1)
        var z: CGFloat = 0
        let root = node
        func add(_ n: SKShapeNode, _ color: NSColor) {
            n.fillColor = color
            n.strokeColor = .clear
            z += 0.002
            n.zPosition = z
            root.addChild(n)
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: CGFloat, _ color: NSColor) {
            add(SKShapeNode(rect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: c), color)
        }
        box(-24, 28, 5, 23, 1.5, dark)                  // exhaust pipe
        box(-31, 15, 59, 15, 3, yellow)                 // engine deck
        box(-16, 28, 32, 22, 4, yellow)                 // cab
        box(-11, 33, 22, 13, 2, NSColor(calibratedRed: 0.68, green: 0.88, blue: 1.00, alpha: 1))
        box(-19, 48, 38, 4, 2, dark)                    // roof
        beacon = SKShapeNode(rect: CGRect(x: -4, y: 52, width: 8, height: 5), cornerRadius: 2)
        add(beacon, NSColor(calibratedRed: 1.00, green: 0.38, blue: 0.05, alpha: 1))
        box(-30, 19, 12, 3, 1, dark)                    // vent
        box(24, 12, 14, 4, 1, dark)                     // blade arm
        let blade = CGMutablePath()
        blade.move(to: CGPoint(x: 34, y: 0))
        blade.addLine(to: CGPoint(x: 45, y: 0))
        blade.addQuadCurve(to: CGPoint(x: 43, y: 25), control: CGPoint(x: 33, y: 12))
        blade.addLine(to: CGPoint(x: 37, y: 23))
        blade.addQuadCurve(to: CGPoint(x: 34, y: 0), control: CGPoint(x: 31, y: 11))
        blade.closeSubpath()
        add(SKShapeNode(path: blade), steel)
        box(-34, 0, 66, 17, 8.5, dark)                  // track
        for i in 0..<4 {
            let wheel = SKShapeNode(circleOfRadius: 6.5)
            wheel.position = CGPoint(x: -25 + CGFloat(i) * 16, y: 8.5)
            add(wheel, NSColor(calibratedWhite: 0.85, alpha: 1))
            for k in 0..<3 {                            // spokes, so you can see the wheel turn
                let spoke = SKShapeNode(rect: CGRect(x: -0.9, y: 0, width: 1.8, height: 5.5))
                spoke.fillColor = dark
                spoke.strokeColor = .clear
                spoke.zRotation = CGFloat(k) * 2 * .pi / 3
                spoke.zPosition = 0.001
                wheel.addChild(spoke)
            }
            wheels.append(wheel)
        }
        node.zPosition = 5.8                            // above the ground snow, behind snowballs
        node.setScale(Cfg.plowScale)
    }
}

// MARK: - Scene

final class SnowScene: SKScene {
    var flakes: [Flake] = []
    var pool: [Flake] = []
    var piles: [Int: Pile] = [:]                 // window number -> snow on top of it
    var lastRect: [Int: CGRect] = [:]
    var order: [(id: Int, rect: CGRect)] = []    // windows from front to back
    var ground: Pile?
    var tex: SKTexture?
    var lastT: TimeInterval = 0
    var pollAcc: CGFloat = 0
    var t: CGFloat = 0
    let myPID = getpid()
    let world = SKNode()
    let dockTracker = DockTracker()
    var dockPile: Pile?
    var dockRect: CGRect?
    var dockAcc: CGFloat = 1
    var lastDockStatus = ""
    var lights: [Int: LightString] = [:]
    var lightsOn = UserDefaults.standard.bool(forKey: "fairyLights")   // off by default, remembered between launches
    var balls: [Snowball] = []
    weak var activeBall: Snowball?
    var lastMouse = NSEvent.mouseLocation
    var ballTex: SKTexture?
    var dragBall: Snowball?
    var dragTarget = CGPoint.zero
    var dragOffset = CGPoint.zero
    var dragVel = CGVector.zero
    var plow: Snowplow?
    weak var pressBall: Snowball?                       // mouse is down on it but hasn't moved yet
    var pressPoint = CGPoint.zero
    var onSnowmanClick: ((Snowball) -> Void)?
    var plowOn = UserDefaults.standard.object(forKey: "snowplow") as? Bool ?? true   // on by default
    var speckTex: SKTexture?
    static let dockID = -2

    override func didMove(to view: SKView) {
        backgroundColor = .clear
        tex = makeFlakeTexture()
        ballTex = makeSnowballTexture()
        speckTex = makeSpeckTexture()
        addChild(world)
        resetGround()
        setPlow(plowOn)
        for _ in 0..<Cfg.targetFlakes { spawnFlake(y: rnd(0, size.height)) }
    }

    override func didChangeSize(_ oldSize: CGSize) {
        guard tex != nil else { return }
        resetGround()
    }

    func resetGround() {
        for b in balls where b.pile === ground { b.drop(vel: .zero) }
        ground?.remove()
        ground = Pile(minX: 0, topY: 0, width: size.width, maxH: Cfg.groundPileMax, parent: world)
    }

    func clearAll() {
        for p in piles.values { p.clear(); p.redraw() }
        dockPile?.clear()
        dockPile?.redraw()
        ground?.clear()
        ground?.redraw()
        for b in balls { b.node.removeFromParent() }
        balls.removeAll()
    }

    // MARK: Flake pool

    func obtain() -> Flake {
        let f = pool.popLast() ?? Flake(texture: tex!)
        world.addChild(f.node)
        flakes.append(f)
        return f
    }

    func recycle(at i: Int) {
        let f = flakes[i]
        f.node.removeFromParent()
        flakes.swapAt(i, flakes.count - 1)
        flakes.removeLast()
        pool.append(f)
    }

    func spawnFlake(y: CGFloat? = nil) {
        let f = obtain()
        let r = CGFloat.random(in: 0...1)
        let li = r < 0.40 ? 0 : (r < 0.68 ? 1 : 2)   // 40% far, 28% middle, 32% near
        let L = layers[li]
        f.inFront = Cfg.flakesInFront && li == 0 && CGFloat.random(in: 0...1) < Cfg.inFrontFraction
        f.isClump = false
        f.ignoreID = -1
        f.size = CGFloat.random(in: L.size)
        f.vel = CGVector(dx: 0, dy: -CGFloat.random(in: L.speed) * Cfg.fallSpeed)
        f.swayAmp = CGFloat.random(in: L.sway)
        f.swayFreq = rnd(0.6, 1.6)
        f.phase = rnd(0, 6.28)
        f.windFactor = L.wind
        f.node.alpha = CGFloat.random(in: L.alpha)
        f.node.size = CGSize(width: f.size * 2.2, height: f.size * 2.2)
        f.node.zPosition = L.z
        f.node.position = CGPoint(x: rnd(-40, size.width + 40), y: y ?? size.height + rnd(2, 30))
    }

    func spawnClump(at p: CGPoint, vel: CGVector, sourceID: Int) {
        let f = obtain()
        f.isClump = true
        f.inFront = false
        f.size = rnd(2.5, 5)
        f.vel = vel
        f.ignoreID = sourceID
        f.ignoreUntil = t + 0.35
        f.node.alpha = 0.95
        f.node.size = CGSize(width: f.size * 2.2, height: f.size * 2.2)
        f.node.zPosition = 6
        f.node.position = p
    }

    // Turn a pile into falling clumps; vel is the window's velocity, so faster drags fling snow farther
    func release(_ p: Pile, vel: CGVector, id: Int) {
        let fling = CGVector(dx: max(-900, min(900, vel.dx * 0.5)),
                             dy: max(-300, min(500, vel.dy * 0.4)))
        // Snowballs sitting on this surface get flung off too
        for b in balls where b.pile === p {
            b.drop(vel: CGVector(dx: fling.dx + rnd(-30, 30), dy: fling.dy + rnd(20, 80)))
        }
        let total = p.total
        guard total > 0.5 else { p.clear(); return }
        let budget = CGFloat(max(0, Cfg.maxClumps - flakes.count + Cfg.targetFlakes))
        let k = min(1, budget / max(1, total / 3.5))
        for c in 0..<p.count where p.h[c] > 0.6 {
            var amount = p.h[c] / 3.5 * k
            while amount > 0 {
                if amount < 1 && CGFloat.random(in: 0...1) > amount { break }
                spawnClump(at: CGPoint(x: p.colX(c) + rnd(-1.5, 1.5), y: p.topY + rnd(0, p.h[c])),
                           vel: CGVector(dx: fling.dx + rnd(-40, 40), dy: fling.dy + rnd(10, 80)),
                           sourceID: id)
                amount -= 1
            }
        }
        p.clear()
    }

    // MARK: Per-frame update

    override func update(_ currentTime: TimeInterval) {
        if lastT == 0 { lastT = currentTime }
        let dt = CGFloat(min(currentTime - lastT, 1.0 / 20.0))
        lastT = currentTime
        t += dt
        pollAcc += dt
        if Double(pollAcc) >= Cfg.pollInterval {
            pollWindows(dt: pollAcc)
            pollAcc = 0
        }
        stepFlakes(dt)
        updateMouseCapture()
        if let b = dragBall { stepDrag(b, dt) } else if pressBall == nil { updateRolling() }
        stepBalls(dt)
        stepPlow(dt)
        if lightsOn {
            if lights.values.contains(where: { $0.animating(t) }) { updateLights() }   // smooth swing, every frame
            for s in lights.values {
                for (i, b) in s.bulbs.enumerated() { b.twinkle(t, reveal: s.reveal(i, t)) }
            }
        }
    }

    // MARK: Snowplow

    func setPlow(_ on: Bool) {
        plowOn = on
        UserDefaults.standard.set(on, forKey: "snowplow")
        plow?.node.removeFromParent()
        plow = nil
        guard on else { return }
        let p = Snowplow()
        p.node.position = CGPoint(x: p.x, y: 0)
        world.addChild(p.node)
        plow = p
    }

    /// Drive back and forth along the bottom, scraping up ground snow and tossing it ahead
    func stepPlow(_ dt: CGFloat) {
        guard let s = plow else { return }
        let oldBlade = s.x + s.dir * Snowplow.reach
        s.x += s.dir * Cfg.plowSpeed * dt
        if s.x > size.width + 60 { s.dir = -1 } else if s.x < -60 { s.dir = 1 }
        let blade = s.x + s.dir * Snowplow.reach
        s.node.position = CGPoint(x: s.x, y: sin(t * 22) * 0.4)      // engine rumble
        s.node.xScale = s.dir * Cfg.plowScale
        for w in s.wheels { w.zRotation -= Cfg.plowSpeed * dt / 6.5 }
        s.beacon.alpha = sin(t * 7) > 0 ? 1 : 0.35

        guard let g = ground else { return }
        let from = max(g.minX, min(oldBlade, blade) - 4)
        let to = min(g.minX + g.width - 0.1, max(oldBlade, blade) + 4)
        if from <= to, let c0 = g.col(at: from), let c1 = g.col(at: to) {
            for c in c0...c1 where g.h[c] > 2 {
                s.spill += g.h[c] - 2
                g.h[c] = 2
                g.dirty = true
            }
        }
        var thrown = 0
        while s.spill >= 3.5 && thrown < 4 && flakes.count < Cfg.targetFlakes + Cfg.maxClumps {
            spawnClump(at: CGPoint(x: blade + s.dir * rnd(2, 8), y: rnd(10, 24)),
                       vel: CGVector(dx: s.dir * rnd(60, 190), dy: rnd(70, 210)), sourceID: -3)
            s.spill -= 3.5
            thrown += 1
        }
        s.spill = min(s.spill, 60)

        // Loose snowballs get shoved along; snowmen are left standing
        for b in balls where b.pile === g && !b.falling && !b.dragging && b.below == nil && above(b) == nil {
            let ahead = (b.x - oldBlade) * s.dir
            let need = blade + s.dir * b.r
            guard ahead > 0, (need - b.x) * s.dir > 0, need > g.minX + b.r, need < g.minX + g.width - b.r else { continue }
            roll(b, on: g, to: need)
        }
    }

    // MARK: Fairy lights

    func setLights(_ on: Bool) {
        lightsOn = on
        UserDefaults.standard.set(on, forKey: "fairyLights")
        updateLights()
    }

    /// Hang a string of lights on every window, following it when it moves
    func updateLights() {
        guard lightsOn, let tex = tex else {
            for s in lights.values { s.remove() }
            lights.removeAll()
            return
        }
        var alive = Set<Int>()
        for (i, item) in order.enumerated() {
            alive.insert(item.id)
            let s: LightString
            if let existing = lights[item.id] { s = existing } else {
                s = LightString(parent: world)
                s.hungAt = t
                lights[item.id] = s
            }
            if s.rect != item.rect || s.animating(t) {
                s.updateSwing(t)
                s.place(in: item.rect, texture: tex)
            }
            s.applyVisibility { pt in
                if pt.y > self.size.height { return true }
                for j in 0..<i where self.order[j].rect.contains(pt) { return true }
                return false
            }
        }
        for (id, s) in lights where !alive.contains(id) {
            s.remove()
            lights[id] = nil
        }
    }

    // MARK: Dragging & snowmen

    /// The overlay normally lets every click through. Only while the mouse is over a snowball (or dragging one)
    /// does it catch clicks, so you can grab the ball without clicking the window underneath.
    func updateMouseCapture() {
        guard let w = view?.window else { return }
        let capture = dragBall != nil || pressBall != nil || ballAt(NSEvent.mouseLocation) != nil
        if w.ignoresMouseEvents == capture { w.ignoresMouseEvents = !capture }
    }

    /// The visible, resting snowball under a point (top of a stack first)
    func ballAt(_ m: CGPoint) -> Snowball? {
        var best: Snowball?
        for b in balls where !b.falling && !b.node.isHidden {
            let dx = m.x - b.x, dy = m.y - b.y
            if dx * dx + dy * dy <= (b.r + 2) * (b.r + 2), best == nil || b.y > best!.y { best = b }
        }
        return best
    }

    func above(_ b: Snowball) -> Snowball? { balls.first { $0.below === b } }

    func base(of b: Snowball) -> Snowball {
        var x = b
        while let y = x.below { x = y }
        return x
    }

    /// Balls in a stack from the bottom up
    func stack(from base: Snowball) -> [Snowball] {
        var out = [base]
        while let a = above(out.last!), out.count < 10 { out.append(a) }
        return out
    }

    /// Pressing on a ball does nothing yet: a click dresses a snowman, moving the mouse picks the ball up
    override func mouseDown(with event: NSEvent) {
        let m = event.location(in: self)
        guard let b = ballAt(m) else { return }
        pressBall = b
        pressPoint = m
        activeBall = nil
    }

    func pickUp(_ b: Snowball, at m: CGPoint) {
        // Anything stacked on top of the grabbed ball tumbles off
        var a = above(b)
        while let x = a {
            a = above(x)
            x.drop(vel: CGVector(dx: rnd(-50, 50), dy: rnd(40, 100)))
        }
        removeDecor(stackOf: b)
        b.pile = nil
        b.below = nil
        b.dragging = true
        b.node.zPosition = 8                 // in front while dragging
        dragBall = b
        activeBall = nil
        dragOffset = CGPoint(x: b.x - m.x, y: b.y - m.y)
        dragTarget = m
        dragVel = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        let m = event.location(in: self)
        if let b = pressBall, hypot(m.x - pressPoint.x, m.y - pressPoint.y) > 4 {
            pressBall = nil
            if balls.contains(where: { $0 === b }) && !b.falling { pickUp(b, at: pressPoint) }
        }
        dragTarget = m
    }

    override func mouseUp(with event: NSEvent) {
        if let b = pressBall {                       // a click without dragging
            pressBall = nil
            if let head = snowmanHead(of: b) { onSnowmanClick?(head) }
            return
        }
        guard let b = dragBall else { return }
        dragBall = nil
        b.dragging = false
        if let target = stackTarget(for: b) {
            b.below = target
            b.vel = .zero
            let st = stack(from: base(of: b))
            for (i, x) in st.enumerated() { x.node.zPosition = 6.5 + CGFloat(i) * 0.3 }
            if st.count == 3 { makeSnowman(st) }
        } else {
            b.node.zPosition = 6.5
            // Let go: it falls (with a bit of the throw) and lands on whatever is below
            b.drop(vel: CGVector(dx: max(-600, min(600, dragVel.dx * 0.5)),
                                 dy: max(-400, min(400, dragVel.dy * 0.5))))
        }
    }

    func stepDrag(_ b: Snowball, _ dt: CGFloat) {
        let target = CGPoint(x: dragTarget.x + dragOffset.x, y: dragTarget.y + dragOffset.y)
        if dt > 0 {
            let v = CGVector(dx: (target.x - b.x) / dt, dy: (target.y - b.y) / dt)
            dragVel = CGVector(dx: dragVel.dx * 0.7 + v.dx * 0.3, dy: dragVel.dy * 0.7 + v.dy * 0.3)
        }
        b.specks.zRotation -= (target.x - b.x) / b.r
        b.x = target.x
        b.y = target.y
        lastMouse = NSEvent.mouseLocation
    }

    /// A ball dropped just above another ball (that isn't already a full snowman) gets stacked on it
    func stackTarget(for b: Snowball) -> Snowball? {
        var best: Snowball?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for c in balls where c !== b && !c.falling && !c.dragging && !c.node.isHidden {
            guard above(c) == nil, stack(from: base(of: c)).count < 3 else { continue }
            let dx = abs(b.x - c.x), dy = b.y - c.y
            guard dx < c.r * 0.9 + b.r * 0.3, dy > 0, dy < c.r + b.r + 30 else { continue }
            if dx < bestDist { best = c; bestDist = dx }
        }
        return best
    }

    func removeDecor(stackOf b: Snowball) {
        for x in stack(from: base(of: b)) {
            x.decor?.removeFromParent()
            x.decor = nil
        }
    }

    /// Three stacked balls become a snowman, wearing the head's own outfit or the last one picked
    func makeSnowman(_ st: [Snowball]) {
        let head = st[2]
        dress(head, in: head.outfit ?? Outfit.saved)
    }

    /// Put an outfit on the snowman whose head this is
    func dress(_ head: Snowball, in outfit: Outfit) {
        let st = stack(from: base(of: head))
        guard st.count == 3, st[2] === head else { return }
        removeDecor(stackOf: head)
        head.outfit = outfit
        let h = Painter.head(R: head.r, outfit: outfit)
        head.node.addChild(h)
        head.decor = h
        let body = Painter.body(R: st[1].r, outfit: outfit)
        st[1].node.addChild(body)
        st[1].decor = body
    }

    /// The head of the intact snowman this ball belongs to, if it is part of one
    func snowmanHead(of b: Snowball) -> Snowball? {
        let st = stack(from: base(of: b))
        return st.count == 3 && st[2].decor != nil ? st[2] : nil
    }

    /// The most recently built snowman that is still standing
    func latestSnowman() -> Snowball? {
        balls.last { !$0.falling && $0.below != nil && snowmanHead(of: $0) === $0 }
    }

    /// A ready-made snowman on a free, visible spot: the bottom of the screen if it can be seen,
    /// otherwise the top of a window. Returns nil if there is no room anywhere.
    func buildSnowman() -> Snowball? {
        var surfaces: [Pile] = []
        if let g = ground { surfaces.append(g) }
        surfaces += order.compactMap { piles[$0.id] }
        let radii: [CGFloat] = [Cfg.ballMaxRadius, 21, 16]
        let height: CGFloat = 150
        for p in surfaces where p.topY + height < size.height {
            let free = stride(from: CGFloat(60), through: p.width - 60, by: 12).map { p.minX + $0 }.filter { x in
                stride(from: x - 30, through: x + 30, by: Cfg.colW).allSatisfy { p.col(at: $0).map { !p.occ[$0] } ?? false }
                    && !balls.contains { $0.pile === p && abs($0.x - x) < 100 }
            }
            guard let x = free.randomElement() else { continue }
            var stacked: [Snowball] = []
            for (i, r) in radii.enumerated() {
                let b = Snowball(body: ballTex!, specks: speckTex!)
                b.r = r
                b.x = x
                if let under = stacked.last {
                    b.below = under
                    b.y = under.y + under.r + r * 0.82
                } else {
                    b.pile = p
                    b.y = p.topY + r - 1.5
                }
                b.node.zPosition = 6.5 + CGFloat(i) * 0.3
                b.layout()
                world.addChild(b.node)
                balls.append(b)
                stacked.append(b)
            }
            makeSnowman(stacked)
            trimBalls()
            return stacked[2]
        }
        return nil
    }

    // MARK: Snowballs

    /// Is the mouse inside the snow band of this pile (a bit below the edge up to a bit above the snow)?
    func mouseOver(_ p: Pile, _ m: CGPoint) -> Bool {
        guard let c = p.col(at: m.x), !p.occ[c] else { return false }
        return m.y >= p.topY - 6 && m.y <= p.topY + p.h[c] + 14
    }

    /// Which snow surface is the mouse hovering over? Dock first, then windows front to back, then the ground.
    func surfaceUnderMouse(_ m: CGPoint) -> Pile? {
        // Hovering over a snowball counts as hovering over the snow it sits on. Without this, a big ball
        // stops rolling as soon as the cursor rises above the thin snow band, which makes pushing jerky.
        for b in balls where !b.falling && !b.dragging && !b.node.isHidden && b.below == nil {
            guard let p = b.pile, abs(m.x - b.x) < b.r + 8 else { continue }
            if m.y >= p.topY - 6 && m.y <= p.topY + 2 * b.r + 8 { return p }
        }
        if let d = dockPile, mouseOver(d, m) { return d }
        if let dr = dockRect, dr.contains(m) { return nil }
        for item in order {
            if let p = piles[item.id], mouseOver(p, m) { return p }
            if item.rect.contains(m) { return nil }      // over a window's content
        }
        if let g = ground, mouseOver(g, m) { return g }
        return nil
    }

    func updateRolling() {
        let m = NSEvent.mouseLocation     // same coordinates as the scene (origin bottom-left of main screen)
        let dx = m.x - lastMouse.x
        lastMouse = m
        guard let p = surfaceUnderMouse(m) else { activeBall = nil; return }
        guard abs(dx) > 0.2 else { return }

        // Keep rolling the current ball, pick up a resting one under the mouse, or start a new one
        if let b = activeBall, b.pile === p, above(b) == nil, abs(b.x - (m.x - dx)) < b.r + 25 {   // ball was at the previous mouse x
            // keep it
        } else if let b = balls.first(where: { !$0.falling && $0.pile === p && abs($0.x - m.x) < $0.r + 10 }) {
            guard above(b) == nil else { activeBall = nil; return }   // don't roll the bottom of a snowman
            activeBall = b
        } else if let c = p.col(at: m.x), p.h[c] > 1.5 {
            let b = Snowball(body: ballTex!, specks: speckTex!)
            b.x = m.x
            b.pile = p
            b.y = p.topY + b.r - 1.5
            b.layout()
            world.addChild(b.node)
            balls.append(b)
            activeBall = b
            trimBalls()
        } else {
            activeBall = nil
            return
        }
        guard let b = activeBall else { return }

        // Move the ball to the mouse, staying on the surface
        let lo = p.minX + b.r, hi = p.minX + p.width - b.r
        let newX = lo < hi ? min(max(m.x, lo), hi) : b.x
        let moved = newX - b.x
        guard abs(moved) > 0.01 else { return }
        let oldX = b.x
        roll(b, on: p, to: newX)
        push(from: b, oldX: oldX, dir: moved > 0 ? 1 : -1, on: p)
    }

    /// Roll a ball to newX: it picks up snow from the columns it passes over and grows
    func roll(_ b: Snowball, on p: Pile, to newX: CGFloat) {
        let moved = newX - b.x
        guard abs(moved) > 0.01 else { return }
        if b.r < Cfg.ballMaxRadius {
            var collected: CGFloat = 0
            let from = min(b.x, newX) - b.r * 0.8
            let to = max(b.x, newX) + b.r * 0.8
            let frac = min(0.6, 0.6 * abs(moved) / (1.6 * b.r))
            if let c0 = p.col(at: max(from, p.minX)), let c1 = p.col(at: min(to, p.minX + p.width - 0.1)), c0 <= c1 {
                for c in c0...c1 where !p.occ[c] {
                    let take = p.h[c] * frac
                    p.h[c] -= take
                    collected += take
                }
                p.dirty = true
            }
            // Ball area grows by the snow area it picked up
            let area = CGFloat.pi * b.r * b.r + collected * Cfg.colW * 0.8
            b.r = min(Cfg.ballMaxRadius, (area / .pi).squareRoot())
        }
        b.x = newX
        b.specks.zRotation -= moved / b.r     // roll
    }

    /// The moving ball pushes any ball it touches in front of it; that ball can push the next one, and so on.
    /// A ball pushed past the end of a surface falls off.
    func push(from b: Snowball, oldX: CGFloat, dir: CGFloat, on p: Pile) {
        // Look for balls ahead of where the pusher *was*: after a fast mouse move it may already have
        // jumped past a ball, and that ball must still be pushed instead of being passed through.
        let ahead = balls
            .filter { $0 !== b && !$0.falling && !$0.dragging && $0.pile === p && ($0.x - oldX) * dir > 0 }
            .sorted { abs($0.x - oldX) < abs($1.x - oldX) }
        var pusher = b
        for o in ahead {
            let need = pusher.x + dir * (pusher.r + o.r)     // where o must be to just touch the pusher
            guard (need - o.x) * dir > 0 else { break }       // not touching: the chain stops here
            let lo = p.minX + o.r, hi = p.minX + p.width - o.r
            if need < lo || need > hi {
                o.x = need
                o.drop(vel: CGVector(dx: dir * 140, dy: 40))  // pushed off the edge
            } else {
                roll(o, on: p, to: need)
            }
            pusher = o
        }
    }

    func trimBalls() {
        while balls.count > Cfg.maxBalls,
              let i = balls.firstIndex(where: { !$0.falling && !$0.dragging && $0.decor == nil && $0 !== activeBall
                                                && $0.below == nil && above($0) == nil }) {
            balls[i].node.removeFromParent()
            balls.remove(at: i)
        }
    }

    func stepBalls(_ dt: CGFloat) {
        var i = balls.count - 1
        while i >= 0 {
            let b = balls[i]
            var gone = false
            if b.falling {
                if b.decor != nil { b.decor?.removeFromParent(); b.decor = nil }
                b.node.zPosition = 6.5
                let prevBottom = b.y - b.r
                b.vel.dy -= Cfg.gravity * dt
                b.x += b.vel.dx * dt
                b.y += b.vel.dy * dt
                b.specks.zRotation -= b.vel.dx * dt / b.r
                if b.vel.dy < 0, let p = landingSurface(x: b.x, from: prevBottom, to: b.y - b.r) {
                    splat(b, on: p)                  // falling snowballs burst into a heap of snow
                    gone = true
                } else if b.y < -b.r * 2 || b.x < -100 || b.x > size.width + 100 {
                    gone = true
                }
            } else if b.dragging {
                // position is set by stepDrag
            } else if let under = b.below {
                if under.falling || under.dragging {
                    b.drop(vel: CGVector(dx: under.vel.dx + rnd(-40, 40), dy: max(under.vel.dy, 0) + rnd(30, 80)))
                } else {
                    b.x = under.x
                    b.y = under.y + under.r + b.r * 0.82   // sits slightly sunk into the ball below
                    b.node.isHidden = under.node.isHidden
                }
            } else if let p = b.pile {
                if let c = p.col(at: b.x) {
                    b.node.isHidden = p.occ[c]     // hidden behind a window in front
                } else {
                    b.node.isHidden = true
                }
                b.y = p.topY + b.r - 1.5           // sits slightly sunk into the snow
            } else {
                b.drop(vel: .zero)                 // lost its support (e.g. the ball below was removed)
            }
            if gone {
                b.node.removeFromParent()
                balls.remove(at: i)
            } else {
                b.layout()
            }
            i -= 1
        }
    }

    /// First surface a falling ball hits between two heights: the Dock, then window tops (front to back),
    /// then the bottom of the screen. Returns nil if it hits nothing this frame.
    func landingSurface(x: CGFloat, from top: CGFloat, to bottom: CGFloat) -> Pile? {
        func crosses(_ p: Pile) -> Bool {
            guard let c = p.col(at: x), !p.occ[c] else { return false }
            let s = p.surface(c)
            return top >= s && bottom < s
        }
        if let d = dockPile, crosses(d) { return d }
        for item in order {
            if let p = piles[item.id], crosses(p) { return p }
        }
        // The ground catches everything that reaches the bottom, even where a window covers it
        if let g = ground, let c = g.col(at: x), bottom < g.surface(c) { return g }
        return nil
    }

    /// A falling ball bursts where it lands: its snow becomes a mound on that surface, plus a puff of powder
    func splat(_ b: Snowball, on p: Pile) {
        if let c0 = p.col(at: b.x) {
            let snow = CGFloat.pi * b.r * b.r * 0.7 / Cfg.colW     // ball area -> total column height
            let half = max(2, Int(b.r * 1.4 / Cfg.colW))
            var sum: CGFloat = 0
            for o in -half...half { sum += 1 - abs(CGFloat(o)) / CGFloat(half + 1) }
            for o in -half...half {
                let i = c0 + o
                guard i >= 0, i < p.count, !p.occ[i] else { continue }
                let w = (1 - abs(CGFloat(o)) / CGFloat(half + 1)) / sum
                p.h[i] = min(p.caps[i], p.h[i] + snow * w)
            }
            p.dirty = true
        }
        for _ in 0..<min(14, Int(b.r * 0.6) + 2) {
            spawnClump(at: CGPoint(x: b.x + rnd(-b.r, b.r), y: b.y - b.r * 0.5 + rnd(0, b.r * 0.5)),
                       vel: CGVector(dx: b.vel.dx * 0.2 + rnd(-90, 90), dy: rnd(60, 180)),
                       sourceID: -3)
        }
    }

    /// A falling ball comes to rest on a surface and can be rolled again from there (currently unused)
    func land(_ b: Snowball, on p: Pile) {
        b.falling = false
        b.vel = .zero
        b.pile = p
        let lo = p.minX + b.r, hi = p.minX + p.width - b.r
        if lo < hi { b.x = min(max(b.x, lo), hi) }
        b.y = p.topY + b.r - 1.5
    }

    /// A falling snowball bursts into loose snow when it hits the ground
    func poof(_ b: Snowball) {
        let n = min(40, Int(b.r * 1.6))
        for _ in 0..<n {
            spawnClump(at: CGPoint(x: b.x + rnd(-b.r, b.r), y: b.y + rnd(-b.r * 0.5, b.r * 0.5)),
                       vel: CGVector(dx: b.vel.dx * 0.3 + rnd(-90, 90), dy: rnd(40, 170)),
                       sourceID: -3)
        }
    }

    // Read all window frames (macOS origin is top-left, SpriteKit is bottom-left, so flip y)
    func pollWindows(dt: CGFloat) {
        let H = size.height
        var newOrder: [(id: Int, rect: CGRect)] = []
        if let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in info {
                guard let layerN = w[kCGWindowLayer as String] as? NSNumber, layerN.intValue == 0,
                      let pidN = w[kCGWindowOwnerPID as String] as? NSNumber, pidN.int32Value != myPID,
                      let numN = w[kCGWindowNumber as String] as? NSNumber,
                      let bd = w[kCGWindowBounds as String] as? NSDictionary,
                      let b = CGRect(dictionaryRepresentation: bd as CFDictionary) else { continue }
                let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
                if alpha < 0.05 || b.width < 80 || b.height < 40 { continue }
                newOrder.append((id: numN.intValue,
                                 rect: CGRect(x: b.minX, y: H - b.maxY, width: b.width, height: b.height)))
            }
        }

        // Closed / minimized windows: their snow just falls
        let alive = Set(newOrder.map { $0.id })
        for (id, pile) in piles where !alive.contains(id) {
            release(pile, vel: .zero, id: id)
            pile.remove()
            piles[id] = nil
            lastRect[id] = nil
        }

        for item in newOrder {
            let id = item.id, r = item.rect
            if let pile = piles[id], let old = lastRect[id] {
                if abs(old.width - r.width) > 0.5 {
                    // Width changed: drop the snow and start a new pile
                    release(pile, vel: .zero, id: id)
                    pile.remove()
                    piles[id] = Pile(minX: r.minX, topY: r.maxY, width: r.width, maxH: Cfg.windowPileMax, parent: world)
                } else if abs(old.minX - r.minX) > 0.3 || abs(old.maxY - r.maxY) > 0.3 {
                    // Window dragged: fling the snow off
                    let v = CGVector(dx: (r.minX - old.minX) / dt, dy: (r.maxY - old.maxY) / dt)
                    pile.minX = r.minX
                    pile.topY = r.maxY
                    release(pile, vel: v, id: id)
                }
            } else {
                piles[id] = Pile(minX: r.minX, topY: r.maxY, width: r.width, maxH: Cfg.windowPileMax, parent: world)
            }
            lastRect[id] = r
        }
        order = newOrder

        // The Dock rarely changes; checking every 0.5 s is enough
        dockAcc += dt
        if dockAcc >= 0.5 {
            dockAcc = 0
            updateDock()
        }

        computeOcclusion()
        updateLights()
        for p in piles.values { p.redraw() }
        dockPile?.redraw()
        ground?.redraw()
    }

    func updateDock() {
        var r: CGRect? = nil
        var status: String
        if let f = dockTracker.frame() {
            var s = CGRect(x: f.minX - Cfg.dockPad, y: size.height - f.maxY,
                           width: f.width + 2 * Cfg.dockPad, height: f.height)
            // The AX frame can reach a bit above the visible Dock shelf. When the Dock is always
            // shown, the space macOS reserves for it (bottom of visibleFrame) is a better top edge.
            if let screen = NSScreen.screens.first {
                let reserved = screen.visibleFrame.minY - screen.frame.minY
                if reserved > 10 && reserved < s.maxY { s.size.height = reserved - s.minY }
            }
            // Only handle a Dock that sits at the bottom of the screen and is currently on screen.
            // With auto-hide, a hidden Dock is reported below the screen edge, so it fails this check.
            if s.width > s.height && s.minY < 40 && s.maxY > 8 {
                r = s
                status = "found at x=\(Int(s.minX)) width=\(Int(s.width)) top=\(Int(s.maxY)) (AX top \(Int(size.height - f.minY)), screen \(Int(size.width))x\(Int(size.height)))"
            } else {
                status = "ignored (not at bottom or hidden), AX frame = \(f)"
            }
        } else {
            status = "not found: \(dockTracker.lastError)"
        }
        // Log only problems, and only when the status changes, so the terminal stays quiet
        let key = status.components(separatedBy: " at ").first ?? status
        if key != lastDockStatus {
            if r == nil { print("❄︎ Dock " + status) }
            lastDockStatus = key
        }
        if let old = dockRect, let r = r,
           abs(old.minX - r.minX) < 0.5, abs(old.width - r.width) < 0.5, abs(old.maxY - r.maxY) < 0.5 {
            return
        }
        // Dock resized (new app opened, magnification): drop its snow and start again
        if let p = dockPile {
            release(p, vel: .zero, id: SnowScene.dockID)
            p.remove()
            dockPile = nil
        }
        dockRect = r
        if let r = r {
            dockPile = Pile(minX: r.minX, topY: r.maxY + Cfg.dockTopOffset, width: r.width,
                            maxH: Cfg.dockPileMax, parent: world)
        }
    }

    // Parts of a window top hidden behind a front window get no snow and aren't drawn
    func computeOcclusion() {
        for (i, item) in order.enumerated() {
            guard let p = piles[item.id] else { continue }
            for c in 0..<p.count {
                let pt = CGPoint(x: p.colX(c), y: p.topY + 1)
                var o = pt.x < 0 || pt.x > size.width || pt.y > size.height
                if !o {
                    for j in 0..<i where order[j].rect.contains(pt) { o = true; break }
                }
                if o != p.occ[c] {
                    p.occ[c] = o
                    if o { p.h[c] = 0 }
                    p.dirty = true
                }
            }
        }
        if let g = ground {
            for c in 0..<g.count {
                let pt = CGPoint(x: g.colX(c), y: 1)
                var o = false
                for item in order where item.rect.contains(pt) { o = true; break }
                if o != g.occ[c] {
                    g.occ[c] = o
                    if o { g.h[c] = 0 }
                    g.dirty = true
                }
            }
        }
    }

    func stepFlakes(_ dt: CGFloat) {
        // A few sines at different frequencies add up to gusty wind
        let wind = 14 * sin(t * 0.11) + 9 * sin(t * 0.37 + 1.3) + 6 * sin(t * 0.9 + 0.4)
        var normal = 0
        var i = flakes.count - 1
        while i >= 0 {
            let f = flakes[i]
            var p = f.node.position
            let prevY = p.y

            if f.isClump {
                f.vel.dy -= Cfg.gravity * dt
                f.vel.dx *= max(0, 1 - 1.2 * dt)
                p.x += f.vel.dx * dt
                p.y += f.vel.dy * dt
            } else {
                let sway = sin(t * f.swayFreq + f.phase) * f.swayAmp
                p.x += (wind * f.windFactor + sway) * dt
                p.y += f.vel.dy * dt
                if p.x < -40 { p.x += size.width + 80 } else if p.x > size.width + 40 { p.x -= size.width + 80 }
            }

            var gone = false
            if p.y < prevY {
                // The Dock is always in front of every window, so check it first
                if let d = dockPile, let c = d.col(at: p.x),
                   !(f.isClump && f.ignoreID == SnowScene.dockID && t < f.ignoreUntil) {
                    let s = d.surface(c)
                    if prevY >= s && p.y < s {
                        d.add(at: c, amount: (f.isClump ? 1.6 : f.size * 0.16) * Cfg.dockGain)
                        gone = true
                    }
                }
                // Then check window tops, front to back
                if !gone && !f.inFront { for item in order {
                    guard let pile = piles[item.id] else { continue }
                    if f.isClump && item.id == f.ignoreID && t < f.ignoreUntil { continue }
                    guard let c = pile.col(at: p.x), !pile.occ[c] else { continue }
                    let s = pile.surface(c)
                    if prevY >= s && p.y < s {
                        pile.add(at: c, amount: f.isClump ? 1.6 : f.size * 0.16)
                        gone = true
                        break
                    }
                } }
                // Finally the bottom of the screen
                if !gone, let g = ground, let c = g.col(at: p.x), p.y < g.surface(c) {
                    if !g.occ[c] { g.add(at: c, amount: f.isClump ? 1.6 : f.size * 0.12) }
                    gone = true
                }
            }
            if !gone {
                // Flakes that fall "behind" a window disappear
                if !f.inFront {
                    for item in order where item.rect.contains(p) { gone = true; break }
                }
                if p.y < -20 { gone = true }
                if f.isClump && (p.x < -80 || p.x > size.width + 80) { gone = true }
            }

            if gone {
                recycle(at: i)
            } else {
                f.node.position = p
                if !f.isClump { normal += 1 }
            }
            i -= 1
        }

        // Top up flakes (max 6 per frame so they don't appear in a row)
        let deficit = min(6, Cfg.targetFlakes - normal)
        if deficit > 0 { for _ in 0..<deficit { spawnFlake() } }
    }
}

// MARK: - Dress-up panel

@MainActor final class Wardrobe: NSObject {
    let panel: NSPanel
    private let tabs = NSSegmentedControl(labels: Outfit.tabs, trackingMode: .selectOne, target: nil, action: nil)
    private let grid = NSStackView()
    private weak var scene: SnowScene?
    private weak var head: Snowball?
    private var outfit = Outfit.saved
    private let renderer = SKView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))   // only draws the thumbnails

    init(scene: SnowScene) {
        self.scene = scene
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 470),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        panel.title = "Dress up your snowman ⛄"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)   // above the snow
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(reload)
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 6
        let surprise = NSButton(title: "Surprise me 🎲", target: self, action: #selector(randomize))

        let content = NSView()
        for v in [tabs, grid, surprise] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            tabs.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            grid.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 14),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            surprise.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            surprise.centerXAnchor.constraint(equalTo: content.centerXAnchor),
        ])
        panel.contentView = content
        panel.center()
    }

    /// Open the panel for one snowman
    func show(for head: Snowball) {
        self.head = head
        outfit = head.outfit ?? Outfit.saved
        reload()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func reload() {
        for v in grid.arrangedSubviews { v.removeFromSuperview() }
        let tab = max(0, tabs.selectedSegment)
        var row: NSStackView?
        for (i, name) in Outfit.names[tab].enumerated() {
            var o = outfit
            o.choices[tab] = i
            let b = NSButton(title: name, target: self, action: #selector(pick(_:)))
            b.tag = i
            b.image = thumbnail(o, tab: tab)
            b.imagePosition = .imageAbove
            b.imageScaling = .scaleProportionallyDown
            b.font = .systemFont(ofSize: 11)
            b.isBordered = false
            b.wantsLayer = true
            let on = outfit.choices[tab] == i
            b.layer?.cornerRadius = 10
            b.layer?.backgroundColor = NSColor(calibratedWhite: 1, alpha: on ? 0.18 : 0.06).cgColor
            b.layer?.borderWidth = on ? 2 : 0
            b.layer?.borderColor = NSColor.systemTeal.cgColor
            b.widthAnchor.constraint(equalToConstant: 94).isActive = true
            b.heightAnchor.constraint(equalToConstant: 86).isActive = true
            if i % 4 == 0 {
                let r = NSStackView()
                r.spacing = 6
                grid.addArrangedSubview(r)
                row = r
            }
            row?.addArrangedSubview(b)
        }
    }

    /// A small picture of the choice: just the head for hats and faces, head and body for the rest
    func thumbnail(_ o: Outfit, tab: Int) -> NSImage? {
        guard let scene = scene, let body = scene.ballTex else { return nil }
        let root = SKNode()
        func ball(_ r: CGFloat, _ y: CGFloat, _ z: CGFloat, _ decor: SKNode) {
            let n = SKSpriteNode(texture: body)
            n.size = CGSize(width: r * 2, height: r * 2)
            n.position = CGPoint(x: 0, y: y)
            n.zPosition = z
            decor.position = n.position
            decor.zPosition = z + 0.2
            root.addChild(n)
            root.addChild(decor)
        }
        let crop: CGRect
        if tab < 2 {
            ball(30, 0, 0, Painter.head(R: 30, outfit: o))
            crop = CGRect(x: -48, y: -50, width: 96, height: 110)
        } else {
            ball(30, 0, 0, Painter.body(R: 30, outfit: o))
            ball(22, 44, 1, Painter.head(R: 22, outfit: o))
            crop = CGRect(x: -64, y: -34, width: 128, height: 124)
        }
        guard let tex = renderer.texture(from: root, crop: crop) else { return nil }
        return NSImage(cgImage: tex.cgImage(), size: NSSize(width: crop.width * 56 / crop.height, height: 56))
    }

    @objc private func pick(_ sender: NSButton) {
        outfit.choices[max(0, tabs.selectedSegment)] = sender.tag
        apply()
    }

    @objc private func randomize() {
        outfit = Outfit.random()
        apply()
    }

    private func apply() {
        Outfit.saved = outfit
        if let head = head {
            head.outfit = outfit
            scene?.dress(head, in: outfit)
        }
        reload()
    }
}

// MARK: - Transparent full-screen window + menu bar icon

/// Lets the very first click reach the scene even though this app is never the active app
final class OverlaySKView: SKView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class OverlayWindow: NSPanel {
    // Stop macOS from pushing the window below the menu bar
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: OverlayWindow!
    var scene: SnowScene!
    var statusItem: NSStatusItem!
    var pauseItem: NSMenuItem!
    var lightsItem: NSMenuItem!
    var plowItem: NSMenuItem!
    var wardrobe: Wardrobe?
    var userPaused = false       // paused from the menu (SpriteKit's isPaused is also set when the screen sleeps)
    var amountItems: [NSMenuItem] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.screens.first else { return }
        // A non-activating panel can take a click (to grab a snowball) without stealing focus from your apps
        window = OverlayWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true          // clicks pass straight through
        window.level = .floating                  // above normal windows, below the Dock and menu bar
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let view = OverlaySKView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.allowsTransparency = true
        view.preferredFramesPerSecond = 60
        view.ignoresSiblingOrder = true
        scene = SnowScene(size: screen.frame.size)
        scene.scaleMode = .resizeFill
        view.presentScene(scene)
        window.contentView = view
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()

        scene.onSnowmanClick = { [weak self] head in self?.openWardrobe(head) }

        setupMenu()
        // Show the how-to-play tips once, the very first time the app opens
        if !UserDefaults.standard.bool(forKey: "seenGuide") {
            UserDefaults.standard.set(true, forKey: "seenGuide")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.showGuide() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        // Stop rendering while the display sleeps or the screen is locked; otherwise SpriteKit
        // logs "no drawables available" because nothing is being shown.
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(self, selector: #selector(suspendRendering), name: name, object: nil)
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(self, selector: #selector(resumeRendering), name: name, object: nil)
        }
    }

    @objc func suspendRendering() {
        (window.contentView as? SKView)?.isPaused = true
    }

    @objc func resumeRendering() {
        // Stay paused if the user paused snow from the menu
        guard !userPaused else { return }
        (window.contentView as? SKView)?.isPaused = false
        scene.isPaused = false       // pausing the view paused the scene too
    }

    func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "❄︎"
        let menu = NSMenu()

        pauseItem = NSMenuItem(title: "Pause Snow", action: #selector(togglePause), keyEquivalent: "p")
        pauseItem.target = self
        menu.addItem(pauseItem)

        let amount = NSMenuItem(title: "Snow Amount", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (title, n) in [("Light", 120), ("Medium", 260), ("Heavy", 500)] {
            let it = NSMenuItem(title: title, action: #selector(setAmount(_:)), keyEquivalent: "")
            it.target = self
            it.tag = n
            it.state = (n == Cfg.targetFlakes) ? .on : .off
            sub.addItem(it)
            amountItems.append(it)
        }
        amount.submenu = sub
        menu.addItem(amount)

        lightsItem = NSMenuItem(title: "Fairy Lights ✨", action: #selector(toggleLights), keyEquivalent: "l")
        lightsItem.target = self
        lightsItem.state = scene.lightsOn ? .on : .off
        menu.addItem(lightsItem)

        plowItem = NSMenuItem(title: "Snowplow 🚜", action: #selector(togglePlow), keyEquivalent: "s")
        plowItem.target = self
        plowItem.state = scene.plowOn ? .on : .off
        menu.addItem(plowItem)

        let build = NSMenuItem(title: "Build a Snowman ⛄", action: #selector(buildSnowman), keyEquivalent: "b")
        build.target = self
        menu.addItem(build)

        let dressUp = NSMenuItem(title: "Dress Up Snowman…", action: #selector(dressUpSnowman), keyEquivalent: "d")
        dressUp.target = self
        menu.addItem(dressUp)

        let clear = NSMenuItem(title: "Clear Snow", action: #selector(clearSnow), keyEquivalent: "c")
        clear.target = self
        menu.addItem(clear)

        let guide = NSMenuItem(title: "How to Play ❔", action: #selector(showGuide), keyEquivalent: "")
        guide.target = self
        menu.addItem(guide)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    @objc func togglePause() {
        userPaused.toggle()
        scene.isPaused = userPaused
        (window.contentView as? SKView)?.isPaused = userPaused
        if userPaused {
            window.orderOut(nil)
            pauseItem.title = "Resume Snow"
        } else {
            window.orderFrontRegardless()
            pauseItem.title = "Pause Snow"
        }
    }

    @objc func setAmount(_ sender: NSMenuItem) {
        Cfg.targetFlakes = sender.tag
        for it in amountItems { it.state = (it === sender) ? .on : .off }
    }

    @objc func clearSnow() { scene.clearAll() }

    /// A small how-to-play note: the app has no window or Dock icon, so this is where people learn the tricks
    @objc func showGuide() {
        let alert = NSAlert()
        alert.messageText = "Welcome to WinterIsComing ❄️"
        alert.informativeText = """
        It's snowing on your desktop! Here's what you can do:

        ⚪  Roll a snowball: slide your mouse sideways over snow
        🎳  Push it: roll one snowball into another
        🖐️  Carry it: hold the left mouse button on a snowball and drag
        ⛄  Build a snowman: stack three snowballs, or use ❄︎ menu → Build a Snowman
        🎩  Dress it up: click a snowman to change its hat, face, arms and clothes
        🪟  Make snow fly: drag a window
        ✨  Hang fairy lights: ❄︎ menu → Fairy Lights

        Find everything under the ❄︎ in your menu bar. To get snow on the Dock too, allow this app in System Settings → Privacy & Security → Accessibility.
        """
        alert.addButton(withTitle: "Let it snow!")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc func toggleLights() {
        scene.setLights(!scene.lightsOn)
        lightsItem.state = scene.lightsOn ? .on : .off
    }

    @objc func togglePlow() {
        scene.setPlow(!scene.plowOn)
        plowItem.state = scene.plowOn ? .on : .off
    }

    func openWardrobe(_ head: Snowball) {
        if wardrobe == nil { wardrobe = Wardrobe(scene: scene) }
        wardrobe?.show(for: head)
    }

    @objc func buildSnowman() {
        if userPaused { togglePause() }
        if scene.buildSnowman() == nil { noRoom() }
    }

    @objc func dressUpSnowman() {
        if userPaused { togglePause() }
        if let head = scene.latestSnowman() ?? scene.buildSnowman() { openWardrobe(head) } else { noRoom() }
    }

    func noRoom() {
        let alert = NSAlert()
        alert.messageText = "No room for a snowman"
        alert.informativeText = "Move or minimize a window so there is some free space, then try again."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc func screensChanged() {
        guard let screen = NSScreen.screens.first else { return }
        window.setFrame(screen.frame, display: true)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // no Dock icon
    app.run()
}
