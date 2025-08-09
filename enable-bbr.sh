#!/usr/bin/env bash
# Enable BBR + FQ on Debian (11+ OK) - Safe & Idempotent version
set -euo pipefail

log() { printf "%s\n" "[$(date +'%F %T')] $*"; }

require_root() {
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    echo "请用 root 运行：sudo $0"; exit 1
  fi
}

check_kernel() {
  local kv
  kv="$(uname -r | awk -F'[.-]' '{print $1 "." $2}')"
  awk -v kv="$kv" 'BEGIN{
    split(kv,a,"."); v=a[1]*1000+a[2];
    if (v<4009){ exit 1 } else { exit 0 }
  }' || { echo "内核 $kv 太老，BBR 需要 >= 4.9"; exit 1; }
}

write_sysctl_dropin() {
  local f="/etc/sysctl.d/99-bbr.conf"
  cat >"$f" <<'EOF'
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
  log "已写入 $f"
  sysctl -p "$f" >/dev/null
  log "sysctl 已加载"
}

cleanup_sysctl_conf_duplicates() {
  local conf="/etc/sysctl.conf"
  if [[ -f "$conf" ]]; then
    sed -ri \
      -e 's/^[[:space:]]*net\.core\.default_qdisc[[:space:]]*=.*/# & (moved to 99-bbr.conf)/' \
      -e 's/^[[:space:]]*net\.ipv4\.tcp_congestion_control[[:space:]]*=.*/# & (moved to 99-bbr.conf)/' \
      "$conf" || true
  fi
}

ensure_fq_now() {
  command -v tc >/dev/null 2>&1 || { log "未安装 tc（iproute2），跳过即时应用"; return; }
  for dev in $(ls /sys/class/net | grep -vE '^(lo|docker|veth|br-|tun|tap)'); do
    tc qdisc replace dev "$dev" root fq 2>/dev/null && log "已对 $dev 应用 fq"
  done || true
}

verify() {
  local cc avail qdisc
  cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "unknown")
  avail=$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null || echo "")
  qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "unknown")

  log "当前拥塞控制: $cc"
  log "可用拥塞控制: ${avail:-n/a}"
  log "默认 qdisc : $qdisc"

  if [[ "$cc" != "bbr" ]]; then
    echo "警告：拥塞控制不是 bbr，请检查内核/虚拟化是否限制。"
  fi
  if [[ "$qdisc" != "fq" ]]; then
    echo "提示：默认 qdisc 不是 fq，但已尝试对活跃接口应用。"
  fi
}

rollback() {
  log "开始回滚..."
  rm -f /etc/sysctl.d/99-bbr.conf
  sysctl --system >/dev/null || true
  log "已删除 drop-in 配置并重新加载。你可重启或手动恢复接口 qdisc。"
}

usage() {
  cat <<'USAGE'
用法：
  enable-bbr.sh apply      启用 BBR + FQ（幂等）
  enable-bbr.sh verify     显示当前状态
  enable-bbr.sh rollback   回滚（移除 99-bbr.conf 并 reload）
USAGE
}

main() {
  require_root
  case "${1:-apply}" in
    apply)
      check_kernel
      write_sysctl_dropin
      cleanup_sysctl_conf_duplicates
      ensure_fq_now
      verify
      ;;
    verify)
      verify
      ;;
    rollback)
      rollback
      ;;
    *)
      usage; exit 1;;
  esac
}

main "$@"
