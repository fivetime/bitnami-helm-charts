<!--- app-name: Envoy -->

# Envoy packaged by Broadcom

Envoy 是高性能的四层和七层代理。这个 chart 只部署 Envoy 数据面，监听器、路由、集群和证书都由外部的 xDS 控制面下发。

[Overview of Envoy](https://www.envoyproxy.io)

## TL;DR

```console
helm install envoy oci://REGISTRY_NAME/REPOSITORY_NAME/envoy --set controlPlane.host=CONTROL_PLANE_HOST
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字，大写的值换成自己的。

## Introduction

Envoy 启动后，用 gRPC ADS 连接 `controlPlane.host`，之后的配置变更随时生效，不需要重启。

**这不是 Envoy Gateway**：不包含控制面，也不支持 Kubernetes Gateway API。

镜像使用 Envoy 官方的 distroless 版本。

## Prerequisites

- Kubernetes 1.25+，建议 1.30+（见 [Rolling updates](#rolling-updates)）
- Helm 3.8.0+
- 支持 ADS 和 v3 API 的 xDS 控制面，例如用 [go-control-plane](https://github.com/envoyproxy/go-control-plane) 或 [java-control-plane](https://github.com/envoyproxy/java-control-plane) 开发的程序

## Installing the Chart

```console
helm install envoy oci://REGISTRY_NAME/REPOSITORY_NAME/envoy --set controlPlane.host=xds.example.com --set controlPlane.port=18000
```

控制面需要下发一个监听 `0.0.0.0:10000` 的监听器。Pod 收到配置后才会就绪：

```console
kubectl get pods --selector app.kubernetes.io/instance=envoy
```

## Uninstalling the Chart

```console
helm uninstall envoy
```

## Configuration and installation details

### Ports

监听器由控制面决定，chart 里的端口必须和它一致。默认只有一个 `containerPorts.http`（10000），对应 Service 的 80 端口。增加 HTTPS 和 HTTP/3：

```yaml
extraContainerPorts:
  - name: https
    containerPort: 10443
  - name: http3
    containerPort: 10443
    protocol: UDP
service:
  extraPorts:
    - name: https
      port: 443
      targetPort: https
    - name: http3
      port: 443
      targetPort: http3
      protocol: UDP
```

9901 和 9902 已被管理接口和探针占用，控制面不要使用。

### Control plane outages

- **正在运行的 Pod** 继续使用最后收到的配置。
- **新启动的 Pod** 保持未就绪，一直等到控制面恢复，不会反复重启。滚动更新也会停在这里，旧的 Pod 继续服务。

`controlPlane.initialFetchTimeout` 改成其他值（例如 `15s`）时，新 Pod 等待超时后，**没有配置也会就绪**，并开始接收流量。

### TLS to the control plane

控制面会下发证书私钥时，请使用 TLS：

```console
kubectl create secret generic envoy-xds --from-file=ca.crt --from-file=tls.crt --from-file=tls.key
```

```yaml
controlPlane:
  host: xds.example.com
  tls:
    enabled: true
    existingSecret: envoy-xds
    # Only for mutual TLS
    certFilename: tls.crt
    certKeyFilename: tls.key
```

- 控制面的证书必须包含 `controlPlane.host`，也可以用 `controlPlane.tls.serverName` 指定另一个名字或 IP。
- 默认支持 TLS 1.2 和 1.3，优先用 1.3。只允许 1.3 时，设 `controlPlane.tls.minProtocolVersion: TLSv1_3`。
- Secret 更新后，Envoy 会自动加载新证书，下次连接时使用，不需要重启。

### Node identity

控制面可以按 `node.id` 和 `node.cluster` 下发不同的配置。默认的 ID 是 Pod 名，cluster 是 release 的完整名字。设置 `node.id` 后，所有副本使用同一个 ID。

### Custom configuration

除了控制面下发的配置，还可以修改启动配置：

- **增加静态的监听器或集群**：使用 `extraStaticListeners` 和 `extraStaticClusters`。
- **修改其他设置**：使用 `overrideConfiguration`，它会合并到生成的配置里。其中的列表会**整个替换**原来的列表，所以不要用它增加集群或监听器。
- **完全自己写**：使用 `existingConfigMap`，键是 `envoy.yaml`。必须在 `containerPorts.metrics` 上提供 `/ready`、`/healthz` 和 `/stats/prometheus`，否则要自定义探针。

例如，增加一个静态集群，并设置区域：

```yaml
extraStaticClusters:
  - name: otel
    type: STRICT_DNS
    load_assignment:
      cluster_name: otel
      endpoints:
        - lb_endpoints:
            - endpoint:
                address:
                  socket_address:
                    address: otel-collector.monitoring
                    port_value: 4317
overrideConfiguration:
  node:
    locality:
      zone: az1
```

### Admin interface

管理接口可以查看全部配置，也可以停止 Envoy，而且没有认证，所以只监听 Pod 内的 `127.0.0.1`。需要时用端口转发访问：

```console
kubectl port-forward deploy/envoy 9901:9901
curl http://127.0.0.1:9901/config_dump
```

如果 Envoy 会转发到由他人填写的地址，建议改用 Unix socket。这样 Pod 内没有通往管理接口的 TCP 端口，后端地址即使填成 `127.0.0.1` 也访问不到它（NetworkPolicy 管不到 Pod 内的回环地址）：

```yaml
admin:
  socketPath: /run/envoy/admin.sock
extraVolumes:
  - name: admin-socket
    emptyDir: {}
extraVolumeMounts:
  - name: admin-socket
    mountPath: /run/envoy
```

- 探针和指标不受影响，仍使用 9902 端口。
- 不能再用端口转发访问。Envoy 镜像里没有 HTTP 客户端，要在 `sidecars` 里加一个挂载同一目录的容器，然后执行 `curl --unix-socket /run/envoy/admin.sock http://localhost/config_dump`。
- `admin.socketMode` 默认是 `"0600"`，只有相同用户（默认 UID 101）的容器可以访问。sidecar 使用其他用户、但属于 `fsGroup` 时，改为 `"0660"`。
- 使用 `existingConfigMap` 时，这两个参数不起作用。

### Rolling updates

删除 Pod 时，Envoy 会先继续服务 `preStopSleepSeconds` 秒（默认 15），等负载均衡把它摘除，然后**立即退出，不等待未完成的请求**。

- 请求可能超过 15 秒时，请调大 `preStopSleepSeconds` 和 `terminationGracePeriodSeconds`。
- 复用长连接的客户端仍可能遇到个别请求失败，请开启客户端的重试。
- 这个功能需要 Kubernetes 1.30。更早的版本请用 `lifecycleHooks`，并换成带 shell 的镜像。

### Persistent access logs

默认的 Deployment 没有持久卷，Pod 删除后，写到文件的访问日志就没了。日志不能丢时（例如用来计费），改用 StatefulSet，每个副本有自己的卷：

```yaml
kind: StatefulSet
persistence:
  enabled: true
  size: 20Gi
```

- 卷挂载在 `/var/log/envoy`，在 Pod 里的名字是 `logs`。写哪个文件由控制面下发的监听器决定。
- Pod 删除、重建后仍用原来的卷。缩容和卸载默认也保留卷，要自动删除请设置 `persistentVolumeClaimRetentionPolicy`。
- 缩容后，留在卷里的日志要等扩容回来才会继续发送。使用 HPA 时要注意。
- 节点失联时，StatefulSet 不会自动在别的节点重建 Pod，要先确认节点已停机，再强制删除 Pod。
- 日志不会自动轮转或清理，写满后会丢日志，请由发送日志的容器负责。

发送日志的容器写在 `initContainers` 里，并设 `restartPolicy: Always`（原生 sidecar，需要 Kubernetes 1.29）。它在 Envoy 之前启动，在 Envoy **退出之后**才收到停止信号，所以能发完最后的日志：

```yaml
initContainers:
  - name: log-shipper
    image: example.com/log-shipper:1.0.0
    restartPolicy: Always
    securityContext:
      runAsUser: 101
    volumeMounts:
      - name: logs
        mountPath: /var/log/envoy
```

- 所有容器共用 `terminationGracePeriodSeconds`（默认 60 秒），`preStopSleepSeconds` 也算在内。
- 停止信号由镜像决定，不一定是 `TERM`。例如 nginx 镜像用的是 `QUIT`。没有处理它的程序会一直等到时限结束。
- 需要管理接口时，再挂载 `admin.socketPath` 所在的卷，见 [Admin interface](#admin-interface)。

⚠ 已有的 release 从 Deployment 改为 StatefulSet 时会短暂中断：Helm 建好 StatefulSet 就删除旧的 Deployment，不等新的 Pod 就绪。旧 Pod 只会再服务 `preStopSleepSeconds` 秒。实测中断约 4 秒；创建卷或拉镜像慢时会更久。不能中断时，请另装一个 release，再把流量切过去。

`podManagementPolicy` 和 `persistence` 里卷的参数安装后不能再改。要改时，先用 `kubectl delete statefulset --cascade=orphan` 删除 StatefulSet（Pod 和卷会保留），再升级。已有的卷不会随之改变。

### Resource requests and limits

`resourcesPreset` 只适合测试，生产环境请设置 `resources`。

- **CPU**：工作线程数默认由 CPU 限制决定，可以用 `concurrency` 指定。
- **内存**：每个副本最多接受 50000 个连接，超过后拒绝新连接。请按内存限制调整 `overloadManager.maxActiveDownstreamConnections`。

### Prometheus metrics

`metrics.enabled=true` 时，指标在 Service `envoy-metrics` 的 `/stats/prometheus` 上提供。安装了 Prometheus Operator 时，再设置 `metrics.serviceMonitor.enabled=true`。

控制面断开不影响已有的流量，容易被忽略，建议设置告警：

```yaml
metrics:
  enabled: true
  serviceMonitor:
    enabled: true
  prometheusRule:
    enabled: true
    rules:
      - alert: EnvoyControlPlaneDisconnected
        expr: envoy_control_plane_connected_state{namespace="{{ include "common.names.namespace" . }}"} == 0
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: Envoy is not connected to its control plane
```

还没有收到过配置的 Pod 不提供指标，请另外对未就绪的 Pod 设置告警。

### Network policy

默认允许所有来源。`networkPolicy.allowExternal=false` 时，只有带标签 `envoy-client: "true"` 的 Pod 可以访问，其他命名空间用 `networkPolicy.ingressNSMatchLabels` 放行。指标端口也受这个限制。

`networkPolicy.allowExternalEgress=false` 时，只允许 DNS 和控制面，**后端服务要用 `networkPolicy.extraEgress` 放行**。

### Images

- `distroless-v1.40.2`：默认，没有 shell。
- `v1.40.2`：带 shell。
- `contrib-distroless-v1.40.2`、`contrib-v1.40.2`：包含更多扩展。

`diagnosticMode.enabled=true` 时，会自动去掉标签里的 `distroless-`，以便打开 shell。用 `image.digest` 指定镜像时不会替换。

### Private registry

镜像放在私有仓库时，用 `global.imageRegistry` 或 `image.registry` 修改地址，用 `image.pullSecrets` 指定凭据。

### Pod affinity

默认尽量把副本分散到不同的节点。可以用 `podAffinityPreset`、`podAntiAffinityPreset` 和 `nodeAffinityPreset` 调整，或者用 `affinity` 完全自定义。

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.defaultStorageClass`                          | Global default StorageClass for Persistent Volume(s)                                                                                                                                                                                                                                                                                                                | `""`    |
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
| `diagnosticMode.command` | Command to override all containers                                                      | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers                                                         | `["infinity"]`  |

### Envoy parameters

| Name                                                | Description                                                                                                                                                                                | Value                   |
| --------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------- |
| `image.registry`                                    | Envoy image registry                                                                                                                                                                       | `REGISTRY_NAME`         |
| `image.repository`                                  | Envoy image repository                                                                                                                                                                     | `REPOSITORY_NAME/envoy` |
| `image.digest`                                      | Envoy image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                      | `""`                    |
| `image.pullPolicy`                                  | Envoy image pull policy                                                                                                                                                                    | `IfNotPresent`          |
| `image.pullSecrets`                                 | Envoy image pull secrets                                                                                                                                                                   | `[]`                    |
| `image.debug`                                       | Log the xDS and upstream components of Envoy at level debug                                                                                                                                | `false`                 |
| `controlPlane.host`                                 | Host name or IP address of the control plane. Required unless `existingConfigMap` is set                                                                                                   | `""`                    |
| `controlPlane.port`                                 | gRPC port of the control plane                                                                                                                                                             | `18000`                 |
| `controlPlane.apiType`                              | ADS protocol. Allowed values: `DELTA_GRPC` (incremental) or `GRPC` (state of the world)                                                                                                    | `DELTA_GRPC`            |
| `controlPlane.clusterType`                          | How to resolve the host. Allowed values: `STRICT_DNS` or `LOGICAL_DNS`                                                                                                                     | `STRICT_DNS`            |
| `controlPlane.connectTimeout`                       | Timeout of the connection to the control plane                                                                                                                                             | `5s`                    |
| `controlPlane.initialFetchTimeout`                  | How long to wait for the first listeners and clusters. With `0s` a pod only becomes ready after it has received them. With any other value it becomes ready without them after the timeout | `0s`                    |
| `controlPlane.keepalive.interval`                   | Interval of the HTTP/2 pings                                                                                                                                                               | `30s`                   |
| `controlPlane.keepalive.timeout`                    | Time without a response after which the connection is closed                                                                                                                               | `5s`                    |
| `controlPlane.tls.enabled`                          | Connect to the control plane with TLS. Use it if the control plane sends private keys                                                                                                      | `false`                 |
| `controlPlane.tls.existingSecret`                   | Name of the Secret with the certificates. Envoy reloads them when they change                                                                                                              | `""`                    |
| `controlPlane.tls.certCAFilename`                   | Key of the CA certificate that signed the certificate of the control plane                                                                                                                 | `ca.crt`                |
| `controlPlane.tls.certFilename`                     | Key of the client certificate, for mutual TLS                                                                                                                                              | `""`                    |
| `controlPlane.tls.certKeyFilename`                  | Key of the private key of the client certificate, for mutual TLS                                                                                                                           | `""`                    |
| `controlPlane.tls.serverName`                       | Name or IP address that must be in the certificate of the control plane. Defaults to `controlPlane.host`                                                                                   | `""`                    |
| `controlPlane.tls.minProtocolVersion`               | Lowest TLS version for the control plane: `TLSv1_2` or `TLSv1_3`                                                                                                                           | `TLSv1_2`               |
| `controlPlane.tls.maxProtocolVersion`               | Highest TLS version for the control plane: `TLSv1_2` or `TLSv1_3`. The default of Envoy itself would be TLS 1.2                                                                            | `TLSv1_3`               |
| `node.id`                                           | Envoy node ID, the same for all replicas. Defaults to the name of the pod                                                                                                                  | `""`                    |
| `node.cluster`                                      | Envoy node cluster. Defaults to the full name of the release                                                                                                                               | `""`                    |
| `extraStaticListeners`                              | Listeners to add to the static ones of the generated configuration                                                                                                                         | `[]`                    |
| `extraStaticClusters`                               | Clusters to add to the static ones of the generated configuration, for example for tracing                                                                                                 | `[]`                    |
| `overrideConfiguration`                             | Values to merge into the generated configuration. A list replaces the whole generated list                                                                                                 | `{}`                    |
| `existingConfigMap`                                 | Name of a ConfigMap with the whole configuration in the key `envoy.yaml`. The parameters above are not used then                                                                           | `""`                    |
| `admin.socketPath`                                  | Path of a Unix socket for the admin interface, instead of the port `containerPorts.admin`. Its folder must exist and be writable, see `extraVolumes` and `extraVolumeMounts`               | `""`                    |
| `admin.socketMode`                                  | Permissions of the Unix socket, in octal and in quotes                                                                                                                                     | `0600`                  |
| `overloadManager.enabled`                           | Limit the number of downstream connections                                                                                                                                                 | `true`                  |
| `overloadManager.maxActiveDownstreamConnections`    | Maximum number of downstream connections of each replica. Adapt it to the memory limit                                                                                                     | `50000`                 |
| `logLevel`                                          | Envoy log level. Allowed values: `trace`, `debug`, `info`, `warning`, `error`, `critical` or `off`                                                                                         | `info`                  |
| `concurrency`                                       | Number of worker threads. By default Envoy uses the CPU limit of the container, or the number of CPUs of the node                                                                          | `""`                    |
| `drainTimeSeconds`                                  | Time to drain the connections of a listener that the control plane changes or removes. It has no effect when a pod stops                                                                   | `30`                    |
| `preStopSleepSeconds`                               | Time that Envoy keeps serving after the pod is deleted, until the load balancers stop using it. Requires Kubernetes 1.30. Not used if `lifecycleHooks` is set                              | `15`                    |
| `kind`                                              | Use a Deployment or a StatefulSet. With a StatefulSet each replica can have a volume of its own, see `persistence`                                                                         | `Deployment`            |
| `replicaCount`                                      | Number of Envoy replicas to deploy                                                                                                                                                         | `2`                     |
| `minReadySeconds`                                   | Time that a new pod must be ready before the next one is replaced                                                                                                                          | `0`                     |
| `revisionHistoryLimit`                              | The number of old history to retain to allow rollback                                                                                                                                      | `10`                    |
| `podManagementPolicy`                               | Start and scale the pods of the StatefulSet at once (`Parallel`) or one after the other (`OrderedReady`). Updates always replace one after the other                                       | `Parallel`              |
| `updateStrategy.type`                               | Update strategy type: `RollingUpdate`, or `Recreate` for a Deployment, or `OnDelete` for a StatefulSet                                                                                     | `RollingUpdate`         |
| `updateStrategy.rollingUpdate`                      | Rolling update configuration parameters                                                                                                                                                    | `{}`                    |
| `containerPorts.http`                               | Container port of the main listener. The control plane must send a listener for this port                                                                                                  | `10000`                 |
| `containerPorts.metrics`                            | Container port for the probes and the metrics                                                                                                                                              | `9902`                  |
| `containerPorts.admin`                              | Port of the admin interface. It only listens on 127.0.0.1. Not used if `admin.socketPath` is set                                                                                           | `9901`                  |
| `extraContainerPorts`                               | Container ports of more listeners                                                                                                                                                          | `[]`                    |
| `command`                                           | Override default container command (useful when using custom images)                                                                                                                       | `[]`                    |
| `args`                                              | Override default container args (useful when using custom images)                                                                                                                          | `[]`                    |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                                         | `false`                 |
| `hostAliases`                                       | Envoy pods host aliases                                                                                                                                                                    | `[]`                    |
| `extraEnvVars`                                      | Array with extra environment variables to add to Envoy nodes                                                                                                                               | `[]`                    |
| `extraEnvVarsCM`                                    | Name of existing ConfigMap containing extra env vars for Envoy nodes                                                                                                                       | `""`                    |
| `extraEnvVarsSecret`                                | Name of existing Secret containing extra env vars for Envoy nodes                                                                                                                          | `""`                    |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the Envoy pod(s)                                                                                                                   | `[]`                    |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the Envoy container(s)                                                                                                        | `[]`                    |
| `sidecars`                                          | Add additional sidecar containers to the Envoy pod(s)                                                                                                                                      | `[]`                    |
| `initContainers`                                    | Add additional init containers to the Envoy pod(s)                                                                                                                                         | `[]`                    |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set                     | `small`                 |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                          | `{}`                    |
| `podSecurityContext.enabled`                        | Enabled Envoy pods' Security Context                                                                                                                                                       | `true`                  |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                         | `Always`                |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                | `[]`                    |
| `podSecurityContext.fsGroup`                        | Set Envoy pod's Security Context fsGroup                                                                                                                                                   | `101`                   |
| `podSecurityContext.seccompProfile.type`            | Set Envoy pod's Security Context seccomp profile                                                                                                                                           | `RuntimeDefault`        |
| `containerSecurityContext.enabled`                  | Enabled containers' Security Context                                                                                                                                                       | `true`                  |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                           | `{}`                    |
| `containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                 | `101`                   |
| `containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                                | `101`                   |
| `containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                              | `true`                  |
| `containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                | `false`                 |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                    | `true`                  |
| `containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                  | `false`                 |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                         | `["ALL"]`               |
| `containerSecurityContext.capabilities.add`         | List of capabilities to be added (e.g. NET_BIND_SERVICE for ports 80/443)                                                                                                                  | `[]`                    |
| `containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                           | `RuntimeDefault`        |
| `livenessProbe.enabled`                             | Enable livenessProbe on Envoy containers                                                                                                                                                   | `true`                  |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                    | `0`                     |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                           | `10`                    |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                          | `5`                     |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                        | `6`                     |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                        | `1`                     |
| `readinessProbe.enabled`                            | Enable readinessProbe on Envoy containers                                                                                                                                                  | `true`                  |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                   | `0`                     |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                          | `5`                     |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                         | `5`                     |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                       | `3`                     |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                       | `1`                     |
| `startupProbe.enabled`                              | Enable startupProbe on Envoy containers                                                                                                                                                    | `true`                  |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                     | `0`                     |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                            | `2`                     |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                           | `5`                     |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                         | `1000000000`            |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                         | `1`                     |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                        | `{}`                    |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                       | `{}`                    |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                         | `{}`                    |
| `lifecycleHooks`                                    | lifecycleHooks for the Envoy container(s) to automate configuration before or after startup                                                                                                | `{}`                    |
| `podLabels`                                         | Extra labels for Envoy pods                                                                                                                                                                | `{}`                    |
| `podAnnotations`                                    | Annotations for Envoy pods                                                                                                                                                                 | `{}`                    |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                        | `""`                    |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                   | `soft`                  |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                  | `""`                    |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                                                      | `""`                    |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                                                   | `[]`                    |
| `affinity`                                          | Affinity for Envoy pods assignment                                                                                                                                                         | `{}`                    |
| `nodeSelector`                                      | Node labels for Envoy pods assignment                                                                                                                                                      | `{}`                    |
| `tolerations`                                       | Tolerations for Envoy pods assignment                                                                                                                                                      | `[]`                    |
| `topologySpreadConstraints`                         | Topology Spread Constraints for Envoy pod assignment spread across your cluster among failure-domains                                                                                      | `[]`                    |
| `priorityClassName`                                 | Envoy pods' priorityClassName                                                                                                                                                              | `""`                    |
| `schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                                             | `""`                    |
| `terminationGracePeriodSeconds`                     | Seconds Envoy pod needs to terminate gracefully                                                                                                                                            | `60`                    |

### Traffic Exposure parameters

| Name                               | Description                                                                        | Value       |
| ---------------------------------- | ---------------------------------------------------------------------------------- | ----------- |
| `service.type`                     | Envoy service type                                                                 | `ClusterIP` |
| `service.ports.http`               | Envoy service HTTP port                                                            | `80`        |
| `service.nodePorts.http`           | Node port for HTTP                                                                 | `""`        |
| `service.clusterIP`                | Envoy service Cluster IP                                                           | `""`        |
| `service.loadBalancerIP`           | Envoy service Load Balancer IP                                                     | `""`        |
| `service.loadBalancerClass`        | Envoy service Load Balancer class (if type is LoadBalancer)                        | `""`        |
| `service.loadBalancerSourceRanges` | Envoy service Load Balancer sources                                                | `[]`        |
| `service.externalTrafficPolicy`    | Envoy service external traffic policy                                              | `Cluster`   |
| `service.sessionAffinity`          | Control where client requests go, to the same pod or round-robin                   | `None`      |
| `service.sessionAffinityConfig`    | Additional settings for the sessionAffinity                                        | `{}`        |
| `service.annotations`              | Additional custom annotations for Envoy service                                    | `{}`        |
| `service.headless.annotations`     | Annotations for the headless service of the StatefulSet                            | `{}`        |
| `service.extraPorts`               | Extra ports to expose in the Envoy service, for the ports in `extraContainerPorts` | `[]`        |

### Persistence parameters

| Name                                               | Description                                                                                 | Value               |
| -------------------------------------------------- | ------------------------------------------------------------------------------------------- | ------------------- |
| `persistence.enabled`                              | Give each replica of the StatefulSet a volume. Its name in the pod is `logs`                | `false`             |
| `persistence.mountPath`                            | Path of the volume in the Envoy container                                                   | `/var/log/envoy`    |
| `persistence.subPath`                              | Folder of the volume to mount                                                               | `""`                |
| `persistence.existingClaim`                        | Use an existing PersistentVolumeClaim (evaluated as a template). Only with one replica      | `""`                |
| `persistence.storageClass`                         | Storage class of the volumes. The default one is used if it is empty, and none if it is `-` | `""`                |
| `persistence.accessModes`                          | Access modes of the volumes                                                                 | `["ReadWriteOnce"]` |
| `persistence.size`                                 | Size of the volumes                                                                         | `8Gi`               |
| `persistence.labels`                               | Labels for the PersistentVolumeClaims                                                       | `{}`                |
| `persistence.annotations`                          | Annotations for the PersistentVolumeClaims                                                  | `{}`                |
| `persistence.selector`                             | Selector for existing PersistentVolumes                                                     | `{}`                |
| `persistence.dataSource`                           | Data source for the PersistentVolumeClaims                                                  | `{}`                |
| `persistentVolumeClaimRetentionPolicy.enabled`     | Write the policy into the StatefulSet. It is supported since Kubernetes 1.27                | `false`             |
| `persistentVolumeClaimRetentionPolicy.whenScaled`  | `Retain` or `Delete` the volumes of removed replicas                                        | `Retain`            |
| `persistentVolumeClaimRetentionPolicy.whenDeleted` | `Retain` or `Delete` the volumes when the StatefulSet is deleted                            | `Retain`            |

### Autoscaling parameters

| Name                                      | Description                                                                                    | Value   |
| ----------------------------------------- | ---------------------------------------------------------------------------------------------- | ------- |
| `autoscaling.vpa.enabled`                 | Enable VPA for Envoy pods                                                                      | `false` |
| `autoscaling.vpa.annotations`             | Annotations for VPA resource                                                                   | `{}`    |
| `autoscaling.vpa.controlledResources`     | VPA List of resources that the vertical pod autoscaler can control. Defaults to cpu and memory | `[]`    |
| `autoscaling.vpa.maxAllowed`              | VPA Max allowed resources for the pod                                                          | `{}`    |
| `autoscaling.vpa.minAllowed`              | VPA Min allowed resources for the pod                                                          | `{}`    |
| `autoscaling.vpa.updatePolicy.updateMode` | Autoscaling update policy                                                                      | `Auto`  |
| `autoscaling.hpa.enabled`                 | Enable HPA for Envoy pods                                                                      | `false` |
| `autoscaling.hpa.minReplicas`             | Minimum number of replicas                                                                     | `2`     |
| `autoscaling.hpa.maxReplicas`             | Maximum number of replicas                                                                     | `10`    |
| `autoscaling.hpa.targetCPU`               | Target CPU utilization percentage                                                              | `80`    |
| `autoscaling.hpa.targetMemory`            | Target Memory utilization percentage                                                           | `""`    |

### Other Parameters

| Name                                          | Description                                                                                                                                   | Value   |
| --------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Specifies whether a ServiceAccount should be created                                                                                          | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use.                                                                                                        | `""`    |
| `serviceAccount.annotations`                  | Additional Service Account annotations (evaluated as a template)                                                                              | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Automount service account token for the server service account                                                                                | `false` |
| `pdb.create`                                  | Enable/disable a Pod Disruption Budget creation                                                                                               | `true`  |
| `pdb.minAvailable`                            | Minimum number/percentage of pods that should remain scheduled                                                                                | `""`    |
| `pdb.maxUnavailable`                          | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `pdb.minAvailable` and `pdb.maxUnavailable` are empty | `""`    |
| `networkPolicy.enabled`                       | Specifies whether a NetworkPolicy should be created                                                                                           | `true`  |
| `networkPolicy.allowExternal`                 | Don't require server label for connections                                                                                                    | `true`  |
| `networkPolicy.allowExternalEgress`           | Allow the pod to access any range of port and all destinations.                                                                               | `true`  |
| `networkPolicy.extraIngress`                  | Add extra ingress rules to the NetworkPolicy                                                                                                  | `[]`    |
| `networkPolicy.extraEgress`                   | Add extra egress rules to the NetworkPolicy                                                                                                   | `[]`    |
| `networkPolicy.ingressNSMatchLabels`          | Labels to match to allow traffic from other namespaces                                                                                        | `{}`    |
| `networkPolicy.ingressNSPodMatchLabels`       | Pod labels to match to allow traffic from other namespaces                                                                                    | `{}`    |

### Metrics parameters

| Name                                       | Description                                                                           | Value   |
| ------------------------------------------ | ------------------------------------------------------------------------------------- | ------- |
| `metrics.enabled`                          | Expose the Prometheus metrics of Envoy                                                | `false` |
| `metrics.service.ports.metrics`            | Metrics service port                                                                  | `9902`  |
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
| `metrics.prometheusRule.enabled`           | Create a PrometheusRule for Prometheus Operator                                       | `false` |
| `metrics.prometheusRule.namespace`         | Namespace for the PrometheusRule Resource (defaults to the Release Namespace)         | `""`    |
| `metrics.prometheusRule.labels`            | Additional labels that can be used so PrometheusRule will be discovered by Prometheus | `{}`    |
| `metrics.prometheusRule.rules`             | PrometheusRule rules to configure                                                     | `[]`    |

## Troubleshooting

| 现象 | 原因和处理 |
| --- | --- |
| Pod 一直未就绪，日志里有 `closed since` 或 `upstream connect error` | 连不上控制面。检查 `controlPlane.host`、`controlPlane.port` 和网络策略 |
| Pod 一直未就绪，日志里没有错误 | 控制面没有为这个 `node.id` 或 `node.cluster` 下发配置 |
| 启用 TLS 后一直未就绪 | 查看管理接口的 `/stats?filter=ssl`。`fail_verify_san` 表示证书里的名字不对，`fail_verify_error` 表示 CA 不对 |
| Pod 已就绪，但连接被拒绝 | 控制面的监听器和 `containerPorts` 不一致，查看管理接口的 `/listeners` |
| 日志里有 `rejected` | 控制面下发的配置有错误，Envoy 继续使用原来的配置 |

Find more information about how to deal with common errors related to Bitnami's Helm charts in [this troubleshooting guide](https://docs.bitnami.com/general/how-to/troubleshoot-helm-chart-issues).

## Upgrading

### To 2.3.0

启用 `controlPlane.tls` 时，连接控制面现在会优先使用 TLS 1.3，以前最高只到 1.2。用 `overrideConfiguration` 补过 `tls_params` 的，可以去掉那一段。

### To 2.2.0

增加了可选的 StatefulSet 模式，见 [Persistent access logs](#persistent-access-logs)。默认仍是 Deployment，行为不变。

### To 2.0.0

Envoy 从 1.38 升级到 1.40。**升级前先确认控制面正常**，否则新的 Pod 不会就绪，更新会停住。

参数有这些变化，不支持旧的名字：

| 1.x | 2.0.0 |
| --- | --- |
| `exposeAdmin`、`service.ports.admin`、`service.nodePorts.admin`、`networkPolicy.adminIngressFrom` | 删除，管理接口只能用端口转发访问 |
| `metrics.annotations` | `metrics.service.annotations`，默认带有 Prometheus 的抓取注解 |
| `metrics.serviceMonitor.path` | 删除，固定为 `/stats/prometheus` |
| `controlPlane.tcpKeepalive` | 删除，已有 HTTP/2 keepalive |
| `service.labels`、`tmpDir.sizeLimit` | 删除 |

其他变化：

- 没有收到配置的 Pod 不再就绪。以前约 30 秒后就会就绪。
- `controlPlane.host` 没有默认值，必须设置。
- `node.cluster` 默认是 release 的完整名字，以前是 `envoy`。控制面按它选择配置时，请明确设置。
- 指标改由单独的 Service 和 9902 端口提供，不再使用管理端口。
- NetworkPolicy 的客户端标签从 `<fullname>/client` 改为 `<fullname>-client`。
- 使用 `existingConfigMap` 时，需要增加探针用的监听器，见 [Custom configuration](#custom-configuration)。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
