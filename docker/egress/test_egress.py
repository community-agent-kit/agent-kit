"""Unit-тест логики kit-egress (запускается внутри образа kit-egress)."""
import contextlib
import io
import json
import unittest

import egress

ALLOW = {"api.example.com", "auth.example.com"}
MASKS = {"*.example.org", "opencode.test"}


class TestDecide(unittest.TestCase):
    def check(self, target, ok, reason=""):
        host, port = egress.parse_authority(target)
        self.assertEqual(egress.decide(host, port, ALLOW), (ok, reason), target)

    def test_exact_host_allowed(self):
        self.check("api.example.com:443", True)

    def test_case_and_trailing_dot_normalized(self):
        self.check("API.Example.COM.:443", True)
        self.check("api.example.com..:443", True)

    def test_not_listed(self):
        self.check("evil.example.com:443", False, "not-allowed")

    def test_no_wildcard_suffix_match(self):
        self.check("x.api.example.com:443", False, "not-allowed")
        self.check("example.com:443", False, "not-allowed")
        self.check("api.example.com.evil.net:443", False, "not-allowed")

    def test_mask_subdomains(self):
        for t in ("a.example.org:443", "x.y.example.org:443", "opencode.test:443"):
            host, port = egress.parse_authority(t)
            self.assertEqual(egress.decide(host, port, MASKS), (True, ""), t)

    def test_mask_outside_denied(self):
        for t in ("example.org:443", "example.org.evil.net:443", "evilexample.org:443", "a.opencode.test:443", "xopencode.test:443"):
            host, port = egress.parse_authority(t)
            self.assertEqual(egress.decide(host, port, MASKS), (False, "not-allowed"), t)
        host, port = egress.parse_authority("a.example.org:80")
        self.assertEqual(egress.decide(host, port, MASKS), (False, "port"))

    def test_port_only_443(self):
        self.check("api.example.com:80", False, "port")
        self.check("api.example.com:8443", False, "port")

    def test_ip_literals_denied(self):
        self.check("1.1.1.1:443", False, "ip-literal")
        self.check("127.0.0.1:443", False, "ip-literal")

    def test_unparsable_targets(self):
        self.assertIsNone(egress.parse_authority("[::1]:443"))
        self.assertIsNone(egress.parse_authority("api.example.com"))
        self.assertIsNone(egress.parse_authority("a:b:443"))
        self.assertIsNone(egress.parse_authority("api.example.com:abc"))

    def test_bad_host_characters(self):
        host, port = egress.parse_authority("a_b$.example.com:443")
        self.assertEqual(egress.decide(host, port, ALLOW), (False, "bad-host"))


class TestInternal(unittest.TestCase):
    def test_internal_names_denied(self):
        for t in ("host.docker.internal:443", "localhost:443", "intranet:443", "a.localhost:443", "printer.local:443",
                  "x.internal:443", "metadata.google.internal:443"):
            host, port = egress.parse_authority(t)
            self.assertEqual(egress.decide(host, port, ALLOW | {host}), (False, "internal-name"), t)

    def test_internal_names_blocked_in_log(self):
        self.assertTrue(egress.blocks("log", "internal-name"))
        self.assertTrue(egress.blocks("log", "private-address"))

    def test_public_names_not_internal(self):
        for h in ("api.example.com", "locals.example.com", "internal.example.com"):
            self.assertFalse(egress.is_internal_name(h), h)

    def test_addresses_public_ok(self):
        self.assertEqual(egress.check_addresses(["8.8.8.8", "2606:4700:4700::1111"]), ("8.8.8.8", ""))

    def test_addresses_non_public_denied(self):
        for a in ("10.0.0.1", "172.17.0.2", "192.168.1.1", "127.0.0.1", "::1", "169.254.169.254", "fe80::1%eth0",
                  "100.64.0.1", "0.0.0.0", "fd00::1", "::ffff:10.0.0.1", "::ffff:127.0.0.1", "224.0.0.1",
                  "64:ff9b::a00:1", "64:ff9b::7f00:1", "64:ff9b::a9fe:a9fe"):
            self.assertEqual(egress.check_addresses(["8.8.8.8", a]), (None, "private-address"), a)

    def test_addresses_nat64_public_ok(self):
        self.assertEqual(egress.check_addresses(["64:ff9b::808:808"]), ("64:ff9b::808:808", ""))

    def test_addresses_empty_or_garbage(self):
        self.assertEqual(egress.check_addresses([])[0], None)
        self.assertEqual(egress.check_addresses(["not-an-ip"]), (None, "private-address"))


class TestBlocks(unittest.TestCase):
    def test_enforce_blocks_everything(self):
        for reason in ("not-allowed", "ip-literal", "port", "bad-host", "over-limit"):
            self.assertTrue(egress.blocks("enforce", reason), reason)

    def test_log_passes_only_not_allowed(self):
        self.assertFalse(egress.blocks("log", "not-allowed"))
        for reason in ("ip-literal", "port", "bad-host"):
            self.assertTrue(egress.blocks("log", reason), reason)


class TestAllowFile(unittest.TestCase):
    def test_comments_and_blank(self):
        text = "# c\n\napi.example.com  # x\n  auth.example.com\n"
        self.assertEqual(egress.load_allow(text), ALLOW)

    def test_mask_accepted(self):
        self.assertEqual(egress.load_allow("*.example.org\nopencode.test  # точное имя\n"), MASKS)

    def test_bad_lines_rejected(self):
        for bad in ("*\n", "*.com\n", "a*.example.com\n", "a.*.example.com\n", "**.example.com\n", "*.Example.com\n",
                    "Api.example.com\n", "localhost\n", "a b.example.com\n"):
            with self.assertRaises(ValueError, msg=bad):
                egress.load_allow(bad)


class TestDenyCause(unittest.TestCase):
    def test_cause_by_reason(self):
        self.assertEqual(egress.deny_cause("over-limit"), "over_limit")
        for reason in ("not-allowed", "port", "ip-literal", "method", "private-address", "resolve-fail"):
            self.assertEqual(egress.deny_cause(reason), "not_allowed", reason)

    def test_deny_line_has_cause(self):
        proxy = egress.Proxy(ALLOW, "enforce", 0)
        for reason, cause in (("over-limit", "over_limit"), ("not-allowed", "not_allowed")):
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                proxy.deny(host="x.example.com", port=443, reason=reason)
            row = json.loads(buf.getvalue().strip().splitlines()[-1])
            self.assertEqual(row["event"], "deny")
            self.assertEqual(row["reason"], reason)
            self.assertEqual(row["cause"], cause)


if __name__ == "__main__":
    unittest.main()
