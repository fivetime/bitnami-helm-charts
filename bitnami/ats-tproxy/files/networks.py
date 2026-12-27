#!/usr/bin/env python3
"""Give isolated OVN networks an entry to Traffic Server.

Reads a ConfigMap with one key for each network. The value is the network ID, or
"field: value" lines:

  network             ID of the Neutron network (required)
  atsVipV4, atsVipV6  address that the cached hosts resolve to in this network
  dnsVipV4, dnsVipV6  address of the DNS, by default the same as atsVip
  mtu                 by default the one of the Neutron network
  delete              true: remove everything, the addresses included

For every network it keeps in place
  in Neutron     a security group, one port for each VIP and one for each entry
  in Kubernetes  a NetworkAttachmentDefinition, a ConfigMap and two Deployments
                 (a and b), filled in from the template that the chart renders

The two entries share the VIPs with keepalived, so they need neither a router nor
a load balancer in the network. Pods may move: the port ID in the annotation
decides where OVN sends the traffic. This program is not in the data path. If it
stops, the entries keep working.

Caution is built in:
  - A network that is no longer listed loses its pods, but keeps its addresses.
    Only "delete: true" gives them back, since the clients know them by heart.
  - A missing ConfigMap or an invalid entry changes nothing.
  - In Neutron it only touches what carries its own tag.
"""
import hashlib
import ipaddress
import json
import os
import re
import signal
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

NAMESPACE = os.environ["NAMESPACE"]
RELEASE = os.environ["RELEASE"]  # prefix of all names
NETWORKS_CONFIGMAP = os.environ["NETWORKS_CONFIGMAP"]
STATUS_CONFIGMAP = os.environ["STATUS_CONFIGMAP"]
OWNER_DEPLOYMENT = os.environ["OWNER_DEPLOYMENT"]
TEMPLATE = os.environ.get("TEMPLATE", "/etc/ats-networks/entry.json")
BRIDGE = os.environ.get("BRIDGE", "br-int")
INTERVAL = int(os.environ.get("INTERVAL", "30"))
HEARTBEAT_FILE = os.environ.get("HEARTBEAT_FILE", "/tmp/heartbeat")  # its age tells the liveness probe that this program hangs
SERVICE_ACCOUNT_DIR = os.environ.get("SERVICE_ACCOUNT_DIR", "/var/run/secrets/kubernetes.io/serviceaccount")

SLOTS = ("a", "b")
MANAGER = "ats-networks"
NAME = re.compile(r"^[a-z0-9]([a-z0-9-]{0,18}[a-z0-9])?$")
VIP_FIELDS = ("atsVipV4", "atsVipV6", "dnsVipV4", "dnsVipV6")
FIELDS = {"network", "mtu", "delete", *VIP_FIELDS}
LABEL = "ats-networks/network"


class Invalid(Exception):
    """The configuration cannot work. Nothing is changed."""


class Waiting(Exception):
    """A step needs time. The next pass goes on."""


def log(level, message):
    print(f"[{level}] {message}", flush=True)


def request(url, method="GET", body=None, headers=None, context=None):
    """Return (headers, JSON body)."""
    data = None if body is None else json.dumps(body).encode()
    call = urllib.request.Request(
        url, data=data, method=method, headers={"Accept": "application/json", "Content-Type": "application/json", **(headers or {})})
    with urllib.request.urlopen(call, timeout=30, context=context) as response:
        text = response.read()
        return response.headers, json.loads(text) if text else {}


# --- Configuration ----------------------------------------------------------

def parse_network(name, text):
    """Return the fields of one network."""
    if not NAME.match(name):
        raise Invalid("the name must be at most 20 lower case letters, digits and dashes")
    lines = [line.split(" #")[0].strip() for line in text.splitlines()]
    lines = [line for line in lines if line and not line.startswith("#")]
    if len(lines) == 1 and ":" not in lines[0]:
        lines = [f"network: {lines[0]}"]
    fields = {}
    for line in lines:
        key, colon, value = line.partition(":")
        key, value = key.strip(), value.strip().strip("\"'")
        if not colon or key not in FIELDS:
            raise Invalid(f"unknown field: {line}")
        if value:
            fields[key] = value
    if "network" not in fields:
        raise Invalid("network is missing")
    for key in VIP_FIELDS:
        if key in fields:
            try:
                address = ipaddress.ip_address(fields[key])
            except ValueError as error:
                raise Invalid(f"{key}: {error}") from error
            if address.version != int(key[-1]):
                raise Invalid(f"{key}: {address} is not an IPv{key[-1]} address")
            fields[key] = str(address)
    if "mtu" in fields and not fields["mtu"].isdigit():
        raise Invalid("mtu must be a number")
    fields["delete"] = fields.get("delete", "false").lower() == "true"
    return fields


# --- Kubernetes -------------------------------------------------------------

class Kubernetes:
    KINDS = {
        "ConfigMap": ("v1", f"/api/v1/namespaces/{NAMESPACE}/configmaps"),
        "Deployment": ("apps/v1", f"/apis/apps/v1/namespaces/{NAMESPACE}/deployments"),
        "NetworkAttachmentDefinition": (
            "k8s.cni.cncf.io/v1", f"/apis/k8s.cni.cncf.io/v1/namespaces/{NAMESPACE}/network-attachment-definitions"),
    }

    def __init__(self):
        host = os.environ["KUBERNETES_SERVICE_HOST"]
        self.url = f"https://{f'[{host}]' if ':' in host else host}:{os.environ.get('KUBERNETES_SERVICE_PORT', '443')}"
        self.owner = None

    def call(self, path, method="GET", body=None, content_type="application/json"):
        with open(f"{SERVICE_ACCOUNT_DIR}/token", encoding="utf-8") as f:
            token = f.read().strip()
        context = ssl.create_default_context(cafile=f"{SERVICE_ACCOUNT_DIR}/ca.crt")
        # Python 3.13 and later reject cluster CAs without certain extensions
        context.verify_flags &= ~ssl.VERIFY_X509_STRICT
        return request(self.url + path, method, body, {"Authorization": f"Bearer {token}", "Content-Type": content_type}, context)[1]

    def get(self, kind, name):
        try:
            return self.call(f"{self.KINDS[kind][1]}/{name}")
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            raise

    def list(self, kind, selector):
        return self.call(f"{self.KINDS[kind][1]}?{urllib.parse.urlencode({'labelSelector': selector})}")["items"]

    def apply(self, kind, name, content, network=None):
        """Server-side apply. Uninstalling the chart removes the object with its owner."""
        if not self.owner:
            owner = self.get("Deployment", OWNER_DEPLOYMENT)
            self.owner = {"apiVersion": "apps/v1", "kind": "Deployment", "name": OWNER_DEPLOYMENT, "uid": owner["metadata"]["uid"]}
        version, path = self.KINDS[kind]
        body = {"apiVersion": version, "kind": kind, **content}
        meta = body["metadata"] = {**content.get("metadata", {}), "name": name, "ownerReferences": [self.owner]}
        meta["labels"] = {**meta.get("labels", {}), "app.kubernetes.io/managed-by": MANAGER, "ats-networks/release": RELEASE}
        if network:
            meta["labels"][LABEL] = network
        return self.call(f"{path}/{name}?fieldManager={MANAGER}&force=true", "PATCH", body, "application/apply-patch+yaml")

    def delete(self, kind, name):
        try:
            self.call(f"{self.KINDS[kind][1]}/{name}", "DELETE", {"propagationPolicy": "Foreground"})
        except urllib.error.HTTPError as error:
            if error.code != 404:
                raise


# --- Neutron ----------------------------------------------------------------

class Neutron:
    """The few calls needed here, with the usual OS_* variables."""

    def __init__(self):
        self.token, self.url, self.renew = None, None, 0
        ca = os.environ.get("OS_CACERT_DATA")
        self.context = ssl.create_default_context(cadata=ca) if ca else None

    def login(self):
        env = os.environ.get
        if env("OS_APPLICATION_CREDENTIAL_ID"):
            auth = {"identity": {"methods": ["application_credential"], "application_credential": {
                "id": env("OS_APPLICATION_CREDENTIAL_ID"), "secret": env("OS_APPLICATION_CREDENTIAL_SECRET")}}}
        else:
            auth = {
                "identity": {"methods": ["password"], "password": {"user": {
                    "name": os.environ["OS_USERNAME"], "password": os.environ["OS_PASSWORD"],
                    "domain": {"name": env("OS_USER_DOMAIN_NAME", "Default")}}}},
                "scope": {"project": {
                    "name": os.environ["OS_PROJECT_NAME"], "domain": {"name": env("OS_PROJECT_DOMAIN_NAME", "Default")}}}}
        base = os.environ["OS_AUTH_URL"].rstrip("/")
        base = base if base.endswith("/v3") else base + "/v3"
        headers, body = request(f"{base}/auth/tokens", "POST", {"auth": auth}, context=self.context)
        interface, region = env("OS_INTERFACE", "public").removesuffix("URL"), env("OS_REGION_NAME")
        urls = [endpoint["url"] for service in body["token"]["catalog"] if service["type"] == "network"
                for endpoint in service["endpoints"]
                if endpoint["interface"] == interface and region in (None, "", endpoint["region_id"])]
        if not urls:
            raise Invalid(f"the OpenStack catalog has no {interface} endpoint for the network service")
        self.url = urls[0].rstrip("/").removesuffix("/v2.0") + "/v2.0"
        self.token, self.renew = headers["X-Subject-Token"], time.time() + 1800

    def call(self, path, method="GET", body=None):
        if time.time() > self.renew:
            self.login()
        try:
            return request(self.url + path, method, body, {"X-Auth-Token": self.token}, self.context)[1]
        except urllib.error.HTTPError as error:
            if error.code == 401:
                self.renew = 0
            raise

    def find(self, kind, **filters):
        return self.call(f"/{kind}?{urllib.parse.urlencode(filters)}")[kind.replace("-", "_")]

    def create(self, kind, **fields):
        one = kind[:-1].replace("-", "_")
        return self.call(f"/{kind}", "POST", {one: fields})[one]

    def update(self, kind, ident, **fields):
        self.call(f"/{kind}/{ident}", "PUT", {kind[:-1]: fields})

    def tag(self, kind, ident, tags):
        self.call(f"/{kind}/{ident}/tags", "PUT", {"tags": tags})

    def delete(self, kind, ident):
        try:
            self.call(f"/{kind}/{ident}", "DELETE")
        except urllib.error.HTTPError as error:
            if error.code != 404:
                raise


def own_tag(name):
    return f"ats-networks:{NAMESPACE}/{RELEASE}:{name}"


def prefixed(name, *parts):
    return "-".join((RELEASE, "net", name, *parts))


def read_network(neutron, fields):
    """Return (mtu, {4: subnet, 6: subnet}) and check that the addresses fit."""
    try:
        network = neutron.call(f"/networks/{fields['network']}")["network"]
    except urllib.error.HTTPError as error:
        if error.code == 404:
            raise Invalid(f"network {fields['network']} does not exist, or the credential cannot see it") from error
        raise
    subnets = {}
    for subnet in sorted(neutron.find("subnets", network_id=network["id"]), key=lambda s: s["id"]):
        wanted = [ipaddress.ip_address(fields[k]) for k in VIP_FIELDS if k in fields and int(k[-1]) == subnet["ip_version"]]
        fits = all(ip in ipaddress.ip_network(subnet["cidr"]) for ip in wanted)
        if fits:
            subnets.setdefault(subnet["ip_version"], subnet)
    for key in VIP_FIELDS:
        if key in fields and int(key[-1]) not in subnets:
            raise Invalid(f"{key}: no subnet of the network contains {fields[key]}")
    if not subnets:
        raise Invalid("the network has no subnet")
    mtu = int(fields.get("mtu") or network["mtu"])
    if mtu > network["mtu"]:
        raise Invalid(f"mtu {mtu} is larger than the {network['mtu']} of the network")
    return mtu, subnets


def ensure_security_group(neutron, name, subnets):
    """DNS, HTTP and HTTPS in from the network, VRRP between the entries, nothing else."""
    tag = own_tag(name)
    groups = neutron.find("security-groups", tags=tag)
    if groups:
        group = groups[0]
    else:
        group = neutron.create("security-groups", name=prefixed(name), description="Entry of Traffic Server, made by ats-networks")
        neutron.tag("security-groups", group["id"], [tag])
        log("INFO", f"{name}: security group created")
    wanted = set()
    for version, subnet in subnets.items():
        for protocol, port in (("tcp", 53), ("udp", 53), ("tcp", 80), ("tcp", 443)):
            wanted.add(("ingress", f"IPv{version}", protocol, port, subnet["cidr"], None))
        for direction in ("ingress", "egress"):
            wanted.add((direction, f"IPv{version}", "112", None, None, group["id"]))
    current = {}
    for rule in neutron.find("security-group-rules", security_group_id=group["id"]):
        protocol = "112" if rule["protocol"] in ("vrrp", "112") else rule["protocol"]
        current[(rule["direction"], rule["ethertype"], protocol, rule["port_range_min"],
                 rule["remote_ip_prefix"], rule["remote_group_id"])] = rule["id"]
    for direction, ethertype, protocol, port, prefix, remote in sorted(wanted - current.keys(), key=str):
        neutron.create("security-group-rules", security_group_id=group["id"], direction=direction, ethertype=ethertype,
                       protocol=protocol, port_range_min=port, port_range_max=port, remote_ip_prefix=prefix, remote_group_id=remote)
    for key in current.keys() - wanted:
        neutron.delete("security-group-rules", current[key])
    return group["id"]


def create_port(neutron, name, role, fields, fixed_ips, **extra):
    try:
        port = neutron.create("ports", network_id=fields["network"], name=prefixed(name, role), fixed_ips=fixed_ips,
                              description="Entry of Traffic Server, made by ats-networks", **extra)
    except urllib.error.HTTPError as error:
        if error.code == 409:
            raise Invalid(f"{role}: {json.loads(error.read())['NeutronError']['message']}") from error
        raise
    try:
        neutron.tag("ports", port["id"], [own_tag(name), f"role:{role}"])
    except OSError:
        neutron.delete("ports", port["id"])  # without its tag it would block the address forever
        raise
    log("INFO", f"{name}: port {role} has {' '.join(ip['ip_address'] for ip in port['fixed_ips'])}")
    return port


def ensure_ports(neutron, name, fields, subnets, group, remembered):
    """Return (vips {field: address}, entry ports {slot: port}, ports that are no longer needed)."""
    ports = {}
    for port in neutron.find("ports", network_id=fields["network"], tags=own_tag(name)):
        role = next((t[5:] for t in port["tags"] if t.startswith("role:")), port["id"])
        ports.setdefault(role, []).append(port)
    vips, keep = {}, set()
    for version in sorted(subnets):
        for kind in ("ats", "dns"):
            key, role = f"{kind}VipV{version}", f"vip-{kind}-v{version}"
            shared = vips.get(f"atsVipV{version}")
            if kind == "dns" and fields.get(key, shared) == shared:
                vips[key] = shared
                continue
            address = fields.get(key)
            port = next((p for p in ports.get(role, []) if address in (None, p["fixed_ips"][0]["ip_address"])), None)
            if not port:
                fixed = {"subnet_id": subnets[version]["id"]}
                # The address from before, if somebody removed the port
                address = address or remembered.get(key)
                if address and ipaddress.ip_address(address) in ipaddress.ip_network(subnets[version]["cidr"]):
                    fixed["ip_address"] = address
                port = create_port(neutron, name, role, fields, [fixed], security_groups=[group])
            vips[key] = port["fixed_ips"][0]["ip_address"]
            keep.add(port["id"])
    pairs = [{"ip_address": ip} for ip in sorted(set(vips.values()))]
    entries = {}
    for slot in SLOTS:
        port = next(iter(ports.get(f"entry-{slot}", [])), None)
        if port and {ip["subnet_id"] for ip in port["fixed_ips"]} != {s["id"] for s in subnets.values()}:
            raise Invalid(f"the subnets of the network changed, remove the Neutron port {port['name']} to go on")
        if not port:
            port = create_port(neutron, name, f"entry-{slot}", fields, [{"subnet_id": s["id"]} for s in subnets.values()],
                               security_groups=[group], allowed_address_pairs=pairs)
        elif {p["ip_address"].split("/")[0] for p in port["allowed_address_pairs"]} != {p["ip_address"] for p in pairs} \
                or port["security_groups"] != [group]:
            neutron.update("ports", port["id"], allowed_address_pairs=pairs, security_groups=[group])
        entries[slot] = port
        keep.add(port["id"])
    return vips, entries, [p["id"] for same in ports.values() for p in same if p["id"] not in keep]


def delete_neutron(neutron, name):
    for port in neutron.find("ports", tags=own_tag(name)):
        neutron.delete("ports", port["id"])
    for group in neutron.find("security-groups", tags=own_tag(name)):
        neutron.delete("security-groups", group["id"])


# --- Entries ----------------------------------------------------------------

def by_version(port):
    return {ipaddress.ip_address(ip["ip_address"]).version: ip for ip in port["fixed_ips"]}


def keepalived_config(slot, entries, vips):
    """Both entries have the same priority, so a repaired one does not take the VIPs back.

    An entry that cannot reach Traffic Server, or whose DNS or HTTPS is dead, loses to a
    better one. If both are in the same state nothing moves.
    """
    own, peer = by_version(entries[slot]), by_version(entries["b" if slot == "a" else "a"])
    version = max(own)
    addresses = sorted(set(vips.values()))
    line = "    {}/{}\n".format
    main = "".join(line(ip, 128 if ":" in ip else 32) for ip in addresses if ipaddress.ip_address(ip).version == version)
    other = "".join(line(ip, 128 if ":" in ip else 32) for ip in addresses if ipaddress.ip_address(ip).version != version)
    return f"""global_defs {{
  router_id entry-{slot}
  script_user root
  enable_script_security
  vrrp_garp_master_refresh 30
}}
vrrp_script local {{
  script "/usr/bin/timeout 2 /usr/bin/bash /etc/entry/check.sh local"
  interval 2
  timeout 3
  fall 2
  rise 2
  weight -50
}}
vrrp_script ats {{
  script "/usr/bin/timeout 2 /usr/bin/bash /etc/entry/check.sh ats"
  interval 2
  timeout 3
  fall 2
  rise 2
  weight -20
}}
vrrp_instance entry {{
  state BACKUP
  interface net1
  virtual_router_id 51
  priority 150
  advert_int 1
  version 3
{"  native_ipv6" + chr(10) if version == 6 else ""}  unicast_src_ip {own[version]["ip_address"]}
  unicast_peer {{
    {peer[version]["ip_address"]}
  }}
  virtual_ipaddress {{
{main}  }}
{"  virtual_ipaddress_excluded {" + chr(10) + other + "  }" + chr(10) if other else ""}  track_script {{
    local
    ats
  }}
}}
"""


def render_entry(template, name, slot, port, subnets, vips):
    """Fill in the Deployment that the chart rendered."""
    values = {
        "__NAME__": prefixed(name, slot), "__NETWORK__": name, "__SLOT__": slot, "__CONFIGMAP__": prefixed(name),
        "__ADDRESSES__": " ".join(vips[k] for k in ("atsVipV4", "atsVipV6") if k in vips),
    }
    text = template
    for key, value in values.items():
        text = text.replace(key, value)
    deployment = json.loads(text)
    ips = [f"{ip['ip_address']}/{ipaddress.ip_network(subnets[v]['cidr']).prefixlen}" for v, ip in sorted(by_version(port).items())]
    annotations = deployment["spec"]["template"]["metadata"].setdefault("annotations", {})
    annotations["k8s.v1.cni.cncf.io/networks"] = json.dumps([{
        "name": prefixed(name), "interface": "net1", "ips": ips, "mac": port["mac_address"], "cni-args": {"OvnPort": port["id"]}}])
    return deployment


def available(deployment):
    status = deployment.get("status", {})
    return status.get("observedGeneration") == deployment["metadata"]["generation"] \
        and status.get("updatedReplicas") == 1 and status.get("availableReplicas") == 1


def ensure_entries(kubernetes, name, mtu, subnets, entries, vips, template):
    """Apply the objects, one entry at a time. Return True when both work."""
    kubernetes.apply("NetworkAttachmentDefinition", prefixed(name), {
        "metadata": {"annotations": {"k8s.v1.cni.cncf.io/resourceName": f"ovs-cni.network.kubevirt.io/{BRIDGE}"}},
        "spec": {"config": json.dumps({
            "cniVersion": "0.3.1", "type": "ovs", "bridge": BRIDGE, "mtu": mtu,
            "capabilities": {"ips": True, "mac": True}, "ipam": {"type": "static"}})}}, name)
    config = {f"keepalived-{slot}.conf": keepalived_config(slot, entries, vips) for slot in SLOTS}
    kubernetes.apply("ConfigMap", prefixed(name), {"data": config}, name)
    current = {slot: kubernetes.get("Deployment", prefixed(name, slot)) for slot in SLOTS}
    for slot, other in (("a", "b"), ("b", "a")):
        wanted = render_entry(template, name, slot, entries[slot], subnets, vips)
        digest = hashlib.sha256(json.dumps([wanted, config[f"keepalived-{slot}.conf"], mtu], sort_keys=True).encode()).hexdigest()[:16]
        wanted["spec"]["template"]["metadata"]["annotations"]["ats-networks/config"] = digest
        wanted.setdefault("metadata", {}).setdefault("annotations", {})["ats-networks/config"] = digest
        old = current[slot]
        if old and old["metadata"].get("annotations", {}).get("ats-networks/config") != digest:
            # It restarts now. The other one has to carry the VIPs meanwhile
            if available(old) and current[other] and not available(current[other]):
                raise Waiting(f"entry {slot} is updated once entry {other} works")
            log("INFO", f"{name}: updating entry {slot}")
        elif not old:
            log("INFO", f"{name}: creating entry {slot}")
        current[slot] = kubernetes.apply("Deployment", prefixed(name, slot), wanted, name)
    return all(available(d) for d in current.values())


def delete_entries(kubernetes, name):
    """Return True when the pods are gone."""
    selector = f"ats-networks/release={RELEASE},{LABEL}={name}"
    left = 0
    for kind in ("Deployment", "ConfigMap", "NetworkAttachmentDefinition"):
        for item in kubernetes.list(kind, selector):
            left += kind == "Deployment"
            kubernetes.delete(kind, item["metadata"]["name"])
    return not left


# --- Main loop --------------------------------------------------------------

def parse_status(text):
    return dict(line.split(": ", 1) for line in (text or "").splitlines() if ": " in line)


def sync_network(kubernetes, neutron, name, text, old):
    """Bring one network in line. Return its status."""
    fields = parse_network(name, text)
    if fields["delete"]:
        if not delete_entries(kubernetes, name):
            raise Waiting("the entries are stopping")
        delete_neutron(neutron, name)
        return {"state": "Deleted", "message": "you can remove it from the configuration"}
    if old.get("network") not in (None, fields["network"]):
        raise Invalid(f"the name belongs to network {old['network']}, use another name or delete that one first")
    mtu, subnets = read_network(neutron, fields)
    group = ensure_security_group(neutron, name, subnets)
    vips, entries, unused = ensure_ports(neutron, name, fields, subnets, group, old)
    status = {"network": fields["network"], **vips}
    old.update(status)  # keep the addresses in the status even if a later step fails
    with open(TEMPLATE, encoding="utf-8") as f:
        ready = ensure_entries(kubernetes, name, mtu, subnets, entries, vips, f.read())
    if ready:
        # Only now: until the entries run with the new addresses they use the old ones
        for port in unused:
            neutron.delete("ports", port)
    return {**status, "state": "Ready" if ready else "Creating", "message": "" if ready else "the entries are starting"}


def heartbeat():
    with open(HEARTBEAT_FILE, "w", encoding="utf-8"):
        pass


def describe(error):
    if isinstance(error, urllib.error.HTTPError):
        return f"{error.code} {error.url}: {error.read(400).decode(errors='replace')}"
    return f"{type(error).__name__}: {error}"


def sync(kubernetes, neutron, seen):
    config = kubernetes.get("ConfigMap", NETWORKS_CONFIGMAP)
    if config is None:
        log("ERROR", f"ConfigMap {NETWORKS_CONFIGMAP} does not exist, nothing is changed")
        return
    networks = config.get("data") or {}
    stored = (kubernetes.get("ConfigMap", STATUS_CONFIGMAP) or {}).get("data") or {}
    result = {}
    for name in sorted(networks.keys() | stored.keys()):
        heartbeat()
        old = parse_status(stored.get(name))
        addresses = {k: v for k, v in old.items() if k == "network" or k in VIP_FIELDS}
        try:
            if name in networks:
                status = sync_network(kubernetes, neutron, name, networks[name], addresses)
            elif old.get("state") == "Deleted":
                continue
            else:
                delete_entries(kubernetes, name)
                if not addresses and not neutron.find("ports", tags=own_tag(name)):
                    delete_neutron(neutron, name)  # it never worked, so there is nothing to keep
                    continue
                status = {**addresses, "state": "Stopped", "message": "not in the configuration, the addresses are kept"}
        except Waiting as reason:
            status = {**addresses, "state": "Updating", "message": str(reason)}
        except Invalid as reason:
            status = {**addresses, "state": "Error", "message": f"{reason} (existing entries stay as they are)"}
        except (OSError, ValueError, KeyError) as error:
            status = {**addresses, "state": "Error", "message": describe(error)}
        status["message"] = " ".join(status["message"].split())
        result[name] = "".join(f"{k}: {v}\n" for k, v in status.items() if v)
        if seen.get(name) != result[name]:
            log("ERROR" if status["state"] == "Error" else "INFO", f"{name}: {', '.join(result[name].splitlines())}")
        seen[name] = result[name]
    if result != stored:
        kubernetes.apply("ConfigMap", STATUS_CONFIGMAP, {"data": result})


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    kubernetes, neutron, seen = Kubernetes(), Neutron(), {}
    while True:
        heartbeat()
        try:
            sync(kubernetes, neutron, seen)
        except (OSError, ValueError, KeyError) as error:
            log("ERROR", describe(error))
        time.sleep(INTERVAL)


if __name__ == "__main__":
    main()
