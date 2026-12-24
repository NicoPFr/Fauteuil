# Synthetic AVKit test media

These clips are synthetic fixtures under the repository’s license. The native
tests copy the 45-second H.264 clip into the temporary catalogue and check its
French description. They segment the 25-second clip into HLS with default Japanese
and alternate French audio labels, and remux the same segments back into MP4 to
exercise AVKit’s fallback. The audio tracks contain test tones.

The test runner uses the `ffmpeg` and `ffprobe` executables in
`FAUTEUIL_TEST_FFMPEG_DIR` when set. It copies encoded tracks, so the build shipped
in the app can run the tests without `lavfi` or `libx264`.

To regenerate the files from the repository root, use a development FFmpeg that
provides `lavfi` and `libx264`.

```bash
ffmpeg -nostdin -loglevel error -f lavfi -i color=red:s=160x90:r=12 \
  -t 45 -c:v libx264 -pix_fmt yuv420p -metadata description="Épisode de démonstration." \
  -movflags +faststart tests/macos/media/local.mp4

ffmpeg -nostdin -loglevel error -f lavfi -i testsrc2=s=192x108:r=12 \
  -f lavfi -i sine=sample_rate=48000 -f lavfi -i sine=frequency=660:sample_rate=48000 \
  -t 25 -map 0:v:0 -map 1:a:0 -map 2:a:0 \
  -c:v libx264 -preset slow -crf 34 -pix_fmt yuv420p -g 24 -sc_threshold 0 \
  -c:a aac -b:a 32k -metadata:s:a:0 language=jpn -metadata:s:a:1 language=fra \
  -movflags +faststart tests/macos/media/two-audio-tracks.mp4
```

`embedded-subtitles.mp4` uses five seconds of the local test clip and an authored
French text cue. It tests enabling and disabling a subtitle track embedded in
the file, independently of the WebVTT sidecar test. A development FFmpeg can
remux it using `-t 5 -map 0:v:0 -map 1:s:0 -c:v copy -c:s mov_text
-metadata:s:s:0 language=fra -movflags +faststart` with the local clip and a
four-second SRT cue as inputs.
