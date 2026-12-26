//
//  SettingsView.swift
//  boringNotch
//
//  Created by Richard Kunkli on 07/08/2024.
//

import SwiftUI

/// 设置只有一页。
struct SettingsView: View {
    var body: some View {
        SimpleSettingsView()
            .frame(width: 700)
            .background(Color(NSColor.windowBackgroundColor))
            .tint(.effectiveAccent)
    }
}
