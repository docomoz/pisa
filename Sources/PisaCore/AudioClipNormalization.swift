/// A constant gain per recognition clip, estimated from its speech and noise levels.
public enum AudioClipNormalization {
    public static func normalizeForRecognition(_ samples: [Float], sampleRate: Int = 16_000) -> [Float] {
        guard sampleRate > 0, samples.count >= max(1, sampleRate / 25) else { return samples }

        let peak = samples.reduce(0.0) { peak, sample in
            sample.isFinite ? max(peak, abs(Double(sample))) : peak
        }
        guard peak >= 1e-4 else { return samples }

        let windowSize = max(1, sampleRate / 50)
        let levels = stride(from: 0, to: samples.count, by: windowSize).map { start in
            let end = start + min(windowSize, samples.count - start)
            return rms(samples[start..<end])
        }.sorted()
        let speechRMS = levels[Int(Double(levels.count - 1) * 0.85)]
        guard speechRMS >= 0.0015 else { return samples }
        if speechRMS >= 0.09, peak <= 0.98 { return samples }

        var noiseFloor = levels[Int(Double(levels.count - 1) * 0.20)]
        let hasContrast = noiseFloor <= 0.0005 || speechRMS >= 2.2 * noiseFloor
        var hasSpeechEnvelope = false
        if levels.count >= 5, Double(samples.count) <= 0.4 * Double(sampleRate) {
            // A single word may have no pauses between its attack and release.
            // Require a fall at both edges so random peaks in steady noise
            // cannot qualify a clip on the strength of the crest factor alone.
            let edgeRatio = peak >= 2.2 * speechRMS ? 0.8 : 0.6
            let leadingRMS = rms(samples.prefix(windowSize))
            let trailingRMS = rms(samples.suffix(windowSize))
            let edgeSize = max(1, windowSize / 4)
            let leadingEdge = rms(samples.prefix(edgeSize))
            let trailingEdge = rms(samples.suffix(edgeSize))
            hasSpeechEnvelope = max(leadingRMS, trailingRMS) < edgeRatio * speechRMS
                && leadingEdge <= 0.75 * leadingRMS && trailingEdge <= 0.75 * trailingRMS
            if hasSpeechEnvelope {
                noiseFloor = min(noiseFloor, max(leadingEdge, trailingEdge))
            }
        }
        guard hasContrast || hasSpeechEnvelope else { return samples }

        let targetSpeechRMS = 0.11
        let maxGain = 5.0
        let gain = speechRMS < 0.09
            ? max(1, min(targetSpeechRMS / speechRMS, maxGain, 0.012 / max(noiseFloor, 1e-6)))
            : 1
        let knee = 0.85
        guard gain > 1 || peak > knee else { return samples }

        let headroom = 0.96 - knee
        return samples.map { sample in
            guard sample.isFinite else { return 0 }
            let amplified = Double(sample) * gain
            let excess = abs(amplified) - knee
            guard excess > 0 else { return Float(amplified) }
            let limited = knee + headroom * (excess / (excess + headroom))
            return Float(amplified < 0 ? -limited : limited)
        }
    }

    private static func rms(_ window: ArraySlice<Float>) -> Double {
        let energy = window.reduce(0.0) { energy, sample in
            let value = sample.isFinite ? Double(sample) : 0
            return energy + value * value
        }
        return (energy / Double(window.count)).squareRoot()
    }
}
