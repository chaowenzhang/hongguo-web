FROM node:22-bookworm-slim

ENV NODE_ENV=production \
    TZ=Asia/Shanghai \
    BIND_HOST=0.0.0.0 \
    PORT=8000 \
    HG_OPEN_BROWSER=false \
    HONGGUO_DATA_DIR=/app/data \
    HONGGUO_DOWNLOAD_DIR=/app/download \
    EMBY_LIBRARY_DIR=/app/library \
    EMBY_QUALITY=1080p \
    EMBY_SYNC_INTERVAL_MIN=360

WORKDIR /app

COPY package.json ./
COPY server ./server
COPY web ./web
COPY LICENSE ./

# 不会被 bind mount 覆盖的默认配置副本，供入口脚本在挂载目录为空时补齐
RUN mkdir -p /app/.defaults /app/data /app/download /app/library \
    && cp /app/server/config/config.json /app/.defaults/config.json \
    && chown -R node:node /app

COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod 0755 /usr/local/bin/docker-entrypoint.sh

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:8000/health').then(r=>r.json()).then(j=>process.exit(j.ok?0:1)).catch(()=>process.exit(1))"

# 入口脚本以 root 做初始化（补配置、修属主），再用 setpriv 降权到 node 启动服务
ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["node", "server/src/main.js"]
