import argparse
import fcntl
import hashlib
import hmac
import json
import os
import re
import secrets
import signal
import socketserver
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from collections.abc import Generator
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

NAME = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$')


class ReadConflict(Exception):
    pass


def name(value):
    if not isinstance(value, str) or not NAME.fullmatch(value) or value in ('.', '..'):
        raise ValueError('invalid name')
    return value


def identity(value):
    parts = value.split('/')
    if len(parts) != 2:
        raise ValueError('identity must be HOST/SESSION')
    return '/'.join(name(part) for part in parts)


def private_dir(path):
    missing = []
    current = path
    while not current.exists():
        missing.append(current)
        current = current.parent
    for directory in reversed(missing):
        directory.mkdir(mode=0o700, exist_ok=True)
    if not path.is_dir() or path.is_symlink() or path.stat().st_uid != os.getuid() or path.stat().st_mode & 0o077:
        raise ValueError(f'insecure directory: {path}')


def atomic(path, data):
    private_dir(path.parent)
    tmp = path.with_name('.' + path.name + '.' + secrets.token_hex(8))
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, 'wb') as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(tmp, path)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if tmp.exists():
            tmp.unlink()


def write_json(path, value):
    atomic(path, json.dumps(value, separators=(',', ':')).encode())


def read_json(path, default):
    if not path.exists():
        return default
    return json.loads(path.read_text())


@contextmanager
def locked(path):
    private_dir(path.parent)
    fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


def session_name():
    override = os.environ.get('AGENT_MAIL_SESSION')
    if override is not None:
        return name(override)
    env = dict(os.environ, LC_ALL='C')
    output = subprocess.check_output(['ps', '-axo', 'pid=,ppid=,lstart=,comm='], text=True, env=env)
    processes = {}
    pattern = re.compile(r'^\s*(\d+)\s+(\d+)\s+(\S+\s+\S+\s+\d+\s+\S+\s+\d+)\s+(.+?)\s*$')
    for line in output.splitlines():
        match = pattern.match(line)
        if match:
            pid, parent, start, command = match.groups()
            processes[int(pid)] = (int(parent), start, command)
    pid = os.getppid()
    while pid > 1:
        if pid not in processes:
            raise ValueError(f'cannot inspect ancestor {pid}')
        parent, start, command = processes[pid]
        command = os.path.basename(command)
        if command in ('claude', 'codex', 'pi', 'opencode', 'devin', 'cmd', 'command-code', 'agy', 'dsh', 'fx', 'muse'):
            digest = hashlib.sha256(start.encode()).hexdigest()[:16]
            return f'{command}-{pid}-{digest}'
        pid = parent
    raise ValueError('cannot find an ancestor agent process; set AGENT_MAIL_SESSION')


def config_path():
    return Path(os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config') / 'agent-mail/host.json'


def client_state():
    return Path(os.environ.get('XDG_STATE_HOME') or Path.home() / '.local/state') / 'agent-mail'


def config():
    path = config_path()
    info = path.stat()
    if not path.is_file() or path.is_symlink() or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise ValueError(f'insecure credential: {path}')
    data = json.loads(path.read_text())
    name(data['host'])
    return data


class Store:
    def __init__(self, root):
        self.root = root
        private_dir(root)
        self.view_lock = threading.Lock()
        self.snapshots = {}
        self.generation = 0
        self.writer = threading.local()
        self.roster_lock = threading.Lock()
        self.roster = read_json(root / 'roster.json', {})
        self.roster_saved = 0.0
        with locked(root / 'lock'):
            self.mutate(lambda: self.recover())

    def read_bytes(self, path):
        if getattr(self.writer, 'active', False):
            return path.read_bytes() if path.exists() else None
        with self.view_lock:
            if path in self.snapshots:
                return self.snapshots[path]
        data = path.read_bytes() if path.exists() else None
        with self.view_lock:
            return self.snapshots.get(path, data)

    def read_json(self, path, default):
        data = self.read_bytes(path)
        return default if data is None else json.loads(data)

    def atomic(self, path, data):
        with self.view_lock:
            captured = path in self.snapshots
        if not captured:
            previous = path.read_bytes() if path.exists() else None
            with self.view_lock:
                self.snapshots[path] = previous
        atomic(path, data)

    def write_json(self, path, value):
        self.atomic(path, json.dumps(value, separators=(',', ':')).encode())

    def mutate(self, operation):
        self.writer.active = True
        try:
            result = operation()
            with self.view_lock:
                self.snapshots.clear()
                self.generation += 1
            return result
        finally:
            self.writer.active = False

    def record_actor(self, actor):
        with self.roster_lock:
            self.roster[actor] = time.time()
            return dict(self.roster)

    def read(self, host, data):
        for _ in range(8):
            with self.view_lock:
                generation = self.generation
            result = self.handle(host, data)
            with self.view_lock:
                if generation == self.generation:
                    return result
        raise ReadConflict('store is changing; retry the read')

    def save_roster(self):
        now = time.monotonic()
        if now - self.roster_saved >= 60:
            with self.roster_lock:
                roster = dict(self.roster)
            self.write_json(self.root / 'roster.json', roster)
            self.roster_saved = now

    def mailbox(self, address):
        host, session = identity(address).split('/')
        return self.root / 'mailboxes' / host / session

    def resolve(self, address):
        host, session = identity(address).split('/')
        aliases = self.read_json(self.root / 'aliases.json', {})
        return host + '/' + aliases.get(host, {}).get(session, session)

    def messages(self, address):
        path = self.mailbox(address) / 'messages.jsonl'
        data = self.read_bytes(path)
        if data is None:
            return []
        return [json.loads(line) for line in data.splitlines()]

    def append(self, address, message):
        path = self.mailbox(address) / 'messages.jsonl'
        private_dir(path.parent)
        message['sequence'] = len(self.messages(address)) + 1
        previous = path.read_bytes() if path.exists() else b''
        self.atomic(path, previous + (json.dumps(message, separators=(',', ':')) + '\n').encode())
        return message

    def recover(self):
        path = self.root / 'transaction.json'
        transaction = read_json(path, None)
        if transaction is None:
            return
        message = transaction['message']
        if message is not None and not any(item['id'] == message['id'] for item in self.messages(message['to'])):
            self.append(message['to'], message)
        asks = read_json(self.root / 'asks.json', {})
        asks[transaction['id']] = transaction['ask']
        self.write_json(self.root / 'asks.json', asks)
        path.unlink()
        directory = os.open(self.root, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)

    def commit_ask(self, ask_id, ask, message):
        self.write_json(self.root / 'transaction.json', {'id': ask_id, 'ask': ask, 'message': message})
        self.recover()
        return message

    def handle(self, host, data):
        actor = identity(data['identity'])
        if actor.split('/')[0] != host:
            raise PermissionError('identity belongs to another host')
        op = data['op']
        roster = self.record_actor(actor)
        asks = self.read_json(self.root / 'asks.json', {})
        if op == 'whoami':
            return {'identity': actor}
        if op == 'list':
            return [{'identity': key, 'last_seen': value} for key, value in roster.items() if value >= time.time() - 86400]
        if op == 'name':
            alias = name(data['alias'])
            aliases = self.read_json(self.root / 'aliases.json', {})
            host_aliases = aliases.setdefault(host, {})
            session = actor.split('/')[1]
            if alias in host_aliases and host_aliases[alias] != session:
                raise ValueError('alias already in use')
            if alias != session and (self.mailbox(host + '/' + alias).exists() or host + '/' + alias in roster):
                raise ValueError('alias conflicts with an identity')
            host_aliases[alias] = session
            self.write_json(self.root / 'aliases.json', aliases)
            return {'identity': actor, 'alias': host + '/' + alias}
        if op in ('send', 'ask'):
            recipient = self.resolve(data['to'])
            text = data['text']
            if not isinstance(text, str) or not text:
                raise ValueError('text is required')
            message = {'id': uuid.uuid4().hex, 'from': actor, 'to': recipient, 'type': op, 'text': text, 'time': time.time()}
            if op == 'ask':
                ask = {'from': actor, 'to': recipient, 'text': text, 'status': 'open'}
                return self.commit_ask(message['id'], ask, message)
            return self.append(recipient, message)
        if op in ('reply', 'cancel'):
            ask = asks.get(data['id'])
            if ask is None or ask['status'] != 'open':
                raise ValueError('ask is missing or closed')
            if actor != ask['to' if op == 'reply' else 'from']:
                raise PermissionError('not authorized for ask')
            if op == 'reply':
                text = data['text']
                if not isinstance(text, str) or not text:
                    raise ValueError('text is required')
                result = {'id': uuid.uuid4().hex, 'from': actor, 'to': ask['from'], 'type': 'reply', 'reply_to': data['id'], 'text': text, 'time': time.time()}
            else:
                result = {'id': data['id'], 'status': 'cancelled'}
            ask['status'] = 'replied' if op == 'reply' else 'cancelled'
            self.commit_ask(data['id'], ask, result if op == 'reply' else None)
            return result
        if op == 'open_asks':
            return [{'id': key, **value} for key, value in asks.items() if value['to'] == actor and value['status'] == 'open']
        if op == 'pending':
            mailbox = self.mailbox(actor)
            cursor = self.read_json(mailbox / 'cursor.json', 0)
            after = data.get('after', cursor)
            if not isinstance(after, int) or isinstance(after, bool) or after < 0:
                raise ValueError('invalid cursor')
            messages = [message for message in self.messages(actor) if message['sequence'] > after]
            if data.get('ack') and messages:
                self.write_json(mailbox / 'cursor.json', max(cursor, messages[-1]['sequence']))
            return messages
        raise ValueError('unknown operation')


class MailServer(ThreadingHTTPServer):
    daemon_threads = False

    def __init__(self, address, store):
        self.store = store
        super().__init__(address, Handler)

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        host, self.server_port = self.server_address[:2]
        assert isinstance(host, str)
        self.server_name = host


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def setup(self):
        super().setup()
        self.connection.settimeout(10)

    def log_message(self, format, *args):
        pass

    def respond(self, status, data):
        body = json.dumps(data, separators=(',', ':')).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        data = {'op': 'pending', 'identity': query.get('identity', [''])[0]}
        if 'after' in query:
            try:
                data['after'] = int(query['after'][0])
            except ValueError:
                self.respond(400, {'error': 'invalid cursor'})
                return
        data['ack'] = query.get('ack', ['false'])[0] == 'true'
        self.process(data)

    def do_POST(self):
        try:
            length = int(self.headers.get('Content-Length', '0'))
            if length <= 0 or length > 1024 * 1024:
                raise ValueError('invalid content length')
            data = json.loads(self.rfile.read(length))
            if not isinstance(data, dict):
                raise ValueError('expected an object')
            self.process(data)
        except (ValueError, json.JSONDecodeError):
            self.respond(400, {'error': 'invalid request'})

    def process(self, data):
        server = self.server
        if not isinstance(server, MailServer):
            raise RuntimeError('invalid server')
        try:
            token = self.headers.get('Authorization', '')
            hosts = read_json(server.store.root / 'hosts.json', {})
            host = next((key for key, value in hosts.items() if hmac.compare_digest(token, 'Bearer ' + value)), None)
            if host is None:
                self.respond(401, {'error': 'unauthorized'})
                return
            is_read = data.get('op') in ('list', 'whoami', 'open_asks') or (data.get('op') == 'pending' and not data.get('ack'))
            if is_read:
                result = server.store.read(host, data)
            else:
                with locked(server.store.root / 'lock'):
                    def write():
                        server.store.recover()
                        value = server.store.handle(host, data)
                        server.store.save_roster()
                        return value
                    result = server.store.mutate(write)
            self.respond(200, {'result': result})
        except PermissionError as exc:
            self.respond(403, {'error': str(exc)})
        except ReadConflict as exc:
            self.respond(503, {'error': str(exc)})
        except (KeyError, TypeError, ValueError) as exc:
            self.respond(400, {'error': str(exc)})


def enroll(args):
    root = Path(args.state)
    private_dir(root)
    host = name(args.host)
    parsed = urllib.parse.urlsplit(args.url)
    if parsed.scheme not in ('http', 'https') or not parsed.hostname or parsed.path not in ('', '/') or parsed.query or parsed.fragment or parsed.username:
        raise ValueError('URL must be an HTTP(S) origin')
    with locked(root / 'lock'):
        hosts = read_json(root / 'hosts.json', {})
        if host in hosts:
            raise ValueError('host already enrolled')
        token = secrets.token_urlsafe(32)
        hosts[host] = token
        path = root / 'enrollments' / (host + '.json')
        write_json(path, {'host': host, 'token': token, 'url': args.url.rstrip('/')})
        write_json(root / 'hosts.json', hosts)
    print(path)


class Client:
    def __init__(self):
        self.config = config()
        self.identity = self.config['host'] + '/' + session_name()

    def call(self, op, **kwargs):
        headers = {'Content-Type': 'application/json', 'Authorization': 'Bearer ' + self.config['token']}
        if op == 'pending':
            query = {'identity': self.identity, **kwargs}
            if 'ack' in query:
                query['ack'] = str(query['ack']).lower()
            request = urllib.request.Request(self.config['url'] + '/pending?' + urllib.parse.urlencode(query), headers=headers)
        else:
            data = json.dumps({'op': op, 'identity': self.identity, **kwargs}).encode()
            request = urllib.request.Request(self.config['url'] + '/command', data=data, headers=headers)
        is_read = op in ('list', 'whoami', 'open_asks') or (op == 'pending' and not kwargs.get('ack'))
        for attempt in range(2 if is_read else 1):
            try:
                with urllib.request.urlopen(request, timeout=30) as response:
                    return json.load(response)['result']
            except urllib.error.HTTPError as exc:
                with exc:
                    if is_read and not attempt and exc.code == 503:
                        continue
                    raise ValueError(json.load(exc)['error']) from exc
            except (TimeoutError, ConnectionError, urllib.error.URLError):
                if not is_read or attempt:
                    raise


def hook(client, event):
    if event == 'Stop':
        asks = client.call('open_asks')
        if asks:
            print(json.dumps({'decision': 'block', 'reason': 'Unanswered asks:\n' + '\n'.join(a['id'] + ' from ' + a['from'] + ': ' + a['text'] for a in asks)}))
        return
    state = client_state()
    private_dir(state)
    key = hashlib.sha256(client.identity.encode()).hexdigest()
    with locked(state / (key + '.lock')):
        cursor = state / (key + '.json')
        after = read_json(cursor, 0)
        messages = client.call('pending', after=after)
        if messages:
            context = '\n'.join(f"{m['type']} from {m['from']} [{m['id']}]: {m['text']}" for m in messages)
            print(json.dumps({'hookSpecificOutput': {'hookEventName': event, 'additionalContext': context}}), flush=True)
            write_json(cursor, messages[-1]['sequence'])


TOOLS = {
    'send': {'to': 'string', 'text': 'string'},
    'ask': {'to': 'string', 'text': 'string'},
    'reply': {'id': 'string', 'text': 'string'},
    'pending': {'ack': 'boolean'},
    'whoami': {},
    'list': {},
}


OWNED_TOOL_FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""


class MailParser(argparse.ArgumentParser):
    def format_help(self, formatter: argparse.HelpFormatter | None = None) -> str:
        result = super().format_help(formatter) if formatter is not None else super().format_help()
        top_level = False
        for action in self._actions:
            if isinstance(action, argparse._SubParsersAction):
                top_level = True
                for parser in action.choices.values():
                    if not isinstance(parser, argparse.ArgumentParser):
                        raise TypeError('invalid subcommand parser')
                    result += '\n' + parser.format_usage() + (parser.description or '') + '\n'
                    for argument in parser._actions:
                        if argument.dest == 'help':
                            continue
                        label = ', '.join(argument.option_strings) or argument.dest
                        result += f'  {label}: {argument.help}\n'
                    result += '  Example: ' + (parser.epilog or '') + '\n'
        if top_level:
            result += '\n' + OWNED_TOOL_FOOTER
        return result


def tool_arguments(tool: str, arguments: object) -> dict[str, object]:
    """Exactly the advertised inputSchema: known names, required fields present, JSON types matched."""
    fields = TOOLS[tool]
    if not isinstance(arguments, dict):
        raise ValueError('arguments must be an object')
    checked = {str(name): value for name, value in arguments.items()}
    unknown = sorted(set(checked) - set(fields))
    if unknown:
        raise ValueError('unknown argument: ' + ', '.join(unknown))
    missing = sorted(name for name in fields if name != 'ack' and name not in checked)
    if missing:
        raise ValueError('missing argument: ' + ', '.join(missing))
    for name, value in checked.items():
        if not isinstance(value, {'string': str, 'boolean': bool}[fields[name]]):
            raise ValueError(f'{name} must be a {fields[name]}')
    return checked


@contextmanager
def poll_inbox(client: Client, started: int | None, after: int, messages: list[object]) -> Generator[None, None, None]:
    if started is None:
        yield
        return
    stream = None
    path = None
    try:
        state = client_state()
        private_dir(state)
        key = hashlib.sha256(client.identity.encode()).hexdigest()
        owner = '\0'.join((client.identity, client.config['url'], client.config['token'])).encode()
        payload = bytearray(hashlib.sha256(owner).digest())
        for chunk in json.JSONEncoder(separators=(',', ':')).iterencode([started, after, messages]):
            if len(chunk) + len(payload) > 1 << 20:
                break
            payload.extend(chunk.encode())
        else:
            path = state / (key + '.inbox.' + secrets.token_hex(8))
            stream = os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb')
            fcntl.flock(stream, fcntl.LOCK_EX)
            stream.write(payload)
            stream.flush()
            target = state / (key + '.inbox')
            os.replace(path, target)
            path = target
    except (OSError, ValueError) as exc:
        print(f'agent-mail: inbox unavailable: {exc}', file=sys.stderr, flush=True)
    try:
        yield
    finally:
        if stream is not None:
            try:
                if path is not None and os.path.samestat(path.lstat(), os.fstat(stream.fileno())):
                    path.unlink()
            except FileNotFoundError:
                pass
            except OSError as exc:
                print(f'agent-mail: inbox cleanup failed: {exc}', file=sys.stderr, flush=True)
            finally:
                stream.close()


def mcp(client):
    output_lock = threading.Lock()
    stopped = threading.Event()
    initialized = threading.Event()

    def emit(message):
        with output_lock:
            print(json.dumps(message, separators=(',', ':')), flush=True)

    def poll():
        after = 0
        inbox = os.environ.get('AGENT_MAIL_INBOX') == '1'
        while not stopped.is_set() and not initialized.wait(0.1):
            pass
        while not stopped.is_set():
            try:
                started = time.clock_gettime_ns(time.CLOCK_MONOTONIC) if inbox else None
                messages = client.call('pending', after=after)
                with poll_inbox(client, started, after, messages):
                    for message in messages:
                        emit({'jsonrpc': '2.0', 'method': 'notifications/claude/channel', 'params': {'content': json.dumps(message)}})
                        after = message['sequence']
                    stopped.wait(3)
            except (OSError, ValueError) as exc:
                print(f'agent-mail: {exc}', file=sys.stderr, flush=True)
                stopped.wait(3)

    thread = threading.Thread(target=poll, daemon=True)
    thread.start()
    try:
        for line in sys.stdin:
            request = None
            try:
                request = json.loads(line)
                method = request['method']
                if 'id' not in request:
                    continue
                if method == 'initialize':
                    result = {'protocolVersion': '2025-06-18', 'capabilities': {'tools': {}, 'experimental': {'claude/channel': {}}}, 'serverInfo': {'name': 'agent-mail', 'version': '1'}}
                elif method == 'tools/list':
                    result = {'tools': [{'name': key, 'description': 'agent-mail ' + key, 'inputSchema': {'type': 'object', 'properties': {k: {'type': v} for k, v in fields.items()}, 'required': [k for k in fields if k != 'ack'], 'additionalProperties': False}} for key, fields in TOOLS.items()]}
                elif method == 'tools/call':
                    params = request['params']
                    tool = params['name']
                    if tool not in TOOLS:
                        raise ValueError('unknown tool')
                    value = client.call(tool, **tool_arguments(tool, params.get('arguments', {})))
                    result = {'content': [{'type': 'text', 'text': json.dumps(value)}]}
                else:
                    emit({'jsonrpc': '2.0', 'id': request['id'], 'error': {'code': -32601, 'message': 'method not found'}})
                    continue
                emit({'jsonrpc': '2.0', 'id': request['id'], 'result': result})
                if method == 'initialize':
                    initialized.set()
            except (KeyError, TypeError, ValueError, OSError) as exc:
                emit({'jsonrpc': '2.0', 'id': request.get('id') if isinstance(request, dict) else None, 'error': {'code': -32602, 'message': str(exc)}})
    finally:
        stopped.set()
        thread.join(timeout=61)


def main():
    parser = MailParser(prog='agent-mail', description='Durable mail for agent sessions.', epilog='Ctrl-C stops after the current operation; a second signal forces exit. Signal termination exits 128 plus the signal number.')
    parser.add_argument('--version', action='version', version='agent-mail 1 (source tree)')
    sub = parser.add_subparsers(dest='command', required=True)
    hub = sub.add_parser('hub', description='Serve the mailbox hub.', epilog='agent-mail hub --listen 127.0.0.1:47831 --state /var/lib/agent-mail')
    hub.add_argument('--listen', required=True, help='Listen address and port.')
    hub.add_argument('--state', required=True, help='Private hub state directory.')
    en = sub.add_parser('enroll', description='Enroll a host on the hub machine.', epilog='agent-mail enroll --host mac --state /var/lib/agent-mail --url http://100.100.100.11:47831')
    en.add_argument('--host', required=True, help='Unique host name.')
    en.add_argument('--state', required=True, help='Private hub state directory.')
    en.add_argument('--url', required=True, help='Hub HTTP origin for the client.')
    examples = {'send': 'send mac/editor hello', 'ask': 'ask mac/editor review', 'reply': 'reply ASK_ID done', 'cancel': 'cancel ASK_ID', 'pending': 'pending --ack', 'list': 'list', 'whoami': 'whoami', 'name': 'name editor'}
    for cmd in ('send', 'ask', 'reply', 'cancel', 'pending', 'list', 'whoami', 'name'):
        p = sub.add_parser(cmd, description='Run the ' + cmd + ' operation.', epilog='agent-mail ' + examples[cmd])
        if cmd in ('send', 'ask'):
            p.add_argument('to', help='Recipient HOST/SESSION or HOST/ALIAS.')
            p.add_argument('text', help='Message text.')
        if cmd in ('reply', 'cancel'):
            p.add_argument('id', help='Open ask ID.')
        if cmd == 'reply':
            p.add_argument('text', help='Reply text.')
        if cmd == 'pending':
            p.add_argument('--ack', action='store_true', help='Acknowledge the returned messages.')
        if cmd == 'name':
            p.add_argument('alias', help='Unique alias on this host.')
        p.add_argument('--json', action='store_true', help='Emit compact JSON.')
    sub.add_parser('mcp', description='Run the stdio MCP server.', epilog='agent-mail mcp')
    hp = sub.add_parser('hook', description='Run a Claude hook.', epilog='agent-mail hook PostToolUse')
    hp.add_argument('event', choices=('PostToolUse', 'UserPromptSubmit', 'Stop'), help='Claude hook event.')
    if len(sys.argv) == 1:
        parser.print_help()
        return
    args = parser.parse_args()
    if args.command == 'enroll':
        enroll(args)
    elif args.command == 'hub':
        address, port = args.listen.rsplit(':', 1)
        server = MailServer((address.strip('[]'), int(port)), Store(Path(args.state)))
        try:
            server.serve_forever()
        finally:
            server.server_close()
    elif args.command == 'hook' and not config_path().exists():
        return
    else:
        client = Client()
        if args.command == 'hook':
            hook(client, args.event)
        elif args.command == 'mcp':
            mcp(client)
        else:
            fields = {key: value for key, value in vars(args).items() if key not in ('command', 'json')}
            result = client.call(args.command, **fields)
            print(json.dumps(result, indent=None if args.json else 2))


class Interrupted(BaseException):
    def __init__(self, signum):
        self.signum = signum


def interrupt(signum, frame):
    signal.signal(signum, signal.SIG_DFL)
    raise Interrupted(signum)


if __name__ == '__main__':
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(sig, interrupt)
    try:
        main()
    except Interrupted as error:
        print('agent-mail: interrupted; saved data is retained', file=sys.stderr)
        signal.signal(error.signum, signal.SIG_DFL)
        os.kill(os.getpid(), error.signum)
    except (OSError, ValueError, KeyError) as error:
        print(f'agent-mail: {error}', file=sys.stderr)
        sys.exit(1)
