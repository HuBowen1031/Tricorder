import SwiftUI

// Render the plot alone, at its displayed size. Never read the window or RGB camera.
@MainActor
enum DepthPhoto {
    static func render<Plot: View>(_ plot: Plot, size: CGSize, scale: CGFloat) -> CGImage? {
        guard size.width > 1, size.height > 1, scale > 0 else { return nil }
        let renderer = ImageRenderer(content: plot.frame(width: size.width, height: size.height)
            .background(Color.black).environment(\.colorScheme, .dark))
        renderer.scale = scale
        renderer.isOpaque = true
        return renderer.cgImage
    }
}

#if os(iOS)
import AVKit
import Photos
import UIKit

@MainActor
final class DepthPhotos: ObservableObject {
    @Published private(set) var saving = false
    @Published private(set) var saved = false
    @Published var error: String?
    private var confirmation: Task<Void, Never>?

    func save(_ snapshot: @autoclosure () -> CGImage?) {
        guard !saving else { return }
        confirmation?.cancel()
        saved = false
        // Resolve the frame before the system permission prompt can interrupt capture.
        guard let image = snapshot() else {
            error = "The scan could not be rendered. Try again."
            return
        }
        saving = true
        Task {
            defer { saving = false }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                error = "Allow Tricorder to add photos in Settings to save LiDAR scans."
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: UIImage(cgImage: image))
                }
                saved = true
                #if DEBUG
                print("LiDAR: viewport saved to Photos")
                #endif
                dismissConfirmationLater()
            } catch {
                self.error = "Photos could not save this scan. Check available storage and try again."
            }
        }
    }

    private func dismissConfirmationLater() {
        confirmation = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.saved = false }
        }
    }
}

extension View {
    @ViewBuilder
    func depthShutter(enabled: Bool, capture: @escaping () -> Void) -> some View {
        if #available(iOS 18, *) {
            onCameraCaptureEvent(isEnabled: enabled) { event in
                if event.phase == .ended { capture() }
            }
        } else {
            self
        }
    }
}
#endif
