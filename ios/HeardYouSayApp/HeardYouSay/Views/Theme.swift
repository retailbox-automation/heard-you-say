import SwiftUI

/// Colours and sizes measured from screen B (docs/ui/2026-11-24-screens/heard-you-say/html-B, notes-variant-B.md).
enum Theme {
    static func hex(_ v: UInt32, _ alpha: Double = 1) -> Color {
        Color(.sRGB, red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255, opacity: alpha)
    }

    static let bg0 = hex(0xebe0fc)
    static let bg1 = hex(0xf0e7fc)
    static let bg2 = hex(0xf5effd)
    static let ink = hex(0x160530)
    static let inkLabel = hex(0x170528)
    static let inkText = hex(0x0c0812)
    static let inkAmber = hex(0x100b0a)
    static let inkMuted = hex(0x5a4682)
    static let cardA = hex(0xebdffc)
    static let cardB = hex(0xe3d4fb)
    static let cardC = hex(0xdccbf9)
    static let pillYouA = hex(0xa670df)
    static let pillYouB = hex(0x985bd7)
    static let pillHeard = hex(0xefe5fd)
    static let greyA = hex(0xe5e3ed)
    static let greyB = hex(0xe0dee7)
    static let purpleA = hex(0x9458d4)
    static let purpleMid = hex(0x8d4fcd)
    static let purpleB = hex(0x8545c6)
    static let amberA = hex(0xfed384)
    static let amberB = hex(0xfbcb77)
    static let highlight = hex(0xfcec45)
    static let wave = hex(0x9449da)
    static let dockA = hex(0xeee2fd)
    static let dockB = hex(0xebe0fd)
    static let dockLine = hex(0xdccef8)
    static let divider = hex(0xa891cf)
    static let buttonA = hex(0x8d4cd0)
    static let buttonB = hex(0x7630c1)

    static let background = LinearGradient(stops: [
        .init(color: bg0, location: 0), .init(color: hex(0xeee3fd), location: 0.05), .init(color: bg1, location: 0.095),
        .init(color: bg2, location: 0.21), .init(color: bg2, location: 1),
    ], startPoint: .top, endPoint: .bottom)

    static let bubbleRadius: CGFloat = 17.4
}
