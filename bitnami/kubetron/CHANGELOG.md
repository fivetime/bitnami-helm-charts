# Changelog

## 2.0.2 (2026-12-31)

* [bitnami/kubetron] Update kubetron to b2cfe99. A pod with a second interface waits until its port is bound to the node, and a slot of a pool names the node of the pod only after Neutron has accepted it

## 2.0.1 (2026-12-31)

* [bitnami/kubetron] Update kubetron to c50e32b. A pod on a claim that is already bound gets its network without the delay of about 40 seconds, and a pod created together with its claim gets the DNS servers of the subnet

## 2.0.0 (2026-12-30)

The parameters are not compatible with 1.x. See the section "Upgrading" of the README.

* [bitnami/kubetron] Remove the aggregated API server and its etcd. Current managers do not start with it, as it does not serve NetworkPortPool
* [bitnami/kubetron] Align the CRDs, the RBAC, the webhooks and the arguments of the manager with kubetron 604c67e
* [bitnami/kubetron] Use an image tag that exists. The default of 1.0.1 was never published
* [bitnami/kubetron] Add `controller.keyPrefix`, `controller.privilegedRole`, `controller.region`, `controller.dnsZone`, `controller.probeHelperImage` and the parameters `kubezoo.*`
* [bitnami/kubetron] Issue the certificate of cert-manager from a lasting CA, so that a renewal does not interrupt the webhooks
* [bitnami/kubetron] Add `webhook.certificate.existingSecret`
* [bitnami/kubetron] Do not block the API server from the webhooks when `networkPolicy.allowExternal` is false, and allow Keystone and Neutron when `networkPolicy.allowExternalEgress` is false
* [bitnami/kubetron] Enable the startup probe, so that a slow Keystone does not make the manager restart
* [bitnami/kubetron] Keep the replicas on different nodes after an update
* [bitnami/kubetron] Use the given or the `default` ServiceAccount when `serviceAccount.create` is false
* [bitnami/kubetron] Reject invalid values before the installation
* [bitnami/kubetron] Remove the parameters of Octavia, which kubetron does not use any more
* [bitnami/kubetron] Use the common chart of this repository
* [bitnami/kubetron] Rewrite the README, which now includes DEPLOY.md
