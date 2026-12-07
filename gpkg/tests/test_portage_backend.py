"""Unit tests for gpkg Portage backend parsers, config editors, and privilege helpers."""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

# Allow running via `python3 -m unittest discover -s gpkg/tests` from repo root
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gpkg.portage_backend import (
    MockPortageBackend,
    PortageBackend,
    evaluate_license_acceptance,
    extract_license_tokens,
    parse_eix_output,
    parse_emerge_search_output,
    parse_eselect_news_list,
    parse_eselect_repo_list,
    parse_license_groups,
    parse_make_conf_accept_license,
    parse_portage_rules,
    parse_world_file,
    remove_portage_rule_text,
    split_pf,
    upsert_portage_rule_text,
)
from gpkg.privilege import PrivilegeError, detect_escalator, wrap_privileged


class TestParsers(unittest.TestCase):
    def test_split_pf(self) -> None:
        self.assertEqual(split_pf("neovim-0.10.2-r1"), ("neovim", "0.10.2-r1"))
        self.assertEqual(split_pf("firefox-bin-133.0"), ("firefox-bin", "133.0"))
        self.assertEqual(split_pf("no-version"), ("no-version", ""))

    def test_parse_world_file(self) -> None:
        raw = "# comment\napp-editors/neovim\n\n  app-misc/tmux  \n"
        self.assertEqual(parse_world_file(raw), {"app-editors/neovim", "app-misc/tmux"})

    def test_parse_eix_output(self) -> None:
        raw = (
            "app-editors/neovim\t0.10.2\t0.10.2\tVim fork\thttps://neovim.io\tApache-2.0\n"
            "www-client/google-chrome\t131.0\t\tChrome\thttps://google.com/chrome\tgoogle-chrome\n"
        )
        pkgs = parse_eix_output(raw, world_atoms={"app-editors/neovim"})
        self.assertEqual(len(pkgs), 2)
        self.assertEqual(pkgs[0].atom, "app-editors/neovim")
        self.assertEqual(pkgs[0].license, "Apache-2.0")
        self.assertTrue(pkgs[0].is_installed)
        self.assertTrue(pkgs[0].in_world)
        self.assertFalse(pkgs[1].is_installed)
        self.assertEqual(pkgs[1].license, "google-chrome")

    def test_parse_emerge_search_output(self) -> None:
        raw = """
[ Results for search key : neovim ]
Searching...

*  app-editors/neovim
      Latest version available: 0.10.2
      Latest version installed: 0.10.2
      Size of files: 12,345 KiB
      Homepage:      https://neovim.io
      Description:   Vim-fork focused on extensibility and usability
      License:       Apache-2.0

*  sys-apps/ripgrep
      Latest version available: 14.1.1
      Latest version installed: [ Not Installed ]
      Homepage:      https://github.com/BurntSushi/ripgrep
      Description:   Fast line-oriented search tool
"""
        pkgs = parse_emerge_search_output(raw, world_atoms={"app-editors/neovim"})
        self.assertEqual(len(pkgs), 2)
        self.assertEqual(pkgs[0].installed_version, "0.10.2")
        self.assertEqual(pkgs[0].license, "Apache-2.0")
        self.assertTrue(pkgs[0].in_world)
        self.assertEqual(pkgs[1].installed_version, "")
        self.assertFalse(pkgs[1].is_installed)

    def test_parse_eselect_news_list(self) -> None:
        raw = """News items:
  [1]  N  2025-11-12  Python 3.13 becoming default target
  [2]     2025-10-01  Official Gentoo binary package host expansion
"""
        items = parse_eselect_news_list(raw)
        self.assertEqual(len(items), 2)
        self.assertTrue(items[0].unread)
        self.assertEqual(items[0].index, 1)
        self.assertFalse(items[1].unread)
        self.assertEqual(items[1].date, "2025-10-01")

    def test_parse_eselect_repo_list(self) -> None:
        raw = """Available repositories:
  [1]   gentoo * (https://anongit.gentoo.org/git/repo/gentoo.git)
  [2]   guru * (https://github.com/gentoo-mirror/guru.git)
  [3]   steam-overlay (https://github.com/anyc/steam-overlay.git)
"""
        repos = parse_eselect_repo_list(raw)
        self.assertEqual(len(repos), 3)
        self.assertTrue(repos[0].enabled)
        self.assertEqual(repos[1].name, "guru")
        self.assertFalse(repos[2].enabled)
        self.assertIn("steam-overlay", repos[2].source)

    def test_parse_license_groups_and_discover_licenses(self) -> None:
        raw = "# comment\nFREE GPL-2 MIT\nEULA MS-vscode-EULA\n"
        self.assertEqual(parse_license_groups(raw), ["@FREE", "@EULA"])

        with tempfile.TemporaryDirectory() as tmp:
            repos = Path(tmp) / "repos"
            gentoo = repos / "gentoo"
            (gentoo / "profiles").mkdir(parents=True)
            (gentoo / "licenses").mkdir(parents=True)
            (gentoo / "profiles" / "license_groups").write_text(raw, encoding="utf-8")
            (gentoo / "licenses" / "MS-vscode-EULA").write_text("EULA\n", encoding="utf-8")
            (gentoo / "licenses" / "google-chrome").write_text("EULA\n", encoding="utf-8")

            backend = PortageBackend(repos_dir=repos)
            licenses = backend.list_available_licenses()
            self.assertEqual(licenses[0], "*")
            self.assertIn("@EULA", licenses)
            self.assertIn("MS-vscode-EULA", licenses)
            self.assertIn("google-chrome", licenses)

    def test_license_acceptance_evaluation(self) -> None:
        self.assertEqual(
            extract_license_tokens("MIT || ( Apache-2.0 foo? ( MS-vscode-EULA ) )"),
            ["MIT", "Apache-2.0", "MS-vscode-EULA"],
        )
        self.assertEqual(
            parse_make_conf_accept_license('ACCEPT_LICENSE="@FREE @BINARY-REDISTRIBUTABLE"\n'),
            ["@FREE", "@BINARY-REDISTRIBUTABLE"],
        )
        group_map = {"@FREE": {"MIT", "Apache-2.0"}, "@EULA": {"MS-vscode-EULA"}}

        # Not accepted globally
        ok, missing = evaluate_license_acceptance(
            "app-editors/vscode",
            "MIT MS-vscode-EULA",
            ["-*", "@FREE"],
            [],
            group_map,
        )
        self.assertFalse(ok)
        self.assertEqual(missing, ["MS-vscode-EULA"])

        # Accepted via package.license rule
        from gpkg.models import PortageRule

        ok2, missing2 = evaluate_license_acceptance(
            "app-editors/vscode",
            "MIT MS-vscode-EULA",
            ["-*", "@FREE"],
            [PortageRule("app-editors/vscode", "MS-vscode-EULA")],
            group_map,
        )
        self.assertTrue(ok2)
        self.assertEqual(missing2, [])

        # Accepted via wildcard '*'
        ok3, missing3 = evaluate_license_acceptance(
            "app-editors/vscode",
            "MIT MS-vscode-EULA",
            ["-*", "@FREE"],
            [PortageRule("app-editors/vscode", "*")],
            group_map,
        )
        self.assertTrue(ok3)
        self.assertEqual(missing3, [])

    def test_fast_md5_cache_search(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache = root / "repos" / "gentoo" / "metadata" / "md5-cache" / "app-editors"
            cache.mkdir(parents=True)
            (cache / "vscode-1.95.0").write_text(
                "DESCRIPTION=Visual Studio Code\n"
                "HOMEPAGE=https://code.visualstudio.com\n"
                "LICENSE=MIT MS-vscode-EULA\n"
                "SLOT=0\n",
                encoding="utf-8",
            )
            (cache / "vscode-9999").write_text(
                "DESCRIPTION=Live ebuild\nLICENSE=MIT\n",
                encoding="utf-8",
            )
            world = root / "world"
            world.write_text("app-editors/vscode\n", encoding="utf-8")

            backend = PortageBackend(
                world_file=world,
                vdb_dir=root / "vdb",
                portage_dir=root / "portage",
                repos_dir=root / "repos",
            )
            results = backend.search("vscode")
            self.assertEqual(len(results), 1)
            self.assertEqual(results[0].atom, "app-editors/vscode")
            self.assertEqual(results[0].latest_version, "1.95.0")
            self.assertEqual(results[0].license, "MIT MS-vscode-EULA")
            self.assertTrue(results[0].in_world)

    def test_one_click_accept_and_remove_package_license(self) -> None:
        backend = MockPortageBackend()
        chrome = next(p for p in backend.search("chrome") if p.atom == "www-client/google-chrome")

        # Initially not accepted
        ok, missing = backend.check_license_status(chrome)
        self.assertFalse(ok)
        self.assertEqual(missing, ["google-chrome"])
        self.assertEqual(backend.find_package_license_rules(chrome.atom), [])

        # One-click accept
        _path, val = backend.accept_package_license(chrome)
        self.assertEqual(val, "google-chrome")
        ok2, missing2 = backend.check_license_status(chrome)
        self.assertTrue(ok2)
        self.assertEqual(missing2, [])
        self.assertEqual(len(backend.find_package_license_rules(chrome.atom)), 1)

        # One-click remove
        removed = backend.remove_package_license(chrome.atom)
        self.assertEqual(len(removed), 1)
        ok3, missing3 = backend.check_license_status(chrome)
        self.assertFalse(ok3)
        self.assertEqual(missing3, ["google-chrome"])

        # Global wildcard rule must not be treated as a per-package rule
        backend.save_rule("package.license", "*/*", "@EULA")
        self.assertEqual(backend.find_package_license_rules(chrome.atom), [])


class TestPortageRulesAndVdb(unittest.TestCase):
    def test_upsert_and_remove_portage_rule_text(self) -> None:
        text = upsert_portage_rule_text("", "app-editors/neovim", "lua tui")
        self.assertIn("app-editors/neovim lua tui", text)

        updated = upsert_portage_rule_text(text, "app-editors/neovim", "lua -X")
        rules = parse_portage_rules(updated)
        self.assertEqual(len(rules), 1)
        self.assertEqual(rules[0].value, "lua -X")

        removed = remove_portage_rule_text(updated, "app-editors/neovim")
        self.assertEqual(parse_portage_rules(removed), [])

    def test_vdb_and_portage_dir_reading(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            world = root / "world"
            world.write_text("app-editors/neovim\n", encoding="utf-8")

            vdb_pkg = root / "vdb" / "app-editors" / "neovim-0.10.2"
            vdb_pkg.mkdir(parents=True)
            (vdb_pkg / "DESCRIPTION").write_text("Vim fork\n", encoding="utf-8")
            (vdb_pkg / "USE").write_text("lua tui\n", encoding="utf-8")
            (vdb_pkg / "SLOT").write_text("0\n", encoding="utf-8")
            (vdb_pkg / "repository").write_text("gentoo\n", encoding="utf-8")
            (vdb_pkg / "LICENSE").write_text("Apache-2.0\n", encoding="utf-8")

            dep_pkg = root / "vdb" / "dev-libs" / "libuv-1.48.0"
            dep_pkg.mkdir(parents=True)
            (dep_pkg / "DESCRIPTION").write_text("Async IO\n", encoding="utf-8")

            pdir = root / "portage"
            (pdir / "package.use").mkdir(parents=True)
            (pdir / "package.use" / "gpkg").write_text(
                "app-editors/neovim lua tui\n", encoding="utf-8"
            )
            # Test flat file handling for package.accept_keywords
            (pdir / "package.accept_keywords").write_text(
                "gui-wm/hyprland ~amd64\n", encoding="utf-8"
            )
            (pdir / "package.license").mkdir(parents=True)
            (pdir / "package.license" / "gpkg").write_text(
                "www-client/google-chrome google-chrome\n", encoding="utf-8"
            )

            backend = PortageBackend(world_file=world, vdb_dir=root / "vdb", portage_dir=pdir)
            world_pkgs = backend.list_installed(world_only=True)
            all_pkgs = backend.list_installed(world_only=False)
            self.assertEqual(len(world_pkgs), 1)
            self.assertEqual(world_pkgs[0].atom, "app-editors/neovim")
            self.assertEqual(world_pkgs[0].license, "Apache-2.0")
            self.assertEqual(world_pkgs[0].use_flags, ("lua", "tui"))
            self.assertEqual(len(all_pkgs), 2)

            use_rules = backend.list_rules("package.use")
            self.assertEqual(len(use_rules), 1)
            self.assertEqual(backend.resolve_config_target("package.use"), pdir / "package.use" / "gpkg")

            kw_rules = backend.list_rules("package.accept_keywords")
            self.assertEqual(len(kw_rules), 1)
            self.assertEqual(backend.resolve_config_target("package.accept_keywords"), pdir / "package.accept_keywords")

            lic_rules = backend.list_rules("package.license")
            self.assertEqual(len(lic_rules), 1)
            self.assertEqual(lic_rules[0].value, "google-chrome")
            self.assertEqual(backend.resolve_config_target("package.license"), pdir / "package.license" / "gpkg")


class TestPrivilegeAndCommands(unittest.TestCase):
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
        self.assertEqual(
            wrap_privileged(["emerge", "@world"], escalator="sudo", auto_detect=False),
            ["sudo", "emerge", "@world"],
        )
        self.assertEqual(
            wrap_privileged(["emerge", "@world"], escalator=None, auto_detect=False),
            ["emerge", "@world"],
        )

    def test_command_builders(self) -> None:
        backend = MockPortageBackend()
        inst = backend.build_install_spec("app-editors/neovim")
        self.assertIn("--noreplace", inst.argv)
        self.assertIsNotNone(inst.pretend_argv)
        self.assertIn("--pretend", inst.pretend_argv or ())

        upd = backend.build_world_update_spec(getbinpkg=True, newuse=True)
        self.assertIn("--getbinpkg", upd.argv)
        self.assertIn("--newuse", upd.argv)
        self.assertIn("@world", upd.argv)

        uninst = backend.build_uninstall_spec("app-editors/neovim")
        self.assertIn("--deselect", uninst.argv)
        self.assertEqual(uninst.post_hook_argv, ("emerge", "--depclean"))

    def test_mock_backend_smoke(self) -> None:
        backend = MockPortageBackend()
        self.assertTrue(backend.is_demo)
        self.assertGreater(len(backend.search("neovim")), 0)
        self.assertGreater(len(backend.list_installed(world_only=True)), 0)
        self.assertGreater(len(backend.list_overlays()), 0)
        self.assertGreater(len(backend.list_news()), 0)
        self.assertIn("Demo Mode", backend.read_news(1))


if __name__ == "__main__":
    unittest.main()
