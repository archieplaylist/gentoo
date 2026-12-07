"""Main Textual application for gpkg — Gentoo Package Manager TUI."""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path

from textual import work
from textual.app import App, ComposeResult
from textual.binding import Binding
from textual.containers import Horizontal, Vertical
from textual.widgets import (
    Button,
    Checkbox,
    DataTable,
    Footer,
    Header,
    Input,
    Label,
    Static,
    Switch,
    TabbedContent,
    TabPane,
)

from . import __version__
from .modals import (
    CommandRunnerModal,
    LicensePickerModal,
    NewsReaderModal,
    PretendConfirmModal,
    RuleEditorModal,
)
from .models import CommandSpec, NewsItem, OverlayRepo, PackageInfo, PortageRule
from .portage_backend import (
    MockPortageBackend,
    PortageBackend,
    detect_default_keyword,
)
from .privilege import PrivilegeError, detect_escalator, needs_tty_auth, prime_sudo_tty


class GpkgApp(App[None]):
    """Modern Textual TUI package manager for Gentoo Linux."""

    TITLE = f"gpkg v{__version__} — Gentoo Package Manager"
    CSS_PATH = Path(__file__).parent / "styles.tcss"

    BINDINGS = [
        Binding("1", "switch_tab('tab-search')", "Search"),
        Binding("2", "switch_tab('tab-installed')", "Installed"),
        Binding("3", "switch_tab('tab-update')", "Update"),
        Binding("4", "switch_tab('tab-config')", "Portage Rules"),
        Binding("5", "switch_tab('tab-overlays')", "Overlays"),
        Binding("6", "switch_tab('tab-maint')", "Maintenance"),
        Binding("/", "focus_search", "Find"),
        Binding("r", "refresh_active", "Refresh"),
        Binding("q", "quit", "Quit"),
    ]

    def __init__(self, backend: PortageBackend | None = None) -> None:
        super().__init__()
        self.backend: PortageBackend = backend or PortageBackend()
        if self.backend.is_demo:
            self.sub_title = "DEMO MODE (simulated Portage)"
        else:
            self.sub_title = "Fast Portage md5-cache search"

        self._search_results: list[PackageInfo] = []
        self._installed_all: list[PackageInfo] = []
        self._installed_filtered: list[PackageInfo] = []
        self._use_rules: list[PortageRule] = []
        self._kw_rules: list[PortageRule] = []
        self._lic_rules: list[PortageRule] = []
        self._overlays_all: list[OverlayRepo] = []
        self._overlays_filtered: list[OverlayRepo] = []
        self._news_items: list[NewsItem] = []

        self._selected_search_pkg: PackageInfo | None = None
        self._selected_installed_pkg: PackageInfo | None = None

    def compose(self) -> ComposeResult:
        yield Header()
        with TabbedContent(id="main-tabs"):
            # 1. Search & Install
            with TabPane("1 Search", id="tab-search"):
                with Horizontal(classes="toolbar"):
                    yield Input(
                        placeholder="Search Gentoo packages (e.g., vscode, neovim, firefox)...",
                        id="search-input",
                    )
                    yield Checkbox("Descriptions", value=False, id="chk-search-desc")
                    yield Button("Search", id="btn-search", variant="primary")
                with Horizontal(classes="split-pane"):
                    yield DataTable(id="search-table", cursor_type="row", classes="table-pane")
                    with Vertical(classes="detail-pane"):
                        yield Label("Package Details", classes="detail-title")
                        yield Static("Select a package to view details.", id="search-detail")
                        with Vertical(classes="detail-actions"):
                            yield Button("Install", id="btn-search-install", variant="primary", disabled=True)
                            yield Button("Reinstall", id="btn-search-reinstall", variant="default", disabled=True)
                            yield Button("Edit USE Flags", id="btn-search-use", variant="default", disabled=True)
                            yield Button(
                                f"Add {detect_default_keyword()} Keyword",
                                id="btn-search-kw",
                                variant="default",
                                disabled=True,
                            )
                            yield Button(
                                "Accept License",
                                id="btn-search-lic",
                                variant="default",
                                disabled=True,
                            )

            # 2. Installed (@world)
            with TabPane("2 Installed", id="tab-installed"):
                with Horizontal(classes="toolbar"):
                    yield Input(placeholder="Filter installed packages...", id="installed-filter")
                    yield Label("@world only:")
                    yield Switch(value=True, id="switch-world-only")
                    yield Button("Refresh", id="btn-installed-refresh", variant="default")
                with Horizontal(classes="split-pane"):
                    yield DataTable(id="installed-table", cursor_type="row", classes="table-pane")
                    with Vertical(classes="detail-pane"):
                        yield Label("Installed Package", classes="detail-title")
                        yield Static("Select an installed package.", id="installed-detail")
                        with Vertical(classes="detail-actions"):
                            yield Button("Uninstall (--deselect)", id="btn-inst-uninstall", variant="error", disabled=True)
                            yield Button("Reinstall", id="btn-inst-reinstall", variant="default", disabled=True)
                            yield Button("Edit USE Flags", id="btn-inst-use", variant="default", disabled=True)
                            yield Button(
                                f"Add {detect_default_keyword()} Keyword",
                                id="btn-inst-kw",
                                variant="default",
                                disabled=True,
                            )
                            yield Button(
                                "Accept License",
                                id="btn-inst-lic",
                                variant="default",
                                disabled=True,
                            )

            # 3. System Sync & Update
            with TabPane("3 Update", id="tab-update"):
                with Vertical(classes="section-box"):
                    yield Label("Repository Sync", classes="section-title")
                    yield Static(
                        "Synchronize Portage trees (emaint sync -a / emerge --sync) and update eix database if installed."
                    )
                    with Horizontal(classes="action-row"):
                        yield Button("Sync Portage Trees", id="btn-sync", variant="primary")
                with Vertical(classes="section-box"):
                    yield Label("System Update (@world)", classes="section-title")
                    yield Static(
                        "Preview (--pretend --verbose) and apply updates across @world."
                    )
                    with Horizontal(classes="action-row"):
                        yield Checkbox("Use binary host (--getbinpkg)", value=False, id="chk-binpkg")
                        yield Checkbox("Include USE changes (--newuse)", value=True, id="chk-newuse")
                    with Horizontal(classes="action-row"):
                        yield Button("Update @world", id="btn-update-world", variant="primary")
                        yield Button("Rebuild @preserved-rebuild", id="btn-preserved", variant="default")

            # 4. Portage Rules (USE, Keywords, Licenses)
            with TabPane("4 Portage Rules", id="tab-config"):
                with TabbedContent(id="config-subtabs"):
                    with TabPane("package.use", id="subtab-use"):
                        yield DataTable(id="use-table", cursor_type="row", classes="table-pane")
                        with Horizontal(classes="action-row"):
                            yield Button("Add USE Rule", id="btn-use-add", variant="primary")
                            yield Button("Edit", id="btn-use-edit", variant="default")
                            yield Button("Delete", id="btn-use-del", variant="error")
                    with TabPane("package.accept_keywords", id="subtab-kw"):
                        yield DataTable(id="kw-table", cursor_type="row", classes="table-pane")
                        with Horizontal(classes="action-row"):
                            yield Button("Add Keyword", id="btn-kw-add", variant="primary")
                            yield Button("Edit", id="btn-kw-edit", variant="default")
                            yield Button("Delete", id="btn-kw-del", variant="error")
                    with TabPane("package.license", id="subtab-lic"):
                        yield DataTable(id="lic-table", cursor_type="row", classes="table-pane")
                        with Horizontal(classes="action-row"):
                            yield Button("Add License Rule", id="btn-lic-add", variant="primary")
                            yield Button("Edit", id="btn-lic-edit", variant="default")
                            yield Button("Delete", id="btn-lic-del", variant="error")

            # 5. Overlays (eselect repository)
            with TabPane("5 Overlays", id="tab-overlays"):
                with Horizontal(classes="toolbar"):
                    yield Input(placeholder="Filter overlays (e.g., guru, steam-overlay)...", id="overlay-filter")
                    yield Button("Refresh", id="btn-overlay-refresh", variant="default")
                    yield Button("Enable", id="btn-overlay-enable", variant="primary")
                    yield Button("Sync", id="btn-overlay-sync", variant="default")
                    yield Button("Disable", id="btn-overlay-disable", variant="error")
                yield DataTable(id="overlay-table", cursor_type="row", classes="table-pane")

            # 6. Maintenance
            with TabPane("6 Maintenance", id="tab-maint"):
                with Vertical(classes="section-box"):
                    yield Label("System Maintenance Tools", classes="section-title")
                    with Horizontal(classes="action-row"):
                        yield Button("Clean Orphans (--depclean)", id="btn-depclean", variant="warning")
                        yield Button("Merge Configs (dispatch-conf / etc-update)", id="btn-cfg-merge", variant="primary")
                        yield Button("Refresh News", id="btn-news-refresh", variant="default")
                with Vertical(classes="table-pane"):
                    yield Label("Gentoo News (eselect news) — Select a row and click Read", classes="section-title")
                    yield DataTable(id="news-table", cursor_type="row")
                    with Horizontal(classes="action-row"):
                        yield Button("Read Selected News", id="btn-news-read", variant="primary")

        yield Static("Ready.", id="global-status", classes="status-bar")
        yield Footer()

    def on_mount(self) -> None:
        search_tbl = self.query_one("#search-table", DataTable)
        search_tbl.add_columns("Package", "Status", "Latest", "Description")

        inst_tbl = self.query_one("#installed-table", DataTable)
        inst_tbl.add_columns("Package", "Version", "Repo", "Description")

        use_tbl = self.query_one("#use-table", DataTable)
        use_tbl.add_columns("Atom", "USE Flags", "File")

        kw_tbl = self.query_one("#kw-table", DataTable)
        kw_tbl.add_columns("Atom", "Keywords", "File")

        lic_tbl = self.query_one("#lic-table", DataTable)
        lic_tbl.add_columns("Atom", "Licenses", "File")

        ov_tbl = self.query_one("#overlay-table", DataTable)
        ov_tbl.add_columns("Overlay", "Status", "Description")

        news_tbl = self.query_one("#news-table", DataTable)
        news_tbl.add_columns("#", "Status", "Date", "Title")

        self.refresh_installed()
        self.refresh_rules()
        self.refresh_overlays()
        self.refresh_news()
        if self.backend.is_demo:
            self.run_search("")

    # --- Helpers ---

    def set_status(self, msg: str) -> None:
        self.query_one("#global-status", Static).update(msg)

    def action_switch_tab(self, tab_id: str) -> None:
        self.query_one("#main-tabs", TabbedContent).active = tab_id

    def action_focus_search(self) -> None:
        self.action_switch_tab("tab-search")
        self.query_one("#search-input", Input).focus()

    def action_refresh_active(self) -> None:
        self.backend.invalidate_cache()
        active = self.query_one("#main-tabs", TabbedContent).active
        if active == "tab-installed":
            self.refresh_installed()
        elif active == "tab-config":
            self.refresh_rules()
        elif active == "tab-overlays":
            self.refresh_overlays()
        elif active == "tab-maint":
            self.refresh_news()
        else:
            q = self.query_one("#search-input", Input).value
            if q or self.backend.is_demo:
                self.run_search(q)

    def _run_command_spec(self, spec: CommandSpec, *, on_done=None) -> None:
        def after_run(rc: int | None) -> None:
            self.backend.invalidate_cache()
            if rc == 0:
                self.set_status(f"Completed: {spec.title}")
            else:
                self.set_status(f"Finished with exit code {rc}: {spec.title}")
            if on_done:
                on_done(rc)

        if spec.pretend_argv:
            def after_pretend(confirmed: bool | None) -> None:
                if confirmed:
                    self.push_screen(
                        CommandRunnerModal(spec, demo=self.backend.is_demo),
                        after_run,
                    )
                else:
                    self.set_status(f"Cancelled: {spec.title}")

            self.push_screen(
                PretendConfirmModal(spec, demo=self.backend.is_demo),
                after_pretend,
            )
        else:
            self.push_screen(
                CommandRunnerModal(spec, demo=self.backend.is_demo),
                after_run,
            )

    def _ensure_priv_for_config_write(self) -> bool:
        if self.backend.is_demo:
            return True
        try:
            esc = detect_escalator()
        except PrivilegeError as exc:
            self.notify(str(exc), severity="error")
            return False
        if esc == "sudo" and needs_tty_auth("sudo"):
            with self.suspend():
                print("\n[gpkg] Authentication required to edit /etc/portage...")
                if not prime_sudo_tty():
                    self.notify("Authentication cancelled.", severity="warning")
                    return False
        return True

    # --- Search Tab ---

    @work(exclusive=True, thread=True)
    def run_search(self, query: str) -> None:
        search_desc = self.query_one("#chk-search-desc", Checkbox).value
        self.call_from_thread(self.set_status, f"Searching for '{query}'...")
        t0 = time.perf_counter()
        results = self.backend.search(query, search_desc=search_desc)
        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        self.call_from_thread(self._populate_search_table, results, query, elapsed_ms)

    def _populate_search_table(
        self, results: list[PackageInfo], query: str, elapsed_ms: int = 0
    ) -> None:
        self._search_results = results
        self._selected_search_pkg = None
        tbl = self.query_one("#search-table", DataTable)
        tbl.clear()
        for idx, pkg in enumerate(results):
            tbl.add_row(
                pkg.atom,
                pkg.status_label,
                pkg.latest_version,
                pkg.description[:72],
                key=str(idx),
            )
        self._update_search_detail(None)
        self.set_status(f"Found {len(results)} package(s) for '{query}' ({elapsed_ms} ms).")

    def _update_search_detail(self, pkg: PackageInfo | None) -> None:
        self._selected_search_pkg = pkg
        detail = self.query_one("#search-detail", Static)
        btns = (
            "#btn-search-install",
            "#btn-search-reinstall",
            "#btn-search-use",
            "#btn-search-kw",
        )
        for b in btns:
            self.query_one(b, Button).disabled = pkg is None
        self._configure_license_button("#btn-search-lic", pkg)
        if pkg is None:
            detail.update("Select a package to view details.")
            return
        lines = [
            f"Atom: {pkg.atom}",
            f"Latest: {pkg.latest_version or 'unknown'}",
            f"Installed: {pkg.installed_version or 'not installed'}",
            f"In @world: {'yes' if pkg.in_world else 'no'}",
        ]
        if pkg.license:
            lines.append(self._format_license_line(pkg))
        if pkg.homepage:
            lines.append(f"Homepage: {pkg.homepage}")
        if pkg.description:
            lines.append(f"\n{pkg.description}")
        detail.update("\n".join(lines))

    # --- Installed Tab ---

    @work(exclusive=True, thread=True)
    def refresh_installed(self) -> None:
        world_only = self.query_one("#switch-world-only", Switch).value
        self.call_from_thread(self.set_status, "Loading installed packages...")
        pkgs = self.backend.list_installed(world_only=world_only)
        self.call_from_thread(self._set_installed_packages, pkgs)

    def _set_installed_packages(self, pkgs: list[PackageInfo]) -> None:
        self._installed_all = pkgs
        self._apply_installed_filter()

    def _apply_installed_filter(self) -> None:
        q = self.query_one("#installed-filter", Input).value.strip().lower()
        filtered = [
            p
            for p in self._installed_all
            if not q or q in p.atom.lower() or q in p.description.lower()
        ]
        self._installed_filtered = filtered
        tbl = self.query_one("#installed-table", DataTable)
        tbl.clear()
        for idx, pkg in enumerate(filtered):
            tbl.add_row(
                pkg.atom,
                pkg.installed_version,
                pkg.repository or "gentoo",
                pkg.description[:64],
                key=str(idx),
            )
        self._update_installed_detail(None)
        self.set_status(f"Showing {len(filtered)} installed package(s).")

    def _update_installed_detail(self, pkg: PackageInfo | None) -> None:
        self._selected_installed_pkg = pkg
        detail = self.query_one("#installed-detail", Static)
        for b in (
            "#btn-inst-uninstall",
            "#btn-inst-reinstall",
            "#btn-inst-use",
            "#btn-inst-kw",
        ):
            self.query_one(b, Button).disabled = pkg is None
        self._configure_license_button("#btn-inst-lic", pkg)
        if pkg is None:
            detail.update("Select an installed package.")
            return
        use_str = " ".join(pkg.use_flags[:16]) + (" ..." if len(pkg.use_flags) > 16 else "")
        lines = [
            f"Atom: {pkg.atom}",
            f"Version: {pkg.installed_version}",
            f"Slot: {pkg.slot or '0'} | Repo: {pkg.repository or 'gentoo'}",
            f"In @world: {'yes' if pkg.in_world else 'no'}",
        ]
        if pkg.license:
            lines.append(self._format_license_line(pkg))
        if use_str:
            lines.append(f"USE: {use_str}")
        if pkg.description:
            lines.append(f"\n{pkg.description}")
        detail.update("\n".join(lines))

    # --- USE & Keywords Tab ---

    def _configure_license_button(self, button_id: str, pkg: PackageInfo | None) -> None:
        btn = self.query_one(button_id, Button)
        if pkg is None:
            btn.label = "Accept License"
            btn.variant = "default"
            btn.disabled = True
            return

        accepted, _missing = self.backend.check_license_status(pkg)
        pkg_rules = self.backend.find_package_license_rules(pkg.atom)
        if accepted is False:
            btn.label = "Accept License"
            btn.variant = "success"
            btn.disabled = False
        elif pkg_rules:
            btn.label = "Remove License Rule"
            btn.variant = "error"
            btn.disabled = False
        elif accepted is True:
            btn.label = "License Accepted (global)"
            btn.variant = "default"
            btn.disabled = True
        else:
            btn.label = "Accept License (*)"
            btn.variant = "default"
            btn.disabled = False

    def _toggle_package_license(self, pkg: PackageInfo) -> None:
        if not self._ensure_priv_for_config_write():
            return
        accepted, _missing = self.backend.check_license_status(pkg)
        pkg_rules = self.backend.find_package_license_rules(pkg.atom)
        try:
            if accepted is False or not pkg_rules:
                target, value = self.backend.accept_package_license(pkg)
                self.notify(f"Accepted license ({value}) for {pkg.atom} in {target}")
            else:
                self.backend.remove_package_license(pkg.atom)
                self.notify(f"Removed license rule for {pkg.atom}")
            self.refresh_rules()
            if self._selected_search_pkg is not None:
                self._update_search_detail(self._selected_search_pkg)
            if self._selected_installed_pkg is not None:
                self._update_installed_detail(self._selected_installed_pkg)
        except Exception as exc:
            self.notify(f"Failed to update license rule: {exc}", severity="error")

    def _format_license_line(self, pkg: PackageInfo) -> str:
        accepted, missing = self.backend.check_license_status(pkg)
        if accepted is True:
            return f"License: {pkg.license} [Accepted]"
        if accepted is False:
            missing_str = ", ".join(missing)
            return f"License: {pkg.license} [NOT ACCEPTED: {missing_str}]"
        return f"License: {pkg.license}"

    def _default_license_value(self, pkg: PackageInfo) -> str:
        accepted, missing = self.backend.check_license_status(pkg)
        if accepted is False and missing:
            return " ".join(missing)
        return pkg.license or "*"

    def refresh_rules(self) -> None:
        self._use_rules = self.backend.list_rules("package.use")
        self._kw_rules = self.backend.list_rules("package.accept_keywords")
        self._lic_rules = self.backend.list_rules("package.license")

        use_tbl = self.query_one("#use-table", DataTable)
        use_tbl.clear()
        for idx, r in enumerate(self._use_rules):
            use_tbl.add_row(r.atom, r.value, Path(r.source_file).name if r.source_file else "gpkg", key=str(idx))

        kw_tbl = self.query_one("#kw-table", DataTable)
        kw_tbl.clear()
        for idx, r in enumerate(self._kw_rules):
            kw_tbl.add_row(r.atom, r.value, Path(r.source_file).name if r.source_file else "gpkg", key=str(idx))

        lic_tbl = self.query_one("#lic-table", DataTable)
        lic_tbl.clear()
        for idx, r in enumerate(self._lic_rules):
            lic_tbl.add_row(r.atom, r.value, Path(r.source_file).name if r.source_file else "gpkg", key=str(idx))

    def _open_rule_editor(self, subdir: str, atom: str = "", value: str = "") -> None:
        def on_saved(result: tuple[str, str] | None) -> None:
            if not result:
                return
            if not self._ensure_priv_for_config_write():
                return
            try:
                target = self.backend.save_rule(subdir, result[0], result[1])
                self.notify(f"Saved {result[0]} to {target}")
                self.refresh_rules()
                if self._selected_search_pkg is not None:
                    self._update_search_detail(self._selected_search_pkg)
                if self._selected_installed_pkg is not None:
                    self._update_installed_detail(self._selected_installed_pkg)
                # Refresh active search results when rules (e.g., license/keywords) change
                q = self.query_one("#search-input", Input).value.strip()
                if q:
                    self.run_search(q)
            except Exception as exc:
                self.notify(f"Failed to save rule: {exc}", severity="error")

        if subdir == "package.license":
            available = self.backend.list_available_licenses()
            self.push_screen(
                LicensePickerModal(available, atom=atom, value=value),
                on_saved,
            )
            return

        if subdir == "package.use":
            title = "Edit package.use Rule"
            label = "USE flags (space-separated, e.g., wayland -X):"
            placeholder = "wayland vulkan"
        else:
            title = "Edit package.accept_keywords Rule"
            label = "Keywords (e.g., ~amd64):"
            placeholder = detect_default_keyword()
            if not value:
                value = detect_default_keyword()

        self.push_screen(
            RuleEditorModal(title, label, atom=atom, value=value, placeholder=placeholder),
            on_saved,
        )

    # --- Overlays Tab ---

    @work(exclusive=True, thread=True)
    def refresh_overlays(self) -> None:
        repos = self.backend.list_overlays()
        self.call_from_thread(self._set_overlays, repos)

    def _set_overlays(self, repos: list[OverlayRepo]) -> None:
        self._overlays_all = repos
        self._apply_overlay_filter()

    def _apply_overlay_filter(self) -> None:
        q = self.query_one("#overlay-filter", Input).value.strip().lower()
        filtered = [
            r for r in self._overlays_all if not q or q in r.name.lower() or q in r.description.lower()
        ]
        self._overlays_filtered = filtered
        tbl = self.query_one("#overlay-table", DataTable)
        tbl.clear()
        for idx, r in enumerate(filtered):
            tbl.add_row(
                r.name,
                "enabled" if r.enabled else "available",
                r.description or r.source,
                key=str(idx),
            )

    def _selected_overlay(self) -> OverlayRepo | None:
        tbl = self.query_one("#overlay-table", DataTable)
        if tbl.row_count == 0 or tbl.cursor_row < 0 or tbl.cursor_row >= len(self._overlays_filtered):
            return None
        return self._overlays_filtered[tbl.cursor_row]

    # --- Maintenance / News Tab ---

    @work(exclusive=True, thread=True)
    def refresh_news(self) -> None:
        items = self.backend.list_news()
        self.call_from_thread(self._populate_news, items)

    def _populate_news(self, items: list[NewsItem]) -> None:
        self._news_items = items
        tbl = self.query_one("#news-table", DataTable)
        tbl.clear()
        for idx, item in enumerate(items):
            tbl.add_row(
                str(item.index),
                "NEW" if item.unread else "read",
                item.date,
                item.title,
                key=str(idx),
            )

    # --- Event Handlers ---

    def on_input_submitted(self, event: Input.Submitted) -> None:
        if event.input.id == "search-input":
            self.run_search(event.value)

    def on_input_changed(self, event: Input.Changed) -> None:
        if event.input.id == "installed-filter":
            self._apply_installed_filter()
        elif event.input.id == "overlay-filter":
            self._apply_overlay_filter()

    def on_switch_changed(self, event: Switch.Changed) -> None:
        if event.switch.id == "switch-world-only":
            self.refresh_installed()

    def on_data_table_row_highlighted(self, event: DataTable.RowHighlighted) -> None:
        if event.data_table.id == "search-table":
            idx = event.cursor_row
            if 0 <= idx < len(self._search_results):
                self._update_search_detail(self._search_results[idx])
        elif event.data_table.id == "installed-table":
            idx = event.cursor_row
            if 0 <= idx < len(self._installed_filtered):
                self._update_installed_detail(self._installed_filtered[idx])

    def on_button_pressed(self, event: Button.Pressed) -> None:
        bid = event.button.id
        if bid == "btn-search":
            self.run_search(self.query_one("#search-input", Input).value)

        elif bid == "btn-search-install" and self._selected_search_pkg:
            spec = self.backend.build_install_spec(self._selected_search_pkg.atom, reinstall=False)
            self._run_command_spec(spec, on_done=lambda _rc: self.refresh_installed())

        elif bid == "btn-search-reinstall" and self._selected_search_pkg:
            spec = self.backend.build_install_spec(self._selected_search_pkg.atom, reinstall=True)
            self._run_command_spec(spec, on_done=lambda _rc: self.refresh_installed())

        elif bid == "btn-search-use" and self._selected_search_pkg:
            self._open_rule_editor("package.use", atom=self._selected_search_pkg.atom)

        elif bid == "btn-search-kw" and self._selected_search_pkg:
            self._open_rule_editor(
                "package.accept_keywords",
                atom=self._selected_search_pkg.atom,
                value=detect_default_keyword(),
            )

        elif bid == "btn-search-lic" and self._selected_search_pkg:
            self._toggle_package_license(self._selected_search_pkg)

        elif bid == "btn-installed-refresh":
            self.refresh_installed()

        elif bid == "btn-inst-uninstall" and self._selected_installed_pkg:
            spec = self.backend.build_uninstall_spec(self._selected_installed_pkg.atom)
            self._run_command_spec(spec, on_done=lambda _rc: self.refresh_installed())

        elif bid == "btn-inst-reinstall" and self._selected_installed_pkg:
            spec = self.backend.build_install_spec(self._selected_installed_pkg.atom, reinstall=True)
            self._run_command_spec(spec, on_done=lambda _rc: self.refresh_installed())

        elif bid == "btn-inst-use" and self._selected_installed_pkg:
            self._open_rule_editor("package.use", atom=self._selected_installed_pkg.atom)

        elif bid == "btn-inst-kw" and self._selected_installed_pkg:
            self._open_rule_editor(
                "package.accept_keywords",
                atom=self._selected_installed_pkg.atom,
                value=detect_default_keyword(),
            )

        elif bid == "btn-inst-lic" and self._selected_installed_pkg:
            self._toggle_package_license(self._selected_installed_pkg)

        elif bid == "btn-sync":
            self._run_command_spec(self.backend.build_sync_spec())

        elif bid == "btn-update-world":
            getbinpkg = self.query_one("#chk-binpkg", Checkbox).value
            newuse = self.query_one("#chk-newuse", Checkbox).value
            spec = self.backend.build_world_update_spec(getbinpkg=getbinpkg, newuse=newuse)
            self._run_command_spec(spec, on_done=lambda _rc: self.refresh_installed())

        elif bid == "btn-preserved":
            self._run_command_spec(self.backend.build_preserved_rebuild_spec())

        elif bid == "btn-use-add":
            self._open_rule_editor("package.use")

        elif bid == "btn-use-edit":
            tbl = self.query_one("#use-table", DataTable)
            if 0 <= tbl.cursor_row < len(self._use_rules):
                r = self._use_rules[tbl.cursor_row]
                self._open_rule_editor("package.use", atom=r.atom, value=r.value)

        elif bid == "btn-use-del":
            tbl = self.query_one("#use-table", DataTable)
            if 0 <= tbl.cursor_row < len(self._use_rules):
                r = self._use_rules[tbl.cursor_row]
                if self._ensure_priv_for_config_write():
                    self.backend.delete_rule("package.use", r.atom, r.source_file)
                    self.notify(f"Removed USE rule for {r.atom}")
                    self.refresh_rules()

        elif bid == "btn-kw-add":
            self._open_rule_editor("package.accept_keywords")

        elif bid == "btn-kw-edit":
            tbl = self.query_one("#kw-table", DataTable)
            if 0 <= tbl.cursor_row < len(self._kw_rules):
                r = self._kw_rules[tbl.cursor_row]
                self._open_rule_editor("package.accept_keywords", atom=r.atom, value=r.value)

        elif bid == "btn-kw-del":
            tbl = self.query_one("#kw-table", DataTable)
            if 0 <= tbl.cursor_row < len(self._kw_rules):
                r = self._kw_rules[tbl.cursor_row]
                if self._ensure_priv_for_config_write():
                    self.backend.delete_rule("package.accept_keywords", r.atom, r.source_file)
                    self.notify(f"Removed keyword rule for {r.atom}")
                    self.refresh_rules()

        elif bid == "btn-lic-add":
            self._open_rule_editor("package.license")

        elif bid == "btn-lic-edit":
            tbl = self.query_one("#lic-table", DataTable)
            if 0 <= tbl.cursor_row < len(self._lic_rules):
                r = self._lic_rules[tbl.cursor_row]
                self._open_rule_editor("package.license", atom=r.atom, value=r.value)

        elif bid == "btn-lic-del":
            tbl = self.query_one("#lic-table", DataTable)
            if 0 <= tbl.cursor_row < len(self._lic_rules):
                r = self._lic_rules[tbl.cursor_row]
                if self._ensure_priv_for_config_write():
                    self.backend.delete_rule("package.license", r.atom, r.source_file)
                    self.notify(f"Removed license rule for {r.atom}")
                    self.refresh_rules()

        elif bid == "btn-overlay-refresh":
            self.refresh_overlays()

        elif bid == "btn-overlay-enable":
            ov = self._selected_overlay()
            if ov:
                self._run_command_spec(
                    self.backend.build_overlay_enable_spec(ov.name),
                    on_done=lambda _rc: self.refresh_overlays(),
                )

        elif bid == "btn-overlay-disable":
            ov = self._selected_overlay()
            if ov:
                self._run_command_spec(
                    self.backend.build_overlay_disable_spec(ov.name),
                    on_done=lambda _rc: self.refresh_overlays(),
                )

        elif bid == "btn-overlay-sync":
            ov = self._selected_overlay()
            if ov:
                self._run_command_spec(self.backend.build_overlay_sync_spec(ov.name))

        elif bid == "btn-depclean":
            self._run_command_spec(
                self.backend.build_depclean_spec(),
                on_done=lambda _rc: self.refresh_installed(),
            )

        elif bid == "btn-cfg-merge":
            tool = self.backend.detect_config_tool()
            if not tool:
                self.notify("Neither dispatch-conf nor etc-update was found.", severity="error")
                return
            spec = CommandSpec(
                title=f"Merge Portage Configs ({tool})",
                argv=(tool,),
                needs_root=True,
                interactive_tty=True,
            )
            self._run_command_spec(spec)

        elif bid == "btn-news-refresh":
            self.refresh_news()

        elif bid == "btn-news-read":
            tbl = self.query_one("#news-table", DataTable)
            if 0 <= tbl.cursor_row < len(self._news_items):
                item = self._news_items[tbl.cursor_row]
                content = self.backend.read_news(item.index)
                self.push_screen(NewsReaderModal(f"[{item.index}] {item.title}", content))


def parse_cli_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="gpkg",
        description="Modern Textual TUI package manager for Gentoo Linux (Portage).",
    )
    parser.add_argument(
        "--demo",
        action="store_true",
        help="Run with a simulated Portage backend (safe for previewing on any system).",
    )
    parser.add_argument(
        "--version",
        action="version",
        version=f"gpkg {__version__}",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> None:
    args = parse_cli_args(argv)
    backend: PortageBackend = MockPortageBackend() if args.demo else PortageBackend()
    app = GpkgApp(backend=backend)
    app.run()


if __name__ == "__main__":
    main(sys.argv[1:])
