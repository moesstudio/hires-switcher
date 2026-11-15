import Foundation

/// Source detector protocol enabling event-driven production detection and test simulation.
public protocol AudioSourceDetecting: Sendable {
    func trackUpdates() -> AsyncStream<TrackAudioFormat>
    func detectActiveSystemPlayback() async -> TrackAudioFormat?
}

public extension AudioSourceDetecting {
    func detectActiveSystemPlayback() async -> TrackAudioFormat? { nil }
}

/// Pure parsers extracted for unit-testing log lines and notification payloads cleanly.
public enum AudioMetadataParser {
    private static let ignoredLineMarkers = [
        "auhal",
        "updatestreamformats",
        "output render format",
        "output stream 0",
        "figvideoqueuegmstats"
    ]

    /// Parses sample rate (Hz) and optional bit depth from a playback log line when present.
    public static func parseRateAndBitDepth(fromLine line: String) -> (sampleRateHz: Int, bitDepth: Int?)? {
        let lower = line.lowercased()
        if ignoredLineMarkers.contains(where: { lower.contains($0) }) || isIdentityFloatConverterLine(lower) {
            return nil
        }

        let ratePatterns = [
            #"from\s+\d+\s+ch[,\s]+(44100|48000|88200|96000|176400|192000|352800|384000)\s*hz\b"#,
            #"\b(44100|48000|88200|96000|176400|192000|352800|384000)\s*hz\b"#,
            #"\b(44\.1|48(?:\.0)?|88\.2|96(?:\.0)?|176\.4|192(?:\.0)?|352\.8|384)\s*khz\b"#,
            #"(?:sample\s*rate|samplerate|sr|nominal|hz)[^0-9]{0,12}(44100|48000|88200|96000|176400|192000|352800|384000|44\.1\s*k?hz|48(?:\.0)?\s*k?hz|88\.2\s*k?hz|96(?:\.0)?\s*k?hz|176\.4\s*k?hz|192(?:\.0)?\s*k?hz|352\.8\s*k?hz|384(?:\.0)?\s*k?hz)"#
        ]
        guard let rateMatch = firstMatch(patterns: ratePatterns, in: lower),
              let rateHz = normalizeSampleRateToken(rateMatch) else {
            return nil
        }

        let depthPatterns = [
            #"(?:bit\s*depth|bitdepth|bits?\s*per\s*channel)[^0-9]{0,8}(16|24|32)"#,
            #"\b(16|24|32)[-\s]*bits?\b"#
        ]
        let depth = firstMatch(patterns: depthPatterns, in: lower).flatMap(Int.init)
        return (sampleRateHz: rateHz, bitDepth: depth)
    }

    private static let highSignalMarkers = [
        "audioconverter.cpp",
        "audioqueueobject: new output",
        "acapplelosslessdecoder",
        "acflacdecoder",
        "creating audioqueue",
        "created new audioqueue"
    ]

    public static let defaultIgnoredSystemProcesses: Set<String> = [
        "HiResSwitcher",
        "coreaudiod",
        "audiomxd",
        "WindowServer",
        "loginwindow",
        "ControlCenter"
    ]

    /// Extracts process name from a `/usr/bin/log --style compact` line when present.
    public static func extractProcessName(fromCompactLogLine line: String) -> String? {
        firstMatch(pattern: #"^\S+\s+\S+\s+\S+\s+([^\[]+?)\[\d+:[0-9a-fA-Fx]+\]"#, in: line)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Scans recent multi-player CoreAudio logs and returns the newest non-system player's format.
    public static func parseNewestSystemSourceFormat(
        fromLogOutput logOutput: String,
        ignoredProcesses: Set<String> = defaultIgnoredSystemProcesses
    ) -> (processName: String, sampleRateHz: Int, bitDepth: Int?)? {
        let lines = logOutput.split(whereSeparator: \.isNewline).map(String.init)
        var targetProcess: String?

        for line in lines.reversed() {
            guard let processName = extractProcessName(fromCompactLogLine: line),
                  !ignoredProcesses.contains(processName) else {
                continue
            }
            let lower = line.lowercased()
            let isHighSignal = highSignalMarkers.contains(where: { lower.contains($0) })
            if isHighSignal, parseRateAndBitDepth(fromLine: line) != nil {
                targetProcess = processName
                break
            }
        }

        guard let targetProcess else { return nil }
        let processLog = lines
            .filter { extractProcessName(fromCompactLogLine: $0) == targetProcess }
            .joined(separator: "\n")
        guard let parsed = parseNewestSourceFormat(fromLogOutput: processLog) else {
            return nil
        }
        return (processName: targetProcess, sampleRateHz: parsed.sampleRateHz, bitDepth: parsed.bitDepth)
    }

    private static func isIdentityFloatConverterLine(_ lower: String) -> Bool {
        guard lower.contains("audioconverter"), lower.contains("float32") else { return false }
        let pattern = #"from\s+\d+\s+ch[,\s]+(\d+)\s*hz,\s*float32.*?\bto\s+\d+\s+ch[,\s]+\1\s*hz,\s*float32"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return false }
        let range = NSRange(lower.startIndex..<lower.endIndex, in: lower)
        return regex.firstMatch(in: lower, range: range) != nil
    }

    /// Scans recent log output from newest to oldest, preferring codec/AudioQueue startup lines.
    public static func parseNewestSourceFormat(fromLogOutput logOutput: String) -> (sampleRateHz: Int, bitDepth: Int?)? {
        let lines = logOutput.split(whereSeparator: \.isNewline).map(String.init)
        var matchedHighSignal: (sampleRateHz: Int, bitDepth: Int?)?
        var precedingHighSignalChecksRemaining = 0

        for line in lines.reversed() {
            let lower = line.lowercased()
            let isHighSignal = highSignalMarkers.contains(where: { lower.contains($0) })
            guard isHighSignal, let parsed = parseRateAndBitDepth(fromLine: line) else {
                if matchedHighSignal != nil {
                    precedingHighSignalChecksRemaining -= 1
                    if precedingHighSignalChecksRemaining <= 0 {
                        return matchedHighSignal
                    }
                }
                continue
            }

            if let existing = matchedHighSignal {
                if parsed.sampleRateHz == existing.sampleRateHz, let depth = parsed.bitDepth {
                    return (sampleRateHz: existing.sampleRateHz, bitDepth: depth)
                }
                precedingHighSignalChecksRemaining -= 1
                if precedingHighSignalChecksRemaining <= 0 || parsed.sampleRateHz != existing.sampleRateHz {
                    return existing
                }
            } else {
                if parsed.bitDepth != nil {
                    return parsed
                }
                matchedHighSignal = parsed
                precedingHighSignalChecksRemaining = 32
            }
        }

        if let matchedHighSignal {
            return matchedHighSignal
        }

        for line in lines.reversed() {
            if let parsed = parseRateAndBitDepth(fromLine: line) {
                return parsed
            }
        }
        return nil
    }

    private static func normalizeSampleRateToken(_ raw: String) -> Int? {
        let cleaned = raw.replacingOccurrences(of: "khz", with: "")
            .replacingOccurrences(of: "hz", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numeric = Double(cleaned) else { return nil }
        return numeric < 1000 ? Int(round(numeric * 1000.0)) : Int(round(numeric))
    }

    private static func firstMatch(patterns: [String], in text: String) -> String? {
        for pattern in patterns {
            if let matched = firstMatch(pattern: pattern, in: text) {
                return matched
            }
        }
        return nil
    }

    private static func firstMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captureRange])
    }
}

/// Event-driven Apple Music, Spotify, and local FLAC/CoreAudio playback detector for near-0% idle CPU.
public final class AudioSourceDetector: AudioSourceDetecting, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<TrackAudioFormat>.Continuation] = [:]
    private var observerToken: NSObjectProtocol?
    private var spotifyObserverToken: NSObjectProtocol?
    private var activeLogTask: Task<Void, Never>?

    public init() {}

    deinit {
        if let observerToken {
            DistributedNotificationCenter.default().removeObserver(observerToken)
        }
        if let spotifyObserverToken {
            DistributedNotificationCenter.default().removeObserver(spotifyObserverToken)
        }
        activeLogTask?.cancel()
    }

    public func trackUpdates() -> AsyncStream<TrackAudioFormat> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<TrackAudioFormat>.makeStream(bufferingPolicy: .bufferingNewest(16))

        lock.lock()
        continuations[id] = continuation
        let shouldRegister = observerToken == nil
        lock.unlock()

        if shouldRegister {
            installDistributedObserver()
        }

        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.continuations.removeValue(forKey: id)
            self.lock.unlock()
        }
        return stream
    }

    private func installDistributedObserver() {
        let token = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: nil
        ) { [weak self] notification in
            self?.handleMusicNotification(userInfo: notification.userInfo)
        }
        let spotifyToken = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: nil
        ) { [weak self] notification in
            self?.handleSpotifyNotification(userInfo: notification.userInfo)
        }
        lock.lock()
        observerToken = token
        spotifyObserverToken = spotifyToken
        lock.unlock()
    }

    private func handleSpotifyNotification(userInfo: [AnyHashable: Any]?) {
        guard let info = userInfo else { return }
        let playerState = info["Player State"] as? String ?? ""
        guard playerState == "Playing" else { return }

        let name = info["Name"] as? String ?? "Unknown Track"
        let artist = info["Artist"] as? String ?? "Unknown Artist"
        let fingerprint = "\(artist)::\(name)"
        scheduleBoundedStreamInspection(
            sourceApp: "Spotify",
            fingerprint: fingerprint,
            predicate: Self.spotifyCoreAudioLogPredicate
        )
    }

    private func handleMusicNotification(userInfo: [AnyHashable: Any]?) {
        guard let info = userInfo else { return }
        let playerState = info["Player State"] as? String ?? ""
        guard playerState == "Playing" else { return }

        let name = info["Name"] as? String ?? "Unknown Track"
        let artist = info["Artist"] as? String ?? "Unknown Artist"
        let fingerprint = "\(artist)::\(name)"

        if let locationStr = info["Location"] as? String,
           let url = URL(string: locationStr),
           let probed = LocalFileInspector.inspect(url: url) {
            emit(
                TrackAudioFormat(
                    sourceApp: "Apple Music",
                    trackFingerprint: fingerprint,
                    sampleRateHz: probed.sampleRateHz,
                    bitDepth: probed.bitDepth,
                    detectionMethod: .localFileHeader
                )
            )
            return
        }

        if LifecycleServices.checkMusicAutomationPermission(askIfNeeded: false) == .granted,
           let fileURL = queryMusicTrackLocationViaAppleScript(),
           let probed = LocalFileInspector.inspect(url: fileURL) {
            emit(
                TrackAudioFormat(
                    sourceApp: "Apple Music",
                    trackFingerprint: fingerprint,
                    sampleRateHz: probed.sampleRateHz,
                    bitDepth: probed.bitDepth,
                    detectionMethod: .localFileHeader
                )
            )
            return
        }

        if let sampleRate = info["Sample Rate"] as? Int, sampleRate > 0 {
            emit(
                TrackAudioFormat(
                    sourceApp: "Apple Music",
                    trackFingerprint: fingerprint,
                    sampleRateHz: sampleRate,
                    bitDepth: nil,
                    detectionMethod: .distributedNotification
                )
            )
            return
        }

        // Bounded short-lived inspection window (~2.5s) on track change; sleeps immediately once done.
        scheduleBoundedStreamInspection(
            sourceApp: "Apple Music",
            fingerprint: fingerprint,
            predicate: Self.coreAudioLogPredicate
        )
    }

    /// Probes the last 3s of CoreAudio decoder/AudioQueue logs on HAL playback start for non-Music players (e.g. FLAC/afplay/QuickTime).
    public func detectActiveSystemPlayback() async -> TrackAudioFormat? {
        try? await Task.sleep(for: .milliseconds(120))
        guard let logOutput = await Self.runBoundedCommandOutput(
            executableURL: URL(fileURLWithPath: "/usr/bin/log"),
            arguments: [
                "show",
                "--last", "3s",
                "--style", "compact",
                "--predicate",
                Self.multiPlayerCoreAudioLogPredicate
            ],
            timeoutSeconds: 2.0
        ),
        let detected = AudioMetadataParser.parseNewestSystemSourceFormat(fromLogOutput: logOutput) else {
            return nil
        }

        let cleanName = "\(detected.processName)::\(AudioFormatting.kHzString(forHz: detected.sampleRateHz))"
        return TrackAudioFormat(
            sourceApp: detected.processName,
            trackFingerprint: cleanName,
            sampleRateHz: detected.sampleRateHz,
            bitDepth: detected.bitDepth,
            detectionMethod: .oslogEvent
        )
    }

    private func queryMusicTrackLocationViaAppleScript() -> URL? {
        let source = """
        tell application "Music"
            if player state is playing then
                try
                    set trackLoc to location of current track
                    return POSIX path of trackLoc
                end try
            end if
        end tell
        """
        guard let script = NSAppleScript(source: source) else { return nil }
        var errorDict: NSDictionary?
        let descriptor = script.executeAndReturnError(&errorDict)
        guard errorDict == nil, let posixPath = descriptor.stringValue, !posixPath.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: posixPath)
    }

    private func scheduleBoundedStreamInspection(sourceApp: String, fingerprint: String, predicate: String) {
        lock.lock()
        activeLogTask?.cancel()
        activeLogTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            if let detected = await self.readBoundedCoreAudioLogWindow(predicate: predicate, timeoutSeconds: 2.5) {
                self.emit(
                    TrackAudioFormat(
                        sourceApp: sourceApp,
                        trackFingerprint: fingerprint,
                        sampleRateHz: detected.sampleRateHz,
                        bitDepth: detected.bitDepth,
                        detectionMethod: .oslogEvent
                    )
                )
            }
        }
        lock.unlock()
    }

    private func readBoundedCoreAudioLogWindow(predicate: String, timeoutSeconds: TimeInterval) async -> (sampleRateHz: Int, bitDepth: Int?)? {
        let lookbackArguments = [
            "show",
            "--last", "3s",
            "--style", "compact",
            "--predicate",
            predicate
        ]
        if let logOutput = await Self.runBoundedCommandOutput(
            executableURL: URL(fileURLWithPath: "/usr/bin/log"),
            arguments: lookbackArguments,
            timeoutSeconds: min(timeoutSeconds, 2.0)
        ),
           let parsed = AudioMetadataParser.parseNewestSourceFormat(fromLogOutput: logOutput) {
            return parsed
        }

        return await Self.readBoundedProcessLogWindow(
            executableURL: URL(fileURLWithPath: "/usr/bin/log"),
            arguments: [
                "stream",
                "--style", "compact",
                "--level", "info",
                "--predicate",
                predicate
            ],
            timeoutSeconds: min(timeoutSeconds, 1.5)
        )
    }

    static let coreAudioLogPredicate =
        "process == 'Music' AND (subsystem == 'com.apple.Music' OR subsystem == 'com.apple.coreaudio' OR subsystem == 'com.apple.coremedia' OR subsystem == 'com.apple.amp.mediaplaybackcore')"

    static let spotifyCoreAudioLogPredicate =
        "process == 'Spotify' AND (subsystem == 'com.apple.coreaudio' OR subsystem == 'com.apple.coremedia')"

    static let multiPlayerCoreAudioLogPredicate =
        "(subsystem == 'com.apple.coreaudio') AND (category == 'ac' OR category == 'AQ' OR category == 'AudioConverter')"

    private static func runBoundedCommandOutput(
        executableURL: URL,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let pipe = Pipe()
                let errorPipe = Pipe()
                process.executableURL = executableURL
                process.arguments = arguments
                process.standardOutput = pipe
                process.standardError = errorPipe

                let lock = NSLock()
                var timedOut = false
                let timeoutWork = DispatchWorkItem {
                    lock.lock()
                    timedOut = true
                    lock.unlock()
                    if process.isRunning {
                        process.terminate()
                    }
                }

                do {
                    try process.run()
                    DispatchQueue.global(qos: .utility).asyncAfter(
                        deadline: .now() + max(0.2, timeoutSeconds),
                        execute: timeoutWork
                    )
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timeoutWork.cancel()

                    lock.lock()
                    let didTimeout = timedOut
                    lock.unlock()
                    if didTimeout && data.isEmpty {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: String(data: data, encoding: .utf8))
                } catch {
                    timeoutWork.cancel()
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    static func readBoundedProcessLogWindow(
        executableURL: URL,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) async -> (sampleRateHz: Int, bitDepth: Int?)? {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        let state = BoundedLogCaptureState()
        let handle = pipe.fileHandleForReading

        do {
            try process.run()
        } catch {
            return nil
        }

        let watchdog = Task.detached(priority: .utility) {
            let clampedMs = Int(max(50.0, timeoutSeconds * 1000.0))
            try? await Task.sleep(for: .milliseconds(clampedMs))
            handle.readabilityHandler = nil
            if process.isRunning {
                process.terminate()
                try? await Task.sleep(for: .milliseconds(80))
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
            state.finishIfNeeded(with: nil)
        }

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.install(continuation: continuation)
                handle.readabilityHandler = { readable in
                    let chunk = readable.availableData
                    if chunk.isEmpty {
                        readable.readabilityHandler = nil
                        state.finishIfNeeded(with: nil)
                        return
                    }
                    if let parsed = state.appendAndScan(chunk) {
                        readable.readabilityHandler = nil
                        state.finishIfNeeded(with: parsed)
                    }
                }
                if !process.isRunning {
                    // Process may exit cleanly before handler fires on empty output.
                    let remaining = (try? handle.readToEnd()) ?? Data()
                    if let parsed = remaining.isEmpty ? nil : state.appendAndScan(remaining) {
                        handle.readabilityHandler = nil
                        state.finishIfNeeded(with: parsed)
                    } else if handle.readabilityHandler != nil {
                        handle.readabilityHandler = nil
                        state.finishIfNeeded(with: nil)
                    }
                }
            }
        } onCancel: {
            handle.readabilityHandler = nil
            if process.isRunning {
                process.terminate()
            }
            state.finishIfNeeded(with: nil)
        }

        watchdog.cancel()
        handle.readabilityHandler = nil
        if process.isRunning {
            process.terminate()
        }
        try? handle.close()
        return result
    }

    private func emit(_ track: TrackAudioFormat) {
        lock.lock()
        let active = Array(continuations.values)
        lock.unlock()
        for continuation in active {
            continuation.yield(track)
        }
    }
}

private final class BoundedLogCaptureState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(sampleRateHz: Int, bitDepth: Int?)?, Never>?
    private var buffer = Data()

    func install(continuation: CheckedContinuation<(sampleRateHz: Int, bitDepth: Int?)?, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func appendAndScan(_ chunk: Data) -> (sampleRateHz: Int, bitDepth: Int?)? {
        lock.lock()
        buffer.append(chunk)
        let snapshot = buffer
        if let lastNewline = buffer.lastIndex(of: 0x0A) {
            buffer = Data(buffer.suffix(from: buffer.index(after: lastNewline)))
        } else if buffer.count > 4096 {
            buffer.removeAll(keepingCapacity: false)
        }
        lock.unlock()

        guard let text = String(data: snapshot, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            if let parsed = AudioMetadataParser.parseRateAndBitDepth(fromLine: String(line)) {
                return parsed
            }
        }
        return nil
    }

    func finishIfNeeded(with result: (sampleRateHz: Int, bitDepth: Int?)?) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: result)
    }
}
