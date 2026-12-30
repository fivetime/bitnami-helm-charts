<!--- app-name: OVN Chassis -->

# OVN Chassis packaged by Broadcom

OVN Chassis 把 Kubernetes 节点接入已有的 OVN 控制面，例如 OpenStack Neutron 使用的 OVN。它在每个节点上运行 `ovn-controller`，也可以同时运行 Open vSwitch。

[Overview of OVN](https://www.ovn.org)

## TL;DR

```console
helm install ovn-chassis oci://REGISTRY_NAME/REPOSITORY_NAME/ovn-chassis \
  --set ovn.southbound.address=tcp:192.0.2.1:6642
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

这个 chart 部署一个 DaemonSet，每个 Pod 有三个容器：

- `ovsdb-server` 和 `ovs-vswitchd`：Open vSwitch。节点上已经有 Open vSwitch 时可以关闭。
- `ovn-controller`：从南向数据库读取网络配置，写入 Open vSwitch。

它不部署 OVN 的数据库和 `northd`，也不是 CNI 插件。要让 Pod 使用 OVN 的网络，还需要 OVS CNI 之类的插件。

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- 已有的 OVN，节点能访问它的南向数据库（默认端口 6642）
- 节点之间能互相访问隧道端口：Geneve 用 UDP 6081，VXLAN 用 UDP 4789
- 节点的内核有 `openvswitch` 模块
- 命名空间允许特权容器、`hostPath` 和主机网络
- **节点名不能重复**，包括接入同一个 OVN 的其他集群。节点名就是 chassis 名，重名的两个节点会互相抢占端口

## Installing the Chart

1. 如果节点上已经安装了 Open vSwitch，二选一：
   - 继续使用它：设置 `openvswitch.enabled=false`。
   - 改用 chart 里的：先在每个节点上停用它，否则两者会抢同一个套接字。

     ```console
     systemctl disable --now openvswitch-switch
     systemctl mask ovsdb-server ovs-vswitchd
     ```

     服务名因发行版而不同。停用时，使用它的网络会中断。

2. 写 `values.yaml`：

   ```yaml
   ovn:
     southbound:
       address: tcp:192.0.2.1:6642
     encapInterface: eth1
   ```

3. 安装：

   ```console
   helm install ovn-chassis oci://REGISTRY_NAME/REPOSITORY_NAME/ovn-chassis --values values.yaml
   kubectl get pods --selector app.kubernetes.io/name=ovn-chassis --output wide
   ```

   Pod 就绪表示已经连上南向数据库。

4. 在 OVN 控制面上检查节点的名字和隧道地址：

   ```console
   ovn-sbctl show
   ```

## Uninstalling the Chart

**卸载后，节点上使用 OVN 的 Pod 和虚拟机会失去网络管理。** 请先迁走它们。

1. 卸载：

   ```console
   helm uninstall ovn-chassis
   ```

2. chassis 不会自动注销。在 OVN 控制面上对每个节点执行：

   ```console
   ovn-sbctl chassis-del NODE
   ```

3. 节点上的数据库 `/var/lib/openvswitch` 和内核里的转发规则会保留。不再需要 Open vSwitch 时，删除这个目录并重启节点。

用 `nodeSelector` 排除一个节点时，也要做第 2 步和第 3 步。

## Configuration and installation details

### Resource requests and limits

默认不限制资源。请设置 `resources.requests` 和 `openvswitch.resources.requests`，但**不建议给 Open vSwitch 设内存上限**：超出后它会被终止，整个节点的 OVN 网络都会中断。

同样的原因，建议设置 `priorityClassName: system-node-critical`。

### Update the pods

重启 Pod 会让节点上使用 OVN 的网络短暂中断，所以默认的更新方式是 `OnDelete`：升级后 Pod 不变，由你逐个节点删除：

```console
kubectl delete pod --selector app.kubernetes.io/name=ovn-chassis --field-selector spec.nodeName=NODE
kubectl wait pod --selector app.kubernetes.io/name=ovn-chassis --field-selector spec.nodeName=NODE --for=condition=Ready
```

用 Flux 部署时，请在 HelmRelease 里设置 `upgrade.disableWait: true`，否则它会一直等待没有更新的 Pod。

要自动逐个更新：

```yaml
updateStrategy:
  type: RollingUpdate
  rollingUpdate:
    maxUnavailable: 1
```

### Images

`image` 是 `ovn-controller` 的镜像，`openvswitch.image` 是 Open vSwitch 的镜像。默认两者使用同一个镜像。

- **`ovn-controller` 不能比南向数据库的版本新，也不要旧太多**，最好使用同一个版本。版本相差太大时，Pod 仍显示就绪，但网络可能不通。默认镜像是 24.03，控制面版本不同时请更换。升级 OVN 时先升级控制面。
- 默认标签会变动。生产环境请设置 `image.digest` 和 `openvswitch.image.digest`。
- 自己的镜像里要有 `bash`、`ip`、`awk`，以及 `ovs-vsctl`、`ovs-appctl`、`ovn-appctl`；Open vSwitch 的镜像还要有 `ovsdb-tool` 和 `modprobe`。

### Southbound database

| 需求 | `ovn.southbound.address` |
| --- | --- |
| 单个数据库 | `tcp:192.0.2.1:6642` |
| 集群 | `tcp:192.0.2.1:6642,tcp:192.0.2.2:6642,tcp:192.0.2.3:6642` |
| 经过 relay | `tcp:ovn-sb-relay.openstack.svc.cluster.local:6642` |
| TLS | `ssl:192.0.2.1:6642` |

节点较多时，请用 relay 分担南向数据库的压力，可以用 `ovn-ovsdb-relay` chart 部署。集群内的地址要写完整的域名。

`ovn.northbound.address` 可以不填，它只供容器里的 `ovn-nbctl` 使用。

### TLS

所有节点共用一张证书，Secret 里要有 `tls.crt`、`tls.key` 和 `ca.crt`：

```yaml
ovn:
  southbound:
    address: ssl:192.0.2.1:6642
  tls:
    enabled: true
    existingSecret: ovn-client
```

南向数据库启用了访问控制（`role=ovn-controller`）时，每个节点要有自己的证书，证书的 Common Name 必须是节点名：

```yaml
ovn:
  tls:
    enabled: true
    caCertificate: |
      -----BEGIN CERTIFICATE-----
    nodeCertificates:
      worker1:
        cert: |
          -----BEGIN CERTIFICATE-----
        key: |
          -----BEGIN PRIVATE KEY-----
```

- **所有节点的私钥在同一个 Secret 里，并挂载到每个节点**。一个节点被入侵后，可以冒充其他节点。
- 增加节点时要先加证书，否则它的 `ovn-controller` 会报错退出。
- 证书更新后不用重启 Pod，下次连接时使用新证书。Secret 传到节点可能需要一两分钟。

### Tunnel addresses

默认使用节点在 Kubernetes 里的地址。隧道有专用网络时，设置 `ovn.encapInterface`，使用这个网卡的第一个 IPv4 地址。

**请和其他 chassis 使用同一个网络。** 用错时不一定报错，但隧道会走另一个网络，MTU 也可能不一致，大的数据包会丢失。查看所有 chassis 的地址：

```console
ovn-sbctl --columns=chassis_name,ip list encap
```

### OpenStack Neutron

- 端口的 `binding:host_id` 必须等于 chassis 的主机名。节点名是短名字，而 Neutron 使用完整域名时，设置 `ovn.hostnameSuffix`，例如 `.example.com`。
- `ovn.availabilityZones` 是节点的可用区，例如 `nova`。

### Provider network

让节点连接物理网络，由 chart 创建网桥：

```yaml
ovn:
  provider:
    physicalNetwork: external
    bridge: br-ex
    createBridge: true
    interface: eth2
```

- `physicalNetwork` 必须和 Neutron 里的名字一致。
- `interface` 不能有 IPv4 地址，否则 `ovn-controller` 会报错退出。网卡加入网桥后，它的地址会失效，节点可能断网。
- 也可以自己创建网桥，不设置 `createBridge`。有多个物理网络时，设置 `bridgeMappings`。

### Gateway nodes

`ovn.gateway.enabled=true` 让 Neutron 把路由器的外部网关放到这些节点上。**每个节点的网桥都必须真的连到外部网络**，否则外部流量会丢失，而且 Neutron 里看不出异常。

只有部分节点作网关时，安装两次，用不同的 `nodeSelector`：

```yaml
ovn:
  southbound:
    address: tcp:192.0.2.1:6642
  gateway:
    enabled: true
  provider:
    createBridge: true
    interface: eth2
nodeSelector:
  ovn-gateway: enabled
```

两个 release 不能选中同一个节点。

### Open vSwitch

- 数据库在节点的 `/var/lib/openvswitch`，重启节点后网桥和端口还在。不要把 `openvswitch.dbPath` 改到 `/run` 下面。
- 其他程序（例如 OVS CNI）通过节点上的 `/run/openvswitch/db.sock` 连接 Open vSwitch。改了 `openvswitch.runPath` 后，它们也要改。
- `openvswitch.extraOtherConfig` 和 `ovn.extraExternalIDs` 写入数据库。从 values 里删除后，原来的值仍在，需要手动删除：

  ```console
  kubectl exec ds/ovn-chassis -c ovs-vswitchd -- ovs-vsctl remove Open_vSwitch . other_config n-handler-threads
  ```

  `ds/ovn-chassis` 只会选中一个节点，请对每个 Pod 执行。

### Security context

容器以 root 和特权模式运行，因为它们要加载内核模块，并修改节点的网络。根文件系统是只读的。Pod 不访问 Kubernetes API。

## Troubleshooting

在 Pod 里查看状态，不要在节点上安装 Open vSwitch 的软件包：

```console
kubectl exec ds/ovn-chassis -c ovs-vswitchd -- ovs-vsctl show
kubectl exec ds/ovn-chassis -c ovn-controller -- ovn-appctl -t ovn-controller connection-status
```

| 现象 | 原因和处理 |
| --- | --- |
| Pod 运行但没有就绪 | 没有连上南向数据库。查看 `ovn-controller` 的日志，检查地址、防火墙和证书 |
| 日志有 `Waiting for Open vSwitch` | `openvswitch.enabled=false`，但节点上没有运行 Open vSwitch，或者套接字在别的目录 |
| `ovn-controller` 日志有 `has no certificate for the node` | `ovn.tls.nodeCertificates` 里没有这个节点 |
| Pod 就绪，但 `ovn-sbctl show` 里没有这个节点 | 证书的 Common Name 和节点名不同，被访问控制拒绝；或者有重名的节点 |
| OVS CNI 报 `failed to find bridge br-int` | 节点上还有另一个 Open vSwitch，抢走了套接字。见“Installing the Chart”第 1 步 |
| Pod 就绪，端口也已绑定，但网络不通 | `ovn-controller` 和控制面的版本相差太大，见“Images” |
| 小的数据包能通，大的不通 | 隧道走错网络或 MTU 不一致，见“Tunnel addresses” |

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                     | Description                                                                                 | Value          |
| ------------------------ | ------------------------------------------------------------------------------------------- | -------------- |
| `nameOverride`           | String to partially override ovn-chassis.fullname template (will maintain the release name) | `""`           |
| `fullnameOverride`       | String to fully override ovn-chassis.fullname template                                      | `""`           |
| `namespaceOverride`      | String to fully override common.names.namespace                                             | `""`           |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                        | `""`           |
| `extraDeploy`            | Extra objects to deploy (value evaluated as a template)                                     | `[]`           |
| `commonLabels`           | Add labels to all the deployed resources                                                    | `{}`           |
| `commonAnnotations`      | Add annotations to all the deployed resources                                               | `{}`           |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden)     | `false`        |
| `diagnosticMode.command` | Command to override all containers in the DaemonSet                                         | `["sleep"]`    |
| `diagnosticMode.args`    | Args to override all containers in the DaemonSet                                            | `["infinity"]` |

### OVN parameters

| Name                           | Description                                                                                                                                                    | Value           |
| ------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- |
| `image.registry`               | OVN image registry                                                                                                                                             | `quay.io`       |
| `image.repository`             | OVN image repository                                                                                                                                           | `airshipit/ovn` |
| `image.digest`                 | OVN image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                            | `""`            |
| `image.pullPolicy`             | OVN image pull policy                                                                                                                                          | `IfNotPresent`  |
| `image.pullSecrets`            | OVN image pull secrets                                                                                                                                         | `[]`            |
| `ovn.southbound.address`       | Addresses of the southbound database or of its relays, separated by commas. Required                                                                           | `""`            |
| `ovn.northbound.address`       | Addresses of the northbound database. Only `ovn-nbctl` in the container uses them                                                                              | `""`            |
| `ovn.tls.enabled`              | Use TLS. All addresses must then start with `ssl:`                                                                                                             | `false`         |
| `ovn.tls.existingSecret`       | Name of an existing secret with the keys `tls.crt`, `tls.key` and `ca.crt`, which all nodes use                                                                | `""`            |
| `ovn.tls.nodeCertificates`     | Certificate and key of each node by the name of the node, instead of `ovn.tls.existingSecret`. Role-based access control of the southbound database needs them | `{}`            |
| `ovn.tls.caCertificate`        | Certificate authority of the southbound database. Required with `ovn.tls.nodeCertificates`                                                                     | `""`            |
| `ovn.hostnameSuffix`           | Text to append to the name of the node, e.g. `.example.com`. The result must be the same as the host in Neutron                                                | `""`            |
| `ovn.encapType`                | Type of the tunnels: geneve or vxlan, or both separated by a comma                                                                                             | `geneve`        |
| `ovn.encapInterface`           | Interface of the node whose first IPv4 address is used for the tunnels. Empty means the address of the node in Kubernetes                                      | `""`            |
| `ovn.bridge`                   | Integration bridge. ovn-controller creates it                                                                                                                  | `br-int`        |
| `ovn.monitorAll`               | Read the whole southbound database instead of the parts that the node needs. This uses more memory on the node, and less CPU on the database                   | `false`         |
| `ovn.availabilityZones`        | Availability zones of the nodes in Neutron, separated by colons                                                                                                | `""`            |
| `ovn.extraCMSOptions`          | Additional values for `ovn-cms-options`, separated by commas                                                                                                   | `""`            |
| `ovn.extraExternalIDs`         | Additional `external_ids` of Open vSwitch. An empty value deletes the key                                                                                      | `{}`            |
| `ovn.logLevel`                 | Log level: emer, err, warn, info or dbg                                                                                                                        | `info`          |
| `ovn.gateway.enabled`          | Allow Neutron to place the gateways of the routers on these nodes. The provider bridge must be connected to the external network on all of them                | `false`         |
| `ovn.provider.bridge`          | Name of the bridge                                                                                                                                             | `br-ex`         |
| `ovn.provider.physicalNetwork` | Name of the physical network in Neutron                                                                                                                        | `external`      |
| `ovn.provider.bridgeMappings`  | Complete value of `ovn-bridge-mappings`, for more than one physical network. `ovn.provider.physicalNetwork` is ignored if set                                  | `""`            |
| `ovn.provider.createBridge`    | Create the bridge                                                                                                                                              | `false`         |
| `ovn.provider.interface`       | Interface of the node to add to the created bridge. It must not have an IPv4 address                                                                           | `""`            |
| `ovn.provider.protocols`       | OpenFlow versions of the created bridge, separated by commas. Empty means the default of Open vSwitch                                                          | `OpenFlow13`    |
| `command`                      | Override the command of the container ovn-controller                                                                                                           | `[]`            |
| `args`                         | Override the args of the container ovn-controller                                                                                                              | `[]`            |
| `extraEnvVars`                 | Array with extra environment variables to add to all containers                                                                                                | `[]`            |
| `extraEnvVarsCM`               | Name of existing ConfigMap containing extra env vars for all containers                                                                                        | `""`            |
| `extraEnvVarsSecret`           | Name of existing Secret containing extra env vars for all containers                                                                                           | `""`            |

### Open vSwitch parameters

| Name                                            | Description                                                                                                                                                                        | Value                  |
| ----------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------- |
| `openvswitch.enabled`                           | Run Open vSwitch in the pods. Disable it if Open vSwitch already runs on the nodes                                                                                                 | `true`                 |
| `openvswitch.image.registry`                    | Open vSwitch image registry                                                                                                                                                        | `quay.io`              |
| `openvswitch.image.repository`                  | Open vSwitch image repository                                                                                                                                                      | `airshipit/ovn`        |
| `openvswitch.image.digest`                      | Open vSwitch image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                       | `""`                   |
| `openvswitch.image.pullPolicy`                  | Open vSwitch image pull policy                                                                                                                                                     | `IfNotPresent`         |
| `openvswitch.image.pullSecrets`                 | Open vSwitch image pull secrets                                                                                                                                                    | `[]`                   |
| `openvswitch.dbPath`                            | Directory of the node for the database. It must survive a reboot                                                                                                                   | `/var/lib/openvswitch` |
| `openvswitch.runPath`                           | Directory of the node with the sockets. Other programs such as OVS CNI also use it                                                                                                 | `/run/openvswitch`     |
| `openvswitch.loadKernelModule`                  | Load the kernel module of the node in an init container                                                                                                                            | `true`                 |
| `openvswitch.extraOtherConfig`                  | Additional `other_config` of Open vSwitch                                                                                                                                          | `{}`                   |
| `openvswitch.livenessProbe.enabled`             | Enable livenessProbe                                                                                                                                                               | `true`                 |
| `openvswitch.livenessProbe.initialDelaySeconds` | Initial delay seconds for livenessProbe                                                                                                                                            | `30`                   |
| `openvswitch.livenessProbe.periodSeconds`       | Period seconds for livenessProbe                                                                                                                                                   | `30`                   |
| `openvswitch.livenessProbe.timeoutSeconds`      | Timeout seconds for livenessProbe                                                                                                                                                  | `15`                   |
| `openvswitch.livenessProbe.failureThreshold`    | Failure threshold for livenessProbe                                                                                                                                                | `5`                    |
| `openvswitch.livenessProbe.successThreshold`    | Success threshold for livenessProbe                                                                                                                                                | `1`                    |
| `openvswitch.resourcesPreset`                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if openvswitch.resources is set | `none`                 |
| `openvswitch.resources`                         | Set container requests and limits for different resources like CPU or memory                                                                                                       | `{}`                   |

### DaemonSet parameters

| Name                                                | Description                                                                                                                                                            | Value      |
| --------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------- |
| `livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                   | `true`     |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                | `30`       |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                       | `30`       |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                      | `10`       |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                    | `5`        |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                    | `1`        |
| `readinessProbe.enabled`                            | Enable readinessProbe. The pod is ready when it is connected to the southbound database                                                                                | `true`     |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                               | `10`       |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                      | `15`       |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                     | `10`       |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                   | `4`        |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                   | `1`        |
| `startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                    | `false`    |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                 | `5`        |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                        | `5`        |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                       | `5`        |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                     | `60`       |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                     | `1`        |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                    | `{}`       |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                   | `{}`       |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                     | `{}`       |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set | `none`     |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory                                                                                           | `{}`       |
| `podSecurityContext.enabled`                        | Enable the security context of the pods                                                                                                                                | `true`     |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                     | `Always`   |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                         | `[]`       |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                            | `[]`       |
| `podSecurityContext.fsGroup`                        | Set fsGroup of the pods                                                                                                                                                | `0`        |
| `containerSecurityContext.enabled`                  | Enable the security context of all containers                                                                                                                          | `true`     |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in the containers                                                                                                                                  | `{}`       |
| `containerSecurityContext.runAsUser`                | Set runAsUser in the containers' security context                                                                                                                      | `0`        |
| `containerSecurityContext.runAsGroup`               | Set runAsGroup in the containers' security context                                                                                                                     | `0`        |
| `containerSecurityContext.runAsNonRoot`             | Set runAsNonRoot in the containers' security context                                                                                                                   | `false`    |
| `containerSecurityContext.privileged`               | Set privileged in the containers' security context                                                                                                                     | `true`     |
| `containerSecurityContext.allowPrivilegeEscalation` | Set allowPrivilegeEscalation in the containers' security context                                                                                                       | `true`     |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set readOnlyRootFilesystem in the containers' security context                                                                                                         | `true`     |
| `lifecycleHooks`                                    | for the container ovn-controller to automate configuration before or after startup. By default, it stops without removing the chassis                                  | `{}`       |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                     | `false`    |
| `hostAliases`                                       | Pods host aliases                                                                                                                                                      | `[]`       |
| `dnsPolicy`                                         | DNS policy of the pods. Empty means ClusterFirstWithHostNet                                                                                                            | `""`       |
| `dnsConfig`                                         | DNS configuration of the pods                                                                                                                                          | `{}`       |
| `podLabels`                                         | Extra labels for the pods                                                                                                                                              | `{}`       |
| `podAnnotations`                                    | Annotations for the pods                                                                                                                                               | `{}`       |
| `updateStrategy.type`                               | DaemonSet strategy type. With OnDelete, a pod is only updated when you delete it, because this interrupts the network of the node                                      | `OnDelete` |
| `priorityClassName`                                 | Pod priority class name                                                                                                                                                | `""`       |
| `runtimeClassName`                                  | Name of the runtime class to be used by the pods                                                                                                                       | `""`       |
| `schedulerName`                                     | Name of the k8s scheduler (other than default) for the pods                                                                                                            | `""`       |
| `terminationGracePeriodSeconds`                     | Seconds the pods need to terminate gracefully                                                                                                                          | `""`       |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                              | `""`       |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                                  | `""`       |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                               | `[]`       |
| `affinity`                                          | Affinity for pod assignment                                                                                                                                            | `{}`       |
| `nodeSelector`                                      | Node labels for pod assignment                                                                                                                                         | `{}`       |
| `tolerations`                                       | Tolerations for pod assignment                                                                                                                                         | `[]`       |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the pods                                                                                                       | `[]`       |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for all containers                                                                                            | `[]`       |
| `initContainers`                                    | Add additional init containers to the pods                                                                                                                             | `[]`       |
| `sidecars`                                          | Add additional sidecar containers to the pods                                                                                                                          | `[]`       |

### Other parameters

| Name                                          | Description                                                            | Value   |
| --------------------------------------------- | ---------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Enable creation of ServiceAccount                                      | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use.                                 | `""`    |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                   | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created | `false` |

## Upgrading

### To 2.0.0

升级前按下表修改 values。升级不会重启 Pod，要逐个节点删除它们，见 [Update the pods](#update-the-pods)。

| 1.x | 2.0.0 |
| --- | --- |
| `ovn.image` | `image` |
| `image`（同时用于 Open vSwitch） | `image` 和 `openvswitch.image`，两个都要设置 |
| `ovn.systemID` | 删除。它给所有节点同一个名字，现在总是使用节点名 |
| `ovn.encapAddress` | 删除。它给所有节点同一个地址，请用 `ovn.encapInterface` |
| `openvswitch.ptcpPort` | 删除。它在所有地址上开放没有认证的端口 |
| `image.debug` | 删除，原来没有作用 |
| `containerSecurityContext.capabilities` | 删除，特权模式已经包含所有权限 |

以下行为有变化：

- 更新方式默认是 `OnDelete`，原来是自动逐个重启。
- 默认不限制资源。
- `ovn.southbound.address` 使用 `ssl:` 时必须设置 `ovn.tls.enabled=true`，反过来也一样。
- 容器的根文件系统改为只读。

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
