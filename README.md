# autousbip-openwrt
https://github.com/pneugebala/autousbip 的 OpenWRT 版，借助 Deepseek 完成改写，并且功能上有点分别。

脚本分自动共享USB或手动共享USB两种版本。自动共享版本，只要插入USB设备，系统自动共享该设备；手动共享版本，需将 USB 设备的 vid:pid 添加到 /etc/autousbip/server.conf 才会被共享。

脚本在 OpenWRT v25.12.6 上测试通过。

# 前置条件
安装以下软件包：usbip，usbip-client，usbip-server，kmod-usbip，kmod-usbip-server，kmod-usbip-client，usbutils

# 使用方法：
1、编译 OpenWRT 时，将代码放入 files 文件夹中编译。

2、已编译固件，将 root/autousbip-openwrt 放入路由，进行 install.sh --server 安装。
