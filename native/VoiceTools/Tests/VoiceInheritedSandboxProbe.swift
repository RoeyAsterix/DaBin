import CryptoKit
import Darwin
import Foundation
import Security

/// A headless, uniquely identified, ad-hoc-signed QA host. No app UI or hardware input.
@main struct VoiceInheritedSandboxProbe {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "VoiceSandboxQA", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func main() async {
        var report: [String: Any] = ["passed": false]
        do {
            let identifier = Bundle.main.bundleIdentifier ?? ""
            try require(identifier.hasPrefix("com.dabin.qa.voice."), "Test-only bundle identity is required")
            guard let task = SecTaskCreateFromSelf(nil) else { throw NSError(domain: "VoiceSandboxQA", code: 2) }
            let enabled = SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
            try require((enabled as? NSNumber)?.boolValue == true, "Parent App Sandbox entitlement is active")
            let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
            try require(Array(home.pathComponents.suffix(4)) == ["Library", "Containers", identifier, "Data"],
                        "The host must use its new test-only sandbox container")
            report["bundleIdentifier"] = identifier
            report["sandboxHome"] = home.path
            if !CommandLine.arguments.contains("--network-client") {
                let socketFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
                var networkErrno = errno
                var networkDenied = socketFD < 0 && [EPERM, EACCES].contains(networkErrno)
                if socketFD >= 0 {
                    var address = sockaddr_in()
                    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    address.sin_family = sa_family_t(AF_INET)
                    address.sin_port = UInt16(9).bigEndian
                    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
                    let result = withUnsafePointer(to: &address) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            Darwin.connect(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                    networkErrno = errno
                    networkDenied = result == -1 && [EPERM, EACCES].contains(networkErrno)
                    Darwin.close(socketFD)
                }
                try require(networkDenied, "OS network denial must be demonstrated, not assumed")
                report["networkDenied"] = networkDenied
                report["networkErrno"] = networkErrno
            } else { report["networkMode"] = "production client entitlement; SDK offline mode" }
            let resources = Bundle.main.resourceURL!
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
            let ownRoot = support.appendingPathComponent("VoiceSandboxFixture", isDirectory: true)
            try require(!FileManager.default.fileExists(atPath: ownRoot.path), "Fixture directory must start fresh")
            try FileManager.default.createDirectory(at: ownRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: ownRoot) }
            let audio = ownRoot.appendingPathComponent("fictional-single-voice.m4a")
            try FileManager.default.copyItem(at: resources.appendingPathComponent("single-voice.m4a"), to: audio)
            let before = try Data(contentsOf: audio)
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/DaBinVoiceHelper")
            let service = VoiceTranscriptionService(helperURL: helper)
            let models = resources.appendingPathComponent("Models", isDirectory: true)
            let status = await service.availability(modelsAt: models)
            try require(status.helperAvailable && status.speechModelsReady && status.speakerModelsReady,
                        "The inherited helper must read the explicitly bundled QA models")
            report["modelStatusPassed"] = true
            let result = try await service.transcribe(audioURL: audio, modelsAt: models, detectSpeakers: true)
            try require(result.text.lowercased().contains("blue bicycle") && !result.segments.isEmpty,
                        "The inherited helper must transcribe the fictional audio")
            try require(result.diarizationPerformed && result.speakerCount == 1,
                        "The inherited helper must return one real detected voice")
            let after = try Data(contentsOf: audio)
            try require(before == after, "Inference must preserve the recorded audio bytes")
            report["audioSHA256"] = SHA256.hash(data: before).map { String(format: "%02x", $0) }.joined()
            report["result"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result))
            report["recordingPreserved"] = true
            let leftovers = try FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory,
                                                                        includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("DaBinVoiceJob-") }
            try require(leftovers.isEmpty, "The helper must remove its owned temporary conversion directory")
            report["temporaryJobDirectories"] = leftovers.map(\.path)
            report["passed"] = true
        } catch { report["error"] = String(describing: error) }
        let data = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(data)
        if report["passed"] as? Bool != true { exit(1) }
    }
}
