#!/usr/bin/env bash
# P4 Persistence & Ledger M0.4 边界翻译 Gate 2（per docs/governance/m04-apperror-translation-gate.md；对齐 check_p1_apperror_gate.sh 3 规则）。
# 规则1：所有 throw 走 AppError 边界（token：AppError / *ErrorMapping.translate / CancellationError；sed 剥行内注释；无 bare-variable 旁路）。
# 规则2：public 方法/构造器（含 public convenience init）体内禁 raw 危险 try（transport/decoder/JSONDecoder/FileManager/任意 .decode/.write）。
# 规则3：含 raw 危险 try 的行 ±10 行内必有 perform / *ErrorMapping.translate / AppError。
set -euo pipefail
cd "$(dirname "$0")/.."

if [ $# -gt 0 ]; then
    TARGETS=("$@")
else
    ROOT="ios/Contracts/Sources/KlineTrainerPersistence"
    TARGETS=(
        "$ROOT/DefaultAppDB.swift"
        "$ROOT/DefaultAppDB+EpochRepository.swift"
        "$ROOT/Internal/EpochRepositoryImpl.swift"
        "$ROOT/Internal/EpochRepositoryImpl+Repair.swift"
        "$ROOT/Internal/SettingsDAOImpl.swift"
        "$ROOT/Internal/PendingReplayRepositoryImpl.swift"
        "$ROOT/Internal/PendingTrainingRepositoryImpl.swift"
        "$ROOT/Internal/RecordRepositoryImpl.swift"
        "$ROOT/AppContainer.swift"
        "$ROOT/DebugFixtures/AppContainer+DebugSeed.swift"
    )
fi

DANGER='try (await )?(transport|decoder|JSONDecoder|FileManager)[.(]|try [A-Za-z0-9_.]+\.(decode|write)\('
DANGER_AWK='try (await )?(transport|decoder|JSONDecoder|FileManager)[.(]|try [A-Za-z0-9_.]+\.(decode|write)[(]'

FAIL=0
for f in "${TARGETS[@]}"; do
    if [[ ! -f "$f" ]]; then echo "MISS: $f"; FAIL=1; continue; fi

    # === 规则1：throw 走 AppError ===
    while IFS= read -r line; do
        echo "$line" | grep -qE "(AppError|[A-Za-z]*ErrorMapping\.translate|CancellationError)" && continue
        echo "FAIL[规则1]: $f 非 AppError throw -> $line"; FAIL=1
    done < <(sed 's://.*::' "$f" | grep -nE "(^|[[:space:]])throw[[:space:]]" || true)

    # === 规则2：public 方法/构造器体内禁 raw 危险 try ===
    PUBLIC_BAD=$(awk -v danger="$DANGER_AWK" '
        /^[[:space:]]*public (convenience )?(func|init)/ { in_pub=1; depth=0 }
        in_pub==1 {
            n=gsub(/{/,"{"); m=gsub(/}/,"}"); depth += n - m
            l=$0; sub(/\/\/.*/,"",l)
            if (l ~ danger) print FILENAME ":" NR ": " $0
            if (depth<=0 && (n>0 || m>0)) { in_pub=0; depth=0 }
        }
    ' "$f")
    if [[ -n "$PUBLIC_BAD" ]]; then
        echo "FAIL[规则2]: $f public 方法/构造器体内 raw 危险 try（应走 private helper）："; echo "$PUBLIC_BAD"; FAIL=1
    fi

    # === 规则3：raw 危险 try 行 ±10 行内有翻译 ===
    while IFS= read -r ln; do
        ln="${ln%%:*}"
        start=$(( ln>10 ? ln-10 : 1 )); end=$(( ln+10 ))
        if ! sed -n "${start},${end}p" "$f" | grep -qE "perform|[A-Za-z]*ErrorMapping\.translate|AppError"; then
            echo "FAIL[规则3]: $f 行 $ln raw try 附近 ±10 行无 AppError 翻译"; FAIL=1
        fi
    done < <(sed 's://.*::' "$f" | grep -nE "$DANGER" || true)
done

if [[ $FAIL -eq 0 ]]; then
    echo "OK: P4 persistence boundary — all throws via AppError, zero public raw try leaks"
fi
exit $FAIL
