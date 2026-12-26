# Changelog

## 2.0.0 (2026-12-26)

* [bitnami/juicefs-operator] Align the parameters, the templates and the README with the Bitnami conventions. The old parameter names are not supported
* [bitnami/juicefs-operator] Run the dashboard with its own ServiceAccount, probes, security context, NetworkPolicy, Ingress and PodDisruptionBudget
* [bitnami/juicefs-operator] Store the password of the dashboard without encoding it twice
* [bitnami/juicefs-operator] Set the image and the ServiceAccount of the jobs that upgrade the mount pods
* [bitnami/juicefs-operator] Turn pprof off unless it is enabled
* [bitnami/juicefs-operator] Authorize the clients of the metrics with `metrics.secure`
* [bitnami/juicefs-operator] Allow the API server when `networkPolicy.allowExternalEgress` is off
* [bitnami/juicefs-operator] Accept image tags that are not a version, and images with only a digest
* [bitnami/juicefs-operator] Reject more than one replica without leader election

## 1.1.0 (2026-12-09)

* [bitnami/juicefs-operator] Update the operator to 0.10.1 and the dashboard to 0.32.5

## 1.0.0 (2026-07-22)

* [bitnami/juicefs-operator] Add the chart
