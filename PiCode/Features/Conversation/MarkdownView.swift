//
//  MarkdownView.swift
//  PiCode
//
//  Static Markdown renderer backed by Textual (`StructuredText`), used by
//  `FileRenderPreviewView` for Inspector `.md` document previews.
//

import SwiftUI
import Textual

struct MarkdownView: View, Equatable {
    var text: String
    var isStreaming: Bool = false

    nonisolated static func == (lhs: MarkdownView, rhs: MarkdownView) -> Bool {
        lhs.text == rhs.text && lhs.isStreaming == rhs.isStreaming
    }

    nonisolated static let inlineStyle: InlineStyle = InlineStyle()
        .code(
            .font(Typography.codeBlock.weight(.regular)),
            .foregroundColor(Color.primary.opacity(0.90)),
            .backgroundColor(AppTheme.inlineCodeFill)
        )
        .strong(.fontWeight(.semibold))
        .link(.foregroundColor(.blue), .underlineStyle(.single))

    var body: some View {
        let split = MarkdownBlockSplitter.split(text, isStreaming: isStreaming)

        if split.settled.count == 1, split.streamingTail == nil {
            MarkdownBlockChunkView(markdown: split.settled[0].text, isStreaming: false)
                .equatable()
        } else if split.settled.isEmpty, let tail = split.streamingTail {
            MarkdownBlockChunkView(markdown: tail.text, isStreaming: true)
                .equatable()
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(split.settled) { block in
                    MarkdownBlockChunkView(markdown: block.text, isStreaming: false)
                        .equatable()
                }
                if let tail = split.streamingTail {
                    MarkdownBlockChunkView(markdown: tail.text, isStreaming: true)
                        .equatable()
                        .id("streaming-tail-\(tail.id)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MarkdownBlockChunkView: View, Equatable {
    var markdown: String
    var isStreaming: Bool

    nonisolated static func == (lhs: MarkdownBlockChunkView, rhs: MarkdownBlockChunkView) -> Bool {
        lhs.markdown == rhs.markdown && lhs.isStreaming == rhs.isStreaming
    }

    var body: some View {
        let prepared = isStreaming
            ? MarkdownFileLinkPreprocessor.preprocess(markdown)
            : MarkdownBlockSplitter.cachedPreprocess(markdown)
        StructuredText(markdown: prepared)
            .font(Typography.body)
            .textual.structuredTextStyle(
                PiStructuredTextStyle(
                    isStreaming: isStreaming,
                    codeBlockStyle: PiCodeBlockStyle(isStreaming: isStreaming)
                )
            )
            .textual.highlighterTheme(.default)
            .textual.textSelection(.enabled)
            .handlesPiCodeLinks()
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
