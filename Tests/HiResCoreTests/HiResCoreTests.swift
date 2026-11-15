import AVFoundation
import Foundation
import SQLite3
import Testing
@testable import HiResCore

private actor MockHardwareController: AudioHardwareControlling {
    var devices: [AudioOutputDevice]
    var applyCalls: [(uid: String, rateHz: Int, bitDepth: Int?)] = []
    private let continuation: AsyncStream<HardwareChangeEvent>.Continuation
    private let stream: AsyncStream<HardwareChangeEvent>

    init(devices: [AudioOutputDevice]) {
        self.devices = devices
        let (stream, continuation) = AsyncStream<HardwareChangeEvent>.makeStream()
        self.stream = stream
        self.continuation = continuation
    }

    func listOutputDevices() async -> [AudioOutputDevice] {
        devices
    }

    func applyFormat(
        deviceUID: String,
        sampleRateHz: Int,
        bitDepth: Int?
    ) async throws -> (appliedRateHz: Int, appliedBitDepth: Int?) {
        applyCalls.append((deviceUID, sampleRateHz, bitDepth))
        if let idx = devices.firstIndex(where: { $0.deviceUID == deviceUID }) {
            let existing = devices[idx]
            devices[idx] = AudioOutputDevice(
                id: existing.id,
                deviceUID: existing.deviceUID,
                coreAudioID: existing.coreAudioID,
                name: existing.name,
                transportType: existing.transportType,
                isSystemDefault: existing.isSystemDefault,
                isConnected: existing.isConnected,
                currentSampleRateHz: sampleRateHz,
                currentBitDepth: bitDepth ?? existing.currentBitDepth,
                supportedFormats: existing.supportedFormats
            )
        }
        return (appliedRateHz: sampleRateHz, appliedBitDepth: bitDepth)
    }

    nonisolated func hardwareEvents() -> AsyncStream<HardwareChangeEvent> {
        stream
    }

    func setDevicesAndEmit(_ next: [AudioOutputDevice], event: HardwareChangeEvent = .devicesChanged) {
        devices = next
        continuation.yield(event)
    }
}

private final class MockSourceDetector: AudioSourceDetecting, @unchecked Sendable {
    private let stream: AsyncStream<TrackAudioFormat>
    private let continuation: AsyncStream<TrackAudioFormat>.Continuation
    private let lock = NSLock()
    private var stubbedSystemTrack: TrackAudioFormat?

    init() {
        let (stream, continuation) = AsyncStream<TrackAudioFormat>.makeStream()
        self.stream = stream
        self.continuation = continuation
    }

    func trackUpdates() -> AsyncStream<TrackAudioFormat> {
        stream
    }

    func setSystemPlaybackTrack(_ track: TrackAudioFormat?) {
        lock.withLock {
            stubbedSystemTrack = track
        }
    }

    func detectActiveSystemPlayback() async -> TrackAudioFormat? {
        lock.withLock {
            stubbedSystemTrack
        }
    }

    func push(_ track: TrackAudioFormat) {
        continuation.yield(track)
    }
}

@Suite("HiResCore Tests", .serialized)
struct HiResCoreTests {
    private static func makeSampleDAC() -> AudioOutputDevice {
        let rates = [44_100, 48_000, 88_200, 96_000]
        let formats = rates.flatMap { rate in
            [16, 24].map { SupportedAudioFormat(sampleRateHz: rate, bitDepth: $0) }
        }
        return AudioOutputDevice(
            deviceUID: "usb-dac-1",
            coreAudioID: 42,
            name: "USB Hi-Res DAC",
            transportType: .usb,
            isSystemDefault: true,
            currentSampleRateHz: 44_100,
            currentBitDepth: 24,
            supportedFormats: formats
        )
    }

    @Test("RateResolver selects integer multiple within clock family when enabled")
    func rateResolverMultipleFallback() {
        let dac = Self.makeSampleDAC()

        let resolvedMultiple = RateResolver.resolve(
            requestedRateHz: 176_400,
            requestedBitDepth: 24,
            device: dac,
            preferSampleRateMultiples: true,
            bitDepthSwitchingEnabled: true
        )
        #expect(resolvedMultiple.sampleRateHz == 88_200)
        #expect(resolvedMultiple.strategy == .integerMultiple)
        #expect(resolvedMultiple.bitDepth == 24)

        let resolvedNearest = RateResolver.resolve(
            requestedRateHz: 176_400,
            requestedBitDepth: 24,
            device: dac,
            preferSampleRateMultiples: false,
            bitDepthSwitchingEnabled: false
        )
        #expect(resolvedNearest.sampleRateHz == 96_000)
        #expect(resolvedNearest.strategy == .nearestAvailable)
        #expect(resolvedNearest.bitDepth == nil)
    }

    @Test("DatabaseStore persists devices, preferences, and prunes old switch events")
    func databaseStoreRoundTripAndPrune() async throws {
        let store = try DatabaseStore(path: ":memory:")
        let dac = Self.makeSampleDAC()
        try await store.syncDevices([dac])

        var prefs = try await store.loadPreferences()
        prefs.showSampleRateInMenuBar = true
        prefs.bitDepthSwitchingEnabled = true
        prefs.selectedDeviceUID = dac.deviceUID
        try await store.savePreferences(prefs)

        let reloaded = try await store.loadPreferences()
        #expect(reloaded.showSampleRateInMenuBar == true)
        #expect(reloaded.bitDepthSwitchingEnabled == true)
        #expect(reloaded.selectedDeviceUID == dac.deviceUID)

        for idx in 0..<8 {
            try await store.recordSwitchEvent(
                SwitchEventRecord(
                    deviceUID: dac.deviceUID,
                    previousRateHz: 44_100,
                    requestedRateHz: 96_000,
                    appliedRateHz: 96_000,
                    strategy: .exact,
                    status: .applied,
                    createdAt: Date().addingTimeInterval(Double(idx))
                )
            )
        }
        try await store.pruneHistory(keepLatest: 5)
        let remaining = try await store.switchEventCount()
        #expect(remaining == 5)
        await store.close()
    }

    @Test("AudioMetadataParser extracts sample rates and bit depths from log strings")
    func metadataParserExtractsFormats() {
        let parsed1 = AudioMetadataParser.parseRateAndBitDepth(fromLine: "AudioGraph sampleRate: 192000, bitDepth: 24")
        #expect(parsed1?.sampleRateHz == 192_000)
        #expect(parsed1?.bitDepth == 24)

        let parsed2 = AudioMetadataParser.parseRateAndBitDepth(fromLine: "Stream nominal=88.2 kHz")
        #expect(parsed2?.sampleRateHz == 88_200)
        #expect(parsed2?.bitDepth == nil)
    }

    @Test("LocalFileInspector reads sample rate from generated audio container")
    func localFileInspectorReadsWav() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hires-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true)!
        let audioFile = try AVAudioFile(
            forWriting: tempURL,
            settings: format.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
        let frameCapacity: AVAudioFrameCount = 512
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCapacity)!
        buffer.frameLength = frameCapacity
        try audioFile.write(from: buffer)

        let inspected = LocalFileInspector.inspect(url: tempURL)
        #expect(inspected?.sampleRateHz == 48_000)
        #expect(inspected?.bitDepth == 16)
    }

    @Test("ScriptRunner validates shebang/+x and executes with sample rate arg")
    func scriptRunnerValidationAndExecution() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hires-scripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let outFile = dir.appendingPathComponent("result.txt")
        let scriptURL = dir.appendingPathComponent("hook.sh")
        let scriptBody = "#!/bin/sh\necho \"$1\" > \"\(outFile.path)\"\n"
        try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)

        // Not executable yet -> validation must fail cleanly
        if case .valid = ScriptRunner.validate(path: scriptURL.path) {
            Issue.record("Expected validation error before chmod +x")
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let validResult = ScriptRunner.validate(path: scriptURL.path)
        #expect(validResult == .valid(path: scriptURL.path))

        let execResult = await ScriptRunner.execute(
            path: scriptURL.path,
            sampleRateHz: 192_000,
            bitDepth: 24,
            deviceName: "USB DAC",
            deviceUID: "usb-1",
            timeoutMs: 3000
        )
        #expect(execResult == .succeeded(exitCode: 0))
        let written = try String(contentsOf: outFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(written == "192000")
    }

    @Test("SwitchCoordinator applies track switch and suppresses duplicate HAL writes")
    func coordinatorSwitchingAndIdempotency() async throws {
        let dac = AudioOutputDevice(
            deviceUID: "dac-main",
            coreAudioID: 101,
            name: "Studio DAC",
            transportType: .usb,
            isSystemDefault: true,
            currentSampleRateHz: 44_100,
            currentBitDepth: 24,
            supportedFormats: [
                SupportedAudioFormat(sampleRateHz: 44_100, bitDepth: 16),
                SupportedAudioFormat(sampleRateHz: 96_000, bitDepth: 24)
            ]
        )
        let hardware = MockHardwareController(devices: [dac])
        let detector = MockSourceDetector()
        let database = try DatabaseStore(path: ":memory:")
        let coordinator = SwitchCoordinator(hardware: hardware, detector: detector, database: database, debounceMilliseconds: 0)

        await coordinator.start()
        let track = TrackAudioFormat(trackFingerprint: "Artist::HiRes", sampleRateHz: 96_000, bitDepth: 24, detectionMethod: .localFileHeader)
        await coordinator.processTrackNow(track)
        // Duplicate track arrival must be ignored by idempotency guard
        await coordinator.processTrackNow(track)

        let calls = await hardware.applyCalls
        #expect(calls.count == 1)
        #expect(calls.first?.rateHz == 96_000)
        #expect(LatestSampleRateStore.shared.current() == 96_000)

        let snapshot = await coordinator.currentSnapshot()
        #expect(snapshot.latestSampleRateHz == 96_000)
        #expect(snapshot.lastResolutionStrategy == .exact)

        await coordinator.shutdown()
    }

    @Test("CoreAudioEngine enumerates active macOS output devices")
    func coreAudioEnumeratesHostDevices() async {
        let engine = CoreAudioEngine()
        let devices = await engine.listOutputDevices()
        #expect(!devices.isEmpty)
    }

    @Test("BUG-002 / F01-E3: AudioMetadataParser parses unit-suffix CoreAudio formats")
    func parserParsesUnitSuffixCoreAudioFormats() {
        let line1 = AudioMetadataParser.parseRateAndBitDepth(fromLine: "2 ch, 96000 Hz, 24-bit")
        #expect(line1?.sampleRateHz == 96_000)
        #expect(line1?.bitDepth == 24)

        let line2 = AudioMetadataParser.parseRateAndBitDepth(fromLine: "Stream format: 192.0 kHz / 24 bits")
        #expect(line2?.sampleRateHz == 192_000)
        #expect(line2?.bitDepth == 24)

        let line3 = AudioMetadataParser.parseRateAndBitDepth(fromLine: "44.1 kHz, 16-bit integer PCM")
        #expect(line3?.sampleRateHz == 44_100)
        #expect(line3?.bitDepth == 16)

        #expect(AudioMetadataParser.parseRateAndBitDepth(fromLine: "no audio rate info here") == nil)
    }

    @Test("BUG-003 / F01-N1: SwitchCoordinator rejects invalid zero/negative sample rates")
    func coordinatorRejectsInvalidSampleRates() async throws {
        LatestSampleRateStore.shared.update(-1)
        let dac = Self.makeSampleDAC()
        let hardware = MockHardwareController(devices: [dac])
        let detector = MockSourceDetector()
        let database = try DatabaseStore(path: ":memory:")
        let coordinator = SwitchCoordinator(hardware: hardware, detector: detector, database: database, debounceMilliseconds: 0)

        await coordinator.start()
        await coordinator.processTrackNow(
            TrackAudioFormat(trackFingerprint: "Invalid::Zero", sampleRateHz: 0, bitDepth: 24, detectionMethod: .oslogEvent)
        )
        await coordinator.processTrackNow(
            TrackAudioFormat(trackFingerprint: "Invalid::Negative", sampleRateHz: -48_000, bitDepth: 24, detectionMethod: .oslogEvent)
        )

        let calls = await hardware.applyCalls
        let switchCount = try await database.switchEventCount()
        let snapshot = await coordinator.currentSnapshot()
        #expect(calls.isEmpty)
        #expect(switchCount == 0)
        #expect(snapshot.recentTrackFingerprint == nil)
        #expect(LatestSampleRateStore.shared.current() == -1)

        await coordinator.shutdown()
    }

    @Test("F01-E2: Rapid track skips coalesce through debounce")
    func rapidTrackSkipsCoalesce() async throws {
        let dac = AudioOutputDevice(
            deviceUID: "dac-debounce",
            coreAudioID: 77,
            name: "Debounce DAC",
            transportType: .usb,
            isSystemDefault: true,
            currentSampleRateHz: 44_100,
            currentBitDepth: 24,
            supportedFormats: [
                SupportedAudioFormat(sampleRateHz: 44_100, bitDepth: 16),
                SupportedAudioFormat(sampleRateHz: 96_000, bitDepth: 24),
                SupportedAudioFormat(sampleRateHz: 192_000, bitDepth: 24)
            ]
        )
        let hardware = MockHardwareController(devices: [dac])
        let detector = MockSourceDetector()
        let database = try DatabaseStore(path: ":memory:")
        let coordinator = SwitchCoordinator(hardware: hardware, detector: detector, database: database, debounceMilliseconds: 80)

        await coordinator.start()
        detector.push(TrackAudioFormat(trackFingerprint: "T1", sampleRateHz: 44_100, bitDepth: 16, detectionMethod: .localFileHeader))
        try? await Task.sleep(for: .milliseconds(15))
        detector.push(TrackAudioFormat(trackFingerprint: "T2", sampleRateHz: 96_000, bitDepth: 24, detectionMethod: .localFileHeader))
        try? await Task.sleep(for: .milliseconds(15))
        detector.push(TrackAudioFormat(trackFingerprint: "T3", sampleRateHz: 192_000, bitDepth: 24, detectionMethod: .localFileHeader))

        try? await Task.sleep(for: .milliseconds(250))

        let calls = await hardware.applyCalls
        #expect(calls.count == 1)
        #expect(calls.first?.rateHz == 192_000)

        await coordinator.shutdown()
    }

    @Test("F03-H1 / F03-E2 / F03-N1: DAC pinning, disconnect recovery, and unknown UID safety")
    func devicePinningDisconnectAndUnknownUID() async throws {
        let builtIn = AudioOutputDevice(
            deviceUID: "built-in",
            coreAudioID: 1,
            name: "Mac Speakers",
            transportType: .builtIn,
            isSystemDefault: true,
            currentSampleRateHz: 48_000,
            supportedFormats: [SupportedAudioFormat(sampleRateHz: 48_000, bitDepth: 24)]
        )
        let usb = Self.makeSampleDAC()
        let hardware = MockHardwareController(devices: [builtIn, usb])
        let detector = MockSourceDetector()
        let database = try DatabaseStore(path: ":memory:")
        let coordinator = SwitchCoordinator(hardware: hardware, detector: detector, database: database, debounceMilliseconds: 0)

        await coordinator.start()
        await coordinator.selectOutputDevice(uid: usb.deviceUID)
        await coordinator.processTrackNow(
            TrackAudioFormat(trackFingerprint: "USB::96", sampleRateHz: 96_000, bitDepth: 24, detectionMethod: .localFileHeader)
        )
        let calls = await hardware.applyCalls
        #expect(calls.last?.uid == usb.deviceUID)

        // Simulate hot-unplug of pinned USB DAC
        await hardware.setDevicesAndEmit([builtIn], event: .devicesChanged)
        try? await Task.sleep(for: .milliseconds(80))
        let offlineSnapshot = await coordinator.currentSnapshot()
        let offlineUSB = offlineSnapshot.availableDevices.first(where: { $0.deviceUID == usb.deviceUID })
        #expect(offlineUSB?.isConnected == false)

        // Revert to System Default & verify nonexistent UID does not crash
        await coordinator.selectOutputDevice(uid: nil)
        let defaultSnapshot = await coordinator.currentSnapshot()
        #expect(defaultSnapshot.activeDevice?.deviceUID == "built-in")

        await coordinator.selectOutputDevice(uid: "nonexistent-uid-999")
        let safeSnapshot = await coordinator.currentSnapshot()
        #expect(safeSnapshot.activeDevice?.deviceUID == "built-in")

        await coordinator.shutdown()
    }

    @Test("F03-E1 / F04-E2: Emoji/60-char DAC names and multi-owner SQLite isolation")
    func multiOwnerSQLiteIsolationAndUnicodeDevices() async throws {
        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hires-multiowner-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: dbURL) }

        let storeA = try DatabaseStore(path: dbURL.path, ownerAccount: "userA")
        let storeB = try DatabaseStore(path: dbURL.path, ownerAccount: "userB")

        let longUnicodeDAC = AudioOutputDevice(
            deviceUID: "dac-unicode-1",
            coreAudioID: 88,
            name: "🎧 Studio Reference USB-C Balanced Interface Ultra Pro 60Ch 🔥",
            transportType: .usb,
            isSystemDefault: true,
            currentSampleRateHz: 192_000,
            currentBitDepth: 24,
            supportedFormats: [SupportedAudioFormat(sampleRateHz: 192_000, bitDepth: 24)]
        )
        try await storeA.syncDevices([longUnicodeDAC])
        try await storeA.savePreferences(
            AppPreferences(
                ownerAccount: "userA",
                showSampleRateInMenuBar: true,
                bitDepthSwitchingEnabled: true,
                selectedDeviceUID: longUnicodeDAC.deviceUID
            )
        )
        try await storeB.savePreferences(
            AppPreferences(
                ownerAccount: "userB",
                showSampleRateInMenuBar: false,
                bitDepthSwitchingEnabled: false,
                selectedDeviceUID: nil
            )
        )

        let loadedA = try await storeA.loadPreferences()
        let loadedB = try await storeB.loadPreferences()
        #expect(loadedA.showSampleRateInMenuBar == true)
        #expect(loadedA.selectedDeviceUID == longUnicodeDAC.deviceUID)
        #expect(loadedB.showSampleRateInMenuBar == false)
        #expect(loadedB.selectedDeviceUID == nil)

        await storeA.close()
        await storeB.close()
    }

    @Test("F05-E1 / F05-N1 / F05-N2: ScriptRunner missing shebang, non-zero exit, clear error, and hard timeout")
    func scriptRunnerNegativeAndTimeoutCases() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hires-script-neg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Missing file
        if case .valid = ScriptRunner.validate(path: dir.appendingPathComponent("missing.sh").path) {
            Issue.record("Missing script should fail validation")
        }

        // Executable without #! shebang
        let noShebang = dir.appendingPathComponent("noshebang.sh")
        try "echo hi\n".write(to: noShebang, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: noShebang.path)
        if case .valid = ScriptRunner.validate(path: noShebang.path) {
            Issue.record("Script without shebang must fail validation")
        }

        // Non-zero exit code script
        let failScript = dir.appendingPathComponent("fail.sh")
        try "#!/bin/sh\nexit 2\n".write(to: failScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failScript.path)
        let failResult = await ScriptRunner.execute(
            path: failScript.path,
            sampleRateHz: 48_000,
            bitDepth: nil,
            deviceName: "DAC",
            deviceUID: "dac",
            timeoutMs: 1000
        )
        #expect(failResult == .succeeded(exitCode: 2))

        // Runaway sleep script must time out promptly
        let hangScript = dir.appendingPathComponent("hang.sh")
        try "#!/bin/sh\nsleep 10\n".write(to: hangScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hangScript.path)
        let started = Date()
        let timeoutResult = await ScriptRunner.execute(
            path: hangScript.path,
            sampleRateHz: 48_000,
            bitDepth: nil,
            deviceName: "DAC",
            deviceUID: "dac",
            timeoutMs: 500
        )
        #expect(timeoutResult == .timedOut)
        #expect(Date().timeIntervalSince(started) < 2.0)

        // Coordinator clears error on setSelectedScript(nil)
        let hardware = MockHardwareController(devices: [Self.makeSampleDAC()])
        let detector = MockSourceDetector()
        let database = try DatabaseStore(path: ":memory:")
        let coordinator = SwitchCoordinator(hardware: hardware, detector: detector, database: database, debounceMilliseconds: 0)
        await coordinator.start()
        await coordinator.setSelectedScript(path: noShebang.path)
        var snap = await coordinator.currentSnapshot()
        #expect(snap.scriptErrorMessage != nil)
        await coordinator.setSelectedScript(path: nil)
        snap = await coordinator.currentSnapshot()
        #expect(snap.scriptErrorMessage == nil)
        #expect(snap.preferences.selectedScriptPath == nil)
        await coordinator.shutdown()
    }

    @Test("F06-H1: GetLatestSampleRateCommand returns -1 before detection and updated Hz afterwards")
    func appleScriptCommandHandlerAndClassRegistration() {
        LatestSampleRateStore.shared.update(-1)
        let resolvedClass: AnyClass? = NSClassFromString("GetLatestSampleRateCommand")
        #expect(resolvedClass != nil)

        let cmd = GetLatestSampleRateCommand()
        #expect((cmd.performDefaultImplementation() as? NSNumber)?.intValue == -1)
        LatestSampleRateStore.shared.update(192_000)
        #expect((cmd.performDefaultImplementation() as? NSNumber)?.intValue == 192_000)
        LatestSampleRateStore.shared.update(-1)
    }

    @Test("BUG-001 / F01-E4: Silent bounded log stream terminates promptly within timeout")
    func readBoundedLogWindowRespectsTimeout() async {
        let started = Date()
        let result = await AudioSourceDetector.readBoundedProcessLogWindow(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "sleep 2.2"],
            timeoutSeconds: 0.25
        )
        let elapsed = Date().timeIntervalSince(started)
        #expect(result == nil)
        #expect(elapsed < 1.2)
    }

    @Test("BUG-006: AudioMetadataParser ignores AUHAL/CoreMedia noise and prefers AudioConverter source rate")
    func parserIgnoresNoiseAndExtractsSourceConverterRate() {
        #expect(
            AudioMetadataParser.parseRateAndBitDepth(
                fromLine: "[com.apple.coreaudio:AUHAL] output stream 0 [0x5ce]:  2 ch,  44100 Hz, Float32, interleaved"
            ) == nil
        )
        #expect(
            AudioMetadataParser.parseRateAndBitDepth(
                fromLine: "[com.apple.coreaudio:AUHAL] UpdateStreamFormats: Output render format: 48000 Hz"
            ) == nil
        )
        #expect(
            AudioMetadataParser.parseRateAndBitDepth(
                fromLine: "[com.apple.coremedia:FigVideoQueueGMStats] frameRate=60.0 nominal=48000 Hz"
            ) == nil
        )

        let converterLine = "[com.apple.coreaudio:AudioConverter] AudioConverter.cpp:1110 Created a new in process converter -> 0x123, from  2 ch,  96000 Hz, Float32, deinterleaved to  2 ch,  44100 Hz, Float32, interleaved"
        let parsed = AudioMetadataParser.parseRateAndBitDepth(fromLine: converterLine)
        #expect(parsed?.sampleRateHz == 96_000)
        #expect(parsed?.bitDepth == nil)
        #expect(AudioSourceDetector.coreAudioLogPredicate.contains("process == 'Music'"))
    }

    @Test("BUG-007: AudioMetadataParser.parseNewestSourceFormat picks newest track burst and pairs bit depth")
    func parserSelectsNewestTrackFromLookbackLogs() {
        let logOutput = """
        2026-11-15 20:12:40.100 Df Music[37132:1] [com.apple.coreaudio:ac] ACAppleLosslessDecoder.cpp:681 (0x1) Input format:  2 ch,  48000 Hz, alac (0x00000003) from 24-bit source, 4096 frames/packet
        2026-11-15 20:12:46.596 Df Music[37132:1] [com.apple.coreaudio:AudioConverter] AudioConverter.cpp:1110 Created a new in process converter -> 0x2, from  2 ch,  192000 Hz, lpcm (0x0000000E) 24-bit big-endian signed integer to  2 ch,  192000 Hz, Float32, deinterleaved
        2026-11-15 20:12:46.597 Df Music[37132:1] [com.apple.coremedia:] <<<< FAQ >>>> subaq_buildCAAudioQueue: Creating AudioQueue with format:'lpcm', sampleRate:192000
        2026-11-15 20:12:46.734 Df Music[37132:1] [com.apple.coreaudio:aqme] MEMixerChannel.cpp:3273 Proposed input format:  2 ch,  44100 Hz, Float32, deinterleaved
        """

        let newest = AudioMetadataParser.parseNewestSourceFormat(fromLogOutput: logOutput)
        #expect(newest?.sampleRateHz == 192_000)
        #expect(newest?.bitDepth == 24)

        let noCrossTrackDepthLeak = """
        2026-11-15 20:12:46.596 Df Music[37132:1] [com.apple.coreaudio:AudioConverter] AudioConverter.cpp:1110 from  2 ch,  192000 Hz, lpcm 24-bit to  2 ch,  192000 Hz, Float32
        2026-11-15 20:12:48.100 Df Music[37132:1] [com.apple.coremedia:] subaq_buildCAAudioQueue: Created new AudioQueue for format:'aac ', sampleRate:44100
        """
        let nextTrack = AudioMetadataParser.parseNewestSourceFormat(fromLogOutput: noCrossTrackDepthLeak)
        #expect(nextTrack?.sampleRateHz == 44_100)
        #expect(nextTrack?.bitDepth == nil)
        let alacWithLoudnessGap = """
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:ac] ACAppleLosslessDecoder.cpp:681 (0x1) Input format:  2 ch,  48000 Hz, alac (0x00000003) from 24-bit source, 4096 frames/packet
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 1
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 2
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 3
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 4
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 5
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 6
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 7
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 8
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 9
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coreaudio:AQ] LoudnessManager.mm:88 line 10
        2026-11-15 20:32:48.070 Df Music[50376:1] [com.apple.coremedia:] subaq_buildCAAudioQueue: Created new AudioQueue for format:'alac', sampleRate:48000
        """
        let alacParsed = AudioMetadataParser.parseNewestSourceFormat(fromLogOutput: alacWithLoudnessGap)
        #expect(alacParsed?.sampleRateHz == 48_000)
        #expect(alacParsed?.bitDepth == 24)
    }

    @Test("RateResolver ceiling cap respects 44.1k and 48k clock families")
    func rateResolverCeilingCapRespectsClockFamilies() {
        let rates = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
        let formats = rates.flatMap { rate in [16, 24].map { SupportedAudioFormat(sampleRateHz: rate, bitDepth: $0) } }
        let dac = AudioOutputDevice(
            deviceUID: "dac-full",
            coreAudioID: 77,
            name: "Full Hi-Res DAC",
            transportType: .usb,
            isSystemDefault: true,
            currentSampleRateHz: 44_100,
            currentBitDepth: 24,
            supportedFormats: formats
        )

        let cap96From192 = RateResolver.resolve(
            requestedRateHz: 192_000,
            requestedBitDepth: 24,
            device: dac,
            preferSampleRateMultiples: true,
            bitDepthSwitchingEnabled: true,
            maxSampleRateHz: 96_000
        )
        #expect(cap96From192.sampleRateHz == 96_000)
        #expect(cap96From192.bitDepth == 24)
        #expect(cap96From192.strategy == .integerMultiple)

        let cap96From176 = RateResolver.resolve(
            requestedRateHz: 176_400,
            requestedBitDepth: 24,
            device: dac,
            preferSampleRateMultiples: true,
            bitDepthSwitchingEnabled: true,
            maxSampleRateHz: 96_000
        )
        #expect(cap96From176.sampleRateHz == 88_200)
        #expect(cap96From176.bitDepth == 24)
        #expect(cap96From176.strategy == .integerMultiple)
    }

    @Test("DatabaseStore migrates v1 app_preferences schema and queries recentSwitchEvents")
    func databaseStoreMigratesLegacyPreferencesAndHistory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hires-migrate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("legacy.sqlite")
        defer { try? FileManager.default.removeItem(at: dir) }

        var rawDB: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &rawDB) == SQLITE_OK)
        let v1SQL = """
        create table audio_devices (
            id text primary key,
            owner_account text not null default 'local',
            device_uid text not null,
            coreaudio_id integer not null,
            name text not null,
            transport_type text not null,
            is_system_default integer not null default 0,
            is_connected integer not null default 1,
            max_supported_rate_hz integer not null default 48000,
            current_sample_rate_hz integer not null,
            current_bit_depth integer,
            last_seen_at text not null,
            created_at text not null,
            updated_at text not null
        );
        create table app_preferences (
            id text primary key,
            owner_account text not null default 'local',
            is_active integer not null default 1,
            menubar_display_mode text not null default 'icon',
            bit_depth_switching_enabled integer not null default 0,
            prefer_sample_rate_multiples integer not null default 0,
            launch_at_login integer not null default 0,
            selected_device_id text,
            selected_script_path text,
            script_timeout_ms integer not null default 5000,
            created_at text not null default '2026-01-01T00:00:00.000Z',
            updated_at text not null default '2026-01-01T00:00:00.000Z'
        );
        insert into app_preferences (id, owner_account, is_active, menubar_display_mode, bit_depth_switching_enabled)
        values ('pref-1', 'local', 1, 'rate_and_bit_depth', 1);
        """
        var err: UnsafeMutablePointer<CChar>?
        #expect(sqlite3_exec(rawDB, v1SQL, nil, nil, &err) == SQLITE_OK)
        sqlite3_close(rawDB)

        let store = try DatabaseStore(path: dbURL.path)
        let loaded = try await store.loadPreferences()
        #expect(loaded.showSampleRateInMenuBar == true)
        #expect(loaded.bitDepthSwitchingEnabled == true)
        #expect(loaded.autoSwitchPaused == false)
        #expect(loaded.maxSampleRateHz == nil)
        #expect(loaded.multiPlayerDetectionEnabled == true)

        var updated = loaded
        updated.autoSwitchPaused = true
        updated.maxSampleRateHz = 96_000
        updated.multiPlayerDetectionEnabled = false
        try await store.savePreferences(updated)
        let reloaded = try await store.loadPreferences()
        #expect(reloaded.autoSwitchPaused == true)
        #expect(reloaded.maxSampleRateHz == 96_000)
        #expect(reloaded.multiPlayerDetectionEnabled == false)

        let dac = Self.makeSampleDAC()
        try await store.syncDevices([dac])
        let trackID = try await store.recordDetectedTrack(
            TrackAudioFormat(
                sourceApp: "afplay",
                trackFingerprint: "Clairo - Sofia.flac",
                sampleRateHz: 96_000,
                bitDepth: 24,
                detectionMethod: .oslogEvent
            )
        )
        try await store.recordSwitchEvent(
            SwitchEventRecord(
                trackID: trackID,
                deviceUID: dac.deviceUID,
                previousRateHz: 44_100,
                requestedRateHz: 96_000,
                appliedRateHz: 96_000,
                requestedBitDepth: 24,
                appliedBitDepth: 24,
                strategy: .exact,
                status: .applied,
                durationMs: 38
            )
        )
        let recent = try await store.recentSwitchEvents(limit: 5)
        #expect(recent.count == 1)
        #expect(recent[0].sourceApp == "afplay")
        #expect(recent[0].trackTitle == "Clairo - Sofia.flac")
        #expect(recent[0].appliedRateHz == 96_000)
        #expect(recent[0].appliedBitDepth == 24)
        await store.close()
    }

    @Test("AudioMetadataParser detects ACFLACDecoder, skips identity Float32 mixer, and isolates process names")
    func parserHandlesFlacLogsSkipsIdentityFloatAndExtractsProcessName() {
        let logOutput = """
        2026-11-15 19:21:10.100 Df afplay[7123:9a8b] [com.apple.coreaudio:ac] ACFLACDecoder.cpp:555 (0x1) Input format:  2 ch,  96000 Hz, flac (0x00000003) from 24-bit source, 8192 frames/packet
        2026-11-15 19:21:10.110 Df afplay[7123:9a8b] [com.apple.coreaudio:AQ] AudioQueueObject.cpp:475 AudioQueueObject@0x1 AudioQueueObject: New output; format 2 ch, 96000 Hz, flac (0x00000003) from 24-bit source
        2026-11-15 19:21:10.125 Df afplay[7123:9a8b] [com.apple.coreaudio:AudioConverter] AudioConverter.cpp:1110 Created a new in process converter -> 0x2, from  2 ch,  44100 Hz, Float32, deinterleaved to  2 ch,  44100 Hz, Float32, interleaved
        2026-11-15 19:21:10.130 Df coreaudiod[150:1] [com.apple.coreaudio:AudioConverter] AudioConverter.cpp:1110 Created a new in process converter -> 0x3, from  2 ch,  48000 Hz, Float32, deinterleaved to  2 ch,  44100 Hz, Float32, interleaved
        """
        let parsed = AudioMetadataParser.parseNewestSystemSourceFormat(fromLogOutput: logOutput)
        #expect(parsed?.processName == "afplay")
        #expect(parsed?.sampleRateHz == 96_000)
        #expect(parsed?.bitDepth == 24)

        let qtLine = "2026-11-15 19:22:00.001 Df QuickTime Player[8812:a1b2] [com.apple.coreaudio:ac] ACFLACDecoder.cpp:555 Input format: 2 ch, 192000 Hz, flac from 24-bit source"
        #expect(AudioMetadataParser.extractProcessName(fromCompactLogLine: qtLine) == "QuickTime Player")
        let qtParsed = AudioMetadataParser.parseNewestSystemSourceFormat(fromLogOutput: qtLine)
        #expect(qtParsed?.processName == "QuickTime Player")
        #expect(qtParsed?.sampleRateHz == 192_000)
        #expect(qtParsed?.bitDepth == 24)
    }

    @Test("SwitchCoordinator supports multi-player probe, sample rate cap, pause, and manual override")
    func coordinatorPauseManualOverrideCeilingAndMultiPlayerDetection() async throws {
        let rates = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
        let formats = rates.flatMap { rate in [16, 24].map { SupportedAudioFormat(sampleRateHz: rate, bitDepth: $0) } }
        let dac = AudioOutputDevice(
            deviceUID: "usb-dac-1",
            coreAudioID: 42,
            name: "USB Hi-Res DAC",
            transportType: .usb,
            isSystemDefault: true,
            currentSampleRateHz: 44_100,
            currentBitDepth: 16,
            supportedFormats: formats
        )

        let hardware = MockHardwareController(devices: [dac])
        let detector = MockSourceDetector()
        detector.setSystemPlaybackTrack(
            TrackAudioFormat(
                sourceApp: "afplay",
                trackFingerprint: "afplay::96.0 kHz",
                sampleRateHz: 96_000,
                bitDepth: 24,
                detectionMethod: .oslogEvent
            )
        )
        let database = try DatabaseStore(path: ":memory:")
        let coordinator = SwitchCoordinator(hardware: hardware, detector: detector, database: database, debounceMilliseconds: 0)
        await coordinator.start()

        // 1. Multi-player HAL wakeup applies 96 kHz
        await hardware.setDevicesAndEmit([dac], event: .deviceRunningChanged(coreAudioID: 42))
        try await Task.sleep(for: .milliseconds(80))
        var calls = await hardware.applyCalls
        #expect(calls.count == 1)
        #expect(calls.last?.rateHz == 96_000)
        var snap = await coordinator.currentSnapshot()
        #expect(snap.recentSourceApp == "afplay")
        #expect(snap.recentSwitches.first?.sourceApp == "afplay")

        // 2. Ceiling cap limits 192 kHz -> 96 kHz without pausing
        await coordinator.setMaxSampleRateCeiling(96_000)
        try await Task.sleep(for: .milliseconds(25))
        await coordinator.processTrackNow(
            TrackAudioFormat(sourceApp: "Apple Music", trackFingerprint: "HiRes192", sampleRateHz: 192_000, bitDepth: 24, detectionMethod: .localFileHeader)
        )
        calls = await hardware.applyCalls
        #expect(calls.last?.rateHz == 96_000)

        // 3. Pause blocks incoming track switches
        await coordinator.toggleAutoSwitchPaused()
        await coordinator.setMaxSampleRateCeiling(nil)
        await coordinator.processTrackNow(
            TrackAudioFormat(sourceApp: "Apple Music", trackFingerprint: "Track44", sampleRateHz: 44_100, bitDepth: 16, detectionMethod: .localFileHeader)
        )
        let countWhilePaused = await hardware.applyCalls.count
        #expect(countWhilePaused == calls.count)

        // 4. Manual override works even while paused
        await coordinator.applyManualFormat(sampleRateHz: 192_000, bitDepth: 24)
        calls = await hardware.applyCalls
        #expect(calls.last?.rateHz == 192_000)
        snap = await coordinator.currentSnapshot()
        #expect(snap.recentSwitches.first?.sourceApp == "Manual Override")

        // 5. Unpausing resumes and applies latest track (44.1 kHz)
        await coordinator.toggleAutoSwitchPaused()
        calls = await hardware.applyCalls
        #expect(calls.last?.rateHz == 44_100)
        await coordinator.shutdown()
    }
}
