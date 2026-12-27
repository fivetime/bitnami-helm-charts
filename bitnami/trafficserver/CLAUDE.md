# trafficserver chart 开发说明

用法见 README.md，这里只写开发时要知道的。软件包镜像站在 `../ats-mirrors`，透明接入在 `../ats-tproxy`，这个 chart 只管缓存。

## 不要改

- **只用 StatefulSet**：缓存文件只能由一个进程使用，每个副本必须有自己的卷。也因此没有自动扩缩：副本数变化会改变 URL 的分工。
- **`volumeClaimTemplates`、`serviceName` 和 `selector` 不可变**。改名、加标签都会让已有的安装无法升级。
- **`remap.config` 挂载为目录**（`remap.d/`），其他文件用 `subPath`。用 `subPath` 时，Kubernetes 不会更新运行中的 Pod 里的文件，`traffic_ctl config reload` 就没有用。
- **`checksum/remap-config` 注解要保留**：规则变化时重启 Pod。使用 `existingRemapConfigmap` 时它不变，不会重启。
- **启动脚本最后必须是 `exec`**，否则 ATS 收不到停止信号。
- **`cache_peer_result` 必须是 `true`**：`false` 时，ATS 会把其他副本的 304 转给没有带条件的客户端，客户端得到空内容，`apt-get update` 随机失败（10.2.1 和 11 都能复现）。
- **`ENFORCED` 必须和 `ssl.client.CA.cert` 一起设置**，否则所有 HTTPS 源站都返回 502。
- **错误页逐个文件挂载**：替换整个目录会丢掉 `.body_factory_info`，ATS 就不加载任何页面。

## 集群模式

1. `strategies-configmap.yaml` 生成副本列表，`__SELF_HOST__` 是占位符。
2. 启动脚本把它换成 Pod 自己的名字，写到 `/opt/var/trafficserver/strategies.yaml`。
3. `records-configmap.yaml` 让 ATS 读取这个文件。

## 日志过滤

`loggingConfig` 的过滤条件里，`cqup` 的值开头没有 `/`。

## 检查

```console
helm lint --strict .
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md
```
