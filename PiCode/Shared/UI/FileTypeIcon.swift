//
//  FileTypeIcon.swift
//  PiCode
//
//  Renders file-type icons from Material Icon Theme (MIT licensed,
//  Copyright (c) 2025 Material Extensions, https://github.com/material-extensions/vscode-material-icon-theme),
//  vendored as vector SVGs under `Assets.xcassets/FileIcons`.
//

import SwiftUI

struct FileTypeIcon: View {
    var path: String
    var size: CGFloat = 14

    var body: some View {
        Image("FileIcons/\(FileIconResolver.iconName(for: path))")
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
