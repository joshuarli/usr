import json
import io
import os
import queue
import shutil
import signal
import socket
import stat
import subprocess
import tempfile
import time
import threading
import tomllib
import unittest
import urllib.error
import urllib.request
from email.message import Message
from pathlib import Path
from unittest import mock
from concurrent.futures import ThreadPoolExecutor

import mail

ROOT = Path(__file__).resolve().parents[2]
MAIL = ROOT / 'dotfiles/base/.local/bin/agent-mail'
CHECK = ROOT / 'dotfiles/base/.local/bin/agent-mail-check'
WAKEUP = {
    'claude': 'hooks',
    'codex': 'hooks',
    'pi': 'extension',
    'opencode': 'poll',
    'devin': 'unregistered',
    'antigravity': 'unregistered',
    'copilot': 'unregistered',
    'fx': 'unregistered',
    'muse': 'unregistered',
}
NOT_HARNESSES = {'pi-subagent-bridge', 'opencode-go', 'devin-free', 'deepseek', 'openrouter'}


class ServerTests(unittest.TestCase):
    def test_hub_binds_without_a_reverse_dns_lookup(self):
        with tempfile.TemporaryDirectory() as root, mock.patch('socket.getfqdn', side_effect=AssertionError('reverse DNS')):
            server = mail.MailServer(('127.0.0.1', 0), mail.Store(Path(root) / 'hub'))
            self.addCleanup(server.server_close)
            self.assertEqual(server.server_name, '127.0.0.1')
            self.assertEqual(server.server_port, server.server_address[1])


class HelpTests(unittest.TestCase):
    def test_top_level_help_ends_with_the_owned_tool_footer_and_subcommands_do_not(self):
        env = {'PATH': os.environ['PATH'], 'HOME': os.environ.get('HOME', '/nonexistent')}
        for flag in ('-h', '--help'):
            out = subprocess.run([str(MAIL), flag], env=env, text=True, capture_output=True, check=True).stdout
            self.assertTrue(out.endswith('Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md\n'))
            self.assertEqual(out.count('Maintained by Joshua Li: https://github.com/joshuarli/usr'), 1)
        sub = subprocess.run([str(MAIL), 'send', '--help'], env=env, text=True, capture_output=True, check=True).stdout
        self.assertNotIn('Maintained by', sub)


class UnenrolledTests(unittest.TestCase):
    def test_hooks_are_silent_and_mcp_fails_on_an_unenrolled_host(self):
        with tempfile.TemporaryDirectory() as config:
            env = {'PATH': os.environ['PATH'], 'HOME': config, 'XDG_CONFIG_HOME': config, 'AGENT_MAIL_SESSION': 'probe'}
            for event in ('PostToolUse', 'UserPromptSubmit', 'Stop'):
                done = subprocess.run([str(MAIL), 'hook', event], env=env, input='{}', text=True, capture_output=True)
                self.assertEqual((done.returncode, done.stdout, done.stderr), (0, '', ''))
            done = subprocess.run([str(MAIL), 'pending'], env=env, text=True, capture_output=True)
            self.assertNotEqual(done.returncode, 0)
            self.assertIn('host.json', done.stderr)


class SlowWriteTests(unittest.TestCase):
    def test_read_reports_a_busy_store_after_repeated_commits(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = mail.Store(Path(tmp))
            def changing_store(host, data):
                store.mutate(lambda: None)
                return []
            with mock.patch.object(store, 'handle', side_effect=changing_store) as handle:
                with self.assertRaises(mail.ReadConflict):
                    store.read('host', {'op': 'pending', 'identity': 'host/recipient'})
                self.assertEqual(handle.call_count, 8)

    def test_pending_uses_one_committed_view_across_concurrent_writes(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = mail.Store(Path(tmp))
            send = {'op': 'send', 'identity': 'host/sender', 'to': 'host/recipient', 'text': 'old'}
            pending = {'op': 'pending', 'identity': 'host/recipient'}
            store.mutate(lambda: store.handle('host', send))
            entered = threading.Event()
            release = threading.Event()
            result = queue.Queue()
            read_json = store.read_json

            def pause_after_cursor(path, default):
                value = read_json(path, default)
                if path.name == 'cursor.json' and threading.current_thread() is reader and not entered.is_set():
                    entered.set()
                    if not release.wait(5):
                        raise TimeoutError('reader was not released')
                return value

            def read():
                try:
                    result.put(store.read('host', pending))
                except Exception as exc:
                    result.put(exc)

            with mock.patch.object(store, 'read_json', side_effect=pause_after_cursor):
                reader = threading.Thread(target=read)
                reader.start()
                try:
                    self.assertTrue(entered.wait(5))
                    store.mutate(lambda: store.handle('host', {**pending, 'ack': True}))
                    store.mutate(lambda: store.handle('host', {**send, 'text': 'new'}))
                finally:
                    release.set()
                    reader.join(timeout=5)
                self.assertFalse(reader.is_alive())
                self.assertEqual([message['text'] for message in result.get_nowait()], ['new'])

    def test_pending_does_not_wait_for_a_slow_send(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            store = mail.Store(root)
            mail.write_json(root / 'hosts.json', {'host': 'token'})
            server = mail.MailServer(('127.0.0.1', 0), store)
            serving = threading.Thread(target=server.serve_forever)
            serving.start()
            entered = threading.Event()
            actual_fsync = os.fsync
            sender_result = queue.Queue()
            fsync_count = 0

            def slow_fsync(fd):
                nonlocal fsync_count
                fsync_count += 1
                if fsync_count == 2:
                    entered.set()
                    time.sleep(10.5)
                actual_fsync(fd)

            def send():
                request = urllib.request.Request(
                    f'http://127.0.0.1:{server.server_port}/command',
                    data=json.dumps({'op': 'send', 'identity': 'host/sender', 'to': 'host/recipient', 'text': 'hello'}).encode(),
                    headers={'Authorization': 'Bearer token'},
                )
                try:
                    with urllib.request.urlopen(request, timeout=20) as response:
                        sender_result.put(json.load(response))
                except Exception as exc:
                    sender_result.put(exc)

            try:
                with mock.patch.object(mail.os, 'fsync', side_effect=slow_fsync):
                    writer = threading.Thread(target=send)
                    writer.start()
                    try:
                        self.assertTrue(entered.wait(5))
                        def pending():
                            request = urllib.request.Request(
                                f'http://127.0.0.1:{server.server_port}/pending?identity=host%2Frecipient',
                                headers={'Authorization': 'Bearer token'},
                            )
                            with urllib.request.urlopen(request, timeout=2) as response:
                                return json.load(response)['result']
                        with ThreadPoolExecutor(max_workers=3) as readers:
                            self.assertEqual(list(readers.map(lambda _: pending(), range(3))), [[], [], []])
                    finally:
                        writer.join(timeout=20)
                    self.assertFalse(writer.is_alive())
                    self.assertEqual(sender_result.get_nowait()['result']['text'], 'hello')
                    self.assertEqual([item['text'] for item in pending()], ['hello'])
                    saved_count = fsync_count
                    for op in ('whoami', 'list', 'open_asks'):
                        request = urllib.request.Request(
                            f'http://127.0.0.1:{server.server_port}/command',
                            data=json.dumps({'op': op, 'identity': 'host/recipient'}).encode(),
                            headers={'Authorization': 'Bearer token'},
                        )
                        with urllib.request.urlopen(request, timeout=2) as response:
                            self.assertIn('result', json.load(response))
                    self.assertEqual(fsync_count, saved_count)
            finally:
                server.shutdown()
                serving.join()
                server.server_close()


class ClientRetryTests(unittest.TestCase):
    def test_only_unacknowledged_reads_retry_timeout(self):
        with mock.patch.object(mail, 'config', return_value={'host': 'host', 'url': 'http://example.test', 'token': 'token'}), mock.patch.object(mail, 'session_name', return_value='session'):
            client = mail.Client()
        reads = [('pending', {}), ('pending', {'ack': False}), ('list', {}), ('whoami', {}), ('open_asks', {})]
        writes = [('pending', {'ack': True}), ('send', {'to': 'host/other', 'text': 'hello'}), ('ask', {'to': 'host/other', 'text': 'question'}), ('reply', {'id': 'id', 'text': 'answer'}), ('cancel', {'id': 'id'}), ('name', {'alias': 'alias'})]
        for op, fields in reads:
            with self.subTest(op=op, fields=fields), mock.patch.object(mail.urllib.request, 'urlopen', side_effect=[TimeoutError('slow'), io.BytesIO(b'{"result":[]}')]) as urlopen:
                self.assertEqual(client.call(op, **fields), [])
                self.assertEqual(urlopen.call_count, 2)
                self.assertTrue(all(call.kwargs['timeout'] == 30 for call in urlopen.call_args_list))
        for op, fields in writes:
            with self.subTest(op=op, fields=fields), mock.patch.object(mail.urllib.request, 'urlopen', side_effect=TimeoutError('slow')) as urlopen:
                with self.assertRaises(TimeoutError):
                    client.call(op, **fields)
                self.assertEqual(urlopen.call_count, 1)
                self.assertEqual(urlopen.call_args.kwargs['timeout'], 30)

    def test_busy_store_retries_reads_but_not_writes(self):
        with mock.patch.object(mail, 'config', return_value={'host': 'host', 'url': 'http://example.test', 'token': 'token'}), mock.patch.object(mail, 'session_name', return_value='session'):
            client = mail.Client()
        def busy():
            return urllib.error.HTTPError('http://example.test', 503, 'busy', Message(), io.BytesIO(b'{"error":"busy"}'))
        with mock.patch.object(mail.urllib.request, 'urlopen', side_effect=[busy(), io.BytesIO(b'{"result":[]}')]) as urlopen:
            self.assertEqual(client.call('pending'), [])
            self.assertEqual(urlopen.call_count, 2)
        with mock.patch.object(mail.urllib.request, 'urlopen', side_effect=busy()) as urlopen:
            with self.assertRaisesRegex(ValueError, 'busy'):
                client.call('send', to='host/recipient', text='hello')
            self.assertEqual(urlopen.call_count, 1)


class MailTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / 'home'
        self.home.mkdir()
        self.state = self.root / 'hub'
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            self.port = sock.getsockname()[1]
        self.url = f'http://127.0.0.1:{self.port}'
        self.env = {**os.environ, 'HOME': str(self.home), 'XDG_CONFIG_HOME': str(self.home / '.config'), 'XDG_STATE_HOME': str(self.home / '.local/state'), 'AGENT_MAIL_SESSION': 'sender'}
        self.run_mail('enroll', '--state', str(self.state), '--host', 'host', '--url', self.url)
        config = self.home / '.config/agent-mail'
        config.mkdir(parents=True, mode=0o700)
        (config / 'host.json').write_bytes((self.state / 'enrollments/host.json').read_bytes())
        (config / 'host.json').chmod(0o600)
        self.start_hub()
        self.addCleanup(self.stop_hub)

    def run_mail(self, *args, session='sender', check=True):
        env = {**self.env, 'AGENT_MAIL_SESSION': session}
        return subprocess.run([str(MAIL), *args], env=env, text=True, capture_output=True, check=check)

    def result(self, *args, session='sender'):
        return json.loads(self.run_mail(*args, '--json', session=session).stdout)

    def start_hub(self):
        self.hub = subprocess.Popen([str(MAIL), 'hub', '--listen', f'127.0.0.1:{self.port}', '--state', str(self.state)], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        for _ in range(100):
            try:
                with socket.create_connection(('127.0.0.1', self.port), timeout=.1):
                    return
            except OSError as exc:
                if self.hub.poll() is not None:
                    assert self.hub.stderr is not None
                    raise AssertionError(self.hub.stderr.read().decode()) from exc
                time.sleep(.05)
        raise AssertionError('hub did not start')

    def stop_hub(self):
        if self.hub.poll() is None:
            self.hub.terminate()
        self.hub.communicate(timeout=5)

    def test_hub_interrupt_keeps_saved_mail(self):
        self.result('send', 'host/recipient', 'saved')
        self.hub.send_signal(signal.SIGINT)
        _, stderr = self.hub.communicate(timeout=5)
        self.assertEqual(self.hub.returncode, -signal.SIGINT)
        self.assertIn(b'interrupted', stderr)
        self.start_hub()
        self.assertEqual(self.result('pending', session='recipient')[0]['text'], 'saved')

    def test_store_forward_restart_and_ack(self):
        self.result('send', 'host/recipient', 'offline')
        self.stop_hub()
        self.start_hub()
        messages = self.result('pending', '--ack', session='recipient')
        self.assertEqual([m['text'] for m in messages], ['offline'])
        self.assertEqual(self.result('pending', '--ack', session='recipient'), [])
        self.assertEqual(self.result('pending', session='sender'), [])

    def test_ask_reply_cancel_stop_and_hooks(self):
        ask = self.result('ask', 'host/recipient', 'question')
        stop = json.loads(self.run_mail('hook', 'Stop', session='recipient').stdout)
        self.assertIn('question', stop['reason'])
        hook = json.loads(self.run_mail('hook', 'PostToolUse', session='recipient').stdout)
        self.assertIn('question', hook['hookSpecificOutput']['additionalContext'])
        state = self.home / '.local/state/agent-mail'
        self.assertEqual(stat.S_IMODE(state.stat().st_mode), 0o700)
        for path in state.iterdir():
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(self.run_mail('hook', 'UserPromptSubmit', session='recipient').stdout.strip(), '')
        self.result('reply', ask['id'], 'answer', session='recipient')
        self.assertEqual(self.run_mail('hook', 'Stop', session='recipient').stdout.strip(), '')
        self.assertEqual(self.result('pending', session='sender')[0]['text'], 'answer')
        ask2 = self.result('ask', 'host/recipient', 'cancel me')
        self.result('cancel', ask2['id'])
        self.assertEqual(self.run_mail('hook', 'Stop', session='recipient').stdout.strip(), '')
        hook = json.loads(self.run_mail('hook', 'UserPromptSubmit', session='recipient').stdout)
        self.assertIn('cancel me', hook['hookSpecificOutput']['additionalContext'])
        self.assertEqual(self.run_mail('hook', 'PostToolUse', session='recipient').stdout.strip(), '')

    def test_alias_and_recovery(self):
        self.result('name', 'editor', session='recipient')
        self.assertNotEqual(self.run_mail('name', 'editor', session='other', check=False).returncode, 0)
        self.result('send', 'host/editor', 'alias message')
        self.assertEqual(self.result('pending', '--ack', session='recipient')[0]['text'], 'alias message')
        self.stop_hub()
        message = {'id': 'recovered', 'from': 'host/sender', 'to': 'host/recipient', 'type': 'ask', 'text': 'recover me', 'time': 0}
        ask = {'from': 'host/sender', 'to': 'host/recipient', 'text': 'recover me', 'status': 'open'}
        path = self.state / 'transaction.json'
        path.write_text(json.dumps({'id': 'recovered', 'ask': ask, 'message': message}))
        path.chmod(0o600)
        self.start_hub()
        self.assertIn('recover me', self.run_mail('hook', 'Stop', session='recipient').stdout)
        self.assertEqual([m['text'] for m in self.result('pending', '--ack', session='recipient')], ['recover me'])
        self.result('reply', 'recovered', 'recovered reply', session='recipient')
        self.assertEqual([m['text'] for m in self.result('pending', '--ack')], ['recovered reply'])

    def test_auth_permissions_and_host_boundary(self):
        cfg = json.loads((self.home / '.config/agent-mail/host.json').read_text())
        for token in ('', 'wrong', cfg['token']):
            request = urllib.request.Request(self.url + '/pending?identity=other%2Fsession', headers={'Authorization': 'Bearer ' + token})
            with self.assertRaises(urllib.error.HTTPError) as caught:
                urllib.request.urlopen(request)
            self.assertEqual(caught.exception.code, 403 if token == cfg['token'] else 401)
            caught.exception.close()
        with self.assertRaises(urllib.error.HTTPError) as caught:
            urllib.request.urlopen(self.url + '/pending?identity=host%2Fsender')
        self.assertEqual(caught.exception.code, 401)
        caught.exception.close()
        request = urllib.request.Request(self.url + '/command', data=json.dumps({'op': 'whoami', 'identity': 'other/session'}).encode(), headers={'Authorization': 'Bearer ' + cfg['token']})
        with self.assertRaises(urllib.error.HTTPError) as caught:
            urllib.request.urlopen(request)
        self.assertEqual(caught.exception.code, 403)
        caught.exception.close()
        self.result('send', 'host/recipient', 'private')
        for path in self.state.rglob('*'):
            mode = stat.S_IMODE(path.stat().st_mode)
            self.assertEqual(mode, 0o700 if path.is_dir() else 0o600, str(path))

    def test_ancestor_sessions_route_separately(self):
        executable = self.root / 'claude'
        source = self.root / 'claude.c'
        source.write_text('''#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
int main(void) {
    char command[128];
    while (fgets(command, sizeof(command), stdin)) {
        command[strcspn(command, "\\n")] = 0;
        pid_t pid = fork();
        if (pid == 0) { execl(getenv("MAIL"), "agent-mail", command, "--json", (char *)0); _exit(127); }
        if (pid < 0 || waitpid(pid, 0, 0) < 0) return 1;
    }
    return 0;
}
''')
        subprocess.run(['cc', '-o', str(executable), str(source)], check=True, capture_output=True)
        env = dict(self.env, MAIL=str(MAIL))
        del env['AGENT_MAIL_SESSION']
        sessions = [subprocess.Popen([str(executable)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env, bufsize=1) for _ in range(2)]
        try:
            for process in sessions:
                assert process.stdin is not None
                process.stdin.write('whoami\n')
                process.stdin.flush()
            addresses = []
            for process in sessions:
                assert process.stdout is not None
                addresses.append(json.loads(process.stdout.readline())['identity'])
            self.assertNotEqual(*addresses)
            self.result('send', addresses[0], 'first')
            self.result('send', addresses[1], 'second')
            for process in sessions:
                assert process.stdin is not None
                process.stdin.write('pending\n')
                process.stdin.flush()
            results = []
            for process in sessions:
                assert process.stdout is not None
                results.append([item['text'] for item in json.loads(process.stdout.readline())])
            self.assertEqual(results, [['first'], ['second']])
        finally:
            for process in sessions:
                process.communicate(timeout=5)

    def test_mcp(self):
        proc = subprocess.Popen([str(MAIL), 'mcp'], env={**self.env, 'AGENT_MAIL_SESSION': 'recipient'}, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
        assert proc.stdin is not None
        assert proc.stdout is not None
        assert proc.stderr is not None
        stdin = proc.stdin
        stdout = proc.stdout
        self.addCleanup(lambda: proc.poll() is None and proc.kill())
        received = queue.Queue()
        def read_output():
            for line in stdout:
                received.put(json.loads(line))
        reader = threading.Thread(target=read_output)
        reader.start()
        notifications = []
        def call(number, method, params=None):
            stdin.write(json.dumps({'jsonrpc': '2.0', 'id': number, 'method': method, 'params': params or {}}) + '\n')
            stdin.flush()
            while True:
                result = received.get(timeout=10)
                if result.get('id') == number:
                    return result['result']
                notifications.append(result)
        initialized = call(1, 'initialize', {'protocolVersion': '2025-06-18', 'capabilities': {}, 'clientInfo': {'name': 'test', 'version': '1'}})
        self.assertIn('claude/channel', initialized['capabilities']['experimental'])
        names = {item['name'] for item in call(2, 'tools/list')['tools']}
        self.assertEqual(names, {'send', 'ask', 'reply', 'pending', 'whoami', 'list'})
        self.assertIn('host/recipient', json.dumps(call(3, 'tools/call', {'name': 'whoami', 'arguments': {}})))
        self.assertIn('host/recipient', json.dumps(call(4, 'tools/call', {'name': 'list', 'arguments': {}})))
        def tool(number, tool_name, arguments):
            result = call(number, 'tools/call', {'name': tool_name, 'arguments': arguments})
            return json.loads(result['content'][0]['text'])
        tool(5, 'send', {'to': 'host/sender', 'text': 'from mcp'})
        question = tool(6, 'ask', {'to': 'host/sender', 'text': 'mcp question'})
        self.result('reply', question['id'], 'mcp answer', session='sender')
        incoming = self.result('ask', 'host/recipient', 'reply by mcp')
        tool(7, 'reply', {'id': incoming['id'], 'text': 'mcp reply'})
        pending = tool(8, 'pending', {})
        self.assertEqual({m['text'] for m in pending}, {'mcp answer', 'reply by mcp'})
        deadline = time.monotonic() + 8
        while len(notifications) < 2 and time.monotonic() < deadline:
            notifications.append(received.get(timeout=8))
        self.assertEqual(len(notifications), 2)
        self.assertEqual({n['method'] for n in notifications}, {'notifications/claude/channel'})
        self.assertEqual({json.loads(n['params']['content'])['text'] for n in notifications}, {'mcp answer', 'reply by mcp'})
        with self.assertRaises(queue.Empty):
            received.get(timeout=3.5)
        proc.stdin.close()
        proc.wait(timeout=5)
        reader.join(timeout=5)
        proc.stdout.close()
        proc.stderr.close()

    def test_mcp_rejects_arguments_outside_the_advertised_schema(self):
        proc = subprocess.Popen([str(MAIL), 'mcp'], env={**self.env, 'AGENT_MAIL_SESSION': 'recipient'}, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
        assert proc.stdin is not None and proc.stdout is not None
        stdin, stdout = proc.stdin, proc.stdout
        self.addCleanup(lambda: proc.poll() is None and proc.kill())
        def call(number, name, arguments):
            stdin.write(json.dumps({'jsonrpc': '2.0', 'id': number, 'method': 'tools/call', 'params': {'name': name, 'arguments': arguments}}) + '\n')
            stdin.flush()
            while True:
                message = json.loads(stdout.readline())
                if message.get('id') == number:
                    return message
        proc.stdin.write(json.dumps({'jsonrpc': '2.0', 'id': 0, 'method': 'initialize', 'params': {}}) + '\n')
        proc.stdin.flush()
        json.loads(proc.stdout.readline())
        incoming = self.result('ask', 'host/recipient', 'still open')
        cases = [
            ('whoami', {'op': 'cancel', 'id': incoming['id']}),
            ('send', {'to': 'host/sender', 'text': 'spoofed', 'identity': 'host/other'}),
            ('send', {'to': 5, 'text': 'typed'}),
            ('send', {'to': 'host/sender'}),
            ('pending', {'ack': 'yes'}),
            ('pending', {'ack': 1}),
            ('reply', {'id': incoming['id'], 'text': None}),
        ]
        for number, (name, arguments) in enumerate(cases, 1):
            with self.subTest(name=name, arguments=arguments):
                response = call(number, name, arguments)
                self.assertEqual(response.get('error', {}).get('code'), -32602, response)
        self.assertEqual([m['text'] for m in self.result('pending', session='sender')], [])
        self.assertEqual(self.result('pending', session='recipient')[0]['text'], 'still open')
        self.assertEqual(json.loads(call(99, 'pending', {'ack': False})['result']['content'][0]['text'])[0]['text'], 'still open')
        proc.stdin.close()
        proc.wait(timeout=5)
        proc.stdout.close()

    def command_path(self):
        launcher = self.root / 'bin'
        launcher.mkdir(exist_ok=True)
        for tool in (MAIL, CHECK):
            if not (launcher / tool.name).exists():
                (launcher / tool.name).symlink_to(tool)
        return str(launcher) + os.pathsep + os.environ['PATH']

    def run_check(self, *args, session='recipient'):
        env = {**self.env, 'AGENT_MAIL_SESSION': session, 'PATH': self.command_path()}
        return subprocess.run(['/bin/sh', str(CHECK), *args], env=env, text=True, capture_output=True)

    def test_check_reports_pending_mail_by_exit_status_and_acks_on_request(self):
        done = self.run_check()
        self.assertEqual((done.returncode, done.stdout, done.stderr), (0, '[]\n', ''))
        self.result('send', 'host/recipient', 'wake up')
        for _ in range(2):
            done = self.run_check()
            self.assertEqual((done.returncode, done.stderr), (3, ''))
            self.assertEqual([m['text'] for m in json.loads(done.stdout)], ['wake up'])
        done = self.run_check('--ack')
        self.assertEqual((done.returncode, [m['text'] for m in json.loads(done.stdout)]), (3, ['wake up']))
        self.assertEqual((self.run_check().returncode, self.run_check('--ack').stdout), (0, '[]\n'))
        self.assertEqual(self.result('pending', session='recipient'), [])

    def test_check_fails_with_status_one_when_agent_mail_fails_and_two_for_bad_options(self):
        with tempfile.TemporaryDirectory() as config:
            env = {'PATH': self.command_path(), 'HOME': config, 'XDG_CONFIG_HOME': config, 'AGENT_MAIL_SESSION': 'probe'}
            done = subprocess.run(['/bin/sh', str(CHECK)], env=env, text=True, capture_output=True)
            self.assertEqual((done.returncode, done.stdout), (1, ''))
            self.assertIn('host.json', done.stderr)
        for args in (('--nope',), ('--ack', '--ack')):
            self.assertEqual((self.run_check(*args).returncode, self.run_check(*args).stdout), (2, ''))

    def test_every_enabled_harness_has_a_declared_wakeup_path(self):
        switches = json.loads((ROOT / 'harnesses.json').read_text())
        enabled = {name for name, on in switches.items() if on is True} - NOT_HARNESSES
        self.assertEqual(sorted(enabled - set(WAKEUP)), [], 'declare how each new harness wakes for mail')

    def fire_registered_hook(self, harness, hooks, event, session):
        found = [h['command'] for group in hooks[event] for h in group['hooks'] if f'agent-mail hook {event}' in h['command']]
        self.assertEqual(len(found), 1, f'{harness} {event}')
        env = {**self.env, 'AGENT_MAIL_SESSION': session, 'PATH': self.command_path()}
        done = subprocess.run(['/bin/sh', '-c', found[0]], env=env, input='{}', text=True, capture_output=True)
        self.assertEqual((done.returncode, done.stderr), (0, ''), f'{harness} {event}')
        return json.loads(done.stdout) if done.stdout.strip() else {}

    def test_claude_and_codex_hooks_surface_mail_through_the_registered_commands(self):
        claude = json.loads((ROOT / 'dotfiles/base/.claude/settings.json').read_text())['hooks']
        codex = tomllib.loads((ROOT / 'dotfiles/base/.codex/config.toml').read_text())['hooks']
        for harness, hooks in (('claude', claude), ('codex', codex)):
            self.assertEqual(WAKEUP[harness], 'hooks')
            with self.subTest(harness=harness):
                session = 'wake-' + harness
                self.result('send', 'host/' + session, 'queued before the prompt')
                prompt = self.fire_registered_hook(harness, hooks, 'UserPromptSubmit', session)
                self.assertEqual(prompt['hookSpecificOutput']['hookEventName'], 'UserPromptSubmit')
                self.assertIn('queued before the prompt', prompt['hookSpecificOutput']['additionalContext'])
                self.assertEqual(self.fire_registered_hook(harness, hooks, 'PostToolUse', session), {})
                self.result('send', 'host/' + session, 'arrived during the turn')
                tool = self.fire_registered_hook(harness, hooks, 'PostToolUse', session)
                self.assertEqual(tool['hookSpecificOutput']['hookEventName'], 'PostToolUse')
                self.assertEqual(tool['hookSpecificOutput']['additionalContext'].count('arrived during the turn'), 1)
                self.assertNotIn('queued before the prompt', tool['hookSpecificOutput']['additionalContext'])
                self.assertEqual(self.fire_registered_hook(harness, hooks, 'Stop', session), {})
                self.result('ask', 'host/' + session, 'still open at stop')
                stop = self.fire_registered_hook(harness, hooks, 'Stop', session)
                self.assertEqual(stop['decision'], 'block')
                self.assertIn('still open at stop', stop['reason'])

    @unittest.skipUnless(shutil.which('node'), 'node is not installed')
    def test_pi_extension_surfaces_mail_once_at_the_turn_boundary(self):
        self.assertEqual(WAKEUP['pi'], 'extension')
        self.result('send', 'host/recipient', 'queued for pi')
        env = {**self.env, 'AGENT_MAIL_SESSION': 'recipient', 'PATH': self.command_path()}
        done = subprocess.run(['node', str(ROOT / 'tools/mail/pi-wakeup.mjs'), str(ROOT / 'dotfiles/base/.pi/agent/extensions/agent-mail.js')], env=env, text=True, capture_output=True, timeout=60)
        self.assertEqual((done.returncode, done.stderr), (0, ''), done.stdout)

    def test_polling_harnesses_poll_pending_and_agent_mail_check_is_their_shell_form(self):
        self.assertEqual(WAKEUP['opencode'], 'poll')
        registered = json.loads((ROOT / 'dotfiles/base/.config/opencode/opencode.json').read_text())['mcp']['servers']['agent-mail']
        self.assertEqual(registered['command'], ['agent-mail', 'mcp'])
        row = next(line for line in (ROOT / 'docs/mail.md').read_text().splitlines() if line.startswith('| OpenCode | No hook runs'))
        for phrase in ('start of each turn', 'before reporting completion', 'pending', 'ack', 'agent-mail-check'):
            self.assertIn(phrase, row)
        self.result('send', 'host/recipient', 'poll me')
        polled = self.result('pending', session='recipient')
        self.assertEqual([m['text'] for m in polled], ['poll me'])
        self.assertEqual([m['text'] for m in json.loads(self.run_check().stdout)], ['poll me'])
        self.assertEqual(self.run_check('--ack').returncode, 3)
        self.assertEqual(self.result('pending', session='recipient'), [])


if __name__ == '__main__':
    unittest.main()
