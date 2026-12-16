# backend/tests/test_deployment_source_texts.py
"""P7 压缩包来源的五条文案守卫（spec §3.4「Mac 本地三个 v1 包 —— 明确作废为归档」）。

⭐ 这不是文档洁癖：P4 把产物重建成第 2 代之后，任何人照旧文案从 Mac 拷一次，
   就会把 v1 包盖回部署目录，而库里已是新指纹 ⇒ 完整性校验失败或 404，**收口闸却全绿**。

⚠️ **这条守卫挡得住什么、挡不住什么**（最终评审 Important 1；⛔ 别把它当成「回归防护」的全部）：
   · 挡得住：**原句照抄式回退** —— 把被禁的那句话原样写回作用域内任何一处。
   · ⛔ 挡不住：**任何改写式回退** —— 同义改写（「也可以从 Mac 拷一份」）、英文表述、
     把一句话拆成两行（判据逐行比对，跨行即失效）、全角/半角空格或不可见字符差异。
   这是**有意的取舍**（按段落匹配 markdown 的复杂度远高于收益，与 P3a 的 R10 同一形状），
   不是疏漏；但**任何人拿这条守卫下「已防住回退」的结论之前，必须知道它的边界只到这里**。

⛔ 作用域**不得写成全仓**：被禁的那句话在作用域之外仍必须逐字保留 —— 本片 spec 的论证段
   与变异条目、本片的计划文档、以及本文件自己的注释，都必须引用原句才说得清在禁什么。
   ⛔ **刻意不写「仓内共 N 处」这种含自身的总数**：每多写一句关于这句话的话，这个数就大一
   （spec §3.3 对 `INSERT INTO training_sets` 的计数连栽三轮，此处照办）。
"""
from __future__ import annotations

import io
import json
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent

RUNBOOKS = REPO_ROOT / "docs" / "runbooks"
DEPLOYMENT_MD = RUNBOOKS / "2026-08-24-qmt-nas-deployment.md"
MIG_0005_README = (
    REPO_ROOT / "backend" / "sql" / "migrations"
    / "0005_schema_version_fail_closed" / "README.md"
)
NAS_DESIGN = (REPO_ROOT / "docs" / "superpowers" / "specs"
              / "2026-08-14-qmt-nas-deployment-design.md")

# ⛔ 作用域 = 【会被人当操作依据的两类文本】：runbook（照着敲的）+ 那份部署设计（P7 的出处）。
#    ⛔ 不含 `docs/superpowers/specs/2026-09-01-*`（本片 spec）与 `docs/superpowers/plans/**`
#      ——它们是**论证与记述**，必须逐字引用被禁的原句才说得清在禁什么。
#    ⭐ 因为作用域已经把它们排除在外，**不需要**再写一份白名单（spec 里提到的白名单在这个
#      作用域下是空转的；本仓不写永远走不到的分支）。
_FORBIDDEN = "既可从 Mac scp"

# 改写后那句话的三个特征词，必须**同时**出现在同一行。
# ⛔ 不用单个词做判据：「只能」两个字在部署文档里到处都是。
_REWRITTEN_MARKERS = ("只能", "v1 审计归档", "不得再 scp 到部署目录")

_ARCHIVE_NOTE_MARKERS = ("~/qmt_trial_out/", "历史记述，非判据")

# ⛔ NAS handoff 目录那份**也是 v1**（与 Mac 那份 CRC32 逐字相同，是同一批包的两份副本）。
#    最终评审 I1：本片原先的订正只落在两行中的一行，而新规则偏偏把操作者指向了**未订正的那一行**。
_NAS_ARCHIVE_NOTE_MARKERS = ("kline-trainer-handoff-20260814", "历史记述，非判据")

# ⛔ 新规则禁止使用未重建的 v1 归档副本，且必须显式要求经 R4 核验/匹配 §2.5-e 后 active v2 handoff 目录才可作 P7 来源。
_P4_PRECONDITION_MARKERS = (
    "active v2 handoff",
    "v1 审计归档",
    "不得再 scp 到部署目录",
    "仅当 R4 复核/重出货均已完成且确认 active v2 handoff 目录匹配 §2.5-e 后方可作为 P7 来源",
)


def _find_p7_precondition_hits(lines: list[str]) -> list[str]:
    return [l for l in lines if all(m in l for m in _P4_PRECONDITION_MARKERS)]


def _scope_files():
    # ⚠️ spec §3.4 写的作用域是 glob `docs/superpowers/specs/2026-08-14-*`，这里**硬编码成单个文件路径**。
    #    实测今天该 glob 只命中这 1 个文件 ⇒ 当前等价；⛔ 日后若多一份 `2026-08-14-*` 的 spec，
    #    会被**静默**漏掉。
    files = [NAS_DESIGN]
    # ⚠️ 后缀白名单是**静默**的盲区：实测今天 `docs/runbooks/` 下 14 个文件全在这三种之内
    #    （8 个 .md / 2 个 .sh / 4 个 .sql）。⛔ 日后若往这里放 `.yml` / `.txt` / `.env` 之类
    #    **同样会被人照着敲**的文件，必须回来把后缀补进去 —— 漏掉不会报错，守卫照样全绿。
    files += [p for p in RUNBOOKS.rglob("*")
              if p.is_file() and p.suffix in (".md", ".sql", ".sh")]
    # ⛔ 防空转：目录被改名/移走时 `rglob` **静默返回空**（不报错），整条禁令守卫会从
    #    「扫十几个文件」退化成「扫 1 个」且照样全绿 —— 本仓「报 0 违反的扫描必须先证明
    #    它能报非 0」那一类。
    assert len(files) >= 2, f"作用域只收集到 {len(files)} 个文件 —— runbooks 目录是不是被改名/移走了？"
    return files


def test_p7_source_wording_no_longer_offers_the_mac_copy():
    """守卫①：作用域内不得再出现「既可从 Mac scp」这句旧文案。"""
    offenders = []
    for p in _scope_files():
        try:
            text = p.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError) as e:
            # ⛔ 不把「读不了」混进「不是目标」（本仓「守卫里一个 continue 混了两种含义」教训）：
            #    读不了必须**响**，否则一个权限错误会让整份文件静默退出作用域。
            raise AssertionError(f"作用域内的文件读不了，无法判定：{p} —— {e}") from e
        for i, line in enumerate(text.splitlines(), start=1):
            if _FORBIDDEN in line:
                offenders.append(f"{p.relative_to(REPO_ROOT).as_posix()}:{i}: {line.strip()[:120]}")
    assert not offenders, (
        "作用域内仍有「P7 既可从 Mac scp」这类文案 —— P4 重建后照它拷一次就会把 v1 包"
        "盖回部署目录，而收口闸全绿：\n" + "\n".join(offenders))


def test_rewritten_p7_source_rule_is_present():
    """守卫①的**正向对照（其一）**：改写后那句「只能从 NAS handoff 取」必须真的在，且恰好 1 行。

    ⚠️ 只有上面那条禁令的话，把 `:138` **整行删掉**同样能让它变绿 —— 那不是订正，是删证据。
    ⛔ 与下面那条**必须分成两个测试函数**：写在同一个函数里时，前一条 `assert` 先失败即中止，
       后一条根本不会执行 —— 两处被同一次编辑一起删掉时，失败信息只提得到前一处
       （本仓「两条判据互相掩盖」的成文教训）。
    """
    lines = NAS_DESIGN.read_text(encoding="utf-8").splitlines()
    rule = [l for l in lines if all(m in l for m in _REWRITTEN_MARKERS)]
    assert len(rule) == 1, (
        f"部署设计里「P7 只能从 NAS handoff 取 / Mac 副本仅作 v1 审计归档 / 不得再 scp 到部署目录」"
        f"应恰好 1 行，实测 {len(rule)} 行 —— 0 行 = 被整行删掉；>1 行 = 抄了两份（会各自漂移）")


def test_mac_copy_archive_note_is_present():
    """守卫①的**正向对照（其二）**：Mac 三个 zip 那行必须带「历史记述，非判据」标注，且恰好 1 行。

    ⚠️ 它独立成一个测试的理由见上一条的 docstring。
    """
    lines = NAS_DESIGN.read_text(encoding="utf-8").splitlines()
    note = [l for l in lines if all(m in l for m in _ARCHIVE_NOTE_MARKERS)]
    assert len(note) == 1, (
        f"Mac 三个 zip 那行应带「历史记述，非判据」标注且恰好 1 行，实测 {len(note)} 行 —— "
        f"少了它，P4 重建之后有人会拿那三个 v1 指纹当「应该是多少」的判据")


def test_nas_handoff_copy_archive_note_is_present():
    """守卫①的**正向对照（其三）**：NAS handoff 那行也必须带「历史记述，非判据」标注，且恰好 1 行。

    ⚠️ **最终评审 I1**：`:135`（Mac 副本）与 `:136`（NAS handoff 副本）的三个 CRC32 **逐字相同**
       —— 本就是同一批 v1 包的两份副本。原先只给前者加了标注，后者原样留着 ⇒
       「拿 v1 指纹当『应该是多少』」这个被消灭的风险，在下一行完好无损。
    """
    lines = NAS_DESIGN.read_text(encoding="utf-8").splitlines()
    note = [l for l in lines if all(m in l for m in _NAS_ARCHIVE_NOTE_MARKERS)]
    assert len(note) == 1, (
        f"NAS handoff 那行应带「历史记述，非判据」标注且恰好 1 行，实测 {len(note)} 行 —— "
        f"它与 Mac 那份是同一批 v1 包，少了标注就会有人拿那三个 v1 指纹当判据")


def test_p7_source_rule_carries_the_p4_precondition():
    """守卫①的**正向对照（其四）**：那条「只能从 handoff 取」的规则必须带 **P4 前置条件**。"""
    lines = NAS_DESIGN.read_text(encoding="utf-8").splitlines()
    hit = _find_p7_precondition_hits(lines)
    assert len(hit) == 1, (
        f"「P7 只能从 active v2 handoff 取」规则应带完整 R4 校验前置条件且恰好 1 行，实测 {len(hit)} 行"
    )


def test_p7_source_rule_rejects_deleted_r4_verification_clause():
    """负向对照：若把「仅当 R4 复核/重出货均已完成...匹配 §2.5-e 后方可作为 P7 来源」删掉，守卫必须当场失败。"""
    lines = NAS_DESIGN.read_text(encoding="utf-8").splitlines()
    mutated = [
        l.replace(
            "仅当 R4 复核/重出货均已完成且确认 active v2 handoff 目录匹配 §2.5-e 后方可作为 P7 来源",
            "",
        )
        for l in lines
    ]
    assert mutated != lines, "变异体锚点漂移"
    assert _find_p7_precondition_hits(mutated) == []


# ── 部署手册口令脱敏、Compose 配置隔离与唯一迁移入口守卫 ─────────────────

_SHELL_PUNCT_CHARS = ";&|<>\n()"
_OUTPUT_REDIR_OPS = frozenset({">", ">>", ">|", "<>", ">&", "&>", "&>>"})
_REDIR_OPS = _OUTPUT_REDIR_OPS | frozenset({"<", "<<", "<&"})
_SHELL_CONTROL_OPS = frozenset({"&&", "||", ";", "|", "&", "\n", "(", ")"})
_ASSIGNMENT_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=.*", re.DOTALL)
_ENV_ARG_FLAGS = frozenset({"-u", "--unset", "-C", "--chdir", "-S", "--split-string"})
_ENV_BOOL_FLAGS = frozenset({"-i", "--ignore-environment", "-0", "--null", "-v", "--debug"})
_SHELL_PREFIX_KEYWORDS = frozenset(
    {"if", "then", "elif", "else", "while", "until", "do", "!", "{", "time", "command", "exec"}
)
_SSH_ARG_OPTS = frozenset("bcDEeFIiJLlmOopQRSWw")
_DOCKER_VALUE_FLAGS = frozenset(
    {
        "-H", "--host", "-c", "--context", "--config", "-l", "--log-level",
        "--tlscacert", "--tlscert", "--tlskey",
        "-f", "--file", "-p", "--project-name", "--project-directory",
        "--env-file", "--profile", "--ansi", "--progress", "--parallel",
    }
)
_PY_COMPOSE_ECHO_RE = re.compile(
    r"(?:sys\.stdin\.read|sys\.stdout\.(?:write|writelines)|shutil\.copyfileobj|"
    r"\bfor\s+\w+\s+in\s+sys\.stdin\b|\b(?:list|tuple)\s*\(\s*sys\.stdin\b|"
    r"\.join\s*\(\s*sys\.stdin\b|\bjson\.dumps?\s*\(|\bpprint\b|"
    r"print\s*\([^)]*(?:\bcfg\b|\bdsn\b|\bpw\b|DATABASE_URL|POSTGRES_PASSWORD|sys\.stdin))"
)
_PSQL_SECRET_ARGV_RE = re.compile(
    r"\bpsql\b[^\n]*(?:\$\{?(?:DATABASE_URL|POSTGRES_PASSWORD|PW)\}?|postgresql://|postgres://)"
)
_PY_ASSERT_RE = re.compile(r"^\s*assert\b", re.MULTILINE)
_COMPOSE_CONFIG_RAW_RE = re.compile(
    r"(?:^|[\s`($;&|\"'])(?:[^\s\"'`($;&|]+/)?docker(?:\s+(?:[^\n]*?\s+)?compose|-compose)\s+(?:[^\n]*?\s+)?config(?=$|[\s`)\";&|'])"
)
_REQUIRED_DEPLOYMENT_SENTINELS = (
    "PORTS_OK",
    "AUTH_POS_OK",
    "AUTH_NEG_OK",
    "BAD_DB_TARGET",
    "POSTGRES_DB",
    "POSTGRES_USER",
    "re.fullmatch",
    "PGPASSWORD",
    "set -o pipefail",
    "grep -qx 'name: kline-trainer' \"$DIR/docker-compose.yml\"",
    "set -C",
    "test ! -e",
    "triage.sql",
    "S-PRE0005",
    "S-UNKNOWN",
    "reservable_rows",
)


def _iter_code_blocks(lines: list[str]) -> list[tuple[int, list[str]]]:
    """提取部署手册所有围栏代码块 `(起始行号, 行列表)`。"""
    blocks: list[tuple[int, list[str]]] = []
    in_fence = False
    start_line = 0
    cur: list[str] = []
    for lineno, raw in enumerate(lines, start=1):
        if raw.strip().startswith("```"):
            if in_fence:
                blocks.append((start_line, cur))
                cur = []
                in_fence = False
            else:
                in_fence = True
                start_line = lineno + 1
            continue
        if in_fence:
            cur.append(raw)
    return blocks


def _advance_shell_state(
    raw: str, *, in_sq: bool, in_dq: bool
) -> tuple[bool, bool, bool]:
    """扫描单行 shell 文本，返回更新后的 `(in_sq, in_dq, trailing_backslash)`。"""
    i = 0
    n = len(raw)
    trailing_bs = False
    while i < n:
        ch = raw[i]
        if in_sq:
            if ch == "'":
                in_sq = False
            i += 1
            continue
        if in_dq:
            if ch == "\\":
                if i + 1 < n:
                    i += 2
                    continue
                trailing_bs = True
                i += 1
                continue
            if ch == '"':
                in_dq = False
            i += 1
            continue
        if ch == "\\":
            if i + 1 < n:
                i += 2
                continue
            trailing_bs = True
            i += 1
            continue
        if ch == "'":
            in_sq = True
        elif ch == '"':
            in_dq = True
        elif ch == "#" and (i == 0 or raw[i - 1].isspace()):
            break
        i += 1
    return in_sq, in_dq, trailing_bs


def _iter_deployment_command_lines(lines: list[str]) -> list[tuple[int, str]]:
    """提取部署手册代码块内（或行首 shell 调用）的逻辑命令（跟踪 `'`/`"` 引号跨行与 `\\` 续行）。"""
    logical: list[tuple[int, str]] = []
    in_fence = False
    buf = ""
    buf_start = 0
    in_sq = False
    in_dq = False
    pending_sep = ""

    def _flush() -> None:
        nonlocal buf, buf_start, in_sq, in_dq, pending_sep
        if buf:
            logical.append((buf_start, buf))
            buf = ""
            buf_start = 0
        in_sq = False
        in_dq = False
        pending_sep = ""

    for lineno, raw in enumerate(lines, start=1):
        stripped = raw.strip()
        if stripped.startswith("```"):
            _flush()
            in_fence = not in_fence
            continue
        if not buf:
            if stripped.startswith("#") or not stripped:
                continue
            is_cmd_line = in_fence or stripped.startswith(
                ("ssh ", "docker ", "psql ", "rsync ", "curl ", "env ")
            )
            if not is_cmd_line:
                continue
            buf_start = lineno
        in_sq, in_dq, trailing_bs = _advance_shell_state(
            raw, in_sq=in_sq, in_dq=in_dq
        )
        segment = raw.rstrip()[:-1].rstrip() if trailing_bs else raw
        if not buf:
            buf = segment
        else:
            buf = f"{buf}{pending_sep}{segment.lstrip() if pending_sep == ' ' else segment}"
        if in_sq or in_dq or trailing_bs:
            pending_sep = " " if trailing_bs else "\n"
            continue
        _flush()
    _flush()
    return logical


class _TrackedShellStream:
    """包装字符串流并记录 `shlex` 是否处于未加引号的标点态 (`state == 'c'`)。"""

    def __init__(self, text: str) -> None:
        self._buf = io.StringIO(text)
        self.lex: shlex.shlex | None = None
        self.unquoted_punct = False

    def read(self, n: int = -1) -> str:
        if self.lex is not None and self.lex.state == "c":
            self.unquoted_punct = True
        return self._buf.read(n)

    def readline(self) -> str:
        return self._buf.readline()


def _consume_backslash_escape(text: str, i: int, out: list[str]) -> int:
    """处理反斜杠续行（折叠为紧邻续接）或普通转义字符（调用方已保证 `i + 1 < len(text)`）。"""
    if text[i + 1] != "\n":
        out.append(text[i : i + 2])
    return i + 2


def _preprocess_shell_for_shlex(text: str) -> str:
    """按 POSIX 引号规则折叠单引号外的 `\\\\\\n` 续行，并剥离 `#` 注释正文但保留换行分隔符。"""
    out: list[str] = []
    i = 0
    n = len(text)
    in_sq = False
    in_dq = False
    while i < n:
        ch = text[i]
        if in_sq:
            out.append(ch)
            if ch == "'":
                in_sq = False
            i += 1
            continue
        if ch == "\\" and i + 1 < n:
            i = _consume_backslash_escape(text, i, out)
            continue
        if in_dq:
            out.append(ch)
            if ch == '"':
                in_dq = False
            i += 1
            continue
        if ch == "'":
            in_sq = True
        elif ch == '"':
            in_dq = True
        elif ch == "#" and (i == 0 or text[i - 1].isspace() or text[i - 1] in _SHELL_PUNCT_CHARS):
            while i < n and text[i] != "\n":
                i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _tokenize_shell_pipelines(text: str) -> list[list[list[tuple[str, bool]]]]:
    """使用 stdlib `shlex` 将 shell 文本拆分为 `[pipeline -> [simple_cmd -> [(tok, unquoted_punct)]]]`。"""
    stream = _TrackedShellStream(_preprocess_shell_for_shlex(text))
    lex = shlex.shlex(stream, posix=True, punctuation_chars=_SHELL_PUNCT_CHARS)
    stream.lex = lex
    # 保持 $NAS / user@host / PATH=$PATH 为完整词元，同时继续按 ;&|<>\n() 切分未加引号标点
    # _preprocess_shell_for_shlex 已剥离词界 # 注释，此处禁掉 commenters 防止 /srv/releases#1 被截断
    lex.whitespace_split = True
    lex.whitespace = " \t\r"
    lex.commenters = ""

    pipelines: list[list[list[tuple[str, bool]]]] = []
    cur_pipeline: list[list[tuple[str, bool]]] = [[]]

    def _flush_pipeline() -> None:
        nonlocal cur_pipeline
        if any(cur_pipeline):
            pipelines.append(cur_pipeline)
        cur_pipeline = [[]]

    while True:
        stream.unquoted_punct = False
        tok = lex.get_token()
        if tok is lex.eof:
            break
        is_punct = stream.unquoted_punct
        if is_punct:
            if tok in _REDIR_OPS:
                cur_pipeline[-1].append((tok, True))
                continue
            if tok.rstrip("\n") == "|":
                cur_pipeline.append([])
                continue
            _flush_pipeline()
            continue
        cur_pipeline[-1].append((tok, False))
    _flush_pipeline()
    return pipelines


def _strip_redirections(
    tokens: list[tuple[str, bool]],
) -> tuple[list[str], list[tuple[str | None, str, str]]]:
    """剥离简单命令中的文件描述符与 I/O 重定向，返回 `(argv, redirs)`。"""
    argv: list[str] = []
    redirs: list[tuple[str | None, str, str]] = []
    i = 0
    n = len(tokens)
    while i < n:
        tok, is_punct = tokens[i]
        if is_punct and tok in _REDIR_OPS:
            fd = argv.pop() if argv and argv[-1].isdigit() else None
            target = ""
            if i + 1 < n and not tokens[i + 1][1]:
                target = tokens[i + 1][0]
                i += 2
            else:
                i += 1
            redirs.append((fd, tok, target))
            continue
        argv.append(tok)
        i += 1
    return argv, redirs


def _consume_command_prefix(argv: list[str], idx: int) -> tuple[int, bool]:
    """解析 `command [opts]` 前缀；遇到 `-v`/`-V` 查找模式时返回 `(start_idx, True)` 停止剥离。"""
    start_idx = idx
    n = len(argv)
    idx += 1
    while idx < n and argv[idx].startswith("-"):
        flag = argv[idx]
        if flag == "--":
            return idx + 1, False
        if "v" in flag[1:] or "V" in flag[1:]:
            return start_idx, True
        if flag == "-p":
            idx += 1
            continue
        break
    return idx, False


def _consume_exec_prefix(argv: list[str], idx: int) -> int:
    """消费 `exec [-cl] [-a name] [--]` 前缀参数。"""
    n = len(argv)
    idx += 1
    while idx < n and argv[idx].startswith("-"):
        flag = argv[idx]
        if flag == "--":
            return idx + 1
        if flag == "-a":
            idx += 2 if idx + 1 < n else 1
            continue
        idx += 1
    return idx


def _consume_shell_prefix_keyword(argv: list[str], idx: int) -> tuple[int, bool]:
    """消费一条前导 shell 复合/内建关键字；返回 `(next_idx, should_stop)`。"""
    tok = argv[idx]
    if tok == "time":
        nxt = idx + 1
        return (nxt + 1 if nxt < len(argv) and argv[nxt] == "-p" else nxt), False
    if tok == "command":
        return _consume_command_prefix(argv, idx)
    if tok == "exec":
        return _consume_exec_prefix(argv, idx), False
    return idx + 1, False


def _consume_env_flags(argv: list[str], idx: int) -> int:
    """消费 `env` 包装参数与内置选项，停在被包装可执行文件名下标。"""
    n = len(argv)
    idx += 1
    while idx < n:
        flag = argv[idx]
        if flag == "--":
            return idx + 1
        if flag in _ENV_ARG_FLAGS:
            idx += 2
            continue
        if any(flag.startswith(f + "=") for f in _ENV_ARG_FLAGS if f.startswith("--")) or (
            flag.startswith(("-u", "-C", "-S")) and len(flag) > 2
        ):
            idx += 1
            continue
        if flag in _ENV_BOOL_FLAGS or (flag.startswith("-") and not _ASSIGNMENT_RE.fullmatch(flag)):
            idx += 1
            continue
        break
    return idx


def _strip_env_and_assignments(
    argv: list[str], *, allow_shell_prefixes: bool = True
) -> list[str]:
    """剥离前导 `VAR=val` 赋值、`env` 包装参数，以及（可选）前导 shell 复合/前缀关键字。"""
    idx = 0
    n = len(argv)
    while idx < n:
        tok = argv[idx]
        if allow_shell_prefixes and tok in _SHELL_PREFIX_KEYWORDS:
            idx, stop = _consume_shell_prefix_keyword(argv, idx)
            if stop:
                break
            continue
        if _ASSIGNMENT_RE.fullmatch(tok):
            idx += 1
            continue
        if os.path.basename(tok) == "env":
            idx = _consume_env_flags(argv, idx)
            continue
        break
    return argv[idx:]


def _skip_ssh_options(argv: list[str]) -> int:
    """跳过 `ssh` 自身选项标志，返回远端 host 目标词元的下标。"""
    idx = 1
    n = len(argv)
    while idx < n:
        tok = argv[idx]
        if tok == "--":
            return idx + 1
        if not (tok.startswith("-") and len(tok) > 1):
            break
        arg_pos = next((pos for pos, ch in enumerate(tok[1:]) if ch in _SSH_ARG_OPTS), None)
        idx += 1 if (arg_pos is None or arg_pos + 2 < len(tok)) else 2
    return idx


def _extract_ssh_remote_command(argv: list[str]) -> str | None:
    """从已剥离前导 `env`/赋值的 `ssh` 参数列表中提取远端命令文本。"""
    idx = _skip_ssh_options(argv)
    if idx >= len(argv):
        return None
    remote_tokens = argv[idx + 1 :]
    if not remote_tokens:
        return None
    if len(remote_tokens) == 1:
        return remote_tokens[0]
    parts = [
        shlex.quote(tok)
        if (
            not any(ch.isspace() for ch in tok)
            and tok not in _SHELL_CONTROL_OPS
            and any(ch in _SHELL_PUNCT_CHARS for ch in tok)
        )
        else tok
        for tok in remote_tokens
    ]
    return " ".join(parts)


def _parse_docker_compose_config(argv: list[str]) -> tuple[bool, bool]:
    """识别 `docker ... compose ... config` 命令，返回 `(is_compose_config, has_format_json)`。"""
    if not argv or os.path.basename(argv[0]) != "docker":
        return False, False
    positional: list[tuple[int, str]] = []
    i = 1
    n = len(argv)
    while i < n:
        tok = argv[i]
        if tok.startswith("-"):
            if "=" not in tok and tok in _DOCKER_VALUE_FLAGS and i + 1 < n:
                i += 2
            else:
                i += 1
            continue
        positional.append((i, tok))
        i += 1
    config_idx: int | None = None
    for k, (_idx, subcmd) in enumerate(positional):
        if subcmd == "compose" and k + 1 < len(positional) and positional[k + 1][1] == "config":
            config_idx = positional[k + 1][0]
            break
    if config_idx is None:
        return False, False
    fmt_val: str | None = None
    j = config_idx + 1
    while j < n:
        tok = argv[j]
        if tok.startswith("--format="):
            fmt_val = tok.split("=", 1)[1]
        elif tok == "--format" and j + 1 < n:
            fmt_val = argv[j + 1]
            j += 2
            continue
        j += 1
    return True, fmt_val == "json"


def _has_compose_config_text(text: str) -> bool:
    """递归判断一段 shell 文本（含 `ssh` 远端载荷）是否包含 `docker ... compose ... config` 调用。"""
    try:
        pipelines = _tokenize_shell_pipelines(text)
    except ValueError:
        return bool(_COMPOSE_CONFIG_RAW_RE.search(text))
    for pipeline in pipelines:
        for cmd_tokens in pipeline:
            raw_argv, _ = _strip_redirections(cmd_tokens)
            argv = _strip_env_and_assignments(raw_argv)
            if not argv:
                continue
            if os.path.basename(argv[0]) == "ssh":
                remote = _extract_ssh_remote_command(argv)
                if remote and _has_compose_config_text(remote):
                    return True
                continue
            is_cfg, _ = _parse_docker_compose_config(argv)
            if is_cfg:
                return True
    return False


def _has_forbidden_compose_redirection(redirs: list[tuple[str | None, str, str]]) -> bool:
    """检查是否存在非 `2>/dev/null` 的输出重定向或文件描述符复制。"""
    return any(
        (fd in (None, "1") and op in {">", ">>", ">|", "<>", ">&"})
        or op in {"&>", "&>>"}
        or (
            op in _OUTPUT_REDIR_OPS
            and not (fd == "2" and op in {">", ">>", ">|"} and target == "/dev/null")
        )
        for fd, op, target in redirs
    )


def _validate_compose_config_step(
    parsed_cmds: list[tuple[list[str], list[tuple[str | None, str, str]]]],
    idx: int,
    *,
    has_fmt_json: bool,
    context: str,
    violations: list[str],
) -> bool:
    """校验单条 `docker compose config` 命令及其紧邻下游 `python3` 脱敏消费者，返回是否命中回显违规。"""
    raw_argv, redirs = parsed_cmds[idx]
    if _has_forbidden_compose_redirection(redirs):
        violations.append(
            f"{context}: 禁止对 docker compose config 使用非 2>/dev/null 的输出重定向或文件描述符复制：{' '.join(raw_argv)[:120]}"
        )
    if not has_fmt_json or idx + 1 >= len(parsed_cmds):
        violations.append(
            f"{context}: 未经远端 --format json | python3 脱敏解析直接输出 docker compose config：{' '.join(raw_argv)[:120]}"
        )
        return False
    next_raw_argv, _ = parsed_cmds[idx + 1]
    # 下游管道消费者仅允许前导 VAR=val 与 env 包装，绝不允许 command [-v/-V]/shell 关键字冒充 python3
    next_argv = _strip_env_and_assignments(next_raw_argv, allow_shell_prefixes=False)
    if not next_argv or os.path.basename(next_argv[0]) != "python3":
        violations.append(
            f"{context}: 未经远端 --format json | python3 脱敏解析直接输出 docker compose config：{' '.join(raw_argv)[:120]}"
        )
        return False
    recorded_echo = False
    if any(_PY_COMPOSE_ECHO_RE.search(tok) for tok in next_argv) or _PY_COMPOSE_ECHO_RE.search(
        " ".join(next_argv)
    ):
        recorded_echo = True
        violations.append(
            f"{context}: 命令行管道 python3 消费者不得回显完整 stdin / stdout 复制 / cfg / dsn / pw / json.dump(s) / pprint"
        )
    if any(_PY_ASSERT_RE.search(tok) for tok in next_argv):
        violations.append(
            f"{context}: 命令行内联 python3 门控禁止使用可被 PYTHONOPTIMIZE 静默跳过的 assert 语句"
        )
    return recorded_echo


def _inspect_shell_text_for_compose_leaks(
    text: str, *, context: str, violations: list[str]
) -> tuple[bool, int, bool]:
    """按 `shlex` 管线递归校验所有 `docker compose config` 调用；在每一层执行本地 raw-vs-parsed 奇偶守卫。"""
    recorded_echo = False
    parsed_compose_count = 0
    local_parsed_count = 0
    had_parse_error = False
    local_non_ssh_argvs: list[list[str]] = []
    try:
        pipelines = _tokenize_shell_pipelines(text)
    except ValueError as exc:
        if _COMPOSE_CONFIG_RAW_RE.search(text):
            violations.append(
                f"{context}: 含 docker compose config 的命令存在未闭合引号/转义，无法安全解析：{exc}"
            )
        return False, 0, True

    for pipeline in pipelines:
        parsed_cmds = [_strip_redirections(cmd) for cmd in pipeline]
        for idx, (raw_argv, redirs) in enumerate(parsed_cmds):
            argv = _strip_env_and_assignments(raw_argv)
            redir_targets = [target for _, _, target in redirs if target]
            if argv and os.path.basename(argv[0]) == "ssh":
                remote = _extract_ssh_remote_command(argv)
                if remote:
                    child_echo, child_count, child_err = _inspect_shell_text_for_compose_leaks(
                        remote, context=context, violations=violations
                    )
                    recorded_echo = recorded_echo or child_echo
                    parsed_compose_count += child_count
                    had_parse_error = had_parse_error or child_err
                    if redir_targets:
                        local_non_ssh_argvs.append(redir_targets)
                    continue
            local_non_ssh_argvs.append(raw_argv + redir_targets)
            if not argv:
                continue
            is_cfg, has_fmt_json = _parse_docker_compose_config(argv)
            if not is_cfg:
                continue
            local_parsed_count += 1
            parsed_compose_count += 1
            if _validate_compose_config_step(
                parsed_cmds,
                idx,
                has_fmt_json=has_fmt_json,
                context=context,
                violations=violations,
            ):
                recorded_echo = True
    local_raw_count = sum(
        len(_COMPOSE_CONFIG_RAW_RE.findall(" ".join(ra)))
        for ra in local_non_ssh_argvs
    )
    if local_parsed_count < local_raw_count:
        violations.append(
            f"{context}: 存在未被安全管线解析覆盖的 docker compose config 调用（raw={local_raw_count}, parsed={local_parsed_count}）"
        )
    return recorded_echo, parsed_compose_count, had_parse_error


def _find_deployment_secret_leaks(lines: list[str]) -> list[str]:
    violations: list[str] = []
    for lineno, line in _iter_deployment_command_lines(lines):
        recorded_echo, _, _ = _inspect_shell_text_for_compose_leaks(
            line, context=f"line {lineno}", violations=violations
        )
        if not recorded_echo and _has_compose_config_text(line) and _PY_COMPOSE_ECHO_RE.search(line):
            violations.append(
                f"line {lineno}: 命令行管道 python3 消费者不得回显完整 stdin / stdout 复制 / cfg / dsn / pw / json.dump(s) / pprint"
            )
        if "python3" in line and _PY_ASSERT_RE.search(line):
            violations.append(
                f"line {lineno}: 命令行内联 python3 门控禁止使用可被 PYTHONOPTIMIZE 静默跳过的 assert 语句"
            )
        if _PSQL_SECRET_ARGV_RE.search(line):
            violations.append(
                f"line {lineno}: 禁止把含口令 DATABASE_URL / 口令变量直接放进 psql 命令行参数：{line.strip()[:120]}"
            )
    for start_line, block_lines in _iter_code_blocks(lines):
        block_text = "\n".join(block_lines)
        if _has_compose_config_text(block_text) and _PY_COMPOSE_ECHO_RE.search(block_text):
            violations.append(
                f"block@{start_line}: 管道 python3 消费者不得回显完整 stdin / stdout 复制 / cfg / dsn / pw / json.dump(s) / pprint"
            )
        if "python3" in block_text and _PY_ASSERT_RE.search(block_text):
            violations.append(
                f"block@{start_line}: 内联 python3 门控禁止使用可被 PYTHONOPTIMIZE 静默跳过的 assert 语句"
            )
    return violations


def test_deployment_commands_never_leak_compose_json_or_dsn_in_psql_argv():
    """部署手册中所有命令不得裸打 docker compose config、回显敏感字段、放行 assert 门控或把 DSN/口令放进 psql 参数。"""
    lines = DEPLOYMENT_MD.read_text(encoding="utf-8").splitlines()
    leaks = _find_deployment_secret_leaks(lines)
    assert not leaks, "部署手册存在口令/配置泄露或 PYTHONOPTIMIZE 绕过风险：\n  " + "\n  ".join(leaks)


def test_deployment_has_required_sanitized_gates_and_rollout_sentinels():
    """部署手册必须包含脱敏端口/认证哨兵、noclobber 防覆写、project name 锁死与五态分诊门控。"""
    text = DEPLOYMENT_MD.read_text(encoding="utf-8")
    missing = [s for s in _REQUIRED_DEPLOYMENT_SENTINELS if s not in text]
    assert not missing, f"部署手册缺少必要门控/脱敏哨兵：{missing}"
    assert "`WT` = 本机仓库**根目录**的绝对路径" in text, "P4 $WT 定义尚未修正为仓库根目录"
    assert "里 `backend` 目录的绝对路径" not in text, "P4 $WT 仍残留旧误述"


def test_deployment_secret_guard_rejects_raw_compose_config_and_dsn_in_psql_argv():
    """负向对照：裸打印 compose config、围栏内外（含跨行引号）python3 管道回显/复制、跨行 psql DSN 参数及内联 assert 均必被守卫抓出。"""
    cases = [
        ("unfenced_raw_config", ['ssh $NAS "cd $DIR && docker compose config --format json"']),
        ("fenced_config_head", ["```bash", 'ssh $NAS "docker compose -f $DIR/docker-compose.yml config" | head -1', "```"]),
        ("psql_dsn_var", ['ssh $NAS "docker exec -i kline-trainer-db-1 psql \\"$DATABASE_URL\\" -c \'SELECT 1;\'"']),
        ("psql_uri_pw", ['psql "postgresql://kline:$PW@db:5432/kline_trainer" -c "SELECT 1;"']),
        ("psql_multiline_bs", ["psql \\", '  "$DATABASE_URL" \\', "  -c 'SELECT 1;'"]),
        ("fenced_stdin_read", ["```bash", 'ssh $NAS "cd $DIR && docker compose config --format json | python3 -c \'import sys; print(sys.stdin.read())\'"', "```"]),
        ("fenced_print_cfg", ["```bash", 'ssh $NAS "cd $DIR && docker compose config --format json | python3 -c \'import json,sys; cfg=json.load(sys.stdin); print(cfg)\'"', "```"]),
        ("fenced_json_dumps", ["```bash", 'ssh $NAS "cd $DIR && docker compose config --format json | python3 -c \'import json,sys; d=json.load(sys.stdin); print(json.dumps(d))\'"', "```"]),
        ("fenced_stdout_writelines", ["```bash", 'ssh $NAS "cd $DIR && docker compose config --format json | python3 -c \'import sys; sys.stdout.writelines(sys.stdin)\'"', "```"]),
        ("fenced_copyfileobj", ["```bash", 'ssh $NAS "cd $DIR && docker compose config --format json | python3 -c \'import shutil,sys; shutil.copyfileobj(sys.stdin, sys.stdout)\'"', "```"]),
        ("fenced_assert", ["```bash", 'ssh $NAS "python3 -c \'', "assert True", "'\"", "```"]),
        ("unfenced_single_line_echo", ['ssh $NAS "docker compose config --format json | python3 -c \'import sys; print(sys.stdin.read())\'"']),
        (
            "unfenced_multiline_quoted_echo",
            [
                'ssh $NAS "docker compose config --format json | python3 -c \'',
                "import sys",
                "sys.stdout.writelines(sys.stdin)",
                "'\"",
            ],
        ),
        (
            "unfenced_multiline_quoted_assert",
            [
                'ssh $NAS "python3 -c \'',
                "assert True",
                "'\"",
            ],
        ),
        (
            "fenced_multiline_sanitized_then_raw_config",
            [
                "```bash",
                'ssh $NAS "',
                "  docker compose --project-name kline-trainer config --format json | env -u PYTHONOPTIMIZE python3 -c '",
                "import json, sys",
                'print(\\"PORTS_OK\\")',
                "'",
                "  docker compose config --format json",
                '"',
                "```",
            ],
        ),
        (
            "unfenced_multiline_raw_then_sanitized_config",
            [
                'ssh $NAS "',
                "  docker compose config --format json",
                "  docker compose --project-name kline-trainer config --format json | python3 -c '",
                "import json, sys",
                'print(\\"PORTS_OK\\")',
                "'",
                '"',
            ],
        ),
        (
            "sameline_sanitized_and_raw_config",
            [
                'ssh $NAS "docker compose config --format json | python3 -c \'print(1)\' && docker compose config --format json"',
            ],
        ),
        (
            "sameline_raw_then_unrelated_pipe",
            [
                'ssh $NAS "docker compose config --format json; echo ok | python3 -c \'print(1)\'"',
            ],
        ),
        (
            "piped_via_tee_before_python3",
            [
                'ssh $NAS "docker compose config --format json | tee /tmp/cfg.json | python3 -c \'print(1)\'"',
            ],
        ),
        (
            "unfenced_sq_multiline_sanitized_then_raw_config",
            [
                "ssh $NAS '",
                '  docker compose --project-name kline-trainer config --format json | python3 -c "print(\\"PORTS_OK\\")"',
                "  docker compose config --format json",
                "'",
            ],
        ),
        (
            "ssh_sq_quoted_amp_raw_config",
            [
                """ssh $NAS 'docker compose -f "/srv/R&D/compose.yml" config --format json'""",
            ],
        ),
        (
            "ssh_dq_nested_sq_punct_raw_config",
            [
                r'''ssh $NAS "docker compose -f '/srv/R&D/a;b|c.yml' config --format json"''',
            ],
        ),
        (
            "direct_quoted_amp_raw_config",
            [
                r'''docker compose -f "/srv/R&D/compose.yml" config --format json''',
            ],
        ),
        (
            "ssh_unwrapped_quoted_amp_raw_config",
            [
                """ssh $NAS docker compose -f "/srv/R&D/compose.yml" config --format json""",
            ],
        ),
        (
            "stdout_redirect_to_file_raw_config",
            [
                """docker compose config --format json > /tmp/leak.json | python3 -c 'print(1)'""",
            ],
        ),
        (
            "ssh_streaming_raw_json_to_local_python3",
            [
                r'''ssh $NAS "docker compose config --format json" | python3 -c 'print("PORTS_OK")' ''',
            ],
        ),
        (
            "quoted_pipe_operator_bypass",
            [
                r'''ssh $NAS "docker compose config --format json '|' python3 -c 'print(1)'"''',
            ],
        ),
        (
            "unbalanced_quote_compose_config",
            [
                'ssh $NAS "docker compose config --format json',
            ],
        ),
        (
            "ssh_if_raw_config",
            [
                """ssh $NAS 'if docker compose config --format json; then :; fi'""",
            ],
        ),
        (
            "ssh_midword_hash_raw_config",
            [
                """ssh $NAS 'cd /srv/releases#1 && docker compose config --format json'""",
            ],
        ),
        (
            "ssh_cmdsub_raw_config",
            [
                """ssh $NAS 'OUT=$(docker compose config --format json)'""",
            ],
        ),
        (
            "ssh_backtick_raw_config",
            [
                """ssh $NAS 'OUT=`docker compose config --format json`'""",
            ],
        ),
        (
            "ssh_bash_c_raw_config",
            [
                """ssh $NAS 'bash -c "docker compose config --format json"'""",
            ],
        ),
        (
            "ssh_pipe_command_v_python3",
            [
                """ssh $NAS "docker compose config --format json | command -v python3" """,
            ],
        ),
        (
            "ssh_pipe_command_cap_v_python3",
            [
                """ssh $NAS "docker compose config --format json | command -V python3" """,
            ],
        ),
        (
            "ssh_pipe_command_pv_python3",
            [
                """ssh $NAS "docker compose config --format json | command -pv python3" """,
            ],
        ),
        (
            "ssh_pipe_command_plain_python3",
            [
                """ssh $NAS "docker compose config --format json | command python3 -c 'print(1)'" """,
            ],
        ),
        (
            "ssh_redir_target_cmdsub_raw_config",
            [
                """ssh $NAS 'cat < "$(docker compose config --format json >&2; printf /dev/null)"'""",
            ],
        ),
        (
            "ssh_redirect_stdout_1gt2",
            [
                r'''ssh $NAS 'docker compose config --format json 1>&2 | python3 -c "print(\"PORTS_OK\")"' ''',
            ],
        ),
        (
            "ssh_redirect_stdout_gt_amp_2",
            [
                r'''ssh $NAS 'docker compose config --format json >&2 | python3 -c "print(\"PORTS_OK\")"' ''',
            ],
        ),
        (
            "ssh_redirect_combined_amp_gt",
            [
                r'''ssh $NAS 'docker compose config --format json &> /tmp/out | python3 -c "print(\"PORTS_OK\")"' ''',
            ],
        ),
        (
            "ssh_redirect_stderr_to_file",
            [
                r'''ssh $NAS 'docker compose config --format json 2>/tmp/leak.err | python3 -c "print(\"PORTS_OK\")"' ''',
            ],
        ),
        (
            "ssh_redirect_stdout_to_dev_null",
            [
                r'''ssh $NAS 'docker compose config --format json > /dev/null | python3 -c "print(\"PORTS_OK\")"' ''',
            ],
        ),
        (
            "ssh_bash_c_abs_docker_raw_config",
            [
                """ssh $NAS "bash -c '/usr/bin/docker compose config --format json'" """,
            ],
        ),
        (
            "ssh_bash_c_abs_docker_compose_raw_config",
            [
                """ssh $NAS "bash -c '/usr/local/bin/docker-compose config --format json'" """,
            ],
        ),
        (
            "ssh_redir_target_cmdsub_abs_docker_raw_config",
            [
                """ssh $NAS 'cat < "$(/usr/bin/docker compose config --format json >&2; printf /dev/null)"'""",
            ],
        ),
    ]
    for label, snippet in cases:
        hits = _find_deployment_secret_leaks(snippet)
        assert hits, f"负向用例 {label} 未被守卫拦截：{snippet!r}"

    # 混合用例须精确命中 1 条裸调用且不误伤同脚本内合法脱敏管道
    cases_by_label = dict(cases)
    for mixed_label in (
        "fenced_multiline_sanitized_then_raw_config",
        "unfenced_multiline_raw_then_sanitized_config",
        "sameline_sanitized_and_raw_config",
        "unfenced_sq_multiline_sanitized_then_raw_config",
    ):
        mixed_hits = _find_deployment_secret_leaks(cases_by_label[mixed_label])
        assert len(mixed_hits) == 1, f"混合脚本 {mixed_label} 预期仅报 1 条裸调用违规，实际：{mixed_hits}"
        assert "--project-name kline-trainer" not in mixed_hits[0]
        assert "docker compose config --format json" in mixed_hits[0]

    # 正向对照：单条跨行反斜杠续行 + 多行 python3 -c 脱敏管道、管道符后跨行写法，以及路径含引号内 & 的合法远端管道均不得误报
    valid_multiline = [
        "```bash",
        'ssh $NAS "cd $DIR && docker compose \\',
        "  --project-name kline-trainer \\",
        "  -f $DIR/docker-compose.yml \\",
        "  config --format json \\",
        "  | env -u PYTHONOPTIMIZE python3 -c '",
        "import json, sys",
        'cfg = json.load(sys.stdin); print(\\"PORTS_OK\\")',
        "'\"",
        "```",
    ]
    assert _find_deployment_secret_leaks(valid_multiline) == []

    valid_pipe_newline = [
        'ssh $NAS "cd $DIR && docker compose --project-name kline-trainer config --format json |',
        "  env -u PYTHONOPTIMIZE python3 -c '",
        "import json, sys",
        'print(\\"PORTS_OK\\")',
        "'\"",
    ]
    assert _find_deployment_secret_leaks(valid_pipe_newline) == []

    valid_quoted_amp = [
        r'''ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" HOME=\"\$HOME\" docker compose -f \"/srv/R&D/compose.yml\" config --format json | env -u PYTHONOPTIMIZE python3 -c 'print(\"PORTS_OK\")'"''',
    ]
    assert _find_deployment_secret_leaks(valid_quoted_amp) == []

    valid_midword_hash = [
        r'''ssh $NAS 'cd /srv/releases#1 && docker compose config --format json | python3 -c "print(\"PORTS_OK\")"' ''',
    ]
    assert _find_deployment_secret_leaks(valid_midword_hash) == []

    valid_ssh_inner_comment_unfenced = [
        'ssh $NAS "docker compose config --format json | python3 -c \\"print(\'PORTS_OK\')\\"',
        '# docker compose config is sensitive"',
    ]
    assert _find_deployment_secret_leaks(valid_ssh_inner_comment_unfenced) == []

    valid_ssh_inner_comment_fenced = [
        "```bash",
        'ssh $NAS "docker compose config --format json | python3 -c \\"print(\'PORTS_OK\')\\"',
        '# docker compose config is sensitive"',
        "```",
    ]
    assert _find_deployment_secret_leaks(valid_ssh_inner_comment_fenced) == []

    valid_if_command_v_docker = [
        r'''ssh $NAS 'if command -v docker >/dev/null 2>&1; then docker compose config --format json | python3 -c "print(\"PORTS_OK\")"; fi' ''',
    ]
    assert _find_deployment_secret_leaks(valid_if_command_v_docker) == []

    valid_hyphenated_filename_in_redir = [
        """ssh $NAS 'cat < "/srv/docker-compose-config.md"'""",
    ]
    assert _find_deployment_secret_leaks(valid_hyphenated_filename_in_redir) == []
    assert not _COMPOSE_CONFIG_RAW_RE.search('cat /srv/docker-compose-config.md')

    valid_sanitized_pipefail_devnull = [
        r'''ssh $NAS '(set -o pipefail; env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker compose config --format json 2>/dev/null | env -u PYTHONOPTIMIZE python3 -c "print(\"PORTS_OK\")")' ''',
    ]
    assert _find_deployment_secret_leaks(valid_sanitized_pipefail_devnull) == []

    # 显式验证 raw-count 正则：命令置换/反引号/bash -c/绝对路径 docker 命中 >= 1，字面连字符路径为 0
    for cmd_sub_sample in (
        'cat $(docker compose config --format json >&2; printf /dev/null)',
        'cat $(/usr/bin/docker compose config --format json >&2; printf /dev/null)',
        'OUT=$(docker compose config --format json)',
        'OUT=`docker compose config --format json`',
        "bash -c 'docker compose config --format json'",
        "bash -c '/usr/bin/docker compose config --format json'",
        "bash -c '/usr/local/bin/docker-compose config --format json'",
    ):
        assert len(_COMPOSE_CONFIG_RAW_RE.findall(cmd_sub_sample)) >= 1


def _extract_code_blocks(marker_a: str, marker_b: str) -> list[str]:
    """从 DEPLOYMENT_MD 提取所有同时包含两个标记的围栏代码块文本。"""
    lines = DEPLOYMENT_MD.read_text(encoding="utf-8").splitlines()
    return [
        "\n".join(block)
        for _, block in _iter_code_blocks(lines)
        if marker_a in "\n".join(block) and marker_b in "\n".join(block)
    ]


def _extract_unique_code_block(marker_a: str, marker_b: str) -> str:
    """从 DEPLOYMENT_MD 提取唯一同时包含两个标记的围栏代码块文本。"""
    matches = _extract_code_blocks(marker_a, marker_b)
    assert len(matches) == 1, (
        f"DEPLOYMENT_MD 中同时含 {marker_a!r} 与 {marker_b!r} 的代码块应恰好 1 个，实测 {len(matches)} 个"
    )
    return matches[0]


def _extract_ssh_remotes_from_block(block: str) -> list[str]:
    """用 shlex 管线拆分从围栏代码块中提取所有 `ssh` 调用的远端命令文本（不执行下游本地管道）。"""
    remotes: list[str] = []
    for pipeline in _tokenize_shell_pipelines(block):
        for cmd_tokens in pipeline:
            raw_argv, _ = _strip_redirections(cmd_tokens)
            argv = _strip_env_and_assignments(raw_argv)
            if argv and os.path.basename(argv[0]) == "ssh":
                remote = _extract_ssh_remote_command(argv)
                if remote:
                    # shlex(posix=True) 在双引号内保留 `\$`，还原成远端实际看到的 `$`
                    remotes.append(remote.replace(r"\$", "$"))
    return remotes


def _bash_expand_ssh_remote_cmd(ssh_block: str, *, dir_value: str) -> str:
    """用真实 bash 对单条 `ssh $NAS "..."` 做本地引号展开，返回精确送达远端的 shell 字符串。"""
    wrapper = (
        f"NAS='dummy@nas'; DIR={shlex.quote(dir_value)}; "
        "ssh() { shift; printf '%s' \"$*\"; };\n"
        + ssh_block
    )
    proc = subprocess.run(
        ["/bin/bash", "-c", wrapper],
        capture_output=True,
        text=True,
        check=True,
    )
    return proc.stdout


_EXPECTED_PIN_STR = 'env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock"'
_EXPECTED_PIN_ARGV = ["env", "-i", "PATH=$PATH", "DOCKER_HOST=unix:///var/run/docker.sock"]
_EXPECTED_COMPOSE_FLAGS = (
    '--project-name kline-trainer --project-directory "$DIR" '
    '-f "$DIR/docker-compose.yml" --env-file "$DIR/.env"'
)
_EXPECTED_COMPOSE_ARGV = [
    "--project-name", "kline-trainer",
    "--project-directory", "$DIR",
    "-f", "$DIR/docker-compose.yml",
    "--env-file", "$DIR/.env",
]


def _assert_remote_docker_pinning(remote: str, *, start_line: int) -> int:
    """校验单条 ssh 远端命令中每次 docker / verify-backup.sh 调用的环境清空与 compose 参数，返回校验次数。"""
    for cmdsub in re.findall(r"\$\([^)]*\bdocker\b[^)]*\)", remote):
        assert _EXPECTED_PIN_STR in cmdsub, (
            f"block@{start_line} 命令置换内 docker 未钉死 {_EXPECTED_PIN_STR!r}：{cmdsub[:140]}"
        )
    checked = 0
    for pipeline in _tokenize_shell_pipelines(remote):
        for cmd_tokens in pipeline:
            raw_argv, _ = _strip_redirections(cmd_tokens)
            argv = _strip_env_and_assignments(raw_argv)
            if not argv:
                continue
            exe = os.path.basename(argv[0])
            if exe in ("docker", "2026-08-24-qmt-nas-verify-backup.sh"):
                checked += 1
                trimmed = list(raw_argv)
                while trimmed and trimmed[0] in _SHELL_PREFIX_KEYWORDS:
                    trimmed = trimmed[1:]
                assert trimmed[:4] == _EXPECTED_PIN_ARGV and trimmed[4:5] == [argv[0]], (
                    f"block@{start_line} 命令未以 {_EXPECTED_PIN_ARGV!r} 紧接 {argv[0]!r} 开头：{raw_argv!r}"
                )
                if exe == "docker" and len(argv) > 1 and argv[1] == "compose":
                    assert argv[2:10] == _EXPECTED_COMPOSE_ARGV, (
                        f"block@{start_line} docker compose 缺少显式项目/目录/文件/env 参数：{argv!r}"
                    )
            elif exe == "python3" and "docker" in " ".join(argv):
                assert '"DOCKER_HOST": "unix:///var/run/docker.sock"' in " ".join(argv), (
                    f"block@{start_line} 内联 Python 调用 docker 未钉死 DOCKER_HOST"
                )
    return checked


def _assert_p6_sql_uses_controlled_compose_exec(lines: list[str]) -> None:
    """校验 P6 全部迁移与回滚 SQL 均通过显式 search_path=public（0007 含 kline.legacy_tenant、0008..0011 含 rollback_confirm）的 compose exec 执行。"""
    exec_snippet = (
        f'docker compose {_EXPECTED_COMPOSE_FLAGS} exec -T -e PGOPTIONS="-c search_path=public" db psql'
    )
    for sql_rel in (
        "sql/migrations/0006_training_sets_relative_file_path/triage.sql",
        "sql/migrations/0005_schema_version_fail_closed/forward.sql",
        "sql/2026-12-02-qmt-nas-p11c-relativize-file-path.sql",
        "sql/migrations/0006_training_sets_relative_file_path/forward.sql",
        "sql/migrations/0006_training_sets_relative_file_path/rollback.sql",
        "sql/2026-12-02-qmt-nas-p11c-rollback-file-path.sql",
        "sql/migrations/0008_auth_core/forward.sql",
        "sql/migrations/0009_apple_auth_and_outbox/forward.sql",
        "sql/migrations/0010_sync_settled_stream/forward.sql",
        "sql/migrations/0011_sync_state_stream/forward.sql",
    ):
        found = any(
            _EXPECTED_PIN_STR in remote and exec_snippet in remote and f"< {sql_rel}" in remote
            for _, block_lines in _iter_code_blocks(lines)
            for block in ("\n".join(block_lines).strip(),)
            if sql_rel in block
            for remote in _extract_ssh_remotes_from_block(block)
        )
        assert found, f"P6 缺少使用受控 compose exec + PGOPTIONS search_path=public 执行 {sql_rel} 的命令块"

    exec_0007_prefix = (
        f'docker compose {_EXPECTED_COMPOSE_FLAGS} exec -T -e PGOPTIONS="-c search_path=public -c kline.legacy_tenant='
    )
    for sql_rel in (
        "sql/migrations/0007_multi_tenant_user_training_sets/forward.sql",
        "sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql",
    ):
        found = any(
            _EXPECTED_PIN_STR in remote
            and exec_0007_prefix in remote
            and f"< {sql_rel}" in remote
            for _, block_lines in _iter_code_blocks(lines)
            for block in ("\n".join(block_lines).strip(),)
            if sql_rel in block
            for remote in _extract_ssh_remotes_from_block(block)
        )
        assert found, f"P6 缺少使用受控 compose exec + PGOPTIONS(search_path=public, kline.legacy_tenant) 执行 {sql_rel} 的命令块"

    exec_confirm_prefix = (
        f'docker compose {_EXPECTED_COMPOSE_FLAGS} exec -T -e PGOPTIONS="-c search_path=public -c kline.rollback_confirm='
    )
    for sql_rel, token in (
        ("sql/migrations/0011_sync_state_stream/rollback.sql", "ALLOW_DROP_POPULATED_SYNC_STATE"),
        ("sql/migrations/0010_sync_settled_stream/rollback.sql", "ALLOW_DROP_POPULATED_SYNC_SETTLED"),
        ("sql/migrations/0009_apple_auth_and_outbox/rollback.sql", "CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS"),
        ("sql/migrations/0008_auth_core/rollback.sql", "ALLOW_DROP_POPULATED_AUTH_CORE"),
    ):
        found = any(
            _EXPECTED_PIN_STR in remote
            and exec_confirm_prefix in remote
            and token in remote
            and f"< {sql_rel}" in remote
            for _, block_lines in _iter_code_blocks(lines)
            for block in ("\n".join(block_lines).strip(),)
            if sql_rel in block
            for remote in _extract_ssh_remotes_from_block(block)
        )
        assert found, f"P6 缺少使用受控 compose exec + PGOPTIONS({token}) 执行 {sql_rel} 的命令块"

    full_text = "\n".join(lines)
    p6_sec = re.search(r"## P6 ·[\s\S]*?(?=\n### P6-RESET|\n## P6b |\Z)", full_text)
    assert p6_sec, "deployment.md 找不到 P6 章节"
    p6_text = p6_sec.group(0)
    idx_rb = [
        p6_text.find("0011_sync_state_stream/rollback.sql"),
        p6_text.find("0010_sync_settled_stream/rollback.sql"),
        p6_text.find("0009_apple_auth_and_outbox/rollback.sql"),
        p6_text.find("0008_auth_core/rollback.sql"),
        p6_text.find("0007_multi_tenant_user_training_sets/rollback.sql"),
        p6_text.find("0006_training_sets_relative_file_path/rollback.sql"),
        p6_text.find("2026-12-02-qmt-nas-p11c-rollback-file-path.sql"),
    ]
    assert all(idx >= 0 for idx in idx_rb) and idx_rb == sorted(idx_rb) and len(set(idx_rb)) == len(idx_rb), (
        f"P6 应急回滚次序必须严格为 0011 -> 0010 -> 0009 -> 0008 -> 0007 -> 0006 -> p11c，实际={idx_rb}"
    )

    assert "165 列 + 119 约束（含主键/外键）+ 48 索引" in full_text, "P6b 章节必须同步至 HEAD 332 项（165 列 + 119 约束 + 48 索引）"
    assert "332/332 PASS" in full_text, "P6b 章节必须标明 HEAD 332/332 PASS"
    assert "0007_multi_tenant_user_training_sets/forward.sql:backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql" in full_text
    assert "0007_multi_tenant_user_training_sets/rollback.sql:backend/sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql" in full_text


def test_deployment_pins_nas_local_docker_daemon_compose_project_and_search_path():
    """Major 1/2/4：所有 NAS docker/compose 调用须钉死本机 socket（无 HOME/CONTEXT/CONFIG）、项目参数与 search_path=public。"""
    text = DEPLOYMENT_MD.read_text(encoding="utf-8")
    lines = text.splitlines()

    assert "sed 's/=.*/=<hidden>/'" not in text, "禁止残留会泄露多行续行的 sed .env 脱敏命令"
    assert "awk -F=" not in text, "禁止残留不感知多行引号/续行状态的 awk .env 脱敏命令"
    dotenv_blocks = _extract_code_blocks("<redacted-non-kv-line>", ".env")
    assert len(dotenv_blocks) == 2, f"P5-pre 与 P5 均须提供完整 .env 状态机脱敏代码块，实测 {len(dotenv_blocks)} 个"
    assert dotenv_blocks[0] == dotenv_blocks[1], "P5-pre 与 P5 的 .env 脱敏代码块必须逐字节一致"
    assert "env -i PATH=" in dotenv_blocks[0] and "env -u PYTHONOPTIMIZE python3 -c" in dotenv_blocks[0]
    assert "BAD_COMPOSE_OR_DSN" in text, "P5-pre 内联 Python 须兜底为固定诊断 BAD_COMPOSE_OR_DSN"
    assert "BAD_COMPOSE_PORTS" in text, "P8 内联 Python 须兜底为固定诊断 BAD_COMPOSE_PORTS"
    assert "0005/forward.sql" in text and "search_path=public" in text

    p5_pre_block = _extract_unique_code_block("AUTH_POS_OK", "AUTH_NEG_OK")
    p8_block = _extract_unique_code_block("PORTS_OK", "BAD_API_PORT_BIND")
    p5_py_match = re.search(r"python3 -c '\n(.*?)\n'", _bash_expand_ssh_remote_cmd(p5_pre_block, dir_value="/tmp/kline-dir"), re.DOTALL)
    p8_py_match = re.search(r"python3 -c '\n(.*?)\n'", _bash_expand_ssh_remote_cmd(p8_block, dir_value="/tmp/kline-dir"), re.DOTALL)
    assert p5_py_match and p8_py_match
    assert "AUTH_POS_OK" not in p5_py_match.group(1) and "AUTH_NEG_OK" not in p5_py_match.group(1), (
        "P5-pre 必须在 pipefail 管线整体退出 0 之后才打印 AUTH_POS_OK/AUTH_NEG_OK，禁止在内联 Python 中提前打印"
    )
    assert "PORTS_OK" not in p8_py_match.group(1), (
        "P8 必须在 pipefail 管线整体退出 0 之后才打印 PORTS_OK，禁止在内联 Python 中提前打印"
    )

    assert '"HOME"' not in text and 'HOME="$HOME"' not in text and 'HOME=\\"$HOME\\"' not in text
    assert "DOCKER_CONTEXT=" not in text and "DOCKER_CONFIG=" not in text

    checked_ssh_blocks = 0
    checked_docker_cmds = 0
    for start_line, block_lines in _iter_code_blocks(lines):
        remotes = _extract_ssh_remotes_from_block("\n".join(block_lines).strip())
        if not remotes:
            continue
        checked_ssh_blocks += 1
        checked_docker_cmds += sum(
            _assert_remote_docker_pinning(remote, start_line=start_line) for remote in remotes
        )
    assert checked_ssh_blocks >= 20, f"ssh 代码块数量异常偏少（{checked_ssh_blocks}），防空转"
    assert checked_docker_cmds >= 25, f"NAS docker/verify-backup 命令校验数异常偏少（{checked_docker_cmds}），防空转"

    _assert_p6_sql_uses_controlled_compose_exec(lines)


def _build_fake_docker_env(tmp_path: Path) -> dict[str, str]:
    """在 `tmp_path` 下构造假 `docker` 替身（拒收 poison 环境变量并校验 `DOCKER_HOST`），返回测试环境变量。"""
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "python3").symlink_to(sys.executable)
    fake_docker_impl = tmp_path / "fake_docker.py"
    fake_docker_impl.write_text(
        f"""import json, os, pathlib, sys
for forbidden in ("HOME", "DOCKER_CONTEXT", "DOCKER_CONFIG", "FAKE_DOCKER_MODE"):
    if forbidden in os.environ:
        sys.stderr.write(f"LEAKED_ENV={{forbidden}}\\n")
        raise SystemExit(91)
if os.environ.get("DOCKER_HOST") != "unix:///var/run/docker.sock":
    sys.stderr.write("BAD_DOCKER_HOST\\n")
    raise SystemExit(92)
mode = pathlib.Path({str(tmp_path / '.fake_docker_mode')!r}).read_text(encoding="utf-8").strip()
args = sys.argv[1:]
good_cfg = {{
    "services": {{
        "api": {{
            "environment": {{"DATABASE_URL": "postgresql://kline:MY_GOOD_PW@db:5432/kline_trainer"}},
            "ports": [{{"host_ip": "127.0.0.1", "published": "8010", "target": 8000}}],
        }},
        "db": {{"environment": {{"POSTGRES_DB": "kline_trainer", "POSTGRES_USER": "kline"}}}},
    }}
}}
if "compose" in args and "config" in args:
    if mode == "fail_with_secret_stderr":
        sys.stderr.write("COMPOSE_SECRET_ERR=TOP_SECRET_VALUE\\n")
        raise SystemExit(15)
    if mode == "fail_after_good_stdout":
        sys.stdout.write(json.dumps(good_cfg))
        sys.stderr.write("COMPOSE_LATE_SECRET=TOP_SECRET_VALUE\\n")
        raise SystemExit(23)
    sys.stdout.write(json.dumps(good_cfg))
    raise SystemExit(0)
if "compose" in args and "ps" in args:
    sys.stdout.write("db-cid-123\\n")
    raise SystemExit(0)
if args[:1] == ["inspect"]:
    sys.stdout.write(json.dumps({{"kline-trainer_default": {{}}}}))
    raise SystemExit(0)
if args[:2] == ["network", "inspect"]:
    sys.stdout.write(json.dumps({{"Labels": {{"com.docker.compose.project": "kline-trainer"}}}}))
    raise SystemExit(0)
if args[:1] == ["run"]:
    if os.environ.get("PGPASSWORD") == "MY_GOOD_PW":
        sys.stdout.write("1\\n")
        raise SystemExit(0)
    sys.stderr.write('FATAL: password authentication failed for user "kline"\\n')
    raise SystemExit(2)
sys.stderr.write(f"UNEXPECTED_DOCKER_ARGS={{args!r}}\\n")
raise SystemExit(93)
""",
        encoding="utf-8",
    )
    fake_docker = bin_dir / "docker"
    # shebang 用 #!/bin/sh 再 exec 带引号的 sys.executable，避免路径含空格（Prj_Kline trainer）导致内核 #! 拆分失败
    fake_docker.write_text(
        f"#!/bin/sh\nexec {shlex.quote(sys.executable)} {shlex.quote(str(fake_docker_impl))} \"$@\"\n",
        encoding="utf-8",
    )
    fake_docker.chmod(0o755)
    return {
        "PATH": f"{bin_dir}:/usr/bin:/bin",
        "HOME": "/tmp/poison-home",
        "DOCKER_CONTEXT": "poison-context",
        "DOCKER_CONFIG": "/tmp/poison-config",
    }


def _assert_inline_compose_validators_fail_closed(p5_py: str, p8_py: str, work_dir: Path) -> None:
    """直接执行 P5-pre 与 P8 内联 Python 校验器，验证恶意/空 stdin fail-closed 与零敏感输出。"""
    malformed_secret_cfg = json.dumps({
        "services": {
            "api": {"environment": {"DATABASE_URL": "postgresql://kline:MY_TOP_SECRET@db:MY_TOP_SECRET/kline_trainer"}},
            "db": {"environment": {"POSTGRES_DB": "kline_trainer", "POSTGRES_USER": "kline"}},
        }
    })
    res_dsn = subprocess.run([sys.executable, "-c", p5_py, str(work_dir)], input=malformed_secret_cfg, capture_output=True, text=True)
    assert res_dsn.returncode != 0
    assert res_dsn.stdout == ""
    assert "MY_TOP_SECRET" not in (res_dsn.stdout + res_dsn.stderr)
    assert "Traceback" not in (res_dsn.stdout + res_dsn.stderr)
    assert "BAD_COMPOSE_OR_DSN" in res_dsn.stderr

    res_p5_empty = subprocess.run([sys.executable, "-c", p5_py, str(work_dir)], input="", capture_output=True, text=True)
    assert res_p5_empty.returncode != 0
    assert res_p5_empty.stdout == ""
    assert "Traceback" not in res_p5_empty.stderr
    assert "BAD_COMPOSE_OR_DSN" in res_p5_empty.stderr

    res_p8_empty = subprocess.run([sys.executable, "-c", p8_py], input="", capture_output=True, text=True)
    assert res_p8_empty.returncode != 0
    assert res_p8_empty.stdout == ""
    assert "Traceback" not in res_p8_empty.stderr
    assert "BAD_COMPOSE_PORTS" in res_p8_empty.stderr

    bad_port_cfg = json.dumps({"services": {"api": {"ports": [{"host_ip": "0.0.0.0", "published": "8010", "target": 8000}]}}})
    res_bad_port = subprocess.run([sys.executable, "-c", p8_py], input=bad_port_cfg, capture_output=True, text=True)
    assert res_bad_port.returncode != 0
    assert "BAD_API_PORT_BIND" in res_bad_port.stderr
    assert "Traceback" not in res_bad_port.stderr

    good_port_cfg = json.dumps({"services": {"api": {"ports": [{"host_ip": "127.0.0.1", "published": "8010", "target": 8000}]}}})
    res_good = subprocess.run([sys.executable, "-c", p8_py], input=good_port_cfg, capture_output=True, text=True)
    assert res_good.returncode == 0 and res_good.stdout == ""


def _assert_dotenv_redactor_zero_leak(dotenv_block: str, tmp_path: Path, run_ssh_block) -> None:
    """执行 `.env` 状态机脱敏代码块，验证多行引号/反斜杠续行/未知键零泄露。"""
    (tmp_path / ".env").write_text(
        "# comment line\n\nPOSTGRES_USER=kline\nPOSTGRES_PASSWORD=MY_PW_SECRET\n"
        "DATABASE_URL=postgresql://kline:MY_PW_SECRET@db:5432/kline_trainer\n"
        'API_BIND_HOST="127.0.0.1\nSECRET_KEY=topsecret\nend"\n'
        "DB_BIND_HOST='127.0.0.1\nOTHER_SECRET=val\nend'\n"
        "TRAINING_SETS_DIR=/data/training-sets \\\nBS_SECRET=val\n"
        "TRAINING_SETS_HOST_DIR=/vol1/sets # 'unmatched quote in comment\n"
        "POSTGRES_USER=after_comment_secret\nAPI_BIND_HOST=127.0.0.1\\\\\nDB_BIND_HOST=after_dbl_bs_secret\n"
        "POSTGRES_PASSWORD='it\\'s\nSECRET_FRAGMENT=example\nPOSTGRES_DB=fake_inside_sq\n'\n"
        "POSTGRES_PASSWORD='abc\\\\'\nPOSTGRES_DB=kline_trainer\nUNEXPECTED_SECRET_KEY=secretval\n"
        "SECRET_CONTINUATION_LINE\n  INDENTED_SECRET\nBAD-KEY=SHOULD_NOT_LEAK\n",
        encoding="utf-8",
    )
    proc = run_ssh_block(dotenv_block, mode="ok")
    assert proc.returncode == 0, f".env 脱敏命令失败：{proc.stderr!r}"
    assert proc.stderr == ""
    combined = proc.stdout + proc.stderr
    for secret_tok in (
        "MY_PW_SECRET", "SECRET_KEY", "topsecret", "OTHER_SECRET", "BS_SECRET",
        "after_comment_secret", "after_dbl_bs_secret", "SECRET_FRAGMENT", "example",
        "fake_inside_sq", "kline_trainer", "UNEXPECTED_SECRET_KEY", "secretval",
        "SECRET_CONTINUATION_LINE", "INDENTED_SECRET", "SHOULD_NOT_LEAK",
    ):
        assert secret_tok not in combined, f".env 脱敏泄露敏感 token {secret_tok!r}：\n{combined}"
    assert proc.stdout.splitlines() == [
        "POSTGRES_USER=<hidden>", "POSTGRES_PASSWORD=<hidden>", "DATABASE_URL=<hidden>",
        "API_BIND_HOST=<hidden>", "<redacted-non-kv-line>", "<redacted-non-kv-line>",
        "DB_BIND_HOST=<hidden>", "<redacted-non-kv-line>", "<redacted-non-kv-line>",
        "TRAINING_SETS_DIR=<hidden>", "<redacted-non-kv-line>", "TRAINING_SETS_HOST_DIR=<hidden>",
        "POSTGRES_USER=<hidden>", "API_BIND_HOST=<hidden>", "DB_BIND_HOST=<hidden>",
        "POSTGRES_PASSWORD=<hidden>", "<redacted-non-kv-line>", "<redacted-non-kv-line>",
        "<redacted-non-kv-line>", "POSTGRES_PASSWORD=<hidden>", "POSTGRES_DB=<hidden>",
        "<redacted-unknown-key>", "<redacted-non-kv-line>", "<redacted-non-kv-line>",
        "<redacted-non-kv-line>",
    ]


def test_deployment_validators_and_env_redactor_zero_leak_execution(tmp_path):
    """Major 2：直接从 deployment.md 提取并执行 P5-pre/P8 内联 Python 校验器与状态机 .env 脱敏命令，验证零泄露 fail-closed 与 pipefail 后置哨兵。"""
    p5_pre_block = _extract_unique_code_block("AUTH_POS_OK", "AUTH_NEG_OK")
    p8_block = _extract_unique_code_block("PORTS_OK", "BAD_API_PORT_BIND")
    dotenv_blocks = _extract_code_blocks("<redacted-non-kv-line>", ".env")
    assert len(dotenv_blocks) == 2 and dotenv_blocks[0] == dotenv_blocks[1]

    p5_py = re.search(r"python3 -c '\n(.*?)\n'", _bash_expand_ssh_remote_cmd(p5_pre_block, dir_value=str(tmp_path)), re.DOTALL)
    p8_py = re.search(r"python3 -c '\n(.*?)\n'", _bash_expand_ssh_remote_cmd(p8_block, dir_value=str(tmp_path)), re.DOTALL)
    assert p5_py, "未能从 P5-pre 提取内联 Python 脚本"
    assert p8_py, "未能从 P8 提取内联 Python 脚本"
    _assert_inline_compose_validators_fail_closed(p5_py.group(1), p8_py.group(1), tmp_path)

    test_env = _build_fake_docker_env(tmp_path)

    def _run_ssh_block(block_src: str, *, mode: str) -> subprocess.CompletedProcess[str]:
        (tmp_path / ".fake_docker_mode").write_text(mode, encoding="utf-8")
        wrapper = f"NAS='dummy@nas'; DIR={shlex.quote(str(tmp_path))}; ssh() {{ shift; /bin/bash -c \"$*\"; }};\n" + block_src
        return subprocess.run(["/bin/bash", "-c", wrapper], env=test_env, capture_output=True, text=True)

    for block_src, expected_diag in ((p5_pre_block, "BAD_COMPOSE_OR_DSN"), (p8_block, "BAD_COMPOSE_PORTS")):
        proc = _run_ssh_block(block_src, mode="fail_with_secret_stderr")
        assert proc.returncode == 1, f"期望 Python 因空输入以退出码 1 退出，实际 {proc.returncode}"
        assert expected_diag in proc.stderr
        assert "TOP_SECRET_VALUE" not in (proc.stdout + proc.stderr)
        assert "Traceback" not in (proc.stdout + proc.stderr)

    for block_src, sentinels in ((p8_block, ("PORTS_OK",)), (p5_pre_block, ("AUTH_POS_OK", "AUTH_NEG_OK"))):
        proc = _run_ssh_block(block_src, mode="fail_after_good_stdout")
        assert proc.returncode == 23, f"set -o pipefail 应传播 compose 退出码 23，实际 {proc.returncode}"
        combined = proc.stdout + proc.stderr
        assert "TOP_SECRET_VALUE" not in combined
        for sentinel in sentinels:
            assert sentinel not in combined, f"pipefail 失败时不得输出成功哨兵 {sentinel!r}：{combined!r}"

    ok_p8 = _run_ssh_block(p8_block, mode="ok")
    assert ok_p8.returncode == 0, f"P8 管道应成功，实际 stderr={ok_p8.stderr!r}"
    assert ok_p8.stdout.splitlines() == ["PORTS_OK"]

    ok_p5 = _run_ssh_block(p5_pre_block, mode="ok")
    assert ok_p5.returncode == 0, f"P5-pre 管道应成功，实际 stderr={ok_p5.stderr!r}"
    assert ok_p5.stdout.splitlines() == ["AUTH_POS_OK", "AUTH_NEG_OK"]

    _assert_dotenv_redactor_zero_leak(dotenv_blocks[0], tmp_path, _run_ssh_block)


def test_0005_readme_redirects_nas_migration_to_deployment_runbook():
    """0005/README.md 必须将 NAS 已有卷迁移重定向至 deployment.md 唯一权威入口，消除 62/63 项 P6b 冲突指引。"""
    text = MIG_0005_README.read_text(encoding="utf-8")
    assert "docs/runbooks/2026-08-24-qmt-nas-deployment.md" in text
    assert "唯一权威" in text
    assert "不要去部署手册找" not in text
    assert "唯一的出口是 P6-RESET" not in text
    assert "按实际用法给赋值" not in text


def test_p6_reset_barrier_enforces_network_none_and_unix_socket_only():
    """P6-RESET 临时容器必须使用 --network none + listen_addresses=''，且门 2c 必须逐项核验四条判据。"""
    text = DEPLOYMENT_MD.read_text(encoding="utf-8")
    m = re.search(r"## P6-RESET[\s\S]*?(?=\n## P6b |\Z)", text)
    assert m, "deployment.md 找不到 P6-RESET 章节"
    sec = m.group(0)
    assert "--network none --name kline-trainer-reset-db" in sec
    assert "-c listen_addresses=''" in sec
    assert "set -e;" in sec
    assert "ON_ERROR_STOP=1" in sec
    assert "{{.HostConfig.NetworkMode}}" in sec
    assert "SHOW listen_addresses;" in sec
    assert "pg_stat_activity" in sec
    assert "BARRIER_OK" in sec


def test_p10_sql_cleans_user_training_sets_before_training_sets_with_0006_and_0007_safety():
    """Major #1：P10 SQL 须限定 public.*、双锁、fail-closed 拦截非烟测子表行，并先删 user_training_sets 再删 training_sets。"""
    p10_path = RUNBOOKS / "2026-08-24-qmt-nas-p10-cleanup-smoke-rows.sql"
    text = p10_path.read_text(encoding="utf-8")

    assert "LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;" in text
    assert "to_regclass('public.user_training_sets') IS NOT NULL" in text
    assert "LOCK TABLE public.user_training_sets IN ACCESS EXCLUSIVE MODE;" in text
    assert "LEFT JOIN public.training_sets" in text
    assert "t.id IS NULL OR t.stock_code NOT IN ('SMOKE-A', 'SMOKE-B')" in text

    # SQL 正文中所有 training_sets 引用必须限定 public.training_sets（跳过顶部注释）
    sql_body = "\n".join(l for l in text.splitlines() if not l.lstrip().startswith("--"))
    unqualified_ts = re.findall(r"(?<!public\.)(?<!\.)\btraining_sets\b", sql_body)
    assert not unqualified_ts, f"P10 SQL 正文残留未限定 public.training_sets 引用：{unqualified_ts}"

    pos_del_uts = text.find("DELETE FROM public.user_training_sets")
    pos_del_ts = text.find("DELETE FROM public.training_sets")
    assert pos_del_uts != -1 and pos_del_ts != -1
    assert pos_del_uts < pos_del_ts, "P10 必须先删 public.user_training_sets 再删 public.training_sets"

    # 后置校验必须同时覆盖两张表
    post_idx = text.rfind("DO $$")
    post_block = text[post_idx:]
    assert "FROM public.training_sets" in post_block
    assert "FROM public.user_training_sets" in post_block


def test_deployment_p12_p14_p15_use_controlled_compose_exec_with_legacy_tenant_and_user_training_sets():
    """Major #1：deployment.md P12/P14 G3 须通过受控 compose exec 查询 public.user_training_sets，P15 须传入 kline.legacy_tenant。"""
    text = DEPLOYMENT_MD.read_text(encoding="utf-8")
    expected_pgopt = 'PGOPTIONS="-c search_path=public -c kline.legacy_tenant=${DEFAULT_TENANT_ID:-anonymous_default}"'
    expected_compose_exec = (
        f"docker compose {_EXPECTED_COMPOSE_FLAGS} exec -T -e {expected_pgopt} db psql"
    )

    p12_m = re.search(r"## P12 ·[\s\S]*?(?=\n## P12b )", text)
    assert p12_m, "deployment.md 找不到 P12 章节"
    p12_text = p12_m.group(0)
    p12_remotes = [
        remote
        for _, blk in _iter_code_blocks(p12_text.splitlines())
        for remote in _extract_ssh_remotes_from_block("\n".join(blk))
    ]
    assert any(
        _EXPECTED_PIN_STR in r
        and expected_compose_exec in r
        and "LEFT JOIN public.user_training_sets u" in r
        and "current_setting('kline.legacy_tenant', true)" in r
        and "reservable_rows" in r
        for r in p12_remotes
    ), "P12 库存门控未使用受控 compose exec + kline.legacy_tenant 查询 public.user_training_sets"
    assert "WHERE status = 'unsent'" not in p12_text
    assert "docker exec kline-trainer-db-1" not in p12_text
    assert "DEFAULT_TENANT_ID" in p12_text

    p14_m = re.search(r"## P14 ·[\s\S]*?(?=\n## P15 )", text)
    assert p14_m, "deployment.md 找不到 P14 章节"
    p14_text = p14_m.group(0)
    p14_remotes = [
        remote
        for _, blk in _iter_code_blocks(p14_text.splitlines())
        for remote in _extract_ssh_remotes_from_block("\n".join(blk))
    ]
    assert any(
        _EXPECTED_PIN_STR in r
        and expected_compose_exec in r
        and "LEFT JOIN public.user_training_sets u" in r
        and "COALESCE(u.status, 'unsent') AS status" in r
        and "current_setting('kline.legacy_tenant', true)" in r
        for r in p14_remotes
    ), "P14 G3 未使用受控 compose exec + kline.legacy_tenant 查询 public.user_training_sets"
    assert "docker exec kline-trainer-db-1" not in p14_text
    assert "DEFAULT_TENANT_ID" in p14_text

    p15_m = re.search(r"## P15 ·[\s\S]*?(?=\n## P16 )", text)
    assert p15_m, "deployment.md 找不到 P15 章节"
    p15_text = p15_m.group(0)
    p15_remotes = [
        remote
        for _, blk in _iter_code_blocks(p15_text.splitlines())
        for remote in _extract_ssh_remotes_from_block("\n".join(blk))
    ]
    assert any(
        _EXPECTED_PIN_STR in r
        and expected_compose_exec in r
        and "2026-08-24-qmt-nas-p15-reset-training-sets.sql" in r
        and 'PGOPTIONS="-c search_path=public"' not in r
        for r in p15_remotes
    ), "P15 复位命令缺少受控 compose exec + kline.legacy_tenant"
    assert "DEFAULT_TENANT_ID" in p15_text


def test_deployment_p8_smoke_and_p12_prereq_enforce_dual_table_snapshots():
    """Major #1：P8 读前/读后快照必须经受控 compose exec 覆盖 public.training_sets 与 public.user_training_sets，且 P12 #2 强制要求双哨兵。"""
    text = DEPLOYMENT_MD.read_text(encoding="utf-8")
    p8_m = re.search(r"## P8 ·[\s\S]*?(?=\n## P9 ·)", text)
    assert p8_m, "deployment.md 找不到 P8 章节"
    p8_text = p8_m.group(0)

    expected_exec = (
        f'docker compose {_EXPECTED_COMPOSE_FLAGS} exec -T -e PGOPTIONS="-c search_path=public" '
        "db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -AtF '|' -c"
    )
    ts_query = (
        "SELECT id, stock_code, file_path, content_hash, status, lease_id, lease_expires_at, reserved_at "
        "FROM public.training_sets ORDER BY id;"
    )
    uts_query = (
        "SELECT user_id, training_set_id, status, lease_id, leased_at, lease_expires_at, completed_at "
        "FROM public.user_training_sets ORDER BY user_id, training_set_id;"
    )

    pre_block = _extract_unique_code_block("SMOKE_BEFORE_3_OK", "SMOKE_UTS_BEFORE_OK")
    post_block = _extract_unique_code_block("SMOKE_8COL_INVARIANT_OK", "SMOKE_UTS_INVARIANT_OK")
    assert pre_block in p8_text and post_block in p8_text, "P8 双表快照代码块必须位于 ## P8 章节内"

    for label, blk, file_ts, file_uts in (
        ("P8 pre-smoke", pre_block, "/tmp/smoke_before.txt", "/tmp/smoke_uts_before.txt"),
        ("P8 post-smoke", post_block, "/tmp/smoke_after.txt", "/tmp/smoke_uts_after.txt"),
    ):
        assert "docker exec kline-trainer-db-1" not in blk, f"{label} 禁止残留硬编码容器名 docker exec kline-trainer-db-1"
        assert file_ts in blk and file_uts in blk, f"{label} 缺少快照输出路径 {file_ts} / {file_uts}"
        remotes = _extract_ssh_remotes_from_block(blk)
        assert len(remotes) == 2, f"{label} 应恰好包含 2 条受控 ssh 快照命令，实测 {len(remotes)}"
        assert all(_EXPECTED_PIN_STR in r and expected_exec in r for r in remotes), (
            f"{label} 未全面使用受控 docker compose ... exec -T -e PGOPTIONS=\"-c search_path=public\" db psql"
        )
        assert any(ts_query in r for r in remotes), f"{label} 缺少 public.training_sets 8 列快照"
        assert any(uts_query in r for r in remotes), f"{label} 缺少 public.user_training_sets 权威租约快照"

    assert "diff -u /tmp/smoke_before.txt /tmp/smoke_after.txt" in post_block
    assert "diff -u /tmp/smoke_uts_before.txt /tmp/smoke_uts_after.txt" in post_block
    for tmp_path_str in (
        "/tmp/smoke_before.txt",
        "/tmp/smoke_after.txt",
        "/tmp/smoke_uts_before.txt",
        "/tmp/smoke_uts_after.txt",
    ):
        assert re.search(rf"\brm\s+-f\b[^\n]*\s{re.escape(tmp_path_str)}(?=\s|$)", post_block), (
            f"P8 post-smoke 结束后必须清理临时快照文件 {tmp_path_str}"
        )

    p12_m = re.search(r"## P12 ·[\s\S]*?(?=\n## P12b )", text)
    assert p12_m, "deployment.md 找不到 P12 章节"
    p12_text = p12_m.group(0)
    prereq2_m = re.search(r"2\.\s+\*\*回环 3 行只读下载烟测已通过\*\*：([^\n]+)", p12_text)
    assert prereq2_m, "P12 缺少前置条件 #2（回环 3 行只读下载烟测已通过）"
    prereq2 = prereq2_m.group(0)
    assert "LOOPBACK_3ROW_DOWNLOAD_OK" in prereq2
    assert "SMOKE_8COL_INVARIANT_OK" in prereq2
    assert "SMOKE_UTS_INVARIANT_OK" in prereq2
