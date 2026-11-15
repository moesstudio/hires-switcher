import Foundation

/// Central coordinator enforcing debounce, anti-recursion idempotency, persistence, and UI snapshots.
public actor SwitchCoordinator {
    private let hardware: any AudioHardwareControlling
    private let detector: any AudioSourceDetecting
    private let database: DatabaseStore
    private let snapshotContinuation: AsyncStream<AppStatusSnapshot>.Continuation
    public nonisolated let snapshots: AsyncStream<AppStatusSnapshot>

    private var devices: [AudioOutputDevice] = []
    private var preferences: AppPreferences = AppPreferences()
    private var latestTrack: TrackAudioFormat?
    private var lastAppliedSourceApp: String?
    private var lastAppliedTrackFingerprint: String?
    private var lastAppliedSignature: String?
    private var inFlightSignature: String?
    private var lastAppliedRateHz: Int = -1
    private var lastAppliedBitDepth: Int?
    private var lastStrategy: ResolutionStrategy?
    private var automationPermission: AutomationPermissionStatus = .pending
    private var scriptErrorMessage: String?
    private var deviceErrorMessage: String?
    private var recentSwitches: [SwitchHistoryItem] = []
    private var lastNotificationTrackAt: Date = .distantPast
    private var suppressRunningProbeUntil: Date = .distantPast
    private var systemProbeTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var listenerTasks: [Task<Void, Never>] = []
    private let debounceNanoseconds: UInt64

    public init(
        hardware: any AudioHardwareControlling,
        detector: any AudioSourceDetecting,
        database: DatabaseStore,
        debounceMilliseconds: UInt64 = 150
    ) {
        self.hardware = hardware
        self.detector = detector
        self.database = database
        self.debounceNanoseconds = debounceMilliseconds * 1_000_000

        let (stream, continuation) = AsyncStream<AppStatusSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(8))
        self.snapshots = stream
        self.snapshotContinuation = continuation
    }

    deinit {
        debounceTask?.cancel()
        systemProbeTask?.cancel()
        listenerTasks.forEach { $0.cancel() }
        snapshotContinuation.finish()
    }

    /// Initializes device inventory, preferences, history pruning, and event streams.
    public func start() async {
        LatestSampleRateStore.shared.update(lastAppliedRateHz)
        do {
            devices = await hardware.listOutputDevices()
            try await database.syncDevices(devices)
            preferences = try await database.loadPreferences()
            try? await database.pruneHistory(keepLatest: 1000)
            recentSwitches = (try? await database.recentSwitchEvents(limit: 12)) ?? []

            if let scriptPath = preferences.selectedScriptPath {
                if case .invalid(let reason) = ScriptRunner.validate(path: scriptPath) {
                    scriptErrorMessage = reason
                } else {
                    scriptErrorMessage = nil
                    _ = await ScriptRunner.execute(
                        path: scriptPath,
                        sampleRateHz: max(-1, lastAppliedRateHz),
                        bitDepth: lastAppliedBitDepth,
                        deviceName: activeDevice()?.name ?? "No Output Device",
                        deviceUID: activeDevice()?.deviceUID ?? "",
                        timeoutMs: preferences.scriptTimeoutMs
                    )
                }
            }
        } catch {
            deviceErrorMessage = error.localizedDescription
        }

        automationPermission = LifecycleServices.checkMusicAutomationPermission(askIfNeeded: false)
        publishSnapshot()

        let hwStream = hardware.hardwareEvents()
        listenerTasks.append(Task { [weak self] in
            for await event in hwStream {
                await self?.handleHardwareEvent(event)
            }
        })

        let trackStream = detector.trackUpdates()
        listenerTasks.append(Task { [weak self] in
            for await track in trackStream {
                await self?.scheduleTrackSwitch(track)
            }
        })
    }

    /// Stops background listener tasks and closes SQLite cleanly.
    public func shutdown() async {
        debounceTask?.cancel()
        systemProbeTask?.cancel()
        listenerTasks.forEach { $0.cancel() }
        listenerTasks.removeAll()
        await database.close()
    }

    // MARK: - UI Actions

    public func toggleShowSampleRate() async {
        preferences.showSampleRateInMenuBar.toggle()
        await persistPreferences()
    }

    public func toggleBitDepthSwitching() async {
        preferences.bitDepthSwitchingEnabled.toggle()
        await persistPreferences()
        if let latestTrack {
            await applyTrackFormat(latestTrack, force: true)
        }
    }

    public func togglePreferSampleRateMultiples() async {
        preferences.preferSampleRateMultiples.toggle()
        await persistPreferences()
        if let latestTrack {
            await applyTrackFormat(latestTrack, force: true)
        }
    }

    public func toggleAutoSwitchPaused() async {
        preferences.autoSwitchPaused.toggle()
        await persistPreferences()
        if !preferences.autoSwitchPaused, let latestTrack {
            await applyTrackFormat(latestTrack, force: true)
        }
    }

    public func toggleMultiPlayerDetection() async {
        preferences.multiPlayerDetectionEnabled.toggle()
        await persistPreferences()
    }

    public func setMaxSampleRateCeiling(_ ceilingHz: Int?) async {
        preferences.maxSampleRateHz = ceilingHz
        await persistPreferences()
        if let latestTrack, !preferences.autoSwitchPaused {
            await applyTrackFormat(latestTrack, force: true)
        }
    }

    public func applyManualFormat(sampleRateHz: Int, bitDepth: Int? = nil) async {
        guard sampleRateHz > 0 else { return }
        let manualTrack = TrackAudioFormat(
            sourceApp: "Manual Override",
            trackFingerprint: "Manual Override::\(AudioFormatting.kHzString(forHz: sampleRateHz))",
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            detectionMethod: .manual
        )
        await applyTrackFormat(manualTrack, force: true, ignorePause: true)
    }

    public func setLaunchAtLogin(_ enabled: Bool) async {
        let actual = LifecycleServices.setLaunchAtLogin(enabled)
        preferences.launchAtLogin = actual
        await persistPreferences()
    }

    public func selectOutputDevice(uid: String?) async {
        preferences.selectedDeviceUID = uid
        deviceErrorMessage = nil
        await persistPreferences()
        if let latestTrack {
            await applyTrackFormat(latestTrack, force: true)
        }
    }

    public func setSelectedScript(path: String?) async {
        guard let path else {
            preferences.selectedScriptPath = nil
            scriptErrorMessage = nil
            await persistPreferences()
            return
        }

        switch ScriptRunner.validate(path: path) {
        case .valid(let validPath):
            preferences.selectedScriptPath = validPath
            scriptErrorMessage = nil
            await persistPreferences()
        case .invalid(let reason):
            preferences.selectedScriptPath = path
            scriptErrorMessage = reason
            await persistPreferences()
        }
    }

    public func requestAutomationPermission() async {
        automationPermission = LifecycleServices.checkMusicAutomationPermission(askIfNeeded: true)
        publishSnapshot()
    }

    /// Direct synchronous-friendly entry point for testing & immediate track processing.
    public func processTrackNow(_ track: TrackAudioFormat) async {
        await applyTrackFormat(track, force: false)
    }

    public func currentSnapshot() -> AppStatusSnapshot {
        let currentDevice = activeDevice()
        let effectiveRate: Int
        if lastAppliedRateHz > 0 {
            effectiveRate = lastAppliedRateHz
        } else if let currentDevice {
            effectiveRate = currentDevice.currentSampleRateHz
        } else {
            effectiveRate = -1
        }

        return AppStatusSnapshot(
            latestSampleRateHz: effectiveRate,
            latestBitDepth: lastAppliedBitDepth ?? currentDevice?.currentBitDepth,
            activeDevice: currentDevice,
            availableDevices: mergedDeviceList(),
            preferences: preferences,
            lastResolutionStrategy: lastStrategy,
            automationPermission: automationPermission,
            scriptErrorMessage: scriptErrorMessage,
            deviceErrorMessage: currentDevice == nil ? (deviceErrorMessage ?? "No Output Device") : deviceErrorMessage,
            recentTrackFingerprint: lastAppliedTrackFingerprint ?? latestTrack?.trackFingerprint,
            recentSourceApp: lastAppliedSourceApp ?? latestTrack?.sourceApp,
            recentSwitches: recentSwitches
        )
    }

    // MARK: - Switching & Anti-Loop Core

    private func scheduleTrackSwitch(_ track: TrackAudioFormat) {
        lastNotificationTrackAt = Date()
        systemProbeTask?.cancel()
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            guard let self else { return }
            if debounceNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: debounceNanoseconds)
            }
            guard !Task.isCancelled else { return }
            await self.applyTrackFormat(track, force: false)
        }
    }

    private func applyTrackFormat(_ track: TrackAudioFormat, force: Bool, ignorePause: Bool = false) async {
        guard track.sampleRateHz > 0 else { return }
        if track.detectionMethod != .manual {
            latestTrack = track
        }
        if preferences.autoSwitchPaused && !ignorePause {
            publishSnapshot()
            return
        }
        lastAppliedSourceApp = track.sourceApp
        lastAppliedTrackFingerprint = track.trackFingerprint
        let trackID = try? await database.recordDetectedTrack(track)

        guard let targetDevice = activeDevice() else {
            deviceErrorMessage = "No Output Device"
            publishSnapshot()
            return
        }

        let resolved = RateResolver.resolve(
            requestedRateHz: track.sampleRateHz,
            requestedBitDepth: track.bitDepth,
            device: targetDevice,
            preferSampleRateMultiples: preferences.preferSampleRateMultiples,
            bitDepthSwitchingEnabled: preferences.bitDepthSwitchingEnabled,
            maxSampleRateHz: preferences.maxSampleRateHz
        )

        let signature = "\(targetDevice.deviceUID)|\(resolved.sampleRateHz)|\(resolved.bitDepth ?? -1)"

        // Anti-recursion / idempotency guard prevents HAL echo loops (e.g. 48 kHz spin).
        if !force && (signature == inFlightSignature || (signature == lastAppliedSignature && targetDevice.currentSampleRateHz == resolved.sampleRateHz)) {
            return
        }

        inFlightSignature = signature
        let started = Date()
        let previousRate = targetDevice.currentSampleRateHz

        do {
            let result = try await hardware.applyFormat(
                deviceUID: targetDevice.deviceUID,
                sampleRateHz: resolved.sampleRateHz,
                bitDepth: resolved.bitDepth
            )
            inFlightSignature = nil
            suppressRunningProbeUntil = Date().addingTimeInterval(1.2)
            lastAppliedSignature = "\(targetDevice.deviceUID)|\(result.appliedRateHz)|\(result.appliedBitDepth ?? -1)"
            lastAppliedRateHz = result.appliedRateHz
            lastAppliedBitDepth = result.appliedBitDepth
            lastStrategy = resolved.strategy
            deviceErrorMessage = nil
            LatestSampleRateStore.shared.update(result.appliedRateHz)

            devices = await hardware.listOutputDevices()
            try? await database.syncDevices(devices)

            var scriptInvoked = false
            var scriptExitCode: Int32?
            if let scriptPath = preferences.selectedScriptPath {
                scriptInvoked = true
                let execResult = await ScriptRunner.execute(
                    path: scriptPath,
                    sampleRateHz: result.appliedRateHz,
                    bitDepth: result.appliedBitDepth,
                    deviceName: targetDevice.name,
                    deviceUID: targetDevice.deviceUID,
                    timeoutMs: preferences.scriptTimeoutMs
                )
                switch execResult {
                case .succeeded(let code):
                    scriptExitCode = code
                    scriptErrorMessage = code == 0 ? nil : "Script exited with code \(code)"
                case .timedOut:
                    scriptExitCode = -1
                    scriptErrorMessage = "Script timed out"
                case .failed(let reason):
                    scriptExitCode = -1
                    scriptErrorMessage = reason
                }
            }

            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000.0)
            try? await database.recordSwitchEvent(
                SwitchEventRecord(
                    trackID: trackID,
                    deviceUID: targetDevice.deviceUID,
                    previousRateHz: previousRate,
                    requestedRateHz: track.sampleRateHz,
                    appliedRateHz: result.appliedRateHz,
                    requestedBitDepth: track.bitDepth,
                    appliedBitDepth: result.appliedBitDepth,
                    strategy: resolved.strategy,
                    status: .applied,
                    scriptInvoked: scriptInvoked,
                    scriptExitCode: scriptExitCode,
                    durationMs: max(0, elapsedMs)
                )
            )
            recentSwitches = (try? await database.recentSwitchEvents(limit: 12)) ?? recentSwitches
            publishSnapshot()
        } catch {
            inFlightSignature = nil
            deviceErrorMessage = error.localizedDescription
            let elapsedMs = Int(Date().timeIntervalSince(started) * 1000.0)
            try? await database.recordSwitchEvent(
                SwitchEventRecord(
                    trackID: trackID,
                    deviceUID: targetDevice.deviceUID,
                    previousRateHz: previousRate,
                    requestedRateHz: track.sampleRateHz,
                    appliedRateHz: previousRate,
                    requestedBitDepth: track.bitDepth,
                    appliedBitDepth: nil,
                    strategy: resolved.strategy,
                    status: .failed,
                    errorCode: error.localizedDescription,
                    durationMs: max(0, elapsedMs)
                )
            )
            publishSnapshot()
        }
    }

    private func handleHardwareEvent(_ event: HardwareChangeEvent) async {
        switch event {
        case .devicesChanged, .defaultOutputChanged:
            devices = await hardware.listOutputDevices()
            try? await database.syncDevices(devices)
            lastAppliedSignature = nil
            if !preferences.autoSwitchPaused, let latestTrack {
                await applyTrackFormat(latestTrack, force: false)
            } else {
                publishSnapshot()
            }
        case .deviceSampleRateChanged(let changedID):
            guard let target = activeDevice(), target.coreAudioID == changedID else { return }
            // Ignore echoes caused by our own in-flight CoreAudio write.
            guard inFlightSignature == nil else { return }
            devices = await hardware.listOutputDevices()
            if let updated = activeDevice() {
                lastAppliedRateHz = updated.currentSampleRateHz
                lastAppliedBitDepth = updated.currentBitDepth
                LatestSampleRateStore.shared.update(updated.currentSampleRateHz)
            }
            publishSnapshot()
        case .deviceRunningChanged(let changedID):
            guard preferences.multiPlayerDetectionEnabled,
                  !preferences.autoSwitchPaused,
                  let target = activeDevice(),
                  target.coreAudioID == changedID,
                  inFlightSignature == nil else {
                return
            }
            let now = Date()
            guard now >= suppressRunningProbeUntil,
                  now.timeIntervalSince(lastNotificationTrackAt) >= 1.5 else {
                return
            }
            scheduleSystemPlaybackProbe()
        }
    }

    private func scheduleSystemPlaybackProbe() {
        systemProbeTask?.cancel()
        systemProbeTask = Task { [weak self] in
            guard let self else { return }
            guard let track = await detector.detectActiveSystemPlayback() else { return }
            guard !Task.isCancelled else { return }
            await self.applyDetectedSystemTrackIfEligible(track)
        }
    }

    private func applyDetectedSystemTrackIfEligible(_ track: TrackAudioFormat) async {
        let now = Date()
        guard preferences.multiPlayerDetectionEnabled,
              !preferences.autoSwitchPaused,
              inFlightSignature == nil,
              now >= suppressRunningProbeUntil,
              now.timeIntervalSince(lastNotificationTrackAt) >= 1.5 else {
            return
        }
        await applyTrackFormat(track, force: false)
    }

    private func activeDevice() -> AudioOutputDevice? {
        if let pinnedUID = preferences.selectedDeviceUID,
           let matched = devices.first(where: { $0.deviceUID == pinnedUID }) {
            return matched
        }
        return devices.first(where: \.isSystemDefault) ?? devices.first
    }

    private func mergedDeviceList() -> [AudioOutputDevice] {
        var list = devices
        if let pinnedUID = preferences.selectedDeviceUID,
           !list.contains(where: { $0.deviceUID == pinnedUID }) {
            list.append(
                AudioOutputDevice(
                    deviceUID: pinnedUID,
                    coreAudioID: 0,
                    name: "Saved Output Device",
                    transportType: .usb,
                    isSystemDefault: false,
                    isConnected: false,
                    currentSampleRateHz: 44_100,
                    supportedFormats: []
                )
            )
        }
        return list
    }

    private func persistPreferences() async {
        try? await database.savePreferences(preferences)
        publishSnapshot()
    }

    private func publishSnapshot() {
        snapshotContinuation.yield(currentSnapshot())
    }
}
