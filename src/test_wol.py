#!/usr/bin/env python3
"""Exercise the wol CLI's file input against loopback, and send/main against a fake socket."""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from unittest import mock
import importlib.util
import io
import socket
import subprocess
import sys
import tempfile
import unittest

WOL = Path(__file__).resolve().parent / "wol.py"
spec = importlib.util.spec_from_file_location("wol", WOL)
assert spec and spec.loader
wol = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = wol
spec.loader.exec_module(wol)


class FileInputTests(unittest.TestCase):
    def test_file_accepts_compact_dotted_and_separated_addresses(self):
        with tempfile.TemporaryDirectory() as directory:
            macs = Path(directory) / "macs.txt"
            macs.write_text("001122334455\n0011.2233.4466\n\n00:11:22:33:44:77\n00-11-22-33-44-88\n")
            result = subprocess.run([sys.executable, "-I", str(WOL), "-f", str(macs), "127.0.0.1"],
                                    capture_output=True, text=True, timeout=10, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        sent = [line.split()[-1].rstrip(".") for line in result.stdout.splitlines() if line.startswith("Magic packet sent")]
        self.assertEqual(sent, ["00:11:22:33:44:55", "00:11:22:33:44:66", "00:11:22:33:44:77", "00:11:22:33:44:88"])


class FakeSocket:
    instances = []
    fail_bind_device = False

    def __init__(self, family, kind):
        self.family = family
        self.kind = kind
        self.opts = []
        self.bound = None
        self.sent = None
        self.closed = False
        FakeSocket.instances.append(self)

    def setsockopt(self, level, opt, value):
        if FakeSocket.fail_bind_device and opt == 25:
            raise OSError("device gone")
        self.opts.append((level, opt, value))

    def bind(self, address):
        self.bound = address

    def sendto(self, data, address):
        self.sent = (data, address)

    def close(self):
        self.closed = True


def fake_socket():
    FakeSocket.instances = []
    FakeSocket.fail_bind_device = False
    return mock.patch.object(wol.socket, "socket", FakeSocket)


class ParseMacTests(unittest.TestCase):
    def test_formats(self):
        want = bytes.fromhex("001122334455")
        for text in ["00:11:22:33:44:55", "00-11-22-33-44-55", "001122334455", "0011.2233.4455", " 00:11:22:33:44:55\n"]:
            self.assertEqual(wol.parse_mac(text), want, text)

    def test_invalid(self):
        for text in ["00:11:22:33:44", "00:11:22:33:44:55:66", "zz:11:22:33:44:55", "00112233445", ""]:
            with self.assertRaises(ValueError, msg=text):
                wol.parse_mac(text)


class MagicPacketTests(unittest.TestCase):
    def test_shape(self):
        packet = wol.create_magic_packet(bytes.fromhex("001122334455"))
        self.assertEqual(len(packet), 102)
        self.assertEqual(packet[:6], b"\xff" * 6)
        self.assertEqual(packet[6:], bytes.fromhex("001122334455") * 16)


class MacFileTests(unittest.TestCase):
    def test_missing_file(self):
        with redirect_stderr(StringIO()):
            self.assertIsNone(wol.get_mac_addresses_from_file("/nonexistent/macs.txt"))

    def test_no_valid_addresses(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "macs.txt"
            path.write_text("\nnot-a-mac\n")
            with redirect_stderr(StringIO()):
                self.assertIsNone(wol.get_mac_addresses_from_file(str(path)))

    def test_invalid_lines_are_skipped(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "macs.txt"
            path.write_text("bogus\n001122334455\n")
            with redirect_stderr(StringIO()):
                self.assertEqual(wol.get_mac_addresses_from_file(str(path)), [bytes.fromhex("001122334455")])


class SendTests(unittest.TestCase):
    def test_empty_packet_and_overlong_broadcast(self):
        with fake_socket(), redirect_stderr(StringIO()):
            self.assertFalse(wol.send_magic_packet(b""))
            self.assertFalse(wol.send_magic_packet(b"pkt", "255.255.255.2555"))
        self.assertEqual(FakeSocket.instances, [])

    def test_send_records_broadcast_port(self):
        with fake_socket():
            self.assertTrue(wol.send_magic_packet(b"pkt", None))
        sent = FakeSocket.instances[0]
        self.assertEqual(sent.sent, (b"pkt", ("255.255.255.255", 9)))
        self.assertEqual(sent.bound, ("", 0))
        self.assertIn((socket.SOL_SOCKET, socket.SO_BROADCAST, 1), sent.opts)
        self.assertTrue(sent.closed)

    def test_interface_darwin(self):
        with fake_socket(), mock.patch.object(sys, "platform", "darwin"), \
                mock.patch.object(wol.socket, "if_nametoindex", lambda name: 7):
            self.assertTrue(wol.send_magic_packet(b"pkt", "127.0.0.1", "en0"))
        self.assertTrue(any(opt == 25 for _level, opt, _value in FakeSocket.instances[0].opts))

    def test_interface_darwin_unknown_name_fails_closed(self):
        def missing(name):
            raise OSError("no such interface")
        with fake_socket(), mock.patch.object(sys, "platform", "darwin"), \
                mock.patch.object(wol.socket, "if_nametoindex", missing), redirect_stderr(StringIO()):
            self.assertFalse(wol.send_magic_packet(b"pkt", "127.0.0.1", "en9"))
        self.assertTrue(FakeSocket.instances[0].closed)

    def test_interface_linux(self):
        with fake_socket(), mock.patch.object(sys, "platform", "linux"), \
                mock.patch.object(wol.socket, "SO_BINDTODEVICE", 25, create=True):
            self.assertTrue(wol.send_magic_packet(b"pkt", "127.0.0.1", "en0"))
        self.assertIn((socket.SOL_SOCKET, 25, b"en0\x00"), FakeSocket.instances[0].opts)

    def test_interface_linux_failure(self):
        with fake_socket(), mock.patch.object(sys, "platform", "linux"), \
                mock.patch.object(wol.socket, "SO_BINDTODEVICE", 25, create=True), redirect_stderr(StringIO()):
            FakeSocket.fail_bind_device = True
            self.assertFalse(wol.send_magic_packet(b"pkt", "127.0.0.1", "en0"))

    def test_interface_generic_platform(self):
        with fake_socket(), mock.patch.object(sys, "platform", "win32"):
            self.assertTrue(wol.send_magic_packet(b"pkt", "127.0.0.1", "en0"))
        self.assertIn((socket.SOL_SOCKET, 25, b"en0\x00"), FakeSocket.instances[0].opts)

    def test_socket_failure(self):
        def refuse(*args):
            raise OSError("no socket")
        with mock.patch.object(wol.socket, "socket", refuse), redirect_stderr(StringIO()):
            self.assertFalse(wol.send_magic_packet(b"pkt"))


class MainTests(unittest.TestCase):
    def run_main(self, argv, send_result=True):
        sent = []

        def record(packet, broadcast=None, interface=None):
            sent.append((packet, broadcast, interface))
            return send_result

        out = StringIO()
        with mock.patch.object(sys, "argv", argv), mock.patch.object(wol, "send_magic_packet", record), \
                redirect_stdout(out), redirect_stderr(StringIO()):
            with self.assertRaises(SystemExit) as exited:
                wol.main()
        return exited.exception.code, sent, out.getvalue()

    def test_no_arguments(self):
        code, sent, _out = self.run_main(["wol"])
        self.assertEqual(code, 1)
        self.assertEqual(sent, [])

    def test_invalid_mac(self):
        code, _sent, _out = self.run_main(["wol", "bogus"])
        self.assertEqual(code, 1)

    def test_valid_mac_sends_and_reports(self):
        code, sent, out = self.run_main(["wol", "00:11:22:33:44:55"])
        self.assertEqual(code, 0)
        self.assertEqual(sent[0][1:], (None, None))
        self.assertIn("Magic packet sent to 00:11:22:33:44:55...", out)

    def test_send_failure_exits_1(self):
        code, _sent, _out = self.run_main(["wol", "00:11:22:33:44:55"], send_result=False)
        self.assertEqual(code, 1)

    def test_broadcast_and_interface_positions(self):
        _code, sent, _out = self.run_main(["wol", "00:11:22:33:44:55", "127.0.0.1", "en0"])
        self.assertEqual(sent[0][1:], ("127.0.0.1", "en0"))

    def test_non_ip_second_argument_is_not_a_broadcast(self):
        _code, sent, _out = self.run_main(["wol", "00:11:22:33:44:55", "en0"])
        self.assertEqual(sent[0][1:], (None, None))

    def test_file_missing_exits_1(self):
        code, _sent, _out = self.run_main(["wol", "-f", "/nonexistent/macs.txt"])
        self.assertEqual(code, 1)

    def test_file_with_broadcast_then_interface_takes_non_ip_as_interface(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "macs.txt"
            path.write_text("001122334455\n")
            _code, sent, _out = self.run_main(["wol", "-f", str(path), "en0"])
            self.assertEqual(sent[0][1:], (None, "en0"))
            _code, sent, _out = self.run_main(["wol", "-f", str(path), "127.0.0.1"])
            self.assertEqual(sent[0][1:], ("127.0.0.1", None))


if __name__ == "__main__":
    unittest.main()
