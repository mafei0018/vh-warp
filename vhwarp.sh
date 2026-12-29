#!/bin/bash

LOG_FILE="/var/log/warp-gost/vhwarp.log"
mkdir -p /var/log/warp-gost
source /usr/local/bin/warp-common.sh

log() {
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

check_warp_svc() {
    if ! pgrep -x "warp-svc" > /dev/null; then
        echo "❌ 错误: warp-svc 未运行"
        return 1
    fi
    return 0
}

wait_for_connected() {
    local max_attempts=${1:-60}
    local count=0
    while [ $count -lt $max_attempts ]; do
        local status
        status=$(warp-cli --accept-tos status 2>/dev/null)
        echo "$status" >> "$LOG_FILE"
        if echo "$status" | grep -q "Connected" 2>/dev/null; then
            return 0
        fi
        echo -n "."
        sleep 3
        count=$((count + 1))
    done
    return 1
}

wait_for_registration() {
    local i=0
    while [ $i -lt 30 ]; do
        if warp-cli --accept-tos registration show 2>/dev/null | grep -q "Device ID"; then
            echo ""
            return 0
        fi
        echo -n "."
        sleep 2
        i=$((i + 1))
    done
    echo ""
    return 1
}

clean_config() {
    echo "🧹 正在清理旧配置..."
    log "清理旧配置..."
    warp-cli --accept-tos disconnect > /dev/null 2>&1 || true
    if has_registration; then
        warp-cli --accept-tos registration delete >> "$LOG_FILE" 2>&1 || true
        if ! wait_for_registration_deleted 30; then
            echo "❌ 旧注册删除超时，请稍后重试"
            log "旧注册删除未在 30 秒内完成"
            return 1
        fi
    fi
    return 0
}

begin_configuration() {
    if ! acquire_warp_lock 30; then
        echo "❌ 另一个 WARP 配置或恢复操作正在进行，请稍后重试"
        return 1
    fi
}

finish_configuration() {
    echo "MONITORING" > /var/log/warp-gost/health-state.txt
    rm -f /var/log/warp-gost/health-failure-since.txt
    release_warp_lock
}

configure_free() {
    echo ""
echo "📡 正在配置 WARP 免费版..."
echo "📡 协议: MASQUE"

    if ! check_warp_svc; then
        return 1
    fi

    local current_type confirm
    current_type=$(get_account_type)
    if [ "$current_type" = "WARP+" ] || [ "$current_type" = "Teams" ]; then
        echo "⚠️ 当前账户为 ${current_type}，切换到 Free 将删除当前设备注册。"
        read -r -p "确认继续？(y/N): " confirm
        if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
            echo "↩️ 已取消"
            return 0
        fi
    fi

    begin_configuration || return 1

    if ! clean_config; then
        finish_configuration
        return 1
    fi
    log "开始配置 WARP Free"

    warp-cli --accept-tos tunnel protocol set MASQUE > /dev/null 2>&1
    sleep 2

    warp-cli --accept-tos registration new > /dev/null 2>&1
    if ! wait_for_registration; then
        echo "❌ 注册失败"
        log "WARP Free 注册失败"
        finish_configuration
        return 1
    fi

    warp-cli --accept-tos mode warp+doh > /dev/null 2>&1
    sleep 1

    warp-cli --accept-tos connect > /dev/null 2>&1
    echo -n "⏳ 正在连接（最长等待 3 分钟）..."
    if wait_for_connected 60; then
        echo ""
        echo "✅ WARP 免费版连接成功 (MASQUE)"
        log "WARP Free 配置成功"
        show_status

        echo ""
        echo "🔍 检查 GOST 代理..."
        if /usr/local/bin/gost-setup.sh start; then
            echo "✅ GOST 代理已启动，端口: 1111"
        else
            echo "❌ GOST 代理启动失败"
        fi
    else
        echo ""
        echo "❌ WARP 连接失败"
        log "WARP Free 连接失败"
        finish_configuration
        return 1
    fi
    finish_configuration
}

configure_teams() {
    echo ""
    echo "🔧 正在配置 Teams / Zero Trust..."
    echo "🔗 从 https://<团队名>.cloudflareaccess.com/warp 获取 Token URL"

    if ! check_warp_svc; then
        return 1
    fi

    read -p "请输入 Teams Token URL: " token_url

    if [ -z "$token_url" ]; then
        echo "❌ Token URL 不能为空"
        return 1
    fi

    begin_configuration || return 1

    if ! clean_config; then
        finish_configuration
        return 1
    fi
    log "开始配置 Teams"

    echo "⏳ 正在注册 Teams Token..."
    if ! warp-cli --accept-tos registration token "$token_url" > /dev/null 2>&1; then
        echo "❌ Teams Token 注册失败，Token 可能已过期"
        log "Teams Token 注册命令失败"
        finish_configuration
        return 1
    fi
    if ! wait_for_registration; then
        echo "❌ Teams 注册超时"
        log "Teams 注册未产生 Device ID"
        finish_configuration
        return 1
    fi
    if [ "$(get_account_type)" != "Teams" ]; then
        echo "❌ 注册未关联到 Teams Organization，请重新获取 Token URL"
        log "Teams 账户类型验证失败"
        finish_configuration
        return 1
    fi

    warp-cli --accept-tos mode warp+doh > /dev/null 2>&1
    sleep 1

    warp-cli --accept-tos connect > /dev/null 2>&1
    echo -n "⏳ 正在连接（最长等待 5 分钟）..."
    if wait_for_connected 100; then
        echo ""
        echo "✅ Teams 连接成功"
        log "Teams 配置成功"
        show_status

        echo ""
        echo "🔍 检查 GOST 代理..."
        if /usr/local/bin/gost-setup.sh start; then
            echo "✅ GOST 代理已启动，端口: 1111"
        else
            echo "❌ GOST 代理启动失败"
        fi
    else
        echo ""
        echo "❌ Teams 连接失败"
        echo ""
        echo "当前状态:"
        warp-cli --accept-tos status
        echo ""
        echo "日志: $LOG_FILE"
        log "Teams 连接失败"
        finish_configuration
        return 1
    fi
    finish_configuration
}

configure_plus() {
    echo ""
    echo "💎 正在配置 WARP+..."

    if ! check_warp_svc; then
        return 1
    fi

    read -p "请输入 WARP+ License Key: " license_key

    if [ -z "$license_key" ]; then
        echo "❌ License Key 不能为空"
        return 1
    fi

    begin_configuration || return 1

    if ! clean_config; then
        finish_configuration
        return 1
    fi
    log "开始配置 WARP+"

    warp-cli --accept-tos registration new > /dev/null 2>&1
    if ! wait_for_registration; then
        echo "❌ 注册失败"
        log "WARP+ 注册失败"
        finish_configuration
        return 1
    fi

    if ! warp-cli --accept-tos registration license "$license_key" > /dev/null 2>&1; then
        echo "❌ License 应用失败，请检查 Key 或设备数量限制"
        log "WARP+ License 命令失败"
        finish_configuration
        return 1
    fi
    sleep 2
    if [ "$(get_account_type)" != "WARP+" ]; then
        echo "❌ License 未生效，当前注册不是 WARP+"
        log "WARP+ 账户类型验证失败"
        finish_configuration
        return 1
    fi

    warp-cli --accept-tos mode warp+doh > /dev/null 2>&1
    sleep 1

    warp-cli --accept-tos connect > /dev/null 2>&1
    echo -n "⏳ 正在连接（最长等待 3 分钟）..."
    if wait_for_connected 60; then
        echo ""
        echo "✅ WARP+ 连接成功"
        log "WARP+ 配置成功"
        show_status

        echo ""
        echo "🔍 检查 GOST 代理..."
        if /usr/local/bin/gost-setup.sh start; then
            echo "✅ GOST 代理已启动，端口: 1111"
        else
            echo "❌ GOST 代理启动失败"
        fi
    else
        echo ""
        echo "❌ WARP+ 连接失败"
        log "WARP+ 连接失败"
        finish_configuration
        return 1
    fi
    finish_configuration
}

show_status() {
    echo ""
    echo "========================================"
    echo "  📊 当前状态"
    echo "========================================"
    warp-cli --accept-tos status
    echo ""
    local reg_info
    reg_info=$(warp-cli --accept-tos registration show 2>/dev/null)
    if echo "$reg_info" | grep -q "Organization"; then
        echo "👥 账户类型: Teams (Zero Trust)"
    elif echo "$reg_info" | grep -qE "Premium|Unlimited|WARP[+]"; then
        echo "💎 账户类型: WARP+"
    elif echo "$reg_info" | grep -q "Device ID"; then
        echo "📡 账户类型: WARP 免费版"
    else
        echo "⭕ 账户类型: 未配置"
    fi
    echo ""
    if pgrep -x "gost" > /dev/null; then
        echo "✅ GOST 代理: 运行中（端口 1111）"
    else
        echo "⭕ GOST 代理: 已停止"
    fi
    echo "========================================"
    echo ""
}

reset_config() {
    echo "🔄 正在重置配置..."

    if ! check_warp_svc; then
        return 1
    fi

    read -p "确认重置？(y/n): " confirm
    if [ "$confirm" != "y" ] && [ "$confirm" != "Y" ]; then
        echo "↩️ 已取消"
        return 0
    fi

    begin_configuration || return 1

    log "重置配置"
    warp-cli --accept-tos disconnect > /dev/null 2>&1 || true
    sleep 2
    warp-cli --accept-tos registration delete > /dev/null 2>&1 || true
    sleep 2

    echo "✅ 配置已重置"
    finish_configuration
}
configure_warp_nat() {
    # =====================================================
    # 1. 检查依赖
    # =====================================================
    if ! command -v ip >/dev/null 2>&1 ||
       ! command -v nft >/dev/null 2>&1 ||
       ! command -v sysctl >/dev/null 2>&1; then
        echo "❌ 缺少必要命令：ip、nft 或 sysctl"
        echo "   请安装 iproute2、nftables 和 procps"
        return 1
    fi

    echo ""
    echo "🌐 正在配置 WARP 容器出口 NAT..."
    echo ""

    # =====================================================
    # 2. 检查 eth0 网卡
    # =====================================================
    if ! ip link show dev eth0 >/dev/null 2>&1; then
        echo "❌ 找不到 eth0 网卡"
        return 1
    fi

    # =====================================================
    # 3. 自动获取 eth0 对应的 IPv4 子网
    # =====================================================
    local network
    network=$(ip -4 route show dev eth0 |
        awk '$0 ~ /proto kernel/ {print $1; exit}')

    if [ -z "$network" ]; then
        echo "❌ 无法获取 eth0 的 IPv4 子网路由"
        return 1
    fi

    # 验证获取的网段格式
    if ! printf '%s\n' "$network" |
        grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$'; then
        echo "❌ 获取的 IPv4 子网格式异常：$network"
        return 1
    fi

    # =====================================================
    # 4. 开启 IPv4 转发
    # =====================================================
    echo "🔧 正在检查 IPv4 转发..."

    if [ ! -f /proc/sys/net/ipv4/ip_forward ]; then
        echo "❌ 系统不支持 IPv4 转发"
        return 1
    fi

    if [ "$(cat /proc/sys/net/ipv4/ip_forward)" != "1" ]; then
        if ! sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1; then
            echo "❌ 开启 IPv4 转发失败"
            return 1
        fi
    fi

    if [ "$(cat /proc/sys/net/ipv4/ip_forward)" != "1" ]; then
        echo "❌ IPv4 转发状态验证失败"
        return 1
    fi

    echo "✅ IPv4 转发已开启"

    # =====================================================
    # 5. 检查 WARP 网卡
    # =====================================================
    local warp_iface="CloudflareWARP"

    if ! ip link show dev "$warp_iface" >/dev/null 2>&1; then
        echo "⚠️ 未检测到 $warp_iface 网卡"
        echo "   NAT 规则仍将创建，请确认 WARP 隧道已经建立"
    else
        echo "✅ 检测到 WARP 网卡：$warp_iface"
    fi

    # =====================================================
    # 6. 创建专用 NAT 表
    # =====================================================
    if ! nft list table ip vh_warp_nat >/dev/null 2>&1; then
        if ! nft add table ip vh_warp_nat; then
            echo "❌ 创建 nftables NAT 表失败"
            return 1
        fi
    fi

    # =====================================================
    # 7. 创建 postrouting 链
    # =====================================================
    if ! nft list chain ip vh_warp_nat postrouting >/dev/null 2>&1; then
        if ! nft 'add chain ip vh_warp_nat postrouting {
            type nat hook postrouting priority srcnat;
            policy accept;
        }'; then
            echo "❌ 创建 postrouting 链失败"
            return 1
        fi
    fi

    # =====================================================
    # 8. 清理旧 NAT 规则
    # =====================================================
    # 专用链仅由本功能管理
    if ! nft flush chain ip vh_warp_nat postrouting; then
        echo "❌ 清理旧 NAT 规则失败"
        return 1
    fi

    # =====================================================
    # 9. 添加 WARP 出口 NAT 规则
    # =====================================================
    if ! nft add rule ip vh_warp_nat postrouting \
        ip saddr "$network" \
        oifname "$warp_iface" \
        masquerade; then

        echo "❌ 添加 WARP NAT 规则失败"
        return 1
    fi

    # =====================================================
    # 10. 验证 NAT 规则
    # =====================================================
    local nat_rules

    if ! nat_rules=$(nft list chain ip vh_warp_nat postrouting 2>/dev/null); then
        echo "❌ NAT 规则验证失败"
        return 1
    fi

    if ! printf '%s\n' "$nat_rules" |
        grep -Fq "ip saddr $network" ||
       ! printf '%s\n' "$nat_rules" |
        grep -Fq "oifname \"$warp_iface\"" ||
       ! printf '%s\n' "$nat_rules" |
        grep -Fq "masquerade"; then

        echo "❌ NAT 规则内容验证失败"
        return 1
    fi

    # =====================================================
    # 11. 显示配置结果
    # =====================================================
    local local_ip

    local_ip=$(ip -4 -o addr show dev eth0 |
        awk '{split($4,a,"/"); print a[1]; exit}')

    echo ""
    echo "=========================================="
    echo "       ✅ WARP NAT 配置成功"
    echo "=========================================="
    echo "本机网卡      : eth0"
    echo "本机IPv4     : ${local_ip:-未知}"
    echo "源网段        : $network"
    echo "出口网卡      : $warp_iface"
    echo "NAT 动作      : masquerade"
    echo "IPv4 转发     : 已开启"
    echo "=========================================="
    echo ""

    echo "📋 当前 nftables NAT 规则："
    nft list chain ip vh_warp_nat postrouting

    echo ""

    # =====================================================
    # 12. 写入日志
    # =====================================================
    log "WARP NAT 规则已配置：$network -> $warp_iface masquerade"

    return 0
}

show_warp_nat_status() {
    echo ""
    echo "========================================"
    echo "       🌐 WARP 出口 NAT 状态检测"
    echo "========================================"

    local errors=0
    local container_ip=""
    local network=""
    local rules=""
    local warp_iface="CloudflareWARP"

    # =====================================================
    # 1. 检查必要命令
    # =====================================================
    for cmd in ip nft; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            echo "❌ 缺少命令: $cmd"
            return 1
        fi
    done

    # =====================================================
    # 2. 获取 eth0 信息
    # =====================================================
    if ip link show dev eth0 >/dev/null 2>&1; then
        container_ip=$(ip -4 -o addr show dev eth0 2>/dev/null |
            awk '{split($4,a,"/"); print a[1]; exit}')

        network=$(ip -4 route show dev eth0 2>/dev/null |
            awk '$0 ~ /proto kernel/ {print $1; exit}')
    fi

    echo "本机IPv4: ${container_ip:-未检测到}"
    echo "源网段: ${network:-未检测到}"
    echo "出口网卡: $warp_iface"
    echo ""

    # =====================================================
    # 3. 检查 eth0 网卡
    # =====================================================
    if ip link show dev eth0 >/dev/null 2>&1; then
        if ip link show dev eth0 | grep -qE '<[^>]*UP([,>])'; then
            echo "✅ eth0 网卡: 存在且已启用"
        else
            echo "⚠️ eth0 网卡: 存在但未启用"
            errors=1
        fi
    else
        echo "❌ eth0 网卡: 不存在"
        errors=1
    fi

    # =====================================================
    # 4. 检查 IPv4 转发
    # =====================================================
    if [ -r /proc/sys/net/ipv4/ip_forward ]; then
        if [ "$(cat /proc/sys/net/ipv4/ip_forward)" = "1" ]; then
            echo "✅ IPv4 转发: 已开启"
        else
            echo "❌ IPv4 转发: 未开启"
            errors=1
        fi
    else
        echo "❌ IPv4 转发: 无法读取状态"
        errors=1
    fi

    # =====================================================
    # 5. 检查 WARP 网卡
    # =====================================================
    if ip link show dev "$warp_iface" >/dev/null 2>&1; then
        if ip link show dev "$warp_iface" |
            grep -qE '<[^>]*UP([,>])'; then
            echo "✅ WARP 网卡: 存在且已启用"
        else
            echo "⚠️ WARP 网卡: 存在但未启用"
            errors=1
        fi
    else
        echo "❌ WARP 网卡: 不存在"
        errors=1
    fi

    # =====================================================
    # 6. 检查 nftables NAT 表
    # =====================================================
    if ! nft list table ip vh_warp_nat >/dev/null 2>&1; then
        echo "❌ NAT 表: 不存在"
        echo "❌ postrouting 链: 未创建"
        echo "❌ NAT 规则: 未添加"
        echo "========================================"
        return 1
    fi

    echo "✅ NAT 表: 已创建"

    # =====================================================
    # 7. 检查 postrouting 链
    # =====================================================
    if ! nft list chain ip vh_warp_nat postrouting \
        >/dev/null 2>&1; then
        echo "❌ postrouting 链: 不存在"
        echo "❌ NAT 规则: 未添加"
        echo "========================================"
        return 1
    fi

    echo "✅ postrouting 链: 已创建"

    # =====================================================
    # 8. 获取 NAT 规则
    # =====================================================
    rules=$(nft -a list chain ip vh_warp_nat postrouting 2>/dev/null)

    if [ -z "$rules" ]; then
        echo "❌ NAT 规则: 无法读取或链为空"
        echo "========================================"
        return 1
    fi

    # =====================================================
    # 9. 检查 NAT 规则
    # =====================================================
    local nat_rule_found=0

    if [ -n "$network" ]; then
        if printf '%s\n' "$rules" |
            grep -E 'ip saddr [^ ]+ .*oifname "CloudflareWARP".*masquerade' |
            grep -Fq "ip saddr $network "; then

            nat_rule_found=1
        fi
    fi

    if [ "$nat_rule_found" -eq 1 ]; then
        echo "✅ NAT 规则: 已配置"
    else
        echo "❌ NAT 规则: 未添加或配置不匹配"
        errors=1
    fi

    # =====================================================
    # 10. 显示 NAT 规则
    # =====================================================
    echo ""
    echo "📋 当前 NAT 规则:"
    echo "$rules"
    echo ""

    # =====================================================
    # 11. 最终检测结果
    # =====================================================
    echo "========================================"

    if [ "$errors" -eq 0 ]; then
        echo "       ✅ WARP NAT 状态正常"
    else
        echo "       ⚠️ WARP NAT 存在异常"
    fi

    echo "========================================"
    echo ""

    return "$errors"
}


pushdeer_menu() {
    local pushkey_file="/var/lib/cloudflare-warp/pushdeer.key"

    while true; do
        clear
        echo ""
echo "========================================"
echo "       🔔 PushDeer 断线通知"
echo "========================================"
        echo ""
        local current_key=""
        if [ -f "$pushkey_file" ]; then
            current_key=$(cat "$pushkey_file" 2>/dev/null)
            echo "  ✅ 状态: 已启用"
            echo "  Key:  ${current_key:0:8}..."
        else
            echo "  ⭕ 状态: 未启用"
        fi
        echo ""
        echo "1) 设置 / 更新 PushKey"
        echo "2) 测试推送通知"
        echo "3) 关闭通知"
        echo "0) 返回主菜单"
        echo ""
        echo "========================================"
        read -p "请选择 [0-3]: " choice

        case $choice in
            1)
                echo ""
                read -p "请输入 PushDeer PushKey: " new_key
                if [ -n "$new_key" ]; then
                    echo "$new_key" > "$pushkey_file"
                    echo "📥 PushKey 已保存。"
                    echo "📨 正在发送测试通知..."
                    local encoded_title
                    encoded_title=$(echo -n "vh-warp 已就绪" | python3 -c "import sys,urllib.parse; print(urllib.parse.quote(sys.stdin.read()))" 2>/dev/null || echo "vh-warp")
                    local encoded_body
                    encoded_body=$(echo -n "PushDeer 通知已成功配置！$'\n'从现在开始，WARP 每次断线、重连、急救我都会第一时间告诉你！$'\n'$'\n'祝你网络永不断线！" | python3 -c "import sys,urllib.parse; print(urllib.parse.quote(sys.stdin.read()))" 2>/dev/null || echo "configured")
                    curl -s --max-time 10 "https://api2.pushdeer.com/message/push?pushkey=${new_key}&text=${encoded_title}&desp=${encoded_body}" > /dev/null 2>&1
                    echo "📨 测试通知已发送！"
                    log "PushDeer 已配置"
                fi
                read -p "按回车键继续..."
                ;;
            2)
                if [ ! -f "$pushkey_file" ]; then
                    echo ""
                    echo "⚠️ 尚未配置 PushKey，请先设置。"
                else
                    echo ""
                    echo "📨 正在发送测试通知..."
                    local key
                    key=$(cat "$pushkey_file")
                    local test_title
                    test_title=$(echo -n "测试通知" | python3 -c "import sys,urllib.parse; print(urllib.parse.quote(sys.stdin.read()))" 2>/dev/null || echo "test")
                    local test_body
                    test_body=$(echo -n "如果你收到这条消息，说明 PushDeer 工作正常！$'\n'$'\n'vh-warp 断线监控一切就绪！" | python3 -c "import sys,urllib.parse; print(urllib.parse.quote(sys.stdin.read()))" 2>/dev/null || echo "test ok")
                    curl -s --max-time 10 "https://api2.pushdeer.com/message/push?pushkey=${key}&text=${test_title}&desp=${test_body}" > /dev/null 2>&1
                    echo "📨 测试通知已发送！"
                fi
                read -p "按回车键继续..."
                ;;
            3)
                echo ""
                read -p "确认关闭 PushDeer 通知？(y/n): " confirm
                if [ "$confirm" = "y" ] || [ "$confirm" = "Y" ]; then
                    rm -f "$pushkey_file"
                    echo "🔕 PushDeer 通知已关闭。"
                    log "PushDeer 已关闭"
                else
                    echo "↩️ 已取消"
                fi
                read -p "按回车键继续..."
                ;;
            0)
                return
                ;;
            *)
                echo "⚠️ 无效选择，请重新输入"
                sleep 1
                ;;
        esac
    done
}

show_banner() {
    local current_time
    current_time=$(date +'%Y-%m-%d %H:%M:%S')
    clear
    echo ""
    echo "  ██╗   ██╗██╗  ██╗       ██╗    ██╗ █████╗ ██████╗ ██████╗ "
    echo "  ██║   ██║██║  ██║       ██║    ██║██╔══██╗██╔══██╗██╔══██╗"
    echo "  ██║   ██║███████║       ██║ █╗ ██║███████║██████╔╝██████╔╝"
    echo "  ╚██╗ ██╔╝██╔══██║       ██║███╗██║██╔══██║██╔══██╗██╔═══╝ "
    echo "   ╚████╔╝ ██║  ██║       ╚███╔███╔╝██║  ██║██║  ██║██║     "
    echo "    ╚═══╝  ╚═╝  ╚═╝        ╚══╝╚══╝ ╚═╝  ╚═╝╚═╝  ╚═╝╚═╝     "
    echo ""
    echo "  ─────────────────────────────────────────────────────────"
    echo "    ☁️  Cloudflare WARP 隐私保护 · 网络加速"
    echo "    📂 github.com/uxiaohan/vh-warp    🕐 $current_time"
    echo "    📂 github.com/mafei0018/vh-warp   修改"
    echo "  ─────────────────────────────────────────────────────────"
    echo ""
    echo "  👋 欢迎使用 vh-warp！隐私保护 + 网络加速一步到位"
    echo "     基于 Cloudflare WARP，支持 Free / Plus / Teams"
    echo ""
}
show_menu() {
    show_banner
    local box_w=56
    str_visual_width() {
        printf '%s' "$1" | od -An -v -t u1 | awk '{
            for (i = 1; i <= NF; i++) {
               b = $i + 0
               if (b < 128) n += 1
               else if (b >= 192) n += 2
            }
        } END { print n }'
   }
    str_visual_width() {
        printf '%s' "$1" | od -An -v -t u1 | awk '{
            for (i = 1; i <= NF; i++) {
               b = $i + 0
               if (b < 128) n += 1
               else if (b >= 192) n += 2
             }
         } END { print n }'
   }
    menu_line() {
        local text="$1"
        local w pad
        w=$(str_visual_width "$text")
        pad=$((box_w - 7 - w))          # 左 "  |  "=5，右 " |"=2，共 7
        [ "$pad" -lt 0 ] && pad=0       # 防负值
        local spaces
        spaces=$(printf '%*s' "$pad" '')
        printf '  |  %s%s |\n' "$text" "$spaces"
    }

    draw_line() {
        local c="$1" l="$2" r="$3"
        local n=$((box_w - 4))          # 左 "  "=2 + l=1 + r=1，填充 box_w-4
        local line
        line=$(printf '%*s' "$n" '' | tr ' ' "$c")
        printf '  %s%s%s\n' "$l" "$line" "$r"
    }

    draw_line "=" "+" "+"
menu_line "vh-warp 配置工具"
draw_line "=" "+" "+"
menu_line "1)  WARP 免费版  MASQUE 协议，无需账号"
menu_line "2)  Teams / Zero Trust  输入 Token URL"
menu_line "3)  WARP+(License Key) 输入 License Key"
menu_line "4)  查看当前状态"
menu_line "5)  重置并清理配置"
menu_line "6)  PushDeer 断线通知"
menu_line "7)  配置 WARP 出口 NAT"
menu_line "8)  检查 WARP 出口 NAT 状态"
menu_line "0)  退出"
    draw_line "=" "+" "+"
    echo ""
}

main() {
    while true; do
        show_menu
        read -p "  请选择 [0-8]: " choice

        case $choice in
            1) configure_free ;;
            2) configure_teams ;;
            3) configure_plus ;;
            4) show_status ;;
            5) reset_config ;;
            6) pushdeer_menu ;;
            7) configure_warp_nat ;;
            8) show_warp_nat_status ;;
            0)
                echo "👋 再见！"
                exit 0
                ;;
            *)
                echo "⚠️ 无效选择，请重新输入"
                sleep 1
                ;;
        esac
        read -p "按回车键继续..."
    done
}

main
