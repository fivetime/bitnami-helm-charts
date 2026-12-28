<!--- app-name: PowerDNS-Admin -->

# PowerDNS-Admin packaged by Broadcom

PowerDNS-Admin 是 PowerDNS 权威服务器的 Web 管理界面，可以管理域名和记录、用户和权限，支持 LDAP、OpenID Connect、SAML 登录，也提供 API。

[Overview of PowerDNS-Admin](https://github.com/PowerDNS-Admin/PowerDNS-Admin)

## TL;DR

用 SQLite 试用，不需要数据库服务器：

```console
helm install powerdns-admin oci://REGISTRY_NAME/REPOSITORY_NAME/powerdns-admin \
  --set database.type=sqlite \
  --set auth.local.signupEnabled=true
```

> 注意：把 `REGISTRY_NAME` 和 `REPOSITORY_NAME` 换成 chart 所在仓库的地址和名字。

## Introduction

这个 chart 部署 PowerDNS-Admin，可以选配创建数据库的 Job 和定时备份。它不包含数据库服务器，也不包含 PowerDNS。

镜像使用 PowerDNS-Admin 官方镜像。

## Prerequisites

- Kubernetes 1.23+
- Helm 3.8.0+
- PostgreSQL、MySQL 或 MariaDB 服务器，仅试用时可以不要
- 支持动态供给的 StorageClass，使用 SQLite 或备份时需要

## Installing the Chart

1. 准备数据库密码和 PowerDNS API 密钥：

   ```console
   kubectl create secret generic powerdns-admin-db --from-literal=password=DB_PASSWORD
   kubectl create secret generic powerdns-admin-api --from-literal=api-key=API_KEY
   ```

2. 写 `values.yaml`：

   ```yaml
   externalDatabase:
     host: postgresql.example.com
     existingSecret: powerdns-admin-db
   powerdnsApi:
     url: http://powerdns-auth:8081
     existingSecret: powerdns-admin-api
   auth:
     local:
       signupEnabled: true
   ```

3. 安装：

   ```console
   helm install powerdns-admin oci://REGISTRY_NAME/REPOSITORY_NAME/powerdns-admin --values values.yaml
   ```

4. 打开网页，马上注册自己的账号。**第一个注册的人就是管理员**。
5. 把 `auth.local.signupEnabled` 改回 `false`，再执行 `helm upgrade`。

## Uninstalling the Chart

```console
helm uninstall powerdns-admin
```

SQLite 和备份的卷会保留，不需要时手动删除：

```console
kubectl delete pvc --selector app.kubernetes.io/instance=powerdns-admin
```

外部数据库也会保留。以后还要接着用它，请先保存 Secret 里的 `salt`，见下一节。

## Configuration and installation details

### Resource requests and limits

默认的 `resourcesPreset: small` 适合少量用户，生产环境请设置 `resources`。4 个 worker 空闲时约占 370 MiB 内存，数量由 `gunicorn.workers` 决定。

### Secret key and salt

`secretKey` 用来签名会话，`salt` 用来计算 API key 的哈希。留空时自动生成，升级时保持不变。

`salt` 丢失或改变后，所有 API key 都会失效。用 GitOps 部署时，建议自己准备 Secret：

```console
kubectl create secret generic powerdns-admin-keys \
  --from-literal=secret-key="$(openssl rand -hex 32)" \
  --from-literal=salt="$(python3 -c 'import bcrypt; print(bcrypt.gensalt().decode())')"
```

```yaml
existingSecret: powerdns-admin-keys
```

`secret-key` 至少 32 个字符，`salt` 必须是 bcrypt 格式，否则 2026.11.0 及以后的版本拒绝启动。

### Create the database

让 Job 创建用户和数据库，它需要数据库的管理员账号：

```yaml
dbInit:
  enabled: true
  existingSecret: postgres-admin
  existingSecretUserKey: user
  existingSecretPasswordKey: password
```

每次安装和升级都会运行。已有的数据库不受影响，用户的密码会改成 `externalDatabase` 里的密码。

表结构由应用 Pod 的 init 容器创建和更新，多个副本依次进行。

### Settings in the web interface

大多数设置既能用参数设置，也能在网页里改。两处都设置时，哪个生效取决于版本：

| 版本 | 生效的设置 |
| --- | --- |
| 2026.08.1 | 参数 |
| 2026.11.0 及以后 | 网页里保存过的设置。`powerdnsApi` 例外，始终用参数 |

没有对应参数的设置，用 `extraEnvVars` 设置，见[设置列表](https://github.com/PowerDNS-Admin/PowerDNS-Admin/blob/master/docs/wiki/configuration/Environment-variables.md)：

```yaml
extraEnvVars:
  - name: SITE_NAME
    value: "My DNS"
```

### Image version

默认版本是 `v2026.08.1`。**使用 PostgreSQL 时不要升级到 `v2026.11.3`**：它[无法新建用户](https://github.com/PowerDNS-Admin/PowerDNS-Admin/issues/1987)，通过 OIDC、LDAP 首次登录也会失败。请等待包含修复的版本。

MySQL 和 SQLite 没有这个问题，可以使用 `v2026.11.3`，它包含多项安全修复。

数据库升级后不能退回旧版本，升级前请先备份。

### Ingress and HTTPS

```yaml
ingress:
  enabled: true
  ingressClassName: nginx
  hostname: dns.example.com
  tls: true
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt
sessionCookieSecure: true
csrfCookieSecure: true
trustedProxies:
  - 10.0.0.0/8
```

- **证书**：从 Secret `<hostname>-tls` 读取，可以由 cert-manager、`ingress.secrets` 或 `ingress.selfSigned` 创建，也可以自己创建。
- **`trustedProxies`**：填 Ingress Pod 的地址段。不填时，所有用户共用一份登录失败次数，一个人输错密码会影响所有人。2026.11.0 及以后的版本才有这个限制。
- **没有 HTTPS 时**：把 `serverExternalSsl` 设为 `false`，否则 OAuth 和 OIDC 登录后会跳转到 `https://`。

### Login with LDAP

```yaml
auth:
  ldap:
    enabled: true
    uri: ldaps://ldap.example.com
    baseDn: dc=example,dc=com
    adminUser: cn=reader,dc=example,dc=com
    existingSecret: powerdns-admin-ldap
    groupsEnabled: true
    adminGroup: cn=dns-admins,ou=groups,dc=example,dc=com
```

密码放在 Secret 的 `bind-password` 里。

使用 Active Directory 时，再设置 `type: ad`、`domain`、`filterBasic: (objectClass=user)` 和 `filterUsername: sAMAccountName`。

### Login with OpenID Connect

```yaml
auth:
  oidc:
    enabled: true
    clientId: powerdns-admin
    existingSecret: powerdns-admin-oidc
    metadataUrl: https://sso.example.com/realms/main/.well-known/openid-configuration
    apiUrl: https://sso.example.com/realms/main/protocol/openid-connect/
```

密码放在 Secret 的 `client-secret` 里。在认证服务器上登记回调地址 `https://<hostname>/oidc/authorized`。

### Backup and restore

```yaml
backup:
  enabled: true
  schedule: "0 2 * * *"
  retention: 7
```

备份写到单独的卷里，只保留最近 `retention` 份。客户端版本不能低于数据库服务器，需要时修改 `databaseClient`。

恢复 PostgreSQL 的步骤：

1. 停止应用：`kubectl scale deployment powerdns-admin --replicas=0`
2. 启动一个带有备份卷和数据库密码的 Pod：

   ```console
   kubectl create job restore --from=cronjob/powerdns-admin-backup --dry-run=client --output json \
     | jq '.spec.template.spec.containers[0].command = ["sleep", "3600"]' \
     | kubectl apply --filename -
   ```

3. 恢复最新的一份：

   ```console
   kubectl exec job/restore -- bash -c 'PGPASSWORD="$DATABASE_PASSWORD" pg_restore \
     --host="$DATABASE_HOST" --port="$DATABASE_PORT" --username="$DATABASE_USER" --dbname="$DATABASE_NAME" \
     --clean --if-exists --no-owner "$(ls /backup/*.dump | tail -1)"'
   ```

   MySQL 改用：

   ```console
   kubectl exec job/restore -- bash -c 'gunzip < "$(ls /backup/*.sql.gz | tail -1)" \
     | MYSQL_PWD="$DATABASE_PASSWORD" mysql --host="$DATABASE_HOST" --port="$DATABASE_PORT" --user="$DATABASE_USER" "$DATABASE_NAME"'
   ```

4. 删除 Pod 并启动应用：

   ```console
   kubectl delete job restore
   kubectl scale deployment powerdns-admin --replicas=1
   ```

### Network policy

默认允许所有连接。设置 `networkPolicy.allowExternalEgress=false` 后，只能访问 DNS 和已配置的服务器端口。

有些网络插件按 Pod 的端口判断。如果 Service 的端口和 Pod 的端口不同，用 `networkPolicy.extraEgress` 加上 Pod 的端口。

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

| Name                     | Description                                                                                    | Value           |
| ------------------------ | ---------------------------------------------------------------------------------------------- | --------------- |
| `nameOverride`           | String to partially override powerdns-admin.fullname template (will maintain the release name) | `""`            |
| `fullnameOverride`       | String to fully override powerdns-admin.fullname template                                      | `""`            |
| `namespaceOverride`      | String to fully override common.names.namespace                                                | `""`            |
| `kubeVersion`            | Force target Kubernetes version (using Helm capabilities if not set)                           | `""`            |
| `clusterDomain`          | Kubernetes Cluster Domain                                                                      | `cluster.local` |
| `extraDeploy`            | Extra objects to deploy (value evaluated as a template)                                        | `[]`            |
| `commonLabels`           | Add labels to all the deployed resources                                                       | `{}`            |
| `commonAnnotations`      | Add annotations to all the deployed resources                                                  | `{}`            |
| `diagnosticMode.enabled` | Enable diagnostic mode (all probes will be disabled and the command will be overridden)        | `false`         |
| `diagnosticMode.command` | Command to override all containers in the deployment                                           | `["sleep"]`     |
| `diagnosticMode.args`    | Args to override all containers in the deployment                                              | `["infinity"]`  |

### PowerDNS-Admin parameters

| Name                             | Description                                                                                                                                                                                                 | Value                      |
| -------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------- |
| `image.registry`                 | PowerDNS-Admin image registry                                                                                                                                                                               | `docker.io`                |
| `image.repository`               | PowerDNS-Admin image repository                                                                                                                                                                             | `powerdnsadmin/pda-legacy` |
| `image.digest`                   | PowerDNS-Admin image digest in the way sha256:aa.... Please note this parameter, if set, will override the tag                                                                                              | `""`                       |
| `image.pullPolicy`               | PowerDNS-Admin image pull policy                                                                                                                                                                            | `IfNotPresent`             |
| `image.pullSecrets`              | PowerDNS-Admin image pull secrets                                                                                                                                                                           | `[]`                       |
| `secretKey`                      | Key that signs the sessions, at least 32 characters. Generated if empty                                                                                                                                     | `""`                       |
| `salt`                           | bcrypt salt for the hashes of the API keys, e.g. the output of `bcrypt.gensalt()`. Generated if empty. A change invalidates all API keys                                                                    | `""`                       |
| `existingSecret`                 | Name of an existing secret with the keys `secret-key` and `salt`. `secretKey` and `salt` are ignored if set                                                                                                 | `""`                       |
| `logLevel`                       | Log level of the application and of Gunicorn: debug, info, warning, error or critical                                                                                                                       | `info`                     |
| `gunicorn.workers`               | Number of worker processes                                                                                                                                                                                  | `4`                        |
| `gunicorn.timeout`               | Time in seconds after which a worker that does not respond is restarted                                                                                                                                     | `120`                      |
| `gunicorn.accessLog`             | Write each request to the console, including those of the probes                                                                                                                                            | `false`                    |
| `scriptName`                     | Path under which the application is served, e.g. `/powerdns`. The proxy must not remove it from the requests                                                                                                | `""`                       |
| `trustedProxies`                 | Addresses or CIDRs of the proxies in front of the application, e.g. the ingress controller. Without them, all clients behind a proxy share the limit for failed logins. Used by version 2026.11.0 and later | `[]`                       |
| `serverExternalSsl`              | Use https:// in the addresses that are sent to OAuth and OIDC providers                                                                                                                                     | `true`                     |
| `sessionCookieSecure`            | Send the session cookie over HTTPS only. Set to true if all users come through HTTPS                                                                                                                        | `false`                    |
| `csrfCookieSecure`               | Send the CSRF cookie over HTTPS only. Set to true if all users come through HTTPS                                                                                                                           | `false`                    |
| `hstsEnabled`                    | Redirect to HTTPS and send the header Strict-Transport-Security                                                                                                                                             | `false`                    |
| `captcha.enabled`                | Show a captcha                                                                                                                                                                                              | `true`                     |
| `captcha.length`                 | Number of characters                                                                                                                                                                                        | `6`                        |
| `captcha.width`                  | Width in pixels                                                                                                                                                                                             | `160`                      |
| `captcha.height`                 | Height in pixels                                                                                                                                                                                            | `60`                       |
| `powerdnsApi.url`                | URL of the API, e.g. `http://powerdns-auth:8081`                                                                                                                                                            | `""`                       |
| `powerdnsApi.key`                | API key                                                                                                                                                                                                     | `""`                       |
| `powerdnsApi.existingSecret`     | Name of an existing secret with the API key. `powerdnsApi.key` is ignored if set                                                                                                                            | `""`                       |
| `powerdnsApi.existingSecretKey`  | Key of the existing secret that contains the API key                                                                                                                                                        | `api-key`                  |
| `mail.enabled`                   | Send mails                                                                                                                                                                                                  | `false`                    |
| `mail.host`                      | SMTP server                                                                                                                                                                                                 | `""`                       |
| `mail.port`                      | SMTP port                                                                                                                                                                                                   | `25`                       |
| `mail.useTls`                    | Use STARTTLS                                                                                                                                                                                                | `false`                    |
| `mail.useSsl`                    | Use TLS from the start of the connection                                                                                                                                                                    | `false`                    |
| `mail.user`                      | SMTP user                                                                                                                                                                                                   | `""`                       |
| `mail.password`                  | SMTP password                                                                                                                                                                                               | `""`                       |
| `mail.existingSecret`            | Name of an existing secret with the SMTP password. `mail.password` is ignored if set                                                                                                                        | `""`                       |
| `mail.existingSecretPasswordKey` | Key of the existing secret that contains the SMTP password                                                                                                                                                  | `smtp-password`            |
| `mail.sender`                    | Address of the sender, e.g. `PowerDNS-Admin <noreply@example.com>`                                                                                                                                          | `""`                       |
| `extraConfiguration`             | Extra settings of the application, in Python. Environment variables take precedence                                                                                                                         | `""`                       |
| `command`                        | Override default container command (useful when using custom images)                                                                                                                                        | `[]`                       |
| `args`                           | Override default container args (useful when using custom images)                                                                                                                                           | `[]`                       |
| `extraEnvVars`                   | Array with extra environment variables. Any setting of the application can be set this way                                                                                                                  | `[]`                       |
| `extraEnvVarsCM`                 | Name of existing ConfigMap containing extra env vars                                                                                                                                                        | `""`                       |
| `extraEnvVarsSecret`             | Name of existing Secret containing extra env vars                                                                                                                                                           | `""`                       |

### Authentication parameters

| Name                                  | Description                                                                                                               | Value                                                |
| ------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------- |
| `auth.local.enabled`                  | Allow to log in with local accounts                                                                                       | `true`                                               |
| `auth.local.signupEnabled`            | Allow everybody to create an account. The first account becomes the administrator, so it is needed for a new installation | `false`                                              |
| `auth.twoFactor.enabled`              | Show the field for the code in the login form                                                                             | `true`                                               |
| `auth.twoFactor.force`                | Require two-factor authentication for all local accounts                                                                  | `false`                                              |
| `auth.ldap.enabled`                   | Enable LDAP                                                                                                               | `false`                                              |
| `auth.ldap.type`                      | Type of the server: `ldap` or `ad`                                                                                        | `ldap`                                               |
| `auth.ldap.uri`                       | URI of the server, e.g. `ldaps://ldap.example.com:636`                                                                    | `""`                                                 |
| `auth.ldap.baseDn`                    | Base DN                                                                                                                   | `""`                                                 |
| `auth.ldap.adminUser`                 | DN of the account that searches for users                                                                                 | `""`                                                 |
| `auth.ldap.adminPassword`             | Password of that account                                                                                                  | `""`                                                 |
| `auth.ldap.existingSecret`            | Name of an existing secret with the password. `auth.ldap.adminPassword` is ignored if set                                 | `""`                                                 |
| `auth.ldap.existingSecretPasswordKey` | Key of the existing secret that contains the password                                                                     | `bind-password`                                      |
| `auth.ldap.domain`                    | Domain, for Active Directory                                                                                              | `""`                                                 |
| `auth.ldap.filterBasic`               | Filter for all users                                                                                                      | `(objectClass=inetOrgPerson)`                        |
| `auth.ldap.filterUsername`            | Attribute with the name of the user, e.g. `uid` or `sAMAccountName`                                                       | `uid`                                                |
| `auth.ldap.filterGroup`               | Filter for groups                                                                                                         | `(objectClass=groupOfNames)`                         |
| `auth.ldap.filterGroupname`           | Attribute of a group that contains its members                                                                            | `member`                                             |
| `auth.ldap.groupsEnabled`             | Assign the roles by group, and refuse users without one of the groups                                                     | `false`                                              |
| `auth.ldap.adminGroup`                | DN of the group for the role Administrator                                                                                | `""`                                                 |
| `auth.ldap.operatorGroup`             | DN of the group for the role Operator                                                                                     | `""`                                                 |
| `auth.ldap.userGroup`                 | DN of the group for the role User                                                                                         | `""`                                                 |
| `auth.oidc.enabled`                   | Enable OpenID Connect                                                                                                     | `false`                                              |
| `auth.oidc.clientId`                  | Client ID                                                                                                                 | `""`                                                 |
| `auth.oidc.clientSecret`              | Client secret                                                                                                             | `""`                                                 |
| `auth.oidc.existingSecret`            | Name of an existing secret with the client secret. `auth.oidc.clientSecret` is ignored if set                             | `""`                                                 |
| `auth.oidc.existingSecretKey`         | Key of the existing secret that contains the client secret                                                                | `client-secret`                                      |
| `auth.oidc.scope`                     | Scope                                                                                                                     | `openid email profile`                               |
| `auth.oidc.metadataUrl`               | URL that ends with `/.well-known/openid-configuration`. The provider is configured from it                                | `""`                                                 |
| `auth.oidc.apiUrl`                    | URL of the API, normally the one of the provider                                                                          | `""`                                                 |
| `auth.oidc.authorizeUrl`              | Authorization endpoint, only if `auth.oidc.metadataUrl` is empty                                                          | `""`                                                 |
| `auth.oidc.tokenUrl`                  | Token endpoint, only if `auth.oidc.metadataUrl` is empty                                                                  | `""`                                                 |
| `auth.oidc.logoutUrl`                 | Logout endpoint, if the metadata does not contain it                                                                      | `""`                                                 |
| `auth.oidc.usernameClaim`             | Claim with the name of the user                                                                                           | `preferred_username`                                 |
| `auth.oidc.emailClaim`                | Claim with the mail address                                                                                               | `email`                                              |
| `auth.oidc.firstNameClaim`            | Claim with the first name                                                                                                 | `given_name`                                         |
| `auth.oidc.lastNameClaim`             | Claim with the last name                                                                                                  | `family_name`                                        |
| `auth.oidc.accountNameClaim`          | Claim with the name of the account (group of users) to assign                                                             | `""`                                                 |
| `auth.oidc.accountDescriptionClaim`   | Claim with the description of that account                                                                                | `""`                                                 |
| `auth.google.enabled`                 | Enable the login with Google                                                                                              | `false`                                              |
| `auth.google.clientId`                | Client ID                                                                                                                 | `""`                                                 |
| `auth.google.clientSecret`            | Client secret                                                                                                             | `""`                                                 |
| `auth.google.existingSecret`          | Name of an existing secret with the client secret. `auth.google.clientSecret` is ignored if set                           | `""`                                                 |
| `auth.google.existingSecretKey`       | Key of the existing secret that contains the client secret                                                                | `client-secret`                                      |
| `auth.google.scope`                   | Scope                                                                                                                     | `openid email profile`                               |
| `auth.github.enabled`                 | Enable the login with GitHub                                                                                              | `false`                                              |
| `auth.github.clientId`                | Client ID                                                                                                                 | `""`                                                 |
| `auth.github.clientSecret`            | Client secret                                                                                                             | `""`                                                 |
| `auth.github.existingSecret`          | Name of an existing secret with the client secret. `auth.github.clientSecret` is ignored if set                           | `""`                                                 |
| `auth.github.existingSecretKey`       | Key of the existing secret that contains the client secret                                                                | `client-secret`                                      |
| `auth.github.scope`                   | Scope                                                                                                                     | `email`                                              |
| `auth.azure.enabled`                  | Enable the login with Microsoft Entra ID                                                                                  | `false`                                              |
| `auth.azure.tenantId`                 | Tenant ID                                                                                                                 | `""`                                                 |
| `auth.azure.clientId`                 | Client ID                                                                                                                 | `""`                                                 |
| `auth.azure.clientSecret`             | Client secret                                                                                                             | `""`                                                 |
| `auth.azure.existingSecret`           | Name of an existing secret with the client secret. `auth.azure.clientSecret` is ignored if set                            | `""`                                                 |
| `auth.azure.existingSecretKey`        | Key of the existing secret that contains the client secret                                                                | `client-secret`                                      |
| `auth.azure.scope`                    | Scope                                                                                                                     | `User.Read openid email profile`                     |
| `auth.saml.enabled`                   | Enable SAML                                                                                                               | `false`                                              |
| `auth.saml.debug`                     | Enable debug messages                                                                                                     | `false`                                              |
| `auth.saml.metadataUrl`               | URL of the metadata of the identity provider. It must be reachable when the application starts                            | `""`                                                 |
| `auth.saml.metadataCacheLifetime`     | Time in minutes after which the metadata is loaded again                                                                  | `15`                                                 |
| `auth.saml.idpEntityId`               | Entity ID of the identity provider, if the metadata contains more than one                                                | `""`                                                 |
| `auth.saml.idpSsoBinding`             | Binding for the login                                                                                                     | `urn:oasis:names:tc:SAML:2.0:bindings:HTTP-Redirect` |
| `auth.saml.nameidFormat`              | Format of the NameID                                                                                                      | `""`                                                 |
| `auth.saml.spEntityId`                | Entity ID of this application                                                                                             | `""`                                                 |
| `auth.saml.spContactName`             | Name of the contact person. Required for SAML                                                                             | `""`                                                 |
| `auth.saml.spContactMail`             | Mail address of the contact person. Required for SAML                                                                     | `""`                                                 |
| `auth.saml.spRequestedAttributes`     | Attributes to request in the metadata                                                                                     | `[]`                                                 |
| `auth.saml.cert`                      | Certificate of this application, in PEM format                                                                            | `""`                                                 |
| `auth.saml.key`                       | Private key of that certificate, in PEM format                                                                            | `""`                                                 |
| `auth.saml.existingSecret`            | Name of an existing secret with the keys `tls.crt` and `tls.key`. `auth.saml.cert` and `auth.saml.key` are ignored if set | `""`                                                 |
| `auth.saml.signRequest`               | Sign the requests                                                                                                         | `false`                                              |
| `auth.saml.wantMessageSigned`         | Require signed messages                                                                                                   | `true`                                               |
| `auth.saml.wantAttributeStatement`    | Require an attribute statement. Set to false for Okta without attributes                                                  | `true`                                               |
| `auth.saml.assertionEncrypted`        | Require encrypted assertions                                                                                              | `true`                                               |
| `auth.saml.logout`                    | Log out at the identity provider too                                                                                      | `true`                                               |
| `auth.saml.logoutUrl`                 | Page to show after the logout                                                                                             | `""`                                                 |
| `auth.saml.attributes.email`          | Attribute with the mail address                                                                                           | `email`                                              |
| `auth.saml.attributes.givenname`      | Attribute with the first name                                                                                             | `givenname`                                          |
| `auth.saml.attributes.surname`        | Attribute with the last name                                                                                              | `surname`                                            |
| `auth.saml.attributes.name`           | Attribute with the full name, instead of the first and the last name                                                      | `""`                                                 |
| `auth.saml.attributes.username`       | Attribute with the name of the user. The NameID is used if empty                                                          | `""`                                                 |
| `auth.saml.attributes.admin`          | Attribute that makes the user an administrator if its value is `true`                                                     | `""`                                                 |
| `auth.saml.attributes.account`        | Attribute with the accounts of the user                                                                                   | `""`                                                 |
| `auth.saml.attributes.group`          | Attribute with the groups of the user                                                                                     | `""`                                                 |
| `auth.saml.adminGroup`                | Group for the role Administrator                                                                                          | `""`                                                 |
| `auth.saml.operatorGroup`             | Group for the role Operator                                                                                               | `""`                                                 |
| `auth.saml.groupToAccountMapping`     | Accounts to assign by group, e.g. `group1=account1,group2=account2`                                                       | `""`                                                 |

### Database parameters

| Name                                                       | Description                                                                                                                                                                                                                     | Value            |
| ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `database.type`                                            | Type of the database: postgresql, mysql (also for MariaDB) or sqlite. SQLite is for tests, with one replica only                                                                                                                | `postgresql`     |
| `externalDatabase.host`                                    | Database host                                                                                                                                                                                                                   | `""`             |
| `externalDatabase.port`                                    | Database port. Empty means 5432 for PostgreSQL and 3306 for MySQL                                                                                                                                                               | `""`             |
| `externalDatabase.user`                                    | Database user                                                                                                                                                                                                                   | `powerdns_admin` |
| `externalDatabase.database`                                | Database name                                                                                                                                                                                                                   | `powerdns_admin` |
| `externalDatabase.password`                                | Database password                                                                                                                                                                                                               | `""`             |
| `externalDatabase.existingSecret`                          | Name of an existing secret with the database password. `externalDatabase.password` is ignored if set                                                                                                                            | `""`             |
| `externalDatabase.existingSecretPasswordKey`               | Key of the existing secret that contains the database password                                                                                                                                                                  | `password`       |
| `externalDatabase.extraParams`                             | Extra parameters of the connection, e.g. `sslmode=require` for PostgreSQL                                                                                                                                                       | `""`             |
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
| `dbInit.enabled`                                           | Create the user and the database                                                                                                                                                                                                | `false`          |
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

### PowerDNS-Admin deployment parameters

| Name                                                      | Description                                                                                                                                                                                                                                                                                       | Value            |
| --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| `replicaCount`                                            | Number of replicas to deploy                                                                                                                                                                                                                                                                      | `1`              |
| `containerPorts.http`                                     | Port on which the application listens                                                                                                                                                                                                                                                             | `8000`           |
| `livenessProbe.enabled`                                   | Enable livenessProbe                                                                                                                                                                                                                                                                              | `true`           |
| `livenessProbe.initialDelaySeconds`                       | Initial delay seconds for livenessProbe                                                                                                                                                                                                                                                           | `30`             |
| `livenessProbe.periodSeconds`                             | Period seconds for livenessProbe                                                                                                                                                                                                                                                                  | `10`             |
| `livenessProbe.timeoutSeconds`                            | Timeout seconds for livenessProbe                                                                                                                                                                                                                                                                 | `5`              |
| `livenessProbe.failureThreshold`                          | Failure threshold for livenessProbe                                                                                                                                                                                                                                                               | `6`              |
| `livenessProbe.successThreshold`                          | Success threshold for livenessProbe                                                                                                                                                                                                                                                               | `1`              |
| `readinessProbe.enabled`                                  | Enable readinessProbe                                                                                                                                                                                                                                                                             | `true`           |
| `readinessProbe.initialDelaySeconds`                      | Initial delay seconds for readinessProbe                                                                                                                                                                                                                                                          | `5`              |
| `readinessProbe.periodSeconds`                            | Period seconds for readinessProbe                                                                                                                                                                                                                                                                 | `10`             |
| `readinessProbe.timeoutSeconds`                           | Timeout seconds for readinessProbe                                                                                                                                                                                                                                                                | `5`              |
| `readinessProbe.failureThreshold`                         | Failure threshold for readinessProbe                                                                                                                                                                                                                                                              | `3`              |
| `readinessProbe.successThreshold`                         | Success threshold for readinessProbe                                                                                                                                                                                                                                                              | `1`              |
| `startupProbe.enabled`                                    | Enable startupProbe                                                                                                                                                                                                                                                                               | `false`          |
| `startupProbe.initialDelaySeconds`                        | Initial delay seconds for startupProbe                                                                                                                                                                                                                                                            | `5`              |
| `startupProbe.periodSeconds`                              | Period seconds for startupProbe                                                                                                                                                                                                                                                                   | `5`              |
| `startupProbe.timeoutSeconds`                             | Timeout seconds for startupProbe                                                                                                                                                                                                                                                                  | `5`              |
| `startupProbe.failureThreshold`                           | Failure threshold for startupProbe                                                                                                                                                                                                                                                                | `60`             |
| `startupProbe.successThreshold`                           | Success threshold for startupProbe                                                                                                                                                                                                                                                                | `1`              |
| `customLivenessProbe`                                     | Custom livenessProbe that overrides the default one                                                                                                                                                                                                                                               | `{}`             |
| `customReadinessProbe`                                    | Custom readinessProbe that overrides the default one                                                                                                                                                                                                                                              | `{}`             |
| `customStartupProbe`                                      | Custom startupProbe that overrides the default one                                                                                                                                                                                                                                                | `{}`             |
| `resourcesPreset`                                         | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if resources is set (resources is recommended for production).                                                                                 | `small`          |
| `resources`                                               | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                                                                                 | `{}`             |
| `podSecurityContext.enabled`                              | Enable the security context of the pods                                                                                                                                                                                                                                                           | `true`           |
| `podSecurityContext.fsGroupChangePolicy`                  | Set filesystem group change policy                                                                                                                                                                                                                                                                | `Always`         |
| `podSecurityContext.sysctls`                              | Set kernel settings using the sysctl interface                                                                                                                                                                                                                                                    | `[]`             |
| `podSecurityContext.supplementalGroups`                   | Set filesystem extra groups                                                                                                                                                                                                                                                                       | `[]`             |
| `podSecurityContext.fsGroup`                              | Set fsGroup of the pods                                                                                                                                                                                                                                                                           | `1001`           |
| `containerSecurityContext.enabled`                        | Enable the security context of the containers                                                                                                                                                                                                                                                     | `true`           |
| `containerSecurityContext.seLinuxOptions`                 | Set SELinux options in container                                                                                                                                                                                                                                                                  | `{}`             |
| `containerSecurityContext.runAsUser`                      | Set containers' Security Context runAsUser                                                                                                                                                                                                                                                        | `1001`           |
| `containerSecurityContext.runAsGroup`                     | Set containers' Security Context runAsGroup                                                                                                                                                                                                                                                       | `1001`           |
| `containerSecurityContext.runAsNonRoot`                   | Set container's Security Context runAsNonRoot                                                                                                                                                                                                                                                     | `true`           |
| `containerSecurityContext.privileged`                     | Set container's Security Context privileged                                                                                                                                                                                                                                                       | `false`          |
| `containerSecurityContext.readOnlyRootFilesystem`         | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                                                                                                           | `true`           |
| `containerSecurityContext.allowPrivilegeEscalation`       | Set container's Security Context allowPrivilegeEscalation                                                                                                                                                                                                                                         | `false`          |
| `containerSecurityContext.capabilities.drop`              | List of capabilities to be dropped                                                                                                                                                                                                                                                                | `["ALL"]`        |
| `containerSecurityContext.seccompProfile.type`            | Set container's Security Context seccomp profile                                                                                                                                                                                                                                                  | `RuntimeDefault` |
| `defaultInitContainers.databaseMigration.enabled`         | Enable the init container. The application updates the tables itself if disabled, which can fail if several replicas start at the same time                                                                                                                                                       | `true`           |
| `defaultInitContainers.databaseMigration.timeout`         | Time in seconds to wait for the database                                                                                                                                                                                                                                                          | `300`            |
| `defaultInitContainers.databaseMigration.resourcesPreset` | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if defaultInitContainers.databaseMigration.resources is set (defaultInitContainers.databaseMigration.resources is recommended for production). | `small`          |
| `defaultInitContainers.databaseMigration.resources`       | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                                                                                                 | `{}`             |
| `automountServiceAccountToken`                            | Mount Service Account token in pod                                                                                                                                                                                                                                                                | `false`          |
| `hostAliases`                                             | Deployment pod host aliases                                                                                                                                                                                                                                                                       | `[]`             |
| `podLabels`                                               | Extra labels for the pods                                                                                                                                                                                                                                                                         | `{}`             |
| `podAnnotations`                                          | Annotations for the pods                                                                                                                                                                                                                                                                          | `{}`             |
| `podAffinityPreset`                                       | Pod affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                                                                                               | `""`             |
| `podAntiAffinityPreset`                                   | Pod anti-affinity preset. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                                                                                          | `soft`           |
| `nodeAffinityPreset.type`                                 | Node affinity preset type. Ignored if `affinity` is set. Allowed values: `soft` or `hard`                                                                                                                                                                                                         | `""`             |
| `nodeAffinityPreset.key`                                  | Node label key to match. Ignored if `affinity` is set                                                                                                                                                                                                                                             | `""`             |
| `nodeAffinityPreset.values`                               | Node label values to match. Ignored if `affinity` is set                                                                                                                                                                                                                                          | `[]`             |
| `affinity`                                                | Affinity for pod assignment                                                                                                                                                                                                                                                                       | `{}`             |
| `nodeSelector`                                            | Node labels for pod assignment                                                                                                                                                                                                                                                                    | `{}`             |
| `tolerations`                                             | Tolerations for pod assignment                                                                                                                                                                                                                                                                    | `[]`             |
| `topologySpreadConstraints`                               | Topology Spread Constraints for pod assignment spread across your cluster among failure domains                                                                                                                                                                                                   | `[]`             |
| `updateStrategy.type`                                     | Deployment strategy type. Recreate is always used with SQLite                                                                                                                                                                                                                                     | `RollingUpdate`  |
| `revisionHistoryLimit`                                    | Number of old ReplicaSets to keep                                                                                                                                                                                                                                                                 | `10`             |
| `priorityClassName`                                       | Pod priority class name                                                                                                                                                                                                                                                                           | `""`             |
| `runtimeClassName`                                        | Name of the runtime class to be used by the pods                                                                                                                                                                                                                                                  | `""`             |
| `schedulerName`                                           | Name of the k8s scheduler (other than default) for the pods                                                                                                                                                                                                                                       | `""`             |
| `terminationGracePeriodSeconds`                           | Seconds the pods need to terminate gracefully                                                                                                                                                                                                                                                     | `""`             |
| `dnsPolicy`                                               | DNS policy of the pods                                                                                                                                                                                                                                                                            | `""`             |
| `dnsConfig`                                               | DNS configuration of the pods                                                                                                                                                                                                                                                                     | `{}`             |
| `lifecycleHooks`                                          | for the container to automate configuration before or after startup. By default, the container waits 5 seconds before it stops                                                                                                                                                                    | `{}`             |
| `extraVolumes`                                            | Optionally specify extra list of additional volumes for the pods                                                                                                                                                                                                                                  | `[]`             |
| `extraVolumeMounts`                                       | Optionally specify extra list of additional volumeMounts for the container                                                                                                                                                                                                                        | `[]`             |
| `sidecars`                                                | Add additional sidecar containers to the pods                                                                                                                                                                                                                                                     | `[]`             |
| `initContainers`                                          | Add additional init containers to the pods. They run before the one that updates the database                                                                                                                                                                                                     | `[]`             |
| `pdb.create`                                              | Enable/disable a Pod Disruption Budget creation                                                                                                                                                                                                                                                   | `true`           |
| `pdb.minAvailable`                                        | Minimum number/percentage of pods that should remain scheduled                                                                                                                                                                                                                                    | `""`             |
| `pdb.maxUnavailable`                                      | Maximum number/percentage of pods that may be made unavailable. Defaults to `1` if both `pdb.minAvailable` and `pdb.maxUnavailable` are empty                                                                                                                                                     | `""`             |
| `autoscaling.vpa.enabled`                                 | Enable VPA                                                                                                                                                                                                                                                                                        | `false`          |
| `autoscaling.vpa.annotations`                             | Annotations for VPA resource                                                                                                                                                                                                                                                                      | `{}`             |
| `autoscaling.vpa.controlledResources`                     | VPA List of resources that the vertical pod autoscaler can control. Defaults to cpu and memory                                                                                                                                                                                                    | `[]`             |
| `autoscaling.vpa.maxAllowed`                              | VPA Max allowed resources for the pod                                                                                                                                                                                                                                                             | `{}`             |
| `autoscaling.vpa.minAllowed`                              | VPA Min allowed resources for the pod                                                                                                                                                                                                                                                             | `{}`             |
| `autoscaling.vpa.updatePolicy.updateMode`                 | Autoscaling update policy                                                                                                                                                                                                                                                                         | `Auto`           |
| `autoscaling.hpa.enabled`                                 | Enable HPA                                                                                                                                                                                                                                                                                        | `false`          |
| `autoscaling.hpa.minReplicas`                             | Minimum number of replicas                                                                                                                                                                                                                                                                        | `2`              |
| `autoscaling.hpa.maxReplicas`                             | Maximum number of replicas                                                                                                                                                                                                                                                                        | `5`              |
| `autoscaling.hpa.targetCPU`                               | Target CPU utilization percentage                                                                                                                                                                                                                                                                 | `75`             |
| `autoscaling.hpa.targetMemory`                            | Target Memory utilization percentage                                                                                                                                                                                                                                                              | `""`             |
| `autoscaling.hpa.behavior`                                | Scaling behavior                                                                                                                                                                                                                                                                                  | `{}`             |

### Traffic Exposure parameters

| Name                                    | Description                                                                                                                                                                         | Value                    |
| --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------ |
| `service.type`                          | Service type                                                                                                                                                                        | `ClusterIP`              |
| `service.ports.http`                    | Service HTTP port                                                                                                                                                                   | `80`                     |
| `service.nodePorts`                     | Specify the nodePort(s) value(s) for the LoadBalancer and NodePort service types.                                                                                                   | `{}`                     |
| `service.clusterIP`                     | PowerDNS-Admin service Cluster IP                                                                                                                                                   | `""`                     |
| `service.loadBalancerIP`                | LoadBalancer service IP address                                                                                                                                                     | `""`                     |
| `service.loadBalancerSourceRanges`      | PowerDNS-Admin service Load Balancer sources                                                                                                                                        | `[]`                     |
| `service.loadBalancerClass`             | service Load Balancer class if service type is `LoadBalancer` (optional, cloud specific)                                                                                            | `""`                     |
| `service.extraPorts`                    | Extra ports to expose (normally used with the `sidecar` value)                                                                                                                      | `[]`                     |
| `service.sessionAffinity`               | Session Affinity for Kubernetes service, can be "None" or "ClientIP"                                                                                                                | `None`                   |
| `service.sessionAffinityConfig`         | Additional settings for the sessionAffinity                                                                                                                                         | `{}`                     |
| `service.annotations`                   | Service annotations                                                                                                                                                                 | `{}`                     |
| `service.externalTrafficPolicy`         | Enable client source IP preservation                                                                                                                                                | `Cluster`                |
| `networkPolicy.enabled`                 | Specifies whether a NetworkPolicy should be created                                                                                                                                 | `true`                   |
| `networkPolicy.allowExternal`           | Don't require the label `<fullname>-client: "true"` for connections                                                                                                                 | `true`                   |
| `networkPolicy.allowExternalEgress`     | Allow the pod to access any range of port and all destinations. Otherwise only DNS, the database, and the servers for the PowerDNS API, mail and authentication that are configured | `true`                   |
| `networkPolicy.extraIngress`            | Add extra ingress rules to the NetworkPolicy                                                                                                                                        | `[]`                     |
| `networkPolicy.extraEgress`             | Add extra egress rules to the NetworkPolicy (ignored if allowExternalEgress=true)                                                                                                   | `[]`                     |
| `networkPolicy.ingressNSMatchLabels`    | Labels to match to allow traffic from other namespaces                                                                                                                              | `{}`                     |
| `networkPolicy.ingressNSPodMatchLabels` | Pod labels to match to allow traffic from other namespaces                                                                                                                          | `{}`                     |
| `ingress.enabled`                       | Set to true to enable ingress record generation                                                                                                                                     | `false`                  |
| `ingress.selfSigned`                    | Create a TLS secret for this ingress record using self-signed certificates generated by Helm                                                                                        | `false`                  |
| `ingress.pathType`                      | Ingress path type                                                                                                                                                                   | `ImplementationSpecific` |
| `ingress.hostname`                      | Default host for the ingress resource                                                                                                                                               | `powerdns-admin.local`   |
| `ingress.path`                          | The Path to PowerDNS-Admin. You may need to set this to '/*' in order to use this                                                                                                   | `/`                      |
| `ingress.annotations`                   | Additional annotations for the Ingress resource. To enable certificate autogeneration, place here your cert-manager annotations.                                                    | `{}`                     |
| `ingress.ingressClassName`              | Set the ingressClassName on the ingress record for k8s 1.18+                                                                                                                        | `""`                     |
| `ingress.tls`                           | Enable TLS for `ingress.hostname`, with the certificate of the secret `<hostname>-tls`                                                                                              | `false`                  |
| `ingress.extraHosts`                    | The list of additional hostnames to be covered with this ingress record.                                                                                                            | `[]`                     |
| `ingress.extraPaths`                    | Any additional arbitrary paths that may need to be added to the ingress under the main host.                                                                                        | `[]`                     |
| `ingress.extraTls`                      | The tls configuration for additional hostnames to be covered with this ingress record.                                                                                              | `[]`                     |
| `ingress.secrets`                       | If you're providing your own certificates, please use this to add the certificates as secrets                                                                                       | `[]`                     |
| `ingress.extraRules`                    | The list of additional rules to be added to this ingress record. Evaluated as a template                                                                                            | `[]`                     |

### Persistence parameters

| Name                         | Description                                                                                       | Value               |
| ---------------------------- | ------------------------------------------------------------------------------------------------- | ------------------- |
| `persistence.enabled`        | Enable persistence using Persistent Volume Claims, for SQLite only                                | `true`              |
| `persistence.storageClass`   | Storage class of the volume                                                                       | `""`                |
| `persistence.accessModes`    | Access modes of the volume                                                                        | `["ReadWriteOnce"]` |
| `persistence.size`           | Size of the volume                                                                                | `1Gi`               |
| `persistence.existingClaim`  | Name of an existing PVC to use                                                                    | `""`                |
| `persistence.annotations`    | Annotations for the PVC                                                                           | `{}`                |
| `persistence.selector`       | Selector to match an existing Persistent Volume                                                   | `{}`                |
| `persistence.dataSource`     | Custom PVC data source                                                                            | `{}`                |
| `persistence.resourcePolicy` | Set it to "keep" to avoid removing the PVC during a helm uninstall. Empty leaves it to be deleted | `keep`              |

### Backup parameters

| Name                                                       | Description                                                                                                                                                                                                                     | Value               |
| ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------- |
| `backup.enabled`                                           | Enable the backup                                                                                                                                                                                                               | `false`             |
| `backup.schedule`                                          | Schedule in cron syntax                                                                                                                                                                                                         | `0 2 * * *`         |
| `backup.timeZone`                                          | Time zone of the schedule, e.g. `Etc/UTC`                                                                                                                                                                                       | `""`                |
| `backup.retention`                                         | Number of backups to keep                                                                                                                                                                                                       | `7`                 |
| `backup.nodeSelector`                                      | Node labels for the pods of the backup                                                                                                                                                                                          | `{}`                |
| `backup.tolerations`                                       | Tolerations for the pods of the backup                                                                                                                                                                                          | `[]`                |
| `backup.podSecurityContext.enabled`                        | Enable the security context of the pods                                                                                                                                                                                         | `true`              |
| `backup.podSecurityContext.fsGroupChangePolicy`            | Set filesystem group change policy                                                                                                                                                                                              | `Always`            |
| `backup.podSecurityContext.sysctls`                        | Set kernel settings using the sysctl interface                                                                                                                                                                                  | `[]`                |
| `backup.podSecurityContext.supplementalGroups`             | Set filesystem extra groups                                                                                                                                                                                                     | `[]`                |
| `backup.podSecurityContext.fsGroup`                        | Set fsGroup of the pods                                                                                                                                                                                                         | `1001`              |
| `backup.containerSecurityContext.enabled`                  | Enable the security context of the containers                                                                                                                                                                                   | `true`              |
| `backup.containerSecurityContext.seLinuxOptions`           | Set SELinux options in container                                                                                                                                                                                                | `{}`                |
| `backup.containerSecurityContext.runAsUser`                | Set containers' Security Context runAsUser                                                                                                                                                                                      | `1001`              |
| `backup.containerSecurityContext.runAsGroup`               | Set containers' Security Context runAsGroup                                                                                                                                                                                     | `1001`              |
| `backup.containerSecurityContext.runAsNonRoot`             | Set container's Security Context runAsNonRoot                                                                                                                                                                                   | `true`              |
| `backup.containerSecurityContext.privileged`               | Set container's Security Context privileged                                                                                                                                                                                     | `false`             |
| `backup.containerSecurityContext.readOnlyRootFilesystem`   | Set container's Security Context readOnlyRootFilesystem                                                                                                                                                                         | `true`              |
| `backup.containerSecurityContext.allowPrivilegeEscalation` | Set container's Security Context allowPrivilegeEscalation                                                                                                                                                                       | `false`             |
| `backup.containerSecurityContext.capabilities.drop`        | List of capabilities to be dropped                                                                                                                                                                                              | `["ALL"]`           |
| `backup.containerSecurityContext.seccompProfile.type`      | Set container's Security Context seccomp profile                                                                                                                                                                                | `RuntimeDefault`    |
| `backup.resourcesPreset`                                   | Set container resources according to one common preset (allowed values: none, nano, micro, small, medium, large, xlarge, 2xlarge). This is ignored if backup.resources is set (backup.resources is recommended for production). | `nano`              |
| `backup.resources`                                         | Set container requests and limits for different resources like CPU or memory (essential for production workloads)                                                                                                               | `{}`                |
| `backup.persistence.storageClass`                          | Storage class of the volume                                                                                                                                                                                                     | `""`                |
| `backup.persistence.accessModes`                           | Access modes of the volume                                                                                                                                                                                                      | `["ReadWriteOnce"]` |
| `backup.persistence.size`                                  | Size of the volume                                                                                                                                                                                                              | `5Gi`               |
| `backup.persistence.existingClaim`                         | Name of an existing PVC to use                                                                                                                                                                                                  | `""`                |
| `backup.persistence.annotations`                           | Annotations for the PVC                                                                                                                                                                                                         | `{}`                |
| `backup.persistence.selector`                              | Selector to match an existing Persistent Volume                                                                                                                                                                                 | `{}`                |
| `backup.persistence.dataSource`                            | Custom PVC data source                                                                                                                                                                                                          | `{}`                |
| `backup.persistence.resourcePolicy`                        | Set it to "keep" to avoid removing the PVC during a helm uninstall. Empty leaves it to be deleted                                                                                                                               | `keep`              |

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
| init 容器一直显示 `Waiting for the database` | 日志里有具体原因。`password authentication failed` 表示用户不存在或密码不对，可以启用 `dbInit` |
| 启动时报 `Refusing to start because SECRET_KEY…` | `secret-key` 不足 32 个字符，或 `salt` 不是 bcrypt 格式 |
| `Can't locate revision` | 数据库被更新版本的应用升级过，改回那个版本 |
| 登录后又回到登录页 | 设置了 `sessionCookieSecure`，但访问时用的是 HTTP |
| 注册时报错，日志里有 `cannot cast type boolean to smallint` | 在 PostgreSQL 上用了 `v2026.11.3`，见“Image version” |
| 关闭注册后，打开 `/register` 显示 500 错误 | 注册确实已关闭，只是错误页不对，[上游已修复](https://github.com/PowerDNS-Admin/PowerDNS-Admin/pull/1990)，尚未发布 |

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
