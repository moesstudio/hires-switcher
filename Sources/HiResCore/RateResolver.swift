import Foundation

/// Target sample rate and optional bit depth computed for a specific output device.
public struct ResolvedAudioTarget: Equatable, Sendable {
    public let sampleRateHz: Int
    public let bitDepth: Int?
    public let strategy: ResolutionStrategy

    public init(sampleRateHz: Int, bitDepth: Int?, strategy: ResolutionStrategy) {
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.strategy = strategy
    }
}

/// Deterministic sample-rate and bit-depth resolver respecting 44.1 kHz vs 48 kHz clock families.
public enum RateResolver {
    private static let family44100 = Set([44_100, 88_200, 176_400, 352_800, 705_600])
    private static let family48000 = Set([48_000, 96_000, 192_000, 384_000, 768_000])

    /// Resolves the best hardware sample rate and optional bit depth supported by `device`.
    public static func resolve(
        requestedRateHz: Int,
        requestedBitDepth: Int?,
        device: AudioOutputDevice,
        preferSampleRateMultiples: Bool,
        bitDepthSwitchingEnabled: Bool,
        maxSampleRateHz: Int? = nil
    ) -> ResolvedAudioTarget {
        let allRates = Array(Set(device.supportedFormats.map(\.sampleRateHz))).sorted()
        guard !allRates.isEmpty else {
            return ResolvedAudioTarget(
                sampleRateHz: requestedRateHz,
                bitDepth: nil,
                strategy: .unchanged
            )
        }

        let supportedRates: [Int]
        if let cap = maxSampleRateHz, cap > 0 {
            let capped = allRates.filter { $0 <= cap }
            supportedRates = capped.isEmpty ? [allRates[0]] : capped
        } else {
            supportedRates = allRates
        }

        let (resolvedRate, strategy) = resolveRate(
            requested: requestedRateHz,
            supported: supportedRates,
            preferMultiples: preferSampleRateMultiples
        )

        let resolvedBitDepth: Int?
        if bitDepthSwitchingEnabled, let targetDepth = requestedBitDepth {
            let matchingDepths = device.supportedFormats
                .filter { $0.sampleRateHz == resolvedRate }
                .map(\.bitDepth)
            if matchingDepths.contains(targetDepth) {
                resolvedBitDepth = targetDepth
            } else {
                // Fall back gracefully so sample rate switching never aborts when bit depth differs.
                resolvedBitDepth = matchingDepths.filter { $0 >= targetDepth }.min()
            }
        } else {
            resolvedBitDepth = nil
        }

        return ResolvedAudioTarget(
            sampleRateHz: resolvedRate,
            bitDepth: resolvedBitDepth,
            strategy: strategy
        )
    }

    private static func resolveRate(
        requested: Int,
        supported: [Int],
        preferMultiples: Bool
    ) -> (Int, ResolutionStrategy) {
        if supported.contains(requested) {
            return (requested, .exact)
        }

        if preferMultiples {
            if let multipleMatch = bestIntegerMultiple(requested: requested, supported: supported) {
                return (multipleMatch, .integerMultiple)
            }
        }

        if let higher = supported.first(where: { $0 > requested }) {
            return (higher, .nearestHigher)
        }

        let nearest = supported.min(by: { abs($0 - requested) < abs($1 - requested) }) ?? requested
        return (nearest, .nearestAvailable)
    }

    /// Selects an integer multiple or sub-multiple within the same clock family (e.g. 176.4 -> 88.2 kHz).
    private static func bestIntegerMultiple(requested: Int, supported: [Int]) -> Int? {
        let sameFamilyRates = supported.filter { candidate in
            sameClockFamily(requested, candidate)
        }
        guard !sameFamilyRates.isEmpty else { return nil }

        // Prefer the highest integer divisor below requested (e.g. 176.4 -> 88.2 rather than 44.1),
        // or lowest integer oversample multiple above requested if no lower rate is supported.
        let lowerDivisors = sameFamilyRates.filter { $0 < requested && requested % $0 == 0 }
        if let highestDivisor = lowerDivisors.max() {
            return highestDivisor
        }
        let higherMultiples = sameFamilyRates.filter { $0 > requested && $0 % requested == 0 }
        if let lowestMultiple = higherMultiples.min() {
            return lowestMultiple
        }
        return sameFamilyRates.max()
    }

    private static func sameClockFamily(_ a: Int, _ b: Int) -> Bool {
        if family44100.contains(a) && family44100.contains(b) { return true }
        if family48000.contains(a) && family48000.contains(b) { return true }
        return a % b == 0 || b % a == 0
    }
}
