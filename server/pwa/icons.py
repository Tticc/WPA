"""PWA Web App Manifest 与纯标准库抗锯齿 PNG 图标生成器。"""

import math
import struct
import threading
import zlib

_ICON_CACHE: dict[int, bytes] = {}
_ICON_LOCK = threading.Lock()


def _png_chunk(chunk_type: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(chunk_type)
    crc = zlib.crc32(data, crc) & 0xFFFFFFFF
    return struct.pack("!I", len(data)) + chunk_type + data + struct.pack("!I", crc)


def generate_app_icon_png(size: int) -> bytes:
    """使用纯 Python 标准库生成抗锯齿「晴空开卷」极简浅蓝 PNG 应用图标。"""
    s = max(64, min(512, int(size)))
    inv_s = 180.0 / s
    denom = max(1.0, 2.0 * (s - 1))

    # 晴空浅蓝对角柔和渐变 #EAF4FF -> #CCE2FF
    bg0 = (0xEA, 0xF4, 0xFF)
    bg1 = (0xCC, 0xE2, 0xFF)

    def page_curve(t: float) -> tuple[float, float]:
        # t=0 为书页外侧，t=1 为书脊中缝，模拟平滑拱起并向中缝收敛的展开双页
        arch = -4.6 * math.sin(math.pi * t) + 3.8 * (t ** 1.55)
        y_top = 56.5 + arch
        y_bot = y_top + 70.5
        return y_top, y_bot

    def in_page(u: float, v: float, u0: float, u1: float, flip: bool) -> bool:
        if u < u0 or u > u1:
            return False
        t = (u1 - u) / (u1 - u0) if flip else (u - u0) / (u1 - u0)
        y_top, y_bot = page_curve(t)
        if v < y_top or v > y_bot:
            return False
        # 外侧圆角 r_out=6.0，书脊侧微圆角 r_in=2.2
        r_out = 6.0
        r_in = 2.2
        dist_out = (u1 - u) if flip else (u - u0)
        dist_in = (u - u0) if flip else (u1 - u)
        if dist_out < r_out:
            if v < y_top + r_out:
                dx = r_out - dist_out
                dy = (y_top + r_out) - v
                if dx * dx + dy * dy > r_out * r_out:
                    return False
            elif v > y_bot - r_out:
                dx = r_out - dist_out
                dy = v - (y_bot - r_out)
                if dx * dx + dy * dy > r_out * r_out:
                    return False
        if dist_in < r_in:
            if v < y_top + r_in:
                dx = r_in - dist_in
                dy = (y_top + r_in) - v
                if dx * dx + dy * dy > r_in * r_in:
                    return False
            elif v > y_bot - r_in:
                dx = r_in - dist_in
                dy = v - (y_bot - r_in)
                if dx * dx + dy * dy > r_in * r_in:
                    return False
        return True

    # 预计算 4x4 超采样偏移（相对单像素中心，16 子采样点保证弧线丝滑无锯齿）
    sub_offsets = (0.125, 0.375, 0.625, 0.875)
    raw = bytearray()

    for y in range(s):
        raw.append(0)  # PNG filter type 0 (None)
        v_min = y * inv_s
        v_max = (y + 1) * inv_s
        in_v_band = v_max >= 48.0 and v_min <= 139.0
        row = bytearray(s * 3)

        for x in range(s):
            g = (x + y) / denom
            br = bg0[0] + (bg1[0] - bg0[0]) * g
            bg_c = bg0[1] + (bg1[1] - bg0[1]) * g
            bb = bg0[2] + (bg1[2] - bg0[2]) * g

            u_min = x * inv_s
            u_max = (x + 1) * inv_s

            if in_v_band and u_max >= 28.0 and u_min <= 152.0:
                left_hits = 0
                right_hits = 0
                sh_hits = 0
                for oy in sub_offsets:
                    vv = (y + oy) * inv_s
                    vv_sh = vv - 3.2
                    for ox in sub_offsets:
                        uu = (x + ox) * inv_s
                        if in_page(uu, vv, 31.0, 87.0, False):
                            left_hits += 1
                        elif in_page(uu, vv, 93.0, 149.0, True):
                            right_hits += 1
                        elif in_page(uu, vv_sh, 31.0, 87.0, False) or in_page(uu, vv_sh, 93.0, 149.0, True):
                            sh_hits += 1

                if sh_hits:
                    sa = (sh_hits / 16.0) * 0.13
                    br = br * (1.0 - sa) + 125.0 * sa
                    bg_c = bg_c * (1.0 - sa) + 168.0 * sa
                    bb = bb * (1.0 - sa) + 224.0 * sa

                # 左页纯白 (1.0)，右页轻微透蓝柔白 (0.87)
                alpha = (left_hits + right_hits * 0.87) / 16.0
                if alpha > 0.0:
                    br = br * (1.0 - alpha) + 255.0 * alpha
                    bg_c = bg_c * (1.0 - alpha) + 255.0 * alpha
                    bb = bb * (1.0 - alpha) + 255.0 * alpha

            off = x * 3
            row[off] = int(br + 0.5)
            row[off + 1] = int(bg_c + 0.5)
            row[off + 2] = int(bb + 0.5)
        raw.extend(row)

    ihdr = struct.pack("!IIBBBBB", s, s, 8, 2, 0, 0, 0)  # 8-bit RGB
    idat = zlib.compress(bytes(raw), level=6)
    return (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", ihdr)
        + _png_chunk(b"IDAT", idat)
        + _png_chunk(b"IEND", b"")
    )


def get_app_icon_png(size: int) -> bytes:
    with _ICON_LOCK:
        cached = _ICON_CACHE.get(size)
        if cached is not None:
            return cached
        data = generate_app_icon_png(size)
        _ICON_CACHE[size] = data
        return data


def build_manifest_dict() -> dict:
    return {
        "name": "WPA 书架 - Wenc's Personal Agent",
        "short_name": "WPA 书架",
        "description": "VPS 离线小说书架与纯净阅读器",
        "start_url": "/",
        "scope": "/",
        "display": "standalone",
        "orientation": "portrait-primary",
        "background_color": "#f6f1e7",
        "theme_color": "#f6f1e7",
        "icons": [
            {
                "src": "/icon-192.png?v=2",
                "sizes": "192x192",
                "type": "image/png",
                "purpose": "any maskable",
            },
            {
                "src": "/icon-512.png?v=2",
                "sizes": "512x512",
                "type": "image/png",
                "purpose": "any maskable",
            },
        ],
    }
