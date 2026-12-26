<!--- app-name: Ceph Consumer -->

# Ceph Consumer packaged by Broadcom

让一个 Kubernetes 集群使用另一个集群里由 Rook 管理的 Ceph，并自动同步 Monitor（下称 Mon）地址、CSI 凭据和 StorageClass。

[Overview of Rook](https://rook.io)

## TL;DR

```console
helm install ceph-consumer oci://REGISTRY_NAME/REPOSITORY_NAME/ceph-consumer --namespace rook-ceph --set-file provider.kubeconfig=provider-kubeconfig.yaml
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

下文把运行 Ceph 的集群叫**源集群**，使用 Ceph 的集群叫**用户集群**。chart 安装在用户集群，用一个 CronJob 定时从源集群读取：

| 内容 | 写入用户集群的对象 |
| --- | --- |
| Mon 地址 | ConfigMap `rook-ceph-mon-endpoints` |
| Ceph 集群 ID 和健康检查用户 | Secret `rook-ceph-mon` |
| CSI 凭据 | Secret `rook-csi-rbd-node`、`rook-csi-rbd-provisioner`、`rook-csi-cephfs-node`、`rook-csi-cephfs-provisioner` |
| RBD 和 CephFS 的 StorageClass | 同名的 StorageClass |

- 只有内容变化时才会写入。
- **读取源集群失败时，不会删除或修改任何对象**，下一次再重试。
- Ceph 的管理员密钥不会复制到用户集群。

## Prerequisites

- Kubernetes 1.25+
- Helm 3.8.0+
- 源集群：由 Rook 管理的 Ceph，每个命名空间一个 CephCluster
- 用户集群：已安装 Rook 的 CRD、operator 和 CSI，见 [Rook 的文档](https://rook.io/docs/rook/latest-release/CRDs/Cluster/external-cluster/external-cluster/)
- 用户集群的 Pod 能访问源集群的 API server，节点能访问所有的 Mon、OSD、MGR 和 MDS

## Installing the Chart

1. 在**源集群**创建只读账号和 Ceph 的健康检查用户。命名空间不是 `rook-ceph` 时，先修改文件：

    ```console
    kubectl apply --filename examples/provider.yaml
    ```

    文件在 chart 的 [examples](examples/provider.yaml) 目录里，也可以用 `helm pull --untar` 下载。

2. 仍在**源集群**，生成这个账号的 kubeconfig。`SERVER` 是用户集群能访问的 API server 地址：

    ```console
    SERVER=https://192.0.2.1:6443
    kubectl get secret ceph-consumer-reader-token --namespace rook-ceph --output go-template='{{index .data "ca.crt" | base64decode}}' > ca.crt
    TOKEN=$(kubectl get secret ceph-consumer-reader-token --namespace rook-ceph --output go-template='{{.data.token | base64decode}}')
    kubectl config set-cluster provider --kubeconfig provider-kubeconfig.yaml --server "$SERVER" --certificate-authority ca.crt --embed-certs
    kubectl config set-credentials ceph-consumer --kubeconfig provider-kubeconfig.yaml --token "$TOKEN"
    kubectl config set-context provider --kubeconfig provider-kubeconfig.yaml --cluster provider --user ceph-consumer
    kubectl config use-context provider --kubeconfig provider-kubeconfig.yaml
    ```

3. 在**用户集群**，把 kubeconfig 存入 Secret，再安装 chart。命名空间要与下一步的 CephCluster 相同：

    ```console
    kubectl create secret generic ceph-provider --namespace rook-ceph --from-file kubeconfig=provider-kubeconfig.yaml
    helm install ceph-consumer oci://REGISTRY_NAME/REPOSITORY_NAME/ceph-consumer --namespace rook-ceph --set provider.existingSecret=ceph-provider
    ```

    完成后删除本地的 `provider-kubeconfig.yaml` 和 `ca.crt`。

4. 在**用户集群**创建外部模式的 CephCluster：

    ```yaml
    apiVersion: ceph.rook.io/v1
    kind: CephCluster
    metadata:
      name: rook-ceph-external
      namespace: rook-ceph
    spec:
      external:
        enable: true
      crashCollector:
        disable: true
      # Only when the monitors of the provider cluster require msgr2
      network:
        connections:
          requireMsgr2: true
      csi:
        cephfs:
          kernelMountOptions: ms_mode=prefer-crc
    ```

    源集群的 CephCluster 设置了 `requireMsgr2: true` 时，**后两项必须都写**，否则 RBD 能用，CephFS 却会挂载失败。

5. 确认 Rook 已经连上 Ceph：`PHASE` 是 `Connected`，并且 `HEALTH` 和 `FSID` 都有值：

    ```console
    kubectl get cephcluster --namespace rook-ceph
    ```

    **只看同步任务成功是不够的。** Mon 的新地址由 Rook 转交给 CSI，Rook 连不上 Ceph 时，CSI 会一直使用旧地址。

## Uninstalling the Chart

```console
helm uninstall ceph-consumer --namespace rook-ceph
```

已同步的 StorageClass、Secret 和 ConfigMap 会保留，已有的卷可以继续使用，只是不再更新。确定不再使用 Ceph 时，再删除 StorageClass：

```console
kubectl delete storageclass --selector ceph-consumer.rook.io/managed=true
```

最后在源集群撤销访问：

```console
kubectl delete secret ceph-consumer-reader-token --namespace rook-ceph
```

## Configuration and installation details

### Permissions

- 源集群的账号只能读取需要的几个对象。**不要让它读取 `rook-ceph-mon` 或 `rook-ceph-admin-keyring`**，里面有 Ceph 的管理员密钥。
- `healthchecker` 只能查看 Ceph 的状态。`provider.healthcheckerSecret` 指向管理员用户时，同步会报错并停止。
- **所有用户集群共用源集群的 CSI 凭据**，能读写用于 RBD 和 CephFS 的所有存储池，请只交给可信的集群。
- 每个用户集群最好使用单独的账号，这样可以分别撤销。复制 `examples/provider.yaml`，修改 ServiceAccount、Secret、Role 和绑定的名字即可，`healthchecker` 可以共用。

### StorageClasses

StorageClass 按原样复制，只把 CSI 驱动的名字、`clusterID` 和 Secret 的命名空间换成用户集群的。

- **排除某一个**：在源集群给它加标签，或者用 `storageClassSync.excludePatterns` 按名字排除。**已经同步过的会从用户集群删除**，已有的卷不受影响：

    ```console
    kubectl label storageclass NAME ceph-consumer.rook.io/exclude=true
    ```

- **默认的 StorageClass** 与源集群相同，用 `storageClassSync.defaultStorageClass` 可以指定另一个。不要手动修改同步过来的 StorageClass，下次同步会改回去。
- **用户集群里已有同名的**，会跳过并记录警告，不会覆盖。
- **使用 RADOS namespace 或 subvolume group 的**，会跳过。它们的 `clusterID` 在用户集群里不存在。
- **源集群修改了参数时**，同步会报错并保留旧的，因为 Kubernetes 不允许修改。在用户集群删除它，下次同步会按新的参数重建。

用户集群的 Rook operator 与 release 不在同一个命名空间时，设置 `storageClassSync.driverNamePrefix`，值是 operator 的命名空间。

### Key types

Ceph 20.2.5 起，新的密钥默认使用 `aes256k` 类型，较旧的软件读不了：

- **`healthchecker` 用户**：用户集群的 Rook 自带的 Ceph 太旧时，会显示 `HEALTH_ERR` 和 `Malformed input`，例如 Rook 1.20.3。`examples/provider.yaml` 因此指定了 `aes`。只对新建的用户有效，已有的用户要删除后重新创建。
- **CSI 用户**：节点的 Linux 内核不支持 `aes256k` 时无法挂载。可以在源集群的 CephCluster 里设置 `spec.security.cephx.csi.keyType: aes`。

源集群的 Ceph 会因此提示 `AUTH_INSECURE_CLIENT_KEY_TYPE`。用户集群都升级后，再改用 `aes256k`。

### Image versions

默认的 `alpine-latest` 会随构建更新。生产环境建议用 `image.digest` 固定版本，否则各个节点上的版本可能不同。

### Resource requests and limits

`resourcesPreset` 只适合测试，生产环境请设置 `resources`。同步主要消耗 CPU，限制到 150m 时，一次同步要 20 秒以上。

### Network policies

`networkPolicy.allowExternalEgress=false` 时，只允许访问 DNS 和 `networkPolicy.kubeAPIServerPorts` 里的端口。源集群的 API server 使用其他端口时，要加进去。

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                     | Description                                                                                  | Value          |
| ------------------------ | -------------------------------------------------------------------------------------------- | -------------- |
| `nameOverride`           | String to partially override common.names.fullname template (will maintain the release name) | `""`           |
| `namespaceOverride`      | String to fully override common.names.namespace                                              | `""`           |
| `fullnameOverride`       | String to fully override common.names.fullname template                                      | `""`           |
| `commonLabels`           | Labels to add to all deployed objects                                                        | `{}`           |
| `commonAnnotations`      | Annotations to add to all deployed objects                                                   | `{}`           |
| `extraDeploy`            | Array of extra objects to deploy with the release                                            | `[]`           |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                         | `""`           |
| `diagnosticMode.enabled` | Enable diagnostic mode (the command of the synchronization container will be overridden)     | `false`        |
| `diagnosticMode.command` | Command to override the synchronization container                                            | `["sleep"]`    |
| `diagnosticMode.args`    | Args to override the synchronization container                                               | `["infinity"]` |

### Provider parameters

| Name                           | Description                                                                                                                                     | Value                            |
| ------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------- |
| `provider.kubeconfig`          | kubeconfig of an account that can read the connection data, as plain text. See the README                                                       | `""`                             |
| `provider.existingSecret`      | Name of an existing Secret with the kubeconfig. `provider.kubeconfig` is ignored if set                                                         | `""`                             |
| `provider.existingSecretKey`   | Key of the kubeconfig in the Secret                                                                                                             | `kubeconfig`                     |
| `provider.namespace`           | Namespace of the CephCluster in the provider cluster                                                                                            | `rook-ceph`                      |
| `provider.healthcheckerSecret` | Name of the Secret in the provider cluster with the Ceph user that Rook uses to check the health of Ceph. The administrator of Ceph is rejected | `rook-ceph-client-healthchecker` |

### StorageClass parameters

| Name                                   | Description                                                                                                                                     | Value                           |
| -------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------- |
| `storageClassSync.enabled`             | Create the StorageClasses of the provider cluster in this cluster                                                                               | `true`                          |
| `storageClassSync.driverNamePrefix`    | Prefix of the names of the CSI drivers in this cluster. Rook uses the namespace of its operator, which defaults to the namespace of the release | `""`                            |
| `storageClassSync.defaultStorageClass` | Name of the default StorageClass. The same as in the provider cluster when empty                                                                | `""`                            |
| `storageClassSync.rbd.enabled`         | Synchronize the StorageClasses of RBD                                                                                                           | `true`                          |
| `storageClassSync.cephfs.enabled`      | Synchronize the StorageClasses of CephFS                                                                                                        | `true`                          |
| `storageClassSync.excludeLabel`        | Label that excludes a StorageClass in the provider cluster when its value is `true`                                                             | `ceph-consumer.rook.io/exclude` |
| `storageClassSync.excludePatterns`     | Regular expressions of names to exclude. They match from the start of the name                                                                  | `[]`                            |
| `storageClassSync.includePatterns`     | Regular expressions of names to synchronize. All of them when empty                                                                             | `[]`                            |

### Synchronization parameters

| Name                                                | Description                                                                                                                                                                                                       | Value                    |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------ |
| `image.registry`                                    | ceph-consumer image registry                                                                                                                                                                                      | `ghcr.io`                |
| `image.repository`                                  | ceph-consumer image repository                                                                                                                                                                                    | `fivetime/ceph-consumer` |
| `image.digest`                                      | ceph-consumer image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                     | `""`                     |
| `image.pullPolicy`                                  | ceph-consumer image pull policy                                                                                                                                                                                   | `IfNotPresent`           |
| `image.pullSecrets`                                 | ceph-consumer image pull secrets                                                                                                                                                                                  | `[]`                     |
| `logLevel`                                          | Log level. Allowed values: `DEBUG`, `INFO`, `WARNING`, `ERROR`                                                                                                                                                    | `INFO`                   |
| `cronjob.schedule`                                  | Schedule of the synchronization                                                                                                                                                                                   | `* * * * *`              |
| `cronjob.suspend`                                   | Stop the synchronization. What it has created stays                                                                                                                                                               | `false`                  |
| `cronjob.startingDeadlineSeconds`                   | Seconds a job may start late before it is skipped                                                                                                                                                                 | `60`                     |
| `cronjob.activeDeadlineSeconds`                     | Seconds a job may run                                                                                                                                                                                             | `300`                    |
| `cronjob.successfulJobsHistoryLimit`                | Number of successful jobs to keep                                                                                                                                                                                 | `3`                      |
| `cronjob.failedJobsHistoryLimit`                    | Number of failed jobs to keep                                                                                                                                                                                     | `3`                      |
| `cronjob.ttlSecondsAfterFinished`                   | Seconds to keep a finished job. Jobs are kept when empty, up to the history limits                                                                                                                                | `""`                     |
| `cronjob.backoffLimit`                              | Number of retries before a job counts as failed. The next job tries again anyway                                                                                                                                  | `0`                      |
| `cronjob.restartPolicy`                             | Restart policy of the pods. Allowed values: `OnFailure`, `Never`                                                                                                                                                  | `Never`                  |
| `command`                                           | Override default container command (useful when using custom images)                                                                                                                                              | `[]`                     |
| `args`                                              | Override default container args (useful when using custom images)                                                                                                                                                 | `[]`                     |
| `podSecurityContext.enabled`                        | Enable security context for the synchronization pods                                                                                                                                                              | `true`                   |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                | `Always`                 |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                    | `[]`                     |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                       | `[]`                     |
| `podSecurityContext.fsGroup`                        | Group ID for the volumes of the pod                                                                                                                                                                               | `65532`                  |
| `podSecurityContext.seccompProfile.type`            | Set the pod's Security Context seccomp profile                                                                                                                                                                    | `RuntimeDefault`         |
| `containerSecurityContext.enabled`                  | Enable security context for the synchronization container                                                                                                                                                         | `true`                   |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                  | `{}`                     |
| `containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                                                                    | `65532`                  |
| `containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                                                                   | `65532`                  |
| `containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                                                                 | `true`                   |
| `containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                                                                   | `false`                  |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                                                                       | `true`                   |
| `containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                                                                     | `false`                  |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                | `["ALL"]`                |
| `containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                                                              | `RuntimeDefault`         |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production). | `small`                  |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                 | `{}`                     |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                                                                | `true`                   |
| `hostAliases`                                       | Host aliases for the synchronization pods                                                                                                                                                                         | `[]`                     |
| `podLabels`                                         | Extra labels for the synchronization pods                                                                                                                                                                         | `{}`                     |
| `podAnnotations`                                    | Annotations for the synchronization pods                                                                                                                                                                          | `{}`                     |
| `affinity`                                          | Affinity for the synchronization pods                                                                                                                                                                             | `{}`                     |
| `nodeSelector`                                      | Node labels for the synchronization pods                                                                                                                                                                          | `{}`                     |
| `tolerations`                                       | Tolerations for the synchronization pods                                                                                                                                                                          | `[]`                     |
| `topologySpreadConstraints`                         | Topology Spread Constraints for the synchronization pods                                                                                                                                                          | `[]`                     |
| `priorityClassName`                                 | Priority class of the synchronization pods                                                                                                                                                                        | `""`                     |
| `schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                                                                    | `""`                     |
| `terminationGracePeriodSeconds`                     | Seconds the synchronization pods get to stop                                                                                                                                                                      | `""`                     |
| `extraEnvVars`                                      | Array with extra environment variables to add to the synchronization container                                                                                                                                    | `[]`                     |
| `extraEnvVarsCM`                                    | Name of existing ConfigMap containing extra env vars for the synchronization container                                                                                                                            | `""`                     |
| `extraEnvVarsSecret`                                | Name of existing Secret containing extra env vars for the synchronization container                                                                                                                               | `""`                     |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the synchronization pods                                                                                                                                  | `[]`                     |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the synchronization container                                                                                                                        | `[]`                     |
| `initContainers`                                    | Add additional init containers to the synchronization pods                                                                                                                                                        | `[]`                     |

### Other parameters

| Name                                          | Description                                                                                                                             | Value   |
| --------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `networkPolicy.enabled`                       | Specifies whether a NetworkPolicy should be created                                                                                     | `true`  |
| `networkPolicy.allowExternalEgress`           | Allow the pods to access any range of port and all destinations                                                                         | `true`  |
| `networkPolicy.kubeAPIServerPorts`            | List of possible endpoints to kube-apiserver, in this and in the provider cluster (limit to your cluster settings to increase security) | `[]`    |
| `networkPolicy.extraIngress`                  | Add extra ingress rules to the NetworkPolicy                                                                                            | `[]`    |
| `networkPolicy.extraEgress`                   | Add extra egress rules to the NetworkPolicy (ignored if allowExternalEgress=true)                                                       | `[]`    |
| `serviceAccount.create`                       | Enable creation of ServiceAccount for the synchronization pods                                                                          | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use. If not set and create is true, a name is generated using the common.names.fullname template      | `""`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created                                                                  | `false` |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                                                                                    | `{}`    |
| `rbac.create`                                 | Create the Role, the ClusterRole and their bindings                                                                                     | `true`  |

## Troubleshooting

用下面的命令立即同步一次，并查看日志。设置 `logLevel=DEBUG` 可以看到更多内容：

```console
kubectl create job ceph-consumer-manual --from cronjob/ceph-consumer --namespace rook-ceph
kubectl logs job/ceph-consumer-manual --namespace rook-ceph --follow
```

| 现象 | 原因和处理 |
| --- | --- |
| `Secret rook-ceph-client-healthchecker is missing` | 源集群没有创建 `healthchecker` 用户，见安装的第 1 步 |
| `is forbidden` | 源集群的账号权限不够，重新应用 `examples/provider.yaml` |
| `belongs to another Ceph cluster` | 这个命名空间里已有另一套 Ceph，请检查是否装错了集群 |
| CephCluster 停在 `Progressing`，提示 `client.ceph-exporter` | Rook 使用的是管理员用户，并且读不了它的密钥。升级到 1.0.0 |
| CephCluster 显示 `HEALTH_ERR` 和 `Malformed input` | 见 [Key types](#key-types) |
| CephFS 挂载失败，提示 `no mds (Metadata Server) is up` | CephCluster 缺少 msgr2 的两项设置，见安装的第 4 步 |

Find more information about how to deal with common errors related to Bitnami's Helm charts in [this troubleshooting guide](https://docs.bitnami.com/general/how-to/troubleshoot-helm-chart-issues).

## Upgrading

### To 1.0.0

参数按 Bitnami 的惯例调整，**不再支持旧的名字**：

| 0.x | 1.0.0 |
| --- | --- |
| `provider.kubeconfigSecret` | `provider.existingSecret` |
| `provider.kubeconfigSecretKey`，默认 `config` | `provider.existingSecretKey`，默认 `kubeconfig` |
| `controller.image`、`controller.resources` 等 | 移到顶层：`image`、`resources` 等 |
| `controller.schedule` 等 | `cronjob.schedule` 等 |
| `controller.enabled` | `cronjob.suspend`，含义相反 |
| `storageClassSync.filter.*` | `storageClassSync.*` |
| `logging.level` | `logLevel` |
| `consumer.*`、`csiUsers.*`、`provider.monServiceName` | 删除，原来就不起作用 |

**0.x 会把 Ceph 的管理员密钥复制到用户集群，并且可能误删 StorageClass**，请尽快升级：

1. 在源集群应用新的 `examples/provider.yaml`。它会创建 `healthchecker` 用户，并收回读取管理员密钥的权限。原来的 kubeconfig 可以继续使用。0.x 从这时起同步会失败，已有的对象不受影响。

2. 修改 values，然后升级 chart。`image.tag` 是 `alpine-latest` 时，节点上可能还是旧的镜像，请用 `image.digest` 指定新的：

    ```console
    helm upgrade ceph-consumer oci://REGISTRY_NAME/REPOSITORY_NAME/ceph-consumer --namespace rook-ceph --reset-values --values values.yaml
    ```

3. 等待一次同步完成，确认用户已经变成 `client.healthchecker`：

    ```console
    kubectl get secret rook-ceph-mon --namespace rook-ceph --output go-template='{{index .data "ceph-username" | base64decode}}'
    ```

    管理员密钥这时已从 Secret 和它的注解里清除。

4. 按[安装](#installing-the-chart)的第 4、5 步检查 CephCluster。Rook 会在下次重试时使用新的用户，最多要等十几分钟，重启 operator 可以立即生效。

用户集群的管理员可能已经保存过旧的密钥。不完全信任这个集群时，还应更换 Ceph 的管理员密钥。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
