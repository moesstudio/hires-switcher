import AudioToolbox
import CoreAudio
import Foundation

/// Events emitted by CoreAudio HAL listeners when hardware topology or rates change.
public enum HardwareChangeEvent: Sendable, Equatable {
    case devicesChanged
    case defaultOutputChanged
    case deviceSampleRateChanged(coreAudioID: UInt32)
    case deviceRunningChanged(coreAudioID: UInt32)
}

public enum CoreAudioError: Error, LocalizedError, Equatable {
    case deviceNotFound(String)
    case setSampleRateFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound(let uid):
            return "Audio output device not found: \(uid)"
        case .setSampleRateFailed(let status):
            return "CoreAudio failed to update sample rate (OSStatus \(status))"
        }
    }
}

/// Hardware abstraction boundary enabling real CoreAudio execution and mock hardware tests.
public protocol AudioHardwareControlling: Sendable {
    func listOutputDevices() async -> [AudioOutputDevice]
    func applyFormat(
        deviceUID: String,
        sampleRateHz: Int,
        bitDepth: Int?
    ) async throws -> (appliedRateHz: Int, appliedBitDepth: Int?)
    func hardwareEvents() -> AsyncStream<HardwareChangeEvent>
}

/// Clean-room CoreAudio HAL driver reading output devices and applying nominal rates/bit depths.
public final class CoreAudioEngine: AudioHardwareControlling, @unchecked Sendable {
    private static let standardSampleRates = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000, 705_600, 768_000]
    private let listenerQueue = DispatchQueue(label: "com.hiresswitcher.coreaudio.hal")
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<HardwareChangeEvent>.Continuation] = [:]
    private var observedDeviceIDs: Set<AudioObjectID> = []
    private var systemListenersInstalled = false

    public init() {}

    public func hardwareEvents() -> AsyncStream<HardwareChangeEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<HardwareChangeEvent>.makeStream(bufferingPolicy: .bufferingNewest(32))
        lock.lock()
        continuations[id] = continuation
        let shouldInstall = !systemListenersInstalled
        if shouldInstall { systemListenersInstalled = true }
        lock.unlock()

        if shouldInstall {
            installSystemListeners()
        }

        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.continuations.removeValue(forKey: id)
            self.lock.unlock()
        }
        return stream
    }

    public func listOutputDevices() async -> [AudioOutputDevice] {
        let defaultID = defaultOutputDeviceID()
        let deviceIDs = allAudioDeviceIDs().filter { hasOutputStreams($0) }
        ensureRateListeners(for: deviceIDs)

        var devices: [AudioOutputDevice] = []
        for deviceID in deviceIDs {
            guard let uid = stringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID) else {
                continue
            }
            let name = stringProperty(objectID: deviceID, selector: kAudioObjectPropertyName) ?? "Output Device"
            let transport = transportType(for: deviceID)
            let currentRate = Int(round(nominalSampleRate(for: deviceID) ?? 44_100))
            let formats = supportedFormats(for: deviceID)
            let currentDepth = currentPhysicalBitDepth(for: deviceID)

            devices.append(
                AudioOutputDevice(
                    deviceUID: uid,
                    coreAudioID: deviceID,
                    name: name,
                    transportType: transport,
                    isSystemDefault: deviceID == defaultID,
                    isConnected: true,
                    currentSampleRateHz: max(1, currentRate),
                    currentBitDepth: currentDepth,
                    supportedFormats: formats
                )
            )
        }
        return devices.sorted {
            if $0.isSystemDefault != $1.isSystemDefault {
                return $0.isSystemDefault && !$1.isSystemDefault
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public func applyFormat(
        deviceUID: String,
        sampleRateHz: Int,
        bitDepth: Int?
    ) async throws -> (appliedRateHz: Int, appliedBitDepth: Int?) {
        guard let deviceID = deviceID(forUID: deviceUID) else {
            throw CoreAudioError.deviceNotFound(deviceUID)
        }

        let currentRate = nominalSampleRate(for: deviceID) ?? 0
        if abs(currentRate - Double(sampleRateHz)) >= 1.0 {
            var target = Float64(sampleRateHz)
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectSetPropertyData(
                deviceID,
                &address,
                0,
                nil,
                UInt32(MemoryLayout<Float64>.size),
                &target
            )
            guard status == noErr else {
                throw CoreAudioError.setSampleRateFailed(status)
            }

            // USB Audio HAL engines (e.g. AppleUSBAudioEngine) update nominalSampleRate asynchronously.
            var settledRate = nominalSampleRate(for: deviceID) ?? currentRate
            for _ in 0..<20 {
                if abs(settledRate - Double(sampleRateHz)) < 1.0 {
                    break
                }
                try? await Task.sleep(nanoseconds: 15_000_000)
                settledRate = nominalSampleRate(for: deviceID) ?? settledRate
            }
        }

        var appliedDepth: Int?
        if let bitDepth {
            appliedDepth = applyBitDepth(bitDepth, matchingRateHz: sampleRateHz, deviceID: deviceID)
        }

        let actualRate = Int(round(nominalSampleRate(for: deviceID) ?? Double(sampleRateHz)))
        return (appliedRateHz: actualRate, appliedBitDepth: appliedDepth)
    }

    // MARK: - HAL Listeners

    private func installSystemListeners() {
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, listenerQueue) { [weak self] _, _ in
            self?.emit(.devicesChanged)
        }

        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, listenerQueue) { [weak self] _, _ in
            self?.emit(.defaultOutputChanged)
        }
    }

    private func ensureRateListeners(for deviceIDs: [AudioObjectID]) {
        lock.lock()
        let newIDs = deviceIDs.filter { !observedDeviceIDs.contains($0) }
        newIDs.forEach { observedDeviceIDs.insert($0) }
        lock.unlock()

        for deviceID in newIDs {
            var rateAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(deviceID, &rateAddr, listenerQueue) { [weak self, deviceID] _, _ in
                self?.emit(.deviceSampleRateChanged(coreAudioID: deviceID))
            }

            var runningAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(deviceID, &runningAddr, listenerQueue) { [weak self, deviceID] _, _ in
                guard let self, self.isDeviceRunningSomewhere(deviceID) else { return }
                self.emit(.deviceRunningChanged(coreAudioID: deviceID))
            }
        }
    }

    private func emit(_ event: HardwareChangeEvent) {
        lock.lock()
        let active = Array(continuations.values)
        lock.unlock()
        for continuation in active {
            continuation.yield(event)
        }
    }

    // MARK: - CoreAudio Property Queries

    private func allAudioDeviceIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }
        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &ids)
        return status == noErr ? ids : []
    }

    private func defaultOutputDeviceID() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr else {
            return nil
        }
        return deviceID
    }

    private func deviceID(forUID targetUID: String) -> AudioObjectID? {
        allAudioDeviceIDs().first { id in
            hasOutputStreams(id) && stringProperty(objectID: id, selector: kAudioDevicePropertyDeviceUID) == targetUID
        }
    }

    private func hasOutputStreams(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr && size > 0
    }

    private func isDeviceRunningSomewhere(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var isRunning: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &isRunning) == noErr else {
            return false
        }
        return isRunning != 0
    }

    private func outputStreamIDs(for deviceID: AudioObjectID) -> [AudioStreamID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioStreamID>.size
        var streamIDs = [AudioStreamID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &streamIDs) == noErr else {
            return []
        }
        return streamIDs
    }

    private func stringProperty(objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rawString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &rawString) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let value = rawString?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }

    private func transportType(for deviceID: AudioObjectID) -> AudioTransportType {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return .unknown
        }
        switch transport {
        case kAudioDeviceTransportTypeUSB:
            return .usb
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return .bluetooth
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return .hdmiDisplayPort
        case kAudioDeviceTransportTypeAggregate:
            return .aggregate
        case kAudioDeviceTransportTypeVirtual:
            return .virtual
        case kAudioDeviceTransportTypeAirPlay:
            return .airplay
        default:
            return .unknown
        }
    }

    private func nominalSampleRate(for deviceID: AudioObjectID) -> Float64? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr else {
            return nil
        }
        return rate
    }

    private func supportedFormats(for deviceID: AudioObjectID) -> [SupportedAudioFormat] {
        var results = Set<SupportedAudioFormat>()
        for streamID in outputStreamIDs(for: deviceID) {
            for desc in availablePhysicalFormats(for: streamID) {
                let depth = Int(desc.mFormat.mBitsPerChannel)
                guard [16, 24, 32].contains(depth) else { continue }
                let minRate = Int(round(desc.mSampleRateRange.mMinimum))
                let maxRate = Int(round(desc.mSampleRateRange.mMaximum))
                let isMixable = (desc.mFormat.mFormatFlags & kAudioFormatFlagIsNonMixable) == 0

                if minRate == maxRate && minRate > 0 {
                    results.insert(SupportedAudioFormat(sampleRateHz: minRate, bitDepth: depth, isMixable: isMixable))
                } else {
                    for rate in Self.standardSampleRates where rate >= minRate && rate <= maxRate {
                        results.insert(SupportedAudioFormat(sampleRateHz: rate, bitDepth: depth, isMixable: isMixable))
                    }
                }
            }
        }

        if results.isEmpty {
            for rate in availableNominalSampleRates(for: deviceID) {
                results.insert(SupportedAudioFormat(sampleRateHz: rate, bitDepth: 24, isMixable: true))
            }
        }

        return results.sorted {
            if $0.sampleRateHz != $1.sampleRateHz { return $0.sampleRateHz < $1.sampleRateHz }
            return $0.bitDepth < $1.bitDepth
        }
    }

    private func availableNominalSampleRates(for deviceID: AudioObjectID) -> [Int] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioValueRange>.size
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &ranges) == noErr else {
            return []
        }
        var rates = Set<Int>()
        for range in ranges {
            let lo = Int(round(range.mMinimum))
            let hi = Int(round(range.mMaximum))
            if lo == hi && lo > 0 {
                rates.insert(lo)
            } else {
                for rate in Self.standardSampleRates where rate >= lo && rate <= hi {
                    rates.insert(rate)
                }
            }
        }
        return rates.sorted()
    }

    private func availablePhysicalFormats(for streamID: AudioStreamID) -> [AudioStreamRangedDescription] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyAvailablePhysicalFormats,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(streamID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioStreamRangedDescription>.size
        var list = [AudioStreamRangedDescription](repeating: AudioStreamRangedDescription(), count: count)
        guard AudioObjectGetPropertyData(streamID, &address, 0, nil, &size, &list) == noErr else {
            return []
        }
        return list
    }

    private func currentPhysicalBitDepth(for deviceID: AudioObjectID) -> Int? {
        guard let streamID = outputStreamIDs(for: deviceID).first else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(streamID, &address, 0, nil, &size, &asbd) == noErr else {
            return nil
        }
        let depth = Int(asbd.mBitsPerChannel)
        return [16, 24, 32].contains(depth) ? depth : nil
    }

    private func applyBitDepth(_ targetDepth: Int, matchingRateHz: Int, deviceID: AudioObjectID) -> Int? {
        guard let streamID = outputStreamIDs(for: deviceID).first else { return nil }
        let candidates = availablePhysicalFormats(for: streamID).filter { desc in
            let depth = Int(desc.mFormat.mBitsPerChannel)
            let minRate = Int(round(desc.mSampleRateRange.mMinimum))
            let maxRate = Int(round(desc.mSampleRateRange.mMaximum))
            let rateMatches = matchingRateHz >= minRate && matchingRateHz <= maxRate
            let isMixable = (desc.mFormat.mFormatFlags & kAudioFormatFlagIsNonMixable) == 0
            return depth == targetDepth && rateMatches && isMixable
        }
        guard let chosen = candidates.first else {
            return currentPhysicalBitDepth(for: deviceID)
        }

        var format = chosen.mFormat
        format.mSampleRate = Float64(matchingRateHz)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            streamID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &format
        )
        return status == noErr ? targetDepth : currentPhysicalBitDepth(for: deviceID)
    }
}
