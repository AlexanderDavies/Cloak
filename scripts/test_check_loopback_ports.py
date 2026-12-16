"""Tests for check-loopback-ports.py, run against real `docker compose config` output."""
import importlib.util
import pathlib
import tempfile
import unittest

HERE = pathlib.Path(__file__).parent
spec = importlib.util.spec_from_file_location("check", HERE / "check-loopback-ports.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def compose(body):
    folder = tempfile.mkdtemp()
    path = pathlib.Path(folder) / "docker-compose.yml"
    path.write_text("services:\n  a:\n    image: busybox\n" + body)
    return str(path)


class CheckLoopbackPortsTests(unittest.TestCase):
    def test_loopback_port_passes(self):
        self.assertEqual(check.main([compose('    ports: ["127.0.0.1:3000:3000"]\n')]), 0)

    def test_every_interface_fails(self):
        self.assertEqual(check.main([compose('    ports: ["3000:3000"]\n')]), 1)

    def test_container_port_only_fails(self):
        # Docker publishes it on a random host port on every interface.
        self.assertEqual(check.main([compose('    ports: ["3000"]\n')]), 1)

    def test_host_network_fails(self):
        self.assertEqual(check.main([compose("    network_mode: host\n")]), 1)

    def test_no_files_is_a_usage_error(self):
        self.assertEqual(check.main([]), 2)

    def test_invalid_compose_file_fails(self):
        self.assertEqual(check.main([str(pathlib.Path(tempfile.mkdtemp()) / "missing.yml")]), 1)


if __name__ == "__main__":
    unittest.main()
