# =============================================================================
# logops Web 镜像 —— 多阶段构建（M3 + 选做①）
#
#   阶段 1 builder：准备并校验运行期产物
#       · 预压缩静态资源（gzip -9），运行期由 gzip_static 直接发 .gz，省 CPU
#       · 在构建阶段就跑一次 `nginx -t`，配置写错立刻 build 失败（fail fast）
#   阶段 2 runtime：只装产物，不带任何构建期工具
#       · 基础镜像 nginx:1.27-alpine（约 74MB；交付镜像实测 73.8MB，满足 < 100MB）
#       · 以非 root（nginx，uid/gid=101）运行
#       · 监听 8080（非特权端口），声明 EXPOSE + HEALTHCHECK
#
# 体积实测见 docs/02-镜像体积对比.md（由 tests/measure-images.sh 生成）
# 为什么不是 alpine + apk add nginx：见 docs/01-镜像与多阶段构建.md 的选型取舍
# =============================================================================

ARG IMAGE_REGISTRY=
ARG NGINX_VERSION=1.27-alpine

# -----------------------------------------------------------------------------
# 阶段 1：构建（不进最终镜像）
# -----------------------------------------------------------------------------
FROM ${IMAGE_REGISTRY}nginx:${NGINX_VERSION} AS builder

ARG NGINX_VERSION

WORKDIR /dist

# 只拷运行期需要的文件；.dockerignore 已把 .env / docs / tests 挡在上下文外
COPY conf/nginx.conf         /dist/etc/nginx/nginx.conf
COPY conf/conf.d/            /dist/etc/nginx/conf.d/
COPY dashboard/              /dist/usr/share/nginx/html/dashboard/
COPY docker/healthcheck.sh   /dist/usr/local/bin/healthcheck.sh

# 1) 静态资源预压缩：-c 输出到独立 .gz 文件（不依赖 busybox 的 -k 支持）
# 2) healthcheck.sh 补执行位（COPY 会带权限，双保险，避免 Windows 克隆丢权限）
# 3) nginx -t 做一次语法与路径校验；失败即终止构建
RUN set -eux; \
    find /dist/usr/share/nginx/html \
         -type f \( -name '*.html' -o -name '*.css' -o -name '*.js' \
                    -o -name '*.json' -o -name '*.svg' \) \
         -exec sh -c 'for f in "$@"; do gzip -9 -c "$f" > "$f.gz"; done' sh {} + ; \
    chmod +x /dist/usr/local/bin/healthcheck.sh; \
    nginx -t -c /dist/etc/nginx/nginx.conf

# -----------------------------------------------------------------------------
# 阶段 2：运行
# -----------------------------------------------------------------------------
FROM ${IMAGE_REGISTRY}nginx:${NGINX_VERSION} AS runtime

ARG NGINX_VERSION

LABEL org.opencontainers.image.title="logops-web" \
      org.opencontainers.image.description="logops 日志分析服务 Web 层：静态看板 + 报告托管" \
      org.opencontainers.image.version="1.0.0" \
      org.opencontainers.image.authors="logops 容器与镜像模块"

# 官方镜像自带的默认站点监听 80 且 root 运行，与我们的配置冲突，先移除
RUN set -eux; \
    rm -f /etc/nginx/conf.d/default.conf; \
    rm -rf /usr/share/nginx/html/*

# 只把产物从构建阶段搬过来，构建期的工具与缓存全部留在 builder 里
COPY --from=builder /dist/ /

# 运行期目录与非 root 权限；随后再验一次配置（最终路径下的真实校验）
RUN set -eux; \
    mkdir -p /usr/share/nginx/html/report /var/log/nginx; \
    chown -R nginx:nginx /usr/share/nginx/html /var/log/nginx; \
    nginx -t; \
    printf 'built=%s base=nginx:%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$NGINX_VERSION" \
        > /etc/logops-build-info

# 健康检查脚本读取的端口（与 listen 保持一致）
ENV HEALTHCHECK_PORT=8080

# ---------------------------------------------------------------- 非 root 运行 --
# nginx:alpine 内置 nginx 用户（uid=gid=101）。master 也以该用户启动，
# 因此容器内 whoami 不是 root（验收项 #8），且不需要任何 capability。
USER nginx

# 非特权端口：非 root 进程无法绑定 <1024；宿主映射由 compose 的 WEB_PORT 决定
EXPOSE 8080

STOPSIGNAL SIGQUIT

# 探针：/healthz（进程与配置存活）+ /dashboard/（挂载资源可读）
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
    CMD ["/usr/local/bin/healthcheck.sh"]

CMD ["nginx", "-g", "daemon off;"]
