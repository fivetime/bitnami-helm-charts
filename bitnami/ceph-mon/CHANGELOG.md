# Changelog

## 2.0.0 (2026-12-26)

* [bitnami/ceph-mon] Run all monitors in one StatefulSet, and restart them one by one in an update. See the README for the migration
* [bitnami/ceph-mon] Make a monitor ready only when it is in the quorum, so that updates and evictions wait for it
* [bitnami/ceph-mon] Add `replicaCount`, `podManagementPolicy`, `minReadySeconds` and `service.headless.annotations`
* [bitnami/ceph-mon] Reject a different order of the monitors in an upgrade

## 1.0.0 (2026-12-26)

* [bitnami/ceph-mon] Align the parameters, the templates and the README with the Bitnami conventions. The old parameter names are not supported
* [bitnami/ceph-mon] Update the monitors one by one with `updateStrategy.type=OnDelete`. An upgrade restarted all of them at the same time
* [bitnami/ceph-mon] Open port 6789 when msgr1 is enabled, and remove `monPort`, which did not change the port of the monitor
* [bitnami/ceph-mon] Add a PodDisruptionBudget and a priority class
* [bitnami/ceph-mon] Reject duplicate names and addresses, and keep the names of the objects unique with long release names
* [bitnami/ceph-mon] Accept the addresses of the existing monitors as parameters, for deployments in another Kubernetes cluster
* [bitnami/ceph-mon] Run the monitors without root, and start over when the creation of the data directory was interrupted
* [bitnami/ceph-mon] Do not run the init containers in diagnostic mode
* [bitnami/ceph-mon] Pass `extraArgs` to the monitor without a shell
* [bitnami/ceph-mon] Add configurable probes, security contexts, a ServiceAccount and a NetworkPolicy

## 0.2.1 (2026-12-09)

* [bitnami/ceph-mon] Update Ceph to v20.2.5

## 0.2.0 (2026-09-05)

* [bitnami/ceph-mon] Support IPv6 addresses

## 0.1.0 (2026-08-18)

* [bitnami/ceph-mon] Add the chart
