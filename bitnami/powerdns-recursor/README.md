<!--- app-name: PowerDNS Recursor -->

# PowerDNS Recursor packaged by Broadcom

PowerDNS Recursor 是递归 DNS 服务器。它在互联网上查询域名，校验 DNSSEC，把内部域名转发给其他服务器，并能用响应策略区域（RPZ）拦截域名。

[Overview of PowerDNS Recursor](https://doc.powerdns.com/recursor/)

## TL;DR

```console
helm install recursor oci://REGISTRY_NAME/REPOSITORY_NAME/powerdns-recursor
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

这个 chart 部署 PowerDNS Recursor，使用 PowerDNS 官方镜像。它只负责查询，不保存自己的域名。要管理自己的域名，请使用 PowerDNS Authoritative Server。

## Prerequisites

- Kubernetes 1.23+；`LoadBalancer` 同时使用 UDP 和 TCP 端口时需要 1.26+
- Helm 3.8.0+
- Pod 能访问互联网的 53 端口（UDP 和 TCP），或者有可以转发的上级 DNS 服务器

## Installing the Chart

1. 写 `values.yaml`，允许客户端所在的网段：

   ```yaml
   acl:
     allowedNetworks:
       - 10.0.0.0/8
   ```

2. 安装：

   ```console
   helm install recursor oci://REGISTRY_NAME/REPOSITORY_NAME/powerdns-recursor --values values.yaml
   ```

3. 从集群里的 Pod 测试：

   ```console
   dig @recursor-powerdns-recursor example.com
   ```

没有回应时，先检查客户端地址是否在 `acl.allowedNetworks` 里。**不在名单里的查询会被直接忽略，不返回错误。** 有些集群的 Pod 不使用私有地址，要把 Pod 网段加进去。

## Uninstalling the Chart

```console
helm uninstall recursor
```

## Configuration and installation details

### Resource requests and limits

生产环境请设置 `resources`。内存主要取决于缓存条数，实测约 19 万条记录加 10 万条完整应答占用 175 MB。调大 `cache.maxEntries` 或 `packetCache.maxEntries` 时，要同时提高内存限制。

### Forwarding

把内部域名转发给指定的服务器：

```yaml
forwardZones:
  - zone: corp.example.com
    forwarders:
      - powerdns-auth
      - 192.0.2.53:5300
```

把所有查询交给上级 DNS 服务器，而不是自己到互联网上查询：

```yaml
forwardZones:
  - zone: "."
    recurse: true
    forwarders:
      - 192.0.2.1
```

- **`recurse`**：转发目标本身是递归服务器时，设为 `true`；是权威服务器时不用设置。
- **`forwarders`**：IP 地址或名字，可以加端口。名字每 `forwarderResolveInterval` 秒重新解析一次，地址变化后自动更新。
- **名字在启动时必须能解析**，否则 Pod 会反复重启，直到能解析为止。

### DNSSEC

默认校验 DNSSEC，签名错误的域名返回 `SERVFAIL`。

`forwardZones` 里的区域默认不校验，因为内部域名通常没有签名，校验会失败。`.` 是例外，仍然校验。如果转发的区域有签名：

- 是互联网上正常委派的域名：给这一项加上 `validate: true`。
- 是内部域名：添加信任锚点，值就是它的 DS 记录：

  ```yaml
  dnssec:
    trustAnchors:
      - name: corp.example.com
        dsrecords:
          - 54970 13 2 0123456789abcdef...
  ```

个别域名自己的签名有问题时，可以跳过校验：

```yaml
dnssec:
  negativeTrustAnchors:
    - name: broken.example.com
      reason: expired signature
```

### Blocking domains

直接写拦截名单：

```yaml
rpzs:
  - name: local
    content: |
      $TTL 300
      @ SOA localhost. root.localhost. 1 3600 600 86400 300
      @ NS localhost.
      ads.example.com CNAME .
      *.ads.example.com CNAME .
```

`CNAME .` 返回域名不存在。每个域名要写两行，第二行拦截它的子域名。

也可以从其他 DNS 服务器自动同步：

```yaml
rpzs:
  - name: rpz.example.com
    addresses:
      - 192.0.2.1
```

服务器要允许 Pod 的地址传送区域（AXFR）。不支持用 HTTP 网址下载。

名单较长时，用 `extraVolumes` 挂载文件，把 `name` 设为文件路径。ConfigMap 最大 1 MiB。

### Clients with only IPv6

```yaml
dns64Prefix: 64:ff9b::/96
```

只有 IPv4 地址的域名会得到合成的 IPv6 地址。网络里还需要使用同一前缀的 NAT64 网关。

### Access from outside the cluster

```yaml
service:
  type: LoadBalancer
acl:
  allowedNetworks:
    - 203.0.113.0/24
```

- **不要对所有地址开放**，否则会被用来攻击别人。
- `service.externalTrafficPolicy` 默认是 `Local`，用来保留客户端地址。改成 `Cluster` 后，访问控制看到的可能是节点地址。

### Lua

`luaScript` 可以修改查询和回应：

```yaml
luaScript: |
  function preresolve(dq)
    if dq.qname:equal("test.example.com") and dq.qtype == pdns.A then
      dq:addAnswer(pdns.A, "192.0.2.1")
      return true
    end
    return false
  end
```

### Other settings

其他设置写在 `extraConfiguration` 里，使用 [Recursor 自己的键名](https://doc.powerdns.com/recursor/yamlsettings.html)。它们会合并到生成的配置里，优先于其他参数；列表会整个替换。

```yaml
extraConfiguration:
  outgoing:
    network_timeout: 1000
  logging:
    protobuf_servers:
      - servers:
          - 192.0.2.10:4242
```

键名写错时 Pod 无法启动，日志里会有 `unknown field`。

要自己写全部配置，把它放进 ConfigMap 的 `recursor.yml`，再设置 `existingConfigmap`。端口要和 `containerPorts` 一致，并保留 `recursor.include_dir: /etc/recursor.d`，监听地址和密码在这个目录里。修改这个 ConfigMap 后要重启 Pod。

### Passwords

网页密码和 API 密钥自动生成，升级时保持不变。查看密码：

```console
kubectl get secret recursor-powerdns-recursor --output jsonpath='{.data.webserver-password}' | base64 -d
```

也可以自己准备 Secret：

```console
kubectl create secret generic recursor-passwords \
  --from-literal=webserver-username=admin \
  --from-literal=webserver-password="$(openssl rand -hex 16)" \
  --from-literal=webserver-api-key="$(openssl rand -hex 16)"
```

```yaml
existingSecret: recursor-passwords
```

修改已有的 Secret 后要重启 Pod。

### Metrics

```yaml
metrics:
  enabled: true
  serviceMonitor:
    enabled: true
```

ServiceMonitor 需要 Prometheus Operator，它会自动使用 Secret 里的用户名和密码。使用 `existingSecret` 时，里面必须有 `webserver-username`，否则 Prometheus Operator 会拒绝这个 ServiceMonitor。Recursor 本身不检查用户名。

网页、API 和指标在单独的 Service `<fullname>-webserver` 上，只能从集群内访问。

### Clearing the cache

每个副本有自己的缓存，要分别清除：

```console
kubectl get pods --selector app.kubernetes.io/instance=recursor --output name \
  | xargs -I{} kubectl exec {} --container recursor -- rec_control wipe-cache 'example.com$'
```

结尾的 `$` 表示包括所有子域名。

### Network policy

默认允许所有连接。设置 `networkPolicy.allowExternalEgress=false` 后，只能访问 53 和 853 端口，以及 `forwardZones` 和 `rpzs` 里写明的端口。

网络策略可能按 Pod 的端口判断。如果转发目标的 Service 端口是 53，而 Pod 监听其他端口，要加上 Pod 的端口：

```yaml
networkPolicy:
  allowExternalEgress: false
  extraEgress:
    - ports:
        - port: 5353
          protocol: UDP
        - port: 5353
          protocol: TCP
```

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.defaultStorageClass`                          | Global default StorageClass for Persistent Volume(s)                                                                                                                                                                                                                                                                                                                | `""`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                     | Description                                                                                       | Value           |
| ------------------------ | ------------------------------------------------------------------------------------------------- | --------------- |
| `nameOverride`           | String to partially override powerdns-recursor.fullname template (will maintain the release name) | `""`            |
| `fullnameOverride`       | String to fully override powerdns-recursor.fullname template                                      | `""`            |
| `namespaceOverride`      | String to fully override common.names.namespace                                                   | `""`            |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                              | `""`            |
| `clusterDomain`          | Kubernetes Cluster Domain                                                                         | `cluster.local` |
| `extraDeploy`            | Extra objects to deploy (value evaluated as a template)                                           | `[]`            |
| `commonLabels`           | Add labels to all the deployed resources                                                          | `{}`            |
| `commonAnnotations`      | Add annotations to all the deployed resources                                                     | `{}`            |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden)           | `false`         |
| `diagnosticMode.command` | Command to override all containers in the deployment                                              | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers in the deployment                                                 | `["infinity"]`  |

### PowerDNS Recursor parameters

| Name                            | Description                                                                                                                                                                                            | Value                       |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------- |
| `image.registry`                | PowerDNS Recursor image registry                                                                                                                                                                       | `docker.io`                 |
| `image.repository`              | PowerDNS Recursor image repository                                                                                                                                                                     | `powerdns/pdns-recursor-54` |
| `image.digest`                  | PowerDNS Recursor image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                      | `""`                        |
| `image.pullPolicy`              | PowerDNS Recursor image pull policy                                                                                                                                                                    | `IfNotPresent`              |
| `image.pullSecrets`             | PowerDNS Recursor image pull secrets                                                                                                                                                                   | `[]`                        |
| `acl.allowedNetworks`           | Networks that can send queries. The queries of all others are ignored                                                                                                                                  | `[]`                        |
| `listenAddresses`               | Addresses to listen on for DNS. IPv6 addresses are skipped if the pod has no IPv6                                                                                                                      | `[]`                        |
| `threads`                       | Number of threads for the queries                                                                                                                                                                      | `2`                         |
| `forwardZones`                  | Zones that are sent to other DNS servers instead of the servers on the internet                                                                                                                        | `[]`                        |
| `forwarderResolveInterval`      | Seconds after which the names of forwarders are resolved again                                                                                                                                         | `30`                        |
| `dnssec.validation`             | `off`, `process-no-validate`, `process`, `log-fail` or `validate`. With `validate`, answers with a wrong signature are refused for all clients                                                         | `validate`                  |
| `dnssec.logBogus`               | Log answers with a wrong signature                                                                                                                                                                     | `true`                      |
| `dnssec.trustAnchors`           | Additional trust anchors, for signed internal zones                                                                                                                                                    | `[]`                        |
| `dnssec.negativeTrustAnchors`   | Zones without validation, e.g. for unsigned internal zones below a signed domain                                                                                                                       | `[]`                        |
| `rpzs`                          | Response policy zones, which block or change answers. The first one that matches is used                                                                                                               | `[]`                        |
| `dns64Prefix`                   | Prefix to create AAAA records from A records for clients with only IPv6, e.g. 64:ff9b::/96                                                                                                             | `""`                        |
| `cache.maxEntries`              | Maximum number of entries. Raise the memory limit together with it                                                                                                                                     | `300000`                    |
| `cache.maxTTL`                  | Maximum time to keep an entry, in seconds                                                                                                                                                              | `86400`                     |
| `cache.maxNegativeTTL`          | Maximum time to keep that a name does not exist, in seconds                                                                                                                                            | `3600`                      |
| `cache.serveStaleExtensions`    | How many times 30 seconds an expired entry is still used while no server answers. 0 disables it                                                                                                        | `120`                       |
| `packetCache.enabled`           | Enable the cache of complete answers                                                                                                                                                                   | `true`                      |
| `packetCache.maxEntries`        | Maximum number of entries                                                                                                                                                                              | `100000`                    |
| `luaScript`                     | Lua script with functions such as preresolve, evaluated as a template                                                                                                                                  | `""`                        |
| `webserver.enabled`             | Enable the web server                                                                                                                                                                                  | `true`                      |
| `webserver.password`            | Password of the web page and the metrics. Generated if empty                                                                                                                                           | `""`                        |
| `webserver.apiKey`              | Key for the API. Generated if empty                                                                                                                                                                    | `""`                        |
| `webserver.allowedNetworks`     | Networks that can use the web server                                                                                                                                                                   | `[]`                        |
| `webserver.service.ports.http`  | Port of the Service for the web server, which is only available inside the cluster                                                                                                                     | `8082`                      |
| `webserver.service.annotations` | Annotations for the Service of the web server                                                                                                                                                          | `{}`                        |
| `existingSecret`                | Name of an existing secret with the keys `webserver-password` and `webserver-api-key`, and `webserver-username` for the ServiceMonitor. `webserver.password` and `webserver.apiKey` are ignored if set | `""`                        |
| `logging.level`                 | Level from 0 to 9. 6 includes information, 7 and higher are for debugging                                                                                                                              | `6`                         |
| `logging.queries`               | Log each query and its answer                                                                                                                                                                          | `false`                     |
| `extraConfiguration`            | Additional settings with the names of the recursor. They take precedence over the generated ones, and lists are replaced                                                                               | `{}`                        |
| `existingConfigmap`             | Name of an existing ConfigMap with the key `recursor.yml`, which replaces the whole generated configuration                                                                                            | `""`                        |
| `command`                       | Override default container command (useful when using custom images)                                                                                                                                   | `[]`                        |
| `args`                          | Override default container args (useful when using custom images)                                                                                                                                      | `[]`                        |
| `extraEnvVars`                  | Array with extra environment variables to add to the container                                                                                                                                         | `[]`                        |
| `extraEnvVarsCM`                | Name of existing ConfigMap containing extra env vars for the container                                                                                                                                 | `""`                        |
| `extraEnvVarsSecret`            | Name of existing Secret containing extra env vars for the container                                                                                                                                    | `""`                        |

### PowerDNS Recursor deployment parameters

| Name                                                | Description                                                                                                                                                                                                       | Value            |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `replicaCount`                                      | Number of replicas to deploy                                                                                                                                                                                      | `2`              |
| `containerPorts.dns`                                | Port for DNS                                                                                                                                                                                                      | `5353`           |
| `containerPorts.http`                               | Port for the web server                                                                                                                                                                                           | `8082`           |
| `extraContainerPorts`                               | Optionally specify extra list of additional ports for the container                                                                                                                                               | `[]`             |
| `livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                                                              | `true`           |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                           | `10`             |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                  | `10`             |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                 | `5`              |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                               | `6`              |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                               | `1`              |
| `readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                                                             | `true`           |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                          | `2`              |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                 | `5`              |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                | `5`              |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                              | `3`              |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                              | `1`              |
| `startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                                                               | `false`          |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                            | `5`              |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                   | `5`              |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                  | `5`              |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                | `60`             |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                | `1`              |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                               | `{}`             |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                              | `{}`             |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                                                | `{}`             |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production). | `small`          |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                 | `{}`             |
| `podSecurityContext.enabled`                        | Enable the security context of the pods                                                                                                                                                                           | `true`           |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                | `Always`         |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                    | `[]`             |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                       | `[]`             |
| `podSecurityContext.fsGroup`                        | Set fsGroup of the pods                                                                                                                                                                                           | `953`            |
| `containerSecurityContext.enabled`                  | Enable the security context of the containers                                                                                                                                                                     | `true`           |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                  | `{}`             |
| `containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                                        | `953`            |
| `containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                                                       | `953`            |
| `containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                                                     | `true`           |
| `containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                                       | `false`          |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                           | `true`           |
| `containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                                         | `false`          |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                | `["ALL"]`        |
| `containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                                                  | `RuntimeDefault` |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                                                                | `false`          |
| `hostNetwork`                                       | Use the network of the node                                                                                                                                                                                       | `false`          |
| `hostAliases`                                       | Deployment pod host aliases                                                                                                                                                                                       | `[]`             |
| `podLabels`                                         | Extra labels for the pods                                                                                                                                                                                         | `{}`             |
| `podAnnotations`                                    | Annotations for the pods                                                                                                                                                                                          | `{}`             |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                               | `""`             |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                          | `soft`           |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                         | `""`             |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                                                                             | `""`             |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                                                                          | `[]`             |
| `affinity`                                          | Affinity for pod assignment                                                                                                                                                                                       | `{}`             |
| `nodeSelector`                                      | Node labels for pod assignment                                                                                                                                                                                    | `{}`             |
| `tolerations`                                       | Tolerations for pod assignment                                                                                                                                                                                    | `[]`             |
| `topologySpreadConstraints`                         | Topology Spread Constraints for pod assignment spread across your cluster among failure domains                                                                                                                   | `[]`             |
| `updateStrategy.type`                               | Deployment strategy type.                                                                                                                                                                                         | `RollingUpdate`  |
| `revisionHistoryLimit`                              | Number of old ReplicaSets to keep                                                                                                                                                                                 | `10`             |
| `priorityClassName`                                 | Pod priority class name                                                                                                                                                                                           | `""`             |
| `runtimeClassName`                                  | Name of the runtime class to be used by the pods                                                                                                                                                                  | `""`             |
| `schedulerName`                                     | Name of the k8s scheduler (other than default) for the pods                                                                                                                                                       | `""`             |
| `terminationGracePeriodSeconds`                     | Seconds the pods need to terminate gracefully                                                                                                                                                                     | `""`             |
| `dnsPolicy`                                         | DNS policy of the pods                                                                                                                                                                                            | `""`             |
| `dnsConfig`                                         | DNS configuration of the pods                                                                                                                                                                                     | `{}`             |
| `lifecycleHooks`                                    | for the container to automate configuration before or after startup. By default, the container waits 5 seconds before it stops                                                                                    | `{}`             |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the pods                                                                                                                                                  | `[]`             |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the container                                                                                                                                        | `[]`             |
| `sidecars`                                          | Add additional sidecar containers to the pods                                                                                                                                                                     | `[]`             |
| `initContainers`                                    | Add additional init containers to the pods.                                                                                                                                                                       | `[]`             |
| `pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                                                                   | `true`           |
| `pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                                                                    | `""`             |
| `pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `pdb.minAvailable` and `pdb.maxUnavailable` are empty                                                                     | `""`             |
| `autoscaling.vpa.enabled`                           | Enable VPA                                                                                                                                                                                                        | `false`          |
| `autoscaling.vpa.annotations`                       | Annotations for VPA resource                                                                                                                                                                                      | `{}`             |
| `autoscaling.vpa.controlledResources`               | VPA List of resources that the vertical pod autoscaler can control. Defaults to cpu and memory                                                                                                                    | `[]`             |
| `autoscaling.vpa.maxAllowed`                        | VPA Max allowed resources for the pod                                                                                                                                                                             | `{}`             |
| `autoscaling.vpa.minAllowed`                        | VPA Min allowed resources for the pod                                                                                                                                                                             | `{}`             |
| `autoscaling.vpa.updatePolicy.updateMode`           | Autoscaling update policy                                                                                                                                                                                         | `Auto`           |
| `autoscaling.hpa.enabled`                           | Enable HPA                                                                                                                                                                                                        | `false`          |
| `autoscaling.hpa.minReplicas`                       | Minimum number of replicas                                                                                                                                                                                        | `2`              |
| `autoscaling.hpa.maxReplicas`                       | Maximum number of replicas                                                                                                                                                                                        | `5`              |
| `autoscaling.hpa.targetCPU`                         | Target CPU utilization percentage                                                                                                                                                                                 | `75`             |
| `autoscaling.hpa.targetMemory`                      | Target Memory utilization percentage                                                                                                                                                                              | `""`             |
| `autoscaling.hpa.behavior`                          | Scaling behavior                                                                                                                                                                                                  | `{}`             |

### Traffic Exposure parameters

| Name                                    | Description                                                                                                                | Value       |
| --------------------------------------- | -------------------------------------------------------------------------------------------------------------------------- | ----------- |
| `service.type`                          | Service type                                                                                                               | `ClusterIP` |
| `service.ports.dns`                     | Port for DNS, over UDP and TCP                                                                                             | `53`        |
| `service.nodePorts`                     | Specify the nodePort(s) value(s) for the LoadBalancer and NodePort service types.                                          | `{}`        |
| `service.ipFamilyPolicy`                | IP family policy: SingleStack, PreferDualStack or RequireDualStack                                                         | `""`        |
| `service.clusterIP`                     | PowerDNS Recursor service Cluster IP                                                                                       | `""`        |
| `service.loadBalancerIP`                | LoadBalancer service IP address                                                                                            | `""`        |
| `service.loadBalancerSourceRanges`      | PowerDNS Recursor service Load Balancer sources                                                                            | `[]`        |
| `service.loadBalancerClass`             | service Load Balancer class if service type is `LoadBalancer` (optional, cloud specific)                                   | `""`        |
| `service.extraPorts`                    | Extra ports to expose (normally used with the `sidecar` value)                                                             | `[]`        |
| `service.sessionAffinity`               | Session Affinity for Kubernetes service, can be "None" or "ClientIP"                                                       | `None`      |
| `service.sessionAffinityConfig`         | Additional settings for the sessionAffinity                                                                                | `{}`        |
| `service.annotations`                   | Service annotations                                                                                                        | `{}`        |
| `service.externalTrafficPolicy`         | Local keeps the addresses of the clients, which the access control and the limits need                                     | `Local`     |
| `networkPolicy.enabled`                 | Specifies whether a NetworkPolicy should be created                                                                        | `true`      |
| `networkPolicy.allowExternal`           | Don't require the label `<fullname>-client: "true"` for connections                                                        | `true`      |
| `networkPolicy.allowExternalEgress`     | Allow the pod to access any range of port and all destinations. Otherwise only DNS and the ports of the configured servers | `true`      |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                               | `[]`        |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy (ignored if allowExternalEgress=true)                                          | `[]`        |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                     | `{}`        |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                 | `{}`        |

### Metrics parameters

| Name                                       | Description                                                                                                                       | Value   |
| ------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `metrics.enabled`                          | Enable the resources for Prometheus. The web server has the metrics at /metrics, with the password                                | `false` |
| `metrics.serviceMonitor.enabled`           | Create ServiceMonitor Resource for scraping metrics using Prometheus Operator                                                     | `false` |
| `metrics.serviceMonitor.namespace`         | Namespace for the ServiceMonitor Resource (defaults to the Release Namespace). The secret with the password must also exist there | `""`    |
| `metrics.serviceMonitor.interval`          | Interval at which metrics should be scraped.                                                                                      | `""`    |
| `metrics.serviceMonitor.scrapeTimeout`     | Timeout after which the scrape is ended                                                                                           | `""`    |
| `metrics.serviceMonitor.labels`            | Additional labels that can be used so ServiceMonitor will be discovered by Prometheus                                             | `{}`    |
| `metrics.serviceMonitor.annotations`       | Annotations for the ServiceMonitor                                                                                                | `{}`    |
| `metrics.serviceMonitor.selector`          | Prometheus instance selector labels                                                                                               | `{}`    |
| `metrics.serviceMonitor.jobLabel`          | The name of the label on the target service to use as the job name in prometheus.                                                 | `""`    |
| `metrics.serviceMonitor.honorLabels`       | honorLabels chooses the metric's labels on collisions with target labels                                                          | `false` |
| `metrics.serviceMonitor.relabelings`       | RelabelConfigs to apply to samples before scraping                                                                                | `[]`    |
| `metrics.serviceMonitor.metricRelabelings` | MetricRelabelConfigs to apply to samples before ingestion                                                                         | `[]`    |
| `metrics.prometheusRule.enabled`           | Create a PrometheusRule for Prometheus Operator                                                                                   | `false` |
| `metrics.prometheusRule.namespace`         | Namespace for the PrometheusRule Resource (defaults to the Release Namespace)                                                     | `""`    |
| `metrics.prometheusRule.labels`            | Additional labels that can be used so PrometheusRule will be discovered by Prometheus                                             | `{}`    |
| `metrics.prometheusRule.rules`             | PrometheusRule rules to configure                                                                                                 | `[]`    |

### Other parameters

| Name                                          | Description                                                            | Value   |
| --------------------------------------------- | ---------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Enable creation of ServiceAccount                                      | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use.                                 | `""`    |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                   | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created | `false` |

## Troubleshooting

| 现象 | 原因和处理 |
| --- | --- |
| 查询没有回应 | 客户端地址不在 `acl.allowedNetworks` 里 |
| Pod 反复重启，日志有 `Could not resolve` | `forwarders` 里的名字无法解析 |
| Pod 反复重启，日志有 `unknown field` | `extraConfiguration` 里的键名写错 |
| 只有某个域名返回 `SERVFAIL` | 可能是签名有问题。用 `dig +cd` 再查一次，能查到就说明是 DNSSEC 校验失败 |
| 所有域名都返回 `SERVFAIL` | Pod 不能访问互联网的 53 端口。放开网络，或转发给上级 DNS 服务器 |
| 修改了域名，仍返回旧结果 | 旧结果还在缓存里，见“Clearing the cache” |

## Upgrading

### To 2.0.0

这个版本不兼容旧版本，请卸载后重新安装。大多数参数改了名：`config` 下的常用设置有了单独的参数，其他设置请写在 `extraConfiguration` 里。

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
