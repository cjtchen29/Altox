#!/usr/bin/env bash
# deploy-hy2.sh — Hysteria2 节点一键部署 / 管理（交互式菜单）
#   部署新节点、查看当前节点、改主端口 / 跳跃端口 / 混淆（类型/密码）/ 证书 / 伪装域名、卸载
#   混淆：salamander / gecko 二选一（默认 salamander；服务端和客户端类型必须一致，
#   换类型会断掉原来类型的客户端）。
#   双实例（双轨）：一台服务器可以同时跑两个 HY2 节点——节点一 /etc/hysteria + hysteria-server、
#   节点二 /etc/hysteria2 + hysteria-server2，各用自己的端口/密码/混淆/证书，菜单 14 切换当前操作的节点。
#   两个节点可以一种 salamander、一种 gecko；同一个节点只能一种混淆。卸载节点一会删共用的
#   hysteria 二进制和用户，节点二还在时不要卸节点一（脚本会先警告）。
#   菜单 13：更新脚本到最新版（从 GitHub 拉取，语法检查通过后替换并重进菜单）。
#   扩展节点（菜单 9/10/11/15）：同一台机器上另起 Mieru / Sudoku / Snell / Reality 节点，
#   各用自己的端口与凭据（Snell 可用 Alto X/Surge；Mieru、Sudoku 只能用 Mihomo/Clash）
#   VPS工具箱（菜单 12）：系统工具 / 测试脚本合集 / 甲骨文专区（见“VPS工具箱”一节）。
#   扩展状态存在 /etc/hy2-ext/（dry-run 时在 ./hy2-dryrun/ext/）；HY2 流程与菜单项 1-8 不动。
# 适用：Ubuntu / Debian（含 Oracle 云）；需要 root（--dry-run 除外）
# 用法：
#   bash deploy-hy2.sh              # 菜单（有节点就管理，没节点先部署）；一键拉取也这样跑：
#   bash <(curl -fsSL https://raw.githubusercontent.com/cjtchen29/Altox/main/deploy-hy2.sh)
#   首次进菜单会自动保存到 /usr/local/bin/deploy-hy2.sh 并建 c/C 软链，下次直接输 c 即可。
#   bash deploy-hy2.sh --deploy     # 跳过菜单，直接部署新节点
#   bash deploy-hy2.sh --dry-run    # 演练部署：只生成证书和配置到 ./hy2-dryrun，不改系统
set -euo pipefail

# 脚本版本（自更新靠它判断新旧；每次改脚本必须递增，格式 YYYYMMDDNN 纯数字可比大小）
SCRIPT_VERSION=2026121602

DRY_RUN=0

color_on() { [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; } # 管道/重定向或 NO_COLOR 时无颜色码
say() { # 终端输出加粗亮绿（手机小屏更清楚）；管道/重定向时无颜色码（不影响 dry-run 逐字节比对）
  if color_on; then printf '\033[1;92m%s\033[0m\n' "$*"; else printf '%s\n' "$*"; fi
}
say_c() { local c="$1"; shift; if color_on; then printf '\033[%sm%s\033[0m\n' "$c" "$*"; else printf '%s\n' "$*"; fi; }
say_title() { say_c '1;93' "$@"; } # 标题：黄
say_info()  { say_c '1;96' "$@"; } # 信息行：青
say_ext()   { say_c '1;95' "$@"; } # 扩展/Reality 项：品红
say_exit()  { say_c '1;91' "$@"; } # 退出/返回：红
prompt_c() { # 菜单提示符：红（stdin 是终端且未设 NO_COLOR 时）
  if [ -t 0 ] && [ -z "${NO_COLOR:-}" ]; then printf '\033[1;91m%s\033[0m' "$1"; else printf '%s' "$1"; fi
}
nav_88() { # nav_88 <输入>：88 则完全退出脚本，否则返回 0
  if [ "$1" = "88" ]; then say "退出。"; exit 0; fi
  return 0
}


# ---------- 自更新/自保存共用 ----------
script_version_of() { # script_version_of <文件>：打印文件里的 SCRIPT_VERSION 数字，没有则打印 0
  local v
  v=$(grep -m1 -E '^SCRIPT_VERSION=[0-9]+' "$1" 2>/dev/null | sed 's/^SCRIPT_VERSION=//' || true)
  case "$v" in ''|*[!0-9]*) printf '0' ;; *) printf '%s' "$v" ;; esac
}
is_our_script() { # is_our_script <文件>：是不是本脚本（文件名对，或带版本标记/脚本头）
  local f="$1"
  [ -f "$f" ] || return 1
  case "$(basename "$f")" in deploy-hy2.sh) return 0 ;; esac
  grep -qm1 -E '^SCRIPT_VERSION=[0-9]+' "$f" 2>/dev/null && return 0
  head -3 "$f" 2>/dev/null | grep -q 'deploy-hy2.sh' && return 0
  return 1
}
cache_bust_url() { # http(s) 地址加时间戳绕 GitHub raw CDN 缓存；file:// 等原样返回
  case "$1" in
    http://*|https://*)
      case "$1" in
        *\?*) printf '%s&t=%s' "$1" "$(date +%s)" ;;
        *) printf '%s?t=%s' "$1" "$(date +%s)" ;;
      esac ;;
    *) printf '%s' "$1" ;;
  esac
}


download_latest_script() { # download_latest_script <目标文件>：多通道拉最新版，取版本号最高的一份
  # 通道顺序：GitHub API contents（raw 头，不走 CDN 缓存，推送后立即可见）
  #   -> raw + 时间戳 -> jsDelivr gh 镜像。?t= 绕不过 raw CDN 已实证（2026-12-15，
  #   1503 选 13 拉不到 1504），所以 API 放第一。SELF_INSTALL_URL 设置时只用它（测试桩）。
  local dest="$1" cand best_ver=0 ver url
  cand="$dest.cand.$$"
  rm -f "$cand" "$dest.best.$$" 2>/dev/null || true
  if [ -n "${SELF_INSTALL_URL:-}" ]; then
    curl -fsSL "$(cache_bust_url "$SELF_INSTALL_URL")" -o "$dest" 2>/dev/null
    return $?
  fi
  # 1) GitHub API：Accept raw 直接返回文件内容
  if curl -fsSL -H "Accept: application/vnd.github.raw" \
       "https://api.github.com/repos/cjtchen29/Altox/contents/deploy-hy2.sh?ref=main" \
       -o "$cand" 2>/dev/null && bash -n "$cand" 2>/dev/null; then
    ver=$(script_version_of "$cand")
    if [ "$ver" -gt "$best_ver" ]; then best_ver="$ver"; cp "$cand" "$dest.best.$$"; fi
    # API 给的已比当前新就不用再试别的通道
    if [ "$best_ver" -gt "$SCRIPT_VERSION" ]; then
      mv "$dest.best.$$" "$dest"; rm -f "$cand"; return 0
    fi
  fi
  # 2) raw + 时间戳  3) jsDelivr 镜像
  for url in \
    "https://raw.githubusercontent.com/cjtchen29/Altox/main/deploy-hy2.sh" \
    "https://cdn.jsdelivr.net/gh/cjtchen29/Altox@main/deploy-hy2.sh"; do
    if curl -fsSL "$(cache_bust_url "$url")" -o "$cand" 2>/dev/null && bash -n "$cand" 2>/dev/null; then
      ver=$(script_version_of "$cand")
      if [ "$ver" -gt "$best_ver" ]; then best_ver="$ver"; cp "$cand" "$dest.best.$$"; fi
      if [ "$best_ver" -gt "$SCRIPT_VERSION" ]; then break; fi
    fi
  done
  rm -f "$cand"
  if [ -f "$dest.best.$$" ]; then mv "$dest.best.$$" "$dest"; return 0; fi
  return 1
}

# ---------- 首次运行自保存 ----------
# 无参进菜单前跑一次：把脚本存到 $SELF_INSTALL_DIR/deploy-hy2.sh（默认 /usr/local/bin），
# 建 c/C 软链，下次终端直接输 c 就进节点管理器。已装好则静默跳过。
# --deploy / --dry-run 不走这里；任何一步失败都只提示一行、继续进菜单，绝不中断脚本。
# 测试可用环境变量覆盖：SELF_INSTALL_DIR、SELF_INSTALL_URL。
self_install() {
  local dir url target src tmp
  dir="${SELF_INSTALL_DIR:-/usr/local/bin}"
  url="${SELF_INSTALL_URL:-https://raw.githubusercontent.com/cjtchen29/Altox/main/deploy-hy2.sh}"
  target="$dir/deploy-hy2.sh"
  # 已装好（c 指向已保存的脚本文件）：静默跳过，什么都不做
  if [ -f "$target" ] && [ -L "$dir/c" ] && [ "$(readlink -f "$dir/c" 2>/dev/null || true)" = "$target" ]; then
    return 0
  fi
  # c 已存在：指向本脚本的另一份拷贝也算我们的，收编到规范位置，不再误报“指向别处”
  if [ -e "$dir/c" ] && [ "$(readlink -f "$dir/c" 2>/dev/null || true)" != "$target" ]; then
    local c_real; c_real=$(readlink -f "$dir/c" 2>/dev/null || true)
    if is_our_script "$c_real"; then
      if [ ! -f "$target" ]; then
        cp "$c_real" "$target" 2>/dev/null && chmod +x "$target" 2>/dev/null || true
      fi
      if [ -f "$target" ]; then
        ln -sf "$target" "$dir/c" 2>/dev/null || true
        ln -sf "$target" "$dir/C" 2>/dev/null || true
        hash -r >/dev/null 2>&1 || true
        return 0
      fi
    fi
    say "快捷键 c 已存在且指向别处，未覆盖；请手动处理后再运行一次。"; return 0
  fi
  # 默认目录需要 root（测试用 SELF_INSTALL_DIR 覆盖时不查 root，只查目录可写）
  if [ "$dir" = "/usr/local/bin" ] && [ "$(id -u 2>/dev/null || echo 1)" != "0" ]; then
    say "当前不是 root，无法自动保存；用 sudo 运行一次即可保存，下次直接输 c。"; return 0
  fi
  [ -d "$dir" ] || { say "安装目录 $dir 不存在，未自动保存。"; return 0; }
  [ -w "$dir" ] || { say "安装目录 $dir 不可写，未自动保存。"; return 0; }
  if [ ! -f "$target" ]; then
    src="${BASH_SOURCE[0]:-}"
    case "$src" in
      /dev/fd/*) # 一键命令管道拉取：从规范地址下载保存
        command -v curl >/dev/null 2>&1 || { say "缺少 curl，无法自动保存；装好 curl 后再运行一次即可。"; return 0; }
        tmp="$target.tmp.$$"
        download_latest_script "$tmp" || { rm -f "$tmp" 2>/dev/null || true; say "下载脚本失败，未自动保存；下次运行时会再试。"; return 0; }
        mv "$tmp" "$target" 2>/dev/null || { rm -f "$tmp" 2>/dev/null || true; say "保存脚本失败，未自动保存；下次运行时会再试。"; return 0; }
        ;;
      *)
        if [ -n "$src" ] && [ -f "$src" ]; then # 本地文件：解析软链后复制真实文件
          cp "$(readlink -f "$src" 2>/dev/null || printf '%s' "$src")" "$target" 2>/dev/null || { say "保存脚本失败，未自动保存；下次运行时会再试。"; return 0; }
        else
          say "无法确定脚本来源，未自动保存。"; return 0
        fi
        ;;
    esac
    chmod +x "$target" 2>/dev/null || true
  fi
  ln -sf "$target" "$dir/c" 2>/dev/null || { say "创建快捷键 c 失败，未自动保存。"; return 0; }
  ln -sf "$target" "$dir/C" 2>/dev/null || true
  hash -r >/dev/null 2>&1 || true
  say "已保存，下次直接输 c 即可进节点管理器。"
}
update_script() { # 菜单 13：拉最新版，验版本确实更新后替换真实文件（解析软链）并重进菜单
  local url tmp target src dir canon new_ver
  url="${SELF_INSTALL_URL:-https://raw.githubusercontent.com/cjtchen29/Altox/main/deploy-hy2.sh}"
  dir="${SELF_INSTALL_DIR:-/usr/local/bin}"
  canon="$dir/deploy-hy2.sh"
  src="${BASH_SOURCE[0]:-}"
  case "$src" in
    /dev/fd/*|"") target="$canon" ;; # 一键命令管道拉取：更新已保存的那份
    *) target=$(readlink -f "$src" 2>/dev/null || printf '%s' "$src") ;; # 经 c 软链运行：更新真实文件，软链保留
  esac
  command -v curl >/dev/null 2>&1 || { say "缺少 curl，无法更新。"; return 0; }
  [ -w "$(dirname "$target")" ] || { say "目录 $(dirname "$target") 不可写，无法更新（用 sudo 再试）。"; return 0; }
  tmp="$target.tmp.$$"
  # 多通道拉取（API 优先，不走 CDN）：?t= 绕不过 raw 缓存已实证，见 download_latest_script
  download_latest_script "$tmp" || { rm -f "$tmp"; say "下载失败，没更新。"; return 0; }
  bash -n "$tmp" || { rm -f "$tmp"; say "下载的脚本语法检查没过，没更新。"; return 0; }
  new_ver=$(script_version_of "$tmp")
  if [ "$new_ver" -le "$SCRIPT_VERSION" ]; then
    rm -f "$tmp"
    if [ "$new_ver" = "$SCRIPT_VERSION" ]; then
      say "已经是最新版（版本 $SCRIPT_VERSION），不用更新。"
    else
      say "下载到的版本 $new_ver 不比当前 $SCRIPT_VERSION 新（可能 CDN 还在缓存旧版），没更新；过几分钟再选 13 试。"
    fi
    return 0
  fi
  mv "$tmp" "$target" || { rm -f "$tmp"; say "替换失败，没更新。"; return 0; }
  chmod +x "$target" 2>/dev/null || true
  # 规范位置还有另一份旧拷贝时一并同步，c/C 统一指过去，避免下次又跑到旧版
  if [ "$target" != "$canon" ] && [ -w "$dir" ]; then
    cp "$target" "$canon" 2>/dev/null && chmod +x "$canon" 2>/dev/null || true
    if [ -f "$canon" ] && { [ ! -e "$dir/c" ] || is_our_script "$(readlink -f "$dir/c" 2>/dev/null || true)"; }; then
      ln -sf "$canon" "$dir/c" 2>/dev/null || true
      ln -sf "$canon" "$dir/C" 2>/dev/null || true
      hash -r >/dev/null 2>&1 || true
      target="$canon"
    fi
  fi
  say "已更新：版本 $SCRIPT_VERSION -> $new_ver（$target）"
  say "正在用新版重新进菜单……"
  exec bash "$target"
}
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
valid_port() { # 1-65535 的整数（84498 这类超范围端口会让 hysteria 起不来、DNAT 加不上）
  case "$1" in ''|*[!0-9]*) return 1;; esac
  [ "${#1}" -gt 5 ] && return 1
  (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}
valid_gecko_size() { # Gecko 分片包大小：1-2048 的整数（官方上限 2048）
  case "$1" in ''|*[!0-9]*) return 1;; esac
  (( 10#$1 >= 1 && 10#$1 <= 2048 ))
}
valid_hop_range() { # 分号分隔，每段是单个端口或 lo-hi，两端 1-65535 且 lo<=hi
  local range="$1" item lo hi
  [ -n "$range" ] || return 1
  local old_ifs="$IFS"; IFS=';'
  for item in $range; do
    IFS="$old_ifs"
    case "$item" in
      *-*) lo="${item%%-*}"; hi="${item##*-}" ;;
      *) lo="$item"; hi="$item" ;;
    esac
    valid_port "$lo" || { IFS="$old_ifs"; return 1; }
    valid_port "$hi" || { IFS="$old_ifs"; return 1; }
    (( 10#$lo <= 10#$hi )) || { IFS="$old_ifs"; return 1; }
    IFS=';'
  done
  IFS="$old_ifs"
  return 0
}

# ---------- 状态 ----------
# 节点状态来自三处：/etc/hysteria/config.yaml（端口/密码/混淆/SNI/证书路径）、
# iptables 里的 DNAT 规则（跳跃范围、网卡）、/etc/hysteria/.meta（跳跃间隔、证书来源）。
# 老脚本部署的节点没有 .meta，跳跃间隔就显示默认值，改 SNI 时会多问一句证书来源。
# 实例一的默认值；set_instance() 按 INST 改写（菜单 14 切换）
CONF_DIR=/etc/hysteria
SVC="hysteria-server"
INST="1"
HAS_NODE=0

# ---------- 双实例 ----------
# 一台服务器两个 HY2 节点：节点一 /etc/hysteria + hysteria-server（官方安装的服务），
# 节点二 /etc/hysteria2 + hysteria-server2（从节点一的服务文件复制，只改名字和配置路径）。
# 所有 HY2 流程都按当前 INST 走 CONF_DIR / SVC；扩展节点与工具箱与实例无关。
inst_dir() { # inst_dir <1|2>：该实例的配置目录（dry-run 用 ./hy2-dryrun[/2]）
  if [ "$1" = "2" ]; then
    if [ "$DRY_RUN" = 1 ]; then printf './hy2-dryrun2'; else printf '/etc/hysteria2'; fi
  else
    if [ "$DRY_RUN" = 1 ]; then printf './hy2-dryrun'; else printf '/etc/hysteria'; fi
  fi
}
inst_svc() { # inst_svc <1|2>：该实例的 systemd 服务名
  if [ "$1" = "2" ]; then printf 'hysteria-server2'; else printf 'hysteria-server'; fi
}
set_instance() { # 按当前 INST 设 CONF_DIR / SVC
  CONF_DIR=$(inst_dir "$INST")
  SVC=$(inst_svc "$INST")
}
inst_summary() { # inst_summary <1|2>：该实例一句话状态（不碰全局变量）
  local dir port type
  dir=$(inst_dir "$1")
  [ -f "$dir/config.yaml" ] || { printf '未部署'; return 0; }
  port=$(grep -E '^listen: *:' "$dir/config.yaml" | head -1 | sed 's/.*://; s/[^0-9]//g' || true)
  type=$(grep -A1 '^obfs:' "$dir/config.yaml" | grep -E '^  type:' | head -1 | sed 's/^  type: *//' || true)
  printf ':%s %s' "$port" "${type:-未开启混淆}"
}
switch_instance() { # 菜单 14：在节点一/二之间切换当前操作的节点
  if [ "$INST" = "1" ]; then INST="2"; else INST="1"; fi
  set_instance
  load_state
  if [ "$HAS_NODE" = 1 ]; then
    say_info "当前操作：节点$INST（:$PORT ${OBFS_TYPE:-未开启混淆}）。"
  else
    say_info "当前操作：节点$INST（还没部署）。"
  fi
}
PORT=""; AUTH_PASS=""; OBFS_PASS=""; OBFS_TYPE=""; OBFS_MIN=""; OBFS_MAX=""; SNI=""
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
has_ipv6() { # 本机有没有全局 IPv6 地址（有才加 v6 转发规则）
  command -v ip >/dev/null 2>&1 || return 1
  ip -6 addr show scope global up 2>/dev/null | grep -q 'inet6 '
}
ip6t_redirect_lines() { # 打印所有指向 :$PORT 的 v6 REDIRECT 规则行
  command -v ip6tables >/dev/null 2>&1 || return 0
  ip6tables -t nat -S PREROUTING 2>/dev/null | grep -E -- "--to-ports ${PORT}$" || true
}
ipt_rule_dport() { printf '%s' "$1" | sed -n 's/.*--dport \([0-9:]*\).*/\1/p'; }
ipt_rule_iface() { printf '%s' "$1" | sed -n 's/.*-i \([^ ]*\).*/\1/p'; }

load_state() {
  HAS_NODE=0
  PORT=""; AUTH_PASS=""; OBFS_PASS=""; OBFS_TYPE=""; OBFS_MIN=""; OBFS_MAX=""; SNI=""
  CERT_FILE="$CONF_DIR/cert.pem"; KEY_FILE="$CONF_DIR/key.pem"
  HOP_RANGE=""; HOP_INTERVAL=""; IFACE=""; CERT_MODE=""
  [ -f "$CONF_DIR/.meta" ] && load_meta
  if [ -f "$CONF_DIR/config.yaml" ]; then
    HAS_NODE=1
    PORT=$(grep -E '^listen: *:' "$CONF_DIR/config.yaml" | head -1 | sed 's/.*://; s/[^0-9]//g' || true)
    AUTH_PASS=$(grep -E '^  password:' "$CONF_DIR/config.yaml" | head -1 | sed 's/^  password: *//' || true)
    OBFS_PASS=$(grep -E '^    password:' "$CONF_DIR/config.yaml" | head -1 | sed 's/^    password: *//' || true)
    OBFS_TYPE=$(grep -A1 '^obfs:' "$CONF_DIR/config.yaml" | grep -E '^  type:' | head -1 | sed 's/^  type: *//' || true)
    OBFS_MIN=$(grep -E '^    minPacketSize:' "$CONF_DIR/config.yaml" | head -1 | sed 's/^    minPacketSize: *//' || true)
    OBFS_MAX=$(grep -E '^    maxPacketSize:' "$CONF_DIR/config.yaml" | head -1 | sed 's/^    maxPacketSize: *//' || true)
    # 老配置只有密码没写类型时，默认 salamander
    if [ -n "$OBFS_PASS" ] && [ -z "$OBFS_TYPE" ]; then OBFS_TYPE="salamander"; fi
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

public_ip6() { # 本机有 IPv6 出口时返回公网 IPv6，没有返回空
  curl -6 -fsSL --max-time 8 https://ip.sb 2>/dev/null || true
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
      if [ "$OBFS_TYPE" = "gecko" ]; then
        printf 'obfs:\n  type: gecko\n  gecko:\n    password: %s\n    minPacketSize: %s\n    maxPacketSize: %s\n' "$OBFS_PASS" "${OBFS_MIN:-512}" "${OBFS_MAX:-1200}"
      else
        printf 'obfs:\n  type: salamander\n  salamander:\n    password: %s\n' "$OBFS_PASS"
      fi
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
hop_exempt_udp() { # hop_exempt_udp <port>：非 HY2 协议的 UDP 端口排除在跳跃 DNAT 之外
  # 2026-12-16 教训：跳跃规则把入站 UDP 2000-50000 全 DNAT 给 HY2，TUIC/Snell 的
  # UDP 包到网卡就被转走，外部永远连不上（本机 loopback 不走 PREROUTING 所以测着是通的）。
  # 而 rand_port() 随机端口是 20000-39999，整个落在默认跳跃范围 20000-50000 里，
  # 脚本自己部署的扩展协议个个中招。RETURN 必须插在 PREROUTING 链首、跳跃规则之前。
  [ "$DRY_RUN" = 1 ] && return 0
  local port="$1"
  if command -v iptables >/dev/null 2>&1; then
    iptables -t nat -C PREROUTING -p udp --dport "$port" -j RETURN 2>/dev/null \
      || iptables -t nat -I PREROUTING 1 -p udp --dport "$port" -j RETURN 2>/dev/null || true
    iptables -C INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null \
      || iptables -I INPUT 1 -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -t nat -C PREROUTING -p udp --dport "$port" -j RETURN 2>/dev/null \
      || ip6tables -t nat -I PREROUTING 1 -p udp --dport "$port" -j RETURN 2>/dev/null || true
    ip6tables -C INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null \
      || ip6tables -I INPUT 1 -p udp --dport "$port" -j ACCEPT 2>/dev/null || true
  fi
  if ufw_active; then ufw allow "$port/udp" >/dev/null 2>&1 || true; fi
  return 0
}

hop_exempt_del_udp() { # hop_exempt_del_udp <port>：扩展协议卸载/改端口时删掉它的跳跃例外
  [ "$DRY_RUN" = 1 ] && return 0
  local port="$1"
  if command -v iptables >/dev/null 2>&1; then
    while iptables -t nat -C PREROUTING -p udp --dport "$port" -j RETURN 2>/dev/null; do
      iptables -t nat -D PREROUTING -p udp --dport "$port" -j RETURN 2>/dev/null || break
    done
    while iptables -C INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null; do
      iptables -D INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || break
    done
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    while ip6tables -t nat -C PREROUTING -p udp --dport "$port" -j RETURN 2>/dev/null; do
      ip6tables -t nat -D PREROUTING -p udp --dport "$port" -j RETURN 2>/dev/null || break
    done
    while ip6tables -C INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null; do
      ip6tables -D INPUT -p udp --dport "$port" -j ACCEPT 2>/dev/null || break
    done
  fi
  if ufw_active; then ufw --force delete allow "$port/udp" >/dev/null 2>&1 || true; fi
  return 0
}

port_in_hop_range() { # port_in_hop_range <port> <range>：range 如 20000-50000 或 1234;5000-6000
  local port="$1" range="$2" old_ifs="$IFS" item lo hi
  IFS=';'
  for item in $range; do
    IFS="$old_ifs"
    case "$item" in
      *-*) lo="${item%%-*}"; hi="${item##*-}" ;;
      *) lo="$item"; hi="$item" ;;
    esac
    if [ "$port" -ge "$lo" ] 2>/dev/null && [ "$port" -le "$hi" ] 2>/dev/null; then return 0; fi
    IFS=';'
  done
  IFS="$old_ifs"
  return 1
}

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
      || iptables -t nat -A PREROUTING -i "$IFACE" -p udp --dport "$dport" -j DNAT --to-destination ":$PORT" 2>/dev/null \
      || say "警告：跳跃 DNAT 规则添加失败：$dport -> :$PORT，请检查端口是否合法。"
    iptables -C INPUT -p udp --dport "$dport" -j ACCEPT 2>/dev/null \
      || iptables -A INPUT -p udp --dport "$dport" -j ACCEPT
    IFS=';'
  done
  IFS="$old_ifs"
  iptables -C INPUT -p udp --dport "$PORT" -j ACCEPT 2>/dev/null \
    || iptables -A INPUT -p udp --dport "$PORT" -j ACCEPT 2>/dev/null \
    || say "警告：主端口放行规则添加失败：UDP $PORT，请检查端口是否合法。"
  # IPv6：同一段跳跃在 v6 上也要转发。2026-12-03 凤凰城教训：只建 v4 DNAT 时，
  # 条目里一填 IPv6，客户端就走 v6 跳跃端口，全是死的，节点连不上。
  # v6 不用 DNAT（--to-destination 要写死 IPv6 地址，而地址会变），用 REDIRECT，
  # 意思一样：进来的跳跃端口包交给本机 :$PORT。没 v6 地址或没 ip6tables 就跳过。
  if has_ipv6 && command -v ip6tables >/dev/null 2>&1; then
    IFS=';'
    for item in $HOP_RANGE; do
      IFS="$old_ifs"
      [ -z "$item" ] && continue
      dport="${item//-/:}"
      ip6tables -t nat -C PREROUTING -i "$IFACE" -p udp --dport "$dport" -j REDIRECT --to-ports "$PORT" 2>/dev/null \
        || ip6tables -t nat -A PREROUTING -i "$IFACE" -p udp --dport "$dport" -j REDIRECT --to-ports "$PORT" 2>/dev/null \
        || say "警告：v6 跳跃转发规则添加失败：$dport -> :$PORT，请检查端口是否合法。"
      ip6tables -C INPUT -p udp --dport "$dport" -j ACCEPT 2>/dev/null \
        || ip6tables -A INPUT -p udp --dport "$dport" -j ACCEPT
      IFS=';'
    done
    IFS="$old_ifs"
    ip6tables -C INPUT -p udp --dport "$PORT" -j ACCEPT 2>/dev/null \
      || ip6tables -A INPUT -p udp --dport "$PORT" -j ACCEPT 2>/dev/null \
      || say "警告：v6 主端口放行规则添加失败：UDP $PORT，请检查端口是否合法。"
  fi
  # 跳跃范围里已有别的 UDP 服务（扩展协议、手动部署的 TUIC 等）一律排除，
  # 否则它们的包会被上面的 DNAT 转给 HY2。HY2 主端口自己不排除。
  local p
  for p in $( { ss -uln 2>/dev/null | awk 'NR>1 {n=split($4,a,":"); print a[n]}'; \
                grep -hoE '^(MI|SU|SN|RL)_PORT=[0-9]+' /etc/hy2-ext/*.meta 2>/dev/null | cut -d= -f2; } | sort -un ); do
    [ "$p" = "$PORT" ] && continue
    port_in_hop_range "$p" "$HOP_RANGE" && hop_exempt_udp "$p"
  done
  return 0
}

clear_hopping() { # 删掉所有指向 :$PORT 的 DNAT 规则 + 对应跳跃段的 INPUT 放行（主端口的放行保留）
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 清掉指向 :$PORT 的跳跃规则（跳过）"; return 0; fi
  local line spec dport dports="" line6 spec6 dport6 dports6="" d6
  if command -v iptables >/dev/null 2>&1; then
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
  fi
  # IPv6：同理删掉指向 :$PORT 的 REDIRECT 规则 + 对应跳跃段的 INPUT 放行
  if command -v ip6tables >/dev/null 2>&1; then
    while IFS= read -r line6; do
      [ -z "$line6" ] && continue
      dport6=$(ipt_rule_dport "$line6")
      [ -n "$dport6" ] && dports6="$dports6 $dport6"
      spec6="${line6#-A PREROUTING }"
      # shellcheck disable=SC2086
      ip6tables -t nat -D PREROUTING $spec6 2>/dev/null || true
    done <<EOF
$(ip6t_redirect_lines)
EOF
    for d6 in $dports6; do
      [ -z "$d6" ] && continue
      while ip6tables -C INPUT -p udp --dport "$d6" -j ACCEPT 2>/dev/null; do
        ip6tables -D INPUT -p udp --dport "$d6" -j ACCEPT 2>/dev/null || break
      done
    done
  fi
  return 0
}

persist_iptables() { # 持久化当前 iptables 规则：优先 netfilter-persistent，否则写 rules.v4/v6 + 开机恢复服务
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 跳过 iptables 持久化"; return 0; fi
  command -v iptables >/dev/null 2>&1 || return 0
  if command -v netfilter-persistent >/dev/null 2>&1; then
    netfilter-persistent save 2>/dev/null || true
  elif DEBIAN_FRONTEND=noninteractive apt-get install -y iptables-persistent 2>/dev/null; then
    netfilter-persistent save 2>/dev/null || true
  else
    mkdir -p /etc/iptables
    iptables-save > /etc/iptables/rules.v4
    # v6 规则也要存下来，否则重启后 v6 跳跃转发就没了（2026-12-03 凤凰城：包被卸掉后
    # netfilter-persistent 处于 masked，rules.v6 是 0 字节，重启会丢规则）
    if command -v ip6tables-save >/dev/null 2>&1; then ip6tables-save > /etc/iptables/rules.v6 2>/dev/null || true; fi
    if [ ! -f /etc/systemd/system/hy2-iptables.service ]; then
      cat > /etc/systemd/system/hy2-iptables.service <<'EOF'
[Unit]
Description=Restore HY2 iptables rules
Before=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/sbin/iptables-restore /etc/iptables/rules.v4
ExecStart=/sbin/ip6tables-restore /etc/iptables/rules.v6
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
  # 配置/证书是 root 写的 600，服务跑在 hysteria 用户下：重启前先把属主还给 hysteria，否则读不到配置直接 failed（2026-12-03 凤凰城事故）。
  chown -R hysteria:hysteria "$CONF_DIR" 2>/dev/null || true
  systemctl restart "$SVC" 2>/dev/null || systemctl enable --now "$SVC" 2>/dev/null || true
  sleep 1
}

write_instance2_unit() { # 节点二的 systemd 服务：从节点一的复制，只改名字和配置路径；没有节点一的服务文件时写个最小版
  local unit1=/etc/systemd/system/hysteria-server.service unit2=/etc/systemd/system/hysteria-server2.service
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 写 $unit2（从节点一的服务文件复制，只改名字和配置路径）"; return 0; fi
  if [ -f "$unit1" ]; then
    sed -e 's|/etc/hysteria/|/etc/hysteria2/|g' -e 's/hysteria-server/hysteria-server2/g' "$unit1" > "$unit2" || { say "写节点二服务文件失败。"; return 1; }
  else
    {
      printf '[Unit]\nDescription=Hysteria2 Server (instance 2)\nAfter=network.target\n\n'
      printf '[Service]\nType=simple\n'
      if id hysteria >/dev/null 2>&1; then printf 'User=hysteria\nGroup=hysteria\n'; fi
      printf 'ExecStart=/usr/local/bin/hysteria server -c /etc/hysteria2/config.yaml\n'
      printf 'Restart=on-failure\nRestartSec=5\nLimitNOFILE=65535\n\n'
      printf '[Install]\nWantedBy=multi-user.target\n'
    } > "$unit2" || { say "写节点二服务文件失败。"; return 1; }
  fi
  systemctl daemon-reload || true
  say "节点二服务文件已写：$unit2"
}

# ---------- 查看节点 ----------
print_node() {
  load_state
  if [ "$HAS_NODE" = 0 ]; then say "这台机器上还没有部署过节点。"; return 0; fi
  local pin host host6 status interval_note=""
  pin=$(cert_pin)
  host=$(public_ip)
  host6=$(public_ip6)
  [ "$DRY_RUN" = 1 ] && host="<你的服务器公网 IP>"
  [ "$DRY_RUN" = 1 ] && host6="<你的服务器 IPv6>"
  if command -v systemctl >/dev/null 2>&1; then
    status=$(systemctl is-active "$SVC.service" 2>/dev/null || true)
    [ -z "$status" ] && status="未知"
  else status="未知"; fi
  [ -z "$HOP_INTERVAL" ] && interval_note="（间隔未记录，显示默认值）"
  say ""
  say_title "========== 当前节点 =========="
  say "服务状态：$status"
  say "服务器 IPv4：$host:$PORT"
  if [ -n "$host6" ]; then say "服务器 IPv6：[$host6]:$PORT"; else say "服务器 IPv6：无（本机没有 IPv6 出口）"; fi
  say "认证密码：$AUTH_PASS"
  if [ -n "$OBFS_PASS" ]; then
    if [ "$OBFS_TYPE" = "gecko" ]; then say "混淆：gecko（分片 ${OBFS_MIN:-512}-${OBFS_MAX:-1200} 字节），混淆密码：$OBFS_PASS"; else say "混淆：salamander，混淆密码：$OBFS_PASS"; fi
  else say "混淆：未开启"; fi
  if [ -n "$HOP_RANGE" ]; then say "端口跳跃：$HOP_RANGE，间隔 ${HOP_INTERVAL:-30} 秒$interval_note（主端口 $PORT 将被忽略）"; else say "端口跳跃：未开启"; fi
  say "伪装域名（SNI）：$SNI"
  say "证书指纹 pinSHA256：$pin"
  say ""
  say "--- Surge 节点行（直接粘进 [Proxy]）---"
  local line="hy2 = hysteria2, $host, $PORT, password=$AUTH_PASS, sni=$SNI, skip-cert-verify=true"
  if [ -n "$OBFS_PASS" ]; then
    if [ "$OBFS_TYPE" = "gecko" ]; then line="$line, obfs=gecko, obfs-password=$OBFS_PASS"; else line="$line, obfs=salamander, obfs-password=$OBFS_PASS"; fi
  fi
  line="$line, pinSHA256=$pin"
  [ -n "$HOP_RANGE" ] && line="$line, port-hopping=$HOP_RANGE, port-hopping-interval=${HOP_INTERVAL:-30}"
  say "$line"
  if [ -n "$host6" ]; then
    local line6="hy2 = hysteria2, [$host6], $PORT, password=$AUTH_PASS, sni=$SNI, skip-cert-verify=true"
    if [ -n "$OBFS_PASS" ]; then
      if [ "$OBFS_TYPE" = "gecko" ]; then line6="$line6, obfs=gecko, obfs-password=$OBFS_PASS"; else line6="$line6, obfs=salamander, obfs-password=$OBFS_PASS"; fi
    fi
    line6="$line6, pinSHA256=$pin"
    [ -n "$HOP_RANGE" ] && line6="$line6, port-hopping=$HOP_RANGE, port-hopping-interval=${HOP_INTERVAL:-30}"
    say "$line6"
  fi
  say ""
  say "--- 官方客户端 YAML（测试用）---"
  say "server: $host:$PORT"
  if [ -n "$host6" ]; then say "server（IPv6 时改成）：[$host6]:$PORT"; fi
  say "auth: $AUTH_PASS"
  say "tls:"
  say "  sni: $SNI"
  say "  pinSHA256: $pin"
  if [ -n "$OBFS_PASS" ]; then
    say "obfs:"
    if [ "$OBFS_TYPE" = "gecko" ]; then
      say "  type: gecko"
      say "  gecko:"
      say "    password: $OBFS_PASS"
      say "    minPacketSize: ${OBFS_MIN:-512}"
      say "    maxPacketSize: ${OBFS_MAX:-1200}"
    else
      say "  type: salamander"
      say "  salamander:"
      say "    password: $OBFS_PASS"
    fi
  fi
  say ""
  say "--- Alto X 填法 ---"
  say "在节点编辑器里：服务器 $host，端口 $PORT，密码 $AUTH_PASS，SNI $SNI，跳过证书校验开。"
  if [ -n "$host6" ]; then say "IPv6 也能用：服务器填 [$host6]（带方括号），其他一样。"; fi
  if [ -n "$OBFS_PASS" ]; then
    if [ "$OBFS_TYPE" = "gecko" ]; then say "混淆类型填 gecko，混淆密码填上面那个，分片 ${OBFS_MIN:-512}-${OBFS_MAX:-1200}。"; else say "混淆类型填 salamander，混淆密码填上面那个。"; fi
  fi
  if [ -n "$HOP_RANGE" ]; then say "跳端口填 $HOP_RANGE（0.9.278 起生效，之前版本只保存不跳）。"; fi
  say ""
  say "--- 防火墙提醒 ---"
  say "云厂商安全组（Oracle 是 VCN 安全列表）也要放行 UDP $PORT"
  [ -n "$HOP_RANGE" ] && say "和跳跃范围 UDP $HOP_RANGE（注意是 UDP，不是 TCP）"
  if [ -n "$host6" ]; then say "IPv6 走的话，安全列表里再加一条 ::/0 UDP $PORT（跳跃范围同理）"; fi
  return 0
}

# ---------- 部署 ----------
do_deploy() {
  say_title "========== Hysteria2 一键部署（节点$INST） =========="
  local other_inst="2" other_port=""
  [ "$INST" = "2" ] && other_inst="1"
  while :; do
    PORT=$(ask "主端口（HY2 监听端口）" "443")
    if ! valid_port "$PORT"; then say "端口必须是 1-65535 的数字，$PORT 不合法，请重新输入。"; continue; fi
    other_port=$(grep -E '^listen: *:' "$(inst_dir "$other_inst")/config.yaml" 2>/dev/null | head -1 | sed 's/.*://; s/[^0-9]//g' || true)
    if [ -n "$other_port" ] && [ "$other_port" = "$PORT" ]; then
      say "节点$other_inst 已经在用 $PORT 端口，两个节点不能同端口，请换一个。"
      continue
    fi
    break
  done
  local hop_ask="Y"
  HOP_RANGE=""; HOP_INTERVAL=30
  if [ "$INST" = "2" ] && [ -f "$(inst_dir 1)/config.yaml" ]; then
    say "提醒：节点一已在跑，节点二的跳跃范围不要和节点一的重叠（重叠的端口只会进先加的那条规则），也可以不开启跳跃。"
  fi
  hop_ask=$(ask "开启端口跳跃？(Y/n)" "Y")
  if [ "$hop_ask" != "n" ] && [ "$hop_ask" != "N" ]; then
    while :; do
      HOP_RANGE=$(ask "跳跃范围（分号分隔，如 20000-50000 或 1234;5000-6000）" "20000-50000")
      valid_hop_range "$HOP_RANGE" && break
      say "跳跃范围不合法：每段要是 1-65535 内的端口或区间（如 20000-50000），请重新输入。"
    done
    HOP_INTERVAL=$(ask "跳跃间隔（秒，客户端轮换周期）" "30")
  fi
  local obfs_choice="2" old_obfs_type="$OBFS_TYPE"
  OBFS_TYPE=""; OBFS_PASS=""; OBFS_MIN="512"; OBFS_MAX="1200"
  obfs_choice=$(ask "混淆类型：1=不开启 2=salamander（默认） 3=gecko" "2")
  case "$obfs_choice" in
    1) OBFS_TYPE="" ;;
    3) OBFS_TYPE="gecko" ;;
    *) OBFS_TYPE="salamander" ;;
  esac
  if [ -n "$OBFS_TYPE" ]; then
    OBFS_PASS=$(ask "混淆密码（留空自动生成）" "")
    [ -z "$OBFS_PASS" ] && OBFS_PASS=$(rand_hex)
    if [ "$OBFS_TYPE" = "gecko" ]; then
      while :; do
        OBFS_MIN=$(ask "Gecko 分片最小包（字节，默认 512）" "512")
        valid_gecko_size "$OBFS_MIN" && break
        say "最小包必须是 1-2048 的数字。"
      done
      while :; do
        OBFS_MAX=$(ask "Gecko 分片最大包（字节，默认 1200）" "1200")
        if valid_gecko_size "$OBFS_MAX" && [ "$((10#$OBFS_MAX))" -ge "$((10#$OBFS_MIN))" ]; then break; fi
        say "最大包必须是 1-2048 的数字，且不能小于最小包 $OBFS_MIN。"
      done
    fi
  fi
  # 换类型会断掉原来类型的客户端；本脚本一台服务器只管一个 HY2 节点，要双轨并行得另起实例或另一台服务器
  if [ "$HAS_NODE" = 1 ] && [ -n "$old_obfs_type" ] && [ "$old_obfs_type" != "${OBFS_TYPE:-none}" ]; then
    say "注意：当前节点是 $old_obfs_type，改成 ${OBFS_TYPE:-不开启} 后，原来的客户端就连不上了（服务端和客户端类型必须一致）。"
    local go_ask="Y"
    go_ask=$(ask "确认替换？(Y/n)" "Y")
    if [ "$go_ask" = "n" ] || [ "$go_ask" = "N" ]; then say "已取消，没改。"; return 0; fi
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

  # 1. 装服务端（节点二复用已装的二进制，不重跑官方脚本，避免碰节点一的服务）
  if [ "$DRY_RUN" = 0 ]; then
    if [ "$INST" = "2" ] && command -v hysteria >/dev/null 2>&1; then
      say "--- hysteria 已安装，跳过官方安装脚本 ---"
    else
      say "--- 安装 hysteria 服务端（官方脚本）---"
      bash <(curl -fsSL https://get.hy2.sh/)
    fi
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

  # 6. 启动服务（节点二先写自己的服务文件）
  if [ "$INST" = "2" ]; then write_instance2_unit; fi
  if [ "$DRY_RUN" = 0 ]; then
    say "--- 启动 $SVC ---"
    chown -R hysteria:hysteria "$CONF_DIR" 2>/dev/null || true
    systemctl enable --now "$SVC"
    sleep 2
    systemctl --no-pager status "$SVC" --lines=5 || true
    ss -ulnp 2>/dev/null | grep -E ":$PORT" || true
  fi

  save_meta
  say ""
  say_title "========== 部署完成，节点如下 =========="
  print_node
}

# ---------- 修改 ----------
mod_port() {
  load_state
  if [ "$HAS_NODE" = 0 ]; then say "还没部署节点。"; return 0; fi
  local old="$PORT" new="" line spec newspec
  new=$(ask "新主端口" "$PORT")
  while ! valid_port "$new"; do
    say "端口必须是 1-65535 的数字，$new 不合法，请重新输入。"
    new=$(ask "新主端口" "$PORT")
  done
  [ "$new" = "$old" ] && { say "没变。"; return 0; }
  # 两个实例不能抢同一个端口
  local other_inst="2" other_port=""
  [ "$INST" = "2" ] && other_inst="1"
  other_port=$(grep -E '^listen: *:' "$(inst_dir "$other_inst")/config.yaml" 2>/dev/null | head -1 | sed 's/.*://; s/[^0-9]//g' || true)
  if [ -n "$other_port" ] && [ "$other_port" = "$new" ]; then say "节点$other_inst 已经在用 $new 端口，两个节点不能同端口，没改。"; return 0; fi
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
    # IPv6：主端口变了，REDIRECT 的 --to-ports 也要跟着改（REDIRECT 没有 --to-destination 可改）
    if command -v ip6tables >/dev/null 2>&1; then
      while IFS= read -r line; do
        [ -z "$line" ] && continue
        spec="${line#-A PREROUTING }"
        # shellcheck disable=SC2086
        ip6tables -t nat -D PREROUTING $spec 2>/dev/null || true
        newspec=$(printf '%s' "$spec" | sed "s/--to-ports ${old}$/--to-ports ${new}/")
        # shellcheck disable=SC2086
        ip6tables -t nat -A PREROUTING $newspec 2>/dev/null || true
      done <<EOF
$(ip6t_redirect_lines)
EOF
      while ip6tables -C INPUT -p udp --dport "$old" -j ACCEPT 2>/dev/null; do
        ip6tables -D INPUT -p udp --dport "$old" -j ACCEPT 2>/dev/null || break
      done
      ip6tables -C INPUT -p udp --dport "$new" -j ACCEPT 2>/dev/null \
        || ip6tables -A INPUT -p udp --dport "$new" -j ACCEPT 2>/dev/null || true
    fi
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
  while [ -n "$new_range" ] && ! valid_hop_range "$new_range"; do
    say "跳跃范围不合法：每段要是 1-65535 内的端口或区间（如 20000-50000），请重新输入（留空=关闭跳跃）。"
    new_range=$(ask "跳跃范围（分号分隔，如 20000-50000；留空=关闭跳跃）" "")
  done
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
  local choice new_type new_pass new_min new_max old_type go_ask
  old_type="$OBFS_TYPE"
  say "当前混淆：${OBFS_TYPE:-未开启}"
  choice=$(ask "混淆类型：1=不开启 2=salamander 3=gecko（留空=保持 ${OBFS_TYPE:-未开启}）" "")
  case "$choice" in
    1) new_type="" ;;
    2) new_type="salamander" ;;
    3) new_type="gecko" ;;
    "") new_type="$OBFS_TYPE" ;;
    *) say "没这个选项，没改。"; return 0 ;;
  esac
  new_pass="$OBFS_PASS"; new_min="${OBFS_MIN:-512}"; new_max="${OBFS_MAX:-1200}"
  if [ -n "$new_type" ]; then
    new_pass=$(ask "混淆密码（留空=保持当前密码）" "$OBFS_PASS")
    if [ -z "$new_pass" ]; then new_pass=$(rand_hex); say "混淆密码留空，已自动生成。"; fi
    if [ "$new_type" = "gecko" ]; then
      while :; do
        new_min=$(ask "Gecko 分片最小包（字节）" "$new_min")
        valid_gecko_size "$new_min" && break
        say "最小包必须是 1-2048 的数字。"
      done
      while :; do
        new_max=$(ask "Gecko 分片最大包（字节）" "$new_max")
        if valid_gecko_size "$new_max" && [ "$((10#$new_max))" -ge "$((10#$new_min))" ]; then break; fi
        say "最大包必须是 1-2048 的数字，且不能小于最小包 $new_min。"
      done
    fi
  else
    new_pass=""
  fi
  # 换类型会断掉原来类型的客户端，先确认再写
  if [ -n "$old_type" ] && [ "$old_type" != "${new_type:-none}" ]; then
    say "注意：原来是 $old_type，改成 ${new_type:-不开启} 后，原来的客户端就连不上了（服务端和客户端类型必须一致）。"
    go_ask=$(ask "确认改？(Y/n)" "Y")
    if [ "$go_ask" = "n" ] || [ "$go_ask" = "N" ]; then say "已取消，没改。"; return 0; fi
  fi
  OBFS_TYPE="$new_type"; OBFS_PASS="$new_pass"; OBFS_MIN="$new_min"; OBFS_MAX="$new_max"
  write_config
  restart_service
  if [ -n "$OBFS_PASS" ]; then say "混淆已更新：$OBFS_TYPE。"; else say "混淆已关闭。"; fi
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
  load_state
  if [ "$INST" = "2" ]; then uninstall_instance2; return 0; fi
  # 节点一：外部卸载脚本会删共用的 hysteria 二进制、用户和 iptables 持久化服务，节点二还在时会把它一起断掉
  if [ -f "$(inst_dir 2)/config.yaml" ]; then
    say "注意：节点二还在。卸载节点一的脚本会删共用的 /usr/local/bin/hysteria、hysteria 用户和 iptables 持久化服务，节点二也会跟着停。"
    local go_ask="N"
    go_ask=$(ask "确认继续卸载节点一？(y/N)" "N")
    if [ "$go_ask" != "y" ] && [ "$go_ask" != "Y" ]; then say "已取消，没改。"; return 0; fi
  fi
  say "拉取卸载脚本（它会自己再问一次 yes 才删）……"
  bash <(curl -fsSL https://raw.githubusercontent.com/cjtchen29/Altox/main/uninstall-hy2.sh)
  say "卸载脚本跑完了。"
}
uninstall_instance2() { # 只卸节点二：停服务、删服务文件、清跳跃规则、删配置目录；不碰共用的二进制和用户，节点一不受影响
  load_state
  if [ "$HAS_NODE" = 0 ]; then say "节点二还没部署。"; return 0; fi
  say "要卸载的是节点二（:$PORT ${OBFS_TYPE:-未开启混淆}），节点一不受影响。"
  local go_ask="N"
  go_ask=$(ask "确认卸载节点二？(y/N)" "N")
  if [ "$go_ask" != "y" ] && [ "$go_ask" != "Y" ]; then say "已取消，没改。"; return 0; fi
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 停 $SVC、删服务文件、清跳跃规则、删 $CONF_DIR（跳过）"; return 0; fi
  systemctl disable --now "$SVC.service" 2>/dev/null || true
  rm -f /etc/systemd/system/hysteria-server2.service
  systemctl daemon-reload 2>/dev/null || true
  clear_hopping
  persist_iptables
  rm -rf "$CONF_DIR"
  say "节点二已卸载，节点一不受影响。"
}

# ---------- 扩展协议：Mieru / Sudoku / Snell ----------
# 只在 HY2 之外另起节点，各用自己的端口与凭据；HY2 流程不动。
# 注意：Snell 节点 Alto X / Surge 能用；Mieru、Sudoku 只能用于 Mihomo / Clash 客户端。
EXT_DIR=/etc/hy2-ext

rand_port() { printf '%s' $((RANDOM % 20000 + 20000)); }

detect_ext_arch() { # 按 uname -m 填 ARCH_MITA / ARCH_SUDOKU / ARCH_SNELL（空=上游无此架构）
  ARCH_MITA=""; ARCH_SUDOKU=""; ARCH_SNELL=""
  case "$(uname -m)" in
    x86_64|amd64) ARCH_MITA=amd64; ARCH_SUDOKU=linux-amd64; ARCH_SNELL=linux-amd64 ;;
    aarch64|arm64) ARCH_MITA=arm64; ARCH_SUDOKU=linux-arm64; ARCH_SNELL=linux-aarch64 ;;
    armv7l) ARCH_SNELL=linux-armv7l ;;
    i386|i686) ARCH_SNELL=linux-i386 ;;
  esac
}

port_in_use() { # port_in_use <port>：正在监听返回 0（没 ss 就认为没占用）
  local p="$1"
  command -v ss >/dev/null 2>&1 || return 1
  ss -tln 2>/dev/null | grep -q ":${p}[^0-9]" && return 0
  ss -uln 2>/dev/null | grep -q ":${p}[^0-9]" && return 0
  return 1
}

ext_port_taken() { # ext_port_taken <port>：已被 HY2/扩展节点占用或正在监听返回 0
  local p="$1"
  [ -n "${PORT:-}" ] && [ "$p" = "$PORT" ] && return 0
  grep -qE "^(MI|SU|SN|RL)_PORT=${p}$" "$EXT_DIR"/*.meta 2>/dev/null && return 0
  port_in_use "$p"
}

ask_ext_port() { # ask_ext_port <提示> <默认值>：返回一个空闲端口（最多 9 次重试，失败返回 1）
  # 注意：本函数 stdout 是返回值，提示/报错必须走 stderr，否则会被调用方的 $(...) 吞进端口变量
  local prompt="$1" def="$2" ans tries=0
  while [ "$tries" -lt 9 ]; do
    tries=$((tries+1))
    ans=$(ask "$prompt" "$def")
    case "$ans" in ''|*[!0-9]*) say "端口要是数字 1025-65535。" >&2; continue ;; esac
    if [ "$ans" -lt 1025 ] || [ "$ans" -gt 65535 ]; then say "端口范围 1025-65535。" >&2; continue; fi
    if ext_port_taken "$ans"; then say "端口 $ans 已被占用，换一个。" >&2; continue; fi
    printf '%s' "$ans"
    return 0
  done
  say "多次尝试都没拿到空闲端口，退出。" >&2
  return 1
}

iptables_allow_tcp() { # 检查后加 INPUT 放行 TCP（dry-run 跳过）
  [ "$DRY_RUN" = 1 ] && return 0
  command -v iptables >/dev/null 2>&1 || return 0
  # 必须插到链首：Oracle 默认 INPUT 有 REJECT 规则，-A 追加到它后面永远匹配不到
  while iptables -C INPUT -p tcp --dport "$1" -j ACCEPT 2>/dev/null; do
    iptables -D INPUT -p tcp --dport "$1" -j ACCEPT 2>/dev/null || break
  done
  iptables -I INPUT 1 -p tcp --dport "$1" -j ACCEPT 2>/dev/null || true
  return 0
}
iptables_del_tcp() {
  [ "$DRY_RUN" = 1 ] && return 0
  command -v iptables >/dev/null 2>&1 || return 0
  while iptables -C INPUT -p tcp --dport "$1" -j ACCEPT 2>/dev/null; do
    iptables -D INPUT -p tcp --dport "$1" -j ACCEPT 2>/dev/null || break
  done
  return 0
}
ufw_allow_tcp() {
  [ "$DRY_RUN" = 1 ] && return 0
  ufw_active || return 0
  ufw allow "$1/tcp" >/dev/null || true
}
ufw_del_tcp() {
  [ "$DRY_RUN" = 1 ] && return 0
  ufw_active || return 0
  ufw --force delete allow "$1/tcp" >/dev/null 2>&1 || true
}
ext_firewall_open() { iptables_allow_tcp "$1"; ufw_allow_tcp "$1"; hop_exempt_udp "$1"; }
ext_firewall_close() { iptables_del_tcp "$1"; ufw_del_tcp "$1"; hop_exempt_del_udp "$1"; }

ext_pid_alive() { # ext_pid_alive <pidfile>：pidfile 里的进程还在返回 0
  local pf="$1" pid
  [ -f "$pf" ] || return 1
  pid=$(tr -d ' \n\r' < "$pf" 2>/dev/null || true)
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}
ext_kill_pidfile() { # ext_kill_pidfile <pidfile>：杀掉 pidfile 里的进程并删 pidfile
  local pf="$1" pid
  [ -f "$pf" ] || return 0
  pid=$(tr -d ' \n\r' < "$pf" 2>/dev/null || true)
  [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  sleep 0.5
  [ -n "$pid" ] && kill -9 "$pid" 2>/dev/null || true
  rm -f "$pf"
  return 0
}

# ---- Mieru (mita) 状态 ----
MI_PORT=""; MI_USER=""; MI_PASS=""; MI_BIN=""; MI_SYSTEMD=0; MI_INSTALLED=0
save_mieru_meta() {
  mkdir -p "$EXT_DIR"
  {
    printf 'MI_PORT=%q\n' "$MI_PORT"
    printf 'MI_USER=%q\n' "$MI_USER"
    printf 'MI_PASS=%q\n' "$MI_PASS"
    printf 'MI_BIN=%q\n' "$MI_BIN"
    printf 'MI_SYSTEMD=%q\n' "$MI_SYSTEMD"
    printf 'MI_INSTALLED=%q\n' "$MI_INSTALLED"
  } > "$EXT_DIR/mieru.meta"
  chmod 600 "$EXT_DIR/mieru.meta"
}
load_mieru_meta() {
  MI_PORT=""; MI_USER=""; MI_PASS=""; MI_BIN=""; MI_SYSTEMD=0; MI_INSTALLED=0
  # shellcheck disable=SC1090
  [ -f "$EXT_DIR/mieru.meta" ] && . "$EXT_DIR/mieru.meta"
  return 0
}

ext_mieru_install() { # 装 mita：优先复用已装的，否则按上游 .deb 安装；返回 0 成功
  if command -v mita >/dev/null 2>&1; then
    MI_BIN=$(command -v mita); MI_INSTALLED=0
    if [ -f /lib/systemd/system/mita.service ] || [ -f /usr/lib/systemd/system/mita.service ]; then MI_SYSTEMD=1; else MI_SYSTEMD=0; fi
    say "mita 已安装，复用：$MI_BIN"
    return 0
  fi
  detect_ext_arch
  if [ -z "$ARCH_MITA" ]; then say "这个架构（$(uname -m)）上游没有 mita .deb 包，Mieru 装不了（上游只提供 amd64/arm64 的 .deb）。"; return 1; fi
  if [ "$DRY_RUN" = 1 ]; then
    say "[DRY RUN] 会从 enfein/mieru 最新 release 下载 mita_${ARCH_MITA}.deb 安装"
    MI_BIN="<dry-run>"; MI_SYSTEMD=1; MI_INSTALLED=1
    return 0
  fi
  local deb_url
  deb_url=$(curl -fsSL "https://api.github.com/repos/enfein/mieru/releases/latest" | grep -oE "https://github\.com/enfein/mieru/releases/download/[^\"]*mita_[^\"]*_${ARCH_MITA}\.deb" | head -n 1)
  [ -n "$deb_url" ] || { say "没找到 mita ${ARCH_MITA}.deb，检查 GitHub 访问。"; return 1; }
  mkdir -p /tmp/mieru-deb
  curl -fsSL "$deb_url" -o /tmp/mieru-deb/mita.deb || { say "mita.deb 下载失败。"; return 1; }
  [ -s /tmp/mieru-deb/mita.deb ] || { say "mita.deb 为空。"; return 1; }
  if command -v dpkg >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1; then
    dpkg -i /tmp/mieru-deb/mita.deb >/dev/null 2>&1 || true
    if command -v mita >/dev/null 2>&1; then
      MI_BIN=$(command -v mita); MI_SYSTEMD=1; MI_INSTALLED=1
      rm -rf /tmp/mieru-deb
      return 0
    fi
  fi
  # 无 dpkg/systemd：手动解包取二进制（上游 .deb 内含 /usr/bin/mita）
  if command -v dpkg-deb >/dev/null 2>&1; then
    dpkg-deb -x /tmp/mieru-deb/mita.deb /tmp/mieru-deb/extract >/dev/null 2>&1
  elif command -v ar >/dev/null 2>&1; then
    (cd /tmp/mieru-deb && ar x mita.deb && mkdir -p extract && tar -xf data.tar.* -C extract) >/dev/null 2>&1
  fi
  local mbin
  mbin=$(find /tmp/mieru-deb/extract -type f -name mita 2>/dev/null | head -n 1)
  if [ -n "$mbin" ]; then
    mkdir -p /usr/local/bin
    cp -f "$mbin" /usr/local/bin/mita && chmod +x /usr/local/bin/mita
    MI_BIN=/usr/local/bin/mita; MI_SYSTEMD=0; MI_INSTALLED=1
    rm -rf /tmp/mieru-deb
    return 0
  fi
  rm -rf /tmp/mieru-deb
  say "mita 安装失败。"
  return 1
}

ext_mieru_write_config() { # 写 $EXT_DIR/mieru.json（上游格式：portBindings + users）
  mkdir -p "$EXT_DIR"
  cat > "$EXT_DIR/mieru.json" <<EOF
{
  "portBindings": [
    {
      "port": ${MI_PORT},
      "protocol": "TCP"
    },
    {
      "port": ${MI_PORT},
      "protocol": "UDP"
    }
  ],
  "users": [
    {
      "name": "${MI_USER}",
      "password": "${MI_PASS}"
    }
  ],
  "loggingLevel": "ERROR",
  "mtu": 1400
}
EOF
  chmod 600 "$EXT_DIR/mieru.json"
}

ext_mieru_apply() { # 启动/应用 mita 配置并确认监听；返回 0 成功
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 跳过启动 mita"; return 0; fi
  [ -n "$MI_BIN" ] && [ -x "$MI_BIN" ] || { say "mita 二进制不在：$MI_BIN"; return 1; }
  if [ "$MI_SYSTEMD" = 1 ]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable --now mita >/dev/null 2>&1 || systemctl restart mita >/dev/null 2>&1 || true
  else
    mkdir -p /var/run/mita /etc/mita /var/cache/mita
    if ! ext_pid_alive "$EXT_DIR/mita.pid"; then
      nohup "$MI_BIN" run >"$EXT_DIR/mita.log" 2>&1 &
      printf '%s' "$!" > "$EXT_DIR/mita.pid"
    fi
  fi
  local m_wait=0
  while [ ! -S /var/run/mita/mita.sock ] && [ "$m_wait" -lt 10 ]; do sleep 0.5; m_wait=$((m_wait+1)); done
  [ -S /var/run/mita/mita.sock ] || { say "mita 守护进程没就绪（5 秒内没出现控制 socket）。"; return 1; }
  "$MI_BIN" stop >/dev/null 2>&1 || true
  "$MI_BIN" replace config "$EXT_DIR/mieru.json" >"$EXT_DIR/mita_apply.log" 2>&1 \
    || "$MI_BIN" apply config "$EXT_DIR/mieru.json" >"$EXT_DIR/mita_apply.log" 2>&1 \
    || { say "mita 配置写入失败，见 $EXT_DIR/mita_apply.log"; return 1; }
  "$MI_BIN" start >"$EXT_DIR/mita_start.log" 2>&1 || true
  sleep 1
  if command -v ss >/dev/null 2>&1 && ! port_in_use "$MI_PORT"; then say "mita 端口 $MI_PORT 没监听，见 $EXT_DIR/mita_start.log"; return 1; fi
  return 0
}

deploy_mieru() {
  say_title "========== Mieru (mita) 部署 =========="
  say "注意：Mieru 节点可用于 Mihomo / Clash 与 Alto X（0.9.284+），Surge 不支持。"
  load_state
  local new_port
  new_port=$(ask_ext_port "Mieru 监听端口" "$(rand_port)") || return 0
  MI_PORT="$new_port"
  MI_USER="mieru_$(rand_hex | cut -c1-8)"
  MI_PASS=$(rand_hex)
  ext_mieru_install || return 0
  ext_mieru_write_config
  ext_mieru_apply || { say "Mieru 启动失败，配置已留在 $EXT_DIR/mieru.json。"; return 0; }
  ext_firewall_open "$MI_PORT"
  persist_iptables
  save_mieru_meta
  say ""
  say_title "========== Mieru 部署完成 =========="
  print_mieru
}

print_mieru() {
  load_mieru_meta
  if [ -z "$MI_PORT" ]; then say "这台机器上还没部署 Mieru 节点。"; return 0; fi
  local host host6 status=""
  if [ "$DRY_RUN" = 1 ]; then host="<你的服务器公网 IP>"; else host=$(public_ip); fi
  if [ "$DRY_RUN" = 1 ]; then host6="<你的服务器 IPv6>"; else host6=$(public_ip6); fi
  if [ "$MI_SYSTEMD" = 1 ] && command -v systemctl >/dev/null 2>&1; then
    status=$(systemctl is-active mita.service 2>/dev/null || true)
  elif ext_pid_alive "$EXT_DIR/mita.pid"; then status="active (nohup)"; else status="未运行"; fi
  [ -z "$status" ] && status="未知"
  say ""
  say_title "========== Mieru 节点 =========="
  say "服务状态：$status"
  say "服务器：$host:$MI_PORT（TCP）"
  if [ -n "$host6" ]; then say "服务器 IPv6：[$host6]:$MI_PORT（TCP）"; fi
  say "用户名：$MI_USER"
  say "密码：$MI_PASS"
  say ""
  say "--- Mihomo / Clash YAML（粘进 proxies）---"
  say "  - name: \"Mieru\""
  say "    type: mieru"
  say "    server: $host"
  say "    port: $MI_PORT"
  say "    transport: TCP"
  say "    username: \"$MI_USER\""
  say "    password: \"$MI_PASS\""
  say "    multiplexing: MULTIPLEXING_LOW"
  say "    handshake-mode: HANDSHAKE_STANDARD"
  say ""
  say "Mihomo / Clash 与 Alto X（0.9.284+）可用；Surge 不支持 Mieru。"
  return 0
}

mod_mieru_port() {
  load_mieru_meta
  if [ -z "$MI_PORT" ]; then say "还没部署 Mieru 节点。"; return 0; fi
  if [ ! -x "${MI_BIN:-}" ]; then ext_mieru_install || return 0; fi
  local old="$MI_PORT" new=""
  new=$(ask_ext_port "新 Mieru 端口" "$MI_PORT") || return 0
  [ "$new" = "$old" ] && { say "没变。"; return 0; }
  MI_PORT="$new"
  ext_mieru_write_config
  if [ "$DRY_RUN" = 0 ]; then
    ext_mieru_apply || say "端口改了但 mita 启动失败，配置已更新。"
    ext_firewall_close "$old"; ext_firewall_open "$MI_PORT"
    persist_iptables
  fi
  save_mieru_meta
  say "Mieru 端口已改成 $new。"
  print_mieru
}

mod_mieru_pass() {
  load_mieru_meta
  if [ -z "$MI_PORT" ]; then say "还没部署 Mieru 节点。"; return 0; fi
  if [ ! -x "${MI_BIN:-}" ]; then ext_mieru_install || return 0; fi
  local new_pass
  new_pass=$(ask "新 Mieru 密码（留空自动生成）" "")
  [ -z "$new_pass" ] && new_pass=$(rand_hex)
  MI_PASS="$new_pass"
  ext_mieru_write_config
  if [ "$DRY_RUN" = 0 ]; then
    # 只改用户：上游支持 mita reload，不打断已有连接；reload 不行再停启
    if ! "$MI_BIN" replace config "$EXT_DIR/mieru.json" >"$EXT_DIR/mita_apply.log" 2>&1 \
      && ! "$MI_BIN" apply config "$EXT_DIR/mieru.json" >"$EXT_DIR/mita_apply.log" 2>&1; then
      say "mita 配置写入失败，见 $EXT_DIR/mita_apply.log"
    elif ! "$MI_BIN" reload >/dev/null 2>&1; then
      "$MI_BIN" stop >/dev/null 2>&1 || true
      "$MI_BIN" start >/dev/null 2>&1 || say "mita 重启失败，请手动检查。"
    fi
  fi
  save_mieru_meta
  say "Mieru 密码已更新。"
  print_mieru
}

uninstall_mieru() {
  load_mieru_meta
  if [ -z "$MI_PORT" ] && [ ! -f "$EXT_DIR/mieru.json" ]; then say "这台机器上没部署 Mieru 节点。"; return 0; fi
  local ans
  say "要卸载 Mieru 节点吗？这会停掉 mita、删掉配置和凭据（HY2 和其他扩展节点不受影响）。"
  ans=$(ask "输入 yes 确认卸载" "")
  [ "$ans" = "yes" ] || { say "取消了。"; return 0; }
  if [ "$DRY_RUN" = 0 ]; then
    if [ "$MI_SYSTEMD" = 1 ]; then
      systemctl stop mita >/dev/null 2>&1 || true
      systemctl disable mita >/dev/null 2>&1 || true
      if [ "$MI_INSTALLED" = 1 ] && command -v dpkg >/dev/null 2>&1 && dpkg -s mita >/dev/null 2>&1; then
        dpkg -r mita >/dev/null 2>&1 || true
      fi
    else
      [ -n "$MI_BIN" ] && [ -x "$MI_BIN" ] && "$MI_BIN" stop >/dev/null 2>&1 || true
      ext_kill_pidfile "$EXT_DIR/mita.pid"
      [ "$MI_INSTALLED" = 1 ] && [ "$MI_BIN" = "/usr/local/bin/mita" ] && rm -f /usr/local/bin/mita
    fi
    rm -rf /etc/mita /var/run/mita /var/cache/mita
    [ -n "$MI_PORT" ] && ext_firewall_close "$MI_PORT"
    persist_iptables
  fi
  rm -f "$EXT_DIR/mieru.meta" "$EXT_DIR/mieru.json" "$EXT_DIR/mita.pid" "$EXT_DIR/mita.log" "$EXT_DIR/mita_apply.log" "$EXT_DIR/mita_start.log"
  say "Mieru 节点已卸载。"
}

menu_mieru() {
  local choice=""
  while true; do
    load_mieru_meta
    say ""
    say_title "========== Mieru 管理 =========="
    if [ -n "$MI_PORT" ]; then say "当前 Mieru：$MI_PORT 端口，用户 $MI_USER"; else say "还没部署 Mieru 节点。"; fi
    say "  1) 查看 Mieru 节点"
    say "  2) 部署 / 重新部署"
    say "  3) 修改端口"
    say "  4) 修改密码"
    say "  5) 卸载"
    say_exit "  0) 返回"
    say_exit " 88) 完全退出"
    read -r -p "$(prompt_c "选个操作 [0-5, 88]: ")" choice || break
    nav_88 "$choice"
    case "$choice" in
      1) print_mieru ;;
      2) deploy_mieru ;;
      3) mod_mieru_port ;;
      4) mod_mieru_pass ;;
      5) uninstall_mieru ;;
      0) break ;;
      *) say "没这个选项，选 0-5 或 88。" ;;
    esac
  done
}

# ---- Sudoku 状态 ----
SU_PORT=""; SU_SERVER_KEY=""; SU_CLIENT_KEY=""; SU_AEAD="aes-128-gcm"; SU_PAD_MIN=10; SU_PAD_MAX=30
save_sudoku_meta() {
  mkdir -p "$EXT_DIR"
  {
    printf 'SU_PORT=%q\n' "$SU_PORT"
    printf 'SU_SERVER_KEY=%q\n' "$SU_SERVER_KEY"
    printf 'SU_CLIENT_KEY=%q\n' "$SU_CLIENT_KEY"
    printf 'SU_AEAD=%q\n' "$SU_AEAD"
    printf 'SU_PAD_MIN=%q\n' "$SU_PAD_MIN"
    printf 'SU_PAD_MAX=%q\n' "$SU_PAD_MAX"
  } > "$EXT_DIR/sudoku.meta"
  chmod 600 "$EXT_DIR/sudoku.meta"
}
load_sudoku_meta() {
  SU_PORT=""; SU_SERVER_KEY=""; SU_CLIENT_KEY=""; SU_AEAD="aes-128-gcm"; SU_PAD_MIN=10; SU_PAD_MAX=30
  # shellcheck disable=SC1090
  [ -f "$EXT_DIR/sudoku.meta" ] && . "$EXT_DIR/sudoku.meta"
  return 0
}

sudoku_parse_keygen() { # 从 sudoku -keygen 的输出读入，输出 "<服务端 key> <客户端 key>"；失败返回 1
  local out client_key server_key
  out=$(cat)
  client_key=$(printf '%s' "$out" | grep -oE 'Available Private Key: *[0-9a-fA-F]+' | grep -oE '[0-9a-fA-F]{64,}' | head -n 1)
  server_key=$(printf '%s' "$out" | grep -oE 'Master Public Key: *[0-9a-fA-F]+' | grep -oE '[0-9a-fA-F]{64,}' | head -n 1)
  [ -n "$client_key" ] && [ -n "$server_key" ] || return 1
  printf '%s %s' "$server_key" "$client_key"
}

ext_sudoku_install() { # 下载 sudoku 二进制到 /usr/local/bin/sudoku；复用已有的
  if [ -x /usr/local/bin/sudoku ]; then say "sudoku 已安装，复用：/usr/local/bin/sudoku"; return 0; fi
  detect_ext_arch
  if [ -z "$ARCH_SUDOKU" ]; then say "这个架构（$(uname -m)）上游没有 sudoku 发布包，Sudoku 装不了（上游只提供 linux-amd64/arm64 的 tar.gz）。"; return 1; fi
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 会从 SUDOKU-ASCII/sudoku 最新 release 下载 sudoku-${ARCH_SUDOKU}.tar.gz"; return 0; fi
  local asset_url
  asset_url=$(curl -fsSL "https://api.github.com/repos/SUDOKU-ASCII/sudoku/releases/latest" | grep -oE "https://github\.com/SUDOKU-ASCII/sudoku/releases/download/[^\"]*${ARCH_SUDOKU}[^\"]*\.tar\.gz" | head -n 1)
  [ -n "$asset_url" ] || { say "没找到 sudoku ${ARCH_SUDOKU}.tar.gz，检查 GitHub 访问。"; return 1; }
  mkdir -p /tmp/sudoku-dl
  curl -fsSL "$asset_url" -o /tmp/sudoku-dl/sudoku.tar.gz || { say "sudoku 下载失败。"; return 1; }
  [ -s /tmp/sudoku-dl/sudoku.tar.gz ] && tar -tzf /tmp/sudoku-dl/sudoku.tar.gz >/dev/null 2>&1 || { say "sudoku 包损坏。"; return 1; }
  mkdir -p /tmp/sudoku-dl/x
  tar -xzf /tmp/sudoku-dl/sudoku.tar.gz -C /tmp/sudoku-dl/x >/dev/null 2>&1
  local sbin
  sbin=$(find /tmp/sudoku-dl/x -type f -name "sudoku" 2>/dev/null | head -n 1)
  [ -n "$sbin" ] || { say "sudoku 包里没找到二进制。"; return 1; }
  cp -f "$sbin" /usr/local/bin/sudoku && chmod +x /usr/local/bin/sudoku
  rm -rf /tmp/sudoku-dl
  return 0
}

ext_sudoku_write_config() { # 写 $EXT_DIR/sudoku.json（以上游 sample 为准）
  mkdir -p "$EXT_DIR"
  cat > "$EXT_DIR/sudoku.json" <<EOF
{
  "mode": "server",
  "transport": "tcp",
  "local_port": ${SU_PORT},
  "fallback_address": "127.0.0.1:80",
  "key": "${SU_SERVER_KEY}",
  "aead": "${SU_AEAD}",
  "suspicious_action": "fallback",
  "padding_min": ${SU_PAD_MIN},
  "padding_max": ${SU_PAD_MAX},
  "ascii": "prefer_entropy",
  "enable_pure_downlink": true,
  "multiplex": "off",
  "httpmask": { "disable": false, "mode": "auto", "tls": false, "host": "", "path_root": "" },
  "reverse": { "listen": "" }
}
EOF
  chmod 600 "$EXT_DIR/sudoku.json"
}

ext_sudoku_start() { # 启动 sudoku 并确认存活/监听；返回 0 成功
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 跳过启动 sudoku"; return 0; fi
  [ -x /usr/local/bin/sudoku ] || { say "sudoku 二进制不在。"; return 1; }
  ext_kill_pidfile "$EXT_DIR/sudoku.pid"
  nohup /usr/local/bin/sudoku -c "$EXT_DIR/sudoku.json" >"$EXT_DIR/sudoku.log" 2>&1 &
  printf '%s' "$!" > "$EXT_DIR/sudoku.pid"
  sleep 1
  ext_pid_alive "$EXT_DIR/sudoku.pid" || { say "sudoku 启动失败，见 $EXT_DIR/sudoku.log"; return 1; }
  if command -v ss >/dev/null 2>&1 && ! port_in_use "$SU_PORT"; then say "sudoku 进程在，但端口 $SU_PORT 没监听，见 $EXT_DIR/sudoku.log"; return 1; fi
  return 0
}

deploy_sudoku() {
  say_title "========== Sudoku 部署 =========="
  say "注意：Sudoku 节点只能用于 Mihomo / Clash 客户端，Alto X 和 Surge 不支持。"
  say "注意：Sudoku 的 key 必须由 sudoku -keygen 生成（上游要求），不是随机字符串。"
  load_state
  local new_port
  new_port=$(ask_ext_port "Sudoku 监听端口" "$(rand_port)") || return 0
  SU_PORT="$new_port"
  SU_AEAD="aes-128-gcm"; SU_PAD_MIN=10; SU_PAD_MAX=30
  ext_sudoku_install || return 0
  if [ "$DRY_RUN" = 1 ]; then
    SU_SERVER_KEY="DRY-RUN-PLACEHOLDER"; SU_CLIENT_KEY="DRY-RUN-PLACEHOLDER"
    say "[DRY RUN] 跳过 sudoku -keygen，key 写占位符；真部署时由 -keygen 生成。"
  else
    local keys
    keys=$("/usr/local/bin/sudoku" -keygen 2>&1 | sudoku_parse_keygen) || { say "sudoku -keygen 没给出可用 key，停止。"; return 0; }
    SU_SERVER_KEY=${keys%% *}; SU_CLIENT_KEY=${keys##* }
  fi
  ext_sudoku_write_config
  ext_sudoku_start || { say "Sudoku 启动失败，配置已留在 $EXT_DIR/sudoku.json。"; return 0; }
  ext_firewall_open "$SU_PORT"
  persist_iptables
  save_sudoku_meta
  say ""
  say_title "========== Sudoku 部署完成 =========="
  print_sudoku
}

print_sudoku() {
  load_sudoku_meta
  if [ -z "$SU_PORT" ]; then say "这台机器上还没部署 Sudoku 节点。"; return 0; fi
  local host host6 status=""
  if [ "$DRY_RUN" = 1 ]; then host="<你的服务器公网 IP>"; else host=$(public_ip); fi
  if [ "$DRY_RUN" = 1 ]; then host6="<你的服务器 IPv6>"; else host6=$(public_ip6); fi
  if ext_pid_alive "$EXT_DIR/sudoku.pid"; then status="运行中"; else status="未运行"; fi
  say ""
  say_title "========== Sudoku 节点 =========="
  say "服务状态：$status"
  say "服务器：$host:$SU_PORT（TCP）"
  if [ -n "$host6" ]; then say "服务器 IPv6：[$host6]:$SU_PORT（TCP）"; fi
  say "客户端 key（Available Private Key）：$SU_CLIENT_KEY"
  say "加密：$SU_AEAD，padding $SU_PAD_MIN-$SU_PAD_MAX"
  say ""
  say "--- Mihomo / Clash YAML（粘进 proxies）---"
  say "  - name: \"Sudoku\""
  say "    type: sudoku"
  say "    server: $host"
  say "    port: $SU_PORT"
  say "    key: \"$SU_CLIENT_KEY\""
  say "    aead-method: $SU_AEAD"
  say "    padding-min: $SU_PAD_MIN"
  say "    padding-max: $SU_PAD_MAX"
  say ""
  say "仅 Mihomo / Clash 可用；Alto X 和 Surge 不支持 Sudoku。"
  say "服务端 key（Master Public Key）只存配置里，客户端用上面那个 key。"
  return 0
}

mod_sudoku_port() {
  load_sudoku_meta
  if [ -z "$SU_PORT" ]; then say "还没部署 Sudoku 节点。"; return 0; fi
  local old="$SU_PORT" new=""
  new=$(ask_ext_port "新 Sudoku 端口" "$SU_PORT") || return 0
  [ "$new" = "$old" ] && { say "没变。"; return 0; }
  SU_PORT="$new"
  ext_sudoku_write_config
  if [ "$DRY_RUN" = 0 ]; then
    ext_sudoku_start || say "端口改了但 sudoku 启动失败，配置已更新。"
    ext_firewall_close "$old"; ext_firewall_open "$SU_PORT"
    persist_iptables
  fi
  save_sudoku_meta
  say "Sudoku 端口已改成 $new。"
  print_sudoku
}

mod_sudoku_key() { # 重新生成 keypair（服务端 key + 客户端 key 一起换）
  load_sudoku_meta
  if [ -z "$SU_PORT" ]; then say "还没部署 Sudoku 节点。"; return 0; fi
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 跳过 sudoku -keygen（真部署时重新生成一对 key）。"; return 0; fi
  [ -x /usr/local/bin/sudoku ] || { say "sudoku 二进制不在，先重新部署。"; return 0; }
  local keys
  keys=$("/usr/local/bin/sudoku" -keygen 2>&1 | sudoku_parse_keygen) || { say "sudoku -keygen 没给出可用 key，没改。"; return 0; }
  SU_SERVER_KEY=${keys%% *}; SU_CLIENT_KEY=${keys##* }
  ext_sudoku_write_config
  ext_sudoku_start || say "key 换了但 sudoku 启动失败，配置已更新。"
  save_sudoku_meta
  say "Sudoku key 已重新生成（服务端和客户端的 key 都换了，客户端要更新）。"
  print_sudoku
}

uninstall_sudoku() {
  load_sudoku_meta
  if [ -z "$SU_PORT" ] && [ ! -f "$EXT_DIR/sudoku.json" ]; then say "这台机器上没部署 Sudoku 节点。"; return 0; fi
  local ans
  say "要卸载 Sudoku 节点吗？这会停掉 sudoku、删掉配置和 key（HY2 和其他扩展节点不受影响）。"
  ans=$(ask "输入 yes 确认卸载" "")
  [ "$ans" = "yes" ] || { say "取消了。"; return 0; }
  if [ "$DRY_RUN" = 0 ]; then
    ext_kill_pidfile "$EXT_DIR/sudoku.pid"
    rm -f /usr/local/bin/sudoku
    [ -n "$SU_PORT" ] && ext_firewall_close "$SU_PORT"
    persist_iptables
  fi
  rm -f "$EXT_DIR/sudoku.meta" "$EXT_DIR/sudoku.json" "$EXT_DIR/sudoku.pid" "$EXT_DIR/sudoku.log"
  say "Sudoku 节点已卸载。"
}

menu_sudoku() {
  local choice=""
  while true; do
    load_sudoku_meta
    say ""
    say_title "========== Sudoku 管理 =========="
    if [ -n "$SU_PORT" ]; then say "当前 Sudoku：$SU_PORT 端口"; else say "还没部署 Sudoku 节点。"; fi
    say "  1) 查看 Sudoku 节点"
    say "  2) 部署 / 重新部署"
    say "  3) 修改端口"
    say "  4) 重新生成 key"
    say "  5) 卸载"
    say_exit "  0) 返回"
    say_exit " 88) 完全退出"
    read -r -p "$(prompt_c "选个操作 [0-5, 88]: ")" choice || break
    nav_88 "$choice"
    case "$choice" in
      1) print_sudoku ;;
      2) deploy_sudoku ;;
      3) mod_sudoku_port ;;
      4) mod_sudoku_key ;;
      5) uninstall_sudoku ;;
      0) break ;;
      *) say "没这个选项，选 0-5 或 88。" ;;
    esac
  done
}

# ---- Snell v4 状态 ----
SN_PORT=""; SN_PSK=""
save_snell_meta() {
  mkdir -p "$EXT_DIR"
  {
    printf 'SN_PORT=%q\n' "$SN_PORT"
    printf 'SN_PSK=%q\n' "$SN_PSK"
  } > "$EXT_DIR/snell.meta"
  chmod 600 "$EXT_DIR/snell.meta"
}
load_snell_meta() {
  SN_PORT=""; SN_PSK=""
  # shellcheck disable=SC1090
  [ -f "$EXT_DIR/snell.meta" ] && . "$EXT_DIR/snell.meta"
  return 0
}

ext_snell_install() { # 下载官方 snell-server v4.1.1 到 /usr/local/bin/snell-server
  if [ -x /usr/local/bin/snell-server ]; then say "snell-server 已安装，复用：/usr/local/bin/snell-server"; return 0; fi
  detect_ext_arch
  if [ -z "$ARCH_SNELL" ]; then say "这个架构（$(uname -m)）官方没有 snell-server 包，Snell 装不了。"; return 1; fi
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 会从 dl.nssurge.com 下载 snell-server-v4.1.1-${ARCH_SNELL}.zip"; return 0; fi
  command -v unzip >/dev/null 2>&1 || { say "缺 unzip，先装：apt-get install -y unzip"; return 1; }
  mkdir -p /tmp/snell-dl
  curl -fsSL "https://dl.nssurge.com/snell/snell-server-v4.1.1-${ARCH_SNELL}.zip" -o /tmp/snell-dl/snell.zip || { say "snell-server 下载失败。"; return 1; }
  [ -s /tmp/snell-dl/snell.zip ] && unzip -t /tmp/snell-dl/snell.zip >/dev/null 2>&1 || { say "snell-server 包损坏。"; return 1; }
  mkdir -p /tmp/snell-dl/x
  unzip -oq /tmp/snell-dl/snell.zip -d /tmp/snell-dl/x >/dev/null 2>&1
  [ -f /tmp/snell-dl/x/snell-server ] || { say "snell-server 包里没找到二进制。"; return 1; }
  cp -f /tmp/snell-dl/x/snell-server /usr/local/bin/snell-server && chmod +x /usr/local/bin/snell-server
  rm -rf /tmp/snell-dl
  return 0
}

ext_snell_write_config() { # 写 $EXT_DIR/snell.conf（Surge 官方格式）
  mkdir -p "$EXT_DIR"
  cat > "$EXT_DIR/snell.conf" <<EOF
[snell-server]
listen = ::0:${SN_PORT}
psk = ${SN_PSK}
ipv6 = true
obfs = off
EOF
  chmod 600 "$EXT_DIR/snell.conf"
}

ext_snell_start() { # 启动 snell-server 并确认存活/监听；返回 0 成功
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 跳过启动 snell-server"; return 0; fi
  [ -x /usr/local/bin/snell-server ] || { say "snell-server 二进制不在。"; return 1; }
  ext_kill_pidfile "$EXT_DIR/snell.pid"
  nohup /usr/local/bin/snell-server -c "$EXT_DIR/snell.conf" >"$EXT_DIR/snell.log" 2>&1 &
  printf '%s' "$!" > "$EXT_DIR/snell.pid"
  sleep 1
  if ! ext_pid_alive "$EXT_DIR/snell.pid"; then
    # 可能是本机没有 IPv6，退回 0.0.0.0 再试一次（跟 suoha 同款处理）
    sed -i "s|::0|0.0.0.0|g" "$EXT_DIR/snell.conf"
    nohup /usr/local/bin/snell-server -c "$EXT_DIR/snell.conf" >"$EXT_DIR/snell.log" 2>&1 &
    printf '%s' "$!" > "$EXT_DIR/snell.pid"
    sleep 1
  fi
  ext_pid_alive "$EXT_DIR/snell.pid" || { say "snell-server 启动失败，见 $EXT_DIR/snell.log"; return 1; }
  if command -v ss >/dev/null 2>&1 && ! port_in_use "$SN_PORT"; then say "snell-server 进程在，但端口 $SN_PORT 没监听，见 $EXT_DIR/snell.log"; return 1; fi
  return 0
}

deploy_snell() {
  say_title "========== Snell v4 部署 =========="
  say "Snell 节点 Alto X 和 Surge 都能用。"
  load_state
  local new_port
  new_port=$(ask_ext_port "Snell 监听端口" "$(rand_port)") || return 0
  SN_PORT="$new_port"
  SN_PSK=$(openssl rand -base64 24 | tr -dc 'a-zA-Z0-9' | head -c 24)
  ext_snell_install || return 0
  ext_snell_write_config
  ext_snell_start || { say "Snell 启动失败，配置已留在 $EXT_DIR/snell.conf。"; return 0; }
  ext_firewall_open "$SN_PORT"
  persist_iptables
  save_snell_meta
  say ""
  say_title "========== Snell 部署完成 =========="
  print_snell
}

print_snell() {
  load_snell_meta
  if [ -z "$SN_PORT" ]; then say "这台机器上还没部署 Snell 节点。"; return 0; fi
  local host host6 status=""
  if [ "$DRY_RUN" = 1 ]; then host="<你的服务器公网 IP>"; else host=$(public_ip); fi
  if [ "$DRY_RUN" = 1 ]; then host6="<你的服务器 IPv6>"; else host6=$(public_ip6); fi
  if ext_pid_alive "$EXT_DIR/snell.pid"; then status="运行中"; else status="未运行"; fi
  say ""
  say_title "========== Snell 节点 =========="
  say "服务状态：$status"
  say "服务器：$host:$SN_PORT（TCP，双栈监听）"
  if [ -n "$host6" ]; then say "服务器 IPv6：[$host6]:$SN_PORT（TCP，双栈监听）"; fi
  say "PSK：$SN_PSK"
  say ""
  say "--- Surge / Alto X 节点行（直接粘进 [Proxy]）---"
  say "Snell = snell, $host, $SN_PORT, psk=$SN_PSK, version=4, reuse=true, tfo=true"
  say ""
  say "--- Mihomo / Clash YAML（粘进 proxies）---"
  say "  - name: \"Snell\""
  say "    type: snell"
  say "    server: $host"
  say "    port: $SN_PORT"
  say "    psk: \"$SN_PSK\""
  say "    version: 4"
  say "    udp: true"
  say "    tfo: true"
  say ""
  say "Snell v4，Alto X 和 Surge 都能用。"
  return 0
}

mod_snell_port() {
  load_snell_meta
  if [ -z "$SN_PORT" ]; then say "还没部署 Snell 节点。"; return 0; fi
  local old="$SN_PORT" new=""
  new=$(ask_ext_port "新 Snell 端口" "$SN_PORT") || return 0
  [ "$new" = "$old" ] && { say "没变。"; return 0; }
  SN_PORT="$new"
  ext_snell_write_config
  if [ "$DRY_RUN" = 0 ]; then
    ext_snell_start || say "端口改了但 snell-server 启动失败，配置已更新。"
    ext_firewall_close "$old"; ext_firewall_open "$SN_PORT"
    persist_iptables
  fi
  save_snell_meta
  say "Snell 端口已改成 $new。"
  print_snell
}

mod_snell_psk() {
  load_snell_meta
  if [ -z "$SN_PORT" ]; then say "还没部署 Snell 节点。"; return 0; fi
  local new_psk
  new_psk=$(ask "新 Snell PSK（留空自动生成）" "")
  [ -z "$new_psk" ] && new_psk=$(openssl rand -base64 24 | tr -dc 'a-zA-Z0-9' | head -c 24)
  SN_PSK="$new_psk"
  ext_snell_write_config
  if [ "$DRY_RUN" = 0 ]; then
    ext_snell_start || say "PSK 换了但 snell-server 启动失败，配置已更新。"
  fi
  save_snell_meta
  say "Snell PSK 已更新。"
  print_snell
}

uninstall_snell() {
  load_snell_meta
  if [ -z "$SN_PORT" ] && [ ! -f "$EXT_DIR/snell.conf" ]; then say "这台机器上没部署 Snell 节点。"; return 0; fi
  local ans
  say "要卸载 Snell 节点吗？这会停掉 snell-server、删掉配置和 PSK（HY2 和其他扩展节点不受影响）。"
  ans=$(ask "输入 yes 确认卸载" "")
  [ "$ans" = "yes" ] || { say "取消了。"; return 0; }
  if [ "$DRY_RUN" = 0 ]; then
    ext_kill_pidfile "$EXT_DIR/snell.pid"
    rm -f /usr/local/bin/snell-server
    [ -n "$SN_PORT" ] && ext_firewall_close "$SN_PORT"
    persist_iptables
  fi
  rm -f "$EXT_DIR/snell.meta" "$EXT_DIR/snell.conf" "$EXT_DIR/snell.pid" "$EXT_DIR/snell.log"
  say "Snell 节点已卸载。"
}

menu_snell() {
  local choice=""
  while true; do
    load_snell_meta
    say ""
    say_title "========== Snell 管理 =========="
    if [ -n "$SN_PORT" ]; then say "当前 Snell：$SN_PORT 端口"; else say "还没部署 Snell 节点。"; fi
    say "  1) 查看 Snell 节点"
    say "  2) 部署 / 重新部署"
    say "  3) 修改端口"
    say "  4) 修改 PSK"
    say "  5) 卸载"
    say_exit "  0) 返回"
    say_exit " 88) 完全退出"
    read -r -p "$(prompt_c "选个操作 [0-5, 88]: ")" choice || break
    nav_88 "$choice"
    case "$choice" in
      1) print_snell ;;
      2) deploy_snell ;;
      3) mod_snell_port ;;
      4) mod_snell_psk ;;
      5) uninstall_snell ;;
      0) break ;;
      *) say "没这个选项，选 0-5 或 88。" ;;
    esac
  done
}


# ---- Reality (VLESS+Vision, sing-box) 状态 ----
RL_PORT=""; RL_UUID=""; RL_PRIV=""; RL_PUB=""; RL_SID=""; RL_DEST=""; RL_SNI=""
save_reality_meta() {
  mkdir -p "$EXT_DIR"
  {
    printf 'RL_PORT=%q\n' "$RL_PORT"
    printf 'RL_UUID=%q\n' "$RL_UUID"
    printf 'RL_PRIV=%q\n' "$RL_PRIV"
    printf 'RL_PUB=%q\n' "$RL_PUB"
    printf 'RL_SID=%q\n' "$RL_SID"
    printf 'RL_DEST=%q\n' "$RL_DEST"
    printf 'RL_SNI=%q\n' "$RL_SNI"
  } > "$EXT_DIR/reality.meta"
  chmod 600 "$EXT_DIR/reality.meta"
}
load_reality_meta() {
  RL_PORT=""; RL_UUID=""; RL_PRIV=""; RL_PUB=""; RL_SID=""; RL_DEST=""; RL_SNI=""
  # shellcheck disable=SC1090
  [ -f "$EXT_DIR/reality.meta" ] && . "$EXT_DIR/reality.meta"
  return 0
}

ask_reality_port() { # 同 ask_ext_port，但允许 443 等特权端口（root 跑，Reality 惯例 443）
  local def="$1" ans tries=0
  while [ "$tries" -lt 9 ]; do
    tries=$((tries+1))
    ans=$(ask "Reality 监听端口" "$def")
    case "$ans" in ''|*[!0-9]*) say "端口要是数字 1-65535。" >&2; continue ;; esac
    if [ "$ans" -lt 1 ] || [ "$ans" -gt 65535 ]; then say "端口范围 1-65535。" >&2; continue; fi
    load_reality_meta
    if [ "$ans" != "$RL_PORT" ] && ext_port_taken "$ans"; then say "端口 $ans 已被占用，换一个。" >&2; continue; fi
    printf '%s' "$ans"
    return 0
  done
  say "多次尝试都没拿到空闲端口，退出。" >&2
  return 1
}

ext_reality_install() { # 下载 sing-box 到 /usr/local/bin/sing-box；复用已有的
  if [ -x /usr/local/bin/sing-box ]; then say "sing-box 已安装，复用：/usr/local/bin/sing-box"; return 0; fi
  local arch=""
  case "$(uname -m)" in
    x86_64|amd64) arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    armv7l) arch=armv7 ;;
  esac
  if [ -z "$arch" ]; then say "这个架构（$(uname -m)）上游没有 sing-box 发布包，Reality 装不了。"; return 1; fi
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 会从 SagerNet/sing-box 最新 release 下载 linux-${arch} 包"; return 0; fi
  local asset_url
  asset_url=$(curl -fsSL "https://api.github.com/repos/SagerNet/sing-box/releases/latest" | grep -oE "https://github\\.com/SagerNet/sing-box/releases/download/[^\\\"]*linux-${arch}\\.tar\\.gz" | head -n 1)
  [ -n "$asset_url" ] || { say "没找到 sing-box linux-${arch} 包，检查 GitHub 访问。"; return 1; }
  mkdir -p /tmp/singbox-dl
  curl -fsSL "$asset_url" -o /tmp/singbox-dl/sing-box.tar.gz || { say "sing-box 下载失败。"; return 1; }
  [ -s /tmp/singbox-dl/sing-box.tar.gz ] && tar -tzf /tmp/singbox-dl/sing-box.tar.gz >/dev/null 2>&1 || { say "sing-box 包损坏。"; return 1; }
  mkdir -p /tmp/singbox-dl/x
  tar -xzf /tmp/singbox-dl/sing-box.tar.gz -C /tmp/singbox-dl/x >/dev/null 2>&1
  local sbin
  sbin=$(find /tmp/singbox-dl/x -type f -name "sing-box" 2>/dev/null | head -n 1)
  [ -n "$sbin" ] || { say "sing-box 包里没找到二进制。"; return 1; }
  cp -f "$sbin" /usr/local/bin/sing-box && chmod +x /usr/local/bin/sing-box
  rm -rf /tmp/singbox-dl
  return 0
}

reality_gen_creds() { # 生成 UUID + X25519 密钥对 + shortId 填进 RL_*；失败返回 1
  if [ "$DRY_RUN" = 1 ]; then
    RL_UUID="00000000-0000-4000-8000-000000000000"
    RL_PRIV="DRY-RUN-PLACEHOLDER"; RL_PUB="DRY-RUN-PLACEHOLDER"; RL_SID="0123456789abcdef"
    say "[DRY RUN] 跳过 sing-box generate，凭据写占位符；真部署时由 sing-box 生成。"
    return 0
  fi
  [ -x /usr/local/bin/sing-box ] || { say "sing-box 二进制不在。"; return 1; }
  RL_UUID=$(/usr/local/bin/sing-box generate uuid) || return 1
  local kp
  kp=$(/usr/local/bin/sing-box generate reality-keypair) || return 1
  RL_PRIV=$(printf '%s\n' "$kp" | sed -n 's/^[Pp]rivate[Kk]ey:[[:space:]]*//p' | head -n 1)
  RL_PUB=$(printf '%s\n' "$kp" | sed -n 's/^[Pp]ublic[Kk]ey:[[:space:]]*//p' | head -n 1)
  [ -n "$RL_UUID" ] && [ -n "$RL_PRIV" ] && [ -n "$RL_PUB" ] || { say "sing-box generate 没给出可用凭据。"; return 1; }
  RL_SID=$(openssl rand -hex 8)
  return 0
}

ext_reality_write_config() { # 写 $EXT_DIR/reality.json（sing-box 格式）
  mkdir -p "$EXT_DIR"
  local dest_host="${RL_DEST%:*}" dest_port="${RL_DEST##*:}"
  cat > "$EXT_DIR/reality.json" <<EOF
{
  "log": { "level": "info", "timestamp": true },
  "inbounds": [
    {
      "type": "vless",
      "tag": "vless-reality-in",
      "listen": "::",
      "listen_port": ${RL_PORT},
      "users": [
        { "name": "reality", "uuid": "${RL_UUID}", "flow": "xtls-rprx-vision" }
      ],
      "tls": {
        "enabled": true,
        "server_name": "${RL_SNI}",
        "reality": {
          "enabled": true,
          "handshake": { "server": "${dest_host}", "server_port": ${dest_port} },
          "private_key": "${RL_PRIV}",
          "short_id": ["${RL_SID}"]
        }
      }
    }
  ],
  "outbounds": [
    { "type": "direct", "tag": "direct" }
  ],
  "route": { "final": "direct" }
}
EOF
  chmod 600 "$EXT_DIR/reality.json"
}

reality_systemd() { command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; }

ext_reality_write_unit() {
  cat > /etc/systemd/system/hy2-reality.service <<EOF
[Unit]
Description=sing-box VLESS Reality (deploy-hy2)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/sing-box run -c ${EXT_DIR}/reality.json
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload >/dev/null 2>&1 || true
}

ext_reality_start() { # 启动 Reality 服务并确认监听；返回 0 成功
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 跳过启动 sing-box（真部署写 hy2-reality systemd 服务并启动）"; return 0; fi
  [ -x /usr/local/bin/sing-box ] || { say "sing-box 二进制不在。"; return 1; }
  /usr/local/bin/sing-box check -c "$EXT_DIR/reality.json" >/dev/null 2>&1 \
    || { say "reality.json 没通过 sing-box check，见 $EXT_DIR/reality.json"; return 1; }
  if reality_systemd; then
    ext_reality_write_unit
    systemctl enable hy2-reality >/dev/null 2>&1 || true
    systemctl restart hy2-reality || { say "hy2-reality 服务启动失败，journalctl -u hy2-reality 看日志。"; return 1; }
  else
    ext_kill_pidfile "$EXT_DIR/reality.pid"
    nohup /usr/local/bin/sing-box run -c "$EXT_DIR/reality.json" >"$EXT_DIR/reality.log" 2>&1 &
    printf '%s' "$!" > "$EXT_DIR/reality.pid"
  fi
  sleep 1
  reality_running || { say "sing-box 启动后没在跑，见日志。"; return 1; }
  if command -v ss >/dev/null 2>&1 && ! port_in_use "$RL_PORT"; then say "sing-box 在跑，但端口 $RL_PORT 没监听。"; return 1; fi
  return 0
}

reality_running() {
  if [ "$DRY_RUN" = 0 ] && reality_systemd; then
    systemctl is-active --quiet hy2-reality 2>/dev/null && return 0
  fi
  ext_pid_alive "$EXT_DIR/reality.pid"
}

deploy_reality() {
  say_title "========== Reality (VLESS+Vision) 部署 =========="
  say "Reality 节点 Surge / QX / Alto X（开发中）可用；服务端 sing-box。"
  load_state
  local new_port dest
  new_port=$(ask_reality_port "443") || return 0
  dest=$(ask "伪装目标 dest（host:port，SNI 取 host）" "www.microsoft.com:443")
  case "$dest" in
    *[!A-Za-z0-9.:-]*|*:*:*|*:|.*) say "dest 格式不对，要 host:port（如 www.microsoft.com:443）。"; return 0 ;;
    *:[0-9]*) ;;
    *) dest="${dest}:443" ;;
  esac
  RL_PORT="$new_port"; RL_DEST="$dest"; RL_SNI="${dest%:*}"
  ext_reality_install || return 0
  reality_gen_creds || return 0
  ext_reality_write_config
  ext_reality_start || { say "Reality 启动失败，配置已留在 $EXT_DIR/reality.json。"; return 0; }
  ext_firewall_open "$RL_PORT"
  persist_iptables
  save_reality_meta
  say ""
  say_title "========== Reality 部署完成 =========="
  say "注意：脚本只开了本机 iptables/ufw。云厂商安全组/VCN 入站规则脚本改不了，"
  say "必须在云控制台放行 TCP $RL_PORT 入站，否则外面连不上（连接被拒/超时）。"
  print_reality
}

print_reality() {
  load_reality_meta
  if [ -z "$RL_PORT" ]; then say "这台机器上还没部署 Reality 节点。"; return 0; fi
  local host host6 status=""
  if [ "$DRY_RUN" = 1 ]; then host="<你的服务器公网 IP>"; else host=$(public_ip); fi
  if [ "$DRY_RUN" = 1 ]; then host6="<你的服务器 IPv6>"; else host6=$(public_ip6); fi
  if reality_running; then status="运行中"; else status="未运行"; fi
  say ""
  say_title "========== Reality 节点 =========="
  say "服务状态：$status"
  say "服务器：$host:$RL_PORT（TCP）"
  if [ -n "$host6" ]; then say "服务器 IPv6：[$host6]:$RL_PORT（TCP）"; fi
  say "UUID：$RL_UUID"
  say "SNI / dest：$RL_SNI / $RL_DEST"
  say "PublicKey：$RL_PUB"
  say "ShortId：$RL_SID"
  say "Flow：xtls-rprx-vision"
  say ""
  say "--- Surge 节点行（直接粘进 [Proxy]）---"
  say "Reality = vless, $host, $RL_PORT, username=$RL_UUID, flow=xtls-rprx-vision, sni=$RL_SNI, reality-public-key=$RL_PUB, reality-short-id=$RL_SID"
  say ""
  say "--- QX 节点行 ---"
  say "vless=$host:$RL_PORT, method=none, password=$RL_UUID, obfs=over-tls, obfs-host=$RL_SNI, reality-base64-pubkey=$RL_PUB, reality-hex-shortid=$RL_SID, vless-flow=xtls-rprx-vision, udp-relay=true, tag=Reality"
  say ""
  say "--- vless:// 链接 ---"
  say "vless://${RL_UUID}@${host}:${RL_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${RL_SNI}&fp=chrome&pbk=${RL_PUB}&sid=${RL_SID}&type=tcp#Reality"
  return 0
}

mod_reality_port() {
  load_reality_meta
  if [ -z "$RL_PORT" ]; then say "还没部署 Reality 节点。"; return 0; fi
  local old="$RL_PORT" new=""
  new=$(ask_reality_port "$RL_PORT") || return 0
  [ "$new" = "$old" ] && { say "没变。"; return 0; }
  RL_PORT="$new"
  ext_reality_write_config
  if [ "$DRY_RUN" = 0 ]; then
    ext_reality_start || say "端口改了但 sing-box 启动失败，配置已更新。"
    ext_firewall_close "$old"; ext_firewall_open "$RL_PORT"
    persist_iptables
  fi
  save_reality_meta
  say "Reality 端口已改成 $new。"
  print_reality
}

mod_reality_creds() { # 重新生成 UUID + 密钥对 + shortId（客户端全部要更新）
  load_reality_meta
  if [ -z "$RL_PORT" ]; then say "还没部署 Reality 节点。"; return 0; fi
  reality_gen_creds || return 0
  ext_reality_write_config
  if [ "$DRY_RUN" = 0 ]; then
    ext_reality_start || say "凭据换了但 sing-box 启动失败，配置已更新。"
  fi
  save_reality_meta
  say "Reality 凭据已重新生成（UUID/公钥/ShortId 都换了，客户端要更新）。"
  print_reality
}

reality_svc() { # reality_svc <start|stop|restart|status>
  load_reality_meta
  if [ -z "$RL_PORT" ]; then say "还没部署 Reality 节点。"; return 0; fi
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 会对 hy2-reality 服务执行 $1"; return 0; fi
  case "$1" in
    start) ext_reality_start && say "Reality 已启动。" ;;
    stop)
      if reality_systemd; then systemctl stop hy2-reality || true; else ext_kill_pidfile "$EXT_DIR/reality.pid"; fi
      say "Reality 已停止。" ;;
    restart) ext_reality_start && say "Reality 已重启。" ;;
    status)
      if reality_running; then say "Reality 运行中（$RL_PORT 端口）。"; else say "Reality 未运行。"; fi
      if reality_systemd; then systemctl status hy2-reality --no-pager 2>/dev/null | head -n 12 || true; fi
      ;;
  esac
  return 0
}

uninstall_reality() {
  load_reality_meta
  if [ -z "$RL_PORT" ] && [ ! -f "$EXT_DIR/reality.json" ]; then say "这台机器上没部署 Reality 节点。"; return 0; fi
  local ans
  say "要卸载 Reality 节点吗？这会停掉 sing-box、删掉配置和凭据（HY2 和其他扩展节点不受影响）。"
  ans=$(ask "输入 yes 确认卸载" "")
  [ "$ans" = "yes" ] || { say "取消了。"; return 0; }
  if [ "$DRY_RUN" = 0 ]; then
    if reality_systemd; then
      systemctl stop hy2-reality >/dev/null 2>&1 || true
      systemctl disable hy2-reality >/dev/null 2>&1 || true
      rm -f /etc/systemd/system/hy2-reality.service
      systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    ext_kill_pidfile "$EXT_DIR/reality.pid"
    rm -f /usr/local/bin/sing-box
    [ -n "$RL_PORT" ] && ext_firewall_close "$RL_PORT"
    persist_iptables
  fi
  rm -f "$EXT_DIR/reality.meta" "$EXT_DIR/reality.json" "$EXT_DIR/reality.pid" "$EXT_DIR/reality.log"
  say "Reality 节点已卸载。"
}

menu_reality() {
  local choice=""
  while true; do
    load_reality_meta
    say ""
    say_title "========== Reality 管理 =========="
    if [ -n "$RL_PORT" ]; then say "当前 Reality：$RL_PORT 端口，SNI $RL_SNI"; else say "还没部署 Reality 节点。"; fi
    say "  1) 查看 Reality 节点"
    say "  2) 部署 / 重新部署"
    say "  3) 修改端口"
    say "  4) 重新生成凭据"
    say "  5) 启动"
    say "  6) 停止"
    say "  7) 重启"
    say "  8) 状态"
    say "  9) 卸载"
    say_exit "  0) 返回"
    say_exit " 88) 完全退出"
    read -r -p "$(prompt_c "选个操作 [0-9, 88]: ")" choice || break
    nav_88 "$choice"
    case "$choice" in
      1) print_reality ;;
      2) deploy_reality ;;
      3) mod_reality_port ;;
      4) mod_reality_creds ;;
      5) reality_svc start ;;
      6) reality_svc stop ;;
      7) reality_svc restart ;;
      8) reality_svc status ;;
      9) uninstall_reality ;;
      0) break ;;
      *) say "没这个选项，选 0-9 或 88。" ;;
    esac
  done
}

ext_summary() { # 一行汇总扩展节点的状态（只读 meta，不探活）
  local out="" p=""
  p=$(grep -E '^MI_PORT=' "$EXT_DIR/mieru.meta" 2>/dev/null | cut -d= -f2)
  [ -n "$p" ] && out="Mieru:$p" || out="Mieru:未部署"
  p=$(grep -E '^SU_PORT=' "$EXT_DIR/sudoku.meta" 2>/dev/null | cut -d= -f2)
  [ -n "$p" ] && out="$out | Sudoku:$p" || out="$out | Sudoku:未部署"
  p=$(grep -E '^SN_PORT=' "$EXT_DIR/snell.meta" 2>/dev/null | cut -d= -f2)
  [ -n "$p" ] && out="$out | Snell:$p" || out="$out | Snell:未部署"
  p=$(grep -E '^RL_PORT=' "$EXT_DIR/reality.meta" 2>/dev/null | cut -d= -f2)
  [ -n "$p" ] && out="$out | Reality:$p" || out="$out | Reality:未部署"
  printf '%s' "$out"
}

# ---------- VPS工具箱（主菜单 12） ----------
# 来源：eooce/ssh_tool（本地只读分析 ~/workspace/suoha-analysis/ssh_tool.eooce.com，
# 6978 行；只读，未执行原脚本）。做法按原脚本复现：命令是明文，按原样复现方法；
# 跑别人脚本的项按原样调同一个地址，不换源、不改逻辑。
# 安全确认：原脚本自带的确认全部保留；原脚本没有确认的高危改动（改 ROOT/SSH、
# 开放所有端口、重装、重启、防火墙全开/全关、资源限制自动关机）本脚本补一次确认，选 N 即停。
# dry-run 时所有改动只打印、不执行；确认提示本身仍会走到（可喂 N 验证即停）。
# 两处有意的小偏离（见报告）：① 留言板（80）原脚本硬编码了一个共享密码，本脚本改
# 为运行时让用户自己输入，脚本里不存任何密码；② 23 项原脚本把温哥华时区写错成
# America/Vareouver（timedatectl 会失败），已纠正为 America/Vancouver。

tb_dry() { # tb_dry "描述"：dry-run 时打印、不执行，返回 0；真跑时返回 1（继续执行）
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] $1"; return 0; fi
  return 1
}

tb_confirm() { # tb_confirm "提示"：问一次 y/n；y 返回 0，其他返回 1 并打印“已取消”
  local ans
  read -r -p "$1 [y/n]: " ans || return 1
  case "$ans" in
    [Yy]*) return 0 ;;
    *) say "已取消。"; return 1 ;;
  esac
}

tb_install() { # tb_install pkg...：按原脚本 install()，apt/dnf/yum/apk 装包
  local pkg
  tb_dry "安装软件包：$*" && return 0
  for pkg in "$@"; do
    if command -v "$pkg" >/dev/null 2>&1; then say "$pkg 已经安装了。"; continue; fi
    say "正在安装 $pkg ..."
    if command -v apt >/dev/null 2>&1; then DEBIAN_FRONTEND=noninteractive apt install -y "$pkg"
    elif command -v dnf >/dev/null 2>&1; then dnf install -y "$pkg"
    elif command -v yum >/dev/null 2>&1; then yum install -y "$pkg"
    elif command -v apk >/dev/null 2>&1; then apk add "$pkg"
    else say "暂不支持你的系统！"; return 1; fi
  done
}

tb_remove() { # tb_remove pkg...：按原脚本 remove()，卸包
  local pkg
  tb_dry "卸载软件包：$*" && return 0
  for pkg in "$@"; do
    if command -v apt >/dev/null 2>&1; then apt remove -y "$pkg" && apt autoremove -y
    elif command -v dnf >/dev/null 2>&1; then dnf remove -y "$pkg" && dnf autoremove -y
    elif command -v yum >/dev/null 2>&1; then yum remove -y "$pkg" && yum autoremove -y
    elif command -v apk >/dev/null 2>&1; then apk del "$pkg"
    else say "暂不支持你的系统！"; return 1; fi
  done
}

tb_iptables_open() { # 按原脚本 iptables_open()：策略全 ACCEPT 并清空规则
  tb_dry "iptables -P INPUT/FORWARD/OUTPUT ACCEPT；iptables -F" && return 0
  iptables -P INPUT ACCEPT
  iptables -P FORWARD ACCEPT
  iptables -P OUTPUT ACCEPT
  iptables -F
}

tb_run_remote() { # tb_run_remote "命令字串"：跑别人脚本前先把完整命令打出来、问一次确认
  say "将运行：$1"
  tb_confirm "确定运行上面这条命令吗" || return 0
  tb_dry "$1" && return 0
  eval "$1"
}

tb_install_java() { # 按原脚本 install_java()：装 openjdk-17
  if command -v java >/dev/null 2>&1; then say "系统已经安装 Java。"; return 0; fi
  say "系统中未安装 Java，正在为你安装..."
  tb_dry "安装 openjdk-17-jdk / java-17-openjdk / openjdk17" && return 0
  if command -v apt >/dev/null 2>&1; then apt install -y openjdk-17-jdk
  elif command -v yum >/dev/null 2>&1; then yum install -y java-17-openjdk
  elif command -v dnf >/dev/null 2>&1; then dnf install -y java-17-openjdk
  elif command -v apk >/dev/null 2>&1; then apk add openjdk17
  else say "暂不支持你的系统！"; return 1; fi
  say "Java 安装成功。"
}

# ----- 系统工具 1：设置脚本启动快捷键 -----
tb_sys_1() {
  local key upper lower target
  say "首次运行已自动保存，c 就是默认快捷键：以后在终端输 c 就进脚本；这里只用于改换别的字母。"
  say "也可以改输别的字母（在 /usr/local/bin 下建软链）。"
  read -r -p "请输入你需要设置的快捷按键（单个字母，直接回车默认 c）: " key || return 0
  [ -z "$key" ] && key="c"
  case "$key" in
    [a-zA-Z]) : ;;
    *) say "请输入单个大写或小写字母。"; return 0 ;;
  esac
  upper=$(printf '%s' "$key" | tr '[:lower:]' '[:upper:]')
  lower=$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]')
  target=$(readlink -f "$0" 2>/dev/null || true)
  [ -f "$target" ] || { say "当前是管道拉取运行，没有本地脚本文件可链接；请先把脚本存到本机再设快捷键。"; return 0; }
  tb_confirm "将创建软链 /usr/local/bin/$upper 与 /usr/local/bin/$lower -> $target，确定吗" || return 0
  tb_dry "ln -sf $target /usr/local/bin/$upper；ln -sf $target /usr/local/bin/$lower" && return 0
  rm -f "/usr/local/bin/$upper" "/usr/local/bin/$lower" 2>/dev/null
  ln -sf "$target" "/usr/local/bin/$upper"
  ln -sf "$target" "/usr/local/bin/$lower"
  hash -r >/dev/null 2>&1 || true
  say "快捷键已设置为：$upper 和 $lower"
}

# ----- 系统工具 2：修改 ROOT 密码（原脚本改完立即重启，本脚本先确认一次） -----
tb_sys_2() {
  local passwd
  say "修改 ROOT 密码。注意：按原脚本做法，改完会立即重启服务器。"
  tb_confirm "确定修改 ROOT 密码并立即重启吗" || return 0
  read -r -s -p "请输入新的 ROOT 密码: " passwd; echo ""
  [ -z "$passwd" ] && { say "密码为空，已取消。"; return 0; }
  tb_dry "echo root:*** | chpasswd；reboot" && return 0
  echo "root:$passwd" | chpasswd && { say "Root 密码修改成功，正在重启服务器..."; sleep 1; reboot; } || say "Root 密码修改失败。"
}

# ----- 系统工具 3：开启 ROOT 密码登录（原脚本无确认，本脚本先确认一次） -----
tb_sys_3() {
  local passwd choice
  say "开启 ROOT 密码登录：将设 ROOT 密码，并把 sshd_config 的 PermitRootLogin / PasswordAuthentication 改为 yes。"
  tb_confirm "确定开启 ROOT 密码登录吗" || return 0
  read -r -s -p "请设置你的 root 密码: " passwd; echo ""
  [ -z "$passwd" ] && { say "密码为空，已取消。"; return 0; }
  tb_dry "echo root:*** | chpasswd；sshd_config 改 PermitRootLogin yes / PasswordAuthentication yes；service sshd restart" && return 0
  echo "root:$passwd" | chpasswd && say "Root 密码设置成功。" || say "Root 密码修改失败。"
  sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/g' /etc/ssh/sshd_config
  sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication yes/g' /etc/ssh/sshd_config
  sed -i 's|^Include /etc/ssh/sshd_config.d/\*.conf|#&|' /etc/ssh/sshd_config
  service sshd restart
  say "ROOT 登录设置完毕，重启服务器生效。"
  read -r -p "需要立即重启服务器吗？(y/n): " choice || return 0
  case "$choice" in
    [Yy]*) reboot ;;
    [Nn]*) say "已取消重启。" ;;
    *) say "无效的选择，请输入 Y 或 N。" ;;
  esac
}

# ----- 系统工具 4：禁用修改 ROOT 密码（原脚本无确认，本脚本先确认一次） -----
tb_sys_4() {
  say "禁用修改 ROOT 密码：给 /etc/passwd 与 /etc/shadow 加不可变属性（chattr +i），之后连 root 也改不了密码，直到 chattr -i 解除。"
  tb_confirm "确定禁用修改 ROOT 密码吗" || return 0
  tb_dry "chattr +i /etc/passwd；chattr +i /etc/shadow" && return 0
  chattr +i /etc/passwd
  chattr +i /etc/shadow
  say "已禁用修改 ROOT 密码。"
}

# ----- 系统工具 5：开放所有端口（原脚本无确认，本脚本先确认一次） -----
tb_sys_5() {
  say "开放所有端口：iptables 策略全 ACCEPT 并清空规则，同时卸载 iptables-persistent / ufw / firewalld / iptables-services。"
  tb_confirm "确定开放所有端口吗（防火墙基本等于关掉）" || return 0
  tb_iptables_open
  tb_dry "卸载 iptables-persistent ufw firewalld iptables-services" && return 0
  tb_remove iptables-persistent ufw firewalld iptables-services >/dev/null 2>&1 || true
  say "端口已全部开放。"
}

# ----- 系统工具 6：修改 SSH 连接端口（原脚本无确认，本脚本先确认一次） -----
tb_sys_6() {
  local current_port new_port
  current_port=$(grep -E '^ *Port [0-9]+' /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' || true)
  say "当前的 SSH 端口号是：${current_port:-22（默认）}"
  read -r -p "请输入新的 SSH 端口号: " new_port || return 0
  case "$new_port" in
    ''|*[!0-9]*|0) say "端口号无效（1-65535）。"; return 0 ;;
  esac
  [ "$new_port" -gt 65535 ] && { say "端口号无效（1-65535）。"; return 0; }
  say "将把 SSH 端口改为 $new_port，重启 sshd，并按原脚本做法放开所有端口（清掉防火墙包）。"
  tb_confirm "确定修改 SSH 端口为 $new_port 吗" || return 0
  tb_dry "备份 /etc/ssh/sshd_config；sed 改 Port 为 $new_port；service sshd restart；开放所有端口" && return 0
  sed -i 's/#Port/Port/' /etc/ssh/sshd_config
  cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak
  sed -i "s/Port [0-9]\+/Port $new_port/g" /etc/ssh/sshd_config
  service sshd restart
  say "SSH 端口已修改为：$new_port"
  tb_iptables_open
  tb_remove iptables-persistent ufw firewalld iptables-services >/dev/null 2>&1 || true
}

# ----- 系统工具 7：优化 DNS 地址（原脚本自带 y/n 确认） -----
tb_sys_7() {
  local choice ipv6_available
  say "当前 DNS 地址："
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] cat /etc/resolv.conf"; else cat /etc/resolv.conf; fi
  say "------------------------"
  read -r -p "是否要设置为 Cloudflare 和 Google 的 DNS 地址？(y/n): " choice || return 0
  if [ "$choice" = "y" ]; then
    tb_dry "写 /etc/resolv.conf：nameserver 1.1.1.1 / 8.8.8.8（有 IPv6 时再加 2606:4700:4700::1111 / 2001:4860:4860::8888）" && return 0
    ipv6_available=0
    if [ "$(ip -6 addr 2>/dev/null | grep -c "inet6")" -gt 0 ]; then ipv6_available=1; fi
    say "设置 DNS 为 Cloudflare 和 Google"
    echo "nameserver 1.1.1.1" > /etc/resolv.conf
    echo "nameserver 8.8.8.8" >> /etc/resolv.conf
    if [ "$ipv6_available" -eq 1 ]; then
      echo "nameserver 2606:4700:4700::1111" >> /etc/resolv.conf
      echo "nameserver 2001:4860:4860::8888" >> /etc/resolv.conf
    fi
    say "DNS 地址已更新。"
    say "------------------------"
    cat /etc/resolv.conf
    say "------------------------"
  else
    say "DNS 设置未更改。"
  fi
}

# ----- 系统工具 8：一键重装系统（DD；原脚本自带备份提示 + y/n 确认） -----
tb_reinstall_os_menu() { # $1=InstallNET.sh 参数前缀：重装 OS 选择菜单（原脚本 1-14 项）
  local sub_choice
  while true; do
    say ""
    say "请保存你的 root 密码，安装后使用该密码登录，登录成功后自行修改。"
    say "Linux 默认用户名：root 默认密码：LeitboGi0ro 默认 ssh 端口 22"
    say "Windows 默认用户名：Administrator 默认密码：Teddysun.com 默认远程连接端口 3389"
    say "详细参数参考 Github 项目地址：https://github.com/leitbogioro/Tools"
    say ""
    say " 1. 安装 Debian-12            2. 安装 Debian-13"
    say " 3. 安装 Ubuntu-22.04         4. 安装 Ubuntu-24.04"
    say " 5. 安装 Alpine-3.19          6. 安装 Alpine-3.20"
    say " 7. 安装 Centos-8             8. 安装 Centos-9"
    say " 9. 安装 Fedora-39           10. 安装 RockyLinux-9"
    say "11. 安装 AlmaLinux-9         12. 安装 Kali-Rolling"
    say "13. 安装 Windows-10          14. 安装 Windows-11"
    say "-----------------------------------------------"
    say "0. 取消安装"
    say "88. 完全退出"
    say "---------------------"
    read -r -p "$(prompt_c "请输入你的选择 [0-14, 88]: ")" sub_choice || return 0
    nav_88 "$sub_choice"
    case "$sub_choice" in
      1) tb_run_remote "bash InstallNET.sh -debian 12" ;;
      2) tb_run_remote "bash InstallNET.sh -debian 13" ;;
      3) tb_run_remote "bash InstallNET.sh -ubuntu 22.04" ;;
      4) tb_run_remote "bash InstallNET.sh -ubuntu 24.04" ;;
      5) tb_run_remote "bash InstallNET.sh -alpine 3.19" ;;
      6) tb_run_remote "bash InstallNET.sh -alpine" ;;
      7) tb_run_remote "bash InstallNET.sh -centos 8" ;;
      8) tb_run_remote "bash InstallNET.sh -centos 9" ;;
      9) tb_run_remote "bash InstallNET.sh -fedora" ;;
      10) tb_run_remote "bash InstallNET.sh -rockylinux" ;;
      11) tb_run_remote "bash InstallNET.sh -almaLinux" ;;
      12) tb_run_remote "bash InstallNET.sh -kali" ;;
      13) tb_run_remote "bash InstallNET.sh -windows 10 -lang \"cn\"" ;;
      14) tb_run_remote "bash InstallNET.sh -windows 11 -lang \"cn\"" ;;
      0) say "正在退出安装..."; rm -f InstallNET.sh; return 0 ;;
      *) say "输入错误，请重新输入。"; continue ;;
    esac
    tb_reinstall_restart_prompt
  done
}

tb_reinstall_restart_prompt() { # 原脚本 restart_system()：装完问是否立即重启
  local restart_choice
  read -r -p "是否立即重启系统继续完成安装？(y/n): " restart_choice || return 0
  say "重启系统几分钟后即可连接 SSH。"
  if [[ "$restart_choice" =~ ^[Yy]$ ]]; then
    tb_dry "reboot" && return 0
    reboot
  else
    say "请手动重启系统继续完成安装。"
  fi
}

tb_sys_8() {
  say "重装系统将无法恢复数据，请提前做好备份。预计耗时约 15 分钟（与甲骨文 3 项原脚本的估计一致）。"
  say ""
  tb_confirm "确定要重装吗" || return 0
  tb_dry "下载 InstallNET.sh（https://raw.githubusercontent.com/leitbogioro/Tools/master/Linux_reinstall/InstallNET.sh），然后按选择的系统执行重装" && return 0
  sleep 1
  say "初始化安装环境..."
  tb_install wget
  wget --no-check-certificate -qO InstallNET.sh 'https://raw.githubusercontent.com/leitbogioro/Tools/master/Linux_reinstall/InstallNET.sh' && chmod a+x InstallNET.sh
  sleep 1
  tb_reinstall_os_menu
}

# ----- 系统工具 9：禁用 ROOT 账户创建新账户（原脚本无确认，本脚本先确认一次） -----
tb_sys_9() {
  local new_username
  say "禁用 ROOT 账户并创建新账户：新建一个带 sudo 权限的用户，然后锁定 root（passwd -l root）。"
  tb_confirm "确定执行吗（执行后 root 无法再登录，只能用新账户 sudo）" || return 0
  tb_install sudo
  read -r -p "请输入新用户名: " new_username || return 0
  [ -z "$new_username" ] && { say "用户名为空，已取消。"; return 0; }
  tb_dry "useradd -m -s /bin/bash $new_username；passwd $new_username；写入 sudoers；passwd -l root" && return 0
  sudo useradd -m -s /bin/bash "$new_username"
  sudo passwd "$new_username"
  echo "$new_username ALL=(ALL:ALL) ALL" | sudo tee -a /etc/sudoers >/dev/null
  sudo passwd -l root
  say "操作已完成。"
}

# ----- 系统工具 10：切换优先 ipv4/ipv6 -----
tb_sys_10() {
  local choice GAI_CONF v6_disabled
  GAI_CONF="/etc/gai.conf"
  say ""
  if grep -qE '^\s*precedence\s+::ffff:0:0/96\s+100' "$GAI_CONF" 2>/dev/null; then
    say "当前网络优先级设置：IPv4 优先"
  else
    say "当前网络优先级设置：IPv6 优先"
  fi
  say "------------------------"
  say "切换的网络优先级"
  say "------------------------"
  say "1. IPv4 优先          2. IPv6 优先      3. 禁用 IPv6"
  say "------------------------"
  read -r -p "选择优先的网络: " choice || return 0
  case "$choice" in
    1)
      tb_dry "写 /etc/gai.conf：precedence ::ffff:0:0/96 100（IPv4 优先，IPv6 仍可用）" && return 0
      [ ! -f "${GAI_CONF}.bak" ] && cp "$GAI_CONF" "${GAI_CONF}.bak" 2>/dev/null || true
      [ ! -f "$GAI_CONF" ] && touch "$GAI_CONF"
      sed -i '/^\s*precedence\s\+::ffff:0:0\/96/d' "$GAI_CONF"
      echo "precedence ::ffff:0:0/96  100" >> "$GAI_CONF"
      v6_disabled=$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo 0)
      if [ "$v6_disabled" -eq 1 ]; then
        say ""
        say "IPv6 已禁用，是否需要开启？[Y/N]"
        read -r -p "是否需要开启？[Y/N] " choice || return 0
        if [[ "$choice" =~ [Yy] ]]; then
          sysctl -w net.ipv6.conf.all.disable_ipv6=0 >/dev/null 2>&1
          sysctl -w net.ipv6.conf.default.disable_ipv6=0 >/dev/null 2>&1
          sysctl -w net.ipv6.conf.lo.disable_ipv6=0 >/dev/null 2>&1
          sed -i '/net.ipv6.conf.all.disable_ipv6/d' /etc/sysctl.conf
          sed -i '/net.ipv6.conf.default.disable_ipv6/d' /etc/sysctl.conf
          sed -i '/net.ipv6.conf.lo.disable_ipv6/d' /etc/sysctl.conf
          {
            echo "net.ipv6.conf.all.disable_ipv6 = 0"
            echo "net.ipv6.conf.default.disable_ipv6 = 0"
            echo "net.ipv6.conf.lo.disable_ipv6 = 0"
          } >> /etc/sysctl.conf
          sysctl -p >/dev/null 2>&1 || true
        fi
      fi
      say ""
      say "已切换为 IPv4 优先（IPv6 仍然可用，只是优先级降低）。"
      say ""
      ;;
    2)
      tb_dry "删 /etc/gai.conf 的 IPv4 优先规则，恢复 IPv6 优先" && return 0
      [ ! -f "${GAI_CONF}.bak" ] && cp "$GAI_CONF" "${GAI_CONF}.bak" 2>/dev/null || true
      [ ! -f "$GAI_CONF" ] && touch "$GAI_CONF"
      sed -i '/^\s*precedence\s\+::ffff:0:0\/96/d' "$GAI_CONF"
      sysctl -w net.ipv6.conf.all.disable_ipv6=0 >/dev/null 2>&1 || true
      say ""
      say "已切换为 IPv6 优先（IPv4 仍然可用，只是优先级降低）。"
      say ""
      ;;
    3)
      tb_confirm "确定在系统层禁用 IPv6 吗" || return 0
      tb_dry "sysctl 禁用 IPv6（all/default/lo），并写入 /etc/sysctl.conf 持久化" && return 0
      sysctl -w net.ipv6.conf.all.disable_ipv6=1 >/dev/null 2>&1
      sysctl -w net.ipv6.conf.default.disable_ipv6=1 >/dev/null 2>&1
      sysctl -w net.ipv6.conf.lo.disable_ipv6=1 >/dev/null 2>&1
      sed -i '/net.ipv6.conf.all.disable_ipv6/d' /etc/sysctl.conf
      sed -i '/net.ipv6.conf.default.disable_ipv6/d' /etc/sysctl.conf
      sed -i '/net.ipv6.conf.lo.disable_ipv6/d' /etc/sysctl.conf
      {
        echo "net.ipv6.conf.all.disable_ipv6 = 1"
        echo "net.ipv6.conf.default.disable_ipv6 = 1"
        echo "net.ipv6.conf.lo.disable_ipv6 = 1"
      } >> /etc/sysctl.conf
      sysctl -p >/dev/null 2>&1 || true
      sed -i '/^\s*precedence\s\+::ffff:0:0\/96/d' "$GAI_CONF" 2>/dev/null || true
      say ""
      say "IPv6 已在系统层禁用。"
      say ""
      ;;
    *) say "无效的选择。" ;;
  esac
}

# ----- 系统工具 11：查看端口占用状态（只读） -----
tb_sys_11() {
  tb_dry "ss -tulnape" && return 0
  ss -tulnape
}

# ----- 系统工具 12：修改虚拟内存大小（原脚本自带 Y/N 确认） -----
tb_sys_12() {
  local swap_used swap_total swap_percentage swap_info choice new_swap partition swap_partitions
  if [ "$EUID" -ne 0 ]; then say "请以 root 权限运行此脚本。"; return 0; fi
  swap_used=$(free -m | awk 'NR==3{print $3}')
  swap_total=$(free -m | awk 'NR==3{print $2}')
  if [ "$swap_total" -eq 0 ]; then swap_percentage=0; else swap_percentage=$((swap_used * 100 / swap_total)); fi
  swap_info="${swap_used}MB/${swap_total}MB (${swap_percentage}%)"
  say "当前虚拟内存：$swap_info"
  read -r -p "是否调整大小？(Y/N): " choice || return 0
  case "$choice" in
    [Yy])
      read -r -p "请输入虚拟内存大小 MB: " new_swap || return 0
      case "$new_swap" in ''|*[!0-9]*) say "大小无效。"; return 0 ;; esac
      tb_dry "清掉现有 swap 分区与 /swapfile，新建 ${new_swap}MB 的 /swapfile 并 swapon，写入 /etc/fstab" && return 0
      swap_partitions=$(grep -E '^/dev/' /proc/swaps | awk '{print $1}' || true)
      for partition in $swap_partitions; do
        swapoff "$partition"
        wipefs -a "$partition"
        mkswap -f "$partition"
        say "已删除并重新创建 swap 分区：$partition"
      done
      swapoff /swapfile 2>/dev/null || true
      rm -f /swapfile
      dd if=/dev/zero of=/swapfile bs=1M count="$new_swap"
      chmod 600 /swapfile
      mkswap /swapfile
      swapon /swapfile
      grep -q '^/swapfile ' /etc/fstab || echo "/swapfile swap swap defaults 0 0" >> /etc/fstab
      say "虚拟内存大小已调整为 ${new_swap}MB。"
      ;;
    [Nn]) say "已取消。" ;;
    *) say "无效的选择，请输入 Y 或 N。" ;;
  esac
}

# ----- 系统工具 13：用户/密码生成器（只读生成，不改系统） -----
tb_sys_13() {
  local i username first_name_index last_name_index user_name uuid password
  local first_names=("John" "Jane" "Michael" "Emily" "David" "Sophia" "William" "Olivia" "James" "Emma" "Ava" "Liam" "Mia" "Noah" "Isabella")
  local last_names=("Smith" "Johnson" "Brown" "Davis" "Wilson" "Miller" "Jones" "Garcia" "Martinez" "Williams" "Lee" "Gonzalez" "Rodriguez" "Hernandez")
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] 生成 5 组随机用户名/姓名/UUID/16 位与 32 位密码（示例，不写盘）。"; return 0; fi
  say "随机用户名"
  say "------------------------"
  for i in 1 2 3 4 5; do
    username="user$(< /dev/urandom tr -dc _a-z0-9 | head -c6)"
    say "随机用户名 $i: $username"
  done
  say ""
  say "随机姓名"
  say "------------------------"
  for i in 1 2 3 4 5; do
    first_name_index=$((RANDOM % ${#first_names[@]}))
    last_name_index=$((RANDOM % ${#last_names[@]}))
    user_name="${first_names[$first_name_index]} ${last_names[$last_name_index]}"
    say "随机用户姓名 $i: $user_name"
  done
  say ""
  say "随机UUID"
  say "------------------------"
  for i in 1 2 3 4 5; do
    uuid=$(cat /proc/sys/kernel/random/uuid)
    say "随机UUID $i: $uuid"
  done
  say ""
  say "16位随机密码"
  say "------------------------"
  for i in 1 2 3 4 5; do
    password=$(< /dev/urandom tr -dc 'A-Za-z0-9' | head -c16)
    say "随机密码 $i: $password"
  done
  say ""
  say "32位随机密码"
  say "------------------------"
  for i in 1 2 3 4 5; do
    password=$(< /dev/urandom tr -dc 'A-Za-z0-9' | head -c32)
    say "随机密码 $i: $password"
  done
  say ""
}

# ----- 系统工具 14：用户管理 -----
tb_sys_14() {
  local sub_choice username groups sudo_status homedir shell userid groupid
  while true; do
    tb_install sudo
    if [ "$DRY_RUN" = 1 ]; then
      say "[DRY RUN] 列出 /etc/passwd 全部用户（用户名/家目录/用户组/sudo 权限）"
    else
      say "用户列表"
      say "----------------------------------------------------------------------------"
      printf "%-24s %-34s %-20s %-10s\n" "用户名" "用户权限" "用户组" "sudo权限"
      while IFS=: read -r username _ userid groupid _ homedir shell; do
        groups=$(groups "$username" 2>/dev/null | cut -d : -f 2 || true)
        sudo_status=$(sudo -n -lU "$username" 2>/dev/null | grep -q '(ALL : ALL)' && echo "Yes" || echo "No")
        printf "%-20s %-30s %-20s %-10s\n" "$username" "$homedir" "$groups" "$sudo_status"
      done < /etc/passwd
    fi
    say ""
    say "账户操作"
    say "------------------------"
    say "1. 创建普通账户             2. 创建高级账户"
    say "------------------------"
    say "3. 赋予最高权限             4. 取消最高权限"
    say "------------------------"
    say "5. 删除账号"
    say "------------------------"
    say "0. 返回上一级选单"
    say "88. 完全退出"
    say "------------------------"
    read -r -p "$(prompt_c "请输入你的选择 [0-5, 88]: ")" sub_choice || return 0
    nav_88 "$sub_choice"
    case "$sub_choice" in
      1)
        read -r -p "请输入新用户名: " new_username || return 0
        [ -z "${new_username:-}" ] && { say "用户名为空，已取消。"; continue; }
        tb_dry "useradd -m -s /bin/bash $new_username；passwd $new_username" && continue
        sudo useradd -m -s /bin/bash "$new_username"
        sudo passwd "$new_username"
        say "操作已完成。"
        ;;
      2)
        read -r -p "请输入新用户名: " new_username || return 0
        [ -z "${new_username:-}" ] && { say "用户名为空，已取消。"; continue; }
        tb_dry "useradd -m -s /bin/bash $new_username；passwd $new_username；写入 sudoers" && continue
        sudo useradd -m -s /bin/bash "$new_username"
        sudo passwd "$new_username"
        echo "$new_username ALL=(ALL:ALL) ALL" | sudo tee -a /etc/sudoers >/dev/null
        say "操作已完成。"
        ;;
      3)
        read -r -p "请输入用户名: " username || return 0
        tb_dry "给 $username 写入 sudoers（ALL=(ALL:ALL) ALL）" && continue
        echo "$username ALL=(ALL:ALL) ALL" | sudo tee -a /etc/sudoers >/dev/null
        ;;
      4)
        read -r -p "请输入用户名: " username || return 0
        tb_dry "从 /etc/sudoers 移除 $username 的 sudo 权限" && continue
        sudo sed -i "/^$username\sALL=(ALL:ALL)\sALL/d" /etc/sudoers
        ;;
      5)
        read -r -p "请输入要删除的用户名: " username || return 0
        tb_confirm "确定删除账号 $username 及其主目录吗" || continue
        tb_dry "userdel -r $username" && continue
        sudo userdel -r "$username"
        ;;
      0) break ;;
      *) break ;;
    esac
  done
}

# ----- 系统工具 15：NAT小鸡一键重装系统（DD；原脚本自带备份提示 + y/n 确认） -----
tb_sys_15() {
  say "重装系统将无法恢复数据，请提前做好备份。预计耗时约 15 分钟（与甲骨文 3 项原脚本的估计一致）。"
  say ""
  tb_confirm "确定要重装吗" || return 0
  tb_dry "下载 OsMutation.sh（https://raw.githubusercontent.com/LloydAsp/OsMutation/main/OsMutation.sh）并运行，按其菜单选系统" && return 0
  sleep 1
  curl -so OsMutation.sh https://raw.githubusercontent.com/LloydAsp/OsMutation/main/OsMutation.sh && chmod u+x OsMutation.sh && ./OsMutation.sh
}

# ----- 系统工具 16：开启 BBR3 加速 -----
tb_sys_16() {
  local sub_choice choice version arch
  if dpkg -l 2>/dev/null | grep -q 'linux-xanmod'; then
    while true; do
      say "您已安装 xanmod 的 BBRv3 内核"
      say "当前内核版本：$(uname -r)"
      say ""
      say "内核管理"
      say "------------------------"
      say "1. 更新 BBRv3 内核              2. 卸载 BBRv3 内核"
      say "------------------------"
      say "0. 返回上一级选单"
      say "88. 完全退出"
      say "------------------------"
      read -r -p "$(prompt_c "请输入你的选择 [0-2, 88]: ")" sub_choice || return 0
      nav_88 "$sub_choice"
      case "$sub_choice" in
        1)
          tb_confirm "将 apt update/upgrade 更新 XanMod 内核，完成后重启生效，确定吗" || continue
          tb_dry "apt update -y；apt upgrade -y；reboot" && continue
          apt update -y
          apt upgrade -y
          say "XanMod 内核已更新。重启后生效。"
          reboot
          ;;
        2)
          tb_confirm "将卸载 XanMod 内核（apt purge linux-*xanmod1*，update-grub），完成后重启生效，确定吗" || continue
          tb_dry "apt purge -y 'linux-*xanmod1*'；update-grub；reboot" && continue
          apt purge -y 'linux-*xanmod1*'
          update-grub
          say "XanMod 内核已卸载。重启后生效。"
          reboot
          ;;
        0) break ;;
        *) break ;;
      esac
    done
  else
    say "请备份数据，将为你升级 Linux 内核开启 BBR3。"
    say "官网介绍：https://xanmod.org/"
    say "------------------------------------------------"
    say "仅支持 Debian/Ubuntu，仅支持 x86_64 架构。"
    say "VPS 是 512M 内存的，请提前添加 1G 虚拟内存，防止因内存不足失联！"
    say "------------------------------------------------"
    read -r -p "确定继续吗？(Y/N): " choice || return 0
    case "$choice" in
      [Yy])
        if [ -r /etc/os-release ]; then
          . /etc/os-release
          if [ "$ID" != "debian" ] && [ "$ID" != "ubuntu" ]; then say "当前环境不支持，仅支持 Debian 和 Ubuntu 系统。"; return 0; fi
        else
          say "无法确定操作系统类型。"; return 0
        fi
        arch=$(dpkg --print-architecture 2>/dev/null || echo "")
        if [ "$arch" != "amd64" ]; then say "当前环境不支持，仅支持 x86_64 架构。"; return 0; fi
        tb_dry "加 XanMod 仓库并安装 linux-xanmod-x64v\$version 内核；写 /etc/sysctl.conf 开 BBR3（net.core.default_qdisc=fq_pie，tcp_congestion_control=bbr）；reboot" && return 0
        tb_install wget gnupg
        wget -qO - https://raw.githubusercontent.com/kejilion/sh/main/archive.key | gpg --dearmor -o /usr/share/keyrings/xanmod-archive-keyring.gpg --yes
        echo 'deb [signed-by=/usr/share/keyrings/xanmod-archive-keyring.gpg] http://deb.xanmod.org releases main' | tee /etc/apt/sources.list.d/xanmod-release.list >/dev/null
        version=$(wget -q https://raw.githubusercontent.com/kejilion/sh/main/check_x86-64_psabi.sh && chmod +x check_x86-64_psabi.sh && ./check_x86-64_psabi.sh | grep -oP 'x86-64-v\K\d+|x86-64-v\d+' || true)
        [ -z "$version" ] && { say "没拿到 XanMod 内核版本，检查网络后重试。"; return 0; }
        apt update -y
        apt install -y "linux-xanmod-x64v$version"
        cp /etc/sysctl.conf "/etc/sysctl.conf.bak.$(date +%Y%m%d%H%M%S)" 2>/dev/null || true
        cat > /etc/sysctl.conf << EOF
net.core.default_qdisc=fq_pie
net.ipv4.tcp_congestion_control=bbr
EOF
        sysctl -p
        say "XanMod 内核安装并 BBR3 启用成功。重启后生效。"
        rm -f /etc/apt/sources.list.d/xanmod-release.list
        rm -f check_x86-64_psabi.sh*
        reboot
        ;;
      [Nn]) say "已取消。" ;;
      *) say "无效的选择，请输入 Y 或 N。" ;;
    esac
  fi
}

# ----- 系统工具 17：防火墙高级管理器 -----
tb_fw_rules_show() {
  if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] iptables -L INPUT"; return 0; fi
  iptables -L INPUT
}

tb_fw_open_all() { # 防火墙管理器内“开放所有端口”：只留 SSH 端口，其余全放
  local current_port
  say "将把防火墙改为全放行（只保留 SSH 端口，其余全放）。"
  tb_confirm "将把防火墙改为全放行（只保留 SSH 端口），确定吗" || return 0
  tb_dry "重写 /etc/iptables/rules.v4 为 INPUT ACCEPT（保留 SSH 端口）；iptables-restore" && return 0
  current_port=$(grep -E '^ *Port [0-9]+' /etc/ssh/sshd_config | awk '{print $2}' || true)
  cat > /etc/iptables/rules.v4 << EOF
*filter
:INPUT ACCEPT [0:0]
:FORWARD ACCEPT [0:0]
:OUTPUT ACCEPT [0:0]
-A INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
-A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
-A INPUT -i lo -j ACCEPT
-A FORWARD -i lo -j ACCEPT
-A INPUT -p tcp --dport $current_port -j ACCEPT
COMMIT
EOF
  iptables-restore < /etc/iptables/rules.v4
}

tb_fw_close_all() { # 防火墙管理器内“关闭所有端口”：默认 DROP，只留 SSH 端口
  local current_port
  say "将把防火墙改为默认 DROP（只保留 SSH 端口与已建立连接）。"
  tb_confirm "将把防火墙改为默认 DROP（只保留 SSH 端口与已建立连接），确定吗" || return 0
  tb_dry "重写 /etc/iptables/rules.v4 为 INPUT DROP（保留 SSH 端口）；iptables-restore" && return 0
  current_port=$(grep -E '^ *Port [0-9]+' /etc/ssh/sshd_config | awk '{print $2}' || true)
  cat > /etc/iptables/rules.v4 << EOF
*filter
:INPUT DROP [0:0]
:FORWARD DROP [0:0]
:OUTPUT ACCEPT [0:0]
-A INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
-A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
-A INPUT -i lo -j ACCEPT
-A FORWARD -i lo -j ACCEPT
-A INPUT -p tcp --dport $current_port -j ACCEPT
COMMIT
EOF
  iptables-restore < /etc/iptables/rules.v4
}

tb_sys_17() {
  local sub_choice o_port c_port o_ip c_ip d_ip current_port choice
  if dpkg -l 2>/dev/null | grep -q iptables-persistent; then
    while true; do
      say "防火墙已安装"
      say "------------------------"
      tb_fw_rules_show
      say ""
      say "防火墙管理"
      say "------------------------"
      say "1. 开放指定端口              2. 关闭指定端口"
      say "3. 开放所有端口              4. 关闭所有端口"
      say "------------------------"
      say "5. IP 白名单                  6. IP 黑名单"
      say "7. 清除指定 IP"
      say "------------------------"
      say "9. 关闭并卸载防火墙"
      say "------------------------"
      say "0. 返回上一级选单"
      say "88. 完全退出"
      say "------------------------"
      read -r -p "$(prompt_c "请输入你的选择 [0-7, 9, 88]: ")" sub_choice || return 0
      nav_88 "$sub_choice"
      case "$sub_choice" in
        1)
          read -r -p "请输入开放的端口号: " o_port || return 0
          tb_dry "在 /etc/iptables/rules.v4 加 -A INPUT -p tcp/udp --dport $o_port -j ACCEPT；iptables-restore" && continue
          sed -i "/COMMIT/i -A INPUT -p tcp --dport $o_port -j ACCEPT" /etc/iptables/rules.v4
          sed -i "/COMMIT/i -A INPUT -p udp --dport $o_port -j ACCEPT" /etc/iptables/rules.v4
          iptables-restore < /etc/iptables/rules.v4
          ;;
        2)
          read -r -p "请输入关闭的端口号: " c_port || return 0
          tb_dry "从 /etc/iptables/rules.v4 删 --dport $c_port 的规则；iptables-restore" && continue
          sed -i "/--dport $c_port/d" /etc/iptables/rules.v4
          iptables-restore < /etc/iptables/rules.v4
          ;;
        3) tb_fw_open_all ;;
        4) tb_fw_close_all ;;
        5)
          read -r -p "请输入放行的 IP: " o_ip || return 0
          tb_dry "在 /etc/iptables/rules.v4 加 -A INPUT -s $o_ip -j ACCEPT；iptables-restore" && continue
          sed -i "/COMMIT/i -A INPUT -s $o_ip -j ACCEPT" /etc/iptables/rules.v4
          iptables-restore < /etc/iptables/rules.v4
          ;;
        6)
          read -r -p "请输入封锁的 IP: " c_ip || return 0
          tb_dry "在 /etc/iptables/rules.v4 加 -A INPUT -s $c_ip -j DROP；iptables-restore" && continue
          sed -i "/COMMIT/i -A INPUT -s $c_ip -j DROP" /etc/iptables/rules.v4
          iptables-restore < /etc/iptables/rules.v4
          ;;
        7)
          read -r -p "请输入清除的 IP: " d_ip || return 0
          tb_dry "从 /etc/iptables/rules.v4 删 -A INPUT -s $d_ip 的规则；iptables-restore" && continue
          sed -i "/-A INPUT -s $d_ip/d" /etc/iptables/rules.v4
          iptables-restore < /etc/iptables/rules.v4
          ;;
        9)
          tb_confirm "将关闭并卸载防火墙（停 ufw、卸 iptables-persistent、删 /etc/iptables/rules.v4），确定吗" || continue
          tb_dry "systemctl stop/disable ufw；remove iptables-persistent；rm /etc/iptables/rules.v4" && break
          sudo systemctl stop ufw.service && sudo systemctl disable ufw.service
          tb_remove iptables-persistent
          rm -f /etc/iptables/rules.v4
          break
          ;;
        0) break ;;
        *) break ;;
      esac
    done
  else
    say "将为你安装防火墙，该防火墙仅支持 Debian/Ubuntu。"
    say "------------------------------------------------"
    read -r -p "确定继续吗？(Y/N): " choice || return 0
    case "$choice" in
      [Yy])
        if [ -r /etc/os-release ]; then
          . /etc/os-release
          if [ "$ID" != "debian" ] && [ "$ID" != "ubuntu" ]; then say "当前环境不支持，仅支持 Debian 和 Ubuntu 系统。"; return 0; fi
        else
          say "无法确定操作系统类型。"; return 0
        fi
        tb_dry "开放所有端口；卸载旧防火墙包；apt install -y iptables-persistent；写入默认 DROP 规则（保留 SSH 端口）；systemctl enable netfilter-persistent" && return 0
        tb_iptables_open
        tb_remove iptables-persistent ufw >/dev/null 2>&1 || true
        rm -f /etc/iptables/rules.v4
        apt update -y && apt install -y iptables-persistent
        current_port=$(grep -E '^ *Port [0-9]+' /etc/ssh/sshd_config | awk '{print $2}' || true)
        cat > /etc/iptables/rules.v4 << EOF
*filter
:INPUT DROP [0:0]
:FORWARD DROP [0:0]
:OUTPUT ACCEPT [0:0]
-A INPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
-A OUTPUT -m state --state ESTABLISHED,RELATED -j ACCEPT
-A INPUT -i lo -j ACCEPT
-A FORWARD -i lo -j ACCEPT
-A INPUT -p tcp --dport $current_port -j ACCEPT
COMMIT
EOF
        iptables-restore < /etc/iptables/rules.v4
        systemctl enable netfilter-persistent
        say "防火墙安装完成。"
        ;;
      [Nn]) say "已取消。" ;;
      *) say "无效的选择，请输入 Y 或 N。" ;;
    esac
  fi
}

# ----- 系统工具 18：修改主机名（原脚本自带 y/n 确认） -----
tb_sys_18() {
  local current_hostname choice new_hostname
  . /etc/os-release 2>/dev/null || true
  say "当前系统：${PRETTY_NAME:-未知}"
  current_hostname=$(hostname)
  say "当前主机名：$current_hostname"
  read -r -p "确定要更改主机名？(y/n): " choice || return 0
  if [[ "$choice" =~ ^[Yy]$ ]]; then
    read -r -p "请输入新的主机名: " new_hostname || return 0
    [ -z "$new_hostname" ] && { say "主机名为空，已取消。"; return 0; }
    tb_dry "按系统类型改主机名为 $new_hostname（alpine 写 /etc/hostname+/etc/hosts；debian/ubuntu/centos/fedora/rocky/amzn/almalinux 用 hostnamectl set-hostname）" && return 0
    case "${ID:-}" in
      "alpine")
        echo "$new_hostname" > /etc/hostname
        echo "127.0.0.1 localhost $new_hostname" > /etc/hosts
        ;;
      "debian" | "ubuntu")
        hostnamectl set-hostname "$new_hostname"
        sed -i "s/$current_hostname/$new_hostname/g" /etc/hostname
        ;;
      "centos" | "fedora" | "rocky" | "amzn" | "almalinux")
        hostnamectl set-hostname "$new_hostname"
        ;;
      *)
        say "不支持的系统类型：${ID:-未知}"
        return 0
        ;;
    esac
    say "主机名已更改，重新连接 SSH 生效。"
  else
    say "取消更改主机名。"
  fi
}

# ----- 系统工具 19：切换系统更新源 -----
tb_sys_19() {
  local choice initial_source aliyun_source official_source
  . /etc/os-release 2>/dev/null || true
  case "${ID:-}" in
    ubuntu)
      initial_source=$(grep -E '^deb ' /etc/apt/sources.list 2>/dev/null | head -n 1 | awk '{print $2}' || true)
      aliyun_source="http://mirrors.aliyun.com/ubuntu/"
      official_source="http://archive.ubuntu.com/ubuntu/"
      ;;
    debian)
      initial_source=$(grep -E '^deb ' /etc/apt/sources.list 2>/dev/null | head -n 1 | awk '{print $2}' || true)
      aliyun_source="http://mirrors.aliyun.com/debian/"
      official_source="http://deb.debian.org/debian/"
      ;;
    centos)
      initial_source=$(awk -F= '/^baseurl=/ {print $2}' /etc/yum.repos.d/CentOS-Base.repo 2>/dev/null | head -n 1 | tr -d ' ' || true)
      aliyun_source="http://mirrors.aliyun.com/centos/"
      official_source="http://mirror.centos.org/centos/"
      ;;
    *)
      say "未知系统，无法执行切换源脚本。"
      return 0
      ;;
  esac
  while true; do
    case "${ID:-}" in
      ubuntu) say "Ubuntu 更新源切换脚本" ;;
      debian) say "Debian 更新源切换脚本" ;;
      centos) say "CentOS 更新源切换脚本" ;;
    esac
    say "------------------------"
    say "1. 切换到阿里云源"
    say "2. 切换到官方源"
    say "------------------------"
    say "3. 备份当前更新源"
    say "4. 还原初始更新源"
    say "5. 国内软件源列表（推荐）"
    say "6. 国外软件源列表（推荐）"
    say "------------------------"
    say "0. 返回上一级"
    say "88. 完全退出"
    say "------------------------"
    read -r -p "$(prompt_c "请选择操作 [0-6, 88]: ")" choice || return 0
    nav_88 "$choice"
    case "$choice" in
      1)
        say "将先备份当前源，再切换到阿里云源：$aliyun_source。"
        tb_confirm "将先备份当前源，再切换到阿里云源（$aliyun_source），确定吗" || continue
        tb_dry "备份 /etc/apt/sources.list（或 CentOS-Base.repo）；把源地址换成 $aliyun_source" && continue
        case "${ID:-}" in
          ubuntu|debian) cp /etc/apt/sources.list /etc/apt/sources.list.bak; sed -i "s|$initial_source|$aliyun_source|g" /etc/apt/sources.list ;;
          centos) [ ! -f /etc/yum.repos.d/CentOS-Base.repo.bak ] && cp /etc/yum.repos.d/CentOS-Base.repo /etc/yum.repos.d/CentOS-Base.repo.bak; sed -i "s|^baseurl=.*$|baseurl=$aliyun_source|g" /etc/yum.repos.d/CentOS-Base.repo ;;
        esac
        say "已切换到阿里云源。"
        ;;
      2)
        say "将先备份当前源，再切换到官方源：$official_source。"
        tb_confirm "将先备份当前源，再切换到官方源（$official_source），确定吗" || continue
        tb_dry "备份当前源；把源地址换成 $official_source" && continue
        case "${ID:-}" in
          ubuntu|debian) cp /etc/apt/sources.list /etc/apt/sources.list.bak; sed -i "s|$initial_source|$official_source|g" /etc/apt/sources.list ;;
          centos) [ ! -f /etc/yum.repos.d/CentOS-Base.repo.bak ] && cp /etc/yum.repos.d/CentOS-Base.repo /etc/yum.repos.d/CentOS-Base.repo.bak; sed -i "s|^baseurl=.*$|baseurl=$official_source|g" /etc/yum.repos.d/CentOS-Base.repo ;;
        esac
        say "已切换到官方源。"
        ;;
      3)
        tb_dry "备份当前更新源为 /etc/apt/sources.list.bak 或 /etc/yum.repos.d/CentOS-Base.repo.bak" && continue
        case "${ID:-}" in
          ubuntu|debian) cp /etc/apt/sources.list /etc/apt/sources.list.bak ;;
          centos)
            if [ ! -f /etc/yum.repos.d/CentOS-Base.repo.bak ]; then cp /etc/yum.repos.d/CentOS-Base.repo /etc/yum.repos.d/CentOS-Base.repo.bak; else say "备份已存在，无需重复备份。"; fi
            ;;
        esac
        say "已备份当前更新源。"
        ;;
      4)
        tb_dry "从 .bak 还原初始更新源" && continue
        case "${ID:-}" in
          ubuntu|debian) cp /etc/apt/sources.list.bak /etc/apt/sources.list ;;
          centos) cp /etc/yum.repos.d/CentOS-Base.repo.bak /etc/yum.repos.d/CentOS-Base.repo ;;
        esac
        say "已还原初始更新源。"
        ;;
      5)
        tb_run_remote "bash <(curl -sSL https://raw.githubusercontent.com/SuperManito/LinuxMirrors/main/ChangeMirrors.sh)"
        ;;
      6)
        tb_run_remote "bash <(curl -sSL https://linuxmirrors.cn/main.sh) --abroad"
        ;;
      0) break ;;
      *) say "无效的选择，请重新输入。" ;;
    esac
  done
}

# ----- 系统工具 20：定时任务管理 -----
tb_sys_20() {
  local sub_choice newquest dingshi weekday hour kquest
  while true; do
    say "定时任务列表"
    if [ "$DRY_RUN" = 1 ]; then say "[DRY RUN] crontab -l"; else crontab -l 2>/dev/null || true; fi
    say ""
    say "操作"
    say "------------------------"
    say "1. 添加定时任务              2. 删除定时任务"
    say "------------------------"
    say "0. 返回上一级选单"
    say "88. 完全退出"
    say "------------------------"
    read -r -p "$(prompt_c "请输入你的选择 [0-2, 88]: ")" sub_choice || return 0
    nav_88 "$sub_choice"
    case "$sub_choice" in
      1)
        read -r -p "请输入新任务的执行命令: " newquest || return 0
        [ -z "$newquest" ] && { say "命令为空，已取消。"; continue; }
        say "------------------------"
        say "1. 每周任务                 2. 每天任务"
        read -r -p "$(prompt_c "请输入你的选择 [1-2, 88]: ")" dingshi || return 0
        nav_88 "$dingshi"
        case "$dingshi" in
          1)
            read -r -p "选择周几执行任务？(0-6，0 代表星期日): " weekday || return 0
            tb_dry "crontab 加：0 0 * * $weekday $newquest" && continue
            (crontab -l 2>/dev/null; echo "0 0 * * $weekday $newquest") | crontab - >/dev/null 2>&1
            say "已添加每周任务。"
            ;;
          2)
            read -r -p "选择每天几点执行任务？（小时，0-23）: " hour || return 0
            tb_dry "crontab 加：0 $hour * * * $newquest" && continue
            (crontab -l 2>/dev/null; echo "0 $hour * * * $newquest") | crontab - >/dev/null 2>&1
            say "已添加每天任务。"
            ;;
          *) break ;;
        esac
        ;;
      2)
        read -r -p "请输入需要删除任务的关键字: " kquest || return 0
        tb_dry "crontab 删掉含关键字 $kquest 的行" && continue
        crontab -l 2>/dev/null | grep -v "$kquest" | crontab -
        say "已删除含关键字 $kquest 的任务。"
        ;;
      0) break ;;
      *) break ;;
    esac
  done
}

# ----- 系统工具 21：ip 开放端口扫描 -----
tb_sys_21() {
  local sub_choice ip4 ip6
  while true; do
    say "ip 端口扫描"
    say "------------------------"
    say "1. ipv4"
    say "2. ipv6"
    say "------------------------"
    say "0. 返回上一级选单"
    say "88. 完全退出"
    say "------------------------"
    read -r -p "$(prompt_c "请输入你的选择 [0-2, 88]: ")" sub_choice || return 0
    nav_88 "$sub_choice"
    case "$sub_choice" in
      1)
        tb_dry "装 nmap（若缺）；nmap -sS -p 1-65535 <你输入的 ipv4>" && continue
        if command -v nmap >/dev/null 2>&1; then
          say "nmap 已存在，无需安装。"
        else
          say "nmap 不存在，开始安装 nmap..."
          tb_install "nmap"
        fi
        while true; do
          read -r -p "请输入你想要扫描的 ipv4（0 返回，88 退出）: " ip4 || return 0
          nav_88 "$ip4"
          if [ "$ip4" = "0" ]; then ip4=""; break; fi
          if [[ $ip4 =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then break; else say "无效的 IPv4 地址，请重新输入。"; fi
        done
        [ -z "$ip4" ] && continue
        sleep 1
        say "开始扫描 ${ip4} 开放的端口，请稍等..."
        nmap -sS -p 1-65535 "$ip4"
        say "${ip4} 端口已扫描完。"
        ;;
      2)
        tb_dry "装 nmap（若缺）；nmap -6 -sS -p 1-65535 <你输入的 ipv6>" && continue
        if command -v nmap >/dev/null 2>&1; then
          say "nmap 已存在，无需安装。"
        else
          say "nmap 不存在，开始安装 nmap..."
          tb_install "nmap"
        fi
        while true; do
          read -r -p "请输入你想要扫描的 ipv6（0 返回，88 退出）: " ip6 || return 0
          nav_88 "$ip6"
          if [ "$ip6" = "0" ]; then ip6=""; break; fi
          if [[ $ip6 =~ ^([0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}$|^::([0-9a-fA-F]{1,4}:){0,5}[0-9a-fA-F]{1,4}$|^([0-9a-fA-F]{1,4}:){1,6}:$|^([0-9a-fA-F]{1,4}:){1,6}::([0-9a-fA-F]{1,4}:){0,4}[0-9a-fA-F]{1,4}$ ]]; then break; else say "无效的 IPv6 地址，请重新输入。"; fi
        done
        [ -z "$ip6" ] && continue
        sleep 1
        say "开始扫描 ${ip6} 开放的端口，请稍等..."
        nmap -6 -sS -p 1-65535 "$ip6"
        say "${ip6} 端口已扫描完。"
        ;;
      0) break ;;
      *) break ;;
    esac
  done
}

# ----- 系统工具 22：服务器资源限制（原脚本无确认；达到阈值会自动关机，本脚本先确认一次） -----
tb_sys_22() {
  local sub_choice
  tb_dry "装依赖 net-tools bc sysstat（若缺）" || tb_install net-tools bc sysstat
  while true; do
    say "服务器资源控制"
    say "------------------------"
    say "当 CPU 或内存或流量达到设置的阈值将采取关机操作"
    say "------------------------"
    say "1. 一键限制 CPU，当 CPU 达到 99% 自动关机"
    say "2. 一键限制内存，内存达到 99% 自动关机"
    say "3. 一键限制流量 1T，流量达到 1T 自动关机"
    say "4. CPU 99%、内存 99%、流量 5T 统一限制"
    say "------------------------"
    say "0. 返回上一级选单"
    say "88. 完全退出"
    say "------------------------"
    read -r -p "$(prompt_c "请输入你的选择 [0-4, 88]: ")" sub_choice || return 0
    nav_88 "$sub_choice"
    case "$sub_choice" in
      1)
        tb_confirm "将下载并运行 eooce 的 check_cpu.sh，并加每 10 分钟一次的 cron；CPU 到 99% 会自动关机，确定吗" || continue
        tb_dry "curl https://raw.githubusercontent.com/eooce/ssh_tool/main/check_cpu.sh -o check_cpu.sh；bash check_cpu.sh；cron 加 */10 * * * * /bin/bash /root/check_cpu.sh" && continue
        curl https://raw.githubusercontent.com/eooce/ssh_tool/main/check_cpu.sh -o check_cpu.sh && chmod +x check_cpu.sh && bash check_cpu.sh
        (crontab -l 2>/dev/null; echo "*/10 * * * * /bin/bash /root/check_cpu.sh >> /root/check_cpu.log 2>&1") | crontab -
        say "Cron 任务已添加。"
        ;;
      2)
        tb_confirm "将下载并运行 eooce 的 check_memory.sh，并加每 10 分钟一次的 cron；内存到 99% 会自动关机，确定吗" || continue
        tb_dry "curl https://raw.githubusercontent.com/eooce/ssh_tool/main/check_memory.sh -o check_memory.sh；bash check_memory.sh；cron 加 */10 * * * * /bin/bash /root/check_memory.sh" && continue
        curl https://raw.githubusercontent.com/eooce/ssh_tool/main/check_memory.sh -o check_memory.sh && chmod +x check_memory.sh && bash check_memory.sh
        (crontab -l 2>/dev/null; echo "*/10 * * * * /bin/bash /root/check_memory.sh >> /root/check_cpu.log 2>&1") | crontab -
        say "Cron 任务已添加。"
        ;;
      3)
        tb_confirm "将下载并运行 eooce 的 check_traffic.sh，并加每 10 分钟一次的 cron；流量到 1T 会自动关机，确定吗" || continue
        tb_dry "curl https://raw.githubusercontent.com/eooce/ssh_tool/main/check_traffic.sh -o check_traffic.sh；bash check_traffic.sh；cron 加 */10 * * * * /bin/bash /root/check_traffic.sh" && continue
        curl https://raw.githubusercontent.com/eooce/ssh_tool/main/check_traffic.sh -o check_traffic.sh && chmod +x check_traffic.sh && bash check_traffic.sh
        (crontab -l 2>/dev/null; echo "*/10 * * * * /bin/bash /root/check_traffic.sh >> /root/check_traffic.log 2>&1") | crontab -
        say "Cron 任务已添加。"
        ;;
      4)
        tb_confirm "将下载并运行 eooce 的 check.sh，并加每 10 分钟一次的 cron；CPU/内存到 99% 或流量到 5T 会自动关机，确定吗" || continue
        tb_dry "curl https://raw.githubusercontent.com/eooce/ssh_tool/main/check.sh -o check.sh；bash check.sh；cron 加 */10 * * * * /bin/bash /root/check.sh" && continue
        curl https://raw.githubusercontent.com/eooce/ssh_tool/main/check.sh -o check.sh && chmod +x check.sh && bash check.sh
        (crontab -l 2>/dev/null; echo "*/10 * * * * /bin/bash /root/check.sh >> /root/check.log 2>&1") | crontab -
        say "Cron 任务已添加。"
        ;;
      0) break ;;
      *) break ;;
    esac
  done
}

# ----- 系统工具 23：系统时区调整 -----
tb_sys_23() {
  local sub_choice current_timezone current_time
  while true; do
    if [ -f /etc/alpine-release ]; then
      if [ ! -f /etc/timezone ]; then
        tb_dry "apk add tzdata；设时区 Asia/Shanghai" && return 0
        apk add --no-cache tzdata
        cp /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
        echo "Asia/Shanghai" > /etc/timezone
        current_timezone=$(cat /etc/timezone)
      else
        current_timezone=$(cat /etc/timezone)
      fi
    else
      if [ "$DRY_RUN" = 1 ]; then current_timezone="<当前时区>"; else current_timezone=$(timedatectl show --property=Timezone --value 2>/dev/null || echo "未知"); fi
    fi
    say "系统时间信息"
    say ""
    current_time=$(date +"%Y-%m-%d %H:%M:%S")
    say "当前系统时区：$current_timezone"
    say "当前系统时间：$current_time"
    say ""
    say "时区切换"
    say "亚洲------------------------"
    say " 1. 中国上海时间              2. 中国香港时间"
    say " 3. 日本东京时间              4. 韩国首尔时间"
    say " 5. 新加坡时间                6. 印度加尔各答时间"
    say " 7. 阿联酋迪拜时间            8. 澳大利亚悉尼时间"
    say "欧洲------------------------"
    say "11. 英国伦敦时间             12. 法国巴黎时间"
    say "13. 德国柏林时间             14. 俄罗斯莫斯科时间"
    say "15. 荷兰尤特赖赫特时间       16. 西班牙马德里时间"
    say "美洲------------------------"
    say "21. 美国西部时间             22. 美国东部时间"
    say "23. 加拿大时间               24. 墨西哥时间"
    say "25. 巴西时间                 26. 阿根廷时间"
    say "------------------------"
    say " 0. 返回上一级选单"
    say "88. 完全退出"
    say "------------------------"
    read -r -p "$(prompt_c "请输入你的选择 [0-8, 11-16, 21-26, 88]: ")" sub_choice || return 0
    nav_88 "$sub_choice"
    case "$sub_choice" in
      1) tb_dry "timedatectl set-timezone Asia/Shanghai" && continue; timedatectl set-timezone Asia/Shanghai ;;
      2) tb_dry "timedatectl set-timezone Asia/Hong_Kong" && continue; timedatectl set-timezone Asia/Hong_Kong ;;
      3) tb_dry "timedatectl set-timezone Asia/Tokyo" && continue; timedatectl set-timezone Asia/Tokyo ;;
      4) tb_dry "timedatectl set-timezone Asia/Seoul" && continue; timedatectl set-timezone Asia/Seoul ;;
      5) tb_dry "timedatectl set-timezone Asia/Singapore" && continue; timedatectl set-timezone Asia/Singapore ;;
      6) tb_dry "timedatectl set-timezone Asia/Kolkata" && continue; timedatectl set-timezone Asia/Kolkata ;;
      7) tb_dry "timedatectl set-timezone Asia/Dubai" && continue; timedatectl set-timezone Asia/Dubai ;;
      8) tb_dry "timedatectl set-timezone Australia/Sydney" && continue; timedatectl set-timezone Australia/Sydney ;;
      11) tb_dry "timedatectl set-timezone Europe/London" && continue; timedatectl set-timezone Europe/London ;;
      12) tb_dry "timedatectl set-timezone Europe/Paris" && continue; timedatectl set-timezone Europe/Paris ;;
      13) tb_dry "timedatectl set-timezone Europe/Berlin" && continue; timedatectl set-timezone Europe/Berlin ;;
      14) tb_dry "timedatectl set-timezone Europe/Moscow" && continue; timedatectl set-timezone Europe/Moscow ;;
      15) tb_dry "timedatectl set-timezone Europe/Amsterdam" && continue; timedatectl set-timezone Europe/Amsterdam ;;
      16) tb_dry "timedatectl set-timezone Europe/Madrid" && continue; timedatectl set-timezone Europe/Madrid ;;
      21) tb_dry "timedatectl set-timezone America/Los_Angeles" && continue; timedatectl set-timezone America/Los_Angeles ;;
      22) tb_dry "timedatectl set-timezone America/New_York" && continue; timedatectl set-timezone America/New_York ;;
      23) tb_dry "timedatectl set-timezone America/Vancouver" && continue; timedatectl set-timezone America/Vancouver ;;
      24) tb_dry "timedatectl set-timezone America/Mexico_City" && continue; timedatectl set-timezone America/Mexico_City ;;
      25) tb_dry "timedatectl set-timezone America/Sao_Paulo" && continue; timedatectl set-timezone America/Sao_Paulo ;;
      26) tb_dry "timedatectl set-timezone America/Argentina/Buenos_Aires" && continue; timedatectl set-timezone America/Argentina/Buenos_Aires ;;
      0) break ;;
      *) break ;;
    esac
  done
}

# ----- 系统工具 24：iptables 一键转发（跑别人脚本，tb_run_remote 会先亮出完整命令并确认） -----
tb_sys_24() {
  tb_run_remote "wget --no-check-certificate -qO natcfg.sh https://raw.githubusercontent.com/arloor/iptablesUtils/master/natcfg.sh && bash natcfg.sh"
}

# ----- 系统工具 25：NAT 批量 SSH 连接测试 -----
tb_sys_25() {
  local common_ip line name port password ssh_output
  say "初始化环境..."
  tb_install sshpass
  read -r -p "请输入要连接的 ipv4/ipv6 地址: " common_ip || return 0
  [ -z "$common_ip" ] && { say "地址为空，已取消。"; return 0; }
  tb_dry "用 nano 编辑 server.txt（每行：名字 端口 密码 起始端口 结束端口），再逐行 sshpass 测试连通性" && return 0
  say "即将进入 nano 编辑器，请添加 NAT 小鸡配置信息。"
  sleep 1
  echo -e "# 示例配置: \n# ex1 20001 8a2a7f65c 30001 30025" > server.txt
  nano -w server.txt
  say "进入测试中，请稍等..."
  if [ -f "server.txt" ]; then
    mapfile -t lines < "server.txt"
    for line in "${lines[@]}"; do
      if [[ "$line" == \#* || -z "$line" ]]; then continue; fi
      name=$(echo "$line" | awk '{print $1}')
      port=$(echo "$line" | awk '{print $2}')
      password=$(echo "$line" | awk '{print $3}')
      ssh_output=$(sshpass -p "$password" ssh -p "$port" -o ConnectTimeout=5 "root@$common_ip" "echo Connection successful!" 2>&1 || true)
      if [[ "$ssh_output" == *successful* ]]; then
        say "$name $port connect successful"
      else
        say "$name $port connect failed"
      fi
    done
  else
    say "未找到 server.txt 配置文件。"
    return 0
  fi
  rm -f server.txt
}

# ----- 系统工具 80：留言板 -----
# 原脚本用硬编码的共享密码直连一台公共留言板服务器；本脚本不存任何密码，
# 改为运行时让用户自己输入留言板密码（只用于本次连接，不保存）。
tb_sys_80() {
  local leave_message nicheng neirong password
  tb_install sshpass
  say "留言板（连到公共留言板服务器看留言、写留言）。"
  read -r -s -p "请输入留言板密码: " password; echo ""
  [ -z "$password" ] && { say "密码为空，已取消。"; return 0; }
  tb_dry "sshpass -p *** ssh liaotian123@8.8.8.8 cat /home/liaotian123/liaotian.txt（只读看留言）" && return 0
  say "留言板"
  say "------------------------"
  sshpass -p "${password}" ssh -o StrictHostKeyChecking=no "liaotian123@8.8.8.8" "cat '/home/liaotian123/liaotian.txt'"
  say ""
  say "------------------------"
  read -r -p "是否要留言？(y/n): " leave_message || return 0
  if [ "$leave_message" = "y" ] || [ "$leave_message" = "Y" ]; then
    read -r -p "输入你的昵称: " nicheng || return 0
    read -r -p "输入你的聊天内容: " neirong || return 0
    sshpass -p "${password}" ssh -o StrictHostKeyChecking=no "liaotian123@8.8.8.8" "echo -e '${nicheng}: ${neirong}' >> '/home/liaotian123/liaotian.txt'"
    say "已添加留言："
    say "${nicheng}: ${neirong}"
    say ""
  else
    say "您选择了不留言。"
  fi
  say "留言板操作完成。"
}

# ----- 系统工具 99：重启服务器（原脚本无确认，本脚本先确认一次） -----
tb_sys_99() {
  say "正在重启服务器，即将断开 SSH 连接。"
  tb_confirm "确定现在重启服务器吗" || return 0
  tb_dry "reboot" && return 0
  reboot
}

# ----- 测试脚本合集（原脚本主菜单 13 项，独立入口；这里作为 VPS工具箱第三组） -----
# 全部是“拉别人脚本就地运行”，tb_run_remote 会先亮出完整命令、问一次确认，dry-run 只打印。
tb_test_1() { tb_run_remote "bash <(curl -Ls https://cdn.jsdelivr.net/gh/missuo/OpenAI-Checker/openai.sh)"; }
tb_test_2() { tb_run_remote "bash <(curl -L -s check.unlock.media)"; }
tb_test_3() { tb_install wget; tb_run_remote "wget -qO- https://github.com/yeahwu/check/raw/main/check.sh | bash"; }
tb_test_4() { tb_run_remote "bash <(curl -Ls IP.Check.Place)"; }
tb_test_5() { tb_run_remote "bash <(curl -Lso- https://git.io/superspeed_uxh)"; }
tb_test_6() { tb_run_remote "curl nxtrace.org/nt |bash; nexttrace --fast-trace --tcp"; }
tb_test_7() { tb_run_remote "curl https://raw.githubusercontent.com/ludashi2020/backtrace/main/install.sh -sSf | sh"; }
tb_test_8() { tb_run_remote "curl https://raw.githubusercontent.com/zhucaidan/mtr_trace/main/mtr_trace.sh | bash"; }
tb_test_9() { tb_install wget; tb_run_remote "wget -qO- git.io/besttrace | bash"; }
tb_test_10() { tb_run_remote "curl -sL yabs.sh | bash -s -- -i -5"; }
tb_test_11() { tb_run_remote "bash <(curl -sL bash.icu/gb5)"; }
tb_test_12() { tb_run_remote "curl -Lso- bench.sh | bash"; }
tb_test_13() { tb_run_remote "curl -L https://gitlab.com/spiritysdx/za/-/raw/main/ecs.sh -o ecs.sh && chmod +x ecs.sh && bash ecs.sh"; }

# ----- 甲骨文专区 1：一键闲置机器活跃 -----
# 原脚本做法：curl 拉 GitLab 的 oalive.sh，chmod +x 后运行。
# 前置条件（已核对 oalive.sh 原文，2023.09.24 版，460 行）：不需要 Oracle API key；
# 它是在本机装 CPU/内存/带宽占用服务防闲置回收（CPU 占用约 20–25%，或 BOINC docker），
# 需要 root + systemd，支持 Debian/Ubuntu/CentOS 等；运行后它自己有安装/卸载/更新菜单。
tb_oci_1() {
  say "一键闲置机器活跃：拉取 spiritysdx 的 oalive.sh 并运行，在本机装 CPU/内存/带宽占用服务，防止甲骨文闲置回收。"
  say "注意：不需要 Oracle API key；但它会在本机产生持续占用（CPU 约 20–25%），需要 root + systemd。"
  tb_run_remote "curl -L https://gitlab.com/spiritysdx/Oracle-server-keep-alive-script/-/raw/main/oalive.sh -o oalive.sh && chmod +x oalive.sh && bash oalive.sh"
}

# ----- 甲骨文专区 2：开启 ROOT 密码登录（原脚本无确认，本脚本先确认一次） -----
tb_oci_2() {
  local pswd
  say "开启 ROOT 密码登录：将设 ROOT 密码，并把 sshd_config 的 PermitRootLogin / PasswordAuthentication 改为 yes，重启 sshd。"
  tb_confirm "确定开启 ROOT 密码登录吗" || return 0
  read -r -s -p "请设置你的 root 密码: " pswd; echo ""
  [ -z "$pswd" ] && { say "密码为空，已取消。"; return 0; }
  tb_dry "echo root:*** | chpasswd；sshd_config 改 PermitRootLogin yes / PasswordAuthentication yes；service sshd restart" && return 0
  echo "root:$pswd" | chpasswd
  sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/g' /etc/ssh/sshd_config
  sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication yes/g' /etc/ssh/sshd_config
  service sshd restart
  say "root 登录设置完毕，请断开连接使用 root + 密码登录。"
}

# ----- 甲骨文专区 3：一键 DD 重装系统（原脚本自带备份提示 + 预计耗时 + Y/N 确认） -----
tb_oci_3() {
  local choice sys_choice xitong vpspasswd
  say "请备份数据，将为你重装系统，预计花费 15 分钟。"
  read -r -p "确定继续吗？(Y/N): " choice || return 0
  case "$choice" in
    [Yy])
      while true; do
        read -r -p "请选择要重装的系统:  1. Debian12 | 2. Ubuntu20.04 : " sys_choice || return 0
        case "$sys_choice" in
          1) xitong="-d 12"; break ;;
          2) xitong="-u 20.04"; break ;;
          *) say "无效的选择，请重新输入。" ;;
        esac
      done
      read -r -s -p "请输入你重装后的密码: " vpspasswd; echo ""
      [ -z "$vpspasswd" ] && { say "密码为空，已取消。"; return 0; }
      tb_dry "装 wget；bash <(wget --no-check-certificate -qO- 'https://raw.githubusercontent.com/MoeClub/Note/master/InstallNET.sh') $xitong -v 64 -p *** -port 22" && return 0
      tb_install wget
      bash <(wget --no-check-certificate -qO- 'https://raw.githubusercontent.com/MoeClub/Note/master/InstallNET.sh') $xitong -v 64 -p "$vpspasswd" -port 22
      ;;
    [Nn]) say "已取消。" ;;
    *) say "无效的选择，请输入 Y 或 N。" ;;
  esac
}

# ----- 甲骨文专区 4：安装 R 探长刷机（原脚本自带封号警告 + 三步前置 + y 确认，原样保留） -----
tb_oci_4() {
  local confirm pid_tail pid_java tail_running java_running
  say "温馨提醒：自动抢机属于官方禁止行为，可能会造成封号现象，如因刷机造成封号，与本人无关！"
  say "开始执行此任务前请确认以下 3 步是否操作完成。"
  say ""
  say "1：请确保你的服务器 9527 端口可用，故此一键开机也不适合 NAT 小鸡"
  say ""
  say "2：获取 R 探长机器人对应的 username 和 password，机器人获取链接 https://t.me/radiance_helper_bot，使用 /raninfo 命令随机生成"
  say ""
  say "3：获取甲骨文云 api 密钥下载文件并复制内容保存，获取方式在甲骨文云控制台右上角头像——我的概要信息里"
  say ""
  read -r -p "确定要继续吗？[y/n]: " confirm || return 0
  say ""
  if [[ "$confirm" =~ ^[Yy]$ ]]; then
    tb_dry "装依赖 iptables wget nano + Java；放行 9527 端口；下载 sh_client_bot.sh（semicons/java_oci_manage 最新 release）并运行；随后按原脚本流程配 client_config 再执行抢机" && return 0
    say "开始安装依赖..."
    tb_install iptables wget nano
    tb_install_java
    iptables -A INPUT -p tcp --dport 9527 -j ACCEPT
    mkdir -p rtbot && cd rtbot
    wget -O sh_client_bot.sh https://github.com/semicons/java_oci_manage/releases/latest/download/sh_client_bot.sh && chmod +x sh_client_bot.sh && bash sh_client_bot.sh
    while true; do
      pid_tail=$(ps aux | grep '[t]ail' | awk '{print $2}' || true)
      pid_java=$(ps aux | grep '[j]ava' | grep -v 'grep' | awk '{print $2}' || true)
      tail_running=true
      java_running=true
      if [ -n "$pid_tail" ]; then
        kill $pid_tail
        say "已结束 PID 为 ${pid_tail} 的 tail 进程。"
        tail_running=false
      fi
      if [ -n "$pid_java" ]; then
        kill $pid_java
        say "已结束 PID 为 ${pid_java} 的 java 进程。"
        java_running=false
      fi
      if [ "$tail_running" = false ] && [ "$java_running" = false ]; then break; fi
      sleep 5
    done
    sleep 2
    say ""
    say "等待完成以下步骤，请完成后再确认"
    say ""
    say "1：获取 R 探长机器人对应的 username 和 password，机器人获取链接 https://t.me/radiance_helper_bot"
    say ""
    say "2：获取甲骨文云 api 密钥下载文件并复制内容保存，获取方式在甲骨文云控制台右上角头像——我的概要信息里"
    say ""
    say "3：将甲骨文云 api 密钥文件上传至 root 目录内，并复制文件路径保存，api 密钥最后一行的路径改为此路径"
    say ""
    read -r -p "是否已完成以上步骤？[y/n]: " confirm || return 0
    sleep 1
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
      chmod +x /root/rtbot/client_config
      say ""
      say "即将打开 /root/rtbot/client_config 配置文件进行编辑。"
      say ""
      say "键盘上下键定位，将 api 密钥（注意最后一行的路径），username，password 粘贴到指定位置"
      say ""
      say "编辑完成后，请按顺序输入命令（Ctrl+O, Enter, Ctrl+X）保存退出"
      sleep 2
      say ""
      read -r -p "是否清楚以上步骤？[y/n]: " confirm || return 0
      if [[ "$confirm" =~ ^[Yy]$ ]]; then
        sleep 1
        nano "/root/rtbot/client_config"
        say "client_config 配置更新成功。"
        sleep 1
        say "开始执行抢机..."
        bash sh_client_bot.sh
        sleep 3
        say "正在后台执行抢机中，可关闭 SSH，开机成功会在 R 探长 bot 上提醒..."
        sleep 3
      else
        say "请重新执行，正在退出..."
        sleep 1
        rm -rf /root/rtbot
      fi
    else
      say "已取消操作，正在退出..."
      rm -rf /root/rtbot
      sleep 2
    fi
  else
    say "已取消操作，正在退出..."
    sleep 2
  fi
}

# ----- 甲骨文专区 5：卸载 R 探长刷机 -----
tb_oci_5() {
  tb_confirm "将杀掉 r_client.jar 进程并删除 /root/rtbot，确定卸载 R 探长刷机吗" || return 0
  tb_dry "kill -9 r_client.jar 进程；rm -rf /root/rtbot" && return 0
  ps -ef | grep r_client.jar | grep -v grep | awk '{print $2}' | xargs -r kill -9
  rm -rf /root/rtbot
  say "卸载完毕..."
}

# ---------- VPS工具箱子菜单 ----------
menu_sys_tools() {
  local choice=""
  while true; do
    say ""
    say_title "========== VPS工具箱 - 系统工具 =========="
    say " 1. 设置脚本启动快捷键         9. 禁用 ROOT 账户创建新账户"
    say " 2. 修改 ROOT 密码              10. 切换优先 ipv4/ipv6"
    say " 3. 开启 ROOT 密码登录          11. 查看端口占用状态"
    say " 4. 禁用修改 ROOT 密码          12. 修改虚拟内存大小"
    say " 5. 开放所有端口                13. 用户/密码生成器"
    say " 6. 修改 SSH 连接端口           14. 用户管理"
    say " 7. 优化 DNS 地址               15. NAT 小鸡一键重装系统"
    say " 8. 一键重装系统                16. 开启 BBR3 加速"
    say "17. 防火墙高级管理器            23. 系统时区调整"
    say "18. 修改主机名                  24. iptables 一键转发"
    say "19. 切换系统更新源              25. NAT 批量 SSH 连接测试"
    say "20. 定时任务管理"
    say "21. ip 开放端口扫描"
    say "22. 服务器资源限制"
    say "------------------------"
    say "80. 留言板"
    say "------------------------"
    say "99. 重启服务器"
    say "------------------------"
    say " 0. 返回 VPS工具箱"
    say "88. 完全退出"
    say "------------------------"
    read -r -p "$(prompt_c "请输入你的选择 [0-25, 80, 99, 88]: ")" choice || return 0
    nav_88 "$choice"
    case "$choice" in
      1) tb_sys_1 ;;
      2) tb_sys_2 ;;
      3) tb_sys_3 ;;
      4) tb_sys_4 ;;
      5) tb_sys_5 ;;
      6) tb_sys_6 ;;
      7) tb_sys_7 ;;
      8) tb_sys_8 ;;
      9) tb_sys_9 ;;
      10) tb_sys_10 ;;
      11) tb_sys_11 ;;
      12) tb_sys_12 ;;
      13) tb_sys_13 ;;
      14) tb_sys_14 ;;
      15) tb_sys_15 ;;
      16) tb_sys_16 ;;
      17) tb_sys_17 ;;
      18) tb_sys_18 ;;
      19) tb_sys_19 ;;
      20) tb_sys_20 ;;
      21) tb_sys_21 ;;
      22) tb_sys_22 ;;
      23) tb_sys_23 ;;
      24) tb_sys_24 ;;
      25) tb_sys_25 ;;
      80) tb_sys_80 ;;
      99) tb_sys_99 ;;
      0) return 0 ;;
      *) say "无效的输入！" ;;
    esac
  done
}

menu_test_scripts() {
  local choice=""
  while true; do
    say ""
    say_title "========== VPS工具箱 - 测试脚本合集 =========="
    say "---- IP 及解锁状态检测 -------"
    say " 1. ChatGPT 解锁状态检测"
    say " 2. Region 流媒体解锁测试"
    say " 3. yeahwu 流媒体解锁检测"
    say " 4. xykt_IP 质量体检脚本"
    say ""
    say "---- 网络线路测速 -----------"
    say " 5. Superspeed 三网测速"
    say " 6. nxtrace 快速回程测试"
    say " 7. ludashi2020 三网线路测试"
    say " 8. mtr_trace 三网回程线路测试"
    say " 9. besttrace 三网回程延迟路由测试"
    say ""
    say "---- 硬件性能测试 -----------"
    say "10. yabs 性能测试"
    say "11. icu/gb5 CPU 性能测试脚本"
    say ""
    say "---- 综合性测试 -------------"
    say "12. bench 性能测试"
    say "13. spiritysdx 融合怪测评"
    say ""
    say "---------------------------"
    say " 0. 返回 VPS工具箱"
    say "88. 完全退出"
    say "---------------------------"
    read -r -p "$(prompt_c "请输入你的选择 [0-13, 88]: ")" choice || return 0
    nav_88 "$choice"
    case "$choice" in
      1) tb_test_1 ;;
      2) tb_test_2 ;;
      3) tb_test_3 ;;
      4) tb_test_4 ;;
      5) tb_test_5 ;;
      6) tb_test_6 ;;
      7) tb_test_7 ;;
      8) tb_test_8 ;;
      9) tb_test_9 ;;
      10) tb_test_10 ;;
      11) tb_test_11 ;;
      12) tb_test_12 ;;
      13) tb_test_13 ;;
      0) return 0 ;;
      *) say "无效的输入！" ;;
    esac
  done
}

menu_oracle() {
  local choice=""
  while true; do
    say ""
    say_title "========== VPS工具箱 - 甲骨文专区 =========="
    say " 1. 一键闲置机器活跃（装 CPU/内存/带宽占用防回收，不需 API key，需 systemd）"
    say " 2. 开启 ROOT 密码登录"
    say "------------------------"
    say " 3. 一键 DD 重装系统（Debian 12 / Ubuntu 20.04）"
    say "------------------------"
    say " 4. 安装 R 探长刷机"
    say " 5. 卸载 R 探长刷机"
    say "------------------------"
    say " 0. 返回 VPS工具箱"
    say "88. 完全退出"
    say "------------------------"
    read -r -p "$(prompt_c "请输入你的选择 [0-5, 88]: ")" choice || return 0
    nav_88 "$choice"
    case "$choice" in
      1) tb_oci_1 ;;
      2) tb_oci_2 ;;
      3) tb_oci_3 ;;
      4) tb_oci_4 ;;
      5) tb_oci_5 ;;
      0) return 0 ;;
      *) say "无效的输入！" ;;
    esac
  done
}

menu_toolbox() { # VPS工具箱：主菜单 12 进来；三组：系统工具 / 测试脚本合集 / 甲骨文专区
  local choice=""
  while true; do
    say ""
    say_title "========== VPS工具箱 =========="
    say "跑别人脚本的项会先亮出完整命令、问一次确认再运行；重装/改 ROOT/改 SSH/重启等高危项都有确认，选 N 即停。"
    say " 1) 系统工具"
    say " 2) 测试脚本合集"
    say " 3) 甲骨文专区"
    say_exit " 0) 返回主菜单"
    say_exit "88) 完全退出"
    read -r -p "$(prompt_c "选个分组 [0-3, 88]: ")" choice || return 0
    nav_88 "$choice"
    case "$choice" in
      1) menu_sys_tools ;;
      2) menu_test_scripts ;;
      3) menu_oracle ;;
      0) return 0 ;;
      *) say "没这个选项，选 0-3 或 88。" ;;
    esac
  done
}

# ---------- 菜单 ----------
main_menu() {
  local choice=""
  while true; do
    load_state
    say ""
    say_title "========== 节点管理器（脚本版本 $SCRIPT_VERSION）=========="
    say_info "节点一：$(inst_summary 1) | 节点二：$(inst_summary 2)"
    say_info "当前操作：节点$INST"
    if [ "$HAS_NODE" = 1 ]; then
      say_info "当前节点：$PORT 端口，跳跃 ${HOP_RANGE:-未开启}，SNI $SNI"
      say "  1) 查看当前节点"
      say "  2) 修改主端口"
      say "  3) 修改跳跃端口"
      say "  4) 修改混淆（类型/密码）"
      say "  5) 修改证书"
      say "  6) 修改伪装域名（SNI）"
      say "  7) 重新部署（覆盖当前节点）"
      say "  8) 卸载节点"
      say ""
      say_ext "  ── 扩展节点（与 HY2 独立，各用自己的端口与凭据）──"
      say_ext "  9) Mieru 管理（Mihomo/Clash、Alto X）"
      say_ext "  10) Sudoku 管理（仅 Mihomo/Clash）"
      say_ext "  11) Snell 管理（Alto X/Surge 可用）"
      say_info "  扩展节点：$(ext_summary)"
      say "  12) VPS工具箱（系统工具 / 测试脚本 / 甲骨文专区）"
      say "  13) 更新脚本到最新版"
      say "  14) 切换节点（当前：节点$INST）"
      say_ext "  15) Reality 管理（VLESS+Vision，sing-box）"
      say_exit "  0) 退出"
      say_exit " 88) 完全退出"
      read -r -p "$(prompt_c "选个操作 [0-15, 88]: ")" choice || break
      nav_88 "$choice"
      case "$choice" in
        1) print_node ;;
        2) mod_port ;;
        3) mod_hopping ;;
        4) mod_obfs ;;
        5) mod_cert ;;
        6) mod_sni ;;
        7) do_deploy ;;
        8) do_uninstall ;;
        9) menu_mieru ;;
        10) menu_sudoku ;;
        11) menu_snell ;;
        15) menu_reality ;;
        12) menu_toolbox ;;
        13) update_script ;;
        14) switch_instance ;;
        0) break ;;
        *) say "没这个选项，选 0-15 或 88。" ;;
      esac
    else
      say_info "这台机器上还没有节点。"
      say "  1) 部署新节点"
      say ""
      say_ext "  ── 扩展节点（与 HY2 独立，各用自己的端口与凭据）──"
      say_ext "  9) Mieru 管理（Mihomo/Clash、Alto X）"
      say_ext "  10) Sudoku 管理（仅 Mihomo/Clash）"
      say_ext "  11) Snell 管理（Alto X/Surge 可用）"
      say_info "  扩展节点：$(ext_summary)"
      say "  12) VPS工具箱（系统工具 / 测试脚本 / 甲骨文专区）"
      say "  13) 更新脚本到最新版"
      say "  14) 切换节点（当前：节点$INST）"
      say_ext "  15) Reality 管理（VLESS+Vision，sing-box）"
      say_exit "  0) 退出"
      say_exit " 88) 完全退出"
      read -r -p "$(prompt_c "选个操作 [0-15, 88]: ")" choice || break
      nav_88 "$choice"
      case "$choice" in
        1) do_deploy ;;
        9) menu_mieru ;;
        10) menu_sudoku ;;
        11) menu_snell ;;
        15) menu_reality ;;
        12) menu_toolbox ;;
        13) update_script ;;
        14) switch_instance ;;
        0) break ;;
        *) say "没这个选项，选 0、1、9-15 或 88。" ;;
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
  INST="1"
  set_instance
  EXT_DIR=/etc/hy2-ext
  [ "$DRY_RUN" = 1 ] && EXT_DIR="./hy2-dryrun/ext"
  if [ "$DRY_RUN" = 0 ] && [ "$(id -u)" != 0 ]; then
    say "请用 root 运行：sudo bash deploy-hy2.sh"; exit 1
  fi
  command -v curl >/dev/null || { say "缺 curl，先装：apt-get install -y curl"; exit 1; }
  command -v openssl >/dev/null || { say "缺 openssl，先装：apt-get install -y openssl"; exit 1; }
  if [ "$DRY_RUN" = 1 ] || [ "$do_deploy_flag" = 1 ]; then
    do_deploy
  else
    self_install || true
    main_menu
  fi
}

if [ -z "${HY2_NO_MAIN:-}" ]; then main "$@"; fi
