import Foundation
import Accelerate

/// Turns raw PCM frames into a small band-energy vector for the orb.
///
/// Hann window, real FFT, magnitude, then log-spaced bands — the orb needs a shape
/// that tracks the voice, not a faithful spectrogram.
final class SpectrumAnalyzer {
    static let bandCount = 32

    private let log2n: vDSP_Length
    private let frameCount: Int
    private let fftSetup: FFTSetup
    private var window: [Float]
    private var realPart: [Float]
    private var imagPart: [Float]
    private var magnitudes: [Float]
    /// Per-band smoothing. Without it the orb strobes on every frame.
    private var smoothed = [Float](repeating: 0, count: bandCount)
    private let smoothing: Float = 0.75

    init?(frameCount: Int = 1024) {
        guard frameCount.nonzeroBitCount == 1 else { return nil }  // must be a power of two
        self.frameCount = frameCount
        self.log2n = vDSP_Length(log2(Double(frameCount)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        self.fftSetup = setup

        window = [Float](repeating: 0, count: frameCount)
        vDSP_hann_window(&window, vDSP_Length(frameCount), Int32(vDSP_HANN_NORM))

        realPart   = [Float](repeating: 0, count: frameCount / 2)
        imagPart   = [Float](repeating: 0, count: frameCount / 2)
        magnitudes = [Float](repeating: 0, count: frameCount / 2)
    }

    deinit { vDSP_destroy_fftsetup(fftSetup) }

    /// Returns `bandCount` values in 0...1, loudest-recent-biased.
    func process(_ samples: UnsafePointer<Float>, count: Int) -> [Float] {
        guard count >= frameCount else { return smoothed }

        var windowed = [Float](repeating: 0, count: frameCount)
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(frameCount))

        let half = frameCount / 2
        realPart.withUnsafeMutableBufferPointer { realBuf in
            imagPart.withUnsafeMutableBufferPointer { imagBuf in
                var split = DSPSplitComplex(realp: realBuf.baseAddress!, imagp: imagBuf.baseAddress!)
                windowed.withUnsafeBufferPointer { src in
                    src.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { typed in
                        vDSP_ctoz(typed, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                magnitudes.withUnsafeMutableBufferPointer { mag in
                    vDSP_zvabs(&split, 1, mag.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }

        // Log-spaced bands: voice energy sits low, so linear bins waste most of the orb.
        var bands = [Float](repeating: 0, count: Self.bandCount)
        let minBin = 1
        let maxBin = half - 1
        for band in 0..<Self.bandCount {
            let lo = Self.binIndex(band, of: Self.bandCount, minBin: minBin, maxBin: maxBin)
            let hi = max(lo + 1, Self.binIndex(band + 1, of: Self.bandCount, minBin: minBin, maxBin: maxBin))
            var sum: Float = 0
            for bin in lo..<min(hi, half) { sum += magnitudes[bin] }
            let mean = sum / Float(max(1, min(hi, half) - lo))
            // Compress to a perceptual range; the constant keeps quiet speech visible.
            let scaled = log10(1 + mean * 40) / 1.8
            bands[band] = min(1, max(0, scaled))
        }

        for i in 0..<Self.bandCount {
            smoothed[i] = smoothed[i] * smoothing + bands[i] * (1 - smoothing)
        }
        return smoothed
    }

    func reset() { smoothed = [Float](repeating: 0, count: Self.bandCount) }

    private static func binIndex(_ band: Int, of total: Int, minBin: Int, maxBin: Int) -> Int {
        let t = Double(band) / Double(total)
        let value = Double(minBin) * pow(Double(maxBin) / Double(minBin), t)
        return max(minBin, min(maxBin, Int(value)))
    }
}
