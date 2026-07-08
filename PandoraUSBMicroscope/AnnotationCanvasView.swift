import SwiftUI

struct AnnotationCanvasView: View {
    @Binding var annotations: [CanvasAnnotation]
    @Binding var selectedTool: AnnotationTool
    @State private var draft: CanvasAnnotation?

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                var drawingContext = context

                for annotation in annotations {
                    draw(annotation, in: size, context: &drawingContext, isDraft: false)
                }

                if let draft {
                    draw(draft, in: size, context: &drawingContext, isDraft: true)
                }
            }
            .contentShape(Rectangle())
            .gesture(annotationGesture(in: proxy.size))
        }
        .allowsHitTesting(true)
    }

    private func annotationGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: selectedTool == .text || selectedTool == .crosshair ? 0 : 2)
            .onChanged { value in
                let start = AnnotationPoint(value.startLocation, in: size)
                let current = AnnotationPoint(value.location, in: size)

                if draft == nil {
                    draft = CanvasAnnotation(
                        tool: selectedTool,
                        points: [start],
                        text: selectedTool == .text ? "Label" : nil
                    )
                }

                guard var activeDraft = draft else { return }

                switch selectedTool {
                case .freehand, .polygon:
                    activeDraft.points.append(current)
                case .text, .crosshair:
                    activeDraft.points = [current]
                default:
                    activeDraft.points = [start, current]
                }

                draft = activeDraft
            }
            .onEnded { _ in
                guard let draft, !draft.points.isEmpty else { return }
                annotations.append(draft)
                self.draft = nil
            }
    }

    private func draw(
        _ annotation: CanvasAnnotation,
        in size: CGSize,
        context: inout GraphicsContext,
        isDraft: Bool
    ) {
        let points = annotation.points.map { $0.point(in: size) }
        guard !points.isEmpty else { return }

        let color = isDraft ? Color.accentColor.opacity(0.7) : Color.yellow
        let stroke = StrokeStyle(lineWidth: isDraft ? 1.5 : 2, lineCap: .round, lineJoin: .round)

        switch annotation.tool {
        case .line:
            drawLine(points, context: &context, color: color, stroke: stroke, measurement: true)
        case .ruler:
            drawLine(points, context: &context, color: color, stroke: stroke, measurement: true)
            drawRulerTicks(points, context: &context, color: color)
        case .arrow:
            drawLine(points, context: &context, color: color, stroke: stroke, measurement: false)
            drawArrowHead(points, context: &context, color: color)
        case .rectangle:
            drawRectangle(points, context: &context, color: color, stroke: stroke)
        case .ellipse:
            drawEllipse(points, context: &context, color: color, stroke: stroke)
        case .angle:
            drawPolyline(points, context: &context, color: color, stroke: stroke)
            if points.count >= 2 {
                context.draw(Text("angle").font(.caption).foregroundStyle(color), at: points.last!)
            }
        case .polygon, .freehand:
            drawPolyline(points, context: &context, color: color, stroke: stroke)
        case .text:
            context.draw(Text(annotation.text ?? "Label").font(.body).foregroundStyle(color), at: points[0])
        case .scaleBar:
            drawLine(points, context: &context, color: color, stroke: stroke, measurement: false)
            if let midpoint = midpoint(points) {
                context.draw(Text("scale").font(.caption).foregroundStyle(color), at: CGPoint(x: midpoint.x, y: midpoint.y - 14))
            }
        case .crosshair:
            drawCrosshair(at: points[0], context: &context, color: color)
        }
    }

    private func drawLine(
        _ points: [CGPoint],
        context: inout GraphicsContext,
        color: Color,
        stroke: StrokeStyle,
        measurement: Bool
    ) {
        guard points.count >= 2 else { return }
        var path = Path()
        path.move(to: points[0])
        path.addLine(to: points[1])
        context.stroke(path, with: .color(color), style: stroke)

        guard measurement, let midpoint = midpoint(points) else { return }
        let length = points[0].distance(to: points[1])
        context.draw(
            Text("\(Int(length.rounded())) px").font(.caption).foregroundStyle(color),
            at: CGPoint(x: midpoint.x, y: midpoint.y - 14)
        )
    }

    private func drawPolyline(
        _ points: [CGPoint],
        context: inout GraphicsContext,
        color: Color,
        stroke: StrokeStyle
    ) {
        guard let first = points.first else { return }
        var path = Path()
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        context.stroke(path, with: .color(color), style: stroke)
    }

    private func drawRectangle(
        _ points: [CGPoint],
        context: inout GraphicsContext,
        color: Color,
        stroke: StrokeStyle
    ) {
        guard points.count >= 2 else { return }
        context.stroke(Path(CGRect(points[0], points[1])), with: .color(color), style: stroke)
    }

    private func drawEllipse(
        _ points: [CGPoint],
        context: inout GraphicsContext,
        color: Color,
        stroke: StrokeStyle
    ) {
        guard points.count >= 2 else { return }
        context.stroke(Path(ellipseIn: CGRect(points[0], points[1])), with: .color(color), style: stroke)
    }

    private func drawArrowHead(_ points: [CGPoint], context: inout GraphicsContext, color: Color) {
        guard points.count >= 2 else { return }
        let start = points[0]
        let end = points[1]
        let angle = atan2(end.y - start.y, end.x - start.x)
        let wingLength: CGFloat = 14
        let left = CGPoint(
            x: end.x - wingLength * cos(angle - .pi / 6),
            y: end.y - wingLength * sin(angle - .pi / 6)
        )
        let right = CGPoint(
            x: end.x - wingLength * cos(angle + .pi / 6),
            y: end.y - wingLength * sin(angle + .pi / 6)
        )

        var path = Path()
        path.move(to: left)
        path.addLine(to: end)
        path.addLine(to: right)
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }

    private func drawRulerTicks(_ points: [CGPoint], context: inout GraphicsContext, color: Color) {
        guard points.count >= 2 else { return }
        let start = points[0]
        let end = points[1]
        let tickCount = 10
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max(start.distance(to: end), 1)
        let normal = CGPoint(x: -dy / length, y: dx / length)

        var path = Path()
        for index in 0...tickCount {
            let ratio = CGFloat(index) / CGFloat(tickCount)
            let base = CGPoint(x: start.x + dx * ratio, y: start.y + dy * ratio)
            let halfTick: CGFloat = index % 5 == 0 ? 8 : 5
            path.move(to: CGPoint(x: base.x - normal.x * halfTick, y: base.y - normal.y * halfTick))
            path.addLine(to: CGPoint(x: base.x + normal.x * halfTick, y: base.y + normal.y * halfTick))
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    }

    private func drawCrosshair(at point: CGPoint, context: inout GraphicsContext, color: Color) {
        let size: CGFloat = 28
        var path = Path()
        path.move(to: CGPoint(x: point.x - size, y: point.y))
        path.addLine(to: CGPoint(x: point.x + size, y: point.y))
        path.move(to: CGPoint(x: point.x, y: point.y - size))
        path.addLine(to: CGPoint(x: point.x, y: point.y + size))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    }

    private func midpoint(_ points: [CGPoint]) -> CGPoint? {
        guard points.count >= 2 else { return nil }
        return CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}

private extension CGRect {
    init(_ first: CGPoint, _ second: CGPoint) {
        self.init(
            x: min(first.x, second.x),
            y: min(first.y, second.y),
            width: abs(first.x - second.x),
            height: abs(first.y - second.y)
        )
    }
}
