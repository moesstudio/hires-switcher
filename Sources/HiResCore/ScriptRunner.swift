import Foundation

public enum ScriptValidationResult: Equatable, Sendable {
    case valid(path: String)
    case invalid(reason: String)
}

public enum ScriptExecutionResult: Equatable, Sendable {
    case succeeded(exitCode: Int32)
    case timedOut
    case failed(reason: String)
}

/// Validates and safely executes user-selected shell scripts on launch and sample-rate change.
public enum ScriptRunner {
    /// Checks existence, regular file type, execute permission (`+x`), and `#!` shebang header.
    public static func validate(path: String) -> ScriptValidationResult {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return .invalid(reason: "Script file not found")
        }
        guard fm.isExecutableFile(atPath: path) else {
            return .invalid(reason: "Permission denied (+x missing)")
        }
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return .invalid(reason: "Unable to read script header")
        }
        defer { try? handle.close() }
        let prefixData = (try? handle.read(upToCount: 2)) ?? Data()
        guard let prefix = String(data: prefixData, encoding: .utf8), prefix == "#!" else {
            return .invalid(reason: "Missing #! shebang line")
        }
        return .valid(path: path)
    }

    /// Runs the validated script off the main thread with a hard timeout guard.
    public static func execute(
        path: String,
        sampleRateHz: Int,
        bitDepth: Int?,
        deviceName: String,
        deviceUID: String,
        timeoutMs: Int
    ) async -> ScriptExecutionResult {
        if case .invalid(let reason) = validate(path: path) {
            return .failed(reason: reason)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["\(sampleRateHz)"]

        var env = ProcessInfo.processInfo.environment
        env["HIRES_SAMPLE_RATE_HZ"] = "\(sampleRateHz)"
        env["HIRES_BIT_DEPTH"] = bitDepth.map(String.init) ?? ""
        env["HIRES_DEVICE_NAME"] = deviceName
        env["HIRES_DEVICE_UID"] = deviceUID
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .failed(reason: error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(Double(max(500, timeoutMs)) / 1000.0)
        while process.isRunning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        if process.isRunning {
            process.terminate()
            try? await Task.sleep(for: .milliseconds(80))
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            return .timedOut
        }
        return .succeeded(exitCode: process.terminationStatus)
    }
}
