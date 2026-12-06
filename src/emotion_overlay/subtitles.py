"""Optional link to Live Subtitles, a separate app that turns speech into captions.

The two apps stay independent: neither needs the other installed. Our /subtitles
page, added to OBS as a Browser source of its own (apart from the image), frames
Live Subtitles' overlay page (http://127.0.0.1:<port>/overlay), so the captions keep
the look set in Live Subtitles and appear by themselves once it starts. This module
only answers "is Live Subtitles running?" for the setup page.

The check only ever talks to 127.0.0.1 on the configured port, never to an address
from the user or the network, and reads a few KB at most.
"""

import http.client
import json
from typing import Any

APP_ID = "live-subtitles"
PROBE_TIMEOUT_S = 1.0
MAX_ABOUT_BYTES = 4096


def overlay_url(port: int) -> str:
    return f"http://127.0.0.1:{port}/overlay"


def probe(port: int, timeout_s: float = PROBE_TIMEOUT_S) -> dict[str, Any]:
    """{"running": bool, "message": str, "version": str | None}"""
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout_s)
    try:
        conn.request("GET", "/api/about", headers={"Accept": "application/json"})
        response = conn.getresponse()
        body = response.read(MAX_ABOUT_BYTES + 1)
    except (OSError, http.client.HTTPException):
        return {
            "running": False,
            "version": None,
            "message": f"Live Subtitles isn't running (nothing answers on port {port}).",
        }
    finally:
        conn.close()
    about: Any = None
    if response.status == 200 and len(body) <= MAX_ABOUT_BYTES:
        try:
            about = json.loads(body)
        except ValueError:
            about = None
    if not isinstance(about, dict) or about.get("app") != APP_ID:
        return {
            "running": False,
            "version": None,
            "message": f"Something else is using port {port}, not Live Subtitles "
            "(or an old version without the link to this app).",
        }
    version = about.get("version")
    version = version if isinstance(version, str) and len(version) <= 32 else None
    return {
        "running": True,
        "version": version,
        "message": "Live Subtitles is running" + (f" (version {version})." if version else "."),
    }
