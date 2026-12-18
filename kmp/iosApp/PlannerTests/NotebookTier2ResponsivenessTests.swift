import SwiftUI
import XCTest
@testable import MiGestorKMPMac

final class NotebookTier2ResponsivenessTests: XCTestCase {
    // MARK: - Unified Keyboard Navigation (Mac + iPad Physical Keyboard)

    func testGridKeyCommandResolvesArrowsTabReturnEscapeAndDirectDigits() {
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .upArrow, characters: "", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .move(.up)
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .downArrow, characters: "", modifiers: [], isRepeat: true, handlesCommandCopyPaste: true),
            .move(.down)
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .leftArrow, characters: "", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .move(.left)
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .rightArrow, characters: "", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .move(.right)
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .tab, characters: "\t", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .move(.right)
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .tab, characters: "\t", modifiers: .shift, isRepeat: false, handlesCommandCopyPaste: true),
            .move(.left)
        )
        XCTAssertNil(
            NotebookGridKeyCommand.resolve(key: .tab, characters: "\t", modifiers: [], isRepeat: true, handlesCommandCopyPaste: true)
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .return, characters: "\r", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .edit
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .escape, characters: "", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .cancel
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: KeyEquivalent("7"), characters: "7", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .type("7")
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: KeyEquivalent(","), characters: ",", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .type(",")
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: KeyEquivalent("."), characters: ".", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .type(".")
        )
        XCTAssertNil(
            NotebookGridKeyCommand.resolve(key: KeyEquivalent("a"), characters: "a", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true)
        )
    }

    func testGridKeyCommandHandlesCommandCopyPasteOnIPadWithoutInterceptingMacMenuCommands() {
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: KeyEquivalent("c"), characters: "c", modifiers: .command, isRepeat: false, handlesCommandCopyPaste: true),
            .copy
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: KeyEquivalent("v"), characters: "V", modifiers: .command, isRepeat: false, handlesCommandCopyPaste: true),
            .paste
        )
        XCTAssertNil(
            NotebookGridKeyCommand.resolve(key: KeyEquivalent("c"), characters: "c", modifiers: .command, isRepeat: false, handlesCommandCopyPaste: false)
        )
        XCTAssertNil(
            NotebookGridKeyCommand.resolve(key: KeyEquivalent("7"), characters: "7", modifiers: .command, isRepeat: false, handlesCommandCopyPaste: true)
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .delete, characters: "", modifiers: [], isRepeat: false, handlesCommandCopyPaste: true),
            .clear
        )
        XCTAssertEqual(
            NotebookGridKeyCommand.resolve(key: .deleteForward, characters: "", modifiers: [], isRepeat: false, handlesCommandCopyPaste: false),
            .clear
        )
        XCTAssertNil(
            NotebookGridKeyCommand.resolve(key: .delete, characters: "", modifiers: [], isRepeat: true, handlesCommandCopyPaste: true)
        )
        XCTAssertNil(
            NotebookGridKeyCommand.resolve(key: .delete, characters: "", modifiers: .command, isRepeat: false, handlesCommandCopyPaste: true)
        )
    }

    // MARK: - Lazy Planner Export Item

    @MainActor
    func testNotebookExportTextItemDefersEvaluationUntilRequested() {
        var evaluationCount = 0
        let item = NotebookExportTextItem {
            evaluationCount += 1
            return "Planificación semanal"
        }

        XCTAssertEqual(evaluationCount, 0, "Construir el item para ShareLink no debe calcular exportText() en body")
        XCTAssertEqual(item.makeText(), "Planificación semanal")
        XCTAssertEqual(evaluationCount, 1)
    }
}
