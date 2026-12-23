"""Run provider switching and protocol tests without SwiftUI or the system Keychain."""
from pathlib import Path
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import threading
import shutil
import subprocess
import unittest

HERE = Path(__file__).resolve().parent
AGENT = HERE.parent / 'ios/WPA/Agent'


class AgentModelTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('swift'), 'Swift interpreter unavailable')
    def test_model_settings(self):
        sources = [*sorted((AGENT / 'Models').glob('*.swift')),
                   AGENT / 'Storage/AgentConfigStore.swift', AGENT / 'Storage/AgentSessionStore.swift',
                   AGENT / 'Runtime/AgentTool.swift',
                   AGENT / 'Runtime/AgentLLMErrorParser.swift', AGENT / 'Runtime/AgentLLMClient.swift',
                   HERE / 'agent_model_tests.swift']
        program = '\n'.join(p.read_text(encoding='utf-8') for p in sources)
        program = program.replace('import SwiftUI', '').replace(': ObservableObject', '').replace('@Published ', '')
        program = program.replace('import UIKit', '').replace('UIApplication.willEnterForegroundNotification',
                                                             'Notification.Name("foreground")')
        program = program.replace('await session.reset()', 'session.reset {}')
        # swift-corelibs-foundation lacks URLSession.bytes. The loopback server exercises non-SSE requests.
        start = program.index('        let (bytes, resp) = try await session.bytes')
        end = program.index('    private func parseNonStreamingResponse', start)
        program = program[:start] + '        fatalError("unexpected SSE")\n    }\n' + program[end:]
        requests = []

        class Handler(BaseHTTPRequestHandler):
            def reply(self, status, obj):
                self.send_response(status)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(json.dumps(obj).encode())

            def do_GET(self):
                requests.append((self.path, self.headers.get('Authorization'), {}))
                self.reply(200, {'data': [{'id': 'local'}, {'id': ' local '}, {}, {'id': ''}]})

            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                requests.append((self.path, self.headers.get('Authorization'), body))
                if body['model'] == 'local' and 'reasoning_effort' in body:
                    self.reply(400, {'error': {'code': 'unsupported_parameter', 'param': 'reasoning_effort'}})
                elif body['model'] == 'summary-cut':
                    self.reply(200, {'choices': [{'finish_reason': 'length', 'message': {'content': 'partial'}}]})
                elif body['model'] == 'summary-retry' and 'reasoning_effort' in body:
                    self.reply(400, {'error': {'message': 'unsupported reasoning_effort'}})
                elif body['model'] in ('missing', 'summary-retry'):
                    self.reply(404, {'error': {'message': 'Model not found'}})
                else:
                    self.reply(200, {'choices': [{'message': {'content': 'ok'}}]})

        with HTTPServer(('127.0.0.1', 0), Handler) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                program = program.replace('TEST_PORT', str(server.server_port))
                subprocess.run(['swift', '-swift-version', '5', '-'], input=program.encode(), check=True, timeout=90)
            finally:
                server.shutdown()
                thread.join()
        summaries = requests[6:]
        self.assertEqual(len(summaries), 12)
        self.assertEqual([r[2]['model'] for r in summaries[:4]], ['summary-cut', 'summary-retry', 'summary-retry', 'missing'])
        requests = requests[:6]
        self.assertEqual([r[0] for r in requests], ['/v1/models'] + ['/v1/chat/completions'] * 5)
        self.assertEqual([r[1] for r in requests], [None] * 4 + ['Bearer test'] * 2)
        _, first, retry, cached, primary, fallback = [r[2] for r in requests]
        self.assertEqual(first.pop('reasoning_effort'), 'medium')
        self.assertEqual(first, retry)
        self.assertEqual(retry, cached)
        self.assertEqual(primary['model'], 'missing')
        self.assertEqual(fallback['model'], 'deepseek-flash')
        self.assertNotIn('temperature', fallback)
        self.assertEqual(fallback['thinking'], {'type': 'enabled'})
        self.assertEqual(fallback['reasoning_effort'], 'max')
        self.assertNotIn('reasoning_content', primary['messages'][0])
        self.assertEqual(fallback['messages'][0]['reasoning_content'], 'history')
        self.assertEqual(fallback['messages'][0]['tool_calls'][0]['id'], 'call')
