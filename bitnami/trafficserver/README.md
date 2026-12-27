<!--- app-name: Apache Traffic Server -->

# Apache Traffic Server packaged by Broadcom

Apache Traffic Server（ATS）是高性能的 HTTP 代理和缓存。这个 chart 把它部署成缓存服务：单个副本，或者多个副本按 URL 分工的集群。

[Overview of Apache Traffic Server](https://trafficserver.apache.org)

## TL;DR

```console
helm install trafficserver oci://REGISTRY_NAME/REPOSITORY_NAME/trafficserver
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

ATS 只回答 `remapConfig` 里有规则的主机名，默认规则是常见 Linux 发行版和容器镜像仓库的 `*.mirrors.local`。客户端要能把这些名字解析到 Service 的地址。

镜像使用 ATS 官方镜像。

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- 块存储的 StorageClass，支持 `ReadWriteOnce`。ATS 用 `O_DIRECT` 读写缓存，在 CephFS、NFS 上很慢

## Installing the Chart

```console
helm install trafficserver oci://REGISTRY_NAME/REPOSITORY_NAME/trafficserver --set service.type=ClusterIP
```

用默认规则试一下：

```console
kubectl run client --rm -i --restart=Never --image=nginx:alpine -- curl -sI -H 'Host: alpine.mirrors.local' http://trafficserver/latest-stable/main/x86_64/APKINDEX.tar.gz
```

## Uninstalling the Chart

```console
helm uninstall trafficserver
```

缓存卷会保留，不需要时手动删除：

```console
kubectl delete pvc --selector app.kubernetes.io/instance=trafficserver
```

## Configuration and installation details

### Resource requests and limits

默认的 `resourcesPreset: small` 只适合试用，生产环境请设置 `resources`。内存除了 `recordsConfig.records.cache.ram_cache.size`，还要算上缓存索引：每个对象约 10 字节，对象数约等于缓存容量除以 `min_average_object_size`。

### Remap rules

```yaml
remapConfig: |
  map http://ubuntu.example.com/ https://archive.ubuntu.com/ubuntu/
  map http://alpine.example.com/ https://dl-cdn.alpinelinux.org/alpine/
```

修改后，Pod 会逐个重启。规则改得频繁时，用自己管理的 ConfigMap，修改时不用重启：

```yaml
existingRemapConfigmap: my-remap
```

1. 修改 ConfigMap 里的 `remap.config`。
2. 等 Pod 里的文件更新，大约一分钟：`kubectl exec trafficserver-0 -- cat /opt/etc/trafficserver/remap.d/remap.config`
3. 在每个 Pod 里加载：`kubectl exec trafficserver-0 -- /opt/bin/traffic_ctl config reload`

其他配置文件没有这个用法，修改后需要重启 Pod。

### Configuration files

| 参数 | 文件 | 用途 |
| --- | --- | --- |
| `recordsConfig` | `records.yaml` | 主要参数，与默认值合并 |
| `remapConfig` | `remap.config` | 主机名和源站的对应规则 |
| `cacheConfig` | `cache.config` | 哪些内容缓存多久 |
| `storageConfig`、`storageYamlConfig` | `storage.config`、`storage.yaml` | 缓存的位置和大小 |
| `loggingConfig` | `logging.yaml` | 访问日志 |
| `pluginConfig` | `plugin.config` | 插件 |
| `ipAllowConfig` | `ip_allow.yaml` | 允许哪些地址使用哪些方法 |
| `sniConfig`、`sslMulticertConfig` | `sni.yaml`、`ssl_multicert.config` | TLS |
| `parentConfig`、`strategiesConfig` | `parent.config`、`strategies.yaml` | 上级代理 |
| `hostingConfig`、`volumeConfig` | `hosting.config`、`volume.config` | 划分缓存 |
| `splitdnsConfig` | `splitdns.config` | 按域名使用不同的 DNS |
| `socksConfig` | `socks.config` | SOCKS 代理 |
| `jsonrpcConfig` | `jsonrpc.yaml` | `traffic_ctl` 的接口 |

除 `storageYamlConfig` 外，每个文件都可以改用已有的 ConfigMap，参数名是 `existing…Configmap`，键是文件名。文件格式见[官方文档](https://docs.trafficserver.apache.org/en/latest/admin-guide/files/index.en.html)。

### Cache size

缓存大小写在 `storageConfig` 里，要比 `persistence.size` 小一些，给文件系统留空间：

```yaml
persistence:
  size: 500Gi
storageConfig: |
  /opt/var/cache/trafficserver 450G
```

用 `proxy.process.cache.bytes_total` 核对实际容量：

```console
kubectl exec trafficserver-0 -- /opt/bin/traffic_ctl metric get proxy.process.cache.bytes_total
```

StatefulSet 创建后，不能修改卷的参数。

ATS 11 起不再读取 `storage.config`，改读 `storage.yaml`。用 11 的镜像时必须设置 `storageYamlConfig`，否则只有镜像自带的 256M 缓存，而且不在持久卷上：

```yaml
storageYamlConfig: |
  cache:
    spans:
      - name: disk-1
        path: /opt/var/cache/trafficserver
        size: 450G
```

### Cluster mode

默认每个副本各自缓存。集群模式按 URL 分工，每个 URL 归一个副本，只有它访问源站：

```yaml
replicaCount: 3
clusterMode:
  enabled: true
podAntiAffinityPreset: hard
remapConfig: |
  map http://ubuntu.example.com/ http://archive.ubuntu.com/ubuntu/ @strategy=ats-cluster
  map http://archive.ubuntu.com/ubuntu/ http://archive.ubuntu.com/ubuntu/
```

- 每条带 `@strategy=ats-cluster` 的规则，都要再加一条源站到自身的规则（上面的第二条）。副本之间转发时用源站的 URL，没有这条规则会返回 404，分工不起作用。
- **`@strategy` 只用于 `http://` 源站。** 对 `https://` 源站，ATS 会用 TLS 连接其他副本的明文端口而失败。这些规则不要写 `@strategy`，由每个副本各自缓存。
- 其他副本会保留取到的副本，所以热门文件会占用多份空间。
- 一个副本停止后，其他副本连接它失败 2 次，就改为直接访问源站，5 分钟后再试。副本突然消失时，最初的几个请求会多等约 5 秒（`recordsConfig.records.http.connect_attempts_timeout`）。
- 改变 `replicaCount` 后，部分 URL 会换到别的副本，需要重新下载。

### HTTPS

默认只监听 HTTP。让 ATS 自己提供 HTTPS：

```yaml
containerPorts:
  https: 8443
extraVolumes:
  - name: certs
    secret:
      secretName: my-certificate
extraVolumeMounts:
  - name: certs
    mountPath: /opt/etc/trafficserver/certs
    readOnly: true
sslMulticertConfig: |
  dest_ip=* ssl_cert_name=certs/tls.crt ssl_key_name=certs/tls.key
remapConfig: |
  map https://ubuntu.example.com/ https://archive.ubuntu.com/ubuntu/
```

规则区分协议，HTTPS 需要 `map https://…` 的规则。

连接 HTTPS 源站时会校验证书，使用镜像自带的公共 CA。源站使用私有 CA 时，挂载 CA 文件，并设置 `recordsConfig.records.ssl.client.CA.cert` 的 `path` 和 `filename`。

### Logs

访问日志和 ATS 自身的日志都输出到控制台，用 `kubectl logs` 查看。探针和 Prometheus 对 `/_stats` 的请求不记录。

要写入文件，把 `loggingConfig` 里的 `filename: stdout` 换成别的名字。文件在 `/opt/var/log/trafficserver`，设置 `logsPersistence.enabled: true` 后，每个副本有自己的日志卷。

### Error pages

设置 `bodyFactory.enabled: true` 后，`bodyFactory.templates` 里的页面会替换镜像自带的同名页面，其他页面不变。

### Prometheus metrics

设置 `metrics.enabled: true` 后，Service 的 8083 端口在 `/_stats/prometheus` 提供指标。使用 Prometheus Operator 时，再设置 `metrics.serviceMonitor.enabled: true`。

`/_stats` 由插件 `stats_over_http.so` 提供，探针也用它，**能访问 HTTP 端口的客户端都能看到**。

### Rolling updates

删除 Pod 时：

1. ATS 继续服务 `preStopSleepSeconds`（15 秒），等负载均衡不再使用这个 Pod。
2. 收到停止信号后，ATS 让客户端关闭连接，在 `recordsConfig.records.stop.shutdown_timeout`（10 秒）后退出。

到时没有传完的下载会中断，有很大的文件时可以加长这两个时间。`terminationGracePeriodSeconds` 必须大于两者之和。

### Network policy

设置 `networkPolicy.allowExternal: false` 后，只有带标签 `<fullname>-client: "true"` 的 Pod 可以访问。设置 `networkPolicy.allowExternalEgress: false` 后，只能访问 DNS、源站的 80 和 443 端口，以及其他副本。

### Ingress

设置 `ingress.enabled: true` 和 `ingress.hostname`。`remapConfig` 里要有这个主机名的规则。证书可以由 cert-manager 签发，也可以用 `ingress.secrets` 提供，或用 `ingress.selfSigned` 生成。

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

| Name                     | Description                                                                                   | Value           |
| ------------------------ | --------------------------------------------------------------------------------------------- | --------------- |
| `nameOverride`           | String to partially override trafficserver.fullname template (will maintain the release name) | `""`            |
| `fullnameOverride`       | String to fully override trafficserver.fullname template                                      | `""`            |
| `namespaceOverride`      | String to fully override common.names.namespace                                               | `""`            |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                          | `""`            |
| `clusterDomain`          | Kubernetes Cluster Domain                                                                     | `cluster.local` |
| `extraDeploy`            | Extra objects to deploy (value evaluated as a template)                                       | `[]`            |
| `commonLabels`           | Add labels to all the deployed resources                                                      | `{}`            |
| `commonAnnotations`      | Add annotations to all the deployed resources                                                 | `{}`            |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden)       | `false`         |
| `diagnosticMode.command` | Command to override all containers in the deployment(s)/statefulset(s)                        | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers in the deployment(s)/statefulset(s)                           | `["infinity"]`  |

### Apache Traffic Server parameters

| Name                           | Description                                                                                                           | Value                           |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------- | ------------------------------- |
| `image.registry`               | Apache Traffic Server image registry                                                                                  | `REGISTRY_NAME`                 |
| `image.repository`             | Apache Traffic Server image repository                                                                                | `REPOSITORY_NAME/trafficserver` |
| `image.digest`                 | Apache Traffic Server image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag | `""`                            |
| `image.pullPolicy`             | Apache Traffic Server image pull policy                                                                               | `IfNotPresent`                  |
| `image.pullSecrets`            | Specify docker-registry secret names as an array                                                                      | `[]`                            |
| `automountServiceAccountToken` | Mount Service Account token in pod                                                                                    | `false`                         |
| `hostAliases`                  | Pod host aliases                                                                                                      | `[]`                            |
| `command`                      | Override default container command (useful when using custom images)                                                  | `[]`                            |
| `args`                         | Override default container args (useful when using custom images)                                                     | `[]`                            |
| `extraEnvVars`                 | Extra environment variables to be set on Apache Traffic Server containers                                             | `[]`                            |
| `extraEnvVarsCM`               | ConfigMap with extra environment variables                                                                            | `""`                            |
| `extraEnvVarsSecret`           | Secret with extra environment variables                                                                               | `""`                            |

### Apache Traffic Server deployment parameters

| Name                                                | Description                                                                                                                                                                                                       | Value            |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `replicaCount`                                      | Number of Apache Traffic Server replicas to deploy                                                                                                                                                                | `1`              |
| `revisionHistoryLimit`                              | The number of old history to retain to allow rollback                                                                                                                                                             | `10`             |
| `podManagementPolicy`                               | StatefulSet pod management policy (`Parallel` or `OrderedReady`)                                                                                                                                                  | `Parallel`       |
| `updateStrategy.type`                               | StatefulSet update strategy type (`RollingUpdate` or `OnDelete`)                                                                                                                                                  | `RollingUpdate`  |
| `updateStrategy.rollingUpdate`                      | Rolling update configuration parameters                                                                                                                                                                           | `{}`             |
| `clusterMode.enabled`                               | Enable consistent-hash sharded cluster mode. Requires at least two replicas                                                                                                                                       | `false`          |
| `clusterMode.hashKey`                               | What to hash: `cache_key`, `url`, `path`, `path+query`, `path+fragment` or `hostname`                                                                                                                             | `cache_key`      |
| `clusterMode.hashUrl`                               | Which URL to hash: `request`, `cache` or `parent`                                                                                                                                                                 | `cache`          |
| `podLabels`                                         | Additional labels for Apache Traffic Server pods                                                                                                                                                                  | `{}`             |
| `podAnnotations`                                    | Annotations for Apache Traffic Server pods                                                                                                                                                                        | `{}`             |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                               | `""`             |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                          | `soft`           |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                         | `""`             |
| `nodeAffinityPreset.key`                            | Node label key to match Ignored if `affinity` is set.                                                                                                                                                             | `""`             |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set.                                                                                                                                                         | `[]`             |
| `affinity`                                          | Affinity for pod assignment                                                                                                                                                                                       | `{}`             |
| `hostNetwork`                                       | Specify if host network should be enabled for Apache Traffic Server pod                                                                                                                                           | `false`          |
| `hostIPC`                                           | Specify if host IPC should be enabled for Apache Traffic Server pod                                                                                                                                               | `false`          |
| `dnsPolicy`                                         | Specifies the DNS policy for the Apache Traffic Server pod                                                                                                                                                        | `""`             |
| `dnsConfig`                                         | Allows users more control on the DNS settings for a Pod. Required if `dnsPolicy` is set to `None`                                                                                                                 | `{}`             |
| `nodeSelector`                                      | Node labels for pod assignment. Evaluated as a template.                                                                                                                                                          | `{}`             |
| `tolerations`                                       | Tolerations for pod assignment. Evaluated as a template.                                                                                                                                                          | `[]`             |
| `priorityClassName`                                 | Apache Traffic Server pods' priorityClassName                                                                                                                                                                     | `""`             |
| `schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                                                                    | `""`             |
| `terminationGracePeriodSeconds`                     | In seconds, time the given to the Apache Traffic Server pod needs to terminate gracefully                                                                                                                         | `60`             |
| `preStopSleepSeconds`                               | Time that Traffic Server keeps serving after the pod is deleted, until the load balancers stop using it. Not used if `lifecycleHooks` is set                                                                      | `15`             |
| `topologySpreadConstraints`                         | Topology Spread Constraints for pod assignment                                                                                                                                                                    | `[]`             |
| `podSecurityContext.enabled`                        | Enabled Apache Traffic Server pods' Security Context                                                                                                                                                              | `true`           |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                | `Always`         |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                       | `[]`             |
| `podSecurityContext.fsGroup`                        | Set Apache Traffic Server pod's Security Context fsGroup                                                                                                                                                          | `1001`           |
| `podSecurityContext.sysctls`                        | sysctl settings of the Apache Traffic Server pods                                                                                                                                                                 | `[]`             |
| `containerSecurityContext.enabled`                  | Enabled containers' Security Context                                                                                                                                                                              | `true`           |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                  | `{}`             |
| `containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                                        | `1001`           |
| `containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                                                       | `1001`           |
| `containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                                                     | `true`           |
| `containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                                       | `false`          |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                           | `true`           |
| `containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                                         | `false`          |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                | `["ALL"]`        |
| `containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                                                  | `RuntimeDefault` |
| `containerPorts.http`                               | Sets http port inside Apache Traffic Server container                                                                                                                                                             | `8080`           |
| `containerPorts.https`                              | Sets https port inside Apache Traffic Server container. Traffic Server does not listen for HTTPS if it is empty                                                                                                   | `""`             |
| `extraContainerPorts`                               | Array of additional container ports for the Apache Traffic Server container                                                                                                                                       | `[]`             |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production). | `small`          |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                 | `{}`             |
| `lifecycleHooks`                                    | Optional lifecycleHooks for the Apache Traffic Server container                                                                                                                                                   | `{}`             |
| `startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                                                               | `false`          |
| `startupProbe.path`                                 | HTTP GET path for startupProbe                                                                                                                                                                                    | `/_stats`        |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                            | `30`             |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                   | `10`             |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                  | `5`              |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                | `6`              |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                | `1`              |
| `livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                                                              | `true`           |
| `livenessProbe.path`                                | HTTP GET path for livenessProbe (requires stats_over_http.so plugin)                                                                                                                                              | `/_stats`        |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                           | `30`             |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                  | `10`             |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                 | `5`              |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                               | `6`              |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                               | `1`              |
| `readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                                                             | `true`           |
| `readinessProbe.path`                               | HTTP GET path for readinessProbe (requires stats_over_http.so plugin)                                                                                                                                             | `/_stats`        |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                          | `5`              |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                 | `5`              |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                | `3`              |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                              | `3`              |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                              | `1`              |
| `customStartupProbe`                                | Override default startup probe                                                                                                                                                                                    | `{}`             |
| `customLivenessProbe`                               | Override default liveness probe                                                                                                                                                                                   | `{}`             |
| `customReadinessProbe`                              | Override default readiness probe                                                                                                                                                                                  | `{}`             |
| `extraVolumes`                                      | Array to add extra volumes                                                                                                                                                                                        | `[]`             |
| `extraVolumeMounts`                                 | Array to add extra mount                                                                                                                                                                                          | `[]`             |
| `serviceAccount.create`                             | Enable creation of ServiceAccount for Apache Traffic Server pod                                                                                                                                                   | `true`           |
| `serviceAccount.name`                               | The name of the ServiceAccount to use.                                                                                                                                                                            | `""`             |
| `serviceAccount.annotations`                        | Annotations for service account. Evaluated as a template.                                                                                                                                                         | `{}`             |
| `serviceAccount.automountServiceAccountToken`       | Auto-mount the service account token in the pod                                                                                                                                                                   | `false`          |
| `sidecars`                                          | Sidecar parameters                                                                                                                                                                                                | `[]`             |
| `sidecarSingleProcessNamespace`                     | Enable sharing the process namespace with sidecars                                                                                                                                                                | `false`          |
| `initContainers`                                    | Extra init containers                                                                                                                                                                                             | `[]`             |
| `pdb.create`                                        | Created a PodDisruptionBudget                                                                                                                                                                                     | `true`           |
| `pdb.minAvailable`                                  | Min number of pods that must still be available after the eviction.                                                                                                                                               | `""`             |
| `pdb.maxUnavailable`                                | Max number of pods that can be unavailable after the eviction.                                                                                                                                                    | `""`             |

### Apache Traffic Server Configuration parameters

| Name                 | Description                                                                    | Value             |
| -------------------- | ------------------------------------------------------------------------------ | ----------------- |
| `recordsConfig`      | Apache Traffic Server records.yaml configuration                               | `{}`              |
| `remapConfig`        | Apache Traffic Server remap.config configuration                               | `See values.yaml` |
| `pluginConfig`       | Apache Traffic Server plugin.config configuration                              | `See values.yaml` |
| `storageConfig`      | Apache Traffic Server storage.config configuration                             | `See values.yaml` |
| `storageYamlConfig`  | Apache Traffic Server storage.yaml configuration (Traffic Server 11 and later) | `""`              |
| `ipAllowConfig`      | Apache Traffic Server ip_allow.yaml configuration                              | `See values.yaml` |
| `sniConfig`          | Apache Traffic Server sni.yaml configuration                                   | `""`              |
| `loggingConfig`      | Apache Traffic Server logging.yaml configuration                               | `See values.yaml` |
| `cacheConfig`        | Apache Traffic Server cache.config configuration                               | `See values.yaml` |
| `parentConfig`       | Apache Traffic Server parent.config configuration                              | `""`              |
| `strategiesConfig`   | Apache Traffic Server strategies.yaml configuration                            | `""`              |
| `sslMulticertConfig` | Apache Traffic Server ssl_multicert.config configuration                       | `""`              |
| `hostingConfig`      | Apache Traffic Server hosting.config configuration                             | `""`              |
| `volumeConfig`       | Apache Traffic Server volume.config configuration                              | `""`              |
| `splitdnsConfig`     | Apache Traffic Server splitdns.config configuration                            | `""`              |
| `socksConfig`        | Apache Traffic Server socks.config configuration                               | `""`              |
| `jsonrpcConfig`      | Apache Traffic Server jsonrpc.yaml configuration                               | `See values.yaml` |

### Body Factory (Error Pages) Configuration

| Name                    | Description                                                            | Value   |
| ----------------------- | ---------------------------------------------------------------------- | ------- |
| `bodyFactory.enabled`   | Enable custom error pages                                              | `false` |
| `bodyFactory.templates` | Custom error page templates. The other templates of the image are kept | `{}`    |

### Existing ConfigMap references

| Name                            | Description                                                        | Value |
| ------------------------------- | ------------------------------------------------------------------ | ----- |
| `existingRecordsConfigmap`      | Name of existing ConfigMap with records.yaml configuration         | `""`  |
| `existingRemapConfigmap`        | Name of existing ConfigMap with remap.config configuration         | `""`  |
| `existingPluginConfigmap`       | Name of existing ConfigMap with plugin.config configuration        | `""`  |
| `existingStorageConfigmap`      | Name of existing ConfigMap with storage.config configuration       | `""`  |
| `existingIpAllowConfigmap`      | Name of existing ConfigMap with ip_allow.yaml configuration        | `""`  |
| `existingSniConfigmap`          | Name of existing ConfigMap with sni.yaml configuration             | `""`  |
| `existingLoggingConfigmap`      | Name of existing ConfigMap with logging.yaml configuration         | `""`  |
| `existingCacheConfigmap`        | Name of existing ConfigMap with cache.config configuration         | `""`  |
| `existingParentConfigmap`       | Name of existing ConfigMap with parent.config configuration        | `""`  |
| `existingStrategiesConfigmap`   | Name of existing ConfigMap with strategies.yaml configuration      | `""`  |
| `existingSslMulticertConfigmap` | Name of existing ConfigMap with ssl_multicert.config configuration | `""`  |
| `existingHostingConfigmap`      | Name of existing ConfigMap with hosting.config configuration       | `""`  |
| `existingVolumeConfigmap`       | Name of existing ConfigMap with volume.config configuration        | `""`  |
| `existingSplitdnsConfigmap`     | Name of existing ConfigMap with splitdns.config configuration      | `""`  |
| `existingSocksConfigmap`        | Name of existing ConfigMap with socks.config configuration         | `""`  |
| `existingJsonrpcConfigmap`      | Name of existing ConfigMap with jsonrpc.yaml configuration         | `""`  |

### Traffic Exposure parameters

| Name                                    | Description                                                                                                                      | Value                    |
| --------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- | ------------------------ |
| `service.type`                          | Service type                                                                                                                     | `LoadBalancer`           |
| `service.ports.http`                    | Service HTTP port                                                                                                                | `80`                     |
| `service.ports.https`                   | Service HTTPS port                                                                                                               | `443`                    |
| `service.ports.metrics`                 | Service metrics port, if `metrics.enabled` is set                                                                                | `8083`                   |
| `service.nodePorts`                     | Specify the nodePort(s) value(s) for the LoadBalancer and NodePort service types.                                                | `{}`                     |
| `service.targetPort`                    | Target port reference value for the Loadbalancer service types can be specified explicitly.                                      | `{}`                     |
| `service.clusterIP`                     | Apache Traffic Server service Cluster IP                                                                                         | `""`                     |
| `service.loadBalancerIP`                | LoadBalancer service IP address                                                                                                  | `""`                     |
| `service.loadBalancerSourceRanges`      | Apache Traffic Server service Load Balancer sources                                                                              | `[]`                     |
| `service.loadBalancerClass`             | service Load Balancer class if service type is `LoadBalancer` (optional, cloud specific)                                         | `""`                     |
| `service.extraPorts`                    | Extra ports to expose (normally used with the `sidecar` value)                                                                   | `[]`                     |
| `service.sessionAffinity`               | Session Affinity for Kubernetes service, can be "None" or "ClientIP"                                                             | `None`                   |
| `service.sessionAffinityConfig`         | Additional settings for the sessionAffinity                                                                                      | `{}`                     |
| `service.annotations`                   | Service annotations                                                                                                              | `{}`                     |
| `service.externalTrafficPolicy`         | Enable client source IP preservation                                                                                             | `Cluster`                |
| `service.headless.annotations`          | Annotations for the headless Service                                                                                             | `{}`                     |
| `networkPolicy.enabled`                 | Specifies whether a NetworkPolicy should be created                                                                              | `true`                   |
| `networkPolicy.allowExternal`           | Don't require the label `<fullname>-client: "true"` for connections                                                              | `true`                   |
| `networkPolicy.allowExternalEgress`     | Allow the pod to access any range of port and all destinations. Otherwise only DNS, the ports 80 and 443, and the other replicas | `true`                   |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                                     | `[]`                     |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy (ignored if allowExternalEgress=true)                                                | `[]`                     |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                           | `{}`                     |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                       | `{}`                     |
| `ingress.enabled`                       | Set to true to enable ingress record generation                                                                                  | `false`                  |
| `ingress.selfSigned`                    | Create a TLS secret for this ingress record using self-signed certificates generated by Helm                                     | `false`                  |
| `ingress.pathType`                      | Ingress path type                                                                                                                | `ImplementationSpecific` |
| `ingress.apiVersion`                    | Force Ingress API version (automatically detected if not set)                                                                    | `""`                     |
| `ingress.hostname`                      | Default host for the ingress resource                                                                                            | `trafficserver.local`    |
| `ingress.path`                          | The Path to Apache Traffic Server. You may need to set this to '/*' in order to use this                                         | `/`                      |
| `ingress.annotations`                   | Additional annotations for the Ingress resource. To enable certificate autogeneration, place here your cert-manager annotations. | `{}`                     |
| `ingress.ingressClassName`              | Set the ingressClassName on the ingress record for k8s 1.18+                                                                     | `""`                     |
| `ingress.tls`                           | Create TLS Secret                                                                                                                | `false`                  |
| `ingress.extraHosts`                    | The list of additional hostnames to be covered with this ingress record.                                                         | `[]`                     |
| `ingress.extraPaths`                    | Any additional arbitrary paths that may need to be added to the ingress under the main host.                                     | `[]`                     |
| `ingress.extraTls`                      | The tls configuration for additional hostnames to be covered with this ingress record.                                           | `[]`                     |
| `ingress.secrets`                       | If you're providing your own certificates, please use this to add the certificates as secrets                                    | `[]`                     |
| `ingress.extraRules`                    | The list of additional rules to be added to this ingress record. Evaluated as a template                                         | `[]`                     |

### Persistence parameters

| Name                            | Description                                                                                                 | Value               |
| ------------------------------- | ----------------------------------------------------------------------------------------------------------- | ------------------- |
| `persistence.enabled`           | Enable cache persistence using a PVC for each replica. Otherwise the cache is lost with the pod             | `true`              |
| `persistence.existingClaim`     | Name of an existing PVC to use for the cache, only for one replica                                          | `""`                |
| `persistence.storageClass`      | Storage class of the cache volumes. If set to "-", no storage class is used                                 | `""`                |
| `persistence.accessModes`       | Access modes of the cache volumes                                                                           | `["ReadWriteOnce"]` |
| `persistence.size`              | Size of the cache volume of each replica. Set the size of the cache in `storageConfig` as well              | `8Gi`               |
| `persistence.annotations`       | Annotations for the cache PVCs                                                                              | `{}`                |
| `persistence.selector`          | Selector to match an existing Persistent Volume (this value is evaluated as a template)                     | `{}`                |
| `logsPersistence.enabled`       | Enable logs persistence using a PVC for each replica. Otherwise the files are lost with the pod             | `false`             |
| `logsPersistence.existingClaim` | Name of an existing PVC to use for the logs, only for one replica                                           | `""`                |
| `logsPersistence.storageClass`  | Storage class of the logs volumes. If set to "-", no storage class is used                                  | `""`                |
| `logsPersistence.accessModes`   | Access modes of the logs volumes                                                                            | `["ReadWriteOnce"]` |
| `logsPersistence.size`          | Size of the logs volume of each replica. `recordsConfig.records.log.max_space_mb_for_logs` must fit into it | `8Gi`               |
| `logsPersistence.annotations`   | Annotations for the logs PVCs                                                                               | `{}`                |
| `logsPersistence.selector`      | Selector to match an existing Persistent Volume (this value is evaluated as a template)                     | `{}`                |

### RBAC parameters

| Name          | Description                                                                                       | Value   |
| ------------- | ------------------------------------------------------------------------------------------------- | ------- |
| `rbac.create` | Whether to create a Role with `rbac.rules`. Traffic Server itself does not use the Kubernetes API | `false` |
| `rbac.rules`  | Custom RBAC rules                                                                                 | `[]`    |

### Metrics parameters

| Name                                       | Description                                                                                                                               | Value                |
| ------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------- | -------------------- |
| `metrics.enabled`                          | Expose the metrics of the plugin stats_over_http.so on a port of the Service                                                              | `false`              |
| `metrics.path`                             | Path of the metrics in the Prometheus format                                                                                              | `/_stats/prometheus` |
| `metrics.podAnnotations`                   | Additional pod annotations if the metrics are enabled                                                                                     | `{}`                 |
| `metrics.serviceMonitor.enabled`           | Creates a Prometheus Operator ServiceMonitor (also requires `metrics.enabled` to be `true`)                                               | `false`              |
| `metrics.serviceMonitor.namespace`         | Namespace in which Prometheus is running                                                                                                  | `""`                 |
| `metrics.serviceMonitor.jobLabel`          | The name of the label on the target service to use as the job name in prometheus.                                                         | `""`                 |
| `metrics.serviceMonitor.interval`          | Interval at which metrics should be scraped.                                                                                              | `""`                 |
| `metrics.serviceMonitor.scrapeTimeout`     | Timeout after which the scrape is ended                                                                                                   | `""`                 |
| `metrics.serviceMonitor.selector`          | Prometheus instance selector labels                                                                                                       | `{}`                 |
| `metrics.serviceMonitor.labels`            | Additional labels that can be used so ServiceMonitor will be discovered by Prometheus                                                     | `{}`                 |
| `metrics.serviceMonitor.relabelings`       | RelabelConfigs to apply to samples before scraping                                                                                        | `[]`                 |
| `metrics.serviceMonitor.metricRelabelings` | MetricRelabelConfigs to apply to samples before ingestion                                                                                 | `[]`                 |
| `metrics.serviceMonitor.honorLabels`       | honorLabels chooses the metric's labels on collisions with target labels                                                                  | `false`              |
| `metrics.prometheusRule.enabled`           | if `true`, creates a Prometheus Operator PrometheusRule (also requires `metrics.enabled` to be `true` and `metrics.prometheusRule.rules`) | `false`              |
| `metrics.prometheusRule.namespace`         | Namespace for the PrometheusRule Resource (defaults to the Release Namespace)                                                             | `""`                 |
| `metrics.prometheusRule.additionalLabels`  | Additional labels that can be used so PrometheusRule will be discovered by Prometheus                                                     | `{}`                 |
| `metrics.prometheusRule.rules`             | Prometheus Rule definitions                                                                                                               | `[]`                 |

## Troubleshooting

- **返回 404，日志是 `ERR_INVALID_URL`**：没有匹配的 remap 规则。检查主机名和协议。
- **返回 502，日志是 `ERR_CONNECT_FAIL`**：连不上源站，或者源站的证书校验失败，日志里会写明原因。
- **每次都是 `TCP_MISS`**：源站没有给出过期时间。在 `cacheConfig` 里为这类文件设置 `ttl-in-cache`，或者设置 `recordsConfig.records.http.cache.required_headers: 0`。
- **Pod 起不来**：设置 `diagnosticMode.enabled: true`，进入 Pod 手动执行 `/bin/bash /start-ats.sh`。

## Upgrading

### To 2.0.0

不兼容旧参数：

| 旧参数 | 现在 |
| --- | --- |
| `logsPersistence.toStdout` | 删除，由 `loggingConfig` 里的 `filename` 决定，默认输出到控制台 |
| `startupScript`、`startupScriptWithLogForwarding` | 删除，需要时用 `command` 和 `args` |
| `metrics.port` | `service.ports.metrics` |
| `clusterMode.policy` | 删除，集群模式只能用一致性哈希 |
| `image.debug` | 删除，官方镜像不使用它 |

其他变化：

- **默认校验 HTTPS 源站的证书**，以前不校验。
- `metrics.path` 默认改为 `/_stats/prometheus`，以前的路径返回 JSON，Prometheus 不能使用。
- Pod 会正常停止。以前 ATS 收不到停止信号，到时间后被强制结束。
- `persistence.enabled: false` 和 `persistence.existingClaim` 开始生效。
- `persistence.size` 默认从 100Gi 改为 8Gi，默认的缓存大小从 256M 改为 7G。以前没有设置 `persistence.size` 的，升级前要设为 `100Gi`，否则 Kubernetes 会拒绝。
- `logsPersistence.enabled` 改为每个副本一个卷，以前共用一个。已启用的，要先用 `kubectl delete statefulset --cascade=orphan` 删除 StatefulSet 再升级，旧的日志卷会被删除。
- 连接源站的超时从 30 秒改为 5 秒，不包括等待响应的时间。
- 日志文件的总量上限从 25 GB 改为 5 GB。
- 根文件系统默认只读。
- `networkPolicy.allowExternal: false` 时，客户端需要标签 `<fullname>-client: "true"`。
- `rbac.create: true` 不再默认允许读取 ConfigMap 和 Secret，要写在 `rbac.rules` 里。
- 默认缓存 `.apk` 文件 30 天。

升级会逐个重启 Pod，缓存卷继续使用。

### To 1.0.6

默认的 `remapConfig` 与 `ats-mirrors` chart 对齐，源站改用 HTTPS。自己设置了 `remapConfig` 或 `existingRemapConfigmap` 的不受影响。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
