# ATS Transparent Proxy Helm Chart

Bitnami 风格的 chart，给 Apache Traffic Server 加一层透明 HTTPS 入口。用法见 README.md，这里只写开发时要知道的。

ATS 本身由 `../traffic-server` 部署，那个 chart 只管缓存，不要把 DNS、证书、haproxy 放进去。

## 文件

| 文件 | 作用 |
|---|---|
| `files/sync.py` | 每个入口里运行：规则 → 证书 → DNS |
| `files/networks.py` | 编排程序：网络 ID → Neutron 端口和入口 Pod |
| `files/check.sh` | keepalived 的健康检查 |
| `templates/_entry-pod.tpl` | 入口 Pod，K8s 和隔离网络共用 |
| `templates/cluster/` | K8s 入口 |
| `templates/networkpolicy.yaml` | 三种 Pod 各一份网络策略 |
| `templates/controller/` | 隔离网络的编排程序。`configmap.yaml` 把入口 Pod 渲染成带占位符的 JSON，由 `networks.py` 填写 |

## 检查

```bash
helm dependency update .
helm lint --strict .
python3 -B -m unittest discover tests
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md   # 改了 values.yaml 的参数或注释之后
```

`values.yaml` 只能用 ASCII（CI 会检查）。README 的参数表是生成的，不要手改。

## 容易改错的地方

- keepalived 容器必须有 `SETGID`，否则检查脚本全部启动失败，两个入口一样"坏"，永远不切换。
- 健康检查必须等真实应答，只看端口能否连接发现不了卡死的进程。
- ATS 会忽略路径开头多余的斜杠，`//_stats` 等于 `/_stats`，所以 `denyPaths` 要先解码并合并斜杠再比较。
- haproxy 按服务器 `id` 做哈希，所有入口算出的结果相同，ATS Pod 换 IP 也不变。不要改成 `server-template`。
- 证书里只要有一个域名超出 CA 的限制，客户端就会拒绝整张证书，所以 `sync.py` 先过滤再申请。
- 每份 CA 有自己的服务器证书。共用一份的话，切换的瞬间旧 Pod 也会换上新证书。
- 新 Pod 要等自己的证书有效才应答 DNS，否则会把公网地址发给客户端。
- `Certificate` 故意不写 `dnsNames`，由 `sync.py` 写入，Helm 升级不会覆盖。
- 不要改资源名、selector、`ats-networks/*` 标签或 CA 的 Secret 名：selector 不能原地修改，CA 换了客户端就不信任。
- 端口 53、80、443、8404 写死在模板、`check.sh` 和 `networks.py` 的安全组里。客户端不知道有代理，所以不做成参数。
- `podAntiAffinity` 在隔离网络里必须是硬性的，两个入口在同一节点就没有高可用。
- `passthrough` 为空时 `haproxy.cfg` 不能有变化。不为空时 443 先看 SNI，再经 `abns@https` 转给 `frontend clients`，缓存连接因此占两个名额，`maxconn` 要加倍，否则外层占满后内层进不来，会卡死。
- `passthrough` 只在 80 端口按 `Host` 判断，443 只按 SNI 判断。不要让解密后的连接也按 `Host` 转到 `passthrough` 的后端。
- `forward` 的域名有单独的一张证书，由 Helm 写 `dnsNames`。不要并进主证书：升级时旧 Pod 的 `sync.py` 不认识这些域名，会把它们从主证书里删掉，新旧 Pod 来回改，新 Pod 永远不就绪。
- `forward` 的 DNS 靠"每个入口都用这个域名握手、拿到含它的证书"来判断能否接管。旧 Pod 没有这张证书，所以升级完成前不会接管。
- `forward` 的后端必须自己写 `Host`、SNI 和 `set-uri`。上游（如 Envoy）会采用绝对 URL 里的域名，不写死就能绕到同一入口上的其他站点。握手域名和 `Host` 的比对、拒绝 `Upgrade` 和 `CONNECT` 也是为此，改之前先跑一遍伪造请求的测试。
- `use_backend` 要放在所有 `http-request` 之后，否则 haproxy 每次启动都告警。
- `sync.py` 收到 SIGTERM 后要等 haproxy 退出、内核发完数据才退出：它是 Pod 里最后的容器，提前退出会截断慢客户端的下载。
- `sync` 的存活探针单独设了 30 秒的 `terminationGracePeriodSeconds`：`sync.py` 收到 SIGTERM 会等 haproxy 退出，只重启这一个容器时会一直等到 Pod 的宽限期（600 秒）用完。
- keepalived 的存活探针看的是 `check.sh` 写的 `/run/heartbeat`，所以健康检查脚本不能去掉这一行。
- 改了参数名，要在 `ats-tproxy.validateValues.renamed` 里让旧名字报错：Helm 会默默忽略不认识的参数，隔离网络的入口会因此全部停掉。
- 数组参数的默认值不会出现在 README 的表里，要写进 `@param` 的说明。
- 仓库是公开的，推送到 `main` 会自动发布。示例里不要写真实的网络 ID、地址和内部名称。
