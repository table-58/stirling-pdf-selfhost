#!/usr/bin/env bash
# 备份 Stirling PDF 的配置与 OCR 语言包
# 用法： bash scripts/backup.sh [备份目录]
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DIR"

DEST="${1:-$HOME}"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="$DEST/stirling-backup-$STAMP.tar.gz"

if [[ ! -d data ]]; then
  echo "找不到 data/ 目录，请在部署目录内执行" >&2
  exit 1
fi

echo "打包：data/configs 与 data/tessdata"
tar czf "$OUT" \
  --exclude='data/configs/backup' \
  data/configs data/tessdata 2>/dev/null || \
tar czf "$OUT" data/configs

SIZE="$(du -h "$OUT" | cut -f1)"
echo "完成：$OUT（$SIZE）"

cat <<EOF

恢复方法：
  docker compose down
  tar xzf $(basename "$OUT") -C .
  docker compose up -d

注意：data/configs 里含用户数据库与密钥，备份文件请勿上传到公开仓库。
EOF
