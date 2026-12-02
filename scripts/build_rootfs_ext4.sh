#!/usr/bin/env bash
# ==============================================================================
# STM32MP157 Buildroot 根文件系统定制与 ext4 镜像打包脚本（适用于 WSL / Ubuntu）
# 功能：
#   1. 解压 Buildroot 成品 rootfs 压缩包到 Linux 本地文件系统（保留 root 权限与设备节点）
#   2. 修改 /etc/hostname 与 /etc/hosts 为指定学号（自定义 System hostname）
#   3. 修改 /etc/profile 中的 PS1，使串口登录后命令行提示符动态显示主机名
#   4. 打包生成兼容 STM32MP157 Linux 5.4 内核的 ext4 镜像（关闭 mke2fs 1.47 新特性）
#   5. 使用 debugfs 校验镜像内的 /etc/hostname，并可选导出到 Windows 目录供烧录
#
# 用法：
#   sudo bash scripts/build_rootfs_ext4.sh \
#       /mnt/d/QQFiles/buildroot-2020.06-rootfs.tar.bz2 \
#       2023100122 \
#       128 \
#       /mnt/d/QQFiles/rootfs.ext4
# ==============================================================================

set -euo pipefail

ROOTFS_TAR="${1:-/mnt/d/QQFiles/buildroot-2020.06-rootfs.tar.bz2}"
NEW_HOSTNAME="${2:-2023100122}"
IMAGE_SIZE_MB="${3:-128}"
EXPORT_PATH="${4:-/mnt/d/QQFiles/rootfs.ext4}"
OLD_HOSTNAME="ATK-stm32mp1"

WORK_DIR="${HOME}/stm32mp157_rootfs"
EXTRACT_DIR="${WORK_DIR}/rootfs"
OUT_IMG="${WORK_DIR}/rootfs.ext4"

echo "[1/6] 检查依赖工具 (bzip2, mkfs.ext4, debugfs)..."
for cmd in tar bzip2 dd mkfs.ext4 debugfs; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "错误：缺少命令 '$cmd'，请先运行：sudo apt-get update && sudo apt-get install -y bzip2 e2fsprogs"
        exit 1
    fi
done

if [ ! -f "$ROOTFS_TAR" ]; then
    echo "错误：找不到根文件系统压缩包：$ROOTFS_TAR"
    exit 1
fi

echo "[2/6] 解压根文件系统到 Linux 本地目录：$EXTRACT_DIR"
sudo rm -rf "$EXTRACT_DIR"
mkdir -p "$EXTRACT_DIR"
sudo tar -xjvf "$ROOTFS_TAR" -C "$EXTRACT_DIR" >/dev/null

# 自动识别是否多套了一层顶层目录（如 buildroot-2020.06-rootfs/）
if [ -d "${EXTRACT_DIR}/etc" ] && [ -d "${EXTRACT_DIR}/bin" ]; then
    ROOTFS_DIR="$EXTRACT_DIR"
else
    SUBDIR="$(find "$EXTRACT_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    if [ -n "$SUBDIR" ] && [ -d "${SUBDIR}/etc" ]; then
        ROOTFS_DIR="$SUBDIR"
    else
        echo "错误：解压目录中未找到有效的 rootfs（缺少 etc/ 目录）"
        exit 1
    fi
fi
echo "      识别到有效根目录：$ROOTFS_DIR"

echo "[3/6] 修改主机名为：$NEW_HOSTNAME，并更新 /etc/profile 提示符..."
echo "$NEW_HOSTNAME" | sudo tee "${ROOTFS_DIR}/etc/hostname" >/dev/null

if [ -f "${ROOTFS_DIR}/etc/hosts" ]; then
    sudo sed -i "s/${OLD_HOSTNAME}/${NEW_HOSTNAME}/g" "${ROOTFS_DIR}/etc/hosts"
else
    printf "127.0.0.1\tlocalhost\n127.0.1.1\t%s\n" "$NEW_HOSTNAME" | sudo tee "${ROOTFS_DIR}/etc/hosts" >/dev/null
fi

if [ -f "${ROOTFS_DIR}/etc/profile" ]; then
    sudo sed -i "s/export PS1='# '/export PS1='[\\\\u@\\\\h:\\\\w]# '/" "${ROOTFS_DIR}/etc/profile"
fi

echo "      当前 /etc/hostname: $(cat "${ROOTFS_DIR}/etc/hostname")"
echo "      当前 /etc/hosts:"
cat "${ROOTFS_DIR}/etc/hosts"

echo "[4/6] 计算根文件系统占用空间并创建 ${IMAGE_SIZE_MB}MB ext4 镜像..."
USED_MB="$(sudo du -sm "$ROOTFS_DIR" | awk '{print $1}')"
echo "      rootfs 实际占用：${USED_MB} MB，镜像容量：${IMAGE_SIZE_MB} MB"
if [ "$IMAGE_SIZE_MB" -le "$USED_MB" ]; then
    echo "错误：镜像大小 (${IMAGE_SIZE_MB}MB) 小于或等于 rootfs 实际大小 (${USED_MB}MB)，请调大 IMAGE_SIZE_MB"
    exit 1
fi

dd if=/dev/zero of="$OUT_IMG" bs=1M count="$IMAGE_SIZE_MB" status=progress

# 兼容 Linux 5.4 内核与 2020 版 e2fsprogs：关闭 mke2fs 1.47+ 默认启用的新特性
if mkfs.ext4 -O ^metadata_csum_seed,^orphan_file -L rootfs -d "$ROOTFS_DIR" "$OUT_IMG" 2>/dev/null; then
    echo "      已使用 Linux 5.4 兼容选项完成 ext4 打包"
else
    sudo mkfs.ext4 -L rootfs -d "$ROOTFS_DIR" "$OUT_IMG"
fi

echo "[5/6] 使用 debugfs 校验镜像内 /etc/hostname..."
IMG_HOSTNAME="$(sudo debugfs -R "cat /etc/hostname" "$OUT_IMG" 2>/dev/null | tr -d '\r\n')"
echo "      镜像内 /etc/hostname = ${IMG_HOSTNAME}"
if [ "$IMG_HOSTNAME" != "$NEW_HOSTNAME" ]; then
    echo "错误：镜像校验失败，预期 '${NEW_HOSTNAME}'，实际 '${IMG_HOSTNAME}'"
    exit 1
fi

if [ -n "$EXPORT_PATH" ]; then
    echo "[6/6] 导出镜像到：$EXPORT_PATH"
    mkdir -p "$(dirname "$EXPORT_PATH")"
    cp "$OUT_IMG" "$EXPORT_PATH"
fi

echo "全部完成！生成的镜像：$OUT_IMG"
