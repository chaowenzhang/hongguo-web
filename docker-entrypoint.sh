#!/bin/sh
set -e

CONFIG_DIR=/app/server/config
DEFAULT_CONFIG=/app/.defaults/config.json

# 宿主机 bind mount 的 config 目录会覆盖镜像里的 /app/server/config；
# 首次启动且缺少 config.json 时，从内置副本补一份，避免启动即退出。
if [ ! -f "$CONFIG_DIR/config.json" ] && [ -f "$DEFAULT_CONFIG" ]; then
  mkdir -p "$CONFIG_DIR"
  cp "$DEFAULT_CONFIG" "$CONFIG_DIR/config.json"
  echo "[entrypoint] 已写入默认 config.json 到 $CONFIG_DIR"
fi

# 容器内应用以 node(uid 1000) 运行；把持久化目录的属主修正为 1000，
# 保证账号/会话/Emby 状态、解密缓存、服务端下载、Emby 媒体库都能写入宿主机挂载目录。
for d in "$CONFIG_DIR" "${HONGGUO_DATA_DIR:-/app/data}" "${HONGGUO_DOWNLOAD_DIR:-/app/download}" "${EMBY_LIBRARY_DIR:-/app/library}"; do
  mkdir -p "$d" 2>/dev/null || true
  if ! chown -R 1000:1000 "$d" 2>/dev/null; then
    echo "[entrypoint] WARN: chown $d 失败（挂载盘可能不支持修改属主），继续启动" >&2
  fi
done

exec setpriv --reuid=1000 --regid=1000 --init-groups -- "$@"
