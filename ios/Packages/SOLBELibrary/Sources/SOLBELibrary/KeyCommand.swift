import Foundation

/// Shortcuts that need no ⌘. They are read from key events, not menus, so they stay out of the way of
/// typing and keep working while a Japanese input method is on.
public enum KeyCommand: Equatable, Sendable {
    case previousPhoto, nextPhoto
    case toggleOriginal, toggleZoom, toggleHistogram
    case toggleInspector, togglePanels, togglePhotoOnly, leavePhotoOnly
    case removePhoto
    case previousPage, nextPage
    case nudge(direction: Double, isLarge: Bool)

    public static func resolve(
        keyCode: UInt16, characters: String, shift: Bool, hasOtherModifiers: Bool, isEditingText: Bool
    ) -> KeyCommand? {
        guard !isEditingText, !hasOtherModifiers else { return nil }
        switch keyCode {
        case 126: return .nudge(direction: 1, isLarge: shift)
        case 125: return .nudge(direction: -1, isLarge: shift)
        case 48: return shift ? .togglePanels : .toggleInspector
        default: break
        }
        guard !shift else { return nil }
        switch keyCode {
        case 123: return .previousPhoto
        case 124: return .nextPhoto
        case 53: return .leavePhotoOnly
        case 116: return .previousPage
        case 121: return .nextPage
        case 51, 117: return .removePhoto
        case 93: return .toggleOriginal // the ¥ key, which only Japanese keyboards have
        default: break
        }
        if characters == "\\" || characters == "¥" { return .toggleOriginal }

        // Prefer the letter, which follows the keyboard layout. While kana input is on there is no
        // letter, so fall back to where the key is.
        let letter: String
        if let scalar = characters.unicodeScalars.first, scalar.isASCII {
            letter = characters.lowercased()
        } else {
            letter = [6: "z", 3: "f", 4: "h"][keyCode] ?? ""
        }
        switch letter {
        case "z": return .toggleZoom
        case "f": return .togglePhotoOnly
        case "h": return .toggleHistogram
        default: return nil
        }
    }
}
