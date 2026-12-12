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

    def test_empty_stdin_names_the_missing_ticket_and_points_at_help(self):
        for command in (('add', '--json', '-'), ('edit', 'ABC-1', '--json', '-')):
            for stdin in ('', ' \n'):
                result = subprocess.run([sys.executable, str(CLI), *command], cwd=self.root, env=self.env, input=stdin, text=True, capture_output=True)
                self.assertEqual(result.returncode, 1)
                self.assertIn('no JSON on stdin', result.stderr)
                self.assertIn(f'todo {command[0]} --help', result.stderr)
                self.assertNotIn('Expecting value', result.stderr)
        self.assertEqual(self.path.read_text(), 'Prefix: ABC\nNext: 1\n\nIntroduction stays.\n\n')

    def test_invalid_input_names_the_field_and_allowed_values(self):
        cases = [
            ({**ITEM, 'effort': 'XL'}, ['effort', "'XL'", 'S, M, L']),
            ({**ITEM, 'priority': 'P0'}, ['priority', "'P0'", 'P1, P2, P3, P4']),
            ({**ITEM, 'owner': 'me'}, ['unknown field', 'owner']),
            ({k: v for k, v in ITEM.items() if k != 'area'}, ['missing field', 'area']),
        ]
        for data, expected in cases:
            stderr = self.cli('add', '--json', '-', data=data, ok=False).stderr
            for text in expected:
                self.assertIn(text, stderr)
        self.assertEqual(self.path.read_text(), 'Prefix: ABC\nNext: 1\n\nIntroduction stays.\n\n')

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

    def blocked_backlog(self, *titles):
        for title in titles:
            self.cli('add', '--json', '-', data={**ITEM, 'title': title})

    def test_blocked_by_field_round_trips_and_rejects_malformed_blockers(self):
        self.blocked_backlog('One', 'Two')
        record = json.loads(self.cli('block', 'ABC-2', 'ABC-1').stdout)
        self.assertEqual(record['blocked_by'], ['ABC-1'])
        self.cli('block', 'ABC-2', 'owner: approve the storage budget')
        text = self.path.read_text()
        self.assertIn('- **Effort:** S\n- **Blocked by:** ABC-1, owner: approve the storage budget\n', text)
        self.assertEqual(json.loads(self.cli('show', 'ABC-2').stdout)['blocked_by'], ['ABC-1', 'owner: approve the storage budget'])
        self.cli('fmt')
        self.assertEqual(self.path.read_text(), text)
        self.cli('edit', 'ABC-2', '--json', '-', data={'title': 'Renamed'})
        self.assertIn('- **Blocked by:** ABC-1, owner: approve the storage budget\n', self.path.read_text())
        before = self.path.read_text()
        self.assertIn('todo block', self.cli('edit', 'ABC-2', '--json', '-', data={'blocked_by': ['ABC-1']}, ok=False).stderr)
        self.assertEqual(self.path.read_text(), before)
        line = '- **Blocked by:** ABC-1, owner: approve the storage budget\n'
        for value in ('ABC-1, ABC-1', 'ABC-1,owner: x', 'later', 'owner: a, b', 'owner:x', 'ABC-1 ', '../x:ABC-1', 'o/..#3'):
            self.path.write_text(before.replace(line, f'- **Blocked by:** {value}\n'))
            result = self.cli('check', '--json', ok=False)
            self.assertIn('ABC-2: Blocked by:', json.loads(result.stdout)['errors'][0], value)
            self.cli('list', ok=False)
            self.assertEqual(json.loads(self.cli('show', 'ABC-1').stdout)['id'], 'ABC-1')

    def test_block_refuses_cycles_and_closed_or_unknown_tickets_without_writing(self):
        self.blocked_backlog('One', 'Two', 'Three', 'Gone')
        self.cli('close', 'ABC-4')
        self.cli('block', 'ABC-2', 'ABC-1')
        self.cli('block', 'ABC-3', 'ABC-2')
        before = self.path.read_bytes()
        refusals = {
            ('ABC-1', 'ABC-3'): 'ABC-1: blocker ABC-3 would form the cycle ABC-1 -> ABC-3 -> ABC-2 -> ABC-1',
            ('ABC-1', 'ABC-1'): 'ABC-1: blocker ABC-1 would form the cycle ABC-1 -> ABC-1',
            ('ABC-1', 'ABC-4'): 'ABC-1: blocker ABC-4 is closed',
            ('ABC-1', 'ABC-9'): 'ABC-1: blocker ABC-9 does not exist',
            ('ABC-1', 'CHB-38'): "ABC-1: blocker CHB-38 does not exist in this backlog; name another repository's ticket as OWNER/REPO:ID",
            ('ABC-9', 'ABC-1'): 'ABC-9: ticket not found',
        }
        for (ticket, blocker), message in refusals.items():
            self.assertEqual(self.cli('block', ticket, blocker, ok=False).stderr, f'todo: {message}\n')
        self.assertIn('invalid blocker', self.cli('block', 'ABC-1', 'soon', ok=False).stderr)
        self.assertEqual(self.cli('unblock', 'ABC-3', 'ABC-1', ok=False).stderr, 'todo: ABC-3: not blocked by ABC-1\n')
        self.assertEqual(self.path.read_bytes(), before)
        self.assertEqual(json.loads(self.cli('block', 'ABC-3', 'ABC-2').stdout)['blocked_by'], ['ABC-2'])
        self.assertEqual(self.path.read_bytes(), before)
        self.assertNotIn('blocked_by', json.loads(self.cli('unblock', 'ABC-3', 'ABC-2').stdout))
        self.cli('block', 'ABC-1', 'ABC-3')
        self.cli('check')

    def test_check_reports_hand_edited_cycles_and_stale_blockers(self):
        self.blocked_backlog('One', 'Two', 'Three')
        text = self.path.read_text().replace('Next: 4', 'Next: 8')
        for ticket, blockers in (('ABC-1', 'ABC-2'), ('ABC-2', 'ABC-1'), ('ABC-3', 'ABC-7, ABC-9, ABC-2')):
            start = text.index(f'### {ticket} ')
            end = text.index('- **Effort:** S\n', start) + len('- **Effort:** S\n')
            text = text[:end] + f'- **Blocked by:** {blockers}\n' + text[end:]
        self.path.write_text(text)
        errors = ['ABC-3: blocker ABC-7 is closed', 'ABC-3: blocker ABC-9 does not exist', 'ABC-1: blocking cycle ABC-1 -> ABC-2 -> ABC-1']
        self.assertEqual(json.loads(self.cli('check', '--json', ok=False).stdout), {'ok': False, 'errors': errors})
        self.assertEqual(self.cli('check', ok=False).stderr, ''.join(f'todo: {error}\n' for error in errors))
        self.cli('fmt', '--check')
        self.assertEqual(self.cli('tree').stdout, 'ABC-3 · P2 · Three\n  ABC-7 (closed)\n  ABC-9 (unknown)\n  ABC-2 · P2 · Two\n    ABC-1 · P2 · One\n      ABC-2 · P2 · Two (cycle)\n')
        self.assertEqual(json.loads(self.cli('ready').stdout)['tickets'], [])

    def test_ready_tree_and_close_follow_the_blocking_graph(self):
        self.blocked_backlog('One', 'Two', 'Three', 'Four', 'Five')
        self.assertEqual(self.cli('tree').stdout, '')
        self.assertEqual(json.loads(self.cli('tree', '--json').stdout), {'roots': []})
        self.assertEqual(self.cli('ready').stdout, self.cli('list').stdout)
        for ticket, blocker in (('ABC-2', 'ABC-1'), ('ABC-3', 'ABC-2'), ('ABC-3', 'owner: approve the budget'), ('ABC-4', 'ABC-2')):
            self.cli('block', ticket, blocker)
        self.assertEqual([r['id'] for r in json.loads(self.cli('ready', '--json').stdout)['tickets']], ['ABC-1', 'ABC-5'])
        self.assertEqual(self.cli('tree').stdout, 'ABC-3 · P2 · Three\n  ABC-2 · P2 · Two\n    ABC-1 · P2 · One\n  owner: approve the budget\nABC-4 · P2 · Four\n  ABC-2 · P2 · Two (see above)\n')
        self.assertEqual(self.cli('tree', 'ABC-2').stdout, 'ABC-2 · P2 · Two\n  ABC-1 · P2 · One\n')
        self.assertEqual(self.cli('tree', 'ABC-5').stdout, 'ABC-5 · P2 · Five\n')
        self.assertEqual(self.cli('tree', 'ABC-9', ok=False).stderr, 'todo: ABC-9: ticket not found\n')
        roots = json.loads(self.cli('tree', 'ABC-3', '--json').stdout)['roots']
        self.assertEqual(roots, [{'ref': 'ABC-3', 'kind': 'ticket', 'status': 'open', 'priority': 'P2', 'title': 'Three', 'blocked_by': [
            {'ref': 'ABC-2', 'kind': 'ticket', 'status': 'open', 'priority': 'P2', 'title': 'Two', 'blocked_by': [
                {'ref': 'ABC-1', 'kind': 'ticket', 'status': 'open', 'priority': 'P2', 'title': 'One'}]},
            {'ref': 'owner: approve the budget', 'kind': 'owner', 'status': 'open'}]}])
        self.assertEqual(json.loads(self.cli('close', 'ABC-1').stdout), {'closed': 'ABC-1', 'unblocked': ['ABC-2']})
        self.assertNotIn('- **Blocked by:** ABC-1', self.path.read_text())
        self.assertEqual([r['id'] for r in json.loads(self.cli('ready').stdout)['tickets']], ['ABC-2', 'ABC-5'])
        self.assertEqual(json.loads(self.cli('close', 'ABC-2').stdout), {'closed': 'ABC-2', 'unblocked': ['ABC-4']})
        self.assertIn('- **Blocked by:** owner: approve the budget\n', self.path.read_text())
        self.assertEqual(self.cli('close', 'ABC-5').stdout, '')
        self.cli('check')
        self.assertNotIn('\n\n\n', self.path.read_text())

    def checkout(self, relative, origin, text):
        directory = self.root / 'repos' / relative
        directory.mkdir(parents=True)
        subprocess.run(['git', 'init', '-q', str(directory)], check=True, capture_output=True)
        subprocess.run(['git', '-C', str(directory), 'remote', 'add', 'origin', origin], check=True, capture_output=True)
        (directory / 'TODO.md').write_text(text)
        return directory / 'TODO.md'

    def test_cross_repository_blockers_resolve_through_local_checkouts(self):
        remote_ticket = ''.join(f'- **{label}:** {ITEM[key]}\n' for label, key in
                                [('Area', 'area'), ('Where', 'where'), ('Problem', 'problem'),
                                 ('Recommendation', 'recommendation'), ('Fix with', 'fix_with'), ('Effort', 'effort')])
        remote = self.checkout('laputa-systems/xsh', 'git@github.com:laputa-systems/xsh.git',
                               'Prefix: XSH\nNext: 12\n\n### XSH-10 · P2 · Remote work\n\n' + remote_ticket +
                               '- **Blocked by:** XSH-11, hardware: an arm64 runner\n\n### XSH-11 · P3 · Remote base\n\n' + remote_ticket)
        self.checkout('tools', 'https://github.com/joshuarli/tools', 'Prefix: TLS\nNext: 2\n\n### TLS-1 · P2 · Personal\n\n' + remote_ticket)
        self.checkout('decoy', 'git@github.com:someone/decoy.git', 'Prefix: DCY\nNext: 2\n\n### DCY-1 · P2 · Decoy\n\n' + remote_ticket)
        original = remote.read_bytes()
        self.blocked_backlog('Local')
        for blocker in ('laputa-systems/xsh:XSH-10', 'joshuarli/tools:TLS-1', 'other/decoy:DCY-1', 'laputa-systems/absent:ABS-1', 'xsh#66', 'laputa-systems/stuff#12'):
            self.cli('block', 'ABC-1', blocker)
        for blocker, problem in (('laputa-systems/xsh:XSH-3', 'is closed'), ('laputa-systems/xsh:XSH-12', 'does not exist')):
            self.assertEqual(self.cli('block', 'ABC-1', blocker, ok=False).stderr, f'todo: ABC-1: blocker {blocker} {problem} in {remote.resolve()}\n')
        self.assertEqual(self.cli('tree').stdout, '\n'.join([
            'ABC-1 · P2 · Local',
            '  laputa-systems/xsh:XSH-10 · P2 · Remote work',
            '    laputa-systems/xsh:XSH-11 · P3 · Remote base',
            '    hardware: an arm64 runner',
            '  joshuarli/tools:TLS-1 · P2 · Personal',
            '  other/decoy:DCY-1 (unresolved)',
            '  laputa-systems/absent:ABS-1 (unresolved)',
            '  xsh#66 (unresolved)',
            '  laputa-systems/stuff#12 (unresolved)', '']))
        self.assertEqual(json.loads(self.cli('ready').stdout)['tickets'], [])
        self.cli('check')
        remote.write_text(original.decode().replace('### XSH-10 · P2 · Remote work', '### XSH-12 · P2 · Remote work').replace('Next: 12', 'Next: 13'))
        self.assertEqual(json.loads(self.cli('check', '--json', ok=False).stdout)['errors'],
                         [f'ABC-1: blocker laputa-systems/xsh:XSH-10 is closed in {remote.resolve()}'])
        self.env['REPOMOD_ROOT'] = 'relative'
        self.assertIn('REPOMOD_ROOT must be an absolute directory', self.cli('check', ok=False).stderr)
        self.cli('list')

    def test_cycles_through_another_repository_are_refused_and_reported(self):
        fields = ''.join(f'- **{label}:** {ITEM[key]}\n' for label, key in
                         [('Area', 'area'), ('Where', 'where'), ('Problem', 'problem'),
                          ('Recommendation', 'recommendation'), ('Fix with', 'fix_with'), ('Effort', 'effort')])
        self.checkout('laputa-systems/xsh', 'git@github.com:laputa-systems/xsh.git',
                      'Prefix: XSH\nNext: 2\n\n### XSH-1 · P2 · Remote\n\n' + fields + '- **Blocked by:** laputa-systems/stuff:STUF-1\n')
        local = self.checkout('laputa-systems/stuff', 'git@github.com:laputa-systems/stuff.git',
                              'Prefix: STUF\nNext: 2\n\n### STUF-1 · P2 · Local\n\n' + fields)
        before = local.read_bytes()

        def run(*args):
            return subprocess.run([sys.executable, str(CLI), *args], cwd=local.parent, env=self.env, text=True, capture_output=True)
        cycle = 'STUF-1 -> laputa-systems/xsh:XSH-1 -> STUF-1'
        self.assertEqual(run('block', 'STUF-1', 'laputa-systems/xsh:XSH-1').stderr, f'todo: STUF-1: blocker laputa-systems/xsh:XSH-1 would form the cycle {cycle}\n')
        self.assertEqual(local.read_bytes(), before)
        local.write_text(before.decode() + '- **Blocked by:** laputa-systems/xsh:XSH-1\n')
        self.assertEqual(json.loads(run('check', '--json').stdout)['errors'], [f'STUF-1: blocking cycle {cycle}'])
        self.assertEqual(run('tree').stdout, 'STUF-1 · P2 · Local\n  laputa-systems/xsh:XSH-1 · P2 · Remote\n    STUF-1 · P2 · Local (cycle)\n')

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
            parsed = [case for case in cases if case['argv'] == ['list', '--json']][0]
            with self.subTest(fixture=name, argv=['ready']), tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as directory:
                (Path(directory) / 'TODO.md').write_bytes(text)
                env = os.environ | {'HOME': str(Path(directory) / 'home'), 'REPOMOD_ROOT': str(Path(directory) / 'repos')}
                for argv, output in ((['ready'], parsed['stdout']), (['tree'], '' if parsed['exit'] == 0 else None)):
                    result = subprocess.run([sys.executable, '-I', str(CLI), *argv], cwd=directory, env=env, text=True, capture_output=True)
                    self.assertEqual((result.returncode, result.stdout if output is not None else None), (parsed['exit'], output))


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
