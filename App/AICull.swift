import CoreGraphics
import Foundation
import ImageIO
import Observation
import SwiftUI
import Vision

// AI Cull: a first pass over a shoot, on this Mac alone (Apple's Vision, nothing downloaded and
// nothing sent anywhere). Each photo is measured for how sharp it is where it's sharpest, how
// pleasing Vision finds it, and its faces: how good a portrait the main one is, and whether its
// eyes look closed. Frames that are near copies of each other, as a burst's, are grouped, and
// the best of each group stands for it. The best of those are flagged as picks, as many as asked for.

/// What AI Cull measured of a photo.
nonisolated struct CullAnalysis: Sendable, Equatable {
    /// How sharp it is where it's sharpest (on the main face, mostly, if it has one): the variance
    /// of its edges there, which only compares between photos of one shoot.
    var sharpness: Double
    /// Vision's score for how pleasing the photo is, -1 to 1: nil if it gave none.
    var aesthetics: Double?
    /// Vision takes it for a record of something (a receipt, a screenshot), not a photo to keep.
    var isUtility = false
    /// How many faces it found.
    var faces = 0
    /// How good a portrait the largest face is, 0 to 1: nil with no face.
    var faceQuality: Double?
    /// The largest face's eyes both look closed. A guess from the eyes' outlines.
    var eyesClosed = false
    /// The part of the photo that's pure black or pure white.
    var clipped = 0.0
    /// When it was taken, if the file says.
    var date: Date?
    /// Vision's description of what's in it, as a direction: near copies point the same way.
    var featurePrint: [Float] = []

    /// How far apart two photos are in what they show, 0 for the same to 2 for opposite. About
    /// 0.5 and under for frames of one burst.
    func distance(to other: CullAnalysis) -> Float {
        guard !featurePrint.isEmpty, featurePrint.count == other.featurePrint.count else { return 2 }
        var sum: Float = 0
        for index in featurePrint.indices {
            let difference = featurePrint[index] - other.featurePrint[index]
            sum += difference * difference
        }
        return sum.squareRoot()
    }
}

/// Measures a photo for AI Cull, away from the main actor.
nonisolated enum CullAnalyzer {
    /// The long side photos are measured at: enough for Vision and to tell a soft frame from a
    /// sharp one, and a fraction of the time the whole photo would take.
    static let longSide = 1536

    static func analyze(_ url: URL) -> CullAnalysis? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: longSide,
              ] as CFDictionary),
              let grey = Grey(image) else { return nil }
        var analysis = CullAnalysis(sharpness: 0)
        analysis.date = dateTaken(of: source)
        analysis.clipped = grey.clipped

        // Each request alone: one that fails leaves the others' results.
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let aesthetics = VNCalculateImageAestheticsScoresRequest()
        if (try? handler.perform([aesthetics])) != nil, let scores = aesthetics.results?.first {
            analysis.aesthetics = Double(scores.overallScore)
            analysis.isUtility = scores.isUtility
        }
        let describing = VNGenerateImageFeaturePrintRequest()
        if (try? handler.perform([describing])) != nil, let observation = describing.results?.first {
            analysis.featurePrint = normalized(observation)
        }
        var mainFace: CGRect?
        let quality = VNDetectFaceCaptureQualityRequest()
        if (try? handler.perform([quality])) != nil, let faces = quality.results, !faces.isEmpty {
            analysis.faces = faces.count
            if let largest = faces.max(by: { area($0.boundingBox) < area($1.boundingBox) }) {
                mainFace = largest.boundingBox
                analysis.faceQuality = largest.faceCaptureQuality.map { Double($0) }
            }
        }
        let landmarks = VNDetectFaceLandmarksRequest()
        if (try? handler.perform([landmarks])) != nil,
           let largest = landmarks.results?.max(by: { area($0.boundingBox) < area($1.boundingBox) }) {
            // A face too small to see its eyes says nothing of them.
            let width = Double(largest.boundingBox.width) * Double(image.width)
            let height = Double(largest.boundingBox.height) * Double(image.height)
            if width >= 90, let left = largest.landmarks?.leftEye, let right = largest.landmarks?.rightEye {
                let size = CGSize(width: width, height: height)
                let open = [left, right].map { openness(of: $0.normalizedPoints, in: size) }
                analysis.eyesClosed = open.allSatisfy { $0 < closedEye }
            }
        }

        let overall = grey.sharpestTiles()
        if let mainFace, let face = grey.sharpness(in: mainFace) {
            // The face is where a portrait has to be sharp: the rest counts for less.
            analysis.sharpness = 0.7 * face + 0.3 * overall
        } else {
            analysis.sharpness = overall
        }
        return analysis
    }

    /// An eye's height over its width under which it counts as closed.
    static let closedEye = 0.11

    private static func area(_ rect: CGRect) -> Double { Double(rect.width) * Double(rect.height) }

    /// How open an eye is, from its outline (points in parts of its face's box, of `size` pixels):
    /// its height over its width, about 0.3 open and near 0 closed. From the outline's area, so a
    /// tilted head measures the same.
    static func openness(of points: [CGPoint], in size: CGSize) -> Double {
        guard points.count >= 3 else { return 1 }
        let xs = points.map { Double($0.x) * Double(size.width) }
        let ys = points.map { Double($0.y) * Double(size.height) }
        var doubleArea = 0.0
        var width = 0.0
        for index in points.indices {
            let next = (index + 1) % points.count
            doubleArea += xs[index] * ys[next] - xs[next] * ys[index]
            for other in (index + 1)..<points.count {
                width = max(width, hypot(xs[index] - xs[other], ys[index] - ys[other]))
            }
        }
        guard width > 0 else { return 1 }
        // An ellipse's area is π/4 of its width times its height.
        return abs(doubleArea) / 2 / (Double.pi / 4 * width * width)
    }

    /// Vision's feature print as numbers of length 1.
    private static func normalized(_ observation: VNFeaturePrintObservation) -> [Float] {
        let count = observation.elementCount
        var values: [Float] = observation.data.withUnsafeBytes { bytes in
            switch observation.elementType {
            case .float: Array(bytes.bindMemory(to: Float.self).prefix(count))
            case .double: bytes.bindMemory(to: Double.self).prefix(count).map { Float($0) }
            default: []
            }
        }
        let length = values.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { return [] }
        for index in values.indices {
            values[index] /= length
        }
        return values
    }

    private static func dateTaken(of source: CGImageSource) -> Date? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: text)
    }

    /// A photo's lightness, 8 bits a pixel, the top row first.
    struct Grey {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        init?(_ image: CGImage) {
            let (width, height) = (image.width, image.height)
            guard width >= 16, height >= 16 else { return nil }
            var pixels = [UInt8](repeating: 0, count: width * height)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            self.width = width
            self.height = height
            self.pixels = pixels
        }

        /// For the tests: pixels as given.
        init(width: Int, height: Int, pixels: [UInt8]) {
            self.width = width
            self.height = height
            self.pixels = pixels
        }

        /// The part of the pixels that's pure black or pure white.
        var clipped: Double {
            var count = 0
            for pixel in pixels where pixel <= 2 || pixel >= 253 {
                count += 1
            }
            return Double(count) / Double(pixels.count)
        }

        /// How strong the edges are in the columns `xs` of the rows `ys`: the variance of each
        /// pixel's difference from its four neighbours (a Laplacian), high where there's fine
        /// detail in focus and low where it's soft. Nil for a part too small to say.
        func sharpness(columns xs: Range<Int>, rows ys: Range<Int>) -> Double? {
            let (left, right) = (max(1, xs.lowerBound), min(width - 1, xs.upperBound))
            let (top, bottom) = (max(1, ys.lowerBound), min(height - 1, ys.upperBound))
            guard right - left >= 8, bottom - top >= 8 else { return nil }
            let (xs, ys) = (left..<right, top..<bottom)
            var sum = 0.0
            var squares = 0.0
            pixels.withUnsafeBufferPointer { pixels in
                for y in ys {
                    let row = y * width
                    for x in xs {
                        let here = row + x
                        let edge = Double(4 * Int(pixels[here]) - Int(pixels[here - 1]) - Int(pixels[here + 1])
                            - Int(pixels[here - width]) - Int(pixels[here + width]))
                        sum += edge
                        squares += edge * edge
                    }
                }
            }
            let count = Double(xs.count * ys.count)
            let mean = sum / count
            return squares / count - mean * mean
        }

        /// The sharpness within `box`, a part of the photo as Vision gives it: in parts of its
        /// width and height, from the bottom left.
        func sharpness(in box: CGRect) -> Double? {
            let (left, right) = (Int(Double(box.minX) * Double(width)), Int(Double(box.maxX) * Double(width)))
            let (top, bottom) = (Int((1 - Double(box.maxY)) * Double(height)), Int((1 - Double(box.minY)) * Double(height)))
            guard left < right, top < bottom else { return nil }
            return sharpness(columns: left..<right, rows: top..<bottom)
        }

        /// The sharpness of the photo where it's sharpest: the mean of the three sharpest of 6 × 4
        /// tiles. Not of the whole photo, most of which a wide aperture leaves soft on purpose.
        func sharpestTiles() -> Double {
            var tiles: [Double] = []
            for row in 0..<4 {
                for column in 0..<6 {
                    let xs = column * width / 6..<(column + 1) * width / 6
                    let ys = row * height / 4..<(row + 1) * height / 4
                    if let tile = sharpness(columns: xs, rows: ys) {
                        tiles.append(tile)
                    }
                }
            }
            let best = tiles.sorted(by: >).prefix(3)
            return best.isEmpty ? 0 : best.reduce(0, +) / Double(best.count)
        }
    }
}

/// How alike frames have to be to count as one burst.
nonisolated enum CullSimilarity: String, CaseIterable, Identifiable, Sendable {
    case strict = "Only near copies"
    case normal = "Similar frames"
    case loose = "The same scene"

    var id: Self { self }

    /// The most two frames of a group are apart (``CullAnalysis/distance(to:)``).
    var distance: Float {
        switch self {
        case .strict: 0.35
        case .normal: 0.5
        case .loose: 0.65
        }
    }
}

/// What AI Cull makes of the photos measured: which to pick and which to reject.
nonisolated enum CullChooser {
    struct Photo: Sendable {
        var id: UUID
        var name: String
        var analysis: CullAnalysis
    }

    struct Choice: Sendable, Equatable {
        var picks: Set<UUID> = []
        var rejects: Set<UUID> = []
        /// Each photo's score, 0 to 1.
        var scores: [UUID: Double] = [:]
        /// How many groups of alike frames the photos fell into.
        var groups = 0
    }

    /// Scores `photos`, groups the frames that follow each other no more than `similarity` apart,
    /// and picks about `keep` of them (a part, 0 to 1): the best of each group first, by score,
    /// then the next best if there are fewer groups than that. With `marksRejects`, a frame that's
    /// among the softest tenth or has its eyes closed is rejected, if its group has a better one.
    static func choose(_ photos: [Photo], keep: Double, similarity: CullSimilarity, marksRejects: Bool) -> Choice {
        guard !photos.isEmpty else { return Choice() }
        // In the order taken, if every file says when, else by name: a burst's frames are together.
        let dated = photos.allSatisfy { $0.analysis.date != nil }
        let ordered = photos.sorted { one, other in
            if dated, let first = one.analysis.date, let second = other.analysis.date, first != second {
                return first < second
            }
            return one.name.localizedStandardCompare(other.name) == .orderedAscending
        }
        // Sharpness only compares within the shoot: each photo's place among them, 0 to 1.
        let bySharpness = ordered.indices.sorted { ordered[$0].analysis.sharpness < ordered[$1].analysis.sharpness }
        var rank = [Double](repeating: 1, count: ordered.count)
        if ordered.count > 1 {
            for (place, index) in bySharpness.enumerated() {
                rank[index] = Double(place) / Double(ordered.count - 1)
            }
        }
        var choice = Choice()
        var scores = [Double](repeating: 0, count: ordered.count)
        for (index, photo) in ordered.enumerated() {
            scores[index] = score(photo.analysis, sharpnessRank: rank[index])
            choice.scores[photo.id] = scores[index]
        }
        // A frame joins the group before it if it's like the last frame and not far from the first.
        var groups: [[Int]] = []
        for index in ordered.indices {
            if let group = groups.last, let first = group.first, let last = group.last,
               ordered[index].analysis.distance(to: ordered[last].analysis) <= similarity.distance,
               ordered[index].analysis.distance(to: ordered[first].analysis) <= similarity.distance * 1.5 {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }
        choice.groups = groups.count
        let winners = groups.compactMap { group in group.max { scores[$0] < scores[$1] } }
        let winnerSet = Set(winners)
        let wanted = min(ordered.count, max(1, Int((keep * Double(ordered.count)).rounded())))
        let others = ordered.indices.filter { !winnerSet.contains($0) }
        let inOrder = winners.sorted { scores[$0] > scores[$1] } + others.sorted { scores[$0] > scores[$1] }
        let picked = Set(inOrder.prefix(wanted))
        choice.picks = Set(picked.map { ordered[$0].id })
        if marksRejects {
            for group in groups where group.count > 1 {
                for index in group where !picked.contains(index) && !winnerSet.contains(index) {
                    if ordered[index].analysis.eyesClosed || rank[index] < 0.1 {
                        choice.rejects.insert(ordered[index].id)
                    }
                }
            }
        }
        return choice
    }

    /// A photo's score, 0 to 1, from what was measured and its sharpness's place in the shoot.
    static func score(_ analysis: CullAnalysis, sharpnessRank: Double) -> Double {
        let pleasing = analysis.aesthetics.map { ($0 + 1) / 2 } ?? 0.5
        var score: Double
        if let face = analysis.faceQuality {
            score = 0.4 * sharpnessRank + 0.3 * pleasing + 0.3 * face
        } else {
            score = 0.55 * sharpnessRank + 0.45 * pleasing
        }
        if analysis.eyesClosed { score -= 0.25 }
        if analysis.isUtility { score -= 0.1 }
        if analysis.clipped > 0.25 { score -= 0.1 }
        return min(1, max(0, score))
    }
}

/// AI Cull's run over a project's photos: measuring them, a few at a time, and flagging the picks.
@Observable
final class AICull {
    enum Phase: Equatable {
        case idle
        case analyzing(done: Int, total: Int)
        case finished(Summary)
    }

    struct Summary: Equatable {
        var photos: Int
        var picks: Int
        var rejects: Int
        var groups: Int
        /// Photos that couldn't be read.
        var unread: Int
    }

    struct Options {
        var keep: Double
        var similarity: CullSimilarity
        var marksRejects: Bool
        /// Leaves alone the photos that have a flag or stars already.
        var keepsMarks: Bool
    }

    private(set) var phase = Phase.idle
    /// What's been measured this launch, by photo: a second run with other options needn't measure again.
    @ObservationIgnored private var analyses: [LibraryItem.ID: CullAnalysis] = [:]
    @ObservationIgnored private var isCancelled = false

    var isRunning: Bool {
        if case .analyzing = phase { return true }
        return false
    }

    func cancel() {
        isCancelled = true
    }

    /// Back to the options, from a finished run.
    func reset() {
        if !isRunning { phase = .idle }
    }

    /// Measures `items` and flags the picks among them in `library`, as one undo step.
    func run(on items: [LibraryItem], in library: LibraryModel, options: Options) async {
        guard !isRunning else { return }
        let items = options.keepsMarks ? items.filter { $0.flag == nil && $0.rating == nil } : items
        let jobs = items.compactMap { item in library.url(of: item).map { (item.id, $0) } }
        isCancelled = false
        var pending = jobs.filter { analyses[$0.0] == nil }[...]
        var done = jobs.count - pending.count
        phase = .analyzing(done: done, total: jobs.count)
        // A few at a time: each reads its whole file, and Vision uses the cores it finds.
        let width = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2))
        var running = 0
        await withTaskGroup(of: (LibraryItem.ID, CullAnalysis?).self) { group in
            while (!pending.isEmpty && !isCancelled) || running > 0 {
                while running < width, !pending.isEmpty, !isCancelled {
                    let (id, url) = pending.removeFirst()
                    group.addTask(priority: .userInitiated) { (id, CullAnalyzer.analyze(url)) }
                    running += 1
                }
                guard let (id, analysis) = await group.next() else { break }
                running -= 1
                done += 1
                if let analysis {
                    analyses[id] = analysis
                }
                phase = .analyzing(done: done, total: jobs.count)
            }
        }
        guard !isCancelled else {
            phase = .idle
            return
        }
        let measured = items.compactMap { item in
            analyses[item.id].map { CullChooser.Photo(id: item.id, name: item.name, analysis: $0) }
        }
        let similarity = options.similarity
        let (keep, marksRejects) = (options.keep, options.marksRejects)
        let choice = await Task.detached(priority: .userInitiated) {
            CullChooser.choose(measured, keep: keep, similarity: similarity, marksRejects: marksRejects)
        }.value
        library.applyAICull(choice)
        phase = .finished(Summary(photos: measured.count, picks: choice.picks.count, rejects: choice.rejects.count,
                                  groups: choice.groups, unread: items.count - measured.count))
    }
}

// MARK: - Views

/// The AI Cull sheet: what to run it on and how much to keep, its progress, and what it did.
struct AICullSheet: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("aiCullKeep") private var keep = 0.25
    @AppStorage("aiCullSimilarity") private var similarity = CullSimilarity.normal
    @AppStorage("aiCullMarksRejects") private var marksRejects = false
    @AppStorage("aiCullKeepsMarks") private var keepsMarks = true

    /// The photos it runs on: those selected, if more than one is, else all the grid shows.
    private var targets: [LibraryItem] {
        let shown = library.shownItems
        let selected = shown.filter { library.selection.contains($0.id) }
        return selected.count > 1 ? selected : shown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("AI Cull", systemImage: "sparkles")
                .font(.title2.weight(.semibold))
            switch library.aiCull.phase {
            case .idle: options
            case .analyzing(let done, let total): progress(done: done, total: total)
            case .finished(let summary): result(summary)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    @ViewBuilder private var options: some View {
        let targets = self.targets
        let selected = targets.count != library.shownItems.count
        Text("Looks at \(targets.count) \(selected ? "selected " : "")photo\(targets.count == 1 ? "" : "s") on this Mac and flags the best as picks: the sharpest, best-looking frame of each burst, with eyes open. Nothing leaves your computer.")
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Form {
            Picker("Keep about", selection: $keep) {
                Text("1 in 10").tag(0.1)
                Text("1 in 5").tag(0.2)
                Text("1 in 4").tag(0.25)
                Text("1 in 3").tag(1.0 / 3)
                Text("Half").tag(0.5)
            }
            Picker("Group as one", selection: $similarity) {
                ForEach(CullSimilarity.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Flag blurry and blinking frames as rejects", isOn: $marksRejects)
            Toggle("Leave photos I've already flagged or rated", isOn: $keepsMarks)
        }
        .formStyle(.columns)
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Cull \(targets.count) Photo\(targets.count == 1 ? "" : "s")") {
                let options = AICull.Options(keep: keep, similarity: similarity, marksRejects: marksRejects, keepsMarks: keepsMarks)
                Task { await library.aiCull.run(on: targets, in: library, options: options) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(targets.isEmpty)
        }
    }

    @ViewBuilder private func progress(done: Int, total: Int) -> some View {
        ProgressView(value: Double(done), total: Double(max(1, total))) {
            Text("Looking at photo \(min(done + 1, total)) of \(total)…")
        }
        HStack {
            Spacer()
            Button("Stop") { library.aiCull.cancel() }
                .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private func result(_ summary: AICull.Summary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Picked \(summary.picks) of \(summary.photos) photos, from \(summary.groups) group\(summary.groups == 1 ? "" : "s") of similar frames.")
            if summary.rejects > 0 {
                Text("Rejected \(summary.rejects) blurry or blinking frame\(summary.rejects == 1 ? "" : "s").")
            }
            if summary.unread > 0 {
                Text("\(summary.unread) couldn't be read and \(summary.unread == 1 ? "was" : "were") left alone.")
                    .foregroundStyle(.secondary)
            }
            Text("Edit › Undo takes it all back. Sort by AI Score to see how each photo ranked.")
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("Change Options") { library.aiCull.reset() }
            Spacer()
            Button("Show Picks") {
                library.flagFilter = .picks
                library.aiCull.reset()
                dismiss()
            }
            Button("Done") {
                library.aiCull.reset()
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}
