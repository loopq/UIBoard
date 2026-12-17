import AppKit
import SwiftUI
import UIBoardCore

enum MarkGeometry {
    static let clickSlop: CGFloat = 4

    static func pixel(_ point: CGPoint, scale: CGFloat, size: CGSize) -> CGPoint {
        CGPoint(x: min(max((point.x / scale).rounded(), 0), size.width),
                y: min(max((point.y / scale).rounded(), 0), size.height))
    }

    static func rect(from start: CGPoint, to end: CGPoint, scale: CGFloat, size: CGSize) -> CGRect {
        let a = pixel(start, scale: scale, size: size)
        guard hypot(end.x - start.x, end.y - start.y) >= clickSlop else { return CGRect(origin: a, size: .zero) }
        let b = pixel(end, scale: scale, size: size)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                      width: max(abs(b.x - a.x), 1), height: max(abs(b.y - a.y), 1))
    }
}

struct CanvasView: View {
    @Environment(EditorModel.self) private var model
    @State private var dropTargeted = false

    var body: some View {
        ZStack {
            Color.canvas
            if let board = model.current {
                BoardView(board: board)
            } else {
                EmptyDropZone()
            }
        }
        .overlay(alignment: .bottom) { toast }
        .overlay { if dropTargeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) } }
        .onDrop(of: ImageSource.dropTypes, isTargeted: $dropTargeted) { providers in
            let destination = model.here
            Task { await model.drop(await ImageSource.load(providers), to: destination) }
            return true
        }
    }

    @ViewBuilder private var toast: some View {
        if let toast = model.toast {
            Text(toast)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 20)
                .transition(.opacity)
        }
    }
}

/// One mapping between board pixels and view points, shared by frames, the add slot, guides and rulers.
/// Frames sit at `BoardLayout.offsets` horizontally and at their preview-only shift vertically.
/// Zoom is one more input: the board's viewport picks `scale` within [fit, maxScale] and the pixel at `focus`.
struct BoardGeometry {
    static let space = "board"
    static let header: CGFloat = 26   // frame header (20) + spacing (6) above each frame
    static let ruler: CGFloat = 18
    /// Zoom limit in points per image pixel: 4×4 device pixels on Retina. A 1px offset or a soft icon edge is plain
    /// at this size; past it there is only mosaic. Points are roughly physical, so it looks alike on 1x displays.
    static let pixelLimit: CGFloat = 2

    let scale: CGFloat
    let origin: CGPoint   // view position of board pixel (0, 0)
    let frames: [CGRect]  // board pixels
    let slot: CGRect      // board pixels
    let fit: CGFloat      // the whole board fits
    let fill: CGFloat     // the largest frame, header included, just fills the canvas: where a frame gets focused
    let room: CGSize      // the canvas area content may fill, in view points
    let maxScale: CGFloat // hard limit: `pixelLimit`, or `fill` for images small enough to pass it already
    let focus: CGPoint    // view position of the viewport center
    let center: CGPoint   // board pixel shown at `focus`

    init(board: Board, size: CGSize, rulers: Bool) {
        let sizes = board.frames.map(\.size)
        let gap = BoardLayout.gap(for: sizes)
        let content = BoardLayout.size(for: sizes)
        frames = zip(board.frames, BoardLayout.offsets(for: sizes)).map { frame, offset in
            CGRect(origin: CGPoint(x: offset.x, y: board.shifts[frame.id] ?? 0), size: frame.size)
        }
        slot = CGRect(x: content.width + gap, y: 0, width: (sizes.map(\.width).max() ?? 0) * 0.35, height: content.height)
        let bounds = frames.reduce(slot) { $0.union($1) }
        let inset = rulers ? Self.ruler : 0
        let room = CGSize(width: size.width - inset - 48, height: size.height - inset - 48 - Self.header)
        self.room = room
        fit = max(min(room.width / bounds.width, room.height / bounds.height), 0.01)
        fill = max(frames.map { min(room.width / $0.width, room.height / $0.height) }.min() ?? fit, fit)
        maxScale = max(fill, Self.pixelLimit)
        focus = CGPoint(x: inset + (size.width - inset) / 2, y: inset + Self.header + (size.height - inset - Self.header) / 2)
        let viewport = (board.viewport?.scale ?? 0) > fit ? board.viewport : nil   // at or below fit is no zoom
        scale = min(viewport?.scale ?? fit, maxScale)
        // The view center stays over the content, so it can't be panned away, yet edge frames can still be centered.
        let wanted = viewport?.center ?? CGPoint(x: bounds.midX, y: bounds.midY)
        center = CGPoint(x: min(max(wanted.x, bounds.minX), bounds.maxX), y: min(max(wanted.y, bounds.minY), bounds.maxY))
        origin = CGPoint(x: focus.x - center.x * scale, y: focus.y - center.y * scale)
    }

    var isZoomed: Bool { scale > fit }
    /// Focusing a frame enlarges it: false for one or two portrait frames, which fit-all already fills.
    var isZoomable: Bool { fill > fit }
    /// Within 10% of `fill`, a pinch or ⌘= settles on it, frame centered. The old hard stop, now a detent.
    var isNearFill: Bool { isZoomable && abs(scale / fill - 1) < 0.1 }

    /// Scale by `factor`, keeping the board pixel under `point` in place. At or below fit there is no zoom.
    func zoomed(by factor: CGFloat, at point: CGPoint) -> Viewport? {
        let newScale = min(scale * factor, maxScale)
        guard newScale > fit * 1.001 else { return nil }
        let pixel = board(point)
        return Viewport(scale: newScale, center: CGPoint(x: pixel.x - (point.x - focus.x) / newScale,
                                                         y: pixel.y - (point.y - focus.y) / newScale))
    }

    /// Content follows the fingers (`scrollingDelta` already honours natural scrolling).
    func panned(by delta: CGSize) -> Viewport {
        Viewport(scale: scale, center: CGPoint(x: center.x - delta.width / scale, y: center.y - delta.height / scale))
    }

    func focusing(_ index: Int) -> Viewport? {
        isZoomable ? Viewport(scale: fill, center: CGPoint(x: frames[index].midX, y: frames[index].midY)) : nil
    }

    /// The mark's crop (the mark plus 10% of the frame width around it, as exported) fills the canvas, centered on
    /// the mark: small icons get readable, a big mark still shows at least its whole frame filling the canvas.
    func focusing(_ mark: Mark) -> Viewport? {
        guard frames.indices.contains(mark.frame) else { return nil }
        let frame = frames[mark.frame]
        let crop = Crop.rect(for: mark, in: frame.size)
        let wanted = min(room.width / crop.width, room.height / crop.height)   // +inf for an empty crop: capped below
        let scale = min(max(wanted, fill), maxScale)
        guard scale > fit * 1.001 else { return nil }
        return Viewport(scale: scale, center: CGPoint(x: frame.minX + mark.rect.midX, y: frame.minY + mark.rect.midY))
    }

    /// The frame horizontally closest to `point`: 0 inside a frame, so a wide frame never loses to a narrow neighbour.
    func nearestFrame(to point: CGPoint) -> Int {
        let x = board(point).x
        func distance(_ i: Int) -> CGFloat { max(frames[i].minX - x, x - frames[i].maxX, 0) }
        return frames.indices.min { distance($0) < distance($1) } ?? 0
    }

    func view(_ rect: CGRect) -> CGRect {
        CGRect(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    func board(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }

    func value(_ axis: Guide.Axis, at point: CGPoint) -> CGFloat {
        let p = board(point)
        return (axis == .x ? p.x : p.y).rounded()
    }

    func position(_ axis: Guide.Axis, of value: CGFloat) -> CGFloat {
        axis == .x ? origin.x + value * scale : origin.y + value * scale
    }

    func onRuler(_ axis: Guide.Axis, at point: CGPoint) -> Bool {
        (axis == .x ? point.x : point.y) < Self.ruler
    }

    /// Insertion index for frame `index` once its center has moved by `dx` board pixels.
    func target(moving index: Int, by dx: CGFloat) -> Int {
        let center = frames[index].midX + dx
        return frames.indices.filter { $0 != index && frames[$0].midX < center }.count
    }
}

private struct BoardView: View {
    @Environment(EditorModel.self) private var model
    let board: Board

    var body: some View {
        GeometryReader { geo in
            let geometry = BoardGeometry(board: board, size: geo.size, rulers: model.showsRulers)
            let slot = geometry.view(geometry.slot)
            ZStack(alignment: .topLeading) {
                ForEach(Array(board.frames.enumerated()), id: \.element.id) { index, frame in
                    FrameColumn(index: index, frame: frame, removable: board.frames.count > 1, geometry: geometry)
                }
                AddFrameSlot()
                    .frame(width: slot.width, height: slot.height)
                    .offset(x: slot.minX, y: slot.minY)
                if model.showsRulers {
                    ForEach(board.guides) { guide in
                        GuideLine(guide: guide, geometry: geometry, size: geo.size)
                    }
                    Ruler(top: true, geometry: geometry, size: geo.size)
                    Ruler(top: false, geometry: geometry, size: geo.size)
                    Rectangle().fill(Color.panel).frame(width: BoardGeometry.ruler, height: BoardGeometry.ruler)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(name: BoardGeometry.space)
            .background(CanvasEvents(model: model))
            .onChange(of: geo.size, initial: true) { _, size in model.canvasSize = size }
        }
        .clipped()
    }
}

extension Animation {
    static let zoom = Animation.easeOut(duration: 0.2)
}

/// Pinch, smart zoom and scrolling over the canvas. SwiftUI on macOS 14 has no scroll-wheel hook, so one local
/// monitor handles all three. The view itself is never hit: clicks, drags and drops pass straight through.
private struct CanvasEvents: NSViewRepresentable {
    let model: EditorModel

    func makeNSView(context: Context) -> EventView { EventView(model: model) }
    func updateNSView(_ view: EventView, context: Context) {}

    final class EventView: NSView {
        private let model: EditorModel
        private var monitor: Any?

        init(model: EditorModel) {
            self.model = model
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }   // same top-left origin as the board coordinate space
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .smartMagnify, .scrollWheel]) { [weak self] event in
                guard let self else { return event }
                return MainActor.assumeIsolated { self.handle(event) } ? nil : event
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil else { return false }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point) else { return false }
            switch event.type {
            case .magnify:
                model.zoom(by: 1 + event.magnification, at: point)
                if event.phase == .ended { withAnimation(.zoom) { model.settleZoom(at: point) } }
                return true
            case .smartMagnify:
                withAnimation(.zoom) { model.toggleZoom(at: point) }
                return true
            default:
                let lines: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10   // mouse wheels report lines
                return model.pan(by: CGSize(width: event.scrollingDeltaX * lines, height: event.scrollingDeltaY * lines))
            }
        }
    }
}

/// Header + screenshot. Dragging the header moves the column. One drag, one intent: if the drop changes the order,
/// the frames are reordered (exported) and the vertical movement is dropped, so a reorder never leaves a stray
/// few-pixel offset; otherwise the vertical movement shifts the frame (preview only). Double-click resets the shift.
private struct FrameColumn: View {
    @Environment(EditorModel.self) private var model
    let index: Int
    let frame: BoardFrame
    let removable: Bool
    let geometry: BoardGeometry
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        let rect = geometry.view(geometry.frames[index])
        VStack(spacing: 6) {
            FrameHeader(index: index, removable: removable, zoomable: geometry.isZoomable)
                .frame(width: rect.width, height: BoardGeometry.header - 6)
                .cursor(.openHand)
                .gesture(move)
                .onTapGesture(count: 2) { model.resetShift(frame.id) }
                .help("Drag to reorder or shift up/down for comparison · double-click to realign")
            FrameCanvas(index: index, frame: frame, scale: geometry.scale)
        }
        .offset(x: rect.minX + drag.width, y: rect.minY - BoardGeometry.header + drag.height)
        .shadow(color: .black.opacity(drag == .zero ? 0 : 0.25), radius: 10)
        .zIndex(drag == .zero ? 0 : 1)
    }

    private var move: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(BoardGeometry.space))
            .updating($drag) { value, state, _ in state = value.translation }
            .onEnded { value in
                let target = geometry.target(moving: index, by: value.translation.width / geometry.scale)
                if target != index {
                    model.moveFrame(index, to: target)
                } else {
                    model.shiftFrame(frame.id, by: value.translation.height / geometry.scale)
                }
            }
    }
}

/// Guides span the whole canvas. Drag to move; drop on the ruler to delete.
private struct GuideLine: View {
    @Environment(EditorModel.self) private var model
    let guide: Guide
    let geometry: BoardGeometry
    let size: CGSize

    var body: some View {
        let vertical = guide.axis == .x
        let position = geometry.position(guide.axis, of: guide.value)
        Color.clear
            .frame(width: vertical ? 7 : size.width, height: vertical ? size.height : 7)
            .overlay { Rectangle().fill(Color.guide).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1) }
            .overlay(alignment: .topLeading) {
                Text(verbatim: "\(vertical ? "X" : "Y") \(Int(guide.value))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .background(Color.guide, in: RoundedRectangle(cornerRadius: 3))
                    .fixedSize()
                    .offset(x: vertical ? 6 : BoardGeometry.ruler + 4, y: vertical ? BoardGeometry.ruler + 4 : -10)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .offset(x: vertical ? position - 3 : 0, y: vertical ? 0 : position - 3)
            .cursor(vertical ? .resizeLeftRight : .resizeUpDown)
            .gesture(GuideDrag.gesture(guide.id, guide.axis, geometry, model))
            .accessibilityLabel("Guide \(vertical ? "x" : "y") \(Int(guide.value))")
    }
}

/// Drag out of the top ruler for a horizontal guide, out of the left ruler for a vertical one.
private struct Ruler: View {
    @Environment(EditorModel.self) private var model
    let top: Bool
    let geometry: BoardGeometry
    let size: CGSize
    @State private var next = UUID()

    private static let minLabelGap: CGFloat = 50

    var body: some View {
        let thickness = BoardGeometry.ruler
        Canvas { context, extent in draw(&context, extent) }
            .frame(width: top ? size.width : thickness, height: top ? thickness : size.height)
            .background(Color.panel)
            .overlay(alignment: top ? .bottom : .trailing) {
                Rectangle().fill(Color.shotline).frame(width: top ? nil : 1, height: top ? 1 : nil)
            }
            .contentShape(Rectangle())
            .cursor(top ? .resizeUpDown : .resizeLeftRight)
            .gesture(GuideDrag.gesture(next, top ? .y : .x, geometry, model) { next = UUID() })
            .help("Drag out a guide · drag a guide back here to remove it")
    }

    /// Smallest 1/2/5×10ⁿ board-pixel step whose labels are at least `minLabelGap` points apart.
    static func step(for scale: CGFloat) -> CGFloat {
        var unit: CGFloat = 1
        while true {
            for multiple: CGFloat in [1, 2, 5] where multiple * unit * scale >= minLabelGap { return multiple * unit }
            unit *= 10
        }
    }

    private func draw(_ context: inout GraphicsContext, _ extent: CGSize) {
        let axis: Guide.Axis = top ? .x : .y
        let step = Self.step(for: geometry.scale)
        let first = (geometry.value(axis, at: .zero) / step).rounded(.down) * step
        let last = geometry.value(axis, at: CGPoint(x: extent.width, y: extent.height))
        let thickness = BoardGeometry.ruler
        var ticks = Path()
        for major in stride(from: first, through: last, by: step) {
            for (value, length) in [(major, thickness * 0.6), (major + step / 2, thickness * 0.3)] {
                let p = geometry.position(axis, of: value)
                ticks.move(to: top ? CGPoint(x: p, y: thickness - length) : CGPoint(x: thickness - length, y: p))
                ticks.addLine(to: top ? CGPoint(x: p, y: thickness) : CGPoint(x: thickness, y: p))
            }
            let label = context.resolve(Text(verbatim: "\(Int(major))").font(.system(size: 9)).foregroundColor(.secondary))
            let p = geometry.position(axis, of: major)
            if top {
                context.draw(label, at: CGPoint(x: p + 3, y: 1), anchor: .topLeading)
            } else {
                var rotated = context
                rotated.translateBy(x: 1, y: p - 3)
                rotated.rotate(by: .degrees(-90))
                rotated.draw(label, at: .zero, anchor: .topLeading)
            }
        }
        context.stroke(ticks, with: .color(.secondary), lineWidth: 1)
    }
}

/// Shared by rulers (new guide) and guides (move): the guide follows the pointer and is deleted if dropped on its ruler.
private enum GuideDrag {
    @MainActor
    static func gesture(_ id: UUID, _ axis: Guide.Axis, _ geometry: BoardGeometry, _ model: EditorModel,
                        ended: @escaping () -> Void = {}) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(BoardGeometry.space))
            .onChanged { model.place(Guide(id: id, axis: axis, value: geometry.value(axis, at: $0.location))) }
            .onEnded {
                if geometry.onRuler(axis, at: $0.location) { model.removeGuide(id) }
                ended()
            }
    }
}

private extension View {
    func cursor(_ cursor: NSCursor) -> some View {
        onContinuousHover { phase in
            if case .active = phase { cursor.set() } else { NSCursor.arrow.set() }
        }
    }
}

private struct FrameHeader: View {
    @Environment(EditorModel.self) private var model
    let index: Int
    let removable: Bool
    let zoomable: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text(Frame.label(at: index))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.ctrl))
            if zoomable && hovering {
                Button { withAnimation(.zoom) { model.zoom(toFrame: index) } } label: {
                    Image(systemName: "plus.magnifyingglass").font(.system(size: 10, weight: .semibold)).frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Zoom to frame \(Frame.label(at: index))")
                .accessibilityLabel("Zoom to frame \(Frame.label(at: index))")
            }
            if removable && hovering {
                Button { model.requestRemoveFrame(index) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Remove frame \(Frame.label(at: index))")
                .accessibilityLabel("Remove frame \(Frame.label(at: index))")
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

private struct FrameCanvas: View {
    @Environment(EditorModel.self) private var model
    let index: Int
    let frame: BoardFrame
    let scale: CGFloat

    var body: some View {
        Image(decorative: frame.image, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: frame.size.width * scale, height: frame.size.height * scale)
            .overlay {
                if let board = model.current {
                    MarkLayer(
                        marks: model.draft.map { board.marks + [$0] } ?? board.marks,
                        frame: index,
                        highlight: board.selected,
                        imageSize: frame.size
                    )
                }
            }
            .overlay(Rectangle().strokeBorder(Color.shotline, lineWidth: 1))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if model.draft == nil { model.window?.makeFirstResponder(nil) }
                        let rect = MarkGeometry.rect(from: value.startLocation, to: value.location, scale: scale, size: frame.size)
                        model.draft = rect.size == .zero ? nil : Mark(rect: rect, frame: index)
                    }
                    .onEnded { value in
                        let rect = MarkGeometry.rect(from: value.startLocation, to: value.location, scale: scale, size: frame.size)
                        model.commit(Mark(rect: rect, frame: index))
                    }
            )
            .accessibilityLabel("Frame \(Frame.label(at: index)). Click to pin, drag to frame.")
    }
}

/// Marks drawn over the plain screenshot by the exporter's own code, so zooming never thickens them.
private struct MarkLayer: View {
    /// Marks are never drawn larger than on a frame whose short edge spans this many points.
    private static let extent: CGFloat = 540

    let marks: [Mark]
    let frame: Int
    let highlight: Int?
    let imageSize: CGSize

    var body: some View {
        Canvas { ctx, size in
            // The drawn size, not geometry.scale: during an animated zoom the two differ, and the marks follow the image.
            let scale = size.width / imageSize.width
            let shortEdge = min(imageSize.width, imageSize.height)
            let shrink = min(1, Self.extent / (shortEdge * scale))
            ctx.withCGContext { cg in
                cg.scaleBy(x: scale, y: scale)
                AnnotationRenderer.draw(marks, frame: frame, highlight: highlight, size: imageSize, shrink: shrink, in: cg)
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

private struct AddFrameSlot: View {
    @Environment(EditorModel.self) private var model

    var body: some View {
        Menu {
            Button("Capture from Device") {
                let destination = model.here
                Task { await model.capture(to: destination) }
            }
            Button("Import…") { model.importImages(to: model.here) }
            Button("Paste Image") { model.pasteFrame() }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 18))
                Text("Add frame").font(.system(size: 11))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.dash, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Add a frame to this board (⌘⌥A captures from device)")
        .accessibilityLabel("Add frame")
    }
}

private struct EmptyDropZone: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "photo")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text("Drop a screenshot")
                .font(.system(size: 15, weight: .semibold))
                .padding(.top, 16)
            VStack(spacing: 8) {
                hint("⌘V", "to paste")
                hint("⌘⇧A", "to capture from device")
                hint("⌘O", "to import a review")
                hint("⌘⇧O", "to import images")
            }
            .padding(.top, 12)
        }
        .frame(maxWidth: 440, maxHeight: 560)
        .background(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.dash, style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
        .padding(24)
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.system(size: 12))
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.card))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.cardline))
            Text(text).foregroundStyle(.secondary)
        }
    }
}
