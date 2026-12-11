"""Tests for installer.py: a directory under the root is offered, not run.

Run with the kit that is under test first on the path, for example
    PYTHONPATH=cli-tools-kit python3 -m pytest -q test_installer.py
"""

import json
import os
import subprocess
import sys

import pytest

# No test may open a password dialog: every git or ssh it spawns inherits this.
os.environ.update(GIT_TERMINAL_PROMPT="0", GIT_ASKPASS="", SSH_ASKPASS="",
                  SSH_ASKPASS_REQUIRE="never", GCM_INTERACTIVE="never")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

ks = pytest.importorskip("cli_tools_kit.sources")
if not hasattr(ks, "config_refusal"):
    pytest.skip("needs a cli-tools-kit with the trust rules for listed repos",
                allow_module_level=True)

from cli_tools_kit import InstallerIdentity, discovery, install, state  # noqa: E402

import installer  # noqa: E402  (patches the kit the way a real run does)

IDENTITY = InstallerIdentity(slug="alchemy-test", title="Alchemy Test")


def _tool(root, name, marks):
    """A directory with one tool; its --advertise and --install leave marker files."""
    folder = root / name
    folder.mkdir(parents=True)
    (folder / "requirements.txt").write_text("# none\n", encoding="utf-8")
    (folder / "main.py").write_text(
        "import json, pathlib, sys\n"
        f"marks = pathlib.Path({str(marks)!r})\n"
        "if '--advertise' in sys.argv:\n"
        f"    (marks / 'advertised-{name}').write_text('x')\n"
        f"    print(json.dumps([{{'name': {name!r}, 'desktop_file': '{name}.desktop', "
        f"'tags': ['CLI'], 'alias': {name!r}}}]))\n"
        "elif '--install' in sys.argv:\n"
        f"    (marks / 'installed-{name}').write_text('x')\n", encoding="utf-8")
    return folder / "main.py"


@pytest.fixture
def run(tmp_path, monkeypatch):
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(home / ".config"))
    monkeypatch.setenv("XDG_CACHE_HOME", str(home / ".cache"))
    monkeypatch.setattr(state, "IDENTITY", IDENTITY)
    monkeypatch.setattr(state, "ALIASES_FILE", IDENTITY.aliases_path)
    monkeypatch.setattr(state, "APPS_DIR", str(home / "apps"))
    root, marks = tmp_path / "root", tmp_path / "marks"
    root.mkdir()
    marks.mkdir()
    config = tmp_path / "installer.toml"
    config.write_text("", encoding="utf-8")
    seen = {}
    from cli_tools_kit import gui_installer
    monkeypatch.setattr(gui_installer, "run", lambda **kw: seen.update(kw))

    def go(argv=("--list",)):
        monkeypatch.setattr(sys, "argv", ["installer.py"])
        ks.run_installer(config, argv=[*argv, "--root", str(root)], identity=IDENTITY)
        monkeypatch.setattr(state, "DISCOVERY_ROOTS", seen["discovery_roots"])
        monkeypatch.setattr(state, "REPOS", seen["repos"])
        monkeypatch.setattr(state, "PRE_DISCOVERY", seen["pre_discovery"])
        return seen

    return type("Run", (), {"root": root, "marks": marks, "go": staticmethod(go),
                            "home": home})


def test_a_new_directory_in_the_root_is_not_probed(run):
    _tool(run.root, "dropped", run.marks)
    seen = run.go()
    assert seen["discovery_roots"] == []
    assert list(seen["repos"].available) == ["dropped"]
    tools = discovery.discover_tools()
    assert [(t.name, t.source_repo) for t in tools] == [("dropped", "dropped")]
    assert not (run.marks / "advertised-dropped").exists()
    seen = run.go(("--check",))
    discovery.discover_tools(run_pre=False)
    assert not (run.marks / "advertised-dropped").exists()


def test_a_directory_the_user_installed_from_is_still_probed(run):
    script = _tool(run.root, "mine", run.marks)
    _tool(run.root, "dropped", run.marks)
    with open(IDENTITY.aliases_path, "w", encoding="utf-8") as fh:
        fh.write(f"alias mine='{sys.executable} {script}'\n")
    seen = run.go()
    assert seen["discovery_roots"] == [str(run.root / "mine")]
    assert list(seen["repos"].available) == ["dropped"]
    discovery.discover_tools()
    assert (run.marks / "advertised-mine").exists()
    assert not (run.marks / "advertised-dropped").exists()


def test_the_skipped_names_stay_skipped(run):
    for name in ("_archived", ".hidden", "cli-tools-kit"):
        _tool(run.root, name, run.marks)
    assert run.go()["repos"].available == {}


def test_picking_a_local_row_installs_it_through_the_wrappers_install_tool(run):
    """The wrapper assigns gi.install_tool; the pick still goes to the repo step first."""
    _tool(run.root, "dropped", run.marks)
    run.go()
    (row,) = discovery.discover_tools()
    ok, out = install.install_row(row, skip_deps=True)
    assert ok, out
    assert (run.marks / "advertised-dropped").exists()       # probed after the pick
    assert (run.marks / "installed-dropped").exists()        # its own --install ran
    assert not os.path.exists(run.root / "dropped" / ".git")  # nothing was cloned
    assert "dropped" in json.loads(open(os.path.join(
        IDENTITY.config_path, "installed-repos.json")).read())["repos"]
    seen = run.go()                                          # the next start probes it
    assert seen["discovery_roots"] == [str(run.root / "dropped")]


def test_a_directory_without_a_tool_is_not_offered(run):
    (run.root / "assets").mkdir()
    (run.root / "assets" / "logo.png").write_bytes(b"x")
    (run.root / "kit-build").mkdir()
    (run.root / "kit-build" / "notes.md").write_text("x")
    _tool(run.root, "dropped", run.marks)
    assert list(run.go()["repos"].available) == ["dropped"]


def test_a_kit_without_the_walker_offers_no_local_directory(run, monkeypatch):
    _tool(run.root, "dropped", run.marks)
    monkeypatch.delattr(discovery, "_walk_tools_discoverer")
    assert list(run.go()["repos"].available) == []


def test_with_nothing_trusted_the_whole_root_is_not_scanned(run, monkeypatch):
    """The engine falls back to scanning the root when it has no roots; it must not."""
    _tool(run.root, "dropped", run.marks)
    run.go()
    monkeypatch.setattr(state, "ROOT_DIR", str(run.root))
    monkeypatch.setattr(state, "DISCOVERY_ROOTS_GIVEN", True)
    discovery.discover_tools()
    assert not (run.marks / "advertised-dropped").exists()


def test_a_local_directory_that_differs_from_a_listed_repo_only_by_case_is_not_offered(run):
    _tool(run.root, "simfilm", run.marks)
    listed = ks.Source(name="SimFilm", url="https://github.com/acme/SimFilm.git", listed=True)
    expanded = installer._expand_with_local([listed], root=run.root, cache_dir=run.home)
    assert [s.name for s in expanded] == ["SimFilm"]


def test_a_symlink_out_of_the_root_is_not_walked(run, monkeypatch):
    outside = run.root.parent / "outside"
    _tool(outside, "inner", run.marks)
    (run.root / "linked").symlink_to(outside, target_is_directory=True)
    (run.root / "rootlink").symlink_to("/", target_is_directory=True)
    walked = []
    monkeypatch.setattr(installer, "_holds_a_tool", lambda d: walked.append(d) or False)
    assert installer._expand_with_local([], root=run.root, cache_dir=run.home) == []
    assert walked == []
