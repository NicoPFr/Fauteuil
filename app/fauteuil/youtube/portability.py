"""Synchronize YouTube viewing records using a separate Google OAuth grant."""

import base64
import functools
import json
import re
import secrets
import sqlite3
import threading
import time
import urllib.error
import urllib.parse as up
import urllib.request
from datetime import datetime, timezone

from fauteuil.storage.database import active_profile, connect, db
from fauteuil.storage.protected_snapshot import open_snapshot, seal_snapshot
from fauteuil.youtube import google
from fauteuil.youtube.portability_archive import ArchiveError, downloaded_watches, timestamp

RESOURCE = "myactivity.youtube"
SCOPE = "https://www.googleapis.com/auth/dataportability." + RESOURCE
API = "https://dataportability.googleapis.com/v1/"
DAY = 86400
ARCHIVE_CHECK_INTERVAL = 5 * 60
JOB_ID = re.compile(r"[A-Za-z0-9_=-]{1,256}")
_lock = threading.Lock()
_wake = threading.Event()


class ConsentExpired(Exception):
    pass


def _credential_name(profile):
    return "youtube-portability-token-" + profile


def _key_name(profile):
    return "youtube-portability-key-" + profile


def _key(profile, create=False):
    name = _key_name(profile)
    value = google.keychain("get", name=name)
    if value is None and create:
        value = base64.b64encode(secrets.token_bytes(64)).decode()
        if not google.keychain("set", value, name):
            raise ValueError("Le Trousseau n’a pas pu protéger l’historique.")
    if not value:
        raise ValueError("L’historique chiffré est inaccessible dans le Trousseau.")
    return base64.b64decode(value, validate=True)


def _token_values(response):
    access = response.get("access_token")
    if not isinstance(access, str) or not access:
        raise ValueError("Google n’a pas fourni de jeton pour l’historique.")
    return {"access": access, "expiry": time.time() + int(response.get("expires_in", 3600))}


def register_grant(profile, response, client_id=None):
    if SCOPE not in str(response.get("scope") or "").split():
        raise ValueError("Google n’a pas accordé l’accès à l’historique YouTube.")
    refresh = response.get("refresh_token")
    if not isinstance(refresh, str) or not refresh:
        raise ValueError("Pour synchroniser l’historique, choisis une autorisation de 30 ou 180 jours dans Google.")
    grant = secrets.token_urlsafe(24)
    token = dict(_token_values(response), refresh=refresh, grant=grant, client_id=client_id)
    with _lock, connect() as connection:
        connection.execute("begin immediate")
        if not connection.execute("select 1 from profiles where id=?", (profile,)).fetchone():
            raise ValueError("Le profil Fauteuil a changé pendant la connexion.")
        if not google.keychain("set", json.dumps(token), _credential_name(profile)):
            raise ValueError("Le Trousseau n’a pas pu enregistrer l’accès à l’historique.")
        # Each new grant takes a full snapshot for the newly selected Google account.
        connection.execute("delete from youtube_portability_history where profile=?", (profile,))
        connection.execute(
            "insert or replace into youtube_portability_jobs(profile,grant_id) values(?,?)",
            (profile, grant),
        )
        _snapshot.cache_clear()
    wake_worker()


def forget(profile):
    with _lock, connect() as connection:
        connection.execute("begin immediate")
        connection.execute("delete from youtube_portability_jobs where profile=?", (profile,))
        connection.execute("delete from youtube_portability_history where profile=?", (profile,))
        google.keychain("delete", name=_credential_name(profile))
        google.keychain("delete", name=_key_name(profile))
        _snapshot.cache_clear()
    wake_worker()


def _job(profile):
    rows = db("select * from youtube_portability_jobs where profile=?", (profile,))
    return dict(rows[0]) if rows else None


def status(profile):
    state = _job(profile)
    rows = db("select synced_at,video_count from youtube_portability_history where profile=?", (profile,))
    summary = dict(rows[0]) if rows else {"synced_at": None, "video_count": 0}
    if not state:
        return dict(summary, sync_state="idle", sync_message="")
    if state["state"] == "expired":
        label = "expired"
    elif state["state"] == "one_time":
        label = "one_time"
    elif state["message"]:
        label = "error"
    else:
        label = "syncing" if state["job_id"] or not summary["synced_at"] else "ready"
    return dict(summary, sync_state=label, sync_message=state["message"])


@functools.lru_cache(maxsize=3)
def _snapshot(profile, synced_at):
    rows = db("select encrypted from youtube_portability_history where profile=? and synced_at=?", (profile, synced_at))
    return open_snapshot(rows[0]["encrypted"], _key(profile)) if rows else {}


def portability_watches(profile):
    """Return the decrypted snapshot shared by the read-only catalogue queries."""
    rows = db("select synced_at from youtube_portability_history where profile=?", (profile,))
    if not rows:
        return {}
    try:
        return _snapshot(profile, rows[0]["synced_at"])
    except (OSError, ValueError):
        return {}


def catalogued_portability_watches(profile, ids):
    watches = portability_watches(profile)
    return {ident: watches[ident] for ident in ids if ident in watches}


def _token(profile, job, *, force=False):
    stored = google.keychain("get", name=_credential_name(profile))
    if not stored:
        raise ConsentExpired
    token = json.loads(stored)
    if token.get("grant") != job["grant_id"]:
        raise ConsentExpired
    settings = db("select value from settings where key='google_client_id'")
    client_id, secret = google.desktop_client(settings[0]["value"] if settings else None)
    if token.get("client_id") and token["client_id"] != client_id:
        raise ConsentExpired
    if not force and token["expiry"] > time.time() + 60:
        return token["access"]
    if not client_id or not secret:
        raise ConsentExpired
    form = up.urlencode({
        "client_id": client_id, "client_secret": secret,
        "refresh_token": token["refresh"], "grant_type": "refresh_token",
    }).encode()
    request = urllib.request.Request("https://oauth2.googleapis.com/token", data=form,
                                    headers={"Content-Type": "application/x-www-form-urlencoded"})
    try:
        with urllib.request.urlopen(request, timeout=20, context=google.google_ssl_context()) as reply:
            result = json.load(reply)
    except urllib.error.HTTPError as error:
        with error:
            if error.code == 400 and _error_body(error).get("error") == "invalid_grant":
                raise ConsentExpired from error
        raise
    token.update(_token_values(result))
    if result.get("refresh_token"):
        token["refresh"] = result["refresh_token"]
    with _lock:
        current = _job(profile)
        if not current or current["grant_id"] != job["grant_id"]:
            raise ConsentExpired
        if not google.keychain("set", json.dumps(token), _credential_name(profile)):
            raise OSError("Le renouvellement n’a pas pu être enregistré dans le Trousseau.")
    return token["access"]


def _google_api(path, access, payload=None):
    request = urllib.request.Request(
        API + path, data=json.dumps(payload).encode() if payload is not None else None,
        headers={"Authorization": "Bearer " + access, "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=25, context=google.google_ssl_context()) as reply:
        return json.load(reply)


def _authorized_api(profile, job, path, payload=None):
    access = _token(profile, job)
    try:
        return _google_api(path, access, payload)
    except urllib.error.HTTPError as error:
        if error.code != 401:
            raise
        error.close()
    return _google_api(path, _token(profile, job, force=True), payload)


def _error_body(error):
    try:
        value = json.load(error)
        return value if isinstance(value, dict) else {}
    except (ValueError, OSError):
        return {}


def _update(profile, job, state, message, run_after):
    db("""update youtube_portability_jobs set state=?,message=?,run_after=?
          where profile=? and grant_id=?""", (state, message, run_after, profile, job["grant_id"]), write=True)


def _initiate(profile, job):
    query = {"resources": [RESOURCE]}
    if job["watermark"] > 0:
        start = datetime.fromtimestamp(max(0, job["watermark"] - DAY), timezone.utc)
        query["startTime"] = start.isoformat().replace("+00:00", "Z")
    response = _authorized_api(profile, job, "portabilityArchive:initiate", query)
    ident = response.get("archiveJobId", "")
    if not isinstance(ident, str) or not JOB_ID.fullmatch(ident):
        raise ValueError("Google a renvoyé un identifiant d’archive invalide.")
    now = time.time()
    access_type = response.get("accessType", "")
    if access_type not in ("ACCESS_TYPE_ONE_TIME", "ACCESS_TYPE_TIME_BASED"):
        raise ValueError("Google a renvoyé un type d’autorisation inconnu.")
    db("""update youtube_portability_jobs
          set job_id=?,access_type=?,requested_at=?,run_after=?,state='syncing',message=''
          where profile=? and grant_id=?""",
       (ident, access_type, now, now + ARCHIVE_CHECK_INTERVAL, profile, job["grant_id"]), write=True)


def _store(profile, job, response, watches):
    with _lock, connect() as connection:
        connection.execute("begin immediate")
        current = connection.execute(
            "select 1 from youtube_portability_jobs where profile=? and grant_id=? and job_id=?",
            (profile, job["grant_id"], job["job_id"]),
        ).fetchone()
        if not current:
            return
        key = _key(profile, create=True)
        previous = connection.execute(
            "select encrypted from youtube_portability_history where profile=?", (profile,)
        ).fetchone()
        combined = open_snapshot(previous[0], key) if previous and job["watermark"] else {}
        for ident, date in watches.items():
            combined[ident] = max(date, combined.get(ident, 0))
        connection.execute("insert or replace into youtube_portability_history values(?,?,?,?)",
                           (profile, seal_snapshot(combined, key), time.time(), len(combined)))
        watermark = timestamp(response.get("exportTime")) or job["requested_at"]
        after = job["requested_at"] + DAY + 60
        state = "one_time" if job["access_type"] == "ACCESS_TYPE_ONE_TIME" else "ready"
        connection.execute(
            """update youtube_portability_jobs set job_id='',watermark=?,run_after=?,state=?,message=''
               where profile=? and grant_id=?""",
            (watermark, after, state, profile, job["grant_id"]),
        )
        _snapshot.cache_clear()


def _finish_failed_job(profile, job, message):
    state = "one_time" if job["access_type"] == "ACCESS_TYPE_ONE_TIME" else "ready"
    db("""update youtube_portability_jobs set job_id='',run_after=?,state=?,message=?
          where profile=? and grant_id=?""",
       (max(time.time() + 60, job["requested_at"] + DAY + 60), state, message,
        profile, job["grant_id"]), write=True)


def _provider_details(response):
    payload = response.get("error")
    details = payload.get("details") if isinstance(payload, dict) else None
    return [entry for entry in details if isinstance(entry, dict)] if isinstance(details, list) else []


def _advance(profile, job):
    try:
        if not job["job_id"]:
            return _initiate(profile, job)
        response = _authorized_api(profile, job, f"archiveJobs/{job['job_id']}/portabilityArchiveState")
        state = response.get("state")
        if state == "IN_PROGRESS":
            _update(profile, job, "syncing", "", time.time() + ARCHIVE_CHECK_INTERVAL)
        elif state == "COMPLETE":
            _store(profile, job, response, downloaded_watches(response.get("urls")))
        else:
            _finish_failed_job(profile, job, "Google n’a pas pu préparer l’archive de l’historique.")
    except ConsentExpired:
        _update(profile, job, "expired", "", 0)
    except urllib.error.HTTPError as error:
        with error:
            response = _error_body(error)
        if error.code in (404, 410) and job["job_id"]:
            _finish_failed_job(profile, job, "L’archive Google a expiré. Fauteuil en demandera une nouvelle.")
            return
        when = time.time() + 300
        message = "L’historique YouTube sera actualisé lors d’une prochaine tentative."
        if error.code == 403:
            reasons = {entry.get("reason") for entry in _provider_details(response)}
            if "SERVICE_DISABLED" in reasons:
                message = "L’accès à l’historique est indisponible avec cette configuration Google."
            else:
                message = "Google refuse l’accès à l’historique. Vérifie l’autorisation dans ton compte Google."
            when = time.time() + 3600
        elif error.code == 401:
            _update(profile, job, "expired", "", 0)
            return
        elif error.code == 429:
            retry_at = max((timestamp(item["metadata"].get("timestamp_after_24hrs"))
                            for item in _provider_details(response) if isinstance(item.get("metadata"), dict)), default=0)
            when = max(time.time() + (300 if retry_at else 3600), retry_at + 60)
            message = "Google limite les exports quotidiens. Fauteuil reprendra automatiquement."
        _update(profile, job, "ready", message, when)
    except ArchiveError as error:
        _finish_failed_job(profile, job, str(error))
    except (OSError, ValueError, KeyError, TypeError):
        _update(profile, job, "ready", "Fauteuil n’a pas pu actualiser l’historique. Une nouvelle tentative est prévue.",
                time.time() + 300)


def wake_worker():
    _wake.set()


def run_worker(closing):
    """Resume the active profile's persisted job independently of the UI."""
    while not closing.is_set():
        _wake.clear()
        delay = None
        try:
            profile = active_profile()
            job = _job(profile)
            if job and job["state"] not in ("expired", "one_time"):
                remaining = job["run_after"] - time.time()
                if remaining <= 0 and not closing.is_set():
                    _advance(profile, job)
                    continue
                delay = min(ARCHIVE_CHECK_INTERVAL, max(0, remaining))
        except sqlite3.Error:
            # Keep the persisted job due so a temporary database error can be retried.
            delay = 60
        if not closing.is_set():
            _wake.wait(delay)
