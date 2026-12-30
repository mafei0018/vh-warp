FROM debian:bookworm-slim AS builder

ENV DEBIAN_FRONTEND=noninteractive
ENV GOST_VERSION=3.2.6
ARG GITHUB_PROXY="" 

RUN apt-get update && apt-get install -y --no-install-recommends \
      curl gnupg ca-certificates iproute2 \
    && curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg | gpg --yes --dearmor -o /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg] https://pkg.cloudflareclient.com/ bookworm main" > /etc/apt/sources.list.d/cloudflare-client.list \
    && apt-get update && apt-get install -y --no-install-recommends cloudflare-mesh \
    && apt-get purge -y curl && apt-get autoremove -y \
    && apt-get clean && rm -rf /var/lib/apt/lists/*  
    
RUN ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime && \
    echo "Asia/Shanghai" > /etc/timezone

RUN ldconfig && \
    setcap cap_setuid,cap_setgid,cap_net_raw,cap_dac_read_search,cap_net_admin,cap_net_bind_service,cap_sys_ptrace+ei  \
    ARCH=$(dpkg --print-architecture) && \
    curl -fsSL -o /tmp/gost.tar.gz \
    "${GITHUB_PROXY}https://github.com/go-gost/gost/releases/download/v${GOST_VERSION}/gost_${GOST_VERSION}_linux_${ARCH}.tar.gz" && \
    tar xzf /tmp/gost.tar.gz -C /usr/local/bin gost && \
    chmod +x /usr/local/bin/gost && rm /tmp/gost.tar.gz && \
    mkdir -p /var/log/warp-gost

COPY entrypoint.sh vhwarp.sh gost-setup.sh log-monitor.sh health-check.sh warp-common.sh /usr/local/bin/

RUN chmod +x /usr/local/bin/entrypoint.sh \
    /usr/local/bin/vhwarp.sh \
    /usr/local/bin/gost-setup.sh \
    /usr/local/bin/log-monitor.sh \
    /usr/local/bin/health-check.sh \
    /usr/local/bin/warp-common.sh && \
    which warp-cli && which warp-svc && which warp-diag && which gost && \
    echo "=== 构建验证通过 ===" && \
    warp-cli --version

EXPOSE 1111

ENV TZ=Asia/Shanghai

HEALTHCHECK --interval=30s --timeout=12s --start-period=60s --retries=3 \
    CMD curl -fsS --max-time 8 --socks5-hostname 127.0.0.1:1111 https://www.cloudflare.com/cdn-cgi/trace | grep -qE '^warp=(on|plus)$'

CMD ["/usr/local/bin/entrypoint.sh"]
