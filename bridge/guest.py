"""An isolated, anonymous Douyin browser session. No account state is loaded."""
from __future__ import annotations

from collections import OrderedDict, deque
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import json
import re
import time
from urllib.parse import parse_qs, unquote, urlsplit


RECOMMENDATION_URL = "https://www.douyin.com/?recommend=1&from_nav=1"


class GuestUnavailable(RuntimeError):
    pass


@dataclass(frozen=True)
class GuestVideo:
    id: str
    title: str
    author: str
    media_url: str
    alternate_media_urls: tuple[str, ...] = ()

    def public(self, base: str, code: str) -> dict:
        return {
            "id": self.id, "title": self.title, "author": self.author,
            "playbackURL": f"{base}/api/media/{self.id}?code={code}",
            "sourceURL": f"https://www.douyin.com/video/{self.id}",
        }


def media_url(value) -> str | None:
    if not isinstance(value, str):
        return None
    if value.startswith("//"):
        value = "https:" + value
    parsed = urlsplit(value)
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        return None
    if parsed.username or parsed.password:
        return None
    return value


def is_recommendation_page(url: str) -> bool:
    parsed = urlsplit(url)
    return (parsed.hostname == "www.douyin.com" and parsed.path == "/"
            and parse_qs(parsed.query).get("recommend") == ["1"])


def extract_videos(payload) -> list[GuestVideo]:
    """Handle both network feed JSON and the page's embedded JSON data."""
    pending, result, seen = [payload], [], set()
    visited = 0
    while pending and visited < 50000:
        node = pending.pop()
        visited += 1
        if isinstance(node, list):
            pending.extend(reversed(node))
            continue
        if not isinstance(node, dict):
            continue
        if "aweme_id" not in node or not isinstance(node.get("video"), dict):
            pending.extend(reversed(list(node.values())))
            continue
        if node.get("is_ads") or node.get("is_ad") or node.get("ad_info"):
            continue
        identifier = str(node["aweme_id"])
        if not re.fullmatch(r"\d{8,30}", identifier) or identifier in seen:
            continue
        video = node["video"]
        # Prefer the regular H.264 address; retain the site's own fallback order.
        addresses = [video.get("play_addr_h264"), video.get("play_addr")]
        addresses += [entry.get("play_addr") for entry in video.get("bit_rate", [])
                      if isinstance(entry, dict) and not entry.get("is_h265")]
        urls = {}
        for address in addresses:
            candidates = address.get("url_list") if isinstance(address, dict) else None
            if isinstance(candidates, list):
                for candidate in candidates:
                    if url := media_url(candidate):
                        urls[url] = None
        if not urls:
            continue
        primary, *alternates = urls
        author = node.get("author") or {}
        if not isinstance(author, dict):
            author = {}
        result.append(GuestVideo(identifier, str(node.get("desc") or "Douyin video"),
                                 str(author.get("nickname") or "Douyin creator"), primary, tuple(alternates)))
        seen.add(identifier)
    return result


class GuestBrowser:
    """Playwright objects live on one worker thread, separate from HTTP requests."""
    def __init__(self, headed=False):
        self.headed = headed
        self.pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="douyin-guest")
        self.engine = self.browser = self.context = self.page = None
        self.pending = deque()
        self.videos = OrderedDict()
        self.delivered = set()
        self.user_agent = ""

    def fetch(self) -> list[GuestVideo]:
        return self.pool.submit(self._fetch).result(timeout=50)

    def playback(self, identifier: str) -> list[tuple[str, dict]]:
        return self.pool.submit(self._playback, identifier).result(timeout=15)

    def _remember(self, payload):
        for video in extract_videos(payload):
            if video.id not in self.videos:
                self.pending.append(video.id)
            self.videos[video.id] = video
        # History is bounded; AVPlayer only needs the current and recent videos.
        while len(self.videos) > 240:
            identifier, _ = self.videos.popitem(last=False)
            self.delivered.discard(identifier)

    def _capture(self, response):
        if not is_recommendation_page(self.page.url):
            return
        parsed = urlsplit(response.url)
        if (parsed.hostname != "www.douyin.com" or parsed.path.rstrip("/") != "/aweme/v1/web/tab/feed"
                or response.status != 200):
            return
        try:
            self._remember(response.json())
        except Exception:
            pass  # Most page requests are not video feed JSON.

    def _start(self):
        try:
            from playwright.sync_api import sync_playwright
        except ImportError as exc:
            raise GuestUnavailable(
                "Install the bridge dependencies and Chromium first. See README.md."
            ) from exc
        try:
            self.engine = sync_playwright().start()
            self.browser = self.engine.chromium.launch(headless=not self.headed)
            # new_context deliberately uses no persistent profile, imported cookies,
            # storage_state, credentials, or connection to the user's browser.
            self.context = self.browser.new_context(
                locale="zh-CN", viewport={"width": 1600, "height": 1000}
            )
            # Set this up before navigation so it applies after guest-page redirects too.
            self.context.add_init_script("""
                window.addEventListener('play', ({ target }) => {
                    if (target instanceof HTMLVideoElement) target.muted = true;
                }, true);
            """)
            self.page = self.context.new_page()
            self.user_agent = self.page.evaluate("navigator.userAgent")
            self.page.on("response", self._capture)
            self.page.goto(RECOMMENDATION_URL, wait_until="domcontentloaded", timeout=25000)
        except Exception as exc:
            self._close_browser()
            raise GuestUnavailable(
                "The guest browser could not start. Install Chromium and check the bridge terminal."
            ) from exc

    def _embedded_data(self):
        scripts = self.page.locator(
            'script[type="application/json"], script#RENDER_DATA'
        ).all_text_contents()
        for script in scripts:
            try:
                self._remember(json.loads(unquote(script)))
            except (ValueError, TypeError):
                continue

    def _fetch(self) -> list[GuestVideo]:
        if self.page is None or self.page.is_closed():
            self._close_browser()
            self._start()
        from playwright.sync_api import Error as PlaywrightError

        deadline = time.monotonic() + 18
        advances = 0
        while not self.pending and time.monotonic() < deadline:
            self.page.wait_for_timeout(500)  # Pumps response callbacks on the worker.
            try:
                if self.page.title().strip() == "验证码中间页":
                    raise GuestUnavailable(
                        "Douyin is asking this guest session for browser verification. Try again later."
                    )
                if is_recommendation_page(self.page.url):
                    self._embedded_data()
            except PlaywrightError as exc:
                # The site can redirect while Playwright is reading the old document.
                if "Execution context was destroyed" not in str(exc):
                    raise
                continue
            if not self.pending and advances < 5 and is_recommendation_page(self.page.url):
                self.page.keyboard.press("ArrowDown")
                advances += 1
        if not is_recommendation_page(self.page.url):
            self._close_browser()
            raise GuestUnavailable(
                "Douyin redirected away from guest recommendations. Try again later."
            )
        results = []
        while self.pending and len(results) < 6:
            identifier = self.pending.popleft()
            if identifier in self.videos and identifier not in self.delivered:
                results.append(self.videos[identifier])
                self.delivered.add(identifier)
        if not results:
            raise GuestUnavailable(
                "Douyin is not serving guest recommendations right now. "
                "Try again later, or restart the bridge with --headed to inspect the page. "
                "This app does not require or support signing in."
            )
        return results

    def _playback(self, identifier):
        video = self.videos.get(identifier)
        if video is None:
            raise GuestUnavailable("This video has left the guest session. Load the next video.")
        sources = []
        for url in (video.media_url, *video.alternate_media_urls):
            headers = {"Referer": "https://www.douyin.com/", "User-Agent": self.user_agent}
            cookies = self.context.cookies([url])
            if cookies:
                headers["Cookie"] = "; ".join(f'{c["name"]}={c["value"]}' for c in cookies)
            sources.append((url, headers))
        return sources

    def _close_browser(self):
        if self.browser is not None:
            try:
                self.browser.close()
            except Exception:
                pass
        if self.engine is not None:
            try:
                self.engine.stop()
            except Exception:
                pass
        self.engine = self.browser = self.context = self.page = None

    def close(self):
        self.pool.submit(self._close_browser).result(timeout=15)
        self.pool.shutdown(wait=True, cancel_futures=True)
