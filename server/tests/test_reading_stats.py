import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import wpa_server as bs  # noqa: E402


class ReadingStatsServerTest(unittest.TestCase):
    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.db_path = os.path.join(self.tmpdir.name, "test.db")
        self.script_path = os.path.join(self.tmpdir.name, "wpa-reader.user.js")
        with open(self.script_path, "w", encoding="utf-8") as f:
            f.write("// ==UserScript==\n// test\n")
        self.server, self.store = bs.create_server("127.0.0.1", 0, self.db_path, self.script_path)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        if getattr(self.server, "vocab_store", None):
            self.server.vocab_store.close()
        self.store.close()
        self.tmpdir.cleanup()

    def _url(self, path: str) -> str:
        return f"http://127.0.0.1:{self.port}{path}"

    def _post_json(self, path: str, payload: dict) -> tuple[int, dict]:
        req = urllib.request.Request(
            self._url(path),
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req) as resp:
                return resp.status, json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as err:
            try:
                return err.code, json.loads(err.read().decode("utf-8"))
            finally:
                err.close()

    def _seed_book(self, title: str = "测试书籍") -> dict:
        payload = urllib.parse.urlencode(
            {
                "book_title": title,
                "chapter_title": "第1章 开始",
                "chapter_url": "https://example.com/book/1/ch1",
                "catalog_url": "https://example.com/book/1/",
                "site_name": "测试站点",
                "content_text": "正文内容",
            }
        ).encode("utf-8")
        req = urllib.request.Request(self._url("/api/sync"), data=payload, method="POST")
        with urllib.request.urlopen(req) as resp:
            self.assertEqual(resp.status, 200)
        with urllib.request.urlopen(self._url("/api/books")) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        return data["books"][0]

    def _get_book(self, book_key: str) -> dict:
        with urllib.request.urlopen(self._url("/api/books")) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        for b in data["books"]:
            if b["book_key"] == book_key:
                return b
        self.fail(f"book not found: {book_key}")

    def test_schema_idempotent_and_default_fields(self):
        self.store._init_schema()
        book = self._seed_book()
        self.assertEqual(book["read_seconds"], 0)
        self.assertEqual(book["started_at"], 0)
        self.assertEqual(book["finished_at"], 0)

    def test_sessions_accumulate_idempotent_and_earliest_started_at(self):
        book = self._seed_book()
        bk = book["book_key"]

        status, res = self._post_json(
            "/api/reading/sessions",
            {
                "sessions": [
                    {
                        "session_id": "s-1",
                        "book_key": bk,
                        "source": "ios_epub",
                        "started_at": 1700001000,
                        "ended_at": 1700001200,
                        "duration_sec": 200,
                    },
                    {
                        "session_id": "s-2",
                        "book_key": bk,
                        "source": "ios_epub",
                        "started_at": 1700001200,
                        "ended_at": 1700001210,
                        "duration_sec": 10,
                    },
                ]
            },
        )
        self.assertEqual(status, 200)
        self.assertEqual(res, {"ok": True, "accepted": 2, "duplicate": 0, "ignored": 0})

        updated = self._get_book(bk)
        self.assertEqual(updated["read_seconds"], 210)
        self.assertEqual(updated["started_at"], 1700001000)

        # 重复发送 s-1 幂等跳过，并补传更早的 s-0
        status, res = self._post_json(
            "/api/reading/sessions",
            {
                "sessions": [
                    {
                        "session_id": "s-1",
                        "book_key": bk,
                        "source": "ios_epub",
                        "started_at": 1700001000,
                        "ended_at": 1700001200,
                        "duration_sec": 200,
                    },
                    {
                        "session_id": "s-0",
                        "book_key": bk,
                        "source": "ios_txt",
                        "started_at": 1700000500,
                        "ended_at": 1700000700,
                        "duration_sec": 200,
                    },
                    {
                        "session_id": "s-3",
                        "book_key": bk,
                        "source": "ios_listen",
                        "started_at": 1700002000,
                        "ended_at": 1700002060,
                        "duration_sec": 60,
                    },
                ]
            },
        )
        self.assertEqual(status, 200)
        self.assertEqual(res, {"ok": True, "accepted": 2, "duplicate": 1, "ignored": 0})

        updated = self._get_book(bk)
        self.assertEqual(updated["read_seconds"], 470)
        self.assertEqual(updated["started_at"], 1700000500)

    def test_sessions_validation_and_limits(self):
        book = self._seed_book()
        bk = book["book_key"]

        bad_items = [
            "not-a-dict",
            {"session_id": "", "book_key": bk, "started_at": 10, "ended_at": 20, "duration_sec": 10},
            {"session_id": "b1", "book_key": "missing", "started_at": 10, "ended_at": 20, "duration_sec": 10},
            {"session_id": "b2", "book_key": bk, "started_at": 10, "ended_at": 20, "duration_sec": 0},
            {"session_id": "b3", "book_key": bk, "started_at": 10, "ended_at": 14411, "duration_sec": 14401},
            {"session_id": "b4", "book_key": bk, "started_at": 10, "ended_at": 20, "duration_sec": True},
            {"session_id": "b5", "book_key": bk, "started_at": 30, "ended_at": 20, "duration_sec": 10},
            {"session_id": "b6", "book_key": bk, "started_at": False, "ended_at": 20, "duration_sec": 10},
            {"session_id": "b7", "book_key": bk, "started_at": 10.5, "ended_at": 20, "duration_sec": 10},
        ]
        status, res = self._post_json("/api/reading/sessions", {"sessions": bad_items})
        self.assertEqual(status, 200)
        self.assertEqual(res, {"ok": True, "accepted": 0, "duplicate": 0, "ignored": len(bad_items)})
        self.assertEqual(self._get_book(bk)["read_seconds"], 0)

        # 非列表 / 超出 200 条返回 400
        status, res = self._post_json("/api/reading/sessions", {"sessions": "bad"})
        self.assertEqual(status, 400)
        self.assertFalse(res["ok"])

        too_many = [
            {
                "session_id": f"m-{i}",
                "book_key": bk,
                "started_at": 100,
                "ended_at": 110,
                "duration_sec": 10,
            }
            for i in range(201)
        ]
        status, res = self._post_json("/api/reading/sessions", {"sessions": too_many})
        self.assertEqual(status, 400)
        self.assertFalse(res["ok"])

    def test_finished_at_lifecycle_and_delete_cleanup(self):
        book = self._seed_book()
        bk = book["book_key"]

        # 先记录 200s 阅读时长
        self._post_json(
            "/api/reading/sessions",
            {
                "sessions": [
                    {
                        "session_id": "fin-1",
                        "book_key": bk,
                        "source": "ios_txt",
                        "started_at": 1700000100,
                        "ended_at": 1700000300,
                        "duration_sec": 200,
                    }
                ]
            },
        )

        # 标记读完 -> 写入非零 finished_at
        status, res = self._post_json("/api/book/meta", {"book_key": bk, "read_finished": True})
        self.assertEqual(status, 200)
        first_finished_at = res["book"]["finished_at"]
        self.assertGreater(first_finished_at, 0)

        # 手动把 finished_at 改为历史值，再重复传 read_finished=True，不应覆盖
        with self.store._lock:
            self.store._conn.execute(
                "UPDATE books SET finished_at = ? WHERE book_key = ?",
                (1700000999, bk),
            )
            self.store._conn.commit()
        status, res = self._post_json("/api/book/meta", {"book_key": bk, "read_finished": True})
        self.assertEqual(status, 200)
        self.assertEqual(res["book"]["finished_at"], 1700000999)

        # 取消读完标记 -> 清零 finished_at，保留 read_seconds 与 started_at
        status, res = self._post_json("/api/book/meta", {"book_key": bk, "read_finished": False})
        self.assertEqual(status, 200)
        self.assertEqual(res["book"]["read_finished"], 0)
        self.assertEqual(res["book"]["finished_at"], 0)
        self.assertEqual(res["book"]["read_seconds"], 200)
        self.assertEqual(res["book"]["started_at"], 1700000100)

        # 删除书籍 -> 同步清理 reading_sessions
        self.store.delete_book(bk)
        with self.store._lock:
            cnt = self.store._conn.execute(
                "SELECT COUNT(*) FROM reading_sessions WHERE book_key = ?",
                (bk,),
            ).fetchone()[0]
        self.assertEqual(cnt, 0)


if __name__ == "__main__":
    unittest.main()
