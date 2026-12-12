package com.migestor.shared.formula

import com.migestor.shared.usecase.Lock
import com.migestor.shared.usecase.withLock

class FormulaEvaluator {
    fun evaluate(expression: String, variables: Map<String, Double>): Double {
        val expr = getOrParse(expression)
        return expr.eval(variables)
    }

    private fun getOrParse(expression: String): Expr {
        exprCacheLock.withLock {
            exprCache.remove(expression)?.also { cached ->
                exprCache[expression] = cached
                return cached
            }
        }
        val normalized = expression
            .trim()
            .dropWhile { it == '=' }
        val parsed = Parser(tokenize(normalized)).parseExpression()
        return exprCacheLock.withLock {
            exprCache[expression] = parsed
            while (exprCache.size > MAX_CACHE_ENTRIES) {
                exprCache.remove(exprCache.keys.first())
            }
            parsed
        }
    }

    private fun tokenize(input: String): List<String> {
        val tokens = mutableListOf<String>()
        val current = StringBuilder()

        fun flushToken() {
            if (current.isNotEmpty()) {
                tokens += current.toString()
                current.clear()
            }
        }

        var i = 0
        while (i < input.length) {
            val char = input[i]
            when {
                char.isWhitespace() -> flushToken()
                char == '[' -> {
                    flushToken()
                    val end = input.indexOf(']', startIndex = i + 1)
                    if (end >= 0) {
                        tokens += input.substring(i + 1, end)
                        i = end
                    } else {
                        tokens += char.toString()
                    }
                }
                i + 1 < input.length && isTwoCharOperator(char, input[i + 1]) -> {
                    flushToken()
                    tokens += input.substring(i, i + 2)
                    i += 1
                }
                char in SINGLE_CHAR_OPERATORS -> {
                    flushToken()
                    tokens += char.toString()
                }
                char == ',' -> {
                    // ',' es separador decimal solo entre dígitos puros (p.ej. "1,5"),
                    // para que fórmulas en español como "[Nota1]*1,5" sigan funcionando.
                    // En cualquier otro caso se trata como separador de argumentos, para
                    // no romper fórmulas guardadas antes de este cambio de convención
                    // (p.ej. "PROMEDIO([a],[b])" o "REDONDEAR(x, 2)").
                    val isDecimalComma = current.isNotEmpty() &&
                        current.all { it.isDigit() } &&
                        i + 1 < input.length &&
                        input[i + 1].isDigit()
                    if (isDecimalComma) {
                        current.append('.')
                    } else {
                        flushToken()
                        tokens += ";"
                    }
                }
                else -> current.append(char)
            }
            i += 1
        }
        flushToken()
        return tokens
    }

    private sealed interface Expr {
        fun eval(variables: Map<String, Double>): Double

        data class NumberLiteral(val value: Double) : Expr {
            override fun eval(variables: Map<String, Double>): Double = value
        }

        data class Variable(val name: String, val isIdentifier: Boolean) : Expr {
            override fun eval(variables: Map<String, Double>): Double {
                variables[name]?.let { return it }
                if (isIdentifier) {
                    error("Variable no encontrada en fórmula: $name")
                }
                error("Token no soportado: $name")
            }
        }

        data class Negate(val operand: Expr) : Expr {
            override fun eval(variables: Map<String, Double>): Double = -operand.eval(variables)
        }

        data class Compare(val operator: String, val left: Expr, val right: Expr) : Expr {
            override fun eval(variables: Map<String, Double>): Double {
                val l = left.eval(variables)
                val r = right.eval(variables)
                return when (operator) {
                    "<" -> bool(l < r)
                    ">" -> bool(l > r)
                    "<=" -> bool(l <= r)
                    ">=" -> bool(l >= r)
                    "==", "=" -> bool(l == r)
                    "!=", "<>" -> bool(l != r)
                    else -> error("Operador no soportado: $operator")
                }
            }
        }

        data class AddSub(val isAdd: Boolean, val left: Expr, val right: Expr) : Expr {
            override fun eval(variables: Map<String, Double>): Double {
                val l = left.eval(variables)
                val r = right.eval(variables)
                return if (isAdd) l + r else l - r
            }
        }

        data class MulDiv(val isMul: Boolean, val left: Expr, val right: Expr) : Expr {
            override fun eval(variables: Map<String, Double>): Double {
                val l = left.eval(variables)
                val r = right.eval(variables)
                return if (isMul) {
                    l * r
                } else {
                    require(r != 0.0) { "División por cero" }
                    l / r
                }
            }
        }

        data class FunctionCall(
            val nameRaw: String,
            val nameUpper: String,
            val args: List<Expr>,
        ) : Expr {
            override fun eval(variables: Map<String, Double>): Double {
                val evaluated = List(args.size) { index -> args[index].eval(variables) }
                return evalFunction(nameRaw, nameUpper, evaluated)
            }
        }
    }

    private class Parser(
        private val tokens: List<String>,
    ) {
        private var pos: Int = 0

        fun parseExpression(): Expr {
            val result = parseComparison()
            require(isAtEnd()) { "Token inesperado: ${peek()}" }
            return result
        }

        private fun parseComparison(): Expr {
            var left = parseAddSub()
            while (match("<", ">", "<=", ">=", "==", "=", "!=", "<>")) {
                val operator = previous()
                val right = parseAddSub()
                left = Expr.Compare(operator, left, right)
            }
            return left
        }

        private fun parseAddSub(): Expr {
            var left = parseMulDiv()
            while (match("+", "-")) {
                val operator = previous()
                val right = parseMulDiv()
                left = Expr.AddSub(operator == "+", left, right)
            }
            return left
        }

        private fun parseMulDiv(): Expr {
            var left = parseUnary()
            while (match("*", "/")) {
                val operator = previous()
                val right = parseUnary()
                left = Expr.MulDiv(operator == "*", left, right)
            }
            return left
        }

        private fun parseUnary(): Expr {
            if (match("-")) return Expr.Negate(parseUnary())
            return parsePrimary()
        }

        private fun parsePrimary(): Expr {
            if (match("(")) {
                val value = parseComparison()
                require(match(")")) { "Paréntesis desbalanceados" }
                return value
            }

            val token = advance()
            token.toDoubleOrNull()?.let { return Expr.NumberLiteral(it) }

            val identifier = isIdentifier(token)
            if (identifier && match("(")) {
                val args = mutableListOf<Expr>()
                if (!check(")")) {
                    do {
                        args += parseComparison()
                    } while (match(";"))
                }
                require(match(")")) { "Paréntesis desbalanceados en función $token" }
                return Expr.FunctionCall(token, token.uppercase(), args)
            }

            return Expr.Variable(token, identifier)
        }

        private fun match(vararg expected: String): Boolean {
            if (isAtEnd()) return false
            val current = peek()
            for (candidate in expected) {
                if (current == candidate) {
                    pos += 1
                    return true
                }
            }
            return false
        }

        private fun check(expected: String): Boolean {
            if (isAtEnd()) return false
            return peek() == expected
        }

        private fun advance(): String {
            require(!isAtEnd()) { "Expresión incompleta" }
            return tokens[pos++]
        }

        private fun previous(): String = tokens[pos - 1]
        private fun peek(): String = tokens[pos]
        private fun isAtEnd(): Boolean = pos >= tokens.size
    }

    companion object {
        private const val MAX_CACHE_ENTRIES = 256
        private val exprCacheLock = Lock()
        private val exprCache = LinkedHashMap<String, Expr>()

        private val SINGLE_CHAR_OPERATORS = setOf('+', '-', '*', '/', '(', ')', ';', '<', '>', '=')

        private fun isTwoCharOperator(first: Char, second: Char): Boolean = when (first) {
            '<' -> second == '=' || second == '>'
            '>' -> second == '='
            '=' -> second == '='
            '!' -> second == '='
            else -> false
        }

        private fun isIdentifier(value: String): Boolean {
            if (value.isEmpty()) return false
            val first = value[0]
            if (!((first in 'A'..'Z') || (first in 'a'..'z') || first == '_')) return false
            for (i in 1 until value.length) {
                val c = value[i]
                if (!((c in 'A'..'Z') || (c in 'a'..'z') || (c in '0'..'9') || c == '_')) return false
            }
            return true
        }

        private fun bool(value: Boolean): Double = if (value) 1.0 else 0.0

        private fun evalFunction(nameRaw: String, name: String, args: List<Double>): Double {
            return when (name) {
                "IF", "SI" -> {
                    require(args.size == 3) { "$name requiere 3 argumentos" }
                    if (args[0] != 0.0) args[1] else args[2]
                }
                "AND", "Y" -> bool(args.all { it != 0.0 })
                "OR", "O" -> bool(args.any { it != 0.0 })
                "NOT", "NO" -> {
                    require(args.size == 1) { "$name requiere 1 argumento" }
                    bool(args[0] == 0.0)
                }
                "SUM", "SUMA" -> args.sum()
                "AVG", "PROMEDIO", "AVERAGE" -> {
                    require(args.isNotEmpty()) { "$name requiere al menos 1 argumento" }
                    args.sum() / args.size
                }
                "MIN" -> {
                    require(args.isNotEmpty()) { "$name requiere al menos 1 argumento" }
                    args.minOrNull()!!
                }
                "MAX" -> {
                    require(args.isNotEmpty()) { "$name requiere al menos 1 argumento" }
                    args.maxOrNull()!!
                }
                "ROUND", "REDONDEAR" -> {
                    require(args.size in 1..2) { "$name requiere 1 o 2 argumentos" }
                    val digits = if (args.size == 2) args[1].toInt() else 0
                    round(args[0], digits)
                }
                else -> error("Función no soportada: $nameRaw")
            }
        }

        private fun round(value: Double, digits: Int): Double {
            val factor = 10.0.pow(digits)
            val scaled = value * factor
            // kotlin.math.round redondea "mitad al par" (banker's rounding): 7,5 sube a
            // 8 pero 8,5 tambien BAJA a 8 en vez de subir a 9. La convencion docente
            // esperada es "mitad siempre hacia arriba" (7,5->8, 8,5->9), asi que un
            // alumno con media exacta 8,5 recibia un 8 en el boletin en vez de un 9.
            //
            // Epsilon proporcional a la magnitud para compensar el error de
            // representacion binaria de fracciones decimales que no son potencias de 2
            // (p. ej. 8,245*100 puede quedar en 824.49999999999994 en vez de 824.5 por
            // como se representa 0,245 en binario, no por la logica de redondeo).
            val epsilon = 1e-9 * kotlin.math.max(1.0, kotlin.math.abs(scaled))
            val nudged = scaled + if (scaled >= 0) epsilon else -epsilon
            val rounded = if (nudged >= 0) kotlin.math.floor(nudged + 0.5) else kotlin.math.ceil(nudged - 0.5)
            return rounded / factor
        }

        private fun Double.pow(power: Int): Double {
            var result = 1.0
            repeat(kotlin.math.abs(power)) { result *= 10.0 }
            return if (power >= 0) result else 1.0 / result
        }
    }
}
