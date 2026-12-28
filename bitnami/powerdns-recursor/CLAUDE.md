# powerdns-recursor chart 开发说明

用法见 README.md，这里只写开发时要知道的。

## 配置

- `recursor.yml` 由 `_helpers.tpl` 里的 `powerdns-recursor.configuration` 生成：先组成字典，再合并 `extraConfiguration`，最后用 `toYaml` 输出。不要手写 YAML 文本，否则会出现重复的键。
- **Recursor 遇到不认识的键会拒绝启动**。增加设置前，先在镜像的 `/etc/powerdns/recursor.yml-dist` 里查键名。
- 初始化容器 `prepare-config` 写 `/etc/recursor.d/pod.yml`，里面是监听地址和密码的哈希。监听地址放在这里，因为要先看 Pod 有没有 IPv6；密码放在这里，是为了不写进 ConfigMap。
- **转发的区域会自动加入 `negative_trustanchors`**。去掉的话，默认的 `validate` 会让所有未签名的内部域名返回 `SERVFAIL`。

## 不要改

- **探针用 TCP**：网页的所有路径都需要密码，HTTP 探针会得到 401。
- **`checksum/secret` 按参数计算**，不按 Secret 模板计算：模板里有随机值，每次渲染都不同。
- **ServiceMonitor 必须有用户名**：Recursor 不检查它，但 Secret 里没有这个键时，Prometheus Operator 会拒绝整个 ServiceMonitor。

## 检查

```console
helm lint --strict .
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md
```

`helm lint` 不检查 Recursor 的键名。改了配置以后，要用真实镜像启动并查询。
