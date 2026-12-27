# Changelog

## 1.0.0 (2026-12-27)

* [bitnami/ats-mirrors] Move the parameters below `nginx` to the top level. The old parameter names are not supported
* [bitnami/ats-mirrors] Reject values that cannot work: no pods of Traffic Server, invalid networks, ports and limits, one host for two origins, both values of the PodDisruptionBudget
* [bitnami/ats-mirrors] Add the usual parameters for the container, the pods, the Service, the NetworkPolicy and the ServiceAccount
* [bitnami/ats-mirrors] Set resources for the pod of `helm test`
* [bitnami/ats-mirrors] Align the templates and the README with the Bitnami conventions

## 0.1.1 (2026-12-14)

* [bitnami/ats-mirrors] Add a package mirror in front of Apache Traffic Server
