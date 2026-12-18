"""VAPID Web Push 密钥管理与订阅推送通道。"""

import base64
import json
import os
import threading
import time
import urllib.parse

from bookshelf_store import BookshelfStore

DEFAULT_VAPID_PATH = os.environ.get("WPA_VAPID_PATH", "")
DEFAULT_VAPID_SUBJECT = os.environ.get(
    "WPA_VAPID_SUBJECT", "mailto:wpa@example.com"
)

try:
    from pywebpush import WebPushException, webpush as _pywebpush_send
    from py_vapid import Vapid as _PyVapid
    from cryptography.hazmat.primitives import serialization as _crypto_serialization

    HAS_WEBPUSH = True
except ImportError:
    WebPushException = None
    _pywebpush_send = None
    _PyVapid = None
    _crypto_serialization = None
    HAS_WEBPUSH = False


class WebPushManager:
    """管理 VAPID 密钥对并向已订阅的 PWA 客户端发送 Web Push 通知。"""

    def __init__(
        self,
        vapid_path: str = "",
        subject: str = DEFAULT_VAPID_SUBJECT,
        sender=None,
    ):
        self.vapid_path = (vapid_path or "").strip()
        self.subject = (subject or DEFAULT_VAPID_SUBJECT).strip()
        self._sender = sender
        self._lock = threading.Lock()
        self._public_key: str = ""
        self._private_key = None

    @property
    def is_supported(self) -> bool:
        return self._sender is not None or HAS_WEBPUSH

    def ensure_keys(self) -> tuple[str, object]:
        with self._lock:
            if self._public_key and self._private_key is not None:
                return self._public_key, self._private_key

            if self.vapid_path and os.path.isfile(self.vapid_path):
                try:
                    with open(self.vapid_path, "r", encoding="utf-8") as f:
                        saved = json.load(f)
                    pub = str(saved.get("public_key") or "").strip()
                    priv_pem = str(saved.get("private_pem") or "").strip()
                    if pub and priv_pem:
                        if HAS_WEBPUSH:
                            self._private_key = _PyVapid.from_pem(priv_pem.encode("utf-8"))
                            self._public_key = pub
                            return self._public_key, self._private_key
                        if self._sender is not None:
                            self._private_key = priv_pem
                            self._public_key = pub
                            return self._public_key, self._private_key
                except Exception:
                    pass

            if not HAS_WEBPUSH:
                if self._sender is not None:
                    # 测试注入自定义 sender 且未安装 pywebpush 时的确定性测试密钥占位
                    self._public_key = "BTestPublicKeyForUnitTestOnly000000000000000000000000000000000000000000000000000000000"
                    self._private_key = "TEST_PRIVATE_KEY"
                    return self._public_key, self._private_key
                raise RuntimeError("pywebpush is not installed")

            vapid = _PyVapid()
            vapid.generate_keys()
            raw_pub = vapid.public_key.public_bytes(
                _crypto_serialization.Encoding.X962,
                _crypto_serialization.PublicFormat.UncompressedPoint,
            )
            pub_b64 = base64.urlsafe_b64encode(raw_pub).rstrip(b"=").decode("ascii")
            priv_pem = vapid.private_pem().decode("utf-8")

            if self.vapid_path:
                parent = os.path.dirname(self.vapid_path)
                if parent:
                    os.makedirs(parent, exist_ok=True)
                with open(self.vapid_path, "w", encoding="utf-8") as f:
                    json.dump(
                        {
                            "public_key": pub_b64,
                            "private_pem": priv_pem,
                            "subject": self.subject,
                        },
                        f,
                        indent=2,
                    )
                try:
                    os.chmod(self.vapid_path, 0o600)
                except OSError:
                    pass

            self._public_key = pub_b64
            self._private_key = vapid
            return self._public_key, self._private_key

    def get_public_key(self) -> str:
        if not self.is_supported:
            return ""
        pub, _ = self.ensure_keys()
        return pub

    def send_to_subscriptions(
        self,
        store: BookshelfStore,
        title: str,
        body: str,
        url: str = "/",
        tag: str = "ncr-test",
        endpoint: str = "",
    ) -> dict:
        if not self.is_supported:
            raise RuntimeError("pywebpush is not installed")

        subs = store.list_push_subscriptions()
        target_ep = (endpoint or "").strip()
        if target_ep:
            subs = [s for s in subs if s["endpoint"] == target_ep]

        if not subs:
            return {
                "ok": False,
                "error": "暂无已订阅设备，请先开启本机推送",
                "sent": 0,
                "failed": 0,
                "removed": 0,
                "total": 0,
                "details": [],
            }

        _, priv_key = self.ensure_keys()
        payload_str = json.dumps(
            {
                "title": (title or "WPA 测试通知")[:120],
                "body": (body or "Web Push 通道已打通，iPhone PWA 可正常接收通知！")[:300],
                "url": (url or "/")[:500],
                "tag": (tag or "ncr-test")[:64],
                "ts": int(time.time()),
            },
            ensure_ascii=False,
        )
        sender = self._sender or _pywebpush_send

        sent = 0
        failed = 0
        removed = 0
        details = []
        for sub in subs:
            sub_info = {
                "endpoint": sub["endpoint"],
                "keys": {"p256dh": sub["p256dh"], "auth": sub["auth"]},
            }
            ep_host = urllib.parse.urlparse(sub["endpoint"]).netloc or "push-endpoint"
            try:
                resp = sender(
                    subscription_info=sub_info,
                    data=payload_str,
                    vapid_private_key=priv_key,
                    vapid_claims={"sub": self.subject},
                    ttl=86400,
                    timeout=12,
                )
                status_code = getattr(resp, "status_code", 201)
                sent += 1
                details.append({"host": ep_host, "status": status_code, "ok": True})
            except Exception as exc:
                resp = getattr(exc, "response", None)
                status_code = getattr(resp, "status_code", 0)
                expired = status_code in (404, 410)
                if expired:
                    if store.delete_push_subscription(sub["endpoint"]):
                        removed += 1
                failed += 1
                err_msg = str(exc)[:180]
                details.append(
                    {
                        "host": ep_host,
                        "status": status_code,
                        "ok": False,
                        "expired_removed": expired,
                        "error": err_msg,
                    }
                )

        return {
            "ok": sent > 0,
            "sent": sent,
            "failed": failed,
            "removed": removed,
            "total": len(subs),
            "details": details,
        }
