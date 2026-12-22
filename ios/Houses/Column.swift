// SPDX-License-Identifier: Apache-2.0
/*
 The column a phone keeps down one side for its clock and island (the iPhone Duo, open and closed; the hub's
 design/duo/, A). The app draws under it, and the page puts its bar in it, so the page has to be told where it is:
 inside the Houses app the house is framed, and a frame hears no safe area of its own.

 A column is an inset on one side and none on the other; a phone on its side has both, and is not one. `top` is how
 far down the system draws in it, so the page's bar starts below.
 */
import CoreGraphics

struct Column: Equatable {
    enum Side: String { case left, right }
    let side: Side
    let width: CGFloat
    let top: CGFloat

    static func of(size: CGSize, left: CGFloat, right: CGFloat, occluded: [CGRect]) -> Column? {
        let side: Side
        if right >= 40 && left <= 8 { side = .right } else if left >= 40 && right <= 8 { side = .left } else { return nil }
        let width = side == .right ? right : left
        let strip = side == .right ? CGRect(x: size.width - width, y: 0, width: width, height: size.height)
                                   : CGRect(x: 0, y: 0, width: width, height: size.height)
        let top = occluded.filter { strip.insetBy(dx: -1, dy: -1).contains($0) }.map(\.maxY).max() ?? 0
        return Column(side: side, width: width.rounded(), top: top.rounded(.up))
    }

    /// Said to the page as `window.shellColumn` and a `shell:column` event; null when there is none.
    static func script(_ c: Column?) -> String {
        let value = c.map { "{side:'\($0.side.rawValue)',width:\(Int($0.width)),top:\(Int($0.top))}" } ?? "null"
        return "window.shellColumn=\(value);dispatchEvent(new CustomEvent('shell:column',{detail:window.shellColumn}))"
    }
}
