import SwiftUI

/// Yellow corner-bracket outline.
struct CornerBrackets: Shape {
    func path(in r: CGRect) -> Path {
        let L = min(max(min(r.width, r.height) * 0.22, 14), 34)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + L)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + L, y: r.minY))
        p.move(to: CGPoint(x: r.maxX - L, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + L))
        p.move(to: CGPoint(x: r.maxX, y: r.maxY - L)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX - L, y: r.maxY))
        p.move(to: CGPoint(x: r.minX + L, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY - L))
        return p
    }
}

/// Editing: drag the box or its corner handles; lifting the finger LOCKS (starts Vision tracking).
/// Locked: solid yellow bracket = where the subject is now (tracked), dashed outline = where it should be
/// (rule-of-thirds target). Both turn green with a glow when aligned.
struct FrameOverlayView: View {
    @ObservedObject var model: CameraViewModel
    @ObservedObject var live: LiveState
    @State private var dragRect: CGRect?
    @State private var startRect: CGRect?
    private let minSide: CGFloat = 64

    var body: some View {
        ZStack {
            if model.frameState == .editing { editor }
            if model.frameState == .locked { locked }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: model.frameState)
    }

    // MARK: Locked

    private var locked: some View {
        let ok = live.guidance == .perfect
        let t = model.targetRect, r = live.trackedRect
        return ZStack {
            RoundedRectangle(cornerRadius: 6)
                .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .foregroundStyle(ok ? Color.green : Color.white.opacity(0.7))
                .frame(width: t.width, height: t.height)
                .position(x: t.midX, y: t.midY)
            CornerBrackets()
                .stroke(ok ? Color.green : Color.lockYellow, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                .shadow(color: ok ? Color.green.opacity(0.9) : .clear, radius: 12)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
        }
        .allowsHitTesting(false)
        .animation(.interactiveSpring(response: 0.15, dampingFraction: 0.9), value: live.trackedRect)
        .animation(.easeOut(duration: 0.2), value: ok)
        .transition(.scale(scale: 1.1).combined(with: .opacity))
    }

    // MARK: Editing

    private var editor: some View {
        let r = dragRect ?? model.frameRect
        return ZStack {
            Rectangle().fill(Color.white.opacity(0.001))
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
                .gesture(moveGesture)
            Rectangle().stroke(Color.lockYellow.opacity(0.45), lineWidth: 1)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY).allowsHitTesting(false)
            CornerBrackets()
                .stroke(Color.lockYellow, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY).allowsHitTesting(false)
            ForEach(0..<4, id: \.self) { i in handle(i, r) }
        }
        .transition(.scale(scale: 0.92).combined(with: .opacity))
    }

    private func corner(_ i: Int, _ r: CGRect) -> CGPoint { // 0 TL, 1 TR, 2 BR, 3 BL
        switch i {
        case 0: return CGPoint(x: r.minX, y: r.minY)
        case 1: return CGPoint(x: r.maxX, y: r.minY)
        case 2: return CGPoint(x: r.maxX, y: r.maxY)
        default: return CGPoint(x: r.minX, y: r.maxY)
        }
    }

    private func handle(_ i: Int, _ r: CGRect) -> some View {
        Circle().fill(Color.lockYellow).frame(width: 14, height: 14)
            .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 1))
            .frame(width: 48, height: 48).contentShape(Rectangle())
            .position(corner(i, r))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if startRect == nil { startRect = model.frameRect; Haptics.tick() }
                    guard let s = startRect else { return }
                    let c = corner(i, s)
                    let moving = clampPoint(CGPoint(x: c.x + v.translation.width, y: c.y + v.translation.height))
                    dragRect = rect(from: corner((i + 2) % 4, s), to: moving)
                }
                .onEnded { _ in finish() })
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if startRect == nil { startRect = model.frameRect; Haptics.tick() }
                guard let s = startRect else { return }
                var n = s.offsetBy(dx: v.translation.width, dy: v.translation.height)
                n.origin.x = min(max(n.minX, 0), model.viewSize.width - n.width)
                n.origin.y = min(max(n.minY, 0), model.viewSize.height - n.height)
                dragRect = n
            }
            .onEnded { _ in finish() }
    }

    private func clampPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), model.viewSize.width), y: min(max(p.y, 0), model.viewSize.height))
    }

    private func rect(from a: CGPoint, to m: CGPoint) -> CGRect {
        var w = abs(m.x - a.x), h = abs(m.y - a.y)
        w = max(w, minSide); h = max(h, minSide)
        return CGRect(x: m.x < a.x ? a.x - w : a.x, y: m.y < a.y ? a.y - h : a.y, width: w, height: h)
    }

    private func finish() {
        let r = dragRect ?? model.frameRect
        startRect = nil; dragRect = nil
        model.lockFrame(r)
    }
}
