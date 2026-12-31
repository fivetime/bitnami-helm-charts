<!--- app-name: Multus CNI -->

# Bitnami Secure Images Helm chart for Multus CNI

Multus is a CNI plugin for Kubernetes clusters. Written in Go, features adding multiple network interfaces to pods.

[Overview of Multus CNI](https://github.com/k8snetworkplumbingwg/multus-cni)

Trademarks: This software listing is packaged by Bitnami. The respective trademarks mentioned in the offering are owned by the respective companies, and use of them does not imply any affiliation or endorsement.

## TL;DR

```console
helm repo add fivetime https://fivetime.github.io/bitnami-helm-charts
helm install my-release fivetime/multus-cni --namespace kube-system
```

## 本 fork 的改动

本 chart 基于 [bitnami/charts](https://github.com/bitnami/charts/tree/main/bitnami/multus-cni)，除本节、"TL;DR" 和 2.3.0 以后的升级说明外，其余内容都来自上游。

- **镜像**：改用 Multus 官方镜像 [`ghcr.io/k8snetworkplumbingwg/multus-cni`](https://github.com/k8snetworkplumbingwg/multus-cni/pkgs/container/multus-cni)。默认标签 `stable` 会随新版本变化，生产环境请固定版本，例如 `v4.3.2`。
- **thick 模式**：用 `mode` 选择 `thin`（默认）或 `thick`。
- **指标**：thick 模式可以提供 Prometheus 指标，并创建 Service 和 ServiceMonitor。
- **容忍所有污点**：默认在每个节点上运行。
- **相关 CRD**：默认安装 OVN-Kubernetes 需要的 `multi-networkpolicies` 和 `ipamclaims`，可用 `crds.*.enabled` 关闭。
- **不再使用 `CNIVersion`**：上游也没有用到这个参数。
- **安装地址**：下文命令里的 `oci://REGISTRY_NAME/REPOSITORY_NAME/multus-cni` 请换成 `fivetime/multus-cni`。

### 选择模式

| | thin（默认） | thick |
|---|---|---|
| 工作方式 | 每次创建或删除 Pod 时运行一次 `multus` | 每个节点常驻 `multus-daemon`，由 `multus-shim` 通过 socket 调用 |
| 访问 API 服务器 | 每次调用都查询 | 守护进程监听并缓存 |
| Prometheus 指标 | 无 | 有 |
| 守护进程停止时 | 没有常驻进程，不受影响 | 该节点暂时不能创建或删除 Pod，已运行的 Pod 不受影响 |

```yaml
mode: thick
image:
  # thick 模式会自动加上 -thick 后缀
  tag: v4.3.2
metrics:
  enabled: true
```

修改 `thick.daemonConfig` 后执行 `helm upgrade`，Pod 会自动重启并使用新配置。

> **注意**：thick 模式的 Pod 重启时，Multus 会先删除自己的配置，新进程启动后再写回，每个节点大约有 2 秒空窗。这期间新建的 Pod 只有默认网络，没有附加网卡，而且不会报错。升级或修改配置时，请避免同时新建需要附加网络的 Pod；如果有，请检查后重建。已运行的 Pod 不受影响。首次安装和切换模式时也有同样的空窗。

### 自定义 CNI 目录

如果容器运行时没有使用 `/opt/cni/bin` 和 `/etc/cni/net.d`，请设置 `hostCNIBinDir` 和 `hostCNINetDir`。k3s 的示例：

```yaml
hostCNIBinDir: /var/lib/rancher/k3s/data/cni
hostCNINetDir: /var/lib/rancher/k3s/agent/etc/cni/net.d
# 只有 thick 模式需要：k3s 的插件是指向这个目录的符号链接
extraVolumes:
  - name: k3s-data
    hostPath:
      path: /var/lib/rancher/k3s/data
extraVolumeMounts:
  - name: k3s-data
    mountPath: /var/lib/rancher/k3s/data
    readOnly: true
```

### 探针和诊断模式

三个探针默认都关闭。thick 模式的探针检查守护进程的 socket。官方 thin 镜像里没有 shell，也没有 `pgrep`，所以 thin 模式不能使用内置探针和 `diagnosticMode`。

### 检查安装结果

在节点上查看（thick 模式）：

```console
ls /etc/cni/net.d/00-multus.conf*
ls /opt/cni/bin/multus-shim
ls /run/multus/socket/multus.sock
```

thin 模式没有 socket，二进制文件是 `/opt/cni/bin/multus`。

### 卸载 thin 模式

`helm uninstall` 不会删除节点上的 `00-multus.conflist`。容器运行时会继续使用它，等其中的凭据失效后，节点就无法创建 Pod。卸载后请在每个节点上删除：

```console
rm /etc/cni/net.d/00-multus.conflist
```

thick 模式停止时会自动删除自己的配置。

## Introduction

This chart bootstraps a [Multus CNI](https://github.com/bitnami/containers/tree/main/bitnami/multus-cni) deployment on a [Kubernetes](https://kubernetes.io) cluster using the [Helm](https://helm.sh) package manager.

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- PV provisioner support in the underlying infrastructure
- ReadWriteMany volumes for deployment scaling

## Installing the Chart

To install the chart with the release name `my-release`:

```console
helm install my-release oci://REGISTRY_NAME/REPOSITORY_NAME/multus-cni
```

> Note: You need to substitute the placeholders `REGISTRY_NAME` and `REPOSITORY_NAME` with a reference to your Helm chart registry and repository. For example, in the case of Bitnami, you need to use `REGISTRY_NAME=registry-1.docker.io` and `REPOSITORY_NAME=bitnamicharts`.

The command deploys Multus CNI on the Kubernetes cluster in the default configuration. The [Parameters](#parameters) section lists the parameters that can be configured during installation.

> **Tip**: List all releases using `helm list`

## Configuration and installation details

### Resource requests and limits

Bitnami charts allow setting resource requests and limits for all containers inside the chart deployment. These are inside the `resources` value (check parameter table). Setting requests is essential for production workloads and these should be adapted to your specific use case.

To make this process easier, the chart contains the `resourcesPreset` values, which automatically sets the `resources` section according to different presets. Check these presets in [the bitnami/common chart](https://github.com/bitnami/charts/blob/main/bitnami/common/templates/_resources.tpl#L15). However, in production workloads using `resourcesPreset` is discouraged as it may not fully adapt to your specific needs. Find more information on container resource management in the [official Kubernetes documentation](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/).

### [Rolling VS Immutable tags](https://techdocs.broadcom.com/us/en/vmware-tanzu/application-catalog/tanzu-application-catalog/services/tac-doc/apps-tutorials-understand-rolling-tags-containers-index.html)

It is strongly recommended to use immutable tags in a production environment. This ensures your deployment does not change automatically if the same tag is updated with a different image.

Bitnami will release a new chart updating its containers if a new version of the main container, significant changes, or critical vulnerabilities exist.

### Host configuration

Once installed, the helm chart will modify configuration files in the host nodes of the Kubernetes cluster. Ensure that the cluster allows root and privileged deployments.

Once the multus-cni configuration is installed, check the [upstream Kubernetes documentation](https://kubernetes.io/docs/concepts/cluster-administration/networking/) on how to modify the network settings of the cluster.

> **Important**: Double check that the host CNI binary and configuration directories are properly configured, or the deployment will fail. This is done using the `hostCNINetDir` and `hostCNIBinDir` values.

### Image

The `image` parameter allows specifying which image will be pulled for the chart.

#### Private registry

If you configure the `image` value to one in a private registry, you will need to [specify an image pull secret](https://kubernetes.io/docs/concepts/containers/images/#specifying-imagepullsecrets-on-a-pod).

1. Manually create image pull secret(s) in the namespace. See [this YAML example reference](https://kubernetes.io/docs/concepts/containers/images/#creating-a-secret-with-a-docker-config). Consult your image registry's documentation about getting the appropriate secret.
2. Note that the `imagePullSecrets` configuration value cannot currently be passed to helm using the `--set` parameter, so you must supply these using a `values.yaml` file, such as:

    ```yaml
    imagePullSecrets:
      - name: SECRET_NAME
    ```

3. Install the chart

### Setting Pod's affinity

This chart allows you to set your custom affinity using the `affinity` parameter. Find more information about Pod's affinity in the [kubernetes documentation](https://kubernetes.io/docs/concepts/configuration/assign-pod-node/#affinity-and-anti-affinity).

As an alternative, you can use of the preset configurations for pod affinity, pod anti-affinity, and node affinity available at the [bitnami/common](https://github.com/bitnami/charts/tree/main/bitnami/common#affinities) chart. To do so, set the `podAffinityPreset`, `podAntiAffinityPreset`, or `nodeAffinityPreset` parameters.

### Backup and restore

To back up and restore Helm chart deployments on Kubernetes, you need to back up the persistent volumes from the source deployment and attach them to a new deployment using [Velero](https://velero.io/), a Kubernetes backup/restore tool. Find the instructions for using Velero in [this guide](https://techdocs.broadcom.com/us/en/vmware-tanzu/application-catalog/tanzu-application-catalog/services/tac-doc/apps-tutorials-backup-restore-deployments-velero-index.html).

## Parameters

### Global parameters

| Name                                                  | Description                                                                                                                                                                                                                                                                                                                                                         | Value   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `global.imageRegistry`                                | Global Docker image registry                                                                                                                                                                                                                                                                                                                                        | `""`    |
| `global.imagePullSecrets`                             | Global Docker registry secret names as an array                                                                                                                                                                                                                                                                                                                     | `[]`    |
| `global.defaultStorageClass`                          | Global default StorageClass for Persistent Volume(s)                                                                                                                                                                                                                                                                                                                | `""`    |
| `global.storageClass`                                 | DEPRECATED: use global.defaultStorageClass instead                                                                                                                                                                                                                                                                                                                  | `""`    |
| `global.security.allowInsecureImages`                 | Allows skipping image verification                                                                                                                                                                                                                                                                                                                                  | `false` |
| `global.compatibility.openshift.adaptSecurityContext` | Adapt the securityContext sections of the deployment to make them compatible with Openshift restricted-v2 SCC: remove runAsUser, runAsGroup and fsGroup and let the platform use their allowed default IDs. Possible values: auto (apply if the detected running cluster is Openshift), force (perform the adaptation always), disabled (do not perform adaptation) | `auto`  |

### Common parameters

| Name                     | Description                                                                                                    | Value          |
| ------------------------ | -------------------------------------------------------------------------------------------------------------- | -------------- |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                                           | `""`           |
| `nameOverride`           | String to partially override multus-cni.fullname template (will maintain the release name)                     | `""`           |
| `fullnameOverride`       | String to fully override multus-cni.fullname template                                                          | `""`           |
| `namespaceOverride`      | String to fully override common.names.namespace                                                                | `""`           |
| `commonAnnotations`      | Common annotations to add to all Multus CNI resources (sub-charts are not considered). Evaluated as a template | `{}`           |
| `commonLabels`           | Common labels to add to all Multus CNI resources (sub-charts are not considered). Evaluated as a template      | `{}`           |
| `extraDeploy`            | Array of extra objects to deploy with the release (evaluated as a template).                                   | `[]`           |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden)                        | `false`        |
| `diagnosticMode.command` | Command to override all containers in the deployment                                                           | `["sleep"]`    |
| `diagnosticMode.args`    | Args to override all containers in the deployment                                                              | `["infinity"]` |

### Multus CNI parameters

| Name                                                | Description                                                                                                                                                                                                       | Value                        |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------- |
| `image.registry`                                    | Multus CNI image registry                                                                                                                                                                                         | `REGISTRY_NAME`              |
| `image.repository`                                  | Multus CNI Image name                                                                                                                                                                                             | `REPOSITORY_NAME/multus-cni` |
| `image.digest`                                      | Multus CNI image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                        | `""`                         |
| `image.pullPolicy`                                  | Multus CNI image pull policy                                                                                                                                                                                      | `IfNotPresent`               |
| `image.pullSecrets`                                 | Specify docker-registry secret names as an array                                                                                                                                                                  | `[]`                         |
| `image.debug`                                       | Specify if debug logs should be enabled                                                                                                                                                                           | `false`                      |
| `hostCNIBinDir`                                     | CNI binary dir in the host machine to mount                                                                                                                                                                       | `/opt/cni/bin`               |
| `hostCNINetDir`                                     | CNI net.d dir in the host machine to mount                                                                                                                                                                        | `/etc/cni/net.d`             |
| `CNIMountPath`                                      | Path inside the container to mount the CNI dirs                                                                                                                                                                   | `/host`                      |
| `command`                                           | Override default container command (useful when using custom images)                                                                                                                                              | `[]`                         |
| `args`                                              | Override default container args (useful when using custom images)                                                                                                                                                 | `[]`                         |
| `mode`                                              | Multus CNI deployment mode. Allowed values: `thin` or `thick`. In `thick` mode, `-thick` is appended to `image.tag` unless the tag already contains `thick` or a digest is set                                    | `thin`                       |
| `crds.multiNetworkPolicy.enabled`                   | Install the CRD `multi-networkpolicies.k8s.cni.cncf.io`. OVN-Kubernetes needs it when multiple networks are enabled                                                                                               | `true`                       |
| `crds.ipamClaim.enabled`                            | Install the CRD `ipamclaims.k8s.cni.cncf.io`. OVN-Kubernetes needs it for persistent IPs                                                                                                                          | `true`                       |
| `metrics.enabled`                                   | Expose the multus-daemon Prometheus endpoint. Requires `mode=thick`.                                                                                                                                              | `false`                      |
| `metrics.port`                                      | Port on which multus-daemon listens for Prometheus scrape requests                                                                                                                                                | `9091`                       |
| `metrics.service.enabled`                           | Create a Service in front of the daemonset for the metrics port                                                                                                                                                   | `true`                       |
| `metrics.service.type`                              | Metrics Service type. A `ClusterIP` Service is headless                                                                                                                                                           | `ClusterIP`                  |
| `metrics.service.annotations`                       | Annotations to add to the metrics Service (e.g. for prometheus.io/scrape autoconfig)                                                                                                                              | `{}`                         |
| `metrics.serviceMonitor.enabled`                    | Create a Prometheus-Operator ServiceMonitor for the metrics Service                                                                                                                                               | `false`                      |
| `metrics.serviceMonitor.namespace`                  | Namespace to deploy the ServiceMonitor in (defaults to release namespace)                                                                                                                                         | `""`                         |
| `metrics.serviceMonitor.labels`                     | Extra labels added to the ServiceMonitor (typically required by your Prometheus selector)                                                                                                                         | `{}`                         |
| `metrics.serviceMonitor.interval`                   | Prometheus scrape interval (e.g. `30s`); blank lets Prometheus default apply                                                                                                                                      | `""`                         |
| `metrics.serviceMonitor.scrapeTimeout`              | Prometheus scrape timeout (blank = default)                                                                                                                                                                       | `""`                         |
| `metrics.serviceMonitor.relabelings`                | Prometheus relabel rules                                                                                                                                                                                          | `[]`                         |
| `metrics.serviceMonitor.metricRelabelings`          | Prometheus metric relabel rules                                                                                                                                                                                   | `[]`                         |
| `thick.hostRunDir`                                  | Host directory for the socket of the daemon                                                                                                                                                                       | `/run/multus`                |
| `thick.hostRunMountPath`                            | Path inside the container to mount `thick.hostRunDir`                                                                                                                                                             | `/host/run/multus`           |
| `thick.daemonConfig.chrootDir`                      | Path inside the container to mount the root of the host. The other CNI plugins run in it                                                                                                                          | `/hostroot`                  |
| `thick.daemonConfig.cniVersion`                     | CNI spec version recorded in the generated multus conflist                                                                                                                                                        | `0.3.1`                      |
| `thick.daemonConfig.logLevel`                       | Log level: `debug`, `verbose`, `error` or `panic`. It is `debug` when `image.debug` is set                                                                                                                        | `verbose`                    |
| `thick.daemonConfig.logToStderr`                    | Log to stderr so logs reach kubelet via the container log                                                                                                                                                         | `true`                       |
| `thick.daemonConfig.cniConfigDir`                   | Path inside the container to mount `hostCNINetDir`                                                                                                                                                                | `/host/etc/cni/net.d`        |
| `thick.daemonConfig.multusAutoconfigDir`            | Directory the daemon watches to auto-generate the multus CNI conflist                                                                                                                                             | `/host/etc/cni/net.d`        |
| `thick.daemonConfig.multusConfigFile`               | `auto` to generate from the default delegate, or a path to a static conflist                                                                                                                                      | `auto`                       |
| `thick.daemonConfig.socketDir`                      | Socket directory inside the container. It must be below `thick.hostRunMountPath`, because the daemon deletes and recreates it                                                                                     | `/host/run/multus/socket/`   |
| `updateStrategy.type`                               | Update strategy - only really applicable for deployments with RWO PVs attached                                                                                                                                    | `RollingUpdate`              |
| `priorityClassName`                                 | Multus CNI pods' priorityClassName                                                                                                                                                                                | `""`                         |
| `schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                                                                    | `""`                         |
| `topologySpreadConstraints`                         | Topology Spread Constraints for pod assignment                                                                                                                                                                    | `[]`                         |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                                                                | `true`                       |
| `hostAliases`                                       | Add deployment host aliases                                                                                                                                                                                       | `[]`                         |
| `extraEnvVars`                                      | Extra environment variables                                                                                                                                                                                       | `[]`                         |
| `extraEnvVarsCM`                                    | ConfigMap containing extra env vars                                                                                                                                                                               | `""`                         |
| `extraEnvVarsSecret`                                | Secret containing extra env vars (in case of sensitive data)                                                                                                                                                      | `""`                         |
| `extraVolumes`                                      | Array of extra volumes to be added to the deployment (evaluated as template). Requires setting `extraVolumeMounts`                                                                                                | `[]`                         |
| `extraVolumeMounts`                                 | Array of extra volume mounts to be added to the container (evaluated as template). Normally used with `extraVolumes`.                                                                                             | `[]`                         |
| `initContainers`                                    | Add additional init containers to the pod (evaluated as a template)                                                                                                                                               | `[]`                         |
| `sidecars`                                          | Attach additional containers to the pod (evaluated as a template)                                                                                                                                                 | `[]`                         |
| `tolerations`                                       | Tolerations for pod assignment. By default the pods run on every node                                                                                                                                             | `[]`                         |
| `networkPolicy.enabled`                             | Specifies whether a NetworkPolicy should be created                                                                                                                                                               | `true`                       |
| `networkPolicy.kubeAPIServerPorts`                  | List of possible endpoints to kube-apiserver (limit to your cluster settings to increase security)                                                                                                                | `[]`                         |
| `networkPolicy.allowExternal`                       | Don't require server label for connections                                                                                                                                                                        | `true`                       |
| `networkPolicy.allowExternalEgress`                 | Allow the pod to access any range of port and all destinations.                                                                                                                                                   | `true`                       |
| `networkPolicy.extraIngress`                        | Add extra ingress rules to the NetworkPolicy                                                                                                                                                                      | `[]`                         |
| `networkPolicy.extraEgress`                         | Add extra ingress rules to the NetworkPolicy                                                                                                                                                                      | `[]`                         |
| `networkPolicy.ingressNSMatchLabels`                | Labels to match to allow traffic from other namespaces                                                                                                                                                            | `{}`                         |
| `networkPolicy.ingressNSPodMatchLabels`             | Pod labels to match to allow traffic from other namespaces                                                                                                                                                        | `{}`                         |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                               | `""`                         |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                          | `soft`                       |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                         | `""`                         |
| `nodeAffinityPreset.key`                            | Node label key to match Ignored if `affinity` is set.                                                                                                                                                             | `""`                         |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set.                                                                                                                                                         | `[]`                         |
| `affinity`                                          | Affinity for pod assignment                                                                                                                                                                                       | `{}`                         |
| `nodeSelector`                                      | Node labels for pod assignment. Evaluated as a template.                                                                                                                                                          | `{}`                         |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production). | `nano`                       |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                 | `{}`                         |
| `podSecurityContext.enabled`                        | Enable Multus CNI pods' Security Context                                                                                                                                                                          | `true`                       |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                | `Always`                     |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                    | `[]`                         |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                       | `[]`                         |
| `podSecurityContext.fsGroup`                        | Multus CNI pods' group ID                                                                                                                                                                                         | `0`                          |
| `containerSecurityContext.enabled`                  | Enable Multus CNI containers' Security Context                                                                                                                                                                    | `true`                       |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                  | `{}`                         |
| `containerSecurityContext.runAsUser`                | Multus CNI containers' Security Context                                                                                                                                                                           | `0`                          |
| `containerSecurityContext.runAsGroup`               | Multus CNI containers' Security Context                                                                                                                                                                           | `0`                          |
| `containerSecurityContext.runAsNonRoot`             | Set Multus CNI container's Security Context runAsNonRoot                                                                                                                                                          | `false`                      |
| `containerSecurityContext.privileged`               | Set Multus CNI container's Security Context privileged                                                                                                                                                            | `true`                       |
| `containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                                         | `true`                       |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                           | `true`                       |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                | `["ALL"]`                    |
| `containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                                                  | `RuntimeDefault`             |
| `startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                                                               | `false`                      |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                            | `10`                         |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                   | `10`                         |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                  | `5`                          |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                | `5`                          |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                | `1`                          |
| `livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                                                              | `false`                      |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                           | `10`                         |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                  | `10`                         |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                 | `5`                          |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                               | `5`                          |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                               | `1`                          |
| `readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                                                             | `false`                      |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                          | `10`                         |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                 | `5`                          |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                | `1`                          |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                              | `5`                          |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                              | `1`                          |
| `customStartupProbe`                                | Override default startup probe                                                                                                                                                                                    | `{}`                         |
| `customLivenessProbe`                               | Override default liveness probe                                                                                                                                                                                   | `{}`                         |
| `customReadinessProbe`                              | Override default readiness probe                                                                                                                                                                                  | `{}`                         |
| `lifecycleHooks`                                    | LifecycleHook to set additional configuration at startup Evaluated as a template                                                                                                                                  | `{}`                         |
| `podAnnotations`                                    | Pod annotations                                                                                                                                                                                                   | `{}`                         |
| `podLabels`                                         | Add additional labels to the pod (evaluated as a template)                                                                                                                                                        | `{}`                         |

### Other Parameters

| Name                                          | Description                                                            | Value   |
| --------------------------------------------- | ---------------------------------------------------------------------- | ------- |
| `rbac.create`                                 | Specifies whether RBAC resources should be created                     | `true`  |
| `serviceAccount.create`                       | Enable creation of ServiceAccount for Multus CNI pod                   | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use.                                 | `""`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created | `false` |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                   | `{}`    |

Specify each parameter using the `--set key=value[,key=value]` argument to `helm install`. For example,

```console
helm install my-release \
  --set schedulerName=high-priority \
    oci://REGISTRY_NAME/REPOSITORY_NAME/multus-cni
```

> Note: You need to substitute the placeholders `REGISTRY_NAME` and `REPOSITORY_NAME` with a reference to your Helm chart registry and repository. For example, in the case of Bitnami, you need to use `REGISTRY_NAME=registry-1.docker.io` and `REPOSITORY_NAME=bitnamicharts`.

The above command sets the Multus CNI scheduler to high-priority.

Alternatively, a YAML file that specifies the values for the above parameters can be provided while installing the chart. For example,

```console
helm install my-release -f values.yaml oci://REGISTRY_NAME/REPOSITORY_NAME/multus-cni
```

> Note: You need to substitute the placeholders `REGISTRY_NAME` and `REPOSITORY_NAME` with a reference to your Helm chart registry and repository. For example, in the case of Bitnami, you need to use `REGISTRY_NAME=registry-1.docker.io` and `REPOSITORY_NAME=bitnamicharts`.
> **Tip**: You can use the default [values.yaml](https://github.com/bitnami/charts/tree/main/bitnami/multus-cni/values.yaml)

## Troubleshooting

Find more information about how to deal with common errors related to Bitnami's Helm charts in [this troubleshooting guide](https://docs.bitnami.com/general/how-to/troubleshoot-helm-chart-issues).

## Upgrading

### To 2.4.0

已有参数的名称和默认值没有变化，但所有 Pod 会滚动重启。

- `mode` 只接受 `thin` 或 `thick`，写错时直接报错。以前写错会得到无法使用的配置。
- 恢复 `global.security.allowInsecureImages` 和安装后的镜像、资源检查。
- 修复：thin 模式设置 `hostCNIBinDir` 后无法安装；thick 模式找不到自定义目录里的插件。
- 修复：thick 模式忽略 `image.debug`、`thick.daemonConfig.cniConfigDir` 和 `thick.daemonConfig.chrootDir`。
- 修复：`metrics.service.type` 设为 `ClusterIP` 以外的类型时无法创建 Service。
- 修复：thick 模式的内置探针依赖镜像里没有的 `pgrep`。
- 修改守护进程的配置后，Pod 会自动重启。

已经创建的指标 Service 不能从 `ClusterIP` 直接改成其他类型，这是 Kubernetes 的限制。请先删除这个 Service，再执行升级。

### To 2.3.6

适配 Multus 4.3.2：thick 模式的停止等待时间从 10 秒改为 30 秒，并增加读取 DRA 资源的权限。

### To 2.3.4

thick 模式不再挂载整个 `/run`，只挂载 `thick.hostRunDir`（默认 `/run/multus`）。从 2.3.5 起，socket 位于 `/run/multus/socket/`。

### To 2.3.3

默认安装 `multi-networkpolicies` 和 `ipamclaims` 两个 CRD。如果集群里已有其他组件管理它们，请设置 `crds.multiNetworkPolicy.enabled=false` 和 `crds.ipamClaim.enabled=false`。

### To 2.3.2

增加指标，默认容忍所有污点，thick 模式自动给镜像标签加上 `-thick`。

### To 2.3.0

增加 `mode` 参数，支持 thick 模式。镜像在 2.2.22 换成了官方镜像，`CNIMountPath` 的默认值也改为 `/host`。如果设置过 `command`、`args` 或 `CNIMountPath`，请先检查。

### To 2.2.0

This version introduces image verification for security purposes. To disable it, set `global.security.allowInsecureImages` to `true`. More details at [GitHub issue](https://github.com/bitnami/charts/issues/30850).

### To 2.0.0

This major bump changes the following security defaults:

- `readOnlyRootFilesystem` is set to `true`
- `resourcesPreset` is changed from `none` to the minimum size working in our test suites (NOTE: `resourcesPreset` is not meant for production usage, but `resources` adapted to your use case).
- `global.compatibility.openshift.adaptSecurityContext` is changed from `disabled` to `auto`.

This could potentially break any customization or init scripts used in your deployment. If this is the case, change the default values to the previous ones.

## License

Copyright &copy; 2025 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.