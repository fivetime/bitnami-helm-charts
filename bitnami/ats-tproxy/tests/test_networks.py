import importlib.util
import os
import pathlib
import unittest

os.environ.update(NAMESPACE="n", RELEASE="r", NETWORKS_CONFIGMAP="c", STATUS_CONFIGMAP="s", OWNER_DEPLOYMENT="o")
spec = importlib.util.spec_from_file_location("networks", pathlib.Path(__file__).parent.parent / "files/networks.py")
networks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(networks)


def port(*addresses):
    return {"fixed_ips": [{"ip_address": a, "subnet_id": a} for a in addresses]}


class Parse(unittest.TestCase):
    def test_values(self):
        self.assertEqual(networks.parse_network("lab", "abc\n"), {"network": "abc", "delete": False})
        self.assertEqual(
            networks.parse_network("lab", 'network: abc # Lab\natsVipV6: "FC00::0010"\nmtu: 1442\ndnsVipV4:\ndelete: true'),
            {"network": "abc", "atsVipV6": "fc00::10", "mtu": "1442", "delete": True})

    def test_errors(self):
        for name, text in (("Lab", "abc"), ("lab", ""), ("lab", "mtu: 1"), ("lab", "network: a\nvip: 1"),
                           ("lab", "network: a\natsVipV4: fc00::1"), ("lab", "network: a\natsVipV4: x"),
                           ("lab", "network: a\nmtu: big")):
            with self.subTest(text=text), self.assertRaises(networks.Invalid):
                networks.parse_network(name, text)


class Keepalived(unittest.TestCase):
    def test_dual_stack(self):
        entries = {"a": port("10.0.0.2", "fc00::2"), "b": port("10.0.0.3", "fc00::3")}
        text = networks.keepalived_config("b", entries, {"atsVipV4": "10.0.0.10", "dnsVipV4": "10.0.0.11", "atsVipV6": "fc00::10"})
        self.assertIn("unicast_src_ip fc00::3\n  unicast_peer {\n    fc00::2\n", text)
        self.assertIn("virtual_ipaddress {\n    fc00::10/128\n  }", text)
        self.assertIn("virtual_ipaddress_excluded {\n    10.0.0.10/32\n    10.0.0.11/32\n  }", text)
        self.assertEqual(text.count("{"), text.count("}"))

    def test_ipv4_only(self):
        text = networks.keepalived_config("a", {"a": port("10.0.0.2"), "b": port("10.0.0.3")}, {"atsVipV4": "10.0.0.10"})
        self.assertNotIn("native_ipv6", text)
        self.assertNotIn("excluded", text)


if __name__ == "__main__":
    unittest.main()
