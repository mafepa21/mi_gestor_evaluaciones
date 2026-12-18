import SwiftUI
import MiGestorKit

extension NotebookModuleView {
    /// Inicio del aviso de error al guardar asistencia desde el Cuaderno.
    static let attendanceSaveErrorPrefix = "No se pudo guardar la asistencia"

    /// Cabecera plana integrada: sin chip flotante (fill/borde/sombra/cápsula
    /// propios). La identidad de la columna es una barra de 3pt pegada al borde
    /// inferior, del ancho completo de la columna, que conecta visualmente la
    /// cabecera con sus celdas. Columnas de sistema no llevan barra: su
    /// identidad ya la da la fila de cabecera (`.thinMaterial` + hairline).
    func headerChip(
        title: String,
        subtitle: String,
        width: CGFloat,
        tint: Color,
        systemIcon: String? = nil,
        weightBadge: String? = nil,
        isSystemColumn: Bool = false,
        folderStyle: Bool = false,
        hasColumnColor: Bool = false,
        isHighlighted: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: NotebookGridStyle.Space.xs) {
            HStack(spacing: 5) {
                if let systemIcon {
                    Image(systemName: systemIcon)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isSystemColumn ? Color.secondary : tint)
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                }

                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isSystemColumn ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(title)
            }

            HStack(spacing: 5) {
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if let weightBadge, !weightBadge.isEmpty {
                    let excluded = weightBadge == "no cuenta"
                    Text(weightBadge)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(NotebookGridStyle.chipText)
                        .strikethrough(excluded)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(NotebookGridStyle.chipFill, in: Capsule())
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, NotebookGridStyle.Space.s)
        .padding(.top, NotebookGridStyle.Space.s)
        .padding(.bottom, NotebookGridStyle.Space.s + 3)
        .frame(width: width, alignment: .leading)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(minHeight: 52, alignment: .topLeading)
        .background(
            ZStack {
                if isHighlighted {
                    NotebookGridStyle.columnActiveWash
                } else if !isSystemColumn && (hasColumnColor || folderStyle) {
                    tint.opacity(0.06)
                }
            }
        )
        .overlay(alignment: .bottom) {
            if !isSystemColumn {
                // Columna activa → barra de acento (la identidad de "resaltada"
                // vive aquí, no en un flood de azul sobre las celdas). Con color
                // propio → tinte de la columna; en reposo → hairline neutro.
                Rectangle()
                    .fill(isHighlighted
                          ? Color.accentColor
                          : ((hasColumnColor || folderStyle) ? tint.opacity(0.9) : NotebookGridStyle.gridLineStrong))
                    .frame(height: 3)
            }
        }
    }

    func headerChip(for segment: NotebookDisplaySegment, data: NotebookUiStateData) -> some View {
        switch segment {
        case .fixed(let fixed):
            if fixed == .name {
                // Mismo tratamiento plano que `headerChip`: sin fill/sombra/borde
                // propios (antes tenía su propia caja, inconsistente con el resto
                // de cabeceras del sistema tras el rediseño de PR3).
                let chip = HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Image(systemName: "person.fill")
                                .notebookFont(size: 11, weight: .semibold)
                                .foregroundStyle(Color.secondary)
                                .accessibilityHidden(true)

                            Text(fixed.title)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }

                        Text(fixed.subtitle)
                            .font(NotebookGridStyle.columnMeta)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    
                    Spacer(minLength: 4)
                    
                    Menu {
                        Button {
                            groupByWorkGroupMode = "none"
                        } label: {
                            HStack {
                                Label("Orden alfabético (sin agrupar)", systemImage: "textformat.abc")
                                Spacer()
                                if groupByWorkGroupMode == "none" {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }

                        Button {
                            groupByWorkGroupMode = "general"
                        } label: {
                            HStack {
                                Label("Ordenar por grupos de trabajo", systemImage: "person.2.fill")
                                Spacer()
                                if groupByWorkGroupMode == "general" {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }

                        if !classSituations.isEmpty {
                            Divider()
                            ForEach(classSituations, id: \.id) { situation in
                                Button {
                                    groupByWorkGroupMode = "situation_\(situation.id)"
                                } label: {
                                    HStack {
                                        Label("Grupos de SA: \(situation.title)", systemImage: "folder.fill")
                                        Spacer()
                                        if groupByWorkGroupMode == "situation_\(situation.id)" {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: groupByWorkGroup ? "person.2.fill" : "person.2")
                            .notebookFont(size: 13, weight: .bold)
                            .foregroundStyle(groupByWorkGroup ? NotebookStyle.primaryTint : .secondary)
                            .padding(6)
                            .background(Color.secondary.opacity(groupByWorkGroup ? 0.15 : 0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("Seleccionar modo de agrupación")
                    .accessibilityLabel("Modo de agrupación")
                    .accessibilityValue(groupByWorkGroup ? "Agrupado por grupo de trabajo" : "Sin agrupar")
                }
                .padding(.leading, 8)
                .padding(.trailing, 6)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .frame(width: resolvedFixedWidth(for: fixed), alignment: .leading)
                .frame(minHeight: 52, alignment: .topLeading)

                return AnyView(chip)
            }
            
            let chip = headerChip(
                title: fixed.title,
                subtitle: fixed.subtitle,
                width: resolvedFixedWidth(for: fixed),
                tint: tint(for: fixed),
                systemIcon: fixedColumnSystemIcon(for: fixed),
                isSystemColumn: true
            )
            if fixed == .average {
                // La cabecera de Media es la única que abre un editor al
                // tocarla; sin un icono propio se veía idéntica a "Asistencia"
                // o "Seguimiento" y nadie descubría que era interactiva. El
                // subtítulo deja de ser un "Promedio" estático y refleja
                // cuántas columnas cuentan hoy, como recuerdo de que el peso
                // se configura aquí.
                let averageColumnCount = data.sheet.columns.filter(\.countsTowardAverage).count
                let averageSubtitle = averageColumnCount > 0
                    ? "Ponderada · \(averageColumnCount) col."
                    : "Sin columnas"
                return AnyView(
                    Button {
                        isAverageConfigurationPresented = true
                    } label: {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Image(systemName: "chart.xyaxis.line")
                                        .notebookFont(size: 11, weight: .semibold)
                                        .foregroundStyle(NotebookStyle.primaryTint)
                                        .accessibilityHidden(true)

                                    Text(fixed.title)
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                                Text(averageSubtitle)
                                    .font(NotebookGridStyle.columnMeta)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "slider.horizontal.3")
                                .notebookFont(size: 11, weight: .bold)
                                .foregroundStyle(NotebookStyle.primaryTint)
                                .padding(6)
                                .background(NotebookStyle.primaryTint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        .frame(width: resolvedFixedWidth(for: fixed), alignment: .leading)
                        .frame(minHeight: 52, alignment: .topLeading)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(NotebookStyle.primaryTint.opacity(0.9))
                                .frame(height: 3)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Configurar media")
                    .accessibilityValue(averageSubtitle)
                    .help("Configurar cómo se calcula la media: \(averageSubtitle)")
                )
            }
            return AnyView(chip)
        case .column(let column):
            return AnyView(
                NotebookResizableHeader(
                    width: resolvedColumnWidth(for: column),
                    minWidth: 80,
                    maxWidth: 400
                ) { finalWidth in
                    updateColumnWidth(column, width: finalWidth)
                } content: {
                    headerChip(
                        title: column.title,
                        subtitle: columnTypeMeta(for: column),
                        width: resolvedColumnWidth(for: column),
                        tint: displayTint(for: column),
                        systemIcon: columnSystemIcon(for: column),
                        weightBadge: columnWeightBadge(for: column),
                        folderStyle: column.categoryId != nil,
                        hasColumnColor: hasCustomColumnColor(column),
                        isHighlighted: isColumnHighlighted(column)
                    )
                }
                .onTapGesture {
                    selectedColumnId = column.id
                    inspectorSelection = nil
                    focusedCellId = nil
                    activeChoiceCellId = nil
                }
                .contextMenu {
                    columnContextMenu(column, data: data)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(columnHeaderAccessibilityLabel(for: column))
                .accessibilityAddTraits(isColumnHighlighted(column) ? [.isHeader, .isButton, .isSelected] : [.isHeader, .isButton])
                .accessibilityHint("Selecciona la columna. Mantén pulsado para más opciones.")
                .accessibilityAction {
                    selectedColumnId = column.id
                    inspectorSelection = nil
                    focusedCellId = nil
                    activeChoiceCellId = nil
                }
            )
        case .collapsedCategory(let category, let columns):
            return AnyView(
                Button {
                    setCategoryCollapsed(category, collapsed: false)
                } label: {
                    collapsedCategoryHeader(
                        category: category,
                        columns: columns,
                        width: segmentWidth(segment)
                    )
                }
                .buttonStyle(NotebookCategoryHeaderButtonStyle())
                .contextMenu {
                    categoryContextMenu(category, data: data)
                }
            )
        }
    }

    func collapsedCategoryHeader(
        category: NotebookColumnCategory,
        columns: [NotebookColumnDefinition],
        width: CGFloat
    ) -> some View {
        let categoryTint = tint(for: category)
        let isEmpty = categoryVisibleColumnCount(columns) == 0 && categoryHiddenColumnCount(columns) == 0
        let countText = categoryColumnCountText(columns)

        // Mismo tratamiento plano que `headerChip`: sin fill/sombra/borde propios,
        // ocupa el mismo slot de la fila de cabecera. La barra inferior en el
        // tinte de la categoría sustituye al color repartido por icono/texto.
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: isEmpty ? "folder" : "chevron.right")
                    .notebookFont(size: 11, weight: .bold)
                    .foregroundStyle(categoryTint)
                    .accessibilityHidden(true)

                Text(category.name)
                    .font(NotebookGridStyle.columnTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Text(isEmpty ? "Vacía" : "\(countText) · colapsada")
                .font(NotebookGridStyle.columnMeta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(width: width, alignment: .leading)
        .frame(minHeight: 52, alignment: .topLeading)
        .background(categoryTint.opacity(0.08))
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if !isEmpty {
                Rectangle()
                    .fill(categoryTint.opacity(0.9))
                    .frame(height: 3)
            }
        }
        .help("\(categoryAccessibilityState(isCollapsed: true, columns: columns)). Haz clic para abrir.")
        .accessibilityLabel("\(category.name). \(categoryAccessibilityState(isCollapsed: true, columns: columns)). Haz clic para abrir.")
    }

    func tint(for fixed: NotebookFixedColumn) -> Color {
        switch fixed {
        case .photo, .name, .group:
            return .secondary
        case .followUp:
            return NotebookStyle.successTint
        case .attendance:
            return NotebookStyle.warningTint
        case .average:
            return NotebookStyle.primaryTint
        }
    }

    func typeBadge(for column: NotebookColumnDefinition) -> String {
        switch column.type {
        case .numeric:
            return column.evaluationId == nil ? "NT" : "EV"
        case .rubric:
            return "RB"
        case .calculated:
            return "CF"
        case .attendance:
            return "AS"
        case .text:
            return isNotebookAICommentColumn(column) ? "AI" : "TX"
        case .check:
            return "OK"
        case .ordinal:
            return "OR"
        case .icon:
            return "IC"
        default:
            return "CL"
        }
    }

    func fixedColumnSystemIcon(for fixed: NotebookFixedColumn) -> String? {
        switch fixed {
        case .photo: return "camera.fill"
        case .name: return "person.fill"
        case .group: return "person.3.sequence.fill"
        case .followUp: return "flag.fill"
        case .attendance: return "calendar.badge.clock"
        case .average: return "chart.xyaxis.line"
        }
    }

    func columnSystemIcon(for column: NotebookColumnDefinition) -> String {
        if let customIcon = column.iconName?.trimmingCharacters(in: .whitespacesAndNewlines), !customIcon.isEmpty {
            return customIcon
        }
        if column.inputKind.isStructuredInstrument {
            switch column.inputKind {
            case .structuredChecklist:
                return "checklist"
            case .structuredObservation:
                return "list.bullet.clipboard"
            case .structuredForm:
                return "square.and.pencil"
            case .structuredQuiz:
                return "questionmark.app"
            default:
                return "doc.text"
            }
        }
        if column.instrumentKind == .physicalTest || column.categoryKind == .physicalEducation {
            switch column.scaleKind {
            case .time:
                return "stopwatch"
            case .distance:
                return "ruler"
            case .repetitions:
                return "arrow.triangle.2.circlepath"
            default:
                return "figure.run"
            }
        }
        switch column.instrumentKind {
        case .writtenTest:
            return "doc.text.fill"
        case .rubric:
            return "sparkles"
        case .checklist:
            return "checklist"
        case .systematicObservation, .observationScale, .freeObservation:
            return "eye.fill"
        case .selfAssessment:
            return "person.crop.circle.badge.checkmark"
        case .peerAssessment:
            return "person.2.circle"
        case .finalProduct:
            return "shippingbox.fill"
        case .presentation:
            return "person.wave.2.fill"
        case .task, .dailyWork, .practice:
            return "pencil.and.outline"
        case .learningSituation:
            return "book.closed.fill"
        case .participation, .attitude, .behaviour:
            return "hand.thumbsup.fill"
        case .progress:
            return "chart.line.uptrend.xyaxis"
        case .material:
            return "backpack.fill"
        case .incident:
            return "exclamationmark.triangle.fill"
        case .adaptation, .reinforcement, .recovery:
            return "arrow.clockwise.circle.fill"
        case .bonus:
            return "star.fill"
        case .penalty:
            return "minus.circle.fill"
        case .attachment, .multimediaEvidence:
            return "paperclip"
        case .privateComment:
            return isNotebookAICommentColumn(column) ? "apple.intelligence" : "bubble.left.fill"
        case .familyCommunication:
            return "envelope.fill"
        case .custom:
            break
        default:
            break
        }
        switch column.type {
        case .rubric:
            return "sparkles"
        case .calculated:
            return "function"
        case .attendance:
            return "calendar.badge.clock"
        case .check:
            return "checkmark.square"
        case .text:
            return isNotebookAICommentColumn(column) ? "apple.intelligence" : "text.alignleft"
        case .numeric:
            return column.evaluationId != nil ? "chart.bar.doc.horizontal" : "number"
        default:
            return "doc.text"
        }
    }

    func columnTypeMeta(for column: NotebookColumnDefinition) -> String {
        if column.inputKind.isStructuredInstrument {
            switch column.inputKind {
            case .structuredChecklist:
                return "Checklist"
            case .structuredObservation:
                return "Observación"
            case .structuredForm:
                return "Formulario"
            case .structuredQuiz:
                return "Quiz"
            default:
                return "Columna"
            }
        } else {
            switch column.type {
            case .numeric:
                if column.instrumentKind == .physicalTest {
                    switch column.scaleKind {
                    case .time:
                        return "Tiempo"
                    case .distance:
                        return "Distancia"
                    case .repetitions:
                        return "Repeticiones"
                    case .tenPoint:
                        return "Baremo"
                    default:
                        return "Nota"
                    }
                } else if column.evaluationId != nil {
                    return "Evaluación"
                } else {
                    return "Nota"
                }
            case .rubric:
                return "Rúbrica"
            case .check:
                return "Control"
            case .ordinal:
                return "Nivel"
            case .text:
                return isNotebookAICommentColumn(column) ? "Síntesis IA" : "Anotación"
            case .calculated:
                return "Fórmula"
            case .attendance:
                return "Asistencia"
            default:
                return "Columna"
            }
        }
    }

    func columnHeaderMeta(for column: NotebookColumnDefinition) -> String {
        let typeText = columnTypeMeta(for: column)
        guard let weightBadge = columnWeightBadge(for: column) else { return typeText }
        return "\(typeText) · \(weightBadge)"
    }

    /// Hace visible en la cabecera lo que hasta ahora solo se veía abriendo
    /// "Configurar media": si la columna pesa distinto de ×1 o si está
    /// excluida del cálculo. Sin esto, una columna excluida era indistinguible
    /// de una que cuenta ×3 con solo mirar la rejilla.
    /// Lectura de VoiceOver de una cabecera: "Salto, Numérica, peso 20 %".
    func columnHeaderAccessibilityLabel(for column: NotebookColumnDefinition) -> String {
        var parts = [column.title, columnTypeMeta(for: column)]
        if let weight = columnWeightBadge(for: column) {
            parts.append(weight == "no cuenta" ? "no cuenta en la media" : "peso \(weight)")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    func columnWeightBadge(for column: NotebookColumnDefinition) -> String? {
        // El peso es el % que se guarda en «Editar media»: se muestra tal cual.
        guard column.countsTowardAverage, column.weight > 0 else {
            return "no cuenta"
        }
        let rounded = (column.weight * 10).rounded() / 10
        return rounded.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(rounded))%"
            : "\(String(format: "%.1f", rounded).replacingOccurrences(of: ".", with: ","))%"
    }

    func displayTint(for column: NotebookColumnDefinition) -> Color {
        hasCustomColumnColor(column) ? Color(hex: column.colorHex ?? "") : tint(for: column)
    }

    func hasCustomColumnColor(_ column: NotebookColumnDefinition) -> Bool {
        guard let rawHex = column.colorHex?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHex.isEmpty else {
            return false
        }
        let normalized = rawHex.replacingOccurrences(of: "#", with: "").uppercased()
        return normalized != "FFFFFF" && normalized != "FFFFFFFF"
    }

    /// La columna está resaltada (menú de columna abierto o selección con foco en
    /// el inspector): mismo criterio que usa la cabecera (`headerChip(for:)`).
    func isColumnHighlighted(_ column: NotebookColumnDefinition) -> Bool {
        if selectedColumnId == column.id || highlightedColumnId == column.id { return true }
        // Solo se resalta por categoría cuando hay una categoría resaltada activa:
        // comparar dos `Optional` directamente daría `nil == nil == true`, marcando
        // como resaltada toda columna sin categoría en reposo (inunda el grid).
        guard let highlightedCategoryId else { return false }
        return highlightedCategoryId == column.categoryId
    }

    /// Fondo de celda: wash de color de columna o de columna resaltada cuando aplica
    /// (la zebra es de la fila). La selección **no**
    /// se pinta aquí: la dibuja la celda editable interior como un chip elevado
    /// (superficie + sombra + anillo), para que se lea sobre un fondo limpio sin
    /// doble tinte de acento.
    func notebookColumnCellFill(for column: NotebookColumnDefinition, rowIndex: Int) -> Color {
        if isColumnHighlighted(column) {
            return NotebookGridStyle.columnActiveWash
        }
        if hasCustomColumnColor(column) {
            return displayTint(for: column).opacity(0.035)
        }
        // La zebra la pinta la fila entera; la celda no la repite.
        return Color.clear
    }

    @MainActor
    @ViewBuilder
    func rowCell(
        for segment: NotebookDisplaySegment,
        item: NotebookTableRow,
        data: NotebookUiStateData,
        rowIndex: Int,
        allRows: [NotebookTableRow],
        navigableSegments: [NotebookDisplaySegment]
    ) -> some View {
        switch segment {
        case .fixed(let fixed):
            fixedRowCell(for: fixed, item: item, data: data)
        case .column(let column):
            columnRowCell(
                column: column,
                item: item,
                data: data,
                rowIndex: rowIndex,
                allRows: allRows,
                navigableSegments: navigableSegments
            )
        case .collapsedCategory(let category, let columns):
            collapsedCategoryRowCell(category: category, columns: columns, segment: segment, item: item, data: data)
        }
    }

    @MainActor
    @ViewBuilder
    private func columnRowCell(
        column: NotebookColumnDefinition,
        item: NotebookTableRow,
        data: NotebookUiStateData,
        rowIndex: Int,
        allRows: [NotebookTableRow],
        navigableSegments: [NotebookDisplaySegment]
    ) -> some View {
        if let pair = gridNavigationContext.physicalPairsByScoreId[column.id] {
            physicalTestRowCell(pair: pair, column: column, item: item, data: data, rowIndex: rowIndex)
        } else {
            editableColumnRowCell(
                column: column,
                item: item,
                data: data,
                rowIndex: rowIndex,
                allRows: allRows,
                navigableSegments: navigableSegments
            )
        }
    }

    @MainActor
    private func editableColumnRowCell(
        column: NotebookColumnDefinition,
        item: NotebookTableRow,
        data: NotebookUiStateData,
        rowIndex: Int,
        allRows: [NotebookTableRow],
        navigableSegments: [NotebookDisplaySegment]
    ) -> some View {
        let isCellSelected = inspectorSelection == NotebookInspectorSelection(studentId: item.student.id, columnId: column.id)
        let isInGradeRange = gridNavigationContext.isInsideGradeRange(columnId: column.id, rowIndex: rowIndex)
        let formulaCellDisplay = formulaDisplay(for: item, column: column, data: data)
        let displaySnapshot = cellDisplaySnapshot(for: item, column: column, formulaDisplay: formulaCellDisplay)
        let cellActions = notebookCellActions()
        let cellFill = isInGradeRange && !isCellSelected
            ? Color.accentColor.opacity(0.12)
            : notebookColumnCellFill(for: column, rowIndex: rowIndex)
        return NotebookEditableTableCell(
            displaySnapshot: displaySnapshot,
            actions: cellActions,
            item: item,
            column: column,
            classId: data.sheet.classId,
            width: resolvedColumnWidth(for: column),
            tint: displayTint(for: column),
            categoryTint: column.categoryId.flatMap { gridNavigationContext.categoryTintById[$0] },
            hasColumnColor: hasCustomColumnColor(column),
            focusedCellId: $focusedCellId,
            isFocused: focusedCellId == cellFocusId(studentId: item.student.id, columnId: column.id),
            activeChoiceCellId: $activeChoiceCellId,
            navigationDirection: navigationDirection,
            formulaDisplay: formulaCellDisplay,
            isSelected: isCellSelected,
            isAttendanceQuickMode: isAttendanceQuickMode,
            reloadToken: rowReloadRevisions[item.student.id, default: 0]
                &+ cellReloadRevisions[cellFocusId(studentId: item.student.id, columnId: column.id), default: 0],
            onSelect: {
                selectedColumnId = nil
                let newCellId = cellFocusId(studentId: item.student.id, columnId: column.id)
                #if os(macOS)
                if let captureId = keyboardCaptureCellId, captureId != newCellId {
                    commitKeyboardCaptureInPlace()
                }
                #endif
                let sameColumn = (selectedCellRange?.columnId ?? inspectorSelection?.columnId) == column.id
                if notebookShiftClickIsDown(),
                   sameColumn,
                   let anchorId = selectedCellRange?.anchorStudentId ?? inspectorSelection?.studentId {
                    selectedCellRange = NotebookCellRange(
                        columnId: column.id,
                        anchorStudentId: anchorId,
                        endStudentId: item.student.id
                    )
                    inspectorSelection = NotebookInspectorSelection(studentId: anchorId, columnId: column.id)
                } else {
                    inspectorSelection = NotebookInspectorSelection(studentId: item.student.id, columnId: column.id)
                    selectedCellRange = NotebookCellRange(
                        columnId: column.id,
                        anchorStudentId: item.student.id,
                        endStudentId: item.student.id
                    )
                }
                if focusedCellId == nil && activeChoiceCellId == nil && !isInspectorPresented {
                    focusMode = .normal
                }
                #if os(macOS)
                if notebookColumnAcceptsGradeKeyboard(column),
                   focusedCellId != newCellId {
                    notebookGridKeyboardFocused = true
                }
                #endif
            },
            onPrepareUndo: { previousValue, previousDisplayLabel in
                recordCellUndo(
                    studentId: item.student.id,
                    column: column,
                    previousValue: previousValue,
                    previousDisplayLabel: previousDisplayLabel
                )
            },
            onOpenFormula: {
                focusMode = .editing
                presentFormulaEditor(for: column)
            },
            onOpenRubricIndividual: {
                focusMode = .editing
                openRubricIndividual(column: column, item: item)
            },
            onOpenRubricBulk: {
                focusMode = .editing
                openRubricBulk(column: column, data: data)
            },
            onOpenStructuredInstrument: {
                focusMode = .editing
                structuredInstrumentRequest = StructuredInstrumentEvaluationRequest(
                    id: "\(data.sheet.classId)-\(item.student.id)-\(column.id)",
                    classId: data.sheet.classId,
                    studentId: item.student.id,
                    studentName: "\(item.student.firstName) \(item.student.lastName)",
                    columnId: column.id,
                    title: column.title
                )
            },
            onGenerateSummary: {
                inspectorSelection = NotebookInspectorSelection(studentId: item.student.id, columnId: column.id)
                focusMode = .reviewing
                notebookSummarySheetRequest = NotebookSummarySheetRequest(targetColumnId: column.id)
            },
            onNavigate: { direction in
                navigateCell(
                    from: item.student.id,
                    column: column,
                    direction: direction,
                    rows: gridNavigationContext.rows,
                    segments: gridNavigationContext.segments
                )
            },
            onCellSaved: {
                reloadNotebookCell(item.student.id, columnId: column.id)
            },
            onAttendanceSaved: {
                scheduleNotebookSignalsRefresh()
            }
        )
            .frame(width: resolvedColumnWidth(for: column), height: notebookGridRowHeight)
            .background { cellFill }
            .contextMenu {
                Button("Abrir inspector") {
                    selectedColumnId = nil
                    inspectorSelection = NotebookInspectorSelection(studentId: item.student.id, columnId: column.id)
                    isInspectorPresented = true
                    focusMode = .reviewing
                }

                if column.type == .calculated {
                    Button("Editar fórmula…") {
                        focusMode = .editing
                        presentFormulaEditor(for: column)
                    }
                }

                if column.inputKind.isStructuredInstrument {
                    Button("Evaluar grupo…") {
                        focusMode = .editing
                        openStructuredBulk(column: column, data: data)
                    }
                }

                Divider()
                if let anchor = inspectorSelection,
                   anchor.columnId == column.id,
                   anchor.studentId != item.student.id {
                    Button("Seleccionar hasta aquí", systemImage: "arrow.up.and.down.text.horizontal") {
                        selectedCellRange = NotebookCellRange(
                            columnId: column.id,
                            anchorStudentId: anchor.studentId,
                            endStudentId: item.student.id
                        )
                    }
                }
                Button("Copiar", systemImage: "doc.on.doc") {
                    selectCellForClipboard(studentId: item.student.id, column: column)
                    copySelectedCell(data: data)
                }
                Button("Pegar", systemImage: "clipboard") {
                    selectCellForClipboard(studentId: item.student.id, column: column)
                    pasteIntoSelectedCell(data: data)
                }
                if isToolbarEditableCellColumn(column) || column.type == .rubric {
                    Button("Borrar", systemImage: "eraser", role: .destructive) {
                        selectCellForClipboard(studentId: item.student.id, column: column)
                        clearSelectedCell(data: data)
                    }
                }
                Divider()

                if column.type == .rubric {
                    Button("Evaluar alumno…") {
                        focusMode = .editing
                        openRubricIndividual(column: column, item: item)
                    }
                    Button("Evaluar grupo…") {
                        focusMode = .editing
                        openRubricBulk(column: column, data: data)
                    }
                }

                if isNotebookIndividualSummaryColumn(column) {
                    Button(summaryActionTitle(for: column, data: data)) {
                        selectedColumnId = nil
                        inspectorSelection = NotebookInspectorSelection(studentId: item.student.id, columnId: column.id)
                        focusMode = .reviewing
                        notebookSummarySheetRequest = NotebookSummarySheetRequest(targetColumnId: column.id)
                    }
                }

                Divider()

                Button {
                    openCellStampPicker(for: item, column: column)
                } label: {
                    Label("Sellos formativos e icono…", systemImage: "seal.fill")
                }

                Menu {
                    ForEach(NotebookCellStampCatalog.quickStamps) { stamp in
                        Button {
                            applyQuickStamp(stamp, for: item, column: column)
                        } label: {
                            Label(stamp.title, systemImage: stamp.symbol)
                        }
                    }

                    if hasStampOrIcon(item: item, column: column) {
                        Divider()
                        Button(role: .destructive) {
                            removeStamp(for: item, column: column)
                        } label: {
                            Label("Quitar sello", systemImage: "trash")
                        }
                    }
                } label: {
                    Label("Sellos rápidos", systemImage: "sparkles")
                }
            }
    }

    @MainActor
    private func collapsedCategoryRowCell(
        category: NotebookColumnCategory,
        columns: [NotebookColumnDefinition],
        segment: NotebookDisplaySegment,
        item: NotebookTableRow,
        data: NotebookUiStateData
    ) -> some View {
        let visibleColumns = columns.filter(\.isVisibleInGrid)
        let filled = filledCellCount(item, columns: visibleColumns)
        let total = visibleColumns.count
        let categoryTint = tint(for: category)
        // En el Resumen, un bloque plegado enseña su media (no «2/3»).
        let blockResult = NotebookEvaluation.shared.blockIdFromCategoryId(categoryId: category.id).flatMap { blockId in
            item.row.evaluationExplanation?.blocks.first { $0.tabId == blockId }
        }
        let blockText: String? = blockResult.map { result in
            result.average.map { IosFormatting.decimal(from: $0.doubleValue) } ?? "Sin notas"
        }

        return Button {
                setCategoryCollapsed(category, collapsed: false)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.stack")
                        .notebookFont(size: 10, weight: .semibold)
                        .foregroundStyle(categoryTint.opacity(0.82))
                        .accessibilityHidden(true)

                    Text(blockText ?? (total == 0 ? "Vacía" : "\(filled)/\(total)"))
                        .notebookFont(size: 12, weight: .bold, design: .rounded)
                        .foregroundStyle(total == 0 ? .secondary : .primary)
                        .monospacedDigit()
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
                    .padding(.horizontal, 12)
                    .frame(width: segmentWidth(segment), height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(categoryTint.opacity(0.055))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(categoryTint.opacity(0.12), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(NotebookCategoryHeaderButtonStyle())
            .frame(width: segmentWidth(segment), height: notebookGridRowHeight)
            .contextMenu {
                categoryContextMenu(category, data: data)
            }
            .help(blockText.map { "Media del bloque: \($0)." } ?? (total == 0 ? "Categoría vacía." : "Resumen de categoría colapsada: \(filled) de \(total) columnas con datos."))
            .accessibilityLabel(
                blockText == nil
                    ? "\(category.name), \(item.student.fullName), categoría colapsada"
                    : "\(category.name), \(item.student.fullName), media del bloque"
            )
            .accessibilityValue(blockText ?? (total == 0 ? "Vacía" : "\(filled) de \(total) columnas con datos"))
            .accessibilityHint("Toca para desplegar")
            .accessibilityActions {
                if let blockId = NotebookEvaluation.shared.blockIdFromCategoryId(categoryId: category.id) {
                    Button("Abrir el bloque") { selectNotebookTab(blockId) }
                }
            }
    }

    @MainActor
    func cellDisplaySnapshot(
        for item: NotebookTableRow,
        column: NotebookColumnDefinition,
        formulaDisplay: NotebookFormulaCellDisplay?
    ) -> NotebookCellDisplaySnapshot {
        let annotation = persistedAnnotation(for: item, columnId: column.id)
        let stampIcon = annotation.icon
        let hasNote = !(annotation.note?.isEmpty ?? true)
        let attachmentCount = annotation.attachmentCount
        let peerBreakdown = webPeerBreakdownsByColumn[column.id]?[item.student.id]
        let peerWarning = peerBreakdown?.incompleteCellBadge
        let peerTooltip = peerBreakdown?.incompleteCellTooltip

        // Instrumento estructurado (rejilla 1-4, formulario, quiz, checklist):
        // la nota cruda vive en `persistedGrades` (`1-4` o `0-10`) y el progreso ("Completo", "3/5")
        // en `displayValue`. `NotebookStructuredGrade` la transpone una única vez a base 10.
        if column.inputKind.isStructuredInstrument {
            return NotebookCellDisplaySnapshot(
                numericText: persistedRawNumericText(for: item, columnId: column.id)
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                text: persistedStructuredText(for: item, column: column),
                stampIcon: stampIcon,
                hasNote: hasNote,
                attachmentCount: attachmentCount,
                peerCoverageWarning: peerWarning,
                peerCoverageTooltip: peerTooltip
            )
        }

        switch column.type {
        case .numeric:
            return NotebookCellDisplaySnapshot(
                numericText: displayValue(for: item, column: column)
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                stampIcon: stampIcon,
                hasNote: hasNote,
                attachmentCount: attachmentCount
            )
        case .check:
            return NotebookCellDisplaySnapshot(
                checkValue: displayValue(for: item, column: column) == "Sí",
                stampIcon: stampIcon,
                hasNote: hasNote,
                attachmentCount: attachmentCount
            )
        case .calculated:
            return NotebookCellDisplaySnapshot(
                calculatedText: formulaDisplay?.text ?? displayValue(for: item, column: column),
                stampIcon: stampIcon,
                hasNote: hasNote,
                attachmentCount: attachmentCount
            )
        case .rubric:
            return NotebookCellDisplaySnapshot(
                rubricText: displayValue(for: item, column: column)
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                stampIcon: stampIcon,
                hasNote: hasNote,
                attachmentCount: attachmentCount
            )
        case .attendance:
            return NotebookCellDisplaySnapshot(
                text: displayValue(for: item, column: column),
                stampIcon: stampIcon,
                hasNote: hasNote,
                attachmentCount: attachmentCount
            )
        default:
            let val = displayValue(for: item, column: column)
            let persistedCell = item.lookup.cellsByColumnId[column.id]
            return NotebookCellDisplaySnapshot(
                text: !val.isEmpty ? val : (persistedCell?.textValue ?? persistedCell?.displayValue ?? ""),
                stampIcon: stampIcon,
                hasNote: hasNote,
                attachmentCount: attachmentCount
            )
        }
    }

    @MainActor
    func notebookCellActions() -> NotebookCellActions {
        NotebookCellActions(
            flushPendingColumnGradeSave: { studentId, columnId in
                bridge.flushPendingColumnGradeSave(studentId: studentId, columnId: columnId)
            },
            saveColumnGrade: { studentId, column, value in
                bridge.saveColumnGrade(studentId: studentId, column: column, value: value)
            },
            saveColumnGradeDebounced: { studentId, column, value in
                bridge.saveColumnGradeDebounced(studentId: studentId, column: column, value: value)
            },
            resolvePhysicalScore: { student, classId, columnId, rawValue in
                await bridge.resolvePhysicalNotebookScore(
                    classId: classId,
                    student: student,
                    columnId: columnId,
                    rawValue: rawValue
                )
            },
            saveAttendance: { studentId, classId, date, status in
                do {
                    try await bridge.saveAttendance(
                        studentId: studentId,
                        classId: classId,
                        on: date,
                        status: status
                    )
                    // Si el reintento sale bien, se quita el aviso de error.
                    if bridge.status.hasPrefix(NotebookModuleView.attendanceSaveErrorPrefix) {
                        bridge.status = ""
                    }
                    return true
                } catch {
                    bridge.status = "\(NotebookModuleView.attendanceSaveErrorPrefix). Pulsa otra vez para reintentar."
                    return false
                }
            },
            showWarning: { message in
                showToast(message, style: .warning)
            }
        )
    }

    func categoryFolderHeader(category: NotebookColumnCategory, data: NotebookUiStateData, width: CGFloat) -> some View {
        let categoryTint = tint(for: category)
        let allColumns = self.columns(in: category, data: data, includeHidden: true)
        let countText = categoryColumnCountText(allColumns)
        let statusText = categoryHiddenColumnCount(allColumns) > 0 ? "expandida · con ocultas" : "expandida"
        return Button {
            setCategoryCollapsed(category, collapsed: true)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(categoryTint)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)

                Text(category.name)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(countText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)

                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                Image(systemName: "chevron.down")
                    .notebookFont(size: 11, weight: .bold)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(width: width, height: 32, alignment: .leading)
            .contentShape(Rectangle())
            .background(
                Capsule(style: .continuous)
                    .fill(categoryTint.opacity(0.10))
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(categoryTint.opacity(0.24), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(NotebookCategoryHeaderButtonStyle())
        .contextMenu {
            categoryContextMenu(category, data: bridge.notebookState as? NotebookUiStateData)
        }
        .help("\(categoryAccessibilityState(isCollapsed: false, columns: allColumns)). Haz clic para cerrar.")
        .accessibilityLabel("\(category.name). \(categoryAccessibilityState(isCollapsed: false, columns: allColumns)). Haz clic para cerrar.")
    }

    func categoryVisibleColumnCount(_ columns: [NotebookColumnDefinition]) -> Int {
        columns.filter(\.isVisibleInGrid).count
    }

    func categoryHiddenColumnCount(_ columns: [NotebookColumnDefinition]) -> Int {
        columns.filter(\.isTemporarilyHidden).count
    }

    func categoryColumnCountText(_ columns: [NotebookColumnDefinition]) -> String {
        let visibleCount = categoryVisibleColumnCount(columns)
        let hiddenCount = categoryHiddenColumnCount(columns)

        if visibleCount == 0 && hiddenCount == 0 {
            return "0"
        }

        if hiddenCount > 0 {
            let visibleText = visibleCount == 1 ? "1 visible" : "\(visibleCount) visibles"
            let hiddenText = hiddenCount == 1 ? "1 oculta" : "\(hiddenCount) ocultas"
            return "\(visibleText) · \(hiddenText)"
        }

        return visibleCount == 1 ? "1 columna" : "\(visibleCount) columnas"
    }

    func categoryAccessibilityState(isCollapsed: Bool, columns: [NotebookColumnDefinition]) -> String {
        let visibleCount = categoryVisibleColumnCount(columns)
        let hiddenCount = categoryHiddenColumnCount(columns)

        if visibleCount == 0 && hiddenCount == 0 {
            return "Categoría vacía"
        }

        let state = isCollapsed ? "Categoría colapsada" : "Categoría expandida"
        if hiddenCount > 0 {
            return "\(state), \(categoryColumnCountText(columns))"
        }
        return "\(state), \(categoryColumnCountText(columns))"
    }

    @ViewBuilder
    func columnContextMenu(_ column: NotebookColumnDefinition, data: NotebookUiStateData) -> some View {
        Button {
            columnStatisticsRequest = NotebookColumnStatisticsRequest(column: column)
        } label: {
            Label("Estadísticas de la columna…", systemImage: "chart.bar.xaxis")
        }

        Divider()

        Button("Renombrar") {
            editingColumnId = column.id
            columnDraft = column.title
            isRenameColumnAlertPresented = true
        }
        Button("Duplicar estructura") {
            duplicateColumnStructure(column)
        }
        Button(column.isArchived ? "Restaurar" : (column.isTemporarilyHidden ? "Mostrar" : "Ocultar")) {
            if column.isArchived {
                setNotebookColumnVisibility(column, visibility: .visible)
            } else {
                toggleColumnVisibility(column)
            }
        }
        if column.canBeArchived {
            Button("Archivar") {
                setNotebookColumnVisibility(column, visibility: .archived)
            }
        }
        Button("Cambiar peso…") {
            isAverageConfigurationPresented = true
        }
        Button(column.countsTowardAverage ? "Excluir de media" : "Incluir en media") {
            saveColumnMutation(
                column,
                countsTowardAverage: !column.countsTowardAverage,
                weight: column.countsTowardAverage ? 0 : max(column.weight, 1)
            )
            showToast(column.countsTowardAverage ? "Columna excluida de la media" : "Columna incluida en la media")
            scheduleToolbarStateSyncIfLoaded()
        }
        Menu("Avanzado") {
            if isNotebookIndividualSummaryColumn(column) {
                Button(summaryActionTitle(for: column, data: data)) {
                    notebookSummarySheetRequest = NotebookSummarySheetRequest(targetColumnId: column.id)
                }
            }
            if column.type == .calculated {
                Button("Editar fórmula…") {
                    presentFormulaEditor(for: column)
                }
            }
            if column.inputKind.isStructuredInstrument {
                Button("Evaluar grupo…") {
                    openStructuredBulk(column: column, data: data)
                }
            }
            if column.type == .rubric {
                Button("Evaluar alumno…") {
                    let targetRow = inspectorSelection
                        .flatMap { selection in filteredRows(data: data).first { $0.student.id == selection.studentId } }
                        ?? filteredRows(data: data).first
                    if let targetRow {
                        openRubricIndividual(column: column, item: targetRow)
                    } else {
                        showToast("No hay alumnos disponibles para evaluar", style: .warning)
                    }
                }
                Button("Evaluar grupo…") {
                    openRubricBulk(column: column, data: data)
                }
            }
            Menu("Mover a categoría") {
                Button("Sin categoría") {
                    bridge.assignColumn(column.id, toCategory: nil)
                    showToast("Columna movida fuera de la carpeta")
                }
                ForEach(visibleCategories(data: data), id: \.id) { category in
                    Button(category.name) {
                        bridge.assignColumn(column.id, toCategory: category.id)
                        highlightedCategoryId = category.id
                        showToast("Columna movida a \(category.name)")
                    }
                }
            }
            Menu("Cambiar color") {
                ForEach(columnColorOptions, id: \.hex) { option in
                    Button(option.label) {
                        saveColumnMutation(column, colorHex: option.hex)
                        showToast("Color actualizado")
                    }
                }
            }
            Button(column.isLocked ? "Desbloquear" : "Bloquear") {
                saveColumnMutation(column, isLocked: !column.isLocked)
                showToast(column.isLocked ? "Columna desbloqueada" : "Columna bloqueada")
            }
        }
        Button("Eliminar columna", role: .destructive) {
            presentDeleteColumnImpact(column)
        }
    }

    func duplicateColumnStructure(_ column: NotebookColumnDefinition) {
        bridge.addColumn(
            name: "\(column.title) copia",
            type: column.type.name,
            weight: column.weight,
            formula: column.formula,
            rubricId: column.rubricId?.int64Value,
            categoryId: column.categoryId,
            categoryKind: column.categoryKind,
            instrumentKind: column.instrumentKind,
            inputKind: column.inputKind,
            dateEpochMs: column.dateEpochMs?.int64Value,
            unitOrSituation: column.unitOrSituation,
            competencyCriteriaIds: column.competencyCriteriaIds.map(\.int64Value),
            scaleKind: column.scaleKind,
            iconName: column.iconName,
            countsTowardAverage: column.countsTowardAverage,
            isPinned: column.isPinned,
            isHidden: false,
            visibility: .visible,
            isLocked: false,
            isTemplate: column.isTemplate
        )
        showToast("Estructura de columna duplicada")
        scheduleToolbarStateSyncIfLoaded()
    }

    func summaryActionTitle(for column: NotebookColumnDefinition, data: NotebookUiStateData) -> String {
        let hasExistingText = filteredRows(data: data).contains { row in
            !persistedCellText(for: row, column: column)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        }
        return hasExistingText ? "Regenerar síntesis…" : "Generar síntesis…"
    }

    @ViewBuilder
    func categoryContextMenu(_ category: NotebookColumnCategory, data: NotebookUiStateData?) -> some View {
        if let blockId = NotebookEvaluation.shared.blockIdFromCategoryId(categoryId: category.id) {
            // Bloque del Resumen: no es una categoría guardada, así que no se renombra ni se mueve.
            Button(isCategoryCollapsed(category) ? "Expandir bloque" : "Colapsar bloque") {
                setCategoryCollapsed(category, collapsed: !isCategoryCollapsed(category))
            }
            Button("Abrir el bloque") {
                selectNotebookTab(blockId)
            }
        } else {
            regularCategoryContextMenu(category, data: data)
        }
    }

    @ViewBuilder
    private func regularCategoryContextMenu(_ category: NotebookColumnCategory, data: NotebookUiStateData?) -> some View {
        Button("Renombrar categoría") {
            editingCategoryId = category.id
            categoryDraft = category.name
            isCreateCategoryAlertPresented = true
        }
        Button(isCategoryCollapsed(category) ? "Expandir" : "Colapsar") {
            setCategoryCollapsed(category, collapsed: !isCategoryCollapsed(category))
        }
        Button("Nueva columna dentro") {
            openAddColumn(in: category)
        }
        if let data {
            Menu("Mover columnas a") {
                ForEach(visibleCategories(data: data).filter { $0.id != category.id }, id: \.id) { target in
                    Button(target.name) {
                        columns(in: category, data: data, includeHidden: true).forEach { column in
                            bridge.assignColumn(column.id, toCategory: target.id)
                        }
                        highlightedCategoryId = target.id
                        showToast("Columnas movidas a \(target.name)")
                    }
                }
                Button("Sin categoría") {
                    columns(in: category, data: data, includeHidden: true).forEach { column in
                        bridge.assignColumn(column.id, toCategory: nil)
                    }
                    showToast("Columnas liberadas de la carpeta")
                }
            }
        }
        Button("Eliminar categoría", role: .destructive) {
            presentDeleteCategoryImpact(category)
        }
    }

}

private struct NotebookCategoryHeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.86 : 1)
    }
}
