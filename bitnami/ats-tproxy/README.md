<!--- app-name: ATS Transparent Proxy -->

# ATS Transparent Proxy packaged by Broadcom

Apache Traffic Server（ATS）前面的透明 HTTPS 缓存。机器照常访问 `https://archive.ubuntu.com`，**不改任何下载地址**，内容就会走 ATS 缓存。

## TL;DR

```console
helm install ats-tproxy oci://REGISTRY_NAME/REPOSITORY_NAME/ats-tproxy --namespace ats-tproxy --create-namespace --set ats.namespace=ATS_NAMESPACE
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字，`ATS_NAMESPACE` 换成 ATS 的命名空间。

## Introduction

```text
apt 访问 https://archive.ubuntu.com/ubuntu/...
  1. dnsmasq 把域名解析到入口
  2. haproxy 用私有 CA 签发的证书应答，解密
  3. 按网址固定交给某个 ATS Pod：命中直接返回，没有就用 HTTPS 回源
```

没有被接管的域名照常解析到公网，流量不经过这里。ATS 只做缓存，用 `trafficserver` chart 部署，不需要为此改证书或端口。

客户端只需要两件事：**DNS 指向入口**，**信任私有 CA**。

> 只给自己管理的机器用。不要把这套 DNS 和 CA 用于租户虚拟机：持有 CA 私钥的人可以冒充任何网站。

每个入口 Pod 有三个容器：`haproxy`（解密和转发）、`dnsmasq`（DNS）、`sync`（按 ATS 的规则更新证书和 DNS）。隔离网络的入口另有 `keepalived`，由 `controller` 创建和维护。

## Prerequisites

- Kubernetes 1.25+
- Helm 3.8.0+
- 用 `trafficserver` chart 部署好的 ATS
- cert-manager，除非自己提供证书（`tls.existingSecret`）
- 隔离网络另有[要求](#要求)

## Installing the Chart

```console
helm install ats-tproxy oci://REGISTRY_NAME/REPOSITORY_NAME/ats-tproxy --namespace ats-tproxy --create-namespace --values values.yaml
```

`values.yaml` 至少要写 ATS 在哪里，见 [K8s 场景](#k8s-场景)。第一次安装要等证书签发，通常约一分钟：

```console
kubectl get pods --namespace ats-tproxy --selector app.kubernetes.io/instance=ats-tproxy
```

下文的命令都按 release 名 `ats-tproxy`、命名空间 `ats-tproxy` 写。release 名里不含 `ats-tproxy` 时，资源名是 `<release>-ats-tproxy`。

## Uninstalling the Chart

```console
helm uninstall ats-tproxy --namespace ats-tproxy
```

⚠ 先把客户端的 DNS 改走，否则它们会失去全部解析。以下内容会留下：

- **CA 和证书的 Secret**（`ats-tproxy-ca`、`ats-tproxy-tls` 等）。重新安装会继续用同一份 CA，客户端不用重新信任。不再使用时要删除，因为拿到 `ats-tproxy-ca` 的人可以冒充网站。
- **隔离网络在 Neutron 里的端口、地址和安全组**。要一起清理，请在卸载前[写 `delete: true`](#删除)。

确定不再使用这份 CA 时才执行，删除后无法恢复，所有客户端都要重新信任新的 CA：

```console
kubectl delete secret --namespace ats-tproxy ats-tproxy-ca ats-tproxy-tls ats-tproxy-tls-forward
```

## Configuration and installation details

### 接管哪些域名

不用在这里配置，自动读取 ATS 的 `remap.config`：

```text
map http://archive.ubuntu.com/ https://archive.ubuntu.com/
map http://pypi.org/ https://pypi.org/
map http://files.pythonhosted.org/ https://files.pythonhosted.org/
```

- 左边写 `http://`：入口解密后用 HTTP 交给 ATS。和客户端用的网址无关。
- 右边写 `https://`：源站是 `http://` 的域名默认不接管，因为客户端会误以为全程加密。确实需要时设 `ats.allowHttpOrigins: true`。
- 集群域名（`*.cluster.local`）、IP、`regex_map` 规则不接管。
- 锁定了证书的程序不接受私有 CA，它们的域名不要加。

新增域名：先签证书，等 ATS 加载规则（`ats.settleSeconds`，默认 300 秒），最后才改 DNS。删除域名：DNS 立即撤回。证书没有覆盖或无效的域名不会被接管，原因写在 `sync` 容器的日志里。

### K8s 场景

```yaml
ats:
  name: ats-trafficserver   # ATS 的 StatefulSet
  namespace: trafficserver
  replicas: 3               # 和 ATS 的副本数一致
cluster:
  service:
    labels: {}              # 负载均衡器需要的标签
```

得到一个负载均衡地址，同时提供 DNS（53）、HTTP（80）和 HTTPS（443）。Pod 使用：

```yaml
spec:
  dnsPolicy: None
  dnsConfig:
    nameservers: ["<负载均衡地址>"]
    searches: [<namespace>.svc.cluster.local, svc.cluster.local, cluster.local]
    options: [{name: ndots, value: "5"}]
```

集群域名会转给集群 DNS。**不要把 CoreDNS 的上游指向这里**：ATS 用集群 DNS 查源站，会绕回自己。

取 CA：

```console
kubectl get configmap -n ats-tproxy ats-tproxy-ca-bundle -o jsonpath='{.data.ca\.crt}'
```

已有证书时设 `tls.existingSecret`，已有 CA 时设 `tls.certManager.issuerRef`。这两种情况没有上面的 ConfigMap。

### 原样转发某个域名

让一个域名经过入口到达集群里的另一个 Service，例如给连不到 K8s 的隔离网络提供 `ats-mirrors` 镜像站：

```yaml
passthrough:
  - host: mirrors.example.com
    service: ats-mirrors
    namespace: ats-mirrors
```

- HTTPS 不解密，客户端看到的是目标自己的证书，不需要私有 CA。HTTP 的路径和 `Host` 不变。
- 不需要 ATS 规则，DNS 随入口启动生效。`dnsCachedHostsOnly: true` 时也应答。
- 只能到达列出的 Service 的这两个端口（默认 80 和 443，可改 `httpPort`、`httpsPort`）。
- 目标不可用时只有这个域名出错，不影响缓存，也不触发 VIP 切换。
- 同一个域名也在 `remap.config` 里时，以这里为准。
- ⚠ 目标看到的客户端地址是入口 Pod 的地址，**按客户端的限制会把所有人算在一起**。`ats-mirrors` 要把入口 Pod 的网段写进 `limits.trustedNetworks`。
- 设了它之后，每个 HTTPS 缓存连接在入口内部多转一次，所以 haproxy 的总连接上限会自动加倍。

### 解密后转发到另一个 Service

要登录的站点（例如容器镜像仓库）不适合进 ATS：缓存不检查权限，密码也会明文到达 ATS。`forward` 让入口像对待缓存域名一样用私有 CA 解密，然后用 HTTPS 直接转给集群里的另一个 Service，不经过 ATS，也不缓存：

```yaml
forward:
  - host: registry.example.com
    service: ingress-nginx-controller
    namespace: ingress-nginx
```

和 `passthrough` 的区别：

| | `passthrough` | `forward` |
|---|---|---|
| 入口是否解密 | 否 | 是，再加密后转给上游 |
| 客户端看到的证书 | 目标自己的 | 私有 CA 签发的，客户端要信任这个 CA |
| 上游是多个站点共用的入口时 | 握手写这个域名、`Host` 写别的站点，能到达别的站点 | 握手域名和 `Host` 不一致的请求被拒绝，到不了别的站点 |

- 上游证书会被校验，域名必须是 `host`。默认用 haproxy 镜像自带的 CA，上游用私有证书时设 `caFile`，文件用 `haproxy.extraVolumeMounts` 挂进来。
- 转给上游的握手域名、`Host` 和路径都由入口写死，不采用客户端的写法。
- 不需要 ATS 规则。DNS 要等所有入口都能应答这个域名才生效，所以升级期间旧 Pod 不会收到它的请求。
- 80 端口的请求被重定向到 HTTPS。
- 协议升级（`Upgrade`、`CONNECT`）被拒绝，因此不支持 WebSocket。
- 这些域名的证书是单独的一张（`<fullname>-tls-forward`），受限的 CA 必须允许签发它们，否则安装时报错。设了 `tls.existingSecret` 时，要自己把这些域名放进那张证书。
- 请求的密码和令牌会在入口的内存里出现。日志只有请求行，没有请求头。
- ⚠ **设了 `forward` 之后，所有域名的 HTTPS 请求都要求握手域名和 `Host` 一致，否则返回 421。**正常客户端两者总是相同；在同一条 HTTP/2 连接上访问证书里其他域名的客户端会收到 421，按规范应当新建连接重试。
- ⚠ 没有信任私有 CA 的客户端（例如作业里另起的容器）访问这些域名会报证书错误。

### 受限的 CA

默认的 CA 可以给任何网站签证书。限制它只能签几个域名：

```yaml
tls:
  certManager:
    cas:
      - name: ca-2027
        permittedDomains: [ubuntu.com, debian.org, files.pythonhosted.org]
    signingCA: ca-2027
```

- 写 `ubuntu.com` 就包括它的所有子域名。IP 地址一律不能签。
- 写上级域名可以少换 CA，但范围也变大。有登录、上传功能的站点写到具体主机，例如 `static.crates.io`，不写 `crates.io`。
- `remap.config` 里超出范围的域名不会被接管，不影响其他域名。
- 需要 cert-manager 的 `NameConstraints` 功能（1.21.3 实测默认启用）。
- ⚠ **Java 不检查根证书上的限制**，伪造的证书它会接受。不要把 CA 加进 Java 的信任库；Debian、Ubuntu 的 `ca-certificates-java` 会自动把系统 CA 加进去。实测会拒绝的有：OpenSSL 3.5、GnuTLS 3.8、Go、Python、Node、uv（rustls）。

#### 换 CA

**不要修改已经在用的 CA 的 `permittedDomains`**，加一份新的，分三次部署：

1. 在 `cas` 里加上新 CA，`signingCA` 不变。`ca-bundle` 里随即有新旧两份。
2. 所有客户端都更新了 `ca-bundle` 之后，把 `signingCA` 改成新 CA。只信任旧 CA 的客户端从这时起会报证书错误。需要新 CA 才能签的域名也从这时起才会接管。
3. 稳定后从 `cas` 里删掉旧 CA，并删除留下的私钥：

```console
kubectl delete secret -n ats-tproxy ats-tproxy-<旧名字> ats-tproxy-<旧名字>-tls
```

默认那份 CA 的名字是 `ca`，它的两个 Secret 是 `ats-tproxy-ca` 和 `ats-tproxy-tls`。第 3 步之前可以随时把 `signingCA` 改回去。

### 隔离网络

给没有路由器、连不到 K8s 的 OVN 网络各放两个入口，用 keepalived 共享 VIP。只需要写网络 ID，端口、安全组、地址和 Pod 都自动创建：

```yaml
networkEntry:
  existingSecret: openstack
  networks:
    - name: lab
      network: <Neutron 网络 ID>
      atsVipV6: "fc00::10"   # 以下都可不写。VIP 不写就自动分配
      dnsVipV6: "fc00::11"   # 不写就和 atsVip 相同
      mtu: 1442              # 不写就用网络的 MTU
  nodeSelector: {example.com/network-node: "true"}
  tolerations:
    - {key: node-role.kubernetes.io/network, operator: Exists}
```

地址和状态：

```console
kubectl get configmap -n ats-tproxy ats-tproxy-networks-status -o yaml
```

#### 只应答被接管的域名

默认情况下，隔离网络的入口会把其他域名转发给 `dnsmasq.upstreamServers`，机器可以把整机 DNS 指过来。如果客户端只把名单内的域名交给它，设：

```yaml
networkEntry:
  dnsCachedHostsOnly: true
```

之后其他域名一律回答 `REFUSED`，不转发。客户端必须按完整的主机名分流：`archive.ubuntu.com` 的子域名（如 `jp.archive.ubuntu.com`、云镜像常用的 `nova.clouds.archive.ubuntu.com`）也会被拒绝。

#### 用 ConfigMap 管理

想直接用 `kubectl edit` 修改、不经过 Helm，就自己建 ConfigMap，并设 `networkEntry.existingConfigmap`：

```yaml
data:
  lab: <网络 ID>            # 只写 ID
  other: |                   # 或写字段
    network: <网络 ID>
    atsVipV4: 10.0.0.10
```

#### 要求

- 节点上有 Multus 和 ovs-cni，至少两台（两个入口必须在不同节点）。
- `networkEntry.existingSecret` 里放 `OS_*` 变量。用网络所属项目的 **member 权限**即可，不需要 admin，建议用应用凭据：
  `OS_AUTH_URL`、`OS_REGION_NAME`、`OS_APPLICATION_CREDENTIAL_ID`、`OS_APPLICATION_CREDENTIAL_SECRET`。
- 编排程序能在自己的命名空间里创建 Pod，所以**给这个 chart 单独一个命名空间**。

#### 删除

| 操作 | 入口 Pod | VIP 和端口 |
|---|---|---|
| 配置写错、ConfigMap 丢失 | 不变 | 不变 |
| 去掉这个网络 | 停止 | **保留**，加回来还是原地址 |
| 写 `delete: true` | 停止 | 删除 |
| `helm uninstall`，或去掉所有网络 | 停止 | **保留**，需要手工删除 |

要彻底清理，先写 `delete: true`，状态变成 `Deleted` 后再去掉。

修改 VIP 会短暂中断，旧地址随后释放。

#### 为什么不用 Octavia

OVN 负载均衡在没有路由器的网络里不通：同一子网内没有谁应答 VIP 的 MAC。加路由器又会给机器下发 IPv6 默认路由。而且它发现不了静默失联的 UDP 后端，DNS 会持续丢失。

### 网络策略

默认创建三份 NetworkPolicy：

| Pod | 允许进入 |
| --- | --- |
| K8s 入口 | 53、80、443，来源不限 |
| 隔离网络的入口（集群网络这一侧） | 只有其他入口可以访问 443，用来检查证书 |
| `controller` | 不允许 |

启用指标后，所有入口另外开放 8404。隔离网络那一侧不归 NetworkPolicy 管，由 Neutron 安全组控制。

可以收紧：

- `networkPolicy.allowExternal: false`：K8s 入口只接受带标签 `ats-tproxy-client: "true"` 的同命名空间 Pod，以及 `ingressNSMatchLabels` 选中的命名空间。集群外的客户端要用 `extraIngress` 放行。
- `networkPolicy.allowExternalEgress: false`：入口只能访问解析器、K8s API、ATS、其他入口，以及 `passthrough` 和 `forward` 目标所在的命名空间；`controller` 只能访问解析器、K8s API 和 OpenStack API。
  - 目标不是普通 Pod 时（例如 Cilium 的 Ingress），用 `extraEgress` 放行。
  - API 端口和默认值不同时，改 `kubeAPIServerPorts` 和 `openstackPorts`。OpenStack API 通过 80 端口提供时，要写 `openstackPorts: [80]`。

### Prometheus 指标

```yaml
metrics:
  enabled: true
  serviceMonitor:
    enabled: true   # 需要 Prometheus Operator
```

HAProxy 的指标在所有入口的 8404 端口 `/metrics`，包括隔离网络的入口；从隔离网络里访问不到。常用的有：

| 指标 | 含义 |
| --- | --- |
| `haproxy_backend_active_servers{proxy="ats"}` | 可用的 ATS 数量，0 表示缓存全部不可用 |
| `haproxy_backend_http_responses_total{proxy="ats",code="5xx"}` | 缓存返回的错误 |
| `haproxy_process_current_connections`、`haproxy_process_max_connections` | 当前连接数和上限 |

告警规则写在 `metrics.prometheusRule.rules`。DNS 和 VIP 没有指标，建议另外从客户端的位置探测。

### 存活探针

`sync`、`keepalived` 和 `controller` 每完成一步就更新一个文件，文件太久没有更新时容器会被重启：

| 容器 | 多久没有更新算卡死 | 卡死期间 |
| --- | --- | --- |
| `sync` | 5 分钟 | 已接管的域名不受影响，规则和证书不更新 |
| `keepalived` | 2 分钟 | 另一个入口在几秒内接管 VIP |
| `controller` | 10 分钟 | 入口不受影响，网络配置不更新 |

### 资源请求和限制

每个容器都有实测过的默认 `resources`，所以 `resourcesPreset` 默认不生效。要改用它，先清空 `resources`（写 `resources: null`）。生产环境请按实际流量设置。

### 诊断模式

`diagnosticMode.enabled: true` 会把所有容器的命令换成 `sleep` 并关闭探针。⚠ 入口此时不应答 DNS，以它为 DNS 的机器会失去全部解析。

### 实测

测试环境：ATS 10.2.1 三副本、HDD 存储，客户端持续发 DNS 查询和新建 HTTPS 连接。

| 情况 | K8s 场景 | 隔离网络 |
|---|---|---|
| 滚动更新 | DNS 丢 3/10087，HTTPS 0 | 一次瞬断，HTTPS 0 |
| 强杀入口 Pod | 0 | 一次瞬断 |
| 入口静默失联 | 未测 | 约 2 秒 |
| 进程卡死 | 未测 | 约 9 秒 |
| ATS 滚动更新并改规则 | DNS 丢 1/17846，HTTPS 0 | — |
| 换 CA（每次部署） | DNS 丢约 10/11500，HTTPS 0 | 未测 |

隔离网络同一时间只有一个入口工作，单个网络的流量上限是一个 Pod 的转发能力。

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value  |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------ |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`   |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`   |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto` |

### Common parameters

| Name                     | Description                                                                             | Value           |
| ------------------------ | --------------------------------------------------------------------------------------- | --------------- |
| `kubeVersion`            | Override Kubernetes version                                                             | `""`            |
| `nameOverride`           | String to partially override common.names.fullname                                      | `""`            |
| `fullnameOverride`       | String to fully override common.names.fullname                                          | `""`            |
| `namespaceOverride`      | String to fully override common.names.namespace                                         | `""`            |
| `clusterDomain`          | Kubernetes cluster domain name                                                          | `cluster.local` |
| `commonLabels`           | Labels to add to all deployed objects                                                   | `{}`            |
| `commonAnnotations`      | Annotations to add to all deployed objects                                              | `{}`            |
| `extraDeploy`            | Array of extra objects to deploy with the release                                       | `[]`            |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden) | `false`         |
| `diagnosticMode.command` | Command to override all containers                                                      | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers                                                         | `["infinity"]`  |

### Traffic Server parameters

| Name                   | Description                                                                                           | Value               |
| ---------------------- | ----------------------------------------------------------------------------------------------------- | ------------------- |
| `ats.name`             | Name of the StatefulSet of Traffic Server                                                             | `ats-trafficserver` |
| `ats.namespace`        | Namespace of Traffic Server (defaults to the one of this release)                                     | `""`                |
| `ats.replicas`         | Number of Traffic Server pods. Each URL always goes to the same pod, so every file is stored once     | `3`                 |
| `ats.port`             | HTTP port of the Traffic Server pods                                                                  | `8080`              |
| `ats.headlessService`  | Headless Service of Traffic Server (defaults to <ats.name>-headless)                                  | `""`                |
| `ats.remapConfigMap`   | ConfigMap with remap.config (defaults to <ats.name>-remap)                                            | `""`                |
| `ats.allowHttpOrigins` | Also take over hosts whose origin is http://. Clients would believe that the whole way is encrypted   | `false`             |
| `ats.settleSeconds`    | Seconds between a change of the rules and its DNS records: Traffic Server has to load the rules first | `300`               |

### TLS parameters

| Name                              | Description                                                                                                              | Value                             |
| --------------------------------- | ------------------------------------------------------------------------------------------------------------------------ | --------------------------------- |
| `tls.existingSecret`              | Existing Secret with tls.crt and tls.key. When empty, cert-manager issues the certificate with the hosts of remap.config | `""`                              |
| `tls.certManager.issuerRef.name`  | Name of an existing CA issuer. When empty, the private root CAs below are created                                        | `""`                              |
| `tls.certManager.issuerRef.kind`  | Kind of the existing issuer                                                                                              | `ClusterIssuer`                   |
| `tls.certManager.issuerRef.group` | API group of the existing issuer                                                                                         | `cert-manager.io`                 |
| `tls.certManager.cas`             | Private root CAs, each with a name and its permittedDomains. By default one named "ca" that is good for every website    | `[]`                              |
| `tls.certManager.signingCA`       | Name of the CA that signs. Change it only after all clients trust the new one                                            | `ca`                              |
| `tls.certManager.caCommonName`    | Common name of the CAs. Every CA but "ca" has its name appended                                                          | `Infra Transparent Cache Root CA` |
| `tls.certManager.caDuration`      | Lifetime of the CAs                                                                                                      | `87600h`                          |
| `tls.certManager.duration`        | Lifetime of the server certificate (825 days, the most that macOS and iOS accept)                                        | `19800h`                          |

### Passthrough parameters

| Name          | Description                                                 | Value |
| ------------- | ----------------------------------------------------------- | ----- |
| `passthrough` | Hosts that are handed over, each with the name of a Service | `[]`  |

### Forward parameters

| Name      | Description                                                                      | Value |
| --------- | -------------------------------------------------------------------------------- | ----- |
| `forward` | Hosts that are decrypted and sent on over HTTPS, each with the name of a Service | `[]`  |

### Entry pod parameters

| Name                                                        | Description                                                                                                                                                                    | Value                   |
| ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------- |
| `podSecurityContext.enabled`                                | Enable the Security Context of the entry pods                                                                                                                                  | `true`                  |
| `podSecurityContext.sysctls`                                | Kernel settings of the entry pods. By default net.ipv4.ip_unprivileged_port_start=0, which allows the ports 53, 80 and 443 without root                                        | `[]`                    |
| `hostAliases`                                               | Host aliases of the entry pods                                                                                                                                                 | `[]`                    |
| `extraVolumes`                                              | Extra volumes for the entry pods                                                                                                                                               | `[]`                    |
| `initContainers`                                            | Extra init containers for the entry pods                                                                                                                                       | `[]`                    |
| `sidecars`                                                  | Extra containers for the entry pods. They share the process namespace                                                                                                          | `[]`                    |
| `haproxy.image.registry`                                    | HAProxy image registry                                                                                                                                                         | `docker.io`             |
| `haproxy.image.repository`                                  | HAProxy image repository                                                                                                                                                       | `library/haproxy`       |
| `haproxy.image.tag`                                         | HAProxy image tag                                                                                                                                                              | `3.2-alpine`            |
| `haproxy.image.digest`                                      | HAProxy image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                        | `""`                    |
| `haproxy.image.pullPolicy`                                  | HAProxy image pull policy                                                                                                                                                      | `IfNotPresent`          |
| `haproxy.image.pullSecrets`                                 | HAProxy image pull secrets                                                                                                                                                     | `[]`                    |
| `haproxy.threads`                                           | Number of threads                                                                                                                                                              | `4`                     |
| `haproxy.maxConnections`                                    | Maximum number of connections of one entry                                                                                                                                     | `10000`                 |
| `haproxy.denyPaths`                                         | Paths of Traffic Server that clients must not see                                                                                                                              | `["/_stats"]`           |
| `haproxy.containerSecurityContext.enabled`                  | Enable the Security Context of the container                                                                                                                                   | `true`                  |
| `haproxy.containerSecurityContext.runAsUser`                | Set runAsUser                                                                                                                                                                  | `1001`                  |
| `haproxy.containerSecurityContext.runAsGroup`               | Set runAsGroup                                                                                                                                                                 | `1001`                  |
| `haproxy.containerSecurityContext.runAsNonRoot`             | Set runAsNonRoot                                                                                                                                                               | `true`                  |
| `haproxy.containerSecurityContext.privileged`               | Set privileged                                                                                                                                                                 | `false`                 |
| `haproxy.containerSecurityContext.readOnlyRootFilesystem`   | Set readOnlyRootFilesystem                                                                                                                                                     | `true`                  |
| `haproxy.containerSecurityContext.allowPrivilegeEscalation` | Set allowPrivilegeEscalation                                                                                                                                                   | `false`                 |
| `haproxy.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                             | `["ALL"]`               |
| `haproxy.containerSecurityContext.seccompProfile.type`      | Set seccomp profile                                                                                                                                                            | `RuntimeDefault`        |
| `haproxy.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if haproxy.resources is set | `none`                  |
| `haproxy.resources.requests.cpu`                            | The requested CPU of the container                                                                                                                                             | `250m`                  |
| `haproxy.resources.requests.memory`                         | The requested memory of the container                                                                                                                                          | `256Mi`                 |
| `haproxy.resources.limits.memory`                           | The memory limit of the container                                                                                                                                              | `1Gi`                   |
| `haproxy.startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                            | `false`                 |
| `haproxy.startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                         | `0`                     |
| `haproxy.startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                | `3`                     |
| `haproxy.startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                               | `3`                     |
| `haproxy.startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                             | `20`                    |
| `haproxy.startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                             | `1`                     |
| `haproxy.livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                           | `true`                  |
| `haproxy.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                        | `0`                     |
| `haproxy.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                               | `10`                    |
| `haproxy.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                              | `3`                     |
| `haproxy.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                            | `3`                     |
| `haproxy.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                            | `1`                     |
| `haproxy.readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                          | `true`                  |
| `haproxy.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                       | `0`                     |
| `haproxy.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                              | `5`                     |
| `haproxy.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                             | `3`                     |
| `haproxy.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                           | `3`                     |
| `haproxy.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                           | `1`                     |
| `haproxy.customStartupProbe`                                | Override default startup probe                                                                                                                                                 | `{}`                    |
| `haproxy.customLivenessProbe`                               | Override default liveness probe                                                                                                                                                | `{}`                    |
| `haproxy.customReadinessProbe`                              | Override default readiness probe                                                                                                                                               | `{}`                    |
| `haproxy.command`                                           | Override default container command (useful when using custom images)                                                                                                           | `[]`                    |
| `haproxy.args`                                              | Override default container args (useful when using custom images)                                                                                                              | `[]`                    |
| `haproxy.lifecycleHooks`                                    | Lifecycle hooks of the container. By default the entries in Kubernetes wait for `cluster.preStopSleepSeconds` before they stop                                                 | `{}`                    |
| `haproxy.extraEnvVars`                                      | Extra environment variables for the container                                                                                                                                  | `[]`                    |
| `haproxy.extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables                                                                                                                 | `""`                    |
| `haproxy.extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables                                                                                                                    | `""`                    |
| `haproxy.extraVolumeMounts`                                 | Extra volume mounts for the container                                                                                                                                          | `[]`                    |
| `dnsmasq.image.registry`                                    | Dnsmasq image registry                                                                                                                                                         | `ghcr.io`               |
| `dnsmasq.image.repository`                                  | Dnsmasq image repository                                                                                                                                                       | `fivetime/dnsmasq`      |
| `dnsmasq.image.tag`                                         | Dnsmasq image tag                                                                                                                                                              | `latest`                |
| `dnsmasq.image.digest`                                      | Dnsmasq image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                        | `""`                    |
| `dnsmasq.image.pullPolicy`                                  | Dnsmasq image pull policy                                                                                                                                                      | `IfNotPresent`          |
| `dnsmasq.image.pullSecrets`                                 | Dnsmasq image pull secrets                                                                                                                                                     | `[]`                    |
| `dnsmasq.upstreamServers`                                   | Resolvers for all names that are not taken over                                                                                                                                | `["1.1.1.1","8.8.8.8"]` |
| `dnsmasq.cacheSize`                                         | Number of names in the DNS cache                                                                                                                                               | `10000`                 |
| `dnsmasq.localTTL`                                          | TTL of the answers for the hosts that are taken over                                                                                                                           | `60`                    |
| `dnsmasq.extraConfig`                                       | Extra lines for dnsmasq.conf, e.g. server=/corp.example/10.0.0.53                                                                                                              | `""`                    |
| `dnsmasq.containerSecurityContext.enabled`                  | Enable the Security Context of the container                                                                                                                                   | `true`                  |
| `dnsmasq.containerSecurityContext.runAsUser`                | Set runAsUser                                                                                                                                                                  | `1001`                  |
| `dnsmasq.containerSecurityContext.runAsGroup`               | Set runAsGroup                                                                                                                                                                 | `1001`                  |
| `dnsmasq.containerSecurityContext.runAsNonRoot`             | Set runAsNonRoot                                                                                                                                                               | `true`                  |
| `dnsmasq.containerSecurityContext.privileged`               | Set privileged                                                                                                                                                                 | `false`                 |
| `dnsmasq.containerSecurityContext.readOnlyRootFilesystem`   | Set readOnlyRootFilesystem                                                                                                                                                     | `true`                  |
| `dnsmasq.containerSecurityContext.allowPrivilegeEscalation` | Set allowPrivilegeEscalation                                                                                                                                                   | `false`                 |
| `dnsmasq.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                             | `["ALL"]`               |
| `dnsmasq.containerSecurityContext.seccompProfile.type`      | Set seccomp profile                                                                                                                                                            | `RuntimeDefault`        |
| `dnsmasq.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if dnsmasq.resources is set | `none`                  |
| `dnsmasq.resources.requests.cpu`                            | The requested CPU of the container                                                                                                                                             | `50m`                   |
| `dnsmasq.resources.requests.memory`                         | The requested memory of the container                                                                                                                                          | `32Mi`                  |
| `dnsmasq.resources.limits.memory`                           | The memory limit of the container                                                                                                                                              | `128Mi`                 |
| `dnsmasq.startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                            | `true`                  |
| `dnsmasq.startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                         | `0`                     |
| `dnsmasq.startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                | `3`                     |
| `dnsmasq.startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                               | `3`                     |
| `dnsmasq.startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                             | `200`                   |
| `dnsmasq.startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                             | `1`                     |
| `dnsmasq.livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                           | `true`                  |
| `dnsmasq.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                        | `0`                     |
| `dnsmasq.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                               | `10`                    |
| `dnsmasq.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                              | `3`                     |
| `dnsmasq.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                            | `3`                     |
| `dnsmasq.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                            | `1`                     |
| `dnsmasq.readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                          | `true`                  |
| `dnsmasq.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                       | `0`                     |
| `dnsmasq.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                              | `5`                     |
| `dnsmasq.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                             | `3`                     |
| `dnsmasq.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                           | `3`                     |
| `dnsmasq.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                           | `1`                     |
| `dnsmasq.customStartupProbe`                                | Override default startup probe                                                                                                                                                 | `{}`                    |
| `dnsmasq.customLivenessProbe`                               | Override default liveness probe                                                                                                                                                | `{}`                    |
| `dnsmasq.customReadinessProbe`                              | Override default readiness probe                                                                                                                                               | `{}`                    |
| `dnsmasq.command`                                           | Override default container command (useful when using custom images)                                                                                                           | `[]`                    |
| `dnsmasq.args`                                              | Override default container args (useful when using custom images)                                                                                                              | `[]`                    |
| `dnsmasq.lifecycleHooks`                                    | Lifecycle hooks of the container. By default the entries in Kubernetes wait for `cluster.preStopSleepSeconds` before they stop                                                 | `{}`                    |
| `dnsmasq.extraEnvVars`                                      | Extra environment variables for the container                                                                                                                                  | `[]`                    |
| `dnsmasq.extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables                                                                                                                 | `""`                    |
| `dnsmasq.extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables                                                                                                                    | `""`                    |
| `dnsmasq.extraVolumeMounts`                                 | Extra volume mounts for the container                                                                                                                                          | `[]`                    |
| `sync.image.registry`                                       | Python image registry                                                                                                                                                          | `docker.io`             |
| `sync.image.repository`                                     | Python image repository                                                                                                                                                        | `library/python`        |
| `sync.image.tag`                                            | Python image tag                                                                                                                                                               | `3.14-alpine`           |
| `sync.image.digest`                                         | Python image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                         | `""`                    |
| `sync.image.pullPolicy`                                     | Python image pull policy                                                                                                                                                       | `IfNotPresent`          |
| `sync.image.pullSecrets`                                    | Python image pull secrets                                                                                                                                                      | `[]`                    |
| `sync.containerSecurityContext.enabled`                     | Enable the Security Context of the container                                                                                                                                   | `true`                  |
| `sync.containerSecurityContext.runAsUser`                   | Set runAsUser                                                                                                                                                                  | `1001`                  |
| `sync.containerSecurityContext.runAsGroup`                  | Set runAsGroup                                                                                                                                                                 | `1001`                  |
| `sync.containerSecurityContext.runAsNonRoot`                | Set runAsNonRoot                                                                                                                                                               | `true`                  |
| `sync.containerSecurityContext.privileged`                  | Set privileged                                                                                                                                                                 | `false`                 |
| `sync.containerSecurityContext.readOnlyRootFilesystem`      | Set readOnlyRootFilesystem                                                                                                                                                     | `true`                  |
| `sync.containerSecurityContext.allowPrivilegeEscalation`    | Set allowPrivilegeEscalation                                                                                                                                                   | `false`                 |
| `sync.containerSecurityContext.capabilities.drop`           | List of capabilities to be dropped                                                                                                                                             | `["ALL"]`               |
| `sync.containerSecurityContext.seccompProfile.type`         | Set seccomp profile                                                                                                                                                            | `RuntimeDefault`        |
| `sync.resourcesPreset`                                      | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if sync.resources is set    | `none`                  |
| `sync.resources.requests.cpu`                               | The requested CPU of the container                                                                                                                                             | `20m`                   |
| `sync.resources.requests.memory`                            | The requested memory of the container                                                                                                                                          | `48Mi`                  |
| `sync.resources.limits.memory`                              | The memory limit of the container                                                                                                                                              | `128Mi`                 |
| `sync.livenessProbe.enabled`                                | Enable livenessProbe                                                                                                                                                           | `true`                  |
| `sync.livenessProbe.initialDelaySeconds`                    | Initial delay seconds for livenessProbe                                                                                                                                        | `0`                     |
| `sync.livenessProbe.periodSeconds`                          | Period seconds for livenessProbe                                                                                                                                               | `60`                    |
| `sync.livenessProbe.timeoutSeconds`                         | Timeout seconds for livenessProbe                                                                                                                                              | `5`                     |
| `sync.livenessProbe.failureThreshold`                       | Failure threshold for livenessProbe                                                                                                                                            | `3`                     |
| `sync.livenessProbe.successThreshold`                       | Success threshold for livenessProbe                                                                                                                                            | `1`                     |
| `sync.livenessProbe.terminationGracePeriodSeconds`          | Seconds that the container has to stop after a failed livenessProbe                                                                                                            | `30`                    |
| `sync.customLivenessProbe`                                  | Override default liveness probe                                                                                                                                                | `{}`                    |
| `sync.command`                                              | Override default container command (useful when using custom images)                                                                                                           | `[]`                    |
| `sync.args`                                                 | Override default container args (useful when using custom images)                                                                                                              | `[]`                    |
| `sync.lifecycleHooks`                                       | Lifecycle hooks of the container                                                                                                                                               | `{}`                    |
| `sync.extraEnvVars`                                         | Extra environment variables for the container                                                                                                                                  | `[]`                    |
| `sync.extraEnvVarsCM`                                       | Name of an existing ConfigMap with extra environment variables                                                                                                                 | `""`                    |
| `sync.extraEnvVarsSecret`                                   | Name of an existing Secret with extra environment variables                                                                                                                    | `""`                    |
| `sync.extraVolumeMounts`                                    | Extra volume mounts for the container                                                                                                                                          | `[]`                    |

### Entry parameters for Kubernetes

| Name                                                  | Description                                                                                                      | Value                                                        |
| ----------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------ |
| `cluster.enabled`                                     | Deploy the entry for Kubernetes                                                                                  | `true`                                                       |
| `cluster.replicaCount`                                | Number of entries                                                                                                | `3`                                                          |
| `cluster.revisionHistoryLimit`                        | Number of old ReplicaSets to retain to allow rollback                                                            | `10`                                                         |
| `cluster.minReadySeconds`                             | Seconds that a new pod must be ready before the update goes on                                                   | `5`                                                          |
| `cluster.updateStrategy.type`                         | Update strategy type                                                                                             | `RollingUpdate`                                              |
| `cluster.updateStrategy.rollingUpdate.maxUnavailable` | Pods that may be missing during an update                                                                        | `0`                                                          |
| `cluster.updateStrategy.rollingUpdate.maxSurge`       | Pods that may be added during an update                                                                          | `1`                                                          |
| `cluster.preStopSleepSeconds`                         | Seconds that a terminating pod keeps working, until the load balancer no longer uses it                          | `20`                                                         |
| `cluster.terminationGracePeriodSeconds`               | Seconds that a terminating pod has for its running downloads, preStopSleepSeconds included                       | `600`                                                        |
| `cluster.podLabels`                                   | Extra labels for the pods                                                                                        | `{}`                                                         |
| `cluster.podAnnotations`                              | Annotations for the pods                                                                                         | `{}`                                                         |
| `cluster.podAffinityPreset`                           | Pod affinity preset. Ignored if `cluster.affinity` is set. Allowed values: `soft` or `hard`                      | `""`                                                         |
| `cluster.podAntiAffinityPreset`                       | Pod anti-affinity preset. Ignored if `cluster.affinity` is set. Allowed values: `soft` or `hard`                 | `soft`                                                       |
| `cluster.nodeAffinityPreset.type`                     | Node affinity preset type. Ignored if `cluster.affinity` is set. Allowed values: `soft` or `hard`                | `""`                                                         |
| `cluster.nodeAffinityPreset.key`                      | Node label key to match. Ignored if `cluster.affinity` is set                                                    | `""`                                                         |
| `cluster.nodeAffinityPreset.values`                   | Node label values to match. Ignored if `cluster.affinity` is set                                                 | `[]`                                                         |
| `cluster.affinity`                                    | Affinity for pod assignment                                                                                      | `{}`                                                         |
| `cluster.nodeSelector`                                | Node labels for pod assignment                                                                                   | `{}`                                                         |
| `cluster.tolerations`                                 | Tolerations for pod assignment                                                                                   | `[]`                                                         |
| `cluster.topologySpreadConstraints`                   | Topology Spread Constraints for pod assignment                                                                   | `[]`                                                         |
| `cluster.priorityClassName`                           | Priority class of the pods                                                                                       | `""`                                                         |
| `cluster.schedulerName`                               | Name of the scheduler (other than default)                                                                       | `""`                                                         |
| `cluster.runtimeClassName`                            | Name of the runtime class of the pods                                                                            | `""`                                                         |
| `cluster.service.type`                                | Service type. The cached hosts resolve to the load balancer addresses, or to the cluster IPs for the other types | `LoadBalancer`                                               |
| `cluster.service.nodePorts.dns`                       | Node port for DNS over UDP                                                                                       | `""`                                                         |
| `cluster.service.nodePorts.dnsTcp`                    | Node port for DNS over TCP                                                                                       | `""`                                                         |
| `cluster.service.nodePorts.http`                      | Node port for HTTP                                                                                               | `""`                                                         |
| `cluster.service.nodePorts.https`                     | Node port for HTTPS                                                                                              | `""`                                                         |
| `cluster.service.sessionAffinity`                     | Control where client requests go, to the same pod or round-robin                                                 | `None`                                                       |
| `cluster.service.sessionAffinityConfig`               | Additional settings for the sessionAffinity                                                                      | `{}`                                                         |
| `cluster.service.extraPorts`                          | Extra ports of the Service, e.g. for a container in `sidecars`                                                   | `[]`                                                         |
| `cluster.service.ipFamilyPolicy`                      | IP family policy of the Service                                                                                  | `PreferDualStack`                                            |
| `cluster.service.clusterIP`                           | Cluster IP of the Service                                                                                        | `""`                                                         |
| `cluster.service.loadBalancerIP`                      | Load balancer IP                                                                                                 | `""`                                                         |
| `cluster.service.loadBalancerClass`                   | Load balancer class                                                                                              | `""`                                                         |
| `cluster.service.loadBalancerSourceRanges`            | Networks that may use the load balancer. An empty list allows everyone: never do that on a public address        | `["10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","fc00::/7"]` |
| `cluster.service.externalTrafficPolicy`               | External traffic policy                                                                                          | `Cluster`                                                    |
| `cluster.service.labels`                              | Extra labels for the Service                                                                                     | `{}`                                                         |
| `cluster.service.annotations`                         | Annotations for the Service                                                                                      | `{}`                                                         |
| `cluster.pdb.create`                                  | Create a PodDisruptionBudget                                                                                     | `true`                                                       |
| `cluster.pdb.minAvailable`                            | Minimum number or percentage of pods that must remain available                                                  | `""`                                                         |
| `cluster.pdb.maxUnavailable`                          | Maximum number or percentage of pods that may be unavailable. Defaults to `1` if both are empty                  | `""`                                                         |

### Entry parameters for isolated OVN networks

| Name                                                           | Description                                                                                                                                                                       | Value                              |
| -------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------- |
| `networkEntry.networks`                                        | Isolated networks, each with a name and the ID of the Neutron network                                                                                                             | `[]`                               |
| `networkEntry.existingConfigmap`                               | Read the networks from this ConfigMap instead of the list above. Edits apply without a Helm upgrade                                                                               | `""`                               |
| `networkEntry.existingSecret`                                  | Secret with the OS_* variables of an account that can manage ports in these networks                                                                                              | `""`                               |
| `networkEntry.dnsCachedHostsOnly`                              | Answer only for the cached hosts and refuse every other name                                                                                                                      | `false`                            |
| `networkEntry.bridge`                                          | OVS bridge of the nodes                                                                                                                                                           | `br-int`                           |
| `networkEntry.terminationGracePeriodSeconds`                   | Seconds that the pods need to terminate gracefully                                                                                                                                | `30`                               |
| `networkEntry.podLabels`                                       | Extra labels for the pods                                                                                                                                                         | `{}`                               |
| `networkEntry.podAnnotations`                                  | Annotations for the pods                                                                                                                                                          | `{}`                               |
| `networkEntry.nodeAffinityPreset.type`                         | Node affinity preset type. Allowed values: `soft` or `hard`                                                                                                                       | `""`                               |
| `networkEntry.nodeAffinityPreset.key`                          | Node label key to match                                                                                                                                                           | `""`                               |
| `networkEntry.nodeAffinityPreset.values`                       | Node label values to match                                                                                                                                                        | `[]`                               |
| `networkEntry.nodeSelector`                                    | Node labels for pod assignment                                                                                                                                                    | `{}`                               |
| `networkEntry.tolerations`                                     | Tolerations for pod assignment                                                                                                                                                    | `[]`                               |
| `networkEntry.priorityClassName`                               | Priority class of the pods                                                                                                                                                        | `""`                               |
| `networkEntry.schedulerName`                                   | Name of the scheduler (other than default)                                                                                                                                        | `""`                               |
| `networkEntry.runtimeClassName`                                | Name of the runtime class of the pods                                                                                                                                             | `""`                               |
| `keepalived.image.registry`                                    | Keepalived image registry                                                                                                                                                         | `quay.io`                          |
| `keepalived.image.repository`                                  | Keepalived image repository                                                                                                                                                       | `openstack.kolla/keepalived`       |
| `keepalived.image.tag`                                         | Keepalived image tag                                                                                                                                                              | `2026.1-debian-trixie`             |
| `keepalived.image.digest`                                      | Keepalived image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                        | `""`                               |
| `keepalived.image.pullPolicy`                                  | Keepalived image pull policy                                                                                                                                                      | `IfNotPresent`                     |
| `keepalived.image.pullSecrets`                                 | Keepalived image pull secrets                                                                                                                                                     | `[]`                               |
| `keepalived.containerSecurityContext.enabled`                  | Enable the Security Context of the container                                                                                                                                      | `true`                             |
| `keepalived.containerSecurityContext.runAsUser`                | Set runAsUser                                                                                                                                                                     | `0`                                |
| `keepalived.containerSecurityContext.privileged`               | Set privileged                                                                                                                                                                    | `false`                            |
| `keepalived.containerSecurityContext.readOnlyRootFilesystem`   | Set readOnlyRootFilesystem                                                                                                                                                        | `true`                             |
| `keepalived.containerSecurityContext.allowPrivilegeEscalation` | Set allowPrivilegeEscalation                                                                                                                                                      | `false`                            |
| `keepalived.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                | `["ALL"]`                          |
| `keepalived.containerSecurityContext.capabilities.add`         | List of capabilities to be added                                                                                                                                                  | `["NET_ADMIN","NET_RAW","SETGID"]` |
| `keepalived.containerSecurityContext.seccompProfile.type`      | Set seccomp profile                                                                                                                                                               | `RuntimeDefault`                   |
| `keepalived.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if keepalived.resources is set | `none`                             |
| `keepalived.resources.requests.cpu`                            | The requested CPU of the container                                                                                                                                                | `20m`                              |
| `keepalived.resources.requests.memory`                         | The requested memory of the container                                                                                                                                             | `32Mi`                             |
| `keepalived.resources.limits.memory`                           | The memory limit of the container                                                                                                                                                 | `64Mi`                             |
| `keepalived.livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                              | `true`                             |
| `keepalived.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                           | `0`                                |
| `keepalived.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                  | `30`                               |
| `keepalived.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                 | `5`                                |
| `keepalived.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                               | `3`                                |
| `keepalived.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                               | `1`                                |
| `keepalived.customLivenessProbe`                               | Override default liveness probe                                                                                                                                                   | `{}`                               |
| `keepalived.command`                                           | Override default container command (useful when using custom images)                                                                                                              | `[]`                               |
| `keepalived.args`                                              | Override default container args (useful when using custom images)                                                                                                                 | `[]`                               |
| `keepalived.lifecycleHooks`                                    | Lifecycle hooks of the container                                                                                                                                                  | `{}`                               |
| `keepalived.extraEnvVars`                                      | Extra environment variables for the container                                                                                                                                     | `[]`                               |
| `keepalived.extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables                                                                                                                    | `""`                               |
| `keepalived.extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables                                                                                                                       | `""`                               |
| `keepalived.extraVolumeMounts`                                 | Extra volume mounts for the container                                                                                                                                             | `[]`                               |
| `controller.interval`                                          | Seconds between two checks of the networks                                                                                                                                        | `30`                               |
| `controller.podSecurityContext.enabled`                        | Enable the Security Context of the pod                                                                                                                                            | `true`                             |
| `controller.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                | `Always`                           |
| `controller.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                    | `[]`                               |
| `controller.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                       | `[]`                               |
| `controller.podSecurityContext.fsGroup`                        | Set fsGroup                                                                                                                                                                       | `1001`                             |
| `controller.containerSecurityContext.enabled`                  | Enable the Security Context of the container                                                                                                                                      | `true`                             |
| `controller.containerSecurityContext.runAsUser`                | Set runAsUser                                                                                                                                                                     | `1001`                             |
| `controller.containerSecurityContext.runAsGroup`               | Set runAsGroup                                                                                                                                                                    | `1001`                             |
| `controller.containerSecurityContext.runAsNonRoot`             | Set runAsNonRoot                                                                                                                                                                  | `true`                             |
| `controller.containerSecurityContext.privileged`               | Set privileged                                                                                                                                                                    | `false`                            |
| `controller.containerSecurityContext.readOnlyRootFilesystem`   | Set readOnlyRootFilesystem                                                                                                                                                        | `true`                             |
| `controller.containerSecurityContext.allowPrivilegeEscalation` | Set allowPrivilegeEscalation                                                                                                                                                      | `false`                            |
| `controller.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                | `["ALL"]`                          |
| `controller.containerSecurityContext.seccompProfile.type`      | Set seccomp profile                                                                                                                                                               | `RuntimeDefault`                   |
| `controller.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if controller.resources is set | `none`                             |
| `controller.resources.requests.cpu`                            | The requested CPU of the container                                                                                                                                                | `20m`                              |
| `controller.resources.requests.memory`                         | The requested memory of the container                                                                                                                                             | `48Mi`                             |
| `controller.resources.limits.memory`                           | The memory limit of the container                                                                                                                                                 | `128Mi`                            |
| `controller.livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                              | `true`                             |
| `controller.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                           | `0`                                |
| `controller.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                  | `60`                               |
| `controller.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                 | `5`                                |
| `controller.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                               | `3`                                |
| `controller.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                               | `1`                                |
| `controller.customLivenessProbe`                               | Override default liveness probe                                                                                                                                                   | `{}`                               |
| `controller.command`                                           | Override default container command (useful when using custom images)                                                                                                              | `[]`                               |
| `controller.args`                                              | Override default container args (useful when using custom images)                                                                                                                 | `[]`                               |
| `controller.lifecycleHooks`                                    | Lifecycle hooks of the container                                                                                                                                                  | `{}`                               |
| `controller.extraEnvVars`                                      | Extra environment variables for the container                                                                                                                                     | `[]`                               |
| `controller.extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables                                                                                                                    | `""`                               |
| `controller.extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables                                                                                                                       | `""`                               |
| `controller.extraVolumes`                                      | Extra volumes for the pod                                                                                                                                                         | `[]`                               |
| `controller.extraVolumeMounts`                                 | Extra volume mounts for the container                                                                                                                                             | `[]`                               |
| `controller.hostAliases`                                       | Host aliases of the pod                                                                                                                                                           | `[]`                               |
| `controller.podLabels`                                         | Extra labels for the pod                                                                                                                                                          | `{}`                               |
| `controller.podAnnotations`                                    | Annotations for the pod                                                                                                                                                           | `{}`                               |
| `controller.affinity`                                          | Affinity for pod assignment                                                                                                                                                       | `{}`                               |
| `controller.nodeSelector`                                      | Node labels for pod assignment                                                                                                                                                    | `{}`                               |
| `controller.tolerations`                                       | Tolerations for pod assignment                                                                                                                                                    | `[]`                               |
| `controller.priorityClassName`                                 | Priority class of the pod                                                                                                                                                         | `""`                               |
| `controller.schedulerName`                                     | Name of the scheduler (other than default)                                                                                                                                        | `""`                               |
| `controller.runtimeClassName`                                  | Name of the runtime class of the pod                                                                                                                                              | `""`                               |
| `controller.serviceAccount.create`                             | Create a ServiceAccount                                                                                                                                                           | `true`                             |
| `controller.serviceAccount.name`                               | Name of the ServiceAccount (defaults to <fullname>-controller)                                                                                                                    | `""`                               |
| `controller.serviceAccount.annotations`                        | Annotations for the ServiceAccount                                                                                                                                                | `{}`                               |
| `controller.serviceAccount.automountServiceAccountToken`       | Mount the token in every pod. The controller does not need it                                                                                                                     | `false`                            |

### Network policy parameters

| Name                                    | Description                                                                                                                          | Value  |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ | ------ |
| `networkPolicy.enabled`                 | Create NetworkPolicies for the entries and the controller                                                                            | `true` |
| `networkPolicy.allowExternal`           | Accept clients from everywhere. When false, only the namespaces below are accepted, besides the entries themselves                   | `true` |
| `networkPolicy.allowExternalEgress`     | Allow the pods to reach every port and destination                                                                                   | `true` |
| `networkPolicy.kubeAPIServerPorts`      | Ports of the Kubernetes API server, by default 443, 6443 and 8443. Used if `networkPolicy.allowExternalEgress` is false              | `[]`   |
| `networkPolicy.openstackPorts`          | Ports of Keystone and Neutron, by default 443, 5000 and 9696. Used by the controller if `networkPolicy.allowExternalEgress` is false | `[]`   |
| `networkPolicy.ingressNSMatchLabels`    | Labels of the namespaces whose pods are accepted, used if `networkPolicy.allowExternal` is false                                     | `{}`   |
| `networkPolicy.ingressNSPodMatchLabels` | Labels of the accepted pods in these namespaces                                                                                      | `{}`   |
| `networkPolicy.extraIngress`            | Extra ingress rules for the entries in Kubernetes                                                                                    | `[]`   |
| `networkPolicy.extraEgress`             | Extra egress rules for all pods, used if `networkPolicy.allowExternalEgress` is false                                                | `[]`   |

### Metrics parameters

| Name                                       | Description                                                                           | Value   |
| ------------------------------------------ | ------------------------------------------------------------------------------------- | ------- |
| `metrics.enabled`                          | Expose the Prometheus metrics of HAProxy, on port 8404 of all entries                 | `false` |
| `metrics.service.ports.metrics`            | Metrics service port                                                                  | `8404`  |
| `metrics.service.annotations`              | Annotations for the metrics service. By default the ones that let Prometheus find it  | `{}`    |
| `metrics.serviceMonitor.enabled`           | Create ServiceMonitor Resource for scraping metrics using Prometheus Operator         | `false` |
| `metrics.serviceMonitor.namespace`         | Namespace for the ServiceMonitor Resource (defaults to the Release Namespace)         | `""`    |
| `metrics.serviceMonitor.interval`          | Interval at which metrics should be scraped.                                          | `""`    |
| `metrics.serviceMonitor.scrapeTimeout`     | Timeout after which the scrape is ended                                               | `""`    |
| `metrics.serviceMonitor.labels`            | Additional labels that can be used so ServiceMonitor will be discovered by Prometheus | `{}`    |
| `metrics.serviceMonitor.annotations`       | Annotations for the ServiceMonitor                                                    | `{}`    |
| `metrics.serviceMonitor.selector`          | Prometheus instance selector labels                                                   | `{}`    |
| `metrics.serviceMonitor.jobLabel`          | The name of the label on the target service to use as the job name in prometheus.     | `""`    |
| `metrics.serviceMonitor.honorLabels`       | honorLabels chooses the metric's labels on collisions with target labels              | `false` |
| `metrics.serviceMonitor.relabelings`       | RelabelConfigs to apply to samples before scraping                                    | `[]`    |
| `metrics.serviceMonitor.metricRelabelings` | MetricRelabelConfigs to apply to samples before ingestion                             | `[]`    |
| `metrics.prometheusRule.enabled`           | Create a PrometheusRule for Prometheus Operator                                       | `false` |
| `metrics.prometheusRule.namespace`         | Namespace for the PrometheusRule Resource (defaults to the Release Namespace)         | `""`    |
| `metrics.prometheusRule.labels`            | Additional labels that can be used so PrometheusRule will be discovered by Prometheus | `{}`    |
| `metrics.prometheusRule.rules`             | PrometheusRule rules to configure                                                     | `[]`    |

### Other parameters

| Name                                          | Description                                                                            | Value   |
| --------------------------------------------- | -------------------------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Create a ServiceAccount for the entry pods                                             | `true`  |
| `serviceAccount.name`                         | Name of the ServiceAccount (defaults to <fullname>)                                    | `""`    |
| `serviceAccount.annotations`                  | Annotations for the ServiceAccount                                                     | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Mount the token in every container. The entries do not need it                         | `false` |
| `rbac.create`                                 | Create the Roles and RoleBindings, one pair of them in the namespace of Traffic Server | `true`  |

## Troubleshooting

| 现象 | 原因和处理 |
| --- | --- |
| 第一次安装后 Pod 一直未就绪 | 看 `sync` 的日志。`certificate … is being issued` 表示 cert-manager 还没签发，用 `kubectl describe certificate` 查原因 |
| `sync` 日志里有 `404`，提到 ConfigMap | `ats.name`、`ats.namespace` 或 `ats.remapConfigMap` 不对，或 ATS 还没部署 |
| 某个域名没有被接管 | `sync` 日志里的 `is not taken over` 后面写了原因 |
| 客户端报证书错误 | 没有信任 `ats-tproxy-ca-bundle` 里的 CA，或程序用自己的信任库（Java、部分容器镜像） |
| 返回 421 | 设了 `forward` 之后，握手域名和 `Host` 必须一致 |
| 隔离网络的入口没有创建 | 看 `ats-tproxy-networks-status`，`state: Error` 后面写了原因；另看 `controller` 的日志 |
| 启用严格的出口策略后，日志里有 `timed out` | 有端口没有放行，见[网络策略](#网络策略) |

查看 `sync` 的日志：

```console
kubectl logs --namespace ats-tproxy --selector ats-tproxy/serves=hosts --container sync
```

Find more information about how to deal with common errors related to Bitnami's Helm charts in [this troubleshooting guide](https://docs.bitnami.com/general/how-to/troubleshoot-helm-chart-issues).

## Upgrading

### To 1.0.0

参数有这些变化，不支持旧的名字，用了旧名字时升级会直接报错：

| 0.5.0 | 1.0.0 |
| --- | --- |
| `networks` | `networkEntry.networks` |
| `networkEntry.openstackSecret` | `networkEntry.existingSecret` |
| `networkEntry.existingConfigMap` | `networkEntry.existingConfigmap` |
| `cluster.networkPolicy.*` | `networkPolicy.*` |

其他变化：

- NetworkPolicy 默认开启，见[网络策略](#网络策略)。
- 需要 Kubernetes 1.25+。
- 资源名、selector、CA、入口地址和转发规则都不变。

⚠ 隔离网络的两个入口会依次更新，VIP 每次切换时，正在进行的下载会中断。实测（每个客户端持续发新请求）：

| | K8s 入口 | 隔离网络 |
| --- | --- | --- |
| 新建 HTTPS 连接失败 | 0/515 | 4/519，都在 VIP 切换的瞬间 |
| DNS 查询失败 | 1/2640 | 2/2631 |

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
