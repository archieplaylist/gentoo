"""Modal dialogs for gpkg: --pretend preview, live command runner, rule editor, and news reader."""

from __future__ import annotations

import asyncio
import shlex
import subprocess

from textual import work
from textual.app import ComposeResult
from textual.containers import Horizontal, Vertical
from textual.screen import ModalScreen
from textual.widgets import Button, Input, Label, OptionList, RichLog, Static

from .models import CommandSpec
from .privilege import (
    PrivilegeError,
    detect_escalator,
    needs_tty_auth,
    prime_sudo_tty,
    wrap_privileged,
)


class PretendConfirmModal(ModalScreen[bool]):
    """Runs `emerge --pretend --verbose ...` and asks the user to confirm before applying."""

    BINDINGS = [("escape", "cancel", "Cancel")]

    def __init__(self, spec: CommandSpec, *, demo: bool = False) -> None:
        super().__init__()
        self.spec = spec
        self.demo = demo

    def compose(self) -> ComposeResult:
        with Vertical(classes="modal-card"):
            yield Label(f"Preview (--pretend): {self.spec.title}", classes="modal-title")
            yield Static(
                f"Command: {shlex.join(self.spec.argv)}",
                classes="status-bar",
            )
            yield RichLog(id="pretend-log", highlight=True, markup=False, classes="log-box")
            with Horizontal(classes="modal-buttons"):
                yield Button("Cancel", id="btn-cancel", variant="default")
                yield Button("Proceed", id="btn-proceed", variant="primary", disabled=True)

    def on_mount(self) -> None:
        self._load_pretend()

    @work(exclusive=True)
    async def _load_pretend(self) -> None:
        log = self.query_one("#pretend-log", RichLog)
        proceed_btn = self.query_one("#btn-proceed", Button)

        if self.demo or not self.spec.pretend_argv:
            log.write(f"[demo] $ {shlex.join(self.spec.pretend_argv or self.spec.argv)}")
            log.write("")
            log.write("These are the packages that would be merged, in order:")
            log.write("Calculating dependencies... done!")
            log.write(f"[ebuild   R   ] {self.spec.title}")
            log.write("")
            log.write("Total: 1 package (demo preview). Click 'Proceed' to simulate execution.")
            proceed_btn.disabled = False
            return

        log.write(f"$ {shlex.join(self.spec.pretend_argv)}")
        log.write("Calculating dependencies...\n")

        try:
            proc = await asyncio.create_subprocess_exec(
                *self.spec.pretend_argv,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.STDOUT,
            )
            assert proc.stdout is not None
            async for raw_line in proc.stdout:
                log.write(raw_line.decode("utf-8", errors="replace").rstrip("\n"))
            rc = await proc.wait()
            log.write("")
            if rc == 0:
                log.write("Preview succeeded (exit 0). Click 'Proceed' to execute.")
                proceed_btn.disabled = False
            else:
                log.write(f"Preview exited with code {rc}. Review errors above before proceeding.")
                proceed_btn.disabled = False
        except FileNotFoundError as exc:
            log.write(f"Error: command not found: {exc}")
        except Exception as exc:  # pragma: no cover - defensive UI guard
            log.write(f"Error running preview: {exc}")

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "btn-proceed":
            self.dismiss(True)
        else:
            self.dismiss(False)

    def action_cancel(self) -> None:
        self.dismiss(False)


class CommandRunnerModal(ModalScreen[int]):
    """Streams live output of a Portage command, handling sudo/doas elevation cleanly."""

    BINDINGS = [("escape", "try_close", "Close")]

    def __init__(self, spec: CommandSpec, *, demo: bool = False) -> None:
        super().__init__()
        self.spec = spec
        self.demo = demo
        self._proc: asyncio.subprocess.Process | None = None
        self._finished = False
        self._exit_code = 0

    def compose(self) -> ComposeResult:
        with Vertical(classes="modal-card"):
            yield Label(f"Running: {self.spec.title}", classes="modal-title")
            yield RichLog(id="run-log", highlight=True, markup=False, classes="log-box")
            with Horizontal(classes="modal-buttons"):
                yield Button("Abort", id="btn-abort", variant="error")
                yield Button("Close", id="btn-close", variant="primary", disabled=True)

    def on_mount(self) -> None:
        self._execute()

    @work(exclusive=True)
    async def _execute(self) -> None:
        log = self.query_one("#run-log", RichLog)
        abort_btn = self.query_one("#btn-abort", Button)
        close_btn = self.query_one("#btn-close", Button)

        if self.demo:
            log.write(f"[demo] $ {shlex.join(self.spec.argv)}")
            for step in (
                ">>> Starting simulated Portage operation...",
                ">>> Fetching / verifying package metadata...",
                ">>> Processing changes...",
                ">>> Completed successfully (demo mode).",
            ):
                await asyncio.sleep(0.25)
                log.write(step)
            if self.spec.post_hook_argv:
                log.write(f"[demo] $ {shlex.join(self.spec.post_hook_argv)}")
                await asyncio.sleep(0.2)
                log.write(">>> Post-hook completed (demo mode).")
            self._finished = True
            self._exit_code = 0
            abort_btn.disabled = True
            close_btn.disabled = False
            return

        escalator: str | None = None
        if self.spec.needs_root:
            try:
                escalator = detect_escalator()
            except PrivilegeError as exc:
                log.write(f"ERROR: {exc}")
                self._finished = True
                self._exit_code = 1
                abort_btn.disabled = True
                close_btn.disabled = False
                return

        commands: list[tuple[str, ...]] = [self.spec.argv]
        if self.spec.post_hook_argv:
            commands.append(self.spec.post_hook_argv)

        # If doas is used or interactive TTY is required, run in suspended TTY so prompts work cleanly.
        if self.spec.interactive_tty or (self.spec.needs_root and escalator == "doas"):
            rc = 0
            with self.app.suspend():
                for raw_cmd in commands:
                    full_cmd = (
                        wrap_privileged(raw_cmd, escalator=escalator, auto_detect=False)
                        if self.spec.needs_root
                        else list(raw_cmd)
                    )
                    print(f"\n[gpkg] Running: {shlex.join(full_cmd)}\n")
                    proc = subprocess.run(full_cmd, check=False)
                    rc = proc.returncode
                    if rc != 0:
                        break
                input("\nPress Enter to return to gpkg...")
            log.write(f"Interactive command finished with exit code {rc}.")
            self._finished = True
            self._exit_code = rc
            abort_btn.disabled = True
            close_btn.disabled = False
            return

        # For sudo, prime credentials via suspended TTY if not already cached.
        if self.spec.needs_root and escalator == "sudo" and needs_tty_auth("sudo"):
            with self.app.suspend():
                print(f"\n[gpkg] Authentication required for: {self.spec.title}")
                ok = prime_sudo_tty()
            if not ok:
                log.write("Authentication cancelled or failed.")
                self._finished = True
                self._exit_code = 1
                abort_btn.disabled = True
                close_btn.disabled = False
                return

        rc = 0
        for raw_cmd in commands:
            full_cmd = (
                wrap_privileged(raw_cmd, escalator=escalator, auto_detect=False)
                if self.spec.needs_root
                else list(raw_cmd)
            )
            log.write(f"$ {shlex.join(full_cmd)}")
            try:
                self._proc = await asyncio.create_subprocess_exec(
                    *full_cmd,
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.STDOUT,
                )
                assert self._proc.stdout is not None
                async for line in self._proc.stdout:
                    log.write(line.decode("utf-8", errors="replace").rstrip("\n"))
                rc = await self._proc.wait()
                self._proc = None
                if rc != 0:
                    log.write(f"\nCommand failed with exit code {rc}.")
                    break
            except Exception as exc:  # pragma: no cover
                log.write(f"\nExecution error: {exc}")
                rc = 1
                break

        if rc == 0:
            log.write("\nDone (exit 0).")
        self._finished = True
        self._exit_code = rc
        abort_btn.disabled = True
        close_btn.disabled = False

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "btn-abort" and self._proc is not None:
            try:
                self._proc.terminate()
            except ProcessLookupError:
                pass
        elif event.button.id == "btn-close" and self._finished:
            self.dismiss(self._exit_code)

    def action_try_close(self) -> None:
        if self._finished:
            self.dismiss(self._exit_code)


class RuleEditorModal(ModalScreen[tuple[str, str] | None]):
    """Modal for adding or editing a package.use or package.accept_keywords rule."""

    BINDINGS = [("escape", "cancel", "Cancel")]

    def __init__(
        self,
        title: str,
        value_label: str,
        *,
        atom: str = "",
        value: str = "",
        placeholder: str = "",
    ) -> None:
        super().__init__()
        self._title = title
        self._value_label = value_label
        self._atom = atom
        self._value = value
        self._placeholder = placeholder

    def compose(self) -> ComposeResult:
        with Vertical(classes="modal-card-compact"):
            yield Label(self._title, classes="modal-title")
            yield Label("Package atom (e.g., app-editors/neovim):")
            yield Input(value=self._atom, placeholder="category/package", id="rule-atom")
            yield Label(self._value_label)
            yield Input(value=self._value, placeholder=self._placeholder, id="rule-value")
            with Horizontal(classes="modal-buttons"):
                yield Button("Cancel", id="btn-cancel", variant="default")
                yield Button("Save", id="btn-save", variant="primary")

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "btn-save":
            atom = self.query_one("#rule-atom", Input).value.strip()
            value = self.query_one("#rule-value", Input).value.strip()
            if atom and value:
                self.dismiss((atom, value))
                return
        self.dismiss(None)

    def action_cancel(self) -> None:
        self.dismiss(None)


class LicensePickerModal(ModalScreen[tuple[str, str] | None]):
    """Modal for editing package.license with a filterable auto-list of Gentoo licenses."""

    BINDINGS = [("escape", "cancel", "Cancel")]

    def __init__(
        self,
        available_licenses: list[str],
        *,
        atom: str = "",
        value: str = "",
    ) -> None:
        super().__init__()
        self._all_licenses = available_licenses
        self._filtered_licenses = list(available_licenses)
        self._atom = atom
        self._value = value

    def compose(self) -> ComposeResult:
        with Vertical(classes="modal-card"):
            yield Label("Edit package.license Rule (Pick from Auto-List)", classes="modal-title")
            yield Label("Package atom (e.g., app-editors/vscode or */*):")
            yield Input(value=self._atom, placeholder="category/package or */*", id="lic-atom")
            yield Label("Accepted licenses (click items below to add/toggle, or type directly):")
            yield Input(value=self._value, placeholder="e.g., @EULA google-chrome or *", id="lic-value")
            yield Input(placeholder="Filter Gentoo licenses (e.g., EULA, chrome, nvidia, vscode)...", id="lic-filter")
            yield OptionList(*self._filtered_licenses[:200], id="lic-list", classes="log-box")
            with Horizontal(classes="modal-buttons"):
                yield Button("Clear Licenses", id="btn-clear", variant="default")
                yield Button("Cancel", id="btn-cancel", variant="default")
                yield Button("Save", id="btn-save", variant="primary")

    def on_input_changed(self, event: Input.Changed) -> None:
        if event.input.id != "lic-filter":
            return
        q = event.value.strip().lower()
        self._filtered_licenses = [
            lic for lic in self._all_licenses if not q or q in lic.lower()
        ]
        opt_list = self.query_one("#lic-list", OptionList)
        opt_list.clear_options()
        opt_list.add_options(self._filtered_licenses[:200])

    def on_option_list_option_selected(self, event: OptionList.OptionSelected) -> None:
        chosen = str(event.option.prompt).strip()
        val_input = self.query_one("#lic-value", Input)
        current = val_input.value.split()
        if chosen == "*":
            val_input.value = "*"
            return
        # Remove '*' if user is picking specific licenses
        current = [tok for tok in current if tok != "*"]
        if chosen in current:
            current.remove(chosen)
        else:
            current.append(chosen)
        val_input.value = " ".join(current)

    def on_button_pressed(self, event: Button.Pressed) -> None:
        if event.button.id == "btn-clear":
            self.query_one("#lic-value", Input).value = ""
            return
        if event.button.id == "btn-save":
            atom = self.query_one("#lic-atom", Input).value.strip()
            value = self.query_one("#lic-value", Input).value.strip()
            if atom and value:
                self.dismiss((atom, value))
                return
        self.dismiss(None)

    def action_cancel(self) -> None:
        self.dismiss(None)


class NewsReaderModal(ModalScreen[None]):
    """Scrollable viewer for Gentoo news items."""

    BINDINGS = [("escape", "close", "Close")]

    def __init__(self, title: str, content: str) -> None:
        super().__init__()
        self._title = title
        self._content = content

    def compose(self) -> ComposeResult:
        with Vertical(classes="modal-card"):
            yield Label(self._title, classes="modal-title")
            log = RichLog(id="news-log", highlight=False, markup=False, classes="log-box")
            yield log
            with Horizontal(classes="modal-buttons"):
                yield Button("Close", id="btn-close", variant="primary")

    def on_mount(self) -> None:
        log = self.query_one("#news-log", RichLog)
        for line in self._content.splitlines():
            log.write(line)

    def on_button_pressed(self, event: Button.Pressed) -> None:
        self.dismiss(None)

    def action_close(self) -> None:
        self.dismiss(None)
