import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import threading
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from bridge.guest import GuestUnavailable, GuestVideo, extract_videos, is_recommendation_page
from bridge.server import BridgeServer


def item(identifier="1234567890123456789", **extra):
    return {
        "aweme_id": identifier, "desc": "视频标题", "author": {"nickname": "作者"},
        "video": {"play_addr": {"url_list": ["https://video.example/clip.mp4"]}},
        **extra,
    }


class ParserTests(unittest.TestCase):
    def test_recommendation_page_excludes_curated_redirect(self):
        self.assertTrue(is_recommendation_page("https://www.douyin.com/?recommend=1&from_nav=1"))
        self.assertTrue(is_recommendation_page("https://www.douyin.com/?recommend=1"))
        self.assertFalse(is_recommendation_page("https://www.douyin.com/jingxuan?recommend=1"))
        self.assertFalse(is_recommendation_page("https://www.douyin.com/"))
        self.assertFalse(is_recommendation_page("https://example.com/?recommend=1"))

    def test_parses_nested_feed_and_deduplicates(self):
        videos = extract_videos({"data": {"aweme_list": [item(), item()]}})
        self.assertEqual(len(videos), 1)
        self.assertEqual(videos[0].author, "作者")
        self.assertEqual(videos[0].title, "视频标题")

    def test_ignores_ads_photos_and_malformed_entries(self):
        payload = [item(is_ads=True), item(ad_info={"advertiser": "x"}),
                   {"aweme_id": "123"}, item("not-a-video"), item(video={}),
                   item(video={"play_addr": {"url_list": ["javascript:alert(1)"]}})]
        self.assertEqual(extract_videos(payload), [])

    def test_prefers_regular_h264_and_retains_upstream_query(self):
        video = item(video={
            "play_addr_h264": {"url_list": ["//cdn.example/clip.mp4?signature=abc",
                                           "https://www.douyin.com/aweme/v1/play/?video_id=sample"]},
            "play_addr": {"url_list": ["https://cdn.example/hevc.mp4", "//cdn.example/clip.mp4?signature=abc"]},
        })
        parsed = extract_videos(video)[0]
        self.assertEqual(parsed.media_url, "https://cdn.example/clip.mp4?signature=abc")
        self.assertEqual(parsed.alternate_media_urls,
                         ("https://www.douyin.com/aweme/v1/play/?video_id=sample", "https://cdn.example/hevc.mp4"))

    def test_unknown_metadata_does_not_crash_parser(self):
        self.assertEqual(extract_videos({"nothing": [None, 4, "text"]}), [])
        self.assertEqual(extract_videos(item(author="invalid"))[0].author, "Douyin creator")


BODY = b"0123456789" * 100


class MediaOrigin(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/denied":
            self.send_error(403)
            return
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/clip.mp4")
            self.end_headers()
            return
        if self.headers.get("Cookie"):
            self.send_error(400, "Cookies must not be forwarded to the media redirect")
            return
        requested = self.headers.get("Range")
        if requested:
            start, end = requested.removeprefix("bytes=").split("-")
            start, end = int(start), int(end) if end else len(BODY) - 1
            data = BODY[start:end + 1]
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(BODY)}")
        else:
            data = BODY
            self.send_response(200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        self.wfile.write(data)


class FakeGuest:
    def __init__(self, media_url):
        self.media_url = media_url
        self.fail = False
        self.use_alternate = False

    def fetch(self):
        if self.fail:
            raise GuestUnavailable("Guest access unavailable")
        return [GuestVideo("1234567890123456789", "Title", "Creator", self.media_url)]

    def playback(self, identifier):
        if identifier != "1234567890123456789":
            raise GuestUnavailable("Unknown video")
        if self.use_alternate:
            origin = self.media_url.rsplit("/", 1)[0]
            return [(f"{origin}/denied", {}), (f"{origin}/redirect", {"Cookie": "guest=value"})]
        return [(self.media_url, {"Referer": "https://www.douyin.com/"})]


class HTTPTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.origin = ThreadingHTTPServer(("127.0.0.1", 0), MediaOrigin)
        cls.origin_thread = threading.Thread(target=cls.origin.serve_forever, daemon=True)
        cls.origin_thread.start()
        cls.guest = FakeGuest(f"http://127.0.0.1:{cls.origin.server_port}/clip.mp4")
        cls.bridge = BridgeServer(("127.0.0.1", 0), "http://TVBridge.local:8787", "AB123456", cls.guest)
        cls.bridge_thread = threading.Thread(target=cls.bridge.serve_forever, daemon=True)
        cls.bridge_thread.start()
        cls.base = f"http://127.0.0.1:{cls.bridge.server_port}"

    @classmethod
    def tearDownClass(cls):
        cls.bridge.shutdown()
        cls.origin.shutdown()
        cls.bridge.server_close()
        cls.origin.server_close()
        cls.bridge_thread.join()
        cls.origin_thread.join()

    def get(self, path, **headers):
        return urlopen(Request(self.base + path, headers=headers), timeout=3)

    def test_pairing_required(self):
        with self.assertRaises(HTTPError) as error:
            self.get("/api/feed")
        self.assertEqual(error.exception.code, 401)

    def test_feed_uses_public_origin_without_leaking_media_address(self):
        with self.get("/api/feed", **{"X-Pairing-Code": "ab123456"}) as response:
            page = json.load(response)
        self.assertEqual(page["videos"][0]["playbackURL"],
                         "http://TVBridge.local:8787/api/media/1234567890123456789?code=AB123456")
        self.assertNotIn(self.guest.media_url, json.dumps(page))

    def test_proxy_preserves_byte_range_for_avplayer(self):
        with self.get("/api/media/1234567890123456789?code=AB123456", Range="bytes=10-29") as response:
            self.assertEqual(response.status, 206)
            self.assertEqual(response.headers["Content-Range"], "bytes 10-29/1000")
            self.assertEqual(response.read(), BODY[10:30])

    def test_proxy_uses_an_alternate_and_keeps_range_across_redirect(self):
        self.guest.use_alternate = True
        try:
            with self.get("/api/media/1234567890123456789?code=AB123456", Range="bytes=10-29") as response:
                self.assertEqual(response.status, 206)
                self.assertEqual(response.headers["Content-Range"], "bytes 10-29/1000")
                self.assertEqual(response.read(), BODY[10:30])
        finally:
            self.guest.use_alternate = False

    def test_proxy_serves_full_video(self):
        with self.get("/api/media/1234567890123456789?code=AB123456") as response:
            self.assertEqual(response.status, 200)
            self.assertEqual(response.read(), BODY)

    def test_rejects_multiple_ranges(self):
        with self.assertRaises(HTTPError) as error:
            self.get("/api/media/1234567890123456789?code=AB123456", Range="bytes=1-2,4-5")
        self.assertEqual(error.exception.code, 416)

    def test_unavailable_guest_feed_returns_actionable_error(self):
        self.guest.fail = True
        try:
            with self.assertRaises(HTTPError) as error:
                self.get("/api/feed", **{"X-Pairing-Code": "AB123456"})
            self.assertEqual(error.exception.code, 503)
            self.assertEqual(json.load(error.exception)["message"], "Guest access unavailable")
        finally:
            self.guest.fail = False


if __name__ == "__main__":
    unittest.main()
