import CoreGraphics
import XCTest
@testable import MiGestorKMPMac

final class NotebookTier3UXTests: XCTestCase {
    func testAddColumnSheetUsesCatalogLayoutOnMacAndStandardIPadWidths() {
        // En macOS siempre usa el layout de catálogo (Tipo + Nombre visibles a la vez)
        // para crear columnas en un solo paso sin el stepper compacto.
        XCTAssertTrue(AddColumnSheet.usesCatalogLayout(for: 500))
        XCTAssertTrue(AddColumnSheet.usesCatalogLayout(for: 640))
        XCTAssertTrue(AddColumnSheet.usesCatalogLayout(for: 1024))
    }
}
