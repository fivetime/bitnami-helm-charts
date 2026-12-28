<!--- app-name: Userspace CNI -->

# Userspace CNI packaged by Broadcom

Userspace CNI 是 CNI 插件。它用 memif 或 vhost-user 接口，把 DPDK 应用接到节点上的 VPP 或 OVS-DPDK，流量不经过内核网络栈。

[Overview of Userspace CNI](https://github.com/fivetime/userspace-cni)

## TL;DR

```console
helm install userspace-cni oci://REGISTRY_NAME/REPOSITORY_NAME/userspace-cni --namespace kube-system
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

这个 chart 在每个节点上运行一个 Pod，它做三件事：

- 把插件 `userspace` 安装到节点的 CNI 目录。
- 为插件生成 kubeconfig，并保持其中的令牌有效。插件用它读取 Pod，并把接口配置写进 Pod 的注解。
- 可选：VPP 重启后，恢复 Pod 的 memif 接口。

它不安装 VPP 或 OVS-DPDK，也不配置 Pod 里的应用。

## Prerequisites

- Kubernetes 1.25+
- Helm 3.8.0+
- [Multus CNI](https://github.com/k8snetworkplumbingwg/multus-cni)。Userspace CNI 只提供附加接口，不能作为集群的主网络
- 使用它的节点上已经运行 VPP 25.10 或 OVS-DPDK 3.x。VPP 的 API 套接字必须是 `/run/vpp/api.sock`，OVS 的数据库套接字必须是 `/var/run/openvswitch/db.sock`
- 命名空间允许使用 `hostPath` 卷

## Installing the Chart

```console
helm install userspace-cni oci://REGISTRY_NAME/REPOSITORY_NAME/userspace-cni --namespace kube-system
kubectl rollout status --namespace kube-system ds/userspace-cni
```

安装后，按 [VPP](#vpp) 或 [OVS-DPDK](#ovs-dpdk) 的示例创建 NetworkAttachmentDefinition。

## Uninstalling the Chart

1. **先删除所有使用这个插件的 Pod。** 卸载后令牌失效，插件找不到 Pod 的接口，无法正常清理。
2. 卸载：

   ```console
   helm uninstall userspace-cni --namespace kube-system
   ```

3. 节点上的文件不会自动删除。在每个节点上执行：

   ```console
   rm -f /opt/cni/bin/userspace
   rm -rf /etc/cni/net.d/userspace.d
   ```

## Configuration and installation details

### Resource requests and limits

生产环境请设置 `resources`、`installCNI.resources` 和 `restoreDaemon.resources`。

### Image version

镜像没有版本标签，默认的 `main` 总是最新的构建。生产环境请固定版本，用提交号的前 8 位作为标签，或者设置 `image.digest`：

```yaml
image:
  tag: f628e941
```

### Select nodes

默认在所有 Linux 节点上运行，包括有污点的节点。只有部分节点运行 VPP 或 OVS-DPDK 时，用 `nodeSelector` 选择它们：

```yaml
nodeSelector:
  kubernetes.io/os: linux
  dataplane: vpp
```

### VPP

1. 创建 NetworkAttachmentDefinition。它把 Pod 接到 VPP 的桥接域 4，桥接域不存在时会自动创建：

   ```yaml
   apiVersion: k8s.cni.cncf.io/v1
   kind: NetworkAttachmentDefinition
   metadata:
     name: vpp-net
   spec:
     config: |
       {
         "cniVersion": "1.0.0",
         "type": "userspace",
         "name": "vpp-net",
         "kubeconfig": "/etc/cni/net.d/userspace.d/userspace.kubeconfig",
         "host": {
           "engine": "vpp",
           "iftype": "memif",
           "netType": "bridge",
           "memif": { "role": "master", "mode": "ethernet" },
           "bridge": { "bridgeName": "4" }
         },
         "container": {
           "engine": "vpp",
           "iftype": "memif",
           "netType": "interface",
           "memif": { "role": "slave", "mode": "ethernet" }
         },
         "ipam": {
           "type": "host-local",
           "subnet": "192.0.2.0/24"
         }
       }
   ```

2. 创建 Pod：

   ```yaml
   apiVersion: v1
   kind: Pod
   metadata:
     name: app1
     annotations:
       k8s.v1.cni.cncf.io/networks: vpp-net
   spec:
     containers:
       - name: app
         image: my-dpdk-app
         volumeMounts:
           - name: shared-dir
             mountPath: /var/lib/cni/usrspcni
     volumes:
       - name: shared-dir
         hostPath:
           path: /run/vpp/app1
           type: DirectoryOrCreate
   ```

- **`kubeconfig` 必须填写。** 上游示例里的 `/etc/cni/net.d/multus.d/multus.kubeconfig` 是 Multus 的文件，thick 模式的 Multus 不再生成它。改过 `hostCNINetDir` 或 `kubeconfig` 下的参数时，路径也要跟着改。
- **卷的名字必须是 `shared-dir`**，插件靠它找到存放套接字的目录。每个 Pod 要用自己的目录。
- **IP 地址不会自动配置。** 插件只分配地址，并写进注解 `userspace/configuration-data`，由应用自己设置到接口上。`host-local` 只保证同一节点上的地址不重复。

### OVS-DPDK

NetworkAttachmentDefinition 只有接口部分不同：

```yaml
apiVersion: k8s.cni.cncf.io/v1
kind: NetworkAttachmentDefinition
metadata:
  name: ovs-net
spec:
  config: |
    {
      "cniVersion": "1.0.0",
      "type": "userspace",
      "name": "ovs-net",
      "kubeconfig": "/etc/cni/net.d/userspace.d/userspace.kubeconfig",
      "host": {
        "engine": "ovs-dpdk",
        "iftype": "vhostuser",
        "netType": "bridge",
        "vhost": { "mode": "client" },
        "bridge": { "bridgeName": "br-dpdk" }
      },
      "container": {
        "engine": "ovs-dpdk",
        "iftype": "vhostuser",
        "netType": "interface",
        "vhost": { "mode": "server" }
      },
      "ipam": {
        "type": "host-local",
        "subnet": "192.0.2.0/24"
      }
    }
```

Pod 的写法和 VPP 相同，`shared-dir` 使用 `/run/openvswitch/app1` 这样的目录。DPDK 应用通常还需要大页内存。

更多选项，例如多队列、VLAN 和 OVN 端口，见[上游示例](https://github.com/fivetime/userspace-cni/tree/main/examples)。使用这些示例时，记得改 `kubeconfig` 的路径。

### Restore interfaces after a restart of VPP

VPP 重启后会丢失所有接口，已经在运行的 Pod 会断网。启用恢复守护进程，它会重新创建这些 memif 接口：

```yaml
restoreDaemon:
  enabled: true
```

- **只支持 VPP 的 memif 接口**，不支持 vhost-user。OVS-DPDK 会自己保存端口，不需要它。
- **`shared-dir` 必须在 `/run/vpp` 下**，否则守护进程看不到套接字。
- **它也会删除多余的 memif 接口**：接口的套接字在 `restoreDaemon.socketPrefixes` 的目录下，又没有对应的 Pod 时，几分钟后会被删除。你自己创建的 memif 接口，请把套接字放在其他目录。
- 没有 VPP 的节点不受影响，守护进程会一直等待。

### Metrics

只有恢复守护进程提供指标。使用 Prometheus Operator 时：

```yaml
restoreDaemon:
  enabled: true
  metrics:
    enabled: true
    serviceMonitor:
      enabled: true
    prometheusRule:
      enabled: true
      rules:
        - alert: VPPDisconnected
          expr: userspace_cni_restore_vpp_connected == 0
          for: 5m
          labels:
            severity: critical
          annotations:
            summary: 节点上的 VPP 没有运行
        - alert: MemifRestoreFailed
          expr: increase(userspace_cni_restore_reconcile_errors_total[10m]) > 0
          labels:
            severity: warning
          annotations:
            summary: 恢复 memif 接口失败
```

没有 VPP 的节点也会触发 `VPPDisconnected`，请用 `nodeSelector` 排除它们。

### Network policy

默认允许所有 Pod 访问指标端口。设置 `networkPolicy.allowExternal=false` 后，只有带标签 `<fullname>-client: "true"` 的 Pod，或 `networkPolicy.ingressNSMatchLabels` 选中的命名空间可以访问，请把 Prometheus 所在的命名空间加进去。

插件运行在节点上，不受这个网络策略限制。

## Troubleshooting

在 NetworkAttachmentDefinition 的配置里加上日志，然后在节点上查看：

```json
"logFile": "/var/log/userspace-cni.log",
"logLevel": "debug"
```

- **Pod 停在 `ContainerCreating`，事件里有 `Error pod is set to: nil`**：插件没有读到 Pod。检查 `kubeconfig` 的路径，以及节点上有没有这个文件。
- **Pod 停在 `ContainerCreating`，事件里是其他错误**：常见原因是节点上没有运行 VPP 或 OVS-DPDK，或者 VPP 的版本不对。
- **Pod 启动了，但共享目录里没有套接字**：检查卷的名字是不是 `shared-dir`。
- **chart 的 Pod 没有就绪**：kubeconfig 写入失败，原因在 `userspace-cni` 容器的日志里。

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                     | Description                                                                                   | Value          |
| ------------------------ | --------------------------------------------------------------------------------------------- | -------------- |
| `nameOverride`           | String to partially override userspace-cni.fullname template (will maintain the release name) | `""`           |
| `fullnameOverride`       | String to fully override userspace-cni.fullname template                                      | `""`           |
| `namespaceOverride`      | String to fully override common.names.namespace                                               | `""`           |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                          | `""`           |
| `extraDeploy`            | Extra objects to deploy (value evaluated as a template)                                       | `[]`           |
| `commonLabels`           | Add labels to all the deployed resources                                                      | `{}`           |
| `commonAnnotations`      | Add annotations to all the deployed resources                                                 | `{}`           |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden)       | `false`        |
| `diagnosticMode.command` | Command to override all containers in the DaemonSet                                           | `["sleep"]`    |
| `diagnosticMode.args`    | Args to override all containers in the DaemonSet                                              | `["infinity"]` |

### Userspace CNI parameters

| Name                                                | Description                                                                                                                                                                                                                                  | Value                    |
| --------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------ |
| `image.registry`                                    | Userspace CNI image registry                                                                                                                                                                                                                 | `ghcr.io`                |
| `image.repository`                                  | Userspace CNI image repository                                                                                                                                                                                                               | `fivetime/userspace-cni` |
| `image.digest`                                      | Userspace CNI image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                                | `""`                     |
| `image.pullPolicy`                                  | Userspace CNI image pull policy                                                                                                                                                                                                              | `IfNotPresent`           |
| `image.pullSecrets`                                 | Userspace CNI image pull secrets                                                                                                                                                                                                             | `[]`                     |
| `hostCNIBinDir`                                     | Directory of the CNI plugins on the host                                                                                                                                                                                                     | `/opt/cni/bin`           |
| `hostCNINetDir`                                     | Directory of the CNI configuration on the host                                                                                                                                                                                               | `/etc/cni/net.d`         |
| `CNIMountPath`                                      | Path inside the containers under which the directories of the host are mounted                                                                                                                                                               | `/host`                  |
| `kubeconfig.enabled`                                | Write a kubeconfig for the plugin on every node                                                                                                                                                                                              | `true`                   |
| `kubeconfig.subDir`                                 | Directory of the kubeconfig in `hostCNINetDir`                                                                                                                                                                                               | `userspace.d`            |
| `kubeconfig.fileName`                               | File name of the kubeconfig                                                                                                                                                                                                                  | `userspace.kubeconfig`   |
| `kubeconfig.refreshInterval`                        | Seconds between two checks whether the kubeconfig on the node has the current token                                                                                                                                                          | `10`                     |
| `kubeconfig.tokenExpirationSeconds`                 | Lifetime of the token in seconds. It is renewed before it expires. The minimum is 600                                                                                                                                                        | `3600`                   |
| `command`                                           | Override default container command (useful when using custom images)                                                                                                                                                                         | `[]`                     |
| `args`                                              | Override default container args (useful when using custom images)                                                                                                                                                                            | `[]`                     |
| `extraEnvVars`                                      | Array with extra environment variables to add to the container                                                                                                                                                                               | `[]`                     |
| `extraEnvVarsCM`                                    | Name of existing ConfigMap containing extra env vars for the container                                                                                                                                                                       | `""`                     |
| `extraEnvVarsSecret`                                | Name of existing Secret containing extra env vars for the container                                                                                                                                                                          | `""`                     |
| `readinessProbe.enabled`                            | Enable readinessProbe. It is only used if `kubeconfig.enabled` is true                                                                                                                                                                       | `true`                   |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                                                     | `1`                      |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                                            | `5`                      |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                                           | `5`                      |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                                                         | `3`                      |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                                                         | `1`                      |
| `customLivenessProbe`                               | Custom livenessProbe for the container                                                                                                                                                                                                       | `{}`                     |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                                                         | `{}`                     |
| `customStartupProbe`                                | Custom startupProbe for the container                                                                                                                                                                                                        | `{}`                     |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production).                            | `nano`                   |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                            | `{}`                     |
| `installCNI.resourcesPreset`                        | Set init container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if installCNI.resources is set (installCNI.resources is recommended for production). | `nano`                   |
| `installCNI.resources`                              | Set init container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                       | `{}`                     |
| `podSecurityContext.enabled`                        | Enable the security context of the pods                                                                                                                                                                                                      | `true`                   |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                                           | `Always`                 |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                                               | `[]`                     |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                                                  | `[]`                     |
| `podSecurityContext.fsGroup`                        | Set fsGroup of the pods                                                                                                                                                                                                                      | `0`                      |
| `containerSecurityContext.enabled`                  | Enable the security context of all containers                                                                                                                                                                                                | `true`                   |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in the containers                                                                                                                                                                                                        | `{}`                     |
| `containerSecurityContext.runAsUser`                | Set runAsUser in the containers' security context                                                                                                                                                                                            | `0`                      |
| `containerSecurityContext.runAsGroup`               | Set runAsGroup in the containers' security context                                                                                                                                                                                           | `0`                      |
| `containerSecurityContext.runAsNonRoot`             | Set runAsNonRoot in the containers' security context                                                                                                                                                                                         | `false`                  |
| `containerSecurityContext.privileged`               | Set privileged in the containers' security context                                                                                                                                                                                           | `false`                  |
| `containerSecurityContext.allowPrivilegeEscalation` | Set allowPrivilegeEscalation in the containers' security context                                                                                                                                                                             | `false`                  |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set readOnlyRootFilesystem in the containers' security context                                                                                                                                                                               | `true`                   |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                                           | `["ALL"]`                |
| `containerSecurityContext.seccompProfile.type`      | Set the seccomp profile of the containers                                                                                                                                                                                                    | `RuntimeDefault`         |
| `lifecycleHooks`                                    | Lifecycle hooks for the container to automate configuration before or after startup                                                                                                                                                          | `{}`                     |
| `automountServiceAccountToken`                      | Mount Service Account token in pod. The containers that need the token always get it from a projected volume                                                                                                                                 | `false`                  |
| `podLabels`                                         | Extra labels for the pods                                                                                                                                                                                                                    | `{}`                     |
| `podAnnotations`                                    | Annotations for the pods                                                                                                                                                                                                                     | `{}`                     |
| `updateStrategy.type`                               | DaemonSet strategy type                                                                                                                                                                                                                      | `RollingUpdate`          |
| `updateStrategy.rollingUpdate.maxSurge`             | Number or percentage of nodes that can have an old and a new pod during an update                                                                                                                                                            | `1`                      |
| `updateStrategy.rollingUpdate.maxUnavailable`       | Number or percentage of nodes that can be without a ready pod during an update                                                                                                                                                               | `0`                      |
| `terminationGracePeriodSeconds`                     | Seconds the pods need to terminate gracefully. It must be longer than `kubeconfig.refreshInterval` (calculated if not set)                                                                                                                   | `""`                     |
| `priorityClassName`                                 | Name of the priority class of the pods                                                                                                                                                                                                       | `system-node-critical`   |
| `schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                                                                                               | `""`                     |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                                    | `""`                     |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                                                                                                        | `""`                     |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                                                                                                     | `[]`                     |
| `affinity`                                          | Affinity for pod assignment                                                                                                                                                                                                                  | `{}`                     |
| `nodeSelector`                                      | Node labels for pod assignment                                                                                                                                                                                                               | `{}`                     |
| `tolerations`                                       | Tolerations for pod assignment. By default the pods run on all nodes                                                                                                                                                                         | `[]`                     |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the pods                                                                                                                                                                             | `[]`                     |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the container                                                                                                                                                                   | `[]`                     |
| `initContainers`                                    | Add additional init containers to the pods                                                                                                                                                                                                   | `[]`                     |
| `sidecars`                                          | Add additional sidecar containers to the pods                                                                                                                                                                                                | `[]`                     |

### Restore daemon parameters

| Name                                                     | Description                                                                                                                                                                                                                                        | Value      |
| -------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------- |
| `restoreDaemon.enabled`                                  | Restore the memif interfaces after a restart of VPP                                                                                                                                                                                                | `false`    |
| `restoreDaemon.hostVPPRunDir`                            | Runtime directory of VPP on the host, with the API socket. It is mounted at the same path in the container                                                                                                                                         | `/run/vpp` |
| `restoreDaemon.vppAPISocket`                             | Path of the API socket of VPP (defaults to `api.sock` in `restoreDaemon.hostVPPRunDir`)                                                                                                                                                            | `""`       |
| `restoreDaemon.socketPrefixes`                           | Only manage the memif interfaces whose socket is below one of these directories. All of them must be mounted in the container                                                                                                                      | `[]`       |
| `restoreDaemon.gcGrace`                                  | Delete an interface without a pod after this number of checks, one every 2 minutes. With 0 it is only deleted once its socket is gone                                                                                                              | `2`        |
| `restoreDaemon.logLevel`                                 | Log level: `verbose`, `debug`, `info`, `warning`, `error` or `panic`                                                                                                                                                                               | `info`     |
| `restoreDaemon.containerPorts.metrics`                   | Port for the metrics and the health checks                                                                                                                                                                                                         | `9101`     |
| `restoreDaemon.command`                                  | Override default restore daemon command (useful when using custom images)                                                                                                                                                                          | `[]`       |
| `restoreDaemon.args`                                     | Override default restore daemon args (useful when using custom images)                                                                                                                                                                             | `[]`       |
| `restoreDaemon.extraArgs`                                | Additional command line arguments for the restore daemon                                                                                                                                                                                           | `[]`       |
| `restoreDaemon.extraEnvVars`                             | Array with extra environment variables to add to the restore daemon                                                                                                                                                                                | `[]`       |
| `restoreDaemon.extraEnvVarsCM`                           | Name of existing ConfigMap containing extra env vars for the restore daemon                                                                                                                                                                        | `""`       |
| `restoreDaemon.extraEnvVarsSecret`                       | Name of existing Secret containing extra env vars for the restore daemon                                                                                                                                                                           | `""`       |
| `restoreDaemon.extraVolumeMounts`                        | Optionally specify extra list of additional volumeMounts for the restore daemon                                                                                                                                                                    | `[]`       |
| `restoreDaemon.livenessProbe.enabled`                    | Enable livenessProbe on the restore daemon                                                                                                                                                                                                         | `true`     |
| `restoreDaemon.livenessProbe.initialDelaySeconds`        | Initial delay seconds for livenessProbe                                                                                                                                                                                                            | `5`        |
| `restoreDaemon.livenessProbe.periodSeconds`              | Period seconds for livenessProbe                                                                                                                                                                                                                   | `10`       |
| `restoreDaemon.livenessProbe.timeoutSeconds`             | Timeout seconds for livenessProbe                                                                                                                                                                                                                  | `5`        |
| `restoreDaemon.livenessProbe.failureThreshold`           | Failure threshold for livenessProbe                                                                                                                                                                                                                | `3`        |
| `restoreDaemon.livenessProbe.successThreshold`           | Success threshold for livenessProbe                                                                                                                                                                                                                | `1`        |
| `restoreDaemon.customLivenessProbe`                      | Custom livenessProbe that overrides the default one                                                                                                                                                                                                | `{}`       |
| `restoreDaemon.customReadinessProbe`                     | Custom readinessProbe for the restore daemon                                                                                                                                                                                                       | `{}`       |
| `restoreDaemon.customStartupProbe`                       | Custom startupProbe for the restore daemon                                                                                                                                                                                                         | `{}`       |
| `restoreDaemon.resourcesPreset`                          | Set restore daemon resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if restoreDaemon.resources is set (restoreDaemon.resources is recommended for production). | `nano`     |
| `restoreDaemon.resources`                                | Set restore daemon requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                             | `{}`       |
| `restoreDaemon.metrics.enabled`                          | Create a Service for the metrics of the restore daemon                                                                                                                                                                                             | `false`    |
| `restoreDaemon.metrics.service.ports.metrics`            | Port of the metrics Service                                                                                                                                                                                                                        | `9101`     |
| `restoreDaemon.metrics.service.annotations`              | Annotations for the metrics Service                                                                                                                                                                                                                | `{}`       |
| `restoreDaemon.metrics.serviceMonitor.enabled`           | Create ServiceMonitor Resource for scraping metrics using Prometheus Operator                                                                                                                                                                      | `false`    |
| `restoreDaemon.metrics.serviceMonitor.namespace`         | Namespace for the ServiceMonitor Resource (defaults to the Release Namespace)                                                                                                                                                                      | `""`       |
| `restoreDaemon.metrics.serviceMonitor.interval`          | Interval at which metrics should be scraped.                                                                                                                                                                                                       | `""`       |
| `restoreDaemon.metrics.serviceMonitor.scrapeTimeout`     | Timeout after which the scrape is ended                                                                                                                                                                                                            | `""`       |
| `restoreDaemon.metrics.serviceMonitor.labels`            | Additional labels that can be used so ServiceMonitor will be discovered by Prometheus                                                                                                                                                              | `{}`       |
| `restoreDaemon.metrics.serviceMonitor.annotations`       | Annotations for the ServiceMonitor                                                                                                                                                                                                                 | `{}`       |
| `restoreDaemon.metrics.serviceMonitor.selector`          | Prometheus instance selector labels                                                                                                                                                                                                                | `{}`       |
| `restoreDaemon.metrics.serviceMonitor.jobLabel`          | The name of the label on the target service to use as the job name in prometheus.                                                                                                                                                                  | `""`       |
| `restoreDaemon.metrics.serviceMonitor.honorLabels`       | honorLabels chooses the metric's labels on collisions with target labels                                                                                                                                                                           | `false`    |
| `restoreDaemon.metrics.serviceMonitor.relabelings`       | RelabelConfigs to apply to samples before scraping                                                                                                                                                                                                 | `[]`       |
| `restoreDaemon.metrics.serviceMonitor.metricRelabelings` | MetricRelabelConfigs to apply to samples before ingestion                                                                                                                                                                                          | `[]`       |
| `restoreDaemon.metrics.prometheusRule.enabled`           | Create a PrometheusRule for Prometheus Operator                                                                                                                                                                                                    | `false`    |
| `restoreDaemon.metrics.prometheusRule.namespace`         | Namespace for the PrometheusRule Resource (defaults to the Release Namespace)                                                                                                                                                                      | `""`       |
| `restoreDaemon.metrics.prometheusRule.labels`            | Additional labels that can be used so PrometheusRule will be discovered by Prometheus                                                                                                                                                              | `{}`       |
| `restoreDaemon.metrics.prometheusRule.rules`             | PrometheusRule rules to configure                                                                                                                                                                                                                  | `[]`       |

### Traffic exposure parameters

| Name                                    | Description                                                                                        | Value  |
| --------------------------------------- | -------------------------------------------------------------------------------------------------- | ------ |
| `networkPolicy.enabled`                 | Specifies whether a NetworkPolicy should be created                                                | `true` |
| `networkPolicy.kubeAPIServerPorts`      | List of possible endpoints to kube-apiserver (limit to your cluster settings to increase security) | `[]`   |
| `networkPolicy.allowExternal`           | Don't require server label for connections                                                         | `true` |
| `networkPolicy.allowExternalEgress`     | Allow the pods to access any range of port and all destinations.                                   | `true` |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                       | `[]`   |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy (ignored if allowExternalEgress=true)                  | `[]`   |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                             | `{}`   |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                         | `{}`   |

### Other parameters

| Name                                          | Description                                                                             | Value   |
| --------------------------------------------- | --------------------------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Enable creation of ServiceAccount                                                       | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use.                                                  | `""`    |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                                    | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created                  | `false` |
| `rbac.create`                                 | Create the ClusterRole and the ClusterRoleBinding for the plugin and the restore daemon | `true`  |
| `rbac.rules`                                  | Custom rules that are added to the ClusterRole                                          | `[]`    |

## Upgrading

### To 2.0.0

这个版本不兼容旧版本。因为节点上的路径没有变，正在运行的接口不受影响，但要先按下表修改参数：

| 旧参数 | 新参数 |
| --- | --- |
| `kubeconfig.hostCNIConfDir` | `hostCNINetDir` |
| `restoreDaemon.hostVppRunDir` | `restoreDaemon.hostVPPRunDir` |
| `restoreDaemon.vppApiSocket` | `restoreDaemon.vppAPISocket` |
| `restoreDaemon.socketPrefix`（逗号分隔） | `restoreDaemon.socketPrefixes`（列表） |
| `restoreDaemon.metricsPort` | `restoreDaemon.containerPorts.metrics` |
| `global.defaultStorageClass`、`global.storageClass`、`hostAliases`、`topologySpreadConstraints`、`podAffinityPreset`、`podAntiAffinityPreset` | 已删除 |

其他变化：

- Pod 不再使用主机网络。以前从节点地址读取指标的，请改用 `restoreDaemon.metrics`。
- `rbac.rules` 里的规则现在是追加，不再替换默认规则。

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
