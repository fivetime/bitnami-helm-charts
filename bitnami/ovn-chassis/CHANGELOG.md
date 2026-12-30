# Changelog

## 2.0.0 (2026-12-30)

Some parameters have new names or were removed. See "Upgrading" in the README.

* [bitnami/ovn-chassis] Fix `extraEnvVars` and `extraVolumeMounts`, which could not be rendered
* [bitnami/ovn-chassis] Fix the pull secrets of the Open vSwitch image, which had no effect
* [bitnami/ovn-chassis] Fix `openvswitch.runPath`, which only changed some of the paths
* [bitnami/ovn-chassis] Stop all processes cleanly. They crashed when a pod was deleted
* [bitnami/ovn-chassis] Update the pods only when they are deleted, and set no resource limits by default, because both interrupt the network of the node
* [bitnami/ovn-chassis] Use `image` for ovn-controller and `openvswitch.image` for Open vSwitch, and remove `ovn.image`
* [bitnami/ovn-chassis] Remove `ovn.systemID` and `ovn.encapAddress`, which gave all nodes the same identity, and the unprotected `openvswitch.ptcpPort`
* [bitnami/ovn-chassis] Reject values that cannot work
* [bitnami/ovn-chassis] Add the diagnostic mode, more probes, the node affinity preset and other common parameters
* [bitnami/ovn-chassis] Use a read-only root filesystem
* [bitnami/ovn-chassis] Align the templates and the README with the Bitnami conventions
