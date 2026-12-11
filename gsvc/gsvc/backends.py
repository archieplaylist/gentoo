"""Service manager backends for OpenRC, systemd, and interactive demo mode."""

from __future__ import annotations

import abc
import os
import re
import shutil
import subprocess
from pathlib import Path

from .models import CommandSpec, ConfigFileTarget, ServiceInfo
from .privilege import atomic_write_file, wrap_privileged

DEFAULT_OPENRC_RUNLEVELS = ["default", "boot", "sysinit", "shutdown", "nonetwork"]


def detect_init_system(
    *,
    systemd_marker: Path = Path("/run/systemd/system"),
    openrc_marker: Path = Path("/run/openrc"),
    which_fn=shutil.which,
) -> str:
    """Auto-detect the active init system ('systemd' or 'openrc')."""
    if systemd_marker.is_dir():
        return "systemd"
    if openrc_marker.is_dir():
        return "openrc"
    if which_fn("rc-service"):
        return "openrc"
    if which_fn("systemctl"):
        return "systemd"
    return "openrc"


# ---------------------------------------------------------------------------
# Pure Parsers (unit-testable without live OpenRC / systemd)
# ---------------------------------------------------------------------------

_RC_RUNLEVEL_RE = re.compile(r"^Runlevel:\s+(\S+)")
_RC_SVC_LINE_RE = re.compile(r"^\s+(\S+)\s+\[\s+(.+?)\s+\]\s*$")


def _normalize_openrc_state(raw_state: str) -> str:
    token = raw_state.strip().lower().split()[0] if raw_state.strip() else "stopped"
    if token == "started":
        return "running"
    if token in ("crashed", "failed"):
        return "crashed"
    if token == "inactive":
        return "inactive"
    return "stopped"


def parse_rc_status(output: str) -> dict[str, tuple[str, str]]:
    """Parse `rc-status -a` output into {service_name: (normalized_state, raw_state)}."""
    results: dict[str, tuple[str, str]] = {}
    for line in output.splitlines():
        if _RC_RUNLEVEL_RE.match(line):
            continue
        m = _RC_SVC_LINE_RE.match(line)
        if m:
            svc_name = m.group(1)
            raw_state = m.group(2).strip()
            results[svc_name] = (_normalize_openrc_state(raw_state), raw_state)
    return results


def parse_rc_update_show(output: str) -> dict[str, list[str]]:
    """Parse `rc-update show -v` output into {service_name: [runlevels]}."""
    mapping: dict[str, list[str]] = {}
    for line in output.splitlines():
        if "|" not in line:
            continue
        left, right = line.split("|", 1)
        svc = left.strip()
        if not svc:
            continue
        runlevels = [r.strip() for r in right.strip().split() if r.strip()]
        mapping[svc] = runlevels
    return mapping


def _extract_unit_type(unit_name: str) -> str:
    for suffix in (".service", ".timer", ".socket"):
        if unit_name.endswith(suffix):
            return suffix.lstrip(".")
    return "service"


def parse_systemctl_list_units(output: str, *, scope: str = "system") -> dict[str, ServiceInfo]:
    """Parse `systemctl list-units --all --no-legend --no-pager --plain` output."""
    units: dict[str, ServiceInfo] = {}
    for raw_line in output.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(None, 4)
        if len(parts) < 4:
            continue
        name, load_state, active_state, sub_state = parts[:4]
        desc = parts[4] if len(parts) > 4 else ""
        if load_state == "masked":
            norm_state = "masked"
        elif active_state == "active":
            norm_state = "running"
        elif active_state == "failed":
            norm_state = "failed"
        elif active_state == "inactive":
            norm_state = "stopped"
        else:
            norm_state = active_state

        units[name] = ServiceInfo(
            name=name,
            backend="systemd",
            state=norm_state,
            sub_state=sub_state,
            enabled=False,
            unit_type=_extract_unit_type(name),
            scope=scope,
            description=desc,
        )
    return units


def parse_systemctl_unit_files(output: str) -> dict[str, str]:
    """Parse `systemctl list-unit-files --no-legend --no-pager` into {unit: state}."""
    mapping: dict[str, str] = {}
    for raw_line in output.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split()
        if len(parts) >= 2:
            mapping[parts[0]] = parts[1]
    return mapping


# ---------------------------------------------------------------------------
# Abstract Backend Interface
# ---------------------------------------------------------------------------


class ServiceBackend(abc.ABC):
    """Abstract interface shared by OpenRCBackend, SystemdBackend, and MockServiceBackend."""

    backend_name: str = "openrc"
    is_demo: bool = False

    def __init__(self, *, scope: str = "system", unit_type: str = "service") -> None:
        self.scope = scope
        self.unit_type = unit_type

    @abc.abstractmethod
    def list_services(self) -> list[ServiceInfo]:
        """Return all discovered services/units."""

    @abc.abstractmethod
    def get_status_detail(self, svc: ServiceInfo) -> str:
        """Return verbose status output for the detail pane."""

    @abc.abstractmethod
    def get_logs(self, svc: ServiceInfo, lines: int = 200) -> str:
        """Return recent log lines for the given service."""

    @abc.abstractmethod
    def get_definition(self, svc: ServiceInfo) -> str:
        """Return unit file / init script + conf.d text for inspection."""

    @abc.abstractmethod
    def get_config_target(self, svc: ServiceInfo) -> ConfigFileTarget:
        """Return the editable configuration file target for this service."""

    def read_config_content(self, target: ConfigFileTarget) -> str:
        """Read current content of an editable config target (or its default template)."""
        if target.path.is_file():
            try:
                return target.path.read_text(encoding="utf-8", errors="replace")
            except OSError:
                pass
        return target.default_content

    def save_config_content(self, target: ConfigFileTarget, content: str) -> None:
        """Atomically write edited config content (with sudo/doas if required)."""
        atomic_write_file(
            target.path,
            content,
            mode="0644",
            needs_root=target.needs_root,
        )
        if target.reload_daemon and self.backend_name == "systemd":
            argv = ["systemctl"]
            if self.scope == "user":
                argv.append("--user")
            argv.append("daemon-reload")
            cmd = wrap_privileged(argv) if target.needs_root else argv
            subprocess.run(cmd, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    @abc.abstractmethod
    def build_action_cmd(self, svc: ServiceInfo, action: str) -> CommandSpec:
        """Build a CommandSpec for start/stop/restart/reload/zap/enable/disable/mask/unmask."""

    def list_runlevels(self) -> list[str]:
        """Return available OpenRC runlevels (empty on systemd)."""
        return []

    def build_runlevel_cmd(self, svc_name: str, runlevel: str, add: bool) -> CommandSpec:
        """Build an OpenRC rc-update add/del command."""
        raise NotImplementedError("Runlevels are only supported on OpenRC.")


# ---------------------------------------------------------------------------
# OpenRC Backend
# ---------------------------------------------------------------------------


def _run_capture(argv: list[str], timeout: int = 10) -> tuple[int, str]:
    try:
        proc = subprocess.run(
            argv,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=timeout,
            check=False,
        )
        return proc.returncode, proc.stdout
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, str(exc)


class OpenRCBackend(ServiceBackend):
    """Live OpenRC backend using rc-status, rc-update, rc-service, /etc/init.d, and /etc/conf.d."""

    backend_name = "openrc"

    def __init__(
        self,
        *,
        init_d: Path = Path("/etc/init.d"),
        conf_d: Path = Path("/etc/conf.d"),
        runlevels_dir: Path = Path("/etc/runlevels"),
    ) -> None:
        super().__init__(scope="system", unit_type="service")
        self.init_d = init_d
        self.conf_d = conf_d
        self.runlevels_dir = runlevels_dir

    def list_runlevels(self) -> list[str]:
        found: list[str] = []
        if self.runlevels_dir.is_dir():
            for p in sorted(self.runlevels_dir.iterdir()):
                if p.is_dir():
                    found.append(p.name)
        for rl in DEFAULT_OPENRC_RUNLEVELS:
            if rl not in found:
                found.append(rl)
        return found

    def list_services(self) -> list[ServiceInfo]:
        _, status_out = _run_capture(["rc-status", "-a"])
        _, update_out = _run_capture(["rc-update", "show", "-v"])

        states = parse_rc_status(status_out)
        runlevels_map = parse_rc_update_show(update_out)

        all_names = set(states.keys()) | set(runlevels_map.keys())
        if self.init_d.is_dir():
            for entry in self.init_d.iterdir():
                if entry.is_file() and os.access(entry, os.X_OK) and not entry.name.startswith("."):
                    all_names.add(entry.name)

        services: list[ServiceInfo] = []
        for name in sorted(all_names):
            norm_state, raw_state = states.get(name, ("stopped", "stopped"))
            rls = runlevels_map.get(name, [])
            desc = self._read_init_description(name)
            services.append(
                ServiceInfo(
                    name=name,
                    backend="openrc",
                    state=norm_state,
                    sub_state=raw_state,
                    enabled=len(rls) > 0,
                    runlevels=rls,
                    unit_type="service",
                    scope="system",
                    description=desc,
                )
            )
        return services

    def _read_init_description(self, name: str) -> str:
        script = self.init_d / name
        if not script.is_file():
            return ""
        try:
            for line in script.read_text(encoding="utf-8", errors="replace").splitlines()[:30]:
                m = re.match(r'^description=["\']?(.+?)["\']?\s*$', line.strip())
                if m:
                    return m.group(1)
        except OSError:
            pass
        return ""

    def get_status_detail(self, svc: ServiceInfo) -> str:
        _, out = _run_capture(["rc-service", svc.name, "status"])
        rls = ", ".join(svc.runlevels) if svc.runlevels else "none"
        header = (
            f"Service   : {svc.name}\n"
            f"Backend   : OpenRC\n"
            f"State     : {svc.state} ({svc.sub_state or svc.state})\n"
            f"Runlevels : {rls}\n"
            f"Config    : {self.conf_d / svc.name}\n"
            f"Init      : {self.init_d / svc.name}\n"
        )
        if svc.description:
            header += f"Desc      : {svc.description}\n"
        return f"{header}\n--- rc-service {svc.name} status ---\n{out.strip() or '(no output)'}"

    def get_logs(self, svc: ServiceInfo, lines: int = 200) -> str:
        candidates = [
            Path(f"/var/log/{svc.name}.log"),
            Path(f"/var/log/{svc.name}/{svc.name}.log"),
            Path("/var/log/rc.log"),
            Path("/var/log/messages"),
        ]
        chunks: list[str] = []
        for log_path in candidates:
            if log_path.is_file():
                try:
                    raw_lines = log_path.read_text(encoding="utf-8", errors="replace").splitlines()
                    if log_path.name in ("rc.log", "messages"):
                        matched = [ln for ln in raw_lines if svc.name in ln][-lines:]
                    else:
                        matched = raw_lines[-lines:]
                    if matched:
                        chunks.append(f"=== {log_path} (last {len(matched)} matching lines) ===\n" + "\n".join(matched))
                except OSError as exc:
                    chunks.append(f"=== {log_path} (unreadable: {exc}) ===")
        if not chunks:
            _, status_out = _run_capture(["rc-service", svc.name, "status"])
            return (
                f"No log files found for '{svc.name}' under /var/log/.\n"
                f"Tip: enable rc_logger=\"YES\" in /etc/rc.conf for /var/log/rc.log.\n\n"
                f"Current status:\n{status_out.strip()}"
            )
        return "\n\n".join(chunks)

    def get_definition(self, svc: ServiceInfo) -> str:
        sections: list[str] = []
        init_file = self.init_d / svc.name
        conf_file = self.conf_d / svc.name
        if init_file.is_file():
            try:
                sections.append(f"# === {init_file} ===\n" + init_file.read_text(encoding="utf-8", errors="replace"))
            except OSError as exc:
                sections.append(f"# === {init_file} (error: {exc}) ===")
        else:
            sections.append(f"# {init_file} not found")

        if conf_file.is_file():
            try:
                sections.append(f"# === {conf_file} ===\n" + conf_file.read_text(encoding="utf-8", errors="replace"))
            except OSError as exc:
                sections.append(f"# === {conf_file} (error: {exc}) ===")
        else:
            sections.append(f"# {conf_file} (not created yet — use Edit Config to create)")
        return "\n\n".join(sections)

    def get_config_target(self, svc: ServiceInfo) -> ConfigFileTarget:
        return ConfigFileTarget(
            path=self.conf_d / svc.name,
            title=f"Edit OpenRC config: /etc/conf.d/{svc.name}",
            needs_root=True,
            reload_daemon=False,
            default_content=f"# OpenRC configuration for {svc.name}\n",
        )

    def build_action_cmd(self, svc: ServiceInfo, action: str) -> CommandSpec:
        if action not in ("start", "stop", "restart", "reload", "zap"):
            raise ValueError(f"Unsupported OpenRC action: {action}")
        return CommandSpec(
            title=f"OpenRC {action}: {svc.name}",
            argv=["rc-service", svc.name, action],
            needs_root=True,
        )

    def build_runlevel_cmd(self, svc_name: str, runlevel: str, add: bool) -> CommandSpec:
        verb = "add" if add else "del"
        return CommandSpec(
            title=f"rc-update {verb} {svc_name} {runlevel}",
            argv=["rc-update", verb, svc_name, runlevel],
            needs_root=True,
        )


# ---------------------------------------------------------------------------
# systemd Backend
# ---------------------------------------------------------------------------


class SystemdBackend(ServiceBackend):
    """Live systemd backend supporting System & User (--user) scopes and service/timer/socket units."""

    backend_name = "systemd"

    def _base_ctl(self) -> list[str]:
        return ["systemctl", "--user"] if self.scope == "user" else ["systemctl"]

    def _needs_root(self) -> bool:
        return self.scope != "user"

    def list_services(self) -> list[ServiceInfo]:
        base = self._base_ctl()
        type_arg = f"--type={self.unit_type}" if self.unit_type != "all" else "--type=service,timer,socket"

        _, units_out = _run_capture([*base, "list-units", "--all", type_arg, "--no-legend", "--no-pager", "--plain"])
        _, files_out = _run_capture([*base, "list-unit-files", type_arg, "--no-legend", "--no-pager"])

        units = parse_systemctl_list_units(units_out, scope=self.scope)
        unit_files = parse_systemctl_unit_files(files_out)

        for uname, fstate in unit_files.items():
            # Skip template units like foo@.service
            if "@." in uname:
                continue
            if uname not in units:
                units[uname] = ServiceInfo(
                    name=uname,
                    backend="systemd",
                    state="masked" if fstate == "masked" else "stopped",
                    sub_state=fstate,
                    enabled=fstate in ("enabled", "enabled-runtime"),
                    unit_type=_extract_unit_type(uname),
                    scope=self.scope,
                    description="",
                )
            else:
                units[uname].enabled = fstate in ("enabled", "enabled-runtime")
                if fstate == "masked":
                    units[uname].state = "masked"

        return sorted(units.values(), key=lambda s: s.name)

    def get_status_detail(self, svc: ServiceInfo) -> str:
        _, out = _run_capture([*self._base_ctl(), "status", svc.name, "--no-pager", "-n", "12"])
        return out.strip() or f"No status output for {svc.name}."

    def get_logs(self, svc: ServiceInfo, lines: int = 200) -> str:
        cmd = ["journalctl"]
        if self.scope == "user":
            cmd.append("--user")
        cmd.extend(["-u", svc.name, "-n", str(lines), "--no-pager"])
        _, out = _run_capture(cmd, timeout=15)
        return out.strip() or f"(No journal entries for {svc.name})"

    def get_definition(self, svc: ServiceInfo) -> str:
        _, out = _run_capture([*self._base_ctl(), "cat", svc.name, "--no-pager"])
        return out.strip() or f"(Unable to inspect unit {svc.name})"

    def get_config_target(self, svc: ServiceInfo) -> ConfigFileTarget:
        if self.scope == "user":
            base_dir = Path.home() / ".config" / "systemd" / "user" / f"{svc.name}.d"
        else:
            base_dir = Path("/etc/systemd/system") / f"{svc.name}.d"
        return ConfigFileTarget(
            path=base_dir / "override.conf",
            title=f"Edit systemd drop-in: {svc.name}.d/override.conf",
            needs_root=self._needs_root(),
            reload_daemon=True,
            default_content=(
                f"# Drop-in override for {svc.name}\n"
                "[Service]\n"
                "# Environment=KEY=VALUE\n"
            ),
        )

    def build_action_cmd(self, svc: ServiceInfo, action: str) -> CommandSpec:
        valid = ("start", "stop", "restart", "reload", "enable", "disable", "mask", "unmask", "daemon-reload")
        if action not in valid:
            raise ValueError(f"Unsupported systemd action: {action}")
        base = self._base_ctl()
        if action == "daemon-reload":
            return CommandSpec(
                title=f"systemctl {'--user ' if self.scope == 'user' else ''}daemon-reload",
                argv=[*base, "daemon-reload"],
                needs_root=self._needs_root(),
            )
        return CommandSpec(
            title=f"systemd {action}: {svc.name}",
            argv=[*base, action, svc.name],
            needs_root=self._needs_root(),
        )


# ---------------------------------------------------------------------------
# Mock Backend (--demo, --demo-openrc, --demo-systemd & unit tests)
# ---------------------------------------------------------------------------


class MockServiceBackend(ServiceBackend):
    """Stateful in-memory backend simulating OpenRC or systemd for --demo and unit tests."""

    is_demo = True

    def __init__(self, *, mode: str = "openrc", scope: str = "system", unit_type: str = "service") -> None:
        super().__init__(scope=scope, unit_type=unit_type)
        self.backend_name = mode
        self._configs: dict[str, str] = {}
        self._services: dict[str, ServiceInfo] = {}
        self._seed_services()

    def _seed_services(self) -> None:
        if self.backend_name == "openrc":
            seed = [
                ServiceInfo("NetworkManager", "openrc", "running", "started", True, ["default"], description="Network Manager daemon"),
                ServiceInfo("chronyd", "openrc", "running", "started", True, ["default"], description="Chrony NTP time synchronization"),
                ServiceInfo("sshd", "openrc", "running", "started", True, ["default"], description="OpenSSH server daemon"),
                ServiceInfo("nftables", "openrc", "running", "started", True, ["default"], description="Declarative nftables firewall"),
                ServiceInfo("zram-init", "openrc", "running", "started", True, ["boot"], description="Compressed RAM swap device"),
                ServiceInfo("earlyoom", "openrc", "running", "started", True, ["default"], description="Early OOM daemon"),
                ServiceInfo("ananicy-cpp", "openrc", "running", "started", True, ["default"], description="Auto-nice daemon with CachyOS rules"),
                ServiceInfo("docker-rootless", "openrc", "running", "started", True, ["default"], description="Rootless Docker daemon (mario)"),
                ServiceInfo("tailscaled", "openrc", "stopped", "stopped", False, [], description="Tailscale mesh VPN (on-demand via stream)"),
                ServiceInfo("libvirtd", "openrc", "running", "started", True, ["default"], description="KVM/QEMU virtualization daemon"),
                ServiceInfo("cupsd", "openrc", "stopped", "stopped", True, ["default"], description="CUPS printing service"),
                ServiceInfo("bluetooth", "openrc", "crashed", "crashed", True, ["default"], description="BlueZ Bluetooth daemon (crashed demo)"),
            ]
        else:
            seed = [
                ServiceInfo("NetworkManager.service", "systemd", "running", "running", True, unit_type="service", scope="system", description="Network Manager"),
                ServiceInfo("sshd.service", "systemd", "running", "running", True, unit_type="service", scope="system", description="OpenSSH Daemon"),
                ServiceInfo("nftables.service", "systemd", "running", "exited", True, unit_type="service", scope="system", description="Netfilter Tables"),
                ServiceInfo("earlyoom.service", "systemd", "running", "running", True, unit_type="service", scope="system", description="Early OOM Daemon"),
                ServiceInfo("tailscaled.service", "systemd", "stopped", "dead", False, unit_type="service", scope="system", description="Tailscale node agent"),
                ServiceInfo("bluetooth.service", "systemd", "failed", "failed", True, unit_type="service", scope="system", description="Bluetooth service (failed demo)"),
                ServiceInfo("fstrim.timer", "systemd", "running", "waiting", True, unit_type="timer", scope="system", description="Discard unused blocks once a week"),
                ServiceInfo("cups.socket", "systemd", "running", "listening", True, unit_type="socket", scope="system", description="CUPS Scheduler Socket"),
                ServiceInfo("pipewire.service", "systemd", "running", "running", True, unit_type="service", scope="user", description="PipeWire Multimedia Service"),
                ServiceInfo("wireplumber.service", "systemd", "running", "running", True, unit_type="service", scope="user", description="Multimedia Service Session Manager"),
                ServiceInfo("docker.service", "systemd", "running", "running", True, unit_type="service", scope="user", description="Docker Application Container Engine (Rootless)"),
                ServiceInfo("sunshine.service", "systemd", "stopped", "dead", False, unit_type="service", scope="user", description="Sunshine self-hosted game stream host"),
            ]
        self._services = {s.name: s for s in seed}

    def list_runlevels(self) -> list[str]:
        return list(DEFAULT_OPENRC_RUNLEVELS) if self.backend_name == "openrc" else []

    def list_services(self) -> list[ServiceInfo]:
        out: list[ServiceInfo] = []
        for s in sorted(self._services.values(), key=lambda x: x.name):
            if self.backend_name == "systemd":
                if s.scope != self.scope:
                    continue
                if self.unit_type != "all" and s.unit_type != self.unit_type:
                    continue
            out.append(s)
        return out

    def get_status_detail(self, svc: ServiceInfo) -> str:
        cur = self._services.get(svc.name, svc)
        if self.backend_name == "openrc":
            rls = ", ".join(cur.runlevels) if cur.runlevels else "none"
            return (
                f"[DEMO OpenRC]\n"
                f"Service   : {cur.name}\n"
                f"State     : {cur.state} ({cur.sub_state})\n"
                f"Runlevels : {rls}\n"
                f"Desc      : {cur.description}\n\n"
                f" * status: {cur.sub_state}"
            )
        return (
            f"[DEMO systemd ({cur.scope})]\n"
            f"● {cur.name} - {cur.description}\n"
            f"     Loaded: loaded ({'enabled' if cur.enabled else 'disabled'})\n"
            f"     Active: {cur.state} ({cur.sub_state})\n"
        )

    def get_logs(self, svc: ServiceInfo, lines: int = 200) -> str:
        return (
            f"[DEMO logs for {svc.name} — showing last {lines} lines]\n"
            f"2026-12-11 10:01:02 {svc.name}: initializing service\n"
            f"2026-12-11 10:01:03 {svc.name}: ready (state={svc.state})\n"
        )

    def get_definition(self, svc: ServiceInfo) -> str:
        if self.backend_name == "openrc":
            cfg = self._configs.get(svc.name, f"# /etc/conf.d/{svc.name}\n# (demo config)\n")
            return (
                f"# === /etc/init.d/{svc.name} ===\n"
                f"#!/sbin/openrc-run\n"
                f'description="{svc.description}"\n'
                f'command="/usr/bin/{svc.name}"\n\n'
                f"# === /etc/conf.d/{svc.name} ===\n{cfg}"
            )
        cfg = self._configs.get(svc.name, "")
        override = f"\n# === override.conf ===\n{cfg}" if cfg else ""
        return (
            f"# /usr/lib/systemd/{self.scope}/{svc.name}\n"
            f"[Unit]\nDescription={svc.description}\n\n"
            f"[Service]\nExecStart=/usr/bin/{svc.name.split('.')[0]}\n"
            f"{override}"
        )

    def get_config_target(self, svc: ServiceInfo) -> ConfigFileTarget:
        if self.backend_name == "openrc":
            return ConfigFileTarget(
                path=Path(f"/etc/conf.d/{svc.name}"),
                title=f"[DEMO] Edit /etc/conf.d/{svc.name}",
                needs_root=True,
                default_content=f"# OpenRC configuration for {svc.name}\n",
            )
        return ConfigFileTarget(
            path=Path(f"/etc/systemd/system/{svc.name}.d/override.conf"),
            title=f"[DEMO] Edit {svc.name}.d/override.conf",
            needs_root=self.scope != "user",
            reload_daemon=True,
            default_content=f"# Drop-in override for {svc.name}\n[Service]\n",
        )

    def read_config_content(self, target: ConfigFileTarget) -> str:
        key = target.path.name if self.backend_name == "openrc" else target.path.parent.name.removesuffix(".d")
        return self._configs.get(key, target.default_content)

    def save_config_content(self, target: ConfigFileTarget, content: str) -> None:
        key = target.path.name if self.backend_name == "openrc" else target.path.parent.name.removesuffix(".d")
        self._configs[key] = content

    def build_action_cmd(self, svc: ServiceInfo, action: str) -> CommandSpec:
        if self.backend_name == "openrc":
            return CommandSpec(title=f"[DEMO] rc-service {svc.name} {action}", argv=["rc-service", svc.name, action])
        base = ["systemctl", "--user"] if self.scope == "user" else ["systemctl"]
        argv = [*base, action] if action == "daemon-reload" else [*base, action, svc.name]
        return CommandSpec(title=f"[DEMO] {' '.join(argv)}", argv=argv, needs_root=self.scope != "user")

    def build_runlevel_cmd(self, svc_name: str, runlevel: str, add: bool) -> CommandSpec:
        verb = "add" if add else "del"
        return CommandSpec(title=f"[DEMO] rc-update {verb} {svc_name} {runlevel}", argv=["rc-update", verb, svc_name, runlevel])

    def apply_demo_action(self, svc_name: str, action: str) -> str:
        """Mutate simulated service state for --demo mode & unit tests."""
        if action == "daemon-reload":
            return "[demo] systemd daemon-reload completed."
        svc = self._services.get(svc_name)
        if svc is None:
            return f"[demo] service '{svc_name}' not found."
        if action == "start":
            svc.state = "running"
            svc.sub_state = "started" if self.backend_name == "openrc" else "running"
        elif action in ("stop", "zap"):
            svc.state = "stopped"
            svc.sub_state = "stopped" if self.backend_name == "openrc" else "dead"
        elif action in ("restart", "reload"):
            svc.state = "running"
            svc.sub_state = "started" if self.backend_name == "openrc" else "running"
        elif action == "enable":
            svc.enabled = True
        elif action == "disable":
            svc.enabled = False
        elif action == "mask":
            svc.state = "masked"
            svc.sub_state = "masked"
            svc.enabled = False
        elif action == "unmask":
            svc.state = "stopped"
            svc.sub_state = "dead"
        return f"[demo] {action} {svc_name} -> state={svc.state}, enabled={svc.enabled}"

    def apply_demo_runlevels(self, svc_name: str, runlevels: list[str]) -> str:
        svc = self._services.get(svc_name)
        if svc is None:
            return f"[demo] service '{svc_name}' not found."
        svc.runlevels = sorted(set(runlevels))
        svc.enabled = len(svc.runlevels) > 0
        return f"[demo] {svc_name} runlevels -> {', '.join(svc.runlevels) or 'none'}"
