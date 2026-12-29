// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

#if canImport(MetalKit) && canImport(SwiftUI)
import SIGINTProfiles
import SwiftUI

// MARK: Schematic symbols for the signal chain

/// A small schematic symbol drawn in the left-hand gutter of the Signal
/// Chain tab, so the stages read as a diagram from the antenna (top) down
/// to the receiver (bottom). Signal flows downwards, so amplifier
/// triangles point down. The symbols are simple drawn shapes in the style
/// of common schematic conventions.
enum SchematicSymbol: Equatable {
    case antenna
    case component(ChainComponent.Kind)
    /// A filter built into the receiver, switched on (an RSPduo notch).
    case receiverFilter
    case receiver

    var accessibilityName: String {
        switch self {
        case .antenna: return "Antenna"
        case .component(let kind): return kind.label
        case .receiverFilter: return "Receiver filter"
        case .receiver: return "Receiver"
        }
    }
}

/// One column of the diagram: the connecting line through the full height
/// of its row, with the symbol centred on it.
struct SchematicGutter: View {
    let symbol: SchematicSymbol
    var lineAbove = true
    var lineBelow = true
    var dimmed = false

    static let width: CGFloat = 34

    var body: some View {
        Canvas { context, size in
            let x = size.width / 2
            let y = size.height / 2
            let half: CGFloat = 11
            let line = GraphicsContext.Shading.color(.secondary)
            var wire = Path()
            if lineAbove {
                wire.move(to: CGPoint(x: x, y: 0))
                wire.addLine(to: CGPoint(x: x, y: y - half))
            }
            if lineBelow {
                wire.move(to: CGPoint(x: x, y: y + half))
                wire.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(wire, with: line, lineWidth: 1.5)

            var symbolContext = context
            if dimmed { symbolContext.opacity = 0.35 }
            SchematicSymbolDrawing.draw(symbol, in: &symbolContext,
                                        box: CGRect(x: x - half, y: y - half, width: 2 * half, height: 2 * half))
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .accessibilityLabel(symbol.accessibilityName)
        .help(symbol.accessibilityName)
    }
}

enum SchematicSymbolDrawing {
    static func draw(_ symbol: SchematicSymbol, in context: inout GraphicsContext, box r: CGRect) {
        let ink = GraphicsContext.Shading.foreground
        let width: CGFloat = 1.5
        let cx = r.midX
        var p = Path()

        /// The wire through the symbol, top to bottom, with an optional gap.
        func through(gapFrom top: CGFloat? = nil, to bottom: CGFloat? = nil) {
            if let top, let bottom {
                p.move(to: CGPoint(x: cx, y: r.minY)); p.addLine(to: CGPoint(x: cx, y: top))
                p.move(to: CGPoint(x: cx, y: bottom)); p.addLine(to: CGPoint(x: cx, y: r.maxY))
            } else {
                p.move(to: CGPoint(x: cx, y: r.minY)); p.addLine(to: CGPoint(x: cx, y: r.maxY))
            }
        }

        /// A box of the given inset, with the wire meeting it top and bottom.
        func boxed(_ inset: CGFloat) -> CGRect {
            let b = r.insetBy(dx: inset, dy: inset)
            p.addRect(b)
            p.move(to: CGPoint(x: cx, y: r.minY)); p.addLine(to: CGPoint(x: cx, y: b.minY))
            p.move(to: CGPoint(x: cx, y: b.maxY)); p.addLine(to: CGPoint(x: cx, y: r.maxY))
            return b
        }

        func sineWave(in b: CGRect, amplitude: CGFloat) -> Path {
            var wave = Path()
            let steps = 24
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let pt = CGPoint(x: b.minX + t * b.width, y: b.midY - amplitude * sin(t * 2 * .pi))
                if i == 0 { wave.move(to: pt) } else { wave.addLine(to: pt) }
            }
            return wave
        }

        switch symbol {
        case .antenna:
            // A stem with an open triangle (a "Y") at the top.
            p.move(to: CGPoint(x: cx, y: r.maxY)); p.addLine(to: CGPoint(x: cx, y: r.minY + 3))
            p.move(to: CGPoint(x: r.minX + 1, y: r.minY + 1))
            p.addLine(to: CGPoint(x: cx, y: r.midY + 1))
            p.addLine(to: CGPoint(x: r.maxX - 1, y: r.minY + 1))
            p.closeSubpath()

        case .receiver:
            // A box labelled RX.
            let b = CGRect(x: r.minX - 1, y: r.minY + 3, width: r.width + 2, height: r.height - 3)
            p.addRect(b)
            p.move(to: CGPoint(x: cx, y: r.minY)); p.addLine(to: CGPoint(x: cx, y: b.minY))
            context.draw(Text("RX").font(.system(size: 8, weight: .bold)), at: CGPoint(x: b.midX, y: b.midY))

        case .receiverFilter:
            // A filter box drawn dashed: it sits inside the receiver.
            let b = r.insetBy(dx: 2, dy: 3)
            var wire = Path()
            wire.move(to: CGPoint(x: cx, y: r.minY)); wire.addLine(to: CGPoint(x: cx, y: b.minY))
            wire.move(to: CGPoint(x: cx, y: b.maxY)); wire.addLine(to: CGPoint(x: cx, y: r.maxY))
            context.stroke(wire, with: ink, lineWidth: width)
            context.stroke(Path(b), with: ink, style: StrokeStyle(lineWidth: width, dash: [2.5, 2]))
            context.stroke(sineWave(in: b.insetBy(dx: 3, dy: 0), amplitude: 3), with: ink, lineWidth: 1.2)
            return

        case .component(let kind):
            switch kind {
            case .cable:
                // Coax: the conductor through a shield, with the shield grounded.
                through()
                let shield = CGRect(x: cx - 5, y: r.midY - 7, width: 10, height: 14)
                p.addEllipse(in: shield)
                p.move(to: CGPoint(x: shield.maxX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                p.addLine(to: CGPoint(x: r.maxX, y: r.midY + 4))
                p.move(to: CGPoint(x: r.maxX - 3, y: r.midY + 4)); p.addLine(to: CGPoint(x: r.maxX + 3, y: r.midY + 4))
                p.move(to: CGPoint(x: r.maxX - 1.5, y: r.midY + 6)); p.addLine(to: CGPoint(x: r.maxX + 1.5, y: r.midY + 6))

            case .splitter:
                // A junction dot, the through path, and a branch to the other port.
                through()
                let junction = CGPoint(x: cx, y: r.midY - 3)
                context.fill(Path(ellipseIn: CGRect(x: junction.x - 2.5, y: junction.y - 2.5, width: 5, height: 5)), with: ink)
                p.move(to: junction); p.addLine(to: CGPoint(x: r.maxX - 1, y: r.maxY - 4))
                p.addEllipse(in: CGRect(x: r.maxX - 2, y: r.maxY - 5, width: 4, height: 4))

            case .filter, .other:
                let b = boxed(2)
                if kind == .filter {
                    context.stroke(sineWave(in: b.insetBy(dx: 3, dy: 0), amplitude: 3), with: ink, lineWidth: 1.2)
                }

            case .preamp:
                // An amplifier triangle pointing in the direction of flow.
                p.move(to: CGPoint(x: cx, y: r.minY)); p.addLine(to: CGPoint(x: cx, y: r.minY + 2))
                p.move(to: CGPoint(x: r.minX, y: r.minY + 2))
                p.addLine(to: CGPoint(x: r.maxX, y: r.minY + 2))
                p.addLine(to: CGPoint(x: cx, y: r.maxY - 1))
                p.closeSubpath()
                p.move(to: CGPoint(x: cx, y: r.maxY - 1)); p.addLine(to: CGPoint(x: cx, y: r.maxY))

            case .attenuator:
                // A resistor zigzag in a box (a pad).
                let b = boxed(1)
                var zig = Path()
                let top = b.minY + 2, bottom = b.maxY - 2
                zig.move(to: CGPoint(x: cx, y: b.minY)); zig.addLine(to: CGPoint(x: cx, y: top))
                let n = 6
                for i in 1...n {
                    let y = top + (bottom - top) * CGFloat(i) / CGFloat(n)
                    let x = i == n ? cx : cx + (i % 2 == 1 ? 4 : -4)
                    zig.addLine(to: CGPoint(x: x, y: y))
                }
                zig.addLine(to: CGPoint(x: cx, y: b.maxY))
                context.stroke(zig, with: ink, lineWidth: 1.2)

            case .biasTee:
                // A series capacitor, with DC fed in from the side through an inductor.
                let gapTop = r.midY + 1, gapBottom = r.midY + 5
                through(gapFrom: gapTop, to: gapBottom)
                p.move(to: CGPoint(x: cx - 6, y: gapTop)); p.addLine(to: CGPoint(x: cx + 6, y: gapTop))
                p.move(to: CGPoint(x: cx - 6, y: gapBottom)); p.addLine(to: CGPoint(x: cx + 6, y: gapBottom))
                let tap = CGPoint(x: cx, y: r.minY + 4)
                p.move(to: tap); p.addLine(to: CGPoint(x: cx + 3, y: tap.y))
                for i in 0..<3 {
                    let start = cx + 3 + CGFloat(i) * 4
                    p.addArc(center: CGPoint(x: start + 2, y: tap.y), radius: 2,
                             startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                }
                context.draw(Text("+").font(.system(size: 8, weight: .bold)), at: CGPoint(x: r.maxX + 3, y: tap.y + 6))

            case .balun:
                // A transformer: two windings, drawn as overlapping circles.
                p.move(to: CGPoint(x: cx, y: r.minY)); p.addLine(to: CGPoint(x: cx, y: r.minY + 2))
                p.addEllipse(in: CGRect(x: cx - 5.5, y: r.minY + 2, width: 11, height: 11))
                p.addEllipse(in: CGRect(x: cx - 5.5, y: r.maxY - 13, width: 11, height: 11))
                p.move(to: CGPoint(x: cx, y: r.maxY - 2)); p.addLine(to: CGPoint(x: cx, y: r.maxY))

            case .limiter:
                // A diode from the line to ground.
                through()
                let y = r.midY - 4
                context.fill(Path(ellipseIn: CGRect(x: cx - 2, y: y - 2, width: 4, height: 4)), with: ink)
                p.move(to: CGPoint(x: cx, y: y)); p.addLine(to: CGPoint(x: r.maxX + 1, y: y))
                p.addLine(to: CGPoint(x: r.maxX + 1, y: y + 2))
                var diode = Path()
                diode.move(to: CGPoint(x: r.maxX - 3, y: y + 2))
                diode.addLine(to: CGPoint(x: r.maxX + 5, y: y + 2))
                diode.addLine(to: CGPoint(x: r.maxX + 1, y: y + 8))
                diode.closeSubpath()
                context.fill(diode, with: ink)
                p.move(to: CGPoint(x: r.maxX - 3, y: y + 8)); p.addLine(to: CGPoint(x: r.maxX + 5, y: y + 8))
                p.move(to: CGPoint(x: r.maxX + 1, y: y + 8)); p.addLine(to: CGPoint(x: r.maxX + 1, y: y + 11))
                p.move(to: CGPoint(x: r.maxX - 3, y: y + 11)); p.addLine(to: CGPoint(x: r.maxX + 5, y: y + 11))

            case .switchBox:
                // A single-pole switch: two contacts and a lever.
                let top = CGPoint(x: cx, y: r.minY + 5), bottom = CGPoint(x: cx, y: r.maxY - 5)
                p.move(to: CGPoint(x: cx, y: r.minY)); p.addLine(to: top)
                p.move(to: bottom); p.addLine(to: CGPoint(x: cx, y: r.maxY))
                p.move(to: top); p.addLine(to: CGPoint(x: cx + 7, y: bottom.y - 1))
                context.fill(Path(ellipseIn: CGRect(x: top.x - 2, y: top.y - 2, width: 4, height: 4)), with: ink)
                context.fill(Path(ellipseIn: CGRect(x: bottom.x - 2, y: bottom.y - 2, width: 4, height: 4)), with: ink)
            }
        }
        context.stroke(p, with: ink, lineWidth: width)
    }
}

/// One step of the chain diagram: the gutter symbol, then the row's content.
struct ChainDiagramRow<Content: View>: View {
    let symbol: SchematicSymbol
    var lineAbove = true
    var lineBelow = true
    var dimmed = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 10) {
            SchematicGutter(symbol: symbol, lineAbove: lineAbove, lineBelow: lineBelow, dimmed: dimmed)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
        }
        .frame(minHeight: 46)
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
