# Changelog

## 2.1.0 (2026-12-30)

* [bitnami/powerdns-auth] Add an optional OAuth2 Proxy sidecar, which accepts access tokens for the API

## 2.0.1 (2026-12-28)

* [bitnami/powerdns-auth] Add `service.labels`
* [bitnami/powerdns-auth] Document how to upgrade from 0.0.5 without losing queries

## 2.0.0 (2026-12-28)

All parameters of PowerDNS and the database have new names. See "Upgrading" in the README.

* [bitnami/powerdns-auth] Fix the installation: listen on an unprivileged port, and create the tables without a hook, which waited forever together with `--wait`
* [bitnami/powerdns-auth] Fix MySQL, whose tables could not be created
* [bitnami/powerdns-auth] Use the schema of the image, and create missing indexes
* [bitnami/powerdns-auth] Take all passwords from secrets. The password of the database was visible in the Deployment
* [bitnami/powerdns-auth] Set the password of the database user in each upgrade
* [bitnami/powerdns-auth] Generate the API key and the password of the web page, and keep them in later upgrades
* [bitnami/powerdns-auth] Use probes that need no password
* [bitnami/powerdns-auth] Move the web server to its own Service, so that it is not published together with DNS
* [bitnami/powerdns-auth] Replace the `config` parameters with common ones and `extraConfiguration`
* [bitnami/powerdns-auth] Implement TSIG keys and the zones of the GeoIP backend, which had no effect
* [bitnami/powerdns-auth] Read the list of zones every 60 seconds, so that all replicas know new zones earlier
* [bitnami/powerdns-auth] Fix the certificates of the Ingress
* [bitnami/powerdns-auth] Use the password in the ServiceMonitor, and add a PrometheusRule
* [bitnami/powerdns-auth] Wait before stopping, so that no queries fail during an upgrade
* [bitnami/powerdns-auth] Remove the cleanup job and the persistence, which are not needed
* [bitnami/powerdns-auth] Reject values that cannot work
* [bitnami/powerdns-auth] Update PowerDNS Authoritative Server to 5.1.8
* [bitnami/powerdns-auth] Align the templates and the README with the Bitnami conventions
