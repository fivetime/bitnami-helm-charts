<!--- app-name: DNSdist -->

# DNSdist packaged by Broadcom

DNSdist 是 PowerDNS 的 DNS 负载均衡器。它把查询分发给后面的 DNS 服务器，提供缓存、限速和域名拦截，并支持 DNS over TLS、HTTPS、QUIC、HTTP/3 和 DNSCrypt。

[Overview of DNSdist](https://www.dnsdist.org/)

## TL;DR

```console
helm install dnsdist oci://REGISTRY_NAME/REPOSITORY_NAME/powerdns-dnsdist \
  --set pools[0].name=recursor \
  --set pools[0].servers[0].address=powerdns-recursor
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

这个 chart 部署 DNSdist，使用 PowerDNS 官方镜像。它不包含 DNS 服务器，需要另外准备，例如 PowerDNS Recursor。

## Prerequisites

- Kubernetes 1.23+；`LoadBalancer` 同时使用 UDP 和 TCP 端口时需要 1.26+
- Helm 3.8.0+
- 至少一台 DNS 服务器

## Installing the Chart

1. 写 `values.yaml`：

   ```yaml
   pools:
     - name: recursor
       servers:
         - address: powerdns-recursor
   acl:
     allowedNetworks:
       - 10.0.0.0/8
   ```

2. 安装：

   ```console
   helm install dnsdist oci://REGISTRY_NAME/REPOSITORY_NAME/powerdns-dnsdist --values values.yaml
   ```

3. 从集群里的 Pod 测试：

   ```console
   dig @dnsdist-powerdns-dnsdist example.com
   ```

没有回应时，先检查客户端地址是否在 `acl.allowedNetworks` 里。**不在名单里的查询会被直接忽略，不返回错误。** 有些集群的 Pod 不使用私有地址，要把 Pod 网段加进去。

## Uninstalling the Chart

```console
helm uninstall dnsdist
```

## Configuration and installation details

### Resource requests and limits

默认的 `resourcesPreset: small` 适合少量流量，生产环境请设置 `resources`。内存主要取决于缓存条数 `cache.maxEntries`，每个池各有一份缓存。

### Server pools

一个池是一组 DNS 服务器：

```yaml
pools:
  - name: recursor
    policy: firstAvailable
    serverOptions:
      checkInterval: 5
    servers:
      - address: powerdns-recursor
        order: 1
      - address: 192.0.2.53
        order: 2
```

- **`address`**：IP 地址或名字。名字每 `resolveInterval` 秒重新解析一次，地址变化后自动更新，不用重启。Headless Service 的每个 Pod 都会成为一台服务器。
- **`port`**：默认 53。
- **其他参数**：原样传给 [newServer()](https://www.dnsdist.org/reference/config.html#newServer)。写在 `serverOptions` 里则对整个池生效。
- **`policy`**：负载均衡方式，默认 `leastOutstanding`。上面的例子用 `firstAvailable`，第一台故障时才用第二台。

刚启动时，日志里可能有一条 `No downstream servers defined`。这时名字还没有解析完，之后没有再出现就是正常的。

### Routing

没有匹配规则的查询发给 `defaultPool`，默认是第一个池：

```yaml
routingRules:
  - name: internal
    type: suffix
    values: ["corp.example.com", "10.in-addr.arpa"]
    pool: auth
  - name: office
    type: netmask
    values: ["10.20.0.0/16"]
    pool: office
```

| `type` | 匹配 |
| --- | --- |
| `suffix` | 域名和它下面的所有名字 |
| `qname` | 完全相同的名字 |
| `qtype` | 查询类型，例如 `MX` |
| `netmask` | 客户端地址 |

查询依次经过：访问控制、`dropChaosQueries` 和 `dropAnyQueries`、限速、拦截名单、`extraConfiguration`、`routingRules`、默认池。

### Access from outside the cluster

```yaml
service:
  type: LoadBalancer
acl:
  allowedNetworks:
    - 203.0.113.0/24
```

- **不要对所有地址开放递归服务器**，否则会被用来攻击别人。
- `service.externalTrafficPolicy` 默认是 `Local`，用来保留客户端地址。改成 `Cluster` 后，访问控制和限速看到的可能是节点地址。

### Rate limits

```yaml
rateLimit:
  enabled: true
  delayQPS: 100
  dropQPS: 500
```

按客户端地址计算，每个副本单独计数。如果客户端是另一台 DNS 服务器，例如 CoreDNS，它转发的所有查询算作一个客户端，限值要相应调高。

### Blocklist

```yaml
blocklist:
  enabled: true
  action: NXDomain
  domains:
    - ads.example.com
```

域名和它下面的所有名字都会被拦截。名单较长时，放进 ConfigMap 的 `blocklist.txt`，每行一个域名，再设置 `blocklist.existingConfigmap`。ConfigMap 最大 1 MiB，修改后要重启 Pod。

### Encrypted DNS

先准备证书，可以用 cert-manager 创建：

```yaml
tls:
  existingSecret: dns-example-com-tls
listeners:
  dot:
    enabled: true
  doh:
    enabled: true
  doq:
    enabled: true
  doh3:
    enabled: true
```

证书每 `tls.reloadInterval` 秒重新读取一次，更新后不用重启。

DNS over HTTPS 只支持 HTTP/2，而许多 Ingress 控制器用 HTTP/1.1 连接后端，所以这个 chart 没有 Ingress。请直接使用 `LoadBalancer`。如果前面的代理支持明文 HTTP/2（h2c），可以由它处理证书：

```yaml
listeners:
  doh:
    enabled: true
    plainText: true
    trustForwardedFor: true
```

启用 `trustForwardedFor` 后，客户端可以用请求头伪造地址。只有所有请求都经过会改写 `X-Forwarded-For` 的代理时才能启用。

### DNSCrypt

1. 生成密钥和一年有效的证书：

   ```console
   kubectl run dnscrypt-keys --image=docker.io/powerdns/dnsdist-21:2.1.4 --command -- sleep 600
   kubectl wait --for=condition=ready pod/dnscrypt-keys
   kubectl exec -i dnscrypt-keys -- sh -c 'mkdir /tmp/keys && cd /tmp/keys && cat > /tmp/keys.lua && dnsdist --check-config --config=/tmp/keys.lua' <<'EOF'
   generateDNSCryptProviderKeys("providerPublic.key", "providerPrivate.key")
   generateDNSCryptCertificate("providerPrivate.key", "resolver.cert", "resolver.key", 1, os.time(), os.time() + 365 * 86400)
   EOF
   kubectl cp dnscrypt-keys:/tmp/keys keys
   kubectl delete pod dnscrypt-keys
   ```

2. 创建 Secret：

   ```console
   kubectl create secret generic dnscrypt --from-file=keys/resolver.cert --from-file=keys/resolver.key
   ```

3. 启用：

   ```yaml
   listeners:
     dnscrypt:
       enabled: true
       providerName: 2.dnscrypt-cert.example.com
       existingSecret: dnscrypt
   ```

客户端需要的公钥用 `xxd -p -c 32 keys/providerPublic.key` 查看。

`providerPrivate.key` 要另外妥善保存。证书到期前，用它生成新证书：只执行 `generateDNSCryptCertificate`，并把序号 `1` 加一。更新 Secret 后会自动读取。

### Passwords

网页密码、API 密钥和控制台密钥自动生成，升级时保持不变。也可以自己准备 Secret：

```console
kubectl create secret generic dnsdist-passwords \
  --from-literal=webserver-username=admin \
  --from-literal=webserver-password="$(openssl rand -hex 16)" \
  --from-literal=webserver-api-key="$(openssl rand -hex 16)" \
  --from-literal=console-key="$(openssl rand -base64 32)"
```

```yaml
existingSecret: dnsdist-passwords
```

### Console and web server

查看服务器状态和规则：

```console
kubectl exec deploy/dnsdist-powerdns-dnsdist -- dnsdist --client --execute 'showServers()'
kubectl exec deploy/dnsdist-powerdns-dnsdist -- dnsdist --client --execute 'showRules()'
```

统计网页、API 和指标在单独的 Service `<fullname>-webserver` 上，只能从集群内访问。

### Metrics

```yaml
metrics:
  enabled: true
  serviceMonitor:
    enabled: true
```

ServiceMonitor 需要 Prometheus Operator，它会自动使用 Secret 里的用户名和密码。使用 `existingSecret` 时，里面必须有 `webserver-username`，否则 Prometheus Operator 会拒绝这个 ServiceMonitor。DNSdist 本身不检查用户名。

### Additional configuration

其他设置用 [Lua](https://www.dnsdist.org/reference/) 写：

```yaml
extraConfiguration: |
  addAction("test.example.com", SpoofAction("192.0.2.1"))
```

要自己写全部配置，把它放进 ConfigMap 的 `dnsdist.conf`，再设置 `existingConfigmap`。端口、证书路径和环境变量要和 chart 一致，可以先用 `helm template` 查看生成的配置。

### Network policy

默认允许所有连接。设置 `networkPolicy.allowExternalEgress=false` 后，只能访问 DNS 端口和 `pools` 里的端口。

网络策略可能按 Pod 的端口判断。如果 DNS 服务器的 Service 端口是 53，而 Pod 监听其他端口，要加上 Pod 的端口：

```yaml
networkPolicy:
  allowExternalEgress: false
  extraEgress:
    - ports:
        - port: 5353
          protocol: UDP
        - port: 5353
          protocol: TCP
```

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

| Name                     | Description                                                                                      | Value           |
| ------------------------ | ------------------------------------------------------------------------------------------------ | --------------- |
| `nameOverride`           | String to partially override powerdns-dnsdist.fullname template (will maintain the release name) | `""`            |
| `fullnameOverride`       | String to fully override powerdns-dnsdist.fullname template                                      | `""`            |
| `namespaceOverride`      | String to fully override common.names.namespace                                                  | `""`            |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                             | `""`            |
| `clusterDomain`          | Kubernetes Cluster Domain                                                                        | `cluster.local` |
| `extraDeploy`            | Extra objects to deploy (value evaluated as a template)                                          | `[]`            |
| `commonLabels`           | Add labels to all the deployed resources                                                         | `{}`            |
| `commonAnnotations`      | Add annotations to all the deployed resources                                                    | `{}`            |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden)          | `false`         |
| `diagnosticMode.command` | Command to override all containers in the deployment                                             | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers in the deployment                                                | `["infinity"]`  |

### DNSdist parameters

| Name                                | Description                                                                                                                                                                                                                          | Value                                                                                                                             |
| ----------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------- |
| `image.registry`                    | DNSdist image registry                                                                                                                                                                                                               | `docker.io`                                                                                                                       |
| `image.repository`                  | DNSdist image repository                                                                                                                                                                                                             | `powerdns/dnsdist-21`                                                                                                             |
| `image.digest`                      | DNSdist image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                                                              | `""`                                                                                                                              |
| `image.pullPolicy`                  | DNSdist image pull policy                                                                                                                                                                                                            | `IfNotPresent`                                                                                                                    |
| `image.pullSecrets`                 | DNSdist image pull secrets                                                                                                                                                                                                           | `[]`                                                                                                                              |
| `pools`                             | Pools of DNS servers. Required                                                                                                                                                                                                       | `[]`                                                                                                                              |
| `defaultPool`                       | Pool for the queries that no routing rule matches. Defaults to the first pool                                                                                                                                                        | `""`                                                                                                                              |
| `resolveInterval`                   | Time in seconds after which the names of the servers are resolved again                                                                                                                                                              | `30`                                                                                                                              |
| `servFailWhenNoServer`              | Answer with SERVFAIL if no server of the pool is available. Otherwise the query is dropped                                                                                                                                           | `true`                                                                                                                            |
| `routingRules`                      | Rules that send queries to a pool. The first one that matches is used                                                                                                                                                                | `[]`                                                                                                                              |
| `acl.allowedNetworks`               | Networks that can send queries. All others are ignored                                                                                                                                                                               | `["10.0.0.0/8","100.64.0.0/10","127.0.0.0/8","169.254.0.0/16","172.16.0.0/12","192.168.0.0/16","::1/128","fc00::/7","fe80::/10"]` |
| `acl.blockedNetworks`               | Exceptions to `acl.allowedNetworks`                                                                                                                                                                                                  | `[]`                                                                                                                              |
| `dropChaosQueries`                  | Drop queries of the class CHAOS, e.g. for the version of the server                                                                                                                                                                  | `true`                                                                                                                            |
| `dropAnyQueries`                    | Drop queries of the type ANY                                                                                                                                                                                                         | `false`                                                                                                                           |
| `rateLimit.enabled`                 | Enable the limits. DNS servers and proxies that forward the queries of many clients count as one client                                                                                                                              | `false`                                                                                                                           |
| `rateLimit.delayQPS`                | Queries per second above which the answers over UDP are delayed. Disabled if 0                                                                                                                                                       | `100`                                                                                                                             |
| `rateLimit.delayMilliseconds`       | Delay in milliseconds                                                                                                                                                                                                                | `100`                                                                                                                             |
| `rateLimit.dropQPS`                 | Queries per second above which queries are dropped. Disabled if 0                                                                                                                                                                    | `500`                                                                                                                             |
| `rateLimit.ipv4PrefixLength`        | Prefix length of the IPv4 networks that count as one client                                                                                                                                                                          | `32`                                                                                                                              |
| `rateLimit.ipv6PrefixLength`        | Prefix length of the IPv6 networks that count as one client                                                                                                                                                                          | `64`                                                                                                                              |
| `blocklist.enabled`                 | Enable the list                                                                                                                                                                                                                      | `false`                                                                                                                           |
| `blocklist.action`                  | Reaction to a query: NXDomain, NoData, Refused, ServFail or Drop                                                                                                                                                                     | `NXDomain`                                                                                                                        |
| `blocklist.domains`                 | Domains to block                                                                                                                                                                                                                     | `[]`                                                                                                                              |
| `blocklist.existingConfigmap`       | Name of an existing ConfigMap with the key `blocklist.txt`, one domain per line. `blocklist.domains` is ignored if set                                                                                                               | `""`                                                                                                                              |
| `cache.enabled`                     | Enable the cache                                                                                                                                                                                                                     | `true`                                                                                                                            |
| `cache.maxEntries`                  | Maximum number of entries in the cache of a pool                                                                                                                                                                                     | `100000`                                                                                                                          |
| `cache.maxTTL`                      | Maximum time in seconds to keep an entry                                                                                                                                                                                             | `86400`                                                                                                                           |
| `cache.minTTL`                      | Do not cache answers with a TTL below this value in seconds                                                                                                                                                                          | `0`                                                                                                                               |
| `cache.maxNegativeTTL`              | Maximum time in seconds to keep NXDOMAIN and NODATA answers                                                                                                                                                                          | `3600`                                                                                                                            |
| `cache.temporaryFailureTTL`         | Time in seconds to keep SERVFAIL and REFUSED answers                                                                                                                                                                                 | `60`                                                                                                                              |
| `cache.staleTTL`                    | Time in seconds for which expired entries are used if no server is available. Disabled if 0                                                                                                                                          | `3600`                                                                                                                            |
| `listenAddresses`                   | Addresses to listen on. IPv6 addresses are ignored if the pod has no IPv6                                                                                                                                                            | `["0.0.0.0","::"]`                                                                                                                |
| `listeners.dns.enabled`             | Enable plain DNS, over UDP and TCP                                                                                                                                                                                                   | `true`                                                                                                                            |
| `listeners.dot.enabled`             | Enable DNS over TLS                                                                                                                                                                                                                  | `false`                                                                                                                           |
| `listeners.dot.minTLSVersion`       | Minimum TLS version: tls1.2 or tls1.3                                                                                                                                                                                                | `tls1.2`                                                                                                                          |
| `listeners.doh.enabled`             | Enable DNS over HTTPS. Clients and proxies must use HTTP/2, HTTP/1.1 is not supported                                                                                                                                                | `false`                                                                                                                           |
| `listeners.doh.paths`               | Paths for the queries                                                                                                                                                                                                                | `["/dns-query"]`                                                                                                                  |
| `listeners.doh.minTLSVersion`       | Minimum TLS version: tls1.2 or tls1.3                                                                                                                                                                                                | `tls1.2`                                                                                                                          |
| `listeners.doh.plainText`           | Use HTTP/2 without TLS, for a proxy that terminates TLS                                                                                                                                                                              | `false`                                                                                                                           |
| `listeners.doh.trustForwardedFor`   | Take the address of the client from the header X-Forwarded-For. Only behind a proxy that sets this header                                                                                                                            | `false`                                                                                                                           |
| `listeners.doq.enabled`             | Enable DNS over QUIC                                                                                                                                                                                                                 | `false`                                                                                                                           |
| `listeners.doq.idleTimeout`         | Time in seconds after which idle connections are closed                                                                                                                                                                              | `5`                                                                                                                               |
| `listeners.doh3.enabled`            | Enable DNS over HTTP/3. The path is always /dns-query                                                                                                                                                                                | `false`                                                                                                                           |
| `listeners.doh3.idleTimeout`        | Time in seconds after which idle connections are closed                                                                                                                                                                              | `5`                                                                                                                               |
| `listeners.dnscrypt.enabled`        | Enable DNSCrypt, over UDP and TCP                                                                                                                                                                                                    | `false`                                                                                                                           |
| `listeners.dnscrypt.providerName`   | Name of the provider, which starts with `2.dnscrypt-cert.`                                                                                                                                                                           | `""`                                                                                                                              |
| `listeners.dnscrypt.existingSecret` | Name of an existing secret with the keys `resolver.cert` and `resolver.key`. Required for DNSCrypt                                                                                                                                   | `""`                                                                                                                              |
| `tls.existingSecret`                | Name of an existing secret with the keys `tls.crt` and `tls.key`                                                                                                                                                                     | `""`                                                                                                                              |
| `tls.cert`                          | Certificate in PEM format, with the intermediate certificates. Ignored if `tls.existingSecret` is set                                                                                                                                | `""`                                                                                                                              |
| `tls.key`                           | Key in PEM format. Ignored if `tls.existingSecret` is set                                                                                                                                                                            | `""`                                                                                                                              |
| `tls.reloadInterval`                | Time in seconds after which the certificates, also the one for DNSCrypt, are loaded again                                                                                                                                            | `3600`                                                                                                                            |
| `webserver.enabled`                 | Enable the web server                                                                                                                                                                                                                | `true`                                                                                                                            |
| `webserver.password`                | Password for the statistics and the metrics, with any user name. Generated if empty                                                                                                                                                  | `""`                                                                                                                              |
| `webserver.apiKey`                  | Key for the API, in the header X-API-Key. Generated if empty                                                                                                                                                                         | `""`                                                                                                                              |
| `webserver.allowedNetworks`         | Networks that can access the web server                                                                                                                                                                                              | `["0.0.0.0/0","::/0"]`                                                                                                            |
| `webserver.service.ports.http`      | Port of the Service of the web server                                                                                                                                                                                                | `8083`                                                                                                                            |
| `webserver.service.annotations`     | Annotations for the Service of the web server                                                                                                                                                                                        | `{}`                                                                                                                              |
| `console.enabled`                   | Enable the console                                                                                                                                                                                                                   | `true`                                                                                                                            |
| `console.key`                       | Key for the console: 32 bytes, base64 encoded. Generated if empty                                                                                                                                                                    | `""`                                                                                                                              |
| `existingSecret`                    | Name of an existing secret with the keys `webserver-password`, `webserver-api-key` and `console-key`, and `webserver-username` for the ServiceMonitor. `webserver.password`, `webserver.apiKey` and `console.key` are ignored if set | `""`                                                                                                                              |
| `logging.verbose`                   | Log details, e.g. of the health checks                                                                                                                                                                                               | `false`                                                                                                                           |
| `logging.queries`                   | Log each query                                                                                                                                                                                                                       | `false`                                                                                                                           |
| `logging.responses`                 | Log each response of a server                                                                                                                                                                                                        | `false`                                                                                                                           |
| `extraConfiguration`                | Additional configuration in Lua, evaluated as a template. Its rules apply after the blocklist and before `routingRules`                                                                                                              | `""`                                                                                                                              |
| `existingConfigmap`                 | Name of an existing ConfigMap with the key `dnsdist.conf`, which replaces the whole generated configuration                                                                                                                          | `""`                                                                                                                              |
| `command`                           | Override default container command (useful when using custom images)                                                                                                                                                                 | `[]`                                                                                                                              |
| `args`                              | Override default container args (useful when using custom images)                                                                                                                                                                    | `[]`                                                                                                                              |
| `extraEnvVars`                      | Array with extra environment variables to add to the container                                                                                                                                                                       | `[]`                                                                                                                              |
| `extraEnvVarsCM`                    | Name of existing ConfigMap containing extra env vars for the container                                                                                                                                                               | `""`                                                                                                                              |
| `extraEnvVarsSecret`                | Name of existing Secret containing extra env vars for the container                                                                                                                                                                  | `""`                                                                                                                              |

### DNSdist deployment parameters

| Name                                                | Description                                                                                                                                                                                                       | Value            |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `replicaCount`                                      | Number of replicas to deploy                                                                                                                                                                                      | `2`              |
| `containerPorts.dns`                                | Port for plain DNS                                                                                                                                                                                                | `5353`           |
| `containerPorts.dot`                                | Port for DNS over TLS                                                                                                                                                                                             | `8853`           |
| `containerPorts.doh`                                | Port for DNS over HTTPS                                                                                                                                                                                           | `8443`           |
| `containerPorts.doq`                                | Port for DNS over QUIC (UDP)                                                                                                                                                                                      | `8853`           |
| `containerPorts.doh3`                               | Port for DNS over HTTP/3 (UDP)                                                                                                                                                                                    | `8443`           |
| `containerPorts.dnscrypt`                           | Port for DNSCrypt                                                                                                                                                                                                 | `5443`           |
| `containerPorts.http`                               | Port for the web server                                                                                                                                                                                           | `8083`           |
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

| Name                                    | Description                                                                                                                | Value       |
| --------------------------------------- | -------------------------------------------------------------------------------------------------------------------------- | ----------- |
| `service.type`                          | Service type                                                                                                               | `ClusterIP` |
| `service.ports.dns`                     | Port for plain DNS                                                                                                         | `53`        |
| `service.ports.dot`                     | Port for DNS over TLS                                                                                                      | `853`       |
| `service.ports.doh`                     | Port for DNS over HTTPS                                                                                                    | `443`       |
| `service.ports.doq`                     | Port for DNS over QUIC (UDP)                                                                                               | `853`       |
| `service.ports.doh3`                    | Port for DNS over HTTP/3 (UDP)                                                                                             | `443`       |
| `service.ports.dnscrypt`                | Port for DNSCrypt                                                                                                          | `5443`      |
| `service.nodePorts`                     | Specify the nodePort(s) value(s) for the LoadBalancer and NodePort service types.                                          | `{}`        |
| `service.ipFamilyPolicy`                | IP family policy: SingleStack, PreferDualStack or RequireDualStack                                                         | `""`        |
| `service.clusterIP`                     | DNSdist service Cluster IP                                                                                                 | `""`        |
| `service.loadBalancerIP`                | LoadBalancer service IP address                                                                                            | `""`        |
| `service.loadBalancerSourceRanges`      | DNSdist service Load Balancer sources                                                                                      | `[]`        |
| `service.loadBalancerClass`             | service Load Balancer class if service type is `LoadBalancer` (optional, cloud specific)                                   | `""`        |
| `service.extraPorts`                    | Extra ports to expose (normally used with the `sidecar` value)                                                             | `[]`        |
| `service.sessionAffinity`               | Session Affinity for Kubernetes service, can be "None" or "ClientIP"                                                       | `None`      |
| `service.sessionAffinityConfig`         | Additional settings for the sessionAffinity                                                                                | `{}`        |
| `service.annotations`                   | Service annotations                                                                                                        | `{}`        |
| `service.externalTrafficPolicy`         | Local keeps the addresses of the clients, which the access control and the limits need                                     | `Local`     |
| `networkPolicy.enabled`                 | Specifies whether a NetworkPolicy should be created                                                                        | `true`      |
| `networkPolicy.allowExternal`           | Don't require the label `<fullname>-client: "true"` for connections                                                        | `true`      |
| `networkPolicy.allowExternalEgress`     | Allow the pod to access any range of port and all destinations. Otherwise only DNS and the ports of the configured servers | `true`      |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                               | `[]`        |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy (ignored if allowExternalEgress=true)                                          | `[]`        |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                     | `{}`        |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                 | `{}`        |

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

## Troubleshooting

| 现象 | 原因和处理 |
| --- | --- |
| 查询没有回应 | 客户端地址不在 `acl.allowedNetworks` 里，或触发了 `rateLimit` |
| 返回 `SERVFAIL` | 没有可用的服务器，用 `showServers()` 查看。启用了网络策略时，检查 Pod 的端口 |
| 日志里反复出现 `Cannot resolve the server` | `address` 里的名字不存在，或集群的 DNS 有问题 |
| 所有客户端看起来是同一个地址 | `externalTrafficPolicy` 不是 `Local`，或前面有代理 |
| DNS over HTTPS 返回 505 | 客户端或代理用了 HTTP/1.1，DNSdist 只支持 HTTP/2 |

## Upgrading

### To 2.0.0

这个版本不兼容旧版本，请卸载后重新安装。chart 从 `dnsdist` 改名为 `powerdns-dnsdist`，参数也大多改了名。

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
