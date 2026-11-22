import Foundation

/// Stable preferences for automatic file imports. Classification uses the delivered
/// filename even when an agent recorded a reference without the historical bytes.
enum AIWorkFileType: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case pdf, word, pages, markdown, text, richText, openDocumentText, epub
    case powerpoint, keynote, openDocumentPresentation
    case excel, numbers, openDocumentSpreadsheet, csv, tsv
    case png, jpeg, webp, gif, svg, heic, tiff, avif, photoshop, illustrator, figma, sketch
    case mp4, quickTime, webm, mp3, wav, m4a, flac, aiff
    case html, css, javaScript, typeScript, python, swift, shell, sql, notebook, json, xml, yaml
    case zip, blender, gltf, stl, obj, usdz, other

    var id: Self { self }
    var title: String { definition.title }
    var category: String { definition.category }
    var extensions: [String] { definition.extensions }

    private var definition: (title: String, category: String, extensions: [String]) {
        switch self {
        case .pdf: ("PDF", "Documents", ["pdf"])
        case .word: ("Word", "Documents", ["docx", "doc"])
        case .pages: ("Pages", "Documents", ["pages"])
        case .markdown: ("Markdown", "Documents", ["md", "markdown"])
        case .text: ("Plain text", "Documents", ["txt"])
        case .richText: ("Rich text", "Documents", ["rtf", "rtfd"])
        case .openDocumentText: ("OpenDocument text", "Documents", ["odt"])
        case .epub: ("EPUB", "Documents", ["epub"])
        case .powerpoint: ("PowerPoint", "Presentations", ["pptx", "ppt"])
        case .keynote: ("Keynote", "Presentations", ["key"])
        case .openDocumentPresentation: ("OpenDocument presentation", "Presentations", ["odp"])
        case .excel: ("Excel", "Spreadsheets", ["xlsx", "xls", "xlsm"])
        case .numbers: ("Numbers", "Spreadsheets", ["numbers"])
        case .openDocumentSpreadsheet: ("OpenDocument spreadsheet", "Spreadsheets", ["ods"])
        case .csv: ("CSV", "Spreadsheets", ["csv"])
        case .tsv: ("TSV", "Spreadsheets", ["tsv"])
        case .png: ("PNG", "Images & design", ["png"])
        case .jpeg: ("JPEG", "Images & design", ["jpg", "jpeg", "jpe"])
        case .webp: ("WebP", "Images & design", ["webp"])
        case .gif: ("GIF", "Images & design", ["gif"])
        case .svg: ("SVG", "Images & design", ["svg", "svgz"])
        case .heic: ("HEIC / HEIF", "Images & design", ["heic", "heif"])
        case .tiff: ("TIFF", "Images & design", ["tif", "tiff"])
        case .avif: ("AVIF", "Images & design", ["avif"])
        case .photoshop: ("Photoshop", "Images & design", ["psd", "psb"])
        case .illustrator: ("Illustrator", "Images & design", ["ai"])
        case .figma: ("Figma", "Images & design", ["fig"])
        case .sketch: ("Sketch", "Images & design", ["sketch"])
        case .mp4: ("MP4", "Video & audio", ["mp4", "m4v"])
        case .quickTime: ("QuickTime", "Video & audio", ["mov"])
        case .webm: ("WebM", "Video & audio", ["webm"])
        case .mp3: ("MP3", "Video & audio", ["mp3"])
        case .wav: ("WAV", "Video & audio", ["wav", "wave"])
        case .m4a: ("M4A", "Video & audio", ["m4a"])
        case .flac: ("FLAC", "Video & audio", ["flac"])
        case .aiff: ("AIFF", "Video & audio", ["aif", "aiff"])
        case .html: ("HTML", "Web, code & data", ["html", "htm"])
        case .css: ("CSS", "Web, code & data", ["css"])
        case .javaScript: ("JavaScript", "Web, code & data", ["js", "mjs", "cjs", "jsx"])
        case .typeScript: ("TypeScript", "Web, code & data", ["ts", "tsx", "mts", "cts"])
        case .python: ("Python", "Web, code & data", ["py"])
        case .swift: ("Swift", "Web, code & data", ["swift"])
        case .shell: ("Shell script", "Web, code & data", ["sh", "bash", "zsh"])
        case .sql: ("SQL", "Web, code & data", ["sql"])
        case .notebook: ("Jupyter notebook", "Web, code & data", ["ipynb"])
        case .json: ("JSON", "Web, code & data", ["json", "jsonl", "ndjson"])
        case .xml: ("XML", "Web, code & data", ["xml"])
        case .yaml: ("YAML", "Web, code & data", ["yml", "yaml"])
        case .zip: ("ZIP archive", "Archives & 3D", ["zip"])
        case .blender: ("Blender", "Archives & 3D", ["blend"])
        case .gltf: ("glTF / GLB", "Archives & 3D", ["gltf", "glb"])
        case .stl: ("STL", "Archives & 3D", ["stl"])
        case .obj: ("OBJ", "Archives & 3D", ["obj"])
        case .usdz: ("USDZ", "Archives & 3D", ["usdz"])
        case .other: ("Other file types", "Other", [])
        }
    }

    private static let byExtension = Dictionary(uniqueKeysWithValues: allCases.flatMap { type in
        type.extensions.map { ($0, type) }
    })

    static func type(for path: String) -> Self {
        let ext = (path as NSString).pathExtension.lowercased()
        return byExtension[ext] ?? .other
    }
}
