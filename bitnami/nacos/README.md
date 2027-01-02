<!--- app-name: Nacos -->

# Nacos packaged by Broadcom

Nacos 是服务发现、配置管理和服务管理平台。这个 chart 部署单节点或多节点集群的 Nacos 3，数据存放在 MySQL 或 PostgreSQL 中，也可以使用内嵌数据库。

[Overview of Nacos](https://nacos.io)

## TL;DR

```console
helm install nacos oci://REGISTRY_NAME/REPOSITORY_NAME/nacos \
  --set externalDatabase.host=DB_HOST \
  --set externalDatabase.password=DB_PASSWORD
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字，大写的值换成自己的。

只想试用时，可以部署一个不需要数据库的单节点：

```console
helm install nacos oci://REGISTRY_NAME/REPOSITORY_NAME/nacos \
  --set architecture=standalone \
  --set externalDatabase.enabled=false
```

## Introduction

默认部署三个节点的集群，配置保存在外部的 MySQL。chart 不部署数据库，需要事先准备好。

| 场景 | 参数 |
| --- | --- |
| 集群 + 外部数据库（默认，推荐用于生产） | `externalDatabase.host` 等 |
| 集群 + 内嵌数据库 | `externalDatabase.enabled=false` |
| 单节点 + 外部数据库 | `architecture=standalone` |
| 单节点 + 内嵌数据库 | `architecture=standalone`、`externalDatabase.enabled=false` |

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- 支持动态创建存储卷的 StorageClass
- MySQL 8 或 PostgreSQL（测试过 MySQL 8.4 和 PostgreSQL 17）；使用内嵌数据库时不需要

## Installing the Chart

下文都假设 release 名为 `nacos`。使用其他名字时，资源的名字以安装后的提示为准。

生产环境建议把数据库密码放在 Secret 里：

```console
kubectl create secret generic nacos-database --from-literal=password=DB_PASSWORD
```

```yaml
externalDatabase:
  type: postgresql
  host: DB_HOST
  user: nacos
  database: nacos
  existingSecret: nacos-database
```

### Logging in

Nacos 3 没有默认密码。chart 在安装后立即创建管理员 `nacos`，密码随机生成，这样查看：

```console
kubectl get secret nacos -o jsonpath='{.data.admin-password}' | base64 -d
```

打开控制台：

```console
kubectl port-forward svc/nacos 8080:8080
```

然后访问 `http://127.0.0.1:8080/`。注意 Nacos 3 的控制台在根路径，不再是 `/nacos`。

## Uninstalling the Chart

```console
helm uninstall nacos
```

PVC 和外部数据库里的数据都会保留。确定不再需要时，手动删除 PVC：

```console
kubectl delete pvc -l app.kubernetes.io/instance=nacos,app.kubernetes.io/name=nacos
```

chart 生成的密码会随 Secret 一起删除。之后用同一个数据库重新安装时，见[管理员密码](#administrator-password)。

## Configuration and installation details

### Database

`initDatabase.enabled=true`（默认）时，每个 Pod 启动前会检查数据库，缺什么就建什么，建表语句来自 Nacos 镜像：

- 数据库不存在时尝试创建，这需要相应的权限。没有权限时请先手动创建空的数据库。
- MySQL：只创建缺少的表，不修改已有的表。
- PostgreSQL：只在一张表都没有时创建。以后升级 Nacos 如果需要新的表，要手动执行。

使用 PostgreSQL 时，表建在该用户默认的 schema 里。

数据库连接的参数用 `externalDatabase.jdbcParameters` 修改，它会**替换**全部默认值，默认值见 `templates/_helpers.tpl`。MySQL 默认不加密连接（`useSSL=false`）。

### Administrator password

- 指定密码：设置 `auth.adminPassword`，或者用 `auth.existingSecret`。
- 密码只在创建用户时使用。之后请在控制台修改，**修改 Secret 或参数不会改变已有的密码**。
- 数据库里已经有管理员而密码不一致时，安装会失败，避免误用别人创建的管理员。重新安装时请设置原来的密码，或者用 `auth.createAdminUser=false` 跳过。
- 设为 `auth.createAdminUser=false` 而数据库是新的，请马上在控制台设置密码：在那之前，任何能访问 Nacos 的人都可以创建管理员。

查看创建失败的原因：

```console
kubectl logs -l job-name=nacos-create-admin
```

### Credentials between the nodes

节点之间的身份标识和签发 token 的密钥在第一次安装时随机生成，升级时保持不变。

生成的值依赖 Helm 读取集群里已有的 Secret。先渲染模板再应用的工具（例如 Argo CD，或 `helm template`）做不到这一点，每次都会得到新的值，请使用 `auth.existingSecret`：

```console
kubectl create secret generic nacos-auth \
  --from-literal=admin-password=ADMIN_PASSWORD \
  --from-literal=token="$(openssl rand -base64 48)" \
  --from-literal=identity-key="$(openssl rand -hex 8)" \
  --from-literal=identity-value="$(openssl rand -hex 16)"
```

修改已有 Secret 的内容后，需要自己重启 Pod：`kubectl rollout restart statefulset nacos`。

### Nacos configuration

每次启动时，chart 都会用镜像自带的 `application.properties` 加上自己的配置重新生成配置文件，因此修改参数或升级镜像都会生效。添加或覆盖配置：

```yaml
extraConfiguration: |
  nacos.naming.empty-service.auto-clean=true
```

用 `existingConfigmap` 可以完全替换 chart 的配置，这时数据库、鉴权等配置都要自己写。

### Ports

| 容器端口 | 用途 | Service |
| --- | --- | --- |
| 8080 | 控制台 | `nacos` |
| 8848 | 客户端 HTTP API、监控指标 | `nacos` |
| 9848 | 客户端 gRPC | `nacos` |
| 9849 | 节点之间的 gRPC | `nacos-headless` |
| 7848 | 节点之间的 Raft | `nacos-headless` |
| 9080 | AI registry，需要启用 `aiRegistry` | `nacos` |
| 18848 | xDS/MCP，需要启用 `istio.enabled` | `nacos` |

gRPC 和 Raft 的端口由 Nacos 根据 `containerPorts.client` 计算（+1000、+1001、-1000），不能单独设置。

客户端也按同样的规则计算：它只配置一个地址，gRPC 用这个端口 +1000。因此**修改 `service.ports.client` 或 `service.nodePorts.client` 时，对应的 `grpc` 要一起改成 +1000**。

### Rolling updates

修改配置或升级镜像时，节点会逐个重启，每个节点约需 100 秒，其中 30 秒是 peer finder 固定的等待时间。三个节点就会超过 Helm 默认的 5 分钟，使用 `--wait` 时请加大超时，GitOps 工具里的超时也一样：

```console
helm upgrade nacos oci://REGISTRY_NAME/REPOSITORY_NAME/nacos -f my-values.yaml --wait --timeout 15m
```

### Embedded database

`externalDatabase.enabled=false` 的集群用 Raft 在节点之间复制数据，数据只在 PVC 里。

节点重启后，可能因为暂时找不到 Raft 的 leader 而退出，并自动重启几次后恢复。测试中，所有节点同时重启时有一个节点用了约 8 分钟；三个节点逐个更新共用了约 9 分钟。数据都没有丢失。生产环境建议使用外部数据库。

### Scaling

```console
helm upgrade nacos oci://REGISTRY_NAME/REPOSITORY_NAME/nacos -f my-values.yaml --set replicaCount=5
```

peer finder（默认启用）会自动更新节点列表，原有的节点不会重启。节点数请用奇数。设置 `peerFinder.enabled=false` 后节点列表是固定的，修改节点数会重启所有节点。

缩容时注意：

- 一次只减少少数节点。持久化实例和内嵌数据库用 Raft 保存，同时减少一半以上的节点会失去多数派。
- 减少节点后 PVC 会保留，除非设置 `persistentVolumeClaimRetentionPolicy`。

`autoscaling.hpa.enabled` 只适合临时实例，需要外部数据库和 peer finder。

### Resources

默认的 `resourcesPreset=large` 能容纳默认的 1 GiB 堆内存。增大 `jvm.xmx` 时请同时设置 `resources`，内存上限至少比堆大 1 GiB。生产环境请根据实际负载设置 `resources`。

启动很耗 CPU：测试中三个节点同时启动约需两分钟。CPU 不足、启动更慢时，请增大 `startupProbe.failureThreshold`。

### Ingress

Ingress 只转发控制台：

```yaml
ingress:
  enabled: true
  ingressClassName: nginx
  hostname: nacos.example.com
  tls: true
  annotations:
    cert-manager.io/cluster-issuer: ISSUER_NAME
```

证书放在名为 `<hostname>-tls` 的 Secret 里。客户端使用 gRPC，集群外的客户端请通过 `service.type=LoadBalancer` 或 `NodePort` 访问。

### Metrics

设置 `metrics.enabled=true` 后，指标在 `nacos-metrics` 这个 Service 的 `/nacos/actuator/prometheus`。使用 Prometheus Operator 时再加上 `metrics.serviceMonitor.enabled=true`。

> 这个接口不需要登录，而且和客户端 API 使用同一个端口，能访问 8848 端口的客户端都能读取。

`metrics.serviceDiscovery.enabled` 是另一个功能：让 Prometheus 从 Nacos 发现要监控的服务。启用鉴权时，它只接受 HTTP Basic 认证：

```yaml
scrape_configs:
  - job_name: nacos-services
    http_sd_configs:
      - url: http://nacos.NAMESPACE.svc.cluster.local:8848/nacos/prometheus
        basic_auth:
          username: nacos
          password_file: /etc/prometheus/nacos-password
```

### Kubernetes services and Istio

- `k8sSync.enabled=true`：把 Kubernetes 的 Service 注册到 Nacos。chart 会创建一个可以读取整个集群 Service 和 Endpoints 的 ClusterRole。
- `istio.enabled=true`：通过 18848 端口把 Nacos 里的服务提供给 Istio。

### Network policy

默认创建 NetworkPolicy：客户端端口对所有来源开放，9849 和 7848 只对 Nacos 节点开放。设置 `networkPolicy.allowExternal=false` 后，只有带标签 `nacos-client: "true"` 的 Pod 可以访问，包括监控；其他来源用 `networkPolicy.ingressNSMatchLabels` 或 `networkPolicy.extraIngress` 添加。

设置 `networkPolicy.allowExternalEgress=false` 后，Nacos 只能访问 DNS、数据库的端口和其他节点。使用 `k8sSync`、Elasticsearch 或 InfluxDB 时，用 `networkPolicy.extraEgress` 放行。

### Private registry

使用 `global.imageRegistry` 或改用其他镜像时，Bitnami 的检查会要求同时设置 `global.security.allowInsecureImages=true`。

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

| Name                     | Description                                                                             | Value           |
| ------------------------ | --------------------------------------------------------------------------------------- | --------------- |
| `kubeVersion`            | Override Kubernetes version                                                             | `""`            |
| `nameOverride`           | String to partially override common.names.fullname                                      | `""`            |
| `fullnameOverride`       | String to fully override common.names.fullname                                          | `""`            |
| `namespaceOverride`      | String to fully override common.names.namespace                                         | `""`            |
| `commonLabels`           | Labels to add to all deployed objects                                                   | `{}`            |
| `commonAnnotations`      | Annotations to add to all deployed objects                                              | `{}`            |
| `extraDeploy`            | Array of extra objects to deploy with the release                                       | `[]`            |
| `clusterDomain`          | Kubernetes cluster domain name                                                          | `cluster.local` |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden) | `false`         |
| `diagnosticMode.command` | Command to override all containers in the statefulset                                   | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers in the statefulset                                      | `["infinity"]`  |

### Nacos parameters

| Name                                  | Description                                                                                                                                                                                                                                                                            | Value                |
| ------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------- |
| `image.registry`                      | Nacos image registry                                                                                                                                                                                                                                                                   | `docker.io`          |
| `image.repository`                    | Nacos image repository                                                                                                                                                                                                                                                                 | `nacos/nacos-server` |
| `image.digest`                        | Nacos image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                                                                                  | `""`                 |
| `image.pullPolicy`                    | Nacos image pull policy                                                                                                                                                                                                                                                                | `IfNotPresent`       |
| `image.pullSecrets`                   | Nacos image pull secrets                                                                                                                                                                                                                                                               | `[]`                 |
| `architecture`                        | Nacos architecture. Allowed values: `standalone`, `cluster`                                                                                                                                                                                                                            | `cluster`            |
| `replicaCount`                        | Number of Nacos nodes. Use an odd number. Ignored when `architecture=standalone`                                                                                                                                                                                                       | `3`                  |
| `auth.enabled`                        | Require clients (SDK, gRPC and HTTP API) to authenticate                                                                                                                                                                                                                               | `true`               |
| `auth.adminEnabled`                   | Require authentication in the admin API                                                                                                                                                                                                                                                | `true`               |
| `auth.consoleEnabled`                 | Require authentication in the console                                                                                                                                                                                                                                                  | `true`               |
| `auth.createAdminUser`                | Create the user `nacos`, the administrator, right after the installation                                                                                                                                                                                                               | `true`               |
| `auth.createAdminJob.resourcesPreset` | Set the resources of the job that creates the administrator according to one common preset (allowed values: none, nano, small, medium, large, xlarge, 2xlarge). This is ignored if auth.createAdminJob.resources is set (auth.createAdminJob.resources is recommended for production). | `nano`               |
| `auth.createAdminJob.resources`       | Set the requests and limits of the job that creates the administrator (essential for production workloads)                                                                                                                                                                             | `{}`                 |
| `auth.adminPassword`                  | Password of the user `nacos`. Generated when empty. It is only used to create the user                                                                                                                                                                                                 | `""`                 |
| `auth.token`                          | Secret key that signs the access tokens, the Base64 encoding of at least 32 bytes. Generated when empty                                                                                                                                                                                | `""`                 |
| `auth.identityKey`                    | Name of the HTTP header the nodes identify themselves with. Generated when empty                                                                                                                                                                                                       | `""`                 |
| `auth.identityValue`                  | Value of that header. Generated when empty                                                                                                                                                                                                                                             | `""`                 |
| `auth.existingSecret`                 | Name of an existing secret with these credentials. The ones set above are ignored                                                                                                                                                                                                      | `""`                 |
| `auth.existingSecretAdminPasswordKey` | Key of the existing secret with the password of the user `nacos`                                                                                                                                                                                                                       | `admin-password`     |
| `auth.existingSecretTokenKey`         | Key of the existing secret with the secret key of the access tokens                                                                                                                                                                                                                    | `token`              |
| `auth.existingSecretIdentityKeyKey`   | Key of the existing secret with the name of the identity header                                                                                                                                                                                                                        | `identity-key`       |
| `auth.existingSecretIdentityValueKey` | Key of the existing secret with the value of the identity header                                                                                                                                                                                                                       | `identity-value`     |
| `extraConfiguration`                  | Properties to add to application.properties. They win over the ones the chart sets                                                                                                                                                                                                     | `""`                 |
| `existingConfigmap`                   | Name of an existing ConfigMap with a key `custom.properties`, to use instead of all the properties the chart sets                                                                                                                                                                      | `""`                 |
| `jvm.xms`                             | Initial heap size                                                                                                                                                                                                                                                                      | `1g`                 |
| `jvm.xmx`                             | Maximum heap size                                                                                                                                                                                                                                                                      | `1g`                 |
| `jvm.xmn`                             | Size of the young generation                                                                                                                                                                                                                                                           | `512m`               |
| `jvm.metaspaceSize`                   | Initial metaspace size. Only used when `architecture=cluster`                                                                                                                                                                                                                          | `128m`               |
| `jvm.maxMetaspaceSize`                | Maximum metaspace size. Only used when `architecture=cluster`                                                                                                                                                                                                                          | `320m`               |
| `jvm.maxDirectMemorySize`             | Maximum direct memory size. The JVM decides when empty                                                                                                                                                                                                                                 | `""`                 |
| `jvm.extraOpts`                       | Additional JVM options                                                                                                                                                                                                                                                                 | `""`                 |
| `aiRegistry.mcp.enabled`              | Serve the MCP registry API                                                                                                                                                                                                                                                             | `false`              |
| `aiRegistry.skill.enabled`            | Serve the skill registry API                                                                                                                                                                                                                                                           | `false`              |
| `istio.enabled`                       | Serve the services registered in Nacos to Istio                                                                                                                                                                                                                                        | `false`              |
| `istio.fullPush`                      | Push all the services on each change, instead of only the ones that changed                                                                                                                                                                                                            | `true`               |
| `k8sSync.enabled`                     | Register the services of the Kubernetes cluster in Nacos                                                                                                                                                                                                                               | `false`              |
| `command`                             | Override default container command (useful when using custom images)                                                                                                                                                                                                                   | `[]`                 |
| `args`                                | Override default container args (useful when using custom images)                                                                                                                                                                                                                      | `[]`                 |
| `extraEnvVars`                        | Array with extra environment variables to add to Nacos nodes                                                                                                                                                                                                                           | `[]`                 |
| `extraEnvVarsCM`                      | Name of existing ConfigMap containing extra env vars for Nacos nodes                                                                                                                                                                                                                   | `""`                 |
| `extraEnvVarsSecret`                  | Name of existing Secret containing extra env vars for Nacos nodes                                                                                                                                                                                                                      | `""`                 |

### Statefulset parameters

| Name                                                | Description                                                                                                                                                                                                       | Value            |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `containerPorts.http`                               | Nacos console container port                                                                                                                                                                                      | `8080`           |
| `containerPorts.client`                             | Nacos client API container port. Nacos derives three more from it: +1000 for the gRPC clients, +1001 for gRPC between the nodes and -1000 for Raft                                                                | `8848`           |
| `containerPorts.registry`                           | Nacos AI registry container port                                                                                                                                                                                  | `9080`           |
| `podManagementPolicy`                               | StatefulSet controller supports relax its ordering guarantees while preserving its uniqueness and identity guarantees. There are two valid pod management policies: `OrderedReady` and `Parallel`                 | `Parallel`       |
| `updateStrategy.type`                               | Nacos statefulset strategy type                                                                                                                                                                                   | `RollingUpdate`  |
| `updateStrategy.rollingUpdate`                      | Nacos statefulset rolling update configuration parameters                                                                                                                                                         | `{}`             |
| `revisionHistoryLimit`                              | The number of old history to retain to allow rollback                                                                                                                                                             | `10`             |
| `livenessProbe.enabled`                             | Enable livenessProbe on Nacos containers                                                                                                                                                                          | `true`           |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                           | `10`             |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                  | `10`             |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                 | `5`              |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                               | `6`              |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                               | `1`              |
| `readinessProbe.enabled`                            | Enable readinessProbe on Nacos containers                                                                                                                                                                         | `true`           |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                          | `10`             |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                 | `10`             |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                | `5`              |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                              | `3`              |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                              | `1`              |
| `startupProbe.enabled`                              | Enable startupProbe on Nacos containers                                                                                                                                                                           | `true`           |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                            | `20`             |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                   | `5`              |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                  | `5`              |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                | `60`             |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                | `1`              |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                               | `{}`             |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                              | `{}`             |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                                                | `{}`             |
| `lifecycleHooks`                                    | for the Nacos container(s) to automate configuration before or after startup                                                                                                                                      | `{}`             |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production). | `large`          |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                 | `{}`             |
| `podSecurityContext.enabled`                        | Enable security context for Nacos pods                                                                                                                                                                            | `true`           |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                | `Always`         |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                    | `[]`             |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                       | `[]`             |
| `podSecurityContext.fsGroup`                        | Set Nacos pod's Security Context fsGroup                                                                                                                                                                          | `1000`           |
| `containerSecurityContext.enabled`                  | Enable security context for Nacos containers                                                                                                                                                                      | `true`           |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                  | `{}`             |
| `containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                                                                    | `1000`           |
| `containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                                                                   | `1000`           |
| `containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                                                                 | `true`           |
| `containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                                                                   | `false`          |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                                                                       | `true`           |
| `containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                                                                     | `false`          |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                | `["ALL"]`        |
| `containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                                                              | `RuntimeDefault` |
| `automountServiceAccountToken`                      | Mount Service Account token in pod. It is always mounted when `k8sSync.enabled`                                                                                                                                   | `false`          |
| `hostAliases`                                       | Nacos pods host aliases                                                                                                                                                                                           | `[]`             |
| `podLabels`                                         | Extra labels for Nacos pods                                                                                                                                                                                       | `{}`             |
| `podAnnotations`                                    | Annotations for Nacos pods                                                                                                                                                                                        | `{}`             |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                               | `""`             |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                          | `soft`           |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                         | `""`             |
| `nodeAffinityPreset.key`                            | Node label key to match Ignored if `affinity` is set.                                                                                                                                                             | `""`             |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set.                                                                                                                                                         | `[]`             |
| `affinity`                                          | Affinity for pod assignment                                                                                                                                                                                       | `{}`             |
| `nodeSelector`                                      | Node labels for pod assignment                                                                                                                                                                                    | `{}`             |
| `tolerations`                                       | Tolerations for pod assignment                                                                                                                                                                                    | `[]`             |
| `topologySpreadConstraints`                         | Topology Spread Constraints for pod assignment spread across your cluster among failure domains. Evaluated as a template                                                                                          | `[]`             |
| `priorityClassName`                                 | Name of the existing priority class to be used by Nacos pods, priority class needs to be created beforehand                                                                                                       | `""`             |
| `schedulerName`                                     | Kubernetes pod scheduler registry                                                                                                                                                                                 | `""`             |
| `terminationGracePeriodSeconds`                     | In seconds, time given to the Nacos pod to terminate gracefully                                                                                                                                                   | `""`             |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the Nacos pod(s)                                                                                                                                          | `[]`             |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the Nacos container(s)                                                                                                                               | `[]`             |
| `initContainers`                                    | Add additional init containers to the Nacos pod(s)                                                                                                                                                                | `[]`             |
| `sidecars`                                          | Add additional sidecar containers to the Nacos pod(s)                                                                                                                                                             | `[]`             |
| `pdb.create`                                        | Enable/disable a Pod Disruption Budget creation. Only created when `architecture=cluster`                                                                                                                         | `true`           |
| `pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                                                                    | `""`             |
| `pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `pdb.minAvailable` and `pdb.maxUnavailable` are empty.                                                                    | `""`             |
| `autoscaling.hpa.enabled`                           | Enable HPA for Nacos pods                                                                                                                                                                                         | `false`          |
| `autoscaling.hpa.minReplicas`                       | Minimum number of replicas                                                                                                                                                                                        | `3`              |
| `autoscaling.hpa.maxReplicas`                       | Maximum number of replicas                                                                                                                                                                                        | `7`              |
| `autoscaling.hpa.targetCPU`                         | Target CPU utilization percentage                                                                                                                                                                                 | `70`             |
| `autoscaling.hpa.targetMemory`                      | Target Memory utilization percentage                                                                                                                                                                              | `""`             |
| `autoscaling.hpa.behavior`                          | Scaling behavior. By default it removes at most one node per minute                                                                                                                                               | `{}`             |

### Peer finder parameters

| Name                                                           | Description                                                                                                                                                                                                                             | Value                            |
| -------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------- |
| `peerFinder.enabled`                                           | Find the nodes of the cluster through the DNS records of the headless service. When disabled, the list is fixed and changing `replicaCount` restarts all the nodes                                                                      | `true`                           |
| `peerFinder.image.registry`                                    | Peer finder image registry                                                                                                                                                                                                              | `docker.io`                      |
| `peerFinder.image.repository`                                  | Peer finder image repository                                                                                                                                                                                                            | `nacos/nacos-peer-finder-plugin` |
| `peerFinder.image.digest`                                      | Peer finder image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                             | `""`                             |
| `peerFinder.image.pullPolicy`                                  | Peer finder image pull policy                                                                                                                                                                                                           | `IfNotPresent`                   |
| `peerFinder.image.pullSecrets`                                 | Peer finder image pull secrets                                                                                                                                                                                                          | `[]`                             |
| `peerFinder.containerSecurityContext.enabled`                  | Enable security context for the peer finder container                                                                                                                                                                                   | `true`                           |
| `peerFinder.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                                        | `{}`                             |
| `peerFinder.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                                                                                          | `1000`                           |
| `peerFinder.containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                                                                                         | `1000`                           |
| `peerFinder.containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                                                                                       | `true`                           |
| `peerFinder.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                                                                                         | `false`                          |
| `peerFinder.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                                                                                             | `true`                           |
| `peerFinder.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                                                                                           | `false`                          |
| `peerFinder.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                                      | `["ALL"]`                        |
| `peerFinder.containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                                                                                    | `RuntimeDefault`                 |
| `peerFinder.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if peerFinder.resources is set (peerFinder.resources is recommended for production). | `nano`                           |
| `peerFinder.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                       | `{}`                             |

### Database parameters

| Name                                                             | Description                                                                                                                                                                                                                                 | Value              |
| ---------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------ |
| `externalDatabase.enabled`                                       | Store the configuration in an external database. When disabled, the nodes use the embedded Derby database                                                                                                                                   | `true`             |
| `externalDatabase.type`                                          | Database type. Allowed values: `mysql`, `postgresql`                                                                                                                                                                                        | `mysql`            |
| `externalDatabase.host`                                          | Database host                                                                                                                                                                                                                               | `""`               |
| `externalDatabase.port`                                          | Database port. Defaults to `3306` or `5432`, depending on the type                                                                                                                                                                          | `""`               |
| `externalDatabase.user`                                          | Database user                                                                                                                                                                                                                               | `nacos`            |
| `externalDatabase.database`                                      | Database name                                                                                                                                                                                                                               | `nacos`            |
| `externalDatabase.password`                                      | Database password                                                                                                                                                                                                                           | `""`               |
| `externalDatabase.existingSecret`                                | Name of an existing secret with the database password. `externalDatabase.password` is ignored                                                                                                                                               | `""`               |
| `externalDatabase.existingSecretPasswordKey`                     | Key of the existing secret with the database password                                                                                                                                                                                       | `password`         |
| `externalDatabase.jdbcParameters`                                | Parameters of the JDBC URL, without the `?`. The chart has defaults for each type                                                                                                                                                           | `""`               |
| `externalDatabase.pool.connectionTimeout`                        | Milliseconds to wait for a connection                                                                                                                                                                                                       | `30000`            |
| `externalDatabase.pool.validationTimeout`                        | Milliseconds to wait for a connection to be validated                                                                                                                                                                                       | `10000`            |
| `externalDatabase.pool.maximumPoolSize`                          | Maximum number of connections                                                                                                                                                                                                               | `20`               |
| `externalDatabase.pool.minimumIdle`                              | Minimum number of idle connections                                                                                                                                                                                                          | `2`                |
| `initDatabase.enabled`                                           | Create the database and the tables before Nacos starts                                                                                                                                                                                      | `true`             |
| `initDatabase.mysql.image.registry`                              | MySQL client image registry                                                                                                                                                                                                                 | `docker.io`        |
| `initDatabase.mysql.image.repository`                            | MySQL client image repository                                                                                                                                                                                                               | `library/mysql`    |
| `initDatabase.mysql.image.digest`                                | MySQL client image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                                | `""`               |
| `initDatabase.mysql.image.pullPolicy`                            | MySQL client image pull policy                                                                                                                                                                                                              | `IfNotPresent`     |
| `initDatabase.mysql.image.pullSecrets`                           | MySQL client image pull secrets                                                                                                                                                                                                             | `[]`               |
| `initDatabase.postgresql.image.registry`                         | PostgreSQL client image registry                                                                                                                                                                                                            | `docker.io`        |
| `initDatabase.postgresql.image.repository`                       | PostgreSQL client image repository                                                                                                                                                                                                          | `library/postgres` |
| `initDatabase.postgresql.image.digest`                           | PostgreSQL client image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                           | `""`               |
| `initDatabase.postgresql.image.pullPolicy`                       | PostgreSQL client image pull policy                                                                                                                                                                                                         | `IfNotPresent`     |
| `initDatabase.postgresql.image.pullSecrets`                      | PostgreSQL client image pull secrets                                                                                                                                                                                                        | `[]`               |
| `initDatabase.containerSecurityContext.enabled`                  | Enable security context for the container that creates the tables                                                                                                                                                                           | `true`             |
| `initDatabase.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                                            | `{}`               |
| `initDatabase.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                                                                                              | `1000`             |
| `initDatabase.containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                                                                                             | `1000`             |
| `initDatabase.containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                                                                                           | `true`             |
| `initDatabase.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                                                                                             | `false`            |
| `initDatabase.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                                                                                                 | `true`             |
| `initDatabase.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                                                                                               | `false`            |
| `initDatabase.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                                          | `["ALL"]`          |
| `initDatabase.containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                                                                                        | `RuntimeDefault`   |
| `initDatabase.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if initDatabase.resources is set (initDatabase.resources is recommended for production). | `micro`            |
| `initDatabase.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                           | `{}`               |

### Traffic Exposure Parameters

| Name                                    | Description                                                                                                                      | Value         |
| --------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- | ------------- |
| `service.type`                          | Nacos service type                                                                                                               | `ClusterIP`   |
| `service.ports.http`                    | Nacos console service port                                                                                                       | `8080`        |
| `service.ports.client`                  | Nacos client API service port                                                                                                    | `8848`        |
| `service.ports.grpc`                    | Nacos gRPC service port. Clients expect it at `service.ports.client` + 1000                                                      | `9848`        |
| `service.ports.registry`                | Nacos AI registry service port                                                                                                   | `9080`        |
| `service.ports.xds`                     | Nacos xDS service port                                                                                                           | `18848`       |
| `service.nodePorts.http`                | Node port for the console                                                                                                        | `""`          |
| `service.nodePorts.client`              | Node port for the client API                                                                                                     | `""`          |
| `service.nodePorts.grpc`                | Node port for gRPC. Clients expect it at `service.nodePorts.client` + 1000                                                       | `""`          |
| `service.nodePorts.registry`            | Node port for the AI registry                                                                                                    | `""`          |
| `service.nodePorts.xds`                 | Node port for xDS                                                                                                                | `""`          |
| `service.clusterIP`                     | Nacos service Cluster IP                                                                                                         | `""`          |
| `service.loadBalancerIP`                | Nacos service Load Balancer IP                                                                                                   | `""`          |
| `service.loadBalancerClass`             | Nacos service Load Balancer class                                                                                                | `""`          |
| `service.loadBalancerSourceRanges`      | Nacos service Load Balancer sources                                                                                              | `[]`          |
| `service.externalTrafficPolicy`         | Nacos service external traffic policy                                                                                            | `Cluster`     |
| `service.labels`                        | Additional labels for the Nacos service                                                                                          | `{}`          |
| `service.annotations`                   | Additional custom annotations for the Nacos service                                                                              | `{}`          |
| `service.extraPorts`                    | Extra ports to expose in the Nacos service (normally used with the `sidecar` value)                                              | `[]`          |
| `service.sessionAffinity`               | Control where client requests go, to the same pod or round-robin                                                                 | `None`        |
| `service.sessionAffinityConfig`         | Additional settings for the sessionAffinity                                                                                      | `{}`          |
| `service.headless.annotations`          | Annotations for the headless service.                                                                                            | `{}`          |
| `ingress.enabled`                       | Enable ingress record generation for the Nacos console                                                                           | `false`       |
| `ingress.ingressClassName`              | IngressClass that will be be used to implement the Ingress (Kubernetes 1.18+)                                                    | `""`          |
| `ingress.pathType`                      | Ingress path type                                                                                                                | `Prefix`      |
| `ingress.hostname`                      | Default host for the ingress record                                                                                              | `nacos.local` |
| `ingress.path`                          | Default path for the ingress record                                                                                              | `/`           |
| `ingress.annotations`                   | Additional annotations for the Ingress resource. To enable certificate autogeneration, place here your cert-manager annotations. | `{}`          |
| `ingress.tls`                           | Enable TLS configuration for the host defined at `ingress.hostname` parameter                                                    | `false`       |
| `ingress.selfSigned`                    | Create a TLS secret for this ingress record using self-signed certificates generated by Helm                                     | `false`       |
| `ingress.extraHosts`                    | An array with additional hostname(s) to be covered with the ingress record                                                       | `[]`          |
| `ingress.extraPaths`                    | An array with additional arbitrary paths that may need to be added to the ingress under the main host                            | `[]`          |
| `ingress.extraTls`                      | TLS configuration for additional hostname(s) to be covered with this ingress record                                              | `[]`          |
| `ingress.secrets`                       | Custom TLS certificates as secrets                                                                                               | `[]`          |
| `ingress.extraRules`                    | Additional rules to be covered with this ingress record                                                                          | `[]`          |
| `networkPolicy.enabled`                 | Enable creation of NetworkPolicy resources                                                                                       | `true`        |
| `networkPolicy.allowExternal`           | The Policy model to apply                                                                                                        | `true`        |
| `networkPolicy.allowExternalEgress`     | Allow the pod to access any range of port and all destinations.                                                                  | `true`        |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                                     | `[]`          |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy                                                                                      | `[]`          |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                           | `{}`          |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                       | `{}`          |

### Persistence parameters

| Name                                               | Description                                                                    | Value               |
| -------------------------------------------------- | ------------------------------------------------------------------------------ | ------------------- |
| `persistence.enabled`                              | Enable persistence using Persistent Volume Claims                              | `true`              |
| `persistence.existingClaim`                        | Name of an existing PVC to use (only when `architecture=standalone`)           | `""`                |
| `persistence.storageClass`                         | Storage class of backing PVC                                                   | `""`                |
| `persistence.accessModes`                          | Persistent Volume Access Modes                                                 | `["ReadWriteOnce"]` |
| `persistence.size`                                 | Size of data volume                                                            | `10Gi`              |
| `persistence.labels`                               | Labels for the PVC                                                             | `{}`                |
| `persistence.annotations`                          | Annotations for the PVC                                                        | `{}`                |
| `persistence.selector`                             | Selector to match an existing Persistent Volume for the data PVC               | `{}`                |
| `persistentVolumeClaimRetentionPolicy.enabled`     | Enable Persistent volume retention policy for the statefulset                  | `false`             |
| `persistentVolumeClaimRetentionPolicy.whenScaled`  | Volume retention behavior when the replica count of the StatefulSet is reduced | `Retain`            |
| `persistentVolumeClaimRetentionPolicy.whenDeleted` | Volume retention behavior that applies when the StatefulSet is deleted         | `Retain`            |

### Metrics parameters

| Name                                       | Description                                                                                          | Value                       |
| ------------------------------------------ | ---------------------------------------------------------------------------------------------------- | --------------------------- |
| `metrics.enabled`                          | Expose the Prometheus metrics of Nacos                                                               | `false`                     |
| `metrics.service.port`                     | Metrics service port                                                                                 | `8848`                      |
| `metrics.service.annotations`              | Annotations for the metrics service                                                                  | `{}`                        |
| `metrics.serviceMonitor.enabled`           | Create ServiceMonitor Resource for scraping metrics using Prometheus Operator                        | `false`                     |
| `metrics.serviceMonitor.namespace`         | Namespace for the ServiceMonitor Resource (defaults to the Release Namespace)                        | `""`                        |
| `metrics.serviceMonitor.interval`          | Interval at which metrics should be scraped.                                                         | `""`                        |
| `metrics.serviceMonitor.scrapeTimeout`     | Timeout after which the scrape is ended                                                              | `""`                        |
| `metrics.serviceMonitor.labels`            | Additional labels that can be used so ServiceMonitor will be discovered by Prometheus                | `{}`                        |
| `metrics.serviceMonitor.annotations`       | Annotations for the ServiceMonitor                                                                   | `{}`                        |
| `metrics.serviceMonitor.selector`          | Prometheus instance selector labels                                                                  | `{}`                        |
| `metrics.serviceMonitor.jobLabel`          | The name of the label on the target service to use as the job name in prometheus.                    | `""`                        |
| `metrics.serviceMonitor.honorLabels`       | honorLabels chooses the metric's labels on collisions with target labels                             | `false`                     |
| `metrics.serviceMonitor.relabelings`       | RelabelConfigs to apply to samples before scraping                                                   | `[]`                        |
| `metrics.serviceMonitor.metricRelabelings` | MetricRelabelConfigs to apply to samples before ingestion                                            | `[]`                        |
| `metrics.serviceDiscovery.enabled`         | Serve the services registered in Nacos at /nacos/prometheus, for the `http_sd_configs` of Prometheus | `false`                     |
| `metrics.elasticsearch.enabled`            | Push the metrics to Elasticsearch                                                                    | `false`                     |
| `metrics.elasticsearch.host`               | URL of Elasticsearch                                                                                 | `http://elasticsearch:9200` |
| `metrics.influxdb.enabled`                 | Push the metrics to InfluxDB                                                                         | `false`                     |
| `metrics.influxdb.uri`                     | URL of InfluxDB                                                                                      | `http://influxdb:8086`      |
| `metrics.influxdb.database`                | Database name                                                                                        | `nacos`                     |

### Other Parameters

| Name                                          | Description                                                                             | Value   |
| --------------------------------------------- | --------------------------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Enable creation of ServiceAccount for Nacos pods                                        | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use.                                                  | `""`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created                  | `false` |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                                    | `{}`    |
| `rbac.create`                                 | Create the ClusterRole that `k8sSync.enabled` needs to read the services of the cluster | `true`  |

## Troubleshooting

Pod 停在 `Init` 阶段，通常是连接不上数据库：

```console
kubectl logs nacos-0 -c init-database
```

查看 Nacos 的日志：

```console
kubectl exec nacos-0 -c nacos -- tail -n 100 logs/nacos.log
```

查看节点列表：

```console
kubectl exec nacos-0 -c nacos -- cat conf/cluster.conf
```

需要在容器里手动排查时，设置 `diagnosticMode.enabled=true`，容器会启动但不运行 Nacos。

## Upgrading

### To 1.1.0

不需要改动参数。创建管理员的任务可以用 `auth.createAdminJob.resources` 或 `auth.createAdminJob.resourcesPreset` 设置资源。集群要求请求和上限相等时，需要设置它，否则任务的 Pod 会被拒绝。

### To 1.0.0

Nacos 从 3.1.2 升级到 3.3.1，参数按 Bitnami 的规范改名。**旧名字不再生效，也不会报错**。升级前请先改好 values 文件，并且不要使用 `--reuse-values`：

| 旧名字 | 新名字 |
| --- | --- |
| `mode` | `architecture` |
| `database.type`、`database.host`、`database.port`、`database.password` | `externalDatabase` 下的同名参数 |
| `database.name` | `externalDatabase.database` |
| `database.username` | `externalDatabase.user` |
| `database.existingSecret` | `externalDatabase.existingSecret`，默认的键从 `database-password` 改为 `password` |
| `database.mysql.param`、`database.postgresql.param` | `externalDatabase.jdbcParameters` |
| `database.postgresql.pool.*` | `externalDatabase.pool.*`，对 MySQL 也生效 |
| `database.init.enabled`、`database.init.resources` | `initDatabase.enabled`、`initDatabase.resources` |
| `database.init.image.mysql.*`、`database.init.image.postgresql.*` | `initDatabase.mysql.image.*`、`initDatabase.postgresql.image.*` |
| `auth.identity.key`、`auth.identity.value` | `auth.identityKey`、`auth.identityValue` |
| `auth.existingSecret` | 名字不变，默认的键改为 `token`、`identity-key`、`identity-value`、`admin-password` |
| `extraConfig` | `extraConfiguration` |
| `plugin.*` | `peerFinder.*` |
| `service.ports.clientRpc` | `service.ports.grpc` |
| `service.ports.raftRpc` | 删除，节点之间的端口只在 headless Service 里 |
| `service.ports.mcp` | `service.ports.registry` |
| `ingress.tlsSecretName` | 删除，固定为 `<hostname>-tls`，其他名字用 `ingress.extraTls` |
| `podDisruptionBudget.enabled`、`.minAvailable`、`.maxUnavailable` | `pdb.create`、`.minAvailable`、`.maxUnavailable` |
| `autoscaling.enabled`、`.minReplicas`、`.maxReplicas`、`.behavior` | `autoscaling.hpa` 下的同名参数 |
| `autoscaling.targetCPUUtilizationPercentage`、`.targetMemoryUtilizationPercentage` | `autoscaling.hpa.targetCPU`、`.targetMemory` |
| `prometheus.sd.enabled` | `metrics.serviceDiscovery.enabled` |
| `metrics.influxdb.db` | `metrics.influxdb.database` |
| `metrics.influxdb.autoCreateDb`、`.consistency`、`.compressed` | 删除，需要时用 `extraConfiguration` |
| `metrics.serviceMonitor.path` | 删除，路径是固定的 |
| `istio.mcp.full` | `istio.fullPush` |
| `istio.mcp.enabled` | 删除，随 `istio.enabled` 一起启用 |
| `k8sSync.rbac.create` | `rbac.create` |
| `k8sSync.outsideCluster`、`k8sSync.kubeConfig` | 删除，需要时用 `extraConfiguration` |

StatefulSet 的选择器有变化，**不能直接升级**，需要停机。数据库和 PVC 会保留：

1. 备份数据库。
2. 按上表修改 values 文件。
3. 删除旧的 StatefulSet，等待 Pod 全部停止：

   ```console
   kubectl delete statefulset nacos
   kubectl wait --for=delete pod -l app.kubernetes.io/instance=nacos --timeout=120s
   ```

4. 升级：

   ```console
   helm upgrade nacos oci://REGISTRY_NAME/REPOSITORY_NAME/nacos -f my-values.yaml
   ```

从 0.x 升级后，数据库里缺少的表会自动创建，但有一处改动要手动执行（以 MySQL 为例，来自镜像里的 `conf/mysql-upgrade-visibility-permission-resource.sql`）：

```sql
ALTER TABLE permissions
    ROW_FORMAT=DYNAMIC,
    MODIFY COLUMN resource VARCHAR(512) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL;
```

数据库里已有的管理员和密码会继续使用，Secret 里新生成的 `admin-password` 不会生效。

其他变化：

- 增加了 NetworkPolicy，默认启用。
- Pod 反亲和从 `hard` 改为 `soft`，节点不够时也能调度。需要原来的行为请设置 `podAntiAffinityPreset=hard`。
- 容器的根文件系统默认只读，所有容器都以非 root 用户运行。
- 指标的接口默认关闭，用 `metrics.enabled` 启用，并且有单独的 Service。
- 9080 端口只在启用 `aiRegistry` 时开放。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
