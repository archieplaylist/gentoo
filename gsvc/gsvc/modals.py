"""Modal dialogs for gsvc: command runner, log viewer, unit/init inspector, runlevels & config editor."""

from __future__ import annotations

import asyncio
import shlex

from textual import work
from textual.app import ComposeResult
from textual.containers import Horizontal, Vertical
from textual.screen import ModalScreen
from textual.widgets import Button, Checkbox, Label, RichLog, Static, TextArea

from .backends import MockServiceBackend, ServiceBackend
from .models import CommandSpec, ConfigFileTarget, ServiceInfo
from .privilege import (
    PrivilegeError,
    detect_escalator,
    needs_tty_auth,
    prime_sudo_tty,
    wrap_privileged,
)


class CommandRunnerModal(ModalScreen[bool]):
    """Executes one or more service commands and streams live output."""

    BINDINGS = [("escape", "close_modal", "Close")]

    def __init__(
        self,
        specs: list[CommandSpec],
        *,
        demo: bool = False,
        demo_messages: list[str] | None = None,
    ) -> None:
        super().__init__()
        self.specs = specs
        self.demo = demo
        self.demo_messages = demo_messages or []
        self._succeeded = False
        self._running = True

    def compose(self) -> ComposeResult:
        title = self.specs[0].title if len(self.specs) == 1 else f"Running {len(self.specs)} service commands"
        with Vertical(classes="modal-card"):
            yield Label(title, classes="modal-title")
            yield RichLog(id="runner-log", highlight=True, markup=False, classes="log-box")
            with Horizontal(classes="modal-buttons"):
                yield Button("Close", id="btn-close", variant="primary", disabled=True)

    def on_mount(self) -> None:
        self._run_commands()

    @work(exclusive=True)
    async def _run_commands(self) -> None:
        log = self.query_one("#runner-log", RichLog)
        close_btn = self.query_one("#btn-close", Button)

        if self.demo:
            for spec in self.specs:
                log.write(f"[demo] $ {shlex.join(spec.argv)}")
            log.write("")
            for msg in self.demo_messages:
                log.write(msg)
            log.write("\n[OK] Demo command(s) completed.")
            self._succeeded = True
            self._running = False
            close_btn.disabled = False
            close_btn.focus()
            return

        all_ok = True
        for spec in self.specs:
            argv = list(spec.argv)
            if spec.needs_root:
                try:
                    escalator = detect_escalator()
                except PrivilegeError as exc:
                    log.write(f"[ERROR] {exc}")
                    all_ok = False
                    break
                if needs_tty_auth(escalator):
                    if escalator == "sudo":
                        with self.app.suspend():
                            ok = prime_sudo_tty()
                        if not ok:
                            log.write("[ERROR] sudo authentication cancelled or failed.")
                            all_ok = False
                            break
                argv = wrap_privileged(argv, escalator=escalator, auto_detect=False)

            log.write(f"$ {shlex.join(argv)}")
            try:
                proc = await asyncio.create_subprocess_exec(
                    *argv,
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.STDOUT,
                )
                assert proc.stdout is not None
                async for raw in proc.stdout:
                    log.write(raw.decode("utf-8", errors="replace").rstrip("\n"))
                rc = await proc.wait()
                if rc != 0:
                    log.write(f"[ERROR] Command exited with code {rc}")
                    all_ok = False
                    break
                log.write("[OK] Command succeeded.\n")
            except OSError as exc:
                log.write(f"[ERROR] Failed to execute command: {exc}")
                all_ok = False
                break

        self._succeeded = all_ok
        self._running = False
        close_btn.disabled = False
        close_btn.focus()

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "btn-close":
            self.dismiss(self._succeeded)

    def action_close_modal(self) -> None:
        if not self._running:
            self.dismiss(self._succeeded)


class LogsViewerModal(ModalScreen[None]):
    """Displays recent logs for an OpenRC service or systemd unit."""

    BINDINGS = [
        ("escape", "dismiss_modal", "Close"),
        ("r", "reload_logs", "Refresh"),
    ]

    def __init__(self, backend: ServiceBackend, svc: ServiceInfo) -> None:
        super().__init__()
        self.backend = backend
        self.svc = svc
        self._lines = 200

    def compose(self) -> ComposeResult:
        with Vertical(classes="modal-card"):
            yield Label(f"Logs: {self.svc.name}", classes="modal-title")
            with Horizontal(classes="filter-bar"):
                yield Button("100 lines", id="btn-100", variant="default")
                yield Button("200 lines", id="btn-200", variant="primary")
                yield Button("1000 lines", id="btn-1000", variant="default")
                yield Button("Refresh", id="btn-refresh", variant="default")
            yield RichLog(id="logs-content", highlight=True, markup=False, classes="log-box")
            with Horizontal(classes="modal-buttons"):
                yield Button("Close", id="btn-close", variant="primary")

    def on_mount(self) -> None:
        self._load_logs()

    @work(exclusive=True, thread=True)
    def _load_logs(self) -> None:
        text = self.backend.get_logs(self.svc, lines=self._lines)
        self.app.call_from_thread(self._render_logs, text)

    def _render_logs(self, text: str) -> None:
        log = self.query_one("#logs-content", RichLog)
        log.clear()
        for line in text.splitlines():
            log.write(line)

    def action_reload_logs(self) -> None:
        self._load_logs()

    def action_dismiss_modal(self) -> None:
        self.dismiss(None)

    def on_button_pressed(self, event: Button.Pressed) -> None:
        bid = event.button.id
        if bid == "btn-close":
            self.dismiss(None)
        elif bid == "btn-refresh":
            self._load_logs()
        elif bid in ("btn-100", "btn-200", "btn-1000"):
            self._lines = int(bid.split("-")[1])
            for opt in ("btn-100", "btn-200", "btn-1000"):
                self.query_one(f"#{opt}", Button).variant = "primary" if opt == bid else "default"
            self._load_logs()


class DefinitionViewerModal(ModalScreen[None]):
    """Read-only inspector for OpenRC /etc/init.d + /etc/conf.d or systemd `systemctl cat`."""

    BINDINGS = [("escape", "dismiss_modal", "Close")]

    def __init__(self, backend: ServiceBackend, svc: ServiceInfo) -> None:
        super().__init__()
        self.backend = backend
        self.svc = svc

    def compose(self) -> ComposeResult:
        with Vertical(classes="modal-card"):
            yield Label(f"Service Definition: {self.svc.name}", classes="modal-title")
            yield RichLog(id="def-content", highlight=True, markup=False, classes="log-box")
            with Horizontal(classes="modal-buttons"):
                yield Button("Close", id="btn-close", variant="primary")

    def on_mount(self) -> None:
        self._load_definition()

    @work(exclusive=True, thread=True)
    def _load_definition(self) -> None:
        text = self.backend.get_definition(self.svc)
        self.app.call_from_thread(self._render_def, text)

    def _render_def(self, text: str) -> None:
        log = self.query_one("#def-content", RichLog)
        log.clear()
        for line in text.splitlines():
            log.write(line)

    def action_dismiss_modal(self) -> None:
        self.dismiss(None)

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "btn-close":
            self.dismiss(None)


class RunlevelModal(ModalScreen[list[str] | None]):
    """OpenRC runlevel assignment picker (default, boot, sysinit, shutdown, nonetwork)."""

    BINDINGS = [("escape", "cancel", "Cancel")]

    def __init__(self, svc: ServiceInfo, available_runlevels: list[str]) -> None:
        super().__init__()
        self.svc = svc
        self.available_runlevels = available_runlevels

    def compose(self) -> ComposeResult:
        with Vertical(classes="modal-card-compact"):
            yield Label(f"OpenRC Runlevels: {self.svc.name}", classes="modal-title")
            yield Static("Select runlevels to assign this service to:", classes="status-bar")
            with Vertical(classes="runlevel-list"):
                for rl in self.available_runlevels:
                    yield Checkbox(rl, value=(rl in self.svc.runlevels), id=f"rl-{rl}")
            with Horizontal(classes="modal-buttons"):
                yield Button("Cancel", id="btn-cancel", variant="default")
                yield Button("Save Runlevels", id="btn-save", variant="primary")

    def action_cancel(self) -> None:
        self.dismiss(None)

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "btn-cancel":
            self.dismiss(None)
        elif event.button.id == "btn-save":
            selected = [
                rl
                for rl in self.available_runlevels
                if self.query_one(f"#rl-{rl}", Checkbox).value
            ]
            self.dismiss(selected)


class ConfigEditorModal(ModalScreen[bool]):
    """Safe TextArea editor for /etc/conf.d/<svc> (OpenRC) or drop-in override.conf (systemd)."""

    BINDINGS = [("escape", "cancel", "Cancel")]

    def __init__(self, backend: ServiceBackend, target: ConfigFileTarget) -> None:
        super().__init__()
        self.backend = backend
        self.target = target

    def compose(self) -> ComposeResult:
        initial = self.backend.read_config_content(self.target)
        with Vertical(classes="modal-card"):
            yield Label(self.target.title, classes="modal-title")
            yield Static(f"Path: {self.target.path}", classes="status-bar")
            yield TextArea(initial, id="cfg-editor", classes="editor-area")
            yield Static("", id="cfg-error", classes="status-bar")
            with Horizontal(classes="modal-buttons"):
                yield Button("Cancel", id="btn-cancel", variant="default")
                yield Button("Save", id="btn-save", variant="primary")

    def action_cancel(self) -> None:
        self.dismiss(False)

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "btn-cancel":
            self.dismiss(False)
        elif event.button.id == "btn-save":
            content = self.query_one("#cfg-editor", TextArea).text
            if not content.endswith("\n"):
                content += "\n"
            if not self.backend.is_demo and self.target.needs_root:
                try:
                    escalator = detect_escalator()
                except PrivilegeError as exc:
                    self.query_one("#cfg-error", Static).update(f"Error: {exc}")
                    return
                if escalator == "sudo" and needs_tty_auth(escalator):
                    with self.app.suspend():
                        if not prime_sudo_tty():
                            self.query_one("#cfg-error", Static).update("sudo authentication failed.")
                            return
            try:
                self.backend.save_config_content(self.target, content)
            except Exception as exc:
                self.query_one("#cfg-error", Static).update(f"Save failed: {exc}")
                return
            self.dismiss(True)
