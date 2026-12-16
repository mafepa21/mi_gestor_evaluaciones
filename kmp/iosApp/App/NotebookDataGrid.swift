import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

let isDebugGridEnabled = false // TEMPORARY: Set to true to debug alignment

private enum NotebookDataGridPerformanceDebug {
    static var enabled = false
    private static var renderCount = 0

    static func recordBody(
        fixedColumnWidth: CGFloat,
        trailingFixedColumnWidth: CGFloat,
        topAccessoryHeight: CGFloat,
        headerHeight: CGFloat
    ) {
        guard enabled else { return }
        renderCount += 1
        print("NotebookPerf dataGrid body #\(renderCount) fixed=\(Int(fixedColumnWidth)) trailing=\(Int(trailingFixedColumnWidth)) top=\(Int(topAccessoryHeight)) header=\(Int(headerHeight))")
    }
}

struct NotebookDividerHandle: View {
    let isDragging: Bool
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    let onResetWidth: () -> Void
    
    @State private var isHovering = false
    @Environment(\.uiFeatureFlags) private var uiFeatureFlags

    private var handleHitWidth: CGFloat {
        #if os(macOS)
        12
        #else
        16
        #endif
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
                .frame(width: handleHitWidth)
                .contentShape(Rectangle())
            
            Rectangle()
                .fill(isDragging ? Color.accentColor : (isHovering ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.20)))
                .frame(width: (isDragging || isHovering) ? 2 : 1)
                
            if isDragging || isHovering {
                Capsule(style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: 4, height: 36)
                    .shadow(color: Color.accentColor.opacity(0.3), radius: 4, x: 0, y: 0)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .frame(width: handleHitWidth)
        .modifier(NotebookResizeCursorModifier())
        #if os(macOS)
        .onHover { hovering in
            withAnimation(uiFeatureFlags.animation(.easeOut(duration: 0.2))) {
                isHovering = hovering
            }
        }
        #endif
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    onDragChanged(value.translation.width)
                }
                .onEnded { _ in
                    onDragEnded()
                }
        )
        .onTapGesture(count: 2) {
            onResetWidth()
        }
        .contextMenu {
            Button("Restaurar ancho recomendado") {
                onResetWidth()
            }
        }
        .help("Arrastrar para redimensionar. Doble clic para restaurar el ancho.")
        .animation(.easeInOut(duration: 0.2), value: isDragging)
        .animation(.easeInOut(duration: 0.2), value: isHovering)
    }
}

enum NotebookRowWindowMath {
    /// Clases estándar (≤ 48 alumnos): tras el primer pintado progresivo se montan
    /// todas las filas de una vez para que el scroll vertical sea 100 % compositing
    /// de GPU sin recrear vistas SwiftUI ni disparar Auto Layout en mitad del gesto.
    static let fullMountThreshold = 48
    static let initialProgressiveBatch = 18
    static let overscan = 12
    static let hysteresisMargin = 5
    static let unmeasuredViewport: CGFloat = 900
    static let bottomPadding: CGFloat = 16

    struct Metrics: Equatable {
        var prefixY: [CGFloat]
        var totalHeight: CGFloat

        static let empty = Metrics(prefixY: [0], totalHeight: bottomPadding)

        var rowCount: Int { max(0, prefixY.count - 1) }
    }

    static func metrics(slotHeights: [CGFloat]) -> Metrics {
        var prefixY = [CGFloat](repeating: 0, count: slotHeights.count + 1)
        for index in slotHeights.indices {
            prefixY[index + 1] = prefixY[index] + slotHeights[index]
        }
        let contentHeight = prefixY.last ?? 0
        return Metrics(prefixY: prefixY, totalHeight: contentHeight + bottomPadding)
    }

    static func visibleRange(offsetY: CGFloat, viewportHeight: CGFloat, metrics: Metrics) -> Range<Int> {
        let count = metrics.rowCount
        guard count > 0 else { return 0..<0 }
        let prefixY = metrics.prefixY
        let height = viewportHeight > 1 ? viewportHeight : unmeasuredViewport
        let start = max(0, offsetY)
        let end = start + height
        let first = rowIndex(containing: start, prefixY: prefixY)
        let lastExclusive = firstRowStarting(atOrAfter: end, prefixY: prefixY)
        let lower = max(0, first - overscan)
        let upper = min(count, max(lastExclusive, first + 1) + overscan)
        return lower..<max(lower, upper)
    }

    /// Calcula el rango siguiente evitando invalidaciones por cada fila durante el scroll:
    /// - Si `allowFullMount` y el grupo tiene ≤ `fullMountThreshold` alumnos, devuelve `0..<count`
    ///   (cero cambios de `visibleRange` al hacer scroll vertical).
    /// - En grupos grandes (> `fullMountThreshold`), aplica histéresis: conserva `current`
    ///   mientras el viewport tenga al menos `hysteresisMargin` filas de colchón por ambos lados.
    static func nextVisibleRange(
        current: Range<Int>,
        offsetY: CGFloat,
        viewportHeight: CGFloat,
        metrics: Metrics,
        allowFullMount: Bool = true
    ) -> Range<Int> {
        let count = metrics.rowCount
        guard count > 0 else { return 0..<0 }
        if allowFullMount && count <= fullMountThreshold {
            return 0..<count
        }
        let prefixY = metrics.prefixY
        let height = viewportHeight > 1 ? viewportHeight : unmeasuredViewport
        let start = max(0, offsetY)
        let end = start + height
        let first = rowIndex(containing: start, prefixY: prefixY)
        let lastExclusive = max(first + 1, firstRowStarting(atOrAfter: end, prefixY: prefixY))

        let clampedCurrent = clamped(current, count: count)
        if !current.isEmpty {
            let safeLower = max(0, first - hysteresisMargin)
            let safeUpper = min(count, lastExclusive + hysteresisMargin)
            if clampedCurrent.lowerBound <= safeLower && clampedCurrent.upperBound >= safeUpper {
                return clampedCurrent
            }
        }
        let lower = max(0, first - overscan)
        let upper = min(count, lastExclusive + overscan)
        return lower..<max(lower, upper)
    }

    static func clamped(_ range: Range<Int>, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let lower = min(max(range.lowerBound, 0), count)
        let upper = min(max(range.upperBound, lower), count)
        if lower == upper {
            let start = min(lower, count - 1)
            return start..<min(count, start + 1)
        }
        return lower..<upper
    }

    private static func rowIndex(containing y: CGFloat, prefixY: [CGFloat]) -> Int {
        let count = max(0, prefixY.count - 1)
        guard count > 0 else { return 0 }
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if prefixY[mid + 1] <= y {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return min(low, count - 1)
    }

    private static func firstRowStarting(atOrAfter y: CGFloat, prefixY: [CGFloat]) -> Int {
        let count = max(0, prefixY.count - 1)
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if prefixY[mid] < y {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

enum NotebookRowVirtualizationDebug {
    static var enabled = false
    private static var counts: [String: Int] = [:]
    private static var lastLog = Date.distantPast

    static func appear(pane: String, totalRows: Int) {
        guard enabled else { return }
        counts[pane, default: 0] += 1
        log(totalRows: totalRows)
    }

    static func disappear(pane: String, totalRows: Int) {
        guard enabled else { return }
        counts[pane] = max(0, (counts[pane] ?? 1) - 1)
        log(totalRows: totalRows)
    }

    private static func log(totalRows: Int) {
        let now = Date()
        guard now.timeIntervalSince(lastLog) > 0.5 else { return }
        lastLog = now
        let summary = counts.keys.sorted().map { "\($0)=\(counts[$0] ?? 0)" }.joined(separator: " ")
        print("NotebookPerf materialized \(summary) totalRows=\(totalRows)")
    }
}

/// Puente para que el Cuaderno pida desplazar el grid hasta una fila (p. ej. al navegar con Enter).
final class NotebookGridScrollProxy {
    var scrollToRow: ((Int) -> Void)?
    /// `true` si la fila ya está en la ventana pintada (filas visibles + margen).
    /// Sirve para enfocar sin esperar cuando no hay que montar filas nuevas.
    var isRowMounted: ((Int) -> Bool)?
}

final class NotebookScrollSyncCoordinator: ObservableObject {
    /// Vacío hasta la primera medida: las filas llegan en la vuelta siguiente (ver `install`).
    @Published private(set) var visibleRange: Range<Int> = 0..<0
    /// Bandera no publicada para suprimir hover de filas durante el scroll vertical.
    private(set) var isActivelyScrolling = false
    private var metrics = NotebookRowWindowMath.Metrics.empty
    private var offsetY: CGFloat = 0
    private var viewportHeight: CGFloat = 0
    private var fullMountReady = false
    private var fullMountWorkItem: DispatchWorkItem?
    private var scrollIdleWorkItem: DispatchWorkItem?

    /// `true` cuando todas las filas de la clase ya están montadas y el scroll vertical
    /// no necesita volver a tocar `visibleRange`.
    var isFullyMounted: Bool {
        metrics.rowCount > 0 && visibleRange == 0..<metrics.rowCount
    }

    #if canImport(UIKit)
    private var uiScrollViews = NSMapTable<NSString, UIScrollView>(keyOptions: .strongMemory, valueOptions: .weakMemory)
    #endif
    #if canImport(AppKit)
    private var nsScrollViews = NSMapTable<NSString, NSScrollView>(keyOptions: .strongMemory, valueOptions: .weakMemory)
    #endif
    
    private var isSyncing = false

    func install(metrics: NotebookRowWindowMath.Metrics) {
        guard metrics != self.metrics else { return }
        let isFirstInstall = self.metrics.rowCount == 0
        self.metrics = metrics
        fullMountWorkItem?.cancel()
        fullMountWorkItem = nil

        guard isFirstInstall else {
            fullMountReady = true
            publishRangeIfNeeded()
            return
        }

        // Montaje progresivo en 2 fases al abrir: primero las filas visibles (~18)
        // en la vuelta siguiente para pintar al instante, y 100 ms después el resto
        // de la clase (≤ 48 alumnos) para que el scroll vertical sea 100 % fluido.
        fullMountReady = false
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let initialUpper = min(self.metrics.rowCount, NotebookRowWindowMath.initialProgressiveBatch)
            if self.metrics.rowCount > 0, self.visibleRange.isEmpty {
                self.visibleRange = 0..<initialUpper
            } else {
                self.publishRangeIfNeeded()
            }
            let promote = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.fullMountReady = true
                self.publishRangeIfNeeded()
            }
            self.fullMountWorkItem = promote
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: promote)
        }
    }

    func noteUserScrollActivity() {
        isActivelyScrolling = true
        if !fullMountReady {
            fullMountWorkItem?.cancel()
            fullMountWorkItem = nil
            fullMountReady = true
            publishRangeIfNeeded()
        }
        scrollIdleWorkItem?.cancel()
        let clear = DispatchWorkItem { [weak self] in
            self?.isActivelyScrolling = false
        }
        scrollIdleWorkItem = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: clear)
    }

    func noteViewport(offsetY proposedOffset: CGFloat, height: CGFloat) {
        let nextOffset = max(0, proposedOffset)
        let nextHeight = height > 1 ? height : viewportHeight
        let offsetChanged = abs(nextOffset - offsetY) >= 0.5
        let heightChanged = abs(nextHeight - viewportHeight) >= 0.5
        guard offsetChanged || heightChanged else { return }
        offsetY = nextOffset
        viewportHeight = nextHeight
        guard metrics.rowCount > 0, !isFullyMounted else { return }
        publishRangeIfNeeded()
    }

    /// Indica si la fila `index` está en la ventana publicada (ya montada en el grid).
    /// Vacía hasta la primera medida: entonces siempre devuelve `false`.
    func containsRow(_ index: Int) -> Bool {
        visibleRange.contains(index)
    }

    /// Desplaza el grid lo justo para que la fila `index` quede completamente visible.
    /// Sin animación: la ventana de filas se recalcula en el mismo ciclo de scroll.
    func scrollToRow(_ index: Int) {
        guard metrics.prefixY.indices.contains(index + 1), viewportHeight > 1 else { return }
        let top = metrics.prefixY[index]
        let bottom = metrics.prefixY[index + 1]
        let target: CGFloat
        if top < offsetY {
            target = top
        } else if bottom > offsetY + viewportHeight {
            target = max(0, bottom - viewportHeight)
        } else {
            return
        }
        #if canImport(UIKit)
        if let scrollView = uiScrollViews.object(forKey: "center" as NSString) {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: false)
        }
        #endif
        #if canImport(AppKit)
        if let scrollView = nsScrollViews.object(forKey: "center" as NSString) {
            let origin = scrollView.contentView.bounds.origin
            scrollView.contentView.scroll(to: NSPoint(x: origin.x, y: target))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        #endif
    }

    private func publishRangeIfNeeded() {
        let next = NotebookRowWindowMath.nextVisibleRange(
            current: visibleRange,
            offsetY: offsetY,
            viewportHeight: viewportHeight,
            metrics: metrics,
            allowFullMount: fullMountReady
        )
        guard next != visibleRange else { return }
        visibleRange = next
    }
    
    #if canImport(UIKit)
    func register(id: String, scrollView: UIScrollView) {
        uiScrollViews.setObject(scrollView, forKey: id as NSString)
    }
    
    func unregister(id: String) {
        uiScrollViews.removeObject(forKey: id as NSString)
    }
    
    func synchronizeScroll(from sourceId: String, offset: CGPoint) {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        
        let enumerator = uiScrollViews.keyEnumerator()
        while let key = enumerator.nextObject() as? NSString {
            let keyStr = key as String
            if keyStr != sourceId, let scrollView = uiScrollViews.object(forKey: key) {
                if abs(scrollView.contentOffset.y - offset.y) > 0.5 {
                    scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: offset.y), animated: false)
                }
            }
        }
    }
    #endif
    
    #if canImport(AppKit)
    func register(id: String, scrollView: NSScrollView) {
        nsScrollViews.setObject(scrollView, forKey: id as NSString)
    }
    
    func unregister(id: String) {
        nsScrollViews.removeObject(forKey: id as NSString)
    }
    
    func synchronizeScroll(from sourceId: String, offset: NSPoint) {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        
        let enumerator = nsScrollViews.keyEnumerator()
        while let key = enumerator.nextObject() as? NSString {
            let keyStr = key as String
            if keyStr != sourceId, let scrollView = nsScrollViews.object(forKey: key) {
                let currentOffset = scrollView.contentView.bounds.origin
                if abs(currentOffset.y - offset.y) > 0.5 {
                    scrollView.contentView.scroll(to: NSPoint(x: currentOffset.x, y: offset.y))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            }
        }
    }
    #endif
}

struct NotebookResizableHeader<Content: View>: View {
    let width: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let onWidthCommit: (CGFloat) -> Void
    let content: Content

    @State private var isDragging = false
    @State private var dragStartWidth: CGFloat = 0
    @State private var lastDraggedWidth: CGFloat = 0
    /// Ancho en vivo durante el arrastre: vive solo aquí para no republicar `columnWidths`
    /// (y repintar todo el grid) en cada fotograma. Se confirma al padre al soltar.
    @State private var liveWidth: CGFloat?
    @GestureState private var isGestureActive = false

    /// `onWidthCommit` se llama una sola vez al soltar y es donde se aplica y persiste el ancho.
    /// Durante el arrastre solo se mueve el tirador de esta cabecera.
    init(
        width: CGFloat,
        minWidth: CGFloat = 80,
        maxWidth: CGFloat = 400,
        onWidthCommit: @escaping (CGFloat) -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.width = width
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.onWidthCommit = onWidthCommit
        self.content = content()
    }

    private static var columnResizeHitWidth: CGFloat {
        #if os(macOS)
        6
        #else
        16
        #endif
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            content

            ZStack(alignment: .trailing) {
                Color.clear
                    .frame(width: Self.columnResizeHitWidth)
                if isDragging {
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: 2)
                }
            }
            .frame(width: Self.columnResizeHitWidth)
            .offset(x: (liveWidth ?? width) - width)
            .contentShape(Rectangle())
            .modifier(NotebookResizeCursorModifier())
            .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .updating($isGestureActive) { _, active, _ in
                            active = true
                        }
                        .onChanged { value in
                            if !isDragging {
                                isDragging = true
                                dragStartWidth = width
                            }
                            let nextWidth = min(maxWidth, max(minWidth, dragStartWidth + value.translation.width))
                            lastDraggedWidth = nextWidth
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) {
                                liveWidth = nextWidth
                            }
                        }
                        .onEnded { _ in
                            finishDrag()
                        }
                )
        }
        .frame(width: width)
        // `onEnded` no llega si el sistema cancela el gesto; `@GestureState`
        // vuelve a `false` en ambos casos.
        .appOnChange(of: isGestureActive) { active in
            if !active { finishDrag() }
        }
    }

    private func finishDrag() {
        isDragging = false
        liveWidth = nil
        guard lastDraggedWidth > 0 else { return }
        let finalWidth = lastDraggedWidth
        lastDraggedWidth = 0
        onWidthCommit(finalWidth)
    }
}

private struct NotebookResizeCursorModifier: ViewModifier {
    @State private var didPush = false

    func body(content: Content) -> some View {
        #if canImport(AppKit)
        content
            .onHover { hovering in
                if hovering {
                    if !didPush {
                        NSCursor.resizeLeftRight.push()
                        didPush = true
                    }
                } else if didPush {
                    NSCursor.pop()
                    didPush = false
                }
            }
            .onDisappear {
                if didPush {
                    NSCursor.pop()
                    didPush = false
                }
            }
        #else
        content
        #endif
    }
}

struct NotebookDataGrid<FixedTopAccessory: View, DividerHandle: View, TrailingFixedTopAccessory: View, ScrollTopAccessory: View, FixedHeader: View, TrailingFixedHeader: View, ScrollHeader: View, FixedRows: View, TrailingFixedRows: View, ScrollRows: View>: View {
    let fixedColumnWidth: CGFloat
    let trailingFixedColumnWidth: CGFloat
    let isFixedColumnResizing: Bool
    let topAccessoryHeight: CGFloat
    let headerHeight: CGFloat
    let fixedTopAccessory: FixedTopAccessory
    let dividerHandle: DividerHandle
    let trailingFixedTopAccessory: TrailingFixedTopAccessory
    let scrollTopAccessory: ScrollTopAccessory
    let fixedHeader: FixedHeader
    let trailingFixedHeader: TrailingFixedHeader
    let scrollHeader: ScrollHeader
    let fixedRows: FixedRows
    let trailingFixedRows: TrailingFixedRows
    let scrollRows: ScrollRows
    @State private var viewportWidth: CGFloat = 0
    let scrollSyncCoordinator: NotebookScrollSyncCoordinator

    init(
        scrollSyncCoordinator: NotebookScrollSyncCoordinator,
        fixedColumnWidth: CGFloat,
        trailingFixedColumnWidth: CGFloat,
        isFixedColumnResizing: Bool = false,
        topAccessoryHeight: CGFloat,
        headerHeight: CGFloat,
        @ViewBuilder fixedTopAccessory: () -> FixedTopAccessory,
        @ViewBuilder dividerHandle: () -> DividerHandle,
        @ViewBuilder trailingFixedTopAccessory: () -> TrailingFixedTopAccessory,
        @ViewBuilder scrollTopAccessory: () -> ScrollTopAccessory,
        @ViewBuilder fixedHeader: () -> FixedHeader,
        @ViewBuilder trailingFixedHeader: () -> TrailingFixedHeader,
        @ViewBuilder scrollHeader: () -> ScrollHeader,
        @ViewBuilder fixedRows: () -> FixedRows,
        @ViewBuilder trailingFixedRows: () -> TrailingFixedRows,
        @ViewBuilder scrollRows: () -> ScrollRows
    ) {
        self.fixedColumnWidth = fixedColumnWidth
        self.trailingFixedColumnWidth = trailingFixedColumnWidth
        self.isFixedColumnResizing = isFixedColumnResizing
        self.topAccessoryHeight = topAccessoryHeight
        self.headerHeight = headerHeight
        self.fixedTopAccessory = fixedTopAccessory()
        self.dividerHandle = dividerHandle()
        self.trailingFixedTopAccessory = trailingFixedTopAccessory()
        self.scrollTopAccessory = scrollTopAccessory()
        self.fixedHeader = fixedHeader()
        self.trailingFixedHeader = trailingFixedHeader()
        self.scrollHeader = scrollHeader()
        self.fixedRows = fixedRows()
        self.trailingFixedRows = trailingFixedRows()
        self.scrollRows = scrollRows()
        self.scrollSyncCoordinator = scrollSyncCoordinator
    }

    var body: some View {
        let _ = Self.instrumentBody(
            fixedColumnWidth: fixedColumnWidth,
            trailingFixedColumnWidth: trailingFixedColumnWidth,
            topAccessoryHeight: topAccessoryHeight,
            headerHeight: headerHeight
        )
        HStack(alignment: .top, spacing: 0) {
            fixedLeftPane
                .border(isDebugGridEnabled ? Color.red : Color.clear, width: 1)
            dividerHandle
            centerScrollablePane
                .border(isDebugGridEnabled ? Color.green : Color.clear, width: 1)
            if trailingFixedColumnWidth > 0 {
                trailingRightPane
                    .border(isDebugGridEnabled ? Color.blue : Color.clear, width: 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Superficie sólida del grid: el panel central era transparente y dejaba
        // ver el lienzo del módulo tras las celdas. Con una superficie propia (más
        // clara que el lienzo) el área de datos se lee como una tarjeta elevada.
        .background(appSecondarySystemBackgroundColor())
        .dynamicTypeSize(NotebookDynamicType.gridRange)
    }

    private static func instrumentBody(
        fixedColumnWidth: CGFloat,
        trailingFixedColumnWidth: CGFloat,
        topAccessoryHeight: CGFloat,
        headerHeight: CGFloat
    ) {
        NotebookDataGridPerformanceDebug.recordBody(
            fixedColumnWidth: fixedColumnWidth,
            trailingFixedColumnWidth: trailingFixedColumnWidth,
            topAccessoryHeight: topAccessoryHeight,
            headerHeight: headerHeight
        )
    }

    private var fixedLeftPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            fixedTopAccessory
                .frame(height: topAccessoryHeight, alignment: .topLeading)
            fixedHeader
                .frame(height: headerHeight, alignment: .topLeading)
            NotebookSyncedVerticalScrollView(id: "left", coordinator: scrollSyncCoordinator, showsIndicators: false) {
                fixedRows
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: fixedColumnWidth, alignment: .topLeading)
        .clipped()
        .background {
            if isFixedColumnResizing {
                fixedColumnBackground
            } else {
                Rectangle()
                    .fill(fixedColumnBackground)
                    .shadow(
                        color: fixedColumnShadowColor,
                        radius: fixedColumnShadowRadius,
                        x: 1,
                        y: 0
                    )
            }
        }
        .overlay(alignment: .trailing) {
            fixedColumnSeparator
        }
        .transaction { transaction in
            if isFixedColumnResizing {
                transaction.disablesAnimations = true
                transaction.animation = nil
            }
        }
        .zIndex(2)
    }

    private var centerScrollablePane: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                scrollTopAccessory
                    .frame(height: topAccessoryHeight, alignment: .topLeading)
                scrollHeader
                    .frame(height: headerHeight, alignment: .topLeading)
                NotebookSyncedVerticalScrollView(id: "center", coordinator: scrollSyncCoordinator, showsIndicators: true) {
                    scrollRows
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            // La tabla se estira al viewport: sin hueco blanco a la derecha
            // cuando las columnas no lo llenan; si son más anchas, scroll normal.
            .frame(minWidth: viewportWidth, alignment: .leading)
            .overlay(alignment: .trailing) {
                // Línea de cierre tras la última columna (si hay zona fija
                // derecha, ya la separa su propio borde).
                if trailingFixedColumnWidth <= 0 {
                    NotebookGridStyle.gridLine.frame(width: 1)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if abs(newWidth - viewportWidth) > 0.5 { viewportWidth = newWidth }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var trailingRightPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            trailingFixedTopAccessory
                .frame(height: topAccessoryHeight, alignment: .topLeading)
            trailingFixedHeader
                .frame(height: headerHeight, alignment: .topLeading)
            NotebookSyncedVerticalScrollView(id: "right", coordinator: scrollSyncCoordinator, showsIndicators: false) {
                trailingFixedRows
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: trailingFixedColumnWidth, alignment: .topLeading)
        .clipped()
        .background {
            Rectangle()
                .fill(fixedColumnBackground)
                .shadow(
                    color: fixedColumnShadowColor,
                    radius: fixedColumnShadowRadius,
                    x: -1,
                    y: 0
                )
        }
        .overlay(alignment: .leading) {
            fixedColumnSeparator
        }
        .zIndex(2)
    }

    /// Fondo sólido, sin material: bajo cientos de celdas el `.thinMaterial`
    /// no aporta profundidad real y vibra visualmente durante el scroll.
    private var fixedColumnBackground: Color {
        appSecondarySystemBackgroundColor()
    }

    private var fixedColumnSeparator: some View {
        NotebookGridStyle.gridLineStrong
            .frame(width: 1)
    }

    private var fixedColumnShadowColor: Color {
        #if os(macOS)
        return Color.black.opacity(0.035)
        #else
        return Color.black.opacity(0.08)
        #endif
    }

    private var fixedColumnShadowRadius: CGFloat {
        #if os(macOS)
        return 2
        #else
        return 4
        #endif
    }
}

private struct NotebookSyncedVerticalScrollView<Content: View>: View {
    let id: String
    let coordinator: NotebookScrollSyncCoordinator
    let showsIndicators: Bool
    let content: Content

    init(
        id: String,
        coordinator: NotebookScrollSyncCoordinator,
        showsIndicators: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.id = id
        self.coordinator = coordinator
        self.showsIndicators = showsIndicators
        self.content = content()
    }

    var body: some View {
        #if canImport(AppKit)
        NotebookSyncedVerticalNSScrollView(
            id: id,
            coordinator: coordinator,
            showsIndicators: showsIndicators,
            content: content
        )
        #elseif canImport(UIKit)
        NotebookSyncedVerticalUIScrollView(
            id: id,
            coordinator: coordinator,
            showsIndicators: showsIndicators,
            content: content
        )
        #else
        ScrollView(.vertical, showsIndicators: showsIndicators) {
            content
        }
        #endif
    }
}

#if canImport(UIKit)
private struct NotebookSyncedVerticalUIScrollView<Content: View>: UIViewRepresentable {
    let id: String
    let coordinator: NotebookScrollSyncCoordinator
    let showsIndicators: Bool
    let content: Content

    func makeCoordinator() -> Coordinator {
        Coordinator(id: id, coordinator: coordinator)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.showsVerticalScrollIndicator = showsIndicators
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.backgroundColor = .clear

        let hostingController = UIHostingController(rootView: content)
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        hostingController.view.backgroundColor = .clear
        scrollView.addSubview(hostingController.view)

        NSLayoutConstraint.activate([
            hostingController.view.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            hostingController.view.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            hostingController.view.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
        ])

        context.coordinator.hostingController = hostingController
        context.coordinator.scrollView = scrollView
        coordinator.register(id: id, scrollView: scrollView)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.hostingController?.rootView = content
        scrollView.showsVerticalScrollIndicator = showsIndicators
        let coordinator = coordinator
        guard !coordinator.isFullyMounted else { return }
        DispatchQueue.main.async { [weak scrollView] in
            guard let scrollView else { return }
            coordinator.noteViewport(offsetY: scrollView.contentOffset.y, height: scrollView.bounds.height)
        }
    }

    static func dismantleUIView(_ uiView: UIScrollView, coordinator: Coordinator) {
        coordinator.coordinator.unregister(id: coordinator.id)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let id: String
        let coordinator: NotebookScrollSyncCoordinator
        weak var scrollView: UIScrollView?
        var hostingController: UIHostingController<Content>?

        init(id: String, coordinator: NotebookScrollSyncCoordinator) {
            self.id = id
            self.coordinator = coordinator
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            coordinator.noteUserScrollActivity()
            coordinator.noteViewport(offsetY: scrollView.contentOffset.y, height: scrollView.bounds.height)
            coordinator.synchronizeScroll(from: id, offset: scrollView.contentOffset)
        }
    }
}
#endif

#if canImport(AppKit)
private struct NotebookSyncedVerticalNSScrollView<Content: View>: NSViewRepresentable {
    let id: String
    let coordinator: NotebookScrollSyncCoordinator
    let showsIndicators: Bool
    let content: Content

    func makeCoordinator() -> Coordinator {
        Coordinator(id: id, coordinator: coordinator)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = showsIndicators
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true

        let hostingView = NSHostingView(rootView: content)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = hostingView

        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            hostingView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor)
        ])

        context.coordinator.scrollView = scrollView
        context.coordinator.observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak coordinator = context.coordinator] _ in
            coordinator?.scrollViewDidScroll()
        }

        coordinator.register(id: id, scrollView: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        if let hostingView = scrollView.documentView as? NSHostingView<Content> {
            hostingView.rootView = content
        }
        let coordinator = coordinator
        guard !coordinator.isFullyMounted else { return }
        DispatchQueue.main.async { [weak scrollView] in
            guard let scrollView else { return }
            let bounds = scrollView.contentView.bounds
            coordinator.noteViewport(offsetY: bounds.origin.y, height: bounds.height)
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.coordinator.unregister(id: coordinator.id)
    }

    final class Coordinator {
        let id: String
        let coordinator: NotebookScrollSyncCoordinator
        weak var scrollView: NSScrollView?
        var observer: NSObjectProtocol?

        init(id: String, coordinator: NotebookScrollSyncCoordinator) {
            self.id = id
            self.coordinator = coordinator
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func scrollViewDidScroll() {
            guard let scrollView else { return }
            let origin = scrollView.contentView.bounds.origin
            let height = scrollView.contentView.bounds.height
            coordinator.noteUserScrollActivity()
            coordinator.noteViewport(offsetY: origin.y, height: height)
            coordinator.synchronizeScroll(from: id, offset: origin)
        }
    }
}
#endif
