const playbackSpeed = document.querySelector('#playbackSpeed');
const profileAutoplay = document.querySelector('#profileAutoplay');
const preferencesStatus = document.querySelector('#playbackPreferencesStatus');
let playbackPreferences = null;
let preferencesRevision = 0;
let preferenceWrites = Promise.resolve();

function syncPlaybackSettings() {
  profileAutoplay.disabled = !playbackPreferences;
  profileAutoplay.checked = playbackPreferences?.autoplay ?? true;
  document.querySelector('#autoplayNext').checked = profileAutoplay.checked;
  const speed = playbackPreferences?.speed ?? 1;
  playbackSpeed.value = String(speed);
  movie.defaultPlaybackRate = speed;
  movie.playbackRate = speed;
  if (nextEpisodeTimer && !profileAutoplay.checked) cancelNextEpisode();
}

async function loadPlaybackPreferences() {
  const revision = ++preferencesRevision;
  try {
    await preferenceWrites;
    if (revision !== preferencesRevision) return;
    const response = await fetch('/api/playback/preferences');
    if (!response.ok) return;
    const settings = await response.json();
    if (revision !== preferencesRevision) return;
    playbackPreferences = settings;
    syncPlaybackSettings();
  } catch {}
}

function savePlaybackPreferences(changes) {
  const revision = ++preferencesRevision;
  const profile = playbackPreferences?.profile;
  const request = preferenceWrites.then(async () => {
    const response = await fetch('/api/playback/preferences', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ profile, ...changes })
    });
    if (!response.ok) throw Error('Impossible d’enregistrer la préférence.');
    const settings = await response.json();
    if (!settings.ok) throw Error(settings.error);
    if (revision !== preferencesRevision) return false;
    playbackPreferences = settings;
    syncPlaybackSettings();
    return true;
  });
  // A failed save must leave the queue usable and restore the previous selection.
  preferenceWrites = request.catch(() => {});
  return request.catch(error => {
    if (revision === preferencesRevision) {
      syncPlaybackSettings();
      loadPlaybackPreferences();
    }
    throw error;
  });
}

profileAutoplay.addEventListener('change', async () => {
  preferencesStatus.hidden = true;
  try {
    await savePlaybackPreferences({ autoplay: profileAutoplay.checked });
  } catch (error) {
    preferencesStatus.hidden = false;
    preferencesStatus.textContent = error.message;
  }
});

playbackSpeed.addEventListener('change', async () => {
  try {
    await savePlaybackPreferences({ speed: Number(playbackSpeed.value) });
  } catch (error) {
    showPlayerError(error.message);
  }
});
