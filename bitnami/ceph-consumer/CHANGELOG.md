# Changelog

## 1.0.0 (2026-12-26)

* [bitnami/ceph-consumer] Do not copy the key of the administrator of Ceph to the consumer cluster. Use a user that can only check the health of Ceph
* [bitnami/ceph-consumer] Never delete StorageClasses because the provider cluster could not be read, or because an update failed
* [bitnami/ceph-consumer] Only write what has changed, and do not overwrite StorageClasses or credentials of another origin
* [bitnami/ceph-consumer] Restrict the permissions to the objects that are synchronized
* [bitnami/ceph-consumer] Align the parameters, the templates and the README with the Bitnami conventions. The old parameter names are not supported
* [bitnami/ceph-consumer] Use an image that exists, and fail when the kubeconfig is missing or invalid
* [bitnami/ceph-consumer] Remove the cleanup job, which made `helm uninstall` fail, and the parameters without effect
* [bitnami/ceph-consumer] Add a NetworkPolicy and a diagnostic mode

## 0.1.4 (2026-01-25)

* [bitnami/ceph-consumer] Add a job that removes the jobs of the CronJob before the chart is uninstalled

## 0.1.0 (2026-01-25)

* [bitnami/ceph-consumer] Add the chart
