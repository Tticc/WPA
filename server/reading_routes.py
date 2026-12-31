"""阅读时长会话上报 HTTP 路由处理器（与 wpa_server.py 解耦）。"""

MAX_READING_SESSIONS_BATCH = 200


def handle_reading_post(handler, parsed, params: dict, *, store) -> bool:
    if parsed.path != "/api/reading/sessions":
        return False
    sessions = params.get("sessions")
    if not isinstance(sessions, list):
        handler._send_json(400, {"ok": False, "error": "invalid sessions"})
        return True
    if len(sessions) > MAX_READING_SESSIONS_BATCH:
        handler._send_json(400, {"ok": False, "error": "too many sessions"})
        return True
    try:
        res = store.record_reading_sessions(sessions)
    except ValueError as exc:
        handler._send_json(400, {"ok": False, "error": str(exc)})
        return True
    handler._send_json(200, {"ok": True, **res})
    return True
