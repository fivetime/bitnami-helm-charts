# Changelog

## 2.0.0 (2026-12-26)

* [bitnami/dockerd] Align the parameters with the Bitnami conventions and fix hostInit without hostCli

## 1.7.1 (2026-12-09)

* [bitnami/dockerd] Update Docker to 29.8.2

## 1.7.0 (2026-09-18)

* [bitnami/dockerd] Put docker-init on the node for docker run --init

## 1.6.0 (2026-09-15)

* [bitnami/dockerd] Add an optional TCP listener with mutual TLS

## 1.5.0 (2026-09-14)

* [bitnami/dockerd] Label metrics with their node, and checksum only daemon.json content

## 1.4.3 (2026-09-14)

* [bitnami/dockerd] Stop the dind wrapper from rewriting the node's root cgroup

## 1.4.2 (2026-09-14)

* [bitnami/dockerd] Correct which image tags ship dockerd, and reject the ones that don't

## 1.4.1 (2026-09-14)

* [bitnami/dockerd] Update Docker to 29.8.0

## 1.4.0 (2026-09-14)

* [bitnami/dockerd] Mount Docker's default plugin directories by default

## 1.3.0 (2026-09-07)

* [bitnami/dockerd] Add metrics, and publish ports without docker-proxy

## 1.2.0 (2026-09-07)

* [bitnami/dockerd] Let the node's docker group reach the socket

## 1.1.0 (2026-09-07)

* [bitnami/dockerd] Allow daemon.json to come from an existing ConfigMap

## 1.0.0 (2026-09-07)

* [bitnami/dockerd] Deliver the Docker daemon to nodes as a DaemonSet
