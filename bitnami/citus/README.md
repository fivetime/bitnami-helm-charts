<!--- app-name: Citus -->

# Citus packaged by Broadcom

Citus 是 PostgreSQL 的扩展，把表按分片键打散到多个 worker 节点，由一个 coordinator 统一接收查询，从而让 PostgreSQL 横向扩展。

[Overview of Citus](https://www.citusdata.com)

## TL;DR

```console
helm install my-release oci://REGISTRY_NAME/REPOSITORY_NAME/citus
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

这个 chart 用 [Helm](https://helm.sh) 在 [Kubernetes](https://kubernetes.io) 上部署一个 Citus 集群：

- 一个 coordinator（StatefulSet，只支持 1 个副本）和若干 worker（StatefulSet）。
- 一个注册 Job（Helm 的 post-install、post-upgrade 钩子），把 coordinator 和所有 worker 写进 Citus 元数据。
- 可选：定时物理备份、Prometheus 指标、HPA、VPA、NetworkPolicy。

使用的是 Citus 官方镜像 `citusdata/citus`，不是 Bitnami 镜像。

**这个 chart 不提供高可用**：每个节点只有一份数据，也不配置流复制。节点故障时，由 Kubernetes 重建 Pod 并重新挂载原来的卷，期间该节点上的分片不可用。

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- 集群支持动态供给 PV
- 使用 `coordinator.vpa` / `worker.vpa` 时需要 VPA 的 CRD；使用 `metrics.serviceMonitor` / `metrics.prometheusRule` 时需要 Prometheus Operator 的 CRD

## Installing the Chart

```console
helm install my-release oci://REGISTRY_NAME/REPOSITORY_NAME/citus \
  --set worker.replicaCount=3
```

安装完成后，确认 worker 都已注册：

```console
kubectl exec -it my-release-citus-coordinator-0 -c citus -- \
  psql -U postgres -d citus -c "SELECT * FROM citus_get_active_worker_nodes();"
```

应用连接 `my-release-citus-coordinator` 这个 Service，用 `auth.username` 登录，然后创建分布式表：

```sql
CREATE TABLE events (id bigserial, device_id bigint, data jsonb, PRIMARY KEY (id, device_id));
SELECT create_distributed_table('events', 'device_id');
```

## Configuration and installation details

### Resource requests and limits

默认用 `resourcesPreset`（coordinator 和 worker 是 `large`），只适合试用。生产环境请按负载设置 `coordinator.resources` 和 `worker.resources`，并相应调整 `postgresql.*` 的内存参数。

`/dev/shm` 默认是内存型 emptyDir（`shmVolume`），用量计入容器的内存上限。

### Credentials

没有设置密码时，首次安装随机生成，之后 `helm upgrade` 沿用 Secret 里已有的值。

用 `helm template` 渲染的部署工具（例如 Argo CD）读不到集群里的 Secret，每次渲染都会得到新的随机密码。这种情况请设置 `auth.existingSecret`：

```yaml
auth:
  existingSecret: my-citus-credentials
  secretKeys:
    adminPasswordKey: postgres-password
    userPasswordKey: password
```

节点之间互相连接时，也用这两个用户的密码认证（容器启动时写进 libpq 密码文件）。

### Changing the passwords

`auth.*` 只在首次初始化时写进数据库，改 values 不会改数据库里的密码。更改步骤如下，**顺序不能颠倒**：`postgres` 的密码一改，节点间的连接就会断开，直到第 3 步完成。请安排维护窗口。

1. 在 coordinator 上先改自定义用户，最后改 `postgres`（Citus 会同步到所有 worker）：

   ```sql
   ALTER ROLE citus PASSWORD 'new-user-password';
   ALTER ROLE postgres PASSWORD 'new-admin-password';
   ```

2. 更新 Secret。由 chart 管理时：

   ```console
   helm upgrade my-release oci://REGISTRY_NAME/REPOSITORY_NAME/citus --reuse-values \
     --set auth.postgresPassword=new-admin-password \
     --set auth.password=new-user-password \
     --set workerRegistration.enabled=false
   ```

3. 重启所有节点，让它们用上新密码：

   ```console
   kubectl rollout restart statefulset my-release-citus-coordinator my-release-citus-worker
   ```

### Additional database users

在 coordinator 上创建的角色会同步到 worker，但节点之间以该角色互连时还需要密码。请在**每个节点**（coordinator 和所有 worker）上各执行一次：

```sql
INSERT INTO pg_dist_authinfo (nodeid, rolename, authinfo) VALUES (0, 'app2', 'password=app2-password');
```

以后新增的 worker 也要补上这一条。

### PostgreSQL configuration

常用参数在 `postgresql.*` 下，通过命令行传给 PostgreSQL，优先级最高。其他参数写进 `postgresql.extraConfiguration`，对所有节点生效：

```yaml
postgresql:
  sharedPreloadLibraries: "citus,pg_stat_statements"
  extraConfiguration: |
    shared_buffers = 2GB
    work_mem = 32MB
```

`citus` 必须是 `sharedPreloadLibraries` 里的第一个。修改后 Pod 会自动滚动重启。

### Scaling the workers

**扩容**：调大 `worker.replicaCount` 后执行 `helm upgrade`，新 worker 会自动注册，但上面没有数据。需要手动重新平衡：

```sql
SELECT citus_rebalance_start();
SELECT state, details FROM citus_rebalance_status();
```

扩容本身不会重启已有的节点。平衡在后台进行，期间可以继续读写，但分片切换的瞬间，对它的写入会短暂等待。表需要有主键或 `REPLICA IDENTITY`，否则迁移期间不能更新和删除。

**缩容**：直接调小 `worker.replicaCount` 会让被删 worker 上的分片不可用。StatefulSet 从序号最大的 Pod 开始删，所以先把它的分片移走并注销，再缩容：

```sql
SELECT citus_drain_node('my-release-citus-worker-2.my-release-citus-worker-hl.default.svc.cluster.local', 5432);
SELECT citus_remove_node('my-release-citus-worker-2.my-release-citus-worker-hl.default.svc.cluster.local', 5432);
```

```console
helm upgrade my-release oci://REGISTRY_NAME/REPOSITORY_NAME/citus --reuse-values --set worker.replicaCount=2
```

缩容不会删除 PVC。以后要再扩回来，先删掉旧的 PVC，否则新 worker 会带着过期的数据启动。

**自动扩缩**：`worker.autoscaling` 默认禁止自动缩容，原因同上。HPA 新增的 worker 在下一次 `helm upgrade` 时才会注册。

### Vertical scaling

**CPU 和内存**：修改 `coordinator.resources` 或 `worker.resources` 后执行 `helm upgrade`。所有 worker 使用同一规格。

chart 不会根据内存自动调整 PostgreSQL，需要同时修改相关参数：

```yaml
worker:
  resources:
    requests:
      cpu: 2
      memory: 8Gi
    limits:
      cpu: 4
      memory: 8Gi
postgresql:
  extraConfiguration: |
    shared_buffers = 2GB
```

- `postgresql.extraConfiguration` 对 coordinator 和 worker 同时生效，数值要按两者中内存较小的来定，修改它会重启所有节点。
- 减少内存时，要在同一次升级里调小这些参数，否则容器可能因内存不足被终止。
- 节点会逐个重建，重建期间它上面的分片不可用；coordinator 重建时，所有经过它的访问都会中断。请安排维护窗口，并让应用支持重连。

**扩大磁盘**：StatefulSet 不允许修改卷模板，直接改 `persistence.size` 会使 `helm upgrade` 失败。存储类支持在线扩容（`allowVolumeExpansion: true`）时，按下面的步骤操作，Pod 不会重启：

1. 逐个扩大 PVC：

   ```console
   kubectl patch pvc data-my-release-citus-worker-0 -p '{"spec":{"resources":{"requests":{"storage":"200Gi"}}}}'
   ```

2. 删除 StatefulSet 但保留 Pod，**不能漏掉 `--cascade=orphan`**：

   ```console
   kubectl delete statefulset my-release-citus-worker --cascade=orphan
   ```

3. 用新的大小升级，Helm 会重新创建 StatefulSet 并接管原来的 Pod。请把新的大小也写进自己的 values 文件：

   ```console
   helm upgrade my-release oci://REGISTRY_NAME/REPOSITORY_NAME/citus --reuse-values --set worker.persistence.size=200Gi
   ```

coordinator 的步骤相同，PVC 是 `data-my-release-citus-coordinator-0`，参数是 `coordinator.persistence.size`。

**缩小磁盘**：Kubernetes 不支持缩小 PVC，只能备份数据后重建集群，或者迁移到新的 release。

**VPA**：`updateMode` 为 `Auto` 或 `Recreate` 时会自行重启数据库 Pod。建议设为 `Off`，只参考它给出的建议值。

### Shutdown

停止 Pod 时，preStop 钩子会请求 PostgreSQL 快速关闭。如果 Citus 维护进程正在连接一个刚消失的节点，它可能迟迟不退出，这时钩子会在 5 秒后改为立即关闭，下次启动时自动用 WAL 恢复，已提交的数据不会丢失。自己设置 `lifecycleHooks.preStop` 会替换这个行为。

### Persistence

每个节点的数据在自己 PVC 的 `data/pgdata` 目录下，挂载到容器的 `/var/lib/postgresql/data`。`coordinator.persistence.existingClaim` 可以沿用已有的 PVC。

`persistence.enabled=false` 时使用 emptyDir，Pod 一删数据就没了，只适合测试。

如果存储不支持 `fsGroup`，设置 `volumePermissions.enabled=true`，由 init 容器修改目录属主。

### Backup and restore

`backup.enabled=true` 会创建 CronJob，用 `pg_basebackup` 并行备份 coordinator 和所有已注册的 worker，保存在 `<fullname>-backup` 这个 PVC 的 `<时间戳>/<Pod 名>/` 下。只有全部节点都成功，这份备份才会保留。

```yaml
backup:
  enabled: true
  schedule: "0 2 * * *"
  retentionDays: 7
  persistence:
    size: 100Gi
    resourcePolicy: keep
```

需要了解的限制：

- 每个节点的备份自身一致，但各节点的结束时间略有先后，**不是整个集群的同一时间点**。要求严格一致时，请在备份期间停止写入，或者自行配置 WAL 归档并使用 `citus_create_restore_point()`。
- 备份和数据在同一个 Kubernetes 集群里，请另外复制到集群外。
- `backup.image` 的 PostgreSQL 大版本必须和 `image` 一致。
- 首次启用备份时，节点会滚动重启一次，以放行复制连接。

手动触发一次备份：

```console
kubectl create job my-backup --from=cronjob/my-release-citus-backup
```

恢复会**覆盖现有数据**，而且所有节点必须恢复到同一份备份：

1. 停止所有节点，并等 Pod 全部退出：

   ```console
   kubectl scale statefulset my-release-citus-coordinator my-release-citus-worker --replicas=0
   ```

2. 用下面的 Pod 解压备份，把 `BACKUP` 改成要恢复的时间戳，并为每个 worker 各写一组卷：

   ```yaml
   apiVersion: v1
   kind: Pod
   metadata: {name: citus-restore}
   spec:
     restartPolicy: Never
     securityContext: {runAsUser: 999, runAsGroup: 999, fsGroup: 999, fsGroupChangePolicy: OnRootMismatch}
     containers:
       - name: restore
         image: postgres:17
         command: [bash, -ec]
         args:
           - |
             for node in /nodes/*; do
               name="$(basename "$node")"
               src="/backups/${BACKUP}/${name}"
               test -f "$src/base.tar.gz"
               rm -rf "$node/data/pgdata"
               mkdir -p -m 0700 "$node/data/pgdata"
               tar -xzf "$src/base.tar.gz" -C "$node/data/pgdata"
               tar -xzf "$src/pg_wal.tar.gz" -C "$node/data/pgdata/pg_wal"
               echo "restored $name"
             done
         env: [{name: BACKUP, value: "20260101_020000"}]
         volumeMounts:
           - {name: backup, mountPath: /backups, readOnly: true}
           - {name: coordinator-0, mountPath: /nodes/my-release-citus-coordinator-0}
           - {name: worker-0, mountPath: /nodes/my-release-citus-worker-0}
           - {name: worker-1, mountPath: /nodes/my-release-citus-worker-1}
     volumes:
       - {name: backup, persistentVolumeClaim: {claimName: my-release-citus-backup}}
       - {name: coordinator-0, persistentVolumeClaim: {claimName: data-my-release-citus-coordinator-0}}
       - {name: worker-0, persistentVolumeClaim: {claimName: data-my-release-citus-worker-0}}
       - {name: worker-1, persistentVolumeClaim: {claimName: data-my-release-citus-worker-1}}
   ```

3. Pod 完成后删除它，再恢复原来的副本数：

   ```console
   kubectl delete pod citus-restore
   kubectl scale statefulset my-release-citus-coordinator --replicas=1
   kubectl scale statefulset my-release-citus-worker --replicas=2
   ```

恢复后数据库密码也回到备份时的值，如果之后改过密码，需要同步更新 Secret。恢复到另一个 release 时，Pod 名和命名空间必须相同，否则要用 `citus_update_node()` 修正节点地址。

### Network Policy

默认创建 NetworkPolicy，允许任何来源访问数据库端口。设置 `networkPolicy.allowExternal=false` 后，只有本 release 的 Pod、带 `<fullname>-client: "true"` 标签的 Pod，以及 `networkPolicy.ingress*MatchLabels` 选中的 Pod 可以访问；Prometheus 的命名空间也要用 `ingressNSMatchLabels` 放行。

### Prometheus metrics

`metrics.enabled=true` 会在每个节点的 Pod 里加一个 postgres-exporter 容器。装有 Prometheus Operator 时，可以再打开 `metrics.serviceMonitor.enabled` 和 `metrics.prometheusRule.enabled`。

### External access

PostgreSQL 不是 HTTP 协议，不能通过 Ingress 暴露。需要从集群外访问时，把 `coordinator.service.type` 设为 `LoadBalancer` 或 `NodePort`。

### Diagnostic mode

`diagnosticMode.enabled=true` 会让所有容器只执行 `sleep infinity`，并关闭探针和注册 Job，便于进入容器排查问题。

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

| Name                     | Description                                                                                                            | Value           |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------- | --------------- |
| `kubeVersion`            | Override Kubernetes version                                                                                            | `""`            |
| `nameOverride`           | String to partially override common.names.fullname template                                                            | `""`            |
| `fullnameOverride`       | String to fully override common.names.fullname template                                                                | `""`            |
| `commonLabels`           | Labels to add to all deployed objects                                                                                  | `{}`            |
| `commonAnnotations`      | Annotations to add to all deployed objects                                                                             | `{}`            |
| `clusterDomain`          | Kubernetes cluster domain name                                                                                         | `cluster.local` |
| `extraDeploy`            | Array of extra objects to deploy with the release                                                                      | `[]`            |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes, hooks and the worker registration job are disabled, and the command is overridden) | `false`         |
| `diagnosticMode.command` | Command to override all containers in the chart                                                                        | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers in the chart                                                                           | `["infinity"]`  |

### Citus image parameters

| Name                | Description                                                                                           | Value             |
| ------------------- | ----------------------------------------------------------------------------------------------------- | ----------------- |
| `image.registry`    | Citus image registry                                                                                  | `docker.io`       |
| `image.repository`  | Citus image repository                                                                                | `citusdata/citus` |
| `image.tag`         | Citus image tag (immutable tags are recommended)                                                      | `14.2.0-pg17`     |
| `image.digest`      | Citus image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag | `""`              |
| `image.pullPolicy`  | Citus image pull policy                                                                               | `IfNotPresent`    |
| `image.pullSecrets` | Citus image pull secrets                                                                              | `[]`              |

### Citus authentication parameters

| Name                               | Description                                                                                                                | Value               |
| ---------------------------------- | -------------------------------------------------------------------------------------------------------------------------- | ------------------- |
| `auth.postgresPassword`            | Password for the "postgres" admin user. Randomly generated on the first installation if not set, and kept on upgrades      | `""`                |
| `auth.username`                    | Name for a custom user to create, as the owner of the database (no user is created if empty or "postgres")                 | `citus`             |
| `auth.password`                    | Password for the custom user. Randomly generated on the first installation if not set, and kept on upgrades                | `""`                |
| `auth.database`                    | Name for the database to create, with the citus extension                                                                  | `citus`             |
| `auth.existingSecret`              | Name of an existing secret with the PostgreSQL credentials. `auth.postgresPassword` and `auth.password` are ignored if set | `""`                |
| `auth.secretKeys.adminPasswordKey` | Name of the key in the existing secret with the "postgres" password. Only used when `auth.existingSecret` is set           | `postgres-password` |
| `auth.secretKeys.userPasswordKey`  | Name of the key in the existing secret with the custom user password. Only used when `auth.existingSecret` is set          | `password`          |
| `auth.usePasswordFiles`            | Mount credentials as files instead of using environment variables                                                          | `true`              |

### PostgreSQL common parameters

| Name                                     | Description                                                                                                                                                                                                                                                                                                  | Value     |
| ---------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------- |
| `postgresql.sharedPreloadLibraries`      | Comma-separated list of libraries to preload. "citus" must be the first one                                                                                                                                                                                                                                  | `citus`   |
| `postgresql.autoUpdateCitusExtension`    | Run `ALTER EXTENSION citus UPDATE` on every node at container start (postStart hook) whenever the installed extension is older than the Citus binaries in the image. Required after upgrading the Citus image; a no-op otherwise. Skipped when the container's `lifecycleHooks` define their own `postStart` | `true`    |
| `postgresql.maxConnections`              | Maximum number of connections                                                                                                                                                                                                                                                                                | `200`     |
| `postgresql.walLevel`                    | WAL level for replication (logical required for rebalancing)                                                                                                                                                                                                                                                 | `logical` |
| `postgresql.maxWalSenders`               | Maximum number of WAL sender processes                                                                                                                                                                                                                                                                       | `10`      |
| `postgresql.maxReplicationSlots`         | Maximum number of replication slots                                                                                                                                                                                                                                                                          | `10`      |
| `postgresql.maxWorkerProcesses`          | Maximum number of worker processes for Citus                                                                                                                                                                                                                                                                 | `64`      |
| `postgresql.citusShardCount`             | Default shard count for distributed tables                                                                                                                                                                                                                                                                   | `32`      |
| `postgresql.citusShardReplicationFactor` | Shard replication factor (1 = no replication)                                                                                                                                                                                                                                                                | `1`       |
| `postgresql.extraConfiguration`          | Additional PostgreSQL configuration for all the nodes (evaluated as a template)                                                                                                                                                                                                                              | `""`      |
| `shmVolume.enabled`                      | Mount an in-memory emptyDir volume at /dev/shm in the Coordinator and Worker pods                                                                                                                                                                                                                            | `true`    |
| `shmVolume.sizeLimit`                    | Size limit of the /dev/shm volume. It counts against the memory limit of the container                                                                                                                                                                                                                       | `""`      |

### Citus Coordinator parameters

| Name                                                            | Description                                                                                                                                                                                                                              | Value               |
| --------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------- |
| `coordinator.replicaCount`                                      | Number of Coordinator replicas. Only 1 is supported: the chart does not configure replication                                                                                                                                            | `1`                 |
| `coordinator.podManagementPolicy`                               | StatefulSet pod management policy                                                                                                                                                                                                        | `OrderedReady`      |
| `coordinator.updateStrategy.type`                               | Update strategy type for Coordinator StatefulSet                                                                                                                                                                                         | `RollingUpdate`     |
| `coordinator.hostAliases`                                       | Coordinator pods host aliases                                                                                                                                                                                                            | `[]`                |
| `coordinator.automountServiceAccountToken`                      | Mount Service Account token in Coordinator pods                                                                                                                                                                                          | `false`             |
| `coordinator.podLabels`                                         | Extra labels for Coordinator pods                                                                                                                                                                                                        | `{}`                |
| `coordinator.podAnnotations`                                    | Annotations for Coordinator pods                                                                                                                                                                                                         | `{}`                |
| `coordinator.podAffinityPreset`                                 | Pod affinity preset. Ignored if `coordinator.affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                          | `""`                |
| `coordinator.podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `coordinator.affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                     | `soft`              |
| `coordinator.nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `coordinator.affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                    | `""`                |
| `coordinator.nodeAffinityPreset.key`                            | Node label key to match                                                                                                                                                                                                                  | `""`                |
| `coordinator.nodeAffinityPreset.values`                         | Node label values to match                                                                                                                                                                                                               | `[]`                |
| `coordinator.affinity`                                          | Affinity for Coordinator pods assignment                                                                                                                                                                                                 | `{}`                |
| `coordinator.nodeSelector`                                      | Node labels for Coordinator pods assignment                                                                                                                                                                                              | `{}`                |
| `coordinator.tolerations`                                       | Tolerations for Coordinator pods assignment                                                                                                                                                                                              | `[]`                |
| `coordinator.topologySpreadConstraints`                         | Topology Spread Constraints for Coordinator pods assignment                                                                                                                                                                              | `[]`                |
| `coordinator.priorityClassName`                                 | Priority class name for Coordinator pods                                                                                                                                                                                                 | `""`                |
| `coordinator.schedulerName`                                     | Scheduler name for Coordinator pods                                                                                                                                                                                                      | `""`                |
| `coordinator.terminationGracePeriodSeconds`                     | Termination grace period for Coordinator pods                                                                                                                                                                                            | `30`                |
| `coordinator.containerPorts.postgresql`                         | Coordinator container port                                                                                                                                                                                                               | `5432`              |
| `coordinator.containerSecurityContext.enabled`                  | Enabled containers' Security Context                                                                                                                                                                                                     | `true`              |
| `coordinator.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                                         | `{}`                |
| `coordinator.containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                                                              | `false`             |
| `coordinator.containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                                                               | `999`               |
| `coordinator.containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                                                                              | `999`               |
| `coordinator.containerSecurityContext.runAsNonRoot`             | Set containers' Security Context runAsNonRoot                                                                                                                                                                                            | `true`              |
| `coordinator.containerSecurityContext.allowPrivilegeEscalation` | Allow privilege escalation                                                                                                                                                                                                               | `false`             |
| `coordinator.containerSecurityContext.readOnlyRootFilesystem`   | Set containers' Security Context readOnlyRootFilesystem                                                                                                                                                                                  | `true`              |
| `coordinator.containerSecurityContext.seccompProfile.type`      | Set containers' Security Context seccomp profile                                                                                                                                                                                         | `RuntimeDefault`    |
| `coordinator.containerSecurityContext.capabilities.drop`        | Set containers' Security Context capabilities to drop                                                                                                                                                                                    | `["ALL"]`           |
| `coordinator.podSecurityContext.enabled`                        | Enabled Coordinator pods' Security Context                                                                                                                                                                                               | `true`              |
| `coordinator.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                                           | `[]`                |
| `coordinator.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                                              | `[]`                |
| `coordinator.podSecurityContext.fsGroup`                        | Set Coordinator pods' Security Context fsGroup                                                                                                                                                                                           | `999`               |
| `coordinator.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                                       | `OnRootMismatch`    |
| `coordinator.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if coordinator.resources is set (coordinator.resources is recommended for production) | `large`             |
| `coordinator.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                        | `{}`                |
| `coordinator.livenessProbe.enabled`                             | Enable livenessProbe on Coordinator containers                                                                                                                                                                                           | `true`              |
| `coordinator.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                                                  | `30`                |
| `coordinator.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                                         | `10`                |
| `coordinator.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                                        | `5`                 |
| `coordinator.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                                                      | `6`                 |
| `coordinator.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                                                      | `1`                 |
| `coordinator.readinessProbe.enabled`                            | Enable readinessProbe on Coordinator containers                                                                                                                                                                                          | `true`              |
| `coordinator.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                                                 | `10`                |
| `coordinator.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                                        | `5`                 |
| `coordinator.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                                       | `5`                 |
| `coordinator.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                                                     | `6`                 |
| `coordinator.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                                                     | `1`                 |
| `coordinator.startupProbe.enabled`                              | Enable startupProbe on Coordinator containers                                                                                                                                                                                            | `false`             |
| `coordinator.startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                                                   | `30`                |
| `coordinator.startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                                          | `10`                |
| `coordinator.startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                                         | `5`                 |
| `coordinator.startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                                       | `10`                |
| `coordinator.startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                                       | `1`                 |
| `coordinator.customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                                                      | `{}`                |
| `coordinator.customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                                                     | `{}`                |
| `coordinator.customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                                                                       | `{}`                |
| `coordinator.lifecycleHooks`                                    | for the Coordinator container(s) to automate configuration before or after startup. A `postStart` or `preStop` set here replaces the one of the chart (extension update, fast shutdown)                                                  | `{}`                |
| `coordinator.command`                                           | Override default container command. The default one writes the password file for the connections between nodes and applies `postgresql.extraConfiguration`                                                                               | `[]`                |
| `coordinator.args`                                              | Override default container args. Replaces the PostgreSQL settings of `postgresql.*` and `coordinator.extraArgs`                                                                                                                          | `[]`                |
| `coordinator.extraArgs`                                         | Additional PostgreSQL startup arguments                                                                                                                                                                                                  | `[]`                |
| `coordinator.extraEnvVars`                                      | Array with extra environment variables to add to Coordinator containers                                                                                                                                                                  | `[]`                |
| `coordinator.extraEnvVarsCM`                                    | Name of existing ConfigMap containing extra env vars for Coordinator containers                                                                                                                                                          | `""`                |
| `coordinator.extraEnvVarsSecret`                                | Name of existing Secret containing extra env vars for Coordinator containers                                                                                                                                                             | `""`                |
| `coordinator.extraVolumes`                                      | Optionally specify extra list of additional volumes for the Coordinator pod(s)                                                                                                                                                           | `[]`                |
| `coordinator.extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the Coordinator container(s)                                                                                                                                                | `[]`                |
| `coordinator.sidecars`                                          | Add additional sidecar containers to the Coordinator pod(s)                                                                                                                                                                              | `[]`                |
| `coordinator.initContainers`                                    | Add additional init containers to the Coordinator pod(s)                                                                                                                                                                                 | `[]`                |
| `coordinator.persistence.enabled`                               | Enable Coordinator data persistence using PVC                                                                                                                                                                                            | `true`              |
| `coordinator.persistence.existingClaim`                         | Name of an existing PVC to use. The data is stored in its `data` directory                                                                                                                                                               | `""`                |
| `coordinator.persistence.storageClass`                          | PVC Storage Class for Coordinator data volume                                                                                                                                                                                            | `""`                |
| `coordinator.persistence.accessModes`                           | PVC Access Mode for Coordinator volume                                                                                                                                                                                                   | `["ReadWriteOnce"]` |
| `coordinator.persistence.size`                                  | PVC Storage Request for Coordinator volume                                                                                                                                                                                               | `10Gi`              |
| `coordinator.persistence.annotations`                           | Annotations for the PVC                                                                                                                                                                                                                  | `{}`                |
| `coordinator.persistence.labels`                                | Labels for the PVC                                                                                                                                                                                                                       | `{}`                |
| `coordinator.persistence.selector`                              | Selector to match an existing Persistent Volume                                                                                                                                                                                          | `{}`                |
| `coordinator.service.type`                                      | Coordinator service type                                                                                                                                                                                                                 | `ClusterIP`         |
| `coordinator.service.ports.postgresql`                          | Coordinator service PostgreSQL port                                                                                                                                                                                                      | `5432`              |
| `coordinator.service.nodePorts.postgresql`                      | Node port for PostgreSQL                                                                                                                                                                                                                 | `""`                |
| `coordinator.service.clusterIP`                                 | Coordinator service Cluster IP                                                                                                                                                                                                           | `""`                |
| `coordinator.service.loadBalancerIP`                            | Coordinator service Load Balancer IP                                                                                                                                                                                                     | `""`                |
| `coordinator.service.loadBalancerSourceRanges`                  | Coordinator service Load Balancer sources                                                                                                                                                                                                | `[]`                |
| `coordinator.service.externalTrafficPolicy`                     | Coordinator service external traffic policy                                                                                                                                                                                              | `Cluster`           |
| `coordinator.service.annotations`                               | Additional custom annotations for Coordinator service                                                                                                                                                                                    | `{}`                |
| `coordinator.service.extraPorts`                                | Extra ports to expose in Coordinator service                                                                                                                                                                                             | `[]`                |
| `coordinator.service.sessionAffinity`                           | Session Affinity for Kubernetes service                                                                                                                                                                                                  | `None`              |
| `coordinator.service.sessionAffinityConfig`                     | Additional settings for the sessionAffinity                                                                                                                                                                                              | `{}`                |
| `coordinator.serviceAccount.create`                             | Enable creation of ServiceAccount for Coordinator pods                                                                                                                                                                                   | `true`              |
| `coordinator.serviceAccount.name`                               | The name of the ServiceAccount to use                                                                                                                                                                                                    | `""`                |
| `coordinator.serviceAccount.annotations`                        | Additional custom annotations for the ServiceAccount                                                                                                                                                                                     | `{}`                |
| `coordinator.serviceAccount.automountServiceAccountToken`       | Automount service account token for the Coordinator service account                                                                                                                                                                      | `false`             |
| `coordinator.pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                                                                                          | `true`              |
| `coordinator.pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                                                                                           | `""`                |
| `coordinator.pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both minAvailable and maxUnavailable are empty                                                                                                        | `""`                |
| `coordinator.vpa.enabled`                                       | Enable VPA for Coordinator pods                                                                                                                                                                                                          | `false`             |
| `coordinator.vpa.annotations`                                   | Annotations for VPA resource                                                                                                                                                                                                             | `{}`                |
| `coordinator.vpa.updateMode`                                    | VPA update mode ("Auto", "Recreate", "Initial", "Off")                                                                                                                                                                                   | `Auto`              |
| `coordinator.vpa.controlledResources`                           | Specifies which resource values should be controlled by VPA                                                                                                                                                                              | `[]`                |
| `coordinator.vpa.maxAllowed`                                    | Maximum allowed resources for VPA                                                                                                                                                                                                        | `{}`                |
| `coordinator.vpa.minAllowed`                                    | Minimum allowed resources for VPA                                                                                                                                                                                                        | `{}`                |
| `coordinator.vpa.containerPolicies.main`                        | Container policy for main Citus container                                                                                                                                                                                                | `{}`                |

### Citus Worker parameters

| Name                                                       | Description                                                                                                                                                                                                                    | Value               |
| ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------- |
| `worker.replicaCount`                                      | Number of Worker replicas. Move the shards away with `citus_drain_node()` before reducing it                                                                                                                                   | `3`                 |
| `worker.podManagementPolicy`                               | StatefulSet pod management policy                                                                                                                                                                                              | `Parallel`          |
| `worker.updateStrategy.type`                               | Update strategy type for Worker StatefulSet                                                                                                                                                                                    | `RollingUpdate`     |
| `worker.hostAliases`                                       | Worker pods host aliases                                                                                                                                                                                                       | `[]`                |
| `worker.automountServiceAccountToken`                      | Mount Service Account token in Worker pods                                                                                                                                                                                     | `false`             |
| `worker.podLabels`                                         | Extra labels for Worker pods                                                                                                                                                                                                   | `{}`                |
| `worker.podAnnotations`                                    | Annotations for Worker pods                                                                                                                                                                                                    | `{}`                |
| `worker.podAffinityPreset`                                 | Pod affinity preset. Ignored if `worker.affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                     | `""`                |
| `worker.podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `worker.affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                | `soft`              |
| `worker.nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `worker.affinity` is set. Allowed values: `soft` or `hard`                                                                                                                               | `""`                |
| `worker.nodeAffinityPreset.key`                            | Node label key to match                                                                                                                                                                                                        | `""`                |
| `worker.nodeAffinityPreset.values`                         | Node label values to match                                                                                                                                                                                                     | `[]`                |
| `worker.affinity`                                          | Affinity for Worker pods assignment                                                                                                                                                                                            | `{}`                |
| `worker.nodeSelector`                                      | Node labels for Worker pods assignment                                                                                                                                                                                         | `{}`                |
| `worker.tolerations`                                       | Tolerations for Worker pods assignment                                                                                                                                                                                         | `[]`                |
| `worker.topologySpreadConstraints`                         | Topology Spread Constraints for Worker pods assignment                                                                                                                                                                         | `[]`                |
| `worker.priorityClassName`                                 | Priority class name for Worker pods                                                                                                                                                                                            | `""`                |
| `worker.schedulerName`                                     | Scheduler name for Worker pods                                                                                                                                                                                                 | `""`                |
| `worker.terminationGracePeriodSeconds`                     | Termination grace period for Worker pods                                                                                                                                                                                       | `30`                |
| `worker.containerPorts.postgresql`                         | Worker container port                                                                                                                                                                                                          | `5432`              |
| `worker.containerSecurityContext.enabled`                  | Enabled containers' Security Context                                                                                                                                                                                           | `true`              |
| `worker.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                               | `{}`                |
| `worker.containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                                                    | `false`             |
| `worker.containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                                                     | `999`               |
| `worker.containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                                                                    | `999`               |
| `worker.containerSecurityContext.runAsNonRoot`             | Set containers' Security Context runAsNonRoot                                                                                                                                                                                  | `true`              |
| `worker.containerSecurityContext.allowPrivilegeEscalation` | Allow privilege escalation                                                                                                                                                                                                     | `false`             |
| `worker.containerSecurityContext.readOnlyRootFilesystem`   | Set containers' Security Context readOnlyRootFilesystem                                                                                                                                                                        | `true`              |
| `worker.containerSecurityContext.seccompProfile.type`      | Set containers' Security Context seccomp profile                                                                                                                                                                               | `RuntimeDefault`    |
| `worker.containerSecurityContext.capabilities.drop`        | Set containers' Security Context capabilities to drop                                                                                                                                                                          | `["ALL"]`           |
| `worker.podSecurityContext.enabled`                        | Enabled Worker pods' Security Context                                                                                                                                                                                          | `true`              |
| `worker.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                                 | `[]`                |
| `worker.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                                    | `[]`                |
| `worker.podSecurityContext.fsGroup`                        | Set Worker pods' Security Context fsGroup                                                                                                                                                                                      | `999`               |
| `worker.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                             | `OnRootMismatch`    |
| `worker.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if worker.resources is set (worker.resources is recommended for production) | `large`             |
| `worker.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                              | `{}`                |
| `worker.livenessProbe.enabled`                             | Enable livenessProbe on Worker containers                                                                                                                                                                                      | `true`              |
| `worker.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                                        | `30`                |
| `worker.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                               | `10`                |
| `worker.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                              | `5`                 |
| `worker.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                                            | `6`                 |
| `worker.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                                            | `1`                 |
| `worker.readinessProbe.enabled`                            | Enable readinessProbe on Worker containers                                                                                                                                                                                     | `true`              |
| `worker.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                                       | `10`                |
| `worker.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                              | `5`                 |
| `worker.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                             | `5`                 |
| `worker.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                                           | `6`                 |
| `worker.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                                           | `1`                 |
| `worker.startupProbe.enabled`                              | Enable startupProbe on Worker containers                                                                                                                                                                                       | `false`             |
| `worker.startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                                         | `30`                |
| `worker.startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                                | `10`                |
| `worker.startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                               | `5`                 |
| `worker.startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                             | `10`                |
| `worker.startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                             | `1`                 |
| `worker.customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                                            | `{}`                |
| `worker.customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                                           | `{}`                |
| `worker.customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                                                             | `{}`                |
| `worker.lifecycleHooks`                                    | for the Worker container(s) to automate configuration before or after startup. A `postStart` or `preStop` set here replaces the one of the chart (extension update, fast shutdown)                                             | `{}`                |
| `worker.command`                                           | Override default container command. The default one writes the password file for the connections between nodes and applies `postgresql.extraConfiguration`                                                                     | `[]`                |
| `worker.args`                                              | Override default container args. Replaces the PostgreSQL settings of `postgresql.*` and `worker.extraArgs`                                                                                                                     | `[]`                |
| `worker.extraArgs`                                         | Additional PostgreSQL startup arguments for workers                                                                                                                                                                            | `[]`                |
| `worker.extraEnvVars`                                      | Array with extra environment variables to add to Worker containers                                                                                                                                                             | `[]`                |
| `worker.extraEnvVarsCM`                                    | Name of existing ConfigMap containing extra env vars for Worker containers                                                                                                                                                     | `""`                |
| `worker.extraEnvVarsSecret`                                | Name of existing Secret containing extra env vars for Worker containers                                                                                                                                                        | `""`                |
| `worker.extraVolumes`                                      | Optionally specify extra list of additional volumes for the Worker pod(s)                                                                                                                                                      | `[]`                |
| `worker.extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the Worker container(s)                                                                                                                                           | `[]`                |
| `worker.sidecars`                                          | Add additional sidecar containers to the Worker pod(s)                                                                                                                                                                         | `[]`                |
| `worker.initContainers`                                    | Add additional init containers to the Worker pod(s)                                                                                                                                                                            | `[]`                |
| `worker.persistence.enabled`                               | Enable Worker data persistence using PVC                                                                                                                                                                                       | `true`              |
| `worker.persistence.storageClass`                          | PVC Storage Class for Worker data volume                                                                                                                                                                                       | `""`                |
| `worker.persistence.accessModes`                           | PVC Access Mode for Worker volume                                                                                                                                                                                              | `["ReadWriteOnce"]` |
| `worker.persistence.size`                                  | PVC Storage Request for Worker volume                                                                                                                                                                                          | `10Gi`              |
| `worker.persistence.annotations`                           | Annotations for the PVC                                                                                                                                                                                                        | `{}`                |
| `worker.persistence.labels`                                | Labels for the PVC                                                                                                                                                                                                             | `{}`                |
| `worker.persistence.selector`                              | Selector to match an existing Persistent Volume                                                                                                                                                                                | `{}`                |
| `worker.service.type`                                      | Worker service type (headless by default)                                                                                                                                                                                      | `ClusterIP`         |
| `worker.service.ports.postgresql`                          | Worker service PostgreSQL port                                                                                                                                                                                                 | `5432`              |
| `worker.service.clusterIP`                                 | Worker service Cluster IP (None for headless)                                                                                                                                                                                  | `None`              |
| `worker.service.annotations`                               | Additional custom annotations for Worker service                                                                                                                                                                               | `{}`                |
| `worker.service.extraPorts`                                | Extra ports to expose in Worker service                                                                                                                                                                                        | `[]`                |
| `worker.serviceAccount.create`                             | Enable creation of ServiceAccount for Worker pods                                                                                                                                                                              | `true`              |
| `worker.serviceAccount.name`                               | The name of the ServiceAccount to use                                                                                                                                                                                          | `""`                |
| `worker.serviceAccount.annotations`                        | Additional custom annotations for the ServiceAccount                                                                                                                                                                           | `{}`                |
| `worker.serviceAccount.automountServiceAccountToken`       | Automount service account token for the Worker service account                                                                                                                                                                 | `false`             |
| `worker.pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                                                                                | `true`              |
| `worker.pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                                                                                 | `""`                |
| `worker.pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both minAvailable and maxUnavailable are empty                                                                                              | `""`                |
| `worker.autoscaling.enabled`                               | Enable horizontal pod autoscaler. New workers are registered by the next `helm upgrade`, and hold no data until the shards are rebalanced                                                                                      | `false`             |
| `worker.autoscaling.minReplicas`                           | Minimum number of Worker replicas                                                                                                                                                                                              | `3`                 |
| `worker.autoscaling.maxReplicas`                           | Maximum number of Worker replicas                                                                                                                                                                                              | `10`                |
| `worker.autoscaling.targetCPU`                             | Target CPU utilization percentage                                                                                                                                                                                              | `70`                |
| `worker.autoscaling.targetMemory`                          | Target memory utilization percentage                                                                                                                                                                                           | `""`                |
| `worker.autoscaling.behavior.scaleDown.selectPolicy`       | Scale down policy. Disabled by default: removing a worker makes the shards it holds unavailable                                                                                                                                | `Disabled`          |
| `worker.vpa.enabled`                                       | Enable VPA for Worker pods                                                                                                                                                                                                     | `false`             |
| `worker.vpa.annotations`                                   | Annotations for VPA resource                                                                                                                                                                                                   | `{}`                |
| `worker.vpa.updateMode`                                    | VPA update mode ("Auto", "Recreate", "Initial", "Off")                                                                                                                                                                         | `Auto`              |
| `worker.vpa.controlledResources`                           | Specifies which resource values should be controlled by VPA                                                                                                                                                                    | `[]`                |
| `worker.vpa.maxAllowed`                                    | Maximum allowed resources for VPA                                                                                                                                                                                              | `{}`                |
| `worker.vpa.minAllowed`                                    | Minimum allowed resources for VPA                                                                                                                                                                                              | `{}`                |
| `worker.vpa.containerPolicies.main`                        | Container policy for main Citus container                                                                                                                                                                                      | `{}`                |

### Worker registration job parameters

| Name                                                                   | Description                                                                                                                                                                               | Value            |
| ---------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `workerRegistration.enabled`                                           | Enable the job (Helm post-install and post-upgrade hook) that registers the coordinator and the workers in the Citus metadata                                                             | `true`           |
| `workerRegistration.ttlSecondsAfterFinished`                           | TTL for completed job cleanup                                                                                                                                                             | `600`            |
| `workerRegistration.backoffLimit`                                      | Number of retries before considering a job as failed                                                                                                                                      | `5`              |
| `workerRegistration.activeDeadlineSeconds`                             | Maximum job duration                                                                                                                                                                      | `600`            |
| `workerRegistration.podAnnotations`                                    | Annotations for job pod                                                                                                                                                                   | `{}`             |
| `workerRegistration.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if workerRegistration.resources is set | `nano`           |
| `workerRegistration.resources`                                         | Set container requests and limits for different resources like CPU or memory                                                                                                              | `{}`             |
| `workerRegistration.nodeSelector`                                      | Node labels for pod assignment                                                                                                                                                            | `{}`             |
| `workerRegistration.tolerations`                                       | Tolerations for pod assignment                                                                                                                                                            | `[]`             |
| `workerRegistration.podSecurityContext.enabled`                        | Enabled pods' Security Context                                                                                                                                                            | `true`           |
| `workerRegistration.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                        | `Always`         |
| `workerRegistration.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                            | `[]`             |
| `workerRegistration.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                               | `[]`             |
| `workerRegistration.podSecurityContext.fsGroup`                        | Set pods' Security Context fsGroup                                                                                                                                                        | `999`            |
| `workerRegistration.containerSecurityContext.enabled`                  | Enabled containers' Security Context                                                                                                                                                      | `true`           |
| `workerRegistration.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                          | `{}`             |
| `workerRegistration.containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                | `999`            |
| `workerRegistration.containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                               | `999`            |
| `workerRegistration.containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                             | `true`           |
| `workerRegistration.containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                               | `false`          |
| `workerRegistration.containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                   | `true`           |
| `workerRegistration.containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                 | `false`          |
| `workerRegistration.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                        | `["ALL"]`        |
| `workerRegistration.containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                          | `RuntimeDefault` |

### Network Policy parameters

| Name                                    | Description                                                                                                  | Value  |
| --------------------------------------- | ------------------------------------------------------------------------------------------------------------ | ------ |
| `networkPolicy.enabled`                 | Specifies whether a NetworkPolicy should be created                                                          | `true` |
| `networkPolicy.allowExternal`           | Don't require client label for connections                                                                   | `true` |
| `networkPolicy.allowExternalEgress`     | Allow the pods to access any range of port and all destinations                                              | `true` |
| `networkPolicy.addExternalClientAccess` | Allow access from pods with client label set to "true". Ignored if `networkPolicy.allowExternal` is true     | `true` |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                 | `[]`   |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy (ignored if allowExternalEgress=true)                            | `[]`   |
| `networkPolicy.ingressPodMatchLabels`   | Labels to match to allow traffic from other pods. Ignored if `networkPolicy.allowExternal` is true           | `{}`   |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces. Ignored if `networkPolicy.allowExternal` is true     | `{}`   |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces. Ignored if `networkPolicy.allowExternal` is true | `{}`   |

### Metrics parameters

| Name                                                        | Description                                                                                                                                                                    | Value                                   |
| ----------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------- |
| `metrics.enabled`                                           | Enable Prometheus metrics exporter                                                                                                                                             | `false`                                 |
| `metrics.image.registry`                                    | PostgreSQL Prometheus Exporter image registry                                                                                                                                  | `docker.io`                             |
| `metrics.image.repository`                                  | PostgreSQL Prometheus Exporter image repository                                                                                                                                | `prometheuscommunity/postgres-exporter` |
| `metrics.image.tag`                                         | PostgreSQL Prometheus Exporter image tag                                                                                                                                       | `v0.21.1`                               |
| `metrics.image.digest`                                      | PostgreSQL Prometheus Exporter image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                 | `""`                                    |
| `metrics.image.pullPolicy`                                  | PostgreSQL Prometheus Exporter image pull policy                                                                                                                               | `IfNotPresent`                          |
| `metrics.image.pullSecrets`                                 | PostgreSQL Prometheus Exporter image pull secrets                                                                                                                              | `[]`                                    |
| `metrics.containerPorts.metrics`                            | Exporter container port                                                                                                                                                        | `9187`                                  |
| `metrics.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if metrics.resources is set | `nano`                                  |
| `metrics.resources`                                         | Set container requests and limits for different resources like CPU or memory                                                                                                   | `{}`                                    |
| `metrics.containerSecurityContext.enabled`                  | Enabled containers' Security Context                                                                                                                                           | `true`                                  |
| `metrics.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                               | `{}`                                    |
| `metrics.containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                     | `1001`                                  |
| `metrics.containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                    | `1001`                                  |
| `metrics.containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                  | `true`                                  |
| `metrics.containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                    | `false`                                 |
| `metrics.containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                        | `true`                                  |
| `metrics.containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                      | `false`                                 |
| `metrics.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                             | `["ALL"]`                               |
| `metrics.containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                               | `RuntimeDefault`                        |
| `metrics.livenessProbe.enabled`                             | Enable livenessProbe on metrics containers                                                                                                                                     | `true`                                  |
| `metrics.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                        | `30`                                    |
| `metrics.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                               | `10`                                    |
| `metrics.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                              | `5`                                     |
| `metrics.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                            | `6`                                     |
| `metrics.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                            | `1`                                     |
| `metrics.readinessProbe.enabled`                            | Enable readinessProbe on metrics containers                                                                                                                                    | `true`                                  |
| `metrics.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                       | `5`                                     |
| `metrics.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                              | `10`                                    |
| `metrics.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                             | `5`                                     |
| `metrics.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                           | `6`                                     |
| `metrics.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                           | `1`                                     |
| `metrics.serviceMonitor.enabled`                            | Enable ServiceMonitor                                                                                                                                                          | `false`                                 |
| `metrics.serviceMonitor.namespace`                          | Namespace for ServiceMonitor                                                                                                                                                   | `""`                                    |
| `metrics.serviceMonitor.interval`                           | Interval at which metrics should be scraped                                                                                                                                    | `30s`                                   |
| `metrics.serviceMonitor.scrapeTimeout`                      | Timeout after which the scrape is ended                                                                                                                                        | `10s`                                   |
| `metrics.serviceMonitor.selector`                           | Selector to select Pods                                                                                                                                                        | `{}`                                    |
| `metrics.serviceMonitor.labels`                             | Additional labels for ServiceMonitor                                                                                                                                           | `{}`                                    |
| `metrics.serviceMonitor.annotations`                        | Additional annotations for ServiceMonitor                                                                                                                                      | `{}`                                    |
| `metrics.serviceMonitor.relabelings`                        | RelabelConfigs to apply to samples before scraping                                                                                                                             | `[]`                                    |
| `metrics.serviceMonitor.metricRelabelings`                  | MetricRelabelConfigs to apply to samples before ingestion                                                                                                                      | `[]`                                    |
| `metrics.serviceMonitor.honorLabels`                        | HonorLabels chooses the metric's labels on collisions with target labels                                                                                                       | `false`                                 |
| `metrics.serviceMonitor.jobLabel`                           | The name of the label on the target service to use as the job name in Prometheus                                                                                               | `""`                                    |
| `metrics.prometheusRule.enabled`                            | Enable PrometheusRule                                                                                                                                                          | `false`                                 |
| `metrics.prometheusRule.namespace`                          | Namespace for PrometheusRule                                                                                                                                                   | `""`                                    |
| `metrics.prometheusRule.labels`                             | Additional labels for PrometheusRule                                                                                                                                           | `{}`                                    |
| `metrics.prometheusRule.rules`                              | Alert rules (evaluated as a template). No PrometheusRule is created if empty                                                                                                   | `[]`                                    |

### Backup parameters

| Name                                                       | Description                                                                                                                                                                   | Value               |
| ---------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------- |
| `backup.enabled`                                           | Enable scheduled physical backups (pg_basebackup) of the coordinator and all the workers                                                                                      | `false`             |
| `backup.schedule`                                          | Cron schedule for backups                                                                                                                                                     | `0 2 * * *`         |
| `backup.image.registry`                                    | Backup image registry                                                                                                                                                         | `docker.io`         |
| `backup.image.repository`                                  | Backup image repository                                                                                                                                                       | `postgres`          |
| `backup.image.tag`                                         | Backup image tag. Its PostgreSQL major version must be the one of `image`                                                                                                     | `17`                |
| `backup.image.digest`                                      | Backup image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                        | `""`                |
| `backup.image.pullPolicy`                                  | Backup image pull policy                                                                                                                                                      | `IfNotPresent`      |
| `backup.image.pullSecrets`                                 | Backup image pull secrets                                                                                                                                                     | `[]`                |
| `backup.persistence.enabled`                               | Enable backup persistence                                                                                                                                                     | `true`              |
| `backup.persistence.existingClaim`                         | Name of an existing PVC to use                                                                                                                                                | `""`                |
| `backup.persistence.resourcePolicy`                        | Set it to "keep" to avoid removing the PVC during a helm delete operation                                                                                                     | `""`                |
| `backup.persistence.annotations`                           | Annotations for the PVC                                                                                                                                                       | `{}`                |
| `backup.persistence.storageClass`                          | PVC Storage Class                                                                                                                                                             | `""`                |
| `backup.persistence.accessModes`                           | PVC Access Modes                                                                                                                                                              | `["ReadWriteOnce"]` |
| `backup.persistence.size`                                  | PVC Storage Request                                                                                                                                                           | `20Gi`              |
| `backup.retentionDays`                                     | Number of days to retain backups                                                                                                                                              | `7`                 |
| `backup.backoffLimit`                                      | Number of retries before considering a backup as failed                                                                                                                       | `2`                 |
| `backup.successfulJobsHistoryLimit`                        | Number of successful finished jobs to retain                                                                                                                                  | `3`                 |
| `backup.failedJobsHistoryLimit`                            | Number of failed finished jobs to retain                                                                                                                                      | `1`                 |
| `backup.podAnnotations`                                    | Annotations for backup pods                                                                                                                                                   | `{}`                |
| `backup.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if backup.resources is set | `small`             |
| `backup.resources`                                         | Set container requests and limits for different resources like CPU or memory                                                                                                  | `{}`                |
| `backup.nodeSelector`                                      | Node labels for pod assignment                                                                                                                                                | `{}`                |
| `backup.tolerations`                                       | Tolerations for pod assignment                                                                                                                                                | `[]`                |
| `backup.podSecurityContext.enabled`                        | Enabled pods' Security Context                                                                                                                                                | `true`              |
| `backup.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                            | `Always`            |
| `backup.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                | `[]`                |
| `backup.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                   | `[]`                |
| `backup.podSecurityContext.fsGroup`                        | Set pods' Security Context fsGroup                                                                                                                                            | `999`               |
| `backup.containerSecurityContext.enabled`                  | Enabled containers' Security Context                                                                                                                                          | `true`              |
| `backup.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                              | `{}`                |
| `backup.containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                    | `999`               |
| `backup.containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                   | `999`               |
| `backup.containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                 | `true`              |
| `backup.containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                   | `false`             |
| `backup.containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                       | `true`              |
| `backup.containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                     | `false`             |
| `backup.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                            | `["ALL"]`           |
| `backup.containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                              | `RuntimeDefault`    |

### Volume permissions parameters

| Name                                                        | Description                                                                                                                                                                              | Value             |
| ----------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------- |
| `volumePermissions.enabled`                                 | Enable init container to set volume permissions                                                                                                                                          | `false`           |
| `volumePermissions.image.registry`                          | Volume permissions image registry                                                                                                                                                        | `docker.io`       |
| `volumePermissions.image.repository`                        | Volume permissions image repository. Any image with bash and coreutils works                                                                                                             | `citusdata/citus` |
| `volumePermissions.image.tag`                               | Volume permissions image tag                                                                                                                                                             | `14.2.0-pg17`     |
| `volumePermissions.image.digest`                            | Volume permissions image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                       | `""`              |
| `volumePermissions.image.pullPolicy`                        | Volume permissions image pull policy                                                                                                                                                     | `IfNotPresent`    |
| `volumePermissions.image.pullSecrets`                       | Volume permissions image pull secrets                                                                                                                                                    | `[]`              |
| `volumePermissions.resourcesPreset`                         | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if volumePermissions.resources is set | `nano`            |
| `volumePermissions.resources`                               | Set container requests and limits for different resources like CPU or memory                                                                                                             | `{}`              |
| `volumePermissions.containerSecurityContext.enabled`        | Enabled init container's Security Context                                                                                                                                                | `true`            |
| `volumePermissions.containerSecurityContext.seLinuxOptions` | Set SELinux options in container                                                                                                                                                         | `{}`              |
| `volumePermissions.containerSecurityContext.runAsUser`      | Set init container's Security Context runAsUser                                                                                                                                          | `0`               |

## Upgrading

### To 2.0.0

这个版本按 Bitnami 规范重写了 chart，并修复了 1.x 无法正常工作的问题。

**升级前必读：1.x 在 containerd 上没有把数据写进 PVC。** Citus 镜像把 `/var/lib/postgresql/data` 声明为卷，1.x 却把 PVC 挂在它的上级目录，containerd 会在上面再盖一个临时卷，Pod 一删数据就丢。升级会重建 Pod，所以请先检查：

```console
kubectl exec my-release-citus-coordinator-0 -c citus -- grep ' /var/lib/postgresql/data ' /proc/self/mountinfo
```

如果有输出，说明数据在临时卷上，**必须先用 `pg_dumpall` 导出，升级后再导入**。没有输出时，PVC 里的数据可以直接沿用。

从 1.x 升级时不要使用 `--reuse-values`：旧的默认值会盖住新版本的参数。请用 `-f` 传入自己的 values 文件。

修复的问题：

- 初始化脚本等待一个不会监听的 TCP 端口，Pod 一直无法就绪。
- 节点之间没有密码，worker 注册和跨节点查询都会失败。
- 自定义用户没有建表权限，现在它是数据库的所有者。
- 备份缺少复制权限，而且只备份 coordinator。
- `postgresql.sharedPreloadLibraries`、`postgresql.extraConfiguration`、`coordinator.persistence.existingClaim`、`containerPorts`、亲和性预设等参数以前不生效。
- 没有设置密码时，每次 `helm upgrade` 都会生成新密码。

不兼容的变化：

- Secret 从 `<fullname>-secret` 改名为 `<fullname>`，原有密码会自动沿用。直接引用旧名字的应用需要修改。
- 删除 `manager.*`（从未实现）、`ingress.*`（HTTP Ingress 无法代理 PostgreSQL）和 `auth.enablePostgresUser`（从未生效）。
- `coordinator.replicaCount` 大于 1 时拒绝安装：以前多出来的副本是互不相干的空库。
- `coordinator.resources`、`worker.resources` 的默认值改为空，由 `resourcesPreset: large` 决定。
- 默认启用 NetworkPolicy（允许所有来源）、只读根文件系统，密码改为以文件挂载（`auth.usePasswordFiles`）。
- 同时设置 `global.storageClass` 和 `*.persistence.storageClass` 时，现在以全局值为准，与其他 Bitnami chart 一致。两者不同的部署请改用 `global.defaultStorageClass`，否则 StatefulSet 会因为不可变字段而升级失败。

### To 1.1.1

postgres-exporter 从 v0.15.0 升级到 **v0.21.1**（v0.21.0 没有发布镜像）。

- v0.15.0 的 `stat_bgwriter` collector 在 PostgreSQL 17 上报错（`checkpoints_timed` 列已移到 `pg_stat_checkpointer`），新版恢复了 `pg_stat_bgwriter_*` 指标。
- v0.20 把 `replication_slot` collector 改名为 `replication_slots`，相关指标前缀从 `pg_replication_slot_` 改为 `pg_replication_slots_`；引用这些指标的看板和告警需要同步修改。
- v0.21 默认把非负 64 位计数器在 2^53 处回绕：升级后第一次采集时，超过这个值的计数器在 Prometheus 里会被当作一次重置，`rate()`/`increase()` 可能出现一次虚假的尖峰。
- exporter 的存活/就绪探针改为请求首页 `/`，不再每次探测都触发一轮完整的数据库采集。
- 修正了 exporter 环境变量的顺序：`DATA_SOURCE_NAME` 引用的 `POSTGRES_PASSWORD` 现在定义在它前面，K8s 才会展开它。

### To 1.1.0

Citus 从 13.0.3 升级到 **14.2.0**（镜像 `14.2.0-pg17`），PostgreSQL 仍是 17 大版本（17.2 → 17.10），不需要 `pg_upgrade`。

- **扩展自动升级**：Citus 升级二进制后，每个节点都要执行 `ALTER EXTENSION citus UPDATE`，否则 Citus 会因库版本与扩展版本不一致而拒绝大部分操作。新增的 `postgresql.autoUpdateCitusExtension`（默认开启）会在每个容器启动时通过 postStart 钩子自动完成这一步，执行完之前 Pod 不会变为 Ready。若关闭此选项，请在所有节点升级后手动执行。
- **维护窗口**：滚动升级期间新旧版本的节点并存，跨节点查询可能报错，直到所有节点完成升级。已有部署建议安排短暂的维护窗口。
- **排序规则**：镜像的底层系统从 Debian 12 换成了 Debian 13（glibc 2.36 → 2.41）。已有数据库若使用 libc 排序规则，PostgreSQL 会提示排序规则版本不一致，文本类索引可能需要 `REINDEX`，然后执行 `ALTER DATABASE <db> REFRESH COLLATION VERSION`。新安装不受影响。
- Citus 14 不再支持 PostgreSQL 15，并弃用了 `citus.enable_statistics_collection` 参数（本 chart 未使用）。
- **不要直接使用 `14.2.0` 这类默认 tag**：它带的是 PostgreSQL 18，需要先用 `pg_upgrade` 迁移数据目录。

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
