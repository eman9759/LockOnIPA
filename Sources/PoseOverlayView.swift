import SwiftUI

/// A minimalist vector silhouette. Coordinates are unit-square within `box`
/// (x relative to box width, y relative to box height). `box` is normalised to the full view.
struct PoseGuide: Identifiable, Equatable {
    struct Limb { let pts: [CGPoint]; let thickness: CGFloat } // thickness relative to box width
    let id: String, name: String, symbol: String
    let box: CGRect
    let head: CGPoint
    let headRadius: CGFloat // relative to box height
    let limbs: [Limb]

    static func == (a: PoseGuide, b: PoseGuide) -> Bool { a.id == b.id }

    func rect(in s: CGSize) -> CGRect {
        CGRect(x: box.minX * s.width, y: box.minY * s.height, width: box.width * s.width, height: box.height * s.height)
    }

    private static func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    static let all: [PoseGuide] = [
        PoseGuide(id: "stand", name: "Standing", symbol: "figure.stand", box: CGRect(x: 0.27, y: 0.14, width: 0.46, height: 0.66),
                  head: P(0.5, 0.075), headRadius: 0.055,
                  limbs: [Limb(pts: [P(0.5, 0.23), P(0.5, 0.46)], thickness: 0.5),
                          Limb(pts: [P(0.22, 0.2), P(0.14, 0.42), P(0.16, 0.58)], thickness: 0.13),
                          Limb(pts: [P(0.78, 0.2), P(0.86, 0.42), P(0.84, 0.58)], thickness: 0.13),
                          Limb(pts: [P(0.40, 0.5), P(0.40, 0.97)], thickness: 0.2),
                          Limb(pts: [P(0.60, 0.5), P(0.60, 0.97)], thickness: 0.2)]),
        PoseGuide(id: "seat", name: "Seated", symbol: "chair.lounge", box: CGRect(x: 0.12, y: 0.3, width: 0.76, height: 0.5),
                  head: P(0.40, 0.12), headRadius: 0.11,
                  limbs: [Limb(pts: [P(0.40, 0.35), P(0.40, 0.62)], thickness: 0.34),
                          Limb(pts: [P(0.40, 0.70), P(0.80, 0.74)], thickness: 0.16),
                          Limb(pts: [P(0.82, 0.74), P(0.82, 0.94)], thickness: 0.14),
                          Limb(pts: [P(0.28, 0.30), P(0.24, 0.52), P(0.50, 0.66)], thickness: 0.10)]),
        PoseGuide(id: "walk", name: "Walking", symbol: "figure.walk", box: CGRect(x: 0.22, y: 0.14, width: 0.56, height: 0.66),
                  head: P(0.48, 0.075), headRadius: 0.05,
                  limbs: [Limb(pts: [P(0.48, 0.22), P(0.47, 0.45)], thickness: 0.34),
                          Limb(pts: [P(0.50, 0.48), P(0.66, 0.72), P(0.64, 0.96)], thickness: 0.16),
                          Limb(pts: [P(0.46, 0.48), P(0.30, 0.72), P(0.20, 0.94)], thickness: 0.16),
                          Limb(pts: [P(0.42, 0.20), P(0.28, 0.38), P(0.30, 0.50)], thickness: 0.09),
                          Limb(pts: [P(0.54, 0.20), P(0.68, 0.36), P(0.72, 0.50)], thickness: 0.09)]),
        PoseGuide(id: "frame", name: "Framing Subject", symbol: "person.crop.square", box: CGRect(x: 0.12, y: 0.22, width: 0.76, height: 0.5),
                  head: P(0.5, 0.32), headRadius: 0.17,
                  limbs: [Limb(pts: [P(0.5, 0.45), P(0.5, 0.7)], thickness: 0.2),
                          Limb(pts: [P(0.2, 0.86), P(0.8, 0.86)], thickness: 0.5)])
    ]
}

struct SilhouetteShape: Shape {
    let guide: PoseGuide
    func path(in r: CGRect) -> Path {
        func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height) }
        var path = Path()
        let hr = guide.headRadius * r.height, hc = pt(guide.head)
        path.addEllipse(in: CGRect(x: hc.x - hr, y: hc.y - hr, width: hr * 2, height: hr * 2))
        for l in guide.limbs {
            var line = Path()
            line.move(to: pt(l.pts[0]))
            for p in l.pts.dropFirst() { line.addLine(to: pt(p)) }
            path.addPath(line.strokedPath(StrokeStyle(lineWidth: l.thickness * r.width, lineCap: .round, lineJoin: .round)))
        }
        return path
    }
}

/// Semi-transparent silhouette + live skeleton joints from VNDetectHumanBodyPoseRequest + feedback pill.
struct PoseOverlayView: View {
    @ObservedObject var model: CameraViewModel
    @ObservedObject var live: LiveState

    var body: some View {
        GeometryReader { geo in
            if let g = model.pose {
                let r = g.rect(in: geo.size)
                let ok = live.poseFeedback == .aligned
                ZStack {
                    SilhouetteShape(guide: g)
                        .fill((ok ? Color.green : Color.white).opacity(0.2))
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                    ForEach(Array(live.bodyPoints.enumerated()), id: \.offset) { _, p in
                        Circle().fill(Color.lockYellow).frame(width: 7, height: 7).position(p)
                    }
                    if live.poseFeedback != .idle {
                        Text(live.poseFeedback.text)
                            .font(.system(.footnote, design: .rounded).weight(.semibold))
                            .foregroundStyle(ok ? Color.green : Color.white)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .position(x: r.midX, y: min(r.maxY + 22, geo.size.height - 190))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: live.poseFeedback)
                .transition(.opacity)
            }
        }
    }
}
