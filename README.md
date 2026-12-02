# STM32MP157 Buildroot 根文件系统定制与 EMMC 烧录实战

本项目记录了在 **Windows + WSL (Ubuntu)** 环境下，基于 Buildroot 根文件系统为 **正点原子 STM32MP157D** 嵌入式开发套件定制系统主机名（`System hostname` 设置为学号 `2023100122`）、制作 `ext4` 根文件系统镜像、通过 **STM32CubeProgrammer** 烧写至开发板 **EMMC** 并在串口终端成功启动验证的完整流程与关键配置文件。

---

## 目录结构

```text
.
├── README.md                                  # 完整实现流程、原理说明与排坑记录
├── .gitignore                                 # 忽略 *.ext4 / *.tar.bz2 / *.stm32 等大体积二进制镜像
├── configs/                                   # 定制后的根文件系统关键配置文件
│   └── etc/
│       ├── hostname                           # 系统主机名（2023100122）
│       ├── hosts                              # 本地主机映射（127.0.1.1 2023100122）
│       ├── profile                            # 串口登录后的 Shell 提示符 PS1='[\u@\h:\w]# '
│       ├── inittab                            # BusyBox init 初始化流程（读取 /etc/hostname 并启动串口 getty）
│       ├── fstab                              # 文件系统挂载配置
│       ├── issue                              # 串口登录欢迎标语
│       └── init.d/
│           └── rcS                            # 开机服务遍历启动脚本
├── flashlayout/                               # STM32CubeProgrammer EMMC 烧录分区表 (.tsv)
│   ├── atk_emmc-stm32mp157d-atk-qt.tsv        # 正点原子原始 EMMC 分区表（替换同名镜像使用）
│   └── atk_emmc-stm32mp157d-atk-buildroot.tsv # 直接指向 rootfs.ext4 的 EMMC 分区表
└── scripts/
    ├── build_rootfs_ext4.sh                   # WSL/Ubuntu 一键解压、修改配置、打包 ext4 与校验脚本
    └── official/
        └── create_emmc_from_flashlayout.sh    # 正点原子固件包附带的 EMMC 镜像制作参考脚本
```

---

## 一、实验目标与环境

* **实验目标**：构建/定制适用于 STM32MP157 的 Buildroot 根文件系统，将其打包烧写到开发板 EMMC 中并正常运行，使系统主机名（`System hostname`）在串口终端显示为个人学号 **`2023100122`**。
* **硬件平台**：正点原子 STM32MP157D 嵌入式开发套件（内置 EMMC + USB_OTG 烧录口 + USB_TTL 调试串口）
* **宿主机环境**：
  * Windows 11 + **WSL (Ubuntu)**
  * **STM32CubeProgrammer v2.5.0**（USB DFU 烧录至 EMMC）
  * **MobaXterm**（串口终端，波特率 `115200 8N1`）
* **基础资料**：
  * 预编译 Buildroot 根文件系统：`buildroot-2020.06-rootfs.tar.bz2`
  * 正点原子固件烧录包：`01、STM32CubeProg烧录固件包.zip`（含 TF-A、U-Boot、`atk-image-bootfs.ext4` 与 `.tsv` 分区表）

---

## 二、STM32MP157 系统启动与主机名生效原理

STM32MP157 从 EMMC 启动嵌入式 Linux 的完整链条如下：

```text
ROM Code (片内固化)
   │
   ▼  读取 BOOT 拨码开关 (EMMC: BOOT2=0, BOOT1=1, BOOT0=0)
TF-A (fsbl1 / fsbl2, mmc1 boot1/boot2)
   │  初始化时钟、DDR 等基础硬件与安全环境
   ▼
U-Boot (ssbl, mmc1 0x00080000)
   │  加载 bootfs 分区中的 Linux 内核 (uImage) 与设备树 (.dtb)
   ▼
Linux Kernel (bootfs, mmc1 0x00280000)
   │  挂载 rootfs 分区 (mmc1 0x04280000, ext4) 并启动 /sbin/init (BusyBox)
   ▼
Buildroot Rootfs (/etc/inittab)
   ├─ ::sysinit:/bin/hostname -F /etc/hostname   <-- 读取学号 2023100122 设为内核主机名
   ├─ ::sysinit:/etc/init.d/rcS                  <-- 执行系统初始化脚本
   └─ console::respawn:/sbin/getty -L console 0 vt100  <-- 串口输出 "2023100122 login:"
```

> 说明：在 Buildroot 源码中执行 `make menuconfig -> System configuration -> System hostname` 后，构建系统最终生成的就是根文件系统中的 `/etc/hostname`（供 `inittab` 调用 `/bin/hostname -F /etc/hostname`）与 `/etc/hosts`。若从 Buildroot 源码全量构建，需在 WSL 中先执行 `export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin` 清除带空格的 Windows 路径后再 `make menuconfig && make`。本项目基于现成的 `buildroot-2020.06-rootfs.tar.bz2` 进行定制、验证与打包。

---

## 三、完整实现步骤

### 1. 在 WSL 本地目录解压根文件系统

> **注意**：不要在 `/mnt/d/` 等 Windows 挂载目录下直接解压根文件系统，否则会丢失 Linux 文件权限、属主和设备节点。

```bash
sudo apt-get update && sudo apt-get install -y bzip2 e2fsprogs

mkdir -p ~/stm32mp157_rootfs/rootfs
sudo tar -xjvf /mnt/d/QQFiles/buildroot-2020.06-rootfs.tar.bz2 -C ~/stm32mp157_rootfs/rootfs

# 确认有效根目录（压缩包内含顶层目录 buildroot-2020.06-rootfs）
ROOTFS_DIR=~/stm32mp157_rootfs/rootfs/buildroot-2020.06-rootfs
ls "$ROOTFS_DIR"
```

### 2. 检查原配置并修改主机名与 Shell 提示符

先排查原主机名（`ATK-stm32mp1`）以及启动脚本、`/etc/profile` 是否存在硬编码：

```bash
cat "$ROOTFS_DIR/etc/hostname"
cat "$ROOTFS_DIR/etc/hosts"
grep -rn "hostname\|PS1" "$ROOTFS_DIR/etc/profile" "$ROOTFS_DIR/etc/init.d/" 2>/dev/null
```

修改 `/etc/hostname`、`/etc/hosts` 和 `/etc/profile`：

```bash
MY_ID="2023100122"

# 1. 写入新主机名
echo "$MY_ID" | sudo tee "$ROOTFS_DIR/etc/hostname"

# 2. 同步替换 /etc/hosts 中的旧主机名
sudo sed -i "s/ATK-stm32mp1/$MY_ID/g" "$ROOTFS_DIR/etc/hosts"

# 3. 修改 /etc/profile，使 root 登录后提示符由 '# ' 变为 '[root@2023100122:~]# '
sudo sed -i "s/export PS1='# '/export PS1='[\\\\u@\\\\h:\\\\w]# '/" "$ROOTFS_DIR/etc/profile"

# 4. 确认 /etc 下已无残留旧主机名配置（SSH 公钥注释可忽略）
cat "$ROOTFS_DIR/etc/hostname"
cat "$ROOTFS_DIR/etc/hosts"
grep PS1 "$ROOTFS_DIR/etc/profile"
grep -rn "ATK-stm32mp1" "$ROOTFS_DIR/etc" 2>/dev/null
```

修改后的完整配置文件已归档在本仓库 [`configs/etc/`](configs/etc/) 目录中。

### 3. 打包兼容 Linux 5.4 的 `rootfs.ext4` 镜像并校验

先检查根文件系统实际占用空间（约 `18 MB`），随后构建 `128 MB` 的 `ext4` 镜像（烧录速度快且留有充足运行余量）：

```bash
# 查看实际占用（单位 MB）
sudo du -sm "$ROOTFS_DIR"

# 创建 128MB 空白镜像文件
dd if=/dev/zero of=~/stm32mp157_rootfs/rootfs.ext4 bs=1M count=128

# 使用 mkfs.ext4 -d 直接打包目录（无需 mount），并关闭 mke2fs 1.47+ 新特性以兼容 Linux 5.4
sudo mkfs.ext4 -O ^metadata_csum_seed,^orphan_file -L rootfs -d "$ROOTFS_DIR" ~/stm32mp157_rootfs/rootfs.ext4

# 使用 debugfs 校验镜像内的 /etc/hostname 是否为 2023100122
sudo debugfs -R "cat /etc/hostname" ~/stm32mp157_rootfs/rootfs.ext4

# 导出至 Windows 目录供 STM32CubeProgrammer 烧录
cp ~/stm32mp157_rootfs/rootfs.ext4 /mnt/d/QQFiles/
```

> 以上第 1～3 步已封装为一键脚本：[`scripts/build_rootfs_ext4.sh`](scripts/build_rootfs_ext4.sh)。

### 4. 准备烧录固件目录与 `.tsv` 分区表

1. 将正点原子 `01、STM32CubeProg烧录固件包.zip` 解压到**纯英文路径**（如 `D:\QQFiles\mp157_flash`），避免 STM32CubeProgrammer 2.5.0 因中文路径报错。
2. 目录结构如下：
   ```text
   D:\QQFiles\mp157_flash\
   ├── flashlayout\atk_emmc-stm32mp157d-atk-qt.tsv
   ├── tf-a\tf-a-stm32mp157d-atk-serialboot.stm32
   ├── tf-a\tf-a-stm32mp157d-atk-trusted.stm32
   ├── uboot\u-boot.stm32
   ├── atk-image-bootfs.ext4
   └── atk-image-qt5.12.9-rootfs.ext4   <-- 删除原 1GB 文件，用新生成的 rootfs.ext4 复制并重命名为该文件名
   ```
   *(也可直接使用本仓库提供的 [`flashlayout/atk_emmc-stm32mp157d-atk-buildroot.tsv`](flashlayout/atk_emmc-stm32mp157d-atk-buildroot.tsv)，直接指向 `rootfs.ext4`。)*

### 5. 使用 STM32CubeProgrammer 烧录至 EMMC

1. 开发板断电，将拨码开关拨至 **USB 烧录模式**：`BOOT2=0, BOOT1=0, BOOT0=0`。
2. 连接电源线与 **USB_OTG** 数据线，给开发板上电（或按 `RESET` 复位键）。
3. 打开 **STM32CubeProgrammer**：
   * 右上角接口选 **USB** → 点击刷新按钮 → Port 选择 **`USB1`** → 点击 **Connect**。
   * 顶部点击 **Open file**，选择 `D:\QQFiles\mp157_flash\flashlayout\atk_emmc-stm32mp157d-atk-qt.tsv`。
   * 中间 **Binaries path** 选择 `.tsv` 所在的上一级根目录 **`D:\QQFiles\mp157_flash`**。
   * 点击 **Download**，等待提示 `Flashing service completed successfully`。
   * 点击右上角 **Disconnect**。

### 6. 切换 EMMC 启动与串口终端验证

1. 开发板断电，拨码开关拨回 **EMMC 启动模式**：`BOOT2=0, BOOT1=1, BOOT0=0`。
2. 连接 **USB_TTL** 调试串口，打开 **MobaXterm** 新建 Serial 会话：选择对应 COM 口，波特率 **`115200`**，`Flow control` 设为 **`None`**。
3. 上电启动，串口终端依次打印 TF-A、U-Boot 与 Linux 内核启动日志后，出现：
   ```text
   Welcome to alientek STM32MP157
   2023100122 login: root
   [root@2023100122:~]# hostname
   2023100122
   [root@2023100122:~]# cat /etc/hostname
   2023100122
   ```

---

## 四、实操踩坑与排错记录

| 问题现象 | 根本原因 | 解决方法 |
| --- | --- | --- |
| 烧录弹窗报错 `Error: TSV flashing service failed` | Windows 资源管理器隐藏已知扩展名，重命名 `rootfs.ext4` 时误变成了 `atk-image-qt5.12.9-rootfs.ext4.ext4` | 开启“显示文件扩展名”，改回 `atk-image-qt5.12.9-rootfs.ext4`；点击 Disconnect，**按开发板复位键**后重新 Connect 再 Download |
| STM32CubeProgrammer 加载 `.tsv` 失败 | STM32CubeProgrammer 2.5.0 对含中文路径支持不佳，或 `Binaries path` 误选到了 `flashlayout` 子目录 | 将固件包解压至纯英文路径，`Binaries path` 必须指向包含 `tf-a/`、`uboot/` 的根目录 |
| 新版 Ubuntu / WSL 制作的 `ext4` 在旧内核挂载/自检失败 | `mke2fs 1.47+` 默认启用 `orphan_file` 与 `metadata_csum_seed`，STM32MP157 Linux 5.4 / 2020 版 `e2fsprogs` 不兼容 | 打包时显式加上 `-O ^metadata_csum_seed,^orphan_file` |
| 串口能看到开机输出但敲键盘无响应 | MobaXterm 串口流控默认开启了硬件/软件流控 | 在 Serial 会话配置中将 `Flow control` 改为 `None` |
