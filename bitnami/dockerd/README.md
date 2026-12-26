<!--- app-name: Docker daemon -->

# Docker daemon packaged by Broadcom

用 DaemonSet 向选定的节点提供 Docker 守护进程，不需要在每个节点上安装 Docker。

这里的 dockerd **只做控制面**：构建镜像、管理镜像层、提供 Docker API；真正启动容器的，是节点上 kubelet 已经在用的 containerd。它的 socket 发布在节点的常规路径上，节点上依赖 Docker 的程序可以直接使用。

[Overview of Docker](https://hub.docker.com/_/docker)

## TL;DR

```console
kubectl label node worker-1 docker.io/daemon=true
helm install my-release oci://REGISTRY_NAME/REPOSITORY_NAME/dockerd \
  --set-string nodeSelector."docker\.io/daemon"=true
```

然后在该节点上：

```console
docker build -t myimage .
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

Kubernetes 1.24 移除 dockershim 之后，节点只运行 containerd，不再需要 Docker。但仍有不少东西依赖 Docker API：CI 任务、`docker compose`、Testcontainers 等。常见做法是用软件包和 systemd 在这些节点上安装 Docker，代价是要做配置管理、节点之间会产生差异，还多出一套自带 containerd 的容器运行时。

这个 chart 用 DaemonSet 提供同样的功能，并去掉第二套运行时：

```text
              ┌──────────────── node ────────────────┐
  kubelet ──► │  containerd (k8s.io ns) ──┐          │
              │                           ├─► runc   │
  Pod ──────► │  dockerd (moby ns) ───────┘          │
  (this chart)│      └─ /run/docker.sock ─► node users
              └──────────────────────────────────────┘
```

关键是 `dockerd --containerd=<addr>`，这是 Docker 官方支持的模式。Docker 的容器放在 containerd 的 `moby` 命名空间，kubelet 的放在 `k8s.io`，两者共用一个 containerd，但互相看不到对方的容器。

这样每个节点只有一套运行时，不用安装或升级 Docker 软件包，版本写在 values 里，用 `helm upgrade` 发布。

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- 目标节点运行 containerd，socket 位于 `containerd.socket`
- 集群允许运行特权容器
- 使用 `metrics.serviceMonitor` 时需要 Prometheus Operator 的 CRD；使用 `autoscaling.vpa` 时需要 VPA 的 CRD

## Installing the Chart

```console
helm install my-release oci://REGISTRY_NAME/REPOSITORY_NAME/dockerd \
  --set-string nodeSelector."docker\.io/daemon"=true
```

## Uninstalling the Chart

```console
helm uninstall my-release
```

节点上的 socket 会消失，使用它的程序立即不可用。下面这些**不会**被删除，需要时请手动清理：

- `hostDataDir`：镜像和构建缓存会保留，重新安装后可以继续使用。
- 复制到节点的程序：`hostCli.binDir` 下的 `docker`、`hostCli.plugins.dir` 下的插件，以及 `/usr/local/bin/docker-init`。
- `hostPluginDirs` 中由 chart 创建的空目录。

## Configuration and installation details

### Choosing the nodes

`nodeSelector` 为空时，**每个可调度的节点**都会运行一个特权的 Docker 守护进程，安装时会有警告。特权容器等于节点的 root，请只给需要的节点打标签：

```console
kubectl label node worker-1 worker-2 docker.io/daemon=true
```

同时设置 `nodeSelector` 和 `affinity` 时，节点必须两者都满足。

### Resource requests and limits

`resources` 限制的是 **dockerd 本身**，不包括它启动的容器：那些容器由节点的 containerd 启动，不计入这个 Pod。所以这里的限制拦不住构建任务耗尽节点资源。

默认使用 `resourcesPreset`，生产环境请设置 `resources`。chart 自带的初始化容器用 `defaultInitContainers` 统一设置。

DaemonSet 的副本数等于匹配的节点数，所以不支持水平扩缩。`autoscaling.vpa` 只调整 dockerd 容器；`autoscaling.vpa.updatePolicy.updateMode` 默认是 `Auto`，会驱逐 Pod：期间节点上没有 Docker socket，正在进行的构建会被取消。建议改为 `Off` 或 `Initial`。

### Docker client on the node

只有 socket 没有客户端，节点上还是用不了 Docker。所以初始化容器会把镜像里的 `docker` 客户端复制到节点的 `hostCli.binDir`。它是官方的静态编译版本，不依赖节点的发行版；每次 Pod 启动都会更新，与 dockerd 版本保持一致。

- `hostCli.binDir` 默认是 `/usr/local/bin`。在 Flatcar 等系统上该目录只读，请改为 `/opt/bin`。
- `buildx` 和 `compose` 插件默认不安装，按需打开：

  ```console
  --set hostCli.plugins.buildx=true --set hostCli.plugins.compose=true
  ```

  没有 buildx 时，`docker buildx` 和多平台构建不可用，普通的 `docker build` 不受影响。
- 节点已有客户端、不想被覆盖时，设置 `hostCli.enabled=false`。

### `docker run --init`

使用 `--init` 时，运行时会到**节点**上找 `/usr/local/bin/docker-init`，而这个文件只存在于 dockerd 的镜像里，容器会启动失败：runc 和 crun 报 `/usr/local/bin/docker-init` 不存在，Kata 报 `Invalid path`。

设置 `hostInit.enabled=true` 后，初始化容器会把它复制到节点的同一路径。这个路径由 dockerd 决定，不能修改，也不受 `hostCli.binDir` 影响。

### Plugins registered on the node

Docker 通过 `/etc/docker/plugins` 和 `/usr/lib/docker/plugins` 发现网络插件和卷插件。`hostPluginDirs` 默认把节点上的这两个目录只读挂载进容器，按常规方式在节点上注册的插件（例如 OpenStack Kuryr）不需要额外配置。

目录不存在时会自动创建。插件注册在其他位置时，把路径加进列表；设为 `[]` 则不挂载。

### Paths that must match

下面两个路径出错时，现象都不明显：

- **`hostDataDir` 在 Pod 内和节点上必须是同一个绝对路径。** dockerd 在这个目录下准备容器的根文件系统，再把绝对路径交给节点的 containerd，由后者在节点上解析。路径不一致时，`docker run` 会失败，而且报错不会提到挂载。chart 已按同一路径挂载，自定义时请保持。
- **`hostDockerSocket` 必须在 `hostRunDir` 下面。** socket 只能通过这个挂载到达节点，否则 Pod 正常就绪，节点上却没有 socket。chart 会拒绝这种配置。默认值是 `/run/docker.sock`，在节点上与 `/var/run/docker.sock` 是同一个文件；不要写成 `/var/run/...`，因为镜像里不一定有这个软链接。

### Dedicated storage for the data

要把镜像层移出系统盘，请在节点上把存储挂载到 `hostDataDir`。

使用 ZFS 时有一个陷阱：直接放在 ZFS 文件系统上，overlay2 无法使用，dockerd 会悄悄退回到 `vfs`，每一层都完整复制，又慢又占空间。请改用 **zvol**，在上面建 xfs 或 ext4：

```console
zfs create -V 200G -o compression=lz4 -o volblocksize=16k tank/docker
mkfs.xfs /dev/zvol/tank/docker
# /etc/fstab
/dev/zvol/tank/docker  /var/lib/docker  xfs  defaults,noatime  0 0
```

**不能使用 PVC**，与存储类型无关：

- PVC 由 kubelet 挂载在 `/var/lib/kubelet/pods/...` 下，节点的 `hostDataDir` 里什么也没有，containerd 找不到根文件系统。
- DaemonSet 没有 `volumeClaimTemplates`，一个 PVC 会被所有节点共用；多个 dockerd 写同一个目录会损坏数据。

### Images are not visible to the kubelet

`docker build` 的镜像在 `moby` 命名空间，Pod 使用的镜像在 `k8s.io`，所以 Pod 不能直接使用本地刚构建的镜像。请推送到镜像仓库，或者手动导入：

```console
docker save myimage | ctr -n k8s.io images import -
```

### daemon.json

chart 没有占用的 dockerd 设置都写在 `daemonConfig` 里，会渲染成 `/etc/docker/daemon.json`：

```yaml
daemonConfig:
  insecure-registries:
    - registry.example.com:5000
  registry-mirrors:
    - https://mirror.example.com
  mtu: 1400
```

- 同一个设置不能既是命令行参数又在这个文件里，否则 dockerd 拒绝启动。chart 会检查自己使用的参数（`containerd`、`containerd-namespace`、`containerd-plugins-namespace`、`data-root`、`group`、`hosts`，以及启用指标或 TCP 时的相关参数）和 `extraArgs`，有冲突时直接报错。
- 修改 `daemonConfig` 会滚动重启 DaemonSet，因为 dockerd 只在启动时读取它。
- 不要直接编辑 chart 创建的 ConfigMap：下一次 `helm upgrade` 会把它改回去，而且不会重启 dockerd，配置会在以后某次重启时悄悄变回原样。

要在 release 之外管理这个文件，用 `existingConfigmap` 指定自己的 ConfigMap（需要有 `daemon.json` 键）。这时 `daemonConfig` 不再生效，chart 也不检查内容，每次修改后要自己重启：

```console
kubectl rollout restart daemonset/my-release-dockerd
```

### Host networking and PID namespace

`hostNetwork` 和 `hostPID` 默认开启，请不要关闭：

- 关闭 `hostNetwork` 后，`docker0`、NAT 和发布的端口都只存在于 Pod 内部，节点无法访问。
- 关闭 `hostPID` 后，`docker build` 正常，但 `docker run` 全部失败，因为 dockerd 看不到由节点 containerd 启动的进程。

### Remote API over TCP

需要从节点外访问 Docker API 时（远程 `docker -H`、CI、OpenStack Zun），设置 `tcp.enabled=true`。监听地址默认是节点自己的 IP，端口是 `containerPorts.api`，并要求双向 TLS：客户端必须持有同一个 CA 签发的证书。

服务端证书有两种来源，只能选一种：

- **`tcp.tls.existingCASecret`**（推荐）：包含 `ca.crt` 和 `ca.key` 的 Secret。每次 Pod 启动时，初始化容器会为本节点签发证书，新增节点不需要重新签发。CA 私钥只挂载到这个初始化容器，dockerd 接触不到。
- **`tcp.tls.existingSecret`**：包含 `ca.crt`、`tls.crt` 和 `tls.key` 的 Secret，所有节点共用一张证书，证书的 SAN 必须包含每个节点的地址。

```console
kubectl create secret generic dockerd-tls-ca --from-file=ca.crt --from-file=ca.key
helm upgrade my-release oci://REGISTRY_NAME/REPOSITORY_NAME/dockerd -f my-values.yaml \
  --set tcp.enabled=true --set tcp.tls.existingCASecret=dockerd-tls-ca
docker --tlsverify --tlscacert=ca.crt --tlscert=client.crt --tlskey=client.key -H tcp://<node-ip>:2376 info
```

客户端证书需要自行签发，并带有 `extendedKeyUsage=clientAuth`。

用于 Zun 时，zun-compute 和 zun-wsproxy 的 `[docker]` 段都要设置 `ca_file`、`cert_file`、`key_file`、`api_insecure = false` 和 `docker_remote_api_port = 2376`。

`tcp.tls.enabled=false` 会使用明文。能连上这个端口的人就等于拥有所有节点的 root，请不要在不受信任的网络上使用。

### Metrics

`metrics.enabled=true` 会打开 dockerd 自带的 Prometheus 指标，并创建一个 headless Service；`metrics.serviceMonitor.enabled=true` 再创建 ServiceMonitor，并为每条指标加上 `node` 标签。

这些指标反映 dockerd 自身的状态，例如容器和镜像数量、构建耗时，不包含每个容器的资源用量。

使用主机网络时，`containerPorts.metrics` 会占用每个节点的端口，而且没有认证。不需要远程采集时，把 `metrics.bindAddress` 设为 `127.0.0.1`。

### Garbage collector

`gc` 默认开启，每隔 `gc.interval` 清理一次悬空镜像，再淘汰未使用的镜像，直到缓存小于 `gc.cache`。创建不到 1 小时的镜像会保留。请按节点的可用空间设置 `gc.cache`：磁盘写满时，kubelet 会驱逐与 Docker 无关的 Pod。

使用前需要了解：

- **按 digest 拉取的镜像没有标签，会被当作悬空镜像删除**，下次使用时要重新拉取。以这种方式使用镜像时（例如 OpenStack Zun），请设置 `gc.enabled=false`。
- **退出的容器、未使用的网络和卷不会被清理**，请自己用 `docker container prune` 等命令处理。只有带 `io.drone.expires` 标签（Unix 时间，由 Drone 设置）并且已过期的才会删除，过期的容器即使还在运行也会被终止。
- 它使用 Docker API 1.40，不会自动协商版本。dockerd 要求的最低 API 版本高于 1.40 时，它的所有请求都会被拒绝，缓存不再清理。默认的 Docker 29.8.2 最低版本正好是 1.40；更换 `image.tag` 后，请用 `docker version` 查看 "minimum version"。

### Sharing containerd with the kubelet

重启节点的 containerd，会同时影响 kubelet 的 Pod 和 Docker 的容器。`containerd.namespace` 不能设为 `k8s.io`，否则 kubelet 和 Docker 会互相清理对方的容器，chart 会拒绝这种配置。

### Security

dockerd 是特权容器，等于节点的 root；能打开 `hostDockerSocket` 的用户也一样，因为可以通过它启动特权容器。这与直接在节点上安装 Docker 的风险相同。

- socket 默认只允许 root 使用。要开放给某个组，把 `dockerSocketGroup` 设为该组在节点上的**数字 GID**（用 `getent group docker` 查看）。不能写组名，因为 dockerd 会在自己的容器里解析它。各节点的 GID 可能不同，请先确认一致。
- Pod 不访问 Kubernetes API，没有 RBAC 权限，也不挂载 ServiceAccount token。
- 初始化容器会写入节点的 `hostCli.binDir` 和 `/usr/local/bin`。不需要时，关闭 `hostCli.enabled` 和 `hostInit.enabled`。
- 集群限制特权容器时，请只为这个 chart 的 ServiceAccount 授权（OpenShift 上是 `privileged` SCC），不要放宽整个命名空间。

只需要构建镜像时，可以考虑不需要特权的 BuildKit rootless。

### Diagnostic mode

让 Pod 保持运行，但不启动 dockerd 和垃圾回收容器：

```console
helm upgrade my-release oci://REGISTRY_NAME/REPOSITORY_NAME/dockerd -f my-values.yaml --set diagnosticMode.enabled=true
kubectl exec -it ds/my-release-dockerd -c dockerd -- sh
```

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
| `kubeVersion`            | Override Kubernetes version                                                             | `""`           |
| `nameOverride`           | String to partially override common.names.fullname                                      | `""`           |
| `fullnameOverride`       | String to fully override common.names.fullname                                          | `""`           |
| `namespaceOverride`      | String to fully override common.names.namespace                                         | `""`           |
| `commonLabels`           | Labels to add to all deployed objects                                                   | `{}`           |
| `commonAnnotations`      | Annotations to add to all deployed objects                                              | `{}`           |
| `extraDeploy`            | Array of extra objects to deploy with the release                                       | `[]`           |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden) | `false`        |
| `diagnosticMode.command` | Command to override all containers in the DaemonSet                                     | `["sleep"]`    |
| `diagnosticMode.args`    | Args to override all containers in the DaemonSet                                        | `["infinity"]` |

### Node targeting

| Name                | Description                                                                                                              | Value |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------ | ----- |
| `nodeSelector`      | Node labels for pod assignment. Empty targets every schedulable node                                                     | `{}`  |
| `tolerations`       | Tolerations for pod assignment                                                                                           | `[]`  |
| `affinity`          | Affinity for pod assignment. When nodeSelector is set too, a node has to satisfy both                                    | `{}`  |
| `priorityClassName` | Priority class name. `system-node-critical` is defensible here: workloads on the node may depend on this socket existing | `""`  |
| `schedulerName`     | Name of the k8s scheduler (other than default)                                                                           | `""`  |

### Docker daemon parameters

| Name                                                            | Description                                                                                                                                                                                         | Value                                               |
| --------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------- |
| `image.registry`                                                | Docker image registry                                                                                                                                                                               | `REGISTRY_NAME`                                     |
| `image.repository`                                              | Docker image repository                                                                                                                                                                             | `REPOSITORY_NAME/docker`                            |
| `image.tag`                                                     | Docker image tag. Any tag that ships dockerd; not `-cli` or `-dind-rootless`                                                                                                                        | `29.8.2-dind`                                       |
| `image.digest`                                                  | Docker image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                              | `""`                                                |
| `image.pullPolicy`                                              | Docker image pull policy                                                                                                                                                                            | `IfNotPresent`                                      |
| `image.pullSecrets`                                             | Docker image pull secrets                                                                                                                                                                           | `[]`                                                |
| `image.debug`                                                   | Enable image debug mode. Passes `--debug` to dockerd                                                                                                                                                | `false`                                             |
| `containerd.socket`                                             | Path on the node to the containerd socket the daemon should drive                                                                                                                                   | `/run/containerd/containerd.sock`                   |
| `containerd.namespace`                                          | containerd namespace for Docker's containers. Keep it away from `k8s.io`, which is the kubelet's                                                                                                    | `moby`                                              |
| `containerd.pluginNamespace`                                    | containerd namespace for Docker's plugins                                                                                                                                                           | `plugins.moby`                                      |
| `hostDataDir`                                                   | Node directory for Docker's data (images, layers, volumes, build cache)                                                                                                                             | `/var/lib/docker`                                   |
| `hostDockerSocket`                                              | Node path for the Docker API socket. Must be under `hostRunDir`                                                                                                                                     | `/run/docker.sock`                                  |
| `dockerSocketGroup`                                             | Numeric GID to own the API socket. Empty leaves it root-only                                                                                                                                        | `""`                                                |
| `hostRunDir`                                                    | Node directory holding runtime sockets, mounted so that both the containerd socket above and the published Docker socket are shared with the node                                                   | `/run`                                              |
| `hostCli.enabled`                                               | Copy the Docker client out of the daemon image onto the node                                                                                                                                        | `true`                                              |
| `hostCli.binDir`                                                | Node directory to place the `docker` binary in. It must be on the node's PATH; use /opt/bin on Flatcar and other images whose /usr is read-only                                                     | `/usr/local/bin`                                    |
| `hostCli.plugins.buildx`                                        | Install the buildx CLI plugin on the node                                                                                                                                                           | `false`                                             |
| `hostCli.plugins.compose`                                       | Install the compose CLI plugin on the node                                                                                                                                                          | `false`                                             |
| `hostCli.plugins.dir`                                           | Node directory for CLI plugins. The client searches this path regardless of where its own binary sits                                                                                               | `/usr/local/libexec/docker/cli-plugins`             |
| `hostInit.enabled`                                              | Copy docker-init out of the daemon image to the same path on the node, so that `docker run --init` works                                                                                            | `false`                                             |
| `defaultInitContainers.resourcesPreset`                         | Set init containers' resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if defaultInitContainers.resources is set | `nano`                                              |
| `defaultInitContainers.resources`                               | Set init containers' requests and limits for different resources like CPU or memory                                                                                                                 | `{}`                                                |
| `defaultInitContainers.containerSecurityContext.enabled`        | Enabled init containers' Security Context                                                                                                                                                           | `true`                                              |
| `defaultInitContainers.containerSecurityContext.seLinuxOptions` | Set SELinux options in init containers                                                                                                                                                              | `{}`                                                |
| `defaultInitContainers.containerSecurityContext.runAsUser`      | Set init containers' Security Context runAsUser                                                                                                                                                     | `0`                                                 |
| `defaultInitContainers.containerSecurityContext.runAsNonRoot`   | Set init containers' Security Context runAsNonRoot                                                                                                                                                  | `false`                                             |
| `hostNetwork`                                                   | Run the daemon in the node's network namespace                                                                                                                                                      | `true`                                              |
| `hostPID`                                                       | Share the node's PID namespace. Required - the daemon resolves container PIDs that only exist there                                                                                                 | `true`                                              |
| `dnsPolicy`                                                     | Pod DNS policy. ClusterFirstWithHostNet is required for name resolution to work on host network                                                                                                     | `ClusterFirstWithHostNet`                           |
| `containerPorts.api`                                            | Port for the Docker API over TCP, when `tcp.enabled` is true. 2376 is Docker's conventional TLS port, 2375 its plaintext one                                                                        | `2376`                                              |
| `containerPorts.metrics`                                        | Port for the metrics endpoint, when `metrics.enabled` is true                                                                                                                                       | `9323`                                              |
| `hostPluginDirs`                                                | Node directories holding plugin specs, mounted read-only into the daemon. Defaults to Docker's own search paths                                                                                     | `["/etc/docker/plugins","/usr/lib/docker/plugins"]` |
| `daemonConfig`                                                  | Contents of /etc/docker/daemon.json, as a map. The shipped default is in values.yaml, annotated setting by setting                                                                                  | `{...}`                                             |
| `existingConfigmap`                                             | Name of an existing ConfigMap holding daemon.json. Mutually exclusive with `daemonConfig`                                                                                                           | `""`                                                |
| `extraArgs`                                                     | Extra flags appended to the `dockerd` command line. A setting must not be here and in `daemonConfig` at the same time                                                                               | `[]`                                                |
| `command`                                                       | Override default container command. Skips the image entrypoint, and with it the iptables detection and docker-init injection it performs                                                            | `[]`                                                |
| `args`                                                          | Override the whole dockerd argument list. Takes precedence over every flag this chart builds                                                                                                        | `[]`                                                |
| `lifecycleHooks`                                                | for the Docker container(s) to automate configuration before or after startup                                                                                                                       | `{}`                                                |
| `extraEnvVars`                                                  | Array with extra environment variables to add to the Docker container                                                                                                                               | `[]`                                                |
| `extraEnvVarsCM`                                                | Name of existing ConfigMap containing extra env vars                                                                                                                                                | `""`                                                |
| `extraEnvVarsSecret`                                            | Name of existing Secret containing extra env vars                                                                                                                                                   | `""`                                                |

### Remote API parameters

| Name                       | Description                                                                                                                    | Value   |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------ | ------- |
| `tcp.enabled`              | Open a TCP listener for the Docker API on each node                                                                            | `false` |
| `tcp.bindAddress`          | Address to bind. Empty binds the node's own IP (status.hostIP)                                                                 | `""`    |
| `tcp.tls.enabled`          | Require mutual TLS on the listener                                                                                             | `true`  |
| `tcp.tls.existingCASecret` | Secret with `ca.crt` and `ca.key`; each node's server certificate is issued from it at startup                                 | `""`    |
| `tcp.tls.existingSecret`   | Secret with `ca.crt`, `tls.crt` and `tls.key` covering every node. Mutually exclusive with existingCASecret                    | `""`    |
| `tcp.tls.extraSANs`        | Extra subject alternative names for issued certificates, e.g. a DNS name clients use (`DNS:docker.example.com`, `IP:10.0.0.5`) | `[]`    |
| `tcp.tls.certValidityDays` | Validity of issued server certificates. They are reissued on every pod start                                                   | `365`   |

### Metrics parameters

| Name                                       | Description                                                                                                                                                    | Value     |
| ------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------- |
| `metrics.enabled`                          | Serve Prometheus metrics from the daemon                                                                                                                       | `false`   |
| `metrics.bindAddress`                      | Address the metrics endpoint binds to. 127.0.0.1 keeps it node-local, and unreachable by a Prometheus running elsewhere                                        | `0.0.0.0` |
| `metrics.service.enabled`                  | Create a headless Service for the metrics endpoint                                                                                                             | `true`    |
| `metrics.service.ports.metrics`            | Metrics service port. Clients of a headless service connect to the pods, so keep it equal to `containerPorts.metrics` unless they resolve the port by its name | `9323`    |
| `metrics.service.annotations`              | Additional custom annotations for the metrics service                                                                                                          | `{}`      |
| `metrics.serviceMonitor.enabled`           | Create a ServiceMonitor for the Prometheus Operator                                                                                                            | `false`   |
| `metrics.serviceMonitor.namespace`         | Namespace for the ServiceMonitor. Defaults to the release namespace                                                                                            | `""`      |
| `metrics.serviceMonitor.labels`            | Extra labels for the ServiceMonitor, usually what your Prometheus selects on                                                                                   | `{}`      |
| `metrics.serviceMonitor.selector`          | Prometheus instance selector labels, added to the labels that select the metrics service                                                                       | `{}`      |
| `metrics.serviceMonitor.jobLabel`          | Service label to use as the job name                                                                                                                           | `""`      |
| `metrics.serviceMonitor.honorLabels`       | Keep the target's labels when they collide with the server's                                                                                                   | `false`   |
| `metrics.serviceMonitor.interval`          | Scrape interval. Prometheus' own default when empty                                                                                                            | `""`      |
| `metrics.serviceMonitor.scrapeTimeout`     | Scrape timeout. Prometheus' own default when empty                                                                                                             | `""`      |
| `metrics.serviceMonitor.relabelings`       | RelabelConfigs applied before scraping, after the chart's own rule that adds a `node` label                                                                    | `[]`      |
| `metrics.serviceMonitor.metricRelabelings` | MetricRelabelConfigs applied before ingestion                                                                                                                  | `[]`      |

### Garbage collector parameters

| Name                                                   | Description                                                                                                                                                                                                             | Value                                                                     |
| ------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| `gc.enabled`                                           | Deploy the Drone garbage collector as a sidecar                                                                                                                                                                         | `true`                                                                    |
| `gc.image.registry`                                    | Drone GC image registry                                                                                                                                                                                                 | `REGISTRY_NAME`                                                           |
| `gc.image.repository`                                  | Drone GC image repository                                                                                                                                                                                               | `REPOSITORY_NAME/drone/gc`                                                |
| `gc.image.tag`                                         | Drone GC image tag. Upstream only ever published one semver tag (1.0.0, from 2019), so this points at `latest` - see the digest below                                                                                   | `latest`                                                                  |
| `gc.image.digest`                                      | Drone GC image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                | `sha256:92265ac9bdeb3a0b897c91d108089d3161695a04755808bf60766dfe15d41799` |
| `gc.image.pullPolicy`                                  | Drone GC image pull policy                                                                                                                                                                                              | `IfNotPresent`                                                            |
| `gc.image.pullSecrets`                                 | Drone GC image pull secrets                                                                                                                                                                                             | `[]`                                                                      |
| `gc.interval`                                          | How often to collect. Accepts a Go duration                                                                                                                                                                             | `5m`                                                                      |
| `gc.cache`                                             | Maximum image cache size. Images are evicted, least-frequently-used first, until the cache fits. Size it against the node's free disk, not against the whole disk                                                       | `5gb`                                                                     |
| `gc.ignoreImages`                                      | Images never removed, comma-separated. Globs are supported. Useful for base images every build starts from                                                                                                              | `""`                                                                      |
| `gc.ignoreContainers`                                  | Container names never removed, comma-separated. Globs are supported                                                                                                                                                     | `""`                                                                      |
| `gc.debug`                                             | Enable debug logging in the collector                                                                                                                                                                                   | `false`                                                                   |
| `gc.debugPretty`                                       | Pretty-print the collector logs                                                                                                                                                                                         | `false`                                                                   |
| `gc.debugColor`                                        | Colourise the collector logs                                                                                                                                                                                            | `false`                                                                   |
| `gc.extraEnvVars`                                      | Array with extra environment variables to add to the collector container                                                                                                                                                | `[]`                                                                      |
| `gc.extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the collector container                                                                                                                                    | `[]`                                                                      |
| `gc.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if gc.resources is set (gc.resources is recommended for production). | `nano`                                                                    |
| `gc.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                       | `{}`                                                                      |
| `gc.containerSecurityContext.enabled`                  | Enabled containers' Security Context                                                                                                                                                                                    | `true`                                                                    |
| `gc.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                        | `{}`                                                                      |
| `gc.containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser. Must be able to read the Docker socket, which is root-owned                                                                                                                 | `0`                                                                       |
| `gc.containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                                                           | `false`                                                                   |
| `gc.containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                                             | `false`                                                                   |
| `gc.containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                                 | `true`                                                                    |
| `gc.containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                                               | `false`                                                                   |
| `gc.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                      | `["ALL"]`                                                                 |
| `gc.containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                                                        | `RuntimeDefault`                                                          |

### DaemonSet parameters

| Name                                                | Description                                                                                                                                                                                                       | Value           |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------- |
| `updateStrategy.type`                               | DaemonSet update strategy                                                                                                                                                                                         | `RollingUpdate` |
| `updateStrategy.rollingUpdate.maxUnavailable`       | Maximum number of nodes updated at once. Each restart briefly removes the Docker socket from that node                                                                                                            | `1`             |
| `revisionHistoryLimit`                              | The number of old history to retain to allow rollback                                                                                                                                                             | `10`            |
| `hostAliases`                                       | Pod host aliases                                                                                                                                                                                                  | `[]`            |
| `podLabels`                                         | Extra labels for pods                                                                                                                                                                                             | `{}`            |
| `podAnnotations`                                    | Extra annotations for pods                                                                                                                                                                                        | `{}`            |
| `automountServiceAccountToken`                      | Mount Service Account token in pod. Nothing in this chart calls the Kubernetes API                                                                                                                                | `false`         |
| `terminationGracePeriodSeconds`                     | Grace period on SIGTERM. The daemon does not wait for running work, so this only bounds a hung shutdown                                                                                                           | `120`           |
| `podSecurityContext.enabled`                        | Enable pod security context                                                                                                                                                                                       | `true`          |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                | `Always`        |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                    | `[]`            |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                       | `[]`            |
| `podSecurityContext.fsGroup`                        | Group ID for the pod's volumes                                                                                                                                                                                    | `0`             |
| `containerSecurityContext.enabled`                  | Enable container security context                                                                                                                                                                                 | `true`          |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                  | `{}`            |
| `containerSecurityContext.runAsUser`                | User ID for the container                                                                                                                                                                                         | `0`             |
| `containerSecurityContext.runAsNonRoot`             | Run container as non-root                                                                                                                                                                                         | `false`         |
| `containerSecurityContext.privileged`               | Run container as privileged. The daemon does not start without it                                                                                                                                                 | `true`          |
| `containerSecurityContext.readOnlyRootFilesystem`   | Mount the container root filesystem read-only                                                                                                                                                                     | `false`         |
| `containerSecurityContext.allowPrivilegeEscalation` | Allow privilege escalation                                                                                                                                                                                        | `true`          |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production). | `medium`        |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                 | `{}`            |
| `startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                                                               | `true`          |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                            | `10`            |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                   | `10`            |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                  | `10`            |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                | `30`            |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                | `1`             |
| `livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                                                              | `true`          |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                           | `60`            |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                  | `30`            |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                 | `15`            |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                               | `5`             |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                               | `1`             |
| `readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                                                             | `true`          |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                          | `15`            |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                 | `15`            |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                | `10`            |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                              | `5`             |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                              | `1`             |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                                                | `{}`            |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                               | `{}`            |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                              | `{}`            |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the pods                                                                                                                                                  | `[]`            |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the Docker container                                                                                                                                 | `[]`            |
| `initContainers`                                    | Add additional init containers to the pods                                                                                                                                                                        | `[]`            |
| `sidecars`                                          | Add additional sidecar containers to the pods                                                                                                                                                                     | `[]`            |
| `extraPodSpec`                                      | Optionally specify extra PodSpec                                                                                                                                                                                  | `{}`            |

### Other Parameters

| Name                                          | Description                                                                                                                                                            | Value   |
| --------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `autoscaling.vpa.enabled`                     | Enable VPA                                                                                                                                                             | `false` |
| `autoscaling.vpa.annotations`                 | Annotations for VPA resource                                                                                                                                           | `{}`    |
| `autoscaling.vpa.controlledResources`         | VPA List of resources that the vertical pod autoscaler can control. Defaults to cpu and memory                                                                         | `[]`    |
| `autoscaling.vpa.maxAllowed`                  | VPA Max allowed resources for the pod                                                                                                                                  | `{}`    |
| `autoscaling.vpa.minAllowed`                  | VPA Min allowed resources for the pod                                                                                                                                  | `{}`    |
| `autoscaling.vpa.updatePolicy.updateMode`     | Autoscaling update policy Specifies whether recommended updates are applied when a Pod is started and whether recommended updates are applied during the life of a Pod | `Auto`  |
| `serviceAccount.create`                       | Enable creation of ServiceAccount for the pods                                                                                                                         | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use. If not set and create is true, a name is generated using the common.names.fullname template                                     | `""`    |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                                                                                                                   | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created                                                                                                 | `false` |

用 `--set key=value[,key=value]` 指定参数。标签的值必须是字符串，所以 `nodeSelector` 要用 `--set-string`：

```console
helm install my-release oci://REGISTRY_NAME/REPOSITORY_NAME/dockerd \
  --set-string nodeSelector."docker\.io/daemon"=true \
  --set gc.cache=20gb
```

也可以用 YAML 文件：

```console
helm install my-release -f values.yaml oci://REGISTRY_NAME/REPOSITORY_NAME/dockerd
```

## Troubleshooting

**`docker run` 全部失败，报 `bind-mount /proc/<pid>/ns/net -> /var/run/docker/netns/...: no such file or directory`**：`hostPID` 被关闭，请恢复为 `true`。

**Pod 已就绪，但节点上的 `docker` 报 "cannot connect to the Docker daemon"**：socket 没有出现在节点上。检查 `hostRunDir` 是否是节点真正的运行时目录。

**`docker run` 报根文件系统或路径错误**：`hostDataDir` 在 Pod 内和节点上的路径不一致。

**dockerd 反复重启，报 "directives are specified both as a flag and in the configuration file"**：同一个设置既在命令行又在 `daemon.json` 里。使用 `existingConfigmap` 时，chart 不检查这种冲突。

**`docker` 看不到 kubelet 拉取的镜像，或者反过来**：正常现象，两者使用不同的 containerd 命名空间。

**启动日志里有 `Failed to find nft tool`**：`docker info` 显示 `firewall=iptables`（默认）时可以忽略。

**升级时已发布的端口中断约 25 秒**：`userland-proxy` 被打开了。docker-proxy 随 Pod 退出，要等新 Pod 启动后才恢复。默认值 `false` 时，中断约 1 秒。

**升级时构建被中断**：dockerd 退出时会取消正在进行的构建，延长 `terminationGracePeriodSeconds` 没有用。正在运行的容器不受影响，因为默认开启了 `live-restore`。请选择合适的时间升级，并让 `maxUnavailable` 保持为 1。

**用过 1.4.2 或更早版本的节点上有 `/sys/fs/cgroup/init`**：旧版本镜像自带的 `dind` 脚本改动了节点的根 cgroup，1.4.3 起已修复。遗留的 cgroup 没有影响，要清理时在节点上执行：

```console
for p in $(cat /sys/fs/cgroup/init/cgroup.procs); do echo "$p" > /sys/fs/cgroup/cgroup.procs; done
rmdir /sys/fs/cgroup/init
```

## Upgrading

### To 2.0.0

以下参数改名，命名与其他 Bitnami chart 一致：

| 旧名字 | 新名字 |
| --- | --- |
| `dataRoot` | `hostDataDir` |
| `dockerSocket` | `hostDockerSocket` |
| `tcp.port` | `containerPorts.api` |
| `metrics.port` | `containerPorts.metrics`，Service 端口是 `metrics.service.ports.metrics` |

设置了旧名字时，升级会报错并列出对应的新名字，不会默默忽略。默认值都没有变。

从 1.x 升级时不要使用 `--reuse-values`：它会带入旧版本的默认值，同样会报错。请用 `-f` 传入自己的 values 文件。

其他变化：

- 删除 `metrics.service.type`：这个 Service 一直是 headless，设为其他类型只会得到无效配置。
- 修复只启用 `hostInit`、不启用 `hostCli` 时无法部署的问题。
- VPA 不再调整垃圾回收和 sidecar 容器；`updateMode` 设为 `Off` 时不再被 API 拒绝。
- `extraArgs` 与 `daemonConfig` 冲突，或者 `hostDockerSocket`、`containerd.socket` 不在 `hostRunDir` 下时，会直接报错。
- 同一个注解或标签在通用设置和单独设置里都出现时，以单独设置为准。
- 修复诊断模式下垃圾回收容器反复崩溃的问题。
- 新增 `schedulerName`、`defaultInitContainers`、`metrics.serviceMonitor.selector`、`global.security.allowInsecureImages` 和更多 `podSecurityContext` 参数。

升级会滚动重启 dockerd。正在运行的容器不受影响（`live-restore`），正在进行的构建会被取消。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

This chart began as a rewrite of [peterwwillis/helm-docker-in-docker](https://github.com/peterwwillis/helm-docker-in-docker) (BSD-2-Clause-Patent).

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
