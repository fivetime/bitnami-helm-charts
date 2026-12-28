# Changelog

## 2.0.0 (2026-12-28)

Several parameters have new names. See the section "Upgrading" of the README.

* [bitnami/userspace-cni] Do not use the network of the host, so that the NetworkPolicy works and the metrics are not open on every node
* [bitnami/userspace-cni] Replace the plugin on the node in one step, so that no pod starts with an incomplete file
* [bitnami/userspace-cni] Keep a valid token in the kubeconfig during updates, and stop with an error if it cannot be written
* [bitnami/userspace-cni] Restart the restore daemon if the runtime directory of VPP was deleted on the host
* [bitnami/userspace-cni] Mount the runtime directory of VPP at the same path as on the host, because the daemon compares the paths
* [bitnami/userspace-cni] Remove permissions that are not used, and add `rbac.rules` to the default rules instead of replacing them
* [bitnami/userspace-cni] Add a Service, a ServiceMonitor and a PrometheusRule for the metrics of the restore daemon
* [bitnami/userspace-cni] Add the common parameters for the restore daemon, its log level and its grace for unused interfaces
* [bitnami/userspace-cni] Add parameters for the resources of the init container, the probes and the termination grace period
* [bitnami/userspace-cni] Remove parameters that have no use for a DaemonSet
* [bitnami/userspace-cni] Restart the pods if the script changes
* [bitnami/userspace-cni] Use diagnostic mode for all containers
* [bitnami/userspace-cni] Reject values that cannot work
* [bitnami/userspace-cni] Document the NetworkAttachmentDefinition, including the path of the kubeconfig
* [bitnami/userspace-cni] Align the templates and the README with the Bitnami conventions

## 1.0.0 (2026-06-18)

* [bitnami/userspace-cni] Add the chart
