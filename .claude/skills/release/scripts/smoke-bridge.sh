#!/bin/bash
# ═══════════════════════════════════════════════════════════════════
# PingIslandBridge 冒烟（发布技能第 9 步，只在 bridge 重编后使用）
#
# 起一个 unix socket 监听，让 bridge 连着跑两次，检查出站 JSON 里的
# 终端识别：
#   第一组  KERO_PANE 存在 + TERM_PROGRAM=ghostty → 必须识别为 kero
#   第二组  剥掉 KERO_PANE                      → 必须保持 ghostty
#
# 用法: smoke-bridge.sh [<bridge 二进制>]
#       缺省用 ~/pi-bridge-assets/PingIslandBridge-linux-musl-x86_64
# 退出码: 0 = 两组都符合（打印 SMOKE_OK）；1 = 不符合或 bridge 没连上
# ═══════════════════════════════════════════════════════════════════
set -uo pipefail

BIN="${1:-$HOME/pi-bridge-assets/PingIslandBridge-linux-musl-x86_64}"
if [ ! -x "$BIN" ]; then
  echo "smoke: 找不到可执行文件 $BIN" >&2
  exit 1
fi

WORK="$(mktemp -d)"
SOCK="$WORK/smoke.sock"
OUT="$WORK/out.txt"
PAYLOAD='{"session_id":"smoke-test","hook_event_name":"UserPromptSubmit","cwd":"/tmp"}'
trap 'rm -rf "$WORK"' EXIT

# ── 监听进程：收两条连接，把出站内容原样写进 OUT；30 秒没连上就退出 ──
python3 -I - "$SOCK" "$OUT" <<'EOF' &
import socket, sys
path, out = sys.argv[1], sys.argv[2]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(path)
s.listen(2)
s.settimeout(30)
try:
    for _ in range(2):
        conn, _ = s.accept()
        conn.settimeout(10)    # bridge 连上却不发数据时不要挂死
        with open(out, "a", encoding="utf-8") as f:
            f.write("SMOKE_JSON>>>" + conn.recv(65536).decode("utf-8", "replace") + "\n")
        conn.close()
except socket.timeout:
    with open(out, "a", encoding="utf-8") as f:
        f.write("SMOKE_TIMEOUT>>>30 秒内没有收到连接\n")
finally:
    s.close()
EOF
LISTENER=$!
sleep 0.5

# bridge 必须带 --source <provider>：缺了会报 BridgeError error 0（invalidArguments）且不连接
# timeout 防止 bridge 自己挂住
echo "$PAYLOAD" | env ISLAND_SOCKET_PATH="$SOCK" KERO_PANE=test123 TERM_PROGRAM=ghostty timeout 20 "$BIN" --source claude >/dev/null 2>&1
# 第二组的 -u 是必须的：测试 shell 自身可能跑在 kero 里，KERO_PANE 会经 env 继承穿透
echo "$PAYLOAD" | env -u KERO_PANE ISLAND_SOCKET_PATH="$SOCK" TERM_PROGRAM=ghostty timeout 20 "$BIN" --source claude >/dev/null 2>&1
wait "$LISTENER"

# ── 判读（字段在出站 JSON 的 metadata 镜像里，snake_case）──────────
sed 's/^SMOKE_JSON>>>//' "$OUT"
FIRST=$(grep -a -m1 "SMOKE_JSON>>>" "$OUT" | sed 's/^SMOKE_JSON>>>//')
SECOND=$(grep -a "SMOKE_JSON>>>" "$OUT" | sed -n '2p' | sed 's/^SMOKE_JSON>>>//')

has() { printf '%s' "$1" | grep -q -F "$2"; }
ok=1
[ -n "$FIRST" ] && [ -n "$SECOND" ] || ok=0
has "$FIRST"  '"terminal_program":"kero"'                    || ok=0
has "$FIRST"  '"terminal_bundle_id":"sh.kero"'               || ok=0
has "$SECOND" '"terminal_program":"ghostty"'                 || ok=0
has "$SECOND" '"terminal_bundle_id":"com.mitchellh.ghostty"' || ok=0

if [ "$ok" = 1 ]; then
  echo "SMOKE_OK"
  exit 0
fi
echo "SMOKE_FAILED"
exit 1
