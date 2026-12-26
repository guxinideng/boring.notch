//
//  MusicControlButton.swift
//  boringNotch
//
//  Created by Alexander on 2025-11-16.
//

import Defaults
import Foundation

enum MusicControlButton: String, CaseIterable, Identifiable, Codable, Defaults.Serializable {
    case shuffle
    case previous
    case playPause
    case next
    case repeatMode
    case volume
    case favorite
    case goBackward
    case goForward
    case mediaOutput
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .shuffle:
            return String(localized: "Shuffle")
        case .previous:
            return String(localized: "Previous")
        case .playPause:
            return String(localized: "Play/Pause")
        case .next:
            return String(localized: "Next")
        case .repeatMode:
            return String(localized: "Repeat")
        case .volume:
            return String(localized: "Volume")
        case .favorite:
            return String(localized: "Favorite")
        case .goBackward:
            return String(localized: "Backward 15s")
        case .goForward:
            return String(localized: "Forward 15s")
        case .mediaOutput:
            return String(localized: "Audio output")
        case .none:
            return String(localized: "Empty slot")
        }
    }

    func actionLabel(isPlaying: Bool, isFavorite: Bool) -> String {
        switch self {
        case .playPause:
            return isPlaying ? String(localized: "Pause") : String(localized: "Play")
        case .favorite:
            return isFavorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites")
        default:
            return label
        }
    }
}
