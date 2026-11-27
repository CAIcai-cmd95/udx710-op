#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
SY108 一键刷机 —— 系统部署段。
前提：spd_dump 已经把 uboot + recovery 写入，设备重启后停在 Recovery（192.168.9.1）。
本脚本通过 SSH 把 sysupgrade 镜像里的 kernel / root 写进 UBI 卷，激活试启动并复核。

用法：
  python flash_deploy.py --image sysupgrade-集成插件.bin
  python flash_deploy.py --verify-only          # 只做只读检查，不写盘
"""

import argparse
import hashlib
import os
import sys
import time

try:
    import paramiko
except ImportError:
    print("缺少 paramiko，请先执行:  pip install paramiko")
    sys.exit(2)

HOST = "192.168.9.1"
USERNAME = "root"
PASSWORD = "admin"

KERNEL_BYTES = 7297536      # sysupgrade-sy108/kernel
ROOT_BYTES = 19312640       # sysupgrade-sy108/root（测试版：已清除 webhook/token 等用户数据）
IMAGE_BYTES = 26613760
IMAGE_SHA256 = "67fedc12ffafda409d010c05733eb91324e4913d13ccccba8b742cdb9558e70f"


def log(msg):
    print(time.strftime("[%H:%M:%S] ") + str(msg), flush=True)


def connect(wait_seconds=240):
    t0 = time.time()
    last = ""
    while time.time() - t0 < wait_seconds:
        try:
            c = paramiko.SSHClient()
            c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
            c.connect(HOST, 22, USERNAME, PASSWORD, timeout=6,
                      allow_agent=False, look_for_keys=False, banner_timeout=10)
            return c
        except Exception as exc:  # noqa
            last = str(exc)
            time.sleep(3)
    log("连接 %s 失败：%s" % (HOST, last))
    return None


def sh(client, cmd, timeout=300):
    _in, out, err = client.exec_command(cmd, timeout=timeout)
    data = out.read().decode(errors="replace").strip()
    err_data = err.read().decode(errors="replace").strip()
    return out.channel.recv_exit_status(), data, err_data


def upload(client, local_path, remote_path):
    chan = client.get_transport().open_session()
    chan.exec_command("cat > %s" % remote_path)
    stdin = chan.makefile("wb")
    with open(local_path, "rb") as fh:
        while True:
            chunk = fh.read(1 << 16)
            if not chunk:
                break
            stdin.write(chunk)
    stdin.flush()
    stdin.close()
    chan.close()


def list_volumes(client):
    """返回 {卷名: ubi 设备文件名}"""
    rc, out, _ = sh(client,
                    "for v in /sys/class/ubi/ubi0_*; do n=$(cat $v/name 2>/dev/null); "
                    "[ -n \"$n\" ] && echo ${v##*/} $n; done")
    mapping = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 2:
            mapping[parts[1]] = parts[0]
    return mapping


def volume_bytes(client, dev):
    rc1, ebs, _ = sh(client, "cat /sys/class/ubi/%s/reserved_ebs" % dev)
    rc2, leb, _ = sh(client, "cat /sys/class/ubi/%s/usable_eb_size" % dev)
    try:
        return int(ebs) * int(leb)
    except Exception:
        return 0


def verify_host(client):
    """只读检查当前系统里插件是否都在"""
    ok = True
    checks = [
        ("系统标识 /etc/udx-openwrt-root", "cat /etc/udx-openwrt-root 2>/dev/null"),
        ("短信网关 smsgw", "ls -l /usr/bin/smsgw 2>/dev/null | awk '{print $1, $5, $9}'"),
        ("AT 串行包装 sms-at", "ls -l /usr/bin/sms-at 2>/dev/null | awk '{print $1, $5, $9}'"),
        ("短信转发服务", "ls -l /etc/rc.d/S99sms-fwd 2>/dev/null | awk '{print $1, $9, $10, $11}'"),
        ("DDNSTO 二进制", "ls -l /usr/sbin/ddnstod 2>/dev/null | awk '{print $1, $5, $9}'"),
        ("DDNSTO 启动链接", "ls -l /etc/rc.d/S99ddnsto 2>/dev/null | awk '{print $1, $9, $10, $11}'"),
        ("LuCI 短信转发页", "ls /usr/share/ucode/luci/controller/smsfwd.uc /usr/share/luci/menu.d/luci-app-smsfwd.json 2>/dev/null"),
        ("LuCI DDNSTO 页", "ls /usr/share/ucode/luci/controller/ddnsto.uc /usr/share/luci/menu.d/luci-app-ddnsto-custom.json 2>/dev/null"),
        ("短信转发配置", "uci get smsfwd.main.hook 2>/dev/null | cut -c1-60"),
        ("DDNSTO 令牌已写入", "uci show ddnsto 2>/dev/null | grep -c \".token=\""),
    ]
    for title, cmd in checks:
        rc, out, _ = sh(client, cmd)
        shown = out if out else "(空)"
        print("   %-24s %s" % (title, shown))
        if rc != 0 or not out:
            ok = False

    rc, out, _ = sh(client, "ubus call service list 2>/dev/null | grep -c '\"sms-fwd\"'")
    print("   %-24s %s" % ("sms-fwd 服务注册", out))
    rc, out, _ = sh(client, "ubus call service list 2>/dev/null | grep -c '\"ddnsto\"'")
    print("   %-24s %s" % ("ddnsto 服务注册", out))
    rc, out, _ = sh(client,
                    "bid=$(cat /proc/sys/kernel/random/boot_id); "
                    "m=$(cat /run/udx-boot-accepted 2>/dev/null); "
                    "if [ -n \"$m\" ] && [ \"$m\" = \"$bid\" ]; then echo accepted; else echo pending; fi")
    print("   %-24s %s" % ("本次启动是否已确认", out))
    return ok


def confirm_boot(client, wait_seconds=150):
    """让设备确认本次启动（trial→ready）。确认过的启动，之后断电重启都直接进系统。"""
    log("确认本次启动（trial → ready）…")
    t0 = time.time()
    while time.time() - t0 < wait_seconds:
        rc, state, _ = sh(client,
                          "bid=$(cat /proc/sys/kernel/random/boot_id); "
                          "m=$(cat /run/udx-boot-accepted 2>/dev/null); "
                          "if [ -n \"$m\" ] && [ \"$m\" = \"$bid\" ]; then echo accepted; else echo pending; fi")
        if state == "accepted":
            log("  已确认（用时 %ds）" % (time.time() - t0))
            return True
        rc, out, err = sh(client, "/usr/libexec/udx-boot-state accept 2>&1")
        log("  accept rc=%d %s" % (rc, (out or err).replace("\n", " / ")))
        if rc == 0:
            continue
        time.sleep(10)
    log("!! 仍未被确认。系统能正常用，但断电重启可能回退 Recovery；"
        "再执行一次本脚本，或开机后手动跑 /usr/libexec/udx-boot-state accept")
    return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--image", default="sysupgrade-集成插件.bin")
    ap.add_argument("--verify-only", action="store_true", help="只读检查，不写盘")
    ap.add_argument("--skip-hash", action="store_true", help="跳过镜像哈希校验（不建议）")
    args = ap.parse_args()

    image = os.path.abspath(args.image)
    if not os.path.isfile(image):
        log("镜像不存在：%s" % image)
        return 2

    size = os.path.getsize(image)
    sha = hashlib.sha256(open(image, "rb").read()).hexdigest()
    log("镜像：%s" % image)
    log("大小 %d 字节，sha256 %s" % (size, sha))
    if size != IMAGE_BYTES:
        log("!! 大小与预期 %d 不一致" % IMAGE_BYTES)
        if not args.skip_hash:
            return 3
    elif sha != IMAGE_SHA256 and not args.skip_hash:
        log("!! 哈希与预期不一致，停止（确认无误可加 --skip-hash）")
        return 3

    log("等待设备进入 Recovery（%s）…" % HOST)
    client = connect(300)
    if client is None:
        log("没连上。检查：USB 网卡是否为 192.168.9.x 网段、设备是否停在该地址。")
        return 4

    rc, marker, _ = sh(client, "cat /etc/udx-openwrt-root 2>/dev/null")
    log("当前运行环境标识：%s" % (marker if marker else "(无，可能是 Recovery)"))

    if args.verify_only:
        log("只读检查开始")
        verify_host(client)
        client.close()
        return 0

    # 1. 上传镜像
    log("上传镜像到 /tmp/sysupgrade.bin …")
    t0 = time.time()
    upload(client, image, "/tmp/sysupgrade.bin")
    rc, dev_sha, _ = sh(client, "sha256sum /tmp/sysupgrade.bin | cut -d' ' -f1")
    log("上传耗时 %.1fs，设备端哈希 %s" % (time.time() - t0, dev_sha))
    if dev_sha != sha:
        log("!! 上传后哈希不一致，停止")
        return 5

    # 2. 卷布局
    vols = list_volumes(client)
    log("UBI 卷：%s" % ", ".join(sorted(vols)))
    if "rootfs" not in vols:
        if "system" in vols and "userdata" in vols:
            log("原厂布局 → 原子改名 system→rootfs、userdata→rootfs_data")
            rc, out, err = sh(client, "ubirename /dev/ubi0 system rootfs userdata rootfs_data")
            if rc != 0:
                log("改名失败：%s %s" % (out, err))
                return 6
            vols = list_volumes(client)
        else:
            log("!! 认不出卷布局（既没有 rootfs，也没有 system/userdata）")
            return 6

    boot = vols.get("boot")
    root = vols.get("rootfs")
    data = vols.get("rootfs_data")
    if not (boot and root and data):
        log("!! 缺少卷：boot=%s rootfs=%s rootfs_data=%s" % (boot, root, data))
        return 6
    log("boot=%s  rootfs=%s  rootfs_data=%s" % (boot, root, data))

    capacity = volume_bytes(client, root)
    log("rootfs 卷容量 %d 字节，镜像 %d 字节" % (capacity, ROOT_BYTES))
    if capacity and ROOT_BYTES > capacity:
        log("!! 镜像比卷还大，停止")
        return 7

    # 3. 拆镜像
    log("从 tar 里取 kernel / root …")
    for name, expect in (("kernel", KERNEL_BYTES), ("root", ROOT_BYTES)):
        rc, out, err = sh(client, "tar -xOf /tmp/sysupgrade.bin sysupgrade-sy108/%s > /tmp/%s.bin"
                          % (name, name), 300)
        rc, got, _ = sh(client, "wc -c < /tmp/%s.bin" % name)
        log("  %-6s %s 字节（预期 %d）" % (name, got, expect))
        if got.strip() != str(expect):
            log("!! %s 长度不符，停止" % name)
            return 8

    # 4. 写入
    block_cmd = 'r=%s; n=${r#ubi}; if [ -e /sys/class/block/ubiblock$n ]; then ubiblock -r /dev/$r; fi' % root
    rc, out, _ = sh(client, block_cmd)
    log("清除 rootfs 的 ubiblock：%s" % (out or "ok"))

    log("写入 kernel → %s" % boot)
    rc, out, err = sh(client, "ubiupdatevol /dev/%s -s %d /tmp/kernel.bin" % (boot, KERNEL_BYTES), 600)
    log("  rc=%d %s %s" % (rc, out, err))
    if rc != 0:
        return 9

    log("写入 rootfs → %s" % root)
    rc, out, err = sh(client, "ubiupdatevol /dev/%s -s %d /tmp/root.bin" % (root, ROOT_BYTES), 900)
    log("  rc=%d %s %s" % (rc, out, err))
    if rc != 0:
        return 9

    log("清空 rootfs_data（首次启动会自己初始化）")
    rc, out, err = sh(client, "ubiupdatevol /dev/%s -t" % data, 300)
    log("  rc=%d %s %s" % (rc, out, err))

    # 原厂机必须先 pending 再 trial（顺序颠倒时 trial 会报 No such file or directory）
    log("设置试启动（pending → trial）")
    rc, out, err = sh(client, "/usr/libexec/udx-boot-state pending 2>&1")
    log("  pending rc=%d %s" % (rc, out or err))
    rc, out, err = sh(client, "/usr/libexec/udx-boot-state trial 2>&1")
    log("  trial   rc=%d %s" % (rc, out or err))
    if rc != 0:
        log("  （trial 未成功，仍会重启，必要时脚本会自动再引导一次）")

    log("重启进入新系统")
    sh(client, "sync; reboot -f", 30)
    client.close()

    # 5. 等待新系统；Uboot 有时第一次仍停 Recovery，自动再重启一次
    fresh = None
    for attempt in range(1, 4):
        log("等待启动（第 %d 次，最多 300 秒）…" % attempt)
        client = connect(300)
        if client is None:
            log("  没连上")
            continue
        rc, marker, _ = sh(client, "cat /etc/udx-openwrt-root 2>/dev/null")
        rc, uname, _ = sh(client, "uname -a | cut -c1-80")
        log("  标识：%s" % (marker if marker else "(空，可能还在 Recovery)"))
        log("  内核：%s" % uname)
        if marker:
            fresh = client
            break
        log("  仍在 Recovery，再重启一次")
        sh(client, "sync; reboot -f", 30)
        client.close()
    if fresh is None:
        log("新系统没有按时起来。处理办法：断电重启；若仍停在旧系统，重新短接刷机重跑一遍。")
        return 10
    client = fresh

    confirm_boot(client)

    log("复核插件：")
    verify_host(client)
    client.close()
    log("完成。浏览器打开 http://%s ，服务 → 短信转发 / DDNSTO 远程访问 两个菜单应已存在。" % HOST)
    return 0


if __name__ == "__main__":
    sys.exit(main())
