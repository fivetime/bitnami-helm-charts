<!--- app-name: Ceph Monitors -->

# Ceph Monitors packaged by Broadcom

为已有的 Ceph 集群增加地址固定的 Monitor（下称 Mon）。每个 Mon 有自己的 LoadBalancer 地址，Pod 换节点后地址不变，客户端只要配置这几个地址。Ceph 集群由 Rook 管理，可以在同一个 Kubernetes 集群，也可以在另一个。

[Overview of Ceph](https://ceph.io)

## TL;DR

```console
helm install ceph-mon oci://REGISTRY_NAME/REPOSITORY_NAME/ceph-mon --namespace rook-ceph --values values.yaml
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

Rook 使用主机网络时，它的 Mon 用节点的地址，故障转移后名字和地址都会变，写在客户端配置里的地址会逐渐失效。

这个 chart 的 Mon 对外公布 LoadBalancer 地址，自己监听 Pod 地址。客户端用其中任意一个连上后，会自动得到所有 Mon 的地址：

```ini
[global]
mon_host = v2:192.0.2.21:3300,v2:192.0.2.22:3300
```

| 资源 | 数量 | 作用 |
| --- | --- | --- |
| StatefulSet | 一个，每个 Mon 一个 Pod | 运行 Mon，更新时逐个重启 |
| Service | 每个 Mon 一个，类型为 LoadBalancer | 提供固定地址 |
| Headless Service | 一个 | StatefulSet 需要，客户端不使用 |
| PodDisruptionBudget | 一个 | 维护节点时，每次只允许停一个 Mon |

不要给 Rook 自己的 Mon 加 LoadBalancer。msgr2 协议要求客户端使用 Mon 公布的地址，否则会拒绝连接。

## Prerequisites

- Kubernetes 1.25+
- Helm 3.8.0+
- Rook 1.17+ 管理的 Ceph 集群，且不是 stretch 模式
- 支持 `spec.loadBalancerIP` 的 LoadBalancer，例如 Cilium 或 MetalLB
- `image.tag` 与 Ceph 集群的版本一致
- 各节点的时钟误差小于 50 毫秒

## Installing the Chart

下文假设 release 名为 `ceph-mon`，命名空间和 CephCluster 都是 `rook-ceph`。

1. **先在 Rook 里登记 Mon 的名字**，否则 Rook 会把它们从 Ceph 集群移除。这条命令会替换整个列表，要写上所有外部 Mon：

    ```console
    kubectl patch cephcluster rook-ceph --namespace rook-ceph --type merge --patch '{"spec":{"mon":{"externalMonIDs":["ext1","ext2"]}}}'
    ```

2. 准备 `values.yaml`：

    ```yaml
    mons:
      - name: ext1
        loadBalancerIP: 192.0.2.21
      - name: ext2
        loadBalancerIP: 192.0.2.22
    ```

3. 安装：

    ```console
    helm install ceph-mon oci://REGISTRY_NAME/REPOSITORY_NAME/ceph-mon --namespace rook-ceph --values values.yaml
    ```

4. 确认新的 Mon 已加入仲裁，并且只用它的地址就能连接：

    ```console
    kubectl exec --namespace rook-ceph deploy/rook-ceph-tools -- ceph mon stat
    kubectl exec --namespace rook-ceph deploy/rook-ceph-tools -- ceph -s -m v2:192.0.2.21:3300
    ```

> **每次修改 `externalMonIDs`、增加或移除 Mon，Rook 都可能逐个重启所有 OSD。** 重启可能立即发生，也可能推迟到 Rook 下一次完整检查时，所以请安排在维护时段，并一次改完。

## Uninstalling the Chart

见 [Remove a monitor](#remove-a-monitor)。直接卸载时，Ceph 会一直等待这些 Mon，并失去相应的容错能力。

## Configuration and installation details

### Number of monitors

仲裁需要超过半数的 Mon 在线。Rook 的 `mon.count` 加上 `mons` 的数量应为奇数：

| Mon 总数 | 最多可以停几个 |
| --- | --- |
| 3 | 1 |
| 5 | 2 |

默认情况下，同一个 release 的 Mon 不会在同一个节点上，但**可能与 Rook 的 Mon 在同一个节点**，这时停一个节点会少两个 Mon。节点足够时，可以用 `affinity` 避开。它会代替默认的规则，所以两条都要写：

```yaml
affinity:
  podAntiAffinity:
    requiredDuringSchedulingIgnoredDuringExecution:
      - topologyKey: kubernetes.io/hostname
        labelSelector:
          matchLabels:
            app.kubernetes.io/instance: ceph-mon
            app.kubernetes.io/component: mon
      - topologyKey: kubernetes.io/hostname
        labelSelector:
          matchLabels:
            app: rook-ceph-mon
```

### Order of the monitors

`mons` 的顺序决定 Mon 由哪个 Pod 运行：第一个是 `<fullname>-0`，第二个是 `<fullname>-1`，依此类推。**只能在列表末尾增加或移除**，否则同一个 Mon 可能同时运行两份。顺序不对时，`helm upgrade` 会报错；`helm template` 不连接集群，检查不出来。

### Load balancer addresses

`loadBalancerIP` 必须事先确定，不支持自动分配。负载均衡器需要的标签和注解可以写在 `service` 下，对所有 Mon 生效，也可以写在单个 Mon 下：

```yaml
mons:
  - name: ext1
    loadBalancerIP: 192.0.2.21
    service:
      labels: {}
      annotations: {}
```

**Mon 加入 Ceph 集群后，修改 `loadBalancerIP` 不会改变它公布的地址。** 需要换地址时，先移除这个 Mon，再用新的地址重新添加。

端口固定为 3300。Mon 还没有加入仲裁时，Service 也会转发流量，因为其他 Mon 要先能访问它，它才能加入。

### Old clients

`msgr1.enabled=true` 时，Mon 还接受旧协议 msgr1 的连接，端口是 6789。Ceph 集群设置了 `requireMsgr2: true` 时不需要启用。

**只能在安装全新的 Mon 时启用。** 已加入 Ceph 集群的 Mon 启用后，一旦有客户端连接 6789 端口，它就会崩溃重启。需要时另装一个 release，或者先移除 Mon 再重新添加。

### Deploy to another Kubernetes cluster

chart 可以装在另一个 Kubernetes 集群里。下面把运行 Rook 的集群叫 A，安装 chart 的集群叫 B。

**B 里的 Mon 必须少于总数的一半。** 否则 B 停机或两个集群之间断网时，整个 Ceph 都会停止服务。

网络要求：

- B 的 Mon 能访问 A 的所有 Mon
- A 的所有 Ceph 组件和客户端能访问 B 的 LoadBalancer 地址

步骤：

1. 在 A 里登记 Mon 的名字，见 [Installing the Chart](#installing-the-chart) 的第 1 步。

2. 把 Mon 的 keyring 复制到 B。**它包含 Ceph 的管理员密钥**，能访问它的人可以控制整个 Ceph 集群：

    ```console
    kubectl --context A get secret rook-ceph-mons-keyring --namespace rook-ceph --output go-template='{{index .data "keyring" | base64decode}}' > keyring
    kubectl --context B create namespace ceph-mon
    kubectl --context B create secret generic rook-ceph-mons-keyring --namespace ceph-mon --from-file=keyring
    rm keyring
    ```

3. 在 A 里查看集群 ID 和现有的 Mon：

    ```console
    kubectl --context A exec --namespace rook-ceph deploy/rook-ceph-tools -- ceph fsid
    kubectl --context A exec --namespace rook-ceph deploy/rook-ceph-tools -- ceph mon dump
    ```

4. 写进 `values.yaml`，然后安装到 B：

    ```yaml
    mons:
      - name: ext1
        loadBalancerIP: 192.0.2.21
    cluster:
      fsid: FSID
      config:
        monHost: v2:192.0.2.1:3300,v2:192.0.2.2:3300,v2:192.0.2.3:3300
        monInitialMembers: a,b,c
    ```

    ```console
    helm --kube-context B install ceph-mon oci://REGISTRY_NAME/REPOSITORY_NAME/ceph-mon --namespace ceph-mon --values values.yaml
    ```

    `monInitialMembers` 只写 A 里已有的 Mon，不写 `mons` 里的名字，这样新的 Mon 只能加入现有的集群，不会自己组成第二个。

- `monHost` 只在 Mon 没有数据时使用，只要其中有一个地址可用就行。chart 还会自动加上 `mons` 里的所有地址。
- B 已经用 Rook 的外部模式连接这个 Ceph 时，命名空间里会有 `rook-ceph-config`，不需要设置 `cluster.config`。
- 两个集群之间延迟较高时，可以[禁止 B 的 Mon 当选 leader](https://docs.ceph.com/en/latest/rados/operations/change-mon-elections/)。

### Data and node failures

Mon 的数据在节点的 `<persistence.hostPath>/<name>` 目录里。Pod 换到没有数据的节点时，会新建目录，再从其他 Mon 复制数据，不需要人工处理。

- 旧节点上留下的目录可以删除。请先确认这个 Mon 没有在该节点上运行。
- **节点失联时，Kubernetes 不会自动把 Mon 移到其他节点**，以免同一个 Mon 运行两份。确认节点已经关机后，用下面的命令让它迁移，节点恢复后再去掉这个污点：

    ```console
    kubectl taint nodes NODE node.kubernetes.io/out-of-service=nodeshutdown:NoExecute
    ```

- **不要在 `tolerations` 里写不带 `key` 的 `operator: Exists`。** 它容忍所有污点，包括节点失联的污点，Mon 不会迁移，手动删除 Pod 后还可能被调度回故障节点。请只写需要容忍的污点。
- Mon 停止时，只要还有超过半数在线，Ceph 就继续工作，状态显示 `MON_DOWN`。

### Remove a monitor

一次移除一个，移除后确认其他 Mon 都在仲裁里：

1. 从 CephCluster 的 `spec.mon.externalMonIDs` 里删除名字。Rook 会在几分钟内把它移出 Ceph 集群，用 `ceph mon stat` 确认。没有移除时，执行 `ceph mon rm NAME`。
2. 从 `mons` 里删除它，再升级 chart。只能移除列表里的最后一个，见 [Order of the monitors](#order-of-the-monitors)。全部移除时，用 `helm uninstall` 卸载。
3. 删除节点上的 `<persistence.hostPath>/<name>` 目录。**不删除的话，以后用同样的名字添加的 Mon 会拒绝启动。**

跨集群部署时，不再需要后还应删除 B 里的 `rook-ceph-mons-keyring`。

### Network policies

`networkPolicy.enabled` 默认创建策略，只开放 Mon 的端口。

`networkPolicy.allowExternal=false` 时，默认只有同一个 release 的 Mon 和带有标签 `<fullname>-client: "true"` 的 Pod 能连接。Rook 的 Mon、其他 Ceph 组件和集群外的客户端**要用 `networkPolicy.extraIngress` 放行，否则都连不上这些 Mon**。这时 `ceph mon stat` 仍可能显示正常，因为 Mon 能主动连接其他 Mon，请另外用客户端检查。`service.externalTrafficPolicy` 是 `Cluster` 时，看到的来源可能是节点或负载均衡器的地址，也要放行。

`networkPolicy.allowExternalEgress=false` 时，只允许访问 DNS 和 Mon 的端口。

### Resource requests and limits

`resourcesPreset` 只适合测试。生产环境请设置 `resources`，并避免限制 CPU，否则 Mon 可能因为响应太慢而退出仲裁：

```yaml
resources:
  requests:
    cpu: 500m
    memory: 1Gi
  limits:
    memory: 2Gi
```

### Updating the monitors

升级 chart 时会自动逐个重启 Mon，不需要人工操作。Pod 的就绪检查会确认 Mon 已经加入仲裁，持续 `minReadySeconds` 秒后才重启下一个。

- 新的配置有问题时，第一个重启的 Mon 不会就绪，**更新会停住，其他 Mon 继续运行**。改正后再次升级即可，不需要手动删除 Pod。
- 使用 `helm --wait` 或 Flux 时，所有 Mon 都更新并加入仲裁后才会显示成功。
- 一个 Mon 重启时，客户端会使用其他地址，但新建连接可能要等几秒。只有一个 Mon 时，这段时间无法用它的地址建立新连接。
- 需要自己决定重启时间时，设置 `updateStrategy.type=OnDelete`，再逐个删除 Pod。

升级 Ceph 时，先让 Rook 升级它管理的组件，再修改 `image.tag`。

### Diagnostic mode

Mon 无法启动时，设置 `diagnosticMode.enabled=true` 并删除 Pod。新的 Pod 不启动 Mon，也不运行 chart 的初始化容器，可以进入容器检查数据和配置。

### IPv6

`loadBalancerIP` 可以是 IPv6 地址，不要加方括号，同时设置 `service.ipFamilies=[IPv6]`。Ceph 集群本身也要使用 IPv6：Mon 只监听一个地址族，OSD 没有 IPv6 地址时，只有 IPv6 的客户端仍然不能读写数据。

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                     | Description                                                                                                                  | Value          |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------------- | -------------- |
| `nameOverride`           | String to partially override common.names.fullname template (will maintain the release name)                                 | `""`           |
| `namespaceOverride`      | String to fully override common.names.namespace                                                                              | `""`           |
| `fullnameOverride`       | String to fully override common.names.fullname template                                                                      | `""`           |
| `commonLabels`           | Labels to add to all deployed objects                                                                                        | `{}`           |
| `commonAnnotations`      | Annotations to add to all deployed objects                                                                                   | `{}`           |
| `extraDeploy`            | Array of extra objects to deploy with the release                                                                            | `[]`           |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                                                         | `""`           |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes and the init containers of the chart will be disabled and the command will be overridden) | `false`        |
| `diagnosticMode.command` | Command to override the containers of the monitors                                                                           | `["sleep"]`    |
| `diagnosticMode.args`    | Args to override the containers of the monitors                                                                              | `["infinity"]` |

### Ceph cluster parameters

| Name                                                | Description                                                                                                                          | Value                    |
| --------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ | ------------------------ |
| `cluster.fsid`                                      | ID of the Ceph cluster. Read from `cluster.existingFsidSecret` when empty                                                            | `""`                     |
| `cluster.existingFsidSecret`                        | Name of an existing Secret with the ID of the Ceph cluster. Ignored if `cluster.fsid` is set                                         | `rook-ceph-mon`          |
| `cluster.existingFsidSecretKey`                     | Key of the ID in the Secret                                                                                                          | `fsid`                   |
| `cluster.keyring.existingSecret`                    | Name of an existing Secret with the keyring of the monitors                                                                          | `rook-ceph-mons-keyring` |
| `cluster.keyring.existingSecretKey`                 | Key of the keyring in the Secret                                                                                                     | `keyring`                |
| `cluster.config.monHost`                            | Addresses of the existing monitors, e.g. `v2:192.0.2.1:3300,v2:192.0.2.2:3300`. Read from `cluster.config.existingSecret` when empty | `""`                     |
| `cluster.config.monInitialMembers`                  | Names of the existing monitors, separated by commas, without those in `mons`. Required with `cluster.config.monHost`                 | `""`                     |
| `cluster.config.existingSecret`                     | Name of an existing Secret with the addresses and names of the existing monitors. Ignored if `cluster.config.monHost` is set         | `rook-ceph-config`       |
| `cluster.config.existingSecretMonHostKey`           | Key of the addresses in the Secret                                                                                                   | `mon_host`               |
| `cluster.config.existingSecretMonInitialMembersKey` | Key of the names in the Secret                                                                                                       | `mon_initial_members`    |

### Ceph monitor parameters

| Name                                                | Description                                                                                                                                                    | Value                     |
| --------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- |
| `image.registry`                                    | Ceph image registry                                                                                                                                            | `REGISTRY_NAME`           |
| `image.repository`                                  | Ceph image repository                                                                                                                                          | `REPOSITORY_NAME`         |
| `image.tag`                                         | Ceph image tag. It has to be the version of the existing Ceph cluster                                                                                          | `v20.2.5`                 |
| `image.digest`                                      | Ceph image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                           | `""`                      |
| `image.pullPolicy`                                  | Ceph image pull policy                                                                                                                                         | `IfNotPresent`            |
| `image.pullSecrets`                                 | Ceph image pull secrets                                                                                                                                        | `[]`                      |
| `mons`                                              | Monitors to deploy. Each one has a `name`, a `loadBalancerIP` and optionally `service.labels` and `service.annotations`                                        | `[]`                      |
| `replicaCount`                                      | Number of monitors to run, starting with the first one in `mons`. All of them when empty                                                                       | `""`                      |
| `msgr1.enabled`                                     | Accept connections with the old protocol, msgr1, on port 6789. Only for new monitors                                                                           | `false`                   |
| `command`                                           | Override default container command (useful when using custom images)                                                                                           | `[]`                      |
| `args`                                              | Override default container args (useful when using custom images)                                                                                              | `[]`                      |
| `extraArgs`                                         | Additional arguments for ceph-mon, one per item, e.g. `--name=value`. Evaluated as a template                                                                  | `[]`                      |
| `extraEnvVars`                                      | Array of extra environment variables for the monitors                                                                                                          | `[]`                      |
| `extraEnvVarsCM`                                    | Name of an existing ConfigMap with extra environment variables for the monitors                                                                                | `""`                      |
| `extraEnvVarsSecret`                                | Name of an existing Secret with extra environment variables for the monitors                                                                                   | `""`                      |
| `lifecycleHooks`                                    | lifecycleHooks for the containers of the monitors                                                                                                              | `{}`                      |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                             | `false`                   |
| `hostAliases`                                       | Pod host aliases                                                                                                                                               | `[]`                      |
| `podLabels`                                         | Extra labels for the pods                                                                                                                                      | `{}`                      |
| `podAnnotations`                                    | Annotations for the pods                                                                                                                                       | `{}`                      |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: soft, hard                                                                                  | `""`                      |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset between the monitors of the release. Ignored if `affinity` is set. Allowed values: soft, hard                                         | `hard`                    |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: soft, hard                                                                            | `""`                      |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                          | `""`                      |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                       | `[]`                      |
| `affinity`                                          | Affinity for pod assignment. Overrides podAffinityPreset/podAntiAffinityPreset/nodeAffinityPreset                                                              | `{}`                      |
| `nodeSelector`                                      | Node labels for pod assignment                                                                                                                                 | `{}`                      |
| `tolerations`                                       | Tolerations for pod assignment                                                                                                                                 | `[]`                      |
| `topologySpreadConstraints`                         | Topology spread constraints for pod assignment                                                                                                                 | `[]`                      |
| `priorityClassName`                                 | Priority class name of the pods                                                                                                                                | `system-cluster-critical` |
| `runtimeClassName`                                  | Name of the runtime class of the pods                                                                                                                          | `""`                      |
| `schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                 | `""`                      |
| `terminationGracePeriodSeconds`                     | Seconds the pod needs to terminate gracefully                                                                                                                  | `30`                      |
| `updateStrategy.type`                               | Update strategy of the StatefulSet                                                                                                                             | `RollingUpdate`           |
| `podManagementPolicy`                               | Pod management policy of the StatefulSet. It cannot be changed later                                                                                           | `Parallel`                |
| `minReadySeconds`                                   | Seconds a monitor has to be in the quorum before the update continues with the next one                                                                        | `10`                      |
| `podSecurityContext.enabled`                        | Enable Security Context of the pods                                                                                                                            | `true`                    |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                             | `Always`                  |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                 | `[]`                      |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                    | `[]`                      |
| `podSecurityContext.fsGroup`                        | Set the pod's Security Context fsGroup                                                                                                                         | `167`                     |
| `containerSecurityContext.enabled`                  | Enable Security Context of the containers                                                                                                                      | `true`                    |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in the containers                                                                                                                          | `{}`                      |
| `containerSecurityContext.runAsUser`                | Set the containers' Security Context runAsUser                                                                                                                 | `167`                     |
| `containerSecurityContext.runAsGroup`               | Set the containers' Security Context runAsGroup                                                                                                                | `167`                     |
| `containerSecurityContext.runAsNonRoot`             | Set the containers' Security Context runAsNonRoot                                                                                                              | `true`                    |
| `containerSecurityContext.privileged`               | Set the containers' Security Context privileged                                                                                                                | `false`                   |
| `containerSecurityContext.allowPrivilegeEscalation` | Set the containers' Security Context allowPrivilegeEscalation                                                                                                  | `false`                   |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set the containers' Security Context readOnlyRootFilesystem                                                                                                    | `true`                    |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                             | `["ALL"]`                 |
| `containerSecurityContext.seccompProfile.type`      | Set the containers' Security Context seccomp profile                                                                                                           | `RuntimeDefault`          |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if resources is set | `medium`                  |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                              | `{}`                      |
| `livenessProbe.enabled`                             | Enable livenessProbe on the monitors                                                                                                                           | `true`                    |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                        | `0`                       |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                               | `10`                      |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                              | `5`                       |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                            | `6`                       |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                            | `1`                       |
| `readinessProbe.enabled`                            | Enable readinessProbe on the monitors                                                                                                                          | `true`                    |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                       | `0`                       |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                              | `10`                      |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                             | `5`                       |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                           | `3`                       |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                           | `1`                       |
| `startupProbe.enabled`                              | Enable startupProbe on the monitors                                                                                                                            | `true`                    |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                         | `2`                       |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                | `5`                       |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                               | `5`                       |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                             | `120`                     |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                             | `1`                       |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                            | `{}`                      |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                           | `{}`                      |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                             | `{}`                      |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the pods                                                                                               | `[]`                      |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the containers of the monitors                                                                    | `[]`                      |
| `initContainers`                                    | Add additional init containers to the pods                                                                                                                     | `[]`                      |
| `sidecars`                                          | Add additional sidecar containers to the pods                                                                                                                  | `[]`                      |
| `pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                | `true`                    |
| `pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                 | `""`                      |
| `pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `pdb.minAvailable` and `pdb.maxUnavailable` are empty.                 | `""`                      |

### Traffic exposure parameters

| Name                                    | Description                                                                                                                             | Value     |
| --------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | --------- |
| `service.labels`                        | Additional custom labels for the services                                                                                               | `{}`      |
| `service.annotations`                   | Additional custom annotations for the services                                                                                          | `{}`      |
| `service.loadBalancerClass`             | Load balancer class of the services. It cannot be changed later                                                                         | `""`      |
| `service.loadBalancerSourceRanges`      | Addresses that are allowed to connect                                                                                                   | `[]`      |
| `service.allocateLoadBalancerNodePorts` | Whether to allocate node ports for the services                                                                                         | `true`    |
| `service.externalTrafficPolicy`         | External traffic policy of the services                                                                                                 | `Cluster` |
| `service.ipFamilyPolicy`                | IP family policy of the services. The one of Kubernetes when empty                                                                      | `""`      |
| `service.ipFamilies`                    | IP families of the services, e.g. `[IPv6]`. The ones of Kubernetes when empty                                                           | `[]`      |
| `service.headless.annotations`          | Annotations for the headless service                                                                                                    | `{}`      |
| `networkPolicy.enabled`                 | Enable creation of a NetworkPolicy for the monitors                                                                                     | `true`    |
| `networkPolicy.allowExternal`           | The Policy model to apply                                                                                                               | `true`    |
| `networkPolicy.allowExternalEgress`     | Allow the pods to access any range of port and all destinations. When set to false, only DNS and the ports of Ceph monitors are allowed | `true`    |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                                            | `[]`      |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy                                                                                             | `[]`      |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                                  | `{}`      |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                              | `{}`      |

### Persistence parameters

| Name                                                                  | Description                                                                                                                                                                      | Value                         |
| --------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------- |
| `persistence.hostPath`                                                | Directory on the nodes. The data of a monitor is in `<hostPath>/<name>`                                                                                                          | `/var/lib/ceph-mon`           |
| `volumePermissions.enabled`                                           | Enable the init container that creates the data directory for the user of the monitors. Without it, create `<hostPath>/<name>` on the nodes in advance                           | `true`                        |
| `volumePermissions.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). Ignored if volumePermissions.resources is set | `nano`                        |
| `volumePermissions.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                | `{}`                          |
| `volumePermissions.containerSecurityContext.enabled`                  | Enable Security Context of the init container                                                                                                                                    | `true`                        |
| `volumePermissions.containerSecurityContext.seLinuxOptions`           | Set SELinux options in the container                                                                                                                                             | `{}`                          |
| `volumePermissions.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                                   | `0`                           |
| `volumePermissions.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                                  | `false`                       |
| `volumePermissions.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                                    | `false`                       |
| `volumePermissions.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                                      | `true`                        |
| `volumePermissions.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                               | `["ALL"]`                     |
| `volumePermissions.containerSecurityContext.capabilities.add`         | List of capabilities to be added                                                                                                                                                 | `["CHOWN","DAC_READ_SEARCH"]` |
| `volumePermissions.containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                             | `RuntimeDefault`              |

### Other parameters

| Name                                          | Description                                                                 | Value   |
| --------------------------------------------- | --------------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Enable creation of a ServiceAccount for the monitors                        | `true`  |
| `serviceAccount.name`                         | Name of the created ServiceAccount. Generated when empty and create is true | `""`    |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                        | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Auto-mount the ServiceAccount token                                         | `false` |

## Troubleshooting

| 现象 | 原因和处理 |
| --- | --- |
| 新的 Mon 日志里有 `failed to assign global_id` | 加入仲裁时的正常现象，一分钟左右会消失 |
| Mon 加入后很快又被移除 | 名字没有写进 `externalMonIDs` |
| Service 没有地址 | 负载均衡器没有分配 `loadBalancerIP`，检查地址池和 Service 的标签 |
| 客户端用 Pod 地址连接失败 | 只能使用 LoadBalancer 地址 |
| 日志里有 `must have been removed`，Mon 反复重启 | 这个 Mon 已被移出 Ceph 集群。要重新添加时，先删除节点上的数据目录 |
| Pod 在运行但一直没有就绪 | Mon 没有加入仲裁。检查它与其他 Mon 之间的网络，以及它的日志 |
| Pod 一直是 `Pending` | 同一个 release 的 Mon 不能在同一个节点上，节点数不够 |

Find more information about how to deal with common errors related to Bitnami's Helm charts in [this troubleshooting guide](https://docs.bitnami.com/general/how-to/troubleshoot-helm-chart-issues).

## Upgrading

### To 2.0.0

所有 Mon 改由同一个 StatefulSet 运行，升级时自动逐个重启。Mon 的名字、地址和数据都不变，Pod 改名为 `<fullname>-<序号>`。

**不能直接升级**，否则 Helm 会删除旧的 StatefulSet，所有 Mon 同时停止。下面以 `ext1` 和 `ext2` 为例，先迁移 `ext1`，这时 `ext2` 继续运行：

1. 如果设置过 `updateStrategy`，从 values 里删除。

2. 删除旧的 StatefulSet，但保留 Pod：

    ```console
    kubectl delete statefulset ceph-mon-ext1 ceph-mon-ext2 --namespace rook-ceph --cascade=orphan
    ```

3. 修改 `ext2` 旧 Pod 的标签，让新的 Service 能找到它。`ceph-mon-1` 是它迁移后的 Pod 名：

    ```console
    kubectl label pod ceph-mon-ext2-0 --namespace rook-ceph --overwrite statefulset.kubernetes.io/pod-name=ceph-mon-1
    ```

4. 停止 `ext1`，再升级 chart，只运行第一个 Mon：

    ```console
    kubectl delete pod ceph-mon-ext1-0 --namespace rook-ceph
    helm upgrade ceph-mon oci://REGISTRY_NAME/REPOSITORY_NAME/ceph-mon --namespace rook-ceph --values values.yaml --set replicaCount=1 --wait
    ```

5. 确认所有 Mon 都在仲裁里，再停止 `ext2` 的旧 Pod，运行全部 Mon：

    ```console
    kubectl exec --namespace rook-ceph deploy/rook-ceph-tools -- ceph mon stat
    kubectl delete pod ceph-mon-ext2-0 --namespace rook-ceph
    helm upgrade ceph-mon oci://REGISTRY_NAME/REPOSITORY_NAME/ceph-mon --namespace rook-ceph --values values.yaml --wait
    ```

**同一个 Mon 的旧 Pod 停止之前，不要启动新的 Pod。** 从第 2 步到完成，旧 Pod 停止后不会自动恢复，请不要在这期间维护节点。Mon 更多时，每次把 `replicaCount` 加一。

### To 1.0.0

参数按 Bitnami 的惯例调整，**不再支持旧的名字**，升级前请修改 values：

| 0.x | 1.0.0 |
| --- | --- |
| `mons[].vip` | `mons[].loadBalancerIP` |
| `mons[].serviceLabels` | `mons[].service.labels` |
| `mons[].serviceAnnotations` | `mons[].service.annotations` |
| `cluster.keyringSecretName` | `cluster.keyring.existingSecret` |
| `cluster.keyringSecretKey` | `cluster.keyring.existingSecretKey` |
| `cluster.monSecretName` | `cluster.existingFsidSecret` |
| `cluster.configSecretName` | `cluster.config.existingSecret` |
| `cluster.monHostKey` | `cluster.config.existingSecretMonHostKey` |
| `cluster.monInitialMembersKey` | `cluster.config.existingSecretMonInitialMembersKey` |
| `msgr2Only: false` | `msgr1.enabled: true`，但[只能用于全新的 Mon](#old-clients) |
| `monPort`、`service.type`、`cluster.namespace`、`clusterDomain` | 已删除 |

资源的名字和数据目录不变，可以直接升级，不需要重建 Mon：

1. 把更新策略改成 `OnDelete`。这一步不会重启 Mon，但能避免升级时所有 Mon 同时重启，以及使用 server-side apply 时升级失败：

    ```console
    kubectl patch statefulset ceph-mon-ext1 ceph-mon-ext2 --namespace rook-ceph --patch '{"spec":{"updateStrategy":{"type":"OnDelete","rollingUpdate":null}}}'
    ```

2. 升级 chart。

3. 逐个删除 Mon 的 Pod，等它回到仲裁后再处理下一个。

其他变化：

- **权限**：Mon 不再以 root 启动，也不再挂载 ServiceAccount 的令牌。初始化容器会修正数据目录的所有者。
- **优先级**：`priorityClassName` 默认是 `system-cluster-critical`。
- **资源**：默认的 `resources` 改为 `resourcesPreset`，请按[建议](#resource-requests-and-limits)设置。
- **新增**：PodDisruptionBudget、NetworkPolicy 和 ServiceAccount。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
