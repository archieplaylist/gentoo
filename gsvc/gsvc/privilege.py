"""Privilege escalation detection and safe privileged file-write helpers for gsvc."""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
from pathlib import Path


class PrivilegeError(RuntimeError):
    """Raised when root privileges are required but no escalator is available."""


def is_root() -> bool:
    """Return True if the current process is running as UID 0."""
    return os.geteuid() == 0


def detect_escalator(which_fn=shutil.which, euid_fn=os.geteuid) -> str | None:
    """Detect available privilege escalator (None if already root, else sudo/doas)."""
    if euid_fn() == 0:
        return None
    if which_fn("sudo"):
        return "sudo"
    if which_fn("doas"):
        return "doas"
    raise PrivilegeError(
        "Root privileges are required, but neither 'sudo' nor 'doas' was found on PATH. "
        "Run gsvc as root or install app-admin/sudo or app-admin/doas."
    )


def wrap_privileged(
    argv: list[str] | tuple[str, ...],
    escalator: str | None = None,
    *,
    auto_detect: bool = True,
) -> list[str]:
    """Prefix argv with sudo/doas when running unprivileged."""
    cmd = list(argv)
    if escalator is None and auto_detect:
        escalator = detect_escalator()
    if escalator is None:
        return cmd
    return [escalator, *cmd]


def needs_tty_auth(escalator: str | None) -> bool:
    """Return True if authenticating requires suspending the TUI for a TTY password prompt."""
    if escalator is None:
        return False
    if escalator == "doas":
        return True
    if escalator == "sudo":
        proc = subprocess.run(
            ["sudo", "-n", "true"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        return proc.returncode != 0
    return True


def prime_sudo_tty() -> bool:
    """Run `sudo -v` on the active TTY (call inside `with app.suspend():`)."""
    proc = subprocess.run(["sudo", "-v"], check=False)
    return proc.returncode == 0


def atomic_write_file(
    target_path: Path,
    content: str,
    *,
    mode: str = "0644",
    needs_root: bool = True,
    escalator: str | None = None,
    auto_detect: bool = True,
) -> None:
    """Safely write content to a system or user path, using privileged `install` when needed."""
    if not needs_root:
        target_path.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = target_path.with_name(f".{target_path.name}.gsvc.tmp")
        tmp_path.write_text(content, encoding="utf-8")
        os.chmod(tmp_path, int(mode, 8))
        tmp_path.replace(target_path)
        return

    if escalator is None and auto_detect:
        escalator = detect_escalator()

    if escalator is None:
        target_path.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = target_path.with_name(f".{target_path.name}.gsvc.tmp")
        tmp_path.write_text(content, encoding="utf-8")
        os.chmod(tmp_path, int(mode, 8))
        tmp_path.replace(target_path)
        return

    with tempfile.NamedTemporaryFile("w", encoding="utf-8", delete=False) as tmp:
        tmp.write(content)
        tmp_name = tmp.name

    try:
        mkdir_cmd = wrap_privileged(
            ["mkdir", "-p", str(target_path.parent)],
            escalator=escalator,
            auto_detect=False,
        )
        subprocess.run(mkdir_cmd, check=True)

        install_cmd = wrap_privileged(
            ["install", "-m", mode, tmp_name, str(target_path)],
            escalator=escalator,
            auto_detect=False,
        )
        subprocess.run(install_cmd, check=True)
    finally:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
