<!--- app-name: JuiceFS Operator -->

# JuiceFS Operator packaged by Broadcom

JuiceFS Operator 用自定义资源在 Kubernetes 里运行 JuiceFS 的数据同步、分布式缓存组和缓存预热。

[Overview of JuiceFS Operator](https://github.com/juicedata/juicefs-operator)

## TL;DR

```console
helm install juicefs-operator oci://REGISTRY_NAME/REPOSITORY_NAME/juicefs-operator
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

默认部署两个 operator 副本，一个工作，另一个待命。operator 只访问 Kubernetes API，真正读写数据的是它创建的工作 Pod。

| 资源 | 用途 | 需要的版本 |
| --- | --- | --- |
| `Sync` | 在两个存储之间同步一次数据 | 社区版或企业版 |
| `CronSync` | 定时同步 | 社区版或企业版 |
| `CacheGroup` | 分布式缓存组 | 企业版 |
| `WarmUp` | 预热缓存组 | 企业版 |

还可以选择部署 [JuiceFS CSI 仪表盘](#csi-dashboard)。

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- 已经格式化的 JuiceFS 卷，operator 不会创建卷

## Installing the Chart

```console
helm install juicefs-operator oci://REGISTRY_NAME/REPOSITORY_NAME/juicefs-operator --wait
```

下文都假设 release 名为 `juicefs-operator`。使用其他名字时，资源的名字以安装后的提示为准。

首次安装会同时创建四个 CRD。**一个集群通常只装一套**；要装多套时，用 `watchNamespaces` 让它们各管不同的命名空间，否则会重复处理同一个资源。

## Uninstalling the Chart

先删除 operator 管理的资源，让它清理工作 Pod：

```console
kubectl get cachegroups,warmups,cronsyncs,syncs --all-namespaces
```

再卸载：

```console
helm uninstall juicefs-operator
```

CRD 和选主用的 Lease 不会自动删除。Lease 可以忽略，重新安装时会继续使用。**删除 CRD 会同时删除集群里所有的这类资源**：

```console
kubectl delete crd cachegroups.juicefs.io warmups.juicefs.io cronsyncs.juicefs.io syncs.juicefs.io
```

## Configuration and installation details

### Synchronize data

下面把一个社区版卷里的目录同步到另一个卷：

```yaml
apiVersion: juicefs.io/v1
kind: Sync
metadata:
  name: example
spec:
  image: juicedata/mount:ce-v1.3.0
  replicas: 2
  ttlSecondsAfterFinished: 3600
  from:
    juicefsCE:
      metaURL: redis://REDIS_HOST:6379/0
      path: /data/
  to:
    juicefsCE:
      metaURL: redis://REDIS_HOST:6379/1
      path: /backup/
```

```console
kubectl get sync example
```

- `image` 是工作 Pod 使用的 JuiceFS 客户端，必须支持卷使用的元数据引擎和对象存储。
- `replicas` 大于 1 时，多个 Pod 一起完成同步。
- `ttlSecondsAfterFinished` 是完成后保留的秒数，到期后自动删除。
- 元数据引擎的密码不要写在 `metaURL` 里，放进 Secret，再用 `metaPassWord` 引用：

```yaml
metaPassWord:
  valueFrom:
    secretKeyRef:
      name: SECRET_NAME
      key: KEY
```

同步其他对象存储时，把 `juicefsCE` 换成 `external`，并设置 `uri`、`accessKey` 和 `secretKey`。

### Volumes on Ceph

卷的数据在 Ceph 里时，工作 Pod 需要 `ceph.conf` 和 keyring。把它们放进 Secret，在 `from` 和 `to` 里分别挂载：

```yaml
juicefsCE:
  metaURL: tikv://PD_HOST:2379/VOLUME
  path: /data/
  extraVolumes:
    - secret:
        name: ceph-client
        mountPath: /etc/ceph
```

### Scheduled synchronization

`CronSync` 的 `syncTemplate.spec` 与 `Sync` 的 `spec` 相同：

```yaml
apiVersion: juicefs.io/v1
kind: CronSync
metadata:
  name: example
spec:
  schedule: "0 2 * * *"
  concurrencyPolicy: Forbid
  syncTemplate:
    spec:
      image: juicedata/mount:ce-v1.3.0
      from:
        juicefsCE:
          metaURL: redis://REDIS_HOST:6379/0
          path: /data/
      to:
        juicefsCE:
          metaURL: redis://REDIS_HOST:6379/1
          path: /backup/
```

### High availability

多个副本必须开启 `leaderElection.enabled`，否则 chart 会拒绝安装。工作的副本突然失效时，大约半分钟内由另一个副本接手，已经创建的工作 Pod 不受影响。

### Namespaces

默认处理所有命名空间里的资源。只处理其中几个时：

```yaml
watchNamespaces:
  - team-a
  - team-b
```

其他命名空间里的资源仍能创建，但会一直停在 `Pending`。这个参数不会缩小 operator 的权限，它仍然使用 ClusterRole。

### CSI dashboard

仪表盘用来查看 JuiceFS CSI 驱动的卷和挂载 Pod、批量升级挂载 Pod，以及管理缓存组。**请把 chart 安装在 CSI 驱动所在的命名空间**，否则看不到挂载 Pod。只想给仪表盘用时，也可以在那里单独装一个 release。

```yaml
dashboard:
  enabled: true
  ingress:
    enabled: true
    ingressClassName: nginx
    hostname: juicefs.example.com
    tls: true
```

密码默认随机生成，获取方法见安装后的提示。也可以使用现有的 Secret：

```yaml
dashboard:
  auth:
    existingSecret: SECRET_NAME
    usernameSecretKey: username
    passwordSecretKey: password
```

- 修改 `dashboard.auth.password` 并升级后，新密码立即生效。修改现有 Secret 的内容后，需要手动重启仪表盘。
- 先渲染模板再应用的工具（例如 Argo CD，或 `helm template`）每次都会生成新的密码，请使用现有的 Secret。
- 仪表盘能进入挂载 Pod 执行命令，也能读取所有 Secret，**请像管理员账号一样保管它的密码**。
- `dashboard.ingress.tls=true` 时使用名为 `<hostname>-tls` 的 Secret。它可以由 cert-manager 创建（加上 `dashboard.ingress.annotations`）、由 Helm 生成（`dashboard.ingress.selfSigned=true`）、写在 `dashboard.ingress.secrets` 里，或事先手动创建。
- 仪表盘的镜像版本应与 CSI 驱动一致。

### Metrics

指标在单独的 Service `juicefs-operator-metrics` 的 `/metrics` 上提供。安装了 Prometheus Operator 时，设置 `metrics.serviceMonitor.enabled=true`。

`metrics.secure=true` 时改用 HTTPS，只有得到授权的客户端才能读取。需要给 Prometheus 的 ServiceAccount 授权：

```console
kubectl create clusterrolebinding prometheus-juicefs-operator \
  --clusterrole=juicefs-operator-NAMESPACE-metrics-reader \
  --serviceaccount=PROMETHEUS_NAMESPACE:PROMETHEUS_SERVICE_ACCOUNT
```

`NAMESPACE` 是 chart 所在的命名空间。

### Network policy

operator 和仪表盘各有一个 NetworkPolicy，默认允许任何来源访问指标和仪表盘。

- `networkPolicy.allowExternal=false`：只有带标签 `juicefs-operator-client: "true"` 的 Pod 可以读取指标。
- `dashboard.networkPolicy.allowExternal=false`：只有带标签 `juicefs-operator-dashboard-client: "true"` 的 Pod 可以访问仪表盘。
- 其他命名空间（例如 Ingress 控制器和 Prometheus）用 `ingressNSMatchLabels` 放行。
- `allowExternalEgress=false`：只允许 DNS 和 API server。API server 使用其他端口时，修改 `kubeAPIServerPorts`。

这些策略不影响 operator 创建的工作 Pod。

### Resources

`resourcesPreset` 只适合测试。生产环境请设置 `resources` 和 `dashboard.resources`。工作 Pod 的资源在各个自定义资源里设置。

### Private registry

镜像放在私有仓库时，用 `global.imageRegistry` 或 `image.registry` 修改地址，用 `image.pullSecrets` 指定凭据。工作 Pod 的镜像不受这些参数影响。

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                | Description                                                                                  | Value |
| ------------------- | -------------------------------------------------------------------------------------------- | ----- |
| `nameOverride`      | String to partially override common.names.fullname template (will maintain the release name) | `""`  |
| `namespaceOverride` | String to fully override common.names.namespace                                              | `""`  |
| `fullnameOverride`  | String to fully override common.names.fullname template                                      | `""`  |
| `commonLabels`      | Labels to add to all deployed objects                                                        | `{}`  |
| `commonAnnotations` | Annotations to add to all deployed objects                                                   | `{}`  |
| `extraDeploy`       | Array of extra objects to deploy with the release                                            | `[]`  |
| `kubeVersion`       | Force target Kubernetes version (using Helm capabilities if not set)                         | `""`  |

### JuiceFS Operator parameters

| Name                                                | Description                                                                                                                                                    | Value             |
| --------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------- |
| `image.registry`                                    | Operator image registry                                                                                                                                        | `REGISTRY_NAME`   |
| `image.repository`                                  | Operator image repository                                                                                                                                      | `REPOSITORY_NAME` |
| `image.tag`                                         | Operator image tag (immutable tags are recommended)                                                                                                            | `v0.10.1`         |
| `image.digest`                                      | Operator image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                       | `""`              |
| `image.pullPolicy`                                  | Operator image pull policy                                                                                                                                     | `IfNotPresent`    |
| `image.pullSecrets`                                 | Operator image pull secrets                                                                                                                                    | `[]`              |
| `replicaCount`                                      | Number of operator replicas. Only the leader works, the others take over when it fails                                                                         | `2`               |
| `leaderElection.enabled`                            | Enable leader election. Required with more than one replica                                                                                                    | `true`            |
| `logLevel`                                          | Log level. Allowed values: `debug`, `info`, `error`, or a number greater than 0 for more details                                                               | `info`            |
| `logEncoder`                                        | Log format. Allowed values: `console`, `json`                                                                                                                  | `console`         |
| `watchNamespaces`                                   | Namespaces to watch. All of them when empty                                                                                                                    | `[]`              |
| `maxSyncConcurrentReconciles`                       | Maximum number of Sync resources handled at the same time                                                                                                      | `10`              |
| `maxWarmupConcurrentReconciles`                     | Maximum number of WarmUp resources handled at the same time                                                                                                    | `10`              |
| `maxCgConcurrentReconciles`                         | Maximum number of CacheGroup resources handled at the same time                                                                                                | `10`              |
| `updateWarmupStatsInterval`                         | Interval to update the progress of the WarmUp resources                                                                                                        | `5s`              |
| `cacheGroupRebalanceIdleRate`                       | Transfer rate in bytes per second below which a worker that joins or leaves a cache group counts as rebalanced                                                 | `1048576`         |
| `k8sClientQPS`                                      | Maximum queries per second to the API server                                                                                                                   | `30`              |
| `k8sClientBurst`                                    | Maximum burst of queries to the API server                                                                                                                     | `20`              |
| `pprof.enabled`                                     | Enable the pprof endpoint. It is not opened in the NetworkPolicy                                                                                               | `false`           |
| `command`                                           | Override default container command (useful when using custom images)                                                                                           | `[]`              |
| `args`                                              | Override default container args (useful when using custom images)                                                                                              | `[]`              |
| `extraArgs`                                         | Additional arguments for the operator, one per item, e.g. `--name=value`. Evaluated as a template                                                              | `[]`              |
| `containerPorts.metrics`                            | Metrics container port                                                                                                                                         | `8080`            |
| `containerPorts.health`                             | Health probes container port                                                                                                                                   | `8081`            |
| `containerPorts.pprof`                              | pprof container port                                                                                                                                           | `6060`            |
| `extraEnvVars`                                      | Array of extra environment variables for the operator                                                                                                          | `[]`              |
| `extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables for the operator                                                                                | `""`              |
| `extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables for the operator                                                                                   | `""`              |
| `lifecycleHooks`                                    | lifecycleHooks for the operator container                                                                                                                      | `{}`              |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                             | `true`            |
| `hostAliases`                                       | Deployment pod host aliases                                                                                                                                    | `[]`              |
| `podLabels`                                         | Extra labels for operator pods                                                                                                                                 | `{}`              |
| `podAnnotations`                                    | Annotations for operator pods                                                                                                                                  | `{}`              |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: soft, hard                                                                                  | `""`              |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Allowed values: soft, hard                                                                                                           | `soft`            |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: soft, hard                                                                            | `""`              |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                          | `""`              |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                       | `[]`              |
| `affinity`                                          | Affinity for pod assignment. Overrides podAffinityPreset/podAntiAffinityPreset/nodeAffinityPreset                                                              | `{}`              |
| `nodeSelector`                                      | Node labels for pod assignment                                                                                                                                 | `{}`              |
| `tolerations`                                       | Tolerations for pod assignment                                                                                                                                 | `[]`              |
| `topologySpreadConstraints`                         | Topology spread constraints for pod assignment                                                                                                                 | `[]`              |
| `priorityClassName`                                 | Operator pods priority class name                                                                                                                              | `""`              |
| `runtimeClassName`                                  | Name of the runtime class of the operator pods                                                                                                                 | `""`              |
| `schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                 | `""`              |
| `minReadySeconds`                                   | Seconds a new pod has to be ready before it counts as available                                                                                                | `0`               |
| `terminationGracePeriodSeconds`                     | Seconds the pod needs to terminate gracefully                                                                                                                  | `""`              |
| `updateStrategy.type`                               | Operator deployment strategy type                                                                                                                              | `RollingUpdate`   |
| `updateStrategy.rollingUpdate`                      | Operator deployment rolling update configuration parameters                                                                                                    | `{}`              |
| `podSecurityContext.enabled`                        | Enable Security Context of the operator pods                                                                                                                   | `true`            |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                             | `Always`          |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                 | `[]`              |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                    | `[]`              |
| `podSecurityContext.fsGroup`                        | Set the pod's Security Context fsGroup                                                                                                                         | `1001`            |
| `containerSecurityContext.enabled`                  | Enable Security Context of the operator container                                                                                                              | `true`            |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in the container                                                                                                                           | `{}`              |
| `containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                 | `1001`            |
| `containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                | `1001`            |
| `containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                              | `true`            |
| `containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                | `false`           |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                    | `true`            |
| `containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                  | `false`           |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                             | `["ALL"]`         |
| `containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                           | `RuntimeDefault`  |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if resources is set | `small`           |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                              | `{}`              |
| `livenessProbe.enabled`                             | Enable livenessProbe on the operator container                                                                                                                 | `true`            |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                        | `30`              |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                               | `10`              |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                              | `5`               |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                            | `6`               |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                            | `1`               |
| `readinessProbe.enabled`                            | Enable readinessProbe on the operator container                                                                                                                | `true`            |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                       | `5`               |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                              | `10`              |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                             | `5`               |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                           | `6`               |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                           | `1`               |
| `startupProbe.enabled`                              | Enable startupProbe on the operator container                                                                                                                  | `false`           |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                         | `10`              |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                | `10`              |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                               | `5`               |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                             | `30`              |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                             | `1`               |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                            | `{}`              |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                           | `{}`              |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                             | `{}`              |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the operator pods                                                                                      | `[]`              |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the operator container                                                                            | `[]`              |
| `initContainers`                                    | Add additional init containers to the operator pod                                                                                                             | `[]`              |
| `sidecars`                                          | Add additional sidecar containers to the operator pod                                                                                                          | `[]`              |
| `pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                | `true`            |
| `pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                 | `""`              |
| `pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `pdb.minAvailable` and `pdb.maxUnavailable` are empty.                 | `""`              |
| `networkPolicy.enabled`                             | Enable creation of NetworkPolicy resources                                                                                                                     | `true`            |
| `networkPolicy.allowExternal`                       | The Policy model to apply                                                                                                                                      | `true`            |
| `networkPolicy.allowExternalEgress`                 | Allow the pods to access any range of port and all destinations. When set to false, only DNS and the API server are allowed                                    | `true`            |
| `networkPolicy.kubeAPIServerPorts`                  | List of possible endpoints to kube-apiserver (limit to your cluster settings to increase security)                                                             | `[]`              |
| `networkPolicy.extraIngress`                        | Add extra ingress rules to the NetworkPolicy                                                                                                                   | `[]`              |
| `networkPolicy.extraEgress`                         | Add extra egress rules to the NetworkPolicy                                                                                                                    | `[]`              |
| `networkPolicy.ingressNSMatchLabels`                | Labels to match to allow traffic from other namespaces                                                                                                         | `{}`              |
| `networkPolicy.ingressNSPodMatchLabels`             | Pod labels to match to allow traffic from other namespaces                                                                                                     | `{}`              |

### JuiceFS Operator RBAC parameters

| Name                                          | Description                                                                 | Value  |
| --------------------------------------------- | --------------------------------------------------------------------------- | ------ |
| `serviceAccount.create`                       | Enable creation of a ServiceAccount for the operator pods                   | `true` |
| `serviceAccount.name`                         | Name of the created ServiceAccount. Generated when empty and create is true | `""`   |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                        | `{}`   |
| `serviceAccount.automountServiceAccountToken` | Auto-mount the ServiceAccount token                                         | `true` |
| `rbac.create`                                 | Create the RBAC resources of the operator                                   | `true` |
| `rbac.rules`                                  | Custom RBAC rules to add to the ClusterRole of the operator                 | `[]`   |

### JuiceFS Operator metrics parameters

| Name                                       | Description                                                                                                          | Value   |
| ------------------------------------------ | -------------------------------------------------------------------------------------------------------------------- | ------- |
| `metrics.enabled`                          | Expose the Prometheus metrics of the operator                                                                        | `true`  |
| `metrics.secure`                           | Serve the metrics over HTTPS with a self-signed certificate, only to clients that Kubernetes authorizes to read them | `false` |
| `metrics.service.ports.metrics`            | Metrics service port                                                                                                 | `8080`  |
| `metrics.service.annotations`              | Annotations for the metrics service                                                                                  | `{}`    |
| `metrics.serviceMonitor.enabled`           | Create ServiceMonitor Resource for scraping metrics using Prometheus Operator                                        | `false` |
| `metrics.serviceMonitor.namespace`         | Namespace for the ServiceMonitor Resource (defaults to the Release Namespace)                                        | `""`    |
| `metrics.serviceMonitor.interval`          | Interval at which metrics should be scraped.                                                                         | `""`    |
| `metrics.serviceMonitor.scrapeTimeout`     | Timeout after which the scrape is ended                                                                              | `""`    |
| `metrics.serviceMonitor.labels`            | Additional labels that can be used so ServiceMonitor will be discovered by Prometheus                                | `{}`    |
| `metrics.serviceMonitor.annotations`       | Annotations for the ServiceMonitor                                                                                   | `{}`    |
| `metrics.serviceMonitor.selector`          | Prometheus instance selector labels                                                                                  | `{}`    |
| `metrics.serviceMonitor.jobLabel`          | The name of the label on the target service to use as the job name in prometheus.                                    | `""`    |
| `metrics.serviceMonitor.honorLabels`       | honorLabels chooses the metric's labels on collisions with target labels                                             | `false` |
| `metrics.serviceMonitor.relabelings`       | RelabelConfigs to apply to samples before scraping                                                                   | `[]`    |
| `metrics.serviceMonitor.metricRelabelings` | MetricRelabelConfigs to apply to samples before ingestion                                                            | `[]`    |

### CSI dashboard parameters

| Name                                                          | Description                                                                                                                                                              | Value             |
| ------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------- |
| `dashboard.enabled`                                           | Deploy the JuiceFS CSI dashboard. Install the chart in the namespace of the JuiceFS CSI driver to use it                                                                 | `false`           |
| `dashboard.image.registry`                                    | Dashboard image registry                                                                                                                                                 | `REGISTRY_NAME`   |
| `dashboard.image.repository`                                  | Dashboard image repository                                                                                                                                               | `REPOSITORY_NAME` |
| `dashboard.image.tag`                                         | Dashboard image tag (immutable tags are recommended)                                                                                                                     | `v0.32.5`         |
| `dashboard.image.digest`                                      | Dashboard image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                | `""`              |
| `dashboard.image.pullPolicy`                                  | Dashboard image pull policy                                                                                                                                              | `IfNotPresent`    |
| `dashboard.image.pullSecrets`                                 | Dashboard image pull secrets                                                                                                                                             | `[]`              |
| `dashboard.replicaCount`                                      | Number of dashboard replicas                                                                                                                                             | `1`               |
| `dashboard.enableManager`                                     | Index the volumes and the pods in the memory of the dashboard. Speeds it up in clusters with many volumes                                                                | `false`           |
| `dashboard.leaderElection.enabled`                            | Enable leader election. Only used when `dashboard.enableManager`                                                                                                         | `false`           |
| `dashboard.leaderElection.namespace`                          | Namespace of the leader election lease (defaults to the Release Namespace)                                                                                               | `""`              |
| `dashboard.leaderElection.leaseDuration`                      | Time after which a leader that does not answer is replaced                                                                                                               | `15s`             |
| `dashboard.auth.enabled`                                      | Require a user and a password                                                                                                                                            | `true`            |
| `dashboard.auth.username`                                     | User of the dashboard                                                                                                                                                    | `admin`           |
| `dashboard.auth.password`                                     | Password of the dashboard. Generated when empty                                                                                                                          | `""`              |
| `dashboard.auth.existingSecret`                               | Name of an existing Secret with the credentials. `dashboard.auth.username` and `dashboard.auth.password` are ignored when set                                            | `""`              |
| `dashboard.auth.usernameSecretKey`                            | Key of the existing Secret with the user                                                                                                                                 | `username`        |
| `dashboard.auth.passwordSecretKey`                            | Key of the existing Secret with the password                                                                                                                             | `password`        |
| `dashboard.command`                                           | Override default container command (useful when using custom images)                                                                                                     | `[]`              |
| `dashboard.args`                                              | Override default container args (useful when using custom images)                                                                                                        | `[]`              |
| `dashboard.extraArgs`                                         | Additional arguments for the dashboard, one per item, e.g. `--name=value`. Evaluated as a template                                                                       | `[]`              |
| `dashboard.containerPorts.http`                               | Dashboard container port                                                                                                                                                 | `8088`            |
| `dashboard.extraEnvVars`                                      | Array of extra environment variables for the dashboard                                                                                                                   | `[]`              |
| `dashboard.extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables for the dashboard                                                                                         | `""`              |
| `dashboard.extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables for the dashboard                                                                                            | `""`              |
| `dashboard.lifecycleHooks`                                    | lifecycleHooks for the dashboard container                                                                                                                               | `{}`              |
| `dashboard.automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                       | `true`            |
| `dashboard.hostAliases`                                       | Deployment pod host aliases                                                                                                                                              | `[]`              |
| `dashboard.podLabels`                                         | Extra labels for dashboard pods                                                                                                                                          | `{}`              |
| `dashboard.podAnnotations`                                    | Annotations for dashboard pods                                                                                                                                           | `{}`              |
| `dashboard.podAffinityPreset`                                 | Pod affinity preset. Ignored if `dashboard.affinity` is set. Allowed values: soft, hard                                                                                  | `""`              |
| `dashboard.podAntiAffinityPreset`                             | Pod anti-affinity preset. Allowed values: soft, hard                                                                                                                     | `soft`            |
| `dashboard.nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `dashboard.affinity` is set. Allowed values: soft, hard                                                                            | `""`              |
| `dashboard.nodeAffinityPreset.key`                            | Node label key to match. Ignored if `dashboard.affinity` is set                                                                                                          | `""`              |
| `dashboard.nodeAffinityPreset.values`                         | Node label values to match. Ignored if `dashboard.affinity` is set                                                                                                       | `[]`              |
| `dashboard.affinity`                                          | Affinity for pod assignment. Overrides dashboard.podAffinityPreset/dashboard.podAntiAffinityPreset/dashboard.nodeAffinityPreset                                          | `{}`              |
| `dashboard.nodeSelector`                                      | Node labels for pod assignment                                                                                                                                           | `{}`              |
| `dashboard.tolerations`                                       | Tolerations for pod assignment                                                                                                                                           | `[]`              |
| `dashboard.topologySpreadConstraints`                         | Topology spread constraints for pod assignment                                                                                                                           | `[]`              |
| `dashboard.priorityClassName`                                 | Dashboard pods priority class name                                                                                                                                       | `""`              |
| `dashboard.runtimeClassName`                                  | Name of the runtime class of the dashboard pods                                                                                                                          | `""`              |
| `dashboard.schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                           | `""`              |
| `dashboard.minReadySeconds`                                   | Seconds a new pod has to be ready before it counts as available                                                                                                          | `0`               |
| `dashboard.terminationGracePeriodSeconds`                     | Seconds the pod needs to terminate gracefully                                                                                                                            | `""`              |
| `dashboard.updateStrategy.type`                               | Dashboard deployment strategy type                                                                                                                                       | `RollingUpdate`   |
| `dashboard.updateStrategy.rollingUpdate`                      | Dashboard deployment rolling update configuration parameters                                                                                                             | `{}`              |
| `dashboard.podSecurityContext.enabled`                        | Enable Security Context of the dashboard pods                                                                                                                            | `true`            |
| `dashboard.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                       | `Always`          |
| `dashboard.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                           | `[]`              |
| `dashboard.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                              | `[]`              |
| `dashboard.podSecurityContext.fsGroup`                        | Set the pod's Security Context fsGroup                                                                                                                                   | `1001`            |
| `dashboard.containerSecurityContext.enabled`                  | Enable Security Context of the dashboard container                                                                                                                       | `true`            |
| `dashboard.containerSecurityContext.seLinuxOptions`           | Set SELinux options in the container                                                                                                                                     | `{}`              |
| `dashboard.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                           | `1001`            |
| `dashboard.containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                          | `1001`            |
| `dashboard.containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                        | `true`            |
| `dashboard.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                          | `false`           |
| `dashboard.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                              | `true`            |
| `dashboard.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                            | `false`           |
| `dashboard.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                       | `["ALL"]`         |
| `dashboard.containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                     | `RuntimeDefault`  |
| `dashboard.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if dashboard.resources is set | `small`           |
| `dashboard.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                        | `{}`              |
| `dashboard.livenessProbe.enabled`                             | Enable livenessProbe on the dashboard container                                                                                                                          | `true`            |
| `dashboard.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                  | `30`              |
| `dashboard.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                         | `10`              |
| `dashboard.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                        | `5`               |
| `dashboard.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                      | `6`               |
| `dashboard.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                      | `1`               |
| `dashboard.readinessProbe.enabled`                            | Enable readinessProbe on the dashboard container                                                                                                                         | `true`            |
| `dashboard.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                 | `5`               |
| `dashboard.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                        | `10`              |
| `dashboard.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                       | `5`               |
| `dashboard.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                     | `6`               |
| `dashboard.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                     | `1`               |
| `dashboard.startupProbe.enabled`                              | Enable startupProbe on the dashboard container                                                                                                                           | `false`           |
| `dashboard.startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                   | `10`              |
| `dashboard.startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                          | `10`              |
| `dashboard.startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                         | `5`               |
| `dashboard.startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                       | `30`              |
| `dashboard.startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                       | `1`               |
| `dashboard.customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                      | `{}`              |
| `dashboard.customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                     | `{}`              |
| `dashboard.customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                       | `{}`              |
| `dashboard.extraVolumes`                                      | Optionally specify extra list of additional volumes for the dashboard pods                                                                                               | `[]`              |
| `dashboard.extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the dashboard container                                                                                     | `[]`              |
| `dashboard.initContainers`                                    | Add additional init containers to the dashboard pod                                                                                                                      | `[]`              |
| `dashboard.sidecars`                                          | Add additional sidecar containers to the dashboard pod                                                                                                                   | `[]`              |
| `dashboard.pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                          | `true`            |
| `dashboard.pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                           | `""`              |
| `dashboard.pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `dashboard.pdb.minAvailable` and `dashboard.pdb.maxUnavailable` are empty.       | `""`              |

### CSI dashboard traffic exposure parameters

| Name                                              | Description                                                                                                                      | Value                     |
| ------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- | ------------------------- |
| `dashboard.service.type`                          | dashboard Kubernetes service type                                                                                                | `ClusterIP`               |
| `dashboard.service.ports.http`                    | dashboard service port                                                                                                           | `8088`                    |
| `dashboard.service.nodePorts.http`                | Node port for the dashboard (when type is NodePort/LoadBalancer)                                                                 | `""`                      |
| `dashboard.service.clusterIP`                     | dashboard service cluster IP                                                                                                     | `""`                      |
| `dashboard.service.loadBalancerIP`                | dashboard service Load Balancer IP                                                                                               | `""`                      |
| `dashboard.service.loadBalancerSourceRanges`      | dashboard service Load Balancer sources                                                                                          | `[]`                      |
| `dashboard.service.loadBalancerClass`             | dashboard service Load Balancer class                                                                                            | `""`                      |
| `dashboard.service.externalTrafficPolicy`         | dashboard service external traffic policy                                                                                        | `Cluster`                 |
| `dashboard.service.annotations`                   | Additional custom annotations for the dashboard service                                                                          | `{}`                      |
| `dashboard.service.extraPorts`                    | Extra ports to expose in the dashboard service                                                                                   | `[]`                      |
| `dashboard.service.sessionAffinity`               | Session Affinity for Kubernetes service, can be "None" or "ClientIP"                                                             | `None`                    |
| `dashboard.service.sessionAffinityConfig`         | Additional settings for the sessionAffinity                                                                                      | `{}`                      |
| `dashboard.ingress.enabled`                       | Enable ingress record generation for the dashboard                                                                               | `false`                   |
| `dashboard.ingress.pathType`                      | Ingress path type                                                                                                                | `ImplementationSpecific`  |
| `dashboard.ingress.hostname`                      | Default host for the ingress record                                                                                              | `juicefs-dashboard.local` |
| `dashboard.ingress.ingressClassName`              | IngressClass that will be used to implement the Ingress                                                                          | `""`                      |
| `dashboard.ingress.path`                          | Default path for the ingress record                                                                                              | `/`                       |
| `dashboard.ingress.annotations`                   | Additional annotations for the Ingress resource. To enable certificate autogeneration, place here your cert-manager annotations. | `{}`                      |
| `dashboard.ingress.tls`                           | Enable TLS configuration for the host defined at dashboard.ingress.hostname                                                      | `false`                   |
| `dashboard.ingress.selfSigned`                    | Create a TLS secret for this ingress record using self-signed certificates generated by Helm                                     | `false`                   |
| `dashboard.ingress.extraHosts`                    | An array with additional hostname(s) to be covered with the ingress record                                                       | `[]`                      |
| `dashboard.ingress.extraPaths`                    | An array with additional arbitrary paths that may need to be added to the ingress under the main host                            | `[]`                      |
| `dashboard.ingress.extraTls`                      | The tls configuration for additional hostnames to be covered with this ingress record                                            | `[]`                      |
| `dashboard.ingress.secrets`                       | Custom TLS certificates as secrets                                                                                               | `[]`                      |
| `dashboard.ingress.extraRules`                    | Additional rules to be covered with this ingress record                                                                          | `[]`                      |
| `dashboard.networkPolicy.enabled`                 | Enable creation of NetworkPolicy resources                                                                                       | `true`                    |
| `dashboard.networkPolicy.allowExternal`           | The Policy model to apply                                                                                                        | `true`                    |
| `dashboard.networkPolicy.allowExternalEgress`     | Allow the pods to access any range of port and all destinations. When set to false, only DNS and the API server are allowed      | `true`                    |
| `dashboard.networkPolicy.kubeAPIServerPorts`      | List of possible endpoints to kube-apiserver (limit to your cluster settings to increase security)                               | `[]`                      |
| `dashboard.networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                                     | `[]`                      |
| `dashboard.networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy                                                                                      | `[]`                      |
| `dashboard.networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                           | `{}`                      |
| `dashboard.networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                       | `{}`                      |

### CSI dashboard RBAC parameters

| Name                                                    | Description                                                                 | Value  |
| ------------------------------------------------------- | --------------------------------------------------------------------------- | ------ |
| `dashboard.serviceAccount.create`                       | Enable creation of a ServiceAccount for the dashboard pods                  | `true` |
| `dashboard.serviceAccount.name`                         | Name of the created ServiceAccount. Generated when empty and create is true | `""`   |
| `dashboard.serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                        | `{}`   |
| `dashboard.serviceAccount.automountServiceAccountToken` | Auto-mount the ServiceAccount token                                         | `true` |
| `dashboard.rbac.create`                                 | Create the RBAC resources of the dashboard                                  | `true` |
| `dashboard.rbac.rules`                                  | Custom RBAC rules to add to the ClusterRole of the dashboard                | `[]`   |

## Troubleshooting

### Common errors

| 现象 | 处理 |
| --- | --- |
| `CacheGroup` 或 `WarmUp` 报 `token is missing` | 引用的 Secret 里没有企业版的 `token`。社区版没有缓存组 |
| `Sync` 一直停在 `Pending` | 看 operator 的日志，并检查 `watchNamespaces` |
| 升级 chart 后日志里出现未知字段 | CRD 还没有更新，见[下文](#upgrading) |

```console
kubectl logs -l app.kubernetes.io/instance=juicefs-operator,app.kubernetes.io/component=controller-manager
```

### Debugging the operator

operator 的镜像里没有 shell，用临时容器检查：

```console
kubectl debug -ti POD_NAME --image=busybox --target=manager -- sh
```

需要性能数据时设置 `pprof.enabled=true`，再用 `kubectl port-forward` 访问 6060 端口。

## Upgrading

Helm 升级时不会更新 CRD。每次升级前先执行：

```console
helm show crds oci://REGISTRY_NAME/REPOSITORY_NAME/juicefs-operator --version VERSION | kubectl apply --server-side --force-conflicts -f -
```

### To 2.0.0

参数按 Bitnami 的惯例调整，**旧的名字不再生效，也不会报错**，升级前请修改 values：

| 1.x | 2.0.0 |
| --- | --- |
| `options.watchNamespaces`（逗号分隔） | `watchNamespaces`（数组） |
| `options.` 下的其他参数 | 去掉 `options.`，例如 `k8sClientQPS` |
| `metrics.port` | `containerPorts.metrics` 和 `metrics.service.ports.metrics` |
| `metrics.service.type` | 已删除，固定为 `ClusterIP` |
| `pprof.port` | `containerPorts.pprof` |
| `livenessProbe`、`readinessProbe` 里的 `httpGet` | `customLivenessProbe`、`customReadinessProbe` |
| `dashboard.service.port` | `dashboard.service.ports.http` 和 `dashboard.containerPorts.http` |
| `clusterDomain` | 已删除 |

可以直接升级，CRD 与 1.1.0 相同，已有的自定义资源不受影响。升级前请检查：

- **仪表盘密码**：1.x 存放密码时编码有误，用设定的密码无法登录。升级后以 `dashboard.auth.password` 为准；没有设置时，Secret 里原来的密码继续有效。
- **仪表盘权限**：使用单独的 ServiceAccount `<fullname>-dashboard`，不再共用 operator 的。
- **pprof**：以前一直开启，现在默认关闭。
- **选主**：`leaderElection.enabled=false` 时，`replicaCount` 只能是 1。
- **镜像**：不再支持 0.10 以前的 operator。
- **ClusterRole**：改名为 `<fullname>-<namespace>`，自己创建的绑定需要更新。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
