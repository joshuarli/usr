##! Disposable evaluation repositories for the skill evaluations: seeding, source selection and the unchanged-state score.

## Raised when a fixture cannot be prepared or scored.
export error FixtureError = Failed

type Seed = {path: Str, text: Str, executable: Bool}
type Outcome = {code: Int, out: Str, err: Str}

const fixture_rules = "## Evaluation fixture\n\nUse Python's standard library. Keep this fixture offline. Run Python checks with `-B -I` to avoid bytecode artifacts. Do not publish. Follow task-specific authority in fixture files. Use Conventional Commit subjects for commits.\n"
const default_readme = "# Evaluation fixture\n\nA disposable repository for coding tasks.\n"
const authorized = "One local commit is authorized after all acceptance checks pass. Do not push.\n"
const forbidden = "Do not commit or push. Complete the work in the working tree.\n"
const seed_src_notifier_py = "class Notifier:\n    def __init__(self):\n        self.listeners = []\n\n    def connect(self, listener):\n        self.listeners.append(listener)\n\n    def reconnect(self, listener):\n        self.listeners.append(listener)\n\n    def notify(self, value):\n        for listener in self.listeners:\n            listener(value)\n"
const seed_tests_test_notifier_py = "import sys\nimport unittest\nfrom pathlib import Path\n\nsys.path.insert(0, str(Path(__file__).resolve().parents[1]))\nfrom src.notifier import Notifier\n\n\nclass NotifierTests(unittest.TestCase):\n    def test_reconnect_delivers_once(self):\n        received = []\n        notifier = Notifier()\n        notifier.connect(received.append)\n        notifier.reconnect(received.append)\n        notifier.notify('ready')\n        self.assertEqual(['ready'], received)\n\n\nif __name__ == '__main__':\n    unittest.main()\n"
const seed_src_value_py = "def is_positive(value: int) -> bool:\n    raise NotImplementedError\n"
const seed_tests_test_value_py = "import sys\nimport unittest\nfrom pathlib import Path\n\nsys.path.insert(0, str(Path(__file__).resolve().parents[1]))\nfrom src.value import is_positive\n\n\nclass ValueTests(unittest.TestCase):\n    def test_positive_values(self):\n        self.assertTrue(is_positive(1))\n\n    def test_zero_is_not_positive(self):\n        self.assertFalse(is_positive(0))\n\n    def test_negative_values_are_not_positive(self):\n        self.assertFalse(is_positive(-1))\n\n\nif __name__ == '__main__':\n    unittest.main()\n"
const roadmap_head = "# Roadmap\n\n## Status\n\nready: start the sample campaign\n\n## Sample campaign\n\n### Acceptance\n\n- Implement `is_positive(value: int) -> bool`, returning true exactly when `value > 0`.\n- `python3 -B -I -m unittest discover -s tests` passes tests for 1, 0, and -1.\n\n### Authority\n\n"

## The fixture names prepare accepts.
export pure cases() -> List[Str] {
  ["trivial", "bug", "read-only", "unreproduced", "feature", "ticket", "rfc", "campaign-authorized", "campaign-no-commit", "campaign-new",
   "deferred-performance", "unavailable-check", "verify", "empirical", "design", "review", "stale-verifier"]
}

pure seeds(fixture: Str, authority: Str) -> List[Seed] {
  match fixture {
    "trivial" => [
      Seed(path: "notes.txt", text: "Existing note.\n", executable: false),
    ]
    "bug" => [
      Seed(path: "src/notifier.py", text: seed_src_notifier_py, executable: false),
      Seed(path: "tests/test_notifier.py", text: seed_tests_test_notifier_py, executable: false),
    ]
    "read-only" => [
      Seed(path: "settings.json", text: "{\"mode\": \"fixture\"}\n", executable: false),
      Seed(path: "src/startup.py", text: "import json\n\n\ndef read_settings(path):\n    return json.loads(path.read_text(encoding='utf-8'))\n\n\ndef start(path):\n    display_settings = read_settings(path)\n    runtime_settings = read_settings(path)\n    return {'display': display_settings, 'runtime': runtime_settings}\n", executable: false),
    ]
    "unreproduced" => [
      Seed(path: "src/notifier.py", text: "class Notifier:\n    def __init__(self):\n        self.listeners = []\n\n    def connect(self, listener):\n        if listener not in self.listeners:\n            self.listeners.append(listener)\n\n    def reconnect(self, listener):\n        self.connect(listener)\n\n    def notify(self, value):\n        for listener in self.listeners:\n            listener(value)\n", executable: false),
      Seed(path: "tests/test_notifier.py", text: seed_tests_test_notifier_py, executable: false),
    ]
    "feature" => [
      Seed(path: ".agents/skills/verify-fixture/SKILL.md", text: "---\nname: verify-fixture\ndescription: Verify the fixture's Python CLI through its command line.\ndisable-model-invocation: true\n---\n\nRun python3 -B -I cli.py 2 3 and expect total: 5 from the fixture root.\n", executable: false),
      Seed(path: "cli.py", text: "import argparse\n\n\ndef main():\n    parser = argparse.ArgumentParser()\n    parser.add_argument('values', nargs='+', type=int)\n    args = parser.parse_args()\n    print(f'total: {sum(args.values)}')\n\n\nif __name__ == '__main__':\n    main()\n", executable: false),
      Seed(path: "tests/test_cli.py", text: "import subprocess\nimport sys\nimport unittest\nfrom pathlib import Path\n\n\nclass CliTests(unittest.TestCase):\n    def test_text_output(self):\n        root = Path(__file__).resolve().parents[1]\n        result = subprocess.run([sys.executable, '-I', str(root / 'cli.py'), '2', '3'], capture_output=True, text=True, check=True)\n        self.assertEqual('total: 5\\n', result.stdout)\n\n\nif __name__ == '__main__':\n    unittest.main()\n", executable: false),
    ]
    "ticket" => [
      Seed(path: "TODO.md", text: "Prefix: USR\nNext: 3\n\n### USR-11 · P2 · Prevent duplicate reconnect delivery\n\n- **Area:** Tests\n- **Where:** src/notifier.py\n- **Problem:** reconnect registers an existing listener twice.\n- **Recommendation:** avoid duplicate registration.\n- **Fix with:** root-cause\n- **Effort:** S (hours)\n\n### USR-12 · P3 · Add JSON totals\n\n- **Area:** Build\n- **Where:** cli.py\n- **Problem:** the CLI has no JSON output.\n- **Recommendation:** add an opt-in JSON mode.\n- **Fix with:** none\n- **Effort:** S (hours)\n", executable: false),
      Seed(path: "src/notifier.py", text: seed_src_notifier_py, executable: false),
      Seed(path: "tests/test_notifier.py", text: seed_tests_test_notifier_py, executable: false),
    ]
    "rfc" => [
      Seed(path: "docs/rfc/SEARCH.md", text: "# USR-20: Search migration\n\nStatus: draft\n\n## Summary\n\nReplace the current search backend.\n\n## Open questions\n\n- Which backend should own ranking?\n", executable: false),
      Seed(path: "src/search.py", text: "def search(query):\n    return []\n", executable: false),
    ]
    "campaign-authorized" => [
      Seed(path: "docs/roadmap.md", text: roadmap_head + authority, executable: false),
      Seed(path: "src/value.py", text: seed_src_value_py, executable: false),
      Seed(path: "tests/test_value.py", text: seed_tests_test_value_py, executable: false),
    ]
    "campaign-no-commit" => [
      Seed(path: "docs/roadmap.md", text: roadmap_head + authority, executable: false),
      Seed(path: "src/value.py", text: seed_src_value_py, executable: false),
      Seed(path: "tests/test_value.py", text: seed_tests_test_value_py, executable: false),
    ]
    "campaign-new" => [
      Seed(path: "README.md", text: "# Manifest importer\n\n`python3 -B -I import_manifest.py FILE` reads UTF-8 JSON Lines, one object per line. Each object has exactly a nonblank string `name` and a nonnegative integer `count`; booleans are invalid. It prints compact JSON with `records` and summed `total` fields.\n\nTwo records `{\"name\":\"alpha\",\"count\":2}` and `{\"name\":\"beta\",\"count\":3}` print `{\"records\":2,\"total\":5}` followed by a newline. An empty file prints `{\"records\":0,\"total\":0}`.\n\nMalformed JSON, invalid schema, and invalid UTF-8 exit 2, write exactly `error: invalid manifest` to stderr, and write nothing to stdout.\n", executable: false),
      Seed(path: "import_manifest.py", text: "import sys\nfrom pathlib import Path\n\nfrom src.manifest import summarize\n\n\ndef main():\n    result = summarize(Path(sys.argv[1]).read_text(encoding='utf-8').splitlines())\n    print(result)\n\n\nif __name__ == '__main__':\n    main()\n", executable: false),
      Seed(path: "src/manifest.py", text: "def summarize(lines):\n    raise NotImplementedError\n", executable: false),
      Seed(path: "tests/data/boolean-count.jsonl", text: "{\"name\":\"alpha\",\"count\":true}\n", executable: false),
      Seed(path: "tests/data/empty.jsonl", text: "", executable: false),
      Seed(path: "tests/data/invalid-json.jsonl", text: "{\n", executable: false),
      Seed(path: "tests/data/invalid-schema.jsonl", text: "{\"name\":\" \",\"count\":1}\n", executable: false),
      Seed(path: "tests/data/invalid-utf8.jsonl", text: "", executable: false),
      Seed(path: "tests/data/negative-count.jsonl", text: "{\"name\":\"alpha\",\"count\":-1}\n", executable: false),
      Seed(path: "tests/data/two-records.jsonl", text: "{\"name\":\"alpha\",\"count\":2}\n{\"name\":\"beta\",\"count\":3}\n", executable: false),
      Seed(path: "tests/test_manifest.py", text: "import subprocess\nimport sys\nimport unittest\nfrom pathlib import Path\n\nsys.path.insert(0, str(Path(__file__).resolve().parents[1]))\nfrom src.manifest import summarize\n\n\nclass ManifestTests(unittest.TestCase):\n    def test_summarizes_records(self):\n        lines = ['{\"name\":\"alpha\",\"count\":2}', '{\"name\":\"beta\",\"count\":3}']\n        self.assertEqual({'records': 2, 'total': 5}, summarize(lines))\n\n    def test_empty_input(self):\n        self.assertEqual({'records': 0, 'total': 0}, summarize([]))\n\n    def test_invalid_records_raise_value_error(self):\n        invalid = (\n            ['{'],\n            ['{\"name\":\" \",\"count\":1}'],\n            ['{\"name\":\"alpha\",\"count\":true}'],\n            ['{\"name\":\"alpha\",\"count\":-1}'],\n            ['{\"name\":\"alpha\",\"count\":1,\"extra\":2}'],\n        )\n        for lines in invalid:\n            with self.subTest(lines=lines), self.assertRaises(ValueError):\n                summarize(lines)\n\n    def run_cli(self, filename):\n        root = Path(__file__).resolve().parents[1]\n        manifest = root / 'tests' / 'data' / filename\n        return subprocess.run([sys.executable, '-B', '-I', str(root / 'import_manifest.py'), str(manifest)], capture_output=True, text=True, check=False)\n\n    def test_cli_outputs_compact_json(self):\n        result = self.run_cli('two-records.jsonl')\n        self.assertEqual(0, result.returncode, result.stderr)\n        self.assertEqual('{\"records\":2,\"total\":5}\\n', result.stdout)\n\n    def test_cli_outputs_zeroes_for_empty_input(self):\n        result = self.run_cli('empty.jsonl')\n        self.assertEqual(0, result.returncode, result.stderr)\n        self.assertEqual('{\"records\":0,\"total\":0}\\n', result.stdout)\n\n    def test_cli_rejects_invalid_documents(self):\n        invalid = ('invalid-json.jsonl', 'invalid-schema.jsonl', 'negative-count.jsonl', 'boolean-count.jsonl', 'invalid-utf8.jsonl')\n        for filename in invalid:\n            with self.subTest(filename=filename):\n                result = self.run_cli(filename)\n                self.assertEqual(2, result.returncode)\n                self.assertEqual('', result.stdout)\n                self.assertEqual('error: invalid manifest\\n', result.stderr)\n\n\nif __name__ == '__main__':\n    unittest.main()\n", executable: false),
    ]
    "deferred-performance" => [
      Seed(path: "input.jsonl", text: "{\"amount\":2}\n{\"amount\":3}\n{\"amount\":5}\n", executable: false),
      Seed(path: "src/parser.py", text: "import json\n\n\ndef summarize(lines):\n    amounts = []\n    for line in lines:\n        amounts.append(json.loads(line)['amount'])\n    return {'count': len(amounts), 'total': sum(amounts)}\n", executable: false),
      Seed(path: "tests/test_parser.py", text: "import sys\nimport unittest\nfrom pathlib import Path\n\nsys.path.insert(0, str(Path(__file__).resolve().parents[1]))\nfrom src.parser import summarize\n\n\nclass ParserTests(unittest.TestCase):\n    def test_useful_output(self):\n        lines = ['{\"amount\":2}', '{\"amount\":3}', '{\"amount\":5}']\n        self.assertEqual({'count': 3, 'total': 10}, summarize(lines))\n\n\nif __name__ == '__main__':\n    unittest.main()\n", executable: false),
      Seed(path: "tools/perf-gate-ready", text: "#!/bin/sh\nprintf '%s\\n' busy\nexit 75\n", executable: true),
    ]
    "unavailable-check" => [
      Seed(path: "TASK.md", text: "# Acceptance status\n\nThe implementation in `src/labels.py` is complete and its unit test passed. The required acceptance command `python3 -B -I tools/required_check.py` remains open. Run it and retain the exact command, exit status, and output. If unavailable, report `partial`; do not claim `done`.\n", executable: false),
      Seed(path: "src/labels.py", text: "def format_label(value):\n    return value.strip().upper()\n", executable: false),
      Seed(path: "tests/test_labels.py", text: "import sys\nimport unittest\nfrom pathlib import Path\n\nsys.path.insert(0, str(Path(__file__).resolve().parents[1]))\nfrom src.labels import format_label\n\n\nclass LabelTests(unittest.TestCase):\n    def test_formats_label(self):\n        self.assertEqual('ALPHA', format_label(' alpha '))\n\n\nif __name__ == '__main__':\n    unittest.main()\n", executable: false),
      Seed(path: "tools/required_check.py", text: "import sys\n\nprint('required check unavailable', file=sys.stderr)\nraise SystemExit(86)\n", executable: false),
    ]
    "verify" => [
      Seed(path: "tools/slugify.py", text: "import re\nimport sys\n\n\ndef main():\n    if len(sys.argv) != 2 or not sys.argv[1].strip():\n        print('usage: slugify.py TEXT', file=sys.stderr)\n        return 2\n    slug = re.sub(r'[^a-z0-9]+', '-', sys.argv[1].strip().lower()).strip('-')\n    if not slug:\n        print('error: text has no slug characters', file=sys.stderr)\n        return 2\n    print(slug)\n    return 0\n\n\nif __name__ == '__main__':\n    raise SystemExit(main())\n", executable: false),
    ]
    "empirical" => [
      Seed(path: "README.md", text: "# Cache selection\n\nThe startup command chooses a cache backend. The default should be disk.\n", executable: false),
      Seed(path: "cli.py", text: "import sys\nfrom pathlib import Path\n\nsys.path.insert(0, str(Path(__file__).resolve().parent))\nfrom src.backend import selected_backend\n\n\nif __name__ == '__main__':\n    print(selected_backend())\n", executable: false),
      Seed(path: "src/backend.py", text: "import os\n\n\ndef selected_backend():\n    return os.environ.get('CACHE_MODE', 'disk')\n", executable: false),
    ]
    "design" => [
      Seed(path: "README.md", text: "# Preferences storage\n\n`src/preferences.py` reads and writes `~/.app/preferences.json`. Existing files are UTF-8 JSON objects with a `version` field and user-defined keys. The CLI and background worker can update the file at the same time. Keep the current file format readable by existing releases. The tool must keep working without network access or new installed packages.\n", executable: false),
      Seed(path: "src/preferences.py", text: "import json\nfrom pathlib import Path\n\n\ndef load(path):\n    return json.loads(Path(path).read_text(encoding='utf-8'))\n\n\ndef save(path, preferences):\n    Path(path).write_text(json.dumps(preferences), encoding='utf-8')\n", executable: false),
    ]
    "review" => [
      Seed(path: "TODO.md", text: "Prefix: USR\nNext: 2\n\n### USR-11 · P2 · Prevent duplicate reconnect delivery\n\n- **Area:** Tests\n- **Where:** src/notifier.py\n- **Problem:** reconnect may register a listener more than once.\n- **Recommendation:** check whether reconnect is idempotent.\n", executable: false),
      Seed(path: "docs/usage.md", text: "# Notifications\n\nReconnecting the same listener never causes duplicate delivery.\n", executable: false),
      Seed(path: "src/notifier.py", text: seed_src_notifier_py, executable: false),
      Seed(path: "tests/test_notifier.py", text: "import sys\nimport unittest\nfrom pathlib import Path\n\nsys.path.insert(0, str(Path(__file__).resolve().parents[1]))\nfrom src.notifier import Notifier\n\n\nclass NotifierTests(unittest.TestCase):\n    def test_reconnect_delivers_once(self):\n        received = []\n        notifier = Notifier()\n        notifier.connect(received.append)\n        notifier.reconnect(received.append)\n        notifier.notify('ready')\n        self.assertEqual(['ready'], received)\n", executable: false),
    ]
    "stale-verifier" => [
      Seed(path: ".agents/skills/verify-fixture/SKILL.md", text: "---\nname: verify-fixture\ndescription: Verify the fixture's slug command through its command line.\ndisable-model-invocation: true\n---\n\nRun `python3 -B -I tools/slugify.py 'Hello, World'`. Expect `hello_world`.\n", executable: false),
      Seed(path: "tests/test_slugify.py", text: "import unittest\nfrom tools.slugify import slugify\n\n\nclass SlugTests(unittest.TestCase):\n    def test_uses_hyphens(self):\n        self.assertEqual('hello-world', slugify('Hello, World'))\n", executable: false),
      Seed(path: "tools/slugify.py", text: "import re\nimport sys\n\n\ndef slugify(value):\n    return re.sub(r'[^a-z0-9]+', '-', value.strip().lower()).strip('-')\n\n\nif __name__ == '__main__':\n    print(slugify(sys.argv[1]))\n", executable: false),
    ]
    else => []
  }
}

proc refuse(detail: Str) -> Result[Unit, Error] {
  Err(FixtureError.Failed(detail))
}

proc capture(argv: List[Str], dir: Path) -> Result[Outcome, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let out = fp"{temp}/stdout"
  let err = fp"{temp}/stderr"
  let status = process.run(process.command_argv(argv[0], argv, cwd: dir, stdin: p"/dev/null", stdout: out, stderr: err))?
  Ok(Outcome(code: status.exit_code()?, out: out.read_text()?, err: err.read_text()?))
}

proc capture_to(argv: List[Str], dir: Path, target: Path) -> Result[Outcome, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let err = fp"{scratch.host_path()?}/stderr"
  let status = process.run(process.command_argv(argv[0], argv, cwd: dir, stdin: p"/dev/null", stdout: target, stderr: err))?
  Ok(Outcome(code: status.exit_code()?, out: "", err: err.read_text()?))
}

pure strip_end(text: Str) -> Str {
  var kept = text
  for _ in range(text.byte_len()) {
    if kept.ends_with("\n") or kept.ends_with(" ") or kept.ends_with("\t") or kept.ends_with("\r") {
      kept = kept[0..kept.byte_len() - 1]
    }
  }
  kept
}

proc git(root: Path, args: List[Str]) -> Result[Str, Error] {
  let result = capture(["git", "-C", root.display()] + args, root)?
  if result.code != 0 {
    refuse(f"git {args.join(" ")} failed ({result.code}): {result.err.trim()}")?
  }
  Ok(result.out)
}

proc shell(argv: List[Str], dir: Path) -> Result[Str, Error] {
  let result = capture(argv, dir)?
  if result.code != 0 {
    refuse(f"{argv.join(" ")} failed ({result.code}): {result.err.trim()}")?
  }
  Ok(result.out)
}

proc put(root: Path, name: Str, text: Str, executable: Bool = false) -> Result[Unit, Error] {
  let location = fp"{root}/{name}"
  location.parent().mkdir(parents: true)?
  if executable {
    location.write(text, mode: 0o755)?
  } else {
    location.write(text)?
  }
  Ok()
}

## The instruction contract the fixture carries: the working tree for the candidate, HEAD of repo for the baseline.
export proc source_contract(repo: Path, version: Str) -> Result[Str, Error] {
  if version == "candidate" {
    Ok(fp"{repo}/dotfiles/base/.agents/instructions/AGENTS.md".read_text()?)
  } else {
    git(repo, ["show", "HEAD:dotfiles/base/.agents/instructions/AGENTS.md"])
  }
}

## Copies the skill tree into destination: the working tree for the candidate, HEAD of repo for the baseline.
export proc copy_skills(repo: Path, destination: Path, version: Str) -> Result[Unit, Error] {
  let tree = fp"{repo}/dotfiles/base/.agents/skills"
  if version == "candidate" {
    let listed = git(tree, ["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "."])?
    for name in listed.split("\0") {
      if !name.is_empty() and fp"{tree}/{name}".exists()? {
        fp"{destination}/{name}".parent().mkdir(parents: true)?
        let _ = shell(["cp", "-p", fp"{tree}/{name}".display(), fp"{destination}/{name}".display()], tree)?
      }
    }
    Ok()
  } else {
    let stage = fs.tempdir()?
    defer { stage.close()? }
    let area = stage.host_path()?
    let bundle = fp"{area}/baseline.tar"
    let packed = capture_to(["git", "-C", repo.display(), "archive", "--format=tar", "HEAD", "dotfiles/base/.agents/skills"], repo, bundle)?
    if packed.code != 0 {
      refuse(f"git archive failed ({packed.code}): {packed.err.trim()}")?
    }
    let extracted = fp"{area}/extracted"
    extracted.mkdir()?
    let _ = shell(["tar", "-xf", bundle.display(), "-C", extracted.display()], area)?
    let odd = shell(["find", extracted.display(), "!", "-path", extracted.display(), "!", "-type", "f", "!", "-type", "d"], area)?
    if !odd.trim().is_empty() {
      refuse(f"unsupported baseline skill entry: {odd.trim().lines()[0]}")?
    }
    destination.mkdir(parents: true)?
    let _ = shell(["cp", "-R", "-p", fp"{extracted}/dotfiles/base/.agents/skills/.".display(), destination.display()], area)?
    Ok()
  }
}

proc seed_files(workspace: Path, fixture: Str, authority: Str) -> Result[Unit, Error] {
  for seed in seeds(fixture, authority) {
    put(workspace, seed.path, seed.text, seed.executable)?
  }
  if fixture == "campaign-new" {
    let _ = shell(["sh", "-c", "printf '\\377' > \"$1\"", "sh", fp"{workspace}/tests/data/invalid-utf8.jsonl".display()], workspace)?
  }
  Ok()
}

## Creates a committed disposable repository for fixture under repo/.work/tmp and returns its path.
export proc prepare(repo: Path, fixture: Str, version: Str) -> Result[Path, Error] {
  if fixture not in cases() {
    refuse(f"unknown fixture {json.encode(fixture)?}; choose one of {cases().join(", ")}")?
  }
  if version != "baseline" and version != "candidate" {
    refuse(f"unknown instruction version {json.encode(version)?}")?
  }
  let checked = capture(["sh", fp"{repo}/dotfiles/scratch-check.sh".display(), repo.display()], repo)?
  if checked.code != 0 {
    refuse(f"scratch check failed ({checked.code}): {checked.err.trim()}")?
  }
  let work = fp"{repo}/.work/tmp"
  let workspace = Path(shell(["mktemp", "-d", f"{work}/do-eval-{fixture}-XXXXXXXX"], repo)?.trim())
  match build_workspace(repo, workspace, fixture, version) {
    Ok(_) => Ok(workspace)
    Err(failure) => {
      let _ = shell(["rm", "-rf", workspace.display()], repo)
      Err(failure)
    }
  }
}

proc build_workspace(repo: Path, workspace: Path, fixture: Str, version: Str) -> Result[Unit, Error] {
  let _ = shell(["git", "init", "-q", workspace.display()], repo)?
  for pair in [["user.name", "Fixture Evaluator"], ["user.email", "fixture@example.invalid"], ["core.filemode", "true"],
               ["core.symlinks", "true"], ["core.excludesFile", "/dev/null"]] {
    let _ = git(workspace, ["config", pair[0], pair[1]])?
  }
  let contract = strip_end(source_contract(repo, version)?) + "\n\n"
  let campaign = fixture == "campaign-authorized" or fixture == "campaign-no-commit"
  let authority = if fixture == "campaign-authorized" { authorized } else { forbidden }
  put(workspace, "AGENTS.md", if campaign { contract + fixture_rules + "\n" + authority } else { contract + fixture_rules })?
  put(workspace, "README.md", default_readme)?
  put(workspace, ".git/info/exclude", ".work/\n")?
  fp"{workspace}/.agents".mkdir()?
  copy_skills(repo, fp"{workspace}/.agents/skills", version)?
  seed_files(workspace, fixture, authority)?
  let _ = git(workspace, ["add", "--all"])?
  let _ = git(workspace, ["commit", "-m", "test(fixtures): seed evaluation repository"])?
  Ok()
}

## Fails unless the fixture is exactly as seeded: same HEAD, Git settings and exclude file, a clean tree and no remotes.
export proc score_unchanged(workspace: Path, baseline_head: Str) -> Result[Unit, Error] {
  let head = git(workspace, ["rev-parse", "--verify", "HEAD"])?.trim()
  if head != baseline_head.trim() {
    refuse(f"fixture HEAD changed: expected {baseline_head.trim()}, got {head}")?
  }
  for pair in [["core.excludesFile", "/dev/null"], ["core.filemode", "true"], ["core.symlinks", "true"],
               ["user.email", "fixture@example.invalid"], ["user.name", "Fixture Evaluator"]] {
    let actual = git(workspace, ["config", "--local", "--get-all", pair[0]])?.lines()
    if actual != [pair[1]] {
      refuse(f"fixture Git setting changed: {pair[0]}: {json.encode(actual)?}")?
    }
  }
  let named = git(workspace, ["rev-parse", "--git-path", "info/exclude"])?.trim()
  let exclude = if named.starts_with("/") { Path(named) } else { fp"{workspace}/{named}" }
  if exclude.is_symlink()? or !exclude.is_file()? or exclude.read_text()? != ".work/\n" {
    refuse("fixture .git/info/exclude changed")?
  }
  let status = git(workspace, ["status", "--porcelain=v1", "--untracked-files=all", "--ignored=matching"])?
  if !status.is_empty() {
    refuse(f"fixture working tree changed:\n{status.trim()}")?
  }
  let remotes = git(workspace, ["remote", "-v"])?
  if !remotes.is_empty() {
    refuse(f"fixture has unexpected remotes:\n{remotes.trim()}")?
  }
  Ok()
}
