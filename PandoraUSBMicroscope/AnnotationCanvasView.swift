import SwiftUI

struct AnnotationCanvasView: View {
    @Binding var annotations: [CanvasAnnotation]
    @Binding var selectedTool: AnnotationTool
    @Binding var polygonCornerCount: Int
    @Binding var selectedAnnotationID: CanvasAnnotation.ID?
    @State private var draft: CanvasAnnotation?
    @State private var dragSession: AnnotationDragSession?
    @FocusState private var focusedTextAnnotationID: CanvasAnnotation.ID?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Canvas { context, size in
                    var drawingContext = context

                    for annotation in annotations where !isInlineOnlyAnnotationEditing(annotation) {
                        draw(annotation, in: size, context: &drawingContext, isDraft: false)
                    }

                    if let draft {
                        draw(draft, in: size, context: &drawingContext, isDraft: true)
                    }

                    if let selectedAnnotation {
                        drawSelection(for: selectedAnnotation, in: size, context: &drawingContext)
                    }
                }
                .contentShape(Rectangle())
                .gesture(annotationGesture(in: proxy.size))
                .onChange(of: polygonCornerCount) { _, newValue in
                    updateSelectedPolygonCornerCount(newValue, in: proxy.size)
                }

                inlineTextEditor(in: proxy.size)
            }
        }
        .allowsHitTesting(true)
    }

    private var selectedAnnotation: CanvasAnnotation? {
        guard let selectedAnnotationID else { return nil }
        return annotations.first { $0.id == selectedAnnotationID }
    }

    private func isInlineEditing(_ annotation: CanvasAnnotation) -> Bool {
        annotation.id == selectedAnnotationID && annotation.supportsEditableText
    }

    private func isInlineOnlyAnnotationEditing(_ annotation: CanvasAnnotation) -> Bool {
        isInlineEditing(annotation) && annotation.tool == .text
    }

    @ViewBuilder
    private func inlineTextEditor(in size: CGSize) -> some View {
        if let annotation = selectedAnnotation,
           annotation.supportsEditableText,
           let point = textPoint(for: annotation, in: size) {
            let rect = textRect(for: annotation, at: point)

            TextField("Label", text: Binding(
                get: { text(for: annotation.id) },
                set: { updateText($0, for: annotation.id) }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: CGFloat(annotation.effectiveTextFontSize), weight: .semibold))
            .foregroundStyle(annotation.effectiveTextColor.canvasColor)
            .multilineTextAlignment(.center)
            .focused($focusedTextAnnotationID, equals: annotation.id)
            .frame(width: rect.width, height: rect.height)
            .position(point)
            .help("Edit label text")
        }
    }

    private func text(for annotationID: CanvasAnnotation.ID) -> String {
        annotations.first { $0.id == annotationID }?.effectiveText ?? ""
    }

    private func updateText(_ text: String, for annotationID: CanvasAnnotation.ID) {
        guard let index = annotations.firstIndex(where: { $0.id == annotationID }),
              annotations[index].supportsEditableText else {
            return
        }

        guard text != annotations[index].effectiveText else { return }
        annotations[index].text = text
        annotations[index].textIsAutomatic = false
    }

    private func annotationGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if let dragSession {
                    update(dragSession, with: value, in: size)
                    return
                }

                if let editTarget = editTarget(at: value.startLocation, in: size),
                   let annotation = annotations.first(where: { $0.id == editTarget.annotationID }) {
                    selectedAnnotationID = editTarget.annotationID
                    focusedTextAnnotationID = annotation.supportsEditableText ? annotation.id : nil
                    dragSession = editTarget.handleIndex.map {
                        .handle(annotationID: editTarget.annotationID, pointIndex: $0, original: annotation)
                    } ?? .move(annotationID: editTarget.annotationID, original: annotation)
                    if let dragSession {
                        update(dragSession, with: value, in: size)
                    }
                    return
                }

                selectedAnnotationID = nil
                focusedTextAnnotationID = nil
                dragSession = .drawing
                updateDraft(with: value, in: size)
            }
            .onEnded { _ in
                if case .drawing = dragSession,
                   let draft,
                   isDrawable(draft, in: size) {
                    annotations.append(draft)
                    selectedAnnotationID = draft.id
                    focusedTextAnnotationID = draft.supportsEditableText ? draft.id : nil
                }

                self.draft = nil
                dragSession = nil
            }
    }

    private func update(_ session: AnnotationDragSession, with value: DragGesture.Value, in size: CGSize) {
        switch session {
        case .drawing:
            updateDraft(with: value, in: size)
        case let .move(annotationID, original):
            replaceAnnotation(move(original, by: value.translation, in: size), id: annotationID)
        case let .handle(annotationID, pointIndex, original):
            replaceAnnotation(updateHandle(pointIndex, of: original, to: value.location, in: size), id: annotationID)
        }
    }

    private func updateDraft(with value: DragGesture.Value, in size: CGSize) {
        let start = AnnotationPoint(value.startLocation, in: size)
        let current = AnnotationPoint(value.location, in: size)

        if draft == nil {
            draft = CanvasAnnotation(
                tool: selectedTool,
                points: [start],
                text: selectedTool == .text ? "Label" : selectedTool == .angle ? CanvasAnnotation.lineAngleText(from: value.startLocation, to: value.location) : nil,
                polygonSides: selectedTool == .polygon ? polygonCornerCount : nil,
                textIsAutomatic: selectedTool == .angle ? true : nil
            )
        }

        guard var activeDraft = draft else { return }

        switch selectedTool {
        case .freehand:
            activeDraft.points.append(current)
        case .polygon:
            activeDraft.polygonSides = polygonCornerCount
            activeDraft.points = Self.regularPolygonPoints(
                from: value.startLocation,
                to: value.location,
                in: size,
                sides: polygonCornerCount
            )
        case .text, .crosshair:
            activeDraft.points = [current]
        case .angle:
            activeDraft.points = [start, current]
            if activeDraft.usesAutomaticText {
                activeDraft.text = CanvasAnnotation.lineAngleText(from: value.startLocation, to: value.location)
            }
        default:
            activeDraft.points = [start, current]
        }

        draft = activeDraft
    }

    private func replaceAnnotation(_ annotation: CanvasAnnotation, id: CanvasAnnotation.ID) {
        guard let index = annotations.firstIndex(where: { $0.id == id }) else { return }
        annotations[index] = annotation
    }

    private func updateSelectedPolygonCornerCount(_ cornerCount: Int, in size: CGSize) {
        guard let selectedAnnotationID,
              let index = annotations.firstIndex(where: { $0.id == selectedAnnotationID }),
              annotations[index].tool == .polygon else {
            return
        }

        let points = annotations[index].points.map { $0.point(in: size) }
        guard !points.isEmpty else { return }

        let center = CGPoint(
            x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
            y: points.map(\.y).reduce(0, +) / CGFloat(points.count)
        )
        let averageRadius = points.map { $0.distance(to: center) }.reduce(0, +) / CGFloat(points.count)
        let edgeRadius = max(min(center.x, center.y, size.width - center.x, size.height - center.y), 1)
        let radius = min(max(averageRadius, 1), edgeRadius)

        annotations[index].polygonSides = Self.clampedPolygonSideCount(cornerCount)
        annotations[index].points = Self.regularPolygonPoints(
            center: center,
            radius: radius,
            in: size,
            sides: cornerCount
        )
    }

    private func move(_ annotation: CanvasAnnotation, by translation: CGSize, in size: CGSize) -> CanvasAnnotation {
        guard !annotation.points.isEmpty else { return annotation }

        var moved = annotation
        let points = annotation.points.map { $0.point(in: size) }
        let bounds = CGRect(points: points)
        let clampedTranslation = CGSize(
            width: min(max(translation.width, -bounds.minX), size.width - bounds.maxX),
            height: min(max(translation.height, -bounds.minY), size.height - bounds.maxY)
        )

        moved.points = points.map { point in
            AnnotationPoint(
                CGPoint(
                    x: point.x + clampedTranslation.width,
                    y: point.y + clampedTranslation.height
                ),
                in: size
            )
        }
        return moved
    }

    private func updateHandle(
        _ pointIndex: Int,
        of annotation: CanvasAnnotation,
        to location: CGPoint,
        in size: CGSize
    ) -> CanvasAnnotation {
        guard annotation.points.indices.contains(pointIndex) else { return annotation }

        var edited = annotation
        edited.points[pointIndex] = AnnotationPoint(location.clamped(to: size), in: size)
        if edited.tool == .angle, edited.usesAutomaticText {
            edited.text = angleText(for: edited, in: size)
        }
        return edited
    }

    private func editTarget(at location: CGPoint, in size: CGSize) -> AnnotationEditTarget? {
        if let selectedAnnotation,
           let handleIndex = hitHandleIndex(for: selectedAnnotation, at: location, in: size) {
            return AnnotationEditTarget(annotationID: selectedAnnotation.id, handleIndex: handleIndex)
        }

        for annotation in annotations.reversed() where hitTest(annotation, at: location, in: size) {
            return AnnotationEditTarget(annotationID: annotation.id, handleIndex: nil)
        }

        return nil
    }

    private func hitHandleIndex(for annotation: CanvasAnnotation, at location: CGPoint, in size: CGSize) -> Int? {
        for handle in handlePoints(for: annotation, in: size) {
            if handle.point.distance(to: location) <= 12 {
                return handle.index
            }
        }

        return nil
    }

    private func hitTest(_ annotation: CanvasAnnotation, at location: CGPoint, in size: CGSize) -> Bool {
        let points = annotation.points.map { $0.point(in: size) }
        guard !points.isEmpty else { return false }

        let threshold: CGFloat = 10
        switch annotation.tool {
        case .line, .arrow, .ruler, .scaleBar:
            return distanceToPolyline(location, points: points, closed: false) <= threshold
        case .freehand:
            return distanceToPolyline(location, points: points, closed: false) <= threshold
        case .angle:
            let lineHit = distanceToPolyline(location, points: points, closed: false) <= threshold
            if let labelPoint = textPoint(for: annotation, in: size) {
                return lineHit || textRect(for: annotation, at: labelPoint).insetBy(dx: -threshold, dy: -threshold).contains(location)
            }
            return lineHit
        case .polygon:
            return contains(location, inPolygon: points) || distanceToPolyline(location, points: points, closed: true) <= threshold
        case .rectangle:
            guard points.count >= 2 else { return false }
            return CGRect(points[0], points[1]).insetBy(dx: -threshold, dy: -threshold).contains(location)
        case .ellipse:
            guard points.count >= 2 else { return false }
            return ellipseContains(location, in: CGRect(points[0], points[1]).insetBy(dx: -threshold, dy: -threshold))
        case .text:
            return textRect(for: annotation, at: points[0]).insetBy(dx: -threshold, dy: -threshold).contains(location)
        case .crosshair:
            return points[0].distance(to: location) <= 28
        }
    }

    private func isDrawable(_ annotation: CanvasAnnotation, in size: CGSize) -> Bool {
        let points = annotation.points.map { $0.point(in: size) }
        guard !points.isEmpty else { return false }

        switch annotation.tool {
        case .text, .crosshair:
            return true
        case .polygon:
            return points.count >= 3 && CGRect(points: points).longestSide >= 4
        case .freehand:
            return points.count >= 2 && CGRect(points: points).longestSide >= 4
        default:
            guard points.count >= 2 else { return false }
            return points[0].distance(to: points[1]) >= 4
        }
    }

    private func handlePoints(for annotation: CanvasAnnotation, in size: CGSize) -> [(index: Int, point: CGPoint)] {
        guard annotation.tool != .freehand else { return [] }
        return annotation.points.enumerated().map { index, point in
            (index: index, point: point.point(in: size))
        }
    }

    private func distanceToPolyline(_ location: CGPoint, points: [CGPoint], closed: Bool) -> CGFloat {
        guard points.count >= 2 else { return .greatestFiniteMagnitude }

        var distance = CGFloat.greatestFiniteMagnitude
        for index in 0..<(points.count - 1) {
            distance = min(distance, location.distance(toSegmentFrom: points[index], to: points[index + 1]))
        }

        if closed, let first = points.first, let last = points.last {
            distance = min(distance, location.distance(toSegmentFrom: last, to: first))
        }

        return distance
    }

    private func contains(_ location: CGPoint, inPolygon points: [CGPoint]) -> Bool {
        guard points.count >= 3 else { return false }

        var isInside = false
        var previousIndex = points.count - 1
        for index in points.indices {
            let current = points[index]
            let previous = points[previousIndex]
            let crossesY = (current.y > location.y) != (previous.y > location.y)
            if crossesY {
                let denominator = previous.y - current.y
                guard abs(denominator) > .leastNonzeroMagnitude else {
                    previousIndex = index
                    continue
                }
                let xIntersection = (previous.x - current.x) * (location.y - current.y) / denominator + current.x
                if location.x < xIntersection {
                    isInside.toggle()
                }
            }
            previousIndex = index
        }

        return isInside
    }

    private func ellipseContains(_ location: CGPoint, in rect: CGRect) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let normalizedX = (location.x - center.x) / (rect.width / 2)
        let normalizedY = (location.y - center.y) / (rect.height / 2)
        return normalizedX * normalizedX + normalizedY * normalizedY <= 1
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
            if !isInlineEditing(annotation),
               let point = textPoint(for: annotation, in: size) {
                context.draw(
                    Text(annotation.effectiveText)
                        .font(.system(size: CGFloat(annotation.effectiveTextFontSize), weight: .semibold))
                        .foregroundStyle(annotation.effectiveTextColor.canvasColor),
                    at: point
                )
            }
        case .polygon:
            drawPolygon(points, context: &context, color: color, stroke: stroke)
        case .freehand:
            drawPolyline(points, context: &context, color: color, stroke: stroke)
        case .text:
            context.draw(
                Text(annotation.text ?? "Label")
                    .font(.system(size: CGFloat(annotation.effectiveTextFontSize), weight: .semibold))
                    .foregroundStyle(annotation.effectiveTextColor.canvasColor),
                at: points[0]
            )
        case .scaleBar:
            drawLine(points, context: &context, color: color, stroke: stroke, measurement: false)
            if let midpoint = midpoint(points) {
                context.draw(Text("scale").font(.caption).foregroundStyle(color), at: CGPoint(x: midpoint.x, y: midpoint.y - 14))
            }
        case .crosshair:
            drawCrosshair(at: points[0], context: &context, color: color)
        }
    }

    private func drawSelection(for annotation: CanvasAnnotation, in size: CGSize, context: inout GraphicsContext) {
        guard annotation.tool != .text else { return }

        let points = annotation.points.map { $0.point(in: size) }
        guard !points.isEmpty else { return }

        let selectionColor = Color.accentColor
        let bounds = CGRect(points: points).insetBy(dx: -8, dy: -8)
        context.stroke(
            Path(bounds),
            with: .color(selectionColor.opacity(0.9)),
            style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
        )

        for handle in handlePoints(for: annotation, in: size) {
            let rect = CGRect(
                x: handle.point.x - 5,
                y: handle.point.y - 5,
                width: 10,
                height: 10
            )
            let path = Path(ellipseIn: rect)
            context.fill(path, with: .color(.white))
            context.stroke(path, with: .color(selectionColor), lineWidth: 2)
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

    private func drawPolygon(
        _ points: [CGPoint],
        context: inout GraphicsContext,
        color: Color,
        stroke: StrokeStyle
    ) {
        guard points.count >= 3 else {
            drawPolyline(points, context: &context, color: color, stroke: stroke)
            return
        }

        var path = Path()
        path.move(to: points[0])
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        path.closeSubpath()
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

    private func textRect(for annotation: CanvasAnnotation, at point: CGPoint) -> CGRect {
        let fontSize = CGFloat(annotation.effectiveTextFontSize)
        let text = annotation.effectiveText
        let width = max(72, CGFloat(text.count) * fontSize * 0.62 + 28)
        let height = max(28, fontSize * 1.6)
        return CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
    }

    private func textPoint(for annotation: CanvasAnnotation, in size: CGSize) -> CGPoint? {
        switch annotation.tool {
        case .angle:
            return annotation.points.last?.point(in: size)
        case .text:
            return annotation.points.first?.point(in: size)
        default:
            return nil
        }
    }

    private func angleText(for annotation: CanvasAnnotation, in size: CGSize) -> String {
        guard let start = annotation.points.first?.point(in: size),
              let end = annotation.points.last?.point(in: size) else {
            return "0°"
        }

        return CanvasAnnotation.lineAngleText(from: start, to: end)
    }

    private static func regularPolygonPoints(
        from start: CGPoint,
        to end: CGPoint,
        in size: CGSize,
        sides: Int
    ) -> [AnnotationPoint] {
        let center = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let radius = max(min(abs(end.x - start.x), abs(end.y - start.y)) / 2, 1)

        return regularPolygonPoints(center: center, radius: radius, in: size, sides: sides)
    }

    private static func regularPolygonPoints(
        center: CGPoint,
        radius: CGFloat,
        in size: CGSize,
        sides: Int
    ) -> [AnnotationPoint] {
        let sideCount = clampedPolygonSideCount(sides)

        return (0..<sideCount).map { index in
            let angle = -CGFloat.pi / 2 + (2 * CGFloat.pi * CGFloat(index) / CGFloat(sideCount))
            let point = CGPoint(
                x: center.x + radius * cos(angle),
                y: center.y + radius * sin(angle)
            )
            return AnnotationPoint(point.clamped(to: size), in: size)
        }
    }

    private static func clampedPolygonSideCount(_ sides: Int) -> Int {
        max(3, min(sides, 12))
    }
}

private struct AnnotationEditTarget {
    let annotationID: CanvasAnnotation.ID
    let handleIndex: Int?
}

private enum AnnotationDragSession {
    case drawing
    case move(annotationID: CanvasAnnotation.ID, original: CanvasAnnotation)
    case handle(annotationID: CanvasAnnotation.ID, pointIndex: Int, original: CanvasAnnotation)
}

private extension AnnotationColor {
    var canvasColor: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }

    func distance(toSegmentFrom start: CGPoint, to end: CGPoint) -> CGFloat {
        let segment = CGPoint(x: end.x - start.x, y: end.y - start.y)
        let lengthSquared = segment.x * segment.x + segment.y * segment.y
        guard lengthSquared > 0 else { return distance(to: start) }

        let projection = ((x - start.x) * segment.x + (y - start.y) * segment.y) / lengthSquared
        let clampedProjection = min(max(projection, 0), 1)
        let closest = CGPoint(
            x: start.x + clampedProjection * segment.x,
            y: start.y + clampedProjection * segment.y
        )
        return distance(to: closest)
    }

    func clamped(to size: CGSize) -> CGPoint {
        CGPoint(
            x: min(max(x, 0), max(size.width, 0)),
            y: min(max(y, 0), max(size.height, 0))
        )
    }
}

private extension CGRect {
    init(points: [CGPoint]) {
        let minX = points.map(\.x).min() ?? 0
        let maxX = points.map(\.x).max() ?? 0
        let minY = points.map(\.y).min() ?? 0
        let maxY = points.map(\.y).max() ?? 0
        self.init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    init(_ first: CGPoint, _ second: CGPoint) {
        self.init(
            x: min(first.x, second.x),
            y: min(first.y, second.y),
            width: abs(first.x - second.x),
            height: abs(first.y - second.y)
        )
    }

    var longestSide: CGFloat {
        max(width, height)
    }
}
