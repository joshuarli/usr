#!/usr/bin/env python3
import argparse
import fcntl
import json
import os
import re
import subprocess
import sys
import tempfile
from contextlib import contextmanager
from functools import partial
from pathlib import Path
from typing import Literal, NamedTuple, Optional, TypedDict

TICKET_ID = r'[A-Z]{3,4}-[1-9][0-9]*'
HEADER = re.compile(r'\APrefix: ([A-Z]{3,4})\nNext: ([1-9][0-9]*)\n')
TICKET = re.compile(rf'^### ({TICKET_ID}) · (P[1-4]) · (.+)\n', re.M)
NAMES = {'Area': 'area', 'Where': 'where', 'Problem': 'problem', 'Recommendation': 'recommendation', 'Fix with': 'fix_with', 'Effort': 'effort', 'Design': 'design', 'Blocked by': 'blocked_by'}
REQUIRED = set(NAMES.values()) - {'design', 'blocked_by'}
PRIORITIES = ('P1', 'P2', 'P3', 'P4')
EFFORTS = ('S', 'M', 'L')
FIELD = re.compile(r'^- \*\*(' + '|'.join(NAMES) + r'):\*\* (.+)\n', re.M)
BLANK_RUN = re.compile(r'\n[ \t]*(?:\n[ \t]*)+')
Kind = Literal['ticket', 'issue', 'owner', 'hardware', 'external']
Status = Literal['open', 'closed', 'unknown', 'unresolved']
CONDITION_KINDS: tuple[Kind, ...] = ('owner', 'hardware', 'external')
NAME = r'([A-Za-z0-9_.-]+)'
LOCAL_TICKET = re.compile(TICKET_ID)
REMOTE_TICKET = re.compile(rf'{NAME}/{NAME}:({TICKET_ID})')
ISSUE = re.compile(rf'(?:{NAME}/)?{NAME}#([1-9][0-9]*)')
CONDITION = re.compile('(' + '|'.join(CONDITION_KINDS) + r'): ([^\s,](?:[^,]*[^\s,])?)')


def locate(name):
    if not name or Path(name).name != name or name in ('.', '..'):
        raise ValueError(f'{name}: --file takes a file name, not a path')
    for directory in (Path.cwd(), *Path.cwd().parents):
        path = directory / name
        if path.is_file():
            return path
    raise ValueError(f'{name} not found in this directory or its parents')


def show_record(path, identifier):
    return record_in(path, path.read_text(encoding='utf-8'), identifier)


def record_in(path, text, identifier):
    matches = [match for match in TICKET.finditer(text) if match.group(1) == identifier]
    if not matches:
        return None
    if len(matches) > 1:
        raise ValueError(f'{path}: {identifier}: duplicate ID')
    header = HEADER.match(text)
    if header is None:
        raise ValueError(f'{path}: expected Prefix and Next header')
    start = matches[0].start()
    following = re.search(r'^### ', text[matches[0].end():], re.M)
    end = matches[0].end() + following.start() if following else len(text)
    try:
        prefix = header.group() + '\n'
        _, _, _, records = parse(prefix + text[start:end], text.count('\n', 0, start) - prefix.count('\n'))
    except ValueError as error:
        raise ValueError(f'{path}: {error}') from error
    return {key: value for key, value in records[0].items() if not key.startswith('_')}


def workspace_root():
    root = Path(os.environ.get('REPOMOD_ROOT', str(Path.home() / 'repos'))).expanduser()
    if not root.is_absolute():
        raise ValueError('REPOMOD_ROOT must be an absolute directory')
    return root


def workspace_backlogs():
    root = workspace_root()
    repositories = {Path(__file__).resolve().parents[3]}
    pending = [root] if root.exists() else []
    visited = set()
    while pending:
        directory = pending.pop().resolve()
        if directory in visited:
            continue
        visited.add(directory)
        if (directory / '.git').exists():
            repositories.add(directory)
            continue
        for child in sorted(directory.iterdir()):
            if child.name.startswith('.') or not child.is_dir():
                continue
            if not child.is_symlink() or (child / '.git').exists():
                pending.append(child)
    return sorted({path.resolve() for repo in repositories for path in repo.glob('TODO*.md') if path.is_file()})


def show_ticket(identifier, filename):
    if LOCAL_TICKET.fullmatch(identifier) is None:
        raise ValueError(f'{identifier}: invalid ticket ID')
    if filename is not None:
        path = locate(filename)
        record = show_record(path, identifier)
    else:
        path = next((directory / 'TODO.md' for directory in (Path.cwd(), *Path.cwd().parents)
                     if (directory / 'TODO.md').is_file()), None)
        record = show_record(path, identifier) if path is not None else None
        if record is None:
            matches = [(path, found) for path in workspace_backlogs()
                       if (found := show_record(path, identifier)) is not None]
            if len(matches) > 1:
                raise ValueError(f'{identifier}: ambiguous ticket ID: ' + ', '.join(str(path) for path, _ in matches))
            path, record = matches[0] if matches else (None, None)
    if record is None or path is None:
        raise ValueError(f'{identifier}: ticket not found')
    result = subprocess.run(['git', '-C', str(path.parent), 'rev-parse', '--show-toplevel'],
                            capture_output=True, text=True)
    root = Path(result.stdout.strip()).resolve() if result.returncode == 0 else path.parent.resolve()
    print(json.dumps({'repository_root': str(root), **record}, indent=2))


FIELD_START = re.compile(r'- \*\*([^*]+?):\*\*')


def field_block_error(text, start, end):
    line = text.count('\n', 0, start) + 1
    lines = text[start:end].split('\n')
    if lines[0] != '':
        return f'line {line}: expected a blank line after the heading'
    index = 1
    while index < len(lines) and lines[index].startswith('- **'):
        current = lines[index]
        label = FIELD_START.match(current)
        if label is None or label.group(1) not in NAMES:
            name = label.group(1) if label else current[:40]
            return f'line {line + index}: unknown field "{name}"'
        if not FIELD.fullmatch(current + '\n'):
            return f'line {line + index}: expected "- **{label.group(1)}:** value"'
        index += 1
    present = {found.group(1) for current in lines[1:index] if (found := FIELD_START.match(current))}
    missing = {label for label, name in NAMES.items() if name in REQUIRED} - present
    for offset, current in enumerate(lines[1:index], 1):
        embedded = [found.group(1) for found in FIELD_START.finditer(current, 1) if found.group(1) in missing]
        if embedded:
            return f'line {line + offset}: field "{embedded[0]}" must start its own line'
    for offset, current in enumerate(lines[index:], index):
        if found := FIELD.fullmatch(current + '\n'):
            return f'line {line + offset}: field "{found.group(1)}" outside the field block'
    return None


def parse(text, line_offset=0):
    header = HEADER.match(text)
    if not header:
        raise ValueError('expected Prefix and Next header')
    prefix, next_number = header.group(1), int(header.group(2))
    matches = list(TICKET.finditer(text))
    records = []
    seen = set()
    for index, match in enumerate(matches):
        end = matches[index + 1].start() if index + 1 < len(matches) else len(text)
        body = text[match.end():end]
        fields = list(FIELD.finditer(body))
        values = {}
        for field in fields:
            key = NAMES[field.group(1)]
            if key in values:
                raise ValueError(f'{match.group(1)}: duplicate {key}')
            values[key] = field.group(2)
        identifier, priority, title = match.groups()
        error = field_block_error(text, match.end(), end)
        if error is not None:
            line, _, detail = error.partition(': ')
            raise ValueError(f'{identifier}: line {int(line.split()[1]) + line_offset}: {detail}')
        if identifier in seen or not identifier.startswith(prefix + '-'):
            raise ValueError(f'{identifier}: duplicate ID or wrong prefix')
        seen.add(identifier)
        if int(identifier.split('-')[1]) >= next_number:
            raise ValueError(f'{identifier}: Next must exceed all ticket IDs')
        if not REQUIRED <= values.keys() or values.get('effort') not in EFFORTS:
            raise ValueError(f'{identifier}: missing fields or invalid effort')
        if 'blocked_by' in values:
            try:
                values['blocked_by'] = parse_blockers(values['blocked_by'])
            except ValueError as error:
                raise ValueError(f'{identifier}: Blocked by: {error}') from error
        field_end = match.end() + fields[-1].end()
        raw = text[match.start():field_end]
        gaps = text[field_end:end]
        expected = '\n' + ''.join(f'- **{field.group(1)}:** {field.group(2)}\n' for field in fields)
        if text[match.end():field_end] != expected:
            raise ValueError(f'{identifier}: malformed ticket fields')
        records.append({'id': identifier, 'priority': priority, 'title': title, **values, '_raw': raw, '_gap': gaps})
    if re.search(r'^### ', text[header.end():matches[0].start() if matches else len(text)], re.M):
        raise ValueError('malformed ticket heading')
    for record in records:
        if re.search(r'^### ', record['_gap'], re.M):
            raise ValueError('malformed ticket heading')
    return prefix, next_number, text[:matches[0].start()] if matches else text, records


def key(record):
    return record['priority'], int(record['id'].split('-')[1])


def render(record):
    return (f"### {record['id']} · {record['priority']} · {record['title']}\n\n" +
            ''.join(f'- **{label}:** {field_text(record[name])}\n' for label, name in NAMES.items() if name in record))


def field_text(value):
    return ', '.join(value) if isinstance(value, list) else value


def parse_blockers(value):
    blockers = value.split(', ')
    for blocker in blockers:
        check_blocker(blocker)
    for blocker in blockers:
        if blockers.count(blocker) > 1:
            raise ValueError(f'duplicate blocker "{blocker}"')
    return blockers


def check_blocker(blocker):
    repository = REMOTE_TICKET.fullmatch(blocker) or ISSUE.fullmatch(blocker)
    names = set(repository.groups()[:2]) if repository else set()
    if (LOCAL_TICKET.fullmatch(blocker) or CONDITION.fullmatch(blocker) or repository) and not names & {'.', '..'}:
        return
    raise ValueError(f'invalid blocker "{blocker}": expected ID, OWNER/REPO:ID, [OWNER/]REPO#N, '
                     'or owner:, hardware: or external: and text without commas')


class Backlog:
    def __init__(self, path, repository, prefix, next_number, ids, load):
        self.path = path
        self.repository = repository
        self.prefix = prefix
        self.next = next_number
        self.ids = ids
        self._load = load
        self._records = {}

    def record(self, identifier):
        if identifier not in self._records:
            self._records[identifier] = self._load(identifier)
        return self._records[identifier]

    def name(self, identifier):
        return identifier if self.repository is None else f'{self.repository}:{identifier}'

    def status(self, identifier) -> Status:
        if identifier in self.ids:
            return 'open'
        number = identifier.split('-')[1]
        return 'closed' if identifier.startswith(self.prefix + '-') and int(number) < self.next else 'unknown'


def local_backlog(path, prefix, next_number, records):
    by_id = {record['id']: record for record in records}
    return Backlog(path, None, prefix, next_number, dict.fromkeys(by_id), by_id.__getitem__)


class Resolution(NamedTuple):
    kind: Kind
    status: Status
    backlog: Optional[Backlog]
    identifier: Optional[str]


class Resolver:
    def __init__(self, local):
        self.local = local
        self.repositories = {}

    def resolve(self, blocker, within):
        condition = CONDITION.fullmatch(blocker)
        if condition:
            return Resolution(next(kind for kind in CONDITION_KINDS if kind == condition.group(1)), 'open', None, None)
        if ISSUE.fullmatch(blocker):
            return Resolution('issue', 'unresolved', None, None)
        remote = REMOTE_TICKET.fullmatch(blocker)
        if remote:
            identifier = remote.group(3)
            backlog = self.backlogs(remote.group(1), remote.group(2)).get(identifier.split('-')[0])
            if backlog is None:
                return Resolution('ticket', 'unresolved', None, identifier)
        else:
            backlog, identifier = within, blocker
        return Resolution('ticket', backlog.status(identifier), backlog, identifier)

    def backlogs(self, owner, name):
        repository = f'{owner}/{name}'
        if repository not in self.repositories:
            found = {}
            checkout = self.checkout(owner, name)
            for path in sorted(checkout.glob('TODO*.md')) if checkout else ():
                if path.resolve() == self.local.path.resolve():
                    found.setdefault(self.local.prefix, self.local)
                    continue
                text = path.read_text(encoding='utf-8')
                header = HEADER.match(text)
                if header is None:
                    continue
                ids = dict.fromkeys(match.group(1) for match in TICKET.finditer(text))
                backlog = Backlog(path, repository, header.group(1), int(header.group(2)), ids, partial(record_in, path, text))
                found.setdefault(header.group(1), backlog)
            self.repositories[repository] = found
        return self.repositories[repository]

    def checkout(self, owner, name):
        root = workspace_root()
        for candidate in (root / owner / name, root / name):
            if not (candidate / '.git').exists():
                continue
            result = subprocess.run(['git', '-C', str(candidate), 'config', '--get', 'remote.origin.url'],
                                    capture_output=True, text=True)
            url = result.stdout.strip().removesuffix('/').removesuffix('.git')
            if [part.casefold() for part in re.split(r'[/:]', url)[-2:]] == [owner.casefold(), name.casefold()]:
                return candidate
        return None

    def edges(self, backlog, identifier):
        found = []
        for blocker in backlog.record(identifier).get('blocked_by', ()):
            resolution = self.resolve(blocker, backlog)
            if resolution.status == 'open' and resolution.backlog is not None and resolution.identifier is not None:
                found.append((resolution.backlog, resolution.identifier))
        return found

    def chain(self, start, target):
        seen = set()

        def walk(backlog, identifier):
            if (backlog.path, identifier) == (target[0].path, target[1]):
                return [backlog.name(identifier)]
            if (backlog.path, identifier) in seen:
                return None
            seen.add((backlog.path, identifier))
            for edge in self.edges(backlog, identifier):
                found = walk(*edge)
                if found is not None:
                    return [backlog.name(identifier), *found]
            return None
        return walk(*start)

    def cycles(self):
        done, active, stack, found, seen = set(), set(), [], [], set()

        def visit(backlog, identifier):
            key = (backlog.path, identifier)
            if key in done:
                return
            if key in active:
                cycle = stack[[entry for entry, _ in stack].index(key):]
                signature = frozenset(entry for entry, _ in cycle)
                if signature not in seen and any(path == self.local.path for path, _ in signature):
                    seen.add(signature)
                    found.append([name for _, name in cycle] + [cycle[0][1]])
                return
            active.add(key)
            stack.append((key, backlog.name(identifier)))
            for edge in self.edges(backlog, identifier):
                visit(*edge)
            stack.pop()
            active.discard(key)
            done.add(key)
        for identifier in self.local.ids:
            visit(self.local, identifier)
        return found

    def problem(self, resolution):
        if resolution.status not in ('closed', 'unknown') or resolution.backlog is None or resolution.identifier is None:
            return None
        detail = 'is closed' if resolution.status == 'closed' else 'does not exist'
        if resolution.backlog is not self.local:
            return f'{detail} in {resolution.backlog.path}'
        if not resolution.identifier.startswith(self.local.prefix + '-'):
            return f"{detail} in this backlog; name another repository's ticket as OWNER/REPO:ID"
        return detail

    def ready(self, record):
        return all(self.resolve(blocker, self.local).status == 'closed' for blocker in record.get('blocked_by', ()))


def blocker_errors(resolver, records):
    errors = []
    for record in records:
        for blocker in record.get('blocked_by', ()):
            problem = resolver.problem(resolver.resolve(blocker, resolver.local))
            if problem is not None:
                errors.append(f"{record['id']}: blocker {blocker} {problem}")
    return errors + [f'{cycle[0]}: blocking cycle {" -> ".join(cycle)}' for cycle in resolver.cycles()]


def blocking_tree(resolver, records, identifier):
    expanded = set()

    def node(blocker, within, ancestors):
        resolution = resolver.resolve(blocker, within)
        backlog, ticket = resolution.backlog, resolution.identifier
        entry = {'ref': backlog.name(ticket) if backlog is not None and ticket is not None else blocker,
                 'kind': resolution.kind, 'status': resolution.status}
        if backlog is None or ticket is None or resolution.status != 'open':
            return entry
        record = backlog.record(ticket)
        entry.update(priority=record['priority'], title=record['title'])
        key = (backlog.path, ticket)
        if not record.get('blocked_by'):
            return entry
        if key in ancestors:
            entry['cycle'] = True
        elif key in expanded:
            entry['repeated'] = True
        else:
            expanded.add(key)
            entry['blocked_by'] = [node(child, backlog, ancestors | {key}) for child in record['blocked_by']]
        return entry

    local = resolver.local
    if identifier is not None:
        if identifier not in local.ids:
            raise ValueError(f'{identifier}: ticket not found')
        return [node(identifier, local, frozenset())]
    blocking = {edge for record in records for backlog, edge in resolver.edges(local, record['id']) if backlog is local}
    chains = [record['id'] for record in records if record.get('blocked_by')]
    roots = [node(root, local, frozenset()) for root in chains if root not in blocking]
    return roots + [node(root, local, frozenset()) for root in chains if (local.path, root) not in expanded]


def tree_lines(entry, depth=0):
    label = entry['ref'] + (f" · {entry['priority']} · {entry['title']}" if 'title' in entry else '')
    marks = [entry['status']] if entry['status'] != 'open' else []
    marks += ['cycle'] if entry.get('cycle') else []
    marks += ['see above'] if entry.get('repeated') else []
    yield '  ' * depth + label + (f" ({', '.join(marks)})" if marks else '')
    for child in entry.get('blocked_by', ()):
        yield from tree_lines(child, depth + 1)


def validate_input(data, partial=False):
    if not isinstance(data, dict):
        raise ValueError('input must be a JSON object')
    if 'blocked_by' in data:
        raise ValueError('blocked_by: change blockers with todo block and todo unblock')
    unknown = [str(name) for name in data if name not in REQUIRED | {'design', 'title', 'priority'}]
    if unknown:
        raise ValueError(f"unknown field: {', '.join(unknown)}")
    missing = [] if partial else sorted((REQUIRED | {'title', 'priority'}) - data.keys())
    if missing:
        raise ValueError(f"missing field: {', '.join(missing)}")
    for name, value in data.items():
        if name == 'design' and value is None and partial:
            continue
        if not isinstance(value, str) or not value.strip() or '\n' in value or '\r' in value:
            raise ValueError(f'{name}: expected a nonempty single-line string')
    for name, choices in (('priority', PRIORITIES), ('effort', EFFORTS)):
        if name in data and data[name] not in choices:
            raise ValueError(f"{name}: {data[name]!r} is not one of {', '.join(choices)}")


def ordered(records):
    return records == sorted(records, key=key)


def assemble(head, records):
    return head + ''.join(r['_raw'] + r['_gap'] for r in records)


def sort_records(records):
    gaps = [r['_gap'] for r in records]
    result = sorted(records, key=key)
    for record, gap in zip(result, gaps):
        record['_gap'] = gap
    return result


@contextmanager
def lock(path):
    result = subprocess.run(['git', '-C', str(path.parent), 'rev-parse', '--git-path', 'todo.lock'], capture_output=True, text=True)
    lock_path = Path(result.stdout.strip()) if result.returncode == 0 else path.parent / '.todo.lock'
    if not lock_path.is_absolute():
        lock_path = path.parent / lock_path
    with lock_path.open('a') as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield


def normalize(text):
    return BLANK_RUN.sub('\n\n', text)


def write(path, text):
    mode = path.stat().st_mode
    name = None
    try:
        with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=path.parent, delete=False) as handle:
            name = handle.name
            os.fchmod(handle.fileno(), mode & 0o7777)
            handle.write(normalize(text))
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(name, path)
    finally:
        if name and os.path.exists(name):
            os.unlink(name)


def run(args, path):
    text = path.read_text(encoding='utf-8')
    prefix, next_number, head, records = parse(text)
    if args.command in ('check', 'fmt'):
        good = ordered(records)
        if args.command == 'fmt' and not args.check:
            write(path, assemble(head, sort_records(records)))
            return
        errors = [] if good else ['tickets are not ordered by priority and ID']
        if args.command == 'check':
            errors += blocker_errors(Resolver(local_backlog(path, prefix, next_number, records)), records)
        if args.command == 'check' and args.json:
            print(json.dumps({'ok': not errors, 'errors': errors}))
        elif errors:
            raise ValueError('\n'.join(errors))
        if errors:
            raise SystemExit(1)
        return
    if args.command in ('list', 'ready'):
        priorities = args.priority.split(',') if args.command == 'list' and args.priority else list(PRIORITIES)
        if any(p not in PRIORITIES for p in priorities):
            raise ValueError('invalid priority filter')
        selected = [r for r in records if r['priority'] in priorities]
        if args.command == 'ready':
            resolver = Resolver(local_backlog(path, prefix, next_number, records))
            selected = [r for r in selected if resolver.ready(r)]
        print(json.dumps({'prefix': prefix, 'next': next_number, 'tickets': [{k: r[k] for k in ('id', 'priority', 'title', 'area', 'effort')} for r in selected]}, indent=2))
        return
    if args.command == 'tree':
        roots = blocking_tree(Resolver(local_backlog(path, prefix, next_number, records)), records, args.id)
        print(json.dumps({'roots': roots}, indent=2) if args.json else '\n'.join(line for root in roots for line in tree_lines(root)), end='\n' if args.json or roots else '')
        return
    dependents = []
    if args.command == 'add':
        data = args.data
        validate_input(data)
        record = {'id': f'{prefix}-{next_number}', **data}
        record['_raw'] = render(record)
        record['_gap'] = '\n'
        head = HEADER.sub(f'Prefix: {prefix}\nNext: {next_number + 1}\n', head, count=1)
        if records and not records[-1]['_gap'].endswith('\n\n'):
            records[-1]['_gap'] += '\n'
        records.append(record)
    else:
        record = next ( (r for r in records if r['id'] == args.id), None)
        if record is None:
            raise ValueError(f'{args.id}: ticket not found')
        if args.command == 'close':
            index = records.index(record)
            if index:
                records[index - 1]['_gap'] += record['_gap']
            else:
                head += record['_gap']
            records.remove(record)
            dependents = [r for r in records if args.id in r.get('blocked_by', ())]
            for dependent in dependents:
                remove_blocker(dependent, args.id)
        elif args.command == 'block':
            check_blocker(args.blocker)
            if args.blocker in record.get('blocked_by', ()):
                print(json.dumps({k: v for k, v in record.items() if not k.startswith('_')}, indent=2))
                return
            resolver = Resolver(local_backlog(path, prefix, next_number, records))
            resolution = resolver.resolve(args.blocker, resolver.local)
            problem = resolver.problem(resolution)
            if problem is not None:
                raise ValueError(f'{args.id}: blocker {args.blocker} {problem}')
            if resolution.status == 'open' and resolution.backlog is not None and resolution.identifier is not None:
                cycle = resolver.chain((resolution.backlog, resolution.identifier), (resolver.local, args.id))
                if cycle is not None:
                    raise ValueError(f'{args.id}: blocker {args.blocker} would form the cycle {" -> ".join([args.id, *cycle])}')
            record['blocked_by'] = [*record.get('blocked_by', ()), args.blocker]
            record['_raw'] = render(record)
        elif args.command == 'unblock':
            if args.blocker not in record.get('blocked_by', ()):
                raise ValueError(f'{args.id}: not blocked by {args.blocker}')
            remove_blocker(record, args.blocker)
        else:
            data = args.data
            validate_input(data, partial=True)
            for k, value in data.items():
                if value is None:
                    record.pop(k, None)
                else:
                    record[k] = value
            record['_raw'] = render(record)
    write(path, assemble(head, sort_records(records)))
    if args.command in ('add', 'edit', 'block', 'unblock'):
        print(json.dumps({k: v for k, v in record.items() if not k.startswith('_')}, indent=2))
    if dependents:
        resolver = Resolver(local_backlog(path, prefix, next_number, records))
        print(json.dumps({'closed': args.id, 'unblocked': [r['id'] for r in dependents if resolver.ready(r)]}, indent=2))


def remove_blocker(record, blocker):
    remaining = [current for current in record['blocked_by'] if current != blocker]
    if remaining:
        record['blocked_by'] = remaining
    else:
        del record['blocked_by']
    record['_raw'] = render(record)


FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""
class OptionSpec(TypedDict, total=False):
    help: str
    metavar: str
    action: Literal['store_true']
    required: bool
    choices: list[str]
    nargs: Literal['?']


ArgumentSpec = tuple[str, OptionSpec]
CommandSpec = tuple[str, str, tuple[ArgumentSpec, ...], tuple[str, ...]]

FILE_OPTION: ArgumentSpec = ('--file', {'metavar': 'NAME', 'help': 'backlog file name in this directory or its parents (default: TODO.md; show also searches workspace backlogs)'})
ID: ArgumentSpec = ('id', {'metavar': 'ID', 'help': 'ticket ID, such as ABC-1'})
JSON_ALWAYS: ArgumentSpec = ('--json', {'action': 'store_true', 'help': 'accepted for scripts; output is always JSON'})
JSON_INPUT: ArgumentSpec = ('--json', {'required': True, 'choices': ['-'], 'metavar': '-', 'help': 'read a JSON object from stdin (required)'})
BLOCKER: ArgumentSpec = ('blocker', {'metavar': 'BLOCKER', 'help': 'ID, OWNER/REPO:ID, [OWNER/]REPO#N, or a condition: "owner: TEXT", "hardware: TEXT" or "external: TEXT"'})
COMMANDS: tuple[CommandSpec, ...] = (
    ('list', 'Print compact records in priority and ID order.', (('--priority', {'metavar': 'P1,P2', 'help': 'only these comma-separated priorities'}), JSON_ALWAYS), ('todo list --priority P1,P2 --json',)),
    ('ready', 'Print compact records of tickets whose blockers are all closed, in priority and ID order.', (JSON_ALWAYS,), ('todo ready --json',)),
    ('tree', 'Print what blocks one ticket, or every blocking chain in the backlog, as an indented tree.', (('id', {'metavar': 'ID', 'nargs': '?', 'help': 'root ticket ID (default: every ticket with blockers that blocks no other ticket)'}), ('--json', {'action': 'store_true', 'help': 'print {"roots": [...]} JSON instead of text'})), ('todo tree ABC-1', 'todo tree --json')),
    ('show', 'Print one ticket with all fields and its repository_root as JSON.', (ID, JSON_ALWAYS), ('todo show ABC-1 --json',)),
    ('add', 'File a ticket from JSON and print the record.', (JSON_INPUT,), ('todo add --json - < ticket.json',)),
    ('edit', 'Change ticket fields from JSON and print the record.', (ID, JSON_INPUT), ('todo edit ABC-1 --json - < changes.json',)),
    ('block', "Add a blocker to a ticket's Blocked by field, refusing cycles and closed or unknown tickets, and print the record.", (ID, BLOCKER), ('todo block ABC-2 ABC-1', "todo block ABC-2 'owner: approve the storage budget'")),
    ('unblock', "Remove a blocker from a ticket's Blocked by field and print the record.", (ID, BLOCKER), ('todo unblock ABC-2 ABC-1',)),
    ('close', 'Remove a ticket; when others list it in Blocked by, remove it there and print {"closed", "unblocked"} JSON.', (ID,), ('todo close ABC-1',)),
    ('check', 'Validate records, IDs, Next, ordering, and Blocked by fields.', (('--json', {'action': 'store_true', 'help': 'print {"ok", "errors"} JSON instead of failing with a message'}),), ('todo check --json',)),
    ('fmt', 'Order tickets by priority and ID.', (('--check', {'action': 'store_true', 'help': 'exit 1 instead of writing when tickets are out of order'}),), ('todo fmt --check',)),
)


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.exit(2, f'{self.format_usage()}{self.prog}: error: {message}\nRun `todo -h` for the full reference.\n')


def _arguments(arguments):
    rows = []
    for name, options in arguments:
        label = name if name.startswith('-') else options['metavar']
        if name.startswith('-') and options.get('action') != 'store_true':
            label = f"{name} {options['metavar']}"
        rows.append(f'    {label:<18} {options["help"]}')
    return rows


def _usage(parser):
    return parser.format_usage().removeprefix('usage: ').replace(' [-h]', '').strip()


def build_parser():
    commands = {}

    class Root(Parser):
        def format_help(self, formatter: Optional[argparse.HelpFormatter] = None) -> str:
            lines = [f'usage: {_usage(self)}', '', 'Manage a Markdown TODO backlog.', '', 'Common options, given before COMMAND:', *_arguments([FILE_OPTION]), f"    {'-h, --help':<18} print this reference", '', 'Commands:']
            for name, description, arguments, _ in COMMANDS:
                lines += ['', f'  {_usage(commands[name])}', f'    {description}', *_arguments(arguments)]
            lines += ['', 'Examples:', *(f'  {example}' for *_, examples in COMMANDS for example in examples)]
            return '\n'.join([*lines, '', FOOTER, ''])

    parser = Root(prog='todo', description='Manage a Markdown TODO backlog.')
    parser.add_argument(FILE_OPTION[0], **FILE_OPTION[1])
    sub = parser.add_subparsers(dest='command', required=True, metavar='COMMAND', parser_class=Parser)
    for name, description, arguments, examples in COMMANDS:
        command = sub.add_parser(name, description=description, epilog='\n'.join([*(f'example: {example}' for example in examples), 'Common option --file NAME goes before the command. Full reference and maintainer: todo -h']), formatter_class=argparse.RawDescriptionHelpFormatter)
        for argument, options in arguments:
            command.add_argument(argument, **options)
        commands[name] = command
    return parser


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    parser = build_parser()
    if not argv:
        parser.print_help()
        return 0
    args = parser.parse_args(argv)
    try:
        if args.command == 'show':
            show_ticket(args.id, args.file)
            return 0
        if args.command in ('add', 'edit'):
            text = sys.stdin.read()
            if not text.strip():
                raise ValueError(f'no JSON on stdin: pipe a ticket object, for example todo {args.command} --json - < ticket.json; see todo {args.command} --help')
            args.data = json.loads(text)
        path = locate(args.file or 'TODO.md')
        if args.command in ('add', 'edit', 'close', 'block', 'unblock') or (args.command == 'fmt' and not args.check):
            with lock(path):
                run(args, path)
        else:
            run(args, path)
    except (ValueError, OSError, json.JSONDecodeError) as error:
        if args.command == 'check' and args.json:
            print(json.dumps({'ok': False, 'errors': [str(error)]}))
        else:
            for line in str(error).splitlines():
                print(f'todo: {line}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
