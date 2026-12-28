# Changelog

## 2.0.0 (2026-12-28)

Several parameters were removed. See the section "Upgrading" of the README.

* [bitnami/ovs-cni] Replace the plugins on the node in one step, because writing to a running plugin fails with "Text file busy"
* [bitnami/ovs-cni] Report the pods as ready after a few seconds instead of a minute, and update 10% of the nodes at the same time
* [bitnami/ovs-cni] Do not run the containers in privileged mode
* [bitnami/ovs-cni] Do not use the network of the host, so that the NetworkPolicy works. Add `hostNetwork` and `dnsPolicy`
* [bitnami/ovs-cni] Remove permissions that are not used, and add `rbac.rules`
* [bitnami/ovs-cni] Adapt the probes to `marker.healthCheckInterval`
* [bitnami/ovs-cni] Allow the connection to the OVS database over TCP in the NetworkPolicy
* [bitnami/ovs-cni] Use diagnostic mode if the marker is disabled too
* [bitnami/ovs-cni] Add parameters for the resources of the init container, extra arguments and the termination grace period
* [bitnami/ovs-cni] Remove parameters without effect
* [bitnami/ovs-cni] Reject values that cannot work
* [bitnami/ovs-cni] Fix the examples and the uninstallation in the README
* [bitnami/ovs-cni] Align the templates and the README with the Bitnami conventions

## 1.0.1 (2026-12-17)

* [bitnami/ovs-cni] Use the official image, v0.40.0 has the OvnPort fix

## 1.0.0 (2026-05-27)

* [bitnami/ovs-cni] Add the chart
