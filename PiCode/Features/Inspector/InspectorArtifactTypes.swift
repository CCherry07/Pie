//
//  InspectorArtifactTypes.swift
//  PiCode
//
//  Presentation types used by the full-bleed artifact renderers in the right
//  panel. The transcript remains responsible for its own compact cards.
//

import SwiftUI

enum InspectorToolContent {
    case terminal(command: String?, output: String?)
    case code(text: String, language: SyntaxLanguage)
    case diff(String)
    case codemode(code: String?, run: CodemodeNestedRun?, output: String?)
    case generic(arguments: String?, output: String?, details: String?)
    case running
    case empty(message: String, isFailure: Bool)
}
