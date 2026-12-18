import CoreGraphics
import Foundation
import UniformTypeIdentifiers

enum ReaderExportFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case pdf, png, jpg
    var id: Self { self }
    var label: LocalizedStringResource {
        switch self {
        case .pdf: "PDF"
        case .png: "Long PNG"
        case .jpg: "Long JPG"
        }
    }
    var contentType: UTType {
        switch self {
        case .pdf: .pdf
        case .png: .png
        case .jpg: .jpeg
        }
    }

    func filename(for title: String) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        let name = title.components(separatedBy: unsafe).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = (name as NSString).deletingPathExtension.trimmingCharacters(in: trim)
        return "\(stem.isEmpty ? "Untitled" : stem).\(rawValue)"
    }
}

enum PaperPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case a3, a4, a5, letter, legal, tabloid
    var id: Self { self }
    var label: String {
        switch self {
        case .a3: "A3"
        case .a4: "A4"
        case .a5: "A5"
        case .letter: "US Letter"
        case .legal: "US Legal"
        case .tabloid: "US Tabloid"
        }
    }
    var size: CGSize {
        switch self {
        case .a3: CGSize(width: 841.89, height: 1190.551)
        case .a4: CGSize(width: 595.276, height: 841.89)
        case .a5: CGSize(width: 419.528, height: 595.276)
        case .letter: CGSize(width: 612, height: 792)
        case .legal: CGSize(width: 612, height: 1008)
        case .tabloid: CGSize(width: 792, height: 1224)
        }
    }
}

enum MarginPreset: String, CaseIterable, Identifiable, Sendable {
    case narrow, moderate, normal, wide
    var id: Self { self }
    var label: LocalizedStringResource {
        switch self {
        case .narrow: "Narrow (0.25 in)"
        case .moderate: "Moderate (0.5 in)"
        case .normal: "Normal (1 in)"
        case .wide: "Wide (1.5 in)"
        }
    }
    var points: CGFloat {
        switch self {
        case .narrow: 18
        case .moderate: 36
        case .normal: 72
        case .wide: 108
        }
    }
}
