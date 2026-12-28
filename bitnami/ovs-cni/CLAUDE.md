# ovs-cni chart 开发说明

用法见 README.md，这里只写开发时要知道的。

## 工作方式

- 插件由容器运行时在节点上启动，不在 Pod 里运行。`ovsSocket.*` 只对 marker 有效，插件从 NetworkAttachmentDefinition 的 `socket_file` 读取地址。
- marker 连上 OVS 后才创建 `/tmp/healthy`，探针检查这个文件的时间。
- 连不上 Kubernetes API 或 OVS 时，marker 直接退出，由 kubelet 重启。这是上游的设计。
- 容器重启后，上次的 `/tmp/healthy` 还在，所以没有 OVS 时，Pod 会在两分钟内仍显示就绪。新 Pod 没有这个问题。

## 不要改

- **插件先写临时文件，再改名**：直接覆盖正在运行的插件会报 `Text file busy`。
- **挂载 OVS 的目录，不要只挂载套接字**：OVS 每次启动都会新建套接字。
- **保留存活探针**：OVS 的目录在节点上被删除重建后，容器里仍是旧目录，只有重启容器才能换成新的。
- **探针的时间按 `marker.healthCheckInterval` 计算**，不能写死。

## 检查

```console
helm lint --strict .
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md
```

在已经运行 OVS CNI 的集群上测试时：

- 改 `hostCNIBinDir`，不要覆盖正在使用的插件。
- **marker 会删除它看不到的网桥的节点资源。** 用单独的 OVS 数据库测试时，要在里面也建好节点上已有的网桥，否则会影响调度。
