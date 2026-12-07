"""Portage backend: search, installed packages, USE/keywords, overlays, news, and command builders."""

from __future__ import annotations

import os
import platform
import re
import shutil
import subprocess
from pathlib import Path

from .models import CommandSpec, NewsItem, OverlayRepo, PackageInfo, PortageRule
from .privilege import atomic_write_file

# EIX custom format: category/name<TAB>latest<TAB>installed<TAB>description<TAB>homepage
EIX_FORMAT = (
    "<category>/<name>\t"
    "<bestversion*:NAMEVERSION>\t"
    "<installedversions:NAMEVERSION>\t"
    "<description>\t"
    "<homepage>\n"
)

_PF_VERSION_RE = re.compile(r"^(.+?)-(\d.*)$")
_EMERGE_ATOM_RE = re.compile(r"^\*\s+([a-zA-Z0-9_+.-]+/[a-zA-Z0-9_+.-]+)")
_NEWS_LINE_RE = re.compile(r"^\s*\[(\d+)\]\s+(N\s+)?(\d{4}-\d{2}-\d{2})\s+(.*)$")
_REPO_LINE_RE = re.compile(r"^\s*\[\d+\]\s+([^\s*]+)\s*(\*)?\s*(.*)$")


def split_pf(pf: str) -> tuple[str, str]:
    """Split a Portage PF string like 'neovim-0.10.2-r1' into ('neovim', '0.10.2-r1')."""
    match = _PF_VERSION_RE.match(pf)
    if not match:
        return pf, ""
    return match.group(1), match.group(2)


def _version_sort_key(version: str) -> tuple[int, tuple[tuple[int, int | str], ...]]:
    """Lightweight natural sort key for Gentoo versions (deprioritizing 9999 live ebuilds)."""
    is_live = 0 if "9999" in version else 1
    parts: list[tuple[int, int | str]] = []
    for tok in re.findall(r"\d+|[a-zA-Z]+", version):
        if tok.isdigit():
            parts.append((1, int(tok)))
        else:
            parts.append((0, tok))
    return (is_live, tuple(parts))


def parse_md5_cache_fields(raw: str) -> dict[str, str]:
    """Extract DESCRIPTION, HOMEPAGE, LICENSE, SLOT from a Portage md5-cache file."""
    fields: dict[str, str] = {}
    wanted = {"DESCRIPTION", "HOMEPAGE", "LICENSE", "SLOT"}
    for line in raw.splitlines():
        if "=" not in line:
            continue
        key, val = line.split("=", 1)
        if key in wanted:
            fields[key] = val.strip()
            if len(fields) == len(wanted):
                break
    return fields


def detect_default_keyword() -> str:
    """Return the default testing keyword for the current architecture (e.g. '~amd64')."""
    machine = platform.machine().lower()
    mapping = {
        "x86_64": "~amd64",
        "amd64": "~amd64",
        "aarch64": "~arm64",
        "arm64": "~arm64",
        "riscv64": "~riscv",
        "ppc64le": "~ppc64",
    }
    return mapping.get(machine, "~amd64")


def parse_world_file(raw: str) -> set[str]:
    """Parse /var/lib/portage/world into a set of category/package atoms."""
    atoms: set[str] = set()
    for line in raw.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        atoms.add(stripped)
    return atoms


def parse_eix_output(raw: str, world_atoms: set[str] | None = None) -> list[PackageInfo]:
    """Parse tab-delimited output from `eix --pure-packages --format ...`."""
    world = world_atoms or set()
    results: list[PackageInfo] = []
    for line in raw.splitlines():
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) < 4:
            continue
        atom = parts[0].strip()
        if "/" not in atom:
            continue
        latest = parts[1].strip()
        installed = parts[2].strip()
        desc = parts[3].strip()
        homepage = parts[4].strip() if len(parts) > 4 else ""
        lic = parts[5].strip() if len(parts) > 5 else ""
        results.append(
            PackageInfo(
                atom=atom,
                latest_version=latest,
                installed_version=installed,
                description=desc,
                homepage=homepage,
                license=lic,
                in_world=atom in world,
            )
        )
    return results


def parse_emerge_search_output(
    raw: str, world_atoms: set[str] | None = None
) -> list[PackageInfo]:
    """Parse output of `emerge --color=n --search <query>`."""
    world = world_atoms or set()
    results: list[PackageInfo] = []

    atom = ""
    latest = ""
    installed = ""
    desc = ""
    homepage = ""
    lic = ""

    def flush() -> None:
        if atom:
            results.append(
                PackageInfo(
                    atom=atom,
                    latest_version=latest,
                    installed_version=installed,
                    description=desc,
                    homepage=homepage,
                    license=lic,
                    in_world=atom in world,
                )
            )

    for line in raw.splitlines():
        m = _EMERGE_ATOM_RE.match(line)
        if m:
            flush()
            atom = m.group(1)
            latest = ""
            installed = ""
            desc = ""
            homepage = ""
            lic = ""
            continue
        if not atom:
            continue
        stripped = line.strip()
        if stripped.startswith("Latest version available:"):
            latest = stripped.split(":", 1)[1].strip()
        elif stripped.startswith("Latest version installed:"):
            val = stripped.split(":", 1)[1].strip()
            installed = "" if val.lower().startswith("[ not installed") else val
        elif stripped.startswith("Homepage:"):
            homepage = stripped.split(":", 1)[1].strip()
        elif stripped.startswith("Description:"):
            desc = stripped.split(":", 1)[1].strip()
        elif stripped.startswith("License:"):
            lic = stripped.split(":", 1)[1].strip()

    flush()
    return results


def parse_portage_rules(raw: str, source_file: str = "") -> list[PortageRule]:
    """Parse lines from package.use or package.accept_keywords."""
    rules: list[PortageRule] = []
    for line in raw.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        parts = stripped.split(None, 1)
        atom = parts[0]
        value = parts[1].strip() if len(parts) > 1 else ""
        rules.append(PortageRule(atom=atom, value=value, source_file=source_file))
    return rules


def upsert_portage_rule_text(existing_text: str, atom: str, value: str) -> str:
    """Insert or replace a rule for `atom` in a Portage config file text."""
    lines = existing_text.splitlines()
    new_line = f"{atom} {value}".strip()
    replaced = False
    out: list[str] = []
    for line in lines:
        stripped = line.strip()
        if stripped and not stripped.startswith("#"):
            parts = stripped.split(None, 1)
            if parts[0] == atom:
                if not replaced:
                    out.append(new_line)
                    replaced = True
                continue
        out.append(line)
    if not replaced:
        if not out:
            out.append("# Managed by gpkg")
        out.append(new_line)
    return "\n".join(out).rstrip() + "\n"


def remove_portage_rule_text(existing_text: str, atom: str) -> str:
    """Remove all rule lines matching `atom` from a Portage config file text."""
    out: list[str] = []
    for line in existing_text.splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith("#"):
            parts = stripped.split(None, 1)
            if parts[0] == atom:
                continue
        out.append(line)
    if not out:
        return "# Managed by gpkg\n"
    return "\n".join(out).rstrip() + "\n"


def parse_license_groups(raw: str) -> list[str]:
    """Parse /var/db/repos/gentoo/profiles/license_groups into ['@GROUP', ...]."""
    return list(parse_license_group_map(raw).keys())


def parse_license_group_map(raw: str) -> dict[str, set[str]]:
    """Parse profiles/license_groups into {'@GROUP': {'LIC1', '@SUBGROUP', ...}}."""
    groups: dict[str, set[str]] = {}
    for line in raw.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        parts = stripped.split()
        if not parts:
            continue
        key = f"@{parts[0]}"
        groups.setdefault(key, set()).update(parts[1:])
    return groups


def parse_make_conf_accept_license(raw: str) -> list[str]:
    """Extract ACCEPT_LICENSE tokens from /etc/portage/make.conf (default: -* @FREE)."""
    tokens: list[str] = ["-*", "@FREE"]
    # Match ACCEPT_LICENSE="..." or ACCEPT_LICENSE='...' or unquoted single token
    for match in re.finditer(
        r'^\s*ACCEPT_LICENSE\s*=\s*(?:"([^"]*)"|\'([^\']*)\'|([^\s#]+))',
        raw,
        flags=re.MULTILINE,
    ):
        val = match.group(1) or match.group(2) or match.group(3) or ""
        parts = val.split()
        if parts and parts[0] == "${ACCEPT_LICENSE}":
            tokens.extend(parts[1:])
        else:
            tokens = parts
    return tokens


def extract_license_tokens(license_expr: str) -> list[str]:
    """Extract individual license names from a Portage LICENSE expression."""
    tokens: list[str] = []
    seen: set[str] = set()
    for tok in license_expr.split():
        if tok in ("(", ")", "||") or tok.endswith("?"):
            continue
        if tok not in seen:
            seen.add(tok)
            tokens.append(tok)
    return tokens


def _atom_rule_matches(rule_atom: str, pkg_atom: str) -> bool:
    """Return True if a package.license atom pattern matches `category/package`."""
    cleaned = rule_atom.strip()
    if cleaned in ("*/*", "*"):
        return True
    # Strip version operators like >=, <=, =, ~, <, >
    cleaned = re.sub(r"^[><=~]+", "", cleaned)
    # Strip slot/repo suffixes (:slot, ::repo)
    cleaned = cleaned.split(":", 1)[0]
    if cleaned == pkg_atom:
        return True
    if cleaned.endswith("/*") and "/" in pkg_atom:
        return pkg_atom.split("/", 1)[0] == cleaned.split("/", 1)[0]
    # Handle versioned atoms like app-editors/vscode-1.95.0
    if "/" in cleaned and "/" in pkg_atom:
        r_cat, r_pf = cleaned.split("/", 1)
        p_cat, p_name = pkg_atom.split("/", 1)
        if r_cat == p_cat:
            r_name, _ = split_pf(r_pf)
            if r_name == p_name:
                return True
    return False


def _is_exact_package_rule(rule_atom: str, pkg_atom: str) -> bool:
    """Return True if rule_atom targets `pkg_atom` specifically (excluding */* and cat/*)."""
    cleaned = rule_atom.strip()
    if cleaned in ("*/*", "*") or cleaned.endswith("/*"):
        return False
    return _atom_rule_matches(cleaned, pkg_atom)


def _expand_license_token(token: str, group_map: dict[str, set[str]]) -> set[str]:
    """Recursively expand a license or @GROUP token into individual license names."""
    if not token.startswith("@"):
        return {token}
    expanded: set[str] = set()
    stack = [token]
    visited: set[str] = set()
    while stack:
        cur = stack.pop()
        if cur in visited:
            continue
        visited.add(cur)
        for member in group_map.get(cur, ()):
            if member.startswith("@"):
                stack.append(member)
            else:
                expanded.add(member)
    return expanded


def evaluate_license_acceptance(
    atom: str,
    license_expr: str,
    global_tokens: list[str],
    pkg_rules: list[PortageRule],
    group_map: dict[str, set[str]],
) -> tuple[bool, list[str]]:
    """Evaluate whether all licenses in `license_expr` are accepted for `atom`.

    Returns:
        (is_accepted, missing_licenses)
    """
    required = extract_license_tokens(license_expr)
    if not required:
        return True, []

    effective_tokens = list(global_tokens)
    for rule in pkg_rules:
        if _atom_rule_matches(rule.atom, atom):
            effective_tokens.extend(rule.value.split())

    accept_all = False
    accepted: set[str] = set()
    denied: set[str] = set()

    for tok in effective_tokens:
        if tok == "*":
            accept_all = True
            denied.clear()
        elif tok == "-*":
            accept_all = False
            accepted.clear()
            denied.clear()
        elif tok.startswith("-"):
            neg = _expand_license_token(tok[1:], group_map)
            accepted.difference_update(neg)
            denied.update(neg)
        else:
            pos = _expand_license_token(tok, group_map)
            accepted.update(pos)
            denied.difference_update(pos)

    missing = [
        lic for lic in required if not ((accept_all and lic not in denied) or lic in accepted)
    ]
    return (len(missing) == 0), missing


def parse_eselect_news_list(raw: str) -> list[NewsItem]:
    """Parse output of `eselect --brief news list` or `eselect news list`."""
    items: list[NewsItem] = []
    for line in raw.splitlines():
        m = _NEWS_LINE_RE.match(line)
        if not m:
            continue
        items.append(
            NewsItem(
                index=int(m.group(1)),
                unread=bool(m.group(2)),
                date=m.group(3),
                title=m.group(4).strip(),
            )
        )
    return items


def parse_eselect_repo_list(raw: str) -> list[OverlayRepo]:
    """Parse output of `eselect repository list`."""
    repos: list[OverlayRepo] = []
    for line in raw.splitlines():
        m = _REPO_LINE_RE.match(line)
        if not m:
            continue
        name = m.group(1).strip()
        enabled = bool(m.group(2))
        rest = m.group(3).strip()
        source = ""
        desc = rest
        url_match = re.search(r"\((https?://[^)]+|git://[^)]+)\)", rest)
        if url_match:
            source = url_match.group(1)
            desc = rest.replace(url_match.group(0), "").strip(" -")
        repos.append(
            OverlayRepo(name=name, enabled=enabled, source=source, description=desc)
        )
    return repos


class PortageBackend:
    """Live Portage backend operating on a Gentoo Linux system."""

    def __init__(
        self,
        *,
        world_file: Path = Path("/var/lib/portage/world"),
        vdb_dir: Path = Path("/var/db/pkg"),
        portage_dir: Path = Path("/etc/portage"),
        repos_dir: Path = Path("/var/db/repos"),
    ) -> None:
        self.world_file = world_file
        self.vdb_dir = vdb_dir
        self.portage_dir = portage_dir
        self.repos_dir = repos_dir
        # In-memory caches for instant search & detail rendering
        self._repo_index: dict[str, tuple[str, str, Path]] | None = None
        self._installed_map: dict[str, str] | None = None
        self._license_group_map_cache: dict[str, set[str]] | None = None

    def invalidate_cache(self) -> None:
        """Clear in-memory caches after sync/install/uninstall/overlay changes."""
        self._repo_index = None
        self._installed_map = None
        self._license_group_map_cache = None

    @property
    def is_demo(self) -> bool:
        return False

    def has_eix(self) -> bool:
        return shutil.which("eix") is not None

    def _iter_repo_roots(self) -> list[Path]:
        repo_roots: list[Path] = []
        if self.repos_dir.is_dir():
            try:
                repo_roots.extend(sorted(p for p in self.repos_dir.iterdir() if p.is_dir()))
            except OSError:
                pass
        legacy_portage = Path("/usr/portage")
        if legacy_portage.is_dir() and legacy_portage not in repo_roots:
            repo_roots.append(legacy_portage)
        return repo_roots

    def _get_repo_index(self) -> dict[str, tuple[str, str, Path]]:
        """Build or return cached {atom: (latest_version, repo_name, md5_cache_path)}."""
        if self._repo_index is not None:
            return self._repo_index

        index: dict[str, tuple[str, str, Path]] = {}
        for repo in self._iter_repo_roots():
            cache_dir = repo / "metadata" / "md5-cache"
            if not cache_dir.is_dir():
                continue
            repo_name = repo.name
            try:
                with os.scandir(cache_dir) as cat_it:
                    for cat_entry in cat_it:
                        if not cat_entry.is_dir() or cat_entry.name.startswith("."):
                            continue
                        cat = cat_entry.name
                        try:
                            with os.scandir(cat_entry.path) as pkg_it:
                                for pkg_entry in pkg_it:
                                    if not pkg_entry.is_file():
                                        continue
                                    name, ver = split_pf(pkg_entry.name)
                                    atom = f"{cat}/{name}"
                                    prev = index.get(atom)
                                    if prev is None or _version_sort_key(ver) > _version_sort_key(prev[0]):
                                        index[atom] = (ver, repo_name, Path(pkg_entry.path))
                        except OSError:
                            continue
            except OSError:
                continue

        self._repo_index = index
        return index

    def _get_installed_version_map(self) -> dict[str, str]:
        """Fast scan of /var/db/pkg/<cat>/<pf> into {atom: installed_version}."""
        if self._installed_map is not None:
            return self._installed_map
        installed: dict[str, str] = {}
        if self.vdb_dir.is_dir():
            try:
                with os.scandir(self.vdb_dir) as cat_it:
                    for cat_entry in cat_it:
                        if not cat_entry.is_dir() or cat_entry.name.startswith("."):
                            continue
                        cat = cat_entry.name
                        try:
                            with os.scandir(cat_entry.path) as pkg_it:
                                for pkg_entry in pkg_it:
                                    if not pkg_entry.is_dir():
                                        continue
                                    name, ver = split_pf(pkg_entry.name)
                                    installed[f"{cat}/{name}"] = ver
                        except OSError:
                            continue
            except OSError:
                pass
        self._installed_map = installed
        return installed

    def _search_md5_cache(self, query: str, world: set[str], limit: int = 150) -> list[PackageInfo]:
        """Instant in-memory search against Portage metadata/md5-cache."""
        index = self._get_repo_index()
        if not index:
            return []

        q = query.lower()
        # Prioritize exact name matches, then prefix matches, then substring matches
        exact: list[str] = []
        name_match: list[str] = []
        atom_match: list[str] = []
        for atom in index:
            atom_l = atom.lower()
            pkg_name = atom_l.split("/", 1)[1] if "/" in atom_l else atom_l
            if atom_l == q or pkg_name == q:
                exact.append(atom)
            elif q in pkg_name:
                name_match.append(atom)
            elif q in atom_l:
                atom_match.append(atom)

        matched_atoms = (sorted(exact) + sorted(name_match) + sorted(atom_match))[:limit]
        installed_map = self._get_installed_version_map()

        results: list[PackageInfo] = []
        for atom in matched_atoms:
            ver, repo_name, cache_path = index[atom]
            fields: dict[str, str] = {}
            try:
                fields = parse_md5_cache_fields(
                    cache_path.read_text(encoding="utf-8", errors="replace")
                )
            except OSError:
                pass
            results.append(
                PackageInfo(
                    atom=atom,
                    latest_version=ver,
                    installed_version=installed_map.get(atom, ""),
                    description=fields.get("DESCRIPTION", ""),
                    homepage=fields.get("HOMEPAGE", ""),
                    slot=fields.get("SLOT", ""),
                    repository=repo_name,
                    license=fields.get("LICENSE", ""),
                    in_world=atom in world,
                )
            )
        return results

    def read_world_atoms(self) -> set[str]:
        if not self.world_file.is_file():
            return set()
        try:
            return parse_world_file(self.world_file.read_text(encoding="utf-8"))
        except OSError:
            return set()

    def search(self, query: str, *, search_desc: bool = False) -> list[PackageInfo]:
        """Fast search using in-memory Portage md5-cache, with eix and emerge fallbacks."""
        query = query.strip()
        if not query:
            return []

        world = self.read_world_atoms()

        # Fast path 1: in-memory Portage metadata/md5-cache (instant, <10ms, always up-to-date)
        if not search_desc:
            cached_results = self._search_md5_cache(query, world)
            if cached_results:
                return cached_results

        # Fast path 2: eix (great for description search or when md5-cache is absent)
        if self.has_eix():
            env = os.environ.copy()
            env["EIX_LIMIT"] = "150"
            eix_cmd = ["eix", "--nocolor", "--pure-packages", "--format", EIX_FORMAT]
            if search_desc:
                eix_cmd.append("-S")
            elif "/" in query:
                eix_cmd.append("-A")
            eix_cmd.append(query)

            proc = subprocess.run(
                eix_cmd,
                capture_output=True,
                text=True,
                env=env,
                check=False,
            )
            if proc.returncode == 0:
                parsed = parse_eix_output(proc.stdout, world_atoms=world)
                if parsed:
                    return parsed

        # Fallback: live emerge --search / --searchdesc
        if shutil.which("emerge"):
            emerge_flag = "--searchdesc" if search_desc else "--search"
            proc = subprocess.run(
                ["emerge", "--color=n", emerge_flag, query],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode == 0:
                return parse_emerge_search_output(proc.stdout, world_atoms=world)

        return []

    def list_available_licenses(self) -> list[str]:
        """Auto-discover Gentoo license groups and individual licenses from Portage repos."""
        groups: set[str] = {"*", "@FREE", "@BINARY-REDISTRIBUTABLE", "@EULA"}
        individual: set[str] = set()

        repo_roots: list[Path] = []
        if self.repos_dir.is_dir():
            try:
                repo_roots.extend(sorted(p for p in self.repos_dir.iterdir() if p.is_dir()))
            except OSError:
                pass
        legacy_portage = Path("/usr/portage")
        if legacy_portage.is_dir():
            repo_roots.append(legacy_portage)

        for repo in repo_roots:
            lg_file = repo / "profiles" / "license_groups"
            if lg_file.is_file():
                try:
                    groups.update(
                        parse_license_groups(lg_file.read_text(encoding="utf-8", errors="replace"))
                    )
                except OSError:
                    pass
            lic_dir = repo / "licenses"
            if lic_dir.is_dir():
                try:
                    for entry in lic_dir.iterdir():
                        if entry.is_file() and not entry.name.startswith("."):
                            individual.add(entry.name)
                except OSError:
                    pass

        ordered_groups = ["*"] + sorted(g for g in groups if g != "*")
        return ordered_groups + sorted(individual, key=str.lower)

    def _load_license_group_map(self) -> dict[str, set[str]]:
        if self._license_group_map_cache is not None:
            return self._license_group_map_cache
        group_map: dict[str, set[str]] = {}
        for repo in self._iter_repo_roots():
            lg_file = repo / "profiles" / "license_groups"
            if lg_file.is_file():
                try:
                    parsed = parse_license_group_map(
                        lg_file.read_text(encoding="utf-8", errors="replace")
                    )
                    for k, v in parsed.items():
                        group_map.setdefault(k, set()).update(v)
                except OSError:
                    pass
        self._license_group_map_cache = group_map
        return group_map

    def _read_global_accept_license(self) -> list[str]:
        make_conf = self.portage_dir / "make.conf"
        if make_conf.is_file():
            try:
                return parse_make_conf_accept_license(
                    make_conf.read_text(encoding="utf-8", errors="replace")
                )
            except OSError:
                pass
        return ["-*", "@FREE"]

    def check_license_status(self, pkg: PackageInfo) -> tuple[bool | None, list[str]]:
        """Check whether `pkg.license` is accepted under make.conf + package.license.

        Returns:
            (None, []) if license metadata is unavailable.
            (True, []) if accepted.
            (False, [missing_licenses...]) if not accepted.
        """
        if not pkg.license.strip():
            return None, []
        global_tokens = self._read_global_accept_license()
        pkg_rules = self.list_rules("package.license")
        group_map = self._load_license_group_map()
        accepted, missing = evaluate_license_acceptance(
            pkg.atom, pkg.license, global_tokens, pkg_rules, group_map
        )
        return accepted, missing

    def find_package_license_rules(self, atom: str) -> list[PortageRule]:
        """Return per-package rules in package.license targeting `atom` (excluding wildcards)."""
        return [
            r
            for r in self.list_rules("package.license")
            if _is_exact_package_rule(r.atom, atom)
        ]

    def accept_package_license(self, pkg: PackageInfo) -> tuple[Path, str]:
        """Accept missing license(s) for `pkg` in /etc/portage/package.license/gpkg."""
        accepted, missing = self.check_license_status(pkg)
        new_tokens = missing if (accepted is False and missing) else (extract_license_tokens(pkg.license) or ["*"])

        # Preserve any existing tokens already in gpkg's rule for this atom
        existing_tokens: list[str] = []
        target = self.resolve_config_target("package.license")
        for r in self.find_package_license_rules(pkg.atom):
            if r.source_file == str(target):
                existing_tokens.extend(r.value.split())

        merged: list[str] = []
        for tok in (*existing_tokens, *new_tokens):
            if tok not in merged:
                merged.append(tok)
        value = " ".join(merged)
        saved_path = self.save_rule("package.license", pkg.atom, value)
        return saved_path, value

    def remove_package_license(self, atom: str) -> list[Path]:
        """Remove all per-package license rules for `atom` from package.license."""
        modified: list[Path] = []
        for rule in self.find_package_license_rules(atom):
            path = self.delete_rule("package.license", rule.atom, rule.source_file)
            if path not in modified:
                modified.append(path)
        return modified

    def list_installed(self, world_only: bool = True) -> list[PackageInfo]:
        """List installed packages by scanning /var/db/pkg (no root required)."""
        world = self.read_world_atoms()
        if not self.vdb_dir.is_dir():
            return []

        packages: list[PackageInfo] = []
        try:
            categories = sorted(self.vdb_dir.iterdir())
        except OSError:
            return []

        for cat_dir in categories:
            if not cat_dir.is_dir() or cat_dir.name.startswith("."):
                continue
            try:
                entries = sorted(cat_dir.iterdir())
            except OSError:
                continue
            for pkg_dir in entries:
                if not pkg_dir.is_dir():
                    continue
                name, version = split_pf(pkg_dir.name)
                atom = f"{cat_dir.name}/{name}"
                in_world = atom in world
                if world_only and not in_world:
                    continue

                desc = self._read_vdb_field(pkg_dir, "DESCRIPTION")
                homepage = self._read_vdb_field(pkg_dir, "HOMEPAGE")
                slot = self._read_vdb_field(pkg_dir, "SLOT")
                repo = self._read_vdb_field(pkg_dir, "repository")
                lic = self._read_vdb_field(pkg_dir, "LICENSE")
                use_raw = self._read_vdb_field(pkg_dir, "USE")
                use_flags = tuple(use_raw.split()) if use_raw else ()

                packages.append(
                    PackageInfo(
                        atom=atom,
                        latest_version=version,
                        installed_version=version,
                        description=desc,
                        homepage=homepage,
                        slot=slot,
                        repository=repo,
                        license=lic,
                        use_flags=use_flags,
                        in_world=in_world,
                    )
                )

        return packages

    @staticmethod
    def _read_vdb_field(pkg_dir: Path, filename: str) -> str:
        path = pkg_dir / filename
        try:
            return path.read_text(encoding="utf-8", errors="replace").strip()
        except OSError:
            return ""

    # --- Portage config files (package.use / package.accept_keywords) ---

    def resolve_config_target(self, subdir_name: str) -> Path:
        """Resolve /etc/portage/<subdir_name>/gpkg (or flat file if not a directory)."""
        base = self.portage_dir / subdir_name
        if base.is_file():
            return base
        return base / "gpkg"

    def list_rules(self, subdir_name: str) -> list[PortageRule]:
        """Read rules from /etc/portage/<subdir_name> (directory or flat file)."""
        base = self.portage_dir / subdir_name
        if base.is_file():
            try:
                return parse_portage_rules(
                    base.read_text(encoding="utf-8", errors="replace"), str(base)
                )
            except OSError:
                return []
        if not base.is_dir():
            return []

        rules: list[PortageRule] = []
        for path in sorted(base.iterdir()):
            if path.is_file() and not path.name.startswith("."):
                try:
                    raw = path.read_text(encoding="utf-8", errors="replace")
                except OSError:
                    continue
                rules.extend(parse_portage_rules(raw, str(path)))
        return rules

    def save_rule(self, subdir_name: str, atom: str, value: str) -> Path:
        target = self.resolve_config_target(subdir_name)
        existing = ""
        if target.is_file():
            existing = target.read_text(encoding="utf-8", errors="replace")
        updated = upsert_portage_rule_text(existing, atom.strip(), value.strip())
        atomic_write_file(target, updated)
        return target

    def delete_rule(self, subdir_name: str, atom: str, source_file: str = "") -> Path:
        target = Path(source_file) if source_file else self.resolve_config_target(subdir_name)
        if not target.is_file():
            return target
        existing = target.read_text(encoding="utf-8", errors="replace")
        updated = remove_portage_rule_text(existing, atom.strip())
        atomic_write_file(target, updated)
        return target

    # --- Overlays (eselect repository) ---

    def list_overlays(self) -> list[OverlayRepo]:
        if not shutil.which("eselect"):
            return []
        proc = subprocess.run(
            ["eselect", "repository", "list"],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            return []
        return parse_eselect_repo_list(proc.stdout)

    # --- Gentoo News (eselect news) ---

    def list_news(self) -> list[NewsItem]:
        if not shutil.which("eselect"):
            return []
        proc = subprocess.run(
            ["eselect", "news", "list"],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            return []
        return parse_eselect_news_list(proc.stdout)

    def read_news(self, index: int) -> str:
        if not shutil.which("eselect"):
            return "eselect is not installed on this system."
        proc = subprocess.run(
            ["eselect", "news", "read", str(index)],
            capture_output=True,
            text=True,
            check=False,
        )
        return proc.stdout or proc.stderr or "(No news content)"

    def detect_config_tool(self) -> str | None:
        for tool in ("dispatch-conf", "etc-update"):
            if shutil.which(tool):
                return tool
        return None

    # --- Command Builders ---

    def build_install_spec(self, atom: str, *, reinstall: bool = False) -> CommandSpec:
        flags = [] if reinstall else ["--noreplace"]
        base = ["emerge", "--verbose", *flags, atom]
        pretend = ["emerge", "--pretend", "--verbose", *flags, atom]
        action = "Reinstall" if reinstall else "Install"
        return CommandSpec(
            title=f"{action} {atom}",
            argv=tuple(base),
            pretend_argv=tuple(pretend),
            needs_root=True,
        )

    def build_uninstall_spec(self, atom: str) -> CommandSpec:
        return CommandSpec(
            title=f"Uninstall {atom} (--deselect + --depclean)",
            argv=("emerge", "--deselect", atom),
            pretend_argv=("emerge", "--pretend", "--verbose", "--depclean", atom),
            post_hook_argv=("emerge", "--depclean"),
            needs_root=True,
        )

    def build_sync_spec(self) -> CommandSpec:
        if shutil.which("emaint"):
            argv: tuple[str, ...] = ("emaint", "sync", "-a")
        else:
            argv = ("emerge", "--sync")
        post = ("eix-update",) if self.has_eix() else None
        return CommandSpec(
            title="Sync Portage Trees",
            argv=argv,
            pretend_argv=None,
            post_hook_argv=post,
            needs_root=True,
        )

    def build_world_update_spec(
        self, *, getbinpkg: bool = False, newuse: bool = True
    ) -> CommandSpec:
        flags = ["--update", "--deep", "--verbose"]
        if newuse:
            flags.append("--newuse")
        if getbinpkg:
            flags.append("--getbinpkg")
        return CommandSpec(
            title="Update @world",
            argv=("emerge", *flags, "@world"),
            pretend_argv=("emerge", "--pretend", *flags, "@world"),
            needs_root=True,
        )

    def build_depclean_spec(self) -> CommandSpec:
        return CommandSpec(
            title="Clean Orphaned Packages (--depclean)",
            argv=("emerge", "--depclean"),
            pretend_argv=("emerge", "--pretend", "--verbose", "--depclean"),
            needs_root=True,
        )

    def build_preserved_rebuild_spec(self) -> CommandSpec:
        return CommandSpec(
            title="Rebuild Preserved Libraries (@preserved-rebuild)",
            argv=("emerge", "--verbose", "@preserved-rebuild"),
            pretend_argv=("emerge", "--pretend", "--verbose", "@preserved-rebuild"),
            needs_root=True,
        )

    def build_overlay_enable_spec(self, repo_name: str) -> CommandSpec:
        return CommandSpec(
            title=f"Enable Overlay: {repo_name}",
            argv=("eselect", "repository", "enable", repo_name),
            post_hook_argv=("emaint", "sync", "-r", repo_name),
            needs_root=True,
        )

    def build_overlay_disable_spec(self, repo_name: str) -> CommandSpec:
        return CommandSpec(
            title=f"Disable Overlay: {repo_name}",
            argv=("eselect", "repository", "disable", "-f", repo_name),
            needs_root=True,
        )

    def build_overlay_sync_spec(self, repo_name: str) -> CommandSpec:
        return CommandSpec(
            title=f"Sync Overlay: {repo_name}",
            argv=("emaint", "sync", "-r", repo_name),
            post_hook_argv=("eix-update",) if self.has_eix() else None,
            needs_root=True,
        )


class MockPortageBackend(PortageBackend):
    """In-memory demo backend for previewing and testing gpkg without Portage."""

    def __init__(self) -> None:
        super().__init__()
        self._packages: list[PackageInfo] = [
            PackageInfo(
                atom="app-editors/neovim",
                latest_version="0.10.2",
                installed_version="0.10.2",
                description="Vim-fork focused on extensibility and usability",
                homepage="https://neovim.io",
                slot="0",
                repository="gentoo",
                use_flags=("lua", "tui", "treesitter"),
                in_world=True,
            ),
            PackageInfo(
                atom="app-misc/tmux",
                latest_version="3.5a",
                installed_version="3.5a",
                description="Terminal multiplexer",
                homepage="https://tmux.github.io/",
                slot="0",
                repository="gentoo",
                use_flags=("utempter", "vim-syntax"),
                in_world=True,
            ),
            PackageInfo(
                atom="sys-apps/ripgrep",
                latest_version="14.1.1",
                installed_version="",
                description="Fast line-oriented search tool that recursively searches directories",
                homepage="https://github.com/BurntSushi/ripgrep",
                slot="0",
                repository="gentoo",
            ),
            PackageInfo(
                atom="www-client/firefox-bin",
                latest_version="133.0",
                installed_version="132.0",
                description="Firefox Web Browser (prebuilt binary)",
                homepage="https://www.mozilla.org/firefox",
                slot="0",
                repository="gentoo",
                use_flags=("wayland", "pulseaudio", "openh264"),
                in_world=True,
            ),
            PackageInfo(
                atom="dev-vcs/git",
                latest_version="2.47.1",
                installed_version="2.47.1",
                description="Stupid content tracker",
                homepage="https://git-scm.com/",
                slot="0",
                repository="gentoo",
                use_flags=("curl", "gpg", "pcre", "threads"),
                in_world=False,
            ),
            PackageInfo(
                atom="gui-wm/hyprland",
                latest_version="0.45.2",
                installed_version="",
                description="Dynamic tiling Wayland compositor",
                homepage="https://hyprland.org/",
                slot="0",
                repository="guru",
                license="BSD",
            ),
            PackageInfo(
                atom="www-client/google-chrome",
                latest_version="131.0.6778.85",
                installed_version="",
                description="The web browser from Google",
                homepage="https://www.google.com/chrome",
                slot="0",
                repository="gentoo",
                license="google-chrome",
            ),
        ]
        self._use_rules: list[PortageRule] = [
            PortageRule("www-client/firefox-bin", "wayland openh264", "/etc/portage/package.use/gpkg"),
            PortageRule("media-libs/mesa", "vulkan abi_x86_32", "/etc/portage/package.use/gaming"),
        ]
        self._keyword_rules: list[PortageRule] = [
            PortageRule("gui-wm/hyprland", "~amd64", "/etc/portage/package.accept_keywords/gpkg"),
        ]
        self._license_rules: list[PortageRule] = [
            PortageRule("games-util/steam-launcher", "ValveSteamLicense", "/etc/portage/package.license/gaming"),
        ]
        self._overlays: list[OverlayRepo] = [
            OverlayRepo("gentoo", True, "https://anongit.gentoo.org/git/repo/gentoo.git", "Official Gentoo repository"),
            OverlayRepo("guru", True, "https://github.com/gentoo-mirror/guru.git", "Gentoo User Repository"),
            OverlayRepo("steam-overlay", False, "https://github.com/anyc/steam-overlay.git", "Steam & gaming ebuilds"),
            OverlayRepo("gentoo-zh", False, "https://github.com/microcai/gentoo-zh.git", "Chinese community overlay"),
        ]
        self._news: list[NewsItem] = [
            NewsItem(1, "2025-11-12", "Python 3.13 becoming default target", unread=True),
            NewsItem(2, "2025-10-01", "Official Gentoo binary package host expansion", unread=False),
        ]

    @property
    def is_demo(self) -> bool:
        return True

    def has_eix(self) -> bool:
        return True

    def search(self, query: str, *, search_desc: bool = False) -> list[PackageInfo]:
        q = query.strip().lower()
        if not q:
            return list(self._packages)
        return [
            p
            for p in self._packages
            if q in p.atom.lower() or (search_desc and q in p.description.lower()) or q in p.description.lower()
        ]

    def list_available_licenses(self) -> list[str]:
        return [
            "*",
            "@BINARY-REDISTRIBUTABLE",
            "@EULA",
            "@FREE",
            "@OSI-APPROVED",
            "Apache-2.0",
            "BSD",
            "GPL-2",
            "GPL-3",
            "MIT",
            "MS-vscode-EULA",
            "NVIDIA-r2",
            "Spotify",
            "ValveSteamLicense",
            "google-chrome",
        ]

    def check_license_status(self, pkg: PackageInfo) -> tuple[bool | None, list[str]]:
        if not pkg.license.strip():
            return None, []
        demo_groups = {
            "@FREE": {"Apache-2.0", "BSD", "GPL-2", "GPL-3", "MIT"},
            "@BINARY-REDISTRIBUTABLE": set(),
            "@EULA": {"MS-vscode-EULA", "ValveSteamLicense", "google-chrome"},
        }
        accepted, missing = evaluate_license_acceptance(
            pkg.atom,
            pkg.license,
            ["-*", "@FREE", "@BINARY-REDISTRIBUTABLE"],
            self._license_rules,
            demo_groups,
        )
        return accepted, missing

    def list_installed(self, world_only: bool = True) -> list[PackageInfo]:
        return [
            p
            for p in self._packages
            if p.is_installed and (not world_only or p.in_world)
        ]

    def _mock_rule_list(self, subdir_name: str) -> list[PortageRule]:
        if subdir_name == "package.use":
            return self._use_rules
        if subdir_name == "package.license":
            return self._license_rules
        return self._keyword_rules

    def list_rules(self, subdir_name: str) -> list[PortageRule]:
        return list(self._mock_rule_list(subdir_name))

    def save_rule(self, subdir_name: str, atom: str, value: str) -> Path:
        rules = self._mock_rule_list(subdir_name)
        src = f"/etc/portage/{subdir_name}/gpkg"
        rules[:] = [r for r in rules if r.atom != atom]
        rules.append(PortageRule(atom, value, src))
        return Path(src)

    def delete_rule(self, subdir_name: str, atom: str, source_file: str = "") -> Path:
        rules = self._mock_rule_list(subdir_name)
        rules[:] = [r for r in rules if r.atom != atom]
        return Path(source_file or f"/etc/portage/{subdir_name}/gpkg")

    def list_overlays(self) -> list[OverlayRepo]:
        return list(self._overlays)

    def list_news(self) -> list[NewsItem]:
        return list(self._news)

    def read_news(self, index: int) -> str:
        for item in self._news:
            if item.index == index:
                return (
                    f"Title: {item.title}\n"
                    f"Posted: {item.date}\n"
                    f"Revision: 1\n\n"
                    f"[Demo Mode] This is sample Gentoo news item #{index}.\n"
                    f"On a live Gentoo system, this displays the output of `eselect news read {index}`."
                )
        return "News item not found."

    def detect_config_tool(self) -> str | None:
        return "dispatch-conf"
