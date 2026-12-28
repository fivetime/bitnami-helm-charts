# Changelog

## 1.0.0 (2026-12-28)

Most parameters have new names, see the README.

* [bitnami/powerdns-admin] Fix the installation without an existing secret. Generate the secret key and a valid salt, and keep them in later upgrades
* [bitnami/powerdns-admin] Create the database while the application waits for it. `helm install --wait` hung before
* [bitnami/powerdns-admin] Update the tables in an init container, one replica at a time
* [bitnami/powerdns-admin] Wait before stopping, so that no requests fail during an upgrade
* [bitnami/powerdns-admin] Support all characters in the password of the database, and use port 3306 for MySQL by default
* [bitnami/powerdns-admin] Fix the backup of MySQL, which wrote empty files. Remove the upload to S3, which did not exist and lost the backups
* [bitnami/powerdns-admin] Run as a non-root user with a read-only root file system
* [bitnami/powerdns-admin] Use the version 2026.08.1, and disable the registration of new accounts by default
* [bitnami/powerdns-admin] Pass on the settings for SAML, two-factor authentication, Azure, the log level and the port, which had no effect
* [bitnami/powerdns-admin] Add `trustedProxies`, `scriptName`, `extraConfiguration` and `externalDatabase.extraParams`
* [bitnami/powerdns-admin] Remove `metrics`, `opentelemetry`, `multiTenancy`, `rbac` and `auth.remoteUser`, which the application does not support
* [bitnami/powerdns-admin] Always use TLS with `ingress.tls`, and create the certificates for `ingress.selfSigned` and `ingress.secrets`
* [bitnami/powerdns-admin] Reject values that cannot work
* [bitnami/powerdns-admin] Align the templates and the README with the Bitnami conventions
