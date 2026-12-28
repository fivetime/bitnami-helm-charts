# powerdns-admin chart 开发说明

用法见 README.md，这里只写开发时要知道的。

## 不要改

- **`ASSETS_URL_EXPIRE = False` 要保留**：镜像里的 `static/.webassets-cache` 只有 root 能读，去掉后非 root 用户打开任何页面都报错，而 `/ping` 仍然正常。
- **创建数据库的 Job 不能改成 hook**：安装后的 hook 要等应用就绪才运行，而应用在等数据库，`--wait` 会一直等到超时。
- **`migrate.py` 里的锁要保留**：多个副本同时更新表结构会互相冲突，MySQL 的 DDL 不能回滚。
- **`checksum/secret` 按参数计算**，不按 Secret 模板计算：模板里有随机值，每次渲染都不同。
- **`salt` 最后一个字符只能是 `.`、`O`、`e`、`u`**，否则不是有效的 bcrypt salt。
- **`selector` 不可变**，包括 `app.kubernetes.io/component`。

## 设置

- 环境变量名必须在应用的 `lib/settings.py` 里，否则没有任何作用，也不报错。
- `SAML_WANT_ATTRIBUTE_STATEMENT` 和 `SAML_SP_REQUESTED_ATTRIBUTES` 不在里面，只能写进 `config.py`。
- 数据库地址用 `DATABASE_*` 分项传入，应用自己编码特殊字符。

## 升级镜像版本

用 PostgreSQL、MySQL、SQLite 各装一遍，并且**注册一个账号**。`v2026.11.3` 能启动、能登录，但在 PostgreSQL 上不能新建用户。

## 检查

```console
helm lint --strict . --set externalDatabase.host=db --set externalDatabase.password=x
npx @bitnami/readme-generator-for-helm -v values.yaml -r README.md
```
