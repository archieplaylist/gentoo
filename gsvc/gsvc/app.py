"""Main Textual application for gsvc — OpenRC & systemd Service Manager TUI."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from rich.text import Text
from textual import work
from textual.app import App, ComposeResult
from textual.binding import Binding
from textual.containers import Horizontal, Vertical, VerticalScroll
from textual.widgets import Button, DataTable, Footer, Header, Input, Label, Static

from . import __version__
from .backends import (
    MockServiceBackend,
    OpenRCBackend,
    ServiceBackend,
    SystemdBackend,
    detect_init_system,
)
from .modals import (
    CommandRunnerModal,
    ConfigEditorModal,
    DefinitionViewerModal,
    LogsViewerModal,
    RunlevelModal,
)
from .models import CommandSpec, ServiceInfo


def _styled_state(state: str) -> Text:
    styles = {
        "running": "bold green",
        "stopped": "dim",
        "failed": "bold red",
        "crashed": "bold red",
        "masked": "yellow",
        "inactive": "cyan",
    }
    return Text(state, style=styles.get(state, ""))


class GsvcApp(App[None]):
    """Modern Textual TUI service manager for OpenRC and systemd."""

    TITLE = f"gsvc v{__version__} — Service Manager"
    CSS_PATH = Path(__file__).parent / "styles.tcss"

    BINDINGS = [
        Binding("/", "focus_search", "Search"),
        Binding("r", "refresh_services", "Refresh"),
        Binding("s", "svc_action('start')", "Start"),
        Binding("x", "svc_action('stop')", "Stop"),
        Binding("R", "svc_action('restart')", "Restart"),
        Binding("l", "open_logs", "Logs"),
        Binding("v", "open_definition", "Inspect"),
        Binding("e", "open_editor", "Edit Config"),
        Binding("u", "secondary_mode", "Runlevels/Scope"),
        Binding("q", "quit", "Quit"),
    ]

    def __init__(self, backend: ServiceBackend) -> None:
        super().__init__()
        self.backend = backend
        self._services_all: list[ServiceInfo] = []
        self._services_filtered: list[ServiceInfo] = []
        self._selected: ServiceInfo | None = None
        self._state_filter: str = "all"
        self._runlevel_filter: str = "all"
        self._update_subtitle()

    def _update_subtitle(self) -> None:
        prefix = "DEMO " if self.backend.is_demo else ""
        if self.backend.backend_name == "openrc":
            self.sub_title = f"{prefix}OpenRC Service Manager"
        else:
            self.sub_title = f"{prefix}systemd ({self.backend.scope} | {self.backend.unit_type})"

    def compose(self) -> ComposeResult:
        is_openrc = self.backend.backend_name == "openrc"
        yield Header()

        # Search + Refresh toolbar
        with Horizontal(classes="toolbar"):
            yield Input(placeholder="Filter services by name or description...", id="search-input")
            yield Button("Refresh", id="btn-refresh", variant="primary")
            if not is_openrc:
                yield Button(
                    f"Scope: {self.backend.scope.title()}",
                    id="btn-scope",
                    variant="default",
                )
                yield Button("Daemon Reload", id="btn-daemon-reload", variant="default")

        # State + backend-specific filters
        with Horizontal(classes="filter-bar"):
            yield Label("State:", classes="filter-label")
            yield Button("All", id="flt-all", variant="primary")
            yield Button("Running", id="flt-running", variant="default")
            yield Button("Stopped", id="flt-stopped", variant="default")
            yield Button("Failed", id="flt-failed", variant="default")
            yield Button("Enabled", id="flt-enabled", variant="default")

            if is_openrc:
                yield Label("  Runlevel:", classes="filter-label")
                yield Button("Any", id="rlf-all", variant="primary")
                yield Button("default", id="rlf-default", variant="default")
                yield Button("boot", id="rlf-boot", variant="default")
                yield Button("sysinit", id="rlf-sysinit", variant="default")
            else:
                yield Label("  Type:", classes="filter-label")
                for ut in ("service", "timer", "socket", "all"):
                    yield Button(
                        ut.title(),
                        id=f"ut-{ut}",
                        variant="primary" if self.backend.unit_type == ut else "default",
                    )

        # Split pane: Service table + Detail/Actions
        with Horizontal(classes="split-pane"):
            yield DataTable(id="svc-table", cursor_type="row", classes="table-pane")
            with Vertical(classes="detail-pane"):
                yield Label("Service Details", classes="detail-title")
                with VerticalScroll(classes="detail-scroll"):
                    yield Static("Select a service to view status.", id="svc-detail")
                with Vertical(classes="detail-actions"):
                    with Horizontal(classes="action-pair"):
                        yield Button("Start", id="btn-start", variant="success", disabled=True)
                        yield Button("Stop", id="btn-stop", variant="error", disabled=True)
                    with Horizontal(classes="action-pair"):
                        yield Button("Restart", id="btn-restart", variant="warning", disabled=True)
                        yield Button("Reload", id="btn-reload", variant="default", disabled=True)
                    with Horizontal(classes="action-pair"):
                        if is_openrc:
                            yield Button("Runlevels", id="btn-runlevels", variant="primary", disabled=True)
                            yield Button("Zap", id="btn-zap", variant="default", disabled=True)
                        else:
                            yield Button("Enable", id="btn-enable", variant="primary", disabled=True)
                            yield Button("Disable", id="btn-disable", variant="default", disabled=True)
                    if not is_openrc:
                        with Horizontal(classes="action-pair"):
                            yield Button("Mask", id="btn-mask", variant="default", disabled=True)
                            yield Button("Unmask", id="btn-unmask", variant="default", disabled=True)
                    with Horizontal(classes="action-pair"):
                        yield Button("Logs", id="btn-logs", variant="default", disabled=True)
                        yield Button("Inspect", id="btn-inspect", variant="default", disabled=True)
                        yield Button("Edit Config", id="btn-edit", variant="default", disabled=True)

        yield Static("Ready.", id="status-bar", classes="status-bar")
        yield Footer()

    def on_mount(self) -> None:
        table = self.query_one("#svc-table", DataTable)
        if self.backend.backend_name == "openrc":
            table.add_columns("Service", "State", "Runlevels", "Description")
        else:
            table.add_columns("Unit", "State", "Boot", "Description")
        self._load_services()

    @work(exclusive=True, thread=True)
    def _load_services(self) -> None:
        services = self.backend.list_services()
        self.app.call_from_thread(self._apply_loaded_services, services)

    def _apply_loaded_services(self, services: list[ServiceInfo]) -> None:
        self._services_all = services
        self._refresh_table()
        self._set_status(
            f"Loaded {len(services)} services ({self.backend.backend_name}"
            + (f" / {self.backend.scope}" if self.backend.backend_name == "systemd" else "")
            + ")."
        )

    def _refresh_table(self) -> None:
        query = self.query_one("#search-input", Input).value.strip().lower()
        filtered: list[ServiceInfo] = []
        for s in self._services_all:
            if query and query not in s.name.lower() and query not in s.description.lower():
                continue
            if self._state_filter == "running" and s.state != "running":
                continue
            if self._state_filter == "stopped" and s.state not in ("stopped", "inactive"):
                continue
            if self._state_filter == "failed" and s.state not in ("failed", "crashed"):
                continue
            if self._state_filter == "enabled" and not s.enabled:
                continue
            if self.backend.backend_name == "openrc" and self._runlevel_filter != "all":
                if self._runlevel_filter not in s.runlevels:
                    continue
            filtered.append(s)

        prev_name = self._selected.name if self._selected else None
        self._services_filtered = filtered
        table = self.query_one("#svc-table", DataTable)
        table.clear()
        restore_idx = 0
        for idx, s in enumerate(filtered):
            table.add_row(s.name, _styled_state(s.state), s.enabled_display, s.description, key=s.name)
            if prev_name and s.name == prev_name:
                restore_idx = idx

        if filtered:
            table.move_cursor(row=restore_idx)
            self._select_service(filtered[restore_idx])
        else:
            self._selected = None
            self.query_one("#svc-detail", Static).update("No services match the current filter.")
            self._set_actions_enabled(False)

    def _set_actions_enabled(self, enabled: bool) -> None:
        ids = ["btn-start", "btn-stop", "btn-restart", "btn-reload", "btn-logs", "btn-inspect", "btn-edit"]
        if self.backend.backend_name == "openrc":
            ids.extend(["btn-runlevels", "btn-zap"])
        else:
            ids.extend(["btn-enable", "btn-disable", "btn-mask", "btn-unmask"])
        for bid in ids:
            self.query_one(f"#{bid}", Button).disabled = not enabled

    def _select_service(self, svc: ServiceInfo) -> None:
        self._selected = svc
        self._set_actions_enabled(True)
        self._load_detail(svc)

    @work(exclusive=True, thread=True)
    def _load_detail(self, svc: ServiceInfo) -> None:
        detail = self.backend.get_status_detail(svc)
        self.app.call_from_thread(self._render_detail, svc.name, detail)

    def _render_detail(self, svc_name: str, detail: str) -> None:
        if self._selected and self._selected.name == svc_name:
            self.query_one("#svc-detail", Static).update(detail)

    def _set_status(self, msg: str) -> None:
        self.query_one("#status-bar", Static).update(msg)

    # --- Event Handlers ---

    def on_input_changed(self, event: Input.Changed) -> None:
        if event.input.id == "search-input":
            self._refresh_table()

    def on_data_table_row_highlighted(self, event: DataTable.RowHighlighted) -> None:
        if 0 <= event.cursor_row < len(self._services_filtered):
            self._select_service(self._services_filtered[event.cursor_row])

    def on_button_pressed(self, event: Button.Pressed) -> None:
        bid = event.button.id or ""
        if bid == "btn-refresh":
            self.action_refresh_services()
        elif bid == "btn-scope":
            self._toggle_systemd_scope()
        elif bid == "btn-daemon-reload":
            self._run_daemon_reload()
        elif bid.startswith("flt-"):
            self._state_filter = bid.removeprefix("flt-")
            for opt in ("all", "running", "stopped", "failed", "enabled"):
                self.query_one(f"#flt-{opt}", Button).variant = "primary" if opt == self._state_filter else "default"
            self._refresh_table()
        elif bid.startswith("rlf-"):
            self._runlevel_filter = bid.removeprefix("rlf-")
            for opt in ("all", "default", "boot", "sysinit"):
                self.query_one(f"#rlf-{opt}", Button).variant = "primary" if opt == self._runlevel_filter else "default"
            self._refresh_table()
        elif bid.startswith("ut-"):
            self.backend.unit_type = bid.removeprefix("ut-")
            for opt in ("service", "timer", "socket", "all"):
                self.query_one(f"#ut-{opt}", Button).variant = "primary" if opt == self.backend.unit_type else "default"
            self._update_subtitle()
            self._load_services()
        elif bid in ("btn-start", "btn-stop", "btn-restart", "btn-reload", "btn-zap", "btn-enable", "btn-disable", "btn-mask", "btn-unmask"):
            self.action_svc_action(bid.removeprefix("btn-"))
        elif bid == "btn-runlevels":
            self._open_runlevel_modal()
        elif bid == "btn-logs":
            self.action_open_logs()
        elif bid == "btn-inspect":
            self.action_open_definition()
        elif bid == "btn-edit":
            self.action_open_editor()

    # --- Actions ---

    def action_focus_search(self) -> None:
        self.query_one("#search-input", Input).focus()

    def action_refresh_services(self) -> None:
        self._load_services()

    def action_secondary_mode(self) -> None:
        if self.backend.backend_name == "openrc":
            self._open_runlevel_modal()
        else:
            self._toggle_systemd_scope()

    def _toggle_systemd_scope(self) -> None:
        if self.backend.backend_name != "systemd":
            return
        self.backend.scope = "user" if self.backend.scope == "system" else "system"
        self.query_one("#btn-scope", Button).label = f"Scope: {self.backend.scope.title()}"
        self._update_subtitle()
        self._load_services()

    def _run_daemon_reload(self) -> None:
        dummy = ServiceInfo(name="systemd", backend="systemd", scope=self.backend.scope)
        spec = self.backend.build_action_cmd(dummy, "daemon-reload")
        demo_msgs = []
        if isinstance(self.backend, MockServiceBackend):
            demo_msgs.append(self.backend.apply_demo_action("systemd", "daemon-reload"))
        self.push_screen(
            CommandRunnerModal([spec], demo=self.backend.is_demo, demo_messages=demo_msgs),
            lambda _ok: self._load_services(),
        )

    def action_svc_action(self, action: str) -> None:
        if self._selected is None:
            return
        svc = self._selected
        try:
            spec = self.backend.build_action_cmd(svc, action)
        except ValueError as exc:
            self._set_status(str(exc))
            return
        demo_msgs = []
        if isinstance(self.backend, MockServiceBackend):
            demo_msgs.append(self.backend.apply_demo_action(svc.name, action))
        self.push_screen(
            CommandRunnerModal([spec], demo=self.backend.is_demo, demo_messages=demo_msgs),
            lambda _ok: self._load_services(),
        )

    def _open_runlevel_modal(self) -> None:
        if self._selected is None or self.backend.backend_name != "openrc":
            return
        svc = self._selected

        def _on_save(new_rls: list[str] | None) -> None:
            if new_rls is None:
                return
            current = set(svc.runlevels)
            desired = set(new_rls)
            specs: list[CommandSpec] = []
            for rl in sorted(desired - current):
                specs.append(self.backend.build_runlevel_cmd(svc.name, rl, add=True))
            for rl in sorted(current - desired):
                specs.append(self.backend.build_runlevel_cmd(svc.name, rl, add=False))
            if not specs:
                self._set_status("No runlevel changes.")
                return
            demo_msgs = []
            if isinstance(self.backend, MockServiceBackend):
                demo_msgs.append(self.backend.apply_demo_runlevels(svc.name, new_rls))
            self.push_screen(
                CommandRunnerModal(specs, demo=self.backend.is_demo, demo_messages=demo_msgs),
                lambda _ok: self._load_services(),
            )

        self.push_screen(RunlevelModal(svc, self.backend.list_runlevels()), _on_save)

    def action_open_logs(self) -> None:
        if self._selected is not None:
            self.push_screen(LogsViewerModal(self.backend, self._selected))

    def action_open_definition(self) -> None:
        if self._selected is not None:
            self.push_screen(DefinitionViewerModal(self.backend, self._selected))

    def action_open_editor(self) -> None:
        if self._selected is None:
            return
        target = self.backend.get_config_target(self._selected)

        def _on_saved(saved: bool) -> None:
            if saved:
                self._set_status(f"Saved {target.path}.")
                self._load_services()

        self.push_screen(ConfigEditorModal(self.backend, target), _on_saved)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="gsvc",
        description="Modern Textual TUI service manager for OpenRC and systemd.",
    )
    parser.add_argument(
        "--backend",
        choices=["auto", "openrc", "systemd"],
        default="auto",
        help="Init system backend to use (default: auto-detect).",
    )
    parser.add_argument(
        "--user",
        action="store_true",
        help="Start systemd backend in --user scope.",
    )
    parser.add_argument(
        "--demo",
        action="store_true",
        help="Launch in safe simulated demo mode (auto-detected or --backend mode).",
    )
    parser.add_argument(
        "--demo-openrc",
        action="store_true",
        help="Launch in simulated OpenRC demo mode.",
    )
    parser.add_argument(
        "--demo-systemd",
        action="store_true",
        help="Launch in simulated systemd demo mode.",
    )
    parser.add_argument(
        "--version",
        action="version",
        version=f"gsvc {__version__}",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    scope = "user" if args.user else "system"

    if args.demo_openrc:
        backend: ServiceBackend = MockServiceBackend(mode="openrc")
    elif args.demo_systemd:
        backend = MockServiceBackend(mode="systemd", scope=scope)
    elif args.demo:
        mode = detect_init_system() if args.backend == "auto" else args.backend
        backend = MockServiceBackend(mode=mode, scope=scope)
    else:
        mode = detect_init_system() if args.backend == "auto" else args.backend
        backend = SystemdBackend(scope=scope) if mode == "systemd" else OpenRCBackend()

    app = GsvcApp(backend=backend)
    app.run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
