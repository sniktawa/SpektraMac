import AppKit
import SpektraEngine
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import SpektraMac

extension PhotoModelTests {
    /// How each of the app's views looks, in light and in dark, against the picture the maintainer
    /// approved, in `AppTests/Approved` (#405): a change can look wrong without failing a test.
    ///
    /// Each view is drawn off-screen, alone in an `NSHostingView` with the appearance set on it, by
    /// `cacheDisplay(in:to:)`, at 2× whatever the screen's. `ImageRenderer` drew the settings blank: it
    /// leaves out what AppKit draws. A whole window can't be drawn this way: the window server, not the
    /// views, draws its Liquid Glass, which came out black. So the pictures are of the window's content
    /// out of a window, which draws as a window in the background does, its glass as plain shapes.
    ///
    /// On a difference, the test fails with the approved picture, the new one and their difference
    /// attached, which the gate keeps in its result bundle; a new picture is approved with
    /// `tools/approve-pictures.py` (CONTRIBUTING.md, Pictures).
    ///
    /// The pictures are approved as the Fast plan draws them, under Metal's validation, which draws
    /// the photo a level or two differently in a few pixels: the other plans leave out the `picture`
    /// tag. It's a suite in ``PhotoModelTests``, so that its tests run one at a time with that
    /// suite's: beside them, its opens and renders changed when a photo there opened (#444).
    @Suite
    final class PictureTests {
        private let folder = URL.temporaryDirectory.appending(path: "PictureTests-\(UUID().uuidString)")
        private let suite: String
        private let defaults: UserDefaults
        private let model: PhotoModel
        /// The project the views read: an empty one of the test's own.
        private let library: LibraryModel

        init() async throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            suite = folder.appending(path: "Settings.plist").path
            defaults = try #require(UserDefaults(suiteName: suite))
            model = PhotoModel(defaults: defaults, addsToRecentPhotos: false)
            library = LibraryModel(photos: model, project: folder.appending(path: "Test.spektraproject"))
            try await until { !model.films.isEmpty }
        }

        isolated deinit {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }

        // MARK: The states

        /// The window with no photo, and the Log window, whose messages are none yet: each has the time
        /// it was written, which a picture can't hold still.
        @Test(.tags(.picture)) func withoutAPhoto() async throws {
            try await expectApproved(ContentView(), named: "empty", width: 1100, height: 760)
            try await expectApproved(LogView(), named: "log", width: 420, height: 480)
        }

        /// A photo open, its settings on each tab, and crop mode. The window shows the Film tab: the tab
        /// it shows is kept for its scene, which a window of the test's own isn't.
        @Test(.tags(.picture)) func aPhoto() async throws {
            try await open(1)
            try await expectApproved(ContentView(), named: "photo", width: 1100, height: 760)
            for category in [SettingsCategory.camera, .film, .print] {
                try await expectApproved(SettingsPanel(category: category), named: "settings-\(category)", width: 290, height: 700)
            }
            model.beginCropping()
            try await expectApproved(ContentView(), named: "crop", width: 1100, height: 760)
        }

        /// Several photos: their strip of thumbnails, the first chosen. Each thumbnail is made as the
        /// strip appears, which a view out of a window doesn't: they're made first, and the strip shows
        /// those the model keeps.
        @Test(.tags(.picture)) func severalPhotos() async throws {
            try await open(3)
            for url in model.photos {
                _ = await model.thumbnail(of: url, side: PhotoStrip.thumbnailSize * PhotoStrip.magnification, scale: 2)
            }
            try await expectApproved(PhotoStrip(model: model, width: 400), named: "strip", width: 400, height: 52)
        }

        // MARK: Comparing

        /// Draws `view` at `width` × `height` points, light and dark, and expects each picture to be the
        /// approved one named `name`, `-light` or `-dark`: its size, and each pixel's channels within
        /// ``channelTolerance``.
        private func expectApproved(_ view: some View, named name: String, width: Int, height: Int) async throws {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                // On the window's background, as out of a window there's none.
                let hosting = NSHostingView(rootView: view.environment(model).environment(library).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor)))
                hosting.frame = CGRect(x: 0, y: 0, width: width, height: height)
                hosting.appearance = NSAppearance(named: appearance)
                // Laid out, and what its views load once they appear, such as the strip's thumbnails.
                try await Task.sleep(for: .seconds(1))
                let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2,
                                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                rep.size = hosting.bounds.size
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                let picture = try #require(rep.cgImage)
                let file = "\(name)-\(look)"
                guard let url = Bundle(for: PictureTests.self).url(forResource: file, withExtension: "png"),
                      let approved = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    Attachment.record(picture, named: "new \(file)", as: .png)
                    Issue.record("No approved picture \(file).png: the new one is attached (CONTRIBUTING.md, Pictures)")
                    continue
                }
                guard approved.width == picture.width, approved.height == picture.height else {
                    Attachment.record(picture, named: "new \(file)", as: .png)
                    Issue.record("\(file) is \(picture.width) × \(picture.height) pixels, its approved picture \(approved.width) × \(approved.height)")
                    continue
                }
                let (old, new) = (try pixels(of: approved), try pixels(of: picture))
                // The difference: what differs in red, over the approved picture faded.
                var difference = old.map { $0 / 3 + 170 }
                var differing = 0
                for pixel in stride(from: 0, to: old.count, by: 4)
                where (0..<4).contains(where: { abs(Int(old[pixel + $0]) - Int(new[pixel + $0])) > channelTolerance }) {
                    differing += 1
                    difference.replaceSubrange(pixel..<pixel + 4, with: [255, 0, 0, 255])
                }
                if differing > 0 {
                    Attachment.record(approved, named: "approved \(file)", as: .png)
                    Attachment.record(picture, named: "new \(file)", as: .png)
                    Attachment.record(try image(of: difference, width: picture.width, height: picture.height),
                                      named: "difference \(file)", as: .png)
                    Issue.record("\(file): \(differing) pixels differ from the approved picture")
                }
            }
        }

        /// `image`'s pixels, as 8-bit RGBA in sRGB.
        private func pixels(of image: CGImage) throws -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes in
                CGContext(data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                          bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    .map { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) } != nil
            }
            try #require(drawn, "Could not draw a picture to compare it")
            return pixels
        }

        private func image(of pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
            try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                 provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                                 shouldInterpolate: false, intent: .defaultIntent))
        }

        // MARK: Helpers

        /// Opens `count` photos, the first showing, once its renders and thumbnails are done.
        private func open(_ count: Int) async throws {
            let urls = try (1...count).map { try photo($0) }
            let before = model.log.count
            model.open(urls)
            try await until { model.log.dropFirst(before).contains { $0.message.contains("thumbnails in") } }
        }

        /// Photo `number`, of 1200 × 800 in the test's folder: a gradient, a little different for each,
        /// as a photo's edit is kept by its contents.
        private func photo(_ number: Int) throws -> URL {
            let context = try #require(CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let colours = [CGColor(srgbRed: 0.05, green: 0.1, blue: 0.4, alpha: 1),
                           CGColor(srgbRed: 0.95, green: 0.7, blue: Double(number) / 10, alpha: 1)]
            let gradient = try #require(CGGradient(colorsSpace: nil, colors: colours as CFArray, locations: nil))
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1200, y: 800), options: [])
            let url = folder.appending(path: "\(number).jpg")
            let record = EditRecord(software: "PictureTests", summary: "", keywords: [], controls: Controls())
            try #require(context.makeImage()).write(to: url, as: .jpeg, metadata: nil, record: record)
            return url
        }

        private struct TimedOut: Error {}

        private func until(timeout: Duration = .seconds(30), _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + timeout
            while !condition() {
                guard ContinuousClock.now < deadline else { throw TimedOut() }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }
}

/// How far a pixel's channel may be from the approved picture's, out of 255.
private let channelTolerance = 0
