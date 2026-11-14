import AppKit
import SwiftUI

/// Local privacy information remains readable without a network connection.
enum PrivacyInformation {
    static let policyURLKey = "DaBinPrivacyPolicyURL"
    static let supportURLKey = "DaBinSupportURL"

    struct Section: Identifiable {
        let title: String
        let paragraphs: [String]
        var id: String { title }
    }

    static func configuredURL(for key: String, bundle: Bundle = .main) -> URL? {
        validatedURL(bundle.object(forInfoDictionaryKey: key) as? String)
    }

    static func validatedURL(_ value: String?) -> URL? {
        guard let value,
              let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        return components.url
    }

    static func document(bundle: Bundle = .main) -> String {
        guard let url = bundle.url(forResource: "PrivacyPolicy", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return """
            ## Your data
            DaBin saves your captures and voice recordings on this Mac. Auto Capture is off by default. If you turn it on, it can save later clipboard changes and new images in a screenshot folder you choose. Pause or turn it off to stop monitoring. DaBin has no account, developer analytics, ads or cloud sync. Optional previews for manually saved links may contact those websites and are off by default. Automatic links never fetch previews. You can delete saved captures in DaBin.

            Speech models download only when you explicitly choose model setup. Opening the app or voice controls, recording, or checking model availability does not start a model download. You can record and play back voice captions without downloading the models. Model setup contacts Hugging Face, which receives your IP address and the files requested and may log the download time, approximate location and a hashed IP address. Its privacy policy is at https://huggingface.co/privacy. DaBin does not send recordings, transcripts or speaker labels to the model host. After setup, transcription works offline on your Mac. There is no cloud transcription fallback; missing models or local processing failures are reported instead of uploading a recording.

            ## Privacy information unavailable
            The detailed privacy document could not be loaded from this app installation. Keep the local data folder intact and reinstall DaBin to restore the full policy and removal instructions.
            """
        }
        return text
    }

    static func sections(in document: String) -> [Section] {
        ("\n" + document).components(separatedBy: "\n## ").dropFirst().compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard let title = lines.first, !title.isEmpty else { return nil }
            let paragraphs = lines.dropFirst().joined(separator: "\n")
                .components(separatedBy: "\n\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return Section(title: title, paragraphs: paragraphs)
        }
    }

    /// Keep the visible policy date tied to the bundled document, including
    /// isolated bundles and missing-resource fallbacks, not a second hardcoded date.
    static func updatedLine(in document: String) -> String? {
        document.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { line in
                line.hasPrefix("Updated ")
                    && !line.dropFirst("Updated ".count)
                        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
    }
}

@MainActor
struct PrivacyPolicySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.daBinAccent) private var accent
    let dataFolder: URL
    private let sections: [PrivacyInformation.Section]
    private let updatedLine: String?

    init(dataFolder: URL) {
        self.dataFolder = dataFolder
        let document = PrivacyInformation.document()
        sections = PrivacyInformation.sections(in: document)
        updatedLine = PrivacyInformation.updatedLine(in: document)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Privacy & your data").font(.system(size: 19, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Button("Done") { dismiss() }.readerButtonStyle(.automatic).keyboardShortcut(.cancelAction)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(updatedLine.map { "DaBin · \($0)" } ?? "DaBin")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title).font(.system(size: 14, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                            ForEach(Array(section.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                                Text(paragraph).font(.system(size: 12))
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }
                    }
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([dataFolder])
                    } label: {
                        Label("Show DaBin data folder", systemImage: "folder")
                    }.buttonStyle(.plain).foregroundStyle(accent)
                        .buddyHelp("Reveal the complete local data folder in Finder")
                    if let url = PrivacyInformation.configuredURL(for: PrivacyInformation.policyURLKey) {
                        Link("Privacy policy online", destination: url).foregroundStyle(accent)
                    }
                    if let url = PrivacyInformation.configuredURL(for: PrivacyInformation.supportURLKey) {
                        Link("Contact & support", destination: url).foregroundStyle(accent)
                    }
                }.padding(18)
            }
        }
        .frame(width: 350, height: 440)
        .tint(accent)
    }
}
