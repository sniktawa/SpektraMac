import Metal
import simd
import Testing
@testable import SpektraEngine

@Test(.tags(.parity), arguments: goldenCases)
func scanMatchesPythonBeforeGamutCompression(caseName: String) throws {
    let golden = try GoldenCase(caseName)
    let gpu = try GPU()
    let simulation = try Simulation(parameters: golden.params, film: Profile.load(golden.film),
                                    print: golden.printProfile(), gpu: gpu, tables: Tables.load())
    let cmy = try SpektraEngineTests.golden(caseName, golden.params.io.scanFilm ? "cmy_film" : "cmy_print")
    let input = gpu.upload(rgb: cmy.values, width: cmy.shape[1], height: cmy.shape[0])
    let output = try gpu.run { simulation.encodeDensityToRGB(input, on: $0) }
    let difference = Difference(gpu.download(output), try SpektraEngineTests.golden(caseName, "rgb_uncompressed").values,
                                floor: 1)
    expectParity(difference.maxAbsolute, below: 1e-5, "scanned RGB max abs", case: caseName)
}

/// The Portra chart's `cmy_print` scanned into each other output space Spektrafilm offers: its
/// matrices, C_max table and transfer function.
@Test(.tags(.parity), arguments: ["DCI-P3", "Display P3", "Adobe RGB (1998)", "ITU-R BT.2020", "ProPhoto RGB", "ACES2065-1"])
func scanMatchesPythonInOutputSpace(space: String) throws {
    let caseName = "chart-kodak_portra_400-kodak_portra_endura"
    let golden = try GoldenCase(caseName)
    var parameters = golden.params
    parameters.io.outputColorSpace = space
    let gpu = try GPU()
    let simulation = try Simulation(parameters: parameters, film: Profile.load(golden.film),
                                    print: golden.printProfile(), gpu: gpu, tables: Tables.load())
    let cmy = try SpektraEngineTests.golden(caseName, "cmy_print")
    let input = gpu.upload(rgb: cmy.values, width: cmy.shape[1], height: cmy.shape[0])
    let result = gpu.download(try gpu.run { simulation.encodeScan(input, on: $0) })
    let fileName = space.replacing(" ", with: "_").replacing("(", with: "").replacing(")", with: "")
    let reference = try SpektraEngineTests.golden(caseName, "rgb_out_\(fileName)").values
    #expect(result.map(\.isNaN) == reference.map(\.isNaN))
    let difference = Difference(result, reference, floor: 1)
    expectParity(difference.maxAbsolute, below: 2e-5, "rgb_out max abs", case: space)
}

/// The whole deterministic chain, `rgb_in → rgb_out`, also as 8-bit values.
@Test(.tags(.parity), arguments: goldenCases)
func chainMatchesPython(caseName: String) throws {
    let golden = try GoldenCase(caseName)
    let gpu = try GPU()
    let simulation = try Simulation(parameters: golden.params, film: Profile.load(golden.film),
                                    print: golden.printProfile(), gpu: gpu, tables: Tables.load(),
                                    intermediateFormat: .rgba32Float)
    let rgbIn = try SpektraEngineTests.golden(caseName, "rgb_in").image
    let result = gpu.download(try gpu.run { simulation.encode(rgbIn, on: $0) })
    let reference = try SpektraEngineTests.golden(caseName, "rgb_out").values
    let difference = Difference(result, reference, floor: 1)
    func eightBit(_ v: Float) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    let steps = zip(result, reference).map { abs(eightBit($0) - eightBit($1)) }
    let identical = Double(steps.filter { $0 == 0 }.count) / Double(steps.count)
    // The photo's halation and inhibitor diffusion are Apple's blur, which Python's recursive
    // filter approximates: they part by a few levels, mostly along the borders of this small image.
    let photo = hasPhotoEffects(caseName)
    expectParity(difference.maxAbsolute, below: photo ? 2e-2 : 2e-5, "rgb_out max abs", case: caseName)
    expectParity(Double(steps.max()!), atMost: photo ? 3 : 2, "8-bit steps, max", case: caseName)
    // At least 98 % (99.9 %) of the 8-bit values identical.
    expectParity(1 - identical, atMost: photo ? 0.02 : 0.001, "8-bit values not identical", case: caseName)
}

/// The filming steps' half-float intermediates (the app's) against full floats (which the parity
/// tests check against Python), through the whole chain on the photo, as 8-bit values.
@Test(.tags(.parity), arguments: goldenCases.filter { $0.hasPrefix("photo") })
func halfFloatIntermediatesMatchFullFloats(caseName: String) throws {
    let golden = try GoldenCase(caseName)
    let (gpu, tables) = (try GPU(), try Tables.load())
    let rgbIn = try SpektraEngineTests.golden(caseName, "rgb_in").image
    func render(_ format: MTLPixelFormat) throws -> [Float] {
        let simulation = try Simulation(parameters: golden.params, film: Profile.load(golden.film),
                                        print: golden.printProfile(), gpu: gpu, tables: tables, intermediateFormat: format)
        return gpu.download(try gpu.run { simulation.encode(rgbIn, on: $0) })
    }
    let (half, full) = (try render(.rgba16Float), try render(.rgba32Float))
    let difference = Difference(half, full, floor: 1)
    let levels = zip(half, full).map { abs($0 - $1) * 255 }
    let changed = Double(levels.filter { $0 >= 0.5 }.count) / Double(levels.count)  // rounding to another level
    print("\(caseName) half-float intermediates: \(difference); 8-bit: max \(levels.max()!) levels, \(changed * 100)% move ≥ 0.5")
    #expect(levels.max()! < 3 && changed < 0.02)
}

/// The LUT creator's QA oracle: ΔE2000 between this chain and Python on its 50k random sRGB
/// samples, read as its metric reads them (clipped to [0, 1], sRGB → XYZ → L*a*b* under D65).
@Test(.tags(.parity), arguments: ["kodak_portra_400-kodak_portra_endura", "kodak_vision3_500t-kodak_2383"]
               + chartOnlyPairs.filter { !$0.hasSuffix("-scan") })
func qaOracleDeltaE(pair: String) throws {
    let caseName = "qa-\(pair)"
    let golden = try GoldenCase(caseName)
    let gpu = try GPU()
    let tables = try Tables.load()
    let simulation = try Simulation(parameters: golden.params, film: Profile.load(golden.film),
                                    print: golden.printProfile(), gpu: gpu, tables: tables)
    let samples = try SpektraEngineTests.golden(caseName, "samples").image
    let result = gpu.download(try gpu.run { simulation.encode(samples, on: $0) })
    let reference = try SpektraEngineTests.golden(caseName, "reference_xyz").values
    let sRGB = tables.colourSpaces["sRGB"]!
    let toXYZ = simd_double3x3(rows: sRGB.rgbToXYZ)
    let deltaEs = stride(from: 0, to: result.count, by: 3).map { i in
        let rgb = SIMD3(Double(result[i]), Double(result[i + 1]), Double(result[i + 2])).clamped(lowerBound: .zero, upperBound: .one)
        let xyz = SIMD3(Double(reference[i]), Double(reference[i + 1]), Double(reference[i + 2]))
        return deltaE2000(lab(fromXYZ: toXYZ * rgb, white: sRGB.whitepoint), lab(fromXYZ: xyz, white: sRGB.whitepoint))
    }
    let sorted = deltaEs.sorted()
    expectParity(sorted.last!, atMost: 0.5, "ΔE2000 max of \(deltaEs.count) samples", case: pair,
                 also: ["p99": sorted[sorted.count * 99 / 100], "mean": deltaEs.reduce(0, +) / Double(deltaEs.count)])
}

/// Print glare's random field against Python's: both are random, so their statistics compare,
/// with and without the blur. Before the blur, neighbouring pixels must also be uncorrelated.
@Test(.tags(.parity)) func glareMatchesPythonStatistics() throws {
    let gpu = try GPU()
    func meanAndDeviation(_ values: [Double]) -> (mean: Double, deviation: Double) {
        let mean = values.reduce(0, +) / Double(values.count)
        return (mean, (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot())
    }
    for (name, blur) in [("glare_amount", Parameters.Glare().blur), ("glare_amount_unblurred", 0.0)] {
        var glare = Parameters.Glare()
        glare.blur = blur
        let field = gpu.download(try gpu.run {
            gpu.encodeGlareAmount(on: $0, width: 512, height: 512, glare: glare, seed: Simulation.seed)
        })
        let ours = stride(from: 0, to: field.count, by: 3).map { Double(field[$0]) }
        let (mean, deviation) = meanAndDeviation(ours)
        let python = meanAndDeviation(try golden("primitives", name).values.map(Double.init))
        // The same seed each run, so the same field: 3× the most measured, 0.061 % and 0.70 %, unblurred.
        expectParity(abs(mean / python.mean - 1), below: 0.002, "mean rel", case: name)
        expectParity(abs(deviation / python.deviation - 1), below: 0.03, "std rel", case: name)
        if blur == 0 {
            var covariance = 0.0
            for y in 0..<512 {
                for x in 0..<511 {
                    let (left, right) = (ours[y * 512 + x], ours[y * 512 + x + 1])
                    covariance += (left - mean) * (right - mean)
                }
            }
            let correlation = covariance / Double(512 * 511) / (deviation * deviation)
            expectParity(abs(correlation), below: 0.01, "neighbour correlation before the blur", case: name)
        }
    }
}
