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
import os
import re
import shlex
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
_REDIR_OPS = frozenset({">", ">>", "<", "<<", ">&", "<&", "<>", ">|"})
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
        if in_dq:
            if ch == "\\" and i + 1 < n:
                if text[i + 1] == "\n":
                    i += 2
                    continue
                out.append(text[i : i + 2])
                i += 2
                continue
            out.append(ch)
            if ch == '"':
                in_dq = False
            i += 1
            continue
        if ch == "\\" and i + 1 < n:
            if text[i + 1] == "\n":
                i += 2
                continue
            out.append(text[i : i + 2])
            i += 2
            continue
        if ch == "'":
            in_sq = True
            out.append(ch)
            i += 1
            continue
        if ch == '"':
            in_dq = True
            out.append(ch)
            i += 1
            continue
        if ch == "#" and (i == 0 or text[i - 1].isspace() or text[i - 1] in _SHELL_PUNCT_CHARS):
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


def _strip_env_and_assignments(
    argv: list[str], *, allow_shell_prefixes: bool = True
) -> list[str]:
    """剥离前导 `VAR=val` 赋值、`env` 包装参数，以及（可选）前导 shell 复合/前缀关键字。"""
    idx = 0
    n = len(argv)
    while idx < n:
        tok = argv[idx]
        if allow_shell_prefixes and tok in _SHELL_PREFIX_KEYWORDS:
            start_idx = idx
            idx += 1
            if tok == "time":
                if idx < n and argv[idx] == "-p":
                    idx += 1
            elif tok == "command":
                lookup_only = False
                while idx < n and argv[idx].startswith("-"):
                    flag = argv[idx]
                    if flag == "--":
                        idx += 1
                        break
                    if "v" in flag[1:] or "V" in flag[1:]:
                        lookup_only = True
                        break
                    if flag == "-p":
                        idx += 1
                        continue
                    break
                if lookup_only:
                    idx = start_idx
                    break
            elif tok == "exec":
                while idx < n and argv[idx].startswith("-"):
                    flag = argv[idx]
                    if flag == "--":
                        idx += 1
                        break
                    if flag == "-a":
                        idx += 2 if idx + 1 < n else 1
                        continue
                    idx += 1
            continue
        if _ASSIGNMENT_RE.fullmatch(tok):
            idx += 1
            continue
        if os.path.basename(tok) == "env":
            idx += 1
            while idx < n:
                flag = argv[idx]
                if flag == "--":
                    idx += 1
                    break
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
            continue
        break
    return argv[idx:]


def _extract_ssh_remote_command(argv: list[str]) -> str | None:
    """从已剥离前导 `env`/赋值的 `ssh` 参数列表中提取远端命令文本。"""
    idx = 1
    n = len(argv)
    while idx < n:
        tok = argv[idx]
        if tok == "--":
            idx += 1
            break
        if tok.startswith("-") and len(tok) > 1:
            consumed_next = False
            for pos, ch in enumerate(tok[1:]):
                if ch in _SSH_ARG_OPTS:
                    if pos + 2 < len(tok):
                        idx += 1
                    else:
                        idx += 2
                    consumed_next = True
                    break
            if not consumed_next:
                idx += 1
            continue
        break
    if idx >= n:
        return None
    remote_tokens = argv[idx + 1 :]
    if not remote_tokens:
        return None
    if len(remote_tokens) == 1:
        return remote_tokens[0]
    parts: list[str] = []
    for tok in remote_tokens:
        if (
            not any(ch.isspace() for ch in tok)
            and tok not in _SHELL_CONTROL_OPS
            and any(ch in _SHELL_PUNCT_CHARS for ch in tok)
        ):
            parts.append(shlex.quote(tok))
        else:
            parts.append(tok)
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
    for k, (idx, subcmd) in enumerate(positional):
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
        return bool(
            re.search(r"\bdocker\b", text)
            and re.search(r"\bcompose\b", text)
            and re.search(r"\bconfig\b", text)
        )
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
        if (
            re.search(r"\bdocker\b", text)
            and re.search(r"\bcompose\b", text)
            and re.search(r"\bconfig\b", text)
        ):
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
                    if child_echo:
                        recorded_echo = True
                    parsed_compose_count += child_count
                    if child_err:
                        had_parse_error = True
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
            if any(
                op in {">", ">>", ">|", "<>"}
                and fd in (None, "1")
                and target != "/dev/null"
                for fd, op, target in redirs
            ):
                violations.append(
                    f"{context}: 禁止将 docker compose config 标准输出重定向落盘：{' '.join(raw_argv)[:120]}"
                )
            if not has_fmt_json or idx + 1 >= len(parsed_cmds):
                violations.append(
                    f"{context}: 未经远端 --format json | python3 脱敏解析直接输出 docker compose config：{' '.join(raw_argv)[:120]}"
                )
                continue
            next_raw_argv, _ = parsed_cmds[idx + 1]
            # 下游管道消费者仅允许前导 VAR=val 与 env 包装，绝不允许 command [-v/-V]/shell 关键字冒充 python3
            next_argv = _strip_env_and_assignments(next_raw_argv, allow_shell_prefixes=False)
            if not next_argv or os.path.basename(next_argv[0]) != "python3":
                violations.append(
                    f"{context}: 未经远端 --format json | python3 脱敏解析直接输出 docker compose config：{' '.join(raw_argv)[:120]}"
                )
                continue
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
    local_raw_count = sum(
        len(re.findall(r"\bdocker\b[^\n]*?\bcompose\b[^\n]*?\bconfig\b", " ".join(ra)))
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


def test_0005_readme_redirects_nas_migration_to_deployment_runbook():
    """0005/README.md 必须将 NAS 已有卷迁移重定向至 deployment.md 唯一权威入口，消除 62/63 项 P6b 冲突指引。"""
    text = MIG_0005_README.read_text(encoding="utf-8")
    assert "docs/runbooks/2026-08-24-qmt-nas-deployment.md" in text
    assert "唯一权威" in text
    assert "不要去部署手册找" not in text
    assert "唯一的出口是 P6-RESET" not in text
    assert "按实际用法给赋值" not in text
