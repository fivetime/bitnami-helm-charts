# Changelog

## 2.0.0 (2026-12-28)

The chart is now called `powerdns-dnsdist`, and most parameters have new names. Uninstall the old release first.

* [bitnami/powerdns-dnsdist] Fix the installation with the default values: listen on unprivileged ports, use probes that need no password
* [bitnami/powerdns-dnsdist] Replace the three fixed groups of servers with `pools`. Servers can have names, which are resolved again regularly
* [bitnami/powerdns-dnsdist] Fix DNS over HTTPS, DNS over HTTP/3, IPv6 addresses, the blocklist, the console, and the routing rules for domains and networks
* [bitnami/powerdns-dnsdist] Apply the blocklist and the additional configuration before the queries are sent to a pool
* [bitnami/powerdns-dnsdist] Only allow queries from private networks, and use a Service of the type ClusterIP by default
* [bitnami/powerdns-dnsdist] Keep the web server out of the Service for DNS
* [bitnami/powerdns-dnsdist] Keep the generated passwords in later upgrades, and support an existing secret
* [bitnami/powerdns-dnsdist] Read the keys for DNSCrypt from a secret, so that all replicas use the same ones. Remove the volume claim
* [bitnami/powerdns-dnsdist] Load renewed certificates without a restart
* [bitnami/powerdns-dnsdist] Use a separate cache for each pool
* [bitnami/powerdns-dnsdist] Use the password in the ServiceMonitor, and add a PrometheusRule
* [bitnami/powerdns-dnsdist] Remove the Ingress, because DNSdist does not support HTTP/1.1
* [bitnami/powerdns-dnsdist] Remove parameters without any effect, and reject values that cannot work
* [bitnami/powerdns-dnsdist] Disable the rate limits by default, and wait before stopping, so that no queries fail during an upgrade
* [bitnami/powerdns-dnsdist] Use a read-only root file system
* [bitnami/powerdns-dnsdist] Update DNSdist to 2.1.4
* [bitnami/powerdns-dnsdist] Align the templates and the README with the Bitnami conventions
