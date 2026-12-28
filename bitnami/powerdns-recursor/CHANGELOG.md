# Changelog

## 2.0.0 (2026-12-28)

Most parameters have new names. Uninstall the old release first.

* [bitnami/powerdns-recursor] Fix the installation: remove settings that do not exist, and listen on an unprivileged port
* [bitnami/powerdns-recursor] Replace the `config` parameters with a few common ones and `extraConfiguration`, which is merged into the generated settings
* [bitnami/powerdns-recursor] Support names as forwarders. They are resolved again regularly
* [bitnami/powerdns-recursor] Do not validate forwarded zones with DNSSEC by default, because internal zones are usually not signed
* [bitnami/powerdns-recursor] Fix DNS64 and the response policy zones, which can now be transferred from a server or written in the values
* [bitnami/powerdns-recursor] Fix `existingSecret`, which had no effect, and keep the passwords out of the ConfigMap
* [bitnami/powerdns-recursor] Generate the passwords and keep them in later upgrades
* [bitnami/powerdns-recursor] Use probes that need no password
* [bitnami/powerdns-recursor] Move the web server to its own Service, and remove the Ingress
* [bitnami/powerdns-recursor] Listen on IPv6 if the pod has it
* [bitnami/powerdns-recursor] Use expired entries of the cache while no server answers
* [bitnami/powerdns-recursor] Use the password in the ServiceMonitor, and add a PrometheusRule
* [bitnami/powerdns-recursor] Wait before stopping, so that no queries fail during an upgrade
* [bitnami/powerdns-recursor] Reject values that cannot work
* [bitnami/powerdns-recursor] Update PowerDNS Recursor to 5.4.9
* [bitnami/powerdns-recursor] Align the templates and the README with the Bitnami conventions
