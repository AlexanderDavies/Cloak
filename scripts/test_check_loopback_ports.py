"""Tests for check-loopback-ports.py, run against real `docker compose config` output."""
import contextlib
import importlib.util
import io
import pathlib
import tempfile
import unittest

HERE = pathlib.Path(__file__).parent
spec = importlib.util.spec_from_file_location("check", HERE / "check-loopback-ports.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class CheckLoopbackPortsTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)
        quiet = contextlib.redirect_stdout(io.StringIO())
        quiet.__enter__()
        self.addCleanup(quiet.__exit__, None, None, None)

    def compose(self, body):
        path = self.folder / "docker-compose.yml"
        path.write_text("services:\n  a:\n    image: busybox\n" + body)
        return str(path)

    def test_loopback_port_passes(self):
        self.assertEqual(check.main([self.compose('    ports: ["127.0.0.1:3000:3000"]\n')]), 0)

    def test_every_interface_fails(self):
        self.assertEqual(check.main([self.compose('    ports: ["3000:3000"]\n')]), 1)

    def test_container_port_only_fails(self):
        # Docker publishes it on a random host port on every interface.
        self.assertEqual(check.main([self.compose('    ports: ["3000"]\n')]), 1)

    def test_host_network_fails(self):
        self.assertEqual(check.main([self.compose("    network_mode: host\n")]), 1)

    def test_no_files_is_a_usage_error(self):
        self.assertEqual(check.main([]), 2)

    def test_invalid_compose_file_fails(self):
        self.assertEqual(check.main([str(self.folder / "missing.yml")]), 1)


if __name__ == "__main__":
    unittest.main()
