#!/usr/bin/env python3
"""Fauteuil: download once into HLS fragments, then remux the same bytes to MP4."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from time import sleep, time

TWITCH_FORMAT = os.environ.get('YT_CINEMA_TWITCH_FORMAT')
FORMAT = TWITCH_FORMAT or 'bestvideo[vcodec^=avc1]+bestaudio[acodec^=mp4a]/best[ext=mp4][vcodec^=avc1]'
OUTPUT_TEMPLATE = '%(title)s/%(title)s.%(ext)s'
METADATA_PATH = Path('/fauteuil-metadata')
MAX_AUDIO_TRACKS = 4
MP4_LANGUAGES = {
    'ar': 'ara', 'cs': 'ces', 'de': 'deu', 'en': 'eng', 'es': 'spa',
    'fr': 'fra', 'hi': 'hin', 'id': 'ind', 'it': 'ita', 'ja': 'jpn',
    'ko': 'kor', 'nl': 'nld', 'pl': 'pol', 'pt': 'por', 'ru': 'rus',
    'sv': 'swe', 'th': 'tha', 'tr': 'tur', 'uk': 'ukr', 'vi': 'vie', 'zh': 'zho',
}
NON_STANDARD_AUDIO = re.compile(
    r'auto[ -]?(?:dub|traduit)|automat(?:ic|ique)|audio[ -]?description|descriptive|doublage ia',
    re.I,
)


def language(track):
    tag = str(track.get('language') or '').lower()
    if re.fullmatch(r'[a-z]{2,3}(?:-[a-z0-9]{2,8})*', tag) and not tag.endswith('-desc'):
        return tag.split('-')[0]
    return ''


def playback_formats(info):
    selected = info.get('requested_formats') or [info]
    if len(selected) != 2:
        return selected
    available = {}
    for track in info.get('formats', ()):
        code = language(track)
        if not (code and track.get('vcodec') == 'none'
                and str(track.get('acodec')).startswith('mp4a')
                and not track.get('has_drm')
                and track.get('protocol', 'https') in ('http', 'https')
                and not NON_STANDARD_AUDIO.search(track.get('format_note') or '')
                and (track.get('language_preference') or 0) > -10):
            continue
        rank = (
            (track.get('language_preference') or 0) >= 10,
            'drc' not in (track.get('format_note') or '').lower(),
            track.get('abr') or track.get('tbr') or 0,
            track.get('language_preference') or 0,
        )
        if code not in available or rank > available[code][0]:
            available[code] = (rank, track)
    if not available:
        return selected

    original = next((code for code, (rank, _) in available.items() if rank[0]), None)
    preferred = language(selected[1])
    if original:
        primary = available[original][1]
    elif preferred in available:
        primary = available[preferred][1]
    elif NON_STANDARD_AUDIO.search(selected[1].get('format_note') or ''):
        primary = max(available.values(), key=lambda entry: entry[0])[1]
    else:
        primary = selected[1]
    candidates = sorted(available, key=lambda code: (code not in ('fr', 'en'), code != 'fr', code))
    alternates = [available[code][1] for code in candidates if code != language(primary)]
    return [selected[0], primary, *alternates[:MAX_AUDIO_TRACKS - 1]]


def audio_metadata(tracks):
    flags = []
    for index, track in enumerate(tracks):
        code = language(track)
        if code:
            iso = MP4_LANGUAGES.get(code, code if len(code) == 3 else 'und')
            flags += ['-metadata:s:a:' + str(index), 'language=' + iso]
        flags += ['-disposition:a:' + str(index), 'default' if index == 0 else '0']
    return flags


def write_state(stage, state):
    target = stage / '.cinema-stream.json'
    temporary = target.with_suffix('.tmp')
    temporary.write_text(json.dumps(state), encoding='utf-8')
    temporary.replace(target)


def remux_stream(info, stage, output):
    streams = playback_formats(info)
    audio = streams[1:] if len(streams) > 1 else streams if streams[0].get('acodec') != 'none' else []
    multitrack = len(audio) > 1
    duration = float(info.get('duration') or 0)
    if duration <= 0 or info.get('live_status') in ('is_live', 'is_upcoming', 'post_live'):
        raise ValueError('Le replay de cette vidéo n’est pas encore disponible.')
    estimated = sum(float(s.get('filesize') or s.get('filesize_approx') or 0) for s in streams)
    if TWITCH_FORMAT:
        estimated = max(estimated, duration * sum(float(s.get('tbr') or 0) for s in streams) * 125)
    reserve = int(os.environ.get('YT_CINEMA_RESERVE_BYTES', 5 * 1024**3))
    required = reserve + 2 * estimated
    available = shutil.disk_usage(stage).free
    if available < required:
        raise ValueError(f'CINEMA_DISK_REQUIRED {int(required)} {available}')
    folder = stage / 'stream'
    folder.mkdir(exist_ok=True)
    state = {'path': str(output.resolve()), 'duration': duration, 'seconds': 0, 'complete': False}
    if multitrack:
        state['audio_tracks'] = len(audio)
        identifiers = [track.get('format_id', '') for track in streams]
        if all(isinstance(ident, str) and re.fullmatch(r'[A-Za-z0-9_.-]+', ident) for ident in identifiers):
            (stage / '.cinema-audio-formats').write_text('+'.join(identifiers) + '\n', encoding='utf-8')
    write_state(stage, state)
    command = ['ffmpeg', '-nostdin', '-hide_banner', '-loglevel', 'error', '-y']
    for stream in streams:
        headers = stream.get('http_headers') or info.get('http_headers') or {}
        # Only yt-dlp supplied header values; never forward local app credentials.
        headers = ''.join(f'{key}: {value}\r\n' for key, value in headers.items()
                          if '\n' not in key + str(value) and '\r' not in key + str(value))
        if str(stream['url']).startswith(('http://', 'https://')):
            command += ['-rw_timeout', '20000000', '-reconnect', '1', '-reconnect_delay_max', '5']
            chunk = stream.get('downloader_options', {}).get('http_chunk_size')
            if os.environ.get('FAUTEUIL_RUNTIME') and isinstance(chunk, int) and chunk > 0:
                # Match the transfer size recommended by the extractor for these two inputs.
                command += ['-request_size', str(chunk), '-initial_request_size', str(min(chunk, 262144)),
                            '-multiple_requests', '1']
            if headers:
                command += ['-headers', headers]
        command += ['-i', stream['url']]
    command += ['-map', '0:v:0']
    if len(streams) > 1:
        for index in range(1, len(streams)):
            command += ['-map', f'{index}:a:0']
    else:
        command += ['-map', '0:a:0?']
    if TWITCH_FORMAT:
        # Twitch supplies ADTS AAC in MPEG-TS. Fragmented MP4 needs AAC config.
        command += ['-bsf:a', 'aac_adtstoasc']
    command += ['-c', 'copy', '-f', 'hls', '-hls_time', '2', '-hls_playlist_type', 'event',
                '-hls_segment_type', 'fmp4', '-hls_flags', 'temp_file', '-progress', 'pipe:1', '-nostats']
    if multitrack:
        renditions = ['v:0,agroup:sound,name:video']
        for index, track in enumerate(audio):
            code = language(track) or 'und'
            default = 'yes' if index == 0 else 'no'
            renditions.append(f'a:{index},agroup:sound,language:{code},default:{default},name:a{index}')
        command += ['-hls_fmp4_init_filename', 'init_%v.mp4',
                    '-hls_segment_filename', str(folder / 'segment_%v_%06d.m4s'),
                    '-var_stream_map', ' '.join(renditions), '-master_pl_name', 'index.m3u8',
                    str(folder / 'rendition_%v.m3u8')]
    else:
        command += ['-hls_fmp4_init_filename', 'init.mp4',
                    '-hls_segment_filename', str(folder / 'segment%06d.m4s'), str(folder / 'index.m3u8')]
    # Metadata extraction skips the wait yt-dlp would apply before downloading.
    available_at = max(stream.get('available_at') or 0 for stream in streams)
    wait = available_at - time()
    if wait > 0:
        sleep(wait)
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as process:
        for line in process.stdout:
            if line.startswith('out_time_us='):
                try:
                    state['seconds'] = max(0, int(line.split('=', 1)[1]) / 1_000_000)
                except ValueError:
                    continue
                write_state(stage, state)
        if process.wait():
            raise ValueError('Le téléchargement a été interrompu. Vérifie ta connexion.')
    if TWITCH_FORMAT and state['seconds'] < duration - 10:
        raise ValueError('Le flux Twitch s’est arrêté avant la fin du replay.')
    state['input_complete'] = True
    write_state(stage, state)
    output.parent.mkdir(parents=True, exist_ok=True)
    partial = output.with_suffix('.part.mp4')
    metadata = {
        'title': info.get('title') or output.stem,
        'artist': info.get('channel') or info.get('uploader'),
        'description': (info.get('description') or '')[:12000],
        'comment': info.get('webpage_url'),
        'date': info.get('upload_date'),
    }
    tags = [arg for key, value in metadata.items() if value for arg in ('-metadata', f'{key}={value}')]
    command = ['ffmpeg', '-nostdin', '-hide_banner', '-loglevel', 'error', '-y']
    if multitrack:
        command += ['-i', str(folder / 'rendition_video.m3u8')]
        for index in range(len(audio)):
            command += ['-i', str(folder / f'rendition_a{index}.m3u8')]
        command += ['-map', '0:v:0']
        for index in range(1, len(audio) + 1):
            command += ['-map', f'{index}:a:0']
    else:
        command += ['-i', str(folder / 'index.m3u8'), '-map', '0']
    subprocess.run([*command, '-c', 'copy', *audio_metadata(audio), *tags,
                    '-movflags', '+faststart', str(partial)], check=True)
    partial.replace(output)
    state.update(complete=True, seconds=duration)
    write_state(stage, state)


def extraction_command(url):
    options = ['--ignore-config'] if TWITCH_FORMAT else ['--extractor-args', 'youtube:lang=fr']
    return ['yt-dlp', *options, '--no-warnings', '--no-playlist',
            '--simulate', '--dump-single-json', '--format-sort', 'lang',
            '--format', FORMAT, '--paths', str(METADATA_PATH), '-o', OUTPUT_TEMPLATE, '--', url]


def write_sidecars(raw, movies):
    # The signed sources and all metadata stay on stdin when yt-dlp reuses them.
    try:
        subprocess.run(
            ['yt-dlp', *(['--ignore-config'] if TWITCH_FORMAT else []),
             '--no-warnings', '--skip-download', '--no-simulate',
             '--write-thumbnail', '--convert-thumbnails', 'jpg',
             '--write-subs', '--sub-langs', 'fr', '--sub-format', 'vtt',
             '--format-sort', 'lang', '--format', FORMAT, '--paths', str(movies),
             '-o', OUTPUT_TEMPLATE, '--load-info-json', '-'],
            input=raw, text=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20,
        )
    except (OSError, subprocess.SubprocessError):
        pass


def main():
    if sys.argv[1] == '--extract':
        command = extraction_command(sys.argv[2])
        os.execvp(command[0], command)
    stage = Path(os.environ['YT_MOVIES_DIR']).resolve()
    movies = stage / 'Movies'
    prepared = stage / '.cinema-startup.json'
    try:
        raw = prepared.read_text(encoding='utf-8')
        prepared.unlink()
    except FileNotFoundError:
        result = subprocess.run(extraction_command(sys.argv[1]), capture_output=True, text=True)
        if result.returncode:
            sys.stderr.write(result.stderr)
            return result.returncode
        raw = result.stdout
    info = json.loads(raw)
    downloads = info.get('requested_downloads') or []
    download = downloads[0] if downloads else info
    filename = download.get('filepath') or download.get('filename') or download.get('_filename')
    if not filename:
        raise ValueError('La source n’a pas fourni de destination vidéo exploitable.')
    relative = Path(filename)
    if relative.is_absolute():
        relative = relative.relative_to(METADATA_PATH)
    output = (movies / relative).with_suffix('.mp4').resolve()
    if movies not in output.parents:
        raise ValueError('Destination du téléchargement invalide.')
    with ThreadPoolExecutor(max_workers=1) as assets:
        if info.get('thumbnails') or info.get('subtitles'):
            assets.submit(write_sidecars, raw, movies)
        remux_stream(info, stage, output)
    support = os.environ.get('FAUTEUIL_DOWNLOAD_SUPPORT') or Path(__file__).with_name('fauteuil-download-support')
    subprocess.run([str(support), 'page', str(output)], check=True)
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
