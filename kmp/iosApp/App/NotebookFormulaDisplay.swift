import Foundation
import MiGestorKit

enum NotebookFormulaDisplay {
    private final class SheetColumnIndex {
        weak var sheet: NotebookSheet?
        let nonCalculatedColumnsByKey: [String: NotebookColumnDefinition]

        init(sheet: NotebookSheet) {
            self.sheet = sheet
            var map: [String: NotebookColumnDefinition] = [:]
            map.reserveCapacity(sheet.columns.count * 2)
            for column in sheet.columns where column.type != .calculated {
                map[column.id] = column
                let safe = NotebookFormulaEvaluator.safeIdentifier(for: column.id)
                if safe != column.id {
                    map[safe] = column
                }
            }
            self.nonCalculatedColumnsByKey = map
        }

        func column(for token: String) -> NotebookColumnDefinition? {
            if let direct = nonCalculatedColumnsByKey[token] {
                return direct
            }
            let safe = NotebookFormulaEvaluator.safeIdentifier(for: token)
            guard safe != token else { return nil }
            return nonCalculatedColumnsByKey[safe]
        }
    }

    private static let cacheLock = NSLock()
    private static var tokenizedFormulaCache: [String: [String]] = [:]
    private static let maxTokenCacheEntries = 256
    private static var cachedColumnIndex: SheetColumnIndex?

    /// Ruta rápida para el grid: usa tokens cacheados, índice de columnas por `NotebookSheet`
    /// y lee el `Double` directamente desde `item.lookup` (o `gradeDrafts`) solo para las
    /// columnas referenciadas en la fórmula, evitando formatear/parsear toda la fila en `body`.
    static func display(
        formula: String?,
        item: NotebookTableRow,
        data: NotebookUiStateData,
        gradeDrafts: [String: String]
    ) -> NotebookFormulaCellDisplay? {
        let trimmed = formula?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            return NotebookFormulaCellDisplay(text: "Sin fórmula", isError: true)
        }

        let tokens = cachedTokens(for: trimmed)
        let columnIndex = sheetColumnIndex(for: data.sheet)
        let lookup = item.lookup
        let studentId = item.student.id

        do {
            var parser = TokenParser(tokens: tokens)
            let value = try parser.parseExpression { token in
                guard let sourceColumn = columnIndex.column(for: token) else {
                    throw NotebookFormulaError.unknownVariable(token)
                }
                guard let resolved = resolvedNumericValue(
                    for: sourceColumn,
                    studentId: studentId,
                    lookup: lookup,
                    gradeDrafts: gradeDrafts
                ) else {
                    throw NotebookFormulaError.missingValue(sourceColumn.title)
                }
                return resolved
            }
            return NotebookFormulaCellDisplay(text: formatResult(value), isError: false)
        } catch NotebookFormulaError.missingValue {
            // Igual que FormulaEvaluator en Kotlin: una celda referenciada sin nota no se
            // sustituye por 0 ni se muestra como error de sintaxis; queda pendiente ("—").
            return NotebookFormulaCellDisplay(text: "—", isError: false)
        } catch {
            return NotebookFormulaCellDisplay(text: error.localizedDescription, isError: true)
        }
    }

    static func display(
        formula: String?,
        item: NotebookTableRow,
        data: NotebookUiStateData,
        numericText: (Int64, String) -> String,
        rubricText: (Int64, NotebookColumnDefinition) -> String
    ) -> NotebookFormulaCellDisplay? {
        let trimmed = formula?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            return NotebookFormulaCellDisplay(text: "Sin fórmula", isError: true)
        }

        let tokens = cachedTokens(for: trimmed)
        let columnIndex = sheetColumnIndex(for: data.sheet)

        do {
            var parser = TokenParser(tokens: tokens)
            let value = try parser.parseExpression { token in
                guard let sourceColumn = columnIndex.column(for: token) else {
                    throw NotebookFormulaError.unknownVariable(token)
                }
                let raw = sourceColumn.type == .rubric
                    ? rubricText(item.student.id, sourceColumn)
                    : numericText(item.student.id, sourceColumn.id)
                guard let parsed = parseNumber(raw) else {
                    throw NotebookFormulaError.missingValue(sourceColumn.title)
                }
                return rescaleNumericGrade(parsed, for: sourceColumn)
            }
            return NotebookFormulaCellDisplay(text: formatResult(value), isError: false)
        } catch NotebookFormulaError.missingValue {
            return NotebookFormulaCellDisplay(text: "—", isError: false)
        } catch {
            return NotebookFormulaCellDisplay(text: error.localizedDescription, isError: true)
        }
    }

    static func variables(
        for item: NotebookTableRow,
        data: NotebookUiStateData,
        numericText: (Int64, String) -> String,
        rubricText: (Int64, NotebookColumnDefinition) -> String
    ) -> [String: Double] {
        var variables: [String: Double] = [:]
        variables.reserveCapacity(data.sheet.columns.count * 2)
        for column in data.sheet.columns where column.type != .calculated {
            let raw = column.type == .rubric
                ? rubricText(item.student.id, column)
                : numericText(item.student.id, column.id)
            guard let parsed = parseNumber(raw) else { continue }
            let value = rescaleNumericGrade(parsed, for: column)
            variables[column.id] = value
            variables[NotebookFormulaEvaluator.safeIdentifier(for: column.id)] = value
        }
        return variables
    }

    static func parseNumber(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains(",") {
            return Double(trimmed.replacingOccurrences(of: ",", with: "."))
        }
        return Double(trimmed)
    }

    private static let resultFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = .current
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    static func formatResult(_ value: Double) -> String {
        return resultFormatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    static func spreadsheetFormula(
        _ formula: String,
        rowIndex: Int,
        columnLettersById: [String: String]
    ) -> String {
        var output = formula.hasPrefix("=") ? formula : "=\(formula)"
        for (columnId, letter) in columnLettersById {
            output = output.replacingOccurrences(of: "[\(columnId)]", with: "\(letter)\(rowIndex)")
        }
        return output
    }

    // MARK: - Private helpers

    private static func resolvedNumericValue(
        for column: NotebookColumnDefinition,
        studentId: Int64,
        lookup: NotebookRowLookup,
        gradeDrafts: [String: String]
    ) -> Double? {
        if column.type == .rubric {
            if !gradeDrafts.isEmpty {
                if let draft = gradeDrafts["\(studentId)|\(column.id)"] {
                    return parseNumber(draft)
                }
                if let evaluationId = column.evaluationId?.int64Value,
                   let draft = gradeDrafts["\(studentId)|eval_\(evaluationId)"] {
                    return parseNumber(draft)
                }
            }
            if let value = lookup.gradesByColumnId[column.id]?.value {
                return value.doubleValue
            }
            if let evaluationId = column.evaluationId?.int64Value {
                if let value = lookup.gradesByEvaluationId[evaluationId]?.value {
                    return value.doubleValue
                }
                if let value = lookup.cellsByEvaluationId[evaluationId]?.value {
                    return value.doubleValue
                }
            }
            return nil
        }

        if !gradeDrafts.isEmpty {
            if let draft = gradeDrafts["\(studentId)|\(column.id)"] {
                return parseNumber(draft).map { rescaleNumericGrade($0, for: column) }
            }
            if let evaluationId = column.evaluationId?.int64Value,
               let draft = gradeDrafts["\(studentId)|eval_\(evaluationId)"] {
                return parseNumber(draft).map { rescaleNumericGrade($0, for: column) }
            }
        }
        if let value = lookup.gradesByColumnId[column.id]?.value {
            return rescaleNumericGrade(value.doubleValue, for: column)
        }
        if let evaluationId = column.evaluationId?.int64Value {
            if let value = lookup.cellsByEvaluationId[evaluationId]?.value {
                return rescaleNumericGrade(value.doubleValue, for: column)
            }
            if let value = lookup.gradesByEvaluationId[evaluationId]?.value {
                return rescaleNumericGrade(value.doubleValue, for: column)
            }
        }
        if column.id.hasPrefix("eval_"), let evalId = Int64(column.id.dropFirst(5)) {
            if let value = lookup.gradesByEvaluationId[evalId]?.value {
                return rescaleNumericGrade(value.doubleValue, for: column)
            }
            if let value = lookup.cellsByEvaluationId[evalId]?.value {
                return rescaleNumericGrade(value.doubleValue, for: column)
            }
        }
        if let persistedCell = lookup.cellsByColumnId[column.id] {
            if column.type == .check, let boolVal = persistedCell.boolValue?.boolValue {
                return boolVal ? 10.0 : 0.0
            }
            if column.type == .ordinal, let ordinal = persistedCell.ordinalValue {
                return ordinalScore(ordinal)
            }
            if column.inputKind.isStructuredInstrument,
               let display = persistedCell.displayValue,
               let parsed = parseNumber(display) {
                return rescaleNumericGrade(parsed, for: column)
            }
        }
        return nil
    }

    private static func rescaleNumericGrade(_ rawValue: Double, for column: NotebookColumnDefinition) -> Double {
        guard column.type == .numeric || column.inputKind.isStructuredInstrument else {
            return rawValue
        }
        if column.scaleKind == .fourLevel {
            let clamped = min(max(rawValue, 1.0), 4.0)
            return (clamped - 1.0) / 3.0 * 10.0
        }
        if column.scaleKind == .custom
            && column.inputKind.isStructuredInstrument
            && column.inputKind != .structuredChecklist
            && rawValue >= 1.0 && rawValue <= 4.0 {
            let clamped = min(max(rawValue, 1.0), 4.0)
            return (clamped - 1.0) / 3.0 * 10.0
        }
        return rawValue
    }

    private static func ordinalScore(_ raw: String) -> Double? {
        let normalized = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch normalized {
        case "excelente": return 10.0
        case "bien": return 7.5
        case "en proceso", "en progreso", "parcial": return 5.0
        case "no logrado": return 2.5
        default: return nil
        }
    }

    private static func sheetColumnIndex(for sheet: NotebookSheet) -> SheetColumnIndex {
        cacheLock.lock()
        if let existing = cachedColumnIndex, existing.sheet === sheet {
            cacheLock.unlock()
            return existing
        }
        cacheLock.unlock()

        let created = SheetColumnIndex(sheet: sheet)
        cacheLock.lock()
        cachedColumnIndex = created
        cacheLock.unlock()
        return created
    }

    private static func cachedTokens(for trimmedFormula: String) -> [String] {
        cacheLock.lock()
        if let cached = tokenizedFormulaCache[trimmedFormula] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let normalized = trimmedFormula.drop(while: { $0 == "=" })
        let tokens = tokenize(String(normalized))

        cacheLock.lock()
        if tokenizedFormulaCache.count >= maxTokenCacheEntries {
            tokenizedFormulaCache.removeAll(keepingCapacity: true)
        }
        tokenizedFormulaCache[trimmedFormula] = tokens
        cacheLock.unlock()
        return tokens
    }

    private static func tokenize(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""

        func flush() {
            if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }

        var index = input.startIndex
        while index < input.endIndex {
            let character = input[index]
            if character.isWhitespace {
                flush()
            } else if character == "[" {
                flush()
                let nextIndex = input.index(after: index)
                if let end = input[nextIndex...].firstIndex(of: "]") {
                    let columnId = String(input[nextIndex..<end])
                    tokens.append(columnId)
                    index = end
                } else {
                    tokens.append(String(character))
                }
            } else if "+-*/();<>!=".contains(character) {
                flush()
                let nextIndex = input.index(after: index)
                if nextIndex < input.endIndex {
                    let pair = "\(character)\(input[nextIndex])"
                    if ["<=", ">=", "==", "!=", "<>"].contains(pair) {
                        tokens.append(pair)
                        index = nextIndex
                    } else {
                        tokens.append(String(character))
                    }
                } else {
                    tokens.append(String(character))
                }
            } else if character == "," {
                let nextIndex = input.index(after: index)
                let isDecimalComma = !current.isEmpty
                    && current.allSatisfy(\.isNumber)
                    && nextIndex < input.endIndex
                    && input[nextIndex].isNumber
                if isDecimalComma {
                    current.append(".")
                } else {
                    flush()
                    tokens.append(";")
                }
            } else {
                current.append(character)
            }
            index = input.index(after: index)
        }
        flush()
        return tokens
    }

    private struct TokenParser {
        let tokens: [String]
        var position = 0

        mutating func parseExpression(resolveVariable: (String) throws -> Double) throws -> Double {
            let result = try parseComparison(resolveVariable: resolveVariable)
            if !isAtEnd {
                throw NotebookFormulaError.unexpectedToken(peek)
            }
            return result
        }

        private mutating func parseComparison(resolveVariable: (String) throws -> Double) throws -> Double {
            var left = try parseAddSub(resolveVariable: resolveVariable)
            while match("<", ">", "<=", ">=", "==", "=", "!=", "<>") {
                let op = previous
                let right = try parseAddSub(resolveVariable: resolveVariable)
                switch op {
                case "<": left = left < right ? 1 : 0
                case ">": left = left > right ? 1 : 0
                case "<=": left = left <= right ? 1 : 0
                case ">=": left = left >= right ? 1 : 0
                case "==", "=": left = left == right ? 1 : 0
                case "!=", "<>": left = left != right ? 1 : 0
                default: throw NotebookFormulaError.unexpectedToken(op)
                }
            }
            return left
        }

        private mutating func parseAddSub(resolveVariable: (String) throws -> Double) throws -> Double {
            var left = try parseMulDiv(resolveVariable: resolveVariable)
            while match("+", "-") {
                let op = previous
                let right = try parseMulDiv(resolveVariable: resolveVariable)
                left = op == "+" ? left + right : left - right
            }
            return left
        }

        private mutating func parseMulDiv(resolveVariable: (String) throws -> Double) throws -> Double {
            var left = try parseUnary(resolveVariable: resolveVariable)
            while match("*", "/") {
                let op = previous
                let right = try parseUnary(resolveVariable: resolveVariable)
                if op == "/" {
                    guard right != 0 else { throw NotebookFormulaError.divisionByZero }
                    left /= right
                } else {
                    left *= right
                }
            }
            return left
        }

        private mutating func parseUnary(resolveVariable: (String) throws -> Double) throws -> Double {
            if match("-") { return try -parseUnary(resolveVariable: resolveVariable) }
            return try parsePrimary(resolveVariable: resolveVariable)
        }

        private mutating func parsePrimary(resolveVariable: (String) throws -> Double) throws -> Double {
            if match("(") {
                let value = try parseComparison(resolveVariable: resolveVariable)
                guard match(")") else { throw NotebookFormulaError.unbalancedParentheses }
                return value
            }

            guard !isAtEnd else { throw NotebookFormulaError.incompleteExpression }
            let token = advance()
            if let number = token.contains(",")
                ? Double(token.replacingOccurrences(of: ",", with: "."))
                : Double(token) {
                return number
            }
            if match("(") {
                var args: [Double] = []
                if !check(")") {
                    repeat {
                        args.append(try parseComparison(resolveVariable: resolveVariable))
                    } while match(";")
                }
                guard match(")") else { throw NotebookFormulaError.unbalancedParentheses }
                return try evaluateFunction(token, args: args)
            }
            return try resolveVariable(token)
        }

        private func evaluateFunction(_ rawName: String, args: [Double]) throws -> Double {
            let name = rawName.uppercased()
            switch name {
            case "SUM", "SUMA":
                return args.reduce(0, +)
            case "AVG", "AVERAGE", "PROMEDIO":
                guard !args.isEmpty else { throw NotebookFormulaError.invalidArguments("\(rawName) requiere al menos 1 argumento") }
                return args.reduce(0, +) / Double(args.count)
            case "MIN":
                guard let value = args.min() else { throw NotebookFormulaError.invalidArguments("MIN requiere al menos 1 argumento") }
                return value
            case "MAX":
                guard let value = args.max() else { throw NotebookFormulaError.invalidArguments("MAX requiere al menos 1 argumento") }
                return value
            case "ROUND", "REDONDEAR":
                guard args.count == 1 || args.count == 2 else { throw NotebookFormulaError.invalidArguments("\(rawName) requiere 1 o 2 argumentos") }
                let rawDigits = args.count == 2 ? args[1] : 0
                guard rawDigits.isFinite, abs(rawDigits) <= 15 else { throw NotebookFormulaError.invalidArguments("\(rawName): los decimales deben estar entre -15 y 15") }
                let digits = Int(rawDigits)
                let factor = pow(10.0, Double(digits))
                return (args[0] * factor).rounded() / factor
            case "IF", "SI":
                guard args.count == 3 else { throw NotebookFormulaError.invalidArguments("\(rawName) requiere 3 argumentos") }
                return args[0] != 0 ? args[1] : args[2]
            default:
                throw NotebookFormulaError.unknownFunction(rawName)
            }
        }

        private mutating func match(_ expected: String...) -> Bool {
            guard !isAtEnd, expected.contains(peek) else { return false }
            position += 1
            return true
        }

        private func check(_ expected: String) -> Bool {
            !isAtEnd && peek == expected
        }

        private mutating func advance() -> String {
            let token = peek
            position += 1
            return token
        }

        private var previous: String { tokens[position - 1] }
        private var peek: String { tokens[position] }
        private var isAtEnd: Bool { position >= tokens.count }
    }
}
