<!--- app-name: GeoIP databases -->

# GeoIP databases packaged by Broadcom

定时下载 MaxMind 的 GeoLite2/GeoIP2 数据库，放在一个 ReadWriteMany 存储卷上，供其他应用挂载使用。

[Overview of geoipupdate](https://github.com/maxmind/geoipupdate)

## TL;DR

```console
helm install geoip-database oci://REGISTRY_NAME/REPOSITORY_NAME/geoip-database \
  --set-string source.maxmind.accountId=ACCOUNT_ID \
  --set source.maxmind.licenseKey=LICENSE_KEY \
  --set persistence.storageClass=RWX_STORAGE_CLASS
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字，大写的值换成自己的。

## Introduction

需要 IP 地理定位的应用通常各自下载一份数据库。这个 chart 只下载一份，由所有应用共享：

```text
  MaxMind / GitHub
        │
        ▼
   CronJob ──► PVC (ReadWriteMany) ──► PowerDNS, nginx, ...
        │
        └────► ConfigMap (hash) ──► tells when the databases changed
```

chart 里没有常驻的 Pod，只有更新任务：安装时运行一次，之后按 `update.schedule` 运行。

## Prerequisites

- Kubernetes 1.23+（使用 `update.timeZone` 时需要 1.27+）
- Helm 3.8.0+
- 支持 ReadWriteMany 的存储，例如 NFS 或 CephFS
- 数据源：[MaxMind 账号](https://www.maxmind.com/en/geolite2/signup)，或者转存数据库的 GitHub 仓库

## Installing the Chart

下文都假设 release 名为 `geoip-database`，这时 PVC 叫 `geoip-database-data`，ConfigMap 叫 `geoip-database-hash`。使用其他名字时，以安装后的提示为准。

安装会等第一次下载完成。下载失败时安装也会失败，失败的任务会保留下来，可以查看原因：

```console
kubectl logs job/geoip-database-init -c geoip-download
```

## Uninstalling the Chart

```console
helm uninstall geoip-database
```

**PVC 和数据库会一起删除。** 要保留 PVC，必须在卸载**之前**通过 Helm 设置：

```console
helm upgrade geoip-database oci://REGISTRY_NAME/REPOSITORY_NAME/geoip-database -f my-values.yaml \
  --set persistence.resourcePolicy=keep
```

用 `kubectl annotate` 给 PVC 加注解没有用：Helm 只看 release 里保存的清单。

## Configuration and installation details

### Data source: MaxMind

默认的 `source.type=maxmind` 用官方的 geoipupdate 直接下载。生产环境建议把账号放在 Secret 里：

```console
kubectl create secret generic geoip-credentials \
  --from-literal=account-id=ACCOUNT_ID --from-literal=license-key=LICENSE_KEY
```

```yaml
source:
  existingSecret: geoip-credentials
```

- 键名不同时，用 `source.existingSecretAccountIdKey` 和 `source.existingSecretLicenseKeyKey` 指定。
- 需要代理时设置 `source.maxmind.proxy`。代理的用户名和密码也可以放在同一个 Secret 的 `proxy-user-password` 键里，格式是 `user:password`。
- `databases.editionIds` 只列出账号有权下载的数据库：geoipupdate 遇到第一个错误就会停止，排在后面的数据库不会更新。

### Data source: GitHub relay

不能直接访问 MaxMind，或者不想把账号分发到每个集群时，可以由一个 GitHub 仓库定期下载并发布到 Releases，再由 chart 从那里下载：

```yaml
source:
  type: github
  github:
    owner: my-user
    repo: geoip-update-relay
  # Only for a private repository: a secret with the key `github-token`
  existingSecret: geoip-credentials
update:
  image:
    registry: ghcr.io
    repository: my-user/geoip-update-relay
    tag: latest
```

`update.image` 必须是能从该仓库下载的镜像，默认的 geoipupdate 不支持 GitHub，chart 会拒绝这种配置。镜像从以下环境变量读取设置：`GITHUB_OWNER`、`GITHUB_REPO`、`GITHUB_TOKEN`、`GEOIPUPDATE_EDITION_IDS`、`GEOIPUPDATE_DB_DIR`、`GEOIPUPDATE_PRESERVE_FILE_TIMES` 和 `GEOIPUPDATE_VERBOSE`。

### Updating now

修改 `databases.editionIds` 等设置后，要等下一次定时任务才会下载。立即更新：

```console
kubectl create job --from=cronjob/geoip-database-update geoip-database-manual
```

### Using the databases

在同一个命名空间的应用里只读挂载 PVC：

```yaml
volumes:
  - name: geoip-data
    persistentVolumeClaim:
      claimName: geoip-database-data
      readOnly: true
containers:
  - name: my-app
    volumeMounts:
      - name: geoip-data
        mountPath: /usr/share/GeoIP
        readOnly: true
```

请挂载整个目录，不要用 `subPath` 挂载单个文件：更新时会替换文件，用 `subPath` 挂载的容器会一直读到旧文件。

用于 [powerdns-auth](../powerdns-auth)：

```yaml
geoipVolume:
  enabled: true
  existingClaim: geoip-database-data
```

### Reloading applications after an update

有些应用能自己重新读取文件，例如 nginx 的 geoip2 模块（`auto_reload 60m;`），不需要额外处理。

其他应用可以根据 ConfigMap `geoip-database-hash` 判断：数据库内容变化时，`hash` 键才会变化。第一次更新完成之前，ConfigMap 里没有数据。

- 已安装 [Reloader](https://github.com/stakater/Reloader) 时，给 Deployment 加注解 `configmap.reloader.stakater.com/reload: geoip-database-hash`。注意 `updatedAt` 键每次更新都会变，所以数据库没有变化时也会重启。
- 只想在内容变化时重启，可以用下面的 CronJob，它把 hash 写进 Deployment 的 Pod 注解，值不变时不会重启：

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: my-app-geoip-reload
spec:
  schedule: "30 3 * * *"
  concurrencyPolicy: Forbid
  jobTemplate:
    spec:
      template:
        spec:
          serviceAccountName: my-app-geoip-reload
          restartPolicy: OnFailure
          containers:
            - name: reload
              image: docker.io/bitnami/kubectl:latest
              command:
                - /bin/bash
                - -ec
                - |
                  hash="$(kubectl get configmap geoip-database-hash -o jsonpath='{.data.hash}')"
                  [[ -n "$hash" ]] || exit 0
                  kubectl patch deployment my-app --patch \
                    "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"geoip-hash\":\"$hash\"}}}}}"
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: my-app-geoip-reload
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: my-app-geoip-reload
rules:
  - apiGroups: [""]
    resources: ["configmaps"]
    resourceNames: ["geoip-database-hash"]
    verbs: ["get"]
  - apiGroups: ["apps"]
    resources: ["deployments"]
    resourceNames: ["my-app"]
    verbs: ["get", "patch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: my-app-geoip-reload
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: my-app-geoip-reload
subjects:
  - kind: ServiceAccount
    name: my-app-geoip-reload
```

### Sharing with other namespaces

PVC 只能在自己的命名空间里使用。要在其他命名空间使用，需要为同一份存储再建一个只读的 PV 和 PVC。以 NFS 为例，先查出存储路径：

```console
PV=$(kubectl get pvc geoip-database-data -o jsonpath='{.spec.volumeName}')
kubectl get pv "$PV" -o yaml
```

再为每个命名空间创建一对：

```yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: geoip-database-my-namespace
spec:
  capacity:
    storage: 1Gi
  accessModes:
    - ReadOnlyMany
  # The databases belong to the first volume: deleting this one must not delete them
  persistentVolumeReclaimPolicy: Retain
  storageClassName: ""
  claimRef:
    namespace: my-namespace
    name: geoip-data
  nfs:
    server: 192.0.2.10
    path: /exports/geoip
    readOnly: true
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: geoip-data
  namespace: my-namespace
spec:
  accessModes:
    - ReadOnlyMany
  storageClassName: ""
  volumeName: geoip-database-my-namespace
  resources:
    requests:
      storage: 1Gi
```

使用 CSI 驱动（例如 CephFS）时，`nfs` 换成 `csi`，静态卷的写法请参考驱动的文档。原 PVC 删除后，这些卷也就失效了，所以请同时设置 `persistence.resourcePolicy=keep`。

### Resource requests and limits

默认使用 `update.resourcesPreset` 和 `kubectl.resourcesPreset`，生产环境请设置 `update.resources` 和 `kubectl.resources`。

### Security

- 所有容器都以非 root 用户运行，根文件系统只读。存储卷必须允许 `update.podSecurityContext.fsGroup` 写入。
- 更新任务只能读写 hash 这一个 ConfigMap。设置 `hashConfigMap.enabled=false` 后，不再创建这些权限，也不挂载 ServiceAccount token。
- 从私有镜像仓库拉取时设置 `global.imageRegistry`，并设置 `global.security.allowInsecureImages=true` 跳过镜像来源检查。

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

| Name                | Description                                        | Value |
| ------------------- | -------------------------------------------------- | ----- |
| `kubeVersion`       | Override Kubernetes version                        | `""`  |
| `nameOverride`      | String to partially override common.names.fullname | `""`  |
| `fullnameOverride`  | String to fully override common.names.fullname     | `""`  |
| `namespaceOverride` | String to fully override common.names.namespace    | `""`  |
| `commonLabels`      | Labels to add to all deployed objects              | `{}`  |
| `commonAnnotations` | Annotations to add to all deployed objects         | `{}`  |
| `extraDeploy`       | Array of extra objects to deploy with the release  | `[]`  |

### Data source parameters

| Name                                        | Description                                                                                               | Value                 |
| ------------------------------------------- | --------------------------------------------------------------------------------------------------------- | --------------------- |
| `source.type`                               | Where the databases come from. Allowed values: `maxmind`, `github`                                        | `maxmind`             |
| `source.maxmind.accountId`                  | MaxMind account ID                                                                                        | `""`                  |
| `source.maxmind.licenseKey`                 | MaxMind license key                                                                                       | `""`                  |
| `source.maxmind.host`                       | Server to use instead of updates.maxmind.com                                                              | `""`                  |
| `source.maxmind.proxy`                      | HTTP or SOCKS5 proxy for the downloads                                                                    | `""`                  |
| `source.maxmind.proxyUserPassword`          | Credentials for the proxy, as `user:password`                                                             | `""`                  |
| `source.github.owner`                       | Owner of the GitHub repository                                                                            | `""`                  |
| `source.github.repo`                        | Name of the GitHub repository                                                                             | `geoip-update-relay`  |
| `source.github.token`                       | GitHub token, only needed when the repository is private                                                  | `""`                  |
| `source.existingSecret`                     | Name of an existing secret with the credentials of the data source. The credentials set above are ignored | `""`                  |
| `source.existingSecretAccountIdKey`         | Key of the existing secret with the MaxMind account ID                                                    | `account-id`          |
| `source.existingSecretLicenseKeyKey`        | Key of the existing secret with the MaxMind license key                                                   | `license-key`         |
| `source.existingSecretProxyUserPasswordKey` | Key of the existing secret with the proxy credentials. It may be missing                                  | `proxy-user-password` |
| `source.existingSecretGithubTokenKey`       | Key of the existing secret with the GitHub token                                                          | `github-token`        |

### Database parameters

| Name                          | Description                                                  | Value                                                 |
| ----------------------------- | ------------------------------------------------------------ | ----------------------------------------------------- |
| `databases.editionIds`        | Databases to download                                        | `["GeoLite2-City","GeoLite2-Country","GeoLite2-ASN"]` |
| `databases.preserveFileTimes` | Give the files the modification time they have at the source | `false`                                               |

### Update job parameters

| Name                                                       | Description                                                                                                                                                                                                                     | Value                 |
| ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------- |
| `update.enabled`                                           | Update the databases on a schedule, with a CronJob                                                                                                                                                                              | `true`                |
| `update.schedule`                                          | Schedule of the CronJob                                                                                                                                                                                                         | `0 3 * * *`           |
| `update.timeZone`                                          | Time zone of the schedule. The one of the kube-controller-manager when empty, usually UTC                                                                                                                                       | `""`                  |
| `update.startingDeadlineSeconds`                           | Seconds a job may start late before it is skipped                                                                                                                                                                               | `600`                 |
| `update.successfulJobsHistoryLimit`                        | Number of successful jobs to keep                                                                                                                                                                                               | `3`                   |
| `update.failedJobsHistoryLimit`                            | Number of failed jobs to keep                                                                                                                                                                                                   | `3`                   |
| `update.runOnInstall`                                      | Also download the databases when the chart is installed                                                                                                                                                                         | `true`                |
| `update.ttlSecondsAfterFinished`                           | Seconds to keep a finished job. Jobs are kept when empty, up to the history limits                                                                                                                                              | `86400`               |
| `update.backoffLimit`                                      | Number of retries before a job counts as failed                                                                                                                                                                                 | `3`                   |
| `update.restartPolicy`                                     | Restart policy of the pods. Allowed values: `OnFailure`, `Never`                                                                                                                                                                | `OnFailure`           |
| `update.image.registry`                                    | geoipupdate image registry                                                                                                                                                                                                      | `ghcr.io`             |
| `update.image.repository`                                  | geoipupdate image repository                                                                                                                                                                                                    | `maxmind/geoipupdate` |
| `update.image.digest`                                      | geoipupdate image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                     | `""`                  |
| `update.image.pullPolicy`                                  | geoipupdate image pull policy                                                                                                                                                                                                   | `IfNotPresent`        |
| `update.image.pullSecrets`                                 | geoipupdate image pull secrets                                                                                                                                                                                                  | `[]`                  |
| `update.verbose`                                           | Log what the download does                                                                                                                                                                                                      | `false`               |
| `update.command`                                           | Override default container command (useful when using custom images)                                                                                                                                                            | `[]`                  |
| `update.args`                                              | Override default container args (useful when using custom images)                                                                                                                                                               | `[]`                  |
| `update.podSecurityContext.enabled`                        | Enable security context for the update pods                                                                                                                                                                                     | `true`                |
| `update.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                              | `Always`              |
| `update.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                                  | `[]`                  |
| `update.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                                     | `[]`                  |
| `update.podSecurityContext.fsGroup`                        | Group ID for the volumes of the pod                                                                                                                                                                                             | `1000`                |
| `update.podSecurityContext.seccompProfile.type`            | Set the pod's Security Context seccomp profile                                                                                                                                                                                  | `RuntimeDefault`      |
| `update.containerSecurityContext.enabled`                  | Enable security context for the download container                                                                                                                                                                              | `true`                |
| `update.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                                | `{}`                  |
| `update.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                                                                                  | `1000`                |
| `update.containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                                                                                 | `1000`                |
| `update.containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                                                                               | `true`                |
| `update.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                                                                                 | `false`               |
| `update.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                                                                                     | `true`                |
| `update.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                                                                                   | `false`               |
| `update.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                              | `["ALL"]`             |
| `update.containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                                                                            | `RuntimeDefault`      |
| `update.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if update.resources is set (update.resources is recommended for production). | `micro`               |
| `update.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                               | `{}`                  |
| `update.automountServiceAccountToken`                      | Mount Service Account token in the update pods. It is only used, and only mounted, when `hashConfigMap.enabled`                                                                                                                 | `true`                |
| `update.hostAliases`                                       | Host aliases for the update pods                                                                                                                                                                                                | `[]`                  |
| `update.podLabels`                                         | Extra labels for the update pods                                                                                                                                                                                                | `{}`                  |
| `update.podAnnotations`                                    | Annotations for the update pods                                                                                                                                                                                                 | `{}`                  |
| `update.affinity`                                          | Affinity for the update pods                                                                                                                                                                                                    | `{}`                  |
| `update.nodeSelector`                                      | Node labels for the update pods                                                                                                                                                                                                 | `{}`                  |
| `update.tolerations`                                       | Tolerations for the update pods                                                                                                                                                                                                 | `[]`                  |
| `update.topologySpreadConstraints`                         | Topology Spread Constraints for the update pods                                                                                                                                                                                 | `[]`                  |
| `update.priorityClassName`                                 | Priority class of the update pods                                                                                                                                                                                               | `""`                  |
| `update.schedulerName`                                     | Name of the k8s scheduler (other than default)                                                                                                                                                                                  | `""`                  |
| `update.terminationGracePeriodSeconds`                     | Seconds the update pods get to stop                                                                                                                                                                                             | `""`                  |
| `update.extraEnvVars`                                      | Array with extra environment variables to add to the download container                                                                                                                                                         | `[]`                  |
| `update.extraEnvVarsCM`                                    | Name of existing ConfigMap containing extra env vars for the download container                                                                                                                                                 | `""`                  |
| `update.extraEnvVarsSecret`                                | Name of existing Secret containing extra env vars for the download container                                                                                                                                                    | `""`                  |
| `update.extraVolumes`                                      | Optionally specify extra list of additional volumes for the update pods                                                                                                                                                         | `[]`                  |
| `update.extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the download container                                                                                                                                             | `[]`                  |

### Hash ConfigMap parameters

| Name                                                        | Description                                                                                                                                                                                                                       | Value             |
| ----------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------- |
| `hashConfigMap.enabled`                                     | Keep a hash of the databases in a ConfigMap                                                                                                                                                                                       | `true`            |
| `hashConfigMap.name`                                        | Name of the ConfigMap. Defaults to the full name of the release followed by `-hash`                                                                                                                                               | `""`              |
| `kubectl.image.registry`                                    | kubectl image registry                                                                                                                                                                                                            | `docker.io`       |
| `kubectl.image.repository`                                  | kubectl image repository                                                                                                                                                                                                          | `bitnami/kubectl` |
| `kubectl.image.digest`                                      | kubectl image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                           | `""`              |
| `kubectl.image.pullPolicy`                                  | kubectl image pull policy                                                                                                                                                                                                         | `IfNotPresent`    |
| `kubectl.image.pullSecrets`                                 | kubectl image pull secrets                                                                                                                                                                                                        | `[]`              |
| `kubectl.containerSecurityContext.enabled`                  | Enable security context for the kubectl container                                                                                                                                                                                 | `true`            |
| `kubectl.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                                  | `{}`              |
| `kubectl.containerSecurityContext.runAsUser`                | Set the container's Security Context runAsUser                                                                                                                                                                                    | `1000`            |
| `kubectl.containerSecurityContext.runAsGroup`               | Set the container's Security Context runAsGroup                                                                                                                                                                                   | `1000`            |
| `kubectl.containerSecurityContext.runAsNonRoot`             | Set the container's Security Context runAsNonRoot                                                                                                                                                                                 | `true`            |
| `kubectl.containerSecurityContext.privileged`               | Set the container's Security Context privileged                                                                                                                                                                                   | `false`           |
| `kubectl.containerSecurityContext.readOnlyRootFilesystem`   | Set the container's Security Context readOnlyRootFilesystem                                                                                                                                                                       | `true`            |
| `kubectl.containerSecurityContext.allowPrivilegeEscalation` | Set the container's Security Context allowPrivilegeEscalation                                                                                                                                                                     | `false`           |
| `kubectl.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                                | `["ALL"]`         |
| `kubectl.containerSecurityContext.seccompProfile.type`      | Set the container's Security Context seccomp profile                                                                                                                                                                              | `RuntimeDefault`  |
| `kubectl.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if kubectl.resources is set (kubectl.resources is recommended for production). | `nano`            |
| `kubectl.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                 | `{}`              |

### Persistence parameters

| Name                         | Description                                                                                                  | Value               |
| ---------------------------- | ------------------------------------------------------------------------------------------------------------ | ------------------- |
| `persistence.mountPath`      | Path of the databases in the update pods                                                                     | `/usr/share/GeoIP`  |
| `persistence.storageClass`   | Storage class of the PVC. It has to support the access modes below                                           | `""`                |
| `persistence.accessModes`    | Access modes of the PVC. ReadWriteMany lets pods on several nodes mount it                                   | `["ReadWriteMany"]` |
| `persistence.size`           | Size of the PVC                                                                                              | `1Gi`               |
| `persistence.existingClaim`  | Name of an existing PVC to use instead of creating one                                                       | `""`                |
| `persistence.resourcePolicy` | Set it to `keep` to keep the PVC when the release is uninstalled. It has to be set before that, through Helm | `""`                |
| `persistence.labels`         | Labels for the PVC                                                                                           | `{}`                |
| `persistence.annotations`    | Annotations for the PVC                                                                                      | `{}`                |
| `persistence.selector`       | Selector to match an existing Persistent Volume                                                              | `{}`                |
| `persistence.dataSource`     | Custom PVC data source                                                                                       | `{}`                |

### Other Parameters

| Name                                          | Description                                                                                                                        | Value   |
| --------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Enable creation of ServiceAccount for the update pods                                                                              | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use. If not set and create is true, a name is generated using the common.names.fullname template | `""`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created                                                             | `false` |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                                                                               | `{}`    |
| `rbac.create`                                 | Create the Role and RoleBinding that let the job write the hash ConfigMap                                                          | `true`  |

用 `--set key=value[,key=value]` 指定参数，或者用 YAML 文件：

```console
helm install geoip-database -f values.yaml oci://REGISTRY_NAME/REPOSITORY_NAME/geoip-database
```

## Troubleshooting

**安装时报 `failed post-install`**：第一次下载失败，请查看 `job/geoip-database-init` 的日志。常见原因是账号或密钥错误（401），或者账号没有该数据库的权限。

**Pod 一直是 `Pending`，PVC 没有绑定**：存储类不支持 ReadWriteMany。

**日志里有 `no .mmdb files`**：下载没有报错，但目录里没有数据库，请检查 `persistence.mountPath` 和自定义的 `update.image`。

## Upgrading

### To 1.0.0

参数按 Bitnami 的规范改名，**旧名字不再生效，也不会报错**。升级前请先改好 values 文件，并且不要使用 `--reuse-values`：

| 旧名字 | 新名字 |
| --- | --- |
| `storage.*` | `persistence.*` |
| `databases.directory` | `persistence.mountPath` |
| `source.existingSecret.enabled`、`source.existingSecret.name` | `source.existingSecret`，直接填 Secret 的名字 |
| `source.existingSecret.keys.accountId` | `source.existingSecretAccountIdKey` |
| `source.existingSecret.keys.licenseKey` | `source.existingSecretLicenseKeyKey` |
| `source.existingSecret.keys.proxyUserPassword` | `source.existingSecretProxyUserPasswordKey` |
| `source.existingSecret.keys.githubToken` | `source.existingSecretGithubTokenKey` |
| `update.kubectlImage.*` | `kubectl.image.*` |

> **特别注意 `storage.existingClaim` 和 `storage.resourcePolicy`**：漏改前者，chart 会新建一个空的 PVC；漏改后者，卸载时会删除数据。

其他变化：

- 资源的名字都没有变，已有的 PVC 和数据库会继续使用。
- 升级不再把 hash 重置为 `initial`。从 0.x 升级时 ConfigMap 会被清空一次，下次更新后恢复，可以手动更新一次。
- 数据源的配置不完整时，安装会直接报错。
- 目录里没有数据库时，更新任务会失败；以前会算出一个无意义的 hash。
- 第一次下载失败时，任务会保留，可以查看日志。
- `existingSecret` 里的代理密码现在会生效；写成数字的 MaxMind 账号不再变成科学计数法；`update.backoffLimit` 可以设为 0。
- 关闭 `hashConfigMap` 后不再使用 busybox 镜像。

## License

Copyright &copy; 2026 Broadcom. The term "Broadcom" refers to Broadcom Inc. and/or its subsidiaries.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in compliance with the License. You may obtain a copy of the License at

<http://www.apache.org/licenses/LICENSE-2.0>

Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the specific language governing permissions and limitations under the License.
