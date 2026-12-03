#!/usr/bin/env bash
# uninstall-hy2.sh — Hysteria2 一键完全卸载（deploy-hy2.sh 的反向操作）
# 只删 deploy-hy2.sh 装的东西，不动系统其他东西：
#   1. 停掉并禁用 hysteria-server，删它的 systemd 服务文件
#   2. 删 /etc/hysteria（config.yaml、证书、私钥——是你自己提供的证书，也只删这里的副本）
#   3. 删 iptables 里指向主端口的 DNAT 跳跃规则 + 对应的 INPUT 放行规则，
#      以及 ip6tables 里指向主端口的 REDIRECT 跳跃规则 + 对应的 INPUT 放行规则
#   4. 删 ufw 里对应的放行规则（如果 ufw 在用）
#   5. 删 hy2-iptables.service（开机恢复规则的服务），重存规则文件
#   6. 删 /usr/local/bin/hysteria 和 hysteria 系统用户
# 不删的东西：iptables-persistent 这个包本身、你自己的其他 iptables/ufw 规则、
#   其他服务的 cron/脚本/文件、Oracle 云控制台里的安全组规则（那个得你自己去控制台删）
# 用法：
#   sudo bash uninstall-hy2.sh              # 交互确认后卸载
#   bash uninstall-hy2.sh --dry-run         # 演练：只打印会删什么，不改系统
#   bash uninstall-hy2.sh --force           # 跳过确认直接卸载
#   bash uninstall-hy2.sh --port 8443       # config.yaml 已删时，手动指定主端口
set -euo pipefail

DRY_RUN=0
FORCE=0
PORT_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --force)   FORCE=1; shift ;;
    --port)    PORT_ARG="${2:-}"; shift 2 ;;
    --port=*)  PORT_ARG="${1#--port=}"; shift ;;
    *) echo "未知参数：$1（可用 --dry-run / --force / --port N）"; exit 1 ;;
  esac
done

CONF_DIR=/etc/hysteria
[ "$DRY_RUN" = 1 ] && CONF_DIR="./hy2-dryrun"

say() { printf '%s\n' "$*"; }
run() { # run "描述" 命令... ：dry-run 只打印，不执行
  local desc="$1"; shift
  if [ "$DRY_RUN" = 1 ]; then
    say "[DRY RUN] $desc：$*"
  else
    say "--- $desc ---"
    "$@" || true
  fi
}

if [ "$DRY_RUN" = 0 ] && [ "$(id -u)" != 0 ]; then
  say "请用 root 运行：sudo bash uninstall-hy2.sh"; exit 1
fi

# ---------- 0. 主端口：先从 config.yaml 读，读不到就问 ----------
PORT="$PORT_ARG"
if [ -z "$PORT" ] && [ -f "$CONF_DIR/config.yaml" ]; then
  PORT=$(grep -E '^listen: *:' "$CONF_DIR/config.yaml" | head -1 | sed 's/.*://; s/[^0-9]//g' || true)
fi
if [ -z "$PORT" ]; then
  read -r -p "主端口（config.yaml 已不在，手动填，默认 443）[443]: " ans || true
  PORT="${ans:-443}"
fi
say "========== Hysteria2 一键完全卸载 =========="
say "主端口：$PORT"
say "将要删除："
say "  1. hysteria-server 服务（停掉 + 禁用 + 删服务文件）"
say "  2. /etc/hysteria 整个目录（config.yaml、证书、私钥）"
say "  3. iptables 里所有 --to-destination :$PORT 的 DNAT 跳跃规则，及对应的 INPUT 放行规则；ip6tables 里所有 --to-ports $PORT 的 REDIRECT 跳跃规则，及对应的 INPUT 放行规则"
say "  4. ufw 里对应的放行规则（如果 ufw 在用）"
say "  5. hy2-iptables.service（开机恢复规则的服务），并重存规则文件"
say "  6. /usr/local/bin/hysteria 和 hysteria 系统用户"
say "不会动：其他 iptables/ufw 规则、其他服务和文件、云控制台安全组规则"

if [ "$FORCE" = 0 ] && [ "$DRY_RUN" = 0 ]; then
  read -r -p "确认完全卸载？输入 yes 继续，其他任意键取消： " ans || true
  if [ "$ans" != "yes" ] && [ "$ans" != "YES" ]; then
    say "已取消，什么都没删。"
    exit 0
  fi
fi

# ---------- 1. 停服务 ----------
if command -v systemctl >/dev/null 2>&1; then
  run "停掉并禁用 hysteria-server" systemctl disable --now hysteria-server.service
  run "删 hysteria-server 服务文件" rm -f /etc/systemd/system/hysteria-server.service
  run "停掉并禁用 hy2-iptables.service" systemctl disable --now hy2-iptables.service
  run "删 hy2-iptables.service 文件" rm -f /etc/systemd/system/hy2-iptables.service
  if [ "$DRY_RUN" = 0 ]; then systemctl daemon-reload || true; fi
fi

# ---------- 2. 删配置目录 ----------
run "删 /etc/hysteria" rm -rf /etc/hysteria

# ---------- 3. iptables：按 --to-destination :PORT 找到跳跃规则，逐条删 ----------
IPT_DELETED=0
if command -v iptables >/dev/null 2>&1; then
  # 先收集所有指向主端口的 DNAT 规则（整行），再逐条删；同时记下它们的 --dport
  DPORTS=""
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    dport=$(printf '%s' "$line" | sed -n 's/.*--dport \([0-9:]*\).*/\1/p')
    [ -n "$dport" ] && DPORTS="$DPORTS $dport"
    spec="${line#-A PREROUTING }"
    if [ "$DRY_RUN" = 1 ]; then
      say "[DRY RUN] 删 DNAT 规则：iptables -t nat -D PREROUTING $spec"
    else
      # shellcheck disable=SC2086
      iptables -t nat -D PREROUTING $spec 2>/dev/null && IPT_DELETED=1 || true
    fi
  done <<EOF
$(iptables -t nat -S PREROUTING 2>/dev/null | grep -E -- "--to-destination :${PORT}$" || true)
EOF
  # INPUT 放行规则：跳跃段的每个 dport + 主端口，有就删（可能有重复，循环删干净）
  for d in $DPORTS "$PORT"; do
    [ -z "$d" ] && continue
    if [ "$DRY_RUN" = 1 ]; then
      say "[DRY RUN] 删 INPUT 放行：iptables -D INPUT -p udp --dport $d -j ACCEPT（如果存在）"
    else
      while iptables -C INPUT -p udp --dport "$d" -j ACCEPT 2>/dev/null; do
        iptables -D INPUT -p udp --dport "$d" -j ACCEPT 2>/dev/null || break
        IPT_DELETED=1
      done
    fi
  done
  # 持久化：删过规则才重存；优先 netfilter-persistent，否则重写 rules.v4
  if [ "$IPT_DELETED" = 1 ] || [ -f /etc/systemd/system/hy2-iptables.service ]; then
    if [ "$DRY_RUN" = 1 ]; then
      say "[DRY RUN] 重存 iptables 规则（netfilter-persistent save，或 iptables-save > /etc/iptables/rules.v4）"
    elif command -v netfilter-persistent >/dev/null 2>&1; then
      netfilter-persistent save 2>/dev/null || true
    elif [ -f /etc/iptables/rules.v4 ]; then
      iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
    fi
  fi
else
  say "没装 iptables，跳过防火墙规则清理。"
fi

# ---------- 3b. ip6tables：按 --to-ports PORT 找到 REDIRECT 跳跃规则，逐条删 ----------
IP6_DELETED=0
if command -v ip6tables >/dev/null 2>&1; then
  # 先收集所有指向主端口的 REDIRECT 规则（整行），再逐条删；同时记下它们的 --dport
  DPORTS6=""
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    dport=$(printf '%s' "$line" | sed -n 's/.*--dport \([0-9:]*\).*/\1/p')
    [ -n "$dport" ] && DPORTS6="$DPORTS6 $dport"
    spec="${line#-A PREROUTING }"
    if [ "$DRY_RUN" = 1 ]; then
      say "[DRY RUN] 删 v6 REDIRECT 规则：ip6tables -t nat -D PREROUTING $spec"
    else
      # shellcheck disable=SC2086
      ip6tables -t nat -D PREROUTING $spec 2>/dev/null && IP6_DELETED=1 || true
    fi
  done <<EOF
$(ip6tables -t nat -S PREROUTING 2>/dev/null | grep -E -- "--to-ports ${PORT}$" || true)
EOF
  # INPUT 放行规则：跳跃段的每个 dport + 主端口，有就删（可能有重复，循环删干净）
  for d in $DPORTS6 "$PORT"; do
    [ -z "$d" ] && continue
    if [ "$DRY_RUN" = 1 ]; then
      say "[DRY RUN] 删 v6 INPUT 放行：ip6tables -D INPUT -p udp --dport $d -j ACCEPT（如果存在）"
    else
      while ip6tables -C INPUT -p udp --dport "$d" -j ACCEPT 2>/dev/null; do
        ip6tables -D INPUT -p udp --dport "$d" -j ACCEPT 2>/dev/null || break
        IP6_DELETED=1
      done
    fi
  done
  # 持久化：删过规则才重存；优先 netfilter-persistent，否则重写 rules.v6
  if [ "$IP6_DELETED" = 1 ]; then
    if [ "$DRY_RUN" = 1 ]; then
      say "[DRY RUN] 重存 ip6tables 规则（netfilter-persistent save，或 ip6tables-save > /etc/iptables/rules.v6）"
    elif command -v netfilter-persistent >/dev/null 2>&1; then
      netfilter-persistent save 2>/dev/null || true
    elif [ -f /etc/iptables/rules.v6 ]; then
      ip6tables-save > /etc/iptables/rules.v6 2>/dev/null || true
    fi
  fi
else
  say "没装 ip6tables，跳过 v6 防火墙规则清理。"
fi

# ---------- 4. ufw ----------
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  for d in $DPORTS "$PORT"; do
    [ -z "$d" ] && continue
    run "删 ufw 放行规则 $d/udp" ufw --force delete allow "$d/udp"
  done
fi

# ---------- 5. 二进制 + 系统用户 + 残留进程 ----------
run "删 /usr/local/bin/hysteria" rm -f /usr/local/bin/hysteria
if id hysteria >/dev/null 2>&1; then
  run "删 hysteria 系统用户" userdel hysteria
fi
if command -v pgrep >/dev/null 2>&1 && pgrep -x hysteria >/dev/null 2>&1; then
  run "杀掉残留的 hysteria 进程" pkill -x hysteria
fi

say ""
if [ "$DRY_RUN" = 1 ]; then
  say "========== 演练结束，什么都没删 =========="
else
  say "========== 卸载完成 =========="
fi
say "还剩两件你自己动手的事："
say "  1. Oracle 云控制台（VCN 安全列表）里放行 UDP $PORT 的规则，脚本动不了云厂商的防火墙，去控制台删。"
say "  2. Alto X 里的这个节点还留着，只是连不上了，不用它就自己删掉节点。"
