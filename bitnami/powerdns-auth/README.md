<!--- app-name: PowerDNS Auth -->

# PowerDNS Authoritative Server packaged by Broadcom

PowerDNS Authoritative Server 是权威 DNS 服务器。它回答你自己管理的域名，把数据存放在 PostgreSQL 或 MySQL 里，提供 API，并支持 DNSSEC、区域传送和按地理位置回答。

[Overview of PowerDNS Authoritative Server](https://doc.powerdns.com/authoritative/)

## TL;DR

```console
helm install dns oci://REGISTRY_NAME/REPOSITORY_NAME/powerdns-auth \
  --set externalDatabase.host=postgresql \
  --set externalDatabase.password=PASSWORD
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

这个 chart 部署 PowerDNS Authoritative Server，使用 PowerDNS 官方镜像。它不包含数据库，也不替客户端查询互联网上的域名；后者请使用 PowerDNS Recursor。

所有副本读取同一个数据库，地位相同，不需要在它们之间传送区域。

## Prerequisites

- Kubernetes 1.23+；`LoadBalancer` 同时使用 UDP 和 TCP 端口时需要 1.26+
- Helm 3.8.0+
- PostgreSQL、MySQL 或 MariaDB

## Installing the Chart

1. 把数据库密码放进 Secret：

   ```console
   kubectl create secret generic dns-database --from-literal=password=PASSWORD
   ```

2. 写 `values.yaml`。数据库和用户要先建好：

   ```yaml
   externalDatabase:
     host: postgresql
     user: pdns
     database: pdns
     existingSecret: dns-database
   ```

3. 安装。需要的表会自动创建：

   ```console
   helm install dns oci://REGISTRY_NAME/REPOSITORY_NAME/powerdns-auth --values values.yaml
   ```

4. 创建一个域名并测试：

   ```console
   kubectl exec deploy/dns-powerdns-auth -- pdnsutil zone create example.com ns1.example.com
   dig @dns-powerdns-auth example.com SOA
   ```

   `dig` 要在集群里的 Pod 中运行。新域名最多要 60 秒才能在所有副本上查到，见“Caches”。

## Uninstalling the Chart

```console
helm uninstall dns
```

数据库里的数据会保留。

## Configuration and installation details

### Resource requests and limits

生产环境请设置 `resources`。没有流量时每个副本约占 50 MB 内存，之后随缓存增长。

### Database

每次安装和升级时，任务 `<fullname>-db-init` 会创建缺少的表和索引，已有的数据不变。表结构来自镜像自带的官方文件。

让 chart 同时创建数据库和用户，需要管理员账号：

```yaml
dbInit:
  createDatabase: true
  existingSecret: postgresql-admin
  existingSecretUserKey: username
  existingSecretPasswordKey: password
```

这时任务还会把用户的密码改成 `externalDatabase` 里的密码，并把 PowerDNS 的表改为归这个用户所有。

使用 MySQL 或 MariaDB：

```yaml
database:
  type: mysql
```

- 数据库连接数约为：副本数 × (`receiverThreads` × `distributorThreads` + 2)，默认每个副本 8 个。
- 从 PowerDNS 4.6 或更早版本的数据库升级时，要先手动执行官方的表结构升级脚本。

### Caches

每个副本有自己的缓存。通过 API 修改后，处理这次请求的副本立即生效，其他副本要等缓存过期：

| 修改 | 最长等待时间 |
| --- | --- |
| 新建或删除域名 | `cache.zoneRefreshInterval`，默认 60 秒 |
| 新增记录（之前查询过） | `cache.negativeTTL`，默认 60 秒 |
| 修改记录 | `cache.packetTTL` 和 `cache.queryTTL`，默认各 20 秒 |

新域名生效前，其他副本返回 `REFUSED`。

### API and web page

网页、API 和指标在单独的 Service `<fullname>-webserver` 上，只能从集群内访问。

- **API** 使用密钥，放在请求头 `X-API-Key` 里。
- **网页和 `/metrics`** 使用密码，用户名任意。

两者都自动生成，升级时保持不变。查看 API 密钥：

```console
kubectl get secret dns-powerdns-auth --output jsonpath='{.data.webserver-api-key}' | base64 -d
```

也可以自己准备 Secret：

```console
kubectl create secret generic dns-webserver \
  --from-literal=webserver-username=admin \
  --from-literal=webserver-password="$(openssl rand -hex 16)" \
  --from-literal=webserver-api-key="$(openssl rand -hex 16)"
```

```yaml
existingSecret: dns-webserver
```

修改已有的 Secret 后要重启 Pod。

PowerDNS-Admin 的 API 地址填 `http://<fullname>-webserver:8081`。

需要从集群外访问时，启用 `ingress`。**API 密钥可以修改所有域名，请务必使用 TLS，并限制来源地址。**

### OAuth2 Proxy

API 密钥可以修改所有设置，也没有有效期。启用 OAuth2 Proxy 后，程序可以改用身份服务签发的短期令牌（JWT）：

```yaml
oauth2Proxy:
  enabled: true
  issuerURL: https://sso.example.com/application/o/dns-api/
  jwksURL: https://sso.example.com/application/o/dns-api/jwks/
  clientID: dns-api
```

```console
curl -H "Authorization: Bearer $TOKEN" http://dns-powerdns-auth-oauth2-proxy:4180/api/v1/servers/localhost/zones
```

每个 Pod 里的 sidecar 检查令牌的签名、签发者、受众和有效期，然后加上 API 密钥转给 PowerDNS。它只用于程序之间的调用，不能用浏览器登录。`<fullname>-webserver` 不受影响，仍然使用 API 密钥。

- 令牌无效时返回 401，路径不在 `oauth2Proxy.allowedPaths` 里时返回 404。
- **凡是持有这个 `clientID` 令牌的人，都能修改所有域名，并读取 DNSSEC 私钥**（在域名下的 `cryptokeys` 里）。请在身份服务里限制谁能取得令牌。
- `issuerURL` 必须和令牌里的 `iss` 完全一致，包括末尾的斜杠。
- 身份服务使用私有 CA 时，设置 `oauth2Proxy.jwksCA`。
- 身份服务中断时 sidecar 照常启动。已经取得公钥的副本继续工作，其他副本返回 401，恢复后自动可用。
- cookie 密钥是程序启动必需的。它自动生成，升级时保持不变；用 `helm template` 部署时每次都会变，请改用 `oauth2Proxy.existingSecret`。

启用 HTTPS，Secret 里要有 `tls.crt` 和 `tls.key`：

```yaml
oauth2Proxy:
  tls:
    enabled: true
    existingSecret: dns-api-tls
```

**证书更新后要重启 Pod**，sidecar 不会重新读取它。

sidecar 和 DNS 在同一个 Pod 里，它的容器没有就绪时，这个 Pod 也收不到 DNS 查询：

- `oauth2Proxy.readinessProbe` 默认关闭，避免 API 的问题影响 DNS。启用后也只检查 `/ping`，不检查身份服务。
- 不启用时，sidecar 崩溃或重启期间，这个 Pod 仍会短暂退出 DNS 服务。请保留至少两个副本。
- 升级时新的 sidecar 启动失败，更新会停住，旧 Pod 继续服务。

### Access from outside the cluster

```yaml
service:
  type: LoadBalancer
```

`service.externalTrafficPolicy` 默认是 `Local`，用来保留客户端地址。改成 `Cluster` 后，区域传送、动态更新和按位置回答看到的可能是节点地址。

### DNSSEC

给域名签名，并查看要交给上级域名的 DS 记录：

```console
kubectl exec deploy/dns-powerdns-auth -- pdnsutil zone secure example.com
kubectl exec deploy/dns-powerdns-auth -- pdnsutil zone show example.com
```

签名密钥存放在数据库里，请和数据一起备份。

### Zone transfers

把域名传送给其他 DNS 服务器，用 TSIG 密钥验证身份：

```yaml
primary: true
tsig:
  keys:
    - name: transfer
      algorithm: hmac-sha256
      secret: BASE64_SECRET
```

密钥可以用 `openssl rand -base64 32` 生成。然后为域名启用它：

```console
kubectl exec deploy/dns-powerdns-auth -- pdnsutil zone set-kind example.com primary
kubectl exec deploy/dns-powerdns-auth -- pdnsutil tsigkey activate example.com transfer primary
```

从其他服务器接收域名时，设置 `secondary: true`，并在 PowerDNS 里创建从区域：

```console
kubectl exec deploy/dns-powerdns-auth -- pdnsutil zone create-secondary example.com 192.0.2.1
kubectl exec deploy/dns-powerdns-auth -- pdnsutil tsigkey activate example.com transfer secondary
```

- 不使用 TSIG 时，把对方的网段加进 `zoneTransfer.allowedNetworks`。
- 从 `tsig.keys` 里删除的密钥仍留在数据库里，要用 `pdnsutil tsigkey delete` 删除。
- 不想把密钥写在 values 里时，使用 `tsig.existingSecret`。它的 `tsig-keys` 每行一个密钥：`名字 算法 密钥`。

### DNS updates

```yaml
dnsUpdate:
  enabled: true
```

默认只接受带 TSIG 密钥的更新。每个域名还要指定允许的密钥：

```console
kubectl exec deploy/dns-powerdns-auth -- pdnsutil metadata set example.com TSIG-ALLOW-DNSUPDATE transfer
```

### Answers by location

GeoIP 数据库要放在一个卷里，可以由 `geoip-database` chart 下载：

```yaml
geoip:
  enabled: true
  existingClaim: geoip-database-data
luaRecords:
  enabled: true
ednsSubnetProcessing: true
```

然后创建 LUA 记录，它和其他记录一样保存在数据库里：

```console
kubectl exec deploy/dns-powerdns-auth -- pdnsutil rrset add example.com www.example.com LUA 60 \
  "A \"country('JP') and '192.0.2.1' or '192.0.2.2'\""
```

- **启用 LUA 记录后，能修改记录的人就能在服务器里运行代码**，只在可以信任他们时启用。
- `ednsSubnetProcessing` 使用公共递归服务器带来的客户端网段，否则看到的是递归服务器的位置。
- 从服务器也要启用 `luaRecords`，否则会拒绝含有 LUA 记录的区域。
- 更新 GeoIP 数据库后要重启 Pod。

少量固定的域名也可以不用数据库，直接写在 `geoip.zones` 里：

```yaml
geoip:
  zones:
    - domain: geo.example.com
      ttl: 300
      records:
        geo.example.com:
          - soa: ns1.example.com hostmaster.example.com 1 7200 3600 1209600 3600
          - ns: ns1.example.com
        jp.geo.example.com:
          - a: 192.0.2.1
      services:
        www.geo.example.com: "%cc.geo.example.com"
```

### Other settings

其他设置写在 `extraConfiguration` 里，使用 [PowerDNS 自己的名字](https://doc.powerdns.com/authoritative/settings.html)。它们优先于其他参数。布尔值和列表会自动转换。

```yaml
extraConfiguration:
  max-tcp-connections: 100
  default-soa-content: ns1.example.com hostmaster.@ 0 10800 3600 604800 3600
```

要自己写全部配置，把它放进 ConfigMap 的 `pdns.conf`，再设置 `existingConfigmap`。端口要和 `containerPorts` 一致，并保留 `include-dir=/etc/pdns.d`，监听地址和网页的密码在这个目录里。数据库密码由环境变量提供，不要写进去。修改这个 ConfigMap 后要重启 Pod。

### Metrics

```yaml
metrics:
  enabled: true
  serviceMonitor:
    enabled: true
  prometheusRule:
    enabled: true
    rules:
      - alert: PowerDNSServfail
        expr: rate(pdns_auth_servfail_packets[5m]) > 1
        for: 10m
```

ServiceMonitor 需要 Prometheus Operator，它会自动使用 Secret 里的用户名和密码。使用 `existingSecret` 时，里面必须有 `webserver-username`，否则 Prometheus Operator 会拒绝这个 ServiceMonitor。

### Network policy

默认允许所有连接。设置 `networkPolicy.allowExternalEgress=false` 后，只能访问 53 端口、数据库端口和 `oauth2Proxy.jwksURL` 的端口。LUA 记录的健康检查、使用其他端口的主服务器或从服务器，要加进 `networkPolicy.extraEgress`。

网络策略可能按 Pod 的端口判断。数据库、DNS 服务或身份服务的 Pod 端口和 Service 端口不同时，也要加上 Pod 的端口。

## Troubleshooting

| 现象 | 原因和处理 |
| --- | --- |
| Pod 停在 `Init`，日志有 `Waiting for the database` | 数据库连不上，或者表还没建好。查看 `prepare-config` 和任务 `db-init` 的日志 |
| MySQL 报 `self-signed certificate in certificate chain` | 也可能是用户名或密码错误，先检查它们 |
| Pod 停在 `Init`，日志有 `Waiting for the file` | `geoip.databaseFiles` 里的文件不在卷里 |
| Pod 反复重启，日志有 `Trying to set unknown setting` | `extraConfiguration` 里的名字写错，或者镜像版本太旧 |
| 刚创建的域名时而返回 `REFUSED` | 其他副本还没有刷新域名列表，见“Caches” |
| API 返回 401 | API 只接受请求头 `X-API-Key`，不接受网页密码 |
| OAuth2 Proxy 返回 401 | 查看容器 `oauth2-proxy` 的日志，里面有令牌被拒绝的原因 |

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

| Name                     | Description                                                                                   | Value           |
| ------------------------ | --------------------------------------------------------------------------------------------- | --------------- |
| `nameOverride`           | String to partially override powerdns-auth.fullname template (will maintain the release name) | `""`            |
| `fullnameOverride`       | String to fully override powerdns-auth.fullname template                                      | `""`            |
| `namespaceOverride`      | String to fully override common.names.namespace                                               | `""`            |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                          | `""`            |
| `clusterDomain`          | Kubernetes Cluster Domain                                                                     | `cluster.local` |
| `extraDeploy`            | Extra objects to deploy (value evaluated as a template)                                       | `[]`            |
| `commonLabels`           | Add labels to all the deployed resources                                                      | `{}`            |
| `commonAnnotations`      | Add annotations to all the deployed resources                                                 | `{}`            |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden)       | `false`         |
| `diagnosticMode.command` | Command to override all containers in the deployment                                          | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers in the deployment                                             | `["infinity"]`  |

### PowerDNS Auth parameters

| Name                            | Description                                                                                                                                                                                            | Value                   |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------- |
| `image.registry`                | PowerDNS Auth image registry                                                                                                                                                                           | `docker.io`             |
| `image.repository`              | PowerDNS Auth image repository                                                                                                                                                                         | `powerdns/pdns-auth-51` |
| `image.digest`                  | PowerDNS Auth image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                          | `""`                    |
| `image.pullPolicy`              | PowerDNS Auth image pull policy                                                                                                                                                                        | `IfNotPresent`          |
| `image.pullSecrets`             | PowerDNS Auth image pull secrets                                                                                                                                                                       | `[]`                    |
| `listenAddresses`               | Addresses to listen on for DNS. IPv6 addresses are skipped if the pod has no IPv6                                                                                                                      | `[]`                    |
| `receiverThreads`               | Number of threads that receive queries                                                                                                                                                                 | `2`                     |
| `distributorThreads`            | Number of connections to the database for each of the receiver threads                                                                                                                                 | `3`                     |
| `cache.packetTTL`               | Seconds to keep complete answers                                                                                                                                                                       | `20`                    |
| `cache.queryTTL`                | Seconds to keep records of the database                                                                                                                                                                | `20`                    |
| `cache.negativeTTL`             | Seconds to keep that a record does not exist                                                                                                                                                           | `60`                    |
| `cache.zoneRefreshInterval`     | Seconds after which the list of zones is read again. 0 disables the list, and each query for an unknown zone asks the database                                                                         | `60`                    |
| `primary`                       | Send notifications to the secondary servers of zones with the type Primary                                                                                                                             | `false`                 |
| `secondary`                     | Transfer zones with the type Secondary from their primary server                                                                                                                                       | `false`                 |
| `zoneTransfer.allowedNetworks`  | Networks that can transfer all zones. Transfers with a TSIG key that is activated for the zone are always allowed                                                                                      | `[]`                    |
| `notify.servers`                | Servers that receive notifications in addition to the name servers of the zone, e.g. 192.0.2.1:5300                                                                                                    | `[]`                    |
| `notify.allowedNetworks`        | Networks that can send notifications. They only start a check of the primary server of the zone                                                                                                        | `[]`                    |
| `tsig.keys`                     | TSIG keys. Keys that are removed here stay in the database                                                                                                                                             | `[]`                    |
| `tsig.existingSecret`           | Name of an existing secret with the key `tsig-keys`, which has a line `name algorithm secret` for each TSIG key. `tsig.keys` is ignored if set                                                         | `""`                    |
| `dnsUpdate.enabled`             | Accept DNS updates                                                                                                                                                                                     | `false`                 |
| `dnsUpdate.allowedNetworks`     | Networks that can send updates                                                                                                                                                                         | `[]`                    |
| `dnsUpdate.requireTsig`         | Accept only updates with a TSIG key that the zone allows                                                                                                                                               | `true`                  |
| `ednsSubnetProcessing`          | Use the client network that resolvers send, for GeoIP and LUA records                                                                                                                                  | `false`                 |
| `luaRecords.enabled`            | Enable LUA records for all zones. Everybody who can change records can then run code in the server                                                                                                     | `false`                 |
| `luaRecords.allowUpdates`       | Allow the API, DNS updates and zone transfers to change LUA records. This needs PowerDNS 5.1 or later                                                                                                  | `true`                  |
| `luaRecords.execLimit`          | Maximum number of instructions of a record. 0 means no limit                                                                                                                                           | `1000`                  |
| `geoip.enabled`                 | Load the GeoIP databases                                                                                                                                                                               | `false`                 |
| `geoip.existingClaim`           | Name of an existing volume claim with the databases, e.g. of the geoip-database chart                                                                                                                  | `""`                    |
| `geoip.mountPath`               | Path to mount the volume at                                                                                                                                                                            | `/usr/share/GeoIP`      |
| `geoip.databaseFiles`           | Paths of the databases                                                                                                                                                                                 | `[]`                    |
| `geoip.zones`                   | Zones of the GeoIP backend, which are not in the database                                                                                                                                              | `[]`                    |
| `webserver.enabled`             | Enable the web server                                                                                                                                                                                  | `true`                  |
| `webserver.password`            | Password of the web page and the metrics. Generated if empty                                                                                                                                           | `""`                    |
| `webserver.apiKey`              | Key for the API. Generated if empty                                                                                                                                                                    | `""`                    |
| `webserver.allowedNetworks`     | Networks that can use the web server                                                                                                                                                                   | `[]`                    |
| `webserver.service.ports.http`  | Port of the Service for the web server, which is only available inside the cluster                                                                                                                     | `8081`                  |
| `webserver.service.annotations` | Annotations for the Service of the web server                                                                                                                                                          | `{}`                    |
| `existingSecret`                | Name of an existing secret with the keys `webserver-password` and `webserver-api-key`, and `webserver-username` for the ServiceMonitor. `webserver.password` and `webserver.apiKey` are ignored if set | `""`                    |
| `logging.level`                 | Level from 0 to 9. 4 includes warnings, 6 includes information                                                                                                                                         | `4`                     |
| `logging.queries`               | Log each query. This also needs `logging.level` 5 or higher                                                                                                                                            | `false`                 |
| `extraConfiguration`            | Additional settings with the names of PowerDNS. They take precedence over the generated ones                                                                                                           | `{}`                    |
| `existingConfigmap`             | Name of an existing ConfigMap with the key `pdns.conf`, which replaces the whole generated configuration                                                                                               | `""`                    |
| `startupTimeout`                | Seconds that a pod waits for the tables of the database, and for the GeoIP databases, before it is restarted                                                                                           | `300`                   |
| `command`                       | Override default container command (useful when using custom images)                                                                                                                                   | `[]`                    |
| `args`                          | Override default container args (useful when using custom images)                                                                                                                                      | `[]`                    |
| `extraEnvVars`                  | Array with extra environment variables to add to the container                                                                                                                                         | `[]`                    |
| `extraEnvVarsCM`                | Name of existing ConfigMap containing extra env vars for the container                                                                                                                                 | `""`                    |
| `extraEnvVarsSecret`            | Name of existing Secret containing extra env vars for the container                                                                                                                                    | `""`                    |

### Database parameters

| Name                                                       | Description                                                                                                                                                                                                                     | Value            |
| ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `database.type`                                            | Type of the database: postgresql or mysql (also for MariaDB)                                                                                                                                                                    | `postgresql`     |
| `externalDatabase.host`                                    | Database host                                                                                                                                                                                                                   | `""`             |
| `externalDatabase.port`                                    | Database port. Empty means 5432 for PostgreSQL and 3306 for MySQL                                                                                                                                                               | `""`             |
| `externalDatabase.user`                                    | Database user                                                                                                                                                                                                                   | `pdns`           |
| `externalDatabase.database`                                | Database name                                                                                                                                                                                                                   | `pdns`           |
| `externalDatabase.password`                                | Database password                                                                                                                                                                                                               | `""`             |
| `externalDatabase.existingSecret`                          | Name of an existing secret with the database password. `externalDatabase.password` is ignored if set                                                                                                                            | `""`             |
| `externalDatabase.existingSecretPasswordKey`               | Key of the existing secret that contains the database password                                                                                                                                                                  | `password`       |
| `databaseClient.postgresql.image.registry`                 | PostgreSQL client image registry                                                                                                                                                                                                | `docker.io`      |
| `databaseClient.postgresql.image.repository`               | PostgreSQL client image repository                                                                                                                                                                                              | `postgres`       |
| `databaseClient.postgresql.image.digest`                   | PostgreSQL client image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                               | `""`             |
| `databaseClient.postgresql.image.pullPolicy`               | PostgreSQL client image pull policy                                                                                                                                                                                             | `IfNotPresent`   |
| `databaseClient.postgresql.image.pullSecrets`              | PostgreSQL client image pull secrets                                                                                                                                                                                            | `[]`             |
| `databaseClient.mysql.image.registry`                      | MySQL client image registry                                                                                                                                                                                                     | `docker.io`      |
| `databaseClient.mysql.image.repository`                    | MySQL client image repository                                                                                                                                                                                                   | `mysql`          |
| `databaseClient.mysql.image.digest`                        | MySQL client image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                    | `""`             |
| `databaseClient.mysql.image.pullPolicy`                    | MySQL client image pull policy                                                                                                                                                                                                  | `IfNotPresent`   |
| `databaseClient.mysql.image.pullSecrets`                   | MySQL client image pull secrets                                                                                                                                                                                                 | `[]`             |
| `dbInit.enabled`                                           | Create the tables and indexes that do not exist yet                                                                                                                                                                             | `true`           |
| `dbInit.createDatabase`                                    | Also create the user and the database, and set the password of the user. This needs the credentials of an administrator                                                                                                         | `false`          |
| `dbInit.adminUser`                                         | Administrator of the database server. Empty means postgres for PostgreSQL and root for MySQL                                                                                                                                    | `""`             |
| `dbInit.adminPassword`                                     | Password of the administrator                                                                                                                                                                                                   | `""`             |
| `dbInit.existingSecret`                                    | Name of an existing secret with the credentials of the administrator. `dbInit.adminPassword` is ignored if set                                                                                                                  | `""`             |
| `dbInit.existingSecretUserKey`                             | Key of the existing secret that contains the name of the administrator. `dbInit.adminUser` is used if empty                                                                                                                     | `""`             |
| `dbInit.existingSecretPasswordKey`                         | Key of the existing secret that contains the password of the administrator                                                                                                                                                      | `password`       |
| `dbInit.timeout`                                           | Time in seconds to wait for the database server                                                                                                                                                                                 | `120`            |
| `dbInit.backoffLimit`                                      | Number of retries of the job                                                                                                                                                                                                    | `6`              |
| `dbInit.nodeSelector`                                      | Node labels for the pod of the job                                                                                                                                                                                              | `{}`             |
| `dbInit.tolerations`                                       | Tolerations for the pod of the job                                                                                                                                                                                              | `[]`             |
| `dbInit.podSecurityContext.enabled`                        | Enable the security context of the pods                                                                                                                                                                                         | `true`           |
| `dbInit.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                              | `Always`         |
| `dbInit.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                                  | `[]`             |
| `dbInit.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                                     | `[]`             |
| `dbInit.podSecurityContext.fsGroup`                        | Set fsGroup of the pods                                                                                                                                                                                                         | `1001`           |
| `dbInit.containerSecurityContext.enabled`                  | Enable the security context of the containers                                                                                                                                                                                   | `true`           |
| `dbInit.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                                | `{}`             |
| `dbInit.containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                                                      | `1001`           |
| `dbInit.containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                                                                     | `1001`           |
| `dbInit.containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                                                                   | `true`           |
| `dbInit.containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                                                     | `false`          |
| `dbInit.containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                                         | `true`           |
| `dbInit.containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                                                       | `false`          |
| `dbInit.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                              | `["ALL"]`        |
| `dbInit.containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                                                                | `RuntimeDefault` |
| `dbInit.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if dbInit.resources is set (dbInit.resources is recommended for production). | `nano`           |
| `dbInit.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                               | `{}`             |

### OAuth2 Proxy parameters

| Name                                                            | Description                                                                                                                                                                                                                               | Value                       |
| --------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------- |
| `oauth2Proxy.enabled`                                           | Add the sidecar and its Service. This needs `webserver.enabled`                                                                                                                                                                           | `false`                     |
| `oauth2Proxy.image.registry`                                    | OAuth2 Proxy image registry                                                                                                                                                                                                               | `quay.io`                   |
| `oauth2Proxy.image.repository`                                  | OAuth2 Proxy image repository                                                                                                                                                                                                             | `oauth2-proxy/oauth2-proxy` |
| `oauth2Proxy.image.digest`                                      | OAuth2 Proxy image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                              | `""`                        |
| `oauth2Proxy.image.pullPolicy`                                  | OAuth2 Proxy image pull policy                                                                                                                                                                                                            | `IfNotPresent`              |
| `oauth2Proxy.image.pullSecrets`                                 | OAuth2 Proxy image pull secrets                                                                                                                                                                                                           | `[]`                        |
| `oauth2Proxy.issuerURL`                                         | Issuer of the tokens, exactly as in their claim `iss`. Required                                                                                                                                                                           | `""`                        |
| `oauth2Proxy.jwksURL`                                           | URL with the public keys of the issuer. Required                                                                                                                                                                                          | `""`                        |
| `oauth2Proxy.clientID`                                          | Client ID, which must be in the claim `aud` of the tokens. Required                                                                                                                                                                       | `""`                        |
| `oauth2Proxy.allowedPaths`                                      | Paths of the API that are available, including everything below them                                                                                                                                                                      | `[]`                        |
| `oauth2Proxy.existingSecret`                                    | Name of an existing secret with the key `cookie-secret`, which has 32 random bytes. Generated if empty                                                                                                                                    | `""`                        |
| `oauth2Proxy.jwksCA.existingConfigmap`                          | Name of an existing ConfigMap with the certificate authority                                                                                                                                                                              | `""`                        |
| `oauth2Proxy.jwksCA.existingSecret`                             | Name of an existing secret with the certificate authority, instead of a ConfigMap                                                                                                                                                         | `""`                        |
| `oauth2Proxy.jwksCA.key`                                        | Key of the ConfigMap or secret that contains the certificate authority                                                                                                                                                                    | `ca.crt`                    |
| `oauth2Proxy.tls.enabled`                                       | Use HTTPS instead of HTTP                                                                                                                                                                                                                 | `false`                     |
| `oauth2Proxy.tls.existingSecret`                                | Name of an existing secret with the keys `tls.crt` and `tls.key`                                                                                                                                                                          | `""`                        |
| `oauth2Proxy.extraArgs`                                         | Additional arguments of OAuth2 Proxy                                                                                                                                                                                                      | `[]`                        |
| `oauth2Proxy.extraEnvVars`                                      | Array with extra environment variables to add to the sidecar                                                                                                                                                                              | `[]`                        |
| `oauth2Proxy.containerPorts.http`                               | Port on which the sidecar listens                                                                                                                                                                                                         | `4180`                      |
| `oauth2Proxy.livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                                                                                      | `true`                      |
| `oauth2Proxy.livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                                                   | `10`                        |
| `oauth2Proxy.livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                                          | `10`                        |
| `oauth2Proxy.livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                                         | `5`                         |
| `oauth2Proxy.livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                                                       | `6`                         |
| `oauth2Proxy.livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                                                       | `1`                         |
| `oauth2Proxy.readinessProbe.enabled`                            | Enable readinessProbe. If it fails, the pod receives no DNS queries either                                                                                                                                                                | `false`                     |
| `oauth2Proxy.readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                                                  | `2`                         |
| `oauth2Proxy.readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                                         | `5`                         |
| `oauth2Proxy.readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                                        | `5`                         |
| `oauth2Proxy.readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                                                      | `3`                         |
| `oauth2Proxy.readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                                                      | `1`                         |
| `oauth2Proxy.customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                                                       | `{}`                        |
| `oauth2Proxy.customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                                                      | `{}`                        |
| `oauth2Proxy.lifecycleHooks`                                    | for the sidecar to automate configuration before or after startup. By default, it waits 5 seconds before it stops, on Kubernetes 1.30 or later                                                                                            | `{}`                        |
| `oauth2Proxy.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if oauth2Proxy.resources is set (oauth2Proxy.resources is recommended for production). | `nano`                      |
| `oauth2Proxy.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                         | `{}`                        |
| `oauth2Proxy.containerSecurityContext.enabled`                  | Enable the security context of the sidecar                                                                                                                                                                                                | `true`                      |
| `oauth2Proxy.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                                          | `{}`                        |
| `oauth2Proxy.containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                                                                | `65532`                     |
| `oauth2Proxy.containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                                                                               | `65532`                     |
| `oauth2Proxy.containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                                                                             | `true`                      |
| `oauth2Proxy.containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                                                               | `false`                     |
| `oauth2Proxy.containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                                                   | `true`                      |
| `oauth2Proxy.containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                                                                 | `false`                     |
| `oauth2Proxy.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                                        | `["ALL"]`                   |
| `oauth2Proxy.containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                                                                          | `RuntimeDefault`            |
| `oauth2Proxy.service.ports.http`                                | Port of the Service for the sidecar, which is only available inside the cluster                                                                                                                                                           | `4180`                      |
| `oauth2Proxy.service.annotations`                               | Annotations for the Service of the sidecar                                                                                                                                                                                                | `{}`                        |

### PowerDNS Auth deployment parameters

| Name                                                | Description                                                                                                                                                                                                       | Value            |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `replicaCount`                                      | Number of replicas to deploy                                                                                                                                                                                      | `2`              |
| `containerPorts.dns`                                | Port for DNS                                                                                                                                                                                                      | `5353`           |
| `containerPorts.http`                               | Port for the web server                                                                                                                                                                                           | `8081`           |
| `extraContainerPorts`                               | Optionally specify extra list of additional ports for the container                                                                                                                                               | `[]`             |
| `livenessProbe.enabled`                             | Enable livenessProbe                                                                                                                                                                                              | `true`           |
| `livenessProbe.initialDelaySeconds`                 | Initial delay seconds for livenessProbe                                                                                                                                                                           | `10`             |
| `livenessProbe.periodSeconds`                       | Period seconds for livenessProbe                                                                                                                                                                                  | `10`             |
| `livenessProbe.timeoutSeconds`                      | Timeout seconds for livenessProbe                                                                                                                                                                                 | `5`              |
| `livenessProbe.failureThreshold`                    | Failure threshold for livenessProbe                                                                                                                                                                               | `6`              |
| `livenessProbe.successThreshold`                    | Success threshold for livenessProbe                                                                                                                                                                               | `1`              |
| `readinessProbe.enabled`                            | Enable readinessProbe                                                                                                                                                                                             | `true`           |
| `readinessProbe.initialDelaySeconds`                | Initial delay seconds for readinessProbe                                                                                                                                                                          | `2`              |
| `readinessProbe.periodSeconds`                      | Period seconds for readinessProbe                                                                                                                                                                                 | `5`              |
| `readinessProbe.timeoutSeconds`                     | Timeout seconds for readinessProbe                                                                                                                                                                                | `5`              |
| `readinessProbe.failureThreshold`                   | Failure threshold for readinessProbe                                                                                                                                                                              | `3`              |
| `readinessProbe.successThreshold`                   | Success threshold for readinessProbe                                                                                                                                                                              | `1`              |
| `startupProbe.enabled`                              | Enable startupProbe                                                                                                                                                                                               | `false`          |
| `startupProbe.initialDelaySeconds`                  | Initial delay seconds for startupProbe                                                                                                                                                                            | `5`              |
| `startupProbe.periodSeconds`                        | Period seconds for startupProbe                                                                                                                                                                                   | `5`              |
| `startupProbe.timeoutSeconds`                       | Timeout seconds for startupProbe                                                                                                                                                                                  | `5`              |
| `startupProbe.failureThreshold`                     | Failure threshold for startupProbe                                                                                                                                                                                | `60`             |
| `startupProbe.successThreshold`                     | Success threshold for startupProbe                                                                                                                                                                                | `1`              |
| `customLivenessProbe`                               | Custom livenessProbe that overrides the default one                                                                                                                                                               | `{}`             |
| `customReadinessProbe`                              | Custom readinessProbe that overrides the default one                                                                                                                                                              | `{}`             |
| `customStartupProbe`                                | Custom startupProbe that overrides the default one                                                                                                                                                                | `{}`             |
| `resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production). | `small`          |
| `resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                 | `{}`             |
| `podSecurityContext.enabled`                        | Enable the security context of the pods                                                                                                                                                                           | `true`           |
| `podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                | `Always`         |
| `podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                    | `[]`             |
| `podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                       | `[]`             |
| `podSecurityContext.fsGroup`                        | Set fsGroup of the pods                                                                                                                                                                                           | `953`            |
| `containerSecurityContext.enabled`                  | Enable the security context of the containers                                                                                                                                                                     | `true`           |
| `containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                  | `{}`             |
| `containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                                        | `953`            |
| `containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                                                       | `953`            |
| `containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                                                     | `true`           |
| `containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                                       | `false`          |
| `containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                           | `true`           |
| `containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                                         | `false`          |
| `containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                | `["ALL"]`        |
| `containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                                                  | `RuntimeDefault` |
| `automountServiceAccountToken`                      | Mount Service Account token in pod                                                                                                                                                                                | `false`          |
| `hostNetwork`                                       | Use the network of the node                                                                                                                                                                                       | `false`          |
| `hostAliases`                                       | Deployment pod host aliases                                                                                                                                                                                       | `[]`             |
| `podLabels`                                         | Extra labels for the pods                                                                                                                                                                                         | `{}`             |
| `podAnnotations`                                    | Annotations for the pods                                                                                                                                                                                          | `{}`             |
| `podAffinityPreset`                                 | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                               | `""`             |
| `podAntiAffinityPreset`                             | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                          | `soft`           |
| `nodeAffinityPreset.type`                           | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                         | `""`             |
| `nodeAffinityPreset.key`                            | Node label key to match. Ignored if `affinity` is set                                                                                                                                                             | `""`             |
| `nodeAffinityPreset.values`                         | Node label values to match. Ignored if `affinity` is set                                                                                                                                                          | `[]`             |
| `affinity`                                          | Affinity for pod assignment                                                                                                                                                                                       | `{}`             |
| `nodeSelector`                                      | Node labels for pod assignment                                                                                                                                                                                    | `{}`             |
| `tolerations`                                       | Tolerations for pod assignment                                                                                                                                                                                    | `[]`             |
| `topologySpreadConstraints`                         | Topology Spread Constraints for pod assignment spread across your cluster among failure domains                                                                                                                   | `[]`             |
| `updateStrategy.type`                               | Deployment strategy type.                                                                                                                                                                                         | `RollingUpdate`  |
| `revisionHistoryLimit`                              | Number of old ReplicaSets to keep                                                                                                                                                                                 | `10`             |
| `priorityClassName`                                 | Pod priority class name                                                                                                                                                                                           | `""`             |
| `runtimeClassName`                                  | Name of the runtime class to be used by the pods                                                                                                                                                                  | `""`             |
| `schedulerName`                                     | Name of the k8s scheduler (other than default) for the pods                                                                                                                                                       | `""`             |
| `terminationGracePeriodSeconds`                     | Seconds the pods need to terminate gracefully                                                                                                                                                                     | `""`             |
| `dnsPolicy`                                         | DNS policy of the pods                                                                                                                                                                                            | `""`             |
| `dnsConfig`                                         | DNS configuration of the pods                                                                                                                                                                                     | `{}`             |
| `lifecycleHooks`                                    | for the container to automate configuration before or after startup. By default, the container waits 5 seconds before it stops                                                                                    | `{}`             |
| `extraVolumes`                                      | Optionally specify extra list of additional volumes for the pods                                                                                                                                                  | `[]`             |
| `extraVolumeMounts`                                 | Optionally specify extra list of additional volumeMounts for the container                                                                                                                                        | `[]`             |
| `sidecars`                                          | Add additional sidecar containers to the pods                                                                                                                                                                     | `[]`             |
| `initContainers`                                    | Add additional init containers to the pods.                                                                                                                                                                       | `[]`             |
| `pdb.create`                                        | Enable/disable a Pod Disruption Budget creation                                                                                                                                                                   | `true`           |
| `pdb.minAvailable`                                  | Minimum number/percentage of pods that should remain scheduled                                                                                                                                                    | `""`             |
| `pdb.maxUnavailable`                                | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `pdb.minAvailable` and `pdb.maxUnavailable` are empty                                                                     | `""`             |
| `autoscaling.vpa.enabled`                           | Enable VPA                                                                                                                                                                                                        | `false`          |
| `autoscaling.vpa.annotations`                       | Annotations for VPA resource                                                                                                                                                                                      | `{}`             |
| `autoscaling.vpa.controlledResources`               | VPA List of resources that the vertical pod autoscaler can control. Defaults to cpu and memory                                                                                                                    | `[]`             |
| `autoscaling.vpa.maxAllowed`                        | VPA Max allowed resources for the pod                                                                                                                                                                             | `{}`             |
| `autoscaling.vpa.minAllowed`                        | VPA Min allowed resources for the pod                                                                                                                                                                             | `{}`             |
| `autoscaling.vpa.updatePolicy.updateMode`           | Autoscaling update policy                                                                                                                                                                                         | `Auto`           |
| `autoscaling.hpa.enabled`                           | Enable HPA                                                                                                                                                                                                        | `false`          |
| `autoscaling.hpa.minReplicas`                       | Minimum number of replicas                                                                                                                                                                                        | `2`              |
| `autoscaling.hpa.maxReplicas`                       | Maximum number of replicas                                                                                                                                                                                        | `5`              |
| `autoscaling.hpa.targetCPU`                         | Target CPU utilization percentage                                                                                                                                                                                 | `75`             |
| `autoscaling.hpa.targetMemory`                      | Target Memory utilization percentage                                                                                                                                                                              | `""`             |
| `autoscaling.hpa.behavior`                          | Scaling behavior                                                                                                                                                                                                  | `{}`             |

### Traffic Exposure parameters

| Name                                    | Description                                                                                                                                   | Value                    |
| --------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------ |
| `service.type`                          | Service type                                                                                                                                  | `ClusterIP`              |
| `service.ports.dns`                     | Port for DNS, over UDP and TCP                                                                                                                | `53`                     |
| `service.nodePorts`                     | Specify the nodePort(s) value(s) for the LoadBalancer and NodePort service types.                                                             | `{}`                     |
| `service.ipFamilyPolicy`                | IP family policy: SingleStack, PreferDualStack or RequireDualStack                                                                            | `""`                     |
| `service.clusterIP`                     | PowerDNS Auth service Cluster IP                                                                                                              | `""`                     |
| `service.loadBalancerIP`                | LoadBalancer service IP address                                                                                                               | `""`                     |
| `service.loadBalancerSourceRanges`      | PowerDNS Auth service Load Balancer sources                                                                                                   | `[]`                     |
| `service.loadBalancerClass`             | service Load Balancer class if service type is `LoadBalancer` (optional, cloud specific)                                                      | `""`                     |
| `service.extraPorts`                    | Extra ports to expose (normally used with the `sidecar` value)                                                                                | `[]`                     |
| `service.sessionAffinity`               | Session Affinity for Kubernetes service, can be "None" or "ClientIP"                                                                          | `None`                   |
| `service.sessionAffinityConfig`         | Additional settings for the sessionAffinity                                                                                                   | `{}`                     |
| `service.labels`                        | Extra labels for the Service, for example for the address pools of Cilium or MetalLB                                                          | `{}`                     |
| `service.annotations`                   | Service annotations                                                                                                                           | `{}`                     |
| `service.externalTrafficPolicy`         | Local keeps the addresses of the clients, which zone transfers, DNS updates and answers by location need                                      | `Local`                  |
| `ingress.enabled`                       | Set to true to enable ingress record generation                                                                                               | `false`                  |
| `ingress.selfSigned`                    | Create a TLS secret for this ingress record using self-signed certificates generated by Helm                                                  | `false`                  |
| `ingress.pathType`                      | Ingress path type                                                                                                                             | `ImplementationSpecific` |
| `ingress.hostname`                      | Default host for the ingress resource                                                                                                         | `powerdns-auth.local`    |
| `ingress.path`                          | The path of the web server and the API. You may need to set this to '/*' in order to use this                                                 | `/`                      |
| `ingress.annotations`                   | Additional annotations for the Ingress resource. To enable certificate autogeneration, place here your cert-manager annotations.              | `{}`                     |
| `ingress.ingressClassName`              | Set the ingressClassName on the ingress record for k8s 1.18+                                                                                  | `""`                     |
| `ingress.tls`                           | Enable TLS for `ingress.hostname`, with the certificate of the secret `<hostname>-tls`                                                        | `false`                  |
| `ingress.extraHosts`                    | The list of additional hostnames to be covered with this ingress record.                                                                      | `[]`                     |
| `ingress.extraPaths`                    | Any additional arbitrary paths that may need to be added to the ingress under the main host.                                                  | `[]`                     |
| `ingress.extraTls`                      | The tls configuration for additional hostnames to be covered with this ingress record.                                                        | `[]`                     |
| `ingress.secrets`                       | If you're providing your own certificates, please use this to add the certificates as secrets                                                 | `[]`                     |
| `ingress.extraRules`                    | The list of additional rules to be added to this ingress record. Evaluated as a template                                                      | `[]`                     |
| `networkPolicy.enabled`                 | Specifies whether a NetworkPolicy should be created                                                                                           | `true`                   |
| `networkPolicy.allowExternal`           | Don't require the label `<fullname>-client: "true"` for connections                                                                           | `true`                   |
| `networkPolicy.allowExternalEgress`     | Allow the pod to access any range of port and all destinations. Otherwise only DNS and the ports of the database and of `oauth2Proxy.jwksURL` | `true`                   |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                                                  | `[]`                     |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy (ignored if allowExternalEgress=true)                                                             | `[]`                     |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                                        | `{}`                     |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                                    | `{}`                     |

### Metrics parameters

| Name                                       | Description                                                                                                                       | Value   |
| ------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------- | ------- |
| `metrics.enabled`                          | Enable the resources for Prometheus. The web server has the metrics at /metrics, with the password                                | `false` |
| `metrics.serviceMonitor.enabled`           | Create ServiceMonitor Resource for scraping metrics using Prometheus Operator                                                     | `false` |
| `metrics.serviceMonitor.namespace`         | Namespace for the ServiceMonitor Resource (defaults to the Release Namespace). The secret with the password must also exist there | `""`    |
| `metrics.serviceMonitor.interval`          | Interval at which metrics should be scraped.                                                                                      | `""`    |
| `metrics.serviceMonitor.scrapeTimeout`     | Timeout after which the scrape is ended                                                                                           | `""`    |
| `metrics.serviceMonitor.labels`            | Additional labels that can be used so ServiceMonitor will be discovered by Prometheus                                             | `{}`    |
| `metrics.serviceMonitor.annotations`       | Annotations for the ServiceMonitor                                                                                                | `{}`    |
| `metrics.serviceMonitor.selector`          | Prometheus instance selector labels                                                                                               | `{}`    |
| `metrics.serviceMonitor.jobLabel`          | The name of the label on the target service to use as the job name in prometheus.                                                 | `""`    |
| `metrics.serviceMonitor.honorLabels`       | honorLabels chooses the metric's labels on collisions with target labels                                                          | `false` |
| `metrics.serviceMonitor.relabelings`       | RelabelConfigs to apply to samples before scraping                                                                                | `[]`    |
| `metrics.serviceMonitor.metricRelabelings` | MetricRelabelConfigs to apply to samples before ingestion                                                                         | `[]`    |
| `metrics.prometheusRule.enabled`           | Create a PrometheusRule for Prometheus Operator                                                                                   | `false` |
| `metrics.prometheusRule.namespace`         | Namespace for the PrometheusRule Resource (defaults to the Release Namespace)                                                     | `""`    |
| `metrics.prometheusRule.labels`            | Additional labels that can be used so PrometheusRule will be discovered by Prometheus                                             | `{}`    |
| `metrics.prometheusRule.rules`             | PrometheusRule rules to configure                                                                                                 | `[]`    |

### Other parameters

| Name                                          | Description                                                            | Value   |
| --------------------------------------------- | ---------------------------------------------------------------------- | ------- |
| `serviceAccount.create`                       | Enable creation of ServiceAccount                                      | `true`  |
| `serviceAccount.name`                         | The name of the ServiceAccount to use.                                 | `""`    |
| `serviceAccount.annotations`                  | Additional custom annotations for the ServiceAccount                   | `{}`    |
| `serviceAccount.automountServiceAccountToken` | Allows auto mount of ServiceAccountToken on the serviceAccount created | `false` |

## Upgrading

### To 2.0.0

所有参数都改了名，要重新写 values。Service 名和 Pod 标签不变，数据库可以继续使用，所以能直接升级。升级前请备份数据库。

从 0.0.5 升级时，分两步：

1. 用新的 values 升级，加上 `--server-side=true`（Helm 4），并临时关闭网络策略：

   ```console
   helm upgrade dns oci://REGISTRY_NAME/REPOSITORY_NAME/powerdns-auth --server-side=true --reset-values -f values.yaml --set networkPolicy.enabled=false
   ```

2. 所有 Pod 更新完以后，去掉 `networkPolicy.enabled=false`，再升级一次。

原因：

- **网络策略**：容器端口从 53 改成 5353。新的策略只放行 5353，会挡住还没更新的 Pod，DNS 会中断几十秒。
- **`--server-side=true`**：UDP 和 TCP 的端口号相同，默认的合并方式会丢掉端口 `dns-tcp`，TCP 查询就会失败。用 Flux 时，这一次在 HelmRelease 里设置 `upgrade.force: true` 和 `upgrade.serverSideApply: disabled`，升级后去掉。

| 旧参数 | 新参数 |
| --- | --- |
| `database.postgresql.*`、`database.mysql.*` | `externalDatabase.*` |
| `database.existingSecret`（管理员账号） | `dbInit.createDatabase` 和 `dbInit.existingSecret*` |
| `dbSync.*` | 合并到 `dbInit` |
| `dbInit.*.image` | `databaseClient.*.image` |
| `config.luaRecords`、`geoip`、`geoipVolume`、`geoipZones` | `luaRecords`、`geoip` |
| `config` 的其他部分 | 单独的参数，或 `extraConfiguration` |
| `ingress.className` | `ingress.ingressClassName` |

另外要注意：

- **API 不再和 DNS 共用一个 Service**，改在 `<fullname>-webserver` 上，客户端要改地址。
- **网页和指标现在需要密码。**
- 要保留原来的 API 密钥，请设置 `webserver.apiKey` 或 `existingSecret`。
- PowerDNS 从 5.0 升到 5.1。其他变化见[官方升级说明](https://doc.powerdns.com/authoritative/upgrading.html)。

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
