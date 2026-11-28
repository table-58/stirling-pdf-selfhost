#!/usr/bin/env bash
# Stirling PDF 一键部署（Ubuntu / Debian / CentOS）
# 用法：把整个 stirling-pdf-selfhost 目录传到服务器后，在目录内执行
#   sudo bash install.sh
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

say()  { printf '\033[36m%s\033[0m\n' "$*"; }
ok()   { printf '\033[32m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*"; }
die()  { printf '\033[31m%s\033[0m\n' "$*" >&2; exit 1; }

[[ ${EUID} -eq 0 ]] || die "请用 root 运行：sudo bash install.sh"

# ---------- 1. 内存与 swap ----------
say "[1/6] 检查内存"
MEM_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
SWAP_MB=$(awk '/SwapTotal/{printf "%d", $2/1024}' /proc/meminfo)
echo "    物理内存 ${MEM_MB}MB / swap ${SWAP_MB}MB"

if [[ $MEM_MB -lt 2400 ]]; then
  warn "    内存偏小（Stirling PDF 建议 2GB+）。将依赖 swap 兜底，速度会慢一些。"
fi

if [[ $SWAP_MB -lt 1500 ]]; then
  say "    创建 2GB swapfile"
  if [[ ! -f /swapfile ]]; then
    fallocate -l 2G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
  fi
  swapon /swapfile 2>/dev/null || warn "    swapfile 已在使用"
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  sysctl -qw vm.swappiness=20
  ok "    swap 就绪"
fi

# ---------- 2. Docker ----------
say "[2/6] 检查 Docker"
if ! command -v docker >/dev/null 2>&1; then
  warn "    未安装，开始安装（约 1-2 分钟）"
  curl -fsSL https://get.docker.com | sh
fi
docker compose version >/dev/null 2>&1 || die "缺少 docker compose 插件，请先安装 docker-compose-plugin"
systemctl enable --now docker >/dev/null 2>&1 || true
ok "    $(docker --version)"

# ---------- 3. 配置文件 ----------
say "[3/6] 生成配置"
NEW_ENV=0
if [[ ! -f .env ]]; then
  cp .env.example .env
  NEW_ENV=1
fi

# 按实际内存自动设定堆大小，避免 OOM 或浪费
if [[ $NEW_ENV -eq 1 ]]; then
  if   [[ $MEM_MB -lt 2000 ]]; then HEAP=640m;  LIMIT=1000m
  elif [[ $MEM_MB -lt 6000 ]]; then HEAP=1536m; LIMIT=2400m
  else                              HEAP=2048m; LIMIT=3000m
  fi
  sed -i "s|^JVM_MAX_HEAP=.*|JVM_MAX_HEAP=${HEAP}|" .env
  sed -i "s|^CONTAINER_MEM_LIMIT=.*|CONTAINER_MEM_LIMIT=${LIMIT}|" .env
  ok "    已按 ${MEM_MB}MB 内存自动设定：堆 ${HEAP} / 容器上限 ${LIMIT}"
else
  ok "    沿用已有 .env（未覆盖你的修改）"
fi


# ---------- 4. 数据目录 ----------
say "[4/6] 准备数据目录"
mkdir -p data/configs data/logs data/pipeline data/tessdata
chmod -R 777 data
ok "    ./data 已就绪（配置、日志、OCR 语言包都在这里，删容器不丢）"

# ---------- 5. 启动 ----------
say "[5/6] 拉镜像并启动（首次约 300-600MB 下载）"
docker compose pull
docker compose up -d

say "    等待服务就绪（首次启动 60-120 秒）"
for i in $(seq 1 60); do
  if curl -fsS -o /dev/null "http://127.0.0.1:${APP_PORT:-8080}/" 2>/dev/null; then
    ok "    已就绪"
    break
  fi
  sleep 3
  [[ $i -eq 60 ]] && { warn "    超时，查看日志：docker compose logs -f --tail=80"; exit 1; }
done

# ---------- 6. 结果 ----------
say "[6/6] 完成"
IP=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || echo "服务器IP")
PORT=$(grep -E '^APP_PORT=' .env | cut -d= -f2)
BIND=$(grep -E '^APP_BIND=' .env | cut -d= -f2)

echo "  本机访问 : http://127.0.0.1:${PORT}"
echo

if [[ "$BIND" == "0.0.0.0" ]]; then
  cat <<EOF
  公网访问 : http://${IP}:${PORT}
  提示：若打不开，去云厂商控制台的安全组放行 ${PORT} 端口。

EOF
else
  cat <<EOF
  当前是 APP_BIND=${BIND}，公网直接访问 IP:端口 打不开，这是有意的（PDF 工具栏裸奔在公网很危险）。

  想用自己的网址访问，二选一：
    A. 在自己电脑上执行 SSH 隧道，最安全，不动防火墙：
         ssh -L ${PORT}:127.0.0.1:${PORT} root@${IP}
       然后本机浏览器打开 http://localhost:${PORT}

    B. 对外公开：把 .env 里的 APP_BIND 改成 0.0.0.0，执行
         docker compose up -d
       再去控制台安全组放行 ${PORT}，访问 http://${IP}:${PORT}
       务必先注册管理员账号，否则任何人都能用你的服务器。

    C. 有域名的话，按 docs/03 配域名 + nginx 反向代理 + HTTPS（最推荐）

EOF
fi

cat <<EOF
  常用命令：
    docker compose logs -f --tail=100     看日志
    docker compose restart                重启
    docker compose pull && docker compose up -d   更新
    docker stats stirling-pdf             看实际内存占用
    改完 .env 一定要 docker compose up -d 才生效

EOF
