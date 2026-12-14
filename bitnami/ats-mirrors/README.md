<!--- app-name: ATS Mirrors -->

# Bitnami 风格 Helm Chart for ATS Mirrors

用 Apache Traffic Server（ATS）搭一个软件包镜像站。客户端把软件源改成 `https://mirrors.example.com/ubuntu/` 这样的地址，文件第一次被请求时回源，之后由缓存提供。**不需要预先同步**。

```text
apt 访问 https://mirrors.example.com/ubuntu/dists/...
  1. nginx 按第一段路径找到仓库，其余路径原样转发
  2. 按网址固定交给某个 ATS Pod，每个文件只存一份
  3. ATS 命中直接返回，没有就回源
```

ATS 用 `traffic-server` chart 部署。和 `ats-tproxy` 的区别：那个不改下载地址，但要 DNS 和私有 CA，只适合自己管理的机器；这个要改软件源地址，用公信证书，可以给任何人用。

## TL;DR

```bash
helm repo add fivetime https://fivetime.github.io/bitnami-helm-charts
helm install ats fivetime/trafficserver -n ats --create-namespace
helm install ats-mirrors fivetime/ats-mirrors -n ats
helm test ats-mirrors -n ats --logs
```

`trafficserver` 1.0.6 起，默认规则已包含这里的全部默认仓库。ATS 用自己的规则时，[要先补上](#给-ats-加规则)。下文命令按 release 名 `ats-mirrors` 写。

## 前提条件

- Kubernetes 1.23+
- Helm 3.8.0+
- 用 `traffic-server` chart 部署好的 ATS
- HTTPS 需要 cert-manager，或自己提供证书

换 nginx 镜像时，开源版要 1.27.4 或更新，并且带 shell 和 awk。

## 配置和安装详情

### 给 ATS 加规则

每个仓库要有一条 ATS 规则。源站只在 `repositories` 里写一次，规则由 chart 生成：

```bash
helm get notes ats-mirrors -n <命名空间>
```

```text
map http://ubuntu.mirrors.local/ https://archive.ubuntu.com/ubuntu/
map http://debian.mirrors.local/ https://deb.debian.org/debian/
...
```

粘贴到 `traffic-server` chart 的 `remapConfig`，注意：

- 同一个主机名以 ATS 里**排在前面**的规则为准，要先删掉旧的。
- 改 `remapConfig` 会逐个重启 ATS Pod。
- 不要给规则加集群内转发（`@strategy`）：nginx 已经按网址分好了 Pod，再加会多转一次、多存一份。已有的规则带着它也能用。
- ATS 已有别的主机名时，不用加新规则，设 `ats.hostSuffix` 或单个仓库的 `host` 去对应。

改完检查。少了规则或规则指错地方时，客户端只会看到 404，像是文件不存在，所以一定要跑：

```bash
helm test ats-mirrors -n <命名空间> --logs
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

`origin` 必须以 `/` 结尾。所有人都能下载，不要放需要登录的源站。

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

- HTTP 一直可用，不等证书，也不跳转到 HTTPS。证书签发或续期后自动生效（几分钟内），不用重启。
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

| Name                          | Description                                                                                                                | Value             |
| ----------------------------- | -------------------------------------------------------------------------------------------------------------------------- | ----------------- |
| `hostnames`                   | Names of the mirror. Other names are refused. An empty list accepts every name                                             | `[]`              |
| `repositories`                | Repositories of the mirror: name, and its origin, host, redirects, probe and enabled                                       | `{}`              |
| `indexPage.enabled`           | Serve a page at /                                                                                                          | `true`            |
| `indexPage.title`             | Title of the page                                                                                                          | `Package mirror`  |
| `indexPage.content`           | HTML of the page instead of the built-in one                                                                               | `""`              |
| `limits.trustedNetworks`      | Networks without any limit, e.g. the own data center                                                                       | `[]`              |
| `limits.connectionsPerClient` | Downloads that one address may have at a time, in one pod. 0 is no limit                                                   | `128`             |
| `limits.connectionsTotal`     | Downloads that all addresses together may have at a time, in one pod. 0 is no limit                                        | `0`               |
| `limits.ratePerConnection`    | Bytes per second for one download, e.g. 10m. 0 is no limit. Multiplied by connectionsTotal it is the most that a pod sends | `0`               |
| `realIP.trustedProxies`       | Networks of the proxies whose header is believed                                                                           | `[]`              |
| `realIP.header`               | Header with the address of the client                                                                                      | `X-Forwarded-For` |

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

| Name                                                      | Description                                                                                                                                                                  | Value                         |
| --------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------- |
| `nginx.image.registry`                                    | NGINX image registry                                                                                                                                                         | `docker.io`                   |
| `nginx.image.repository`                                  | NGINX image repository                                                                                                                                                       | `nginxinc/nginx-unprivileged` |
| `nginx.image.tag`                                         | NGINX image tag                                                                                                                                                              | `1.30.6-alpine`               |
| `nginx.image.digest`                                      | NGINX image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                        | `""`                          |
| `nginx.image.pullPolicy`                                  | NGINX image pull policy                                                                                                                                                      | `IfNotPresent`                |
| `nginx.image.pullSecrets`                                 | NGINX image pull secrets                                                                                                                                                     | `[]`                          |
| `nginx.workerProcesses`                                   | Number of worker processes                                                                                                                                                   | `4`                           |
| `nginx.workerConnections`                                 | Connections of each worker. One download takes two                                                                                                                           | `8192`                        |
| `nginx.containerPorts.http`                               | Container port for HTTP                                                                                                                                                      | `8080`                        |
| `nginx.containerPorts.https`                              | Container port for HTTPS                                                                                                                                                     | `8443`                        |
| `nginx.containerPorts.health`                             | Container port for the probes. No Service has it                                                                                                                             | `8081`                        |
| `nginx.extraHttpConfig`                                   | Extra lines for the http block                                                                                                                                               | `""`                          |
| `nginx.extraServerConfig`                                 | Extra lines for the server block of the mirror                                                                                                                               | `""`                          |
| `nginx.containerSecurityContext.enabled`                  | Enable the Security Context of the container                                                                                                                                 | `true`                        |
| `nginx.containerSecurityContext.runAsUser`                | Set runAsUser                                                                                                                                                                | `101`                         |
| `nginx.containerSecurityContext.runAsGroup`               | Set runAsGroup                                                                                                                                                               | `101`                         |
| `nginx.containerSecurityContext.runAsNonRoot`             | Set runAsNonRoot                                                                                                                                                             | `true`                        |
| `nginx.containerSecurityContext.privileged`               | Set privileged                                                                                                                                                               | `false`                       |
| `nginx.containerSecurityContext.readOnlyRootFilesystem`   | Set readOnlyRootFilesystem                                                                                                                                                   | `true`                        |
| `nginx.containerSecurityContext.allowPrivilegeEscalation` | Set allowPrivilegeEscalation                                                                                                                                                 | `false`                       |
| `nginx.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                           | `["ALL"]`                     |
| `nginx.containerSecurityContext.seccompProfile.type`      | Set seccomp profile                                                                                                                                                          | `RuntimeDefault`              |
| `nginx.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if nginx.resources is set | `none`                        |
| `nginx.resources`                                         | Set container requests and limits for different resources like CPU or memory                                                                                                 | `{}`                          |
| `nginx.livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                         | `true`                        |
| `nginx.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                      | `0`                           |
| `nginx.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                             | `10`                          |
| `nginx.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                            | `3`                           |
| `nginx.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                          | `3`                           |
| `nginx.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                          | `1`                           |
| `nginx.readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                        | `true`                        |
| `nginx.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                     | `0`                           |
| `nginx.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                            | `5`                           |
| `nginx.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                           | `3`                           |
| `nginx.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                         | `3`                           |
| `nginx.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                         | `1`                           |
| `nginx.customLivenessProbe`                               | Override default liveness probe                                                                                                                                              | `{}`                          |
| `nginx.customReadinessProbe`                              | Override default readiness probe                                                                                                                                             | `{}`                          |
| `nginx.extraVolumeMounts`                                 | Extra volume mounts for the container                                                                                                                                        | `[]`                          |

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
| `podSecurityContext.fsGroup`                  | Group that may read the certificate                                                             | `101`           |
| `extraVolumes`                                | Extra volumes for the pods                                                                      | `[]`            |
| `initContainers`                              | Extra init containers for the pods                                                              | `[]`            |
| `sidecars`                                    | Extra containers for the pods                                                                   | `[]`            |
| `pdb.create`                                  | Create a PodDisruptionBudget                                                                    | `true`          |
| `pdb.minAvailable`                            | Minimum number or percentage of pods that must remain available                                 | `""`            |
| `pdb.maxUnavailable`                          | Maximum number or percentage of pods that may be unavailable. Defaults to `1` if both are empty | `""`            |

### Traffic exposure parameters

| Name                                | Description                                                                                              | Value             |
| ----------------------------------- | -------------------------------------------------------------------------------------------------------- | ----------------- |
| `service.type`                      | Service type                                                                                             | `LoadBalancer`    |
| `service.ports.http`                | Service port for HTTP                                                                                    | `80`              |
| `service.ports.https`               | Service port for HTTPS                                                                                   | `443`             |
| `service.nodePorts.http`            | Node port for HTTP                                                                                       | `""`              |
| `service.nodePorts.https`           | Node port for HTTPS                                                                                      | `""`              |
| `service.ipFamilyPolicy`            | IP family policy of the Service                                                                          | `PreferDualStack` |
| `service.clusterIP`                 | Cluster IP of the Service                                                                                | `""`              |
| `service.loadBalancerIP`            | Load balancer IP                                                                                         | `""`              |
| `service.loadBalancerClass`         | Load balancer class                                                                                      | `""`              |
| `service.loadBalancerSourceRanges`  | Networks that may use the load balancer. An empty list allows everyone                                   | `[]`              |
| `service.externalTrafficPolicy`     | External traffic policy. Local keeps the address of the client, which the limits and the log need        | `Local`           |
| `service.labels`                    | Extra labels for the Service                                                                             | `{}`              |
| `service.annotations`               | Annotations for the Service                                                                              | `{}`              |
| `networkPolicy.enabled`             | Create a NetworkPolicy that opens HTTP and HTTPS to clients, and only DNS and Traffic Server to the pods | `true`            |
| `networkPolicy.allowExternalEgress` | Allow the pods to reach every port and destination                                                       | `false`           |
| `networkPolicy.extraIngress`        | Extra ingress rules                                                                                      | `[]`              |
| `networkPolicy.extraEgress`         | Extra egress rules                                                                                       | `[]`              |

## 许可证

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
