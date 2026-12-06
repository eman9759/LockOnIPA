import SwiftUI
import CoreImage
import Photos

// MARK: - Metadata (for the EXIF Specs border)

struct PhotoMeta {
    var focalLength: Double?
    var iso: Int?
    var exposure: Double?
    var fNumber: Double?
    var date = Date()

    init() {}
    init(metadata: [String: Any]) {
        let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        focalLength = (exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? Double)
            ?? (exif[kCGImagePropertyExifFocalLength as String] as? Double)
        iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first
        exposure = exif[kCGImagePropertyExifExposureTime as String] as? Double
        fNumber = exif[kCGImagePropertyExifFNumber as String] as? Double
    }
    var specsLine: String {
        var parts: [String] = []
        if let f = focalLength { parts.append("\(Int(f.rounded()))mm") }
        if let a = fNumber { parts.append(String(format: "ƒ/%.1f", a)) }
        if let e = exposure { parts.append(CameraViewModel.shutterString(e).replacingOccurrences(of: "\"", with: "s") + (e < 0.5 ? "s" : "")) }
        if let i = iso { parts.append("ISO \(i)") }
        return parts.isEmpty ? "LockOn" : parts.joined(separator: "  ")
    }
    var dateLine: String {
        let f = DateFormatter(); f.dateFormat = "d MMM yyyy  HH:mm"
        return f.string(from: date).uppercased() + "  ·  LOCKON"
    }
}

// MARK: - Film looks & CoreImage pipeline

struct FilmLook {
    var name: String
    var mono = false
    var sat = 1.0
    var contrast = 1.0
    var fade = 0.0                       // lifts blacks (faded film)
    var gain: (Double, Double, Double) = (1, 1, 1) // per-channel colour cast
    var warmth = 0.0                     // -1 cool … +1 warm
    var halation = 0.0                   // red glow around highlights (Cinestill)
    var vignette = 0.0
    var grain = 0.0

    static let all: [FilmLook] = [
        FilmLook(name: "Original"),
        FilmLook(name: "Portra", sat: 0.92, contrast: 0.96, fade: 0.035, gain: (1.04, 1.0, 0.94), warmth: 0.18, vignette: 0.12, grain: 0.18),
        FilmLook(name: "Cinestill", sat: 1.06, contrast: 1.12, fade: 0.02, gain: (0.96, 1.0, 1.07), warmth: -0.05, halation: 0.9, vignette: 0.25, grain: 0.3),
        FilmLook(name: "Classic B&W", mono: true, contrast: 1.22, fade: 0.02, vignette: 0.22, grain: 0.35),
        FilmLook(name: "Vintage Fade", sat: 0.78, contrast: 0.9, fade: 0.09, gain: (1.06, 1.0, 0.88), warmth: 0.25, vignette: 0.4, grain: 0.4),
        FilmLook(name: "Ektar Pop", sat: 1.32, contrast: 1.1, gain: (1.02, 1.0, 1.0), warmth: 0.05, vignette: 0.1, grain: 0.1)
    ]
}

struct FilmAdjust: Equatable {
    var exposure = 0.0     // EV, -2…2
    var contrast = 0.0     // -1…1
    var highlights = 0.0   // -1…1
    var shadows = 0.0      // -1…1
    var temperature = 0.0  // -1 cool … 1 warm
    var grain = 0.0        // 0…1
    var vignette = 0.0     // 0…1
}

/// Non-destructive: the original CIImage is never touched; every render rebuilds the (lazy) CIFilter
/// graph from the source + parameters. Order: exposure → white balance → tone curve → contrast/sat →
/// look colour/fade → halation → vignette → grain.
enum FilmProcessor {
    private static func matrix(_ img: CIImage, r: CIVector, g: CIVector, b: CIVector,
                               bias: CIVector = CIVector(x: 0, y: 0, z: 0, w: 0)) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": r, "inputGVector": g, "inputBVector": b,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputBiasVector": bias])
    }

    static func process(_ input: CIImage, look: FilmLook, adj: FilmAdjust) -> CIImage {
        let extent = input.extent
        var img = input

        if adj.exposure != 0 { img = img.applyingFilter("CIExposureAdjust", parameters: ["inputEV": adj.exposure]) }

        // White balance: tell Core Image the scene was lit by a bluer (higher K) or warmer source → image warms/cools.
        let warm = adj.temperature + look.warmth
        if warm != 0 {
            img = img.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + CGFloat(warm) * 2200, y: 0),
                "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        }

        // Highlights / shadows via a 5-point tone curve: bend the 25% and 75% control points.
        if adj.shadows != 0 || adj.highlights != 0 {
            img = img.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: 0.25 + CGFloat(adj.shadows) * 0.10),
                "inputPoint2": CIVector(x: 0.5, y: 0.5),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 + CGFloat(adj.highlights) * 0.10),
                "inputPoint4": CIVector(x: 1, y: 1)])
        }

        img = img.applyingFilter("CIColorControls", parameters: [
            "inputSaturation": look.mono ? 0.0 : look.sat,
            "inputContrast": (1 + adj.contrast * 0.5) * look.contrast,
            "inputBrightness": 0.0])

        // Colour cast + lifted blacks: out = in * gain * (1 - fade) + fade * gain
        let f = CGFloat(look.fade), g = look.gain
        if f != 0 || g.0 != 1 || g.1 != 1 || g.2 != 1 {
            img = matrix(img,
                         r: CIVector(x: CGFloat(g.0) * (1 - f), y: 0, z: 0, w: 0),
                         g: CIVector(x: 0, y: CGFloat(g.1) * (1 - f), z: 0, w: 0),
                         b: CIVector(x: 0, y: 0, z: CGFloat(g.2) * (1 - f), w: 0),
                         bias: CIVector(x: f * CGFloat(g.0), y: f * CGFloat(g.1), z: f * CGFloat(g.2), w: 0))
        }

        // Halation: isolate bright areas → blur → tint red/orange → screen-blend back over the image.
        if look.halation > 0 {
            let h = CGFloat(look.halation)
            let hi = matrix(img, r: CIVector(x: 3.2, y: 0, z: 0, w: 0), g: CIVector(x: 0, y: 3.2, z: 0, w: 0),
                            b: CIVector(x: 0, y: 0, z: 3.2, w: 0), bias: CIVector(x: -2.2, y: -2.2, z: -2.2, w: 0))
                .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                                                             "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
            let blur = hi.clampedToExtent().applyingGaussianBlur(sigma: extent.width * 0.012).cropped(to: extent)
            let glow = matrix(blur, r: CIVector(x: 0.4 * h, y: 0.4 * h, z: 0.4 * h, w: 0),
                              g: CIVector(x: 0.07 * h, y: 0.07 * h, z: 0.07 * h, w: 0),
                              b: CIVector(x: 0.02 * h, y: 0.02 * h, z: 0.02 * h, w: 0))
            img = glow.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": img]).cropped(to: extent)
        }

        if adj.vignette > 0 {
            img = img.applyingFilter("CIVignetteEffect", parameters: [
                "inputCenter": CIVector(x: extent.midX, y: extent.midY),
                "inputRadius": hypot(extent.width, extent.height) * 0.45,
                "inputIntensity": adj.vignette * 0.9,
                "inputFalloff": 0.5])
        }

        // Grain: random noise → mono, centred on 50% grey → soft-light blend (neutral where noise = 0.5).
        if adj.grain > 0 {
            let scale = max(1.0, extent.width / 1400)
            let amp = CGFloat(adj.grain) * 0.6
            let c = 0.5 - amp / 2
            let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let gray = matrix(noise, r: CIVector(x: 0, y: amp, z: 0, w: 0), g: CIVector(x: 0, y: amp, z: 0, w: 0),
                              b: CIVector(x: 0, y: amp, z: 0, w: 0), bias: CIVector(x: c, y: c, z: c, w: 0)).cropped(to: extent)
            img = gray.applyingFilter("CISoftLightBlendMode", parameters: ["inputBackgroundImage": img]).cropped(to: extent)
        }
        return img.cropped(to: extent)
    }
}

// MARK: - Borders

enum FrameBorder: String, CaseIterable, Identifiable {
    case clean = "None", gallery = "Gallery White", darkroom = "Darkroom Black", negative = "Film Negative", exif = "EXIF Specs"
    var id: String { rawValue }
}

enum BorderRenderer {
    static func render(_ img: UIImage, border: FrameBorder, meta: PhotoMeta) -> UIImage {
        if border == .clean { return img }
        let w = img.size.width, h = img.size.height, m = min(w, h)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let para = NSMutableParagraphStyle(); para.alignment = .center

        func text(_ s: String, font: UIFont, color: UIColor, in r: CGRect) {
            NSString(string: s).draw(in: r, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
        }

        switch border {
        case .gallery, .darkroom:
            let pad = m * 0.06
            let size = CGSize(width: w + pad * 2, height: h + pad * 2.6)
            let bg = border == .gallery ? UIColor(white: 0.97, alpha: 1) : UIColor(white: 0.04, alpha: 1)
            return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                bg.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
                img.draw(at: CGPoint(x: pad, y: pad))
            }
        case .exif:
            let pad = m * 0.05, bottom = m * 0.17
            let size = CGSize(width: w + pad * 2, height: h + pad + bottom)
            let f1 = UIFont.monospacedSystemFont(ofSize: m * 0.03, weight: .semibold)
            let f2 = UIFont.monospacedSystemFont(ofSize: m * 0.02, weight: .regular)
            return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                UIColor(white: 0.98, alpha: 1).setFill(); ctx.fill(CGRect(origin: .zero, size: size))
                img.draw(at: CGPoint(x: pad, y: pad))
                let y1 = pad + h + bottom * 0.2
                text(meta.specsLine, font: f1, color: UIColor(white: 0.1, alpha: 1), in: CGRect(x: pad, y: y1, width: w, height: f1.lineHeight))
                text(meta.dateLine, font: f2, color: UIColor(white: 0.45, alpha: 1), in: CGRect(x: pad, y: y1 + f1.lineHeight * 1.3, width: w, height: f2.lineHeight))
            }
        case .negative:
            let side = m * 0.04, bar = m * 0.12
            let size = CGSize(width: w + side * 2, height: h + bar * 2)
            let ink = UIColor(red: 1, green: 0.68, blue: 0.1, alpha: 1)
            let f = UIFont.monospacedSystemFont(ofSize: m * 0.022, weight: .bold)
            return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                UIColor(red: 0.07, green: 0.05, blue: 0.04, alpha: 1).setFill(); ctx.fill(CGRect(origin: .zero, size: size))
                img.draw(at: CGPoint(x: side, y: bar))
                let hw = bar * 0.30, hh = bar * 0.20, gap = bar * 0.42
                UIColor(white: 0.93, alpha: 1).setFill()
                var x = gap / 2
                while x < size.width {
                    for y in [bar * 0.14, size.height - bar * 0.14 - hh] {
                        UIBezierPath(roundedRect: CGRect(x: x, y: y, width: hw, height: hh), cornerRadius: hh * 0.25).fill()
                    }
                    x += hw + gap
                }
                let line = "LOCKON 400   ▸ 12   ▸ 12A"
                text(line, font: f, color: ink, in: CGRect(x: 0, y: bar * 0.58, width: size.width, height: f.lineHeight))
                text(line, font: f, color: ink, in: CGRect(x: 0, y: bar + h + bar * 0.12, width: size.width, height: f.lineHeight))
            }
        case .clean:
            return img
        }
    }
}

// MARK: - Editor model

final class FilmEditorModel: ObservableObject {
    @Published var lookIndex = 0
    @Published var adjust = FilmAdjust()
    @Published var border: FrameBorder = .clean
    @Published var preview: UIImage?
    @Published var toast: String?

    let meta: PhotoMeta
    private let source: UIImage
    private let previewCI: CIImage
    private let queue = DispatchQueue(label: "lockon.film", qos: .userInitiated)
    private var token = 0
    private static let context = CIContext()

    init(image: UIImage, meta: PhotoMeta) {
        self.source = image
        self.meta = meta
        self.previewCI = CIImage(image: Self.downscale(image, maxEdge: 1400)) ?? CIImage(color: .black)
    }

    private static func downscale(_ img: UIImage, maxEdge: CGFloat) -> UIImage {
        let s = maxEdge / max(img.size.width, img.size.height)
        guard s < 1 else { return img }
        let size = CGSize(width: img.size.width * s, height: img.size.height * s)
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    }

    func selectLook(_ i: Int) {
        Haptics.impact(.light)
        lookIndex = i
        adjust = FilmAdjust(grain: FilmLook.all[i].grain, vignette: FilmLook.all[i].vignette)
        refresh()
    }

    func reset() { selectLook(0) }

    /// Re-render the (small) preview off the main thread; stale results are dropped via `token`.
    func refresh() {
        token += 1
        let t = token
        let look = FilmLook.all[lookIndex], adj = adjust, b = border, meta = meta
        let ci = previewCI
        queue.async {
            let out = FilmProcessor.process(ci, look: look, adj: adj)
            guard let cg = Self.context.createCGImage(out, from: out.extent) else { return }
            let ui = BorderRenderer.render(UIImage(cgImage: cg), border: b, meta: meta)
            DispatchQueue.main.async { if t == self.token { self.preview = ui } }
        }
    }

    /// Full-resolution export (capped at 6000 px on the long edge to keep memory in check).
    func save() {
        let look = FilmLook.all[lookIndex], adj = adjust, b = border, meta = meta, src = source
        toast = "Saving…"
        queue.async {
            guard var ci = CIImage(image: src) else { return }
            let long = max(ci.extent.width, ci.extent.height)
            if long > 6000 { let s = 6000 / long; ci = ci.transformed(by: CGAffineTransform(scaleX: s, y: s)) }
            let out = FilmProcessor.process(ci, look: look, adj: adj)
            guard let cg = Self.context.createCGImage(out, from: out.extent),
                  let data = BorderRenderer.render(UIImage(cgImage: cg), border: b, meta: meta).jpegData(compressionQuality: 0.95) else {
                DispatchQueue.main.async { self.toast = "Export failed" }; return
            }
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { st in
                guard st == .authorized || st == .limited else {
                    DispatchQueue.main.async { self.toast = "Photos access denied" }; return
                }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }) { ok, _ in
                    DispatchQueue.main.async {
                        self.toast = ok ? "Saved to Photos" : "Couldn't save"
                        if ok { Haptics.success() }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.toast = nil }
                    }
                }
            }
        }
    }
}

// MARK: - Editor view

struct FilmEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m: FilmEditorModel
    @State private var tab = 0

    init(image: UIImage, meta: PhotoMeta) { _m = StateObject(wrappedValue: FilmEditorModel(image: image, meta: meta)) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 10) {
                HStack {
                    Button("Close") { dismiss() }.foregroundStyle(.white)
                    Spacer()
                    Text("Film Lab").font(.system(.headline, design: .rounded)).foregroundStyle(.white)
                    Spacer()
                    Button { m.save() } label: { Text("Save").bold().foregroundStyle(Color.lockYellow) }
                }
                .padding(.horizontal, 16).padding(.top, 8)

                Group {
                    if let p = m.preview { Image(uiImage: p).resizable().scaledToFit().shadow(radius: 12) }
                    else { ProgressView().tint(.white) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 12)

                Picker("", selection: $tab) {
                    Text("Looks").tag(0); Text("Adjust").tag(1); Text("Frame").tag(2)
                }
                .pickerStyle(.segmented).padding(.horizontal, 16)

                Group {
                    switch tab {
                    case 0: looksPanel
                    case 1: adjustPanel
                    default: borderPanel
                    }
                }
                .frame(height: 200)
            }
            if let t = m.toast {
                Text(t).font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10).glass(Capsule())
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, 60).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: m.toast)
        .onAppear { m.selectLook(0) }
        .onChange(of: m.adjust) { _, _ in m.refresh() }
        .onChange(of: m.border) { _, _ in m.refresh() }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(selected ? Color.black : .white)
                .padding(.horizontal, 16).frame(height: 40)
                .background(selected ? Color.lockYellow : Color.white.opacity(0.12), in: Capsule())
        }
    }

    private var looksPanel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(FilmLook.all.enumerated()), id: \.offset) { i, look in
                    chip(look.name, selected: m.lookIndex == i) { m.selectLook(i) }
                }
            }.padding(.horizontal, 16)
        }
    }

    private var borderPanel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(FrameBorder.allCases) { b in
                    chip(b.rawValue, selected: m.border == b) { Haptics.impact(.light); m.border = b }
                }
            }.padding(.horizontal, 16)
        }
    }

    private var adjustPanel: some View {
        ScrollView {
            VStack(spacing: 4) {
                row("Exposure", $m.adjust.exposure, -2...2, "%+.1f")
                row("Contrast", $m.adjust.contrast, -1...1, "%+.2f")
                row("Highlights", $m.adjust.highlights, -1...1, "%+.2f")
                row("Shadows", $m.adjust.shadows, -1...1, "%+.2f")
                row("Temperature", $m.adjust.temperature, -1...1, "%+.2f")
                row("Grain", $m.adjust.grain, 0...1, "%.2f")
                row("Vignette", $m.adjust.vignette, 0...1, "%.2f")
            }.padding(.horizontal, 16)
        }
    }

    private func row(_ title: String, _ b: Binding<Double>, _ r: ClosedRange<Double>, _ fmt: String) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13, weight: .medium, design: .rounded)).frame(width: 92, alignment: .leading)
            DialSlider(value: b, range: r, tickEvery: (r.upperBound - r.lowerBound) / 20)
            Text(String(format: fmt, b.wrappedValue)).font(.system(size: 12, design: .monospaced)).monospacedDigit()
                .frame(width: 48, alignment: .trailing)
        }.foregroundStyle(.white)
    }
}
