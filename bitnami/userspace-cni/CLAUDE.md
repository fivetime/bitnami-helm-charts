# userspace-cni chart 开发说明

用法见 README.md，这里只写开发时要知道的。

## 工作方式

- 插件 `userspace` 由容器运行时在节点上启动，不在 Pod 里运行。它的 VPP 和 OVS 套接字路径写死在代码里，chart 改不了。
- 插件用本 Pod 的 ServiceAccount 令牌访问 API。**令牌和 Pod 绑定，Pod 删除后立即失效**。

## 不要改

- **`maxSurge: 1`、`maxUnavailable: 0`**：升级时新 Pod 先写好 kubeconfig，旧 Pod 再停。
- **脚本收到停止信号后要多等 `refreshInterval` + 2 秒**：旧 Pod 可能刚覆盖了文件，要留时间让新 Pod 改回来。
- **不要用主机网络**：网络策略会失效，指标会在节点地址上公开，`maxSurge` 也会因端口冲突而失败。
- **`hostVPPRunDir` 在容器里的路径必须和节点上相同**：守护进程按 VPP 报告的路径检查套接字，看不到就会删除接口。
- **存活探针检查目录的链接数**：目录在节点上被删除后，容器里仍是旧目录，只有重启容器才能换成新的。不要改成挂载整个 `/run`，那里有容器运行时的套接字。
- **守护进程没有就绪探针**：没有 VPP 的节点会让升级卡住。

## 检查

```console
helm lint --strict .
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md
```

不需要大页内存就能测试 VPP：用镜像 `ligato/vpp-base`，版本要和插件要求的相同，关闭 `dpdk_plugin.so`，并把 `buffers`、`memory` 和 `statseg` 的页大小设为 4k。至少测试两个 Pod 互通、VPP 重启后恢复，以及升级时令牌一直有效。
