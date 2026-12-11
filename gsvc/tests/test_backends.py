"""Unit tests for gsvc backends, parsers, mock simulation, and privilege helpers."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

# Allow running via `python3 -m unittest discover -s gsvc/tests` without installing gsvc first
GSVC_ROOT = Path(__file__).resolve().parents[1]
if str(GSVC_ROOT) not in sys.path:
    sys.path.insert(0, str(GSVC_ROOT))

from gsvc.backends import (  # noqa: E402
    MockServiceBackend,
    OpenRCBackend,
    SystemdBackend,
    detect_init_system,
    parse_rc_status,
    parse_rc_update_show,
    parse_systemctl_list_units,
    parse_systemctl_unit_files,
)
from gsvc.models import ServiceInfo  # noqa: E402
from gsvc.privilege import (  # noqa: E402
    PrivilegeError,
    atomic_write_file,
    detect_escalator,
    wrap_privileged,
)


class TestParsers(unittest.TestCase):
    def test_parse_rc_status(self) -> None:
        sample = """
Runlevel: default
 NetworkManager                                                   [  started  ]
 sshd                                                             [  started  ]
 bluetooth                                                        [  crashed  ]
 cupsd                                                            [  stopped  ]
Runlevel: boot
 zram-init                                                        [  started  ]
"""
        parsed = parse_rc_status(sample)
        self.assertEqual(parsed["NetworkManager"][0], "running")
        self.assertEqual(parsed["sshd"][0], "running")
        self.assertEqual(parsed["bluetooth"][0], "crashed")
        self.assertEqual(parsed["cupsd"][0], "stopped")
        self.assertEqual(parsed["zram-init"][0], "running")

    def test_parse_rc_update_show(self) -> None:
        sample = """
               NetworkManager |      default
                    zram-init | boot
                   tailscaled |
                         sshd | boot default
"""
        parsed = parse_rc_update_show(sample)
        self.assertEqual(parsed["NetworkManager"], ["default"])
        self.assertEqual(parsed["zram-init"], ["boot"])
        self.assertEqual(parsed["tailscaled"], [])
        self.assertEqual(parsed["sshd"], ["boot", "default"])

    def test_parse_systemctl_list_units(self) -> None:
        sample = """
NetworkManager.service loaded active   running Network Manager
bluetooth.service      loaded failed   failed  Bluetooth service
fstrim.timer           loaded active   waiting Discard unused blocks once a week
cups.socket            loaded active   listening CUPS Scheduler
foo.service            masked inactive dead    foo.service
"""
        units = parse_systemctl_list_units(sample, scope="system")
        self.assertEqual(units["NetworkManager.service"].state, "running")
        self.assertEqual(units["bluetooth.service"].state, "failed")
        self.assertEqual(units["fstrim.timer"].unit_type, "timer")
        self.assertEqual(units["cups.socket"].unit_type, "socket")
        self.assertEqual(units["foo.service"].state, "masked")

    def test_parse_systemctl_unit_files(self) -> None:
        sample = """
sshd.service           enabled         disabled
tailscaled.service     disabled        disabled
foo.service            masked          disabled
"""
        files = parse_systemctl_unit_files(sample)
        self.assertEqual(files["sshd.service"], "enabled")
        self.assertEqual(files["tailscaled.service"], "disabled")
        self.assertEqual(files["foo.service"], "masked")


class TestInitDetection(unittest.TestCase):
    def test_detect_init_system_markers(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sd = root / "sd"
            orc = root / "orc"
            sd.mkdir()
            self.assertEqual(
                detect_init_system(systemd_marker=sd, openrc_marker=orc, which_fn=lambda _: None),
                "systemd",
            )
            sd.rmdir()
            orc.mkdir()
            self.assertEqual(
                detect_init_system(systemd_marker=sd, openrc_marker=orc, which_fn=lambda _: None),
                "openrc",
            )


class TestBackends(unittest.TestCase):
    def test_openrc_command_builders(self) -> None:
        backend = OpenRCBackend()
        svc = ServiceInfo("sshd", "openrc", "running", "started", True, ["default"])
        self.assertEqual(backend.build_action_cmd(svc, "restart").argv, ["rc-service", "sshd", "restart"])
        self.assertEqual(backend.build_action_cmd(svc, "zap").argv, ["rc-service", "sshd", "zap"])
        self.assertEqual(backend.build_runlevel_cmd("sshd", "default", add=True).argv, ["rc-update", "add", "sshd", "default"])
        self.assertEqual(backend.build_runlevel_cmd("sshd", "boot", add=False).argv, ["rc-update", "del", "sshd", "boot"])
        self.assertEqual(backend.get_config_target(svc).path, Path("/etc/conf.d/sshd"))

    def test_systemd_command_builders(self) -> None:
        sys_backend = SystemdBackend(scope="system")
        svc = ServiceInfo("sshd.service", "systemd", "running", "running", True, scope="system")
        self.assertEqual(sys_backend.build_action_cmd(svc, "restart").argv, ["systemctl", "restart", "sshd.service"])
        self.assertTrue(sys_backend.build_action_cmd(svc, "mask").needs_root)
        self.assertEqual(sys_backend.build_action_cmd(svc, "daemon-reload").argv, ["systemctl", "daemon-reload"])

        usr_backend = SystemdBackend(scope="user")
        usvc = ServiceInfo("pipewire.service", "systemd", "running", "running", True, scope="user")
        cmd = usr_backend.build_action_cmd(usvc, "restart")
        self.assertEqual(cmd.argv, ["systemctl", "--user", "restart", "pipewire.service"])
        self.assertFalse(cmd.needs_root)
        self.assertFalse(usr_backend.get_config_target(usvc).needs_root)

    def test_mock_openrc_lifecycle(self) -> None:
        mock = MockServiceBackend(mode="openrc")
        svcs = {s.name: s for s in mock.list_services()}
        self.assertIn("bluetooth", svcs)
        self.assertEqual(svcs["bluetooth"].state, "crashed")

        mock.apply_demo_action("bluetooth", "zap")
        self.assertEqual(mock._services["bluetooth"].state, "stopped")

        mock.apply_demo_action("bluetooth", "start")
        self.assertEqual(mock._services["bluetooth"].state, "running")

        mock.apply_demo_runlevels("tailscaled", ["default", "boot"])
        self.assertEqual(mock._services["tailscaled"].runlevels, ["boot", "default"])
        self.assertTrue(mock._services["tailscaled"].enabled)

        target = mock.get_config_target(mock._services["sshd"])
        mock.save_config_content(target, 'sshd_opts="-D"\n')
        self.assertIn('sshd_opts="-D"', mock.read_config_content(target))

    def test_mock_systemd_scopes_and_types(self) -> None:
        mock = MockServiceBackend(mode="systemd", scope="system", unit_type="all")
        sys_names = [s.name for s in mock.list_services()]
        self.assertIn("fstrim.timer", sys_names)
        self.assertIn("cups.socket", sys_names)
        self.assertNotIn("pipewire.service", sys_names)

        mock.scope = "user"
        mock.unit_type = "service"
        usr_names = [s.name for s in mock.list_services()]
        self.assertIn("pipewire.service", usr_names)
        self.assertNotIn("sshd.service", usr_names)

        mock.apply_demo_action("sunshine.service", "start")
        self.assertEqual(mock._services["sunshine.service"].state, "running")
        mock.apply_demo_action("sunshine.service", "mask")
        self.assertEqual(mock._services["sunshine.service"].state, "masked")


class TestPrivilege(unittest.TestCase):
    def test_detect_escalator(self) -> None:
        self.assertIsNone(detect_escalator(which_fn=lambda _: None, euid_fn=lambda: 0))
        self.assertEqual(
            detect_escalator(which_fn=lambda c: "/usr/bin/sudo" if c == "sudo" else None, euid_fn=lambda: 1000),
            "sudo",
        )
        self.assertEqual(
            detect_escalator(which_fn=lambda c: "/usr/bin/doas" if c == "doas" else None, euid_fn=lambda: 1000),
            "doas",
        )
        with self.assertRaises(PrivilegeError):
            detect_escalator(which_fn=lambda _: None, euid_fn=lambda: 1000)

    def test_wrap_privileged(self) -> None:
        self.assertEqual(wrap_privileged(["rc-service", "sshd", "restart"], escalator="sudo", auto_detect=False), ["sudo", "rc-service", "sshd", "restart"])
        self.assertEqual(wrap_privileged(["rc-service", "sshd", "restart"], escalator=None, auto_detect=False), ["rc-service", "sshd", "restart"])

    def test_atomic_write_file_unprivileged(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            dst = Path(tmp) / "sub" / "override.conf"
            atomic_write_file(dst, "[Service]\nEnvironment=A=1\n", needs_root=False)
            self.assertTrue(dst.is_file())
            self.assertIn("Environment=A=1", dst.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
