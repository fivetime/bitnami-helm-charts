<!--- app-name: JuiceFS S3 Gateway -->

# JuiceFS S3 Gateway packaged by Broadcom

JuiceFS S3 Gateway 通过 S3 兼容接口访问 JuiceFS 卷。元数据和去重索引存放在 TiKV，数据存放在 Ceph RADOS，支持内容去重和冷热分层。

[Overview of JuiceFS S3 Gateway](https://juicefs.com/docs/community/guide/gateway)

## TL;DR

卷已经格式化时：

```console
helm install juicefs-s3-gateway oci://REGISTRY_NAME/REPOSITORY_NAME/juicefs-s3-gateway \
  --set auth.metaUrl=tikv://PD_HOST:2379/VOLUME \
  --set ceph.enabled=true \
  --set ceph.existingSecret=ceph-client
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字，大写的值换成自己的。

## Introduction

默认部署三个网关副本。网关本身不保存数据，可以随时增减副本。chart 不部署 TiKV 和 Ceph，需要事先准备好。

默认镜像来自 [fivetime/juicefs](https://github.com/fivetime/juicefs)，在 JuiceFS 的基础上增加了：

- **去重**：同一层里内容相同的数据块只存一份。
- **分层**：每一层对应一个 Ceph 存储池，桶可以建在指定的层里。
- **自动冷热迁移**：长时间没有访问的文件移到冷层，再次读取时移回原来的层。

官方镜像没有这些功能，不能用于这个 chart 的分层迁移和建桶接口。

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- TiKV 集群（测试过 8.5）
- Ceph 集群（测试过 19.2），每一层一个存储池

## Installing the Chart

下文都假设 release 名为 `juicefs-s3-gateway`。使用其他名字时，资源的名字以安装后的提示为准。

### 1. Prepare Ceph

创建存储池，以及只能访问这些池的用户。下面用一个热层和一个冷层举例，副本或纠删码按需要选择：

```console
for pool in juicefs-nvme juicefs-hdd; do
  ceph osd pool create $pool
  ceph osd pool application enable $pool juicefs
done
ceph auth get-or-create client.juicefs mon 'allow r' mgr 'allow r' \
  osd 'allow rwx pool=juicefs-nvme, allow rwx pool=juicefs-hdd' > ceph.client.juicefs.keyring
```

再准备一个写有 `fsid` 和 `mon_host` 的 `ceph.conf`，把两个文件放进 Secret：

```console
kubectl create secret generic ceph-client \
  --from-file=ceph.conf --from-file=ceph.client.juicefs.keyring
```

### 2. Create the credentials

```console
kubectl create secret generic juicefs-credentials \
  --from-literal=root-user=admin \
  --from-literal=root-password=ROOT_PASSWORD \
  --from-literal=meta-url=tikv://PD_HOST:2379/VOLUME
```

也可以用 `auth.rootPassword` 和 `auth.metaUrl` 直接设置。密码留空时会随机生成。

### 3. Install

```yaml
auth:
  existingSecret: juicefs-credentials
ceph:
  enabled: true
  existingSecret: ceph-client
provisioning:
  enabled: true
  format:
    volumeName: VOLUME
    bucket: ceph://juicefs-hdd
    accessKey: ceph
    secretKey: client.juicefs
    dedupTiKV: PD_HOST:2379
  tiers:
    - id: 1
      storageClass: juicefs-nvme
  changelog:
    enabled: true
```

```console
helm install juicefs-s3-gateway oci://REGISTRY_NAME/REPOSITORY_NAME/juicefs-s3-gateway -f values.yaml --wait
```

### 4. Try it

```console
kubectl port-forward svc/juicefs-s3-gateway 9000:9000
```

用任意 S3 客户端访问 `http://127.0.0.1:9000`，例如：

```console
export AWS_ACCESS_KEY_ID=admin AWS_SECRET_ACCESS_KEY=ROOT_PASSWORD AWS_DEFAULT_REGION=us-east-1
aws --endpoint-url http://127.0.0.1:9000 s3 mb s3://test
aws --endpoint-url http://127.0.0.1:9000 s3 cp FILE s3://test/
```

## Uninstalling the Chart

```console
helm uninstall juicefs-s3-gateway
```

TiKV 里的元数据和 Ceph 里的数据都会保留，之后可以用同样的参数重新安装。

chart 生成的密码会随 Secret 一起删除，重新安装时会生成新的。

## Configuration and installation details

### Credentials

- 使用 `auth.existingSecret` 时，键默认是 `root-user`、`root-password` 和 `meta-url`，可以用 `auth.*SecretKey` 修改。
- 修改 `auth.rootPassword` 并升级后，新密码立即生效。不设置时保留原来的密码。
- 修改现有 Secret 的内容不会重启网关，需要手动执行 `kubectl rollout restart deployment juicefs-s3-gateway`。

随机生成的密码依赖 Helm 读取集群里已有的 Secret。先渲染模板再应用的工具（例如 Argo CD，或 `helm template`）做不到这一点，每次都会得到新的值，请使用现有的 Secret。

### Volume provisioning

`provisioning.enabled=true` 时，每次安装和升级都会运行一个 Job，依次完成：

1. 卷不存在时格式化。**已有的卷不会被改动**，之后修改 `provisioning.format.*` 没有效果。
2. 按 `provisioning.tiers` 设置各层对应的存储池。
3. 按 `provisioning.changelog` 开启变更日志。
4. 执行 `provisioning.extraCommands`。

网关等这些设置都生效后才启动。安装一直没有完成时，先看 Job 的日志：

```console
kubectl logs -l app.kubernetes.io/instance=juicefs-s3-gateway,app.kubernetes.io/component=provisioning
```

改正参数后直接 `helm upgrade`，会创建新的 Job 重新运行。

从 `provisioning.tiers` 里去掉一层，不会取消卷里已有的设置。增加一层会重启网关。

使用 Ceph 时，`accessKey` 是集群名（通常为 `ceph`），`secretKey` 是用户名，都不是密码。其他对象存储的密钥请放进 Secret，用 `provisioning.format.existingSecret` 引用。

### Deduplication

`provisioning.format.dedupTiKV` 是保存去重索引的 TiKV 集群，可以和元数据使用同一个。这个设置在格式化时写进卷里，**开启后不能关闭或更改**。

不同的层、不同的卷之间不去重。已经压缩或加密的文件很难命中。

### Tiers

共有 0 到 3 四层。0 层是格式化时指定的 `provisioning.format.bucket`，其余三层在 `provisioning.tiers` 里设置。

普通 S3 客户端创建的桶都在 0 层。要指定其他层，请使用[建桶接口](#bucket-administration-api)。

### Tier aging

```yaml
tierAging:
  enabled: true
  demoteAfter: 720h
  coldTier: 0
```

- `coldTier` 必须是已经设置好的层，否则网关无法启动。默认是 3。
- 建议同时开启 `provisioning.changelog.enabled`，否则每次都要扫描整个卷。
- `atimeMode` 不能是 `noatime`。
- 每个副本都参与扫描，TiKV 的负载上限是 `tierAging.scanRate` 乘以副本数。

### Bucket administration API

`bucketAdmin.enabled=true` 时，可以通过单独的 Service 创建指定层的桶：

```console
curl -X POST http://juicefs-s3-gateway-admin:9568/buckets \
  -H "Authorization: Bearer TOKEN" \
  -d '{"name": "tenant-a", "tier": 1}'
```

令牌默认随机生成：

```console
kubectl get secret juicefs-s3-gateway-admin -o jsonpath='{.data.admin-token}' | base64 -d
```

这个接口只给管理系统使用，**不要让租户访问**。NetworkPolicy 默认只允许同一命名空间里带标签 `juicefs-s3-gateway-admin-client: "true"` 的 Pod。管理系统在其他命名空间时：

```yaml
bucketAdmin:
  networkPolicy:
    ingressNSMatchLabels:
      kubernetes.io/metadata.name: NAMESPACE
```

如果只允许通过它建桶，还要在租户的 S3 策略里拒绝 `s3:CreateBucket` 和 `s3:DeleteBucket`。

### Local cache

默认不使用磁盘缓存，每个副本在内存里最多缓存 100 MiB。读取较多时，建议用本地 NVMe 做缓存：

```yaml
cache:
  enabled: true
  size: 102400
  volume:
    hostPath:
      path: /mnt/nvme/juicefs
```

- 目录必须能被用户 1001 写入。
- 不要用 `emptyDir`：它计入容器的临时存储上限（预设值为 2Gi），超过后 Pod 会被驱逐。
- 使用多块盘时，`cache.dir` 用冒号分隔多个目录，并用 `extraVolumes` 和 `extraVolumeMounts` 挂载。
- `cache.writeback=true` 会在数据写到本地盘后就返回成功，再上传到 Ceph。**本地盘损坏或随 Pod 删除时，还没上传的数据会丢失。**

### Additional arguments

`extraArgs` 的每一项是一个完整的参数，值用等号连接：

```yaml
extraArgs:
  - --umask=007
  - --refresh-iam-interval=1m
```

### Resources

`resourcesPreset` 只适合测试。生产环境请设置 `resources` 和 `provisioning.resources`。

### Rolling updates

更新时逐个替换副本。Pod 停止前会继续服务 5 秒（`lifecycleHooks`），等负载均衡把它摘除。直接连接 Service 并复用连接的客户端仍可能遇到个别请求失败，请开启客户端的重试。

镜像标签 `main` 会随构建变化。生产环境建议用 `image.tag` 或 `image.digest` 固定版本。

### Ingress

```yaml
ingress:
  enabled: true
  ingressClassName: nginx
  hostname: s3.example.com
  tls: true
```

`ingress.tls=true` 时使用名为 `s3.example.com-tls` 的 Secret，它可以来自：

- cert-manager：在 `ingress.annotations` 里加上它的注解。
- `ingress.selfSigned=true`：由 Helm 生成自签名证书。
- `ingress.secrets`：在参数里提供证书。
- 事先手动创建。

多数 Ingress 控制器限制请求的大小，上传大文件时需要用注解放宽，例如 `nginx.ingress.kubernetes.io/proxy-body-size: "0"`。

### Metrics

`metrics.enabled=true` 时，指标在单独的 Service `juicefs-s3-gateway-metrics` 的 `/metrics` 上提供。安装了 Prometheus Operator 时，再设置 `metrics.serviceMonitor.enabled=true`。

### Network policy

默认允许任何来源访问 S3 接口和指标。设为 `networkPolicy.allowExternal=false` 后，只有带标签 `juicefs-s3-gateway-client: "true"` 的 Pod 可以访问，其他来源（例如 Ingress 控制器和 Prometheus）用 `networkPolicy.ingressNSMatchLabels` 或 `networkPolicy.extraIngress` 放行。

设为 `networkPolicy.allowExternalEgress=false` 后只允许 DNS，需要自己放行 TiKV 和 Ceph：

```yaml
networkPolicy:
  allowExternalEgress: false
  extraEgress:
    # TiKV
    - ports:
        - port: 2379
        - port: 20160
    # Ceph
    - ports:
        - port: 3300
        - port: 6789
        - port: 6800
          endPort: 7568
```

### Other clients

同一个卷也可以用 JuiceFS 的 WebDAV、Hadoop SDK 或 FUSE 客户端访问，桶就是卷的顶层目录。网关以用户 1001 创建目录，其他客户端要写入时，请使用相同的 UID 或调整目录权限。

### Private registry

镜像放在私有仓库时，用 `global.imageRegistry` 或 `image.registry` 修改地址，用 `image.pullSecrets` 指定凭据。

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                | Description                                                                                  | Value           |
| ------------------- | -------------------------------------------------------------------------------------------- | --------------- |
| `nameOverride`      | String to partially override common.names.fullname template (will maintain the release name) | `""`            |
| `namespaceOverride` | String to fully override common.names.namespace                                              | `""`            |
| `fullnameOverride`  | String to fully override common.names.fullname template                                      | `""`            |
| `commonLabels`      | Labels to add to all deployed objects                                                        | `{}`            |
| `commonAnnotations` | Annotations to add to all deployed objects                                                   | `{}`            |
| `clusterDomain`     | Default Kubernetes cluster domain                                                            | `cluster.local` |
| `extraDeploy`       | Array of extra objects to deploy with the release                                            | `[]`            |
| `kubeVersion`       | Force target Kubernetes version (using Helm capabilities if not set)                         | `""`            |

### JuiceFS S3 Gateway image parameters

| Name                     | Description                                                                                             | Value              |
| ------------------------ | ------------------------------------------------------------------------------------------------------- | ------------------ |
| `image.registry`         | JuiceFS image registry                                                                                  | `ghcr.io`          |
| `image.repository`       | JuiceFS image repository                                                                                | `fivetime/juicefs` |
| `image.digest`           | JuiceFS image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag | `""`               |
| `image.pullPolicy`       | JuiceFS image pull policy                                                                               | `IfNotPresent`     |
| `image.pullSecrets`      | JuiceFS image pull secrets                                                                              | `[]`               |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden)                 | `false`            |
| `diagnosticMode.command` | Command to override all containers in the deployment                                                    | `["sleep"]`        |
| `diagnosticMode.args`    | Args to override all containers in the deployment                                                       | `["infinity"]`     |

### Authentication and volume parameters

| Name                         | Description                                                                                                                                                            | Value   |
| ---------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `auth.rootUser`              | S3 root access key, at least 3 characters                                                                                                                              | `admin` |
| `auth.rootPassword`          | S3 root secret key, at least 8 characters. A random one is generated when empty                                                                                        | `""`    |
| `auth.metaUrl`               | URL of the metadata engine, e.g. `tikv://pd-0:2379,pd-1:2379/myjfs`. Required unless `auth.existingSecret` is set                                                      | `""`    |
| `auth.existingSecret`        | Name of an existing Secret with the credentials and the URL of the metadata engine. `auth.rootUser`, `auth.rootPassword` and `auth.metaUrl` are ignored when it is set | `""`    |
| `auth.rootUserSecretKey`     | Key of the existing Secret with the S3 root access key. Defaults to `root-user`                                                                                        | `""`    |
| `auth.rootPasswordSecretKey` | Key of the existing Secret with the S3 root secret key. Defaults to `root-password`                                                                                    | `""`    |
| `auth.metaUrlSecretKey`      | Key of the existing Secret with the URL of the metadata engine. Defaults to `meta-url`                                                                                 | `""`    |

### Gateway deployment parameters

| Name                                                | Description                                                                                                                                                    | Value            |
| --------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `replicaCount`                                      | Number of gateway replicas. Ignored when `autoscaling.enabled`                                                                                                 | `3`              |
| `multiBuckets`                                      | Serve the top-level directories of the volume as separate buckets. When disabled, the whole volume is one bucket                                               | `true`           |
| `atimeMode`                                         | When to update the access time of the files. Allowed values: `noatime`, `relatime`, `strictatime`. Tier aging does not work with `noatime`                     | `relatime`       |
| `extraArgs`                                         | Additional arguments for `juicefs gateway`, one per item, e.g. `--umask=007`. Evaluated as a template                                                          | `[]`             |
| `command`                                           | Override default container command (useful when using custom images)                                                                                           | `[]`             |
| `args`                                              | Override default container args (useful when using custom images)                                                                                              | `[]`             |
| `containerPorts.api`                                | S3 API container port                                                                                                                                          | `9000`           |
| `containerPorts.metrics`                            | Prometheus metrics container port                                                                                                                              | `9567`           |
| `containerPorts.admin`                              | Bucket administration API container port                                                                                                                       | `9568`           |
| `extraEnvVars`                                      | Array of extra environment variables for the gateway and the provisioning job                                                                                  | `[]`             |
| `extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables for the gateway and the provisioning job                                                        | `""`             |
| `extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables for the gateway and the provisioning job                                                           | `""`             |
| `lifecycleHooks`                                    | lifecycleHooks for the gateway container. By default it keeps serving for 5 seconds after it was told to stop, until the load balancers have removed it        | `{}`             |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                             | `false`          |
| `hostAliases`                                       | Deployment pod host aliases                                                                                                                                    | `[]`             |
| `podLabels`                                         | Extra labels for gateway pods                                                                                                                                  | `{}`             |
| `podAnnotations`                                    | Annotations for gateway pods                                                                                                                                   | `{}`             |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: soft, hard                                                                                  | `""`             |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Spreads replicas across nodes for HA. Allowed values: soft, hard                                                                     | `soft`           |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: soft, hard                                                                            | `""`             |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                          | `""`             |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                       | `[]`             |
| `affinity`                                          | Affinity for pod assignment. Overrides podAffinityPreset/podAntiAffinityPreset/nodeAffinityPreset                                                              | `{}`             |
| `nodeSelector`                                      | Node labels for pod assignment (e.g. pin gateways to NVMe cache nodes)                                                                                         | `{}`             |
| `tolerations`                                       | Tolerations for pod assignment                                                                                                                                 | `[]`             |
| `topologySpreadConstraints`                         | Topology spread constraints for pod assignment                                                                                                                 | `[]`             |
| `priorityClassName`                                 | Gateway pods priority class name                                                                                                                               | `""`             |
| `runtimeClassName`                                  | Name of the runtime class of the gateway pods                                                                                                                  | `""`             |
| `schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                 | `""`             |
| `minReadySeconds`                                   | Seconds a new pod has to be ready before it counts as available                                                                                                | `0`              |
| `terminationGracePeriodSeconds`                     | Seconds the pod needs to terminate gracefully                                                                                                                  | `""`             |
| `updateStrategy.type`                               | Gateway deployment strategy type                                                                                                                               | `RollingUpdate`  |
| `updateStrategy.rollingUpdate`                      | Gateway deployment rolling update configuration parameters                                                                                                     | `{}`             |
| `podSecurityContext.enabled`                        | Enable Security Context of the gateway pods                                                                                                                    | `true`           |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                             | `Always`         |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                 | `[]`             |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                    | `[]`             |
| `podSecurityContext.fsGroup`                        | Set the pod's Security Context fsGroup                                                                                                                         | `1001`           |
| `containerSecurityContext.enabled`                  | Enable Security Context of the gateway container                                                                                                               | `true`           |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in the container                                                                                                                           | `{}`             |
| `containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                 | `1001`           |
| `containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                | `1001`           |
| `containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                              | `true`           |
| `containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                | `false`          |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                    | `true`           |
| `containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                  | `false`          |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                             | `["ALL"]`        |
| `containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                           | `RuntimeDefault` |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if resources is set | `large`          |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                              | `{}`             |
| `livenessProbe.enabled`                             | Enable livenessProbe on the gateway container                                                                                                                  | `true`           |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                        | `30`             |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                               | `10`             |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                              | `5`              |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                            | `6`              |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                            | `1`              |
| `readinessProbe.enabled`                            | Enable readinessProbe on the gateway container                                                                                                                 | `true`           |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                       | `5`              |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                              | `10`             |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                             | `5`              |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                           | `6`              |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                           | `1`              |
| `startupProbe.enabled`                              | Enable startupProbe on the gateway container                                                                                                                   | `false`          |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                         | `10`             |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                | `10`             |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                               | `5`              |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                             | `30`             |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                             | `1`              |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                            | `{}`             |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                           | `{}`             |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                             | `{}`             |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the gateway pods and the provisioning job                                                              | `[]`             |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the gateway container and the provisioning job                                                    | `[]`             |
| `initContainers`                                    | Add additional init containers to the gateway pod                                                                                                              | `[]`             |
| `sidecars`                                          | Add additional sidecar containers to the gateway pod                                                                                                           | `[]`             |
| `pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                | `true`           |
| `pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                 | `""`             |
| `pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `pdb.minAvailable` and `pdb.maxUnavailable` are empty.                 | `""`             |
| `autoscaling.enabled`                               | Enable autoscaling of the gateway                                                                                                                              | `false`          |
| `autoscaling.minReplicas`                           | Minimum number of gateway replicas                                                                                                                             | `3`              |
| `autoscaling.maxReplicas`                           | Maximum number of gateway replicas                                                                                                                             | `10`             |
| `autoscaling.targetCPU`                             | Target CPU utilization percentage                                                                                                                              | `70`             |
| `autoscaling.targetMemory`                          | Target Memory utilization percentage                                                                                                                           | `""`             |

### Local cache parameters

| Name              | Description                                                                                                                                                                                          | Value           |
| ----------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- |
| `cache.enabled`   | Keep a cache on a local disk                                                                                                                                                                         | `false`         |
| `cache.dir`       | Directory of the cache. Several ones are separated by colons                                                                                                                                         | `/var/jfsCache` |
| `cache.volume`    | Source of the volume mounted at `cache.dir`, writable by the user of the container. Required unless the directories are mounted with `extraVolumes` and `extraVolumeMounts`. Evaluated as a template | `{}`            |
| `cache.size`      | Size of the cache, in MiB                                                                                                                                                                            | `102400`        |
| `cache.writeback` | Acknowledge writes once they are on the local disk, and upload them in the background. What was not uploaded yet is lost together with the disk                                                      | `false`         |
| `cache.extraArgs` | Additional arguments for the cache, one per item, e.g. `--free-space-ratio=0.2`                                                                                                                      | `[]`            |

### Ceph parameters

| Name                  | Description                                                                                                | Value       |
| --------------------- | ---------------------------------------------------------------------------------------------------------- | ----------- |
| `ceph.enabled`        | Mount the configuration of the Ceph client                                                                 | `false`     |
| `ceph.existingSecret` | Name of an existing Secret with `ceph.conf` and the keyring of the Ceph user. Required when `ceph.enabled` | `""`        |
| `ceph.mountPath`      | Directory the Secret is mounted at                                                                         | `/etc/ceph` |

### Tier aging parameters

| Name                         | Description                                                                                     | Value   |
| ---------------------------- | ----------------------------------------------------------------------------------------------- | ------- |
| `tierAging.enabled`          | Enable tier aging                                                                               | `false` |
| `tierAging.demoteAfter`      | Move files to the cold tier when they were not accessed for this long. `0` disables it          | `720h`  |
| `tierAging.scanInterval`     | How often to look for files to move                                                             | `1h`    |
| `tierAging.coldTier`         | Number of the cold tier. It has to be configured in the volume, see `provisioning.tiers`        | `3`     |
| `tierAging.promote`          | Move a file back to the tier of its bucket when it is read                                      | `true`  |
| `tierAging.scanRate`         | Maximum number of metadata lookups per second and replica while scanning. `0` removes the limit | `3000`  |
| `tierAging.fullScanInterval` | How often to scan the whole volume in addition to the changelog. `0` disables it                | `168h`  |

### Bucket administration parameters

| Name                                                | Description                                                                                                                                   | Value         |
| --------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- | ------------- |
| `bucketAdmin.enabled`                               | Enable the bucket administration API                                                                                                          | `false`       |
| `bucketAdmin.token`                                 | Bearer token of the API. A random one is generated when empty                                                                                 | `""`          |
| `bucketAdmin.existingSecret`                        | Name of an existing Secret with the token. `bucketAdmin.token` is ignored when it is set                                                      | `""`          |
| `bucketAdmin.tokenSecretKey`                        | Key of the Secret with the token                                                                                                              | `admin-token` |
| `bucketAdmin.service.type`                          | Service type of the API                                                                                                                       | `ClusterIP`   |
| `bucketAdmin.service.ports.admin`                   | Service port of the API                                                                                                                       | `9568`        |
| `bucketAdmin.service.annotations`                   | Annotations for the service of the API                                                                                                        | `{}`          |
| `bucketAdmin.networkPolicy.allowExternal`           | Allow any source. When set to false, only pods with the label `<fullname>-admin-client: "true"` and the ones selected below can reach the API | `false`       |
| `bucketAdmin.networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                                        | `{}`          |
| `bucketAdmin.networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                                    | `{}`          |

### Volume provisioning parameters

| Name                                                             | Description                                                                                                                                                                                                                                 | Value            |
| ---------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `provisioning.enabled`                                           | Enable the provisioning job                                                                                                                                                                                                                 | `false`          |
| `provisioning.format.enabled`                                    | Format the volume when it does not exist. An existing volume is left as it is                                                                                                                                                               | `true`           |
| `provisioning.format.volumeName`                                 | Name of the volume, 3 to 63 lowercase letters, digits and hyphens. It cannot be changed later. Defaults to the full name of the release                                                                                                     | `""`             |
| `provisioning.format.storage`                                    | Type of the object storage                                                                                                                                                                                                                  | `ceph`           |
| `provisioning.format.bucket`                                     | Bucket or pool of tier 0, e.g. `ceph://juicefs-hdd`. Required when `provisioning.format.enabled`                                                                                                                                            | `""`             |
| `provisioning.format.accessKey`                                  | Access key of the object storage. For Ceph, the name of the cluster, usually `ceph`                                                                                                                                                         | `""`             |
| `provisioning.format.secretKey`                                  | Secret key of the object storage. For Ceph, the name of the user, e.g. `client.juicefs`                                                                                                                                                     | `""`             |
| `provisioning.format.existingSecret`                             | Name of an existing Secret with both keys. `provisioning.format.accessKey` and `provisioning.format.secretKey` are ignored when it is set                                                                                                   | `""`             |
| `provisioning.format.accessKeySecretKey`                         | Key of the Secret with the access key                                                                                                                                                                                                       | `access-key`     |
| `provisioning.format.secretKeySecretKey`                         | Key of the Secret with the secret key                                                                                                                                                                                                       | `secret-key`     |
| `provisioning.format.dedupTiKV`                                  | Addresses of the PD servers of the TiKV cluster that holds the deduplication index, separated by commas. Deduplication is off when empty, and cannot be turned off once it is on                                                            | `""`             |
| `provisioning.format.extraArgs`                                  | Additional arguments for `juicefs format`, one per item, e.g. `--trash-days=7`                                                                                                                                                              | `[]`             |
| `provisioning.tiers`                                             | Storage class, that is the pool in Ceph, of the tiers 1 to 3                                                                                                                                                                                | `[]`             |
| `provisioning.changelog.enabled`                                 | Enable the changelog of the metadata. Tier aging uses it to avoid scanning the whole volume                                                                                                                                                 | `false`          |
| `provisioning.changelog.maxAge`                                  | How long to keep the entries of the changelog                                                                                                                                                                                               | `2h`             |
| `provisioning.extraCommands`                                     | Additional shell commands to run at the end, one per item. The URL of the metadata engine is in `$META_URL`                                                                                                                                 | `[]`             |
| `provisioning.backoffLimit`                                      | How often to retry the job                                                                                                                                                                                                                  | `10`             |
| `provisioning.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if provisioning.resources is set (provisioning.resources is recommended for production). | `small`          |
| `provisioning.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                           | `{}`             |
| `provisioning.podSecurityContext.enabled`                        | Enable Security Context of the provisioning pods                                                                                                                                                                                            | `true`           |
| `provisioning.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                                          | `Always`         |
| `provisioning.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                                              | `[]`             |
| `provisioning.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                                                 | `[]`             |
| `provisioning.podSecurityContext.fsGroup`                        | Set the pod's Security Context fsGroup                                                                                                                                                                                                      | `1001`           |
| `provisioning.containerSecurityContext.enabled`                  | Enable Security Context of the provisioning container                                                                                                                                                                                       | `true`           |
| `provisioning.containerSecurityContext.seLinuxOptions`           | Set SELinux options in the container                                                                                                                                                                                                        | `{}`             |
| `provisioning.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                                                                                              | `1001`           |
| `provisioning.containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                                                                                             | `1001`           |
| `provisioning.containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                                                                                           | `true`           |
| `provisioning.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                                                                                             | `false`          |
| `provisioning.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                                                                                                 | `true`           |
| `provisioning.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                                                                                               | `false`          |
| `provisioning.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                                          | `["ALL"]`        |
| `provisioning.containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                                                                                        | `RuntimeDefault` |
| `provisioning.podLabels`                                         | Extra labels for the provisioning pod                                                                                                                                                                                                       | `{}`             |
| `provisioning.podAnnotations`                                    | Annotations for the provisioning pod                                                                                                                                                                                                        | `{}`             |
| `provisioning.nodeSelector`                                      | Node labels for the provisioning pod assignment                                                                                                                                                                                             | `{}`             |
| `provisioning.tolerations`                                       | Tolerations for the provisioning pod assignment                                                                                                                                                                                             | `[]`             |
| `provisioning.cleanupAfterFinished.enabled`                      | Delete the job some time after it finished                                                                                                                                                                                                  | `false`          |
| `provisioning.cleanupAfterFinished.seconds`                      | Seconds to keep the finished job                                                                                                                                                                                                            | `600`            |

### Traffic exposure parameters

| Name                                    | Description                                                                                                                                                             | Value                    |
| --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------ |
| `service.type`                          | S3 API Kubernetes service type                                                                                                                                          | `ClusterIP`              |
| `service.ports.api`                     | S3 API service port                                                                                                                                                     | `9000`                   |
| `service.nodePorts.api`                 | Node port for the S3 API (when type is NodePort/LoadBalancer)                                                                                                           | `""`                     |
| `service.clusterIP`                     | S3 API service cluster IP                                                                                                                                               | `""`                     |
| `service.loadBalancerIP`                | S3 API service Load Balancer IP                                                                                                                                         | `""`                     |
| `service.loadBalancerSourceRanges`      | S3 API service Load Balancer sources                                                                                                                                    | `[]`                     |
| `service.loadBalancerClass`             | S3 API service Load Balancer class                                                                                                                                      | `""`                     |
| `service.externalTrafficPolicy`         | S3 API service external traffic policy                                                                                                                                  | `Cluster`                |
| `service.annotations`                   | Additional custom annotations for the S3 API service                                                                                                                    | `{}`                     |
| `service.extraPorts`                    | Extra ports to expose in the S3 API service                                                                                                                             | `[]`                     |
| `service.sessionAffinity`               | Session Affinity for Kubernetes service, can be "None" or "ClientIP"                                                                                                    | `None`                   |
| `service.sessionAffinityConfig`         | Additional settings for the sessionAffinity                                                                                                                             | `{}`                     |
| `ingress.enabled`                       | Enable ingress record generation for the S3 API                                                                                                                         | `false`                  |
| `ingress.pathType`                      | Ingress path type                                                                                                                                                       | `ImplementationSpecific` |
| `ingress.hostname`                      | Default host for the ingress record                                                                                                                                     | `s3.local`               |
| `ingress.ingressClassName`              | IngressClass that will be used to implement the Ingress                                                                                                                 | `""`                     |
| `ingress.path`                          | Default path for the ingress record                                                                                                                                     | `/`                      |
| `ingress.annotations`                   | Additional annotations for the Ingress resource. To enable certificate autogeneration, place here your cert-manager annotations.                                        | `{}`                     |
| `ingress.tls`                           | Enable TLS configuration for the host defined at ingress.hostname                                                                                                       | `false`                  |
| `ingress.selfSigned`                    | Create a TLS secret for this ingress record using self-signed certificates generated by Helm                                                                            | `false`                  |
| `ingress.extraHosts`                    | An array with additional hostname(s) to be covered with the ingress record                                                                                              | `[]`                     |
| `ingress.extraPaths`                    | An array with additional arbitrary paths that may need to be added to the ingress under the main host                                                                   | `[]`                     |
| `ingress.extraTls`                      | The tls configuration for additional hostnames to be covered with this ingress record                                                                                   | `[]`                     |
| `ingress.secrets`                       | Custom TLS certificates as secrets                                                                                                                                      | `[]`                     |
| `ingress.extraRules`                    | Additional rules to be covered with this ingress record                                                                                                                 | `[]`                     |
| `networkPolicy.enabled`                 | Enable creation of NetworkPolicy resources                                                                                                                              | `true`                   |
| `networkPolicy.allowExternal`           | The Policy model to apply                                                                                                                                               | `true`                   |
| `networkPolicy.allowExternalEgress`     | Allow the pods to access any range of port and all destinations. When set to false, `networkPolicy.extraEgress` has to allow the metadata engine and the object storage | `true`                   |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                                                                            | `[]`                     |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy                                                                                                                             | `[]`                     |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                                                                  | `{}`                     |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                                                              | `{}`                     |

### Other parameters

| Name                                          | Description                                                                 | Value   |
| --------------------------------------------- | --------------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Enable creation of a ServiceAccount for the gateway pods                    | `true`  |
| `serviceAccount.name`                         | Name of the created ServiceAccount. Generated when empty and create is true | `""`    |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                        | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Auto-mount the ServiceAccount token                                         | `false` |

### Metrics parameters

| Name                                       | Description                                                                           | Value   |
| ------------------------------------------ | ------------------------------------------------------------------------------------- | ------- |
| `metrics.enabled`                          | Expose the Prometheus metrics of the gateway                                          | `false` |
| `metrics.service.ports.metrics`            | Metrics service port                                                                  | `9567`  |
| `metrics.service.annotations`              | Annotations for the metrics service                                                   | `{}`    |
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

## Troubleshooting

### Diagnostic mode

网关反复重启时，可以用诊断模式进入容器检查：

```console
helm upgrade juicefs-s3-gateway oci://REGISTRY_NAME/REPOSITORY_NAME/juicefs-s3-gateway --reuse-values --set diagnosticMode.enabled=true
kubectl exec -ti deploy/juicefs-s3-gateway -- sh -c 'juicefs status "$META_URL"'
```

### Common errors

| 现象 | 处理 |
| --- | --- |
| `database is not formatted` | 卷还没有格式化。启用 `provisioning`，或手动执行 `juicefs format` |
| Job 报 `Operation not permitted` | Ceph 用户没有这个存储池的权限，或存储池不存在 |
| `cold tier N is not configured` | 用 `provisioning.tiers` 设置这一层，或修改 `tierAging.coldTier` |
| 文件一直没有移到冷层 | 检查 `atimeMode`，以及日志里有没有 `tier aging started` |

## Upgrading

### To 2.0.0

参数按 Bitnami 的惯例调整，**旧的名字不再生效**，升级前请修改 values：

| 1.x | 2.0.0 |
| --- | --- |
| `volumeName` | 删除，原来没有作用。格式化时的卷名用 `provisioning.format.volumeName` |
| `service.ports.metrics` | `metrics.service.ports.metrics` |
| `bucketAdmin.service.port` | `bucketAdmin.service.ports.admin` |
| `headless.annotations` | 删除，原来没有作用 |
| `global.defaultStorageClass` | 删除，原来没有作用 |

可以直接升级，卷里的数据不受影响。升级前请检查：

- **密码**：早期发布的 1.0.0 存放密码时编码有误，实际的用户名和密码与设置的不同。升级后以设置的值为准，请同步更新客户端。
- **指标**：默认关闭，用 `metrics.enabled=true` 启用。地址改为单独的 Service `<fullname>-metrics`。
- **建桶接口**：默认只允许带标签的 Pod 访问，见[上文](#bucket-administration-api)。
- **缓存**：启用时必须设置 `cache.volume`，或自己挂载目录。没有启用时不再写入容器的磁盘。
- **`extraArgs` 和 `cache.extraArgs`**：不再经过 shell，`--name value` 要写成 `--name=value`，或拆成两项。
- **容器安全**：根文件系统改为只读，需要写入的目录请用 `extraVolumes` 挂载。
- **`provisioning.format.bucket`**：启用格式化时必须设置。卷已经存在时也可以设为 `provisioning.format.enabled=false`。

1.x 的初始化 Job 不会自动删除，升级后手动清理：

```console
kubectl delete job juicefs-s3-gateway-provisioning
```

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
