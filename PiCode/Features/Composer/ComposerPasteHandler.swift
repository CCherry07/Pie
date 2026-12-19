//
//  ComposerPasteHandler.swift
//  PiCode
//
//  Smart paste classification for the composer: attaches files/images, folds
//  large text pastes into snippet chips, and lets Option+Shift+Command+V
//  bypass folding as plain text.
//

import AppKit
import Foundation

enum ComposerPasteDecision: Equatable, Sendable {
    case insertPlainText(String)
    case attachFiles([URL])
    case attachImage(Data, mimeType: String, fileName: String)
    case foldTextSnippet(text: String, lineCount: Int, charCount: Int)
    case fallbackToDefault
}

enum ComposerPasteHandler {
    static let foldLineThreshold = 20
    static let foldCharThreshold = 2000

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    static func classify(
        fileURLs: [URL],
        imageData: Data?,
        plainText: String?,
        forcePlainText: Bool,
        imageIndex: Int = 1
    ) -> ComposerPasteDecision {
        if forcePlainText {
            if let plainText, !plainText.isEmpty {
                return .insertPlainText(plainText)
            }
            return .fallbackToDefault
        }

        if !fileURLs.isEmpty {
            return .attachFiles(fileURLs)
        }

        if let imageData, !imageData.isEmpty, let pngData = normalizedPNGData(from: imageData) {
            return .attachImage(
                pngData,
                mimeType: "image/png",
                fileName: "pasted-image-\(max(1, imageIndex)).png"
            )
        }

        if let plainText, !plainText.isEmpty {
            let lineCount = Attachment.lineCount(in: plainText)
            let charCount = plainText.count
            if lineCount > foldLineThreshold || charCount > foldCharThreshold {
                return .foldTextSnippet(
                    text: plainText,
                    lineCount: lineCount,
                    charCount: charCount
                )
            }
        }

        return .fallbackToDefault
    }

    static func classify(_ payload: ComposerPastePayload, imageIndex: Int = 1) -> ComposerPasteDecision {
        classify(
            fileURLs: payload.fileURLs,
            imageData: payload.imageData,
            plainText: payload.plainText,
            forcePlainText: payload.forcePlainText,
            imageIndex: imageIndex
        )
    }

    private static func normalizedPNGData(from rawData: Data) -> Data? {
        if isPNG(rawData) {
            return rawData
        }
        guard let bitmap = NSBitmapImageRep(data: rawData) else {
            return nil
        }
        return bitmap.representation(using: .png, properties: [:])
    }

    private static func isPNG(_ data: Data) -> Bool {
        guard data.count >= pngSignature.count else { return false }
        return data.prefix(pngSignature.count).elementsEqual(pngSignature)
    }
}
