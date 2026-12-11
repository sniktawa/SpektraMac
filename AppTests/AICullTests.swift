import CoreGraphics
import Foundation
import Testing
@testable import SpektraMac

/// AI Cull's own working (AICull.swift), apart from what Vision measures: how sharp a photo is by
/// its edges, how open an eye is by its outline, and which photos are picked of those measured.
struct AICullTests {
    @Test(.tags(.logic)) func fineDetailIsSharperThanNone() {
        let flat = CullAnalyzer.Grey(width: 64, height: 64, pixels: [UInt8](repeating: 128, count: 64 * 64))
        // Every pixel the opposite of its neighbours: the finest detail there is.
        let checks = CullAnalyzer.Grey(width: 64, height: 64, pixels: (0..<64 * 64).map { ($0 / 64 + $0 % 64) % 2 == 0 ? 0 : 255 })
        #expect(flat.sharpestTiles() == 0)
        #expect(checks.sharpestTiles() > 1000)
        #expect(flat.clipped == 0)
        #expect(checks.clipped == 1)
        // A part of it as Vision names one, and a part too small to say.
        #expect((checks.sharpness(in: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)) ?? 0) > 1000)
        #expect(checks.sharpness(in: CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.05)) == nil)
    }

    /// An eye's outline: an ellipse `height` high and 30 wide, turned by `angle`, in a face's box of
    /// 100 pixels a side.
    private func eye(height: Double, turnedBy angle: Double = 0) -> [CGPoint] {
        (0..<16).map { step in
            let around = Double(step) / 16 * 2 * Double.pi
            let (x, y) = (15 * cos(around), height / 2 * sin(around))
            return CGPoint(x: 0.5 + (x * cos(angle) - y * sin(angle)) / 100, y: 0.5 + (x * sin(angle) + y * cos(angle)) / 100)
        }
    }

    @Test(.tags(.logic)) func anEyeIsClosedByItsOutline() {
        let face = CGSize(width: 100, height: 100)
        let open = CullAnalyzer.openness(of: eye(height: 9), in: face)
        #expect(abs(open - 0.3) < 0.03)
        #expect(open > CullAnalyzer.closedEye)
        #expect(CullAnalyzer.openness(of: eye(height: 1.5), in: face) < CullAnalyzer.closedEye)
        // The same with the head tilted.
        #expect(abs(CullAnalyzer.openness(of: eye(height: 9, turnedBy: 0.6), in: face) - open) < 0.01)
    }

    @Test(.tags(.logic)) func scoreWeighsSharpnessLooksAndTheFace() {
        var portrait = CullAnalysis(sharpness: 1, aesthetics: 1, faces: 1, faceQuality: 1)
        #expect(abs(CullChooser.score(portrait, sharpnessRank: 1) - 1) < 1e-9)
        portrait.eyesClosed = true
        #expect(abs(CullChooser.score(portrait, sharpnessRank: 1) - 0.75) < 1e-9)
        // No face and no score from Vision: half marks for its looks.
        #expect(abs(CullChooser.score(CullAnalysis(sharpness: 1), sharpnessRank: 0) - 0.225) < 1e-9)
    }

    @Test(.tags(.logic)) func theBestOfEachBurstIsPicked() {
        func photo(_ name: String, sharpness: Double, shows print: [Float], eyesClosed: Bool = false) -> CullChooser.Photo {
            CullChooser.Photo(id: UUID(), name: name,
                              analysis: CullAnalysis(sharpness: sharpness, eyesClosed: eyesClosed, featurePrint: print))
        }
        // Two bursts of three, of two scenes: given out of order, as a project may have them.
        let a1 = photo("A1.jpg", sharpness: 10, shows: [1, 0])
        let a2 = photo("A2.jpg", sharpness: 50, shows: [1, 0])
        let a3 = photo("A3.jpg", sharpness: 30, shows: [1, 0], eyesClosed: true)
        let b1 = photo("B1.jpg", sharpness: 5, shows: [0, 1])
        let b2 = photo("B2.jpg", sharpness: 20, shows: [0, 1])
        let b3 = photo("B3.jpg", sharpness: 40, shows: [0, 1])
        let photos = [b2, a3, b1, a1, b3, a2]

        let third = CullChooser.choose(photos, keep: 1.0 / 3, similarity: .normal, marksRejects: true)
        #expect(third.groups == 2)
        #expect(third.picks == [a2.id, b3.id])
        // The softest of all, and the blink: each has a better frame in its burst.
        #expect(third.rejects == [b1.id, a3.id])
        #expect(third.scores.count == 6)

        // More than there are bursts: the next best frame too. No rejects unless asked for.
        let half = CullChooser.choose(photos, keep: 0.5, similarity: .normal, marksRejects: false)
        #expect(half.picks == [a2.id, b3.id, b2.id])
        #expect(half.rejects.isEmpty)

        // One of a kind is a group of its own, and is never rejected.
        let alone = CullChooser.choose([b1], keep: 0.1, similarity: .loose, marksRejects: true)
        #expect(alone.picks == [b1.id] && alone.rejects.isEmpty && alone.groups == 1)
        #expect(CullChooser.choose([], keep: 0.5, similarity: .normal, marksRejects: true) == CullChooser.Choice())
    }
}
