"""Exercise the standalone assembly server without a TCP listener."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import platform
import socket
import subprocess as sp
import tempfile
import threading
import time
import unittest

from bench import HERE, frame


def encode(value):
    return json.dumps(value, separators=(',', ':'), ensure_ascii=False).encode()


def reply(status, value):
    body = encode(value)
    return (f'HTTP/1.1 {status}\r\nContent-Type: application/json\r\n'
            f'Content-Length: {len(body)}\r\n\r\n').encode() + body


@unittest.skipUnless(platform.system() == 'Darwin' and platform.machine() == 'arm64',
                     'Darwin ARM64 assembly')
class ServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.exe = Path(cls.temp.name) / 'server'
        sp.run(['clang', '-arch', 'arm64', HERE / 'async_pg/server.s', '-o', cls.exe], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    @contextmanager
    def server(self, code=0):
        client, server = socket.socketpair()
        client.settimeout(5)
        server.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 2048)
        with server:
            proc = sp.Popen([self.exe], pass_fds=(server.fileno(),),
                            env=dict(os.environ, TODO_PAIR_FDS=str(server.fileno())))
        try:
            with client:
                yield client
            self.assertEqual(proc.wait(timeout=5), code)
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()

    def test_fragmented_crud_and_pipelined_suffix(self):
        with self.server() as client:
            path = '/todos/65535'
            title = 'two "lines"\n\\ 🌍'
            row = dict(id=65535, title=title, done=False)
            req = frame('POST', path, encode(dict(title=title)))
            for part in (req[:1], req[1:12], req[12:-3], req[-3:]):
                client.sendall(part)
                time.sleep(.002)
            client.sendall(frame('PATCH', path, encode(dict(done=True))) +
                           frame('PATCH', path, encode(dict(done=False))) +
                           frame('DELETE', path) + frame('GET', path))
            client.shutdown(socket.SHUT_WR)
            expected = (reply('201 Created', row) + reply('200 OK', dict(row, done=True)) +
                        reply('200 OK', row) + reply('200 OK', None) +
                        reply('404 Not Found', dict(error=True)))
            with client.makefile('rb') as stream:
                self.assertEqual(stream.read(), expected)

    def test_backpressure_and_maximum_escaped_title(self):
        with self.server() as client:
            path = '/todos/619'
            title = '\\' * 256
            row = dict(id=619, title=title, done=False)
            req = (frame('POST', path, encode(dict(title=title))) +
                   frame('GET', path) * 1024 + frame('DELETE', path))
            expected = (reply('201 Created', row) + reply('200 OK', row) * 1024 +
                        reply('200 OK', None))

            def send():
                client.sendall(req)
                client.shutdown(socket.SHUT_WR)

            writer = threading.Thread(target=send)
            writer.start()
            time.sleep(.03)
            with client.makefile('rb') as stream:
                self.assertEqual(stream.read(), expected)
            writer.join(timeout=5)
            self.assertFalse(writer.is_alive())

    def test_invalid_or_unfinished_streams_fail_the_control(self):
        for req in (frame('GET', '/todos/65536'), frame('GET', '/todos/0'),
                    frame('POST', '/todos/1', encode(dict(title='x' * 257))),
                    frame('POST', '/todos/2', b'{"title":"bad\\q"}'),
                    frame('GET', '/todos/1')[:-2]):
            with self.subTest(req=req), self.server(code=1) as client:
                client.sendall(req)
                client.shutdown(socket.SHUT_WR)
                self.assertEqual(client.recv(1), b'')


if __name__ == '__main__':
    unittest.main()
