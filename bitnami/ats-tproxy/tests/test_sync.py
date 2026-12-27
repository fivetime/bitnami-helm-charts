"""python3 -m unittest discover tests"""
import importlib.util
import os
import pathlib
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import unittest
from unittest import mock

os.environ.update(NAMESPACE="n", REMAP_CONFIGMAP="r", PEERS="p", ADDRESSES="10.0.0.1 fd00::1", CERTIFICATE="c")
spec = importlib.util.spec_from_file_location("sync", pathlib.Path(__file__).parent.parent / "files/sync.py")
sync = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sync)
sync.HEARTBEAT_FILE = os.devnull  # /rules only exists in the pod


class Remap(unittest.TestCase):
    def test_hosts(self):
        hosts, skipped = sync.parse_remap("""
# map http://comment.org/ https://comment.org/
map http://a.org/x/ https://a.org/x/ @strategy=s
map http://plain.org/ http://plain.org/
map http://mixed.org/a https://mixed.org/a
map http://mixed.org/b http://mixed.org/b
map https://tls.org/ https://tls.org/
map http://m.mirrors.cluster.local/ https://a.org/
map http://10.0.0.1/ https://a.org/
map http://port.org:8080/ https://a.org/
regex_map http://(.*).b.org/ https://$1.b.org/
""")
        self.assertEqual(hosts, {"a.org"})
        self.assertEqual(set(skipped), {"plain.org", "mixed.org", "http://(.*).b.org/"})


class Heartbeat(unittest.TestCase):
    def test_file_is_touched(self):
        with tempfile.TemporaryDirectory() as directory, mock.patch.object(sync, "HEARTBEAT_FILE", f"{directory}/heartbeat"):
            sync.heartbeat()
            os.utime(sync.HEARTBEAT_FILE, (0, 0))
            sync.heartbeat()
            self.assertGreater(os.stat(sync.HEARTBEAT_FILE).st_mtime, time.time() - 60)


class Sync(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.names, self.certificates, self.bad, self.own_bad = {"a.org", "b.org"}, [], {}, {}
        self.changed = 0
        for name, value in {
                "OUTPUT_DIR": directory.name, "cluster_resolvers": lambda: ["10.96.0.10"],
                "read_rules": lambda: (set(self.names), {}, self.changed),
                "sync_certificate": lambda names, shrink: self.certificates.append((names, shrink)),
                "find_uncovered": self.find_uncovered}.items():
            patch = mock.patch.object(sync, name, value)
            patch.start()
            self.addCleanup(patch.stop)

    def find_uncovered(self, names, entries="peers"):
        return {n: "bad" for n in names if n in (self.own_bad if entries == "127.0.0.1" else self.bad)}

    def test_new_pod_waits_for_its_own_certificate(self):
        self.own_bad = {"b.org"}
        with self.assertRaises(sync.NotReady):
            sync.sync()
        self.assertIsNone(sync.published())  # dnsmasq does not start yet
        self.own_bad, self.bad = {}, {"b.org"}  # another pod must not block this one
        sync.sync()
        self.assertEqual(sync.published(), {"a.org"})

    def test_first_pass_publishes_at_once(self):
        self.changed = time.time()
        self.assertTrue(sync.sync())
        self.assertEqual(sync.published(), {"a.org", "b.org"})
        self.assertFalse(sync.sync())

    def test_new_host_waits_and_removed_host_does_not(self):
        sync.sync()
        self.names, self.changed = {"a.org", "c.org"}, time.time()
        self.certificates.clear()
        sync.sync()
        self.assertEqual(sync.published(), {"a.org"})
        self.assertEqual(self.certificates, [])  # the DNS goes first
        sync.sync()
        self.assertEqual(sync.published(), {"a.org"})
        self.assertEqual(self.certificates, [(["a.org", "c.org"], False)])
        self.changed = time.time() - sync.SETTLE_SECONDS - 1
        sync.sync()
        self.assertEqual(sync.published(), {"a.org", "c.org"})
        self.changed = 0
        sync.sync()
        self.assertTrue(self.certificates[-1][1])

    def test_uncovered_host_is_withdrawn(self):
        sync.sync()
        self.bad = {"b.org"}
        sync.sync()
        self.assertEqual(sync.published(), {"a.org"})

    def test_ca_decides_which_hosts_are_taken_over(self):
        self.names = {"a.org", "x.a.org", "nota.org", "b.org"}
        with mock.patch.object(sync, "PERMITTED_DOMAINS", ["a.org"]):
            sync.sync()
        self.assertEqual(self.certificates[0][0], ["a.org", "x.a.org"])
        self.assertEqual(sync.published(), {"a.org", "x.a.org"})

    def test_passthrough_needs_neither_rule_nor_certificate(self):
        with mock.patch.object(sync, "PASSTHROUGH", {"b.org", "m.org"}):
            sync.sync()
            self.assertEqual(self.certificates[0][0], ["a.org"])
            self.assertEqual(sync.published(), {"a.org"})
            self.names = set()  # a rule that goes takes nothing else along
            sync.sync()
            sync.sync()
        self.assertEqual(sync.published(), {"b.org", "m.org"})

    def test_forward_needs_no_rule_and_has_its_own_certificate(self):
        self.names = {"a.org", "f.org"}  # a rule for it changes nothing
        with mock.patch.object(sync, "FORWARD", {"f.org", "g.org"}):
            sync.sync()
            self.assertEqual(self.certificates[0][0], ["a.org"])
            self.assertEqual(sync.published(), {"a.org", "f.org", "g.org"})
            self.bad = {"g.org"}  # a pod from before the upgrade does not serve it
            sync.sync()
            self.assertEqual(sync.published(), {"a.org", "f.org"})

    def test_forward_does_not_wait_for_traffic_server(self):
        sync.sync()
        self.names, self.changed = {"a.org", "b.org", "c.org"}, time.time()
        with mock.patch.object(sync, "FORWARD", {"f.org"}):
            sync.sync()
        self.assertEqual(sync.published(), {"a.org", "b.org", "f.org"})

    def test_new_pod_waits_for_its_forward_certificate(self):
        self.own_bad = {"f.org"}
        with mock.patch.object(sync, "FORWARD", {"f.org"}), self.assertRaises(sync.NotReady):
            sync.sync()
        self.assertIsNone(sync.published())

    def test_rules_of_dnsmasq(self):
        files = sync.render({"a.org"}, ["10.0.0.1", "fd00::1"])
        self.assertIn("10.0.0.1 a.org\nfd00::1 a.org\n", files["hosts"])
        self.assertIn("server=/cluster.local/10.96.0.10\nserver=/a.org/\nserver=/*.a.org/#\n", files["servers"])


class Certificate(unittest.TestCase):
    def request(self, names, current, passthrough):
        """Return the names that the Certificate has afterwards."""
        spec = {"dnsNames": current}

        def api(path, patch=None):
            spec.update((patch or {}).get("spec", {}))
            return {"metadata": {"generation": 1}, "spec": dict(spec),
                    "status": {"conditions": [{"type": "Ready", "status": "True", "observedGeneration": 1}]}}
        with mock.patch.multiple(sync, api=api, PASSTHROUGH=passthrough):
            sync.sync_certificate(names, shrink=True)
        return spec["dnsNames"]

    def test_pods_with_and_without_passthrough_agree(self):
        self.assertEqual(self.request(["a.org"], ["a.org", "old.org"], {"m.org"}), ["a.org"])
        names = self.request(["a.org", "m.org"], ["a.org"], set())
        self.assertEqual(names, ["a.org", "m.org"])
        self.assertEqual(self.request(["a.org"], names, {"m.org"}), names)


class ServedCertificate(unittest.TestCase):
    """A real TLS server with certificates made by openssl."""

    def serve(self, *options):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        pem = os.path.join(directory.name, "t.pem")
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=x", "-keyout", pem + "k",
                        "-out", pem, "-addext", "basicConstraints=critical,CA:FALSE", *options], check=True, capture_output=True)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(pem, pem + "k")
        listener = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(listener.close)
        self.failures = []

        def run():
            while True:
                try:
                    connection, _ = listener.accept()
                except OSError:
                    return
                try:
                    with context.wrap_socket(connection, server_side=True) as tls:
                        tls.recv(1)
                except ssl.SSLError as error:
                    self.failures.append(error.reason)
                except OSError:
                    pass
        threading.Thread(target=run, daemon=True).start()
        return mock.patch.object(sync, "HTTPS_PORT", listener.getsockname()[1])

    def test_names(self):
        with self.serve("-days", "9", "-addext", "subjectAltName=DNS:a.org,DNS:*.b.org"):
            found = sync.find_uncovered(["a.org", "x.b.org", "b.org", "x.y.b.org", "c.org"], "127.0.0.1")
        self.assertEqual(set(found), {"b.org", "x.y.b.org", "c.org"})
        self.assertEqual(self.failures, [])  # nothing for the log of haproxy

    def test_wrong_usage_is_rejected(self):
        with self.serve("-days", "9", "-addext", "subjectAltName=DNS:a.org", "-addext", "extendedKeyUsage=clientAuth"):
            self.assertIn("a.org", sync.find_uncovered(["a.org"], "127.0.0.1"))

    def test_expired_is_rejected(self):
        with self.serve("-not_before", "20200101000000Z", "-not_after", "20200201000000Z", "-addext", "subjectAltName=DNS:a.org"):
            self.assertIn("expired", sync.find_uncovered(["a.org"], "127.0.0.1")["a.org"])


class ForwardCertificate(unittest.TestCase):
    """A server with a default certificate, and another one for the hosts in FORWARD."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        contexts = {}
        for name in ("a.org", "f.org"):
            pem = os.path.join(directory.name, name)
            subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=x", "-keyout", pem + "k",
                            "-out", pem, "-days", "9", "-addext", "basicConstraints=critical,CA:FALSE",
                            "-addext", f"subjectAltName=DNS:{name}"], check=True, capture_output=True)
            contexts[name] = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            contexts[name].load_cert_chain(pem, pem + "k")
        self.files = {name: os.path.join(directory.name, name) for name in contexts}

        def choose(tls, name, _):
            if name in self.second:
                tls.context = contexts["f.org"]
        contexts["a.org"].sni_callback = choose
        self.second = {"f.org"}
        listener = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(listener.close)

        def run():
            while True:
                try:
                    connection, _ = listener.accept()
                except OSError:
                    return
                try:
                    with contexts["a.org"].wrap_socket(connection, server_side=True) as tls:
                        tls.recv(1)
                except OSError:
                    pass
        threading.Thread(target=run, daemon=True).start()
        patch = mock.patch.multiple(sync, HTTPS_PORT=listener.getsockname()[1], FORWARD={"f.org"})
        patch.start()
        self.addCleanup(patch.stop)

    def test_asked_for_by_name(self):
        self.assertEqual(sync.find_uncovered(["a.org", "f.org"], "127.0.0.1"), {})

    def test_entry_without_it_does_not_count(self):
        self.second = set()
        self.assertEqual(set(sync.find_uncovered(["a.org", "f.org"], "127.0.0.1")), {"f.org"})

    def test_reload_when_either_file_changed(self):
        with mock.patch.multiple(sync, CERTIFICATE_FILE=self.files["a.org"], FORWARD_CERTIFICATE_FILE=self.files["f.org"]):
            self.assertFalse(sync.served_certificate_is_old())
        with mock.patch.multiple(sync, CERTIFICATE_FILE=self.files["a.org"], FORWARD_CERTIFICATE_FILE=self.files["a.org"]):
            self.assertTrue(sync.served_certificate_is_old())


class Bundle(unittest.TestCase):
    def run_with(self, files, annotation):
        with tempfile.TemporaryDirectory() as directory:
            for name in files:
                pathlib.Path(directory, f"{name}.crt").write_text(f"{name}\n")
            calls = []
            def api(path, patch=None):
                calls.append(patch)
                return {"metadata": {"annotations": {"ats-tproxy/cas": annotation}}}
            with mock.patch.multiple(sync, CA_DIR=directory, CAS=["old", "new"], CA_BUNDLE="b", api=api):
                sync.sync_bundle()
            return [patch for patch in calls if patch]

    def test_all_cas_or_nothing(self):
        self.assertEqual(self.run_with(["old", "new"], "old,new"), [{"data": {"ca.crt": "old\nnew\n"}}])
        with self.assertRaises(sync.NotReady):
            self.run_with(["old"], "old,new")

    def test_pod_with_another_list_keeps_out(self):
        self.assertEqual(self.run_with(["old", "new"], "new"), [])


if __name__ == "__main__":
    unittest.main()
