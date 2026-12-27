# Changelog

## 2.3.0 (2026-12-27)

* [bitnami/envoy] Support TLS 1.3 to the control plane, and add `controlPlane.tls.minProtocolVersion` and `controlPlane.tls.maxProtocolVersion`. Envoy only used TLS 1.2 before

## 2.2.0 (2026-12-27)

* [bitnami/envoy] Add `kind: StatefulSet` and `persistence`, to give each replica a volume for access logs that outlives the pod

## 2.1.0 (2026-12-27)

* [bitnami/envoy] Add `admin.socketPath` and `admin.socketMode`, to serve the admin interface on a Unix socket instead of a TCP port

## 2.0.0 (2026-12-27)

* [bitnami/envoy] Update Envoy to 1.40.2
* [bitnami/envoy] Pods only become ready after they have received their configuration from the control plane
* [bitnami/envoy] Support TLS and mutual TLS to the control plane, with certificates that are reloaded when they change
* [bitnami/envoy] Limit the admin interface to 127.0.0.1, and serve the probes and the metrics on a port of their own
* [bitnami/envoy] Add static listeners and clusters without replacing the generated ones
* [bitnami/envoy] Support UDP ports in the NetworkPolicy, and make the diagnostic mode work with the distroless image
* [bitnami/envoy] Align the parameters, the templates and the README with the Bitnami conventions. The old parameter names are not supported

## 1.1.0 (2026-12-09)

* [bitnami/envoy] Update Envoy to 1.38.9 and fix chart issues

## 1.0.0 (2026-05-30)

* [bitnami/envoy] Add the chart
