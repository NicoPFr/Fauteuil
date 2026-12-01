"""Browser authorization flow and Google HTTP endpoints."""

import base64
import hashlib
import json
import re
import secrets
import threading
import time
import urllib.error
import urllib.parse
import urllib.parse as up
import urllib.request
import webbrowser

from fauteuil import config
from fauteuil.catalogue.metadata import add
from fauteuil.catalogue.taxonomy import classify_video, youtube_metadata
from fauteuil.storage.database import active_profile, connect, db
from fauteuil.youtube import google, portability
from fauteuil.youtube.google import (
    GOOGLE_RECONNECT_MESSAGE,
    OAUTH_TTL,
    oauth_attempt,
    oauth_lock,
)
from fauteuil.youtube.links import iso_duration
from fauteuil.youtube.subscriptions import (
    saved_subscription_feed,
    subscription_suggestions,
)
from fauteuil.youtube.watch_history import replace_watch_history, watch_history_status


class GoogleRoutes:
    def google_watch_history(self, url):
        if not self.native_request():
            return self.send_error(403)
        return self.send_json(self._history_status(active_profile()))

    def _history_status(self, profile):
        state = portability.status(profile)
        state["synced_video_count"] = state.pop("video_count")
        return dict(watch_history_status(profile), profile=profile, **state)

    def google_sync_watch_history(self, data):
        if not self.native_request():
            return self.send_error(403)
        profile = active_profile()
        portability.schedule(profile)
        return self.send_json(self._history_status(profile))

    def google_disconnect_watch_history(self, data):
        if not self.native_request():
            return self.send_error(403)
        profile = active_profile()
        portability.forget(profile)
        return self.send_json(self._history_status(profile))

    def google_import_watch_history(self, data):
        if not self.native_request():
            return self.send_error(403)
        return self.send_json(replace_watch_history(data.get("profile"), data.get("videos")))

    def google_callback(self, query):
        state = query.get("state", [""])[0]
        with oauth_lock:
            attempt = oauth_attempt.get(state)
            if (
                not attempt
                or attempt["status"] != "pending"
                or time.monotonic() > attempt["expires"]
            ):
                return self.send_error(
                    400, "Cette demande de connexion Google est invalide ou expirée."
                )
            attempt["status"] = "exchanging"

        code = query.get("code", [""])[0]
        token = None
        message = "Google a refusé l’autorisation. Tu peux réessayer depuis Fauteuil."
        if code and not query.get("error"):
            form = {
                "code": code,
                "client_id": attempt["client_id"],
                "client_secret": attempt["secret"],
                "code_verifier": attempt["verifier"],
                "redirect_uri": config.OAUTH_REDIRECT,
                "grant_type": "authorization_code",
            }
            try:
                request = urllib.request.Request(
                    "https://oauth2.googleapis.com/token",
                    data=up.urlencode(form).encode(),
                    headers={"Content-Type": "application/x-www-form-urlencoded"},
                )
                with urllib.request.urlopen(
                    request, timeout=25, context=google.google_ssl_context()
                ) as response:
                    token = json.load(response)
                if not token.get("access_token") or not token.get("refresh_token"):
                    token = None
                    message = "Google n’a pas fourni les jetons nécessaires. Relance la connexion."
            except (OSError, ValueError):
                message = "Fauteuil n’a pas pu terminer la connexion avec Google. Relance la connexion."

        with oauth_lock:
            if oauth_attempt.get(state) is not attempt:
                return self.send_error(
                    400, "Cette demande de connexion a été remplacée."
                )
            if token and attempt.get("history_profile"):
                try:
                    portability.register_grant(attempt["history_profile"], token, attempt["client_id"])
                    attempt["status"] = "connected"
                    message = "L’historique YouTube est autorisé."
                except (OSError, ValueError, TypeError) as error:
                    message = str(error) if isinstance(error, ValueError) else (
                        "L’autorisation de l’historique n’a pas pu être enregistrée."
                    )
            elif token:
                if google.keychain("set", token["refresh_token"]):
                    with connect() as connection:
                        connection.execute(
                            "delete from settings where key in ('google_reconnect','google_subscription_feed')"
                        )
                        connection.executemany(
                            "insert or replace into settings values(?,?)",
                            [
                                ("google_access", token["access_token"]),
                                (
                                    "google_expiry",
                                    str(time.time() + token.get("expires_in", 3600)),
                                ),
                            ],
                        )
                    attempt["status"] = "connected"
                    message = "Compte Google connecté."
                else:
                    message = (
                        "Le trousseau macOS n’a pas pu enregistrer la connexion Google."
                    )
            if attempt["status"] != "connected":
                attempt["status"] = "error"
            attempt["message"] = message
            attempt.pop("secret", None)
            attempt.pop("verifier", None)
        if attempt.get("native"):
            # Google redirects to the desktop loopback URI. Only the macOS session
            # receives the second redirect, which carries no credentials.
            self.send_response(303)
            self.send_header("Location", "fauteuil-auth://complete?" + up.urlencode({"state": state}))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = (
            '<!doctype html><meta charset="utf-8"><title>Fauteuil</title><p>'
            + message
            + "</p>"
        ).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def google_trending(self, url):
        token = google.google_access_token()
        if not token:
            return self.send_json({"items": []})
        try:
            data = google.gapi(
                "videos",
                {
                    "part": "snippet,contentDetails",
                    "chart": "mostPopular",
                    "regionCode": "FR",
                    "maxResults": 30,
                },
                token,
            )
            items = []
            for v in data.get("items", []):
                sn = v.get("snippet", {})
                title = sn.get("title", "")
                duration = iso_duration(v.get("contentDetails", {}).get("duration"))
                if (
                    v.get("id")
                    and duration > 180
                    and not re.search(r"#shorts|\bshorts\b", title, re.I)
                ):
                    items.append(
                        {
                            "id": v["id"],
                            "title": title,
                            "thumbnail": sn.get("thumbnails", {})
                            .get("high", sn.get("thumbnails", {}).get("medium", {}))
                            .get("url", ""),
                            "duration": duration,
                            "channel": sn.get("channelTitle", "YouTube"),
                            "channel_id": sn.get("channelId") or "",
                            "published_at": sn.get("publishedAt") or "",
                            **youtube_metadata(
                                category_id=sn.get("categoryId"), tags=sn.get("tags")
                            ),
                        }
                    )
            add(items)
            return self.send_json({"items": [classify_video(item) for item in items]})
        except Exception as e:
            return self.send_json({"items": [], "error": str(e)})

    def google_suggestions(self, url):
        query = urllib.parse.parse_qs(url.query)
        if query.get("cached") == ["1"]:
            return self.send_json(saved_subscription_feed())

        token = google.google_access_token()
        force = query.get("refresh") == ["1"]
        if token:
            try:
                try:
                    result = subscription_suggestions(token, force=force)
                except urllib.error.HTTPError as error:
                    if error.code != 401:
                        raise
                    error.close()
                    token = google.google_access_token(rejected=token)
                    if not token:
                        return self.google_feed_unavailable()
                    result = subscription_suggestions(token, force=True)
                return self.send_json(result)
            except urllib.error.HTTPError as error:
                with error:
                    return self.google_feed_unavailable(error)
            except (OSError, ValueError):
                return self.google_feed_unavailable()
        return self.google_feed_unavailable()

    def google_feed_unavailable(self, error=None):
        snapshot = saved_subscription_feed()
        refresh = bool(google.keychain("get"))
        if db("select 1 from settings where key='google_reconnect'"):
            return self.send_json(dict(snapshot, connected=False, notice=GOOGLE_RECONNECT_MESSAGE))

        reason = ""
        if error is not None:
            try:
                details = json.load(error).get("error", {}).get("errors", [])
                reason = (details[0].get("reason") or "") if details else ""
            except (AttributeError, OSError, ValueError):
                pass
            if error.code == 401 or reason == "insufficientPermissions":
                # Keep the existing snapshot, but prompt for consent for a new grant.
                return self.send_json(dict(snapshot, connected=False, notice=GOOGLE_RECONNECT_MESSAGE))

        notices = {
            "accessNotConfigured": "L’API YouTube Data doit être activée dans le projet Google Cloud utilisé par Fauteuil.",
            "quotaExceeded": "Le quota quotidien de l’API YouTube est atteint. Les derniers abonnements chargés restent disponibles.",
        }
        notice = notices.get(reason)
        if not notice:
            if refresh:
                notice = "Impossible d’actualiser les abonnements YouTube pour le moment."
            else:
                notice = "Connecte ton compte Google pour retrouver tes abonnements."
        return self.send_json(dict(snapshot, connected=refresh, notice=notice))

    def google_status(self, url):
        query = urllib.parse.parse_qs(url.query)
        if query.get("check") == ["1"]:
            google.google_access_token()
        with oauth_lock:
            settings = {row["key"]: row["value"] for row in db(
                "select key,value from settings where key in "
                "('google_client_id','google_access','google_reconnect')"
            )}
            client = settings.get("google_client_id", "")
            configured = bool(client and google.keychain("get", name="google-client-secret"))
            refresh = bool(configured and google.keychain("get"))
            state = query.get("state", [""])[0] if self.native_request() else ""
            attempt = oauth_attempt.get(state, {}) if state else next(
                (entry for entry in oauth_attempt.values() if not entry.get("history_profile")), {}
            )
            if (
                attempt.get("status") == "pending"
                and time.monotonic() > attempt["expires"]
            ):
                attempt.update(
                    status="error",
                    message="La demande de connexion Google a expiré. Réessaie.",
                )
                attempt.pop("secret", None)
                attempt.pop("verifier", None)
            status = attempt.get("status", "idle")
            message = attempt.get("message", "")
            if state:
                if not attempt:
                    status, message = "error", "Cette tentative de connexion a expiré."
                return self.send_json({"configured": configured, "connected": status == "connected",
                                       "status": status, "message": message})
            pending = status in ("pending", "exchanging")
            connected = refresh and not pending and not settings.get("google_reconnect")
            if not pending and status != "error":
                if client and not configured:
                    status = "configuration_required"
                    message = "La configuration Google doit être réimportée depuis ton fichier OAuth."
                elif configured and (settings.get("google_reconnect") or (not refresh and settings.get("google_access"))):
                    status, message = "reauthorize", GOOGLE_RECONNECT_MESSAGE
        return self.send_json(
            {
                "client_id": client,
                "configured": configured,
                "connected": bool(connected),
                "status": status,
                "message": message,
            }
        )

    def google_setup(self, d):
        pages = {
            "api": "https://console.cloud.google.com/apis/library/youtube.googleapis.com",
            "branding": "https://console.cloud.google.com/auth/branding",
            "audience": "https://console.cloud.google.com/auth/audience",
            "client": "https://console.cloud.google.com/auth/clients",
        }
        url = pages.get(str(d.get("step", "")))
        if url:
            try:
                if webbrowser.open(url):
                    return self.send_json({"ok": True})
            except (OSError, webbrowser.Error):
                pass
        return self.send_json(
            {
                "ok": False,
                "error": "Impossible d’ouvrir Google Cloud dans le navigateur.",
            }
        )

    def google_settings(self, d):
        client_id = str(d.get("client_id") or "").strip()
        secret = str(d.get("client_secret") or "").strip()
        if not re.fullmatch(
            r"[A-Za-z0-9_-]{1,200}\.apps\.googleusercontent\.com", client_id
        ) or not re.fullmatch(r"[A-Za-z0-9_-]{1,200}", secret):
            return self.send_json(
                {
                    "ok": False,
                    "error": "Ce fichier ne contient pas les identifiants attendus pour une application de bureau.",
                }
            )
        with oauth_lock:
            previous = db("select value from settings where key='google_client_id'")
            changed = not previous or previous[0]["value"] != client_id
            if secret and not google.keychain("set", secret, "google-client-secret"):
                return self.send_json(
                    {
                        "ok": False,
                        "error": "Le trousseau macOS n’a pas pu enregistrer le secret client.",
                    }
                )
            if changed or secret:
                oauth_attempt.clear()
            if changed:
                google.keychain("delete")
                if not secret:
                    google.keychain("delete", name="google-client-secret")
                db(
                    "delete from settings where key in ('google_access','google_expiry','google_reconnect','google_subscription_feed')",
                    write=True,
                )
            db(
                "insert or replace into settings values('google_client_id',?)",
                (client_id,),
                write=True,
            )
        return self.send_json({"ok": True})

    def google_disconnect(self, d):
        with oauth_lock:
            oauth_attempt.clear()
            google.keychain("delete")
            db(
                "delete from settings where key in ('google_access','google_expiry','google_reconnect','google_subscription_feed')",
                write=True,
            )
        return self.send_json({"ok": True})

    def google_start(self, d):
        native = d.get("native") is True
        history = d.get("purpose") == "history"
        if (native or history) and not self.native_request():
            return self.send_error(403)
        if history and not native:
            return self.send_error(403)
        with oauth_lock:
            client = db("select value from settings where key='google_client_id'")
            secret = google.keychain("get", name="google-client-secret")
            if not client or not client[0]["value"] or not secret:
                return self.send_json(
                    {
                        "error": "La configuration OAuth de Fauteuil est requise une seule fois. Utilise le lien de configuration dans cette fenêtre."
                    }
                )
            client_id = client[0]["value"]
            state = secrets.token_urlsafe(24)
            verifier = secrets.token_urlsafe(48)
            challenge = (
                base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
                .decode()
                .rstrip("=")
            )
            attempt = {
                "status": "pending",
                "expires": time.monotonic() + OAUTH_TTL,
                "client_id": client_id,
                "secret": secret,
                "verifier": verifier,
                "native": native,
                "history_profile": active_profile() if history else None,
            }
            oauth_attempt.clear()
            oauth_attempt[state] = attempt
        params = {
            "client_id": client_id,
            "redirect_uri": config.OAUTH_REDIRECT,
            "response_type": "code",
            "scope": portability.SCOPE if history else "https://www.googleapis.com/auth/youtube.readonly",
            "access_type": "offline",
            "prompt": "consent",
            "state": state,
            "code_challenge": challenge,
            "code_challenge_method": "S256",
        }
        if history:
            params["include_granted_scopes"] = "false"
        url = "https://accounts.google.com/o/oauth2/v2/auth?" + up.urlencode(params)
        if native:
            return self.send_json({"authorization_url": url, "state": state})
        browser = "safari" if d.get("browser") == "safari" else None

        def open_google():
            try:
                if webbrowser.get(browser).open(url):
                    return
            except (OSError, webbrowser.Error):
                pass
            with oauth_lock:
                if (
                    oauth_attempt.get(state) is attempt
                    and attempt["status"] == "pending"
                ):
                    attempt.update(
                        status="error",
                        message="Impossible d’ouvrir le navigateur pour la connexion Google.",
                    )
                    attempt.pop("secret", None)
                    attempt.pop("verifier", None)

        threading.Thread(target=open_google, daemon=True).start()
        return self.send_json({"ok": True})

    def google_cancel(self, d):
        if not self.native_request():
            return self.send_error(403)
        state = d.get("state")
        if isinstance(state, str):
            with oauth_lock:
                attempt = oauth_attempt.get(state)
                if attempt and attempt.get("native") and attempt["status"] == "pending":
                    oauth_attempt.pop(state)
        return self.send_json({"ok": True})

    def legacy_settings(self, d):
        client = d.get("google_client_id", "").strip()
        with connect() as c:
            c.execute(
                "insert or replace into settings values(?,?)",
                ("google_client_id", client),
            )
        return self.send_json({"ok": True})
