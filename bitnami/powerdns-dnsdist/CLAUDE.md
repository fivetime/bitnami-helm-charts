# powerdns-dnsdist chart 开发说明

用法见 README.md，这里只写开发时要知道的。

## 配置

- 配置在 `templates/_configuration.tpl`，用 Lua 写。参数的值都要经过 `powerdns-dnsdist.lua` 转换，否则引号会破坏配置。
- **规则的顺序不能乱**：`PoolAction` 会结束处理，排在默认池后面的规则永远不会执行。
- `setLocal()` 会替换默认的 `127.0.0.1:53`，第一个地址必须用它。
- `newServer()` 只接受 IP 地址，名字由 `addServer()` 解析。镜像自带的 `dnsdist-resolver.lua` 不能用：DNS 暂时失败时，它会删除所有服务器。
- `addDOH3Local()` 没有路径参数。

## 不要改

- **探针用 TCP**：网页的所有路径都需要密码，HTTP 探针会得到 401。
- **`checksum/secret` 按参数计算**，不按 Secret 模板计算：模板里有随机值，每次渲染都不同。
- **ServiceMonitor 必须有用户名**：DNSdist 不检查它，但 Secret 里没有这个键时，Prometheus Operator 会拒绝整个 ServiceMonitor。
- **控制台密钥必须是 32 字节的 base64**，用 `randBytes 32` 生成，不能用 `randAlphaNum`。
- **证书按目录挂载**，不能用 `subPath`，否则更新后读不到新证书。

## 检查

```console
helm lint --strict . --set pools[0].name=a --set pools[0].servers[0].address=b
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md
```

`helm lint` 不检查 Lua。改了配置以后，要用真实镜像启动，并查询每一种协议。
