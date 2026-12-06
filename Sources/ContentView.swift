import SwiftUI

// MARK: - Reusable glass components

extension View {
    func glass<S: Shape>(_ shape: S) -> some View {
        self.background(.ultraThinMaterial, in: shape).environment(\.colorScheme, .dark)
    }
}

struct GlassButton: View {
    let symbol: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(active ? Color.lockYellow : .white)
                .frame(width: 40, height: 34).glass(Capsule())
        }
    }
}

struct GlassLabel: View {
    var symbol: String? = nil
    let title: String
    var active = false
    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .semibold)) }
            Text(title).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .foregroundStyle(active ? Color.lockYellow : .white)
        .padding(.horizontal, 12).frame(height: 34).glass(Capsule())
    }
}

/// Slider with selection haptics every `tickEvery` units — used as the "dial" everywhere.
struct DialSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var tickEvery: Double = 0.05
    @State private var last = Double.nan
    var body: some View {
        Slider(value: $value, in: range).tint(.lockYellow)
            .onChange(of: value) { _, v in
                if last.isNaN || abs(v - last) >= tickEvery { Haptics.tick(); last = v }
            }
    }
}

struct ShutterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ZStack {
            Circle().strokeBorder(.white, lineWidth: 4).frame(width: 78, height: 78)
            Circle().fill(.white).frame(width: 62, height: 62).scaleEffect(configuration.isPressed ? 0.84 : 1)
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.55), value: configuration.isPressed)
        .onChange(of: configuration.isPressed) { _, p in if p { Haptics.impact(.medium) } }
    }
}

struct GridLines: Shape {
    let rect: CGRect
    func path(in _: CGRect) -> Path {
        var p = Path()
        for i in 1...2 {
            let x = rect.minX + rect.width * CGFloat(i) / 3, y = rect.minY + rect.height * CGFloat(i) / 3
            p.move(to: CGPoint(x: x, y: rect.minY)); p.addLine(to: CGPoint(x: x, y: rect.maxY))
            p.move(to: CGPoint(x: rect.minX, y: y)); p.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        return p
    }
}

struct LevelView: View {
    @ObservedObject var live: LiveState
    var body: some View {
        let aligned = abs(live.levelAngle) < 1.0
        ZStack {
            HStack { Capsule().frame(width: 16, height: 2); Spacer(); Capsule().frame(width: 16, height: 2) }.frame(width: 230)
            Capsule().frame(width: 150, height: 2).rotationEffect(.degrees(-live.levelAngle)) // counter-rotate = horizon
        }
        .foregroundStyle(aligned ? Color.lockYellow : Color.white.opacity(0.85))
        .shadow(color: .black.opacity(0.4), radius: 2)
        .opacity(live.levelVisible ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: aligned)
    }
}

struct FocusIndicator: View {
    @State private var s: CGFloat = 1.4
    var body: some View {
        Rectangle().stroke(Color.lockYellow, lineWidth: 1.5).frame(width: 72, height: 72)
            .overlay(Image(systemName: "sun.max.fill").font(.system(size: 11)).foregroundStyle(Color.lockYellow).offset(x: 46))
            .scaleEffect(s)
            .onAppear { withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { s = 1 } }
    }
}

// MARK: - Content

struct ContentView: View {
    @StateObject private var model = CameraViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var flash = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreviewView(session: model.session).ignoresSafeArea()
            overlays.ignoresSafeArea()

            VStack(spacing: 10) {
                TopBar(model: model)
                StatusPills(model: model, live: model.live)
                Spacer()
                Readout(model: model, live: model.live)
                if model.showManual { ManualStrip(model: model) }
                ToolsRow(model: model)
                ZoomPills(model: model)
                ShutterRow(model: model)
            }
            .padding(.horizontal, 14).padding(.bottom, 6)

            if model.status == .denied || model.status == .unavailable { unavailable }
            Color.white.opacity(flash ? 0.75 : 0).ignoresSafeArea().allowsHitTesting(false)
        }
        .onAppear { model.start() }
        .onChange(of: scenePhase) { _, p in if p == .active { model.start() } else { model.stop() } }
        .onChange(of: model.shutterCount) { _, _ in
            withAnimation(.easeIn(duration: 0.04)) { flash = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { withAnimation(.easeOut(duration: 0.25)) { flash = false } }
        }
        .fullScreenCover(isPresented: $model.showEditor) {
            if let img = model.lastImage { FilmEditorView(image: img, meta: model.lastMeta) }
        }
    }

    private var overlays: some View {
        GeometryReader { geo in
            let crop = CameraViewModel.cropRect(in: geo.size, aspect: model.aspect.ratio)
            ZStack {
                Color.clear.contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { model.focus(at: $0.location) })
                // Dim everything outside the aspect-ratio crop (even-odd fill punches out the crop).
                Path { p in p.addRect(CGRect(origin: .zero, size: geo.size)); p.addRect(crop) }
                    .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                if model.gridOn { GridLines(rect: crop).stroke(Color.white.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false) }
                if model.levelOn { LevelView(live: model.live).position(x: crop.midX, y: crop.midY).allowsHitTesting(false) }
                PoseOverlayView(model: model, live: model.live).allowsHitTesting(false)
                FrameOverlayView(model: model, live: model.live)
                if let f = model.focusPoint {
                    FocusIndicator().id(model.focusToken).position(f).allowsHitTesting(false).transition(.opacity)
                }
            }
            .onAppear { model.viewSize = geo.size }
            .onChange(of: geo.size) { _, s in model.viewSize = s }
        }
    }

    private var unavailable: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill").font(.system(size: 36))
            Text(model.status == .denied ? "Camera access is off" : "No camera available").font(.headline)
            if model.status == .denied {
                Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                    .buttonStyle(.borderedProminent).tint(.lockYellow).foregroundStyle(.black)
            }
        }
        .padding(28).glass(RoundedRectangle(cornerRadius: 24))
    }
}

// MARK: - Bars

struct TopBar: View {
    @ObservedObject var model: CameraViewModel
    var body: some View {
        HStack(spacing: 8) {
            GlassButton(symbol: model.flash.symbol, active: model.flash == .on) { model.cycleFlash() }
            if model.rawSupported {
                Button { model.toggleRaw() } label: { GlassLabel(title: "RAW", active: model.rawOn) }
            }
            Button { model.cycleAspect() } label: { GlassLabel(title: model.aspect.rawValue) }
            Spacer()
            GlassButton(symbol: "squareshape.split.3x3", active: model.gridOn) { model.toggleGrid() }
            GlassButton(symbol: "level", active: model.levelOn) { model.toggleLevel() }
            GlassButton(symbol: "slider.horizontal.3", active: model.showManual) {
                Haptics.impact(.light)
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.showManual.toggle() }
            }
        }
    }
}

struct StatusPills: View {
    @ObservedObject var model: CameraViewModel
    @ObservedObject var live: LiveState
    var body: some View {
        VStack(spacing: 8) {
            if model.frameState == .editing {
                Text("Size the frame. It locks when you let go.")
                    .font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8).glass(Capsule())
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if model.frameState == .locked, let g = live.guidance {
                Label(g.text, systemImage: g.symbol)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(g == .perfect ? Color.green : g == .lost ? Color.orange : Color.lockYellow)
                    .padding(.horizontal, 16).padding(.vertical, 9).glass(Capsule())
                    .shadow(color: g == .perfect ? Color.green.opacity(0.6) : .clear, radius: 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if model.isScanning {
                Label("Scanning scene…", systemImage: "sparkles")
                    .font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8).glass(Capsule())
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: model.frameState)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: live.guidance)
        .allowsHitTesting(false)
    }
}

struct Readout: View {
    @ObservedObject var model: CameraViewModel
    @ObservedObject var live: LiveState
    var body: some View {
        Text("ISO \(live.isoText)  ·  \(live.shutterText)  ·  \(String(format: "%g", Double(model.zoomDisplay)))x")
            .font(.system(size: 12, weight: .medium, design: .monospaced)).monospacedDigit()
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 12).padding(.vertical, 5).glass(Capsule())
            .allowsHitTesting(false)
    }
}

struct ManualStrip: View {
    @ObservedObject var model: CameraViewModel
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("MANUAL").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                Button { model.toggleManual() } label: { GlassLabel(title: model.manualOn ? "Manual" : "Auto", active: model.manualOn) }
            }
            row("SHUTTER", Self.fmtShutter(model), $model.shutterT, 0...1, 0.04, enabled: model.manualOn) { model.applyManual() }
            row("ISO", String(format: "%.0f", model.iso), $model.iso, model.isoRange, max(1, (model.isoRange.upperBound - model.isoRange.lowerBound) / 20), enabled: model.manualOn) { model.applyManual() }
            row("EV", String(format: "%+.1f", model.ev), $model.ev, -3...3, 0.33, enabled: true) { model.applyEV() }
        }
        .padding(12).glass(RoundedRectangle(cornerRadius: 20))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    static func fmtShutter(_ m: CameraViewModel) -> String { CameraViewModel.shutterString(m.duration(for: m.shutterT)) }

    private func row(_ title: String, _ value: String, _ b: Binding<Double>, _ r: ClosedRange<Double>, _ tick: Double,
                     enabled: Bool, apply: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold, design: .rounded)).frame(width: 56, alignment: .leading)
            DialSlider(value: Binding(get: { b.wrappedValue }, set: { b.wrappedValue = $0; apply() }), range: r, tickEvery: tick)
            Text(value).font(.system(size: 12, design: .monospaced)).monospacedDigit().frame(width: 58, alignment: .trailing)
        }
        .foregroundStyle(.white).opacity(enabled ? 1 : 0.4).disabled(!enabled)
    }
}

struct ToolsRow: View {
    @ObservedObject var model: CameraViewModel
    var body: some View {
        HStack(spacing: 8) {
            Button { model.autoFrame() } label: { GlassLabel(symbol: "sparkles", title: "Auto Frame", active: model.isScanning) }
            Button { model.beginCustomFrame() } label: { GlassLabel(symbol: "rectangle.dashed", title: "Frame", active: model.frameState == .editing) }
            if model.frameState != .idle {
                Button { model.clearFrame() } label: {
                    GlassLabel(symbol: model.frameState == .locked ? "lock.open.fill" : "xmark", title: model.frameState == .locked ? "Unlock" : "Clear")
                }
            }
            Menu {
                Button("Off") { model.selectPose(nil) }
                ForEach(PoseGuide.all) { g in Button { model.selectPose(g) } label: { Label(g.name, systemImage: g.symbol) } }
            } label: { GlassLabel(symbol: "figure.stand", title: model.pose?.name ?? "Pose", active: model.pose != nil) }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: model.frameState)
    }
}

struct ZoomPills: View {
    @ObservedObject var model: CameraViewModel
    var body: some View {
        HStack(spacing: 4) {
            ForEach(model.zoomPresets) { p in
                let sel = abs(model.zoomDisplay - p.display) < 0.01
                Button { model.setZoom(p) } label: {
                    Text(p.label).font(.system(size: sel ? 14 : 12, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(sel ? Color.lockYellow : .white)
                        .frame(minWidth: 38, minHeight: 34)
                        .background(sel ? Color.white.opacity(0.15) : .clear, in: Capsule())
                }
            }
        }
        .padding(3).glass(Capsule())
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: model.zoomDisplay)
    }
}

struct ShutterRow: View {
    @ObservedObject var model: CameraViewModel
    var body: some View {
        HStack {
            Button { model.openLast() } label: {
                Group {
                    if let img = model.lastImage { Image(uiImage: img).resizable().scaledToFill() }
                    else { Image(systemName: "photo").foregroundStyle(.white.opacity(0.6)) }
                }
                .frame(width: 52, height: 52).background(Color.white.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.35), lineWidth: 1))
            }
            Spacer()
            Button { model.capturePhoto() } label: { Color.clear.frame(width: 78, height: 78) }
                .buttonStyle(ShutterStyle()).disabled(model.isCapturing).opacity(model.isCapturing ? 0.6 : 1)
            Spacer()
            Button { model.flipCamera() } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera").font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 52, height: 52).glass(Circle())
            }
        }
        .padding(.horizontal, 10)
    }
}
