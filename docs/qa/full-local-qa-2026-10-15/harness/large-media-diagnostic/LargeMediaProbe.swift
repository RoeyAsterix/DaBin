@testable import DaBinTestCore
import AppKit
import Darwin
import ImageIO
import PDFKit
import QuickLookUI
import SwiftUI

// External diagnostic only. Fixtures and synthetic events never touch user data.
private final class SyntheticCanvasEvent: NSEvent {
    private let eventType: NSEvent.EventType
    private weak var targetWindow: NSWindow?
    private let point: NSPoint
    private let zoomDelta: CGFloat
    private let scrollX: CGFloat
    private let scrollY: CGFloat
    private let precise: Bool
    private let clicks: Int
    private let movementX: CGFloat
    private let movementY: CGFloat
    private let flags: NSEvent.ModifierFlags

    init(type: NSEvent.EventType, window: NSWindow?, location: NSPoint,
         magnification: CGFloat = 0, scrollX: CGFloat = 0, scrollY: CGFloat = 0,
         precise: Bool = false, clickCount: Int = 0, deltaX: CGFloat = 0,
         deltaY: CGFloat = 0, flags: NSEvent.ModifierFlags = []) {
        eventType = type
        targetWindow = window
        point = location
        zoomDelta = magnification
        self.scrollX = scrollX
        self.scrollY = scrollY
        self.precise = precise
        clicks = clickCount
        movementX = deltaX
        movementY = deltaY
        self.flags = flags
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used by this fixture") }
    override var type: NSEvent.EventType { eventType }
    override var window: NSWindow? { targetWindow }
    override var windowNumber: Int { targetWindow?.windowNumber ?? 0 }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
    // This synthetic NSEvent has no native backing. Supply its intended
    // empty gesture phases, as in the current ExtendedMediaInteraction fixture.
    override var phase: NSEvent.Phase { [] }
    override var momentumPhase: NSEvent.Phase { [] }
    override var locationInWindow: NSPoint { point }
    override var magnification: CGFloat { zoomDelta }
    override var scrollingDeltaX: CGFloat { scrollX }
    override var scrollingDeltaY: CGFloat { scrollY }
    override var hasPreciseScrollingDeltas: Bool { precise }
    override var clickCount: Int { clicks }
    override var deltaX: CGFloat { movementX }
    override var deltaY: CGFloat { movementY }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
}


private struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ value: String) { description = value }
}

private final class MemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "media-memory"))
    private var phase = "baseline"
    private var records: [[String: Any]] = []
    init() {
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
    }
    func mark(_ name: String) {
        lock.lock(); phase = name; lock.unlock(); sample()
    }
    func sample() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        var usage = rusage()
        let usageStatus = getrusage(RUSAGE_SELF, &usage)
        lock.lock(); defer { lock.unlock() }
        records.append(["phase": phase, "monotonicSeconds": ProcessInfo.processInfo.systemUptime,
                        "residentBytes": info.resident_size, "footprintBytes": info.phys_footprint,
                        "processPeakResidentBytes": usage.ru_maxrss,
                        "valid": status == KERN_SUCCESS && usageStatus == 0 && info.phys_footprint > 0])
    }
    func stop() -> [[String: Any]] {
        timer.cancel(); sample()
        lock.lock(); defer { lock.unlock() }; return records
    }
}

@MainActor
private enum Fixtures {
    static let size = CGSize(width: 10_000, height: 7_500)
    static let colors: [(Double, Double, Double)] = [(0.92,0.08,0.10), (0.08,0.76,0.20),
                                                    (0.08,0.30,0.92), (0.96,0.78,0.05)]
    static func color(_ index: Int) -> CGColor {
        let c = colors[index]; return CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
    }
    static func corners(_ context: CGContext, _ size: CGSize, edge: CGFloat) {
        for (index, point) in [CGPoint.zero, CGPoint(x: size.width-edge,y:0),
                              CGPoint(x:0,y:size.height-edge),
                              CGPoint(x:size.width-edge,y:size.height-edge)].enumerated() {
            context.setFillColor(color(index)); context.fill(CGRect(origin:point,size:CGSize(width:edge,height:edge)))
        }
    }
    static func generate(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try autoreleasepool {
            guard let context = CGContext(data:nil,width:Int(size.width),height:Int(size.height),bitsPerComponent:8,
                bytesPerRow:Int(size.width)*4,space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ProbeError("Image allocation failed") }
            context.setFillColor(CGColor(gray:1,alpha:1)); context.fill(CGRect(origin:.zero,size:size))
            corners(context,size,edge:1000)
            // Fine vertical detail retained at native zoom; located in the center.
            context.setFillColor(CGColor(gray:0,alpha:1))
            for x in stride(from:4400, to:5600, by:8) {
                context.fill(CGRect(x:x,y:3350,width:4,height:800))
            }
            guard let image = context.makeImage() else { throw ProbeError("Image creation failed") }
            for (name, type) in [("large.png","public.png"),("large.jpg","public.jpeg")] {
                guard let destination = CGImageDestinationCreateWithURL(directory.appendingPathComponent(name) as CFURL,
                    type as CFString,1,nil) else { throw ProbeError("Image writer unavailable") }
                CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:0.95] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw ProbeError("Image write failed") }
            }
        }
        var box = CGRect(x:0,y:0,width:612,height:792)
        guard let pdf = CGContext(directory.appendingPathComponent("large.pdf") as CFURL,mediaBox:&box,nil) else {
            throw ProbeError("PDF writer unavailable")
        }
        for page in 1...20 {
            let size = page % 2 == 1 ? CGSize(width:612,height:792) : CGSize(width:792,height:612)
            var media = CGRect(origin:.zero,size:size)
            let data = NSData(bytes:&media,length:MemoryLayout<CGRect>.size)
            pdf.beginPDFPage([kCGPDFContextMediaBox as String:data] as CFDictionary)
            pdf.setFillColor(CGColor(gray:1,alpha:1)); pdf.fill(media)
            corners(pdf,size,edge:90)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext:pdf,flipped:false)
            for line in 0..<20 {
                let label = line == 0 ? "LARGE MEDIA PAGE \(page)" : "Vector text line \(line) — readable at high zoom"
                (label as NSString).draw(at:CGPoint(x:100,y:120+line*20),withAttributes:[.font:NSFont.systemFont(ofSize:12),.foregroundColor:NSColor.black])
            }
            NSGraphicsContext.restoreGraphicsState(); pdf.endPDFPage()
        }
        pdf.closePDF()
        let paragraphs = (1...150).map { "Document paragraph \($0): local synthetic preview, readable zoom content." }.joined(separator:"\n")
        let text = NSAttributedString(string:"LARGE MEDIA DOCUMENT\n\n"+paragraphs,attributes:[.font:NSFont.systemFont(ofSize:18)])
        let rtf = try text.data(from:NSRange(location:0,length:text.length),documentAttributes:[.documentType:NSAttributedString.DocumentType.rtf])
        try rtf.write(to:directory.appendingPathComponent("large.rtf"),options:.atomic)
    }
}

@main @MainActor
private final class LargeMediaProbe: NSObject, NSApplicationDelegate {
    private var result: Int32 = 1
    private static var checks: [[String: Any]] = []
    private static var details: [String: Any] = [:]
    private static var sampler: MemorySampler?
    private static let arguments = Array(CommandLine.arguments.dropFirst())
    static func main() {
        guard arguments.count >= 2, arguments[0] == "generate" || arguments.count >= 3 else { fputs("Expected generate DIR, decode FILE OUTPUT PIXELS, or view FILE OUTPUT WIDTH HEIGHT\n",stderr); exit(2) }
        if arguments[0] == "generate" {
            do { try Fixtures.generate(URL(fileURLWithPath:arguments[1],isDirectory:true)); print("COMPLETE: generated synthetic media"); exit(0) }
            catch { fputs("Generator failed: \(error)\n",stderr); exit(1) }
        }
        let app = NSApplication.shared
        let delegate = LargeMediaProbe()
        app.setActivationPolicy(.accessory); app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }; exit(delegate.result)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            var failure: String?
            do {
                if Self.arguments[0] == "decode" { try await Self.decode() }
                else if Self.arguments[0] == "view" { try await Self.view() }
                else { throw ProbeError("Unknown mode") }
            } catch { failure = String(describing:error) }
            let samples = Self.sampler?.stop() ?? []
            Self.check(!samples.isEmpty && samples.allSatisfy { $0["valid"] as? Bool == true }, "Memory counters are valid")
            let passed = failure == nil && Self.checks.allSatisfy { $0["passed"] as? Bool == true }
            let report: [String:Any] = ["schemaVersion":1,"mode":Self.arguments[0],"input":Self.arguments[1],
                "passed":passed,"completed":failure == nil,"error":failure ?? "","checks":Self.checks,
                "samples":samples,"details":Self.details,"pid":ProcessInfo.processInfo.processIdentifier,
                "limits":"Own process only; sampled 20ms peaks exclude GPU/WindowServer/Quick Look helper processes. Offscreen synthetic events are not physical trackpad latency."]
            do {
                let output = URL(fileURLWithPath:Self.arguments[2])
                try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
                try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("report.json"),options:.atomic)
                if failure == nil { print("COMPLETE: LargeMediaProbe finished every phase and cleanup") }
                result = passed ? 0 : 1
            } catch { fputs("Report failed: \(error)\n",stderr) }
            NSApp.stop(nil)
            NSApp.postEvent(NSEvent.otherEvent(with:.applicationDefined,location:.zero,modifierFlags:[],timestamp:0,
                windowNumber:0,context:nil,subtype:0,data1:0,data2:0)!,atStart:true)
        }
    }
    private static func check(_ condition: Bool, _ message: String) {
        checks.append(["passed":condition,"message":message]); print("\(condition ? "PASS" : "FAIL"): \(message)")
    }
    private static func pause(_ ms: Int = 1000) async { try? await Task.sleep(for:.milliseconds(ms)) }
    private static func phase(_ name: String) { sampler?.mark(name) }
    private static func descendants<T:NSView>(_ type:T.Type,_ root:NSView) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { descendants(type,$0) }
    }
    private static func wait(_ root:NSView,_ condition:()->Bool) async throws {
        for _ in 0..<300 {
            root.layoutSubtreeIfNeeded(); if condition() { return }; await pause(50)
        }; throw ProbeError("Media did not load within 15 seconds")
    }
    private static func decode() async throws {
        guard arguments.count == 4, let pixels = Int(arguments[3]) else { throw ProbeError("Decode arguments invalid") }
        let file = URL(fileURLWithPath:arguments[1]); let output = URL(fileURLWithPath:arguments[2])
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        sampler = MemorySampler(); await pause(); phase("decode")
        let began = ProcessInfo.processInfo.systemUptime
        var decoded = await Task.detached { CapturePreviewImageCache.decode(file,maximumPixelSize:pixels) }.value
        guard let width = decoded?.image.width, let height = decoded?.image.height else { throw ProbeError("Decode returned nil") }
        details["decodeMilliseconds"] = (ProcessInfo.processInfo.systemUptime-began)*1000
        details["decodedWidth"] = width; details["decodedHeight"] = height
        details["decodedCostBytes"] = decoded?.cost; details["requestedMaximumPixelSize"] = pixels
        check(max(width,height) <= pixels,"Decoded image respects requested maximum size")
        check(abs(Double(width)/Double(height)-4.0/3.0) < 0.01,"Decode preserves the source aspect ratio")
        phase("decoded-held"); await pause(2000)
        phase("fidelity-validation")
        if let image = decoded?.image { try inspect(image,name:"decoded",output:output,requireCorners:true,requireDetail:pixels >= 8192) }
        decoded = nil; phase("released"); await pause(2000); phase("settled"); await pause()
    }
    private static func view() async throws {
        guard arguments.count == 5, let width = Double(arguments[3]), let height = Double(arguments[4]) else { throw ProbeError("View arguments invalid") }
        let file = URL(fileURLWithPath:arguments[1]); let output = URL(fileURLWithPath:arguments[2])
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let ownedRoot = output.appendingPathComponent("owned-archive-"+UUID().uuidString,isDirectory:true)
        let store = try CaptureStore(root:ownedRoot,repairArchiveOnOpen:false)
        defer { try? FileManager.default.removeItem(at:ownedRoot) }
        let captureID = UUID()
        let relative = "Originals/"+captureID.uuidString+"/"+file.lastPathComponent
        let managed = ownedRoot.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at:managed.deletingLastPathComponent(),withIntermediateDirectories:true)
        try FileManager.default.copyItem(at:file,to:managed)
        let kind: CaptureKind = file.pathExtension == "pdf" ? .pdf : ["rtf","docx"].contains(file.pathExtension) ? .document : .image
        let capture = Capture(id:captureID,kind:kind,attachmentRelativePath:relative,originalFilename:file.lastPathComponent,title:file.lastPathComponent)
        let zoom = CaptureZoomState()
        sampler = MemorySampler(); await pause(); phase("view-load")
        let began = ProcessInfo.processInfo.systemUptime
        let size = CGSize(width:width,height:height)
        var hosting: NSHostingView<AnyView>? = NSHostingView(rootView:AnyView(ExtendedCaptureCanvas(store:store,capture:capture,zoom:zoom).frame(width:width,height:height)))
        guard let host = hosting else { throw ProbeError("Missing hosting view") }
        host.frame = CGRect(origin:.zero,size:size); host.wantsLayer = true
        let window = NSWindow(contentRect:CGRect(origin:CGPoint(x:-9000,y:-9000),size:size),styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        try await wait(host) {
            switch kind {
            case .image: return zoom.contentSize.width > 1
            case .pdf: return zoom.pdfPageCount == 20 && descendants(PDFView.self,host).first?.document?.pageCount == 20
            default: return !descendants(QLPreviewView.self,host).isEmpty && zoom.viewportSize.width > 1
            }
        }
        details["viewLoadMilliseconds"] = (ProcessInfo.processInfo.systemUptime-began)*1000
        details["backingScaleFactor"] = window.backingScaleFactor
        details["viewportWidth"] = zoom.viewportSize.width; details["viewportHeight"] = zoom.viewportSize.height
        details["logicalContentWidth"] = zoom.contentSize.width; details["logicalContentHeight"] = zoom.contentSize.height
        phase("fit-held"); await pause(2000)
        if kind == .image {
            check(zoom.mode == .fit,"Large image initially selects Fit")
            check(zoom.scaledContentSize.width <= zoom.viewportSize.width+1 && zoom.scaledContentSize.height <= zoom.viewportSize.height+1,"Fit contains the entire image inside the viewport")
            phase("fit-fidelity"); try snapshot(host,name:"fit",output:output,corners:true)
            guard let input = descendants(CaptureZoomInteractionView.self,host).first else { throw ProbeError("Missing native image input view") }
            let center = input.convert(CGPoint(x:input.bounds.midX,y:input.bounds.midY),to:nil)
            phase("native-100")
            input.mouseDown(with:SyntheticCanvasEvent(type:.leftMouseDown,window:window,location:center,clickCount:2))
            await pause(2000); check(zoom.mode == .native100 && abs(zoom.scale-1)<0.001,"Native double click selects 100 percent")
            check(zoom.canPan,"Large image is pannable at 100 percent")
            // Record current semantics, without silently calling an 8192px decode a 10000px original.
            details["native100ContentIsSourcePixels"] = abs(zoom.contentSize.width-10000) < 1 && abs(zoom.contentSize.height-7500) < 1
            phase("native-100-fidelity"); try snapshot(host,name:"native100",output:output,detail:true)
            phase("magnify-2x")
            input.magnify(with:SyntheticCanvasEvent(type:.magnify,window:window,location:center,magnification:1))
            await pause(1500); check(zoom.scale>1 && zoom.mode == .custom,"Native pinch increases image zoom")
            let before = zoom.pan
            input.mouseDown(with:SyntheticCanvasEvent(type:.leftMouseDown,window:window,location:center,clickCount:1))
            input.mouseDragged(with:SyntheticCanvasEvent(type:.leftMouseDragged,window:window,location:CGPoint(x:center.x+44,y:center.y+28),deltaX:44,deltaY:28))
            input.mouseUp(with:SyntheticCanvasEvent(type:.leftMouseUp,window:window,location:CGPoint(x:center.x+44,y:center.y+28)))
            check(zoom.pan != before,"Native drag pans zoomed large image")
            phase("fit-again")
            input.mouseDown(with:SyntheticCanvasEvent(type:.leftMouseDown,window:window,location:center,clickCount:2))
            await pause(1500); check(zoom.mode == .fit && zoom.pan == .zero,"Native double click returns to centered Fit")
        } else if kind == .pdf {
            guard let pdf = descendants(PDFView.self,host).first else { throw ProbeError("No native PDFView") }
            check(pdf.autoScales && pdf.displayBox == .mediaBox,"PDF starts with complete media box in Fit")
            check(pdf.document?.page(at:0)?.string?.contains("LARGE MEDIA PAGE 1") == true,"PDF retains vector text")
            phase("pdf-fit-fidelity"); try snapshot(host,name:"pdf-fit",output:output,corners:true)
            phase("pdf-page2-and-zoom"); zoom.nextPDFPage(); await pause(500)
            check(pdf.currentPage === pdf.document?.page(at:1),"PDF page navigation reaches page two")
            let before = pdf.scaleFactor; zoom.zoomIn(); await pause(1500)
            check(pdf.scaleFactor > before && !pdf.autoScales,"PDF zoom increases its native rendering scale")
            check(abs(pdf.scaleFactor-zoom.scale)<0.03,"PDF native scale matches durable zoom state")
            phase("pdf-zoom-fidelity"); try snapshot(host,name:"pdf-zoom",output:output)
            phase("fit-again"); zoom.fitToScreen(); await pause(1500)
        } else {
            guard let preview = descendants(QLPreviewView.self,host).first else { throw ProbeError("No native Quick Look view") }
            check(preview.previewItem?.previewItemURL?.standardizedFileURL == managed.standardizedFileURL,"Quick Look opens exactly the synthetic managed document")
            let before = preview.frame.size
            phase("document-zoom"); zoom.zoomIn(); await pause(2500)
            check(preview.frame.width>before.width && preview.frame.height>before.height,"Document zoom grows the native preview surface")
            phase("document-fidelity"); try snapshot(host,name:"document-zoom",output:output)
            details["documentPixelVerification"] = "Manual evidence required: Quick Look helper pixels may not be captured by cacheDisplay. URL and native frame checks alone do not prove rendered text."
            phase("fit-again"); zoom.fitToScreen(); await pause(1500)
        }
        phase("unmount"); hosting?.rootView = AnyView(EmptyView()); window.orderOut(nil); window.contentView = nil; hosting = nil
        await pause(3000); phase("settled"); await pause()
    }
    private static func snapshot(_ view:NSView,name:String,output:URL,corners:Bool=false,detail:Bool=false) throws {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw ProbeError("Snapshot unavailable") }
        view.cacheDisplay(in:view.bounds,to:bitmap)
        guard let image = bitmap.cgImage else { throw ProbeError("Snapshot has no pixels") }
        try inspect(image,name:name,output:output,requireCorners:corners,requireDetail:detail)
    }
    private static func inspect(_ image:CGImage,name:String,output:URL,requireCorners:Bool,requireDetail:Bool=false) throws {
        // Store only a 1200px view/decode overview, avoiding a full-sized encode peak.
        let ratio = min(1,1200.0/Double(max(image.width,image.height)))
        let w = max(1,Int(Double(image.width)*ratio)), h = max(1,Int(Double(image.height)*ratio))
        guard let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ProbeError("Pixel normalization failed") }
        context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        guard let small = context.makeImage(), let bytes = context.data?.assumingMemoryBound(to:UInt8.self) else { throw ProbeError("No normalized pixels") }
        var counts = [Int](repeating:0,count:4)
        for p in 0..<(w*h) {
            for (index,c) in Fixtures.colors.enumerated() {
                let distance = pow(Double(bytes[p*4])-c.0*255,2)+pow(Double(bytes[p*4+1])-c.1*255,2)+pow(Double(bytes[p*4+2])-c.2*255,2)
                if distance < 32*32 { counts[index] += 1; break }
            }
        }
        details[name+"CornerPixels"] = counts
        if requireCorners {
            check(counts.allSatisfy { $0 > 20 },name+": all four source corner colors are visible")
            check((counts.min() ?? 0)>0 && Double(counts.max() ?? 0)/Double(max(1,counts.min() ?? 0)) < 1.25,name+": equal corner markers retain comparable area")
        }
        if requireDetail {
            // Examine a native-resolution center crop, not the downsampled overview.
            let cropWidth = min(256,image.width), cropHeight = min(64,image.height)
            if let crop = image.cropping(to:CGRect(x:(image.width-cropWidth)/2,y:(image.height-cropHeight)/2,width:cropWidth,height:cropHeight)),
               let c = CGContext(data:nil,width:cropWidth,height:cropHeight,bitsPerComponent:8,bytesPerRow:cropWidth*4,
                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) {
                c.draw(crop,in:CGRect(x:0,y:0,width:cropWidth,height:cropHeight))
                if let pixels = c.data?.assumingMemoryBound(to:UInt8.self) {
                    var crossings = 0, prior:Bool?
                    for x in 0..<cropWidth {
                        let offset = ((cropHeight/2)*cropWidth+x)*4
                        let dark = Int(pixels[offset])+Int(pixels[offset+1])+Int(pixels[offset+2]) < 384
                        if let p = prior, p != dark { crossings += 1 }; prior = dark
                    }
                    details[name+"CentralStripeTransitions"] = crossings
                    check(crossings>=12,name+": fine central stripe detail remains distinguishable")
                }
                if let detail = c.makeImage() { try save(detail,to:output.appendingPathComponent(name+"-detail.png")) }
            } else { check(false,name+": center crop is available") }
        }
        try save(small,to:output.appendingPathComponent(name+".png"))
    }
    private static func save(_ image:CGImage,to url:URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil) else { throw ProbeError("PNG writer unavailable") }
        CGImageDestinationAddImage(destination,image,nil)
        guard CGImageDestinationFinalize(destination) else { throw ProbeError("PNG write failed") }
    }
}
