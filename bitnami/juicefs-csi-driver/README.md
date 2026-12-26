<!--- app-name: JuiceFS CSI Driver -->

# JuiceFS CSI Driver packaged by Broadcom

JuiceFS CSI Driver 在 Kubernetes 里创建和挂载 JuiceFS 卷。JuiceFS 是分布式文件系统，数据放在对象存储里，元数据放在 Redis、TiKV 等数据库里。

[Overview of JuiceFS CSI Driver](https://github.com/juicedata/juicefs-csi-driver)

## TL;DR

```console
helm install juicefs-csi-driver oci://REGISTRY_NAME/REPOSITORY_NAME/juicefs-csi-driver
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

| 组件 | 部署方式 | 作用 |
| --- | --- | --- |
| 控制器 | StatefulSet，默认两个副本，一个工作，另一个待命 | 创建、扩容和删除卷 |
| 节点插件 | DaemonSet，每个节点一个 | 为应用 Pod 挂载卷 |
| 挂载 Pod | 由节点插件按需创建，每个节点的每个卷一个 | 运行 JuiceFS 客户端，真正读写数据 |

挂载 Pod 独立于驱动，重启或升级驱动不影响使用中的卷。

## Prerequisites

- Kubernetes 1.34+
- Helm 3.8.0+
- 节点上能运行特权容器
- 元数据引擎和对象存储，控制器和所有节点都能访问

## Installing the Chart

```console
helm install juicefs-csi-driver oci://REGISTRY_NAME/REPOSITORY_NAME/juicefs-csi-driver --namespace juicefs --create-namespace --wait
```

下文都假设 release 名为 `juicefs-csi-driver`，命名空间为 `juicefs`。使用其他名字时，资源的名字以安装后的提示为准。

一个集群里，每个 `driverName` 只能装一套。

## Uninstalling the Chart

**先删除所有使用 JuiceFS 卷的 Pod 和 PVC**，否则卷无法卸载，Pod 也会一直停在 `Terminating`：

```console
kubectl get pv --output custom-columns=NAME:.metadata.name,DRIVER:.spec.csi.driver,CLAIM:.spec.claimRef.name
helm uninstall juicefs-csi-driver --namespace juicefs
```

`CSIDriver` 对象、驱动配置的 ConfigMap 和选主用的 Lease 会保留。确认不再使用后可以手动删除：

```console
kubectl delete csidriver csi.juicefs.com
kubectl delete configmap juicefs-csi-driver-config --namespace juicefs
```

元数据引擎和对象存储里的数据不受影响。

## Configuration and installation details

### StorageClasses

`storageClasses` 的每一项创建一个 StorageClass，以及保存文件系统参数的 Secret `<name>-secret`：

```yaml
storageClasses:
  - name: juicefs
    backend:
      name: myjfs
      metaurl: redis://REDIS_HOST:6379/0
      storage: s3
      bucket: https://BUCKET.s3.example.com
      accessKey: ACCESS_KEY
      secretKey: SECRET_KEY
```

文件系统不存在时，驱动会自动格式化。每个 PVC 对应文件系统里的一个目录，它的容量是目录的配额。

`backend` 可用的参数：

| 参数 | 含义 |
| --- | --- |
| `name` | 文件系统的名字，必填。3 到 63 个字符，只能用字母、数字和 `-` |
| `metaurl` | 元数据引擎的地址，社区版必填 |
| `storage`、`bucket`、`accessKey`、`secretKey` | 对象存储的类型、地址和密钥 |
| `token` | 企业版的令牌 |
| `envs` | 客户端的环境变量，例如 `{AWS_REGION: us-east-1}` |
| `configs` | 挂载到客户端里的 Secret，例如 `{SECRET_NAME: /etc/ceph}` |
| `trashDays` | 回收站保留的天数，`0` 表示不用回收站 |
| `formatOptions` | `juicefs format` 的其他参数，例如 `block-size=4096` |

StorageClass 还可以设置 `labels`、`annotations`、`reclaimPolicy`（默认 `Delete`）、`volumeBindingMode`（默认 `Immediate`）、`allowVolumeExpansion`（默认 `true`）、`mountOptions`、`pathPattern` 和 `parameters`。`enabled: false` 表示不创建。

- **密钥不想写在 values 里时**，事先在 release 的命名空间里创建 Secret，用 `existingSecret` 代替 `backend`。Secret 里的键名是 `name`、`metaurl`、`storage`、`bucket`、`access-key`、`secret-key`、`token`、`envs`、`configs`、`trash-days` 和 `format-options`。
- `pathPattern` 设置目录的名字，例如 `${.PVC.namespace}-${.PVC.name}`。
- Kubernetes 不允许修改 StorageClass 的 `parameters`、`mountOptions` 和 `reclaimPolicy`。要修改时先删除 StorageClass 再升级 chart，已有的卷不受影响。

### Image of the JuiceFS client

`mountPod.image` 是挂载 Pod 的镜像，**必须支持卷使用的元数据引擎和对象存储**。需要自己编译的客户端时：

```yaml
mountPod:
  image:
    registry: REGISTRY
    repository: REPOSITORY
    tag: TAG
```

- 请使用固定的 tag。节点上已有同名镜像时不会重新拉取。
- 修改后只对新创建的挂载 Pod 生效。使用中的挂载 Pod 可以用[仪表盘](#dashboard)批量升级。
- 设置 `token` 的卷使用 `mountPod.enterpriseImage`。

### Volumes on Ceph

数据放在 Ceph RADOS 里时，先把 `ceph.conf` 和 keyring 放进 Secret，再用 `configs` 挂载到客户端里：

```console
kubectl create secret generic ceph-client --namespace juicefs --from-file=ceph.conf --from-file=ceph.client.juicefs.keyring
```

```yaml
storageClasses:
  - name: juicefs
    backend:
      name: myjfs
      metaurl: tikv://PD_HOST:2379/myjfs
      storage: ceph
      bucket: ceph://POOL
      accessKey: ceph
      secretKey: client.juicefs
      configs:
        ceph-client: /etc/ceph
```

`accessKey` 是 Ceph 集群的名字，`secretKey` 是 cephx 用户。

### Resources of the mount pods

挂载 Pod 默认申请 1 核 CPU 和 1 GiB 内存。可以在 StorageClass 里修改：

```yaml
storageClasses:
  - name: juicefs
    parameters:
      juicefs/mount-cpu-request: 200m
      juicefs/mount-memory-request: 512Mi
      juicefs/mount-cpu-limit: "2"
      juicefs/mount-memory-limit: 2Gi
```

也可以用 `globalConfig.mountPodPatch` 修改全部或部分卷的挂载 Pod，包括资源、标签、环境变量和挂载参数。

挂载 Pod 太多时，用 `mountPod.shareByStorageClass` 或 `mountPod.shareByFilesystem` 让一个节点上的多个卷共用一个。代价是它出问题时，这些卷会一起受影响。

挂载 Pod 还会沿用节点插件的 ServiceAccount、`tolerations`、`hostNetwork`、`hostAliases`、DNS 设置和镜像拉取密钥。

### Recovery of the mount pods

挂载 Pod 意外退出或被删除后，驱动会自动重建。**应用要自动恢复访问，必须设置 `mountPropagation`**，否则需要重启应用 Pod：

```yaml
volumeMounts:
  - name: data
    mountPath: /data
    mountPropagation: HostToContainer
```

挂载 Pod 的优先级默认是 `system-node-critical`，资源不足时会抢占其他 Pod。不希望它抢占时，设置 `mountPod.priorityClass.create=true`。

### Snapshots

先安装 [snapshot controller](https://github.com/kubernetes-csi/external-snapshotter) 和它的 CRD，再设置 `snapshot.enabled=true`，并创建 VolumeSnapshotClass：

```yaml
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshotClass
metadata:
  name: juicefs
driver: csi.juicefs.com
deletionPolicy: Delete
parameters:
  csi.storage.k8s.io/snapshotter-secret-name: juicefs-secret
  csi.storage.k8s.io/snapshotter-secret-namespace: juicefs
```

快照保存在同一个文件系统里，不能代替备份。

### High availability

多个控制器副本必须开启 `controller.leaderElection.enabled`，否则 chart 会拒绝安装。工作的副本突然失效时，大约半分钟内恢复创建卷，已经挂载的卷不受影响。

### Mount modes

`mountMode=process` 时，客户端直接在节点插件里运行，没有挂载 Pod。**节点插件一重启，这个节点上的卷就会全部中断**，一般不建议使用。这时不支持 `pathPattern`、快照和 `mountPod` 参数。

chart 不支持上游的 `sidecar` 和 `serverless` 模式。

### Dashboard

仪表盘由 `juicefs-operator` chart 提供，把它安装在**同一个命名空间**，并设置 `dashboard.enabled=true`。

仪表盘按固定的名字 `juicefs-csi-driver-config` 查找驱动的配置。release 使用其他名字时，要告诉它：

```yaml
dashboard:
  enabled: true
  extraEnvVars:
    - name: JUICEFS_CONFIG_NAME
      value: RELEASE_NAME-juicefs-csi-driver-config
```

- 需要在仪表盘里修改配置时，设置 `globalConfig.manageByHelm=false`，否则升级 chart 时会被覆盖。
- 不要设置 `nameOverride`，否则仪表盘找不到节点插件。

### Argo CD

请设置 `csidriver.disableHooks=true`。否则每次同步都会删除再创建 `CSIDriver`，期间新的 Pod 无法挂载卷。

用 Helm 安装过的集群改成 `true` 时，加上 `--take-ownership`：

```console
helm upgrade juicefs-csi-driver oci://REGISTRY_NAME/REPOSITORY_NAME/juicefs-csi-driver --namespace juicefs --reuse-values --set csidriver.disableHooks=true --take-ownership
```

### Kubernetes distributions

| 环境 | 参数 |
| --- | --- |
| kubelet 使用其他目录，例如 k0s、MicroK8s | `kubeletDir` |
| 节点的文件系统只读，例如 Talos Linux | `immutable=true` |
| SELinux 阻止 sidecar 访问主机目录 | `nodeDriverRegistrar.containerSecurityContext` 和 `csiLivenessProbe.containerSecurityContext` 里的 `privileged` 和 `allowPrivilegeEscalation` 都设为 `true` |

### Network policies

`networkPolicy` 只管控制器和节点插件，不管挂载 Pod。限制它们的出站流量时，**两边都要放行元数据引擎和对象存储**，否则无法创建和挂载卷：

```yaml
controller:
  networkPolicy:
    allowExternalEgress: false
    extraEgress: &storage
      - ports:
          - port: 6379
          - port: 443
node:
  networkPolicy:
    allowExternalEgress: false
    extraEgress: *storage
```

### Metrics

`metrics.enabled=true` 时，为控制器和节点插件各创建一个 Service，在 `/metrics` 上提供指标。安装了 Prometheus Operator 时，再设置 `metrics.serviceMonitor.enabled=true`。

挂载 Pod 的指标在它自己的 9567 端口上，需要另外采集。

### Resource requests and limits

正式环境请设置 `controller.resources` 和 `node.resources`，不要依赖 `resourcesPreset`。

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

### JuiceFS CSI driver parameters

| Name                     | Description                                                                                                                                             | Value                     |
| ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- |
| `image.registry`         | CSI driver image registry                                                                                                                               | `REGISTRY_NAME`           |
| `image.repository`       | CSI driver image repository                                                                                                                             | `REPOSITORY_NAME`         |
| `image.tag`              | CSI driver image tag (immutable tags are recommended)                                                                                                   | `v0.34.0`                 |
| `image.digest`           | CSI driver image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                              | `""`                      |
| `image.pullPolicy`       | CSI driver image pull policy                                                                                                                            | `IfNotPresent`            |
| `image.pullSecrets`      | CSI driver image pull secrets. The mount pods use them too                                                                                              | `[]`                      |
| `driverName`             | Name of the CSI driver, the provisioner of the StorageClasses                                                                                           | `csi.juicefs.com`         |
| `mountMode`              | Where the JuiceFS clients run. Allowed values: `mountpod` (one pod per volume and node), `process` (inside the node plugin)                             | `mountpod`                |
| `kubeletDir`             | Root directory of the kubelet                                                                                                                           | `/var/lib/kubelet`        |
| `jfsMountDir`            | Directory on the nodes for the mount points                                                                                                             | `/var/lib/juicefs/volume` |
| `jfsConfigDir`           | Directory on the nodes for the configuration of the JuiceFS clients                                                                                     | `/var/lib/juicefs/config` |
| `immutable`              | Set to true when the file system of the nodes is read-only, like in Talos Linux                                                                         | `false`                   |
| `csidriver.disableHooks` | Manage the CSIDriver as a regular object of the release and not as a Helm hook, which deletes and creates it on every upgrade. Recommended with Argo CD | `false`                   |
| `csidriver.annotations`  | Additional custom annotations for the CSIDriver                                                                                                         | `{}`                      |

### Mount pod parameters

| Name                                      | Description                                                                                                                       | Value              |
| ----------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- | ------------------ |
| `mountPod.image.registry`                 | Mount pod image registry                                                                                                          | `REGISTRY_NAME`    |
| `mountPod.image.repository`               | Mount pod image repository                                                                                                        | `REPOSITORY_NAME`  |
| `mountPod.image.tag`                      | Mount pod image tag (immutable tags are recommended)                                                                              | `ce-v1.4.2`        |
| `mountPod.image.digest`                   | Mount pod image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                         | `""`               |
| `mountPod.image.pullSecrets`              | Mount pod image pull secrets                                                                                                      | `[]`               |
| `mountPod.enterpriseImage.registry`       | Enterprise mount pod image registry                                                                                               | `REGISTRY_NAME`    |
| `mountPod.enterpriseImage.repository`     | Enterprise mount pod image repository                                                                                             | `REPOSITORY_NAME`  |
| `mountPod.enterpriseImage.tag`            | Enterprise mount pod image tag (immutable tags are recommended)                                                                   | `ee-5.4.4-d52f3e9` |
| `mountPod.enterpriseImage.digest`         | Enterprise mount pod image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag              | `""`               |
| `mountPod.enterpriseImage.pullSecrets`    | Enterprise mount pod image pull secrets                                                                                           | `[]`               |
| `mountPod.priorityClass.create`           | Create a PriorityClass for the mount pods                                                                                         | `false`            |
| `mountPod.priorityClass.name`             | Name of the PriorityClass. Generated when empty and create is true, otherwise an existing one                                     | `""`               |
| `mountPod.priorityClass.value`            | Value of the created PriorityClass                                                                                                | `1000000000`       |
| `mountPod.priorityClass.preemptionPolicy` | Preemption policy of the created PriorityClass. Allowed values: `Never`, `PreemptLowerPriority`                                   | `Never`            |
| `mountPod.shareByStorageClass`            | Use one mount pod per node for all the volumes of a StorageClass                                                                  | `false`            |
| `mountPod.shareByFilesystem`              | Use one mount pod per node for all the volumes of a JuiceFS file system                                                           | `false`            |
| `globalConfig.enabled`                    | Create a ConfigMap with the configuration of the driver                                                                           | `true`             |
| `globalConfig.manageByHelm`               | Update the ConfigMap on upgrades. When set to false, it is only created with the release, so that it can be edited in the cluster | `true`             |
| `globalConfig.enableNodeSelector`         | Assign the mount pods to the nodes with a node selector, so that the scheduler places them                                        | `false`            |
| `globalConfig.mountPodPatch`              | Changes to the mount pods, for all the volumes or the ones that `pvcSelector` matches                                             | `[]`               |

### Controller parameters

| Name                                                           | Description                                                                                                                                                               | Value                     |
| -------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- |
| `controller.enabled`                                           | Deploy the controller, which creates, expands and deletes the volumes                                                                                                     | `true`                    |
| `controller.replicaCount`                                      | Number of controller replicas. Only the leader works, the others take over when it fails                                                                                  | `2`                       |
| `controller.leaderElection.enabled`                            | Enable leader election. Required with more than one replica                                                                                                               | `true`                    |
| `controller.leaderElection.namespace`                          | Namespace of the leases. The one of the release when empty                                                                                                                | `""`                      |
| `controller.leaderElection.leaseDuration`                      | Time after which another replica takes over from a leader that does not answer. It has to be longer than 10s                                                              | `15s`                     |
| `controller.provisioner`                                       | Create the volumes with the provisioner of the driver, which supports `pathPattern`. When set to false, or with `mountMode=process`, csi-provisioner is used              | `true`                    |
| `controller.provisionWorkerThreads`                            | Number of volumes the provisioner of the driver creates or deletes at the same time                                                                                       | `100`                     |
| `controller.cacheClientConf`                                   | Store the client configuration of the Enterprise Edition in the Secret of the volume                                                                                      | `true`                    |
| `controller.debug`                                             | Write debug messages to the log                                                                                                                                           | `false`                   |
| `controller.command`                                           | Override default container command (useful when using custom images)                                                                                                      | `[]`                      |
| `controller.args`                                              | Override default container args (useful when using custom images)                                                                                                         | `[]`                      |
| `controller.extraArgs`                                         | Additional arguments for the controller, one per item, e.g. `--name=value`. Evaluated as a template                                                                       | `[]`                      |
| `controller.containerPorts.health`                             | Health probes container port                                                                                                                                              | `9909`                    |
| `controller.containerPorts.metrics`                            | Metrics container port                                                                                                                                                    | `9567`                    |
| `controller.extraEnvVars`                                      | Array of extra environment variables for the controller                                                                                                                   | `[]`                      |
| `controller.extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables for the controller                                                                                         | `""`                      |
| `controller.extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables for the controller                                                                                            | `""`                      |
| `controller.lifecycleHooks`                                    | lifecycleHooks for the container of the controller                                                                                                                        | `{}`                      |
| `controller.automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                        | `true`                    |
| `controller.dnsPolicy`                                         | DNS policy of the pods. The one of Kubernetes when empty                                                                                                                  | `""`                      |
| `controller.dnsConfig`                                         | DNS configuration of the pods                                                                                                                                             | `{}`                      |
| `controller.hostAliases`                                       | Pod host aliases                                                                                                                                                          | `[]`                      |
| `controller.podLabels`                                         | Extra labels for controller pods                                                                                                                                          | `{}`                      |
| `controller.podAnnotations`                                    | Annotations for controller pods                                                                                                                                           | `{}`                      |
| `controller.podAffinityPreset`                                 | Pod affinity preset. Ignored if `controller.affinity` is set. Allowed values: soft, hard                                                                                  | `""`                      |
| `controller.podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `controller.affinity` is set. Allowed values: soft, hard                                                                             | `soft`                    |
| `controller.nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `controller.affinity` is set. Allowed values: soft, hard                                                                            | `""`                      |
| `controller.nodeAffinityPreset.key`                            | Node label key to match. Ignored if `controller.affinity` is set                                                                                                          | `""`                      |
| `controller.nodeAffinityPreset.values`                         | Node label values to match. Ignored if `controller.affinity` is set                                                                                                       | `[]`                      |
| `controller.affinity`                                          | Affinity for pod assignment. Overrides podAffinityPreset/podAntiAffinityPreset/nodeAffinityPreset                                                                         | `{}`                      |
| `controller.nodeSelector`                                      | Node labels for pod assignment                                                                                                                                            | `{}`                      |
| `controller.tolerations`                                       | Tolerations for pod assignment                                                                                                                                            | `[]`                      |
| `controller.topologySpreadConstraints`                         | Topology spread constraints for pod assignment                                                                                                                            | `[]`                      |
| `controller.podManagementPolicy`                               | Pod management policy of the StatefulSet. It cannot be changed later                                                                                                      | `OrderedReady`            |
| `controller.priorityClassName`                                 | Priority class name of the controller pods                                                                                                                                | `system-cluster-critical` |
| `controller.runtimeClassName`                                  | Name of the runtime class of the controller pods                                                                                                                          | `""`                      |
| `controller.schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                            | `""`                      |
| `controller.terminationGracePeriodSeconds`                     | Seconds the pod needs to terminate gracefully                                                                                                                             | `30`                      |
| `controller.updateStrategy.type`                               | Update strategy of the StatefulSet                                                                                                                                        | `RollingUpdate`           |
| `controller.podSecurityContext.enabled`                        | Enable Security Context of the controller pods                                                                                                                            | `true`                    |
| `controller.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                        | `Always`                  |
| `controller.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                            | `[]`                      |
| `controller.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                               | `[]`                      |
| `controller.containerSecurityContext.enabled`                  | Enable Security Context of the container of the controller                                                                                                                | `true`                    |
| `controller.containerSecurityContext.seLinuxOptions`           | Set SELinux options in the container                                                                                                                                      | `{}`                      |
| `controller.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                            | `0`                       |
| `controller.containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                         | `false`                   |
| `controller.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                           | `true`                    |
| `controller.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                             | `true`                    |
| `controller.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                               | `false`                   |
| `controller.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if controller.resources is set | `medium`                  |
| `controller.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                         | `{}`                      |
| `controller.livenessProbe.enabled`                             | Enable livenessProbe on the controller                                                                                                                                    | `true`                    |
| `controller.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                   | `10`                      |
| `controller.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                          | `10`                      |
| `controller.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                         | `5`                       |
| `controller.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                       | `6`                       |
| `controller.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                       | `1`                       |
| `controller.readinessProbe.enabled`                            | Enable readinessProbe on the controller                                                                                                                                   | `true`                    |
| `controller.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                  | `5`                       |
| `controller.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                         | `10`                      |
| `controller.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                        | `5`                       |
| `controller.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                      | `6`                       |
| `controller.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                      | `1`                       |
| `controller.startupProbe.enabled`                              | Enable startupProbe on the controller                                                                                                                                     | `false`                   |
| `controller.startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                    | `10`                      |
| `controller.startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                           | `10`                      |
| `controller.startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                          | `5`                       |
| `controller.startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                        | `30`                      |
| `controller.startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                        | `1`                       |
| `controller.customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                       | `{}`                      |
| `controller.customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                      | `{}`                      |
| `controller.customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                        | `{}`                      |
| `controller.extraVolumes`                                      | Optionally specify extra list of additional volumes for the controller pods                                                                                               | `[]`                      |
| `controller.extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the container of the controller                                                                              | `[]`                      |
| `controller.initContainers`                                    | Add additional init containers to the controller pods                                                                                                                     | `[]`                      |
| `controller.sidecars`                                          | Add additional sidecar containers to the controller pods                                                                                                                  | `[]`                      |
| `controller.service.ports.health`                              | Health probes service port                                                                                                                                                | `9909`                    |
| `controller.service.annotations`                               | Additional custom annotations for the service                                                                                                                             | `{}`                      |
| `controller.pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                           | `true`                    |
| `controller.pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                            | `""`                      |
| `controller.pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `controller.pdb.minAvailable` and `controller.pdb.maxUnavailable` are empty.      | `""`                      |
| `controller.networkPolicy.enabled`                             | Enable creation of a NetworkPolicy for the controller                                                                                                                     | `true`                    |
| `controller.networkPolicy.allowExternal`                       | The Policy model to apply                                                                                                                                                 | `true`                    |
| `controller.networkPolicy.allowExternalEgress`                 | Allow the pods to access any range of port and all destinations. When set to false, only DNS and the API server are allowed                                               | `true`                    |
| `controller.networkPolicy.kubeAPIServerPorts`                  | List of possible endpoints to kube-apiserver (limit to your cluster settings to increase security)                                                                        | `[]`                      |
| `controller.networkPolicy.extraIngress`                        | Add extra ingress rules to the NetworkPolicy                                                                                                                              | `[]`                      |
| `controller.networkPolicy.extraEgress`                         | Add extra egress rules to the NetworkPolicy, e.g. to the metadata engine and the object storage                                                                           | `[]`                      |
| `controller.networkPolicy.ingressNSMatchLabels`                | Labels to match to allow traffic from other namespaces                                                                                                                    | `{}`                      |
| `controller.networkPolicy.ingressNSPodMatchLabels`             | Pod labels to match to allow traffic from other namespaces                                                                                                                | `{}`                      |
| `controller.serviceAccount.create`                             | Enable creation of a ServiceAccount for the controller                                                                                                                    | `true`                    |
| `controller.serviceAccount.name`                               | Name of the created ServiceAccount. Generated when empty and create is true                                                                                               | `""`                      |
| `controller.serviceAccount.annotations`                        | Additional custom annotations for the ServiceAccount                                                                                                                      | `{}`                      |
| `controller.serviceAccount.automountServiceAccountToken`       | Auto-mount the ServiceAccount token                                                                                                                                       | `true`                    |
| `controller.rbac.create`                                       | Create the RBAC resources of the controller                                                                                                                               | `true`                    |
| `controller.rbac.rules`                                        | Custom RBAC rules to add to the ClusterRole of the controller                                                                                                             | `[]`                      |

### Node plugin parameters

| Name                                                     | Description                                                                                                                                                           | Value                  |
| -------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------- |
| `node.enabled`                                           | Deploy the node plugin, which mounts the volumes on every node                                                                                                        | `true`                 |
| `node.pollKubelet`                                       | Get the mount pods from the kubelet of the node and not from the API server, to reduce its load                                                                       | `false`                |
| `node.debug`                                             | Write debug messages to the log                                                                                                                                       | `false`                |
| `node.command`                                           | Override default container command (useful when using custom images)                                                                                                  | `[]`                   |
| `node.args`                                              | Override default container args (useful when using custom images)                                                                                                     | `[]`                   |
| `node.extraArgs`                                         | Additional arguments for the node plugin, one per item, e.g. `--name=value`. Evaluated as a template                                                                  | `[]`                   |
| `node.containerPorts.health`                             | Health probes container port                                                                                                                                          | `9909`                 |
| `node.containerPorts.metrics`                            | Metrics container port                                                                                                                                                | `9567`                 |
| `node.extraEnvVars`                                      | Array of extra environment variables for the node plugin                                                                                                              | `[]`                   |
| `node.extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables for the node plugin                                                                                    | `""`                   |
| `node.extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables for the node plugin                                                                                       | `""`                   |
| `node.lifecycleHooks`                                    | lifecycleHooks for the container of the node plugin                                                                                                                   | `{}`                   |
| `node.automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                    | `true`                 |
| `node.hostNetwork`                                       | Use the network of the host. The mount pods do the same                                                                                                               | `false`                |
| `node.dnsPolicy`                                         | DNS policy of the pods. The mount pods do the same                                                                                                                    | `""`                   |
| `node.dnsConfig`                                         | DNS configuration of the pods. The mount pods do the same                                                                                                             | `{}`                   |
| `node.hostAliases`                                       | Pod host aliases. The mount pods do the same                                                                                                                          | `[]`                   |
| `node.podLabels`                                         | Extra labels for node plugin pods                                                                                                                                     | `{}`                   |
| `node.podAnnotations`                                    | Annotations for node plugin pods                                                                                                                                      | `{}`                   |
| `node.nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `node.affinity` is set. Allowed values: soft, hard                                                                              | `""`                   |
| `node.nodeAffinityPreset.key`                            | Node label key to match. Ignored if `node.affinity` is set                                                                                                            | `""`                   |
| `node.nodeAffinityPreset.values`                         | Node label values to match. Ignored if `node.affinity` is set                                                                                                         | `[]`                   |
| `node.affinity`                                          | Affinity for pod assignment. Overrides nodeAffinityPreset                                                                                                             | `{}`                   |
| `node.nodeSelector`                                      | Node labels for pod assignment                                                                                                                                        | `{}`                   |
| `node.tolerations`                                       | Tolerations for pod assignment. The mount pods use them too                                                                                                           | `[]`                   |
| `node.priorityClassName`                                 | Priority class name of the node plugin pods                                                                                                                           | `system-node-critical` |
| `node.runtimeClassName`                                  | Name of the runtime class of the node plugin pods                                                                                                                     | `""`                   |
| `node.schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                        | `""`                   |
| `node.terminationGracePeriodSeconds`                     | Seconds the pod needs to terminate gracefully                                                                                                                         | `""`                   |
| `node.updateStrategy.type`                               | Update strategy of the DaemonSet                                                                                                                                      | `RollingUpdate`        |
| `node.updateStrategy.rollingUpdate.maxUnavailable`       | Maximum number of node plugins that are updated at the same time                                                                                                      | `1`                    |
| `node.podSecurityContext.enabled`                        | Enable Security Context of the node plugin pods                                                                                                                       | `true`                 |
| `node.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                    | `Always`               |
| `node.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                        | `[]`                   |
| `node.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                           | `[]`                   |
| `node.containerSecurityContext.enabled`                  | Enable Security Context of the container of the node plugin                                                                                                           | `true`                 |
| `node.containerSecurityContext.seLinuxOptions`           | Set SELinux options in the container                                                                                                                                  | `{}`                   |
| `node.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                        | `0`                    |
| `node.containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                     | `false`                |
| `node.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                       | `true`                 |
| `node.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                         | `true`                 |
| `node.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                           | `false`                |
| `node.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if node.resources is set   | `medium`               |
| `node.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                     | `{}`                   |
| `node.livenessProbe.enabled`                             | Enable livenessProbe on the node plugin                                                                                                                               | `true`                 |
| `node.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                               | `10`                   |
| `node.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                      | `10`                   |
| `node.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                     | `5`                    |
| `node.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                   | `6`                    |
| `node.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                   | `1`                    |
| `node.readinessProbe.enabled`                            | Enable readinessProbe on the node plugin                                                                                                                              | `true`                 |
| `node.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                              | `5`                    |
| `node.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                     | `10`                   |
| `node.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                    | `5`                    |
| `node.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                  | `6`                    |
| `node.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                  | `1`                    |
| `node.startupProbe.enabled`                              | Enable startupProbe on the node plugin                                                                                                                                | `true`                 |
| `node.startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                | `0`                    |
| `node.startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                       | `10`                   |
| `node.startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                      | `5`                    |
| `node.startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                    | `30`                   |
| `node.startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                    | `1`                    |
| `node.customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                   | `{}`                   |
| `node.customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                  | `{}`                   |
| `node.customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                    | `{}`                   |
| `node.extraVolumes`                                      | Optionally specify extra list of additional volumes for the node plugin pods                                                                                          | `[]`                   |
| `node.extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the container of the node plugin                                                                         | `[]`                   |
| `node.initContainers`                                    | Add additional init containers to the node plugin pods                                                                                                                | `[]`                   |
| `node.sidecars`                                          | Add additional sidecar containers to the node plugin pods                                                                                                             | `[]`                   |
| `node.networkPolicy.enabled`                             | Enable creation of a NetworkPolicy for the node plugin                                                                                                                | `true`                 |
| `node.networkPolicy.allowExternal`                       | The Policy model to apply                                                                                                                                             | `true`                 |
| `node.networkPolicy.allowExternalEgress`                 | Allow the pods to access any range of port and all destinations. When set to false, only DNS and the API server, and the kubelet with `node.pollKubelet`, are allowed | `true`                 |
| `node.networkPolicy.kubeAPIServerPorts`                  | List of possible endpoints to kube-apiserver (limit to your cluster settings to increase security)                                                                    | `[]`                   |
| `node.networkPolicy.extraIngress`                        | Add extra ingress rules to the NetworkPolicy                                                                                                                          | `[]`                   |
| `node.networkPolicy.extraEgress`                         | Add extra egress rules to the NetworkPolicy, e.g. to the metadata engine and the object storage                                                                       | `[]`                   |
| `node.networkPolicy.ingressNSMatchLabels`                | Labels to match to allow traffic from other namespaces                                                                                                                | `{}`                   |
| `node.networkPolicy.ingressNSPodMatchLabels`             | Pod labels to match to allow traffic from other namespaces                                                                                                            | `{}`                   |
| `node.serviceAccount.create`                             | Enable creation of a ServiceAccount for the node plugin                                                                                                               | `true`                 |
| `node.serviceAccount.name`                               | Name of the created ServiceAccount. Generated when empty and create is true. The mount pods use it too                                                                | `""`                   |
| `node.serviceAccount.annotations`                        | Additional custom annotations for the ServiceAccount                                                                                                                  | `{}`                   |
| `node.serviceAccount.automountServiceAccountToken`       | Auto-mount the ServiceAccount token                                                                                                                                   | `true`                 |
| `node.rbac.create`                                       | Create the RBAC resources of the node plugin                                                                                                                          | `true`                 |
| `node.rbac.rules`                                        | Custom RBAC rules to add to the ClusterRole of the node plugin                                                                                                        | `[]`                   |

### CSI sidecar parameters

| Name                                                                    | Description                                                                                                                                                                        | Value             |
| ----------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------- |
| `csiProvisioner.image.registry`                                         | csi-provisioner image registry                                                                                                                                                     | `REGISTRY_NAME`   |
| `csiProvisioner.image.repository`                                       | csi-provisioner image repository                                                                                                                                                   | `REPOSITORY_NAME` |
| `csiProvisioner.image.tag`                                              | csi-provisioner image tag (immutable tags are recommended)                                                                                                                         | `v6.4.1`          |
| `csiProvisioner.image.digest`                                           | csi-provisioner image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                    | `""`              |
| `csiProvisioner.image.pullPolicy`                                       | csi-provisioner image pull policy                                                                                                                                                  | `IfNotPresent`    |
| `csiProvisioner.image.pullSecrets`                                      | csi-provisioner image pull secrets                                                                                                                                                 | `[]`              |
| `csiProvisioner.logLevel`                                               | Log level of csi-provisioner. The higher the number, the more details                                                                                                              | `5`               |
| `csiProvisioner.extraArgs`                                              | Additional arguments for csi-provisioner, one per item. Evaluated as a template                                                                                                    | `[]`              |
| `csiProvisioner.containerSecurityContext.enabled`                       | Enable Security Context of the csi-provisioner containers                                                                                                                          | `true`            |
| `csiProvisioner.containerSecurityContext.seLinuxOptions`                | Set SELinux options in the container                                                                                                                                               | `{}`              |
| `csiProvisioner.containerSecurityContext.runAsUser`                     | Set the container's Security Context runAsUser                                                                                                                                     | `0`               |
| `csiProvisioner.containerSecurityContext.runAsNonRoot`                  | Set the container's Security Context runAsNonRoot                                                                                                                                  | `false`           |
| `csiProvisioner.containerSecurityContext.privileged`                    | Set the container's Security Context privileged                                                                                                                                    | `false`           |
| `csiProvisioner.containerSecurityContext.readOnlyRootFilesystem`        | Set the container's Security Context readOnlyRootFilesystem                                                                                                                        | `true`            |
| `csiProvisioner.containerSecurityContext.allowPrivilegeEscalation`      | Set the container's Security Context allowPrivilegeEscalation                                                                                                                      | `false`           |
| `csiProvisioner.containerSecurityContext.capabilities.drop`             | List of capabilities to be dropped                                                                                                                                                 | `["ALL"]`         |
| `csiProvisioner.containerSecurityContext.seccompProfile.type`           | Set the container's Security Context seccomp profile                                                                                                                               | `RuntimeDefault`  |
| `csiProvisioner.resourcesPreset`                                        | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if csiProvisioner.resources is set      | `nano`            |
| `csiProvisioner.resources`                                              | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                  | `{}`              |
| `csiResizer.image.registry`                                             | csi-resizer image registry                                                                                                                                                         | `REGISTRY_NAME`   |
| `csiResizer.image.repository`                                           | csi-resizer image repository                                                                                                                                                       | `REPOSITORY_NAME` |
| `csiResizer.image.tag`                                                  | csi-resizer image tag (immutable tags are recommended)                                                                                                                             | `v2.3.1`          |
| `csiResizer.image.digest`                                               | csi-resizer image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                        | `""`              |
| `csiResizer.image.pullPolicy`                                           | csi-resizer image pull policy                                                                                                                                                      | `IfNotPresent`    |
| `csiResizer.image.pullSecrets`                                          | csi-resizer image pull secrets                                                                                                                                                     | `[]`              |
| `csiResizer.logLevel`                                                   | Log level of csi-resizer. The higher the number, the more details                                                                                                                  | `2`               |
| `csiResizer.extraArgs`                                                  | Additional arguments for csi-resizer, one per item. Evaluated as a template                                                                                                        | `[]`              |
| `csiResizer.containerSecurityContext.enabled`                           | Enable Security Context of the csi-resizer containers                                                                                                                              | `true`            |
| `csiResizer.containerSecurityContext.seLinuxOptions`                    | Set SELinux options in the container                                                                                                                                               | `{}`              |
| `csiResizer.containerSecurityContext.runAsUser`                         | Set the container's Security Context runAsUser                                                                                                                                     | `0`               |
| `csiResizer.containerSecurityContext.runAsNonRoot`                      | Set the container's Security Context runAsNonRoot                                                                                                                                  | `false`           |
| `csiResizer.containerSecurityContext.privileged`                        | Set the container's Security Context privileged                                                                                                                                    | `false`           |
| `csiResizer.containerSecurityContext.readOnlyRootFilesystem`            | Set the container's Security Context readOnlyRootFilesystem                                                                                                                        | `true`            |
| `csiResizer.containerSecurityContext.allowPrivilegeEscalation`          | Set the container's Security Context allowPrivilegeEscalation                                                                                                                      | `false`           |
| `csiResizer.containerSecurityContext.capabilities.drop`                 | List of capabilities to be dropped                                                                                                                                                 | `["ALL"]`         |
| `csiResizer.containerSecurityContext.seccompProfile.type`               | Set the container's Security Context seccomp profile                                                                                                                               | `RuntimeDefault`  |
| `csiResizer.resourcesPreset`                                            | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if csiResizer.resources is set          | `nano`            |
| `csiResizer.resources`                                                  | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                  | `{}`              |
| `csiSnapshotter.image.registry`                                         | csi-snapshotter image registry                                                                                                                                                     | `REGISTRY_NAME`   |
| `csiSnapshotter.image.repository`                                       | csi-snapshotter image repository                                                                                                                                                   | `REPOSITORY_NAME` |
| `csiSnapshotter.image.tag`                                              | csi-snapshotter image tag (immutable tags are recommended)                                                                                                                         | `v8.7.1`          |
| `csiSnapshotter.image.digest`                                           | csi-snapshotter image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                    | `""`              |
| `csiSnapshotter.image.pullPolicy`                                       | csi-snapshotter image pull policy                                                                                                                                                  | `IfNotPresent`    |
| `csiSnapshotter.image.pullSecrets`                                      | csi-snapshotter image pull secrets                                                                                                                                                 | `[]`              |
| `csiSnapshotter.logLevel`                                               | Log level of csi-snapshotter. The higher the number, the more details                                                                                                              | `2`               |
| `csiSnapshotter.extraArgs`                                              | Additional arguments for csi-snapshotter, one per item. Evaluated as a template                                                                                                    | `[]`              |
| `csiSnapshotter.containerSecurityContext.enabled`                       | Enable Security Context of the csi-snapshotter containers                                                                                                                          | `true`            |
| `csiSnapshotter.containerSecurityContext.seLinuxOptions`                | Set SELinux options in the container                                                                                                                                               | `{}`              |
| `csiSnapshotter.containerSecurityContext.runAsUser`                     | Set the container's Security Context runAsUser                                                                                                                                     | `0`               |
| `csiSnapshotter.containerSecurityContext.runAsNonRoot`                  | Set the container's Security Context runAsNonRoot                                                                                                                                  | `false`           |
| `csiSnapshotter.containerSecurityContext.privileged`                    | Set the container's Security Context privileged                                                                                                                                    | `false`           |
| `csiSnapshotter.containerSecurityContext.readOnlyRootFilesystem`        | Set the container's Security Context readOnlyRootFilesystem                                                                                                                        | `true`            |
| `csiSnapshotter.containerSecurityContext.allowPrivilegeEscalation`      | Set the container's Security Context allowPrivilegeEscalation                                                                                                                      | `false`           |
| `csiSnapshotter.containerSecurityContext.capabilities.drop`             | List of capabilities to be dropped                                                                                                                                                 | `["ALL"]`         |
| `csiSnapshotter.containerSecurityContext.seccompProfile.type`           | Set the container's Security Context seccomp profile                                                                                                                               | `RuntimeDefault`  |
| `csiSnapshotter.resourcesPreset`                                        | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if csiSnapshotter.resources is set      | `nano`            |
| `csiSnapshotter.resources`                                              | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                  | `{}`              |
| `nodeDriverRegistrar.image.registry`                                    | csi-node-driver-registrar image registry                                                                                                                                           | `REGISTRY_NAME`   |
| `nodeDriverRegistrar.image.repository`                                  | csi-node-driver-registrar image repository                                                                                                                                         | `REPOSITORY_NAME` |
| `nodeDriverRegistrar.image.tag`                                         | csi-node-driver-registrar image tag (immutable tags are recommended)                                                                                                               | `v2.18.1`         |
| `nodeDriverRegistrar.image.digest`                                      | csi-node-driver-registrar image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                          | `""`              |
| `nodeDriverRegistrar.image.pullPolicy`                                  | csi-node-driver-registrar image pull policy                                                                                                                                        | `IfNotPresent`    |
| `nodeDriverRegistrar.image.pullSecrets`                                 | csi-node-driver-registrar image pull secrets                                                                                                                                       | `[]`              |
| `nodeDriverRegistrar.logLevel`                                          | Log level of csi-node-driver-registrar. The higher the number, the more details                                                                                                    | `2`               |
| `nodeDriverRegistrar.extraArgs`                                         | Additional arguments for csi-node-driver-registrar, one per item. Evaluated as a template                                                                                          | `[]`              |
| `nodeDriverRegistrar.containerPorts.health`                             | Health probe container port of csi-node-driver-registrar                                                                                                                           | `9809`            |
| `nodeDriverRegistrar.containerSecurityContext.enabled`                  | Enable Security Context of the csi-node-driver-registrar containers                                                                                                                | `true`            |
| `nodeDriverRegistrar.containerSecurityContext.seLinuxOptions`           | Set SELinux options in the container                                                                                                                                               | `{}`              |
| `nodeDriverRegistrar.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                                     | `0`               |
| `nodeDriverRegistrar.containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                                  | `false`           |
| `nodeDriverRegistrar.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                                    | `false`           |
| `nodeDriverRegistrar.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                                        | `true`            |
| `nodeDriverRegistrar.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                                      | `false`           |
| `nodeDriverRegistrar.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                 | `["ALL"]`         |
| `nodeDriverRegistrar.containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                               | `RuntimeDefault`  |
| `nodeDriverRegistrar.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if nodeDriverRegistrar.resources is set | `nano`            |
| `nodeDriverRegistrar.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                  | `{}`              |
| `csiLivenessProbe.image.registry`                                       | livenessprobe image registry                                                                                                                                                       | `REGISTRY_NAME`   |
| `csiLivenessProbe.image.repository`                                     | livenessprobe image repository                                                                                                                                                     | `REPOSITORY_NAME` |
| `csiLivenessProbe.image.tag`                                            | livenessprobe image tag (immutable tags are recommended)                                                                                                                           | `v2.20.1`         |
| `csiLivenessProbe.image.digest`                                         | livenessprobe image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                      | `""`              |
| `csiLivenessProbe.image.pullPolicy`                                     | livenessprobe image pull policy                                                                                                                                                    | `IfNotPresent`    |
| `csiLivenessProbe.image.pullSecrets`                                    | livenessprobe image pull secrets                                                                                                                                                   | `[]`              |
| `csiLivenessProbe.logLevel`                                             | Log level of livenessprobe. The higher the number, the more details                                                                                                                | `2`               |
| `csiLivenessProbe.extraArgs`                                            | Additional arguments for livenessprobe, one per item. Evaluated as a template                                                                                                      | `[]`              |
| `csiLivenessProbe.containerSecurityContext.enabled`                     | Enable Security Context of the livenessprobe containers                                                                                                                            | `true`            |
| `csiLivenessProbe.containerSecurityContext.seLinuxOptions`              | Set SELinux options in the container                                                                                                                                               | `{}`              |
| `csiLivenessProbe.containerSecurityContext.runAsUser`                   | Set the container's Security Context runAsUser                                                                                                                                     | `0`               |
| `csiLivenessProbe.containerSecurityContext.runAsNonRoot`                | Set the container's Security Context runAsNonRoot                                                                                                                                  | `false`           |
| `csiLivenessProbe.containerSecurityContext.privileged`                  | Set the container's Security Context privileged                                                                                                                                    | `false`           |
| `csiLivenessProbe.containerSecurityContext.readOnlyRootFilesystem`      | Set the container's Security Context readOnlyRootFilesystem                                                                                                                        | `true`            |
| `csiLivenessProbe.containerSecurityContext.allowPrivilegeEscalation`    | Set the container's Security Context allowPrivilegeEscalation                                                                                                                      | `false`           |
| `csiLivenessProbe.containerSecurityContext.capabilities.drop`           | List of capabilities to be dropped                                                                                                                                                 | `["ALL"]`         |
| `csiLivenessProbe.containerSecurityContext.seccompProfile.type`         | Set the container's Security Context seccomp profile                                                                                                                               | `RuntimeDefault`  |
| `csiLivenessProbe.resourcesPreset`                                      | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if csiLivenessProbe.resources is set    | `nano`            |
| `csiLivenessProbe.resources`                                            | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                  | `{}`              |

### Volume parameters

| Name               | Description                                                                                                                                         | Value   |
| ------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `snapshot.enabled` | Support volume snapshots. The snapshot CRDs and the snapshot controller have to be installed in the cluster. Not supported with `mountMode=process` | `false` |
| `storageClasses`   | StorageClasses to create, with the Secret of their JuiceFS file system                                                                              | `[]`    |

### Metrics parameters

| Name                                       | Description                                                                           | Value   |
| ------------------------------------------ | ------------------------------------------------------------------------------------- | ------- |
| `metrics.enabled`                          | Create the services for the Prometheus metrics of the controller and the node plugin  | `false` |
| `metrics.service.ports.metrics`            | Metrics service port                                                                  | `9567`  |
| `metrics.service.annotations`              | Annotations for the metrics services                                                  | `{}`    |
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

| 现象 | 处理 |
| --- | --- |
| PVC 一直 `Pending` | 看控制器的日志，检查元数据引擎和对象存储能否访问 |
| 应用 Pod 一直 `ContainerCreating` | 看挂载 Pod 的状态和日志，常见原因是资源不足，或客户端镜像不支持卷使用的存储 |
| `Transport endpoint is not connected` | 应用没有设置 `mountPropagation`，重启应用 Pod |
| 扩容失败，提示 `Nil secrets` | 卷是用 1.x 创建的，见[下文](#to-200) |

```console
kubectl logs --namespace juicefs --selector app.kubernetes.io/component=controller --container juicefs-plugin
kubectl logs --namespace juicefs --selector app.kubernetes.io/component=node --container juicefs-plugin
kubectl get pods --namespace juicefs --selector app.kubernetes.io/name=juicefs-mount
```

需要更多日志时设置 `controller.debug` 或 `node.debug`。

## Upgrading

### To 2.0.0

参数按 Bitnami 的惯例调整，**旧的名字不再生效，也不会报错**，升级前请修改 values：

| 1.x | 2.0.0 |
| --- | --- |
| `defaultMountImage.ce` | `mountPod.image` 下的 `registry`、`repository`、`tag` 和 `digest` |
| `defaultMountImage.ee` | `mountPod.enterpriseImage`，同上 |
| `node.mountPodNonPreempting` | `mountPod.priorityClass.create` |
| `node.ifPollingKubelet` | `node.pollKubelet` |
| `node.driverRegistrarLogLevel` | `nodeDriverRegistrar.logLevel` |
| `node.sidecarPrivileged` | 见 [Kubernetes distributions](#kubernetes-distributions) |
| `sidecars.livenessProbeImage` | `csiLivenessProbe.image` |
| `sidecars.nodeDriverRegistrarImage` | `nodeDriverRegistrar.image` |
| `sidecars.csiProvisionerImage` | `csiProvisioner.image` |
| `sidecars.csiResizerImage` | `csiResizer.image` |
| `sidecars.csiSnapshotterImage` | `csiSnapshotter.image` |
| `controller.replicas` | `controller.replicaCount` |
| `controller.metricsPort` | `controller.containerPorts.metrics` 和 `node.containerPorts.metrics` |
| `controller.service.port` | `controller.service.ports.health` |
| `controller.service.type` | 已删除，固定为无头服务 |
| `controller.leaderElection.leaderElectionNamespace` | `controller.leaderElection.namespace` |
| `serviceAccount.controller`、`serviceAccount.node` | `controller.serviceAccount`、`node.serviceAccount` |
| `rbac.create` | `controller.rbac.create` 和 `node.rbac.create` |
| `hostAliases` | `controller.hostAliases` 和 `node.hostAliases` |
| `clusterDomain` | 已删除 |

升级步骤：

1. 删除 chart 创建的 StorageClass。2.0.0 增加了扩容需要的参数，而 Kubernetes 不允许修改它们，不删除会升级失败。已有的卷不受影响，但在升级完成前不能创建新的卷：

    ```console
    kubectl delete storageclass NAME
    ```

2. 升级 chart。使用中的卷不会中断，挂载 Pod 也不会重建。

3. 1.x 创建的卷不能扩容。需要扩容时，给它的 PV 加上 Secret：

    ```console
    kubectl patch pv PV_NAME --patch '{"spec":{"csi":{"controllerExpandSecretRef":{"name":"STORAGECLASS_NAME-secret","namespace":"juicefs"}}}}'
    ```

其他变化：

- **客户端镜像**：原来没有设置 `defaultMountImage.ce` 时，默认版本随驱动升级到 JuiceFS 1.4.2，只影响新创建的挂载 Pod。
- **指标**：1.x 的控制器 Service 上的指标端口已删除，改用 `metrics.enabled=true`。
- **选主**：`controller.leaderElection.enabled=false` 时，`controller.replicaCount` 只能是 1。
- **ClusterRole**：改名为 `<fullname>-<namespace>-controller` 和 `<fullname>-<namespace>-node`，自己创建的绑定需要更新。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
