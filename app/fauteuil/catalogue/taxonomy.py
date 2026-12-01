"""Translate source metadata into the categories used by the catalogue."""

import json
import re
import unicodedata

GENRE_LABELS = {
    "film & animation": "Cinéma et animation",
    "entertainment": "Divertissement",
    "music": "Musique",
    "animation": "Animation",
    "documentary": "Documentaires",
    "documentaire": "Documentaires",
    "documentaires": "Documentaires",
    "film": "Cinéma",
    "cinema": "Cinéma",
    "films": "Cinéma",
    "sport": "Sport",
    "sports": "Sport",
    "gaming": "Jeux vidéo",
    "education": "Éducation",
    "science & technology": "Science et technologie",
    "people & blogs": "Vlogs",
    "autos & vehicles": "Automobile",
    "travel & events": "Voyages",
    "news & politics": "Actualités et politique",
    "howto & style": "Tutoriels et style",
    "comedy": "Humour",
    "pets & animals": "Animaux",
}


def genre_label(value):
    if not isinstance(value, str):
        return ""
    value = value.strip()[:80]
    return GENRE_LABELS.get(value.casefold(), value)


YOUTUBE_GENRES = {
    "1": "Cinéma et animation",
    "2": "Automobile",
    "10": "Musique",
    "15": "Animaux",
    "17": "Sport",
    "19": "Voyages",
    "20": "Jeux vidéo",
    "22": "Vlogs",
    "23": "Humour",
    "24": "Divertissement",
    "25": "Actualités et politique",
    "26": "Tutoriels et style",
    "27": "Éducation",
    "28": "Science et technologie",
    "29": "Associations",
}

# Narrow phrases give unclassified videos useful matches without guessing from
# general words such as “live”, “game” or “film” in an unrelated title.
TOPIC_TERMS = {
    "Cuisine": r"voyage en cuisine|recettes? de|cuisine du monde|cooking|food tour",
    "Automobile": r"moto en autonomie|course moto|rallye moto|rallye automobile|essai auto|motovlog|moto raid",
    "Voyages": r"road trips?|carnets? de voyage|voyage en (?:train|moto|van)|travel vlog|tour du monde",
    "Cinéma": r"cinema|court metrage|long metrage|short film|bande annonce",
    "Animation": r"animation|anime|dessin anime|animated short",
    "Documentaires": r"documentaire[s]?|documentary|documentaries",
    "Jeux vidéo": r"jeux? video|video games?|gaming|gameplay",
    "Musique": r"musique|music|concert[s]?",
    "Sport": r"sport[s]?|football|basketball|tennis|athletisme|athletics",
}


# Require an explicit episode marker before using a title as a series name.
NUMBERED_SERIES = re.compile(
    r"^(.+?)\s*(?:[|:–—]|\s-\s)\s*(?:épisode|episode|ép|ep)\.?\s*\d+\b",
    re.IGNORECASE,
)
HASHTAGS = re.compile(r"(?<!\w)#([\w-]+)")


def normalize_tags(values):
    """Accept tags from an extractor or from a SQLite row."""
    if isinstance(values, str):
        try:
            values = json.loads(values)
        except ValueError:
            return []
    if not isinstance(values, list):
        return []
    tags = {}
    for value in values:
        if isinstance(value, str):
            tag = " ".join(value.split())[:80]
            if tag:
                tags.setdefault(tag.casefold(), tag)
            if len(tags) == 24:
                break
    return list(tags.values())


def youtube_metadata(*, category_id=None, categories=None, tags=None):
    """Read equivalent categories and tags from YouTube Data API or yt-dlp."""
    category = next(iter(categories), "") if isinstance(categories, list) else ""
    return {
        "genre": genre_label(category) or YOUTUBE_GENRES.get(str(category_id), ""),
        "tags": normalize_tags(tags),
    }


def classify_video(item):
    """Derive display tags and categories from the source metadata and title."""
    tags = normalize_tags(item.get("tags"))
    genre = genre_label(item.get("genre"))
    # YouTube's combined category cannot distinguish animation from live action.
    primary = "Cinéma" if genre == "Cinéma et animation" else genre
    labels = [primary] if primary else []
    title = str(item.get("title") or "")
    words = " ".join([title, item.get("collection") or "", *tags])
    words = unicodedata.normalize("NFKD", words.casefold())
    words = "".join(char for char in words if not unicodedata.combining(char))
    words = re.sub(r"[^\w]+", " ", words.replace("_", " "))
    inferred = []
    for topic, terms in TOPIC_TERMS.items():
        if re.search(rf"\b(?:{terms})\b", words):
            inferred.append(topic)
            if topic not in labels:
                labels.append(topic)
    series = item.get("collection") if item.get("series_id") else None
    if not series and (match := NUMBERED_SERIES.match(title)):
        series = match[1].strip()
    keywords = normalize_tags([series, *labels, *HASHTAGS.findall(title), *tags])
    # Keep inferred tags out of the persisted source metadata.
    return dict(item, genre=genre, tags=tags, topics=labels, tag_labels=keywords,
                theme=next(iter(inferred), genre))
