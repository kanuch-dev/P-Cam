import AVFoundation
import AVKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum Panel: String, CaseIterable, Identifiable {
    case ev = "EV"
    case iso = "ISO"
    case shutter = "ชัตเตอร์"
    case wb = "WB"
    case focus = "โฟกัส"
    case look = "ฟิลเตอร์"
    case tune = "โทน"
    case ghost = "ภาพแบบ"

    var id: String { rawValue }
}

struct ContentView: View {
    @StateObject private var camera = CameraModel()
    @StateObject private var ghost = GhostTemplate()
    @Environment(\.scenePhase) private var scenePhase

    @State private var panel: Panel = .ghost
    @State private var looks = Look.builtIn + LUTStore.loadAll()
    @AppStorage("look") private var lookID = "original"
    @AppStorage("strength") private var strength = 1.0
    @AppStorage("ratio") private var ratio: FrameRatio = .fourThree
    @AppStorage("guide") private var guide: Guide = .thirds
    @AppStorage("flip") private var guideFlip = 0
    @AppStorage("level") private var showsLevel = true
    @AppStorage("histogram") private var showsHistogram = true
    @AppStorage("timer") private var timerSeconds = 0
    @State private var tune = Tune()

    @State private var pickedPhoto: PhotosPickerItem?
    @State private var importsLUT = false
    @State private var countdown = 0
    @State private var countdownTask: Task<Void, Never>?
    @State private var zoomStart: CGFloat?
    @State private var focusPoint: CGPoint?
    @State private var flashesShutter = false

    private var look: Look { looks.first { $0.id == lookID } ?? .original }

    var body: some View {
        screen
            .tint(.yellow)
            // ปุ่มเพิ่มลดเสียงและปุ่ม Camera Control ใช้กดถ่ายได้
            .onCameraCaptureEvent { event in
                if event.phase == .ended { shoot() }
            }
            .fileImporter(isPresented: $importsLUT,
                          allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data, .plainText, .data]) { result in
                importLUT(result)
            }
            .alert("P-Cam", isPresented: showsAlert) {
                Button("ตกลง", role: .cancel) {}
            } message: {
                Text(camera.message ?? ghost.error ?? "")
            }
    }

    private var showsAlert: Binding<Bool> {
        Binding(
            get: { camera.message != nil || ghost.error != nil },
            set: { shown in
                guard !shown else { return }
                camera.message = nil
                ghost.error = nil
            }
        )
    }

    private var screen: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if camera.access == .denied {
                deniedView
            } else {
                VStack(spacing: 6) {
                    topBar
                    Spacer(minLength: 0)
                    viewfinder
                    Spacer(minLength: 0)
                    panelTabs
                    panelControls.frame(height: 88)
                    bottomBar
                }
                .padding(.vertical, 6)
            }
        }
        .onAppear { updateRecipe() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                camera.start()
            } else if phase == .background {
                cancelCountdown()
                camera.stop()
            }
        }
        .onChange(of: lookID) { updateRecipe() }
        .onChange(of: strength) { updateRecipe() }
        .onChange(of: ratio) { updateRecipe() }
        .onChange(of: tune) { updateRecipe() }
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                await ghost.load(item)
                pickedPhoto = nil
            }
        }
    }

    // MARK: แถบบน

    private var topBar: some View {
        HStack(spacing: 18) {
            Button {
                camera.flash = camera.flash == .off ? .auto : camera.flash == .auto ? .on : .off
            } label: {
                Image(systemName: camera.flash == .off ? "bolt.slash" : camera.flash == .auto ? "bolt.badge.automatic" : "bolt.fill")
            }
            .disabled(!camera.hasFlash || camera.isManualExposure)
            .accessibilityLabel("แฟลช")

            Button {
                timerSeconds = timerSeconds == 0 ? 3 : timerSeconds == 3 ? 10 : 0
            } label: {
                Label(timerSeconds == 0 ? "" : "\(timerSeconds)", systemImage: "timer").labelStyle(.titleAndIcon)
            }
            .accessibilityLabel("ตั้งเวลาถ่าย")

            Menu(ratio.rawValue) {
                Picker("สัดส่วนภาพ", selection: $ratio) {
                    ForEach(FrameRatio.allCases) { Text($0.rawValue).tag($0) }
                }
            }

            Spacer()

            if camera.rawAvailable {
                chip("RAW", isOn: camera.rawOn) { camera.rawOn.toggle() }
            }
            if camera.highResAvailable {
                chip("MAX", isOn: camera.highResOn) { camera.highResOn.toggle() }
            }

            Menu {
                Picker("เส้นไกด์", selection: $guide) {
                    ForEach(Guide.allCases) { Text($0.rawValue).tag($0) }
                }
                Button("พลิกเส้นไกด์", systemImage: "arrow.trianglehead.2.clockwise.rotate.90") {
                    guideFlip = (guideFlip + 1) % 4
                }
                Toggle("เส้นวัดระดับ", isOn: $showsLevel)
                Toggle("ฮิสโตแกรม", isOn: $showsHistogram)
            } label: {
                Image(systemName: "grid")
            }
            .accessibilityLabel("เส้นไกด์")
        }
        .font(.system(size: 17, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .frame(height: 34)
    }

    private func chip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .foregroundStyle(isOn ? Color.black : Color.white)
                .background(isOn ? Color.yellow : .clear, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(isOn ? Color.yellow : Color.white.opacity(0.5)))
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: ช่องมองภาพ

    private var viewfinder: some View {
        GeometryReader { area in
            ZStack {
                PreviewView(renderer: camera.renderer)
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { value in
                        let p = CGPoint(x: value.location.x / area.size.width, y: value.location.y / area.size.height)
                        camera.focusAndMeter(at: p, ratio: ratio)
                        showFocusBox(at: value.location)
                    })
                    .simultaneousGesture(MagnifyGesture()
                        .onChanged { value in
                            let start = zoomStart ?? camera.zoom
                            zoomStart = start
                            camera.setZoom(start * value.magnification)
                        }
                        .onEnded { _ in zoomStart = nil })
                GhostView(ghost: ghost)
                GuideView(guide: guide, flip: guideFlip)
                if showsLevel { LevelView(roll: camera.roll) }
                if let focusPoint {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(.yellow, lineWidth: 1.5)
                        .frame(width: 72, height: 72)
                        .position(focusPoint)
                        .allowsHitTesting(false)
                }
                if countdown > 0 {
                    Text("\(countdown)")
                        .font(.system(size: 110, weight: .light))
                        .foregroundStyle(.white)
                        .shadow(radius: 6)
                        .allowsHitTesting(false)
                }
                if flashesShutter { Color.black.allowsHitTesting(false) }
                if ghost.isEditing {
                    Rectangle().stroke(.yellow, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if showsHistogram { HistogramView(bins: camera.histogram).padding(8) }
            }
            .overlay(alignment: .topTrailing) { readout.padding(8) }
            .overlay(alignment: .bottom) { lensBar.padding(10) }
        }
        .aspectRatio(ratio.portrait, contentMode: .fit)
        .clipped()
    }

    private var readout: some View {
        HStack(spacing: 9) {
            Text(camera.isManualExposure ? "M" : "AUTO").foregroundStyle(.yellow)
            Text(shutterText(camera.shutter))
            Text(verbatim: "ISO \(Int(camera.iso))")
            if !camera.isManualExposure { Text(String(format: "EV %+.1f", camera.ev)) }
            Text(verbatim: "\(Int(camera.kelvin / 50) * 50)K")
        }
        .font(.system(size: 12, weight: .semibold).monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.black.opacity(0.45), in: Capsule())
        .allowsHitTesting(false)
    }

    private var lensBar: some View {
        HStack(spacing: 10) {
            ForEach(camera.lenses) { lens in
                let isSelected = lens == camera.lens
                Button { camera.select(lens) } label: {
                    Text(isSelected && camera.zoom > 1.05 ? String(format: "%@ ×%.1f", lens.label, camera.zoom) : lens.label)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.yellow : Color.white)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(.black.opacity(isSelected ? 0.7 : 0.5), in: Capsule())
                }
            }
        }
    }

    // MARK: แผงควบคุม

    private var panelTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(Panel.allCases) { item in
                    Button(item.rawValue) { panel = item }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(panel == item ? Color.yellow : Color.white.opacity(0.7))
                        .frame(height: 30)
                        .accessibilityAddTraits(panel == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 18)
        }
    }

    @ViewBuilder
    private var panelControls: some View {
        switch panel {
        case .ev:
            dial("ชดเชยแสง", text: String(format: "%+.1f", camera.ev),
                 value: Binding(get: { Double(camera.ev) }, set: { camera.setEV(Float(($0 * 10).rounded() / 10)) }),
                 range: Double(camera.evRange.lowerBound)...Double(camera.evRange.upperBound),
                 autoOn: camera.ev == 0 && !camera.isManualExposure) { camera.setEV(0) }
        case .iso:
            dial("ISO", text: "\(Int(camera.iso))",
                 value: logBinding(get: { Double(camera.iso) }, set: { camera.setISO(Float($0)) }),
                 range: log2(Double(camera.isoRange.lowerBound))...log2(Double(camera.isoRange.upperBound)),
                 autoOn: !camera.isManualExposure) { camera.setAutoExposure() }
        case .shutter:
            dial("ความเร็วชัตเตอร์", text: shutterText(camera.shutter),
                 value: logBinding(get: { camera.shutter }, set: { camera.setShutter($0) }),
                 range: log2(camera.shutterRange.lowerBound)...log2(camera.shutterRange.upperBound),
                 autoOn: !camera.isManualExposure) { camera.setAutoExposure() }
        case .wb:
            dial("อุณหภูมิสี", text: "\(Int(camera.kelvin / 50) * 50)K",
                 value: Binding(get: { Double(camera.kelvin) }, set: { camera.setKelvin(Float($0)) }),
                 range: 2500...9000, autoOn: !camera.isManualWB) { camera.setAutoWB() }
        case .focus:
            if camera.canManualFocus {
                dial("โฟกัส (ใกล้ → ไกล)", text: "\(Int(camera.focus * 100))",
                     value: Binding(get: { Double(camera.focus) }, set: { camera.setFocus(Float($0)) }),
                     range: 0...1, autoOn: !camera.isManualFocus) { camera.setAutoFocus() }
            } else {
                Text("เลนส์นี้ปรับโฟกัสเองไม่ได้").font(.footnote).foregroundStyle(.secondary)
            }
        case .look: lookPanel
        case .tune: tunePanel
        case .ghost: ghostPanel
        }
    }

    private func dial(_ title: String, text: String, value: Binding<Double>, range: ClosedRange<Double>,
                      autoOn: Bool, reset: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            HStack {
                Text(title).foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(text).fontWeight(.semibold).monospacedDigit()
                chip("AUTO", isOn: autoOn, action: reset)
            }
            .font(.system(size: 14))
            Slider(value: Binding(
                get: { min(max(value.wrappedValue, range.lowerBound), range.upperBound) },
                set: { value.wrappedValue = $0 }
            ), in: range)
            .accessibilityLabel(title)
            .accessibilityValue(text)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
    }

    private func logBinding(get: @escaping () -> Double, set: @escaping (Double) -> Void) -> Binding<Double> {
        Binding(get: { log2(max(get(), 0.000_001)) }, set: { set(pow(2, $0)) })
    }

    private var lookPanel: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(looks) { item in
                        Button { lookID = item.id } label: {
                            Text(item.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(item.id == look.id ? Color.black : Color.white)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(item.id == look.id ? Color.yellow : Color.white.opacity(0.14), in: Capsule())
                        }
                        .contextMenu {
                            if item.lut != nil {
                                Button("ลบ LUT นี้", systemImage: "trash", role: .destructive) { deleteLUT(item) }
                            }
                        }
                    }
                    Button { importsLUT = true } label: {
                        Label("นำเข้า LUT", systemImage: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .overlay(Capsule().stroke(.white.opacity(0.4)))
                    }
                }
                .padding(.horizontal, 18)
            }
            HStack(spacing: 10) {
                Text(look.note).lineLimit(1).foregroundStyle(.white.opacity(0.7))
                Slider(value: $strength, in: 0...1).frame(minWidth: 110)
                    .accessibilityLabel("ความเข้มฟิลเตอร์")
                Text("\(Int(strength * 100))%").monospacedDigit()
            }
            .font(.system(size: 12))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
        }
    }

    private var tunePanel: some View {
        Grid(horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                tuneSlider("คอนทราสต์", $tune.contrast)
                tuneSlider("ความสดสี", $tune.saturation)
            }
            GridRow {
                tuneSlider("ความอุ่น", $tune.warmth)
                tuneSlider("เงา", $tune.shadows)
            }
        }
        .padding(.horizontal, 18)
    }

    private func tuneSlider(_ title: String, _ value: Binding<Float>) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value.wrappedValue * 100))").monospacedDigit()
            }
            .font(.system(size: 11))
            .foregroundStyle(.white)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { value.wrappedValue = 0 }
            Slider(value: value, in: -1...1).controlSize(.mini).accessibilityLabel(title)
        }
    }

    private var ghostPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                PhotosPicker(selection: $pickedPhoto, matching: .images) {
                    Label(ghost.original == nil ? "เลือกรูปเป็นแบบ" : "เปลี่ยนรูป", systemImage: "photo")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(.yellow, in: Capsule())
                }
                if ghost.original != nil {
                    Spacer(minLength: 0)
                    icon(ghost.isVisible ? "eye" : "eye.slash", "แสดงหรือซ่อนภาพแบบ") { ghost.isVisible.toggle() }
                    icon("hand.draw", "ขยับภาพแบบ", isOn: ghost.isEditing) { ghost.isEditing.toggle() }
                    icon("scribble", "แสดงเป็นลายเส้น", isOn: ghost.showsOutline) { ghost.showsOutline.toggle() }
                    Menu {
                        Button("หมุน 90°", systemImage: "rotate.right") { ghost.angle += .degrees(90) }
                        Button("กลับซ้ายขวา", systemImage: "arrow.left.and.right") { ghost.mirrored.toggle() }
                        Button(ghost.fills ? "แสดงทั้งรูป" : "ขยายเต็มกรอบ", systemImage: "arrow.up.left.and.arrow.down.right") {
                            ghost.fills.toggle()
                        }
                        Button("คืนตำแหน่งเดิม", systemImage: "arrow.counterclockwise") { ghost.reset() }
                        Button("เอารูปออก", systemImage: "trash", role: .destructive) { ghost.remove() }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 19)).foregroundStyle(.white).frame(width: 36, height: 32)
                    }
                    .accessibilityLabel("ตัวเลือกภาพแบบ")
                }
            }
            if ghost.original == nil {
                Text("รูปจะซ้อนบนภาพสดให้จัดท่าตาม และไม่ติดไปกับรูปที่ถ่าย")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
            } else {
                HStack(spacing: 10) {
                    Text("ความชัด").foregroundStyle(.white.opacity(0.7))
                    Slider(value: $ghost.opacity, in: 0...1).accessibilityLabel("ความชัดของภาพแบบ")
                    Text("\(Int(ghost.opacity * 100))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                .font(.system(size: 13))
                .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 18)
    }

    private func icon(_ name: String, _ label: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 18))
                .foregroundStyle(isOn ? Color.yellow : Color.white)
                .frame(width: 36, height: 32)
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: แถบล่าง

    private var bottomBar: some View {
        HStack {
            Button {
                if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
            } label: {
                Group {
                    if let photo = camera.lastPhoto {
                        Image(uiImage: photo).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo.on.rectangle").foregroundStyle(.white.opacity(0.6))
                    }
                }
                .frame(width: 50, height: 50)
                .background(.white.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .accessibilityLabel("เปิดแอปรูปภาพ")

            Spacer()

            Button(action: shoot) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 72, height: 72)
                    Circle().fill(countdown > 0 ? Color.red : Color.white).frame(width: 60, height: 60)
                    if camera.isSaving { ProgressView().tint(.black) }
                }
            }
            .accessibilityLabel(countdown > 0 ? "ยกเลิกการนับถอยหลัง" : "ถ่ายภาพ")

            Spacer()

            Button { camera.selectPosition(front: !camera.isFront) } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 21))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("สลับกล้องหน้าหลัง")
        }
        .padding(.horizontal, 28)
    }

    private var deniedView: some View {
        VStack(spacing: 14) {
            Text("P-Cam ยังไม่ได้รับอนุญาตให้ใช้กล้อง").font(.headline)
            Button("เปิดการตั้งค่า") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
    }

    // MARK: การทำงาน

    private func updateRecipe() {
        var recipe = Recipe()
        recipe.ratio = ratio
        let amount = Float(strength)
        let usesLook = look.id != Look.original.id && amount > 0
        if usesLook || !tune.isNeutral {
            let baked = look.bake(strength: usesLook ? amount : 0, tune: tune)
            recipe.cubeSize = baked.size
            recipe.cubeData = baked.data
            recipe.isRec709 = look.lut != nil
        }
        if usesLook {
            recipe.grain = look.grain * amount
            recipe.vignette = look.vignette * amount
        }
        camera.renderer.recipe = recipe
    }

    private func shoot() {
        if countdown > 0 {
            cancelCountdown()
            return
        }
        guard timerSeconds > 0 else {
            fire()
            return
        }
        countdown = timerSeconds
        countdownTask = Task { @MainActor in
            while countdown > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                countdown -= 1
            }
            fire()
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdown = 0
    }

    private func fire() {
        guard !camera.isSaving else { return }
        camera.capture()
        flashesShutter = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            flashesShutter = false
        }
    }

    private func showFocusBox(at point: CGPoint) {
        focusPoint = point
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if focusPoint == point { focusPoint = nil }
        }
    }

    private func importLUT(_ result: Result<URL, Error>) {
        do {
            let added = try LUTStore.add(result.get())
            looks.removeAll { $0.id == added.id }
            looks.append(added)
            lookID = added.id
            updateRecipe()
        } catch {
            camera.message = error.localizedDescription
        }
    }

    private func deleteLUT(_ item: Look) {
        LUTStore.delete(item)
        looks.removeAll { $0.id == item.id }
        if lookID == item.id { lookID = Look.original.id }
    }

    private func shutterText(_ seconds: Double) -> String {
        seconds >= 0.4 ? String(format: "%.1f\"", seconds) : "1/\(Int((1 / max(seconds, 0.00001)).rounded()))"
    }
}
