import Foundation
import simd

/// ปรับโทนเพิ่มเติม ใช้ต่อจากฟิลเตอร์ (ค่า 0 = ไม่เปลี่ยน, ช่วง -1...1)
struct Tune: Equatable {
    var contrast: Float = 0
    var saturation: Float = 0
    var warmth: Float = 0
    var shadows: Float = 0
    var isNeutral: Bool { self == Tune() }
}

/// ตารางสี 3 มิติ: R เปลี่ยนเร็วสุด แล้ว G แล้ว B (ลำดับเดียวกับไฟล์ .cube)
struct LUT {
    let size: Int
    let values: [SIMD3<Float>]
}

/// ฟิลเตอร์หนึ่งแบบ อยากเพิ่มแบบใหม่ให้ก๊อปบรรทัดใน `builtIn` แล้วแก้ตัวเลข
struct Look: Identifiable {
    let id: String
    let name: String
    let note: String
    var temp: Float = 0
    var tint: Float = 0
    var saturation: Float = 1
    var contrast: Float = 0
    var fade: Float = 0
    var highlightDrop: Float = 0
    var shadowTone = SIMD3<Float>(0, 0, 0)
    var highlightTone = SIMD3<Float>(0, 0, 0)
    var mono: SIMD3<Float>? = nil
    var grain: Float = 0
    var vignette: Float = 0
    var lut: LUT? = nil

    static let original = Look(id: "original", name: "ต้นฉบับ", note: "สีจากกล้องตรงๆ")

    static let builtIn: [Look] = [
        original,
        Look(id: "portrait", name: "พอร์ตเทรต", note: "แนวฟิล์มเนกาทีฟ ผิวอุ่น นุ่ม",
             temp: 0.35, saturation: 0.92, contrast: 0.10, fade: 0.025, highlightDrop: 0.01,
             shadowTone: [0, 0.008, 0.012], highlightTone: [0.02, 0.008, -0.015], grain: 0.12),
        Look(id: "chrome", name: "โครม", note: "แนวกล้องสายสตรีท สีหม่น คอนทราสต์แน่น",
             temp: -0.05, saturation: 0.72, contrast: 0.40, highlightDrop: 0.02,
             shadowTone: [-0.01, 0.0, 0.015], highlightTone: [0.012, 0.004, -0.012], grain: 0.08),
        Look(id: "slide", name: "สไลด์สด", note: "แนวฟิล์มสไลด์ สีจัด เหมาะกับวิว",
             saturation: 1.38, contrast: 0.45, shadowTone: [0, 0, 0.01], vignette: 0.15),
        Look(id: "green", name: "ฟิล์มเขียว", note: "แนวฟิล์มญี่ปุ่น เงาอมเขียว",
             temp: -0.10, tint: -0.25, saturation: 0.95, contrast: 0.12, fade: 0.04, highlightDrop: 0.01,
             shadowTone: [-0.015, 0.02, 0.012], grain: 0.18),
        Look(id: "cinema", name: "ภาพยนตร์", note: "เงาฟ้าเขียว ไฮไลต์ส้ม",
             saturation: 0.90, contrast: 0.30, fade: 0.02, highlightDrop: 0.03,
             shadowTone: [-0.05, 0.012, 0.045], highlightTone: [0.05, 0.012, -0.055], vignette: 0.25),
        Look(id: "ccd", name: "ดิจิคอม 2000", note: "แนวกล้อง CCD สีสด อมฟ้า",
             temp: -0.25, tint: 0.10, saturation: 1.15, contrast: 0.35,
             highlightTone: [0.01, 0.015, 0.025], grain: 0.10),
        Look(id: "disposable", name: "ใช้แล้วทิ้ง", note: "แนวกล้องฟิล์มใช้แล้วทิ้ง",
             temp: 0.30, saturation: 1.12, contrast: 0.35, fade: 0.045, highlightDrop: 0.02,
             shadowTone: [0.012, 0.012, 0], grain: 0.40, vignette: 0.55),
        Look(id: "instant", name: "อินสแตนท์", note: "แนวกล้องโพลารอยด์ สีจาง",
             temp: 0.20, saturation: 0.75, contrast: 0.05, fade: 0.09, highlightDrop: 0.05,
             shadowTone: [0, 0.01, 0.025], highlightTone: [0.015, 0.012, -0.03], grain: 0.15, vignette: 0.30),
        Look(id: "monosoft", name: "ขาวดำนุ่ม", note: "ไล่โทนละเอียด",
             contrast: 0.08, fade: 0.02, mono: [0.35, 0.50, 0.15], grain: 0.12),
        Look(id: "monohard", name: "ขาวดำจัด", note: "แนวฟิล์มข่าว เกรนหยาบ",
             contrast: 0.75, mono: [0.45, 0.45, 0.10], grain: 0.45, vignette: 0.25)
    ]

    static let lumaWeights = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    private static func clamp01(_ c: SIMD3<Float>) -> SIMD3<Float> {
        simd_clamp(c, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
    }

    private static func curve(_ c: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
        let x = clamp01(c)
        let s = x * x * (SIMD3<Float>(repeating: 3) - 2 * x)
        return x + amount * (s - x)
    }

    private static func balance(_ c: SIMD3<Float>, temp: Float, tint: Float) -> SIMD3<Float> {
        c * SIMD3<Float>(1 + 0.12 * temp, 1 - 0.08 * tint, 1 - 0.12 * temp)
    }

    func color(_ input: SIMD3<Float>) -> SIMD3<Float> {
        var c = Look.balance(input, temp: temp, tint: tint)
        let grayValue = simd_dot(c, mono ?? Look.lumaWeights)
        let gray = SIMD3<Float>(repeating: grayValue)
        c = mono == nil ? gray + (c - gray) * saturation : gray
        c = Look.curve(c, contrast)
        let l = simd_dot(c, Look.lumaWeights)
        c += shadowTone * ((1 - l) * (1 - l))
        c += highlightTone * (l * l)
        c = Look.clamp01(c)
        return SIMD3<Float>(repeating: fade) + c * (1 - fade - highlightDrop)
    }

    static func apply(_ tune: Tune, to input: SIMD3<Float>) -> SIMD3<Float> {
        var c = balance(input, temp: tune.warmth, tint: 0)
        let gray = SIMD3<Float>(repeating: simd_dot(c, lumaWeights))
        c = gray + (c - gray) * (1 + tune.saturation)
        c = curve(c, tune.contrast * 0.7)
        let l = simd_dot(c, lumaWeights)
        c += SIMD3<Float>(repeating: tune.shadows * 0.9 * l * (1 - l) * (1 - l))
        return clamp01(c)
    }

    /// อบฟิลเตอร์ + การปรับโทน เป็นตารางสี RGBA สำหรับ Core Image
    func bake(strength: Float, tune: Tune) -> (size: Int, data: Data) {
        let n = lut?.size ?? 33
        let step = 1 / Float(n - 1)
        var out = [Float]()
        out.reserveCapacity(n * n * n * 4)
        var index = 0
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let source = SIMD3<Float>(Float(r) * step, Float(g) * step, Float(b) * step)
                    let looked = lut?.values[index] ?? color(source)
                    var c = source + (looked - source) * strength
                    c = Look.apply(tune, to: c)
                    out.append(c.x)
                    out.append(c.y)
                    out.append(c.z)
                    out.append(1)
                    index += 1
                }
            }
        }
        return (n, out.withUnsafeBufferPointer { Data(buffer: $0) })
    }
}

enum CubeFileError: LocalizedError {
    case unreadable, unsupportedSize, incomplete

    var errorDescription: String? {
        switch self {
        case .unreadable: return "เปิดไฟล์ LUT นี้ไม่ได้"
        case .unsupportedSize: return "รองรับเฉพาะ LUT 3D ขนาด 2 ถึง 64"
        case .incomplete: return "ข้อมูลสีในไฟล์ LUT ไม่ครบ"
        }
    }
}

/// เก็บไฟล์ .cube ที่นำเข้าไว้ในเครื่อง
enum LUTStore {
    static var folder: URL {
        URL.documentsDirectory.appending(path: "LUTs", directoryHint: .isDirectory)
    }

    static func parse(_ url: URL) throws -> Look {
        guard let data = try? Data(contentsOf: url) else { throw CubeFileError.unreadable }
        let text = String(decoding: data, as: UTF8.self)
        var size = 0
        var values: [SIMD3<Float>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let first = parts.first else { continue }
            if first == "LUT_3D_SIZE", parts.count > 1 {
                size = Int(parts[1]) ?? 0
            } else if parts.count == 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                values.append(SIMD3<Float>(r, g, b))
            }
        }
        guard (2...64).contains(size) else { throw CubeFileError.unsupportedSize }
        guard values.count == size * size * size else { throw CubeFileError.incomplete }
        let name = url.deletingPathExtension().lastPathComponent
        return Look(id: "lut:" + url.lastPathComponent, name: name, note: "LUT ที่นำเข้า",
                    lut: LUT(size: size, values: values))
    }

    static func add(_ url: URL) throws -> Look {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let look = try parse(url)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: url.lastPathComponent)
        if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
        try files.copyItem(at: url, to: target)
        return look
    }

    static func loadAll() -> [Look] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { try? parse($0) }
    }

    static func delete(_ look: Look) {
        guard look.id.hasPrefix("lut:") else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: String(look.id.dropFirst(4))))
    }
}
