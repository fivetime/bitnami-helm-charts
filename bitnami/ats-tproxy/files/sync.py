#!/usr/bin/env python3
"""Keep DNS and certificate of one entry in step with the rules of Traffic Server.

Nothing is configured by hand. Everything is read from the Kubernetes API:

  remap.config   ConfigMap of Traffic Server. The host on the left side of every
                 "map http://" rule is a host that Traffic Server caches
  addresses      the addresses of the Service of the entries, or ADDRESSES

and turned into:

  Certificate    dnsNames = the cached hosts (cert-manager issues it), as far as the
                 CA may sign them. One name too many, and clients reject all of it
  CA bundle      ConfigMap with the public part of all CAs, for the clients
  hosts          A/AAAA records that point the cached hosts to the entry
  servers        per-host rules: answer the host only from the hosts file, so that
                 its public AAAA and HTTPS records do not bypass the entry, and keep
                 sending its subdomains to the upstream resolvers. Cluster names go
                 to the cluster DNS, so that pods can use this DNS too

Hosts in PASSTHROUGH only get the DNS part. haproxy hands them over as they are, so
they need neither a rule nor a certificate.

Hosts in FORWARD need no rule either: haproxy decrypts them and sends them to another
Service. Their certificate is a second one that Helm asks for. They are taken over
once every entry serves it, which no pod from before the upgrade does.

DNS changes last. A host is only taken over while every entry that answers serves
a valid certificate for it. dnsmasq rereads the files on SIGHUP, and haproxy the
certificate on SIGUSR2. Every pod runs this script and computes the same result,
so there is no leader.
"""
import datetime
import ipaddress
import json
import os
import re
import signal
import socket
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

NAMESPACE = os.environ["NAMESPACE"]
ATS_NAMESPACE = os.environ.get("ATS_NAMESPACE", NAMESPACE)
REMAP_CONFIGMAP = os.environ["REMAP_CONFIGMAP"]
SERVICE = os.environ.get("SERVICE", "")  # of the entries. Its addresses are the answer of the DNS
ADDRESSES = os.environ.get("ADDRESSES", "").split()  # instead of SERVICE
CERTIFICATE = os.environ.get("CERTIFICATE", "")  # empty when somebody else looks after the certificate
PERMITTED_DOMAINS = os.environ.get("PERMITTED_DOMAINS", "").split()  # of the CA that signs. Empty: every name
CA_BUNDLE = os.environ.get("CA_BUNDLE", "")  # empty when the CA is not ours
CAS = list(filter(None, os.environ.get("CAS", "").split(",")))
CA_DIR = os.environ.get("CA_DIR", "/cas")
PEERS = os.environ["PEERS"]  # a DNS name with the addresses of all entries
PASSTHROUGH = set(os.environ.get("PASSTHROUGH", "").split())  # hosts that haproxy hands over as they are
FORWARD = set(os.environ.get("FORWARD", "").split())  # hosts that haproxy decrypts and sends to another Service
FORWARD_CERTIFICATE_FILE = os.environ.get("FORWARD_CERTIFICATE_FILE", "")  # empty when they are in CERTIFICATE_FILE
ALLOW_HTTP_ORIGINS = os.environ.get("ALLOW_HTTP_ORIGINS", "false") == "true"
CLUSTER_DOMAIN = os.environ.get("CLUSTER_DOMAIN", "cluster.local")
FORWARD_CLUSTER_DOMAIN = os.environ.get("FORWARD_CLUSTER_DOMAIN", "true") == "true"
INTERVAL = int(os.environ.get("INTERVAL", "10"))
SETTLE_SECONDS = int(os.environ.get("SETTLE_SECONDS", "300"))
OUTPUT_DIR = os.environ.get("OUTPUT_DIR", "/rules")
HEARTBEAT_FILE = os.path.join(OUTPUT_DIR, "heartbeat")  # its age tells the liveness probe that this program hangs
CERTIFICATE_FILE = os.environ.get("CERTIFICATE_FILE", "/tls/tls.crt")
HTTPS_PORT = int(os.environ.get("HTTPS_PORT", "443"))
SERVICE_ACCOUNT_DIR = os.environ.get("SERVICE_ACCOUNT_DIR", "/var/run/secrets/kubernetes.io/serviceaccount")

MAP_RULE = re.compile(r"^\s*(map|map_with_recv_port|regex_map)\s+(\S+)\s+(\S+)")
HOSTNAME = re.compile(r"^(?!-)[a-z0-9-]{1,63}(\.(?!-)[a-z0-9-]{1,63})+$")


class NotReady(Exception):
    """The inputs are incomplete or still settling. Keep the current rules."""


logged = {}


def log(level, message):
    print(f"[{level}] {message}", flush=True)


def log_change(topic, level, message):
    """Log the message unless it is the last one on this topic."""
    if logged.get(topic) != message:
        logged[topic] = message
        if message:
            log(level, message)


# --- Kubernetes API ---------------------------------------------------------

def api(path, patch=None):
    host = os.environ["KUBERNETES_SERVICE_HOST"]
    host = f"[{host}]" if ":" in host else host
    port = os.environ.get("KUBERNETES_SERVICE_PORT", "443")
    # The token is rotated, so read it every time
    with open(f"{SERVICE_ACCOUNT_DIR}/token", encoding="utf-8") as f:
        headers = {"Authorization": f"Bearer {f.read().strip()}", "Accept": "application/json"}
    body = None
    if patch is not None:
        body = json.dumps(patch).encode()
        headers["Content-Type"] = "application/merge-patch+json"
    request = urllib.request.Request(
        f"https://{host}:{port}{path}", data=body, headers=headers, method="GET" if patch is None else "PATCH")
    context = ssl.create_default_context(cafile=f"{SERVICE_ACCOUNT_DIR}/ca.crt")
    # Python 3.13 and later reject cluster CAs without certain extensions. The chain and host name are still verified
    context.verify_flags &= ~ssl.VERIFY_X509_STRICT
    with urllib.request.urlopen(request, timeout=10, context=context) as response:
        return json.load(response)


def timestamp(value):
    return datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


# --- Inputs -----------------------------------------------------------------

def is_ip(host):
    try:
        ipaddress.ip_address(host)
        return True
    except ValueError:
        return False


def parse_remap(text):
    """Return ({cached hosts}, {source: reason it is skipped}).

    The entry ends TLS and asks Traffic Server over http, so only http:// sources
    count. Cluster names already lead to Traffic Server on their own.
    """
    hosts, skipped = {}, {}
    for line in text.splitlines():
        match = MAP_RULE.match(line)
        if not match:
            continue
        kind, source, target = match.groups()
        try:
            url = urllib.parse.urlsplit(source if "://" in source else f"http://{source}")
            host, port = (url.hostname or "").rstrip("."), url.port
        except ValueError:
            host, port = "", None
        if url.scheme != "http" or port not in (None, 80) or is_ip(host) or f".{host}".endswith(f".{CLUSTER_DOMAIN}"):
            continue
        if kind == "regex_map" or not HOSTNAME.match(host):
            skipped[source] = "not a plain host name"
            continue
        # One rule with an insecure origin is enough to distrust the host
        hosts[host] = hosts.get(host, True) and target.startswith("https://")
    if not ALLOW_HTTP_ORIGINS:
        for host in [host for host, secure in hosts.items() if not secure]:
            del hosts[host]
            skipped[host] = "its origin is http://, use https:// on the right side of the rule"
    return set(hosts), skipped


def read_rules():
    """Return (hosts, skipped, time of the last change of remap.config)."""
    configmap = api(f"/api/v1/namespaces/{ATS_NAMESPACE}/configmaps/{REMAP_CONFIGMAP}")
    if "remap.config" not in configmap.get("data", {}):
        raise NotReady(f"ConfigMap {REMAP_CONFIGMAP} has no remap.config")
    meta = configmap["metadata"]
    times = [meta.get("creationTimestamp")] + [f.get("time") for f in meta.get("managedFields", [])]
    changed = max((timestamp(t) for t in times if t), default=0)
    return (*parse_remap(configmap["data"]["remap.config"]), changed)


def read_addresses():
    """Return the addresses that the cached hosts resolve to."""
    if ADDRESSES:
        return ADDRESSES
    service = api(f"/api/v1/namespaces/{NAMESPACE}/services/{SERVICE}")
    if service["spec"].get("type") == "LoadBalancer":
        ingress = service.get("status", {}).get("loadBalancer", {}).get("ingress") or []
        addresses = [i["ip"] for i in ingress if i.get("ip")]
        if not addresses and ingress:
            raise NotReady("the load balancer only has a host name, which cannot become an A record")
        if not addresses:
            raise NotReady(f"Service {SERVICE} has no load balancer address yet")
    else:
        addresses = service["spec"].get("clusterIPs") or []
    return sorted(set(addresses), key=lambda ip: (ipaddress.ip_address(ip).version, ip))


def cluster_resolvers():
    """Return the DNS servers that Kubernetes gave to this pod."""
    with open("/etc/resolv.conf", encoding="utf-8") as f:
        words = [line.split() for line in f]
    return [w[1] for w in words if len(w) > 1 and w[0] == "nameserver" and is_ip(w[1])]


# --- Certificate ------------------------------------------------------------

def permitted(host):
    """The same rule as in X.509: a domain includes its subdomains."""
    return not PERMITTED_DOMAINS or any(f".{host}".endswith(f".{domain}") for domain in PERMITTED_DOMAINS)


def sync_bundle():
    """Publish the certificates of all CAs, so that clients can trust a new one before it signs."""
    try:
        bundle = ""
        for name in CAS:
            with open(os.path.join(CA_DIR, f"{name}.crt"), encoding="utf-8") as f:
                bundle += f.read().strip() + "\n"
    except FileNotFoundError:
        raise NotReady(f"CA {name} is being issued") from None
    path = f"/api/v1/namespaces/{NAMESPACE}/configmaps/{CA_BUNDLE}"
    configmap = api(path)
    # During an update, pods with the old list of CAs must not undo the work of the new ones
    if configmap["metadata"].get("annotations", {}).get("ats-tproxy/cas") != ",".join(CAS):
        return
    if configmap.get("data", {}).get("ca.crt") != bundle:
        api(path, patch={"data": {"ca.crt": bundle}})
        log("INFO", f"ConfigMap {CA_BUNDLE} has the certificates of {len(CAS)} CAs: {' '.join(CAS)}")


def sync_certificate(names, shrink):
    """Put the names in the Certificate, and wait until it is issued.

    Names that are no longer needed stay until shrink is set: clients may still
    have the old DNS answer.
    """
    path = f"/apis/cert-manager.io/v1/namespaces/{NAMESPACE}/certificates/{CERTIFICATE}"
    certificate = api(path)
    current = certificate["spec"].get("dnsNames", [])
    if not shrink:
        names = sorted({*names, *filter(permitted, current)})
    # Not needed here, but pods with another list of passthrough may have asked for them. If
    # these pods removed them, both sides would change the certificate for ever
    names = sorted({*names, *(PASSTHROUGH & set(filter(permitted, current)))})
    if names and current != names:
        certificate = api(path, patch={"spec": {"dnsNames": names}})
        log("INFO", f"certificate {CERTIFICATE} requested for {len(names)} hosts")
    generation = certificate["metadata"].get("generation")
    for condition in certificate.get("status", {}).get("conditions", []):
        if condition["type"] == "Ready" and condition["status"] == "True" \
                and condition.get("observedGeneration", generation) == generation:
            return
    raise NotReady(f"certificate {CERTIFICATE} is being issued")


def handshake(address, context, name="localhost"):
    """Return the certificate that the entry serves for the name, as DER and, if it was verified, decoded."""
    with socket.create_connection(address, timeout=3) as connection:
        with context.wrap_socket(connection, server_hostname=name) as tls:
            return tls.getpeercert(binary_form=True), tls.getpeercert()


def unverified_context():
    context = ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    return context


def served_names(address, name="localhost"):
    """Return (names in the certificate of the entry, why clients would reject all of it or None).

    The name only matters for the hosts in FORWARD, the others are in the default certificate.

    Whether clients trust the CA cannot be known here, so the certificate is its own
    trust anchor, and the dates and the usage remain. It is fetched first, and the
    names are compared here: a handshake that fails is an error in the log of haproxy.
    """
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_flags |= ssl.VERIFY_X509_PARTIAL_CHAIN
    context.verify_flags &= ~ssl.VERIFY_X509_STRICT
    try:
        context.load_verify_locations(cadata=handshake(address, unverified_context(), name)[0])
        certificate = handshake(address, context, name)[1]
    except ssl.SSLCertVerificationError as error:
        return set(), error.verify_message
    except ssl.SSLEOFError:
        raise  # the pod is going away
    except ssl.SSLError as error:
        return set(), error.reason or str(error)
    return {value.lower() for kind, value in certificate.get("subjectAltName", ()) if kind == "DNS"}, None


def find_uncovered(hosts, entries=PEERS):
    """Return {host: reason} for the hosts that an entry has no valid certificate for."""
    if not hosts:
        return {}
    addresses = {info[4][:2] for info in socket.getaddrinfo(entries, HTTPS_PORT, type=socket.SOCK_STREAM)}
    uncovered, answered = {}, False
    for address in sorted(addresses):
        heartbeat()  # entries that do not answer take their time
        try:
            names, problem = served_names(address)
        except OSError:
            continue  # the pod is starting or stopping, so it serves no clients either
        answered = True
        for host in hosts:
            try:
                found, why = served_names(address, host) if host in FORWARD else (names, problem)
            except OSError:
                continue
            if why or not found & {host, "*." + host.split(".", 1)[1]}:
                uncovered[host] = why or "the host is not in it"
    if not answered:
        raise NotReady("no entry answers on HTTPS")
    return uncovered


def served_certificate_is_old():
    """Compare what haproxy of this pod serves with the mounted files."""
    files = {CERTIFICATE_FILE: "localhost"}
    if FORWARD and FORWARD_CERTIFICATE_FILE:
        files[FORWARD_CERTIFICATE_FILE] = min(FORWARD)
    for path, name in files.items():
        with open(path, encoding="utf-8") as f:
            wanted = ssl.PEM_cert_to_DER_cert(f.read().split("-----END CERTIFICATE-----")[0] + "-----END CERTIFICATE-----\n")
        try:
            if handshake(("127.0.0.1", HTTPS_PORT), unverified_context(), name)[0] != wanted:
                return True
        except OSError:
            return False  # not up yet, it will read the current files
    return False


# --- Outputs ----------------------------------------------------------------

def render(hosts, addresses):
    header = "# Generated by sync.py. Do not edit.\n"
    names = sorted(hosts)
    cluster = [f"server=/{CLUSTER_DOMAIN}/{ip}\n" for ip in cluster_resolvers()] if FORWARD_CLUSTER_DOMAIN else []
    return {
        "servers": header + "".join(cluster) + "".join(f"server=/{name}/\nserver=/*.{name}/#\n" for name in names),
        # Last: dnsmasq starts once this file exists
        "hosts": header + "".join(f"{ip} {name}\n" for name in names for ip in addresses),
    }


def differs(name, content):
    try:
        with open(os.path.join(OUTPUT_DIR, name), encoding="utf-8") as f:
            return f.read() != content
    except FileNotFoundError:
        return True


def published():
    """Return the cached hosts that the DNS takes over now, or None before the first pass."""
    try:
        with open(os.path.join(OUTPUT_DIR, "hosts"), encoding="utf-8") as f:
            return {line.split()[1] for line in f if not line.startswith("#")} - PASSTHROUGH
    except FileNotFoundError:
        return None


def write(name, content):
    path = os.path.join(OUTPUT_DIR, name)
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write(content)
    os.replace(path + ".tmp", path)


def processes(name):
    """Return {pid: parent pid}. The containers of the pod share one process namespace."""
    found = {}
    for pid in filter(str.isdigit, os.listdir("/proc")):
        try:
            with open(f"/proc/{pid}/stat", encoding="utf-8") as f:
                comm, rest = f.read().split("(", 1)[1].rsplit(")", 1)
            if comm == name:
                found[int(pid)] = int(rest.split()[1])
        except (FileNotFoundError, ProcessLookupError):
            continue
    return found


def send_signal(name, number):
    """Signal the top process of a program. Return False if it does not run."""
    found = processes(name)
    for pid, parent in found.items():
        if parent not in found:
            os.kill(pid, number)
    return bool(found)


def publish(hosts, addresses):
    """Write the files of dnsmasq. Return True if they changed."""
    hosts = hosts | PASSTHROUGH
    files = render(hosts, addresses)
    if not any(differs(name, content) for name, content in files.items()):
        return False
    for name, content in files.items():
        write(name, content)
    log("INFO", f"{len(hosts)} hosts resolve to {' '.join(addresses)}: {' '.join(sorted(hosts))}")
    return True


def sync():
    """Run one pass. Return True if the DNS rules changed."""
    hosts, skipped, changed = read_rules()
    for host in hosts & PASSTHROUGH:
        hosts.remove(host)
        skipped[host] = "it is in the list of passthrough"
    for host in hosts & FORWARD:
        skipped[host] = "it is in the list of forward, Traffic Server does not get it"
    hosts |= FORWARD
    for host in [host for host in hosts if not permitted(host)]:
        hosts.remove(host)
        skipped[host] = "the CA is not allowed to sign it, see permittedDomains"
    log_change("skipped", "WARN", "; ".join(f"{name} is not taken over: {why}" for name, why in sorted(skipped.items())))
    addresses = read_addresses()
    old = published()
    settling = changed + SETTLE_SECONDS > time.time()
    if old is not None and not old <= hosts:
        # A host whose rule is gone must leave the DNS at once, whatever the rest is waiting for
        publish(old & hosts, addresses)
        return True
    if CERTIFICATE:
        sync_certificate(sorted(hosts - FORWARD), shrink=changed + 2 * SETTLE_SECONDS < time.time())
        if old is None and find_uncovered(sorted(hosts), "127.0.0.1"):
            # The mounted certificate is older than the one just issued. Without this, a new pod
            # would become ready and send clients to the public addresses
            raise NotReady("waiting for the new certificate to reach this pod")
    uncovered = find_uncovered(sorted(hosts))
    log_change("uncovered", "WARN", "; ".join(
        f"{name} is not taken over, the certificate does not fit: {why}" for name, why in sorted(uncovered.items())))
    hosts -= uncovered.keys()
    waiting = set()
    if settling and old is not None:
        # The hosts in FORWARD have nothing to wait for
        waiting = hosts - old - FORWARD
        hosts -= waiting
    log_change("waiting", "INFO", f"waiting for Traffic Server to load the rules of {' '.join(sorted(waiting))}" if waiting else None)
    return publish(hosts, addresses)


def describe(error):
    if isinstance(error, urllib.error.HTTPError):
        return f"{error.url}: {error.code} {error.read(300).decode(errors='replace')}"
    return f"{type(error).__name__}: {error}"


def unfinished():
    """Is the kernel still sending to a client? ESTABLISHED, FIN_WAIT1, LAST_ACK and CLOSING."""
    for path in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            with open(path, encoding="utf-8") as f:
                lines = [line.split() for line in f][1:]
        except FileNotFoundError:
            continue
        if any(int(words[1].rsplit(":", 1)[1], 16) in (80, 443) and words[3] in ("01", "04", "09", "0B") for words in lines):
            return True
    return False


def drain():
    """Keep the pod until the clients have their last bytes.

    haproxy ends when the kernel has them. The network of the pod ends with its last container.
    """
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    while processes("haproxy") or unfinished():
        time.sleep(1)


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        run()
    except SystemExit:
        # In an isolated network the VIP is already gone, so there is nobody to wait for
        if SERVICE:
            drain()
        raise


def heartbeat():
    with open(HEARTBEAT_FILE, "w", encoding="utf-8"):
        pass


def run():
    pending = False
    while True:
        heartbeat()
        try:
            if served_certificate_is_old() and send_signal("haproxy", signal.SIGUSR2):
                log("INFO", "haproxy reloads the new certificate")
        except (OSError, ValueError) as error:
            log_change("reload", "ERROR", describe(error))
        if CA_BUNDLE:
            try:
                sync_bundle()
                logged["bundle"] = None
            except NotReady as reason:
                log_change("bundle", "INFO", str(reason))
            except (OSError, ValueError, KeyError) as error:
                log_change("bundle", "ERROR", describe(error))
        try:
            pending = sync() or pending
            logged["state"] = None
        except NotReady as reason:
            log_change("state", "INFO", f"{reason} (the current rules stay in place)")
        except (OSError, ValueError, KeyError) as error:
            log_change("state", "ERROR", f"{describe(error)} (the current rules stay in place)")
        if pending and send_signal("dnsmasq", signal.SIGHUP):
            pending = False
        time.sleep(INTERVAL)


if __name__ == "__main__":
    main()
