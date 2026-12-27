<!--- app-name: ATS Mirrors -->

# ATS Mirrors packaged by Broadcom

Apache Traffic Server（ATS）前面的软件包镜像站。客户端把软件源改成 `https://mirrors.example.com/ubuntu/` 这样的地址，文件第一次被请求时回源，之后由缓存提供。**不需要预先同步**。

## TL;DR

```console
helm install ats-mirrors oci://REGISTRY_NAME/REPOSITORY_NAME/ats-mirrors --namespace ATS_NAMESPACE
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字，`ATS_NAMESPACE` 换成 ATS 的命名空间。

## Introduction

```text
apt 访问 https://mirrors.example.com/ubuntu/dists/...
  1. nginx 按第一段路径找到仓库，其余路径原样转发
  2. 按网址固定交给某个 ATS Pod，每个文件只存一份
  3. ATS 命中直接返回，没有就回源
```

默认有 20 个仓库：Ubuntu、Debian、Rocky、Alma、CentOS Stream、Fedora、EPEL、Oracle、Alpine，以及停止维护版本的归档。

和 `ats-tproxy` 的区别：

| | `ats-mirrors` | `ats-tproxy` |
|---|---|---|
| 客户端要改什么 | 软件源地址 | DNS，并信任私有 CA |
| 证书 | 可以用公信证书 | 私有 CA |
| 适合谁 | 任何人 | 只限自己管理的机器 |

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- 用 `trafficserver` chart 部署好的 ATS
- HTTPS 需要 cert-manager，或自己提供证书（`tls.existingSecret`）

换 nginx 镜像时，开源版要 1.27.4 或更新，并且带 shell 和 awk。`helm test` 还需要镜像里有 curl。

## Installing the Chart

```console
helm install ats-mirrors oci://REGISTRY_NAME/REPOSITORY_NAME/ats-mirrors --namespace ats-mirrors --create-namespace --values values.yaml
```

`values.yaml` 至少要写 ATS 在哪里：

```yaml
hostnames: [mirrors.example.com]
ats:
  name: ats-trafficserver   # ATS 的 StatefulSet
  namespace: ats
  replicas: 3               # 和 ATS 的副本数一致
```

安装后检查每个仓库：

```console
helm test ats-mirrors --namespace ats-mirrors --logs
```

`trafficserver` 1.0.6 起，默认规则已包含这里的全部默认仓库。ATS 用自己的规则时，[要先补上](#给-ats-加规则)。

下文的命令都按 release 名 `ats-mirrors`、命名空间 `ats-mirrors` 写。release 名里不含 `ats-mirrors` 时，资源名是 `<release>-ats-mirrors`。

## Uninstalling the Chart

```console
helm uninstall ats-mirrors --namespace ats-mirrors
```

⚠ 先把客户端的软件源改走，否则它们装不了软件包。ATS 和它的缓存不受影响。证书的 Secret（`ats-mirrors-tls`）会留下，不再使用时手动删除。

## Configuration and installation details

### 给 ATS 加规则

每个仓库要有一条 ATS 规则。源站只在 `repositories` 里写一次，规则由 chart 生成：

```console
helm get notes ats-mirrors --namespace ats-mirrors
```

```text
map http://ubuntu.mirrors.local/ https://archive.ubuntu.com/ubuntu/
map http://debian.mirrors.local/ https://deb.debian.org/debian/
...
```

粘贴到 `trafficserver` chart 的 `remapConfig`，注意：

- 同一个主机名以 ATS 里**排在前面**的规则为准，要先删掉旧的。
- 改 `remapConfig` 会逐个重启 ATS Pod。
- 不要给规则加集群内转发（`@strategy`）：nginx 已经按网址分好了 Pod，再加会多转一次、多存一份。已有的规则带着它也能用。
- ATS 已有别的主机名时，不用加新规则，设 `ats.hostSuffix` 或单个仓库的 `host` 去对应。

改完检查。少了规则或规则指错地方时，客户端只会看到 404，像是文件不存在，所以一定要跑：

```console
helm test ats-mirrors --namespace ats-mirrors --logs
```

```text
alma: ok
debian: NO RULE in remap.config
fedora: FAILED, linux/development/... answered 404. Is the origin in remap.config the right one?
docker-apt: has a rule, answered 200 (no probe, so it may be a wrong one)
```

测试取的是每个仓库的 `probe` 文件，要求直接返回 200。

### 增减仓库

```yaml
repositories:
  docker-apt:                        # 新增：/docker-apt/...
    origin: https://download.docker.com/linux/ubuntu/
    probe: dists/noble/InRelease     # 可选，一个长期存在的文件，给 helm test 用
  oracle:
    enabled: false                   # 去掉默认的
```

`origin` 必须以 `/` 结尾。两个仓库的源站不同时，不能用同一个 `host`：ATS 只认第一条规则，另一个仓库会取错文件。所有人都能下载，不要放需要登录的源站。

停止维护的版本在单独的归档仓库里，例如 `debian-archive`、`centos-vault`。每个仓库名对应一个上游目录，名字后面的路径和上游完全一样。归档版本没有安全更新。

源站的重定向：

- 跳到 `origin` 或 `redirects` 里的地址（`http` 和 `https` 都算），改写回镜像站。
- 跳到别处，原样交给客户端，这部分流量**不走缓存**。例如 `download.opensuse.org` 会把文件请求跳到各地镜像，所以默认没有它。

### 证书

```yaml
hostnames: [mirrors.example.com]
tls:
  enabled: true
  certManager:
    issuerRef:
      name: letsencrypt
```

- HTTP 一直可用，不等证书，也不跳转到 HTTPS。证书签发或续期后自动生效（几分钟内），不用重启。第一次安装时，HTTPS 在这之前会握手失败。
- 建议客户端用 HTTPS：apt 会验证索引签名，dnf 多数只验证软件包，不验证索引。

### 开放到公网

ATS 本身不要开放，它可能还代理别的网站。这里只开放 `repositories` 里的路径，只读，不带客户端的任何凭据，也不存查询参数。

公网下载占用的是自己的上行带宽，开放前先设限制，自己的网络可以豁免：

```yaml
limits:
  trustedNetworks: [10.0.0.0/8, fc00::/7]
  connectionsPerClient: 16     # 每个地址，每个 Pod
  connectionsTotal: 100        # 所有外部地址合计，每个 Pod
  ratePerConnection: 1m        # 每秒字节数，100 x 1m 就是每个 Pod 的上限
```

限制靠客户端地址，所以 `service.externalTrafficPolicy` 默认是 `Local`。前面还有代理时设 `realIP.trustedProxies`，否则所有人会被当成同一个地址。

### 故障时的表现

| 情况 | 表现 |
|---|---|
| 一个 ATS Pod 不可用 | 换到别的 Pod。连不上的请求一般多等 2 秒，实测最慢 8.5 秒。它负责的文件要重新回源。恢复后或换了 IP，对应关系不变 |
| ATS 全部不可用 | 502。nginx 的 Pod 仍是就绪状态，ATS 恢复后自动恢复，不用重启 |
| ATS 还没部署 | nginx 照常启动 |
| 源站返回 404、5xx | 原样返回，不重试，也不把 ATS Pod 当作故障 |
| 更新或缩容 | 旧 Pod 等正在进行的下载完成、客户端收完数据才退出，最多 `terminationGracePeriodSeconds`，到时仍没下完的会中断 |

改 `ats.replicas` 后，约有一部分网址换到别的 Pod，要重新回源。它必须和 ATS 的副本数一致。

### 日志

每个请求一行 JSON。`age` 是文件在缓存里的秒数，为 `0` 或空说明刚从源站取来；`upstream` 是实际用的 ATS Pod，有多个说明换过。

### 网络策略

`networkPolicy.enabled` 默认是 `true`：任何人都能访问 HTTP 和 HTTPS，Pod 只能访问 DNS 和 ATS 所在的命名空间。

只允许部分客户端时：

```yaml
networkPolicy:
  allowExternal: false
  ingressNSMatchLabels: {kubernetes.io/metadata.name: builds}
  extraIngress:                    # 集群外的客户端
    - from: [{ipBlock: {cidr: 10.0.0.0/8}}]
      ports: [{port: http}, {port: https}]
```

### 资源请求和限制

默认的 `resources` 已够一般使用，所以 `resourcesPreset` 默认不生效。要改用它，先清空 `resources`（写 `resources: null`）。生产环境请按实际流量设置。

### 诊断模式

`diagnosticMode.enabled: true` 会把容器的命令换成 `sleep` 并关闭探针。⚠ 镜像站此时不应答。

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

### Mirror parameters

| Name                          | Description                                                                                                                  | Value             |
| ----------------------------- | ---------------------------------------------------------------------------------------------------------------------------- | ----------------- |
| `hostnames`                   | Names of the mirror. Other names are refused. An empty list accepts every name                                               | `[]`              |
| `repositories`                | Repositories of the mirror: name, and its origin, host, redirects, probe and enabled. By default 20 of them, see values.yaml | `{}`              |
| `indexPage.enabled`           | Serve a page at /                                                                                                            | `true`            |
| `indexPage.title`             | Title of the page                                                                                                            | `Package mirror`  |
| `indexPage.content`           | HTML of the page instead of the built-in one                                                                                 | `""`              |
| `limits.trustedNetworks`      | Networks without any limit, e.g. the own data center                                                                         | `[]`              |
| `limits.connectionsPerClient` | Downloads that one address may have at a time, in one pod. 0 is no limit                                                     | `128`             |
| `limits.connectionsTotal`     | Downloads that all addresses together may have at a time, in one pod. 0 is no limit                                          | `0`               |
| `limits.ratePerConnection`    | Bytes per second for one download, e.g. 10m. 0 is no limit. Multiplied by connectionsTotal it is the most that a pod sends   | `0`               |
| `realIP.trustedProxies`       | Networks of the proxies whose header is believed                                                                             | `[]`              |
| `realIP.header`               | Header with the address of the client                                                                                        | `X-Forwarded-For` |

### Traffic Server parameters

| Name                  | Description                                                                                                                       | Value               |
| --------------------- | --------------------------------------------------------------------------------------------------------------------------------- | ------------------- |
| `ats.name`            | Name of the StatefulSet of Traffic Server                                                                                         | `ats-trafficserver` |
| `ats.namespace`       | Namespace of Traffic Server (defaults to the one of this release)                                                                 | `""`                |
| `ats.replicas`        | Number of Traffic Server pods, the same as replicaCount there. Each URL always goes to the same pod, so every file is stored once | `1`                 |
| `ats.port`            | HTTP port of the Traffic Server pods                                                                                              | `8080`              |
| `ats.headlessService` | Headless Service of Traffic Server (defaults to <ats.name>-headless)                                                              | `""`                |
| `ats.hostSuffix`      | Appended to the name of a repository for the host name in its rule                                                                | `.mirrors.local`    |
| `ats.denyPaths`       | Paths of Traffic Server itself that clients must not see. Its plugins answer them for every host                                  | `["/_stats"]`       |

### TLS parameters

| Name                              | Description                                                                               | Value             |
| --------------------------------- | ----------------------------------------------------------------------------------------- | ----------------- |
| `tls.enabled`                     | Serve HTTPS as well                                                                       | `false`           |
| `tls.existingSecret`              | Existing Secret with tls.crt and tls.key. When empty, cert-manager issues the certificate | `""`              |
| `tls.certManager.issuerRef.name`  | Name of the issuer                                                                        | `""`              |
| `tls.certManager.issuerRef.kind`  | Kind of the issuer                                                                        | `ClusterIssuer`   |
| `tls.certManager.issuerRef.group` | API group of the issuer                                                                   | `cert-manager.io` |
| `tls.certManager.duration`        | Lifetime of the certificate (defaults to the one of the issuer)                           | `""`              |
| `tls.certManager.renewBefore`     | Time before the end at which it is renewed (defaults to the one of cert-manager)          | `""`              |

### NGINX parameters

| Name                                                | Description                                                                                                                                                            | Value                         |
| --------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------- |
| `image.registry`                                    | NGINX image registry                                                                                                                                                   | `docker.io`                   |
| `image.repository`                                  | NGINX image repository                                                                                                                                                 | `nginxinc/nginx-unprivileged` |
| `image.tag`                                         | NGINX image tag                                                                                                                                                        | `1.30.6-alpine`               |
| `image.digest`                                      | NGINX image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                  | `""`                          |
| `image.pullPolicy`                                  | NGINX image pull policy                                                                                                                                                | `IfNotPresent`                |
| `image.pullSecrets`                                 | NGINX image pull secrets                                                                                                                                               | `[]`                          |
| `workerProcesses`                                   | Number of worker processes                                                                                                                                             | `4`                           |
| `workerConnections`                                 | Connections of each worker. One download takes two                                                                                                                     | `8192`                        |
| `containerPorts.http`                               | Container port for HTTP                                                                                                                                                | `8080`                        |
| `containerPorts.https`                              | Container port for HTTPS                                                                                                                                               | `8443`                        |
| `containerPorts.health`                             | Container port for the probes. No Service has it                                                                                                                       | `8081`                        |
| `extraContainerPorts`                               | Extra ports of the NGINX container                                                                                                                                     | `[]`                          |
| `extraHttpConfig`                                   | Extra lines for the http block                                                                                                                                         | `""`                          |
| `extraServerConfig`                                 | Extra lines for the server block of the mirror                                                                                                                         | `""`                          |
| `command`                                           | Override the command of the container. The default waits for the running downloads when the pod stops                                                                  | `[]`                          |
| `args`                                              | Override the args of the container                                                                                                                                     | `[]`                          |
| `extraEnvVars`                                      | Extra environment variables for the container                                                                                                                          | `[]`                          |
| `extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables                                                                                                         | `""`                          |
| `extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables                                                                                                            | `""`                          |
| `lifecycleHooks`                                    | Lifecycle hooks of the container. By default it waits for `preStopSleepSeconds` before it stops                                                                        | `{}`                          |
| `containerSecurityContext.enabled`                  | Enable the Security Context of the container                                                                                                                           | `true`                        |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in the container                                                                                                                                   | `{}`                          |
| `containerSecurityContext.runAsUser`                | Set runAsUser                                                                                                                                                          | `101`                         |
| `containerSecurityContext.runAsGroup`               | Set runAsGroup                                                                                                                                                         | `101`                         |
| `containerSecurityContext.runAsNonRoot`             | Set runAsNonRoot                                                                                                                                                       | `true`                        |
| `containerSecurityContext.privileged`               | Set privileged                                                                                                                                                         | `false`                       |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set readOnlyRootFilesystem                                                                                                                                             | `true`                        |
| `containerSecurityContext.allowPrivilegeEscalation` | Set allowPrivilegeEscalation                                                                                                                                           | `false`                       |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                     | `["ALL"]`                     |
| `containerSecurityContext.seccompProfile.type`      | Set seccomp profile                                                                                                                                                    | `RuntimeDefault`              |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set | `none`                        |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory. By default 250m CPU and 256Mi memory are requested, with a limit of 1Gi memory           | `{}`                          |
| `startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                    | `false`                       |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                 | `0`                           |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                        | `5`                           |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                       | `3`                           |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                     | `12`                          |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                     | `1`                           |
| `livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                   | `true`                        |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                | `0`                           |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                       | `10`                          |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                      | `3`                           |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                    | `3`                           |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                    | `1`                           |
| `readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                  | `true`                        |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                               | `0`                           |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                      | `5`                           |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                     | `3`                           |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                   | `3`                           |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                   | `1`                           |
| `customStartupProbe`                                | Override default startup probe                                                                                                                                         | `{}`                          |
| `customLivenessProbe`                               | Override default liveness probe                                                                                                                                        | `{}`                          |
| `customReadinessProbe`                              | Override default readiness probe                                                                                                                                       | `{}`                          |
| `extraVolumeMounts`                                 | Extra volume mounts for the container                                                                                                                                  | `[]`                          |

### Deployment parameters

| Name                                          | Description                                                                                     | Value           |
| --------------------------------------------- | ----------------------------------------------------------------------------------------------- | --------------- |
| `replicaCount`                                | Number of pods                                                                                  | `2`             |
| `revisionHistoryLimit`                        | Number of old ReplicaSets to retain to allow rollback                                           | `10`            |
| `minReadySeconds`                             | Seconds that a new pod must be ready before the update goes on                                  | `5`             |
| `updateStrategy.type`                         | Update strategy type                                                                            | `RollingUpdate` |
| `updateStrategy.rollingUpdate.maxUnavailable` | Pods that may be missing during an update                                                       | `0`             |
| `updateStrategy.rollingUpdate.maxSurge`       | Pods that may be added during an update                                                         | `1`             |
| `preStopSleepSeconds`                         | Seconds that a terminating pod keeps working, until the load balancer no longer uses it         | `15`            |
| `terminationGracePeriodSeconds`               | Seconds that a terminating pod has for its running downloads, preStopSleepSeconds included      | `600`           |
| `automountServiceAccountToken`                | Mount Service Account token in the pods. The mirror does not need it                            | `false`         |
| `hostAliases`                                 | Host aliases of the pods                                                                        | `[]`            |
| `podLabels`                                   | Extra labels for the pods                                                                       | `{}`            |
| `podAnnotations`                              | Annotations for the pods                                                                        | `{}`            |
| `podAffinityPreset`                           | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`             | `""`            |
| `podAntiAffinityPreset`                       | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`        | `soft`          |
| `nodeAffinityPreset.type`                     | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`       | `""`            |
| `nodeAffinityPreset.key`                      | Node label key to match. Ignored if `affinity` is set                                           | `""`            |
| `nodeAffinityPreset.values`                   | Node label values to match. Ignored if `affinity` is set                                        | `[]`            |
| `affinity`                                    | Affinity for pod assignment                                                                     | `{}`            |
| `nodeSelector`                                | Node labels for pod assignment                                                                  | `{}`            |
| `tolerations`                                 | Tolerations for pod assignment                                                                  | `[]`            |
| `topologySpreadConstraints`                   | Topology Spread Constraints for pod assignment                                                  | `[]`            |
| `priorityClassName`                           | Priority class of the pods                                                                      | `""`            |
| `schedulerName`                               | Name of the scheduler (other than default)                                                      | `""`            |
| `podSecurityContext.enabled`                  | Enable the Security Context of the pods                                                         | `true`          |
| `podSecurityContext.fsGroupChangePolicy`      | Set filesystem group change policy                                                              | `Always`        |
| `podSecurityContext.sysctls`                  | Set kernel settings using the sysctl interface                                                  | `[]`            |
| `podSecurityContext.supplementalGroups`       | Set filesystem extra groups                                                                     | `[]`            |
| `podSecurityContext.fsGroup`                  | Group that may read the certificate                                                             | `101`           |
| `extraVolumes`                                | Extra volumes for the pods                                                                      | `[]`            |
| `initContainers`                              | Extra init containers for the pods                                                              | `[]`            |
| `sidecars`                                    | Extra containers for the pods                                                                   | `[]`            |
| `pdb.create`                                  | Create a PodDisruptionBudget                                                                    | `true`          |
| `pdb.minAvailable`                            | Minimum number or percentage of pods that must remain available                                 | `""`            |
| `pdb.maxUnavailable`                          | Maximum number or percentage of pods that may be unavailable. Defaults to `1` if both are empty | `""`            |

### Traffic exposure parameters

| Name                                    | Description                                                                                              | Value             |
| --------------------------------------- | -------------------------------------------------------------------------------------------------------- | ----------------- |
| `service.type`                          | Service type                                                                                             | `LoadBalancer`    |
| `service.ports.http`                    | Service port for HTTP                                                                                    | `80`              |
| `service.ports.https`                   | Service port for HTTPS                                                                                   | `443`             |
| `service.nodePorts.http`                | Node port for HTTP                                                                                       | `""`              |
| `service.nodePorts.https`               | Node port for HTTPS                                                                                      | `""`              |
| `service.ipFamilyPolicy`                | IP family policy of the Service                                                                          | `PreferDualStack` |
| `service.clusterIP`                     | Cluster IP of the Service                                                                                | `""`              |
| `service.loadBalancerIP`                | Load balancer IP                                                                                         | `""`              |
| `service.loadBalancerClass`             | Load balancer class                                                                                      | `""`              |
| `service.loadBalancerSourceRanges`      | Networks that may use the load balancer. An empty list allows everyone                                   | `[]`              |
| `service.externalTrafficPolicy`         | External traffic policy. Local keeps the address of the client, which the limits and the log need        | `Local`           |
| `service.sessionAffinity`               | Control where client requests go, to the same pod or round-robin                                         | `None`            |
| `service.sessionAffinityConfig`         | Additional settings for the sessionAffinity                                                              | `{}`              |
| `service.extraPorts`                    | Extra ports of the Service, e.g. for a container in `sidecars`                                           | `[]`              |
| `service.labels`                        | Extra labels for the Service                                                                             | `{}`              |
| `service.annotations`                   | Annotations for the Service                                                                              | `{}`              |
| `networkPolicy.enabled`                 | Create a NetworkPolicy that opens HTTP and HTTPS to clients, and only DNS and Traffic Server to the pods | `true`            |
| `networkPolicy.allowExternal`           | Accept clients from everywhere. When false, only the namespaces below are accepted                       | `true`            |
| `networkPolicy.allowExternalEgress`     | Allow the pods to reach every port and destination                                                       | `false`           |
| `networkPolicy.ingressNSMatchLabels`    | Labels of the namespaces whose pods are accepted, used if `networkPolicy.allowExternal` is false         | `{}`              |
| `networkPolicy.ingressNSPodMatchLabels` | Labels of the accepted pods in these namespaces                                                          | `{}`              |
| `networkPolicy.extraIngress`            | Extra ingress rules                                                                                      | `[]`              |
| `networkPolicy.extraEgress`             | Extra egress rules, used if `networkPolicy.allowExternalEgress` is false                                 | `[]`              |

### Other parameters

| Name                                          | Description                                                                                 | Value   |
| --------------------------------------------- | ------------------------------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Create a ServiceAccount for the pods. The mirror does not need one                          | `false` |
| `serviceAccount.name`                         | Name of the ServiceAccount (defaults to <fullname>, or to `default` when it is not created) | `""`    |
| `serviceAccount.annotations`                  | Annotations for the ServiceAccount                                                          | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Mount the token in every pod that uses it. The mirror does not need it                      | `false` |

## Troubleshooting

| 现象 | 原因和处理 |
| --- | --- |
| 某个仓库全部 404 | ATS 少了规则或规则指错，跑 `helm test` 查 |
| 所有请求都是 404 | 访问用的域名不在 `hostnames` 里 |
| HTTPS 握手失败，HTTP 正常 | 证书还没签发，用 `kubectl describe certificate` 查；或域名不在 `hostnames` 里 |
| 502 | 连不上 ATS，检查 `ats.*` 和 ATS 的 Pod |
| 429 | 超过了 `limits` 的连接数。前面有代理时要设 `realIP.trustedProxies` |
| 400、405 | 路径里有 `..`；或用了 GET、HEAD 以外的方法 |
| 下载慢，`age` 总是 0 | 文件没有进缓存，看 ATS 的规则和空间 |

```console
kubectl logs --namespace ats-mirrors --selector app.kubernetes.io/component=mirror
```

Find more information about how to deal with common errors related to Bitnami's Helm charts in [this troubleshooting guide](https://docs.bitnami.com/general/how-to/troubleshoot-helm-chart-issues).

## Upgrading

### To 1.0.0

`nginx` 下面的参数都移到了顶层，不支持旧的名字，用了旧名字时升级会直接报错：

| 0.1.1 | 1.0.0 |
| --- | --- |
| `nginx.image` | `image` |
| `nginx.resources` | `resources` |
| `nginx.containerPorts` | `containerPorts` |
| `nginx.<其他参数>` | `<其他参数>` |

其他变化：

- 不能用的值在安装时就会报错，例如 `ats.replicas: 0`、写错的网段、同时设置 `pdb` 的两个值。
- 资源名、selector、地址、证书和 nginx 的转发规则都不变。

实测（ATS 10.2.1 三副本，3 个客户端持续新建 HTTPS 连接）：升级后再回滚，请求失败 0/211，跨越两次更新的 50 秒慢速下载完整。

⚠ 以后若把 `serviceAccount.create` 改为 `true`，就不要再回滚到没有它的版本：回滚会删掉 ServiceAccount，新 Pod 建不出来。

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
