# Changelog

## 2.0.0 (2026-12-27)

* [bitnami/trafficserver] Pass the signal to stop on to Traffic Server, and let it finish the open connections. It was killed after the grace period before
* [bitnami/trafficserver] Write the access log to the console. Remove `logsPersistence.toStdout`, `startupScript` and `startupScriptWithLogForwarding`
* [bitnami/trafficserver] Verify the certificates of HTTPS origins by default
* [bitnami/trafficserver] Respect `persistence.enabled` and `persistence.existingClaim`, and use a volume for the logs of each replica
* [bitnami/trafficserver] Use the Prometheus format for the metrics. Rename `metrics.port` to `service.ports.metrics`
* [bitnami/trafficserver] Create the certificates for `ingress.selfSigned` and `ingress.secrets`
* [bitnami/trafficserver] Allow the replicas to reach each other when the NetworkPolicy limits the egress, and add a label for clients
* [bitnami/trafficserver] Stop asking a replica that is gone sooner. In cluster mode, requests hung while trying to connect to it
* [bitnami/trafficserver] Generate `server_ports` from `containerPorts`
* [bitnami/trafficserver] Fix the custom error pages, which could not be installed
* [bitnami/trafficserver] Cache `.apk` packages by default
* [bitnami/trafficserver] Use a read-only root file system
* [bitnami/trafficserver] Reject values that cannot work
* [bitnami/trafficserver] Rename the folder of the chart to `trafficserver`, and align the templates and the README with the Bitnami conventions

## 1.0.6 (2026-12-14)

* [bitnami/trafficserver] Align the default rules with the ats-mirrors chart

## 1.0.5 (2026-12-12)

* [bitnami/trafficserver] Cache what cluster peers return, to stop empty 304 answers

## 1.0.4 (2026-12-12)

* [bitnami/trafficserver] Support storage.yaml and fix the default cache rules
