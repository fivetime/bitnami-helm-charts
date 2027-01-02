# 本 fork 的说明

本仓库 fork 自 [bitnami/charts](https://github.com/bitnami/charts)，在官方 chart 之外增加了自己的 chart。这里列出哪些是我们添加的，方便维护和同步上游。

chart 发布在 <https://fivetime.github.io/bitnami-helm-charts>：

```console
helm repo add fivetime https://fivetime.github.io/bitnami-helm-charts
helm repo update
```

## 我们添加的 chart

共 23 个，上游都没有。版本以各目录的 `Chart.yaml` 为准，用法见各自的 README。

### OpenStack 与容器网络

| Chart | 说明 |
| --- | --- |
| [kubetron](bitnami/kubetron) | 对接 OpenStack Neutron，让 Pod 和 KubeVirt 虚拟机在 OVN 租户网络上拥有固定的 MAC 和 IP |
| [ovn-chassis](bitnami/ovn-chassis) | 把 Kubernetes 节点变成 OVN chassis，加入已有的外部 OVN 控制面 |
| [ovn-ovsdb-relay](bitnami/ovn-ovsdb-relay) | 在已有的 OVN 北向或南向数据库前部署 OVSDB relay，分担集群 leader 的压力 |
| [ovs-cni](bitnami/ovs-cni) | 把 Pod 或虚拟机的网卡接到节点的 Open vSwitch 网桥 |
| [userspace-cni](bitnami/userspace-cni) | 为 DPDK 应用提供 OVS-DPDK 或 VPP 的用户态网络接口（memif、vhost-user） |

### DNS

| Chart | 说明 |
| --- | --- |
| [powerdns-auth](bitnami/powerdns-auth) | PowerDNS 权威 DNS 服务器 |
| [powerdns-recursor](bitnami/powerdns-recursor) | PowerDNS 递归解析器，支持 DNSSEC 验证、RPZ 和 Lua 脚本 |
| [powerdns-dnsdist](bitnami/powerdns-dnsdist) | DNS 负载均衡器，支持 DoH、DoT、DoQ |
| [powerdns-admin](bitnami/powerdns-admin) | PowerDNS 的 Web 管理界面 |

### 代理与缓存

| Chart | 说明 |
| --- | --- |
| [trafficserver](bitnami/trafficserver) | Apache Traffic Server，HTTP 代理和缓存 |
| [ats-mirrors](bitnami/ats-mirrors) | 基于 Traffic Server 的系统软件包镜像站，按需回源，不做全量同步 |
| [ats-tproxy](bitnami/ats-tproxy) | 基于 Traffic Server 的透明 HTTPS 缓存，靠分离式 DNS 和私有 CA 接管指定域名，客户端不用改下载地址 |
| [envoy](bitnami/envoy) | 只含 Envoy 数据面，动态配置由外部 xDS 控制面下发（不是 Envoy Gateway） |

### 存储

| Chart | 说明 |
| --- | --- |
| [ceph-consumer](bitnami/ceph-consumer) | 让 Kubernetes 集群使用外部的 Rook-Ceph 存储，自动同步 Mon 地址、CSI 凭据和 StorageClass |
| [ceph-mon](bitnami/ceph-mon) | 地址固定的外部 Ceph Mon（每个实例一个 LoadBalancer VIP），可与 Rook 管理的集群共存 |
| [juicefs-csi-driver](bitnami/juicefs-csi-driver) | 在 Kubernetes 中创建和挂载 JuiceFS 卷 |
| [juicefs-operator](bitnami/juicefs-operator) | 用自定义资源管理 JuiceFS 的缓存组、预热和同步任务 |
| [juicefs-s3-gateway](bitnami/juicefs-s3-gateway) | 通过 S3 兼容接口访问 JuiceFS 卷，使用 TiKV 元数据引擎和 Ceph RADOS 对象存储 |
| [daemonclaim](bitnami/daemonclaim) | 让 DaemonSet 也能像 StatefulSet 一样，为每个节点提供独立的 PVC |

### 数据库、中间件与其他

| Chart | 说明 |
| --- | --- |
| [citus](bitnami/citus) | 分布式 PostgreSQL，由一个 coordinator 和多个 worker 组成 |
| [nacos](bitnami/nacos) | 服务发现、配置管理和服务管理平台 |
| [geoip-database](bitnami/geoip-database) | 自动更新 GeoLite2/GeoIP2 数据库，通过 RWX PVC 共享给其他应用 |
| [dockerd](bitnami/dockerd) | 以 DaemonSet 向选定节点提供 Docker 守护进程，直接使用节点上已有的 containerd |

## 改过的官方 chart

以下 chart 来自上游，但含有我们的改动，同步上游时要注意冲突：

| Chart | 改动 |
| --- | --- |
| [airflow](bitnami/airflow) | 网页组件默认只运行 1 个进程，放宽 worker 的就绪检查，避免默认规格下不能就绪 |
| [apisix](bitnami/apisix) | 自带的 etcd 默认需要登录，并且只接受同一个 release 的 APISIX 访问 |
| [chainloop](bitnami/chainloop) | 默认改为标准模式，开发模式的 Vault 和 Dex 以及自带的 PostgreSQL 限制访问来源 |
| [clickhouse](bitnami/clickhouse) | 自带的 Keeper 和副本同步端口默认需要密码，并且只接受同一个 release 的 Pod 访问 |
| [dremio](bitnami/dremio) | 自带的 ZooKeeper 默认需要登录，并且只接受同一个 release 的 Dremio 访问，修复协调节点重启失败和安装后可能无法登录，MinIO 的数据桶默认不公开 |
| [ejbca](bitnami/ejbca) | 默认打开启动探针，避免首次初始化被中断 |
| [elasticsearch](bitnami/elasticsearch) | 默认只接受同一个 release 和带指定标签的 Pod 访问，启用启动探针，避免启动慢时被反复重启，自动生成的节点证书有效期改为 10 年 |
| [envoy-gateway](bitnami/envoy-gateway) | 修正控制器与证书任务写反的 ServiceAccount，补齐 `list` 权限，服务名固定为 `envoy-gateway` |
| [etcd](bitnami/etcd) | 改用自行维护的 etcd 镜像（etcd 本身和 `volumePermissions`） |
| [grafana-loki](bitnami/grafana-loki) | 内部端口和缓存默认只接受同一个 release 和带指定标签的 Pod 访问，网关默认需要登录 |
| [grafana-mimir](bitnami/grafana-mimir) | 内部端口和缓存默认只接受同一个 release 的 Pod 访问，网关默认需要登录并修复了密码校验，MinIO 的数据桶默认不公开 |
| [grafana-tempo](bitnami/grafana-tempo) | 查询接口、内部端口和缓存默认只接受同一个 release 的 Pod 访问 |
| [harbor](bitnami/harbor) | 自带的 Redis、任务服务和 Trivy 默认只接受同一个 release 的 Harbor 访问，修复升级时卡住 |
| [jaeger](bitnami/jaeger) | 查询界面默认只接受同一个 release 和带指定标签的 Pod 访问，修正它的 NetworkPolicy，停用自带 Cassandra 的默认账号并限制来源 |
| [janusgraph](bitnami/janusgraph) | Gremlin 端口默认需要密码，并且只接受同一个 release 和带指定标签的 Pod 访问，停用自带 Cassandra 的默认账号并限制来源 |
| [kibana](bitnami/kibana) | 修复 NetworkPolicy 因为标签不一致而不生效 |
| [kong](bitnami/kong) | 管理接口默认只能在 Pod 内访问，停用自带 Cassandra 的默认账号并限制来源 |
| [kube-arangodb](bitnami/kube-arangodb) | 补上 `ArangoPlatformService` 的 CRD 和权限，提醒设置数据库的 root 密码 |
| [mastodon](bitnami/mastodon) | 随机生成密码和密钥，升级时保留加密密钥，账号导出包不再公开，修复升级失败，自带的 Elasticsearch 默认需要登录、限制访问来源并启用启动探针 |
| [matomo](bitnami/matomo) | 定时任务默认与 Matomo 排在同一节点 |
| [milvus](bitnami/milvus) | 默认启用登录，修复默认安装不能建集合和写入后崩溃，内部节点、指标端口、管理界面和自带的 etcd 默认限制访问来源，MinIO 的数据桶默认不公开 |
| [mlflow](bitnami/mlflow) | 修复开启登录或 TLS 后不能用的问题，MinIO 的数据桶默认不公开，更新时先停旧的 Pod |
| [multus-cni](bitnami/multus-cni) | 改用官方镜像，增加 thick 模式、监控指标和相关 CRD，支持自定义 CNI 目录 |
| [oauth2-proxy](bitnami/oauth2-proxy) | 会话密钥默认随机生成，不再使用公开的固定值，没有客户端凭据时拒绝安装 |
| [opensearch](bitnami/opensearch) | 默认只接受同一个 release 和带指定标签的 Pod 访问，启用启动探针，避免启动慢时被反复重启 |
| [pytorch](bitnami/pytorch) | 存活和就绪探针不再导入 torch |
| [rabbitmq-cluster-operator](bitnami/rabbitmq-cluster-operator) | 改用 RabbitMQ 官方镜像，CRD 与官方版本一致（以前以 `rabbitmq-operator` 的名字发布） |
| [redis](bitnami/redis) | 默认使用官方 Redis 镜像和 redis_exporter，启动脚本不依赖 Bitnami 镜像里的脚本和 `openssl` |
| [redis-cluster](bitnami/redis-cluster) | 集群总线只接受同一个 release 的节点访问 |
| [seaweedfs](bitnami/seaweedfs) | filer、master、volume 默认只接受同一个 release 和带指定标签的 Pod 访问 |
| [solr](bitnami/solr) | 去掉 Solr 自带的公开密码账号，启动前就启用登录，自带的 ZooKeeper 默认需要密码并限制访问来源 |
| [sonarqube](bitnami/sonarqube) | 修复默认密码无效，升级时保留密码，延长首次启动的等待时间 |
| [spark](bitnami/spark) | 默认只接受同一个 release 和带指定标签的 Pod 访问 |
| [valkey-cluster](bitnami/valkey-cluster) | 集群总线只接受同一个 release 的节点访问 |
| [vault](bitnami/vault) | 改用 HashiCorp 官方镜像，增加 TLS、Raft 集群自动加入和 S3 备份，修复 Prometheus 监控 |
| [victoriametrics](bitnami/victoriametrics) | vmauth 默认要求登录，其他组件默认只接受同一个 release 的访问，修正 vmalert 的地址 |
| [whereabouts](bitnami/whereabouts) | 改用官方镜像，增加定时回收地址的 Deployment、token 监视进程和 Fast IPAM 的 CRD |
| [zipkin](bitnami/zipkin) | 默认只接受带指定标签的 Pod 访问，停用自带 Cassandra 的默认账号并限制来源 |

## 重新核对清单

```console
git remote add upstream https://github.com/bitnami/charts.git   # 只需执行一次
git fetch upstream main

export LC_ALL=C
# 我们添加的 chart
comm -23 <(git ls-tree -d --name-only HEAD bitnami/ | sort) \
         <(git ls-tree -d --name-only upstream/main bitnami/ | sort)
# 相对上游改过的文件
git diff --name-only "$(git merge-base HEAD upstream/main)" HEAD -- bitnami
```

上游以后删除的官方 chart 也会出现在第一条命令的结果里，需要人工排除。
