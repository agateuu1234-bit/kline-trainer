#!/bin/sh
# docs/runbooks/2026-08-24-qmt-nas-expose.sh
#
# 管理 P12–P16 的「对外暴露窗口」。在 NAS 上执行。
#
# 为什么需要它（codex plan-R6 high）：`tailscale serve --bg` 是**持久**配置，
# 与开它的那个 ssh 会话无关。而本 API **零认证** —— spec §11-R8「本次不加认证」
# 这个决定的四个成立前提里，第四条就是「暴露窗口仅限验收期间、用完即关」。
# 把关闭交给一条人工嘱咐，等于断线/临时有事/某步失败就一直开着。
#
# ⚠️ 评审建议的「把开端点和整个验收流程包进带 EXIT/INT/TERM 陷阱的脚本」在本场景
#    **不可实现**：P13/P14 是人在手机上肉眼验收，可能持续几十分钟到几天；
#    脚本一退出陷阱就触发，会在正用着的时候把端点关掉。
#    可实现的等价保护 = 两道独立的关闭保证：
#      ① **超时看门狗**（进程级）：到点自动关，且**关到确认为止**；
#      ② **开机守卫**（/etc/cron.d 里的 @reboot 独立文件）：NAS 一重启就无条件关闭。
#    两道都必须先装好，`open` 才肯开端点。
#
# 设计要点（每一条都对应一次实测踩到的坑）：
# - 看门狗**不靠被 kill 撤销**，而是轮询状态文件；撤销 = 删文件（原子、可验证）。
#   起因：早先那版靠 kill，脚本直接跑时有效、被接进管道跑时同一份代码却杀不掉。
# - 判活**不用** `pgrep -f <字符串>`：它会匹配到**调用它的那条命令行自己**，
#   于是「已死」会被报成「还活着」（不安全方向）；同一个陷阱还让
#   `pkill -f` 把 ssh 自身杀掉。改为看门狗自写 PID 文件、按 PID 判活。
# - 所有 `docker exec` 一律 `timeout` + `</dev/null`：Serve 功能没启用时
#   `tailscale serve` **不快速失败而是等交互**，没超时会整条挂死。
# - 读状态一律**分开取输出与退出码**：`... | grep -q funnel` 在命令失败时
#   「没匹配到」会被当成「没有 funnel」，那是把失败读成成功（codex plan-R7）。
# - **「关闭」只有一份实现**（codex plan-R8）：早先看门狗到期那条路径是「关到确认为止」，
#   而 open 的失败路径和开机守卫却各写了一份「试一次就算」的关闭 —— 同一件事三份
#   能力不同的实现，弱的那两份就是失败开放的入口。现在全部走 `close-loop`：
#   反复 reset 并读 status，**只有确认 `No serve config` 才算关上**，确认前不撤看门狗。
#   open 的失败路径不再自己关，而是把到期时间设成「现在」，**把关闭交还给看门狗**。
#
# 升级切换（Quiesced Locked Atomic Upgrade Cutover — 必读）：
# - 若旧版看门狗仍活着（持有继承的 flock fd）或仍有旧版 `flock ... expose.sh` 外层包装在排队，
#   直接原地覆盖脚本会导致新版的 `close-loop 0` 在旧锁上无限等待。上线更新前必须：
#   1. 暂停所有人工、cron 与自动化调用方；
#   2. 通过 `ps`/`pgrep` 确认所有旧版看门狗（`.expose-state/watchdog.pid` / `sh -c ...`）与排队中的旧版
#      `flock ... expose.sh` 进程均已排空退出（必要时终止卡住的旧版看门狗并执行 `tailscale serve reset` 至 `No serve config`）；
#   3. 将新版放到旁边临时文件（`2026-08-24-qmt-nas-expose.sh.new`，`chmod +x`）；
#   4. 用 `flock -w 30 /tmp/kline-trainer-expose.lock sh -c '...'` 持锁同时复核「无旧看门狗/包装进程且 No serve config」
#      并原子执行 `mv -f 2026-08-24-qmt-nas-expose.sh.new 2026-08-24-qmt-nas-expose.sh`，随后恢复调用方。
#
# 用法：
#   expose.sh boot-guard-status        查开机守卫在不在（open 的前置）
#   expose.sh show-boot-guard-install  打印「装守卫」要 user 跑的那条命令
#   expose.sh show-boot-guard-remove   打印「卸守卫」要 user 跑的那条命令
#   expose.sh open <秒>            两道保证都在才开端点；否则拒绝
#   expose.sh status               端点状态 + 看门狗 + 开机守卫
#   expose.sh renew <秒>           验收超时前续期
#   expose.sh close                关端点 + 撤看门狗（幂等，任何路径都该跑）
#   expose.sh selftest             判据自检（不碰真实端点）
#   expose.sh close-loop <秒> [<令牌> <原因>]  内部：持锁复核后反复关闭直到确认（0=不限时）
#   expose.sh boot-close           内部：开机守卫用，先等 docker/tailscale 就绪再 close-loop

set -u

TS_CTR=tailscale
# ⚠️ 状态不放 /tmp（codex plan-R17）：/tmp 会被系统清理，而「状态文件不见了」
#    在旧设计里等同于「用户主动撤销」→ 看门狗安静退出、端点却还开着。
#    放到脚本旁边的专用目录（跟部署目录一起在 /vol1 上，不会被 tmp 清理扫到）。
#    ⚠️ 但这只降低触发概率，**真正的修法是下面的「失联即关闭」**：
#    绝不再把「文件不在」当成撤销信号。
LOG=/tmp/kline-trainer-expose.log
UPSTREAM_HOST=127.0.0.1
UPSTREAM_PORT=8010
UPSTREAM="http://${UPSTREAM_HOST}:${UPSTREAM_PORT}"
POLL=5
# ⚠️ 最短窗口（codex plan-R9 F1）：`open 0` 或极短窗口会让看门狗在 `serve --bg`
#    真正落配置**之前**就到期 —— 它此刻读到的确实是 `No serve config`，于是「确认关闭
#    成功」、删掉状态文件、退出；随后端点才被开出来，却已经没有看门狗看着它了。
MIN_SECS=300
BOOT_GUARD_FILE=/etc/cron.d/kline-trainer-boot-guard
# ⚠️ 所有会改动「端点状态 / 看门狗状态」的子命令都必须**串行化**（codex plan-R11）：
#    close_loop 确认「No serve config」之后才去删状态文件，这中间若有并发的 open
#    装好新看门狗并开出端点，那一删就把新守卫拆了；若开的那一方随后被打断
#    （Ctrl-C / ssh 断），端点就留在开着、没人看管的状态。
LOCKFILE=/tmp/kline-trainer-expose.lock
LOCK_WAIT=120
CLOSE_LOOP_FAIL_LIMIT=120

SELF=$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$(basename "$0")

STATE_DIR="${SELF%/*}/.expose-state"
STATE="$STATE_DIR/deadline"
VERIFIED_OPEN="$STATE_DIR/verified_open"

mkdir -p "$STATE_DIR" 2>/dev/null; chmod 700 "$STATE_DIR" 2>/dev/null

ts() { timeout 30 docker exec -i "$TS_CTR" tailscale "$@" </dev/null; }
now() { date +%s; }
stamp() { date '+%Y-%m-%d %H:%M:%S'; }

# ── 归属令牌（codex plan-R9 F2 / 按代隔离文件）────────────────────────────
# 每代看门狗使用独立的 pid.<tok> / heartbeat.<tok> / adopted.<tok>，绝不共享同一文件。
# STATE = "<到期时间> <令牌>"，pid.<tok> = "<PID> <令牌> <启动时刻>"。
new_token() { printf '%s-%s' "$(date +%s%N)" "$$"; }
# 仅保留给 selftest 的 R10 cut 陷阱自检；生产路径一律走 read_state_snapshot。
state_deadline() { [ -f "$STATE" ] && cut -d' ' -f1 "$STATE" 2>/dev/null || echo ""; }
state_token()    { [ -f "$STATE" ] && cut -d' ' -f2 "$STATE" 2>/dev/null || echo ""; }
pidfile_for()    { printf '%s/pid.%s' "$STATE_DIR" "$1"; }
hbfile_for()     { printf '%s/heartbeat.%s' "$STATE_DIR" "$1"; }
adoptfile_for()  { printf '%s/adopted.%s' "$STATE_DIR" "$1"; }
pid_of()         { _pf=$(pidfile_for "$1"); [ -f "$_pf" ] && cut -d' ' -f1 "$_pf" 2>/dev/null || echo ""; }
pid_token()      { _pf=$(pidfile_for "$1"); [ -f "$_pf" ] && cut -d' ' -f2 "$_pf" 2>/dev/null || echo ""; }
pid_starttime()  { _pf=$(pidfile_for "$1"); [ -f "$_pf" ] && cut -d' ' -f3 "$_pf" 2>/dev/null || echo ""; }

# 进程的**启动时刻**（先剥掉可能含空格/括号的 `(comm)`，拒绝 Z/X 僵尸或死亡状态，再取第 20 字段即内核 tick starttime）。
proc_starttime() {
    awk '{ sub(/^.*\) /, ""); if ($1 == "Z" || $1 == "X") exit 1; print $20 }' "/proc/$1/stat" 2>/dev/null || echo ""
}

write_state() {   # <到期时间> <令牌>  —— 原子替换（先写临时文件再 mv）
    printf '%s %s\n' "$1" "$2" > "${STATE}.tmp.$$" && mv -f "${STATE}.tmp.$$" "$STATE"
}

# 单次读取并按字节校验 STATE，设置全局变量 _SD（到期时间戳）与 _ST（归属令牌）。
# 临时变量带 _rss_* 前缀，避免 dash 动态作用域覆盖调用方变量（如 close_loop 的循环计数）。
read_state_snapshot() {
    _SD=""; _ST=""
    [ -f "$STATE" ] || return 1
    _rss_nl=$(printf '\nX'); _rss_nl=${_rss_nl%X}
    _rss_snap=$(LC_ALL=C tr '\0' '\1' < "$STATE" 2>/dev/null && printf 'X') || return 1
    case "$_rss_snap" in *"${_rss_nl}X") _rss_snap=${_rss_snap%"${_rss_nl}X"} ;; *) return 1 ;; esac
    case "$_rss_snap" in *" "*) ;; *) return 1 ;; esac
    _rss_d=${_rss_snap%% *}; _rss_t=${_rss_snap#* }
    case "$_rss_d" in ''|*[!0-9]*|0?*) return 1 ;; esac
    [ "${#_rss_d}" -le 18 ] || return 1
    [ "$_rss_d" -ge 0 ] 2>/dev/null || return 1
    case "$_rss_t" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
    _SD=$_rss_d; _ST=$_rss_t
    return 0
}

# 原子非阻塞校验基线/应答文件（直接 O_RDONLY | O_NOFOLLOW | O_NONBLOCK + os.fstat(fd)，
# 消除 lstat 到 open 间 FIFO/symlink TOCTOU；仅在父目录存在且报 FileNotFoundError 时返回 ABSENT）。
read_verified_open_baseline() {
    _rvo_path=${1:-$VERIFIED_OPEN}
    python3 -c '
import os, re, stat, sys
p = sys.argv[1]
flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
fd = None
try:
    try:
        fd = os.open(p, flags)
    except FileNotFoundError:
        print("ABSENT" if os.path.isdir(os.path.dirname(p) or ".") else "UNREADABLE")
        sys.exit(0)
    except Exception:
        print("UNREADABLE")
        sys.exit(0)
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode):
        print("UNREADABLE")
        sys.exit(0)
    f = os.fdopen(fd, "rb")
    fd = None
    with f:
        raw = f.read(129)
    if len(raw) > 128 or not raw.endswith(b"\n"):
        print("UNREADABLE")
    else:
        body = raw[:-1].decode("ascii", "strict")
        print(body if re.fullmatch(r"[0-9]+-[0-9]+ [0-9]+-[0-9]+", body, flags=re.ASCII) else "UNREADABLE")
except Exception:
    print("UNREADABLE")
finally:
    if fd is not None:
        try:
            os.close(fd)
        except OSError:
            pass
' "$_rvo_path" 2>/dev/null || printf '%s\n' "UNREADABLE"
}

create_emergency_req() {
    python3 -c '
import os, sys
req_path = sys.argv[1]
tmp = req_path + ".tmp." + str(os.getpid())
with open(tmp, "wb") as f:
    f.write(b"1\n")
os.replace(tmp, req_path)
' "$STATE_DIR/req.$1" 2>/dev/null || true
}

# 原子写入 verified_open（非阻塞打开+fstat防FIFO卡锁），并为所有待应答的 req.<nonce> 原子落盘 ack.<nonce>。
write_verified_open() {
    python3 -c '
import os, re, stat, sys, time
p, tok, state_dir = sys.argv[1], sys.argv[2], sys.argv[3]
tmp = p + ".tmp." + str(os.getpid())
flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
cur_seq = 0
fd = None
try:
    fd = os.open(p, flags)
    st = os.fstat(fd)
    if stat.S_ISREG(st.st_mode):
        f = os.fdopen(fd, "rb")
        fd = None
        with f:
            raw = f.read(129)
        if len(raw) <= 128 and raw.endswith(b"\n"):
            body = raw[:-1].decode("ascii", "strict")
            if re.fullmatch(r"[0-9]+-[0-9]+ [0-9]+-[0-9]+", body, flags=re.ASCII):
                cur_seq = int(body.split(" ", 1)[0].split("-", 1)[0])
except Exception:
    cur_seq = 0
finally:
    if fd is not None:
        try:
            os.close(fd)
        except OSError:
            pass
next_seq = max(time.time_ns(), cur_seq + 1)
payload = f"{next_seq}-{os.getpid()} {tok}\n".encode("ascii")
try:
    with os.scandir(state_dir) as it:
        for entry in it:
            m = re.fullmatch(r"req\.([0-9]+-[0-9]+)", entry.name, flags=re.ASCII)
            if not m or not entry.is_file(follow_symlinks=False):
                continue
            nonce = m.group(1)
            ack_path = os.path.join(state_dir, f"ack.{nonce}")
            ack_tmp = f"{ack_path}.tmp.{os.getpid()}"
            try:
                with open(ack_tmp, "wb") as af:
                    af.write(payload)
                os.replace(ack_tmp, ack_path)
            except Exception:
                try:
                    os.unlink(ack_tmp)
                except OSError:
                    pass
except Exception:
    pass
try:
    with open(tmp, "wb") as f:
        f.write(payload)
    os.replace(tmp, p)
except Exception:
    try:
        os.unlink(tmp)
    except OSError:
        pass
' "$VERIFIED_OPEN" "$1" "$STATE_DIR" 2>/dev/null || true
}

# 「当前确实有一个活着的看门狗，且它就是当前 STATE 的已接管归属者且令牌为 <tok>」
watchdog_owns_token() {
    _wot_tok=$1
    [ -n "$_wot_tok" ] || return 1
    read_state_snapshot || return 1
    [ "$_ST" = "$_wot_tok" ] || return 1
    _wot_p=$(pid_of "$_wot_tok"); _wot_pt=$(pid_token "$_wot_tok"); _wot_pst=$(pid_starttime "$_wot_tok")
    [ -n "$_wot_p" ] && [ -n "$_wot_pt" ] && [ -n "$_wot_pst" ] || return 1
    [ "$_wot_pt" = "$_wot_tok" ] || return 1
    [ -f "$(adoptfile_for "$_wot_tok")" ] || return 1
    kill -0 "$_wot_p" 2>/dev/null || return 1
    # PID 复用与僵尸防护：启动时刻必须与登记时一致（且非 Z/X 态）
    [ "$(proc_starttime "$_wot_p")" = "$_wot_pst" ] || return 1
    # 心跳新鲜度：允许 3 个轮询周期 + 关闭重试的最大退避（60 秒）
    _wot_hb=$(cat "$(hbfile_for "$_wot_tok")" 2>/dev/null)
    case "$_wot_hb" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#_wot_hb}" -le 18 ] || return 1
    [ $(( $(now) - _wot_hb )) -le $(( POLL * 3 + 60 )) ]
}

# 返回 0 = 当前存在合法状态且该代看门狗已接管并活着（同时暴露 _SD/_ST）。
watchdog_owns_state() {
    read_state_snapshot || return 1
    watchdog_owns_token "$_ST"
}

# ── 判据（抽成函数，selftest 直接喂合成文本，无需碰真实端点）────────────────
# 返回 0 = 这份 serve 状态是「我们要的、且安全的」
# ⚠️ 形态校验解析 **JSON**，不做文本子串匹配（codex plan-R20 F2）。
#    旧判据是「输出里不含 funnel 且含 8010」—— `18010` 能过、
#    「改了端点但另有一条到 8010 的无关路由」也能过。
#    tailscale serve status --json 给的是机器可读的完整配置，逐项比对：
#      · 不得有 AllowFunnel（funnel 会暴露到公网，spec §4-D1 硬禁令）
#      · TCP 监听**有且仅有** 443，且是 HTTPS
#      · Web 只有**一个**主机名、端口 443
#      · 该主机名下 Handlers **有且仅有** "/"，Proxy 恰为 http://127.0.0.1:8010
#      · 不得有其它顶层键（Services / 额外监听等）
#    ⚠️ 空的 {} = 根本没开，也算不合格。
#    $1 = `serve status --json` 的原始输出；返回 0 = 形态正确。
serve_json_is_expected() {
    printf '%s' "$1" | python3 -c '
import json, sys
want_proxy = "http://" + sys.argv[1] + ":" + sys.argv[2]
want_port = "443"
try:
    cfg = json.load(sys.stdin)
except Exception as ex:
    print("SERVE_JSON_UNPARSABLE"); sys.exit(1)
if not isinstance(cfg, dict) or not cfg:
    print("SERVE_NOT_CONFIGURED"); sys.exit(1)
if cfg.get("AllowFunnel"):
    print("FUNNEL_DETECTED"); sys.exit(1)
allowed_top = {"TCP", "Web", "AllowFunnel"}
extra = set(cfg) - allowed_top
if extra:
    print("SERVE_UNEXPECTED_TOPLEVEL:" + ",".join(sorted(extra))); sys.exit(1)
tcp = cfg.get("TCP") or {}
if list(tcp) != [want_port] or not (tcp.get(want_port) or {}).get("HTTPS"):
    print("SERVE_TCP_UNEXPECTED"); sys.exit(1)
web = cfg.get("Web") or {}
if len(web) != 1:
    print("SERVE_WEB_HOST_COUNT"); sys.exit(1)
host = next(iter(web))
if not host.endswith(":" + want_port):
    print("SERVE_WEB_HOST_PORT"); sys.exit(1)
handlers = (web[host] or {}).get("Handlers") or {}
if list(handlers) != ["/"]:
    print("SERVE_HANDLERS_UNEXPECTED"); sys.exit(1)
h = handlers["/"] or {}
if h.get("Proxy") != want_proxy:
    print("SERVE_PROXY_MISMATCH:" + str(h.get("Proxy"))); sys.exit(1)
if set(h) - {"Proxy", "Path", "Text"}:
    print("SERVE_HANDLER_EXTRA_KEYS"); sys.exit(1)
sys.exit(0)
' "$UPSTREAM_HOST" "$UPSTREAM_PORT"
}

# ⚠️ 开机守卫**不再动用户的 crontab**（codex plan-R13/R14/R15 连提三轮）。
#    早先是「整表读—改—写」：`crontab -l | 改 | crontab -`。两个层次的问题 ——
#    ① 读失败时空输出会覆盖整张表，把无关定时任务全删掉（R13，当时修了）；
#    ② 更根本的是**丢失更新关不掉**（R14/R15）：本脚本的锁只串行化自己，
#       别的管理员或自动化任务在「读」与「写」之间的改动会被整表替换抹掉，
#       而且**「我覆盖了别人」这个方向从本侧无法检测**（已实测确认）。
#       我一度把它记成「接受的残留 + 操作时别同时改」——**那个处置站不住**：
#       口头约束挡不住自动化任务，而 NAS 上丢掉的很可能是备份任务。
#    现在改用 **/etc/cron.d 下的独立文件**：创建/删除互不影响，不读也不改任何
#    共享表，那一整类竞态**根本不存在**（不是把窗口缩小，是消灭）。
#    代价：写 /etc/cron.d 需要 root，本机 agate1234 无免密 sudo →
#    装/卸变成**由 user 跑一条命令**（与 P1/P5 同类），脚本负责生成命令并核验。
# 守卫文件的**完整期望内容**（两行）。检测与安装都以它为唯一真相。
# ⚠️ 自带 PATH 行（与同目录 /etc/cron.d/sysstat 的惯例一致）：cron 跑任务时环境是
#    受限的。本机实测 docker 在 /usr/bin、且 /etc/crontab 的 PATH 覆盖得到，
#    但那是**当前**的巧合 —— 把 PATH 写进守卫文件，才不依赖系统默认值。
BOOT_GUARD_PATH='/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin'

# ⚠️ cron 行里的路径**不能带空白**：cron 按空白切字段，带空格的路径会被切碎，
#    而且是**静默**坏掉（守卫看着装上了，开机时却跑不起来）。部署目录
#    /vol1/1000/agate1234/kline-trainer 不带空格；这里加一道硬检查免得将来踩。
assert_self_path_sane() {
    case "$SELF" in
        *[[:space:]]*)
            printf '%s\n' "BAD_SCRIPT_PATH: 脚本路径含空白，cron 会把它切碎 —— 请把脚本放到不带空格的目录：$SELF"
            return 1 ;;
    esac
    return 0
}

boot_guard_line() {
    printf '@reboot %s %s boot-close >>%s 2>&1' "$(id -un)" "$SELF" "$LOG"
}

boot_guard_content() {
    printf 'PATH=%s\n%s\n' "$BOOT_GUARD_PATH" "$(boot_guard_line)"
}

# ⚠️ 必须**逐字精确匹配**，不能只找子串（codex plan-R16）。
#    早先写的是「文件存在 且 内容含 boot-close」—— 一行**注释** `# boot-close`、
#    一条写坏的 cron 行、路径或用户名不对、甚至别的命令里恰好带这几个字，
#    统统都能骗过去；open 于是认为「重启守卫在」而把零认证端点开出来，
#    重启后端点回来却没人关。
#    现在：剥掉空行与注释后剩下的**活动行**，必须与期望内容**完全一致**
#    （含定时表达式、以哪个用户跑、脚本绝对路径、参数、重定向、PATH 行）。
# ⚠️ 光内容对还不够，**属主和权限也得对**（codex plan-R18）。
#    cron 手册原文：「/etc/crontab 和 /etc/cron.d 下的文件必须属主为 root，
#    且不能被组或其他人写」——不满足时 cron **直接忽略**这个文件。
#    而安装用的 `sudo tee` 覆盖一个**已存在**的文件时**不会修正属主**：
#    于是会出现「内容一字不差、检测通过、cron 却根本不跑它」——
#    open 以为重启守卫在，把零认证端点开出来，重启后端点回来却没人关。
#    $1 = 待检文件；返回 0 = cron 会认。
boot_guard_file_perms_ok() {
    _f=$1
    _st=$(stat -c '%U %A' "$_f" 2>/dev/null) || return 1
    _owner=${_st%% *}
    _mode=${_st##* }
    [ "$_owner" = "root" ] || return 1
    # -rw-r--r-- ：第 6 位是组写位，第 9 位是其他人写位
    [ "$(printf '%s' "$_mode" | cut -c6)" = "w" ] && return 1
    [ "$(printf '%s' "$_mode" | cut -c9)" = "w" ] && return 1
    return 0
}

boot_guard_installed() {
    [ -f "$BOOT_GUARD_FILE" ] || return 1
    boot_guard_file_perms_ok "$BOOT_GUARD_FILE" || return 1
    _bgi_nl=$(printf '\nX'); _bgi_nl=${_bgi_nl%X}
    _bgi_tail=$(tail -c 1 "$BOOT_GUARD_FILE" 2>/dev/null && printf 'X') || return 1
    [ "$_bgi_tail" = "${_bgi_nl}X" ] || return 1
    _active=$(grep -vE '^[[:space:]]*(#|$)' "$BOOT_GUARD_FILE" 2>/dev/null)
    _want=$(boot_guard_content | grep -vE '^[[:space:]]*(#|$)')
    [ "$_active" = "$_want" ]
}

# ⚠️ 这两个函数一律用 printf 输出，**不用 echo**（本机 /bin/sh 是 dash，
#    dash 的 echo 会解释 \n 之类的转义 —— 实测把给 user 的那条安装命令
#    从中间打断成了两行，粘贴过去是坏的）。
# ⚠️ 远程命令先装进变量、再用 printf 的 %s 占位符打出来，**不要**把它拼进
#    另一层引号里 —— 实测那样会把 \n 打成 \\n、把 && 打成 \&\&，粘过去同样是坏的。
print_boot_guard_install() {
    _remote="printf 'PATH=%s\n%s\n' '$BOOT_GUARD_PATH' '$(boot_guard_line)' | sudo tee $BOOT_GUARD_FILE >/dev/null && sudo chown root:root $BOOT_GUARD_FILE && sudo chmod 644 $BOOT_GUARD_FILE && echo INSTALLED"
    printf '%s\n' "开机守卫要写到：$BOOT_GUARD_FILE"
    printf '%s\n' "这个文件属于 root，所以**这一步得你自己跑**（会问 NAS 密码）。"
    printf '\n'
    printf '%s\n' "在你自己的终端里，把下面这一整行粘贴进去（把 <NAS地址> 换成 NAS 的 IP）："
    printf '\n'
    printf '  ssh %s@<NAS地址> "%s"\n' "$(id -un)" "$_remote"
    printf '\n'
    printf '%s\n' "看到 INSTALLED 之后，回来跑：$SELF boot-guard-status"
}

print_boot_guard_remove() {
    _remote="sudo rm -f $BOOT_GUARD_FILE && echo REMOVED"
    printf '%s\n' "在你自己的终端里跑（会问 NAS 密码，把 <NAS地址> 换成 NAS 的 IP）："
    printf '\n'
    printf '  ssh %s@<NAS地址> "%s"\n' "$(id -un)" "$_remote"
}

# 等 docker 与 tailscale 容器就绪（开机时 cron 可能跑在它们起来之前）。
wait_ready() {
    _limit=$1; _t=0
    while [ "$_t" -lt "$_limit" ]; do
        if timeout 15 docker exec -i "$TS_CTR" tailscale version </dev/null >/dev/null 2>&1; then
            return 0
        fi
        sleep 10; _t=$((_t + 10))
    done
    return 1
}

# 严格分离 stdout 与 stderr 确认端点关闭：要求 rc=0、stderr 为空、stdout 精确等于 "No serve config\n"。
serve_is_confirmed_closed() {
    _SCC_RC=1
    _scc_dir=$(mktemp -d /tmp/kline-serve-chk.XXXXXX 2>/dev/null) || return 1
    _scc_nl=$(printf '\nX'); _scc_nl=${_scc_nl%X}
    timeout 30 docker exec -i "$TS_CTR" tailscale serve status </dev/null >"$_scc_dir/out" 2>"$_scc_dir/err"
    _SCC_RC=$?
    _scc_out=$(LC_ALL=C tr '\0' '\1' < "$_scc_dir/out" 2>/dev/null && printf 'X') || { rm -rf "$_scc_dir"; return 1; }
    _scc_err=$(LC_ALL=C tr '\0' '\1' < "$_scc_dir/err" 2>/dev/null && printf 'X') || { rm -rf "$_scc_dir"; return 1; }
    rm -rf "$_scc_dir"
    [ "$_SCC_RC" -eq 0 ] || return 1
    [ "$_scc_err" = "X" ] || return 1
    [ "$_scc_out" = "No serve config${_scc_nl}X" ]
}

# ⭐ **唯一**的关闭实现（codex plan-R8）：反复 reset 并读 status，
#    只有确认 `No serve config` 才返回 0。`$1` = 最长秒数（0=不限时），`$2` = 可选心搏令牌。
close_loop() {
    _cl_limit=$1; _cl_hb_tok=${2:-}; _cl_t=0; _cl_try=0
    _cl_tok0=""; read_state_snapshot && _cl_tok0=$_ST
    while : ; do
        _cl_try=$((_cl_try + 1))
        if [ -n "$_cl_hb_tok" ]; then
            _cl_hbf=$(hbfile_for "$_cl_hb_tok")
            printf '%s\n' "$(now)" > "${_cl_hbf}.tmp.$$" 2>/dev/null && mv -f "${_cl_hbf}.tmp.$$" "$_cl_hbf" 2>/dev/null
        fi
        timeout 30 docker exec -i "$TS_CTR" tailscale serve reset </dev/null >>"$LOG" 2>&1
        if serve_is_confirmed_closed; then
            _cl_tok1=""; read_state_snapshot && _cl_tok1=$_ST
            if { [ -n "$_cl_tok0" ] && [ -n "$_cl_tok1" ] && [ "$_cl_tok1" != "$_cl_tok0" ]; } \
                || { [ -z "$_cl_tok0" ] && [ -n "$_cl_tok1" ]; }; then
                # 归属在本次关闭期间变了 = 有并发方开了新窗口。**绝不删新一代的状态**，
                # 也不谎称关闭成功（此刻端点很可能已经被对方重新开出来了）。
                echo "$(stamp) CLOSE_ABORTED_OWNERSHIP_CHANGED: 归属从 [${_cl_tok0}] 变成 [${_cl_tok1}]，不删状态、不宣告成功" >>"$LOG"
                return 1
            fi
            echo "$(stamp) CLOSE_CONFIRMED: No serve config（第 ${_cl_try} 次尝试）" >>"$LOG"
            rm -f "$STATE"
            return 0
        fi
        _cl_rc=$_SCC_RC
        echo "$(stamp) CLOSE_RETRY: 第 ${_cl_try} 次未确认（rc=${_cl_rc}）—— 保持 armed 继续重试" >>"$LOG"
        _cl_back=$((_cl_try * 10)); [ "$_cl_back" -gt 60 ] && _cl_back=60
        if [ "$_cl_limit" -ne 0 ]; then
            _cl_t=$((_cl_t + _cl_back))
            if [ "$_cl_t" -ge "$_cl_limit" ]; then
                echo "$(stamp) CLOSE_GIVE_UP: ${_cl_limit} 秒内未能确认关闭 —— 端点可能仍开着，需人工处理" >>"$LOG"
                return 1
            fi
        fi
        sleep "$_cl_back"
    done
}

# 在创建 req.<nonce>、写日志与 fork() 之前即安装 SIGHUP 忽略，彻底消除挂断竞争窗口。
spawn_emergency_close_retry() {
    trap '' HUP PIPE
    _close_nonce=$(new_token)
    create_emergency_req "$_close_nonce"
    echo "$(stamp) ARM_CLOSE_RETRY_BG: 无看门狗保护且有界关闭未确认，拉起免 HUP 后台重试（nonce=${_close_nonce}）" >>"$LOG"
    (
        trap '' HUP
        (
            exec 9>&-
            unset EXPOSE_LOCK_HELD
            exec nohup sh -c '
                trap "" HUP
                SELF="$1"; POLL="$2"; NONCE="$3"
                while : ; do
                    "$SELF" close-loop 30 EMERGENCY "$NONCE"
                    _rc=$?
                    if [ "$_rc" -eq 0 ] || [ "$_rc" -eq 10 ]; then
                        exit 0
                    fi
                    sleep "$POLL"
                done
            ' _ "$SELF" "$POLL" "$_close_nonce"
        ) </dev/null >/dev/null 2>&1 &
    )
}

fail_closed_without_watchdog() {
    trap '' HUP PIPE
    if close_loop "$CLOSE_LOOP_FAIL_LIMIT"; then
        return 0
    fi
    spawn_emergency_close_retry
    return 1
}

# 把当前窗口**立即到期**，交给看门狗去「关到确认为止」。
expire_to_watchdog() {
    if read_state_snapshot; then
        _etw_tok=$_ST
        if write_state "$(now)" "$_etw_tok" && watchdog_owns_token "$_etw_tok"; then
            echo "已把关闭交还看门狗（归属令牌已保留；它会重试直到确认 No serve config）"
            return 0
        fi
    fi
    echo "EXPIRE_FAILED: 交不出去（令牌缺失或归属对不上）—— 改为同步关闭"
    if fail_closed_without_watchdog; then echo "已确认关闭"; return 0; fi
    echo "⚠️ 未能确认关闭，请立刻查 $LOG 并手动跑 expose.sh close"
    return 1
}

disarm() {
    rm -f "$STATE"
    if [ -f "$STATE" ]; then echo "DISARM_FAILED: 删不掉 $STATE"; return 1; fi
    return 0
}

# 装一个**新一代**看门狗（支持同一代安全续期复用；renew 不走这里）
arm() {
    _secs=$1
    if watchdog_owns_state; then
        _reuse_tok=$_ST
        if write_state "$(( $(now) + _secs ))" "$_reuse_tok" && watchdog_owns_token "$_reuse_tok"; then
            read_state_snapshot >/dev/null 2>&1 || true
            echo "WATCHDOG_ARMED 到期时刻=$(date -d "@${_SD}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '%s' "${_SD}")"
            return 0
        fi
    fi

    _tok=$(new_token)
    (
        trap '' HUP
        (
            exec 9>&-
            unset EXPOSE_LOCK_HELD
            exec nohup sh -c '
                STATE="$1"; LOG="$2"; POLL="$3"; STATE_DIR="$4"; SELF="$5"; MYTOK="$6"; CTR="$7"; LOCKFILE="$8"
                PIDF="$STATE_DIR/pid.$MYTOK"
                HBF="$STATE_DIR/heartbeat.$MYTOK"
                ADOPT="$STATE_DIR/adopted.$MYTOK"
                _nl=$(printf "\nX"); _nl=${_nl%X}

                write_hb() {
                    printf "%s\n" "$(date +%s)" > "${HBF}.tmp.$$" 2>/dev/null && mv -f "${HBF}.tmp.$$" "$HBF" 2>/dev/null
                }

                cleanup_pidfile() {
                    rm -f "$PIDF" "${PIDF}.tmp.$$" "$HBF" "${HBF}.tmp.$$" "$ADOPT" "${ADOPT}.tmp.$$"
                }
                trap cleanup_pidfile EXIT

                _st_tick=$(awk '\''{ sub(/^.*\) /, ""); if ($1 == "Z" || $1 == "X") exit 1; print $20 }'\'' "/proc/$$/stat" 2>/dev/null || echo "")
                printf "%s %s %s\n" "$$" "$MYTOK" "$_st_tick" > "${PIDF}.tmp.$$" && mv -f "${PIDF}.tmp.$$" "$PIDF"
                write_hb
                stamp() { date "+%Y-%m-%d %H:%M:%S"; }

                read_wd_state() {
                    [ -f "$STATE" ] || return 1
                    _snap=$(LC_ALL=C tr '\''\0'\'' '\''\1'\'' < "$STATE" 2>/dev/null && printf "X") || return 1
                    case "$_snap" in *"${_nl}X") _snap=${_snap%"${_nl}X"} ;; *) return 1 ;; esac
                    case "$_snap" in *" "*) ;; *) return 1 ;; esac
                    _d=${_snap%% *}; _t=${_snap#* }
                    case "$_d" in ""|*[!0-9]*|0?*) return 1 ;; esac
                    [ "${#_d}" -le 18 ] || return 1
                    [ "$_d" -ge 0 ] 2>/dev/null || return 1
                    case "$_t" in ""|*[!A-Za-z0-9._-]*) return 1 ;; esac
                    return 0
                }

                request_locked_close() {
                    _reason=$1
                    "$SELF" close-loop 0 "$MYTOK" "$_reason"
                    _rc=$?
                    if [ "$_rc" -eq 0 ] || [ "$_rc" -eq 10 ]; then
                        exit 0
                    fi
                    if [ "$_rc" -eq 11 ]; then
                        write_hb
                        return 0
                    fi
                    echo "$(stamp) WATCHDOG_KEEPS_TRYING: close-loop rc=${_rc}（锁被占或归属有变）—— 仍持有归属，不退出" >>"$LOG"
                    return 0
                }

                # 持锁握手：等待 STATE 提交到 MYTOK；若能拿到锁且 STATE 非 MYTOK，说明父进程未提交即中止。
                _h=0; _adopted=0
                while [ "$_h" -lt 10 ]; do
                    if read_wd_state && [ "$_t" = "$MYTOK" ]; then
                        : > "${ADOPT}.tmp.$$" 2>/dev/null && mv -f "${ADOPT}.tmp.$$" "$ADOPT" 2>/dev/null
                        _adopted=1
                        break
                    fi
                    if exec 8>>"$LOCKFILE" 2>/dev/null; then
                        if flock -n 8 2>/dev/null; then
                            if read_wd_state && [ "$_t" = "$MYTOK" ]; then
                                exec 8>&-
                                : > "${ADOPT}.tmp.$$" 2>/dev/null && mv -f "${ADOPT}.tmp.$$" "$ADOPT" 2>/dev/null
                                _adopted=1
                                break
                            fi
                            exec 8>&-
                            exit 0
                        fi
                        exec 8>&-
                    fi
                    sleep 1
                    _h=$((_h + 1))
                done
                [ "$_adopted" -eq 1 ] || exit 0

                while : ; do
                    write_hb
                    if ! read_wd_state; then
                        request_locked_close "state-lost"
                        sleep "$POLL"
                        continue
                    fi
                    if [ "$_t" != "$MYTOK" ]; then
                        request_locked_close "superseded"
                        sleep "$POLL"
                        continue
                    fi
                    if [ "$(date +%s)" -ge "$_d" ]; then
                        request_locked_close "expired"
                    fi
                    sleep "$POLL"
                done
            ' _ "$STATE" "$LOG" "$POLL" "$STATE_DIR" "$SELF" "$_tok" "$TS_CTR" "$LOCKFILE"
        ) </dev/null >/dev/null 2>&1 &
    )

    _cand_registered_ok() {
        _p=$(pid_of "$_tok"); _pt=$(pid_token "$_tok"); _pst=$(pid_starttime "$_tok")
        [ -n "$_p" ] && [ -n "$_pt" ] && [ -n "$_pst" ] || return 1
        [ "$_pt" = "$_tok" ] || return 1
        kill -0 "$_p" 2>/dev/null || return 1
        [ "$(proc_starttime "$_p")" = "$_pst" ] || return 1
        _hb=$(cat "$(hbfile_for "$_tok")" 2>/dev/null)
        case "$_hb" in ''|*[!0-9]*) return 1 ;; esac
        [ "${#_hb}" -le 18 ] || return 1
        [ $(( $(now) - _hb )) -le $(( POLL * 3 + 60 )) ]
    }

    _w=0; _reg=0
    while [ "$_w" -lt 5 ]; do
        if _cand_registered_ok; then _reg=1; break; fi
        sleep 1
        _w=$((_w + 1))
    done
    if [ "$_reg" -ne 1 ]; then
        echo "ARM_FAILED: 看门狗未完成登记"
        if ! watchdog_owns_state; then
            fail_closed_without_watchdog >/dev/null 2>&1 || true
        fi
        return 1
    fi

    if ! write_state "$(( $(now) + _secs ))" "$_tok"; then
        echo "ARM_FAILED: 写不了 $STATE"
        if ! watchdog_owns_state; then
            fail_closed_without_watchdog >/dev/null 2>&1 || true
        fi
        return 1
    fi

    _w=0; _ad=0
    while [ "$_w" -lt 5 ]; do
        if watchdog_owns_token "$_tok"; then _ad=1; break; fi
        sleep 1
        _w=$((_w + 1))
    done
    if [ "$_ad" -ne 1 ]; then
        echo "ARM_FAILED: 看门狗未确认接管或归属对不上"
        if ! watchdog_owns_state; then
            fail_closed_without_watchdog >/dev/null 2>&1 || true
        fi
        return 1
    fi
    read_state_snapshot >/dev/null 2>&1 || true
    echo "WATCHDOG_ARMED 到期时刻=$(date -d "@${_SD}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '%s' "${_SD}")"
    return 0
}

# 需要串行化的子命令：直接以描述符 fd 9 持有互斥锁（不设 EXPOSE_LOCK_HELD 绕过开关，不向后台看门狗泄漏 fd 9）。
case "${1:-}" in
open|renew|close|close-loop|boot-close)
    exec 9>>"$LOCKFILE" || { echo "LOCK_ERROR: 打不开互斥锁 $LOCKFILE"; exit 1; }
    flock -w "$LOCK_WAIT" -E 99 9
    _rc=$?
    if [ "$_rc" -eq 99 ]; then
        echo "LOCK_TIMEOUT: ${LOCK_WAIT} 秒内没拿到互斥锁（另有一个 open/close/boot-close 在跑）—— 本次什么都没做"
        exit 99
    elif [ "$_rc" -ne 0 ]; then
        echo "LOCK_ERROR: 获取互斥锁失败（rc=$_rc）"
        exit "$_rc"
    fi
    trap '' HUP PIPE
    ;;
esac

case "${1:-}" in
boot-guard-status)
    assert_self_path_sane || exit 1
    # ⚠️ 为什么必须有开机守卫（codex plan-R7 F2）：超时看门狗是 /tmp 里的状态文件
    #    加一个进程，而 tailscale 的 serve 配置是**持久**的。NAS 一重启，守卫没了、
    #    端点却回来了 —— 正好回到「零认证端点无人看管地一直开着」这个本要防的状态。
    #    这条 @reboot 让开机时**无条件关闭**：真在验收中途重启，重跑一次 open 即可。
    if boot_guard_installed; then
        echo "守卫文件: $BOOT_GUARD_FILE"
        sed 's/^/  /' "$BOOT_GUARD_FILE"
        echo "BOOT_GUARD_OK"
    else
        if [ -f "$BOOT_GUARD_FILE" ] && ! boot_guard_file_perms_ok "$BOOT_GUARD_FILE"; then
            echo "BOOT_GUARD_BAD_PERMS: $BOOT_GUARD_FILE 存在但属主/权限不对（cron 会直接忽略它）"
            stat -c '  当前: 属主=%U 组=%G 权限=%A' "$BOOT_GUARD_FILE" 2>/dev/null
            echo "  cron 要求: 属主 root，且不可被组或其他人写"
        else
            echo "BOOT_GUARD_MISSING: $BOOT_GUARD_FILE 不存在，或内容与期望不一致"
        fi
        echo
        print_boot_guard_install
        exit 1
    fi
    ;;
show-boot-guard-install)
    assert_self_path_sane || exit 1
    print_boot_guard_install
    ;;
show-boot-guard-remove)
    print_boot_guard_remove
    ;;

open)
    _secs=${2:-}
    case "$_secs" in ''|*[!0-9]*) echo "USAGE: expose.sh open <秒>"; exit 2 ;; esac
    # ⚠️ 拒绝 0 与过短窗口（codex plan-R9 F1）：看门狗会在 serve 真正落配置**之前**
    #    就到期，此刻读到的确实是 No serve config → 它「确认关闭成功」、删状态、退出；
    #    随后端点才被开出来，却已经没有看门狗看着。
    if [ "$_secs" -lt "$MIN_SECS" ]; then
        echo "REFUSING_TO_OPEN: 窗口至少 ${MIN_SECS} 秒（给的是 ${_secs}）"
        exit 2
    fi
    # ⚠️ 次序是判据的一部分：两道关闭保证都装好，才允许开端点。
    if ! boot_guard_installed; then
        echo "REFUSING_TO_OPEN: 开机守卫没装 —— 先跑 '$SELF show-boot-guard-install' 按提示装好再来"
        exit 1
    fi
    arm "$_secs" || { echo "REFUSING_TO_OPEN: 看门狗没装上，不开端点"; exit 1; }

    _out=$(ts serve --bg --https=443 "$UPSTREAM" 2>&1); _rc=$?
    if [ "$_rc" -ne 0 ]; then
        printf '%s\n' "$_out"
        if printf '%s' "$_out" | grep -qi 'Serve is not enabled'; then
            echo "SERVE_FAILED: tailnet 还没开启 **Serve 功能**（与 HTTPS 证书是两个开关）"
        elif printf '%s' "$_out" | grep -qi 'cert\|HTTPS'; then
            echo "SERVE_FAILED: tailnet 还没开启 **HTTPS 证书**"
        else
            echo "SERVE_FAILED: 端点没开成（rc=$_rc）"
        fi
        # ⚠️ **绝不在这里直接 disarm**（codex plan-R8 F1）：`serve --bg` 有可能
        #    **先落了配置再超时/非零退出** —— 此刻端点是否存在并不确定。
        #    正确做法是把到期时间设成「现在」，让看门狗接手「关到确认为止」。
        expire_to_watchdog
        echo "请随后跑 expose.sh status 复核"
        exit 1
    fi

    # ⚠️ 分开取输出与退出码（codex plan-R7 F3）：原来是 `ts serve status | grep -qi funnel`，
    #    status 命令本身失败时「没匹配到 funnel」会被当成「没有 funnel」，于是一路走到
    #    EXPOSE_OK —— 把失败读成了成功。零认证的端点上这尤其危险。
    _st=$(ts serve status --json 2>&1); _strc=$?
    if [ "$_strc" -ne 0 ]; then
        echo "STATUS_UNVERIFIABLE: 开完之后读不到 serve 状态（rc=$_strc）—— 失败关闭"
        printf '%s\n' "$_st"
        expire_to_watchdog
        echo "请随后跑 expose.sh status 复核"
        exit 1
    fi
    if ! _why=$(serve_json_is_expected "$_st"); then
        echo "$_why: serve 配置不是预期形态 —— 失败关闭"
        printf '%s\n' "$_st"
        expire_to_watchdog
        echo "请随后跑 expose.sh status 复核"
        exit 1
    fi
    printf '%s\n' "$_st"
    # ⚠️ 打印成功之前**再复核一次归属**（codex plan-R9 F1）：端点已经开出来了，
    #    此刻必须证明「确实有一个活着的看门狗，且它就是当前状态的归属者」。
    if ! watchdog_owns_state; then
        echo "WATCHDOG_LOST: 端点已开但看门狗不在（或归属对不上）—— 立即关闭"
        if fail_closed_without_watchdog; then
            echo "已确认关闭；请重跑 open"
        else
            echo "⚠️ 未能确认关闭，请立刻查 $LOG 并手动跑 expose.sh close"
        fi
        exit 1
    fi
    write_verified_open "$_ST"
    echo "EXPOSE_OK"
    ;;
status)
    echo "--- serve status ---"
    _st=$(ts serve status 2>&1); _strc=$?
    printf '%s\n' "$_st"
    [ "$_strc" -ne 0 ] && echo "⚠️ STATUS_UNVERIFIABLE: 读不到 serve 状态（rc=$_strc）—— 别当成「没开」"
    echo "--- watchdog ---"
    if [ -f "$STATE" ]; then
        if read_state_snapshot; then
            echo "WATCHDOG_ARMED 剩余秒数=$(( _SD - $(now) ))"
        else
            echo "WATCHDOG_STATE_MALFORMED: 状态文件格式非法"
        fi
        if watchdog_owns_state; then
            echo "WATCHDOG_OWNS_STATE pid=$(pid_of "$_ST")"
        else
            echo "WATCHDOG_OWNERSHIP_LOST: 状态文件在但没有归属明确的活看门狗 —— 立刻跑 expose.sh close"
        fi
    else
        echo "WATCHDOG_ABSENT"
    fi
    echo "--- boot guard ---"
    if boot_guard_installed; then echo "BOOT_GUARD_INSTALLED ($BOOT_GUARD_FILE)"; else echo "BOOT_GUARD_MISSING: 跑 show-boot-guard-install 看怎么装"; fi
    echo "--- 日志 ---"
    if [ -f "$LOG" ]; then tail -3 "$LOG"; else echo "(无)"; fi
    echo "STATUS_DONE"
    ;;
renew)
    _secs=${2:-}
    case "$_secs" in ''|*[!0-9]*) echo "USAGE: expose.sh renew <秒>"; exit 2 ;; esac
    if [ "$_secs" -lt "$MIN_SECS" ]; then echo "RENEW_REFUSED: 窗口至少 ${MIN_SECS} 秒"; exit 2; fi
    # ⚠️ 续期**不重启看门狗**（codex plan-R9 F2）：只原子替换到期时间，令牌不变，进程不动。
    if watchdog_owns_state; then
        _tok=$_ST
        _st=$(ts serve status --json 2>&1); _strc=$?
        if [ "$_strc" -ne 0 ]; then
            echo "RENEW_REFUSED: 读不到 serve 状态（rc=$_strc）—— 不延期，改为关闭"
            printf '%s\n' "$_st"
            write_state "$(now)" "$_tok" >/dev/null 2>&1 || true
            if fail_closed_without_watchdog; then echo "已确认关闭；要继续验收请重跑 open"; else echo "⚠️ 未能确认关闭，请查 $LOG"; fi
            exit 1
        fi
        if ! _why=$(serve_json_is_expected "$_st"); then
            echo "RENEW_REFUSED: $_why —— 端点形态已经不是我们开的那个，不延期，改为关闭"
            printf '%s\n' "$_st"
            write_state "$(now)" "$_tok" >/dev/null 2>&1 || true
            if fail_closed_without_watchdog; then echo "已确认关闭；要继续验收请重跑 open"; else echo "⚠️ 未能确认关闭，请查 $LOG"; fi
            exit 1
        fi
        if ! write_state "$(( $(now) + _secs ))" "$_tok"; then
            echo "RENEW_FAILED: 写不了状态 —— 端点开着且无法保证按时关，改为立即关闭"
            if fail_closed_without_watchdog; then echo "已确认关闭；要继续验收请重跑 open"; else echo "⚠️ 未能确认关闭，请查 $LOG"; fi
            exit 1
        fi
        if read_state_snapshot && watchdog_owns_token "$_tok"; then
            echo "RENEW_OK 新到期时刻=$(date -d "@${_SD}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '%s' "${_SD}")"
        else
            echo "RENEW_FAILED: 写完之后归属对不上（看门狗可能刚被杀）—— 立即关闭"
            if fail_closed_without_watchdog; then echo "已确认关闭；要继续验收请重跑 open"; else echo "⚠️ 未能确认关闭，请查 $LOG"; fi
            exit 1
        fi
    else
        echo "RENEW_FAILED: 当前没有归属明确的看门狗 —— 立即关闭以免端点无人看管"
        if fail_closed_without_watchdog; then echo "已确认关闭；要继续验收请重跑 open"; else echo "⚠️ 未能确认关闭，请查 $LOG"; fi
        exit 1
    fi
    ;;
close)
    trap '' HUP PIPE
    if close_loop "$CLOSE_LOOP_FAIL_LIMIT"; then
        echo "CLOSE_OK"
    else
        if read_state_snapshot; then
            _cl_st=$_ST
            if watchdog_owns_token "$_cl_st"; then
                write_state "$(now)" "$_cl_st" >/dev/null 2>&1 || true
            fi
        fi
        spawn_emergency_close_retry
        echo "CLOSE_FAILED: ${CLOSE_LOOP_FAIL_LIMIT} 秒内未能确认 No serve config —— 已拉起免 HUP 后台重试；请查 $LOG"
        exit 1
    fi
    ;;
close-loop)
    _lim=${2:-0}
    _wd_tok=${3:-}
    _wd_reason=${4:-}
    case "$_lim" in ''|*[!0-9]*) echo "USAGE: expose.sh close-loop <秒|0>"; exit 2 ;; esac
    if [ -z "$_wd_tok" ]; then
        if close_loop "$_lim"; then echo "CLOSE_CONFIRMED"; else echo "CLOSE_UNCONFIRMED"; exit 1; fi
    elif [ "$_wd_tok" = "EMERGENCY" ]; then
        _close_nonce=$_wd_reason
        _nonce_ok=0
        case "$_close_nonce" in
            *[!0-9-]*|''|-*|*-|*-*-*) ;;
            *-*) _nonce_ok=1 ;;
        esac
        if [ "$_nonce_ok" -eq 1 ]; then
            _ack_f="$STATE_DIR/ack.${_close_nonce}"
            _req_f="$STATE_DIR/req.${_close_nonce}"
            _cur_ack=$(read_verified_open_baseline "$_ack_f")
            _vo_tok=${_cur_ack#* }
            if [ -n "$_cur_ack" ] && [ "$_cur_ack" != "ABSENT" ] && [ "$_cur_ack" != "UNREADABLE" ] \
                && [ "$_vo_tok" != "$_cur_ack" ] && [ -n "$_vo_tok" ] \
                && watchdog_owns_token "$_vo_tok"; then
                rm -f "$_ack_f" "$_req_f"
                echo "$(stamp) EMERGENCY_SUPERSEDED: 检测到后续 open 的有效应答（nonce=${_close_nonce}, ack=${_cur_ack}），本代应急重试退出" >>"$LOG"
                exit 10
            fi
        fi
        if close_loop "$_lim"; then
            [ "$_nonce_ok" -eq 1 ] && rm -f "$STATE_DIR/ack.${_close_nonce}" "$STATE_DIR/req.${_close_nonce}" 2>/dev/null || true
            echo "CLOSE_CONFIRMED"
        else
            echo "CLOSE_UNCONFIRMED"
            exit 1
        fi
    else
        if read_state_snapshot; then
            if [ "$_ST" != "$_wd_tok" ]; then
                if watchdog_owns_state; then
                    echo "$(stamp) WATCHDOG_SUPERSEDED: 锁内复核确认状态已归新一代 [${_ST}]（理由=${_wd_reason}），本代 [${_wd_tok}] 退出" >>"$LOG"
                    exit 10
                fi
                echo "$(stamp) WATCHDOG_SUCCESSOR_DEAD_CLOSING: 状态归 [${_ST}] 但无有效已接管看门狗（理由=${_wd_reason}）—— 强制关闭" >>"$LOG"
                if close_loop "$_lim" "$_wd_tok"; then echo "CLOSE_CONFIRMED"; else echo "CLOSE_UNCONFIRMED"; exit 1; fi
            elif [ "$_SD" -gt "$(now)" ]; then
                echo "$(stamp) WATCHDOG_RENEWED_WHILE_WAITING: 锁内复核发现窗口已被续期到 ${_SD}（理由=${_wd_reason}），不关闭" >>"$LOG"
                exit 11
            else
                if close_loop "$_lim" "$_wd_tok"; then echo "CLOSE_CONFIRMED"; else echo "CLOSE_UNCONFIRMED"; exit 1; fi
            fi
        else
            if serve_is_confirmed_closed; then
                rm -f "$STATE"
                echo "$(stamp) WATCHDOG_EXIT_VERIFIED_CLOSED: 锁内复核状态缺失/畸形且端点确认关着（理由=${_wd_reason}），退出" >>"$LOG"
                exit 0
            fi
            echo "$(stamp) WATCHDOG_STATE_LOST_BUT_SERVE_OPEN: 锁内复核状态缺失/畸形且端点未确认关闭（理由=${_wd_reason}）—— 强制关闭" >>"$LOG"
            if close_loop "$_lim" "$_wd_tok"; then echo "CLOSE_CONFIRMED"; else echo "CLOSE_UNCONFIRMED"; exit 1; fi
        fi
    fi
    ;;
boot-close)
    # ⚠️ 开机守卫不能「跑一次 close 就完事」（codex plan-R8 F2）：cron 的 @reboot
    #    可能跑在 docker / tailscale 容器起来**之前**，那次必然失败而 serve 配置是持久的，
    #    端点随后就自己回来了、却已经没人管。
    #    故：先等就绪（最多 15 分钟），再走 close_loop（最多 24 小时，退避封顶 60 秒）。
    echo "$(stamp) BOOT_GUARD: 开机守卫启动，等待 docker/tailscale 就绪" >>"$LOG"
    if wait_ready 900; then
        echo "$(stamp) BOOT_GUARD: 依赖已就绪，开始关闭" >>"$LOG"
    else
        echo "$(stamp) BOOT_GUARD: 等待 15 分钟仍未就绪，仍然进入关闭重试" >>"$LOG"
    fi
    # ⚠️ **不设终止期限**（codex plan-R22 F1）。早先写的是「最多重试 24 小时」——
    #    可是 Docker 或 tailscale 容器完全可能停机更久（长时间维护、硬件问题），
    #    之后它们起来了、持久的 serve 配置跟着回来，而守卫早已放弃退出。
    #    给一个「无条件关闭」的安全控制设期限，等于否定了它自己。
    #    close_loop 0 = 不限时，退避封顶 60 秒，直到读到 No serve config 为止。
    if close_loop 0; then
        echo "$(stamp) BOOT_GUARD_DONE: 已确认 No serve config" >>"$LOG"
    else
        echo "$(stamp) BOOT_GUARD_UNEXPECTED: close_loop 在不限时模式下返回非 0（归属有变）" >>"$LOG"
        exit 1
    fi
    ;;
selftest)
    # 判据自检：喂**合成 JSON**，证明形态校验两个方向都有判别力。不碰真实端点。
    _fail=0
    _chk() { # 期望结果 描述 JSON
        _want=$1; _desc=$2; _j=$3
        if _got=$(serve_json_is_expected "$_j"); then _got=OK; fi
        case "$_got" in "$_want"*) echo "  pass  $_desc" ;;
                        *) echo "  FAIL  $_desc（期望 $_want，实际 $_got）"; _fail=1 ;; esac
    }
    _OK='{"TCP":{"443":{"HTTPS":true}},"Web":{"fnos.tail9dc815.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8010"}}}}}'
    echo "端点形态判据自检（解析 JSON，codex plan-R20 F2）："
    _chk OK                       "标准形态"                     "$_OK"
    _chk SERVE_NOT_CONFIGURED     "空配置 {}（根本没开）"        '{}'
    _chk SERVE_JSON_UNPARSABLE    "不是 JSON（命令失败的形态）"  'No serve config'
    _chk FUNNEL_DETECTED          "开了 funnel（暴露到公网）"    '{"TCP":{"443":{"HTTPS":true}},"Web":{"fnos.tail9dc815.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8010"}}}},"AllowFunnel":{"fnos.tail9dc815.ts.net:443":true}}'
    _chk SERVE_PROXY_MISMATCH     "端口 18010（旧的子串判据会放过）" '{"TCP":{"443":{"HTTPS":true}},"Web":{"fnos.tail9dc815.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:18010"}}}}}'
    _chk SERVE_HANDLERS_UNEXPECTED "多一条无关路由（旧判据会放过）" '{"TCP":{"443":{"HTTPS":true}},"Web":{"fnos.tail9dc815.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:9999"},"/x":{"Proxy":"http://127.0.0.1:8010"}}}}}'
    _chk SERVE_TCP_UNEXPECTED     "多一个 TCP 监听"              '{"TCP":{"443":{"HTTPS":true},"8443":{"HTTPS":true}},"Web":{"fnos.tail9dc815.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8010"}}}}}'
    _chk SERVE_WEB_HOST_COUNT     "多一个 Web 主机"              '{"TCP":{"443":{"HTTPS":true}},"Web":{"a:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8010"}}},"b:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8010"}}}}}'
    _chk SERVE_UNEXPECTED_TOPLEVEL "多了顶层键（如 Services）"    '{"TCP":{"443":{"HTTPS":true}},"Web":{"fnos.tail9dc815.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8010"}}}},"Services":{"x":1}}'
    echo "状态文件读写自检（守住 R10 那个令牌丢失回归）："
    (
        STATE=/tmp/kline-trainer-expose.selftest.$$
        _tok="TOKEN-XYZ"
        write_state 1234567890 "$_tok" || true
        _d1=$(state_deadline); _t1=$(state_token)
        # 模拟「立即到期」那一步：必须把令牌原样带过去
        write_state 999 "$(state_token)" || true
        _d2=$(state_deadline); _t2=$(state_token)
        rm -f "$STATE" "${STATE}.tmp"
        _ok=1
        [ "$_d1" = "1234567890" ] && [ "$_t1" = "$_tok" ] || _ok=0
        [ "$_d2" = "999" ] && [ "$_t2" = "$_tok" ] || _ok=0
        if [ "$_ok" -eq 1 ]; then echo "  pass  写入/读回两字段，且立即到期后令牌不丢"; else
            echo "  FAIL  两字段读写不正确（d1=$_d1 t1=$_t1 d2=$_d2 t2=$_t2）"; exit 1; fi
    ) || _fail=1
    echo "cut 陷阱自检："
    (
        STATE=/tmp/kline-trainer-expose.selftest2.$$
        printf '%s\n' "1234567890" > "$STATE"       # 只写一个字段（就是那个 bug 的形状）
        _t=$(state_token); rm -f "$STATE"
        if [ "$_t" = "1234567890" ]; then
            echo "  pass  确认 cut 在无分隔符时返回整行 —— 所以「只写时间戳」会让令牌变成时间戳"
        else
            echo "  FAIL  cut 行为与预期不符（拿到 [$_t]）"; exit 1
        fi
    ) || _fail=1
    echo "守卫文件属主/权限判据自检（codex plan-R18，隔离临时夹具 + 局部 stat 替身）："
    (
        _ptd=$(mktemp -d /tmp/kline-guard-perm-selftest.XXXXXX) || exit 1
        trap 'rm -rf "$_ptd"' EXIT
        mkdir -p "$_ptd/bin" || exit 1
        : > "$_ptd/ok_root_644"
        : > "$_ptd/bad_user_644"
        : > "$_ptd/bad_root_664"
        : > "$_ptd/bad_root_646"
        cat > "$_ptd/bin/stat" <<'EOF'
#!/bin/sh
case "$*" in
    *ok_root_644)  printf '%s\n' "root -rw-r--r--" ;;
    *bad_user_644) printf '%s\n' "nobody -rw-r--r--" ;;
    *bad_root_664) printf '%s\n' "root -rw-rw-r--" ;;
    *bad_root_646) printf '%s\n' "root -rw-r--rw-" ;;
    *) exec /usr/bin/stat "$@" ;;
esac
EOF
        chmod +x "$_ptd/bin/stat"
        PATH="$_ptd/bin:$PATH"
        if boot_guard_file_perms_ok "$_ptd/ok_root_644"; then
            echo "  pass  root 属主 + 644 → 认可"
        else
            echo "  FAIL  root 属主 + 644 却被判不合格"; exit 1
        fi
        if boot_guard_file_perms_ok "$_ptd/bad_user_644"; then
            echo "  FAIL  非 root 属主竟然被判合格"; exit 1
        fi
        echo "  pass  非 root 属主 → 拒绝"
        if boot_guard_file_perms_ok "$_ptd/bad_root_664"; then
            echo "  FAIL  组可写竟然被判合格"; exit 1
        fi
        echo "  pass  组可写 → 拒绝"
        if boot_guard_file_perms_ok "$_ptd/bad_root_646"; then
            echo "  FAIL  其他人可写竟然被判合格"; exit 1
        fi
        echo "  pass  其他人可写 → 拒绝"
    ) || _fail=1
    echo "互斥锁释放与看门狗隔离自检（真实 flock + /proc 检查）："
    (
        if [ "$(uname -s)" != "Linux" ]; then
            echo "  skip  仅在 Linux/dash 宿主机执行真实 flock + /proc 看门狗隔离自检"
            exit 0
        fi
        if ! command -v flock >/dev/null 2>&1 || [ ! -r "/proc/$$/stat" ]; then
            echo "  FAIL  Linux 环境缺少 flock 或 /proc/<pid>/stat"
            exit 1
        fi
        _td=$(mktemp -d /tmp/kline-expose-selftest.XXXXXX) || exit 1
        _wdpid=""; _wdst=""
        _cleanup_selftest() {
            if [ -n "$_wdpid" ] && [ -n "$_wdst" ]; then
                _cur_st=$(awk '{ sub(/^.*\) /, ""); if ($1 == "Z" || $1 == "X") exit 1; print $20 }' "/proc/$_wdpid/stat" 2>/dev/null || echo "")
                [ "$_cur_st" = "$_wdst" ] && kill -KILL "$_wdpid" 2>/dev/null || true
            fi
            rm -rf "$_td"
        }
        trap _cleanup_selftest EXIT
        mkdir -p "$_td/bin" || exit 1
        sed \
            -e "s|^LOG=.*$|LOG=$_td/expose.log|" \
            -e "s|^LOCKFILE=.*$|LOCKFILE=$_td/expose.lock|" \
            -e "s|^LOCK_WAIT=120$|LOCK_WAIT=2|" \
            -e "s|^CLOSE_LOOP_FAIL_LIMIT=120$|CLOSE_LOOP_FAIL_LIMIT=2|" \
            -e "s|^POLL=5$|POLL=1|" \
            -e "s|^BOOT_GUARD_FILE=.*$|BOOT_GUARD_FILE=$_td/boot-guard|" \
            "$SELF" > "$_td/expose-test.sh" || exit 1
        chmod +x "$_td/expose-test.sh"
        grep -q "^LOG=$_td/expose.log$" "$_td/expose-test.sh" || exit 1
        grep -q "^LOCKFILE=$_td/expose.lock$" "$_td/expose-test.sh" || exit 1
        grep -q "^LOCK_WAIT=2$" "$_td/expose-test.sh" || exit 1
        grep -q "^CLOSE_LOOP_FAIL_LIMIT=2$" "$_td/expose-test.sh" || exit 1
        grep -q "^POLL=1$" "$_td/expose-test.sh" || exit 1
        grep -q "^BOOT_GUARD_FILE=$_td/boot-guard$" "$_td/expose-test.sh" || exit 1

        printf 'PATH=%s\n@reboot %s %s boot-close >>%s 2>&1\n' \
            "$BOOT_GUARD_PATH" "$(id -un)" "$_td/expose-test.sh" "$_td/expose.log" > "$_td/boot-guard"
        chmod 644 "$_td/boot-guard"

        cat > "$_td/bin/stat" <<'EOF'
#!/bin/sh
for _arg in "$@"; do _last=$_arg; done
case "$_last" in
    */boot-guard)
        case "$*" in
            *"%U %A"*) printf '%s\n' "root -rw-r--r--"; exit 0 ;;
        esac
        ;;
esac
exec /usr/bin/stat "$@"
EOF
        chmod +x "$_td/bin/stat"

        cat > "$_td/bin/docker" <<EOF
#!/bin/sh
_sf="$_td/serve_open"
case "\$*" in
    *"serve --bg"*) : > "\$_sf"; printf '%s\n' '{"TCP":{"443":{"HTTPS":true}},"Web":{"fnos.tail9dc815.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8010"}}}}}' > "\$_sf"; exit 0 ;;
    *"serve status --json"*)
        if [ -f "\$_sf" ]; then cat "\$_sf"; else echo "No serve config"; fi
        exit 0
        ;;
    *"serve status"*)
        if [ -f "\$_sf" ]; then cat "\$_sf"; else echo "No serve config"; fi
        exit 0
        ;;
    *"serve reset"*) rm -f "\$_sf"; exit 0 ;;
    *"tailscale version"*) exit 0 ;;
    *) exit 1 ;;
esac
EOF
        chmod +x "$_td/bin/docker"

        PATH="$_td/bin:$PATH"
        _open_out=$(EXPOSE_LOCK_HELD=1 "$_td/expose-test.sh" open 300 2>&1); _orc=$?
        if [ "$_orc" -ne 0 ] || ! printf '%s' "$_open_out" | grep -q 'EXPOSE_OK'; then
            echo "  FAIL  selftest open 失败（rc=$_orc）：$_open_out"; exit 1
        fi
        _sfile="$_td/.expose-state/deadline"
        _wtok=$(cut -d' ' -f2 "$_sfile" 2>/dev/null)
        _wpf="$_td/.expose-state/pid.$_wtok"
        _wdpid=$(cut -d' ' -f1 "$_wpf" 2>/dev/null)
        _wdst=$(cut -d' ' -f3 "$_wpf" 2>/dev/null)
        if [ -z "$_wdpid" ] || ! kill -0 "$_wdpid" 2>/dev/null; then
            echo "  FAIL  看门狗未登记到 pid.<tok>（wtok=$_wtok wdpid=$_wdpid）"; exit 1
        fi
        if flock -n "$_td/expose.lock" true 2>/dev/null; then
            echo "  pass  open 返回后互斥锁已立即释放（flock -n 立即成功）"
        else
            echo "  FAIL  open 返回后互斥锁仍被占用"; exit 1
        fi
        if [ ! -d "/proc/$_wdpid/fd" ] || [ ! -r "/proc/$_wdpid/environ" ]; then
            echo "  FAIL  无法读取 /proc/$_wdpid/fd 或 environ"
            exit 1
        fi
        if ls -l "/proc/$_wdpid/fd" 2>/dev/null | grep -qF "$_td/expose.lock"; then
            echo "  FAIL  看门狗仍持有互斥锁 fd"; exit 1
        fi
        echo "  pass  看门狗未持有锁文件 fd"
        if tr '\0' '\n' < "/proc/$_wdpid/environ" 2>/dev/null | grep -q '^EXPOSE_LOCK_HELD='; then
            echo "  FAIL  看门狗继承了 EXPOSE_LOCK_HELD"; exit 1
        fi
        echo "  pass  看门狗未继承 EXPOSE_LOCK_HELD"
        _close_out=$("$_td/expose-test.sh" close 2>&1); _crc=$?
        if [ "$_crc" -ne 0 ] || ! printf '%s' "$_close_out" | grep -q 'CLOSE_OK'; then
            echo "  FAIL  暴露窗口期内 close 失败（rc=$_crc）：$_close_out"; exit 1
        fi
        echo "  pass  暴露窗口期内 close 正常拿锁完成关闭"
    ) || _fail=1
    if [ "$_fail" -eq 0 ]; then echo "SELFTEST_PASS"; else echo "SELFTEST_FAIL"; exit 1; fi
    ;;
*)
    echo "USAGE: expose.sh {boot-guard-status|show-boot-guard-install|show-boot-guard-remove|open <秒>|status|renew <秒>|close|selftest|close-loop <秒>|boot-close}"
    exit 2
    ;;
esac
