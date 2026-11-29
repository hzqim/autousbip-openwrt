#!/bin/sh
# install.sh — 将 autousbip 部署到 OpenWrt 25.10
# 用法：
#   ./install.sh --server      仅安装服务端
#   ./install.sh --client      仅安装客户端
#   ./install.sh --all         安装服务端 + 客户端
#   ./install.sh --uninstall   卸载（保留 /etc/autousbip/*.conf）
#
# 修复要点（相对首版）：
#   - 用 tr -d '\r' + cp 替代 install，兼容 busybox
#   - 复制时剥离 CRLF，避免 "#!/bin/sh: not found"
#   - 仅当 init 脚本存在时才 enable/restart，避免 "Command failed"
#   - usbipd 前台运行，交给 procd 管理（不加 -D）
#   - init 中额外启动 watchdog instance 兜底热插拔丢事件

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ETC="/etc/autousbip"
SBIN="/usr/local/sbin"
INITD="/etc/init.d"
HOTPLUG_USB="/etc/hotplug.d/usb"
MODULES_D="/etc/modules.d"

MODE="all"
UNINSTALL=0

for arg in "$@"; do
    case "$arg" in
        --server)    MODE="server" ;;
        --client)    MODE="client" ;;
        --all)       MODE="all" ;;
        --uninstall) UNINSTALL=1 ;;
        *) echo "未知参数: $arg" >&2; exit 2 ;;
    esac
done

[ "$(id -u)" -eq 0 ] || { echo "必须以 root 运行" >&2; exit 1; }

# 复制可执行脚本：剥离 CRLF + 设权限。busybox 没有 install applet。
# $1=src $2=dst $3=mode
copy_file() {
    mkdir -p "$(dirname "$2")" || return 1
    tr -d '\r' < "$1" > "$2"        || return 1
    chmod "$3" "$2"                 || return 1
    return 0
}

# 复制配置：目标已存在则不覆盖，保证升级不丢用户配置。
# $1=src $2=dst
copy_conf() {
    if [ -f "$2" ]; then
        chmod 0644 "$2"
        return 0
    fi
    tr -d '\r' < "$1" > "$2" || return 1
    chmod 0644 "$2"
    return 0
}

init_action() {
    _act="$1"; _name="$2"
    [ -x "$INITD/$_name" ] || return 0
    "$INITD/$_name" "$_act" >/dev/null 2>&1 || true
}

check_cmds_server() {
    for cmd in usbip modprobe logger; do
        command -v "$cmd" >/dev/null 2>&1 || {
            echo "缺少命令: $cmd，请先安装 usbip / usbip-server / kmod-usbip-server" >&2
            exit 1
        }
    done
    command -v usbipd >/dev/null 2>&1 || {
        echo "缺少 usbipd，请先安装 usbip-server 包" >&2
        exit 1
    }
}

check_cmds_client() {
    for cmd in usbip modprobe logger; do
        command -v "$cmd" >/dev/null 2>&1 || {
            echo "缺少命令: $cmd，请先安装 usbip / usbip-client / kmod-usbip-client" >&2
            exit 1
        }
    done
}

install_server() {
    echo "==> 安装服务端"
    check_cmds_server
    mkdir -p "$ETC" "$SBIN" "$INITD" "$HOTPLUG_USB" "$MODULES_D"

    copy_file "$SCRIPT_DIR/server/autousbip-server"    "$SBIN/autousbip-server"           0755 || { echo "复制 dispatcher 失败" >&2; exit 1; }
    copy_file "$SCRIPT_DIR/server/99-autousbip-server" "$HOTPLUG_USB/99-autousbip-server" 0755 || { echo "复制 hotplug 钩子失败" >&2; exit 1; }

    # procd init：usbipd 前台 + watchdog instance
    cat > "$INITD/autousbip-server" <<'INIT'
#!/bin/sh /etc/rc.common
# autousbip-server — USB/IP 服务端
# 两个 procd instance：
#   1) usbipd    前台运行，由 procd 管理 respawn
#   2) watchdog  每 5 秒扫描 /sys/bus/usb/devices，兜底 hotplug 丢事件

START=90
STOP=10
USE_PROCD=1

start_service() {
    modprobe usbip-core 2>/dev/null
    modprobe usbip-host 2>/dev/null

    _usbipd="$(command -v usbipd)"
    [ -n "$_usbipd" ] || {
        logger -t autousbip-server "usbipd not found"
        return 1
    }

    procd_open_instance usbipd
    procd_set_param command "$_usbipd"
    procd_set_param respawn 3600 5 5
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_close_instance

    if [ -x /usr/local/sbin/autousbip-server ]; then
        procd_open_instance watchdog
        procd_set_param command /usr/local/sbin/autousbip-server watchdog
        procd_set_param respawn 3600 5 5
        procd_set_param stdout 1
        procd_set_param stderr 1
        procd_close_instance
    fi

    # 开机先扫一遍已插入设备
    [ -x /usr/local/sbin/autousbip-server ] && /usr/local/sbin/autousbip-server boot
}

service_triggers() {
    procd_add_reload_trigger "autousbip"
}
INIT
    chmod 0755 "$INITD/autousbip-server"

    echo "usbip-core" > "$MODULES_D/60-usbip-core"
    echo "usbip-host" > "$MODULES_D/61-usbip-host"

    copy_conf "$SCRIPT_DIR/config/server.conf.example" "$ETC/server.conf.example"
    if [ ! -f "$ETC/server.conf" ]; then
        copy_conf "$SCRIPT_DIR/config/server.conf.example" "$ETC/server.conf"
        echo " 已创建 $ETC/server.conf（请编辑）"
    fi
}

install_client() {
    echo "==> 安装客户端"
    check_cmds_client
    mkdir -p "$ETC" "$SBIN" "$INITD" "$MODULES_D"

    copy_file "$SCRIPT_DIR/client/autousbip-client" "$SBIN/autousbip-client" 0755 || { echo "复制 client 失败" >&2; exit 1; }

    cat > "$INITD/autousbip-client" <<'INIT'
#!/bin/sh /etc/rc.common
# autousbip-client — USB/IP 客户端（轮询远端并自动 attach）

START=95
STOP=10
USE_PROCD=1

start_service() {
    modprobe vhci-hcd 2>/dev/null

    procd_open_instance autousbip-client
    procd_set_param command /usr/local/sbin/autousbip-client
    procd_set_param respawn 3600 10 0
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_close_instance
}
INIT
    chmod 0755 "$INITD/autousbip-client"

    echo "vhci-hcd" > "$MODULES_D/62-vhci-hcd"

    copy_conf "$SCRIPT_DIR/config/client.conf.example" "$ETC/client.conf.example"
    if [ ! -f "$ETC/client.conf" ]; then
        copy_conf "$SCRIPT_DIR/config/client.conf.example" "$ETC/client.conf"
        echo " 已创建 $ETC/client.conf（请编辑）"
    fi
}

reload_and_enable() {
    echo "==> 重载服务"

    if [ -x "$INITD/autousbip-server" ]; then
        "$INITD/autousbip-server" enable >/dev/null 2>&1 || true
        if [ "$MODE" = "all" ] || [ "$MODE" = "server" ]; then
            "$INITD/autousbip-server" restart
        fi
    fi
    if [ -x "$INITD/autousbip-client" ]; then
        "$INITD/autousbip-client" enable >/dev/null 2>&1 || true
        if [ "$MODE" = "all" ] || [ "$MODE" = "client" ]; then
            "$INITD/autousbip-client" restart
        fi
    fi
}

do_uninstall() {
    echo "==> 停止并禁用服务"
    init_action stop    autousbip-client
    init_action disable autousbip-client
    init_action stop    autousbip-server
    init_action disable autousbip-server

    echo "==> 删除文件"
    rm -f "$SBIN/autousbip-server" \
          "$SBIN/autousbip-client" \
          "$INITD/autousbip-server" \
          "$INITD/autousbip-client" \
          "$HOTPLUG_USB/99-autousbip-server" \
          "$MODULES_D/60-usbip-core" \
          "$MODULES_D/61-usbip-host" \
          "$MODULES_D/62-vhci-hcd"

    echo "注意：$ETC/*.conf 未被删除，如需彻底清理请手动删除"
    [ -d "$ETC" ] && ls -1 "$ETC" 2>/dev/null | sed 's/^/ /'
}

if [ "$UNINSTALL" -eq 1 ]; then
    do_uninstall
    echo "==> 卸载完成"
    exit 0
fi

case "$MODE" in
    server) install_server ;;
    client) install_client ;;
    all)    install_server; install_client ;;
esac

reload_and_enable

cat <<EOF
完成。请编辑配置文件：
  服务端: $ETC/server.conf
  客户端: $ETC/client.conf
然后重启对应服务：
  /etc/init.d/autousbip-server restart
  /etc/init.d/autousbip-client restart
查看日志：
  logread -e autousbip
EOF
