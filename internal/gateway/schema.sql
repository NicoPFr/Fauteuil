-- Table names and field order are shared with released desktop catalogues.
create table if not exists videos(
    id text primary key, title text, thumb text, duration integer, channel text,
    genre text not null default '', tags text not null default '[]',
    channel_id text not null default '', published_at text not null default ''
);
create table if not exists video_synopses(
    id text primary key, description text, fetched_at real, youtube_state text not null default ''
);
create table if not exists watchlist(
    id text primary key, title text, thumb text, duration integer, channel text, added real
);
create table if not exists playback(id text primary key, path text, current real, duration real, updated real);
create table if not exists settings(key text primary key, value text);
create table if not exists profiles(id text primary key, name text, avatar text);
create table if not exists watchlist_profile(
    profile text, id text, title text, thumb text, duration integer, channel text, added real, primary key(profile, id)
);
create table if not exists playback_profile(
    profile text, id text, path text, current real, duration real, updated real, primary key(profile, id)
);
create table if not exists completed_playback(profile text, id text, finished_at real, primary key(profile, id));
create table if not exists hidden_resume(profile text, id text, hidden_at real, primary key(profile, id));
create table if not exists playback_preferences(
    profile text primary key, autoplay integer not null, speed real not null
);
create table if not exists temporary_downloads(
    id text primary key, path text, created real, kept integer not null default 0
);
create table if not exists pending_playback_cleanup(id text, path text, primary key(id, path));
create table if not exists imported_videos(path text primary key, added_at real);
create table if not exists local_metadata(
    path text primary key, mtime real, size integer, duration real, width integer, height integer, tags text
);
create table if not exists recent_searches(
    profile text, term_key text, term text, video_ids text, searched_at real, primary key(profile, term_key)
);
create table if not exists twitch_replays(id text primary key, metadata text not null);
create table if not exists youtube_watch_history(
    profile text not null, id text not null, watched_at real not null, primary key(profile, id)
);
create table if not exists youtube_history_imports(
    profile text primary key, imported_at real not null, video_count integer not null
);
create table if not exists youtube_portability_jobs(
    profile text primary key, grant_id text not null,
    job_id text not null default '', access_type text not null default '',
    requested_at real not null default 0, watermark real not null default 0,
    run_after real not null default 0, state text not null default 'syncing', message text not null default ''
);
create table if not exists youtube_portability_history(
    profile text primary key, encrypted blob not null, synced_at real not null, video_count integer not null
);
create table if not exists youtube_playlists(
    profile text, id text, title text, description text, thumbnail text, channel text,
    total integer, loaded_at real not null default 0, synced_at real, primary key(profile, id)
);
create table if not exists youtube_playlist_items(
    profile text, playlist text, position integer, video text, primary key(profile, playlist, position)
);
create table if not exists followed_series(
    id integer primary key, profile text not null, title text not null, title_key text not null, channel text not null,
    episode integer not null default 0, video_id text, checked_at real not null default 0,
    check_failed integer not null default 0, unique(profile, channel, title_key)
);
create table if not exists episode_alerts(
    profile text not null, video_id text not null, series_title text not null, season integer, episode integer,
    detected_at real not null, read_at real, delivered_at real, primary key(profile, video_id)
);
create table if not exists episode_alert_baselines(
    profile text not null, series_id text not null, season integer not null, episode integer not null,
    published_at text not null default '', primary key(profile, series_id)
);
create table if not exists series_refresh(
    profile text not null, series_id text not null, checked_at real not null,
    primary key(profile, series_id)
);
