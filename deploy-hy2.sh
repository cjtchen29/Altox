#!/usr/bin/env bash
# deploy-hy2.sh — Hysteria2 节点一键部署 / 管理（交互式菜单）
#   部署新节点、查看当前节点、改主端口 / 跳跃端口 / 混淆密码 / 证书 / 伪装域名、卸载
# 适用：Ubuntu / Debian（含 Oracle 云）；需要 root（--dry-run 除外）
# 用法：
#   bash deploy-hy2.sh              # 菜单（有节点就管理，没节点先部署）；一键拉取也这样跑：
#   bash <(curl -fsSL https://raw.githubusercontent.com/cjtchen29/Altox/main/deploy-hy2.sh)
#   bash deploy-hy2.sh --deploy     # 跳过菜单，直接部署新节点
#   bash deploy-hy2.sh --dry-run    # 演练部署：只生成证书和配置到 ./hy2-dryrun，不改系统
set -euo pipefail

DRY_RUN=0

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

# ---------- 状态 ----------
# 节点状态来自三处：/etc/hysteria/config.yaml（端口/密码/混淆/SNI/证书路径）、
# iptables 里的 DNAT 规则（跳跃范围、网卡）、/etc/hysteria/.meta（跳跃间隔、证书来源）。
# 老脚本部署的节点没有 .meta，跳跃间隔就显示默认值，改 SNI 时会多问一句证书来源。
CONF_DIR=/etc/hysteria
HAS_NODE=0
PORT=""; AUTH_PASS=""; OBFS_PASS=""; SNI=""
CERT_FILE=""; KEY_FILE=""
HOP_RANGE=""; HOP_INTERVAL=""; IFACE=""; CERT_MODE=""

save_meta() {
  mkdir -p "$CONF_DIR"
  {
    printf 'HOP_RANGE=%q\n' "$HOP_RANGE"
    printf 'HOP_INTERVAL=%q\n' "$HOP_INTERVAL"
    printf 'IFACE=%q\n' "$IFACE"
    printf 'CERT_MODE=%q\n' "$CERT_MODE"
  } > "$CONF_DIR/.meta"
  chmod 600 "$CONF_DIR/.meta"
}

load_meta() {
  # shellcheck disable=SC1090
  . "$CONF_DIR/.meta"
}

ipt_dnat_lines() { # 打印所有指向 :$PORT 的 DNAT 规则行
  command -v iptables >/dev/null 2>&1 || return 0
  iptables -t nat -S PREROUTING 2>/dev/null | grep -E -- "--to-destination :${PORT}$" || true
}
ipt_rule_dport() { printf '%s' "$1" | sed -n 's/.*--dport \([0-9:]*\).*/\1/p'; }
ipt_rule_iface() { printf '%s' "$1" | sed -n 's/.*-i \([^ ]*\).*/\1/p'; }

load_state() {
  HAS_NODE=0
  PORT=""; AUTH_PASS=""; OBFS_PASS=""; SNI=""
  CERT_FILE="$CONF_DIR/cert.pem"; KEY_FILE="$CONF_DIR/key.pem"
  HOP_RANGE=""; HOP_INTERVAL=""; IFACE=""; CERT_MODE=""
  [ -f "$CONF_DIR/.meta" ] && load_meta
  if [ -f "$CONF_DIR/config.yaml" ]; then
    HAS_NODE=1
    PORT=$(grep -E '^listen: *:' "$CONF_DIR/config.yaml" | head -1 | sed 's/.*://; s/[^0-9]//g' || true)
    AUTH_PASS=$(grep -E '^  password:' "$CONF_DIR/config.yaml" | head -1 | sed 's/^  password: *//' || true)
    OBFS_PASS=$(grep -E '^    password:' "$CONF_DIR/config.yaml" | head -1 | sed 's/^    password: *//' || true)
    SNI=$(grep -E '^    url: https?://' "$CONF_DIR/config.yaml" | head -1 | sed 's/^    url: https:\/\///; s/ *$//' || true)
    CERT_FILE=$(grep -E '^  cert:' "$CONF_DIR/config.yaml" | head -1 | sed 's/^  cert: *//' || true)
    KEY_FILE=$(grep -E '^  key:' "$CONF_DIR/config.yaml" | head -1 | sed 's/^  key: *//' || true)
    [ -z "$CERT_FILE" ] && CERT_FILE="$CONF_DIR/cert.pem"
    [ -z "$KEY_FILE" ] && KEY_FILE="$CONF_DIR/key.pem"
    # 跳跃范围 + 网卡：从 DNAT 规则反推（.meta 里没有范围时也靠这个）
    if [ -z "$HOP_RANGE" ]; then
      local line dport first_iface=""
      while IFS= read -r line; do
        [ -z "$line" ] && continue
        dport=$(ipt_rule_dport "$line")
        [ -z "$dport" ] && continue
        dport="${dport//:/-}"
        if [ -z "$HOP_RANGE" ]; then HOP_RANGE="$dport"; else HOP_RANGE="$HOP_RANGE;$dport"; fi
        [ -z "$first_iface" ] && first_iface=$(ipt_rule_iface "$line")
      done <<EOF
$(ipt_dnat_lines)
EOF
      [ -z "$IFACE" ] && IFACE="$first_iface"
    fi
  fi
  return 0
}

public_ip() { # 优先 IPv4：手机/家庭网络未必有 IPv6，节点行用 IPv4 才稳；没 v4 再退回 v6
  curl -4 -fsSL --max-time 8 https://ip.sb 2>/dev/null || curl -fsSL --max-time 8 https://ip.sb 2>/dev/null || echo "<你的服务器公网 IP>"
}

cert_pin() {
  [ -f "$CERT_FILE" ] || { printf ''; return 0; }
  openssl x509 -in "$CERT_FILE" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f' || true
}

detect_iface() {
  ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | head -1 || true
}

# ---------- 写配置 ----------
write_config() {
  mkdir -p "$CONF_DIR"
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
}

gen_selfsigned() { # 用当前 SNI 当 CN 生成自签证书（EC prime256v1，10 年）
  say "--- 生成自签证书（EC prime256v1，CN=$SNI，10 年）---"
  mkdir -p "$CONF_DIR"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -keyout "$KEY_FILE" -out "$CERT_FILE" -days 3650 -nodes \
    -subj "/CN=$SNI" 2>/dev/null
  chmod 600 "$KEY_FILE"
}

# ---------- iptables / ufw ----------
apply_hopping() { # 按 HOP_RANGE / PORT / IFACE 加 DNAT + INPUT 放行
  [ -z "$HOP_RANGE" ] && return 0
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 跳跃 $HOP_RANGE 经 $IFACE DNAT 到 :$PORT（跳过 iptables）"; return 0; fi
  command -v iptables >/dev/null 2>&1 || return 0
  local old_ifs="$IFS" item dport
  IFS=';'
  for item in $HOP_RANGE; do
    IFS="$old_ifs"
    [ -z "$item" ] && continue
    dport="${item//-/:}"
    iptables -t nat -C PREROUTING -i "$IFACE" -p udp --dport "$dport" -j DNAT --to-destination ":$PORT" 2>/dev/null \
      || iptables -t nat -A PREROUTING -i "$IFACE" -p udp --dport "$dport" -j DNAT --to-destination ":$PORT"
    iptables -C INPUT -p udp --dport "$dport" -j ACCEPT 2>/dev/null \
      || iptables -A INPUT -p udp --dport "$dport" -j ACCEPT
    IFS=';'
  done
  IFS="$old_ifs"
  iptables -C INPUT -p udp --dport "$PORT" -j ACCEPT 2>/dev/null \
    || iptables -A INPUT -p udp --dport "$PORT" -j ACCEPT
  return 0
}

clear_hopping() { # 删掉所有指向 :$PORT 的 DNAT 规则 + 对应跳跃段的 INPUT 放行（主端口的放行保留）
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 清掉指向 :$PORT 的跳跃规则（跳过）"; return 0; fi
  command -v iptables >/dev/null 2>&1 || return 0
  local line spec dport dports=""
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    dport=$(ipt_rule_dport "$line")
    [ -n "$dport" ] && dports="$dports $dport"
    spec="${line#-A PREROUTING }"
    # shellcheck disable=SC2086
    iptables -t nat -D PREROUTING $spec 2>/dev/null || true
  done <<EOF
$(ipt_dnat_lines)
EOF
  local d
  for d in $dports; do
    [ -z "$d" ] && continue
    while iptables -C INPUT -p udp --dport "$d" -j ACCEPT 2>/dev/null; do
      iptables -D INPUT -p udp --dport "$d" -j ACCEPT 2>/dev/null || break
    done
  done
  return 0
}

persist_iptables() { # 持久化当前 iptables 规则：优先 netfilter-persistent，否则写 rules.v4 + 开机恢复服务
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 跳过 iptables 持久化"; return 0; fi
  command -v iptables >/dev/null 2>&1 || return 0
  if command -v netfilter-persistent >/dev/null 2>&1; then
    netfilter-persistent save 2>/dev/null || true
  elif DEBIAN_FRONTEND=noninteractive apt-get install -y iptables-persistent 2>/dev/null; then
    netfilter-persistent save 2>/dev/null || true
  else
    mkdir -p /etc/iptables
    iptables-save > /etc/iptables/rules.v4
    if [ ! -f /etc/systemd/system/hy2-iptables.service ]; then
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
  fi
  return 0
}

ufw_active() { command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; }
ufw_allow() { # ufw_allow <dport>：ufw 在用才放行
  [ "$DRY_RUN" = 1 ] && return 0
  ufw_active || return 0
  ufw allow "$1/udp" >/dev/null || true
}
ufw_del() { # ufw_del <dport>
  [ "$DRY_RUN" = 1 ] && return 0
  ufw_active || return 0
  ufw --force delete allow "$1/udp" >/dev/null 2>&1 || true
}
ufw_allow_range() { # ufw_allow_range <"20000-50000;6000">：分号分隔逐段放行
  local old_ifs="$IFS" item
  IFS=';'
  for item in $1; do
    IFS="$old_ifs"; [ -z "$item" ] && continue
    ufw_allow "${item//-/:}"
    IFS=';'
  done
  IFS="$old_ifs"
}
ufw_del_range() {
  local old_ifs="$IFS" item
  IFS=';'
  for item in $1; do
    IFS="$old_ifs"; [ -z "$item" ] && continue
    ufw_del "${item//-/:}"
    IFS=';'
  done
  IFS="$old_ifs"
}

restart_service() {
  [ "$DRY_RUN" = 1 ] && return 0
  systemctl restart hysteria-server 2>/dev/null || systemctl enable --now hysteria-server 2>/dev/null || true
  sleep 1
}

# ---------- 查看节点 ----------
print_node() {
  load_state
  if [ "$HAS_NODE" = 0 ]; then say "这台机器上还没有部署过节点。"; return 0; fi
  local pin host status interval_note=""
  pin=$(cert_pin)
  host=$(public_ip)
  [ "$DRY_RUN" = 1 ] && host="<你的服务器公网 IP>"
  if command -v systemctl >/dev/null 2>&1; then
    status=$(systemctl is-active hysteria-server.service 2>/dev/null || true)
    [ -z "$status" ] && status="未知"
  else status="未知"; fi
  [ -z "$HOP_INTERVAL" ] && interval_note="（间隔未记录，显示默认值）"
  say ""
  say "========== 当前节点 =========="
  say "服务状态：$status"
  say "服务器：$host:$PORT"
  say "认证密码：$AUTH_PASS"
  if [ -n "$OBFS_PASS" ]; then say "混淆：salamander，混淆密码：$OBFS_PASS"; else say "混淆：未开启"; fi
  if [ -n "$HOP_RANGE" ]; then say "端口跳跃：$HOP_RANGE，间隔 ${HOP_INTERVAL:-30} 秒$interval_note（主端口 $PORT 将被忽略）"; else say "端口跳跃：未开启"; fi
  say "伪装域名（SNI）：$SNI"
  say "证书指纹 pinSHA256：$pin"
  say ""
  say "--- Surge 节点行（直接粘进 [Proxy]）---"
  local line="hy2 = hysteria2, $host, $PORT, password=$AUTH_PASS, sni=$SNI, skip-cert-verify=true"
  [ -n "$OBFS_PASS" ] && line="$line, obfs=salamander, obfs-password=$OBFS_PASS"
  line="$line, pinSHA256=$pin"
  [ -n "$HOP_RANGE" ] && line="$line, port-hopping=$HOP_RANGE, port-hopping-interval=${HOP_INTERVAL:-30}"
  say "$line"
  say ""
  say "--- 官方客户端 YAML（测试用）---"
  say "server: $host:$PORT"
  say "auth: $AUTH_PASS"
  say "tls:"
  say "  sni: $SNI"
  say "  pinSHA256: $pin"
  if [ -n "$OBFS_PASS" ]; then
    say "obfs:"
    say "  type: salamander"
    say "  salamander:"
    say "    password: $OBFS_PASS"
  fi
  say ""
  say "--- Alto X 填法 ---"
  say "在节点编辑器里：服务器 $host，端口 $PORT，密码 $AUTH_PASS，SNI $SNI，跳过证书校验开。"
  if [ -n "$OBFS_PASS" ]; then say "混淆类型填 salamander，混淆密码填上面那个。"; fi
  if [ -n "$HOP_RANGE" ]; then say "跳端口填 $HOP_RANGE（0.9.278 起生效，之前版本只保存不跳）。"; fi
  say ""
  say "--- 防火墙提醒 ---"
  say "云厂商安全组（Oracle 是 VCN 安全列表）也要放行 UDP $PORT"
  [ -n "$HOP_RANGE" ] && say "和跳跃范围 UDP $HOP_RANGE（注意是 UDP，不是 TCP）"
  return 0
}

# ---------- 部署 ----------
do_deploy() {
  say "========== Hysteria2 一键部署 =========="
  PORT=$(ask "主端口（HY2 监听端口）" "443")
  local hop_ask="Y"
  HOP_RANGE=""; HOP_INTERVAL=30
  hop_ask=$(ask "开启端口跳跃？(Y/n)" "Y")
  if [ "$hop_ask" != "n" ] && [ "$hop_ask" != "N" ]; then
    HOP_RANGE=$(ask "跳跃范围（分号分隔，如 20000-50000 或 1234;5000-6000）" "20000-50000")
    HOP_INTERVAL=$(ask "跳跃间隔（秒，客户端轮换周期）" "30")
  fi
  local obfs_ask="Y"
  OBFS_PASS=""
  obfs_ask=$(ask "开启 salamander 混淆？(Y/n)" "Y")
  if [ "$obfs_ask" != "n" ] && [ "$obfs_ask" != "N" ]; then
    OBFS_PASS=$(ask "混淆密码（留空自动生成）" "")
    [ -z "$OBFS_PASS" ] && OBFS_PASS=$(rand_hex)
  fi
  AUTH_PASS=$(ask "认证密码（留空自动生成）" "")
  [ -z "$AUTH_PASS" ] && AUTH_PASS=$(rand_hex)
  SNI=$(ask "SNI / 伪装域名" "www.bing.com")
  CERT_MODE=$(ask "证书：1=自签（默认） 2=已有证书文件" "1")
  CERT_FILE="$CONF_DIR/cert.pem"; KEY_FILE="$CONF_DIR/key.pem"

  IFACE=$(detect_iface)
  if [ -z "$IFACE" ]; then
    IFACE=$(ask "出口网卡名（如 ens3 / eth0）" "eth0")
  else
    IFACE=$(ask "出口网卡" "$IFACE")
  fi

  if [ -n "$HOP_RANGE" ]; then
    case "$HOP_RANGE" in
      *-*)
        local lo hi
        lo=${HOP_RANGE%%-*}; hi=${HOP_RANGE##*-}
        if [ "$PORT" -ge "$lo" ] 2>/dev/null && [ "$PORT" -le "$hi" ] 2>/dev/null; then
          say "提醒：主端口 $PORT 落在跳跃范围 $HOP_RANGE 内，跳跃会把它也转到自己，建议主端口放在范围外。"
        fi
        ;;
    esac
  fi

  # 1. 装服务端
  if [ "$DRY_RUN" = 0 ]; then
    say "--- 安装 hysteria 服务端（官方脚本）---"
    bash <(curl -fsSL https://get.hy2.sh/)
  else
    say "--- [DRY RUN] 跳过安装 ---"
  fi

  # 2. 证书
  mkdir -p "$CONF_DIR"
  if [ "$CERT_MODE" = "2" ]; then
    local cert_src key_src
    cert_src=$(ask "证书文件路径（.pem/.crt）" "")
    key_src=$(ask "私钥文件路径（.pem/.key）" "")
    [ -f "$cert_src" ] && [ -f "$key_src" ] || { say "证书或私钥文件不存在，退出"; exit 1; }
    cp "$cert_src" "$CERT_FILE"; cp "$key_src" "$KEY_FILE"
    chmod 600 "$KEY_FILE"
  else
    gen_selfsigned
  fi

  # 3. 服务端配置
  say "--- 写配置 $CONF_DIR/config.yaml ---"
  write_config

  # 4. 端口跳跃（iptables DNAT）
  if [ -n "$HOP_RANGE" ]; then
    say "--- 端口跳跃：$HOP_RANGE 经 $IFACE DNAT 到 :$PORT ---"
    apply_hopping
    persist_iptables
  fi

  # 5. ufw（如果在用）
  if [ "$DRY_RUN" = 0 ]; then
    ufw_allow "$PORT"
    [ -n "$HOP_RANGE" ] && ufw_allow_range "$HOP_RANGE"
  fi

  # 6. 启动服务
  if [ "$DRY_RUN" = 0 ]; then
    say "--- 启动 hysteria-server ---"
    chown -R hysteria:hysteria "$CONF_DIR" 2>/dev/null || true
    systemctl enable --now hysteria-server
    sleep 2
    systemctl --no-pager status hysteria-server --lines=5 || true
    ss -ulnp 2>/dev/null | grep -E ":$PORT" || true
  fi

  save_meta
  say ""
  say "========== 部署完成，节点如下 =========="
  print_node
}

# ---------- 修改 ----------
mod_port() {
  load_state
  if [ "$HAS_NODE" = 0 ]; then say "还没部署节点。"; return 0; fi
  local old="$PORT" new="" line spec newspec
  new=$(ask "新主端口" "$PORT")
  [ "$new" = "$old" ] && { say "没变。"; return 0; }
  if [ "$DRY_RUN" = 0 ] && command -v iptables >/dev/null 2>&1; then
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      spec="${line#-A PREROUTING }"
      # shellcheck disable=SC2086
      iptables -t nat -D PREROUTING $spec 2>/dev/null || true
      newspec=$(printf '%s' "$spec" | sed "s/--to-destination :${old}$/--to-destination :${new}/")
      # shellcheck disable=SC2086
      iptables -t nat -A PREROUTING $newspec 2>/dev/null || true
    done <<EOF
$(ipt_dnat_lines)
EOF
    while iptables -C INPUT -p udp --dport "$old" -j ACCEPT 2>/dev/null; do
      iptables -D INPUT -p udp --dport "$old" -j ACCEPT 2>/dev/null || break
    done
    iptables -C INPUT -p udp --dport "$new" -j ACCEPT 2>/dev/null \
      || iptables -A INPUT -p udp --dport "$new" -j ACCEPT 2>/dev/null || true
    persist_iptables
    ufw_del "$old"; ufw_allow "$new"
  fi
  PORT="$new"
  write_config
  restart_service
  say "主端口已改成 $new。"
  print_node
}

mod_hopping() {
  load_state
  if [ "$HAS_NODE" = 0 ]; then say "还没部署节点。"; return 0; fi
  local old_range="$HOP_RANGE" new_range="" new_interval=""
  if [ -n "$HOP_RANGE" ]; then
    new_range=$(ask "新跳跃范围（分号分隔，如 20000-50000；留空=关闭跳跃）" "$HOP_RANGE")
  else
    new_range=$(ask "跳跃范围（分号分隔，如 20000-50000；留空=不开启）" "20000-50000")
  fi
  [ -n "$new_range" ] && new_interval=$(ask "跳跃间隔（秒）" "${HOP_INTERVAL:-30}")
  if [ "$DRY_RUN" = 0 ]; then
    clear_hopping
    [ -n "$old_range" ] && ufw_del_range "$old_range"
    HOP_RANGE="$new_range"; HOP_INTERVAL="${new_interval:-}"
    if [ -n "$HOP_RANGE" ]; then
      [ -z "$IFACE" ] && IFACE=$(detect_iface)
      [ -z "$IFACE" ] && IFACE=$(ask "出口网卡名（如 ens3 / eth0）" "eth0")
      apply_hopping
      ufw_allow_range "$HOP_RANGE"
    fi
    persist_iptables
    save_meta
  else
    HOP_RANGE="$new_range"; HOP_INTERVAL="${new_interval:-}"
  fi
  if [ -n "$HOP_RANGE" ]; then say "跳跃端口已改成 $HOP_RANGE，间隔 ${HOP_INTERVAL:-30} 秒。"; else say "跳跃端口已关闭。"; fi
  print_node
}

mod_obfs() {
  load_state
  if [ "$HAS_NODE" = 0 ]; then say "还没部署节点。"; return 0; fi
  local new_pass
  if [ -n "$OBFS_PASS" ]; then
    new_pass=$(ask "新混淆密码（留空=关闭混淆）" "$OBFS_PASS")
  else
    new_pass=$(ask "混淆密码（留空=不开启混淆）" "")
  fi
  OBFS_PASS="$new_pass"
  write_config
  restart_service
  if [ -n "$OBFS_PASS" ]; then say "混淆密码已更新。"; else say "混淆已关闭。"; fi
  print_node
}

mod_cert() {
  load_state
  if [ "$HAS_NODE" = 0 ]; then say "还没部署节点。"; return 0; fi
  local mode src_cert src_key
  mode=$(ask "证书：1=重新生成自签（默认） 2=换已有证书文件" "1")
  if [ "$mode" = "2" ]; then
    src_cert=$(ask "证书文件路径（.pem/.crt）" "")
    src_key=$(ask "私钥文件路径（.pem/.key）" "")
    [ -f "$src_cert" ] && [ -f "$src_key" ] || { say "证书或私钥文件不存在，没改。"; return 0; }
    cp "$src_cert" "$CERT_FILE"; cp "$src_key" "$KEY_FILE"
    chmod 600 "$KEY_FILE"
    CERT_MODE=2
  else
    gen_selfsigned
    CERT_MODE=1
  fi
  save_meta
  restart_service
  say "证书已更新，指纹变了，客户端要更新 pinSHA256。"
  print_node
}

mod_sni() {
  load_state
  if [ "$HAS_NODE" = 0 ]; then say "还没部署节点。"; return 0; fi
  local new_sni mode=""
  new_sni=$(ask "新伪装域名（SNI）" "$SNI")
  [ "$new_sni" = "$SNI" ] && { say "没变。"; return 0; }
  SNI="$new_sni"
  if [ -z "$CERT_MODE" ]; then
    mode=$(ask "证书是自签的还是你自己的？1=自签 2=自己的" "1")
    CERT_MODE="$mode"
  fi
  if [ "$CERT_MODE" = "1" ]; then
    say "自签证书跟 SNI 走，重新生成证书（CN=$SNI）……"
    gen_selfsigned
  else
    say "提醒：你用的是自己的证书，证书里的域名要和新 SNI 一致，不一致请用「修改证书」换证书。"
  fi
  write_config
  save_meta
  restart_service
  say "伪装域名已改成 $SNI。"
  print_node
}

do_uninstall() {
  say "拉取卸载脚本（它会自己再问一次 yes 才删）……"
  bash <(curl -fsSL https://raw.githubusercontent.com/cjtchen29/Altox/main/uninstall-hy2.sh)
  say "卸载脚本跑完了。"
}

# ---------- 菜单 ----------
main_menu() {
  local choice=""
  while true; do
    load_state
    say ""
    say "========== Hysteria2 节点管理 =========="
    if [ "$HAS_NODE" = 1 ]; then
      say "当前节点：$PORT 端口，跳跃 ${HOP_RANGE:-未开启}，SNI $SNI"
      say "  1) 查看当前节点"
      say "  2) 修改主端口"
      say "  3) 修改跳跃端口"
      say "  4) 修改混淆密码"
      say "  5) 修改证书"
      say "  6) 修改伪装域名（SNI）"
      say "  7) 重新部署（覆盖当前节点）"
      say "  8) 卸载节点"
      say "  0) 退出"
      read -r -p "选个操作 [0-8]: " choice || break
      case "$choice" in
        1) print_node ;;
        2) mod_port ;;
        3) mod_hopping ;;
        4) mod_obfs ;;
        5) mod_cert ;;
        6) mod_sni ;;
        7) do_deploy ;;
        8) do_uninstall ;;
        0) break ;;
        *) say "没这个选项，选 0-8。" ;;
      esac
    else
      say "这台机器上还没有节点。"
      say "  1) 部署新节点"
      say "  0) 退出"
      read -r -p "选个操作 [0-1]: " choice || break
      case "$choice" in
        1) do_deploy ;;
        0) break ;;
        *) say "没这个选项，选 0 或 1。" ;;
      esac
    fi
  done
  say "退出。"
}

main() {
  local do_deploy_flag=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) DRY_RUN=1; shift ;;
      --deploy) do_deploy_flag=1; shift ;;
      --menu) shift ;;
      *) say "未知参数：$1（可用 --deploy / --dry-run）"; exit 1 ;;
    esac
  done
  CONF_DIR=/etc/hysteria
  [ "$DRY_RUN" = 1 ] && CONF_DIR="./hy2-dryrun"
  if [ "$DRY_RUN" = 0 ] && [ "$(id -u)" != 0 ]; then
    say "请用 root 运行：sudo bash deploy-hy2.sh"; exit 1
  fi
  command -v curl >/dev/null || { say "缺 curl，先装：apt-get install -y curl"; exit 1; }
  command -v openssl >/dev/null || { say "缺 openssl，先装：apt-get install -y openssl"; exit 1; }
  if [ "$DRY_RUN" = 1 ] || [ "$do_deploy_flag" = 1 ]; then
    do_deploy
  else
    main_menu
  fi
}

if [ -z "${HY2_NO_MAIN:-}" ]; then main "$@"; fi
