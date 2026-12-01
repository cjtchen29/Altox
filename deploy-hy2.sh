#!/usr/bin/env bash
# deploy-hy2.sh — Hysteria2 节点一键部署（交互式）
# 包含：官方服务端安装、自签证书（或已有证书）、salamander 混淆、
#       端口跳跃（iptables DNAT）、systemd 自启、客户端配置输出
# 适用：Ubuntu / Debian（含 Oracle 云）；需要 root（--dry-run 除外）
# 用法：
#   sudo bash deploy-hy2.sh            # 交互部署
#   bash deploy-hy2.sh --dry-run       # 演练：只生成证书和配置到 ./hy2-dryrun，不改系统
set -euo pipefail

DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

CONF_DIR=/etc/hysteria
[ "$DRY_RUN" = 1 ] && CONF_DIR="./hy2-dryrun"

say() { printf '%s\n' "$*"; }
ask() { # ask "提示" "默认值" -> 输出用户输入或默认值
  local prompt="$1" def="$2" ans
  if [ -n "$def" ]; then
    read -r -p "$prompt [$def]: " ans || true
    printf '%s' "${ans:-$def}"
  else
    read -r -p "$prompt: " ans || true
    printf '%s' "$ans"
  fi
}
rand_hex() { openssl rand -hex 12; }

if [ "$DRY_RUN" = 0 ] && [ "$(id -u)" != 0 ]; then
  say "请用 root 运行：sudo bash deploy-hy2.sh"; exit 1
fi
command -v curl >/dev/null || { say "缺 curl，先装：apt-get install -y curl"; exit 1; }
command -v openssl >/dev/null || { say "缺 openssl，先装：apt-get install -y openssl"; exit 1; }

say "========== Hysteria2 一键部署 =========="
PORT=$(ask "主端口（HY2 监听端口）" "443")
HOP_ASK=$(ask "开启端口跳跃？(Y/n)" "Y")
HOP_RANGE=""; HOP_INTERVAL=30
if [ "$HOP_ASK" != "n" ] && [ "$HOP_ASK" != "N" ]; then
  HOP_RANGE=$(ask "跳跃范围（分号分隔，如 20000-50000 或 1234;5000-6000）" "20000-50000")
  HOP_INTERVAL=$(ask "跳跃间隔（秒，客户端轮换周期）" "30")
fi
OBFS_ASK=$(ask "开启 salamander 混淆？(Y/n)" "Y")
OBFS_PASS=""
if [ "$OBFS_ASK" != "n" ] && [ "$OBFS_ASK" != "N" ]; then
  OBFS_PASS=$(ask "混淆密码（留空自动生成）" "")
  [ -z "$OBFS_PASS" ] && OBFS_PASS=$(rand_hex)
fi
AUTH_PASS=$(ask "认证密码（留空自动生成）" "")
[ -z "$AUTH_PASS" ] && AUTH_PASS=$(rand_hex)
SNI=$(ask "SNI / 伪装域名" "www.bing.com")
CERT_MODE=$(ask "证书：1=自签（默认） 2=已有证书文件" "1")
CERT_FILE="$CONF_DIR/cert.pem"; KEY_FILE="$CONF_DIR/key.pem"

# 网卡：默认路由的出口网卡（Oracle 一般是 ens3）；测不到就让用户填
IFACE=$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -1)
if [ -z "$IFACE" ]; then
  IFACE=$(ask "出口网卡名（如 ens3 / eth0）" "eth0")
else
  IFACE=$(ask "出口网卡" "$IFACE")
fi

# 主端口落在跳跃范围内没有意义（DNAT 到自己），提醒一下
if [ -n "$HOP_RANGE" ]; then
  case "$HOP_RANGE" in
    *-*)
      lo=${HOP_RANGE%%-*}; hi=${HOP_RANGE##*-}
      if [ "$PORT" -ge "$lo" ] 2>/dev/null && [ "$PORT" -le "$hi" ] 2>/dev/null; then
        say "提醒：主端口 $PORT 落在跳跃范围 $HOP_RANGE 内，跳跃会把它也转到自己，建议主端口放在范围外。"
      fi
      ;;
  esac
fi

# ---------- 1. 装服务端 ----------
if [ "$DRY_RUN" = 0 ]; then
  say "--- 安装 hysteria 服务端（官方脚本）---"
  bash <(curl -fsSL https://get.hy2.sh/)
else
  say "--- [DRY RUN] 跳过安装 ---"
fi

# ---------- 2. 证书 ----------
mkdir -p "$CONF_DIR"
if [ "$CERT_MODE" = "2" ]; then
  CERT_SRC=$(ask "证书文件路径（.pem/.crt）" "")
  KEY_SRC=$(ask "私钥文件路径（.pem/.key）" "")
  [ -f "$CERT_SRC" ] && [ -f "$KEY_SRC" ] || { say "证书或私钥文件不存在，退出"; exit 1; }
  cp "$CERT_SRC" "$CERT_FILE"; cp "$KEY_SRC" "$KEY_FILE"
  chmod 600 "$KEY_FILE"
else
  say "--- 生成自签证书（EC prime256v1，CN=$SNI，10 年）---"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -keyout "$KEY_FILE" -out "$CERT_FILE" -days 3650 -nodes \
    -subj "/CN=$SNI" 2>/dev/null
  chmod 600 "$KEY_FILE"
fi
PIN=$(openssl x509 -in "$CERT_FILE" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f')
say "证书指纹 pinSHA256：$PIN"

# ---------- 3. 服务端配置 ----------
say "--- 写配置 $CONF_DIR/config.yaml ---"
{
  printf 'listen: :%s\n' "$PORT"
  printf 'tls:\n  cert: %s\n  key: %s\n' "$CERT_FILE" "$KEY_FILE"
  printf 'auth:\n  type: password\n  password: %s\n' "$AUTH_PASS"
  printf 'masquerade:\n  type: proxy\n  proxy:\n    url: https://%s\n    rewriteHost: true\n' "$SNI"
  if [ -n "$OBFS_PASS" ]; then
    printf 'obfs:\n  type: salamander\n  salamander:\n    password: %s\n' "$OBFS_PASS"
  fi
} > "$CONF_DIR/config.yaml"
chmod 600 "$CONF_DIR/config.yaml"

# ---------- 4. 端口跳跃（iptables DNAT）----------
if [ -n "$HOP_RANGE" ]; then
  say "--- 端口跳跃：$HOP_RANGE 经 $IFACE DNAT 到 :$PORT ---"
  OLD_IFS="$IFS"; IFS=';'
  for item in $HOP_RANGE; do
    IFS="$OLD_IFS"
    [ -z "$item" ] && continue
    dport="${item//-/:}"   # 20000-50000 -> 20000:50000；单个端口不变
    if [ "$DRY_RUN" = 0 ]; then
      iptables -t nat -C PREROUTING -i "$IFACE" -p udp --dport "$dport" -j DNAT --to-destination ":$PORT" 2>/dev/null \
        || iptables -t nat -A PREROUTING -i "$IFACE" -p udp --dport "$dport" -j DNAT --to-destination ":$PORT"
      iptables -C INPUT -p udp --dport "$dport" -j ACCEPT 2>/dev/null \
        || iptables -A INPUT -p udp --dport "$dport" -j ACCEPT
    else
      say "[DRY RUN] iptables -t nat -A PREROUTING -i $IFACE -p udp --dport $dport -j DNAT --to-destination :$PORT"
    fi
    IFS=';'
  done
  IFS="$OLD_IFS"
  if [ "$DRY_RUN" = 0 ]; then
    iptables -C INPUT -p udp --dport "$PORT" -j ACCEPT 2>/dev/null \
      || iptables -A INPUT -p udp --dport "$PORT" -j ACCEPT
    # 持久化：优先 iptables-persistent，否则写规则文件 + 开机恢复服务
    if DEBIAN_FRONTEND=noninteractive apt-get install -y iptables-persistent 2>/dev/null; then
      netfilter-persistent save 2>/dev/null || true
    else
      mkdir -p /etc/iptables
      iptables-save > /etc/iptables/rules.v4
      cat > /etc/systemd/system/hy2-iptables.service <<'EOF'
[Unit]
Description=Restore HY2 iptables rules
Before=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/sbin/iptables-restore /etc/iptables/rules.v4
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
EOF
      systemctl daemon-reload; systemctl enable hy2-iptables.service >/dev/null 2>&1 || true
    fi
  else
    say "[DRY RUN] 跳过 iptables 持久化"
  fi
fi

# ---------- 5. ufw（如果在用）----------
if [ "$DRY_RUN" = 0 ] && command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
  say "--- ufw 放行 ---"
  ufw allow "$PORT/udp" >/dev/null
  if [ -n "$HOP_RANGE" ]; then
    OLD_IFS="$IFS"; IFS=';'
    for item in $HOP_RANGE; do
      IFS="$OLD_IFS"; [ -z "$item" ] && continue
      ufw allow "${item//-/:}/udp" >/dev/null || true
      IFS=';'
    done
    IFS="$OLD_IFS"
  fi
fi

# ---------- 6. 启动服务 ----------
if [ "$DRY_RUN" = 0 ]; then
  say "--- 启动 hysteria-server ---"
  chown -R hysteria:hysteria "$CONF_DIR" 2>/dev/null || true
  systemctl enable --now hysteria-server
  sleep 2
  systemctl --no-pager status hysteria-server --lines=5 || true
  ss -ulnp 2>/dev/null | grep -E ":$PORT" || true
fi

# ---------- 7. 输出客户端配置 ----------
PUBLIC_IP=$(curl -fsSL --max-time 8 https://ip.sb 2>/dev/null || echo "<你的服务器公网 IP>")
HOST="$PUBLIC_IP"
[ "$DRY_RUN" = 1 ] && HOST="<你的服务器公网 IP>"

say ""
say "========== 部署完成 =========="
say "服务器：$HOST:$PORT"
say "认证密码：$AUTH_PASS"
if [ -n "$OBFS_PASS" ]; then say "混淆：salamander，混淆密码：$OBFS_PASS"; else say "混淆：未开启"; fi
if [ -n "$HOP_RANGE" ]; then say "端口跳跃：$HOP_RANGE，间隔 ${HOP_INTERVAL}s（主端口 $PORT 将被忽略）"; else say "端口跳跃：未开启"; fi
say "证书指纹 pinSHA256：$PIN"
say ""
say "--- Surge 节点行（直接粘进 [Proxy]）---"
SURGE_LINE="hy2 = hysteria2, $HOST, $PORT, password=$AUTH_PASS, sni=$SNI, skip-cert-verify=true"
[ -n "$OBFS_PASS" ] && SURGE_LINE="$SURGE_LINE, obfs=salamander, obfs-password=$OBFS_PASS"
SURGE_LINE="$SURGE_LINE, pinSHA256=$PIN"
[ -n "$HOP_RANGE" ] && SURGE_LINE="$SURGE_LINE, port-hopping=$HOP_RANGE, port-hopping-interval=$HOP_INTERVAL"
say "$SURGE_LINE"
say ""
say "--- 官方客户端 YAML（测试用）---"
say "server: $HOST:$PORT"
say "auth: $AUTH_PASS"
say "tls:"
say "  sni: $SNI"
say "  pinSHA256: $PIN"
if [ -n "$OBFS_PASS" ]; then
  say "obfs:"
  say "  type: salamander"
  say "  salamander:"
  say "    password: $OBFS_PASS"
fi
say ""
say "--- Alto X 填法 ---"
say "在节点编辑器里：服务器 $HOST，端口 $PORT，密码 $AUTH_PASS，SNI $SNI，跳过证书校验开。"
if [ -n "$OBFS_PASS" ]; then say "混淆类型填 salamander，混淆密码填上面那个。"; fi
if [ -n "$HOP_RANGE" ]; then say "跳端口填 $HOP_RANGE（0.9.278 起生效，之前版本只保存不跳）。"; fi
say ""
say "--- 防火墙提醒 ---"
say "云厂商安全组（Oracle 是 VCN 安全列表）也要放行 UDP $PORT"
[ -n "$HOP_RANGE" ] && say "和跳跃范围 UDP $HOP_RANGE（注意是 UDP，不是 TCP）"
say "上面这些密码和指纹只显示这一次，保存好。"
