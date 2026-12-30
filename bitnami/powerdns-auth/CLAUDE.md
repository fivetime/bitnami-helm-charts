# powerdns-auth chart 开发说明

用法见 README.md，这里只写开发时要知道的。

## 配置

- `pdns.conf` 由 `_helpers.tpl` 里的 `powerdns-auth.configuration` 生成：先组成字典，再合并 `extraConfiguration`，最后逐行输出。值要经过 `powerdns-auth.value`，它转换布尔值、列表和大整数。
- **PowerDNS 遇到不认识的设置会拒绝启动**。增加设置前，先用镜像里的 `pdns_server --config` 查名字。
- 初始化容器 `prepare-config` 写 `/etc/pdns.d/pod.conf`（监听地址和密码的哈希），然后等数据库的表。
- **数据库密码用 `PGPASSWORD` 或 `MYSQL_PWD` 传**，不写进配置文件：配置文件会截掉空格后面的 `#`。`kubectl exec` 里的 `pdnsutil` 也靠这个变量。

## 数据库任务

- 表结构从 PowerDNS 镜像复制，不要抄进 chart。
- PostgreSQL 的语句都加上 `IF NOT EXISTS`，每次重复执行。MySQL 的索引不支持它，所以检查结构文件最后创建的索引 `namealgoindex`；官方改了顺序时要一起改。
- **不要改成 hook**：Pod 要等表建好，`--wait` 又要等 Pod 就绪后才运行 `post-install`，会互相等待。

## OAuth2 Proxy

- 配置分两个文件：`alpha.yaml` 是新格式，`oauth2-proxy.cfg` 只放新格式里没有的设置。新格式在小版本之间可能变化，**升级镜像后要重新测试全部拒绝的情况**（错误的受众、签发者、签名，过期，`alg=none`，没有令牌，其他路径）。
- `bearer_token_login_fallback` 和 `api_routes` 一起让无效令牌得到 401，调用方靠它换新令牌。
- `allowedPaths` 的每一项生成两条普通路径。正则路径必须配 `rewriteTarget`，否则启动失败。
- 启用时 `webserver-allow-from` 会加上 `127.0.0.1/32`，否则限制 `webserver.allowedNetworks` 后 sidecar 会被拒绝。
- 镜像里没有 shell 和 `sleep`，所以 `preStop` 用 Kubernetes 自带的 `sleep`，诊断模式也不改它的命令。

## 不要改

- **探针用 TCP**：网页的所有路径都需要密码，HTTP 探针会得到 401。
- **`checksum/secret` 按参数计算**，不按 Secret 模板计算：模板里有随机值，每次渲染都不同。
- **ServiceMonitor 必须有用户名**：PowerDNS 不检查它，但 Secret 里没有这个键时，Prometheus Operator 会拒绝整个 ServiceMonitor。
- **Deployment 的选择器标签**：改了就不能直接升级。
- **容器端口 5353**：改了以后，新的网络策略会在滚动更新时挡住旧 Pod。

## 检查

```console
helm lint --strict . --set externalDatabase.host=a --set externalDatabase.password=b
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md
```

`helm lint` 不检查 PowerDNS 的设置和 SQL。改了以后，要用真实镜像分别连接 PostgreSQL 和 MySQL。
