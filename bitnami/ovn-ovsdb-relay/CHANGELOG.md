# Changelog

## 1.0.0 (2026-12-30)

`topologySpreadPreset` was removed. See the section "Upgrading" of the README.

* [bitnami/ovn-ovsdb-relay] Do not admit every source when `networkPolicy.allowExternal` is false and no selector is set
* [bitnami/ovn-ovsdb-relay] Stop ovsdb-server cleanly, after the Service no longer sends new clients to it. It crashed on SIGTERM before. Add `preStopSleepSeconds`
* [bitnami/ovn-ovsdb-relay] Replace `topologySpreadPreset` with `topologySpreadConstraints`, and document `matchLabelKeys`, without which both replicas can end up in the same domain after an update
* [bitnami/ovn-ovsdb-relay] Add `service.labels`
* [bitnami/ovn-ovsdb-relay] Reject addresses and listeners without a port, and key sizes that ECDSA does not support
* [bitnami/ovn-ovsdb-relay] Use the common chart of this repository
* [bitnami/ovn-ovsdb-relay] Rewrite the README

## 0.2.0 (2026-12-24)

* [bitnami/ovn-ovsdb-relay] Add topologySpreadPreset to spread replicas over a node label

## 0.1.0 (2026-12-21)

* [bitnami/ovn-ovsdb-relay] New chart: OVSDB relays in front of an existing OVN Northbound or Southbound raft cluster
