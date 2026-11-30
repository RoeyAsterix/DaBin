import PDFKit
import SwiftUI

/// Both revisions belong only to the walkthrough. Replay rebuilds the same records,
/// and the PDF reader receives retained bytes directly, without looking up a source path.
struct WalkthroughApprovedJob {
    static let prompt = "keep the proposal to two pages"
    static let originalPrice = "GBP 1,200"
    static let revisedPrice = "GBP 1,600"
    static let savedPDF = proposal(price: originalPrice)
    static let changedPDF = proposal(price: revisedPrice)
    let approved: Capture
    let current: Capture

    init(makeTask: Bool = false) {
        approved = Self.capture(revision: 1, day: 11, data: Self.savedPDF,
                                prompt: "Keep the proposal to two pages. Include the agreed scope and price.")
        approved.setAIApproval(AIWorkApproval(at: Self.date(11, hour: 15), reason: "Client approved the scope and £1,200 fee."))
        current = Self.capture(revision: 2, day: 12, data: Self.changedPDF,
                               prompt: "Add the extra page designs and update the price to £1,600.")
        if makeTask {
            approved.setConvertedToTask(true)
            approved.comment = "Send the agreed proposal"
            approved.reminderAt = Self.date(22, hour: 10)
        }
    }

    var searchResults: [Capture] {
        CaptureSearch.groups(captures: [approved, current], query: Self.prompt, filter: .all, includeContext: false)
            .flatMap { $0.entries.map(\.capture) }.filter { $0.aiApproval != nil }
    }

    private static func capture(revision: Int, day: Int, data: Data, prompt: String) -> Capture {
        let id = UUID(uuidString: String(format: "4D41432D-4441-4249-8010-%012d", revision))!
        let work = AIWorkMetadata(source: "Codex", workspace: "/Walkthrough/Print studio",
            threadID: "4d41432d-4441-4249-8011-000000000001", threadTitle: "Print studio proposal",
            parentThreadID: nil, turnID: "proposal-\(revision)", occurredAt: date(day), prompt: prompt,
            outputID: "proposal.pdf", path: "proposal.pdf", operation: revision == 1 ? "created" : "updated",
            snapshotSHA256: OriginalVerification.forBytes(data).sha256, codexDelivery: true)
        let capture = Capture(id: id, capturedAt: date(day), kind: .pdf,
            attachmentRelativePath: "Walkthrough/\(id.uuidString)/proposal.pdf", originalFilename: "proposal.pdf",
            contentType: "com.adobe.pdf", byteCount: Int64(data.count), title: "Print studio proposal", aiWork: work)
        capture.projectName = WalkthroughExample.projectName
        return capture
    }

    private static func date(_ day: Int, hour: Int = 12) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 5, day: day, hour: hour))!
    }

    // Self-authored PDF fixture with deterministic byte offsets and no external resources.
    private static func proposal(price: String) -> Data {
        let content = "BT /F1 23 Tf 38 240 Td (Print studio proposal) Tj /F1 13 Tf 0 -48 Td (Two-page proposal and print-ready artwork) Tj 0 -30 Td (Agreed fee: \(price)) Tj 0 -30 Td (Delivery: Friday, 22 May) Tj ET"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 460 300] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        ]
        var pdf = "%PDF-1.4\n"
        var offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let crossReference = pdf.utf8.count
        pdf += "xref\n0 6\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(crossReference)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}

@MainActor
struct WalkthroughApprovedJobView: View {
    let step: DaBinTutorialStep
    let beat: WalkthroughBeat
    @Environment(\.daBinAccent) private var accent
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    private var job: WalkthroughApprovedJob { WalkthroughApprovedJob(makeTask: step == .followUp && beat == .result) }

    var body: some View {
        let sample = job
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Friday, 22 May · A client asks for the agreed proposal")
                    .font(.caption).foregroundStyle(Palette.muted)
                if step == .findApproved {
                    if beat == .before {
                        Text("Find it with the words you used")
                            .font(.headline)
                        Text("“Keep the proposal to two pages.”")
                    } else {
                        Label("Approved versions only", systemImage: "checkmark.seal.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(accent)
                        ForEach(sample.searchResults) { capture in
                            proposalCard(capture)
                                .accessibilityIdentifier("walkthrough-approved-search-result")
                                .daBinTutorialAnchor(.demonstrationDestination)
                        }
                    }
                } else {
                    proposalCard(sample.approved)
                        .daBinTutorialAnchor(.demonstrationDestination)
                    if step == .openApproved {
                        WalkthroughProposalReader(data: WalkthroughApprovedJob.savedPDF)
                            .frame(height: 200)
                            .accessibilityLabel("Monday’s saved proposal, agreed fee 1,200 pounds")
                            .accessibilityIdentifier("walkthrough-approved-pdf")
                        Text("Tuesday’s source file says £1,600. This saved copy still says £1,200.")
                            .font(.callout).foregroundStyle(Palette.muted)
                    } else {
                        Label(beat == .result ? "Send the agreed proposal" : "Make task", systemImage: "checklist")
                            .font(.headline)
                            .accessibilityIdentifier("walkthrough-approved-task")
                        Text(beat == .result ? "Reminder · Friday at 10 AM" : "Add a next action and a reminder")
                            .font(.callout).foregroundStyle(Palette.muted)
                        Text("Attached · Monday’s proposal.pdf")
                            .font(.callout)
                    }
                }
            }
            .padding(16).frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("walkthrough-workspace-" + step.rawValue)
    }

    private func proposalCard(_ capture: Capture) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(capture.title, systemImage: "doc.richtext").font(.headline)
            HStack(spacing: 12) {
                Label("Approved", systemImage: "checkmark.seal.fill").foregroundStyle(Palette.completed)
                Label("Saved copy", systemImage: "doc.on.doc").foregroundStyle(accent)
            }.font(.caption.weight(.semibold))
            Text("Monday, 11 May · proposal.pdf · £1,200")
                .font(.caption).foregroundStyle(Palette.muted)
            Text(capture.aiWork?.prompt ?? "").font(.callout)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if workspaceStyle.usesRoundedSurfaces { DaBinBubbleSurface(tint: accent, role: .card) }
            else { RoundedRectangle(cornerRadius: 14).fill(Palette.soft) }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct WalkthroughProposalReader: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        view.autoScales = true
        view.document = PDFDocument(data: data)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {}
}
