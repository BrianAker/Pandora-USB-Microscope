import AVFoundation
import SwiftUI

struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    let videoGravity: AVLayerVideoGravity

    func makeNSView(context: Context) -> PreviewLayerView {
        let view = PreviewLayerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = videoGravity
        return view
    }

    func updateNSView(_ nsView: PreviewLayerView, context: Context) {
        nsView.previewLayer.session = session
        nsView.previewLayer.videoGravity = videoGravity
    }
}

final class PreviewLayerView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = previewLayer
        previewLayer.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer = previewLayer
        previewLayer.backgroundColor = NSColor.black.cgColor
    }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
    }
}

struct PreviewStageView: View {
    @EnvironmentObject private var controller: CaptureController
    @State private var panOffset = CGSize.zero
    @State private var lastPanOffset = CGSize.zero

    private var previewScale: CGFloat {
        switch controller.zoomMode {
        case .fit:
            return 1
        case .actualSize:
            return 1
        case .custom:
            return CGFloat(controller.zoomScale)
        }
    }

    private var videoAspectRatio: CGFloat {
        guard let selectedFormatID = controller.selectedFormatID,
              let format = controller.formats.first(where: { $0.id == selectedFormatID }),
              format.height > 0 else {
            return 16.0 / 9.0
        }

        return CGFloat(format.width) / CGFloat(format.height)
    }

    var body: some View {
        GeometryReader { proxy in
            let fittedSize = Self.fittedSize(for: proxy.size, aspectRatio: videoAspectRatio)

            ZStack {
                Color.black

                ZStack {
                    CameraPreviewView(session: controller.session, videoGravity: .resizeAspect)

                    AnnotationCanvasView(
                        annotations: $controller.annotations,
                        selectedTool: $controller.selectedAnnotationTool
                    )
                }
                .frame(width: fittedSize.width, height: fittedSize.height)
                .scaleEffect(previewScale)
                .offset(panOffset)
                .animation(.easeInOut(duration: 0.16), value: controller.zoomMode)
                .animation(.easeInOut(duration: 0.16), value: controller.zoomScale)

                if controller.authorizationStatus != .authorized {
                    ContentUnavailableView(
                        "Camera Access Needed",
                        systemImage: "camera",
                        description: Text(controller.statusMessage)
                    )
                    .padding()
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
                } else if controller.devices.isEmpty {
                    ContentUnavailableView(
                        "No Camera Found",
                        systemImage: "video.slash",
                        description: Text("Connect a USB microscope that macOS exposes as a camera.")
                    )
                    .padding()
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard controller.zoomMode == .custom else { return }
                        panOffset = CGSize(
                            width: lastPanOffset.width + value.translation.width,
                            height: lastPanOffset.height + value.translation.height
                        )
                    }
                    .onEnded { _ in
                        lastPanOffset = panOffset
                    }
            )
            .onChange(of: controller.zoomMode) { _, mode in
                if mode != .custom {
                    panOffset = .zero
                    lastPanOffset = .zero
                }
            }
        }
    }

    private static func fittedSize(for containerSize: CGSize, aspectRatio: CGFloat) -> CGSize {
        guard containerSize.width > 0, containerSize.height > 0, aspectRatio > 0 else {
            return containerSize
        }

        let containerRatio = containerSize.width / containerSize.height
        if containerRatio > aspectRatio {
            let height = containerSize.height
            return CGSize(width: height * aspectRatio, height: height)
        }

        let width = containerSize.width
        return CGSize(width: width, height: width / aspectRatio)
    }
}
