import SwiftUI
import HYSCore

/// The tail of a chat bubble (screen B's SVG path, 26×20).
struct BubbleTail: Shape {
    func path(in r: CGRect) -> Path {
        let sx = r.width / 26, sy = r.height / 20
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
        var path = Path()
        path.move(to: p(8, 2))
        path.addCurve(to: p(0.5, 19.6), control1: p(8, 12), control2: p(5, 17.5))
        path.addCurve(to: p(15.5, 15.6), control1: p(5, 20), control2: p(11, 18.5))
        path.closeSubpath()
        return path
    }
}

enum BubbleSide { case left, right }

/// A rounded bubble with a tail at the bottom corner on its side.
struct ChatBubble<Fill: ShapeStyle, Content: View>: View {
    let side: BubbleSide
    let fill: Fill
    let tail: Color
    var padding = EdgeInsets(top: 6, leading: 16.6, bottom: 8, trailing: 14)
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .background(alignment: side == .left ? .bottomLeading : .bottomTrailing) {
                BubbleTail().fill(tail)
                    .frame(width: 26, height: 20)
                    .scaleEffect(x: side == .left ? 1 : -1, y: 1)
                    .offset(x: side == .left ? -8 : 8, y: 1)
            }
            .background(RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous).fill(fill))
    }
}

/// What the contractor said, with the spoken price marked yellow.
struct QuoteBubble: View {
    let text: String

    var body: some View {
        ChatBubble(side: .left, fill: LinearGradient(colors: [Theme.greyA, Theme.greyB], startPoint: .top, endPoint: .bottom), tail: Theme.greyB) {
            Text(Self.attributed(text))
                .font(.system(size: 16.4))
                .foregroundStyle(Theme.inkText)
                .lineSpacing(1.2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func attributed(_ text: String) -> AttributedString {
        var out = AttributedString("“")
        var cursor = text.startIndex
        for r in FeedBuilder.priceRanges(in: text) where r.lowerBound >= cursor {
            out += AttributedString(String(text[cursor..<r.lowerBound]))
            var mark = AttributedString(String(text[r]))
            mark.backgroundColor = Theme.highlight
            out += mark
            cursor = r.upperBound
        }
        out += AttributedString(String(text[cursor...]) + "”")
        return out
    }
}

/// A right-hand bubble: a line added to the estimate, an unpriced item, an excluded one, or an Ask-now card.
struct ResultBubble: View {
    let bubble: Bubble

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            if bubble.needsCheck {
                Text("?")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.inkAmber)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Theme.amberA))
                    .accessibilityLabel("Needs a check")
            }
            switch bubble.kind {
            case .ask:
                ChatBubble(side: .right, fill: LinearGradient(colors: [Theme.amberA, Theme.amberB], startPoint: .leading, endPoint: .trailing),
                           tail: Theme.amberB, padding: EdgeInsets(top: 6, leading: 17, bottom: 7.5, trailing: 15)) {
                    Text(bubble.text)
                        .font(.system(size: 16.5, weight: .medium))
                        .tracking(-0.3)
                        .foregroundStyle(Theme.inkAmber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .added, .notPriced, .excluded:
                ChatBubble(side: .right,
                           fill: LinearGradient(stops: [.init(color: Theme.purpleA, location: 0), .init(color: Theme.purpleMid, location: 0.55),
                                                        .init(color: Theme.purpleB, location: 1)], startPoint: .topLeading, endPoint: .bottomTrailing),
                           tail: Theme.purpleB, padding: EdgeInsets(top: 6, leading: 15.8, bottom: 8, trailing: 13)) {
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        Text(bubble.text)
                            .font(.system(size: 15.9))
                            .foregroundStyle(.white)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                        if let s = bubble.source { SourceMark(tag: s) }
                    }
                }
                .opacity(bubble.kind == .excluded ? 0.85 : 1)
            }
        }
    }
}

/// Small mark: answered on the phone, checked in the cloud, or answered by the cloud.
struct SourceMark: View {
    let tag: SourceTag

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white.opacity(tag == .checking ? 0.45 : 0.72))
            .accessibilityLabel(label)
    }

    var symbol: String {
        switch tag {
        case .device: "iphone"
        case .checking: "icloud"
        case .cloudAgreed: "checkmark.icloud"
        case .cloud: "icloud.fill"
        }
    }

    var label: String {
        switch tag {
        case .device: "Read on this phone"
        case .checking: "Checking in the cloud"
        case .cloudAgreed: "Read on this phone, the cloud check agreed"
        case .cloud: "Read by the cloud model"
        }
    }
}

/// While a sentence is being read: three dots on the right.
struct ReadingBubble: View {
    var body: some View {
        ChatBubble(side: .right, fill: Theme.purpleA.opacity(0.35), tail: Theme.purpleA.opacity(0.35),
                   padding: EdgeInsets(top: 8, leading: 14, bottom: 9, trailing: 14)) {
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.purpleB.opacity(0.7)).frame(width: 6, height: 6) }
            }
        }
        .accessibilityLabel("Reading the sentence")
    }
}

/// "Contractor A is speaking": the waveform and, from the recognizer, the words of the sentence being spoken.
struct LiveBubble: View {
    let speaker: String
    let volatileText: String

    var body: some View {
        ChatBubble(side: .left, fill: LinearGradient(colors: [Theme.greyA, Theme.greyB], startPoint: .top, endPoint: .bottom), tail: Theme.greyB,
                   padding: EdgeInsets(top: 5.5, leading: 22, bottom: 9, trailing: 22)) {
            VStack(alignment: .center, spacing: 0) {
                Wave().frame(width: 151.8, height: 34.2)
                if volatileText.isEmpty {
                    Text("\(speaker) is speaking")
                        .font(.system(size: 13.6, weight: .medium))
                        .tracking(-0.2)
                        .foregroundStyle(Theme.hex(0x0d0718))
                } else {
                    Text("“\(volatileText)…”")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.inkText.opacity(0.75))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: 260, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The 23 bars of screen B's waveform (sizes measured from the image), gently moving while the bridge is live.
struct Wave: View {
    static let bars: [(x: CGFloat, y: CGFloat, h: CGFloat)] = [
        (89.25, 1214, 7), (99.25, 1212, 11), (109.25, 1208, 19), (121.25, 1208, 18), (133.25, 1202, 31), (144.25, 1210, 15),
        (156.25, 1211, 12), (167.25, 1211, 13), (179.25, 1205, 25), (191.25, 1200, 35), (202.25, 1195, 45), (215.25, 1190, 54),
        (226.25, 1202, 31), (238.25, 1207, 21), (249.75, 1210, 15), (261.25, 1210, 15), (273.25, 1209, 17), (284.25, 1198, 39),
        (296.25, 1206, 23), (307.25, 1210, 15), (319.25, 1208, 19), (330.25, 1211, 13), (340.25, 1214, 8),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { ctx in
            Canvas { g, size in
                let sx = size.width / 262, sy = size.height / 59
                let t = ctx.date.timeIntervalSinceReferenceDate
                for (i, b) in Self.bars.enumerated() {
                    let wobble = 0.82 + 0.18 * sin(t * 5 + Double(i) * 0.9)
                    let h = b.h * wobble
                    let cy = b.y + b.h / 2
                    let rect = CGRect(x: (b.x - 86) * sx, y: (cy - h / 2 - 1187) * sy, width: 5.5 * sx, height: h * sy)
                    g.fill(Path(roundedRect: rect, cornerRadius: 2.75 * sx), with: .color(Theme.wave))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
