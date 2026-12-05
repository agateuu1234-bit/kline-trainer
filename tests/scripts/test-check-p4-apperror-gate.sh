#!/usr/bin/env bash
# 单测 check_p4_apperror_gate.sh：clean PASS；bare throw / bare-variable / inline comment / public func & public convenience init raw try / out-of-window FAIL。
set -euo pipefail
cd "$(dirname "$0")/../.."
GATE="scripts/check_p4_apperror_gate.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# case 1: clean
cat > "$TMP/clean.swift" <<'EOF'
public convenience init(url: URL) throws {
    do { _ = try Self.helper(url) }
    catch { throw (error as? AppError) ?? PersistenceErrorMapping.translate(error) }
}
private static func helper(_ url: URL) throws {
    do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    catch { throw PersistenceErrorMapping.translate(error) }
}
// throw NSError() —— comment ignored
EOF
if bash "$GATE" "$TMP/clean.swift" >/dev/null; then echo "PASS clean"; else echo "FAIL: clean should PASS"; exit 1; fi

# case 2: bare non-AppError throw
cat > "$TMP/dirty.swift" <<'EOF'
func d() throws { throw URLError(.timedOut) }
EOF
if bash "$GATE" "$TMP/dirty.swift" >/dev/null 2>&1; then echo "FAIL: dirty should FAIL"; exit 1; else echo "PASS dirty"; fi

# case 3: bare-variable bypass
cat > "$TMP/bypass.swift" <<'EOF'
func e() throws {
    let appErr = URLError(.timedOut)
    throw appErr
}
EOF
if bash "$GATE" "$TMP/bypass.swift" >/dev/null 2>&1; then echo "FAIL: bare-variable bypass should FAIL"; exit 1; else echo "PASS bypass"; fi

# case 4: inline comment bypass
cat > "$TMP/inline.swift" <<'EOF'
func f() throws { throw error // AppError
}
EOF
if bash "$GATE" "$TMP/inline.swift" >/dev/null 2>&1; then echo "FAIL: inline bypass should FAIL"; exit 1; else echo "PASS inline"; fi

# case 5: public func raw try leak
cat > "$TMP/raw_pub_func.swift" <<'EOF'
public func g() throws -> Int {
    return try JSONDecoder().decode(Int.self, from: Data())
}
EOF
if bash "$GATE" "$TMP/raw_pub_func.swift" >/dev/null 2>&1; then echo "FAIL: public func raw try should FAIL"; exit 1; else echo "PASS raw_pub_func"; fi

# case 6: public convenience init raw try leak
cat > "$TMP/raw_pub_conv_init.swift" <<'EOF'
public convenience init(dir: URL) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
}
EOF
if bash "$GATE" "$TMP/raw_pub_conv_init.swift" >/dev/null 2>&1; then echo "FAIL: public convenience init raw try should FAIL"; exit 1; else echo "PASS raw_pub_conv_init"; fi

# case 7: out-of-window raw try (>10 lines away from translation)
cat > "$TMP/out_of_window.swift" <<'EOF'
private func h(url: URL) throws -> Int {
    let v = try JSONDecoder().decode(Int.self, from: Data())
    let a = 1
    let b = 2
    let c = 3
    let d = 4
    let e = 5
    let f = 6
    let g = 7
    let h = 8
    let i = 9
    let j = 10
    let k = 11
    _ = (a, b, c, d, e, f, g, h, i, j, k)
    return v
}
EOF
if bash "$GATE" "$TMP/out_of_window.swift" >/dev/null 2>&1; then echo "FAIL: out-of-window raw try should FAIL"; exit 1; else echo "PASS out_of_window"; fi

echo "ALL PASS"
