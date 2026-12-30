# ovn-chassis chart 开发说明

用法见 README.md，这里只写开发时要知道的。

## 工作方式

- 环境变量 `OVS_RUNDIR` 和 `OVN_RUNDIR` 由 Open vSwitch 和 OVN 自己的程序读取，决定套接字和 pid 文件的位置。探针和 `preStop` 也靠它们，不要改名。
- 每个 `external_ids` 都用 `set_external_id` 写入。`ovs-vsctl` 不接受空值，所以空值会删除这个键。
- `ovn-controller` 自己创建 `br-int`。
- 证书更新后，`ovn-controller` 在下次连接时读取新文件，所以 Secret 没有写进 Pod 的校验值。

## 不要改

- **DaemonSet 的选择器标签**：改了就必须删除重建，所有节点的网络会中断。
- **`preStop` 的 `exit --restart`**：不带 `--restart` 会删除 chassis 和它的端口，每次重启都会影响其他节点。
- **`ovsdb-server` 和 `ovs-vswitchd` 的 `preStop`**：作为容器的 1 号进程，它们收到 SIGTERM 会崩溃，退出码是 139。
- **数据库的格式不同时要转换，不能新建**：新建会丢失网桥和端口。
- **不要自动把网卡的 IP 地址移到网桥**：中途失败时，节点会断网。
- **`--remote=db:…manager_options`**：其他程序会用 `ovs-vsctl set-manager` 开放端口。

## 检查

```console
helm lint --strict . --set ovn.southbound.address=tcp:192.0.2.1:6642
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md
```

不要在正在使用 OVN 的节点上测试。两台虚拟机就够：一台运行 OVN 控制面，两台都作 chassis，用 `veth` 接两个逻辑端口，重启 Pod 时持续 `ping`。
