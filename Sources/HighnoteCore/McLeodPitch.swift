import Accelerate
import Foundation

/// The McLeod pitch method: peaks of the normalized square difference function, choosing the first key
/// maximum that is nearly as tall as the tallest.
public struct McLeodPitch: Sendable {
    public struct Estimate: Equatable, Sendable {
        public var hz: Double
        public var clarity: Double
    }

    public let sampleRate: Double
    public let windowSize: Int
    public var minimumHz = 60.0
    public var maximumHz = 1400.0
    public var keyMaximumRatio = 0.9

    public init(sampleRate: Double, windowSize: Int) {
        self.sampleRate = sampleRate
        self.windowSize = windowSize
    }

    /// The pitch of a window of exactly `windowSize` samples, or nil when no clear peak sits in range.
    public func estimate(_ x: UnsafeBufferPointer<Float>) -> Estimate? {
        analyze(x).chosen
    }

    /// The chosen pitch along with every key maximum in range, highest pitch first, for a caller that
    /// wants to prefer the candidate nearest the note already sounding.
    public func analyze(_ x: UnsafeBufferPointer<Float>) -> (chosen: Estimate?, candidates: [Estimate]) {
        let w = windowSize
        precondition(x.count == w)
        let tauMax = Int(sampleRate / minimumHz)
        let tauMin = Int(sampleRate / maximumHz)
        guard tauMax + 2 < w, let base = x.baseAddress else { return (nil, []) }

        var nsdf = [Double](repeating: 0, count: tauMax + 2)
        var m = 0.0
        for i in 0..<w { m += Double(x[i]) * Double(x[i]) }
        m *= 2
        for tau in 0...(tauMax + 1) {
            if tau > 0 { m -= Double(x[tau - 1]) * Double(x[tau - 1]) + Double(x[w - tau]) * Double(x[w - tau]) }
            var r: Float = 0
            vDSP_dotpr(base, 1, base + tau, 1, &r, vDSP_Length(w - tau))
            nsdf[tau] = m > 0 ? 2 * Double(r) / m : 0
        }

        let last = tauMax + 1
        var tau = 1
        while tau <= last && nsdf[tau] > 0 { tau += 1 }  // the lobe around zero lag
        var maxima: [Int] = []
        while tau <= tauMax {
            while tau <= last && nsdf[tau] <= 0 { tau += 1 }
            guard tau <= last else { break }
            var best = tau
            while tau <= last && nsdf[tau] > 0 {
                if nsdf[tau] > nsdf[best] { best = tau }
                tau += 1
            }
            maxima.append(best)
        }

        let inRange = { (lag: Int) in lag >= max(tauMin, 1) && lag < tauMax }
        let refined = { (lag: Int) -> Estimate in
            let a = nsdf[lag - 1]
            let b = nsdf[lag]
            let c = nsdf[lag + 1]
            let denominator = a - 2 * b + c
            let delta = denominator == 0 ? 0 : 0.5 * (a - c) / denominator
            return Estimate(hz: sampleRate / (Double(lag) + delta), clarity: min(1, b - 0.25 * (a - c) * delta))
        }
        let candidates = maxima.filter(inRange).map(refined)
        guard let tallest = maxima.map({ nsdf[$0] }).max(),
            let chosen = maxima.first(where: { nsdf[$0] >= keyMaximumRatio * tallest }), inRange(chosen)
        else { return (nil, candidates) }
        return (refined(chosen), candidates)
    }
}
