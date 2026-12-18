import SwiftUI

private struct NotebookNavigationSubtitleModifier: ViewModifier {
    let subtitle: String

    func body(content: Content) -> some View {
        #if os(macOS)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.navigationSubtitle(subtitle)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

enum NotebookGridKeyCommand: Equatable {
    case move(NotebookNavigationDirection)
    case edit
    case cancel
    case type(String)
    /// ⌘C / ⌘V con el grid enfocado (no mientras se edita una celda).
    case copy
    case paste
    /// Backspace / Supr (o Edición → Eliminar en macOS) con el grid enfocado.
    case clear

    @available(iOS 17.0, macOS 14.0, *)
    static func resolve(
        key: KeyEquivalent,
        characters: String,
        modifiers: EventModifiers,
        isRepeat: Bool,
        handlesCommandCopyPaste: Bool
    ) -> NotebookGridKeyCommand? {
        if handlesCommandCopyPaste && modifiers == .command && !isRepeat {
            let lowered = characters.lowercased()
            if lowered == "c" { return .copy }
            if lowered == "v" { return .paste }
        }
        if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
            return nil
        }
        switch key {
        case .upArrow:
            return .move(.up)
        case .downArrow:
            return .move(.down)
        case .leftArrow:
            return .move(.left)
        case .rightArrow:
            return .move(.right)
        case .tab:
            guard !isRepeat else { return nil }
            return .move(modifiers.contains(.shift) ? .left : .right)
        case .return:
            guard !isRepeat else { return nil }
            return .edit
        case .escape:
            guard !isRepeat else { return nil }
            return .cancel
        case .delete, .deleteForward:
            guard !isRepeat else { return nil }
            return .clear
        default:
            guard !isRepeat else { return nil }
            guard let seed = gradeCharacter(from: characters) else { return nil }
            return .type(seed)
        }
    }

    static func gradeCharacter(from characters: String) -> String? {
        guard characters.count == 1, let scalar = characters.unicodeScalars.first else { return nil }
        if CharacterSet.decimalDigits.contains(scalar) || characters == "," || characters == "." {
            return characters
        }
        return nil
    }
}

private struct NotebookKeyboardNavigationModifier: ViewModifier {
    var isActive: FocusState<Bool>.Binding
    let onCommand: (NotebookGridKeyCommand) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            #if os(macOS)
            content
                .focusable()
                .focused(isActive)
                .onKeyPress(phases: [.down, .repeat]) { press in
                    handleKeyPress(press, handlesCommandCopyPaste: false)
                }
                // Copiar/Pegar del menú Edición cuando el grid tiene el foco. Los campos de texto
                // de una celda en edición tienen su propio foco y siguen con el portapapeles normal.
                .onCopyCommand {
                    onCommand(.copy)
                    // El sistema reescribe el portapapeles con lo que devolvemos: devolver lo que
                    // acaba de copiar el Cuaderno para no dejarlo vacío.
                    guard let text = NSPasteboard.general.string(forType: .string) else { return [] }
                    return [NSItemProvider(object: text as NSString)]
                }
                .onPasteCommand(of: [.plainText]) { _ in
                    onCommand(.paste)
                }
                .onDeleteCommand {
                    onCommand(.clear)
                }
            #else
            content
                .focusable()
                .focused(isActive)
                .onKeyPress(phases: [.down, .repeat]) { press in
                    handleKeyPress(press, handlesCommandCopyPaste: true)
                }
            #endif
        } else {
            content
        }
    }

    @available(iOS 17.0, macOS 14.0, *)
    private func handleKeyPress(_ press: KeyPress, handlesCommandCopyPaste: Bool) -> KeyPress.Result {
        let isRepeat = press.phase == .repeat
        if isRepeat && (press.key == .tab || press.key == .return || press.key == .escape || press.key == .delete || press.key == .deleteForward) {
            return .handled
        }
        guard let command = NotebookGridKeyCommand.resolve(
            key: press.key,
            characters: press.characters,
            modifiers: press.modifiers,
            isRepeat: isRepeat,
            handlesCommandCopyPaste: handlesCommandCopyPaste
        ) else {
            return .ignored
        }
        onCommand(command)
        return .handled
    }
}

extension View {
    func notebookNavigationSubtitle(_ subtitle: String) -> some View {
        modifier(NotebookNavigationSubtitleModifier(subtitle: subtitle))
    }

    func notebookKeyboardNavigation(
        isActive: FocusState<Bool>.Binding,
        onCommand: @escaping (NotebookGridKeyCommand) -> Void
    ) -> some View {
        modifier(NotebookKeyboardNavigationModifier(isActive: isActive, onCommand: onCommand))
    }

    @ViewBuilder
    func notebookSearchable(if condition: Bool, text: Binding<String>, prompt: String) -> some View {
        if condition {
            self.searchable(text: text, prompt: prompt)
        } else {
            self
        }
    }
}
