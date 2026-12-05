import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from tools.todo.src import todo as todo_module

CLI = Path(__file__).resolve().parents[1] / 'src' / 'todo.py'
ITEM = {'priority': 'P2', 'title': 'A problem', 'area': 'Delegation', 'where': '`a:1`', 'problem': 'Broken', 'recommendation': 'Fix it', 'fix_with': 'none', 'effort': 'S'}
COMPAT_TICKET = {'priority': 'P2', 'title': 'Compatibility ticket', 'area': 'Compatibility', 'where': '`a:1`', 'problem': 'Broken', 'recommendation': 'Fix it', 'fix_with': 'none', 'effort': 'S'}


class TodoTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR'))
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.path = self.root / 'TODO.md'
        self.path.write_text('Prefix: ABC\nNext: 1\n\nIntroduction stays.\n\n')
        self.env = os.environ | {'HOME': str(self.root / 'home'), 'REPOMOD_ROOT': str(self.root / 'repos')}

    def cli(self, *args, data=None, ok=True):
        result = subprocess.run([sys.executable, str(CLI), *args], cwd=self.root, env=self.env, input=json.dumps(data) if data is not None else None, text=True, capture_output=True)
        self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
        return result

    def test_lifecycle_and_unrelated_text(self):
        first = json.loads(self.cli('add', '--json', '-', data=ITEM).stdout)
        self.assertEqual(first['id'], 'ABC-1')
        self.path.write_text(self.path.read_text() + '\nA closing note.\n')
        self.cli('add', '--json', '-', data={**ITEM, 'priority': 'P1', 'title': 'Urgent'})
        listing = json.loads(self.cli('list', '--priority', 'P1', '--json').stdout)
        self.assertEqual([r['id'] for r in listing['tickets']], ['ABC-2'])
        self.assertNotIn('problem', listing['tickets'][0])
        self.assertEqual(json.loads(self.cli('show', 'ABC-1', '--json').stdout)['problem'], 'Broken')
        self.cli('edit', 'ABC-1', '--json', '-', data={'problem': 'Still broken', 'design': '[RFC](docs/rfc/a.md)'})
        self.cli('edit', 'ABC-1', '--json', '-', data={'design': None})
        self.cli('close', 'ABC-1')
        self.assertIn('A closing note.', self.path.read_text())
        self.assertIn('Introduction stays.', self.path.read_text())
        self.assertEqual(json.loads(self.cli('add', '--json', '-', data=ITEM).stdout)['id'], 'ABC-3')
        self.cli('check')
        self.cli('fmt', '--check')

    def test_validation_and_round_trip(self):
        self.cli('add', '--json', '-', data=ITEM)
        original = self.path.read_text()
        self.cli('fmt')
        self.assertEqual(self.path.read_text(), original)
        self.path.write_text(original.replace('Next: 2', 'Next: 1'))
        result = self.cli('check', '--json', ok=False)
        self.assertFalse(json.loads(result.stdout)['ok'])
        self.cli('add', '--json', '-', data=ITEM, ok=False)
        self.assertEqual(self.path.read_text(), original.replace('Next: 2', 'Next: 1'))
        self.path.write_text(original + original[original.index('### '):])
        self.cli('check', ok=False)

    def test_order_check_and_sort_preserve_ticket_text(self):
        self.cli('add', '--json', '-', data=ITEM)
        self.cli('add', '--json', '-', data={**ITEM, 'priority': 'P1'})
        text = self.path.read_text()
        first = text.index('### ABC-2')
        second = text.index('### ABC-1')
        self.path.write_text(text[:first] + text[second:] + text[first:second])
        self.cli('fmt', '--check', ok=False)
        self.cli('check', '--json', ok=False)
        self.cli('fmt')
        self.cli('check')
        self.assertEqual(self.path.read_text().count('**Problem:** Broken'), 2)

    def test_repeated_mutations_do_not_accumulate_blank_lines(self):
        for index in range(3):
            self.cli('add', '--json', '-', data={**ITEM, 'title': f'T{index}'})
        self.cli('close', 'ABC-1')
        self.cli('add', '--json', '-', data=ITEM)
        self.cli('close', 'ABC-2')
        text = self.path.read_text()
        self.assertNotIn('\n\n\n', text)
        self.cli('check')

    def test_fmt_collapses_excess_blank_lines(self):
        self.cli('add', '--json', '-', data=ITEM)
        self.cli('add', '--json', '-', data={**ITEM, 'priority': 'P1'})
        original = self.path.read_text()
        self.path.write_text(original.replace('Next: 3\n', 'Next: 3\n\n\n\n'))
        self.cli('fmt')
        self.assertNotIn('\n\n\n', self.path.read_text())
        self.assertIn('Introduction stays.', self.path.read_text())
        self.cli('check')

    def test_file_selects_a_separate_backlog_with_its_own_ids(self):
        other = self.root / 'TODO-DESLOP.md'
        other.write_text('Prefix: DSLP\nNext: 1\n\n')
        nested = self.root / 'sub'
        nested.mkdir()
        self.cli('add', '--json', '-', data=ITEM)
        added = subprocess.run([sys.executable, str(CLI), '--file', 'TODO-DESLOP.md', 'add', '--json', '-'], cwd=nested, input=json.dumps({**ITEM, 'priority': 'P1'}), text=True, capture_output=True)
        self.assertEqual(added.returncode, 0, added.stderr)
        self.assertEqual(json.loads(added.stdout)['id'], 'DSLP-1')
        self.assertEqual([r['id'] for r in json.loads(self.cli('--file', 'TODO-DESLOP.md', 'list', '--json').stdout)['tickets']], ['DSLP-1'])
        self.assertEqual([r['id'] for r in json.loads(self.cli('list', '--json').stdout)['tickets']], ['ABC-1'])
        self.assertIn('Next: 2', other.read_text())
        self.assertNotIn('DSLP', self.path.read_text())
        self.cli('--file', 'TODO-DESLOP.md', 'check')
        self.cli('--file', 'TODO-DESLOP.md', 'close', 'DSLP-1')
        self.assertNotIn('### DSLP-1', other.read_text())
        before = other.read_text()
        for name in ('sub/TODO-DESLOP.md', '../TODO-DESLOP.md', 'MISSING.md'):
            self.cli('--file', name, 'add', '--json', '-', data=ITEM, ok=False)
        self.assertEqual(other.read_text(), before)

    def test_concurrent_allocations(self):
        processes = [subprocess.Popen([sys.executable, str(CLI), 'add', '--json', '-'], cwd=self.root, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) for _ in range(8)]
        for process in processes:
            out, err = process.communicate(json.dumps(ITEM))
            self.assertEqual(process.returncode, 0, out + err)
        data = json.loads(self.cli('list', '--json').stdout)
        self.assertEqual(data['next'], 9)
        self.assertEqual(len({r['id'] for r in data['tickets']}), 8)

    def remote_backlog(self, relative, prefix='CHB', name='TODO.md'):
        path = self.root / 'repos' / relative / name
        path.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(['git', 'init', '-q', str(path.parent)], check=True, capture_output=True)
        path.write_text(f'Prefix: {prefix}\nNext: 11\n\n' +
                        f'### {prefix}-10 · P2 · Cross repository\n\n' +
                        ''.join(f'- **{label}:** {ITEM[key]}\n' for label, key in
                                [('Area', 'area'), ('Where', 'where'), ('Problem', 'problem'),
                                 ('Recommendation', 'recommendation'), ('Fix with', 'fix_with'), ('Effort', 'effort')]))
        return path

    def test_show_finds_cross_repo_ticket_with_and_without_a_local_backlog(self):
        remote = self.remote_backlog('org/chromium-build')
        original = remote.read_bytes()
        shown = json.loads(self.cli('show', 'CHB-10').stdout)
        self.assertEqual(shown['title'], 'Cross repository')
        self.assertEqual(next(iter(shown)), 'repository_root')
        self.assertEqual(shown['repository_root'], str(remote.parent.resolve()))
        self.path.unlink()
        self.assertEqual(json.loads(self.cli('show', 'CHB-10', '--json').stdout), shown)
        self.assertEqual(remote.read_bytes(), original)
        self.assertFalse((remote.parent / '.todo.lock').exists())

    def test_show_reports_the_git_root_for_a_nested_selected_backlog(self):
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True, capture_output=True)
        self.cli('add', '--json', '-', data=ITEM)
        nested = self.root / 'docs'
        nested.mkdir()
        selected = nested / 'TODO-OTHER.md'
        selected.write_bytes(self.path.read_bytes())
        result = subprocess.run([sys.executable, str(CLI), '--file', selected.name, 'show', 'ABC-1', '--json'],
                                cwd=nested, env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        shown = json.loads(result.stdout)
        self.assertEqual(shown['repository_root'], str(self.root.resolve()))
        self.assertEqual(shown['where'], ITEM['where'])

    def test_show_uses_the_backlog_directory_outside_git(self):
        self.cli('add', '--json', '-', data=ITEM)
        self.env['GIT_CEILING_DIRECTORIES'] = str(self.root.parent.resolve())
        shown = json.loads(self.cli('show', 'ABC-1').stdout)
        self.assertEqual(shown['repository_root'], str(self.root.resolve()))

    def test_show_ignores_unrelated_malformed_tickets_but_validates_the_requested_one(self):
        remote = self.remote_backlog('org/chromium-build')
        remote.write_text(remote.read_text().replace('### CHB-10', '### CHB-9 · P2 · Invalid\n\n- **Status:** legacy\n\n### CHB-10'))
        self.assertEqual(json.loads(self.cli('show', 'CHB-10').stdout)['id'], 'CHB-10')
        result = self.cli('show', 'CHB-9', ok=False)
        self.assertIn('CHB-9', result.stderr)
        self.assertIn('unknown field "Status"', result.stderr)

    def test_check_names_the_line_and_field_that_break_a_ticket(self):
        self.cli('add', '--json', '-', data=ITEM)
        original = self.path.read_text()
        lines = original.split('\n')
        effort = lines.index('- **Effort:** S') + 1
        cases = [
            (original.replace('- **Effort:** S\n', '- **Effort:** S\n- **Acceptance:** passes\n'),
             f'ABC-1: line {effort + 1}: unknown field "Acceptance"'),
            (original.replace('- **Fix with:** none\n- **Effort:** S\n', '- **Fix with:** none - **Effort:** S\n'),
             f'ABC-1: line {effort - 1}: field "Effort" must start its own line'),
        ]
        for text, message in cases:
            self.path.write_text(text)
            self.assertIn(message, json.loads(self.cli('check', '--json', ok=False).stdout)['errors'][0])
            self.assertIn(message, self.cli('show', 'ABC-1', ok=False).stderr)

    def test_show_rejects_ambiguous_global_ids_and_skips_worktrees(self):
        first = self.remote_backlog('one')
        second = self.remote_backlog('two')
        result = self.cli('show', 'CHB-10', ok=False)
        self.assertIn('ambiguous', result.stderr)
        self.assertIn(str(first), result.stderr)
        self.assertIn(str(second), result.stderr)
        second.unlink()
        self.remote_backlog('.work/wt/old')
        (self.root / 'repos' / 'alias').symlink_to(first.parent, target_is_directory=True)
        self.assertEqual(json.loads(self.cli('show', 'CHB-10').stdout)['id'], 'CHB-10')

    def test_show_prefers_the_current_backlog_and_honors_explicit_file(self):
        duplicate = self.remote_backlog('other', prefix='ABC')
        duplicate.write_text(duplicate.read_text().replace('ABC-10', 'ABC-1'))
        self.cli('add', '--json', '-', data=ITEM)
        self.assertEqual(json.loads(self.cli('show', 'ABC-1').stdout)['title'], ITEM['title'])
        self.remote_backlog('org/chromium-build')
        result = self.cli('--file', 'TODO.md', 'show', 'CHB-10', ok=False)
        self.assertIn('ticket not found', result.stderr)
        self.remote_backlog('org/alternate', prefix='DSLP', name='TODO-DESLOP.md')
        self.assertEqual(json.loads(self.cli('show', 'DSLP-10').stdout)['id'], 'DSLP-10')

    def test_show_validates_ids_and_keeps_mutations_local(self):
        remote = self.remote_backlog('other')
        before = remote.read_bytes()
        for identifier in ('../CHB-10', 'CHB-0', 'CHB-10/other'):
            self.assertIn('invalid ticket ID', self.cli('show', identifier, ok=False).stderr)
        self.cli('close', 'CHB-10', ok=False)
        self.cli('edit', 'CHB-10', '--json', '-', data={'title': 'Changed'}, ok=False)
        self.assertEqual(remote.read_bytes(), before)


class CompatibilityTests(unittest.TestCase):
    def test_real_backlogs_match_the_tool_before_blocked_by(self):
        fixtures = Path(__file__).resolve().parent / 'fixtures' / 'backlogs'
        expected = json.loads((fixtures / 'expected.json').read_text(encoding='utf-8'))
        for name, cases in expected.items():
            text = (fixtures / name).read_bytes()
            for case in cases:
                with self.subTest(fixture=name, argv=case['argv']), tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as directory:
                    root = Path(directory).resolve()
                    (root / 'TODO.md').write_bytes(text)
                    data = {'add': COMPAT_TICKET, 'edit': {'title': 'Changed title'}}.get(case['argv'][0])
                    env = os.environ | {'HOME': str(root / 'home'), 'REPOMOD_ROOT': str(root / 'repos'), 'GIT_CEILING_DIRECTORIES': str(root.parent)}
                    result = subprocess.run([sys.executable, '-I', str(CLI), *case['argv']], cwd=root, env=env, text=True, capture_output=True,
                                            input=json.dumps(data) if data is not None else None)
                    actual = {'argv': case['argv'], 'exit': result.returncode, 'stdout': result.stdout.replace(str(root), '<root>'),
                              'stderr': result.stderr.replace(str(root), '<root>')}
                    if 'file_sha256' in case:
                        actual['file_sha256'] = hashlib.sha256((root / 'TODO.md').read_bytes()).hexdigest()
                    self.assertEqual(actual, case)


class HelpTests(unittest.TestCase):
    def setUp(self):
        sys.path.insert(0, str(CLI.parent))
        self.addCleanup(sys.path.remove, str(CLI.parent))
        if TYPE_CHECKING:
            self.todo = todo_module
        else:
            import todo
            self.todo = todo

    def test_bare_invocation_prints_the_full_reference(self):
        bare = subprocess.run([sys.executable, str(CLI)], capture_output=True, text=True)
        flag = subprocess.run([sys.executable, str(CLI), '-h'], capture_output=True, text=True)
        self.assertEqual((bare.returncode, bare.stderr), (0, ''))
        self.assertEqual(bare.stdout, flag.stdout)
        positions = [bare.stdout.index(f'\n  todo {name}') for name, *_ in self.todo.COMMANDS]
        self.assertEqual(positions, sorted(positions))
        for _, description, arguments, examples in self.todo.COMMANDS:
            self.assertIn(description, bare.stdout)
            for _, options in arguments:
                self.assertIn(options['help'], bare.stdout)
            for example in examples:
                self.assertIn(f'  {example}', bare.stdout.split('\nExamples:\n', 1)[1].splitlines())

    def test_every_example_parses(self):
        import shlex
        for name, _, _, examples in self.todo.COMMANDS:
            self.assertTrue(examples, name)
            for example in examples:
                words = shlex.split(example)
                words = words[:words.index('<')] if '<' in words else words
                self.assertEqual(words[0], 'todo')
                self.assertEqual(self.todo.build_parser().parse_args(words[1:]).command, name, example)

    def test_usage_error_points_to_the_reference(self):
        result = subprocess.run([sys.executable, str(CLI), 'bogus'], capture_output=True, text=True)
        self.assertEqual((result.returncode, result.stdout), (2, ''))
        self.assertIn('Run `todo -h` for the full reference.', result.stderr)


class OwnedHelpTests(unittest.TestCase):
    def test_primary_help_footer(self):
        import subprocess
        from pathlib import Path
        root = Path(__file__).resolve().parents[3]
        result = subprocess.run([str(root / "dotfiles/base/.local/bin/todo"), "--help"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(result.stdout.rstrip().endswith("Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"), result.stdout)


if __name__ == '__main__':
    unittest.main()
