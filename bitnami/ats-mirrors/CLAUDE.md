# ATS Mirrors Helm Chart

ATS 前面的软件包镜像站，用法见 README.md，这里只写开发时要知道的。ATS 由 `../traffic-server` 部署，透明接入在 `../ats-tproxy`。

## 检查

```bash
helm dependency update .
helm lint --strict .
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md   # 改了 values.yaml 的参数或注释之后
```

`values.yaml` 只能用 ASCII。README 的参数表是生成的，不要手改。改了 `configmap.yaml` 要用真实的 nginx 和 ATS 跑一遍，只渲染看不出问题。

## 容易改错的地方

- 路径取自 `$request_uri`，不能用 `$uri`：软件包名里的 `%2B` 等要原样到达源站。
- nginx 的双引号里反斜杠会少一层，正则里的 `\\` 要写成 `\\\\`。用 `atsmirrors.regex` 转义 values 里的文字。
- 哈希用的是 `server` 里写的名字，不是解析出的 IP，所以 Pod 换 IP 后对应关系不变。不要改成用一个 headless 名字解析出所有 Pod。
- `resolve` 的地址变化时，nginx 会让正在重试的那个请求直接 502，所以每个仓库有一个 `error_page` 再试一次。
- 证书路径里有变量，nginx 才会在握手时读文件；Secret 是 `optional`。两者缺一，HTTP 就要等证书。
- 正式 Pod 带 `component: mirror`。去掉的话，Service 会选中 `helm test` 的 Pod。
- nginx 按解码后的路径选 `location`，转发的却是原始路径，所以第一段必须和仓库名逐字相同。否则 `/alpine%2Fx/_stats` 能绕过 `ats.denyPaths`。
- PID 1 是 `start.sh`，不要改成 `exec nginx`：nginx 把最后的数据交给内核就退出，Pod 网络随即拆掉，慢的客户端会少收几百 KB。nginx 日志看不出来，要限速下载并比对大小。
- `serviceAccount.create` 默认是 `false`，不要改成 `true`：回滚到没有它的版本时，ServiceAccount 被删掉，而 Deployment 里自动填的旧字段 `serviceAccount` 还指向它，新 Pod 建不出来。
- 会写进 nginx.conf 的值都要在 `validateValues` 里检查，写错时 nginx 起不来。
- 仓库是公开的，推送到 `main` 会自动发布。不要写真实的内部名称和地址。
