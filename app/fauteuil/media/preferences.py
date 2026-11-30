"""Playback preferences shared by the player and the profile screen."""

from fauteuil.storage.database import connect, db

PLAYBACK_SPEEDS = (0.5, 0.75, 1.0, 1.25, 1.5, 2.0)


def playback_preferences(profile):
    rows = db(
        "select autoplay,speed from playback_preferences where profile=?", (profile,)
    )
    if not rows:
        return {"autoplay": True, "speed": 1.0}
    return {"autoplay": bool(rows[0]["autoplay"]), "speed": rows[0]["speed"]}


def update_playback_preferences(profile, data):
    autoplay = data.get("autoplay")
    speed = data.get("speed")
    if ("autoplay" in data and type(autoplay) is not bool) or (
        "speed" in data
        and (type(speed) not in (float, int) or speed not in PLAYBACK_SPEEDS)
    ):
        return {"ok": False, "error": "Préférence de lecture invalide."}
    with connect() as connection:
        connection.execute(
            """insert into playback_preferences(profile,autoplay,speed)
               values(?,coalesce(?,1),coalesce(?,1.0))
               on conflict(profile) do update set
                 autoplay=coalesce(?,playback_preferences.autoplay),
                 speed=coalesce(?,playback_preferences.speed)""",
            (profile, autoplay, speed, autoplay, speed),
        )
    return {"ok": True, **playback_preferences(profile)}
