<!--- app-name: OVS CNI -->

# OVS CNI packaged by Broadcom

OVS CNI 是 CNI 插件。它把 Pod 或 KubeVirt 虚拟机的网卡接到节点的 Open vSwitch 网桥上，可以设置 VLAN，也可以对接 OVN 的逻辑端口。

[Overview of OVS CNI](https://github.com/k8snetworkplumbingwg/ovs-cni)

## TL;DR

```console
helm install ovs-cni oci://REGISTRY_NAME/REPOSITORY_NAME/ovs-cni --namespace kube-system
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

这个 chart 在每个节点上运行一个 Pod，它做两件事：

- 把 CNI 插件安装到节点的 CNI 目录：`ovs` 负责接入网桥，`ovs-mirror-producer` 和 `ovs-mirror-consumer` 负责镜像流量。
- 运行 marker。它把节点上的 OVS 网桥上报为节点资源，调度器据此选择有这个网桥的节点。

它不安装 Open vSwitch，不创建网桥，也不分配 IP 地址。

## Prerequisites

- Kubernetes 1.25+
- Helm 3.8.0+
- [Multus CNI](https://github.com/k8snetworkplumbingwg/multus-cni)。OVS CNI 只提供附加接口，不能作为集群的主网络
- 使用它的节点上已经运行 Open vSwitch，并建好了网桥
- 命名空间允许使用 `hostPath` 卷

## Installing the Chart

```console
helm install ovs-cni oci://REGISTRY_NAME/REPOSITORY_NAME/ovs-cni --namespace kube-system
kubectl rollout status --namespace kube-system ds/ovs-cni
```

没有 Open vSwitch 的节点上，Pod 不会就绪。请用 `nodeSelector` 排除它们，否则安装和升级会一直等待：

```yaml
nodeSelector:
  openvswitch: enabled
```

查看每个节点有哪些网桥：

```console
kubectl get nodes -o json | jq -r '.items[] | .metadata.name as $n | .status.capacity | keys[] | select(startswith("ovs-cni.")) | "\($n) \(.)"'
```

## Uninstalling the Chart

1. **先删除所有使用这个插件的 Pod**，并等它们停止。
2. 卸载：

   ```console
   helm uninstall ovs-cni --namespace kube-system
   ```

3. 节点上的插件不会自动删除。在每个节点上执行：

   ```console
   rm -f /opt/cni/bin/ovs /opt/cni/bin/ovs-mirror-producer /opt/cni/bin/ovs-mirror-consumer
   ```

4. 节点资源也不会自动删除，调度器会继续把 Pod 派到这些节点。对每个节点和网桥执行：

   ```console
   kubectl patch node NODE --subresource=status --type=json \
     -p '[{"op":"remove","path":"/status/capacity/ovs-cni.network.kubevirt.io~1BRIDGE"}]'
   ```

用 `nodeSelector` 排除一个已经安装过的节点时，也要做第 3 步和第 4 步。

## Configuration and installation details

### Resource requests and limits

生产环境请设置 `resources` 和 `installCNI.resources`。

### Image version

默认标签是 `latest`。生产环境请固定版本，或者设置 `image.digest`：

```yaml
image:
  tag: v0.40.0
```

对接 OVN 需要 v0.40.0 或更新的版本，旧版本会忽略 Multus 传来的 `ovnPort`。

### Choose a network type

| 需求 | 用法 |
| --- | --- |
| Pod 直接接入物理 VLAN | [VLAN](#vlan) |
| Pod 接入 OpenStack Neutron 的网络，使用它的地址和安全组 | [Neutron](#neutron) |
| 自己管理 OVN，不用 OpenStack | [自己管理的 OVN](#自己管理的-ovn) |
| 把一个 Pod 的流量复制给另一个 Pod | [镜像流量](#镜像流量) |

> 使用 OVN-Kubernetes 的集群里，`br-int` 由 OVN-Kubernetes 独占，不能用后两种 OVN 用法。请改用它自带的 `UserDefinedNetwork`；OVS CNI 只能用在你自己创建的网桥上。

### VLAN

1. 在每个节点上创建网桥，并接入物理网卡：

   ```console
   ovs-vsctl add-br br-tenant
   ovs-vsctl add-port br-tenant eth1
   ```

2. 创建 NetworkAttachmentDefinition。不写 `vlan` 时，端口是 trunk：

   ```yaml
   apiVersion: k8s.cni.cncf.io/v1
   kind: NetworkAttachmentDefinition
   metadata:
     name: vlan100
   spec:
     config: |
       {
         "cniVersion": "0.4.0",
         "type": "ovs",
         "bridge": "br-tenant",
         "vlan": 100,
         "ipam": {
           "type": "whereabouts",
           "range": "192.0.2.0/24"
         }
       }
   ```

   这个例子用 [whereabouts](https://github.com/k8snetworkplumbingwg/whereabouts) 分配地址，它需要另外安装。

3. 在 Pod 里使用它：

   ```yaml
   apiVersion: v1
   kind: Pod
   metadata:
     name: my-app
     annotations:
       k8s.v1.cni.cncf.io/networks: vlan100
   spec:
     containers:
       - name: my-app
         image: my-image
         resources:
           limits:
             ovs-cni.network.kubevirt.io/br-tenant: "1"
   ```

   资源要写在 `limits` 里，只写 `requests` 会被 Kubernetes 拒绝。每个网桥在每个节点上最多供 1000 个这样的 Pod 使用。

### Neutron

节点必须是 OVN chassis：运行 `ovn-controller`，并由 Neutron 使用的 OVN 管理 `br-int`。

1. 在 Neutron 里创建端口，记下它的 ID、MAC 地址和 IP 地址：

   ```console
   openstack port create --network my-network my-pod-port
   ```

2. 创建 NetworkAttachmentDefinition。不写 `bridge` 时，插件使用 `br-int`：

   ```yaml
   apiVersion: k8s.cni.cncf.io/v1
   kind: NetworkAttachmentDefinition
   metadata:
     name: neutron
   spec:
     config: |
       {
         "cniVersion": "0.4.0",
         "type": "ovs",
         "mtu": 1442,
         "capabilities": { "ips": true, "mac": true },
         "ipam": { "type": "static" }
       }
   ```

   `mtu` 要和 Neutron 网络的 MTU 相同，用 `openstack network show my-network -c mtu` 查看。

3. 在 Pod 的注解里填写端口的信息：

   ```yaml
   metadata:
     annotations:
       k8s.v1.cni.cncf.io/networks: |
         [{
           "name": "neutron",
           "mac": "fa:16:3e:00:00:01",
           "ips": ["192.0.2.10/24"],
           "cni-args": { "ovnPort": "PORT_ID" }
         }]
   ```

   MAC 地址和 IP 地址必须和端口一致，否则 Neutron 的端口安全会丢弃流量。

插件把 `ovnPort` 写到 OVS 接口的 `external_ids:iface-id`，`ovn-controller` 根据它绑定端口。租户网络和 provider 网络的用法相同，区别只在 Neutron 里的网络。

一个端口只能用于一个 Pod，所以通常由控制器创建端口并填写注解。

### 自己管理的 OVN

节点同样必须是 OVN chassis。先在 OVN 里创建逻辑端口：

```console
ovn-nbctl ls-add my-switch
ovn-nbctl lsp-add my-switch my-port
ovn-nbctl lsp-set-addresses my-port "02:00:00:00:00:01 192.0.2.10"
```

其余步骤和 [Neutron](#neutron) 相同，`ovnPort` 填逻辑端口的名字，这里是 `my-port`。

### 镜像流量

镜像插件接在 `ovs` 后面使用。两边的 `bridge` 和镜像的名字要相同：

```yaml
apiVersion: k8s.cni.cncf.io/v1
kind: NetworkAttachmentDefinition
metadata:
  name: mirror-source
spec:
  config: |
    {
      "cniVersion": "0.4.0",
      "plugins": [
        { "type": "ovs", "bridge": "br-tenant", "vlan": 100 },
        {
          "type": "ovs-mirror-producer",
          "bridge": "br-tenant",
          "mirrors": [{ "name": "mirror-1", "ingress": true, "egress": true }]
        }
      ]
    }
---
apiVersion: k8s.cni.cncf.io/v1
kind: NetworkAttachmentDefinition
metadata:
  name: mirror-target
spec:
  config: |
    {
      "cniVersion": "0.4.0",
      "plugins": [
        { "type": "ovs", "bridge": "br-tenant" },
        {
          "type": "ovs-mirror-consumer",
          "bridge": "br-tenant",
          "mirrors": [{ "name": "mirror-1" }]
        }
      ]
    }
```

被镜像的 Pod 使用 `mirror-source`，接收流量的 Pod 使用 `mirror-target`。两个 Pod 必须在同一个节点上。

不需要镜像时，可以设置 `plugins.mirrorProducer=false` 和 `plugins.mirrorConsumer=false`，每个节点少用约 25 MB 磁盘空间。已经安装的文件不会删除。

### Address of the OVS database

默认地址是 `/var/run/openvswitch/db.sock`。如果节点上的地址不同，要改**两处**：

1. `ovsSocket.*`，它只对 marker 有效。
2. 每个 NetworkAttachmentDefinition 里 `ovs` 和镜像插件的 `socket_file`，例如 `"socket_file": "unix:/run/ovs/db.sock"`。

用 `127.0.0.1` 上的 TCP 端口时，还要设置 `hostNetwork=true`：

```yaml
hostNetwork: true
ovsSocket:
  type: tcp
  host: 127.0.0.1
  port: 6640
```

### Security context

容器以 root 用户运行，但没有特权，也没有任何 capability。在下面的节点上需要调整：

- **启用了 SELinux**：容器不能访问节点的目录，请设置 `containerSecurityContext.seLinuxOptions.type=spc_t`。
- **OVS 不以 root 用户运行**：marker 可能没有权限连接 OVS，请设置 `containerSecurityContext.capabilities.add={DAC_OVERRIDE}`。

### Network policy

Pod 不开放端口，所以默认的网络策略拒绝所有入站连接。设置 `networkPolicy.allowExternalEgress=false` 后，只能访问 DNS、Kubernetes API 和 TCP 方式的 OVS 数据库。

网络策略不影响插件，也不影响接到 OVS 网桥的 Pod。`hostNetwork=true` 时它通常不起作用。

## Troubleshooting

- **chart 的 Pod 没有就绪，日志里有 `was not found, waiting for the socket to appear`**：节点上没有运行 Open vSwitch，或者 `ovsSocket.path` 不对。OVS 启动后，marker 会在几分钟内恢复。
- **marker 偶尔重启**：连不上 Kubernetes API 或 OVS 时，marker 会退出并重新启动。已有的 Pod 不受影响。
- **Pod 停在 `Pending`，事件里有 `Insufficient ovs-cni.network.kubevirt.io/...`**：没有可用的节点有这个网桥。新网桥默认在 1 到 2 分钟内上报。
- **Pod 停在 `ContainerCreating`**：原因在 Pod 的事件里，常见的是网桥不存在，或者 `socket_file` 不对。
- **Pod 启动了，但 OVN 网络不通**：在节点上检查 `ovs-vsctl --columns=name,external_ids list interface`。没有 `iface-id` 说明 `ovnPort` 没有生效；有的话，检查 MAC 地址、IP 地址和 MTU。

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                     | Description                                                                             | Value          |
| ------------------------ | --------------------------------------------------------------------------------------- | -------------- |
| `nameOverride`           | String to partially override ovs-cni.fullname template (will maintain the release name) | `""`           |
| `fullnameOverride`       | String to fully override ovs-cni.fullname template                                      | `""`           |
| `namespaceOverride`      | String to fully override common.names.namespace                                         | `""`           |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                    | `""`           |
| `extraDeploy`            | Extra objects to deploy (value evaluated as a template)                                 | `[]`           |
| `commonLabels`           | Add labels to all the deployed resources                                                | `{}`           |
| `commonAnnotations`      | Add annotations to all the deployed resources                                           | `{}`           |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden) | `false`        |
| `diagnosticMode.command` | Command to override all containers in the DaemonSet                                     | `["sleep"]`    |
| `diagnosticMode.args`    | Args to override all containers in the DaemonSet                                        | `["infinity"]` |

### OVS CNI parameters

| Name                                                | Description                                                                                                                                                                                                                                  | Value                                 |
| --------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------- |
| `image.registry`                                    | OVS CNI image registry                                                                                                                                                                                                                       | `ghcr.io`                             |
| `image.repository`                                  | OVS CNI image repository                                                                                                                                                                                                                     | `k8snetworkplumbingwg/ovs-cni-plugin` |
| `image.digest`                                      | OVS CNI image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                                      | `""`                                  |
| `image.pullPolicy`                                  | OVS CNI image pull policy                                                                                                                                                                                                                    | `IfNotPresent`                        |
| `image.pullSecrets`                                 | OVS CNI image pull secrets                                                                                                                                                                                                                   | `[]`                                  |
| `hostCNIBinDir`                                     | Directory of the CNI plugins on the host                                                                                                                                                                                                     | `/opt/cni/bin`                        |
| `CNIMountPath`                                      | Path inside the containers under which the directories of the host are mounted                                                                                                                                                               | `/host`                               |
| `plugins.ovs`                                       | Install `ovs`, which connects pods to OVS bridges                                                                                                                                                                                            | `true`                                |
| `plugins.mirrorProducer`                            | Install `ovs-mirror-producer`, which sends the traffic of a pod to a mirror                                                                                                                                                                  | `true`                                |
| `plugins.mirrorConsumer`                            | Install `ovs-mirror-consumer`, which lets a pod receive the traffic of a mirror                                                                                                                                                              | `true`                                |
| `marker.enabled`                                    | Run the marker. If false, the pods only install the plugins                                                                                                                                                                                  | `true`                                |
| `marker.updateInterval`                             | Shortest time in seconds between two checks of the bridges. The real time is up to 2.2 times as long                                                                                                                                         | `60`                                  |
| `marker.reconcileInterval`                          | Shortest time in minutes between two comparisons with the resources that the node really has. The real time is up to 2.2 times as long                                                                                                       | `10`                                  |
| `marker.healthCheckInterval`                        | Seconds between two updates of the health file. The probes fail if the file is older than twice this time, but at least 2 minutes                                                                                                            | `60`                                  |
| `ovsSocket.type`                                    | Type of the connection: `unix` or `tcp`                                                                                                                                                                                                      | `unix`                                |
| `ovsSocket.path`                                    | Path of the OVS database socket on the host (only for `unix`)                                                                                                                                                                                | `/var/run/openvswitch/db.sock`        |
| `ovsSocket.host`                                    | Host name or IPv4 address of the OVS database (only for `tcp`). With `127.0.0.1` set `hostNetwork` too                                                                                                                                       | `""`                                  |
| `ovsSocket.port`                                    | Port of the OVS database (only for `tcp`)                                                                                                                                                                                                    | `6640`                                |
| `hostNetwork`                                       | Use the network of the host. The NetworkPolicy has no effect then                                                                                                                                                                            | `false`                               |
| `dnsPolicy`                                         | DNS policy of the pods (defaults to ClusterFirstWithHostNet if `hostNetwork` is true)                                                                                                                                                        | `""`                                  |
| `command`                                           | Override default marker command (useful when using custom images)                                                                                                                                                                            | `[]`                                  |
| `args`                                              | Override default marker args (useful when using custom images)                                                                                                                                                                               | `[]`                                  |
| `extraArgs`                                         | Additional command line arguments for the marker                                                                                                                                                                                             | `[]`                                  |
| `extraEnvVars`                                      | Array with extra environment variables to add to the marker                                                                                                                                                                                  | `[]`                                  |
| `extraEnvVarsCM`                                    | Name of existing ConfigMap containing extra env vars for the marker                                                                                                                                                                          | `""`                                  |
| `extraEnvVarsSecret`                                | Name of existing Secret containing extra env vars for the marker                                                                                                                                                                             | `""`                                  |
| `startupProbe.enabled`                              | Enable startupProbe on the marker                                                                                                                                                                                                            | `false`                               |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                                                       | `5`                                   |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                                              | `5`                                   |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                                             | `5`                                   |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                                           | `30`                                  |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                                           | `1`                                   |
| `livenessProbe.enabled`                             | Enable livenessProbe on the marker                                                                                                                                                                                                           | `true`                                |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                                                      | `60`                                  |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                                             | `30`                                  |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                                            | `5`                                   |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                                                          | `5`                                   |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                                                          | `1`                                   |
| `readinessProbe.enabled`                            | Enable readinessProbe on the marker                                                                                                                                                                                                          | `true`                                |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                                                     | `3`                                   |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                                            | `10`                                  |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                                           | `5`                                   |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                                                         | `3`                                   |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                                                         | `1`                                   |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                                                                           | `{}`                                  |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                                                          | `{}`                                  |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                                                         | `{}`                                  |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production).                            | `nano`                                |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                            | `{}`                                  |
| `installCNI.resourcesPreset`                        | Set init container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if installCNI.resources is set (installCNI.resources is recommended for production). | `nano`                                |
| `installCNI.resources`                              | Set init container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                       | `{}`                                  |
| `podSecurityContext.enabled`                        | Enable the security context of the pods                                                                                                                                                                                                      | `true`                                |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                                           | `Always`                              |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                                               | `[]`                                  |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                                                  | `[]`                                  |
| `podSecurityContext.fsGroup`                        | Set fsGroup of the pods                                                                                                                                                                                                                      | `0`                                   |
| `containerSecurityContext.enabled`                  | Enable the security context of all containers                                                                                                                                                                                                | `true`                                |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in the containers                                                                                                                                                                                                        | `{}`                                  |
| `containerSecurityContext.runAsUser`                | Set runAsUser in the containers' security context                                                                                                                                                                                            | `0`                                   |
| `containerSecurityContext.runAsGroup`               | Set runAsGroup in the containers' security context                                                                                                                                                                                           | `0`                                   |
| `containerSecurityContext.runAsNonRoot`             | Set runAsNonRoot in the containers' security context                                                                                                                                                                                         | `false`                               |
| `containerSecurityContext.privileged`               | Set privileged in the containers' security context                                                                                                                                                                                           | `false`                               |
| `containerSecurityContext.allowPrivilegeEscalation` | Set allowPrivilegeEscalation in the containers' security context                                                                                                                                                                             | `false`                               |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set readOnlyRootFilesystem in the containers' security context                                                                                                                                                                               | `true`                                |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                                           | `["ALL"]`                             |
| `containerSecurityContext.seccompProfile.type`      | Set the seccomp profile of the containers                                                                                                                                                                                                    | `RuntimeDefault`                      |
| `lifecycleHooks`                                    | Lifecycle hooks for the container to automate configuration before or after startup                                                                                                                                                          | `{}`                                  |
| `automountServiceAccountToken`                      | Mount Service Account token in pod. The marker needs it                                                                                                                                                                                      | `true`                                |
| `hostAliases`                                       | Host aliases for the pods                                                                                                                                                                                                                    | `[]`                                  |
| `podLabels`                                         | Extra labels for the pods                                                                                                                                                                                                                    | `{}`                                  |
| `podAnnotations`                                    | Annotations for the pods                                                                                                                                                                                                                     | `{}`                                  |
| `updateStrategy.type`                               | DaemonSet strategy type                                                                                                                                                                                                                      | `RollingUpdate`                       |
| `updateStrategy.rollingUpdate.maxUnavailable`       | Number or percentage of nodes that can be without a ready pod during an update                                                                                                                                                               | `10%`                                 |
| `terminationGracePeriodSeconds`                     | Seconds the pods need to terminate gracefully                                                                                                                                                                                                | `""`                                  |
| `priorityClassName`                                 | Name of the priority class of the pods                                                                                                                                                                                                       | `system-node-critical`                |
| `schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                                                                                               | `""`                                  |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                                    | `""`                                  |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                                                                                                        | `""`                                  |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                                                                                                     | `[]`                                  |
| `affinity`                                          | Affinity for pod assignment                                                                                                                                                                                                                  | `{}`                                  |
| `nodeSelector`                                      | Node labels for pod assignment                                                                                                                                                                                                               | `{}`                                  |
| `tolerations`                                       | Tolerations for pod assignment. By default the pods run on all nodes                                                                                                                                                                         | `[]`                                  |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the pods                                                                                                                                                                             | `[]`                                  |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the container                                                                                                                                                                   | `[]`                                  |
| `initContainers`                                    | Add additional init containers to the pods                                                                                                                                                                                                   | `[]`                                  |
| `sidecars`                                          | Add additional sidecar containers to the pods                                                                                                                                                                                                | `[]`                                  |

### Traffic exposure parameters

| Name                                | Description                                                                                        | Value  |
| ----------------------------------- | -------------------------------------------------------------------------------------------------- | ------ |
| `networkPolicy.enabled`             | Specifies whether a NetworkPolicy should be created. It has no effect if `hostNetwork` is true     | `true` |
| `networkPolicy.kubeAPIServerPorts`  | List of possible endpoints to kube-apiserver (limit to your cluster settings to increase security) | `[]`   |
| `networkPolicy.allowExternalEgress` | Allow the pods to access any range of port and all destinations.                                   | `true` |
| `networkPolicy.extraIngress`        | Add extra ingress rules to the NetworkPolicy                                                       | `[]`   |
| `networkPolicy.extraEgress`         | Add extra egress rules to the NetworkPolicy (ignored if allowExternalEgress=true)                  | `[]`   |

### Other parameters

| Name                                          | Description                                                            | Value   |
| --------------------------------------------- | ---------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Enable creation of ServiceAccount                                      | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use.                                 | `""`    |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                   | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created | `false` |
| `rbac.create`                                 | Create the ClusterRole and the ClusterRoleBinding for the marker       | `true`  |
| `rbac.rules`                                  | Custom rules that are added to the ClusterRole                         | `[]`    |

## Upgrading

### To 2.0.0

升级会逐批重启 marker，不影响已有的 Pod。以下参数有变化：

| 1.x | 2.0.0 |
| --- | --- |
| `image.debug` | 删除，原来没有作用 |
| `marker.verbosity` | 删除，原来没有作用 |
| `networkPolicy.allowExternal`、`networkPolicy.ingressNSMatchLabels`、`networkPolicy.ingressNSPodMatchLabels` | 删除，原来没有作用 |
| `podAffinityPreset`、`podAntiAffinityPreset`、`topologySpreadConstraints` | 删除，每个节点本来就只有一个 Pod |
| `global.defaultStorageClass`、`global.storageClass` | 删除，chart 不使用存储卷 |

以下默认行为有变化：

- 不再使用主机网络。需要时设置 `hostNetwork=true`。
- 容器不再使用特权模式，见 [Security context](#security-context)。
- 更新时，默认同时重启 10% 的节点，原来是一次一个。
- 容器改名：`ovs-cni-marker` 改为 `marker`，`ovs-cni-plugin` 改为 `install-cni`。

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
