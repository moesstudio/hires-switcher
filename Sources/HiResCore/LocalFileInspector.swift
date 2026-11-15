import AVFoundation
import AudioToolbox
import Foundation

/// Probes local lossless audio files directly via AVFoundation/AudioToolbox without log polling.
public enum LocalFileInspector {
    /// Reads the native sample rate and bit depth from a local audio file URL.
    public static func inspect(url: URL) -> (sampleRateHz: Int, bitDepth: Int?)? {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        // Fast AudioToolbox header inspection preserves original bit depth for ALAC/FLAC/WAV/AIFF.
        if let asbd = inspectViaAudioFile(url: url), asbd.mSampleRate > 0 {
            let rate = Int(round(asbd.mSampleRate))
            let bits = Int(asbd.mBitsPerChannel)
            let normalizedDepth = [16, 24, 32].contains(bits) ? bits : nil
            return (sampleRateHz: rate, bitDepth: normalizedDepth)
        }

        if let avFile = try? AVAudioFile(forReading: url) {
            let rate = Int(round(avFile.fileFormat.sampleRate))
            let bits = avFile.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int
            return (sampleRateHz: rate, bitDepth: bits)
        }
        return nil
    }

    private static func inspectViaAudioFile(url: URL) -> AudioStreamBasicDescription? {
        var audioFileID: AudioFileID?
        let openStatus = AudioFileOpenURL(url as CFURL, .readPermission, 0, &audioFileID)
        guard openStatus == noErr, let audioFileID else {
            return nil
        }
        defer { AudioFileClose(audioFileID) }

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let propStatus = AudioFileGetProperty(audioFileID, kAudioFilePropertyDataFormat, &size, &asbd)
        return propStatus == noErr ? asbd : nil
    }
}
