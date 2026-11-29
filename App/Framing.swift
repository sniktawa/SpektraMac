import CoreGraphics
import SpektraEngine

nonisolated extension Controls {
    var unframed: Controls { resetting(.crop, to: Controls()) }

    /// Project crops use fractions so selective paste works across image sizes. Older projects
    /// measured them after zooming the image to cover the corners exposed by straightening.
    func frame(for size: CGSize) -> Framing {
        var frame = Framing(quarterTurns: -(rotation % 4), angle: min(45, max(-45, straighten)))
        let turned = frame.turned(size)
        let bounds = CGRect(origin: .zero, size: turned)
        let scale: Double
        if usesFrameCoordinates || straighten == 0 {
            scale = 1
        } else {
            let angle = abs(straighten) * .pi / 180
            scale = cos(angle) + max(turned.width / turned.height, turned.height / turned.width) * sin(angle)
        }
        let rect = CGRect(x: bounds.midX + (cropX - 0.5) * turned.width / scale,
                          y: bounds.midY + (cropY - 0.5) * turned.height / scale,
                          width: cropWidth * turned.width / scale, height: cropHeight * turned.height / scale)
        // A frame pasted onto a different aspect ratio may need to move or shrink to fit.
        guard rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0,
              rect.midX.isFinite, rect.midY.isFinite else { return .whole }
        let photo = StraightenedPhoto(size: turned, angle: frame.angle)
        let fitted = photo.contains(rect) ? rect : photo.fitted(rect)
        let pixels = CGRect(x: fitted.minX.rounded(), y: fitted.minY.rounded(),
                            width: max(1, fitted.width.rounded()), height: max(1, fitted.height.rounded()))
        frame.crop = pixels == bounds ? nil : pixels
        return frame
    }

    mutating func store(frame: Framing, size: CGSize) {
        self = unframed
        guard frame != .whole else { return }
        usesFrameCoordinates = true
        rotation = (4 - frame.quarterTurns) % 4
        straighten = frame.angle
        let turned = frame.turned(size)
        if let crop = frame.crop {
            cropX = crop.minX / turned.width
            cropY = crop.minY / turned.height
            cropWidth = crop.width / turned.width
            cropHeight = crop.height / turned.height
        }
    }
}
