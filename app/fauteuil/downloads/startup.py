"""Warm the transient YouTube playback metadata while a video fiche is open."""

from collections import OrderedDict
from concurrent.futures import Future, TimeoutError
import json
import os
import subprocess
import sys
import threading
import time

from fauteuil import config


CACHE_SECONDS = 300
MAX_ENTRIES = 8
MAX_PENDING = 2
cache = OrderedDict()
lock = threading.Lock()


def prepare(video_id):
    with lock:
        now = time.monotonic()
        expired = [ident for ident, (until, _) in cache.items() if until <= now]
        for ident in expired:
            cache.pop(ident)
        if video_id in cache:
            return cache[video_id][1]
        if sum(not task.done() for _, task in cache.values()) >= MAX_PENDING:
            return
        if len(cache) >= MAX_ENTRIES:
            finished = next((ident for ident, (_, task) in cache.items() if task.done()), None)
            if finished is None:
                return
            cache.pop(finished)
        task = Future()
        cache[video_id] = (now + CACHE_SECONDS, task)

    def extract():
        result = None
        helper = config.DOWNLOADER_SCRIPT.with_name("ytmp4-stream.py")
        try:
            response = subprocess.run(
                [sys.executable, str(helper), "--extract", "https://www.youtube.com/watch?v=" + video_id],
                capture_output=True, timeout=20,
            )
            if response.returncode == 0 and 0 < len(response.stdout) <= 8 * 1024 * 1024:
                result = response.stdout
        except (OSError, subprocess.SubprocessError):
            pass
        finally:
            task.set_result(result)
            if result is None:
                with lock:
                    if cache.get(video_id, (None, None))[1] is task:
                        cache.pop(video_id)

    threading.Thread(target=extract, daemon=True).start()
    return task


def warm(video_id):
    prepare(video_id)


def prepared_details(video_id):
    """Share a playback extraction with the fiche without sending signed media links."""
    task = prepare(video_id)
    if task is None:
        return None
    try:
        raw = task.result(timeout=8)
        if not raw:
            return None
        info = json.loads(raw)
    except (ValueError, TimeoutError):
        return None
    if not isinstance(info, dict) or info.get("id") != video_id or not info.get("title"):
        return None
    fields = ("id", "title", "description", "channel", "uploader", "channel_id",
              "upload_date", "duration", "thumbnail", "categories", "tags", "live_status", "availability")
    return {name: info[name] for name in fields if name in info}


def write_prepared_info(video_id, stage):
    with lock:
        original = cache.get(video_id)
    if not original or original[0] <= time.monotonic():
        return
    data = original[1].result()
    if data:
        path = stage / ".cinema-startup.json"
        with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as file:
            file.write(data)
