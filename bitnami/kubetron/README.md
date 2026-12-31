<!--- app-name: kubetron -->

# kubetron packaged by Broadcom

[kubetron](https://github.com/fivetime/kubetron) 让 Kubernetes 的 Pod 和 KubeVirt 虚拟机接入 OpenStack 租户网络，并拥有固定的网络身份。用户创建一个端口声明（`NetworkPortClaim`），kubetron 就在 Neutron 里创建一个端口。Pod 删除重建或换节点后，MAC 和 IP 都不变。

这个 chart 部署 kubetron 的 manager、webhook 和 CRD。它不部署 OpenStack、OVN、Multus 或 ovs-cni。

## TL;DR

```console
helm install my-release oci://REGISTRY_NAME/REPOSITORY_NAME/kubetron
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。安装前要先准备好 [OpenStack 凭据](#openstack-credentials)。

## Introduction

- **manager**：创建和删除 Neutron 端口，把端口绑定到 Pod 所在的节点，回收没有声明的端口。多个副本里只有一个主副本执行这些工作。
- **webhook**：Pod 创建时，把它的网卡换成声明的端口，并改写探针。所有副本都提供这个服务。
- **CRD**：`NetworkPortClaim`（简称 `npc`）是一个端口的声明，`NetworkPortPool`（简称 `npp`）是一组预先创建好的端口，用来缩短 Pod 的启动时间。

接入租户网络的 Pod 只有一块网卡，不在集群网络上。端口真正可用后，Pod 才会变成 Ready。

Service 和 Ingress 不由 kubetron 提供，需要时请部署 KubePoise。

## Prerequisites

- Kubernetes 1.23+，Helm 3.8.0+
- 使用 OVN 的 OpenStack Neutron，从集群里能访问 Keystone 和 Neutron 的 API
- 运行这些 Pod 的节点都是 OVN chassis，并有 `br-int` 网桥
- Multus 和 ovs-cni（包括 marker）。ovs-cni 的镜像要固定版本，见[排错](#troubleshooting)
- manager 运行在它所服务的集群里。chart 不支持 manager 在一个集群、CRD 和 webhook 在另一个集群的部署方式
- 集群里没有 OVN-Kubernetes，它也会使用 `br-int`
- 虚拟机功能需要 KubeVirt
- 用 cert-manager 签发证书时需要 cert-manager

## Installing the Chart

先把 OpenStack 凭据放到 release 的命名空间，再安装：

```yaml
# kubetron.yaml
fullnameOverride: kubetron
openstack:
  existingSecret: neutron-keystone-admin
controller:
  # 节点名加上它，必须等于 OVN chassis 的主机名
  nodeChassisSuffix: .example.com
  defaultDNSNameservers: [192.0.2.53]
webhook:
  certificate:
    certManager:
      enabled: true
resources:
  requests: {cpu: 100m, memory: 128Mi}
  limits: {memory: 384Mi}
```

```console
helm install kubetron oci://REGISTRY_NAME/REPOSITORY_NAME/kubetron -n kubetron-system -f kubetron.yaml --wait
```

用一个声明检查是否正常。`cred` 是[租户凭据](#connect-a-workload)，声明变成 `Bound` 并有 IP，说明 kubetron 能操作 Neutron：

```console
kubectl apply -f - <<'EOF'
apiVersion: kubetron.network.kubevirt.io/v1alpha1
kind: NetworkPortClaim
metadata: {name: smoke, namespace: my-namespace}
spec: {network: my-network, credentialSecretRef: cred, reclaimPolicy: Delete}
EOF
kubectl get npc smoke -n my-namespace
```

## Uninstalling the Chart

1. **先删除所有使用 kubetron 的 Pod、声明和端口池**。声明要由 manager 清理，先卸载 manager 的话，它们会一直停在删除中，所在的命名空间也删不掉。
2. 卸载。有多个 release 时，最后卸载带 `sharedResources.create=true` 的那个：

   ```console
   helm uninstall kubetron -n kubetron-system
   ```

3. CRD 默认保留。确认不再需要后再手动删除，**这会删除集群里的全部声明**：

   ```console
   kubectl delete crd networkportclaims.kubetron.network.kubevirt.io networkportpools.kubetron.network.kubevirt.io
   ```

4. 用 cert-manager 签发的证书 Secret（`*-webhook-tls` 和 `*-webhook-ca`）也会保留，需要手动删除。

`reclaimPolicy: Retain`（默认）的声明删除后，Neutron 端口会保留。

## Configuration and installation details

### Resource requests and limits

默认的 `resourcesPreset` 只适合试用，生产环境请设置 `resources`。manager 会缓存声明和 Pod，数量越多，占用的内存越多。

### Image version

默认镜像已固定版本。kubetron 会把镜像里的探针程序放进用户的 Pod，它必须和 manager 是同一个版本。默认两者用同一个镜像，用 `image.*` 换版本时会一起更换。

用户的命名空间没有拉取这个镜像的凭据时，可以用 `controller.probeHelperImage` 指定另一个仓库里**同一版本**的镜像。

### OpenStack credentials

`openstack.existingSecret` 是 manager 自己使用的管理员凭据，键名是 OpenStack 的环境变量：`OS_AUTH_URL`、`OS_USERNAME`、`OS_PASSWORD`、`OS_PROJECT_NAME`、`OS_PROJECT_DOMAIN_NAME`、`OS_USER_DOMAIN_NAME` 和 `OS_REGION_NAME`。它必须和 release 在同一个命名空间。

- kubetron 还需要 `OS_DOMAIN_NAME`，OpenStack-Helm 的 Secret 里没有，所以默认取 `OS_PROJECT_DOMAIN_NAME` 的值。Secret 里已有 `OS_DOMAIN_NAME` 时，把 `openstack.domainNameSecretKey` 设为空。
- Neutron 的地址默认来自 Keystone 的服务目录。目录里的地址从集群里访问不了时，用 `openstack.networkEndpointOverride` 指定，例如 `http://neutron-server.openstack.svc.cluster.local:9696/`。

Keystone 或 Neutron 暂时不可用时，manager 会重试几分钟，这期间 Pod 不是 Ready。

### Chassis names

kubetron 按“节点名 + `controller.nodeChassisSuffix`”告诉 Neutron 端口在哪个节点上，它必须和 chassis 的主机名完全一致，否则端口一直是 `DOWN`。用下面的命令查看主机名（`Host` 一列）：

```console
openstack network agent list
```

### Connect a workload

1. 在工作负载的命名空间里，用租户的应用凭据创建 Secret。端口会建在这个凭据所属的项目里：

   ```console
   kubectl create secret generic cred -n my-namespace \
     --from-literal=authURL=https://keystone.example.com/v3 \
     --from-literal=applicationCredentialID=ID \
     --from-literal=applicationCredentialSecret=SECRET
   ```

2. 创建声明，再在 Pod 里引用它。声明通常几秒内变成 `Bound`，同时创建的 Pod 最多会等 6 秒。更慢时，Pod 可能因为还不知道 DNS 而被拒绝，等声明 `Bound` 后重新创建即可：

   ```yaml
   apiVersion: kubetron.network.kubevirt.io/v1alpha1
   kind: NetworkPortClaim
   metadata:
     name: my-app
   spec:
     network: my-network
     credentialSecretRef: cred
   ---
   apiVersion: v1
   kind: Pod
   metadata:
     name: my-app
     labels:
       kubetron.network.kubevirt.io/enabled: "true"
     annotations:
       kubetron.network.kubevirt.io/port-claims: my-app
   spec:
     containers:
       - name: app
         image: nginx
   ```

StatefulSet 不用逐个创建声明。先在命名空间里创建 ConfigMap `kubetron-network`，再把注解写成 `my-app-$(ordinal)-port`，kubetron 会给每个副本创建声明：

```console
kubectl create configmap kubetron-network -n my-namespace \
  --from-literal=network=my-network --from-literal=credentialSecretRef=cred
```

DNS 依次取声明的 `dnsNameservers`、Neutron 子网的 DNS 和 `controller.defaultDNSNameservers`。集群的 CoreDNS 在租户网络里访问不到。

### Certificates

webhook 需要一张 API 服务器信任的证书，有三种来源：

- **Helm 生成**（默认）：有效期 10 年，升级时沿用，不会自动更换。只渲染模板、不连接集群的工具每次都会生成新证书，请改用另外两种。
- **cert-manager**：设置 `webhook.certificate.certManager.enabled=true`，自动续期。不填 `issuerRef` 时，chart 会创建一个 10 年的 CA 来签发。要用自己的 Issuer，它必须提供 `ca.crt`，并且续期时 CA 不变。
- **已有的 Secret**：设置 `webhook.certificate.existingSecret`。

更换证书来源或 CA 后，约一分钟内 webhook 会报证书错误，使用 kubetron 的 Pod 暂时无法创建，已运行的 Pod 不受影响。

从 cert-manager 改回 Helm 生成时，要先删除留下的 `*-webhook-tls` Secret，否则 Helm 会拒绝升级。

### Several Neutrons in one cluster

一个分片对应一套 Neutron 和 OVN。集群里只有一套时，不用看这一节。

有多套时，每套安装一个 release，都放在**同一个命名空间**。其中一个创建共用的 CRD、webhook、证书和权限：

```yaml
# 第一个 release
fullnameOverride: kubetron
controller:
  shard: zone-a
  enforceShardPlacement: true
openstack:
  existingSecret: openstack-zone-a
```

```yaml
# 其他 release
fullnameOverride: kubetron-zone-b
sharedResources:
  create: false
controlPlaneName: kubetron        # 第一个 release 的 fullname
controller:
  shard: zone-b
  enforceShardPlacement: true
openstack:
  existingSecret: openstack-zone-b
```

- 命名空间属于哪个分片，由 ConfigMap `kubetron-network` 的 `shard` 键决定。没有这个键时属于 `default` 分片。
- 使用 `enforceShardPlacement` 前，先给节点加上标签 `<keyPrefix>shard=<分片名>`，默认是 `kubetron.network.kubevirt.io/shard`。没有它时，Pod 可能被调度到另一套 OVN 的节点上，网络不通。
- 权限由第一个 release 创建，所以所有 release 的 `kubezoo.*`、`controller.dnsZone`、`controller.keyPrefix` 和 `webhook.certificate.*` 必须一致，chart 检查不出不一致。只在其他 release 上开启 `kubezoo.networkPolicy.enabled` 时，它的 manager 会因为没有权限而无法启动；其余几项不会在启动时报错，但功能不正常。

### Several clusters with one Neutron

**每个集群都要设置不同的 `controller.clusterID`**。没有它，每个集群都会把别的集群的端口当作无主端口删除。同一个集群的所有 release 要用相同的值，各集群的节点名也不能重复。

### kubezoo tenants

在带有 `kubezoo.io/tenant` 标签的命名空间里，网络和凭据由平台决定，来自 `kubezoo.profileNamespace` 里的租户 profile。相关功能默认都关闭：

| 参数 | 作用 |
| --- | --- |
| `kubezoo.podWebhook.enabled` | 租户的所有 Pod 自动接入租户网络，不用写标签和声明 |
| `kubezoo.networkPolicy.enabled` | 用 Neutron 安全组执行租户的 NetworkPolicy |
| `kubezoo.profileSecretsOnly` | manager 只能读取 profile 命名空间里的 Secret |
| `kubezoo.pool.*` | 每个租户命名空间自动创建的端口池大小 |

- 启用 `podWebhook` 前，所有租户命名空间都要有 `kubezoo.io/compute-tier` 标签。没有这个标签的命名空间会按 `node` 处理。
- 启用 `podWebhook` 后，webhook 不可用时租户无法创建 Pod。
- 在 kubezoo 网关后面，把 `controller.keyPrefix` 设为 `kubetron.kubezoo.io/`，网关会对租户隐藏它。上面各节里标签和注解的前缀也要跟着换。
- 租户使用自己的 DNS 时，把 `controller.dnsZone` 设为 `false`，manager 就不需要写 ConfigMap 的权限。

`controller.keyPrefix` 要在安装时确定。以后修改的话，已有的声明和 Pod 不再受管理，需要删除重建。

### Network policy

webhook 端口总是开放，因为 NetworkPolicy 无法选择 API 服务器。

- `networkPolicy.allowExternal=false`：只有带 `<fullname>-client: "true"` 标签的 Pod，或 `ingressNSMatchLabels` 选中的命名空间能读取指标。
- `networkPolicy.allowExternalEgress=false`：只能访问 DNS、`kubeAPIServerPorts` 和 `openstackPorts`。Keystone 或 Neutron 用了其他端口时，要加到 `openstackPorts`。

### Prometheus metrics

指标默认开启，端口是 8080。使用 Prometheus Operator 时，设置 `metrics.serviceMonitor.enabled=true`，它会采集共用 webhook 的所有 release。

### CRDs

CRD 随 release 安装和更新。集群里已有不是由这个 release 创建的 CRD 时，Helm 会拒绝安装。可以设置 `crds.install=false`，自己负责更新它们；也可以在安装时加上 `--take-ownership`（Helm 3.17+）来接管。

## Troubleshooting

**声明是 `Failed`**：运行 `kubectl describe npc <名字>` 查看原因。常见的是租户凭据错误，或者这个项目看不到该网络。

**Pod 被拒绝，提示需要 DNS**：声明还没有 `Bound`，或者子网没有 DNS。设置子网的 DNS 或 `controller.defaultDNSNameservers`。

**Pod 一直是 Pending**：kubetron 的 Pod 会申请资源 `ovs-cni.network.kubevirt.io/br-int`，它由 ovs-cni 的 marker 上报。检查节点上有没有 `br-int`，以及 marker 是否在运行。

**Pod 在运行但不是 Ready，条件 `PortActive` 是 `False`**：Neutron 端口没有变成 `ACTIVE`。

- 所有节点都这样：检查 [chassis 名称](#chassis-names)。
- 只有部分节点这样：在节点上运行下面的命令。没有结果时，说明 ovs-cni 没有写入端口 ID，通常是各节点的 ovs-cni 镜像版本不同，请固定版本：

  ```console
  ovs-vsctl --columns=name,external_ids find interface external_ids:iface-id=<端口 ID>
  ```

**ping 不通，但 TCP 正常**：Neutron 的默认安全组不允许 ICMP，需要在安全组里放行。

**manager 反复重启**：查看日志。提示 `timed out waiting for cache to be synced` 时，可能是缺少 CRD，也可能是声明太多，后者请增大 `controller.cacheSyncTimeout`。

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                     | Description                                                                             | Value           |
| ------------------------ | --------------------------------------------------------------------------------------- | --------------- |
| `kubeVersion`            | Override Kubernetes version                                                             | `""`            |
| `nameOverride`           | String to partially override common.names.fullname                                      | `""`            |
| `fullnameOverride`       | String to fully override common.names.fullname                                          | `""`            |
| `namespaceOverride`      | String to fully override common.names.namespace                                         | `""`            |
| `commonLabels`           | Labels to add to all deployed objects                                                   | `{}`            |
| `commonAnnotations`      | Annotations to add to all deployed objects                                              | `{}`            |
| `clusterDomain`          | Kubernetes cluster domain name                                                          | `cluster.local` |
| `extraDeploy`            | Array of extra objects to deploy with the release                                       | `[]`            |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden) | `false`         |
| `diagnosticMode.command` | Command to override all containers in the deployment                                    | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers in the deployment                                       | `["infinity"]`  |

### Control plane sharing parameters

| Name                     | Description                                                                                                                                                                                    | Value  |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------ |
| `sharedResources.create` | Create the objects that exist once per Kubernetes cluster: the CRDs, the webhook with its certificate and Service, the RBAC and the ServiceAccount. Set it to `false` on every release but one | `true` |
| `controlPlaneName`       | Fullname of the release that has `sharedResources.create=true`. Required on all the others; leave it empty on the owner                                                                        | `""`   |

### kubetron parameters

| Name                                | Description                                                                                                                                                                                                                                                    | Value                           |
| ----------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------- |
| `image.registry`                    | kubetron image registry                                                                                                                                                                                                                                        | `ghcr.io`                       |
| `image.repository`                  | kubetron image repository                                                                                                                                                                                                                                      | `fivetime/kubetron`             |
| `image.digest`                      | kubetron image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                                                       | `""`                            |
| `image.pullPolicy`                  | kubetron image pull policy                                                                                                                                                                                                                                     | `IfNotPresent`                  |
| `image.pullSecrets`                 | kubetron image pull secrets                                                                                                                                                                                                                                    | `[]`                            |
| `openstack.existingSecret`          | Name of an existing Secret with the `OS_*` variables of an OpenStack administrator, in the namespace of the release. When it is empty and no other variable brings `OS_AUTH_URL`, the manager only serves the webhooks and creates no port                     | `neutron-keystone-admin`        |
| `openstack.domainNameSecretKey`     | Key of the Secret to pass as `OS_DOMAIN_NAME`, which kubetron needs and the Secrets of OpenStack-Helm do not have. Set it to an empty string when the Secret has `OS_DOMAIN_NAME` itself                                                                       | `OS_PROJECT_DOMAIN_NAME`        |
| `openstack.networkEndpointOverride` | URL of the Neutron API. Empty means the one in the Keystone catalog                                                                                                                                                                                            | `""`                            |
| `replicaCount`                      | Number of manager replicas. Only the leader reconciles, every replica serves the webhooks                                                                                                                                                                      | `2`                             |
| `controller.shard`                  | Name of the shard this release serves. Every release of a Kubernetes cluster needs its own                                                                                                                                                                     | `default`                       |
| `controller.clusterID`              | Identity of this Kubernetes cluster, a DNS label. Required when several Kubernetes clusters use the same Neutron: different in every cluster, the same in all the releases of one cluster. Without it, each cluster deletes the ports of the others as orphans | `""`                            |
| `controller.region`                 | OpenStack region. Empty means the `OS_REGION_NAME` of the Secret                                                                                                                                                                                               | `""`                            |
| `controller.keyPrefix`              | Prefix of the labels and annotations that kubetron reads and writes: a DNS subdomain followed by one slash. All the releases of a cluster must use the same. Existing claims and pods keep the old keys and are no longer managed after a change               | `kubetron.network.kubevirt.io/` |
| `controller.privilegedRole`         | Role of the OpenStack account in the Secret. Allowed values: `admin` or `service`. With `service`, this account only binds ports to nodes, and orphaned ports are only looked for in the projects of the kubezoo tenants, with their own credentials           | `admin`                         |
| `controller.nodeChassisSuffix`      | Suffix that turns the name of a node into the host name of its OVN chassis, e.g. `.example.com`. Empty means that both are the same                                                                                                                            | `""`                            |
| `controller.enforceShardPlacement`  | Keep pods on the nodes of their shard, by the node label `<keyPrefix>shard`. The nodes need that label first                                                                                                                                                   | `false`                         |
| `controller.dnsZone`                | Write the names of the Services of each namespace to a ConfigMap, for a DNS server in the tenant network. When it is `false`, the manager may not write ConfigMaps                                                                                             | `true`                          |
| `controller.defaultDNSNameservers`  | Name servers for the pods whose claim and Neutron subnet have none. Kubernetes requires at least one                                                                                                                                                           | `[]`                            |
| `controller.probeHelperImage`       | Full reference of the image with the probe helper, which is copied into the pods of the users. It must have the same version as the manager. Empty means the image of the manager                                                                              | `""`                            |
| `controller.leaderElect`            | Enable leader election. Required for more than one replica                                                                                                                                                                                                     | `true`                          |
| `controller.gcInterval`             | How often to look for ports whose claim is gone                                                                                                                                                                                                                | `5m`                            |
| `controller.claimConcurrency`       | Number of claims to reconcile at the same time. More creates ports faster and puts more load on Neutron                                                                                                                                                        | `8`                             |
| `controller.bindingConcurrency`     | Number of pods to bind to their node at the same time                                                                                                                                                                                                          | `4`                             |
| `controller.poolConcurrency`        | Number of port pools to reconcile at the same time                                                                                                                                                                                                             | `2`                             |
| `controller.cacheSyncTimeout`       | Time limit for the first download of the objects. Raise it for hundreds of thousands of claims                                                                                                                                                                 | `2m`                            |
| `controller.logLevel`               | Log verbosity. Allowed values: `debug`, `info`, `error`                                                                                                                                                                                                        | `info`                          |
| `controller.extraArgs`              | Extra arguments for the manager                                                                                                                                                                                                                                | `[]`                            |
| `kubezoo.profileNamespace`          | Namespace with the profiles of the tenants                                                                                                                                                                                                                     | `kubezoo-tenants`               |
| `kubezoo.profileSecretsOnly`        | Let the manager read Secrets in `kubezoo.profileNamespace` only. Claims outside of the tenant namespaces then fail, as their credential cannot be read. The namespace must exist                                                                               | `false`                         |
| `kubezoo.podWebhook.enabled`        | Attach every pod in the tenant namespaces to the network of the tenant. Enable it only when all of these namespaces have the label `kubezoo.io/compute-tier`: one without it is treated as `node`                                                              | `false`                         |
| `kubezoo.pool.size`                 | Number of ports to keep in each pool                                                                                                                                                                                                                           | `0`                             |
| `kubezoo.pool.minAvailable`         | Number of free ports to keep in each pool                                                                                                                                                                                                                      | `1`                             |
| `kubezoo.networkPolicy.enabled`     | Enforce the NetworkPolicies of the tenants with Neutron security groups                                                                                                                                                                                        | `false`                         |
| `command`                           | Override the container command                                                                                                                                                                                                                                 | `[]`                            |
| `args`                              | Override the container args                                                                                                                                                                                                                                    | `[]`                            |
| `extraEnvVars`                      | Extra environment variables for the manager container                                                                                                                                                                                                          | `[]`                            |
| `extraEnvVarsCM`                    | Name of an existing ConfigMap with extra environment variables                                                                                                                                                                                                 | `""`                            |
| `extraEnvVarsSecret`                | Name of an existing Secret with extra environment variables                                                                                                                                                                                                    | `""`                            |

### Deployment parameters

| Name                                                | Description                                                                                                                                                                                                       | Value            |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `containerPorts.webhook`                            | Port the webhook server listens on                                                                                                                                                                                | `9443`           |
| `containerPorts.health`                             | Port the health probes are served on                                                                                                                                                                              | `8081`           |
| `containerPorts.metrics`                            | Port the metrics are served on                                                                                                                                                                                    | `8080`           |
| `updateStrategy.type`                               | Deployment strategy type                                                                                                                                                                                          | `RollingUpdate`  |
| `updateStrategy.rollingUpdate`                      | Deployment rolling update configuration parameters                                                                                                                                                                | `{}`             |
| `revisionHistoryLimit`                              | Number of old ReplicaSets to retain                                                                                                                                                                               | `10`             |
| `podLabels`                                         | Extra labels for manager pods                                                                                                                                                                                     | `{}`             |
| `podAnnotations`                                    | Annotations for manager pods                                                                                                                                                                                      | `{}`             |
| `automountServiceAccountToken`                      | Mount the ServiceAccount token in the pod. The manager needs it                                                                                                                                                   | `true`           |
| `hostAliases`                                       | Deployment pod host aliases                                                                                                                                                                                       | `[]`             |
| `priorityClassName`                                 | Priority class for the manager pods. No pod with a port can be created without them, so they should not be the first to be evicted                                                                                | `""`             |
| `schedulerName`                                     | Name of the Kubernetes scheduler to use                                                                                                                                                                           | `""`             |
| `topologySpreadConstraints`                         | Topology spread constraints for the manager pods                                                                                                                                                                  | `[]`             |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                               | `""`             |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                          | `soft`           |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                         | `""`             |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                                                                             | `""`             |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                                                                          | `[]`             |
| `affinity`                                          | Affinity for pod assignment. Evaluated as a template                                                                                                                                                              | `{}`             |
| `nodeSelector`                                      | Node labels for pod assignment. Evaluated as a template                                                                                                                                                           | `{}`             |
| `tolerations`                                       | Tolerations for pod assignment. Evaluated as a template                                                                                                                                                           | `[]`             |
| `runtimeClassName`                                  | Name of the runtime class of the manager pods                                                                                                                                                                     | `""`             |
| `dnsPolicy`                                         | DNS policy of the manager pods                                                                                                                                                                                    | `""`             |
| `dnsConfig`                                         | DNS configuration of the manager pods                                                                                                                                                                             | `{}`             |
| `terminationGracePeriodSeconds`                     | Seconds the manager pod is given to stop                                                                                                                                                                          | `30`             |
| `podSecurityContext.enabled`                        | Enable pod security context                                                                                                                                                                                       | `true`           |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                | `Always`         |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                    | `[]`             |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                       | `[]`             |
| `podSecurityContext.fsGroup`                        | Group ID for the pod's volumes                                                                                                                                                                                    | `65534`          |
| `containerSecurityContext.enabled`                  | Enable container security context                                                                                                                                                                                 | `true`           |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                  | `{}`             |
| `containerSecurityContext.runAsUser`                | User ID for the container                                                                                                                                                                                         | `65534`          |
| `containerSecurityContext.runAsGroup`               | Group ID for the container                                                                                                                                                                                        | `65534`          |
| `containerSecurityContext.runAsNonRoot`             | Run container as non-root                                                                                                                                                                                         | `true`           |
| `containerSecurityContext.privileged`               | Run container as privileged                                                                                                                                                                                       | `false`          |
| `containerSecurityContext.readOnlyRootFilesystem`   | Mount the container root filesystem read-only                                                                                                                                                                     | `true`           |
| `containerSecurityContext.allowPrivilegeEscalation` | Allow privilege escalation                                                                                                                                                                                        | `false`          |
| `containerSecurityContext.capabilities.drop`        | Linux capabilities to drop                                                                                                                                                                                        | `["ALL"]`        |
| `containerSecurityContext.seccompProfile.type`      | Seccomp profile type                                                                                                                                                                                              | `RuntimeDefault` |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production). | `micro`          |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                 | `{}`             |
| `livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                                                              | `true`           |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                           | `10`             |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                  | `20`             |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                 | `5`              |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                               | `3`              |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                               | `1`              |
| `readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                                                             | `true`           |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                          | `5`              |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                 | `10`             |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                | `5`              |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                              | `3`              |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                              | `1`              |
| `startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                                                               | `true`           |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                            | `0`              |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                   | `5`              |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                  | `5`              |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                | `90`             |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                | `1`              |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                               | `{}`             |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                              | `{}`             |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                                                | `{}`             |
| `lifecycleHooks`                                    | Lifecycle hooks for the manager container                                                                                                                                                                         | `{}`             |
| `extraVolumes`                                      | Extra volumes for the manager pod                                                                                                                                                                                 | `[]`             |
| `extraVolumeMounts`                                 | Extra volume mounts for the manager container                                                                                                                                                                     | `[]`             |
| `sidecars`                                          | Extra sidecar containers for the manager pod                                                                                                                                                                      | `[]`             |
| `initContainers`                                    | Extra init containers for the manager pod                                                                                                                                                                         | `[]`             |
| `pdb.create`                                        | Create a PodDisruptionBudget                                                                                                                                                                                      | `true`           |
| `pdb.minAvailable`                                  | Minimum number/percentage of pods that must remain available                                                                                                                                                      | `""`             |
| `pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both this and `pdb.minAvailable` are empty                                                                                     | `""`             |
| `autoscaling.enabled`                               | Enable a HorizontalPodAutoscaler                                                                                                                                                                                  | `false`          |
| `autoscaling.minReplicas`                           | Minimum number of replicas                                                                                                                                                                                        | `2`              |
| `autoscaling.maxReplicas`                           | Maximum number of replicas                                                                                                                                                                                        | `5`              |
| `autoscaling.targetCPU`                             | Target CPU utilization percentage                                                                                                                                                                                 | `80`             |
| `autoscaling.targetMemory`                          | Target memory utilization percentage                                                                                                                                                                              | `""`             |

### Webhook parameters

| Name                                             | Description                                                                                                                                                                            | Value   |
| ------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `webhook.timeoutSeconds`                         | Admission timeout the API server allows each webhook                                                                                                                                   | `10`    |
| `webhook.certificate.existingSecret`             | Name of an existing TLS Secret with `tls.crt` and `tls.key`. The API server is told to trust its `ca.crt`, unless `webhook.certificate.caBundle` is set                                | `""`    |
| `webhook.certificate.caBundle`                   | CA, in PEM format, that issued the certificate of the existing Secret. Needed when the Secret has no `ca.crt`, or when the tool that renders the chart cannot read it from the cluster | `""`    |
| `webhook.certificate.certManager.enabled`        | Issue the certificate with cert-manager                                                                                                                                                | `false` |
| `webhook.certificate.certManager.issuerRef`      | Reference to an existing Issuer or ClusterIssuer. Empty means that the chart creates a CA for this release                                                                             | `{}`    |
| `webhook.certificate.certManager.duration`       | Validity of the issued certificate                                                                                                                                                     | `2160h` |
| `webhook.certificate.certManager.renewBefore`    | How long before expiry cert-manager renews it                                                                                                                                          | `360h`  |
| `webhook.certificate.autoGenerated.validityDays` | Validity, in days, of the generated CA and certificate                                                                                                                                 | `3650`  |
| `webhook.failurePolicy`                          | What the API server does when the webhook cannot be reached. `Fail` refuses the pods that ask for kubetron; `Ignore` admits them without their network                                 | `Fail`  |
| `webhook.pods.enabled`                           | Serve pods with the label `<keyPrefix>enabled: "true"`                                                                                                                                 | `true`  |
| `webhook.claims.enabled`                         | Label every new claim with the shard of its namespace. Needed for more than one shard                                                                                                  | `true`  |
| `webhook.vms.enabled`                            | Serve the virtual machines of KubeVirt with the label `<keyPrefix>vm-enabled: "true"`                                                                                                  | `true`  |

### Service parameters

| Name                    | Description                                                                    | Value       |
| ----------------------- | ------------------------------------------------------------------------------ | ----------- |
| `service.type`          | Service type                                                                   | `ClusterIP` |
| `service.ports.webhook` | Service port of the webhooks                                                   | `443`       |
| `service.ports.metrics` | Service port of the metrics                                                    | `8080`      |
| `service.clusterIP`     | Service cluster IP                                                             | `""`        |
| `service.annotations`   | Annotations for the Service                                                    | `{}`        |
| `service.extraPorts`    | Extra ports to expose in the Service (normally used with the `sidecars` value) | `[]`        |

### RBAC and ServiceAccount parameters

| Name                                          | Description                                                                                                                        | Value  |
| --------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- | ------ |
| `rbac.create`                                 | Create the ClusterRole, Role and bindings the manager needs                                                                        | `true` |
| `serviceAccount.create`                       | Specifies whether a ServiceAccount should be created                                                                               | `true` |
| `serviceAccount.name`                         | The name of the ServiceAccount to use. If not set and create is true, a name is generated using the common.names.fullname template | `""`   |
| `serviceAccount.annotations`                  | Additional Service Account annotations (evaluated as a template)                                                                   | `{}`   |
| `serviceAccount.automountServiceAccountToken` | Automount service account token on the ServiceAccount                                                                              | `true` |

### Metrics parameters

| Name                                       | Description                                                                                                                       | Value   |
| ------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `metrics.enabled`                          | Serve Prometheus metrics: those of controller-runtime plus `kubetron_*`                                                           | `true`  |
| `metrics.serviceMonitor.enabled`           | Create a ServiceMonitor for the managers of all the releases that share the control plane (requires the Prometheus Operator CRDs) | `false` |
| `metrics.serviceMonitor.namespace`         | Namespace for the ServiceMonitor. Defaults to the release namespace                                                               | `""`    |
| `metrics.serviceMonitor.interval`          | Scrape interval                                                                                                                   | `""`    |
| `metrics.serviceMonitor.scrapeTimeout`     | Scrape timeout                                                                                                                    | `""`    |
| `metrics.serviceMonitor.labels`            | Additional labels, e.g. for the Prometheus instance's serviceMonitorSelector                                                      | `{}`    |
| `metrics.serviceMonitor.annotations`       | Additional annotations for the ServiceMonitor                                                                                     | `{}`    |
| `metrics.serviceMonitor.selector`          | Additional labels to select the Service with                                                                                      | `{}`    |
| `metrics.serviceMonitor.relabelings`       | RelabelConfigs to apply to samples before scraping                                                                                | `[]`    |
| `metrics.serviceMonitor.metricRelabelings` | MetricRelabelConfigs to apply to samples before ingestion                                                                         | `[]`    |
| `metrics.serviceMonitor.honorLabels`       | Honor metrics labels                                                                                                              | `false` |
| `metrics.serviceMonitor.jobLabel`          | The name of the label on the target service to use as the job name in Prometheus                                                  | `""`    |

### Network policy parameters

| Name                                    | Description                                                                           | Value  |
| --------------------------------------- | ------------------------------------------------------------------------------------- | ------ |
| `networkPolicy.enabled`                 | Enable creation of NetworkPolicy resources                                            | `true` |
| `networkPolicy.allowExternal`           | Allow any source to read the metrics                                                  | `true` |
| `networkPolicy.allowExternalEgress`     | Allow the pod to access any range of port and all destinations.                       | `true` |
| `networkPolicy.kubeAPIServerPorts`      | Ports of the API server, allowed when `networkPolicy.allowExternalEgress=false`       | `[]`   |
| `networkPolicy.openstackPorts`          | Ports of Keystone and Neutron, allowed when `networkPolicy.allowExternalEgress=false` | `[]`   |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                          | `[]`   |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy                                           | `[]`   |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow the metrics to be read from other namespaces                 | `{}`   |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow the metrics to be read from other namespaces             | `{}`   |

### CRD parameters

| Name           | Description                                                                                                  | Value  |
| -------------- | ------------------------------------------------------------------------------------------------------------ | ------ |
| `crds.install` | Install the CRDs with the release, and update them on upgrades                                               | `true` |
| `crds.keep`    | Keep the CRDs when the release is uninstalled. Deleting them deletes all the claims and pools in the cluster | `true` |

## Upgrading

### To 2.0.2

只更新 kubetron 镜像到 `sha-b2cfe99`，参数、CRD 和权限都没有变化。升级会逐个替换 manager 的 Pod。

- 双网卡的 Pod 会等端口绑定到所在节点后再接上第二张网卡，端口不再需要等约 30 秒才连通。
- 从端口池取用端口时，Neutron 接受新节点后才记录节点。以前这一步失败时，端口可能很久才连通。

### To 2.0.1

只更新 kubetron 镜像到 `sha-c50e32b`，参数、CRD 和权限都没有变化。升级会逐个替换 manager 的 Pod。

- Pod 使用已经绑定的声明时，端口不再需要等约 40 秒才连通。
- Pod 和声明同时创建时，也能得到子网的 DNS 服务器。为此 webhook 最多会等 6 秒，`webhook.timeoutSeconds` 请保持默认的 10，不要调小。

### To 2.0.0

不兼容 1.x 的参数。升级会逐个替换 manager 的 Pod，已有的声明和端口不受影响。如果没有用 cert-manager，webhook 证书会重新生成，约一分钟内可能无法创建使用 kubetron 的 Pod。

**聚合 apiserver 和自带的 etcd 已删除**，`apiserver.*` 参数都不再有效。启用了它的集群不能直接升级：声明保存在那个 etcd 里，要先停止 manager 并备份声明，再切换到 CRD。

| 1.x | 2.0.0 |
| --- | --- |
| `apiserver.*` | 删除 |
| `openstack.loadbalancerEndpointOverride` | 删除，kubetron 不再使用 Octavia |
| `openstack.networkEndpointOverride` 默认指向 `neutron-server.openstack` | 默认为空，使用 Keystone 服务目录 |
| `webhook.certManager.*`，默认开启 | `webhook.certificate.certManager.*`，默认关闭 |
| `webhook.certManager.issuerRef` 默认 `cluster-internal-ca-issuer` | 默认为空，由 chart 创建 CA |
| `webhook.vm.enabled` | `webhook.vms.enabled` |
| `controller.probeHelper.enabled` | 删除，新版 kubetron 必须使用它 |
| `controller.logDevel` | `controller.logLevel` |
| `nodeSelector` 默认 `kubernetes.io/os: linux` | 默认为空 |
| `pdb.minAvailable` 默认 `1` | 默认为空，即 `maxUnavailable: 1` |

以下行为有变化：

- 默认镜像改为 `sha-604c67e`。1.0.1 默认的 `0.11.9` 在镜像仓库里不存在。
- `serviceAccount.create=false` 且没有写名字时，使用 `default` ServiceAccount。
- 启动探针默认开启，Keystone 或 Neutron 响应慢时，manager 不会被反复重启。
- `networkPolicy.allowExternal` 只限制指标端口。以前设为 `false` 会挡住 API 服务器，webhook 无法工作。
- manager 只有读取 Service 的权限，不能再修改。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and limitations under the License.
