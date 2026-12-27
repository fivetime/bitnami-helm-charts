# Changelog

## 1.0.0 (2026-12-27)

* [bitnami/ats-tproxy] Create NetworkPolicies by default, for the entries in isolated networks and the controller too
* [bitnami/ats-tproxy] Expose the Prometheus metrics of HAProxy, with ServiceMonitor and PrometheusRule
* [bitnami/ats-tproxy] Restart sync, keepalived and the controller when they hang
* [bitnami/ats-tproxy] Reject values that cannot work: no entry at all, invalid ports, unknown fields of a network, no pods of Traffic Server
* [bitnami/ats-tproxy] Run keepalived with a read-only root filesystem
* [bitnami/ats-tproxy] Write large numbers in the configuration of HAProxy and dnsmasq as integers
* [bitnami/ats-tproxy] Align the parameters, the templates and the README with the Bitnami conventions. The old parameter names are not supported

## 0.5.0 (2026-12-14)

* [bitnami/ats-tproxy] Add `forward`, to decrypt hosts and send them to another Service, not to Traffic Server

## 0.4.0 (2026-12-14)

* [bitnami/ats-tproxy] Add `passthrough`, to hand over hosts to another Service without decrypting them

## 0.3.1 (2026-12-14)

* [bitnami/ats-tproxy] Deny `//_stats` as well, Traffic Server ignores extra slashes

## 0.3.0 (2026-12-13)

* [bitnami/ats-tproxy] Add the chart
