import Foundation

enum BindingLexicalAnalyzer {
    static let swiftNonCaptureKeywords: Set<String> = [
        "in", "let", "var", "if", "else", "guard", "return", "for", "while", "repeat",
        "switch", "case", "default", "where", "as", "is", "try", "catch", "throw",
        "throws", "rethrows", "true", "false", "nil", "self", "Self", "super",
        "mutating", "nonmutating", "async", "await", "do", "break", "continue",
        "fallthrough", "inout", "some", "any", "_"
    ]

    private static let typeDeclKeywords: Set<String> = [
        "struct", "class", "enum", "protocol", "extension", "actor"
    ]

    private static let closureHeaderStopKeywords: Set<String> = [
        "let", "var", "if", "guard", "return", "for", "while", "switch", "do"
    ]

    static func isIdentStartChar(_ c: Character) -> Bool {
        c.isLetter || c == "_"
    }

    static func isIdentChar(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }

    static func isDeclarationTarget(chars: [Character], tokenStart: Int) -> Bool {
        var idx = tokenStart - 1
        while idx >= 0, chars[idx] == " " || chars[idx] == "\n" { idx -= 1 }
        guard idx >= 0, isIdentChar(chars[idx]) else { return false }
        let wordEnd = idx + 1
        while idx >= 0, isIdentChar(chars[idx]) { idx -= 1 }
        let wordStart = idx + 1
        guard wordStart == 0 || chars[wordStart - 1] != "." else { return false }
        let word = String(chars[wordStart..<wordEnd])
        return word == "let" || word == "var"
    }

    private enum BindingStatementKind {
        case ifOrWhile
        case normal
    }

    private enum GuardPhase {
        case none
        case inConditions(condLocals: Set<String>, clauseLocals: Set<String>, parenDepth: Int, bracketDepth: Int)
        case awaitingElseBrace(postCloseLocals: Set<String>)
    }

    static func visibleLocals(in chars: [Character], at targetIndex: Int) -> Set<String> {
        struct ScopeFrame {
            let isLocalBody: Bool
            var locals: Set<String>
            var postCloseLocals: Set<String> = []
            var guardPhase: GuardPhase = .none
        }

        let limit = min(targetIndex, chars.count)
        var stack: [ScopeFrame] = [ScopeFrame(isLocalBody: true, locals: [])]
        var pendingNextLocalBlockParams: Set<String> = []
        var lastBoundary = 0
        var i = 0

        while i < limit {
            let ch = chars[i]
            if ch == "{" {
                let topIdx = stack.count - 1
                if case .awaitingElseBrace(let postClose) = stack[topIdx].guardPhase {
                    stack[topIdx].guardPhase = .none
                    pendingNextLocalBlockParams.removeAll()
                    stack.append(ScopeFrame(isLocalBody: true, locals: [], postCloseLocals: postClose))
                    lastBoundary = i + 1
                    i += 1
                    continue
                }
                let header = Array(chars[lastBoundary..<i])
                if headerDeclaresType(header) {
                    pendingNextLocalBlockParams.removeAll()
                    stack.append(ScopeFrame(isLocalBody: false, locals: []))
                } else {
                    var locals = pendingNextLocalBlockParams
                    pendingNextLocalBlockParams.removeAll()
                    locals.formUnion(extractFuncOrForParameters(fromHeader: header))
                    locals.formUnion(extractClosureParameters(chars: chars, openBraceIdx: i, limit: chars.count))
                    stack.append(ScopeFrame(isLocalBody: true, locals: locals))
                }
                lastBoundary = i + 1
                i += 1
                continue
            }
            if ch == "}" {
                if stack.count > 1 {
                    let closed = stack.removeLast()
                    if !closed.postCloseLocals.isEmpty, var parent = stack.popLast() {
                        if parent.isLocalBody { parent.locals.formUnion(closed.postCloseLocals) }
                        stack.append(parent)
                    }
                }
                pendingNextLocalBlockParams.removeAll()
                lastBoundary = i + 1
                i += 1
                continue
            }
            if ch == ";" {
                let topIdx = stack.count - 1
                switch stack[topIdx].guardPhase {
                case .inConditions(_, _, 0, 0), .awaitingElseBrace:
                    stack[topIdx].guardPhase = .none
                case .none, .inConditions:
                    break
                }
                lastBoundary = i + 1
                i += 1
                continue
            }
            let topIdx = stack.count - 1
            if case .inConditions(var condLocals, var clauseLocals, var parenDepth, var bracketDepth) = stack[topIdx].guardPhase {
                if ch == "<", let closeAngle = matchingGenericCloseAngle(chars: chars, from: i, limit: chars.count) {
                    i = min(closeAngle + 1, limit)
                    continue
                }
                if ch == "(" {
                    parenDepth += 1
                    stack[topIdx].guardPhase = .inConditions(condLocals: condLocals, clauseLocals: clauseLocals, parenDepth: parenDepth, bracketDepth: bracketDepth)
                    i += 1
                    continue
                }
                if ch == ")" {
                    parenDepth = max(0, parenDepth - 1)
                    stack[topIdx].guardPhase = .inConditions(condLocals: condLocals, clauseLocals: clauseLocals, parenDepth: parenDepth, bracketDepth: bracketDepth)
                    i += 1
                    continue
                }
                if ch == "[" {
                    bracketDepth += 1
                    stack[topIdx].guardPhase = .inConditions(condLocals: condLocals, clauseLocals: clauseLocals, parenDepth: parenDepth, bracketDepth: bracketDepth)
                    i += 1
                    continue
                }
                if ch == "]" {
                    bracketDepth = max(0, bracketDepth - 1)
                    stack[topIdx].guardPhase = .inConditions(condLocals: condLocals, clauseLocals: clauseLocals, parenDepth: parenDepth, bracketDepth: bracketDepth)
                    i += 1
                    continue
                }
                if ch == ",", parenDepth == 0, bracketDepth == 0 {
                    condLocals.formUnion(clauseLocals)
                    clauseLocals.removeAll()
                    stack[topIdx].guardPhase = .inConditions(condLocals: condLocals, clauseLocals: clauseLocals, parenDepth: parenDepth, bracketDepth: bracketDepth)
                    i += 1
                    continue
                }
            }
            if isIdentStartChar(ch) {
                var end = i + 1
                while end < limit, isIdentChar(chars[end]) { end += 1 }
                let token = String(chars[i..<end])
                let precededByDot = i > 0 && chars[i - 1] == "."
                if !precededByDot {
                    if token == "guard", case .none = stack[topIdx].guardPhase {
                        stack[topIdx].guardPhase = .inConditions(condLocals: [], clauseLocals: [], parenDepth: 0, bracketDepth: 0)
                    } else if token == "else", case .inConditions(let condLocals, let clauseLocals, 0, 0) = stack[topIdx].guardPhase {
                        stack[topIdx].guardPhase = .awaitingElseBrace(postCloseLocals: condLocals.union(clauseLocals))
                    } else if token == "let" || token == "var" {
                        let declared = extractDeclaredIdentifiers(chars: chars, afterKeywordIdx: end, limit: limit)
                        if case .inConditions(let condLocals, var clauseLocals, let parenDepth, let bracketDepth) = stack[topIdx].guardPhase {
                            clauseLocals.formUnion(declared)
                            stack[topIdx].guardPhase = .inConditions(condLocals: condLocals, clauseLocals: clauseLocals, parenDepth: parenDepth, bracketDepth: bracketDepth)
                        } else {
                            switch bindingStatementKind(chars: chars, boundary: lastBoundary, keywordStart: i) {
                            case .ifOrWhile:
                                pendingNextLocalBlockParams.formUnion(declared)
                            case .normal:
                                if var top = stack.popLast() {
                                    if top.isLocalBody { top.locals.formUnion(declared) }
                                    stack.append(top)
                                }
                            }
                        }
                    }
                }
                i = end
                continue
            }
            i += 1
        }
        return stack.reduce(into: Set<String>()) { result, frame in
            result.formUnion(frame.locals)
            if case .inConditions(let condLocals, _, _, _) = frame.guardPhase {
                result.formUnion(condLocals)
            }
        }
    }

    private static func matchingGenericCloseAngle(chars: [Character], from openIdx: Int, limit: Int) -> Int? {
        guard openIdx > 0, isIdentChar(chars[openIdx - 1]) else { return nil }
        var angleDepth = 1, parenDepth = 0, bracketDepth = 0, k = openIdx + 1
        let stopKeywords: Set<String> = ["let", "var", "else", "return", "guard", "if"]
        let validFollow: Set<Character> = ["(", ".", "=", ",", "?", "!", ")", "]", " ", "\n", ":"]
        while k < limit {
            let ch = chars[k]
            if ch == "-" && k + 1 < limit && chars[k + 1] == ">" { k += 2; continue }
            if ch == ";" || ch == "{" || ch == "}" || ch == "=" { return nil }
            if ch == "(" { parenDepth += 1 } else if ch == ")" { parenDepth = max(0, parenDepth - 1) }
            else if ch == "[" { bracketDepth += 1 } else if ch == "]" { bracketDepth = max(0, bracketDepth - 1) }
            else if ch == "<" { angleDepth += 1 } else if ch == ">" {
                angleDepth -= 1
                if angleDepth == 0 {
                    guard parenDepth == 0 && bracketDepth == 0 else { return nil }
                    let next = k + 1
                    return (next >= limit || validFollow.contains(chars[next])) ? k : nil
                }
            } else if isIdentStartChar(ch) {
                var end = k + 1
                while end < limit, isIdentChar(chars[end]) { end += 1 }
                if stopKeywords.contains(String(chars[k..<end])) { return nil }
                k = end; continue
            }
            k += 1
        }
        return nil
    }

    private static func headerDeclaresType(_ header: [Character]) -> Bool {
        var i = 0
        var parenDepth = 0
        var angleDepth = 0
        while i < header.count {
            let ch = header[i]
            if ch == "(" { parenDepth += 1; i += 1; continue }
            if ch == ")" { parenDepth = max(0, parenDepth - 1); i += 1; continue }
            if ch == "<" { angleDepth += 1; i += 1; continue }
            if ch == ">" { angleDepth = max(0, angleDepth - 1); i += 1; continue }
            guard isIdentStartChar(ch) else { i += 1; continue }
            var end = i + 1
            while end < header.count, isIdentChar(header[end]) { end += 1 }
            let token = String(header[i..<end])
            let prevDot = i > 0 && header[i - 1] == "."
            if parenDepth == 0, angleDepth == 0, !prevDot, typeDeclKeywords.contains(token) {
                return true
            }
            i = end
        }
        return false
    }

    private static func bindingStatementKind(
        chars: [Character],
        boundary: Int,
        keywordStart: Int
    ) -> BindingStatementKind {
        var stmtStart = keywordStart
        while stmtStart > boundary {
            if chars[stmtStart - 1] == "\n" {
                var prev = stmtStart - 2
                while prev >= boundary, chars[prev] == " " { prev -= 1 }
                if prev < boundary || chars[prev] != "," { break }
            }
            stmtStart -= 1
        }
        let prefix = Array(chars[stmtStart..<keywordStart])
        var i = 0
        while i < prefix.count {
            guard isIdentStartChar(prefix[i]) else { i += 1; continue }
            var end = i + 1
            while end < prefix.count, isIdentChar(prefix[end]) { end += 1 }
            let token = String(prefix[i..<end])
            if token == "if" || token == "while" { return .ifOrWhile }
            i = end
        }
        return .normal
    }

    private static func extractDeclaredIdentifiers(chars: [Character], afterKeywordIdx: Int, limit: Int) -> Set<String> {
        let idx = skipSpacesAndNewlines(chars, from: afterKeywordIdx, limit: limit)
        guard idx < limit else { return [] }
        if chars[idx] == "(" {
            var depth = 1
            var end = idx + 1
            while end < limit, depth > 0 {
                if chars[end] == "(" { depth += 1 }
                else if chars[end] == ")" { depth -= 1 }
                end += 1
            }
            let inner = Array(chars[(idx + 1)..<max(idx + 1, end - 1)])
            return extractBindingNames(inClause: inner)
        }
        guard isIdentStartChar(chars[idx]) else { return [] }
        var end = idx + 1
        while end < limit, isIdentChar(chars[end]) { end += 1 }
        let ident = String(chars[idx..<end])
        return (ident == "_" || swiftNonCaptureKeywords.contains(ident)) ? [] : [ident]
    }

    private static func extractBindingNames(inClause clause: [Character]) -> Set<String> {
        var result: Set<String> = []
        var i = 0
        var skippingType = false
        while i < clause.count {
            let ch = clause[i]
            if ch == ":" { skippingType = true; i += 1; continue }
            if ch == "," { skippingType = false; i += 1; continue }
            guard !skippingType, isIdentStartChar(ch) else { i += 1; continue }
            var end = i + 1
            while end < clause.count, isIdentChar(clause[end]) { end += 1 }
            let token = String(clause[i..<end])
            if token != "_" && !swiftNonCaptureKeywords.contains(token) && token.first?.isUppercase != true {
                result.insert(token)
            }
            i = end
        }
        return result
    }

    private static func extractFuncOrForParameters(fromHeader header: [Character]) -> Set<String> {
        var result: Set<String> = []
        var i = 0
        var parenDepth = 0
        while i < header.count {
            if header[i] == "(" { parenDepth += 1; i += 1; continue }
            if header[i] == ")" { parenDepth = max(0, parenDepth - 1); i += 1; continue }
            guard parenDepth == 0, isIdentStartChar(header[i]) else { i += 1; continue }
            var end = i + 1
            while end < header.count, isIdentChar(header[end]) { end += 1 }
            let token = String(header[i..<end])
            let prevDot = i > 0 && header[i - 1] == "."
            if !prevDot, token == "func" || token == "init" {
                result.formUnion(extractParamList(in: header, afterFuncKeyword: end))
            } else if !prevDot, token == "for" {
                result.formUnion(extractForLoopBindings(in: header, afterForKeyword: end))
            }
            i = end
        }
        return result
    }

    private static func extractParamList(in header: [Character], afterFuncKeyword idx: Int) -> Set<String> {
        var cursor = idx
        while cursor < header.count, header[cursor] != "(" {
            if header[cursor] == "<" {
                var depth = 1
                cursor += 1
                while cursor < header.count, depth > 0 {
                    if header[cursor] == "<" { depth += 1 }
                    else if header[cursor] == ">" { depth -= 1 }
                    cursor += 1
                }
                continue
            }
            cursor += 1
        }
        guard cursor < header.count, header[cursor] == "(" else { return [] }
        var depth = 1
        var end = cursor + 1
        while end < header.count, depth > 0 {
            if header[end] == "(" { depth += 1 }
            else if header[end] == ")" { depth -= 1 }
            end += 1
        }
        guard depth == 0 else { return [] }
        let inner = String(header[(cursor + 1)..<(end - 1)])
        var result: Set<String> = []
        for paramClause in splitTopLevelCommasPreservingAngles(inner) {
            guard let colonIdx = topLevelColon(in: paramClause) else { continue }
            let beforeColon = Array(paramClause[..<colonIdx])
            let words = identifierWords(in: beforeColon)
            if let internalName = words.last, internalName != "_", !swiftNonCaptureKeywords.contains(internalName) {
                result.insert(internalName)
            }
        }
        return result
    }

    private static func extractForLoopBindings(in header: [Character], afterForKeyword idx: Int) -> Set<String> {
        var cursor = idx
        var inPos: Int?
        while cursor < header.count {
            guard isIdentStartChar(header[cursor]) else { cursor += 1; continue }
            var end = cursor + 1
            while end < header.count, isIdentChar(header[end]) { end += 1 }
            if String(header[cursor..<end]) == "in" {
                inPos = cursor
                break
            }
            cursor = end
        }
        guard let inIdx = inPos else { return [] }
        return extractBindingNames(inClause: Array(header[idx..<inIdx]))
    }

    private static func extractClosureParameters(chars: [Character], openBraceIdx: Int, limit: Int) -> Set<String> {
        var cursor = openBraceIdx + 1
        var parenDepth = 0
        var inPos: Int?
        while cursor < limit {
            let ch = chars[cursor]
            if ch == "{" || ch == "}" || ch == ";" { break }
            if ch == "(" { parenDepth += 1; cursor += 1; continue }
            if ch == ")" { parenDepth = max(0, parenDepth - 1); cursor += 1; continue }
            if isIdentStartChar(ch) {
                var end = cursor + 1
                while end < limit, isIdentChar(chars[end]) { end += 1 }
                let token = String(chars[cursor..<end])
                if parenDepth == 0 && token == "in" {
                    inPos = cursor
                    break
                }
                if closureHeaderStopKeywords.contains(token) { break }
                cursor = end
                continue
            }
            cursor += 1
        }
        guard let inIdx = inPos else { return [] }
        let headerChars = Array(chars[(openBraceIdx + 1)..<inIdx])
        return extractBindingNames(inClause: headerChars)
    }

    private static func skipSpacesAndNewlines(_ chars: [Character], from idx: Int, limit: Int) -> Int {
        var i = idx
        while i < limit, chars[i] == " " || chars[i] == "\n" { i += 1 }
        return i
    }

    private static func splitTopLevelCommasPreservingAngles(_ text: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        var pDepth = 0, bDepth = 0, aDepth = 0
        for ch in text {
            switch ch {
            case "(": pDepth += 1
            case ")": pDepth = max(0, pDepth - 1)
            case "[": bDepth += 1
            case "]": bDepth = max(0, bDepth - 1)
            case "<": aDepth += 1
            case ">": aDepth = max(0, aDepth - 1)
            case "," where pDepth == 0 && bDepth == 0 && aDepth == 0:
                parts.append(cur)
                cur = ""
                continue
            default: break
            }
            cur.append(ch)
        }
        if !cur.isEmpty { parts.append(cur) }
        return parts
    }

    private static func topLevelColon(in text: String) -> String.Index? {
        var pDepth = 0, bDepth = 0, aDepth = 0
        for idx in text.indices {
            switch text[idx] {
            case "(": pDepth += 1
            case ")": pDepth = max(0, pDepth - 1)
            case "[": bDepth += 1
            case "]": bDepth = max(0, bDepth - 1)
            case "<": aDepth += 1
            case ">": aDepth = max(0, aDepth - 1)
            case ":" where pDepth == 0 && bDepth == 0 && aDepth == 0:
                return idx
            default: break
            }
        }
        return nil
    }

    private static func identifierWords(in chars: [Character]) -> [String] {
        var words: [String] = []
        var i = 0
        while i < chars.count {
            guard isIdentStartChar(chars[i]) else { i += 1; continue }
            var end = i + 1
            while end < chars.count, isIdentChar(chars[end]) { end += 1 }
            words.append(String(chars[i..<end]))
            i = end
        }
        return words
    }
}
