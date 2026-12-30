# kubetron Helm Chart

Bitnami 风格的 chart，部署 kubetron 的 manager、webhook 和 CRD。用法见 README.md，这里只写开发时要知道的。源码在 <https://github.com/fivetime/kubetron>。

## 检查

```bash
helm dependency update .
helm lint --strict .
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md   # 改了 values.yaml 的参数或注释之后
```

`values.yaml` 只能用 ASCII。README 的参数表是生成的，不要手改。

## 换镜像版本时

- 对照源码的 `cmd/manager/main.go`（参数）和 `deploy/kubetron.yaml`（RBAC、webhook）改模板。
- `templates/crds/` 是生成的，不要手改：在源码仓库运行 `CHART_DIR=<本目录> bash hack/gen-chart-crds.sh`。它用到 `sharedResources.create`、`crds.install`、`crds.keep`，这几个名字不能改。CRD 缺字段时 API 服务器会直接丢弃该字段，不报错。
- `Chart.yaml` 的 `appVersion` 和 `images` 注解一起改。

## 容易改错的地方

- `-probe-helper-image` 必填，并且要和 manager 同版本。
- 必须传 `-zap-devel=false`，程序默认是开发模式，日志不是 JSON。
- webhook 的 `objectSelector` 要用 `controller.keyPrefix`，API 组、webhook 名称和 `kubetron.network.kubevirt.io/control-plane` 标签不跟着变。
- Secret、`caBundle` 必须在同一个模板文件里，否则 Helm 会生成两个不同的 CA。
- cert-manager 自签时要有单独的 CA。直接用自签证书的话，每次续期时 API 服务器立刻信任新证书，而 Pod 约一分钟后才换上，这期间 webhook 全部失败。
- webhook 端口在 NetworkPolicy 里不能限制来源，API 服务器的地址选不中。
- 启动探针：Keystone 和 Neutron 应答之后健康端口才打开，450 秒要小于 Deployment 的 600 秒进度期限。
- `kubetron.network.kubevirt.io/control-plane` 标签不能放进 Deployment 的选择器，选择器升级时不能改。Service 用它选中共用 webhook 的所有 release。
- 反亲和性里的 `matchLabelKeys: [pod-template-hash]` 不能去掉，否则更新后两个副本可能在同一节点。common chart 不支持它，所以在 `kubetron.podAntiAffinity` 里补上。
- 权限只由 `sharedResources.create=true` 的 release 创建，新增受开关控制的权限时，README 里“所有 release 要一致”的清单也要改。

## 测试

源码的 `tests/fakeneutron` 可以模拟 Keystone 和 Neutron，不需要真的 OpenStack。它不支持安全组，所以测不了 `kubezoo.networkPolicy`。没有 ovs-cni 时，给节点的 status 加上资源 `ovs-cni.network.kubevirt.io/br-int`，Pod 就能调度。

仓库是公开的，推送到 `main` 会自动发布。示例里不要写真实的地址、网络 ID 和内部名称。
