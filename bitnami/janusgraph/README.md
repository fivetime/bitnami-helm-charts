<!--- app-name: JanusGraph -->

# Bitnami Secure Images Helm chart for JanusGraph

JanusGraph is a scalable graph database optimized for storing and querying graphs containing hundreds of billions of vertices and edges distributed across a multi-machine cluster.

[Overview of JanusGraph](https://janusgraph.org/)

Trademarks: This software listing is packaged by Bitnami. The respective trademarks mentioned in the offering are owned by the respective companies, and use of them does not imply any affiliation or endorsement.

## TL;DR

```console
helm repo add fivetime https://fivetime.github.io/bitnami-helm-charts
helm install my-release fivetime/janusgraph \
  --set global.security.allowInsecureImages=true \
  --set image.repository=bitnamilegacy/janusgraph \
  --set cassandra.image.repository=bitnamilegacy/cassandra \
  --set volumePermissions.image.repository=bitnamilegacy/os-shell \
  --set metrics.image.repository=bitnamilegacy/jmx-exporter
```

## 本 fork 的改动

本 chart 基于 [bitnami/charts](https://github.com/bitnami/charts/tree/main/bitnami/janusgraph) 1.4.11，改了下面的内容，并去掉了 Bitnami 镜像的订阅提示。除本节、"TL;DR" 和 2.0.0 以后的升级说明外，其余内容都来自上游。

- **Gremlin 端口（8182）默认需要用户名和密码**：它会执行收到的脚本，能用它的人可以读写整张图，还能在容器里执行任意系统命令。上游没有任何认证。现在用户名是 `janusgraph`，密码自动生成，保存在与部署同名的 Secret 里，也可以用 `auth.existingSecret` 指定。没有密码的连接会被拒绝。
- **默认限制访问来源**：上游默认接受任何来源。现在 `networkPolicy.allowExternal` 默认为 `false`，只接受 JanusGraph 自己的 Pod，以及同一命名空间里带下面标签的 Pod：

```yaml
<fullname>-client: "true"
```

- **停用自带 Cassandra 的默认账号**：上游会新建一个管理员，但出厂的超级用户 `cassandra`（密码也是 `cassandra`）还能登录。现在 Cassandra 每次启动后都会停用它。
- **默认限制自带 Cassandra 的访问来源**：上游默认接受任何来源。现在只接受同一个 release 的 Pod，以及同一命名空间里带标签 `<Cassandra 的 fullname>-client: "true"` 的 Pod。
- **修正安装提示里的客户端命令**：上游写的标签与 NetworkPolicy 要求的不一致，客户端也启动不了，照做连不上。

使用时请注意：

- Cassandra 刚启动时，默认账号要等几秒到几十秒才会停用，日志里出现 `The default user cassandra is disabled` 就是已经停用。自己设置 `cassandra.lifecycleHooks.postStart` 会替换掉这个处理；设置 `cassandra.networkPolicy.extraIngress` 会替换掉默认规则，请把 `values.yaml` 里的默认规则一起写上。改了 `cassandra.containerPorts.cql` 的，也要改规则里的端口。
- **知道密码的客户端仍然可以在容器里执行命令，密码请只交给可信的程序。** 启动日志里的 `Gremlin script evaluation is disabled` 与实际不符，脚本执行并没有关闭。
- 密码在网络上没有加密。自己提供 `gremlin-server.yaml` 时，默认的认证不会生效，请在文件里自己配置。
- 改密码后要重启 JanusGraph 的 Pod。用 `helm template` 或 Argo CD 部署时，每次渲染都会生成新密码，请用 `auth.password` 或 `auth.existingSecret` 固定下来。
- **访问限制只能挡住其他命名空间和没有标签的程序**：能在同一个命名空间里创建 Pod 的人，可以给 Pod 打上标签，也可以挂载这个命名空间里的密钥。不信任的程序请放到其他命名空间。
- **集群的网络插件必须支持 NetworkPolicy**，否则没有任何限制。
- 从其他命名空间访问时，用 `networkPolicy.ingressNSMatchLabels` 放行；Prometheus 也属于这种情况。从集群外面访问时，用 `networkPolicy.extraIngress` 按地址放行。
- 默认的 `docker.io/bitnami` 镜像已从 Docker Hub 下架，需要改用其他镜像，例如 `bitnamilegacy`（不再更新），并设置 `global.security.allowInsecureImages=true`，见 "TL;DR"。

## Introduction

This chart bootstraps a [JanusGraph](https://github.com/bitnami/containers/tree/main/bitnami/janusgraph) deployment on a [Kubernetes](https://kubernetes.io) cluster using the [Helm](https://helm.sh) package manager.

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+

## Installing the Chart

To install the chart with the release name `my-release`:

```console
helm install my-release oci://REGISTRY_NAME/REPOSITORY_NAME/janusgraph
```

> Note: You need to substitute the placeholders `REGISTRY_NAME` and `REPOSITORY_NAME` with a reference to your Helm chart registry and repository. For example, in the case of Bitnami, you need to use `REGISTRY_NAME=registry-1.docker.io` and `REPOSITORY_NAME=bitnamicharts`.

The command deploys JanusGraph on the Kubernetes cluster in the default configuration. The [Parameters](#parameters) section lists the parameters that can be configured during installation.

> **Tip**: List all releases using `helm list`

## Uninstalling the Chart

To uninstall/delete the `my-release` deployment:

```console
helm delete my-release
```

The command removes all the Kubernetes components associated with the chart and deletes the release.

## Configuration and installation details

### [Rolling VS Immutable tags](https://techdocs.broadcom.com/us/en/vmware-tanzu/application-catalog/tanzu-application-catalog/services/tac-doc/apps-tutorials-understand-rolling-tags-containers-index.html)

It is strongly recommended to use immutable tags in a production environment. This ensures your deployment does not change automatically if the same tag is updated with a different image.

Bitnami will release a new chart updating its containers if a new version of the main container, significant changes, or critical vulnerabilities exist.

### Prometheus metrics

This chart can be integrated with Prometheus by setting `metrics.enabled` to `true`. This will deploy a sidecar container with [jmx_exporter](https://github.com/prometheus/jmx_exporter) in all pods and a `metrics` service, which can be configured under the `metrics.service` section. This `metrics` service will have the necessary annotations to be automatically scraped by Prometheus.

#### Prometheus requirements

It is necessary to have a working installation of Prometheus or Prometheus Operator for the integration to work. Install the [Bitnami Prometheus helm chart](https://github.com/bitnami/charts/tree/main/bitnami/prometheus) or the [Bitnami Kube Prometheus helm chart](https://github.com/bitnami/charts/tree/main/bitnami/kube-prometheus) to easily have a working Prometheus in your cluster.

#### Integration with Prometheus Operator

The chart can deploy `ServiceMonitor` objects for integration with Prometheus Operator installations. To do so, set the value `metrics.serviceMonitor.enabled=true`. Ensure that the Prometheus Operator `CustomResourceDefinitions` are installed in the cluster or it will fail with the following error:

```text
no matches for kind "ServiceMonitor" in version "monitoring.coreos.com/v1"
```

Install the [Bitnami Kube Prometheus helm chart](https://github.com/bitnami/charts/tree/main/bitnami/kube-prometheus) for having the necessary CRDs and the Prometheus Operator.

### External storage backend support

You may want to have JanusGraph connect to an external storage backend rather than installing one inside your cluster. Typical reasons for this are to use a managed database service, or to share a common database server for all your applications. To achieve this, the chart allows you to specify credentials for an external database with the [`storageBackend.external` parameter](#parameters). You should also disable the Cassandra installation with the `storageBackend.cassandra.enabled` option. Here is an example:

```console
storageBackend.cassandra.enabled=false
storageBackend.external.backend=<your_backend_type>
storageBackend.external.hostname=<your_backend_host>
storageBackend.external.port=<your_backend_port>
#Auth only if needed#
storageBackend.external.username=<your_backend_username>
storageBackend.external.existingSecret=<secret_containing_the_password>
storageBackend.external.existingSecretPasswordKey=<secret_key_containing_the_password>
```

### External indexing backend support

You may want to have JanusGraph connect to an external indexing backend. To achieve this, the chart allows you to specify credentials for an external indexing backend with the [`indexBackend.external` parameter](#parameters). Here is an example:

```console
indexBackend.external.backend=<your_backend_type>
indexBackend.external.hostname=<your_backend_host>
indexBackend.external.port=<your_backend_port>
```

### Backup and restore

To back up and restore Helm chart deployments on Kubernetes, you need to back up the persistent volumes from the source deployment and attach them to a new deployment using [Velero](https://velero.io/), a Kubernetes backup/restore tool. Find the instructions for using Velero in [this guide](https://techdocs.broadcom.com/us/en/vmware-tanzu/application-catalog/tanzu-application-catalog/services/tac-doc/apps-tutorials-backup-restore-deployments-velero-index.html).

### Additional environment variables

In case you want to add extra environment variables (useful for advanced operations like custom init scripts), you can use the `extraEnvVars` property.

```yaml
extraEnvVars:
  - name: LOG_LEVEL
    value: error
```

Alternatively, you can use a ConfigMap or a Secret with the environment variables. To do so, use the `extraEnvVarsCM` or the `extraEnvVarsSecret` values.

### Sidecars

If additional containers are needed in the same pod as JanusGraph (such as additional metrics or logging exporters), they can be defined using the `sidecars` parameter.

```yaml
sidecars:
- name: your-image-name
  image: your-image
  imagePullPolicy: Always
  ports:
  - name: portname
    containerPort: 1234
```

If these sidecars export extra ports, extra port definitions can be added using the `service.extraPorts` parameter (where available), as shown in the example below:

```yaml
service:
  extraPorts:
  - name: extraPort
    port: 11311
    targetPort: 11311
```

> NOTE: This Helm chart already includes sidecar containers for the Prometheus exporters (where applicable). These can be activated by adding the `--enable-metrics=true` parameter at deployment time. The `sidecars` parameter should therefore only be used for any extra sidecar containers.

If additional init containers are needed in the same pod, they can be defined using the `initContainers` parameter. Here is an example:

```yaml
initContainers:
  - name: your-image-name
    image: your-image
    imagePullPolicy: Always
    ports:
      - name: portname
        containerPort: 1234
```

Learn more about [sidecar containers](https://kubernetes.io/docs/concepts/workloads/pods/) and [init containers](https://kubernetes.io/docs/concepts/workloads/pods/init-containers/).

### Pod affinity

This chart allows you to set your custom affinity using the `affinity` parameter. Find more information about Pod affinity in the [kubernetes documentation](https://kubernetes.io/docs/concepts/configuration/assign-pod-node/#affinity-and-anti-affinity).

As an alternative, use one of the preset configurations for pod affinity, pod anti-affinity, and node affinity available at the [bitnami/common](https://github.com/bitnami/charts/tree/main/bitnami/common#affinities) chart. To do so, set the `podAffinityPreset`, `podAntiAffinityPreset`, or `nodeAffinityPreset` parameters.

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

| Name                                                | Description                                                                                                                                                                                                                                                                  | Value                              |
| --------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------- |
| `kubeVersion`                                       | Override Kubernetes version                                                                                                                                                                                                                                                  | `""`                               |
| `apiVersions`                                       | Override Kubernetes API versions reported by .Capabilities                                                                                                                                                                                                                   | `[]`                               |
| `nameOverride`                                      | String to partially override common.names.name                                                                                                                                                                                                                               | `""`                               |
| `fullnameOverride`                                  | String to fully override common.names.fullname                                                                                                                                                                                                                               | `""`                               |
| `namespaceOverride`                                 | String to fully override common.names.namespace                                                                                                                                                                                                                              | `""`                               |
| `commonLabels`                                      | Labels to add to all deployed objects                                                                                                                                                                                                                                        | `{}`                               |
| `commonAnnotations`                                 | Annotations to add to all deployed objects                                                                                                                                                                                                                                   | `{}`                               |
| `clusterDomain`                                     | Kubernetes cluster domain name                                                                                                                                                                                                                                               | `cluster.local`                    |
| `extraDeploy`                                       | Array of extra objects to deploy with the release                                                                                                                                                                                                                            | `[]`                               |
| `diagnosticMode.enabled`                            | Enable diagnostic mode (all probes will be disabled and the command will be overridden)                                                                                                                                                                                      | `false`                            |
| `diagnosticMode.command`                            | Command to override all containers in the deployment                                                                                                                                                                                                                         | `["sleep"]`                        |
| `diagnosticMode.args`                               | Args to override all containers in the deployment                                                                                                                                                                                                                            | `["infinity"]`                     |
| `auth.enabled`                                      | Require a user and a password from the clients of the Gremlin server                                                                                                                                                                                                         | `true`                             |
| `auth.username`                                     | Name of the user                                                                                                                                                                                                                                                             | `janusgraph`                       |
| `auth.password`                                     | Password of the user. Autogenerated if not provided                                                                                                                                                                                                                          | `""`                               |
| `auth.existingSecret`                               | Existing secret with the password                                                                                                                                                                                                                                            | `""`                               |
| `auth.existingSecretPasswordKey`                    | Key of the password in the existing secret                                                                                                                                                                                                                                   | `janusgraph-password`              |
| `auth.resourcesPreset`                              | Set the resources of the init container that writes the authentication settings according to one common preset (allowed values: none, nano, small, medium, large, xlarge, 2xlarge). This is ignored if auth.resources is set (auth.resources is recommended for production). | `nano`                             |
| `auth.resources`                                    | Set the requests and limits of the init container that writes the authentication settings (essential for production workloads)                                                                                                                                               | `{}`                               |
| `storageBackend.usePasswordFiles`                   | Mount credentials as a files instead of using an environment variable                                                                                                                                                                                                        | `true`                             |
| `storageBackend.cassandra.enabled`                  | Use Apache Casandra subchart as storage backend                                                                                                                                                                                                                              | `true`                             |
| `storageBackend.berkeleyje.enabled`                 | Use BerkeleyDB (local) as storage backend                                                                                                                                                                                                                                    | `false`                            |
| `storageBackend.berkeleyje.directory`               | Path for the BerkeleyDB data                                                                                                                                                                                                                                                 | `/bitnami/janusgraph/data/storage` |
| `storageBackend.external.backend`                   | Type of the external storage backend to be used                                                                                                                                                                                                                              | `""`                               |
| `storageBackend.external.hostname`                  | Hostname of the external storage backend                                                                                                                                                                                                                                     | `""`                               |
| `storageBackend.external.port`                      | Port of the external storage backend                                                                                                                                                                                                                                         | `""`                               |
| `storageBackend.external.username`                  | Username used to authenticate to the storage backend, in case it requires authentication                                                                                                                                                                                     | `""`                               |
| `storageBackend.external.existingSecret`            | Existing secret containing the password of the external storage backend, in case its needed                                                                                                                                                                                  | `""`                               |
| `storageBackend.external.existingSecretPasswordKey` | Name of an existing secret key containing the storage backend password                                                                                                                                                                                                       | `""`                               |
| `indexBackend.lucene.enabled`                       | Use Lucene (local) as index management backend                                                                                                                                                                                                                               | `false`                            |
| `indexBackend.lucene.directory`                     | Path for the BerkeleyDB data                                                                                                                                                                                                                                                 | `/bitnami/janusgraph/data/index`   |
| `indexBackend.external.backend`                     | Type of the external index backend to be used                                                                                                                                                                                                                                | `""`                               |
| `indexBackend.external.hostname`                    | Hostname of the external index backend                                                                                                                                                                                                                                       | `""`                               |
| `indexBackend.external.port`                        | Port of the external index backend                                                                                                                                                                                                                                           | `""`                               |
| `cache.enabled`                                     | Enable Janusgraph cache feature                                                                                                                                                                                                                                              | `true`                             |
| `existingConfigmap`                                 | The name of an existing ConfigMap with your custom configuration for JanusGraph                                                                                                                                                                                              | `""`                               |
| `extraJanusgraphProperties`                         | Additional JanusGraph to be appended at the end of the janusgraph.properties configmap                                                                                                                                                                                       | `""`                               |
| `janusgraphProperties`                              | Override the content of the janusgraph.properties file.                                                                                                                                                                                                                      | `""`                               |
| `javaOptions`                                       | Java options for JanusGraph execution                                                                                                                                                                                                                                        | `""`                               |
| `image.registry`                                    | JanusGraph image registry                                                                                                                                                                                                                                                    | `REGISTRY_NAME`                    |
| `image.repository`                                  | JanusGraph image repository                                                                                                                                                                                                                                                  | `REPOSITORY_NAME/janusgraph`       |
| `image.digest`                                      | JanusGraph image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag image tag (immutable tags are recommended)                                                                                                                        | `""`                               |
| `image.pullPolicy`                                  | JanusGraph image pull policy                                                                                                                                                                                                                                                 | `IfNotPresent`                     |
| `image.pullSecrets`                                 | JanusGraph image pull secrets                                                                                                                                                                                                                                                | `[]`                               |
| `image.debug`                                       | Enable JanusGraph image debug mode                                                                                                                                                                                                                                           | `false`                            |
| `replicaCount`                                      | Number of JanusGraph replicas to deploy                                                                                                                                                                                                                                      | `1`                                |
| `containerPorts.gremlin`                            | JanusGraph gremlin server container port                                                                                                                                                                                                                                     | `8182`                             |
| `containerPorts.jmx`                                | JanusGraph JMX metrics container port                                                                                                                                                                                                                                        | `5555`                             |
| `livenessProbe.enabled`                             | Enable livenessProbe on JanusGraph containers                                                                                                                                                                                                                                | `true`                             |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                                                                                      | `90`                               |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                                                                             | `10`                               |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                                                                            | `5`                                |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                                                                                          | `5`                                |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                                                                                          | `1`                                |
| `readinessProbe.enabled`                            | Enable readinessProbe on JanusGraph containers                                                                                                                                                                                                                               | `true`                             |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                                                                                     | `90`                               |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                                                                            | `10`                               |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                                                                           | `5`                                |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                                                                                         | `5`                                |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                                                                                         | `1`                                |
| `startupProbe.enabled`                              | Enable startupProbe on JanusGraph containers                                                                                                                                                                                                                                 | `false`                            |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                                                                                       | `90`                               |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                                                                              | `10`                               |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                                                                             | `5`                                |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                                                                           | `5`                                |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                                                                           | `1`                                |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                                                                                          | `{}`                               |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                                                                                         | `{}`                               |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                                                                                                           | `{}`                               |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (secondary.resources is recommended for production).                                                         | `xlarge`                           |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                                                            | `{}`                               |
| `podSecurityContext.enabled`                        | Enable security context for JanusGraph pods                                                                                                                                                                                                                                  | `true`                             |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                                                                           | `Always`                           |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                                                                               | `[]`                               |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                                                                                  | `[]`                               |
| `podSecurityContext.fsGroup`                        | Group ID for the mounted volumes' filesystem                                                                                                                                                                                                                                 | `1001`                             |
| `containerSecurityContext.enabled`                  | JanusGraph container securityContext                                                                                                                                                                                                                                         | `true`                             |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                                                                             | `{}`                               |
| `containerSecurityContext.runAsUser`                | User ID for the JanusGraph container                                                                                                                                                                                                                                         | `1001`                             |
| `containerSecurityContext.runAsGroup`               | Group ID for the JanusGraph container                                                                                                                                                                                                                                        | `1001`                             |
| `containerSecurityContext.runAsNonRoot`             | Set secondary container's Security Context runAsNonRoot                                                                                                                                                                                                                      | `true`                             |
| `containerSecurityContext.privileged`               | Set secondary container's Security Context privileged                                                                                                                                                                                                                        | `false`                            |
| `containerSecurityContext.allowPrivilegeEscalation` | Set secondary container's Security Context allowPrivilegeEscalation                                                                                                                                                                                                          | `false`                            |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                                                                                      | `true`                             |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                                                                           | `["ALL"]`                          |
| `containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                                                                                                             | `RuntimeDefault`                   |
| `command`                                           | Override default container command (useful when using custom images)                                                                                                                                                                                                         | `[]`                               |
| `args`                                              | Override default container args (useful when using custom images)                                                                                                                                                                                                            | `[]`                               |
| `hostAliases`                                       | JanusGraph pods host aliases                                                                                                                                                                                                                                                 | `[]`                               |
| `annotations`                                       | Annotations for JanusGraph deployment/statefulset                                                                                                                                                                                                                            | `{}`                               |
| `podLabels`                                         | Extra labels for JanusGraph pods                                                                                                                                                                                                                                             | `{}`                               |
| `podAnnotations`                                    | Annotations for JanusGraph pods                                                                                                                                                                                                                                              | `{}`                               |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                                                                          | `""`                               |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                                                                     | `soft`                             |
| `pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                                                                                                                              | `true`                             |
| `pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                                                                                                                               | `""`                               |
| `pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable                                                                                                                                                                                                               | `""`                               |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                                                                    | `""`                               |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                                                                                                                                        | `""`                               |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                                                                                                                                     | `[]`                               |
| `affinity`                                          | Affinity for JanusGraph pods assignment                                                                                                                                                                                                                                      | `{}`                               |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                                                                                                                           | `false`                            |
| `nodeSelector`                                      | Node labels for JanusGraph pods assignment                                                                                                                                                                                                                                   | `{}`                               |
| `tolerations`                                       | Tolerations for JanusGraph pods assignment                                                                                                                                                                                                                                   | `[]`                               |
| `updateStrategy.type`                               | JanusGraph strategy type                                                                                                                                                                                                                                                     | `RollingUpdate`                    |
| `priorityClassName`                                 | JanusGraph pods' priorityClassName                                                                                                                                                                                                                                           | `""`                               |
| `topologySpreadConstraints`                         | Topology Spread Constraints for pod assignment spread across your cluster among failure-domains. Evaluated as a template                                                                                                                                                     | `[]`                               |
| `schedulerName`                                     | Name of the k8s scheduler (other than default) for JanusGraph pods                                                                                                                                                                                                           | `""`                               |
| `terminationGracePeriodSeconds`                     | Seconds Redmine pod needs to terminate gracefully                                                                                                                                                                                                                            | `""`                               |
| `lifecycleHooks`                                    | for the JanusGraph container(s) to automate configuration before or after startup                                                                                                                                                                                            | `{}`                               |
| `extraEnvVars`                                      | Array with extra environment variables to add to JanusGraph nodes                                                                                                                                                                                                            | `[]`                               |
| `extraEnvVarsCM`                                    | Name of existing ConfigMap containing extra env vars for JanusGraph nodes                                                                                                                                                                                                    | `""`                               |
| `extraEnvVarsSecret`                                | Name of existing Secret containing extra env vars for JanusGraph nodes                                                                                                                                                                                                       | `""`                               |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the JanusGraph pod(s)                                                                                                                                                                                                | `[]`                               |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the JanusGraph container(s)                                                                                                                                                                                     | `[]`                               |
| `sidecars`                                          | Add additional sidecar containers to the JanusGraph pod(s)                                                                                                                                                                                                                   | `[]`                               |
| `initContainers`                                    | Add additional init containers to the JanusGraph pod(s)                                                                                                                                                                                                                      | `[]`                               |

### Autoscaling

| Name                                  | Description                                                                                    | Value   |
| ------------------------------------- | ---------------------------------------------------------------------------------------------- | ------- |
| `autoscaling.vpa.enabled`             | Enable VPA                                                                                     | `false` |
| `autoscaling.vpa.annotations`         | Annotations for VPA resource                                                                   | `{}`    |
| `autoscaling.vpa.controlledResources` | VPA List of resources that the vertical pod autoscaler can control. Defaults to cpu and memory | `[]`    |
| `autoscaling.vpa.maxAllowed`          | VPA Max allowed resources for the pod                                                          | `{}`    |
| `autoscaling.vpa.minAllowed`          | VPA Min allowed resources for the pod                                                          | `{}`    |

### VPA update policy

| Name                                      | Description                                                                                                                                                            | Value   |
| ----------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `autoscaling.vpa.updatePolicy.updateMode` | Autoscaling update policy Specifies whether recommended updates are applied when a Pod is started and whether recommended updates are applied during the life of a Pod | `Auto`  |
| `autoscaling.hpa.enabled`                 | Enable HPA                                                                                                                                                             | `false` |
| `autoscaling.hpa.minReplicas`             | Minimum number of replicas                                                                                                                                             | `""`    |
| `autoscaling.hpa.maxReplicas`             | Maximum number of replicas                                                                                                                                             | `""`    |
| `autoscaling.hpa.targetCPU`               | Target CPU utilization percentage                                                                                                                                      | `""`    |
| `autoscaling.hpa.targetMemory`            | Target Memory utilization percentage                                                                                                                                   | `""`    |

### Traffic Exposure Parameters

| Name                               | Description                                                                           | Value          |
| ---------------------------------- | ------------------------------------------------------------------------------------- | -------------- |
| `service.type`                     | JanusGraph service type                                                               | `LoadBalancer` |
| `service.ports.gremlin`            | JanusGraph service Gremlin port                                                       | `8182`         |
| `service.nodePorts.gremlin`        | Node port for Gremlin                                                                 | `""`           |
| `service.clusterIP`                | JanusGraph service Cluster IP                                                         | `""`           |
| `service.loadBalancerIP`           | JanusGraph service Load Balancer IP                                                   | `""`           |
| `service.loadBalancerSourceRanges` | JanusGraph service Load Balancer sources                                              | `[]`           |
| `service.externalTrafficPolicy`    | JanusGraph service external traffic policy                                            | `Cluster`      |
| `service.annotations`              | Additional custom annotations for JanusGraph service                                  | `{}`           |
| `service.extraPorts`               | Extra ports to expose in JanusGraph service (normally used with the `sidecars` value) | `[]`           |
| `service.sessionAffinity`          | Control where client requests go, to the same pod or round-robin                      | `None`         |
| `service.sessionAffinityConfig`    | Additional settings for the sessionAffinity                                           | `{}`           |

### Persistence Parameters

| Name                         | Description                                                                                                                           | Value                      |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- | -------------------------- |
| `persistence.enabled`        | Enable persistence using Persistent Volume Claims                                                                                     | `false`                    |
| `persistence.mountPath`      | Path to mount the volume at.                                                                                                          | `/bitnami/janusgraph/data` |
| `persistence.subPath`        | The subdirectory of the volume to mount to, useful in dev environments and one PV for multiple services                               | `""`                       |
| `persistence.storageClass`   | Storage class of backing PVC                                                                                                          | `""`                       |
| `persistence.annotations`    | Persistent Volume Claim annotations                                                                                                   | `{}`                       |
| `persistence.accessModes`    | Persistent Volume Access Modes                                                                                                        | `["ReadWriteOnce"]`        |
| `persistence.size`           | Size of data volume                                                                                                                   | `8Gi`                      |
| `persistence.existingClaim`  | The name of an existing PVC to use for persistence                                                                                    | `""`                       |
| `persistence.selector`       | Selector to match an existing Persistent Volume for Janusgraph data PVC                                                               | `{}`                       |
| `persistence.dataSource`     | Custom PVC data source                                                                                                                | `{}`                       |
| `persistence.resourcePolicy` | Setting it to "keep" to avoid removing PVCs during a helm delete operation. Leaving it empty will delete PVCs after the chart deleted | `""`                       |

### Prometheus metrics parameters

| Name                                                        | Description                                                                                                                                                                                                                | Value                          |
| ----------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------ |
| `metrics.enabled`                                           | Enable the export of Prometheus metrics                                                                                                                                                                                    | `false`                        |
| `metrics.image.registry`                                    | JMX exporter image registry                                                                                                                                                                                                | `REGISTRY_NAME`                |
| `metrics.image.repository`                                  | JMX exporter image repository                                                                                                                                                                                              | `REPOSITORY_NAME/jmx-exporter` |
| `metrics.image.digest`                                      | JMX exporter image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                               | `""`                           |
| `metrics.image.pullPolicy`                                  | JMX exporter image pull policy                                                                                                                                                                                             | `IfNotPresent`                 |
| `metrics.image.pullSecrets`                                 | Specify docker-registry secret names as an array                                                                                                                                                                           | `[]`                           |
| `metrics.containerSecurityContext.enabled`                  | Enable Prometheus JMX exporter containers' Security Context                                                                                                                                                                | `true`                         |
| `metrics.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                           | `{}`                           |
| `metrics.containerSecurityContext.runAsUser`                | Set Prometheus JMX exporter containers' Security Context runAsUser                                                                                                                                                         | `1001`                         |
| `metrics.containerSecurityContext.runAsGroup`               | Group ID for the Prometheus JMX exporter container                                                                                                                                                                         | `1001`                         |
| `metrics.containerSecurityContext.runAsNonRoot`             | Set Prometheus JMX exporter containers' Security Context runAsNonRoot                                                                                                                                                      | `true`                         |
| `metrics.containerSecurityContext.privileged`               | Set Prometheus JMX exporter container's Security Context privileged                                                                                                                                                        | `false`                        |
| `metrics.containerSecurityContext.allowPrivilegeEscalation` | Set Prometheus JMX exporter containers' Security Context allowPrivilegeEscalation                                                                                                                                          | `false`                        |
| `metrics.containerSecurityContext.readOnlyRootFilesystem`   | Set Prometheus JMX exporter containers' Security Context readOnlyRootFilesystem                                                                                                                                            | `true`                         |
| `metrics.containerSecurityContext.capabilities.drop`        | Set Prometheus JMX exporter containers' Security Context capabilities to be dropped                                                                                                                                        | `["ALL"]`                      |
| `metrics.containerSecurityContext.seccompProfile.type`      | Set Prometheus JMX exporter container's Security Context seccomp profile                                                                                                                                                   | `RuntimeDefault`               |
| `metrics.containerPorts.metrics`                            | Prometheus JMX exporter metrics container port                                                                                                                                                                             | `5556`                         |
| `metrics.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, small, medium, large, xlarge, 2xlarge). This is ignored if metrics.resources is set (metrics.resources is recommended for production). | `nano`                         |
| `metrics.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                          | `{}`                           |
| `metrics.livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                                                                       | `true`                         |
| `metrics.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                                    | `60`                           |
| `metrics.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                           | `10`                           |
| `metrics.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                          | `10`                           |
| `metrics.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                                        | `3`                            |
| `metrics.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                                        | `1`                            |
| `metrics.readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                                                                      | `true`                         |
| `metrics.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                                   | `30`                           |
| `metrics.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                          | `10`                           |
| `metrics.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                         | `10`                           |
| `metrics.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                                       | `3`                            |
| `metrics.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                                       | `1`                            |
| `metrics.service.ports.metrics`                             | Prometheus JMX exporter metrics service port                                                                                                                                                                               | `5556`                         |
| `metrics.service.clusterIP`                                 | Static clusterIP or None for headless services                                                                                                                                                                             | `""`                           |
| `metrics.service.sessionAffinity`                           | Control where client requests go, to the same pod or round-robin                                                                                                                                                           | `None`                         |
| `metrics.service.annotations`                               | Annotations for the Prometheus JMX exporter service                                                                                                                                                                        | `{}`                           |
| `metrics.config`                                            | Configuration file for JMX exporter                                                                                                                                                                                        | `""`                           |
| `metrics.existingConfigmap`                                 | Name of existing ConfigMap with JMX exporter configuration                                                                                                                                                                 | `""`                           |
| `metrics.serviceMonitor.enabled`                            | if `true`, creates a Prometheus Operator ServiceMonitor (also requires `metrics.enabled` to be `true`)                                                                                                                     | `false`                        |
| `metrics.serviceMonitor.namespace`                          | Namespace in which Prometheus is running                                                                                                                                                                                   | `""`                           |
| `metrics.serviceMonitor.annotations`                        | Additional custom annotations for the ServiceMonitor                                                                                                                                                                       | `{}`                           |
| `metrics.serviceMonitor.labels`                             | Extra labels for the ServiceMonitor                                                                                                                                                                                        | `{}`                           |
| `metrics.serviceMonitor.jobLabel`                           | The name of the label on the target service to use as the job name in Prometheus                                                                                                                                           | `""`                           |
| `metrics.serviceMonitor.honorLabels`                        | honorLabels chooses the metric's labels on collisions with target labels                                                                                                                                                   | `false`                        |
| `metrics.serviceMonitor.interval`                           | Interval at which metrics should be scraped.                                                                                                                                                                               | `""`                           |
| `metrics.serviceMonitor.scrapeTimeout`                      | Timeout after which the scrape is ended                                                                                                                                                                                    | `""`                           |
| `metrics.serviceMonitor.metricRelabelings`                  | Specify additional relabeling of metrics                                                                                                                                                                                   | `[]`                           |
| `metrics.serviceMonitor.relabelings`                        | Specify general relabeling                                                                                                                                                                                                 | `[]`                           |
| `metrics.serviceMonitor.selector`                           | Prometheus instance selector labels                                                                                                                                                                                        | `{}`                           |

### Other Parameters

| Name                                                   | Description                                                                                     | Value                      |
| ------------------------------------------------------ | ----------------------------------------------------------------------------------------------- | -------------------------- |
| `volumePermissions.enabled`                            | Enable init container that changes the owner/group of the PV mount point to `runAsUser:fsGroup` | `false`                    |
| `volumePermissions.image.registry`                     | OS Shell + Utility image registry                                                               | `REGISTRY_NAME`            |
| `volumePermissions.image.repository`                   | OS Shell + Utility image repository                                                             | `REPOSITORY_NAME/os-shell` |
| `volumePermissions.image.pullPolicy`                   | OS Shell + Utility image pull policy                                                            | `IfNotPresent`             |
| `volumePermissions.image.pullSecrets`                  | OS Shell + Utility image pull secrets                                                           | `[]`                       |
| `volumePermissions.resources.limits`                   | The resources limits for the init container                                                     | `{}`                       |
| `volumePermissions.resources.requests`                 | The requested resources for the init container                                                  | `{}`                       |
| `volumePermissions.containerSecurityContext.runAsUser` | Set init container's Security Context runAsUser                                                 | `0`                        |
| `serviceAccount.create`                                | Specifies whether a ServiceAccount should be created                                            | `true`                     |
| `serviceAccount.name`                                  | The name of the ServiceAccount to use.                                                          | `""`                       |
| `serviceAccount.annotations`                           | Additional Service Account annotations (evaluated as a template)                                | `{}`                       |
| `serviceAccount.automountServiceAccountToken`          | Automount service account token for the server service account                                  | `false`                    |

### NetworkPolicy parameters

| Name                                    | Description                                                                                                              | Value   |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ | ------- |
| `networkPolicy.enabled`                 | Enable creation of NetworkPolicy resources                                                                               | `true`  |
| `networkPolicy.allowExternal`           | Accept connections from everywhere. Anyone who connects can run commands in the container, as there is no authentication | `false` |
| `networkPolicy.allowExternalEgress`     | Allow the pod to access any range of port and all destinations.                                                          | `true`  |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                             | `[]`    |
| `networkPolicy.extraEgress`             | Add extra ingress rules to the NetworkPolicy                                                                             | `[]`    |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                   | `{}`    |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                               | `{}`    |

### Cassandra storage sub-chart

| Name                                    | Description                                                                                                                                                                                              | Value                |
| --------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------- |
| `cassandra.keyspace`                    | Name for cassandra's janusgraph keyspace                                                                                                                                                                 | `bitnami_janusgraph` |
| `cassandra.dbUser.user`                 | Cassandra admin user                                                                                                                                                                                     | `bn_janusgraph`      |
| `cassandra.dbUser.password`             | Password for `dbUser.user`. Randomly generated if empty                                                                                                                                                  | `""`                 |
| `cassandra.lifecycleHooks`              | LifecycleHooks of the Cassandra containers. The default postStart hook disables the default superuser of Cassandra, whose password is public. The default preStop hook is the one of the Cassandra chart | `{}`                 |
| `cassandra.networkPolicy.allowExternal` | Accept connections to Cassandra from any source. When set to false, only the pods of the same release and the pods with the label `<cassandra fullname>-client: "true"` are accepted                     | `false`              |
| `cassandra.networkPolicy.extraIngress`  | Extra ingress rules for Cassandra. The default rule accepts the other pods of the release                                                                                                                | `[]`                 |
| `cassandra.service.ports.cql`           | Cassandra cql port                                                                                                                                                                                       | `9043`               |

See <https://github.com/bitnami/readme-generator-for-helm> to create the table

Specify each parameter using the `--set key=value[,key=value]` argument to `helm install`. For example,

```console
helm install my-release \
    oci://REGISTRY_NAME/REPOSITORY_NAME/janusgraph
```

> Note: You need to substitute the placeholders `REGISTRY_NAME` and `REPOSITORY_NAME` with a reference to your Helm chart registry and repository. For example, in the case of Bitnami, you need to use `REGISTRY_NAME=registry-1.docker.io` and `REPOSITORY_NAME=bitnamicharts`.
> NOTE: Once this chart is deployed, it is not possible to change the application's access credentials, such as usernames or passwords, using Helm. To change these application credentials after deployment, delete any persistent volumes (PVs) used by the chart and re-deploy it, or use the application's built-in administrative tools if available.

Alternatively, a YAML file that specifies the values for the above parameters can be provided while installing the chart. For example,

```console
helm install my-release -f values.yaml oci://REGISTRY_NAME/REPOSITORY_NAME/janusgraph
```

> Note: You need to substitute the placeholders `REGISTRY_NAME` and `REPOSITORY_NAME` with a reference to your Helm chart registry and repository. For example, in the case of Bitnami, you need to use `REGISTRY_NAME=registry-1.docker.io` and `REPOSITORY_NAME=bitnamicharts`.
> **Tip**: You can use the default [values.yaml](https://github.com/bitnami/charts/blob/main/template/janusgraph/values.yaml)

## Troubleshooting

Find more information about how to deal with common errors related to Bitnami's Helm charts in [this troubleshooting guide](https://docs.bitnami.com/general/how-to/troubleshoot-helm-chart-issues).

## Upgrading

### To 4.0.0

**从 release 以外直接连接自带 Cassandra 的程序会被拦下，包括采集指标的 Prometheus；用默认账号 `cassandra` 登录的也会被拒绝。** 升级前请给客户端加上标签 `<Cassandra 的 fullname>-client: "true"`，或者用 `cassandra.networkPolicy.ingressNSMatchLabels` 放行，并改用 chart 建的账号。

升级时 Cassandra 会重启。以前能连上它的程序都可能用默认账号读写数据或新建账号，升级后请用 `LIST ROLES;` 检查一遍。

### To 3.1.0

不需要改动参数。

- 从 2.0.0 或更早的版本直接升级时，密码会自动生成，不再需要传入 `auth.password`。
- 准备登录配置的初始化容器可以用 `auth.resources` 或 `auth.resourcesPreset` 设置资源。集群要求请求和上限相等时，需要设置它，否则 Pod 会被拒绝。

### To 3.0.0

**没有提供密码的客户端会被拒绝。** 升级后请按安装提示取出密码，并在客户端的配置里加上 `username` 和 `password`。图里的数据不受影响。需要保持原样的，设置 `auth.enabled=false`，这时所有被放行的程序都可以在容器里执行命令。

### To 2.0.0

**没有标签的客户端会被拦下。** 升级前请给它们加上标签，或者按[本 fork 的改动](#本-fork-的改动)里的说明放行。需要保持原样的，把 `networkPolicy.allowExternal` 设为 `true`，这时任何能连上的人都可以在容器里执行命令。

### To 1.1.0

This version introduces image verification for security purposes. To disable it, set `global.security.allowInsecureImages` to `true`. More details at [GitHub issue](https://github.com/bitnami/charts/issues/30850).

### To 1.0.0

This major updates the Cassandra version from 4.1.x to 5.0.x. Instead of overwritting it in this chart values, it will automatically use the version defined in the cassandra subchart.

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