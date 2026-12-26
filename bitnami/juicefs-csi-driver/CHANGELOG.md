# Changelog

## 2.0.0 (2026-12-26)

* [bitnami/juicefs-csi-driver] Align the parameters, the templates and the README with the Bitnami conventions. The old parameter names are not supported
* [bitnami/juicefs-csi-driver] Update the driver to 0.34.0 and the default mount pod image to JuiceFS 1.4.2
* [bitnami/juicefs-csi-driver] Create the PriorityClass of the mount pods
* [bitnami/juicefs-csi-driver] Pass the Secret of the volume to the expansion, which failed without it
* [bitnami/juicefs-csi-driver] Respect `allowVolumeExpansion: false`, numeric options such as `trashDays`, and StorageClasses that only have `existingSecret`
* [bitnami/juicefs-csi-driver] Use the leader election settings in the CSI sidecars, and reject more than one replica without leader election
* [bitnami/juicefs-csi-driver] Reject snapshots with `mountMode=process`, which crash the controller
* [bitnami/juicefs-csi-driver] Keep the names of the pods valid with long release names
* [bitnami/juicefs-csi-driver] Add probes, security contexts, NetworkPolicies, metrics services and a ServiceMonitor
* [bitnami/juicefs-csi-driver] Support nodes with a read-only file system, and mount pods shared by a StorageClass or a file system

## 1.2.0 (2026-12-09)

* [bitnami/juicefs-csi-driver] Add the missing csi-snapshotter sidecar

## 1.1.0 (2026-12-09)

* [bitnami/juicefs-csi-driver] Update the driver to 0.32.5, upgrade the CSI sidecars and require Kubernetes 1.34

## 1.0.0 (2026-07-22)

* [bitnami/juicefs-csi-driver] Add the chart
