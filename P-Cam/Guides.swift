import SwiftUI

enum Guide: String, CaseIterable, Identifiable {
    case none = "ปิด"
    case thirds = "กฎสามส่วน"
    case phi = "Phi Grid"
    case spiral = "ก้นหอยทองคำ"
    case triangle = "สามเหลี่ยมทองคำ"
    case diagonal = "ทแยง 45°"
    case armature = "Harmonic Armature"
    case center = "กึ่งกลาง"
    case rabatment = "Rabatment"
    case square = "ตารางจัตุรัส"

    var id: String { rawValue }
}

struct GuideShape: Shape {
    let guide: Guide

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            p.move(to: CGPoint(x: x1, y: y1))
            p.addLine(to: CGPoint(x: x2, y: y2))
        }
        func grid(_ positions: [CGFloat]) {
            for t in positions {
                line(w * t, 0, w * t, h)
                line(0, h * t, w, h * t)
            }
        }
        switch guide {
        case .none:
            break
        case .thirds:
            grid([1.0 / 3, 2.0 / 3])
        case .phi:
            grid([0.382, 0.618])
        case .center:
            grid([0.5])
        case .square:
            let step = min(w, h) / 6
            for x in stride(from: (w / 2).truncatingRemainder(dividingBy: step), through: w, by: step) { line(x, 0, x, h) }
            for y in stride(from: (h / 2).truncatingRemainder(dividingBy: step), through: h, by: step) { line(0, y, w, y) }
        case .rabatment:
            if h >= w {
                line(0, w, w, w)
                line(0, h - w, w, h - w)
            } else {
                line(h, 0, h, h)
                line(w - h, 0, w - h, h)
            }
        case .triangle:
            let t = h * h / (w * w + h * h)
            line(0, h, w, 0)
            line(0, 0, w * t, h - h * t)
            line(w, h, w - w * t, h * t)
        case .diagonal:
            let s = min(w, h)
            line(0, 0, s, s)
            line(w, 0, w - s, s)
            line(0, h, s, h - s)
            line(w, h, w - s, h - s)
        case .armature:
            line(0, 0, w, h)
            line(w, 0, 0, h)
            for x in [0, w] {
                line(x, 0, w / 2, h)
                line(x, h, w / 2, 0)
                line(x, 0, w - x, h / 2)
                line(x, h, w - x, h / 2)
            }
            p.addLines([CGPoint(x: w / 2, y: 0), CGPoint(x: w, y: h / 2), CGPoint(x: w / 2, y: h), CGPoint(x: 0, y: h / 2)])
            p.closeSubpath()
        case .spiral:
            // พิกัดบนกรอบ 178 x 110 (≈ 1.618) แล้วยืดให้เต็มกรอบภาพ
            let tall = h > w
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                tall ? CGPoint(x: y / 110 * w, y: x / 178 * h) : CGPoint(x: x / 178 * w, y: y / 110 * h)
            }
            let k: CGFloat = 0.5523
            func arc(from a: CGPoint, to b: CGPoint, corner c: CGPoint) {
                p.addCurve(to: b,
                           control1: CGPoint(x: a.x + (c.x - a.x) * k, y: a.y + (c.y - a.y) * k),
                           control2: CGPoint(x: b.x + (c.x - b.x) * k, y: b.y + (c.y - b.y) * k))
            }
            let ends = [at(0, 110), at(110, 0), at(178, 68), at(136, 110), at(110, 84), at(126, 68), at(136, 78), at(130, 84)]
            let corners = [at(0, 0), at(178, 0), at(178, 110), at(110, 110), at(110, 68), at(136, 68), at(136, 84)]
            p.move(to: ends[0])
            for i in corners.indices { arc(from: ends[i], to: ends[i + 1], corner: corners[i]) }
        }
        return p.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

struct GuideView: View {
    let guide: Guide
    /// 0...3 พลิกซ้ายขวา / บนล่าง (มีผลกับก้นหอยและสามเหลี่ยม)
    let flip: Int

    var body: some View {
        GuideShape(guide: guide)
            .stroke(.white.opacity(0.75), lineWidth: 1)
            .shadow(color: .black.opacity(0.6), radius: 1)
            .scaleEffect(x: flip & 1 == 0 ? 1 : -1, y: flip & 2 == 0 ? 1 : -1)
            .allowsHitTesting(false)
    }
}

struct LevelView: View {
    let roll: Double

    var body: some View {
        // ห่างจากแนวตั้งหรือแนวนอนที่ใกล้ที่สุดกี่องศา
        let off = abs(roll - (roll / 90).rounded() * 90)
        let straight = off < 1
        Rectangle()
            .fill(straight ? Color.green : .yellow)
            .frame(width: 110, height: 1.5)
            .rotationEffect(.degrees(-roll))
            .opacity(off > 20 ? 0 : 0.9)
            .allowsHitTesting(false)
    }
}

struct HistogramView: View {
    let bins: [Float]

    var body: some View {
        Canvas { context, size in
            var path = Path()
            let step = size.width / CGFloat(bins.count)
            for (i, value) in bins.enumerated() {
                let height = size.height * CGFloat(value)
                path.addRect(CGRect(x: CGFloat(i) * step, y: size.height - height, width: step, height: height))
            }
            context.fill(path, with: .color(.white.opacity(0.85)))
        }
        .frame(width: 84, height: 36)
        .background(.black.opacity(0.4))
        .allowsHitTesting(false)
        .accessibilityLabel("ฮิสโตแกรม")
    }
}
