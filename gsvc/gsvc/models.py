"""Data models for gsvc (OpenRC & systemd service manager TUI)."""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path


@dataclass
class ServiceInfo:
    """Normalized representation of an OpenRC service or systemd unit."""

    name: str
    backend: str  # "openrc" | "systemd"
    state: str = "stopped"  # "running" | "stopped" | "failed" | "crashed" | "inactive" | "masked"
    sub_state: str = ""
    enabled: bool = False
    runlevels: list[str] = field(default_factory=list)
    unit_type: str = "service"  # "service" | "timer" | "socket"
    scope: str = "system"  # "system" | "user"
    description: str = ""
    pid: str = ""

    @property
    def enabled_display(self) -> str:
        if self.backend == "openrc":
            return ", ".join(self.runlevels) if self.runlevels else "—"
        if self.state == "masked":
            return "masked"
        return "enabled" if self.enabled else "disabled"


@dataclass
class CommandSpec:
    """Describes a service lifecycle command to execute (optionally privileged)."""

    title: str
    argv: list[str]
    needs_root: bool = True
    post_argv: list[str] | None = None


@dataclass
class ConfigFileTarget:
    """Target configuration file for the built-in config editor modal."""

    path: Path
    title: str
    needs_root: bool = True
    reload_daemon: bool = False
    default_content: str = ""
