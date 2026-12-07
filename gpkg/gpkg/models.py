"""Typed data models for gpkg."""

from __future__ import annotations

from dataclasses import dataclass, field


@dataclass(frozen=True)
class PackageInfo:
    """Represents a Portage package from search or installed database."""

    atom: str  # e.g., "app-editors/neovim"
    latest_version: str = ""
    installed_version: str = ""
    description: str = ""
    homepage: str = ""
    slot: str = ""
    repository: str = ""
    license: str = ""
    use_flags: tuple[str, ...] = field(default_factory=tuple)
    in_world: bool = False

    @property
    def is_installed(self) -> bool:
        return bool(self.installed_version)

    @property
    def status_label(self) -> str:
        if self.in_world and self.is_installed:
            return "[@world]"
        if self.is_installed:
            return "[installed]"
        return ""


@dataclass(frozen=True)
class PortageRule:
    """Represents a line in package.use or package.accept_keywords."""

    atom: str
    value: str  # space-separated USE flags or keywords (e.g., "~amd64")
    source_file: str = ""


@dataclass(frozen=True)
class OverlayRepo:
    """Represents a repository entry from `eselect repository list`."""

    name: str
    enabled: bool
    source: str = ""  # e.g., "https://github.com/..."
    description: str = ""


@dataclass(frozen=True)
class NewsItem:
    """Represents an entry from `eselect news list`."""

    index: int
    date: str
    title: str
    unread: bool = False


@dataclass(frozen=True)
class CommandSpec:
    """Describes a command to run, optionally with a pretend preview first."""

    title: str
    argv: tuple[str, ...]
    needs_root: bool = True
    pretend_argv: tuple[str, ...] | None = None
    interactive_tty: bool = False
    post_hook_argv: tuple[str, ...] | None = None
