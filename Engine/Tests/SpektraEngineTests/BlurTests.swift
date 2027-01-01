import Metal
import Testing
@testable import SpektraEngine

private func blurDifference(_ name: String, exponential: Bool = false) throws -> Difference {
    let gpu = try GPU()
    let x = try golden("primitives", "\(name)_x")
    let reference = try golden("primitives", "\(name)_out")
    let s = try golden("primitives", "\(name)_sigma").values.map(Double.init)
    let sigma = SIMD3(s[0], s[1], s[2])
    let input = gpu.upload(rgb: x.values, width: x.shape[1], height: x.shape[0])
    let output = gpu.makeTexture(width: x.shape[1], height: x.shape[0])
    try gpu.run { encoder in
        if exponential {
            gpu.encodeExponentialBlur(on: encoder, input: input, output: output, decay: sigma)
        } else {
            gpu.encodeGaussianBlur(on: encoder, input: input, output: output, sigma: sigma)
        }
    }
    return Difference(gpu.download(output), reference.values, floor: 1)
}

// Inputs are uniform random pixels in [0, 1], so absolute errors are relative to the signal range.
@Test(.tags(.parity), arguments: ["blur_fir", "blur_iir", "blur_mixed", "blur_tiny"])
func gaussianBlurMatchesPython(name: String) throws {
    expectParity(try blurDifference(name).maxAbsolute, below: 1e-6, "max abs", case: name)
}

/// One σ ≥ 3 for every channel is Apple's blur, against an exact Gaussian (Python's recursive filter
/// is up to 0.2 off it at the borders): at σ 3 and at σ 100, wider than the image.
@Test(.tags(.parity), arguments: ["blur_equal", "blur_wide"])
func equalSigmasBlurAsAnExactGaussian(name: String) throws {
    expectParity(try blurDifference(name).maxAbsolute, below: 2e-3, "max abs", case: name)
}

@Test(.tags(.parity)) func exponentialBlurMatchesPython() throws {
    expectParity(try blurDifference("blur_exponential", exponential: true).maxAbsolute, below: 1e-6, "max abs")
}
