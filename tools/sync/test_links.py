"""End-to-end link parity and adversarial filesystem safety fixtures.

All operations run in freshly-created scratch homes and Git repositories.
The cases mirror the 32 historical sym shell scenarios without installing
anything in the developer's HOME.
"""
from __future__ import annotations

import os
import json
import stat
from dataclasses import dataclass
from types import SimpleNamespace
from typing import Any
from pathlib import Path
from unittest.mock import patch
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from links import LinkError, discover
from link_plan import plan_links
from link_apply import LinkApplyError, Ownership, apply
from ownership import ordering, ordering_for, records, read_manifest

import xsh_prepared  # noqa: E402
XSH, XSH_BUILDLIB = xsh_prepared.runtime()
DRIVER = Path(__file__).resolve().parent / "test_links_driver.xsh"
DRIVER_ERRORS: dict[str, type[Exception]] = {
    "LinkError": LinkError, "LinkApplyError": LinkApplyError, "ValueError": ValueError,
    "FileNotFoundError": FileNotFoundError, "OSError": OSError,
}


class LinkTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="usr-links-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        (self.root / "dotfiles/base").mkdir(parents=True)
        (self.root / "dotfiles/linux").mkdir(parents=True)
        self.home = self.root / "home"
        self.home.mkdir()
        self.owned = self.root / "owned"
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)

    def source(self, rel: str, text: str = "content", layer: str = "base") -> Path:
        path = self.root / "dotfiles" / layer / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def marker(self, rel: str, layer: str = "base") -> None:
        self.source(rel + "/.sym-dir", "", layer)

    def track(self) -> None:
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles/base", "dotfiles/linux"], check=True)

    def discover(self, root: Path, target: Path, platform: str):
        return discover(root, target, platform)

    def plan_links(self, found, owned: Path):
        return plan_links(found, owned)

    def apply(self, plan, owned: Path):
        return apply(plan, owned)

    def ordering(self, state_device: int, link_device: int) -> str:
        def stat_on(device: int) -> os.stat_result:
            return os.stat_result((0o40755, 1, device, 2, 0, 0, 64, 0, 0, 0))
        return ordering(stat_on(state_device), stat_on(link_device))

    def ordering_for(self, state: Path, link: Path) -> str:
        return ordering_for(state, link)

    def plan(self, target: Path | None = None):
        target = target or self.home
        return self.plan_links(self.discover(self.root, target, "linux"), self.owned)

    def python_plan(self):
        """Interrupted states come from Python's apply, so recovery is checked across executors."""
        return plan_links(discover(self.root, self.home, "linux"), self.owned)

    def sync(self):
        plan = self.plan()
        self.assertFalse(plan.conflicts, plan.conflicts)
        self.apply(plan, self.owned)
        return plan

    def test_01_clean_plan_and_no_mutation(self):
        self.source(".bashrc")
        p = self.plan()
        self.assertEqual([a.kind for a in p.actions], ["link"])
        self.assertFalse((self.home / ".bashrc").exists())
        self.assertTrue(p.lines()[0].startswith("LINK: "))
        self.assertFalse(self.owned.exists())

    def test_02_foreign_file_conflicts_even_in_plan(self):
        self.source(".bashrc")
        (self.home / ".bashrc").write_text("foreign")
        p = self.plan()
        self.assertTrue(p.conflicts)
        with self.assertRaises(LinkApplyError): self.apply(p, self.owned)
        self.assertEqual((self.home / ".bashrc").read_text(), "foreign")

    def test_03_target_must_exist(self):
        with self.assertRaises(LinkError): self.plan(self.home / "missing")

    def test_04_nested_creates_relative_links(self):
        src = self.source(".config/mpv/mpv.conf", "x")
        self.source(".bashrc", "a")
        self.track()
        self.sync()
        self.assertTrue((self.home / ".config/mpv/mpv.conf").is_symlink())
        self.assertEqual((self.home / ".config/mpv/mpv.conf").resolve(), src)
        self.assertEqual(os.readlink(self.home / ".bashrc"), os.path.relpath(self.root / "dotfiles/base/.bashrc", self.home))

    def test_05_no_partial_apply_when_one_conflict(self):
        self.source("a")
        self.source("b")
        (self.home / "b").write_text("foreign")
        p = self.plan()
        with self.assertRaises(LinkApplyError): self.apply(p, self.owned)
        self.assertFalse((self.home / "a").exists())

    def test_06_repeat_is_idempotent(self):
        self.source(".config/mpv/mpv.conf")
        self.sync()
        self.assertTrue(self.plan().converged)
        self.sync()
        self.assertEqual(sum(k == "F" for k, _ in records(self.owned)), 1)

    def test_07_alternate_absolute_link_resolving_same_source(self):
        src = self.source(".bashrc")
        (self.home / ".bashrc").symlink_to(src)
        self.assertTrue(self.plan().converged)
        self.assertFalse(self.owned.exists())

    def test_08_nested_link_and_file_records(self):
        self.source(".config/mpv/mpv.conf")
        self.sync()
        r = records(self.owned)
        self.assertIn(("F", self.home / ".config/mpv/mpv.conf"), r)
        self.assertIn(("E", self.home / ".config/mpv"), r)
        self.assertIn(("E", self.home / ".config"), r)
        self.assertEqual(len(read_manifest(self.owned)), 1)

    def test_09_unmanaged_symlink_is_conflict(self):
        self.source(".bashrc")
        (self.home / ".bashrc").symlink_to(self.root / "alien")
        self.assertTrue(self.plan().conflicts)

    def test_10_existing_non_symlink_is_conflict(self):
        self.source(".config/mpv/mpv.conf")
        (self.home / ".config/mpv").mkdir(parents=True)
        (self.home / ".config/mpv/mpv.conf").write_text("foreign")
        self.assertTrue(self.plan().conflicts)

    def test_11_whole_directory_and_ignore(self):
        self.marker("agent")
        self.source("agent/keep.txt")
        self.source("agent/generated.log")
        self.source("agent/.gitignore", "generated.log\n")
        self.track()
        self.sync()
        self.assertTrue((self.home / "agent").is_symlink())
        self.assertEqual(len([p for p in self.home.iterdir() if p.is_symlink()]), 1)
        self.assertTrue(self.plan().converged)

    def test_12_source_link_with_matching_text_into_target(self):
        dest = self.home / ".a/link"
        dest.parent.mkdir()
        (self.home / ".b/real").mkdir(parents=True)
        (self.home / ".b/real/g").write_text("g")
        path = self.root / "dotfiles/base/.a/link"
        path.parent.mkdir()
        path.symlink_to("../.b/real")
        self.source(".b/real/f")
        dest.symlink_to("../.b/real")
        self.sync()
        self.assertEqual(os.readlink(dest), "../.b/real")
        self.assertTrue((self.home / ".b/real/f").is_symlink())
        dest.unlink(); dest.symlink_to("../elsewhere")
        self.assertTrue(self.plan().conflicts)

    def test_13_unresolved_existing_dangling_link_conflicts(self):
        path = self.root / "dotfiles/base/.a/link"
        path.parent.mkdir(); path.symlink_to("../x/y")
        (self.home / ".a").mkdir()
        (self.home / ".a/link").symlink_to("../x/y")
        self.assertTrue(self.plan().conflicts)

    def test_14_symlinked_parent_outside_home_refused(self):
        self.source(".tool/agent/settings.json")
        (self.home / ".tool").mkdir()
        (self.home / ".tool/agent").symlink_to(self.root / "dotfiles/base/.tool/agent")
        p = self.plan()
        self.assertTrue(any("unsafe symlinked parent" in x for x in p.conflicts))
        with self.assertRaises(LinkApplyError): self.apply(p, self.owned)

    def test_15_outside_ancestors_preserved(self):
        self.source(".a/f")
        target = self.root / "outer/keep/home"
        target.mkdir(parents=True)
        p = self.plan(target)
        self.apply(p, self.owned)
        self.assertTrue((target / ".a/f").is_symlink())
        self.assertTrue(target.is_dir())

    def test_16_gitignored_and_non_ascii(self):
        self.source(".cfg/keep")
        self.source(".cfg/skip.log")
        self.source(".cfg/café")
        self.source(".gitignore", "skip.log\n")
        self.sync()
        self.assertTrue((self.home / ".cfg/keep").is_symlink())
        self.assertTrue((self.home / ".cfg/café").is_symlink())
        self.assertFalse((self.home / ".cfg/skip.log").exists())

    def test_17_non_git_discovery(self):
        # A source outside every Git worktree must use filesystem discovery.
        with tempfile.TemporaryDirectory(prefix="non-git-links-") as external:
            root = Path(external)
            layer = root / "dotfiles/base"
            (layer / ".a").mkdir(parents=True)
            (layer / ".a/f").write_text("f")
            (layer / "d").mkdir()
            (layer / "d/.sym-dir").touch()
            (layer / "d/g").write_text("g")
            d = self.discover(root, self.home, "linux")
            p = self.plan_links(d, self.owned)
            self.assertEqual(len(p.actions), 2)
            self.apply(p, self.owned)
            self.assertTrue((self.home / ".a/f").is_symlink())
            self.assertTrue((self.home / "d").is_symlink())

    def test_18_nested_markers_only_outer_link(self):
        self.marker(".a")
        self.marker(".a/inner")
        self.source(".a/inner/f")
        p = self.plan()
        self.assertEqual([a.path for a in p.actions], [self.home / ".a"])

    def test_19_foreign_directory_link_conflicts(self):
        self.marker(".a")
        (self.home / ".a").symlink_to(self.root / "alien")
        self.assertTrue(self.plan().conflicts)

    def test_20_symlinked_target_root_supported(self):
        self.source(".f/g")
        actual = self.root / "real/tg"
        actual.mkdir(parents=True)
        (self.root / "target-link").symlink_to(actual)
        plan = self.plan(self.root / "target-link")
        self.apply(plan, self.owned)
        self.assertTrue((actual / ".f/g").is_symlink())

    def test_21_dangling_source_link_becomes_valid_after_directory_link(self):
        self.marker(".agents/skills")
        self.source(".agents/skills/keep")
        dest = self.root / "dotfiles/base/.tool/skills"
        dest.parent.mkdir(); dest.symlink_to("../.agents/skills")
        (self.home / ".tool").mkdir()
        (self.home / ".tool/skills").symlink_to("../.agents/skills")
        p = self.plan()
        self.assertFalse(p.conflicts, p.conflicts)
        self.apply(p, self.owned)
        self.assertTrue((self.home / ".tool/skills/keep").exists())

    def test_22_no_path_traversal_through_discovery(self):
        self.source("a")
        p = self.plan()
        self.assertTrue(all(a.path.is_relative_to(self.home) for a in p.actions))
        self.assertEqual(len(p.actions), 1)

    def test_23_ownership_only_claims_created_entries(self):
        self.source(".cfg/f")
        self.sync()
        before = self.owned.read_text()
        self.sync()
        self.assertEqual(self.owned.read_text(), before)

    def test_24_preexisting_correct_link_unclaimed(self):
        src = self.source(".cfg/f")
        (self.home / ".cfg").mkdir()
        (self.home / ".cfg/f").symlink_to(src)
        self.sync()
        self.assertFalse(self.owned.exists())

    def test_25_root_level_parent_confined(self):
        from link_plan import _inside
        self.assertTrue(_inside(Path("/etc"), Path("/")))

    def test_26_root_target_can_plan_existing_subdir(self):
        from link_plan import _parent_safe
        from links import Discovery
        d = Discovery(Path("/"), (self.root / "source",), ())
        self.assertTrue(_parent_safe(Path("/etc/passwd"), d))

    def test_27_prune_removed_source_but_keep_unowned(self):
        self.source(".keep")
        self.source(".stale")
        self.sync()
        (self.home / ".unowned").symlink_to(self.root / "elsewhere")
        (self.root / "dotfiles/base/.stale").unlink()
        p = self.plan()
        self.assertEqual([a.kind for a in p.actions], ["prune"])
        self.apply(p, self.owned)
        self.assertFalse((self.home / ".stale").is_symlink())
        self.assertTrue((self.home / ".keep").is_symlink())
        self.assertTrue((self.home / ".unowned").is_symlink())
        self.assertNotIn(("F", self.home / ".stale"), records(self.owned))

    def test_48_prune_removed_layer_symlink_mirrored_into_target(self):
        self.source(".codex/AGENTS.md")
        adapter = self.root / "dotfiles/base/.claude/AGENTS.md"
        adapter.parent.mkdir()
        adapter.symlink_to("../.codex/AGENTS.md")
        self.track()
        self.sync()
        dest = self.home / ".claude/AGENTS.md"
        self.assertEqual(os.readlink(dest), "../.codex/AGENTS.md")
        adapter.unlink()
        p = self.plan()
        self.assertEqual([(a.kind, a.path) for a in p.actions], [("prune", dest)])
        self.apply(p, self.owned)
        self.assertFalse(dest.is_symlink())
        self.assertTrue((self.home / ".codex/AGENTS.md").is_symlink())

    def test_67_mirrored_layer_symlink_replaced_by_a_file_retargets_the_owned_link(self):
        self.source(".codex/AGENTS.md")
        adapter = self.root / "dotfiles/base/.config/tool/AGENTS.md"
        adapter.parent.mkdir(parents=True)
        adapter.symlink_to("../../.codex/AGENTS.md")
        self.track()
        self.sync()
        dest = self.home / ".config/tool/AGENTS.md"
        self.assertEqual(os.readlink(dest), "../../.codex/AGENTS.md")
        adapter.unlink()
        adapter.write_text("projection")
        self.track()
        p = self.plan()
        self.assertFalse(p.conflicts)
        self.assertEqual([("replace", dest)], [(a.kind, a.path) for a in p.actions])
        self.apply(p, self.owned)
        self.assertEqual("projection", dest.read_text())
        self.assertTrue(dest.samefile(adapter))
        hand = self.home / ".config/other/AGENTS.md"
        hand.parent.mkdir(parents=True)
        hand.symlink_to("../../.codex/AGENTS.md")
        self.source(".config/other/AGENTS.md", "projection")
        self.track()
        self.assertIn(f"{hand} already exists and is not the declared link", self.plan().conflicts)

    def test_68_unproven_old_contract_adapter_link_is_replaced_only_with_its_exact_text(self):
        self.source(".codex/AGENTS.md")
        self.source(".config/opencode/AGENTS.md", "projection")
        self.source(".fx/AGENTS.md", "projection")
        self.track()
        old = self.home / ".config/opencode/AGENTS.md"
        old.parent.mkdir(parents=True)
        old.symlink_to("../../.codex/AGENTS.md")
        other = self.home / ".fx/AGENTS.md"
        other.parent.mkdir(parents=True)
        other.symlink_to("../.codex/AGENTS.md.bak")
        p = self.plan()
        self.assertIn(("replace", old), [(a.kind, a.path) for a in p.actions])
        self.assertEqual([f"{other} already exists and is not the declared link"], list(p.conflicts))

    def test_49_mirrored_link_kept_when_target_no_longer_provided(self):
        adapter = self.root / "dotfiles/base/.tool/rules.md"
        adapter.parent.mkdir(parents=True)
        adapter.symlink_to("../.shared/rules.md")
        self.track()
        self.sync()
        dest = self.home / ".tool/rules.md"
        adapter.unlink()
        self.assertNotIn(dest, [a.path for a in self.plan().actions])

    def test_50_legacy_claude_agents_adapter_pruned_even_unrecorded(self):
        self.source(".codex/AGENTS.md")
        self.track()
        (self.home / ".claude").mkdir()
        legacy = self.home / ".claude/AGENTS.md"
        legacy.symlink_to("../.codex/AGENTS.md")
        p = self.plan()
        self.assertIn(("prune", legacy), [(a.kind, a.path) for a in p.actions])
        self.apply(p, self.owned)
        self.assertFalse(legacy.is_symlink())
        self.assertTrue(self.plan().converged)

    def test_51_legacy_claude_agents_path_kept_when_not_the_old_adapter(self):
        (self.home / ".claude").mkdir()
        legacy = self.home / ".claude/AGENTS.md"
        legacy.symlink_to("../my/AGENTS.md")
        self.assertNotIn(legacy, [a.path for a in self.plan().actions])

    def test_52_claude_skills_link_is_declared_without_a_layer_file(self):
        self.marker(".agents/skills")
        self.source(".agents/skills/review/SKILL.md")
        self.track()
        self.sync()
        self.assertEqual(os.readlink(self.home / ".claude/skills"), "../.agents/skills")
        self.assertTrue((self.home / ".claude/skills/review/SKILL.md").exists())
        self.assertTrue(self.plan().converged)

    def test_53_claude_skills_link_from_old_layer_symlink_is_kept(self):
        self.marker(".agents/skills")
        self.source(".agents/skills/review/SKILL.md")
        self.track()
        (self.home / ".claude").mkdir()
        (self.home / ".claude/skills").symlink_to("../.agents/skills")
        self.sync()
        self.assertTrue((self.home / ".claude/skills/review/SKILL.md").exists())
        self.assertTrue(self.plan().converged)

    def test_54_layer_file_at_code_declared_link_is_rejected(self):
        self.marker(".agents/skills")
        self.source(".agents/skills/review/SKILL.md")
        adapter = self.root / "dotfiles/base/.claude/skills"
        adapter.parent.mkdir(); adapter.symlink_to("../.agents/skills")
        self.track()
        with self.assertRaises(LinkError):
            self.discover(self.root, self.home, "linux")

    def test_55_legacy_claude_md_adapter_retargeted_even_unrecorded(self):
        self.source(".codex/AGENTS.md")
        self.source(".agents/instructions/bootstrap.md")
        adapter = self.root / "dotfiles/base/.claude/CLAUDE.md"
        adapter.parent.mkdir()
        adapter.symlink_to("../.agents/instructions/bootstrap.md")
        self.track()
        (self.home / ".claude").mkdir()
        dest = self.home / ".claude/CLAUDE.md"
        dest.symlink_to("../.codex/AGENTS.md")
        p = self.plan()
        self.assertFalse(p.conflicts, p.conflicts)
        self.assertIn(("replace", dest), [(a.kind, a.path) for a in p.actions])
        self.apply(p, self.owned)
        self.assertEqual(os.readlink(dest), "../.agents/instructions/bootstrap.md")
        self.assertTrue(self.plan().converged)

    def test_56_claude_md_with_unknown_text_still_conflicts(self):
        self.source(".agents/instructions/bootstrap.md")
        adapter = self.root / "dotfiles/base/.claude/CLAUDE.md"
        adapter.parent.mkdir()
        adapter.symlink_to("../.agents/instructions/bootstrap.md")
        self.track()
        (self.home / ".claude").mkdir()
        dest = self.home / ".claude/CLAUDE.md"
        dest.symlink_to("../my/CLAUDE.md")
        self.assertTrue(self.plan().conflicts)
        self.assertEqual(os.readlink(dest), "../my/CLAUDE.md")

    def test_28_tab_name_rejected_before_changes(self):
        self.source("a\tb")
        with self.assertRaises(LinkError): self.plan()
        self.assertFalse((self.home / "a\tb").exists())

    def test_29_backslash_in_tmp_directory_does_not_matter(self):
        self.marker(".cfg")
        self.source(".cfg/f")
        self.apply(self.plan(), self.owned)
        self.assertTrue((self.home / ".cfg").is_symlink())

    def test_30_tab_target_is_rejected(self):
        target = self.root / "with\ttab"
        target.mkdir()
        self.source(".a")
        with self.assertRaises(LinkError): self.plan(target)

    def test_31_move_between_layers_is_one_reconcile(self):
        src = self.source(".moved")
        self.sync()
        new = self.root / "dotfiles/linux/.moved"
        src.rename(new)
        p = self.plan()
        self.assertEqual([a.kind for a in p.actions], ["replace"])
        self.apply(p, self.owned)
        self.assertEqual((self.home / ".moved").resolve(), new)
        self.assertTrue(self.plan().converged)

    def test_32_absent_records_are_forgotten(self):
        src = self.source(".stale")
        self.sync()
        src.unlink()
        (self.home / ".stale").unlink()
        p = self.plan()
        self.assertEqual([a.kind for a in p.actions], ["forget"])
        self.apply(p, self.owned)
        self.assertNotIn(("F", self.home / ".stale"), records(self.owned))

    def test_33_injected_foreign_file_at_apply_is_preserved(self):
        self.source(".a")
        p = self.plan()
        (self.home / ".a").write_text("foreign")
        with self.assertRaisesRegex(LinkApplyError, "changed since planning"):
            self.apply(p, self.owned)
        self.assertEqual((self.home / ".a").read_text(), "foreign")

    def test_34_previously_owned_path_replaced_with_file_is_preserved(self):
        self.source(".a")
        self.sync()
        (self.home / ".a").unlink()
        (self.home / ".a").write_text("custom")
        self.source(".b")
        p = self.plan()
        self.assertTrue(p.conflicts)
        with self.assertRaises(LinkApplyError): self.apply(p, self.owned)
        self.assertEqual((self.home / ".a").read_text(), "custom")
        self.assertFalse((self.home / ".b").exists())

    def test_35_overlapping_layer_link_claims_rejected(self):
        self.source(".dup", layer="base")
        self.source(".dup", layer="linux")
        with self.assertRaisesRegex(LinkError, "duplicate"):
            self.plan()

    def test_36_existing_parent_escape_blocked(self):
        self.source(".dir/f")
        (self.home / ".dir").symlink_to(self.root / "outside")
        (self.root / "outside").mkdir()
        self.assertTrue(self.plan().conflicts)
        self.assertFalse((self.root / "outside/f").exists())

    def test_37_unknown_legacy_owned_link_not_deleted_while_source_exists(self):
        src = self.source(".a")
        (self.home / ".a").symlink_to(src)
        self.owned.write_text(f"F\t{self.home / '.a'}\n")
        self.sync()
        self.assertTrue((self.home / ".a").is_symlink())
        self.assertNotIn(str(self.home / ".a"), read_manifest(self.owned))

    def test_39_prune_never_removes_a_replaced_foreign_symlink(self):
        src = self.source(".gone")
        self.sync()
        src.unlink()
        destination = self.home / ".gone"
        destination.unlink()
        outside = self.root / "unmanaged"
        outside.write_text("keep")
        destination.symlink_to(outside)
        p = self.plan()
        self.assertTrue(destination.is_symlink())
        self.assertNotIn(destination, [a.path for a in p.actions])
        self.assertEqual(destination.resolve(), outside)

    def test_42_same_source_replacement_never_pruned_as_owned(self):
        src = self.source(".gone")
        self.sync()
        dest = self.home / ".gone"
        original = os.readlink(dest)
        dest.unlink()
        dest.symlink_to(src)
        self.assertNotEqual(os.readlink(dest), original)
        self.assertTrue(self.plan().converged)
        src.unlink()
        plan = self.plan()
        self.assertNotIn(dest, [a.path for a in plan.actions])
        self.apply(plan, self.owned)
        self.assertTrue(dest.is_symlink())
        self.assertEqual(os.readlink(dest), str(src))

    def test_43_legacy_record_cannot_authorize_prune(self):
        src = self.source(".old")
        dest = self.home / ".old"
        dest.symlink_to(src)
        self.owned.write_text(f"F\t{dest}\n")
        src.unlink()
        self.assertNotIn(dest, [a.path for a in self.plan().actions])
        self.assertTrue(dest.is_symlink())

    def test_44_persistence_failure_after_symlink_is_recovered(self):
        self.source(".tracked")
        initial = self.python_plan()
        with patch.object(Ownership, "_save_records", side_effect=OSError("disk full")):
            with self.assertRaisesRegex(OSError, "disk full"):
                apply(initial, self.owned)
        destination = self.home / ".tracked"
        self.assertTrue(destination.is_symlink())
        pending = self.plan()
        self.assertEqual(list(pending.pending), [destination])
        self.assertFalse(pending.converged)
        self.assertEqual([a.kind for a in pending.actions], [])
        self.apply(pending, self.owned)
        self.assertTrue(self.plan().converged)
        self.assertIn(str(destination), read_manifest(self.owned))
        self.assertFalse(list(Path(str(self.owned) + ".pending-links").glob("*.json")))

    def test_45_manifest_failure_after_record_is_recovered(self):
        self.source(".tracked")
        with patch.object(Ownership, "_save_proofs", side_effect=OSError("write failed")):
            with self.assertRaisesRegex(OSError, "write failed"):
                apply(self.python_plan(), self.owned)
        self.assertIn(("F", self.home / ".tracked"), records(self.owned))
        self.assertNotIn(str(self.home / ".tracked"), read_manifest(self.owned))
        self.apply(self.plan(), self.owned)
        self.assertTrue(self.plan().converged)
        self.assertIn(str(self.home / ".tracked"), read_manifest(self.owned))

    def test_46_recovery_never_adopts_foreign_replacement(self):
        self.source(".tracked")
        with patch.object(Ownership, "_save_records", side_effect=OSError("disk full")):
            with self.assertRaises(OSError):
                apply(self.python_plan(), self.owned)
        dest = self.home / ".tracked"
        dest.unlink()
        dest.symlink_to(self.root / "foreign")
        with self.assertRaisesRegex(LinkApplyError, "pending link destination changed"):
            self.apply(self.plan(), self.owned)
        self.assertEqual(dest.resolve(), self.root / "foreign")

    def test_47_retry_create_with_existing_stage_relinks_original_inode(self):
        self.source(".tracked")
        import link_apply
        raw_link = link_apply.os.link
        count = 0
        def fail_once(*args, **kwargs):
            nonlocal count
            count += 1
            if count == 1:
                raise OSError("crash before install")
            return raw_link(*args, **kwargs)
        with patch.object(link_apply.os, "link", side_effect=fail_once):
            with self.assertRaisesRegex(OSError, "crash before install"):
                apply(self.python_plan(), self.owned)
        self.assertFalse((self.home / ".tracked").exists())
        self.assertFalse(self.plan().converged)
        self.apply(self.plan(), self.owned)
        self.assertTrue(self.plan().converged)
        self.assertTrue((self.home / ".tracked").is_symlink())

    def test_57_deleted_stage_with_journal_finishes_owned_destination(self):
        self.source(".tracked")
        unlink = Path.unlink
        def interrupt_journal(path, *args, **kwargs):
            if path.parent.name.endswith(".pending-links") and path.suffix == ".json":
                raise OSError("crash after stage deletion")
            return unlink(path, *args, **kwargs)
        with patch.object(Path, "unlink", interrupt_journal):
            with self.assertRaisesRegex(OSError, "crash after stage deletion"):
                apply(self.python_plan(), self.owned)
        dest = self.home / ".tracked"
        self.assertTrue(dest.is_symlink())
        self.assertIn(str(dest), read_manifest(self.owned))
        pending = self.owned.with_name(self.owned.name + ".pending-links")
        journal = next(pending.glob("*.json"))
        import json
        stage = self.home / json.loads(journal.read_text())["stage"]
        self.assertFalse(stage.is_symlink())
        self.apply(self.plan(), self.owned)
        self.assertTrue(self.plan().converged)
        self.assertFalse(journal.exists())

    def test_58_deleted_stage_refuses_same_text_foreign_destination(self):
        self.source(".tracked")
        with patch.object(Ownership, "_save_records", side_effect=OSError("crash after link")):
            with self.assertRaises(OSError):
                apply(self.python_plan(), self.owned)
        dest = self.home / ".tracked"
        import json
        pending = self.owned.with_name(self.owned.name + ".pending-links")
        journal = next(pending.glob("*.json"))
        (self.home / json.loads(journal.read_text())["stage"]).unlink()
        original = self.home / "original-link"
        dest.rename(original)
        dest.symlink_to(os.readlink(original))
        self.assertEqual(os.readlink(dest), os.readlink(original))
        with self.assertRaisesRegex(LinkApplyError, "pending link destination changed"):
            self.apply(self.plan(), self.owned)
        self.assertEqual(dest.resolve(), self.root / "dotfiles/base/.tracked")
        self.assertEqual(original.resolve(), self.root / "dotfiles/base/.tracked")

    def test_69_journal_failure_removes_the_staged_link(self):
        self.source(".tracked")
        self.owned = self.root / "state/owned"
        self.owned.parent.mkdir()
        plan = self.plan()
        self.owned.parent.chmod(0o500)
        self.addCleanup(self.owned.parent.chmod, 0o700)
        with self.assertRaises(OSError):
            self.apply(plan, self.owned)
        self.assertEqual(sorted(path.name for path in self.home.iterdir()), [])

    def test_70_killed_journal_write_neither_wedges_plan_nor_leaves_its_stage(self):
        """A run killed between staging a link and publishing its journal entry leaves the stage and a hidden journal temporary."""
        self.source(".tracked")
        journal = Path(str(self.owned) + ".pending-links")
        journal.mkdir()
        (journal / ".pending-abcdefgh").write_text('{"path": ')
        stage = self.home / (".sync-link-" + "0" * 32)
        stage.symlink_to(self.root / "dotfiles/base/.tracked")
        plan = self.sync()
        self.assertFalse(plan.pending)
        self.assertTrue(self.plan().converged)
        self.assertEqual(sorted(path.name for path in self.home.iterdir()), [".tracked"])

    def test_59_root_nested_in_another_repos_ignored_scratch_still_discovers_layers(self):
        (self.root / ".git/info/exclude").write_text("/scratch/\n")
        nested = self.root / "scratch/fixture"
        source = nested / "dotfiles/base/.profile"
        source.parent.mkdir(parents=True)
        source.write_text("managed")
        home = nested / "home"
        home.mkdir()
        found = self.discover(nested, home, "linux")
        self.assertEqual([spec.source for spec in found.desired], [source.resolve()])

    def test_40_internal_parent_symlink_stays_confined(self):
        self.source(".a/f")
        internal = self.home / "inside"
        internal.mkdir()
        (self.home / ".a").symlink_to(internal)
        p = self.plan()
        self.assertFalse(p.conflicts)
        self.apply(p, self.owned)
        self.assertTrue((internal / "f").is_symlink())

    def test_41_reject_changed_parent_between_plan_and_apply(self):
        self.source(".dir/f")
        (self.home / ".dir").mkdir()
        p = self.plan()
        (self.home / ".dir").rmdir()
        outside = self.root / "out"
        outside.mkdir()
        (self.home / ".dir").symlink_to(outside)
        with self.assertRaises(LinkApplyError):
            self.apply(p, self.owned)
        self.assertFalse((outside / "f").exists())

    def test_38_validate_mode_does_not_rewrite_ownership(self):
        self.source(".a")
        self.sync()
        prior = self.owned.read_bytes()
        prior_proof = (Path(str(self.owned) + ".verified.json")).read_bytes()
        self.assertTrue(self.plan().converged)
        self.assertEqual(self.owned.read_bytes(), prior)
        self.assertEqual(Path(str(self.owned) + ".verified.json").read_bytes(), prior_proof)

    def test_60_unrecorded_stale_mirror_is_pruned(self):
        self.source(".pi/agent/agents/muse-scout.md")
        self.source(".pi/agent/agents/scout.md")
        self.track()
        self.sync()
        stale = self.home / ".pi/agent/agents/muse-scout.md"
        self.assertTrue(stale.is_symlink())
        (self.root / "dotfiles/base/.pi/agent/agents/muse-scout.md").unlink()
        self.owned.unlink()
        Path(str(self.owned) + ".verified.json").unlink()
        p = self.plan()
        self.assertIn(("prune", stale), [(a.kind, a.path) for a in p.actions])
        self.apply(p, self.owned)
        self.assertFalse(stale.is_symlink())
        self.assertTrue((self.home / ".pi/agent/agents/scout.md").is_symlink())

    def test_62_unrecorded_live_home_relative_link_is_kept(self):
        self.marker(".agents/skills")
        self.source(".agents/skills/review/SKILL.md")
        self.source(".gemini/config/AGENTS.md")
        self.track()
        self.sync()
        live = self.home / ".gemini/config/skills"
        live.symlink_to("../../.agents/skills")
        self.owned.unlink()
        Path(str(self.owned) + ".verified.json").unlink()
        p = self.plan()
        self.assertNotIn(live, [a.path for a in p.actions])
        self.assertTrue(live.exists())

    def test_61_unrecorded_stale_prune_ignores_foreign_and_live_links(self):
        self.source(".pi/agent/agents/scout.md")
        self.track()
        self.sync()
        agents = self.home / ".pi/agent/agents"
        foreign_elsewhere = agents / "elsewhere.md"
        foreign_elsewhere.symlink_to(self.root / "elsewhere")
        foreign_live = agents / "mirror.md"
        live_source = self.source(".shared/mirror.md")
        foreign_live.symlink_to(live_source)
        self.owned.unlink()
        Path(str(self.owned) + ".verified.json").unlink()
        p = self.plan()
        self.assertNotIn(foreign_elsewhere, [a.path for a in p.actions])
        self.assertNotIn(foreign_live, [a.path for a in p.actions])

    def test_63_disabled_harness_unlinks_only_managed_context_and_restores_it(self):
        switches = {name: True for name in (
            "claude", "codex", "command-code", "pi", "opencode", "opencode-go",
            "devin", "antigravity", "copilot", "fx", "muse", "deepseek", "pi-subagent-bridge", "devin-free")}
        config = self.root / "harnesses.json"
        config.write_text(json.dumps(switches))
        self.source(".commandcode/settings.json")
        self.source(".commandcode/agents/usr-worker.md")
        self.source(".local/lib/harness-shims/cmd")
        self.sync()
        credentials = self.home / ".commandcode/auth.json"
        credentials.write_text("keep credentials")
        session = self.home / ".commandcode/session.json"
        session.write_text("keep session")
        switches["command-code"] = False
        config.write_text(json.dumps(switches))
        self.sync()
        self.assertFalse((self.home / ".commandcode/settings.json").is_symlink())
        self.assertFalse((self.home / ".commandcode/agents/usr-worker.md").is_symlink())
        self.assertTrue((self.home / ".local/lib/harness-shims/cmd").is_symlink())
        self.assertEqual(credentials.read_text(), "keep credentials")
        self.assertEqual(session.read_text(), "keep session")
        switches["command-code"] = True
        config.write_text(json.dumps(switches))
        self.sync()
        self.assertTrue((self.home / ".commandcode/agents/usr-worker.md").is_symlink())

    def test_64_pi_profiles_follow_provider_switches_and_shared_contract_survives(self):
        switches = {name: True for name in (
            "claude", "codex", "command-code", "pi", "opencode", "opencode-go",
            "devin", "antigravity", "copilot", "fx", "muse", "deepseek", "pi-subagent-bridge", "devin-free")}
        config = self.root / "harnesses.json"
        self.source(".pi/agent/agents/devin-worker.md")
        self.source(".pi/agent/agents/worker.md")
        self.source(".pi/agent/settings.json")
        self.source(".agents/instructions/AGENTS.md")
        self.source(".codex/config.toml")
        switches.update({"devin": False, "codex": False})
        config.write_text(json.dumps(switches))
        self.sync()
        self.assertFalse((self.home / ".pi/agent/agents/devin-worker.md").is_symlink())
        self.assertTrue((self.home / ".pi/agent/agents/worker.md").is_symlink())
        self.assertTrue((self.home / ".agents/instructions/AGENTS.md").is_symlink())
        self.assertFalse((self.home / ".codex/config.toml").is_symlink())
        switches["opencode-go"] = False
        config.write_text(json.dumps(switches))
        self.sync()
        self.assertFalse((self.home / ".pi/agent/agents/worker.md").is_symlink())
        self.assertTrue((self.home / ".pi/agent/settings.json").is_symlink())
        switches["pi"] = False
        config.write_text(json.dumps(switches))
        self.sync()
        self.assertFalse((self.home / ".pi/agent/settings.json").is_symlink())

    def test_65_all_disabled_harness_context_including_directory_links_is_absent(self):
        from harnesses import CONTEXT_HARNESSES, SWITCH_IDS
        config = self.root / "harnesses.json"
        config.write_text(json.dumps(dict.fromkeys(SWITCH_IDS, True)))
        for prefix in CONTEXT_HARNESSES:
            self.source(prefix + "/settings.json")
        self.marker(".claude/agents")
        self.source(".claude/agents/custom.md")
        self.source(".agents/instructions/AGENTS.md")
        self.sync()
        # Replacing a link invalidates ownership; disablement cannot remove it.
        replaced = self.home / ".commandcode/settings.json"
        replaced.unlink()
        replaced.symlink_to(self.root / "foreign")
        config.write_text(json.dumps(dict.fromkeys(SWITCH_IDS, False)))
        self.sync()
        for prefix in CONTEXT_HARNESSES:
            path = self.home / prefix / "settings.json"
            if path != replaced:
                self.assertFalse(path.is_symlink(), str(path))
        self.assertTrue(replaced.is_symlink())
        self.assertEqual(os.readlink(replaced), str(self.root / "foreign"))
        self.assertFalse((self.home / ".claude/agents").is_symlink())
        self.assertTrue((self.home / ".agents/instructions/AGENTS.md").is_symlink())

    def test_66_declared_switchboard_must_validate_before_link_changes(self):
        reader = self.root / "tools/sync/harnesses.py"
        reader.parent.mkdir(parents=True)
        reader.touch()
        self.source(".commandcode/settings.json")
        with self.assertRaises(FileNotFoundError):
            self.plan()
        config = self.root / "harnesses.json"
        for value in ("{", '{"command-code": false}'):
            config.write_text(value)
            with self.assertRaises(ValueError):
                self.plan()
        self.assertFalse((self.home / ".commandcode").exists())

    def test_71_journal_and_ownership_writes_need_a_full_flush_only_across_devices(self):
        self.assertEqual(self.ordering(7, 7), "barrier")
        self.assertEqual(self.ordering(7, 8), "full")
        self.assertEqual(self.ordering(8, 7), "full")

    def test_72_link_parents_keep_the_set_group_id_bit_their_home_passes_down(self):
        """A home created set-group-ID, as Alpine's adduser does, gives new directories the bit; mkdir(1) keeps it."""
        self.home.chmod(0o2755)
        probe = self.home / "probe"
        probe.mkdir()
        made = stat.S_IMODE(probe.stat().st_mode)
        probe.rmdir()
        if not made & stat.S_ISGID:
            self.skipTest("this filesystem does not pass a set-group-ID bit to new directories (macOS)")
        self.source(".config/mpv/mpv.conf")
        self.sync()
        for parent in (self.home / ".config", self.home / ".config/mpv"):
            self.assertEqual(oct(stat.S_IMODE(parent.stat().st_mode)), oct(made), parent)

    def test_73_a_link_directory_that_cannot_be_examined_gets_a_full_flush(self):
        state = self.root / "state"
        state.mkdir()
        self.assertEqual(self.ordering_for(state, self.home), "barrier")
        self.assertEqual(self.ordering_for(state, self.home / "gone"), "full")


@dataclass(frozen=True)
class XshDiscovery:
    root: Path
    target: Path
    platform: str
    desired: tuple[SimpleNamespace, ...]


@dataclass(frozen=True)
class XshPlan:
    raw: dict[str, Any]
    lines_text: tuple[str, ...]
    converged: bool

    @property
    def actions(self) -> tuple[SimpleNamespace, ...]:
        return tuple(SimpleNamespace(kind=item["kind"], path=Path(item["path"])) for item in self.raw["actions"])

    @property
    def conflicts(self) -> tuple[str, ...]:
        return tuple(str(item) for item in self.raw["conflicts"])

    @property
    def pending(self) -> tuple[Path, ...]:
        return tuple(Path(item) for item in self.raw["pending"])

    def lines(self) -> list[str]:
        return list(self.lines_text)


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshLinkTests(LinkTests):
    """Link behavior checked on XSH, including recovery from recorded Python journals."""

    def setUp(self):
        super().setUp()
        self.fixture = xsh_prepared.Fixture(self, self.root)

    def driver(self, *argv: object) -> dict[str, Any]:
        result = subprocess.run([XSH, str(DRIVER), "--", *map(str, argv)], capture_output=True, text=True, timeout=60,
                                env=xsh_prepared.environment(self.root, home=self.home, XSH_MODULE_PATH=XSH_BUILDLIB))
        try:
            data = json.loads(result.stdout)
        except ValueError:
            raise AssertionError(f"driver failed: {result.stdout}{result.stderr}") from None
        if result.returncode != 0:
            raise DRIVER_ERRORS[data["error"]](data["message"])
        return data

    def discover(self, root: Path, target: Path, platform: str):
        if self.fixture.executor == "python":
            return super().discover(root, target, platform)
        found = self.driver("discover", root, target, platform)
        return XshDiscovery(root, target, platform,
                            tuple(SimpleNamespace(source=Path(item["source"])) for item in found["desired"]))

    def plan_links(self, found, owned: Path):
        if self.fixture.executor == "python":
            return super().plan_links(found, owned)
        data = self.driver("plan", found.root, found.target, found.platform, owned)
        return XshPlan(data["plan"], tuple(data["lines"]), data["converged"])

    def apply(self, plan, owned: Path):
        if self.fixture.executor == "python":
            return super().apply(plan, owned)
        with tempfile.TemporaryDirectory(prefix="xsh-plan-", dir=self.root) as scratch:
            wire = Path(scratch) / "plan.json"
            wire.write_text(json.dumps(plan.raw))
            return self.driver("apply", wire, owned)["performed"]

    def durability(self, *argv: object) -> str:
        durability = self.driver(*argv)["durability"]
        if not isinstance(durability, str):
            raise AssertionError(f"driver returned durability {durability!r}")
        return durability

    def ordering(self, state_device: int, link_device: int) -> str:
        if self.fixture.executor == "python":
            return super().ordering(state_device, link_device)
        return self.durability("ordering", state_device, link_device)

    def ordering_for(self, state: Path, link: Path) -> str:
        if self.fixture.executor == "python":
            return super().ordering_for(state, link)
        return self.durability("ordering_for", state, link)

    def claims(self) -> list[str]:
        return self.owned.read_text().splitlines() if self.owned.is_file() else []

    def proofs(self) -> dict[str, object]:
        from typing import cast

        path = self.owned.with_suffix(".verified.json")
        if not path.is_file():
            return {}
        return cast(dict[str, object], json.loads(path.read_text())["entries"])

    def test_06_repeat_is_idempotent(self):
        self.source(".config/mpv/mpv.conf")
        self.sync()
        self.assertTrue(self.plan().converged)
        self.sync()
        self.assertEqual(sum(line.startswith("F\t") for line in self.claims()), 1)

    def test_08_nested_link_and_file_records(self):
        self.source(".config/mpv/mpv.conf")
        self.sync()
        self.assertIn(f"F\t{self.home / '.config/mpv/mpv.conf'}", self.claims())
        self.assertIn(f"E\t{self.home / '.config/mpv'}", self.claims())
        self.assertIn(f"E\t{self.home / '.config'}", self.claims())
        self.assertEqual(len(self.proofs()), 1)

    def test_27_prune_removed_source_but_keep_unowned(self):
        self.source(".keep")
        stale = self.source(".stale")
        self.sync()
        (self.home / ".unowned").symlink_to(self.root / "elsewhere")
        stale.unlink()
        plan = self.plan()
        self.assertEqual([action.kind for action in plan.actions], ["prune"])
        self.apply(plan, self.owned)
        self.assertFalse((self.home / ".stale").is_symlink())
        self.assertTrue((self.home / ".keep").is_symlink())
        self.assertTrue((self.home / ".unowned").is_symlink())
        self.assertNotIn(f"F\t{self.home / '.stale'}", self.claims())

    def test_32_absent_records_are_forgotten(self):
        stale = self.source(".stale")
        self.sync()
        stale.unlink()
        (self.home / ".stale").unlink()
        plan = self.plan()
        self.assertEqual([action.kind for action in plan.actions], ["forget"])
        self.apply(plan, self.owned)
        self.assertNotIn(f"F\t{self.home / '.stale'}", self.claims())

    def test_37_unknown_legacy_owned_link_not_deleted_while_source_exists(self):
        source = self.source(".a")
        destination = self.home / ".a"
        destination.symlink_to(source)
        self.owned.write_text(f"F\t{destination}\n")
        self.sync()
        self.assertTrue(destination.is_symlink())
        self.assertNotIn(str(destination), self.proofs())

    def interrupt_python_apply(self, failure: str) -> None:
        plan = self.plan()
        error = OSError("interrupted apply")
        if failure == "publish":
            interruption = patch.object(os, "link", side_effect=error)
        elif failure == "finish":
            unlink = Path.unlink

            def interrupt_journal(path, *args, **kwargs):
                if path.parent.name == "owned.pending-links" and path.suffix == ".json":
                    raise error
                return unlink(path, *args, **kwargs)

            interruption = patch.object(Path, "unlink", interrupt_journal)
        else:
            interruption = patch.object(Ownership, failure, side_effect=error)
        with interruption, self.assertRaisesRegex(OSError, "interrupted apply"):
            self.apply(plan, self.owned)

    def journal_seed(self, journal: Path) -> dict[str, object]:
        self.assertEqual(stat.S_IMODE(journal.stat().st_mode), 0o600)
        entry = json.loads(journal.read_text())
        destination = Path(entry["path"])
        stage = self.home / entry["stage"]
        links = {}
        for name, path in (("stage", stage), ("destination", destination)):
            if path.is_symlink():
                meta = path.lstat()
                self.assertEqual((meta.st_dev, meta.st_ino), (entry["device"], entry["inode"]))
                links[name] = os.readlink(path)
        self.assertTrue(links)
        del entry["device"], entry["inode"]
        entry["stage"] = ".sync-link-" + "0" * 32
        proof_path = self.owned.with_suffix(".verified.json")
        proof = None
        if proof_path.is_file():
            self.assertEqual(stat.S_IMODE(proof_path.stat().st_mode), 0o600)
            proof = json.loads(proof_path.read_text())
            self.assertEqual(proof["entries"][str(destination)]["fingerprint"], xsh_prepared.fingerprint(destination, "F"))
            proof["entries"][str(destination)]["fingerprint"] = "<fingerprint>"
        if self.owned.is_file():
            self.assertEqual(stat.S_IMODE(self.owned.stat().st_mode), 0o600)
        return {"journal": entry, "links": links, "claims": self.claims(), "proof": proof}

    def restore_journal_seed(self, seed: dict[str, Any], journal_dir: Path) -> Path:
        import hashlib

        root = str(self.root)
        entry = {name: value.replace(xsh_prepared.ROOT_TOKEN, root) for name, value in seed["journal"].items()}
        destination = Path(entry["path"])
        self.assertEqual(destination, self.home / ".tracked")
        self.assertEqual(Path(entry["target"]), self.home)
        self.assertEqual(entry["stage"], ".sync-link-" + "0" * 32)
        stage = self.home / entry["stage"]
        links = seed["links"]
        if "stage" in links:
            stage.symlink_to(links["stage"].replace(xsh_prepared.ROOT_TOKEN, root))
            if "destination" in links:
                fd = os.open(self.home, os.O_RDONLY | os.O_DIRECTORY)
                try:
                    os.link(stage.name, destination.name, src_dir_fd=fd, dst_dir_fd=fd, follow_symlinks=False)
                finally:
                    os.close(fd)
        else:
            destination.symlink_to(links["destination"].replace(xsh_prepared.ROOT_TOKEN, root))
        meta = (stage if "stage" in links else destination).lstat()
        entry.update(device=meta.st_dev, inode=meta.st_ino)
        journal_dir.mkdir(mode=0o700)
        journal = journal_dir / (hashlib.sha256(os.fsencode(destination)).hexdigest() + ".json")
        journal.write_text(json.dumps(entry) + "\n")
        journal.chmod(0o600)
        if seed["claims"]:
            self.owned.write_text("\n".join(seed["claims"]).replace(xsh_prepared.ROOT_TOKEN, root) + "\n")
            self.owned.chmod(0o600)
        if seed["proof"] is not None:
            proof = json.loads(json.dumps(seed["proof"]).replace(xsh_prepared.ROOT_TOKEN, root))
            proof["entries"][str(destination)]["fingerprint"] = xsh_prepared.fingerprint(destination, "F")
            proof_path = self.owned.with_suffix(".verified.json")
            proof_path.write_text(json.dumps(proof) + "\n")
            proof_path.chmod(0o600)
        return journal

    def interrupted(self, failure: str) -> tuple[Path, Path]:
        from typing import cast

        self.source(".tracked")
        journal_dir = self.owned.with_suffix(".pending-links")
        if self.fixture.executor == "python":
            self.interrupt_python_apply(failure)
            journal, = journal_dir.glob("*.json")
        else:
            recorded = self.fixture.recorded
            if recorded is None:
                self.fail(f"missing journal fixture {self.fixture.path}")
            seed = recorded[0]
            if not isinstance(seed, dict):
                self.fail(f"invalid journal seed in {self.fixture.path}")
            journal = self.restore_journal_seed(cast(dict[str, Any], seed), journal_dir)
        self.fixture.check(self.journal_seed(journal))
        return self.home / ".tracked", journal

    def recovered(self, destination: Path, journal: Path) -> None:
        self.assertTrue(self.plan().converged)
        self.assertIn(str(destination), self.proofs())
        self.assertFalse(journal.exists())
        self.fixture.check(xsh_prepared.tree(self.home, self.root))

    def test_44_persistence_failure_after_symlink_is_recovered(self):
        destination, journal = self.interrupted("_save_records")
        self.assertTrue(destination.is_symlink())
        pending = self.plan()
        self.assertEqual(list(pending.pending), [destination])
        self.assertFalse(pending.converged)
        self.assertEqual([action.kind for action in pending.actions], [])
        self.apply(pending, self.owned)
        self.recovered(destination, journal)

    def test_45_manifest_failure_after_record_is_recovered(self):
        destination, journal = self.interrupted("_save_proofs")
        self.assertIn(f"F\t{destination}", self.claims())
        self.assertNotIn(str(destination), self.proofs())
        self.apply(self.plan(), self.owned)
        self.recovered(destination, journal)

    def test_46_recovery_never_adopts_foreign_replacement(self):
        destination, _ = self.interrupted("_save_records")
        destination.unlink()
        destination.symlink_to(self.root / "foreign")
        with self.assertRaisesRegex(LinkApplyError, "pending link destination changed"):
            self.apply(self.plan(), self.owned)
        self.assertEqual(destination.resolve(), self.root / "foreign")

    def test_47_retry_create_with_existing_stage_relinks_original_inode(self):
        destination, journal = self.interrupted("publish")
        self.assertFalse(destination.exists())
        self.assertFalse(self.plan().converged)
        stage = self.home / json.loads(journal.read_text())["stage"]
        inode = stage.lstat().st_ino
        self.apply(self.plan(), self.owned)
        self.assertTrue(destination.is_symlink())
        self.assertEqual(destination.lstat().st_ino, inode)
        self.recovered(destination, journal)

    def test_57_deleted_stage_with_journal_finishes_owned_destination(self):
        destination, journal = self.interrupted("finish")
        self.assertTrue(destination.is_symlink())
        self.assertIn(str(destination), self.proofs())
        stage = self.home / json.loads(journal.read_text())["stage"]
        self.assertFalse(stage.is_symlink())
        self.apply(self.plan(), self.owned)
        self.recovered(destination, journal)

    def test_58_deleted_stage_refuses_same_text_foreign_destination(self):
        destination, journal = self.interrupted("_save_records")
        (self.home / json.loads(journal.read_text())["stage"]).unlink()
        original = self.home / "original-link"
        destination.rename(original)
        destination.symlink_to(os.readlink(original))
        self.assertEqual(os.readlink(destination), os.readlink(original))
        with self.assertRaisesRegex(LinkApplyError, "pending link destination changed"):
            self.apply(self.plan(), self.owned)
        self.assertEqual(destination.resolve(), self.root / "dotfiles/base/.tracked")
        self.assertEqual(original.resolve(), self.root / "dotfiles/base/.tracked")

    def test_72_link_parents_keep_the_set_group_id_bit_their_home_passes_down(self):
        if sys.platform != "linux":
            self.skipTest("requires Linux set-group-ID inheritance to record this case")
        super().test_72_link_parents_keep_the_set_group_id_bit_their_home_passes_down()

    @unittest.skipIf(xsh_prepared.recording(), "negative control requires a recorded journal fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        source = self.fixture.path.with_name("XshLinkTests.test_44_persistence_failure_after_symlink_is_recovered.json")
        seed, recovered = json.loads(source.read_text())
        recovered[".tracked"] += " changed"
        directory = self.root / "corrupted"
        directory.mkdir()
        (directory / self.fixture.path.name).write_text(json.dumps([seed, recovered]))
        self.fixture = xsh_prepared.Fixture(self, self.root, directory)
        with self.assertRaisesRegex(self.failureException, "observation 2"):
            self.test_44_persistence_failure_after_symlink_is_recovered()

    @unittest.skipIf(xsh_prepared.recording(), "the XSH private-directory assertions do not use a fixture")
    def test_74_private_directories_refuse_a_symlink_or_a_file(self):
        """The journal folder and tool stages are narrowed after mkdir; a symlink swapped in there is refused, not followed."""
        made = self.home / "made"
        made.mkdir()
        made.chmod(0o755)
        target = self.root / "elsewhere"
        target.mkdir()
        target.chmod(0o755)
        swapped = self.home / "swapped"
        swapped.symlink_to(target)
        regular = self.home / "regular"
        regular.write_text("")
        self.assertIsNone(self.driver("private", made)["refused"])
        self.assertEqual(oct(stat.S_IMODE(made.stat().st_mode)), "0o700")
        self.assertIn("not a directory to set a mode on", str(self.driver("private", swapped)["refused"]))
        self.assertEqual(oct(stat.S_IMODE(target.stat().st_mode)), "0o755")
        self.assertIn("not a directory to set a mode on", str(self.driver("private", regular)["refused"]))

    def test_25_root_level_parent_confined(self):
        self.skipTest("unit test of a Python planner helper")

    def test_26_root_target_can_plan_existing_subdir(self):
        self.skipTest("unit test of a Python planner helper")


if __name__ == "__main__":
    unittest.main()
