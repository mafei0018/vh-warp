FROM debian:bookworm-slim AS builder

# ==============================
# 1. 构建参数
# ==============================
ARG DEBIAN_FRONTEND=noninteractive
ARG GITHUB_PROXY=""
ARG GOST_VERSION=3.2.6

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=Asia/Shanghai

# ==============================
# 2. 安装 WARP、系统依赖和 GOST
# ==============================
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        curl \
        gnupg \
        ca-certificates \
        procps \
        iproute2 \
        nftables \
        dbus \
        tzdata \
        libcap2-bin \
        libnss3-tools \
        libpcap0.8 \
        libtss2-esys-3.0.2-0 \
        libtss2-tctildr0 && \
    \
    mkdir -p /usr/share/keyrings && \
    curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg \
        -o /tmp/cloudflare-warp.gpg && \
    gpg --yes --dearmor \
        -o /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg \
        /tmp/cloudflare-warp.gpg && \
    rm -f /tmp/cloudflare-warp.gpg && \
    \
    echo "deb [signed-by=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg] https://pkg.cloudflareclient.com/ bookworm main" \
        > /etc/apt/sources.list.d/cloudflare-client.list && \
    \
    apt-get update && \
    apt-get install -y --no-install-recommends cloudflare-mesh && \
    apt-mark manual cloudflare-mesh && \
    echo "=== WARP 包版本 ===" && \
    dpkg-query -W -f='${Version}\n' cloudflare-mesh && \
    echo "=== WARP 安装文件 ===" && \
   dpkg -L cloudflare-mesh && \
   echo "=== WARP 命令路径 ===" && \
   command -v warp-cli && \
   command -v warp-svc
    \
    # 设置时区
    ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime && \
    echo "Asia/Shanghai" > /etc/timezone && \
    \
    # 配置 WARP 服务权限
    ldconfig && \
    WARP_SVC="$(command -v warp-svc)" && \
    setcap cap_setuid,cap_setgid,cap_net_raw,cap_dac_read_search,cap_net_admin,cap_net_bind_service,cap_sys_ptrace+ei "$WARP_SVC" && \
    getcap "$WARP_SVC" && \
    \
    # 下载并安装 GOST
    ARCH="$(dpkg --print-architecture)" && \
    curl -fsSL -o /tmp/gost.tar.gz \
        "${GITHUB_PROXY}https://github.com/go-gost/gost/releases/download/v${GOST_VERSION}/gost_${GOST_VERSION}_linux_${ARCH}.tar.gz" && \
    tar xzf /tmp/gost.tar.gz -C /usr/local/bin gost && \
    chmod +x /usr/local/bin/gost && \
    rm -f /tmp/gost.tar.gz && \
    \
    # 创建日志目录
    mkdir -p /var/log/warp-gost && \
    \
    # 删除仅用于构建的工具
    apt-get purge -y --auto-remove \
        gnupg \
        libcap2-bin && \
    \
    # 清理 APT 缓存和索引
    apt-get clean && \
    rm -rf /var/lib/apt/lists/* \
           /var/cache/apt/archives/* \
           /tmp/* \
           /var/tmp/*

# ==============================
# 3. 复制启动和管理脚本
# ==============================
COPY entrypoint.sh \
     vhwarp.sh \
     gost-setup.sh \
     log-monitor.sh \
     health-check.sh \
     warp-common.sh \
     /usr/local/bin/

# ==============================
# 4. 脚本权限及构建验证
# ==============================
RUN set -x && \
    echo "=== 检查脚本文件 ===" && \
    ls -l /usr/local/bin/ && \
    chmod +x \
        /usr/local/bin/entrypoint.sh \
        /usr/local/bin/vhwarp.sh \
        /usr/local/bin/gost-setup.sh \
        /usr/local/bin/log-monitor.sh \
        /usr/local/bin/health-check.sh \
        /usr/local/bin/warp-common.sh && \
    echo "=== 检查 WARP 命令 ===" && \
    for cmd in warp-cli warp-svc warp-diag; do \
        if command -v "$cmd"; then \
            echo "[OK] $cmd 存在"; \
        else \
            echo "[缺失] $cmd 未找到"; \
        fi; \
    done && \
    echo "=== 检查 GOST 命令 ===" && \
    if command -v gost; then \
        echo "[OK] GOST 已安装"; \
    else \
        echo "[缺失] GOST 未安装"; \
    fi && \
    echo "=== 检查版本 ===" && \
    if command -v warp-cli >/dev/null 2>&1; then \
        warp-cli --version; \
    fi && \
    if command -v gost >/dev/null 2>&1; then \
        gost -V; \
    fi && \
    echo "=== 构建验证完成 ==="

# ==============================
# 5. 端口配置
# ==============================
EXPOSE 1111

# ==============================
# 6. 健康检查
# ==============================
HEALTHCHECK \
    --interval=30s \
    --timeout=12s \
    --start-period=60s \
    --retries=3 \
    CMD curl -fsS \
        --max-time 8 \
        --socks5-hostname 127.0.0.1:1111 \
        https://www.cloudflare.com/cdn-cgi/trace \
        | grep -qE '^warp=(on|plus)$'

# ==============================
# 7. 容器启动
# ==============================
CMD ["/usr/local/bin/entrypoint.sh"]

