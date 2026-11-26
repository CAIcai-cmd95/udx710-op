# UDX710 / SY108 5G 通信壳 · OpenWrt 刷机包

本仓库收纳「Soyealink SY108（UNISOC UDX710）5G 通信壳」的 OpenWrt 改造刷机包，目前只有一个条目：

- [`短信推送/ddnsto插件-m50rs一键刷机测试版`](./短信推送/ddnsto插件-m50rs一键刷机测试版/说明.md) — 系统镜像已内置「短信转发到企业微信机器人」与「DDNSTO 远程访问」两个插件，刷完在 LuCI「服务」菜单即可看到。

## 这个包是什么

| 项 | 值 |
| --- | --- |
| 系统 | OpenWrt 25.12.6（target `sprd/udx710`，aarch64） |
| 镜像 | `sysupgrade-集成插件.bin`，26,613,760 B，sha256 `67fedc12ffafda409d010c05733eb91324e4913d13ccccba8b742cdb9558e70f` |
| rootfs | 19,312,640 B，sha256 `ce0c3103ae7f12b853931f5cd6e2c20b8a9e576058324ad0438975d7fab226eb` |
| 用户数据 | **已清空**（webhook 地址、DDNSTO token、短信去重记录均不含） |

## 下载

二进制不入仓库（体积原因），走直链，校验值见 [SHA256SUMS.txt](./短信推送/ddnsto插件-m50rs一键刷机测试版/SHA256SUMS.txt)：

- 系统镜像：https://aka.doubaocdn.com/s/Q4IKupVQI5
- rootfs（可选，核对用）：https://aka.doubaocdn.com/s/szLcMbsqeF

## 文档

- [使用说明（刷机步骤 / 试启动保护 / 常见问题）](./短信推送/ddnsto插件-m50rs一键刷机测试版/说明.md)
- [出处与许可（每个文件的来源与许可证）](./短信推送/ddnsto插件-m50rs一键刷机测试版/出处与许可.md)

## 出处一句话

内核与 rootfs 来自 [lai-art/sy108-mainline](https://github.com/lai-art/sy108-mainline)（上游 [jason-liu-4980/sy108-mainline](https://github.com/jason-liu-4980/sy108-mainline)、[linux-udx710](https://github.com/jason-liu-4980/linux-udx710)、[sy108-uboot-spl](https://github.com/jason-liu-4980/sy108-uboot-spl)）；`smsgw`、`udx-boot-confirm`、FDL 等属原厂二进制；`ddnstod` 属 DDNSTO 官方客户端；短信转发插件与刷写脚本为本项目原创。

## 免责

刷机有风险，短接与写盘请自行确认设备状态；本包为测试版，完整端到端刷写尚未在批量设备上验证。
