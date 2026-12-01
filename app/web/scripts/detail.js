const detailParams = new URLSearchParams(location.search);
const id = detailParams.get('id');
const previousView = detailParams.get('from') || '';
const returnHash = previousView.startsWith('#') && previousView.length <= 2048 ? previousView : '';
const el = name => document.getElementById(name);
const watch = el('watch');
const restartDetail = el('restartDetail');
const keep = el('keepBtn');
const status = el('status');
const cover = el('cover');
cover.addEventListener('error', () => cover.classList.remove('ready'));
cover.addEventListener('load', () => cover.classList.add('ready'));
let item = {};

async function request(path, body) {
  const response = await fetch(path, body === undefined ? {} : {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body)
  });
  if (!response.ok) throw Error('Impossible de charger cette vidéo.');
  const result = await response.json();
  if (result.error) throw Object.assign(new Error(result.error), { code: result.code });
  return result;
}

const onlineOnlyStates = {
  is_live: 'En direct sur YouTube · indisponible hors ligne',
  is_upcoming: 'Diffusion à venir · indisponible hors ligne',
  post_live: 'Replay en préparation sur YouTube',
  restricted: 'Accès restreint sur YouTube'
};

function updateAvailability() {
  const offline = item.local || item.downloaded;
  const auth = !offline && item.youtube_state === 'auth_required';
  const limitation = offline ? '' : onlineOnlyStates[item.youtube_state];
  const availability = item.kept ? 'Conservée hors ligne' : offline ? 'Disponible hors ligne'
    : auth ? 'Vérification demandée par YouTube' : limitation || 'Connexion requise pour télécharger';
  el('meta').textContent = [item.channel, item.genre, item.duration ? Math.floor(item.duration / 60) + ' min' : '', availability]
    .filter(Boolean).join(' · ');
  watch.textContent = auth ? 'Réessayer' : item.progress?.current > 10
    ? '▶ Reprendre à ' + Math.floor(item.progress.current / 60) + ' min'
    : '▶ Lire';
  watch.hidden = Boolean(limitation);
  restartDetail.hidden = Boolean(limitation) || !(item.progress?.current > 5);
  keep.hidden = Boolean(item.local || item.kept || limitation);
  el('removeDownloadBtn').hidden = Boolean(item.local || !item.downloaded);
}

function renderFilterLinks(container, labels, filter) {
  container.replaceChildren(...labels.map(label => {
    const link = document.createElement('a');
    link.textContent = label;
    link.href = '/#' + new URLSearchParams({ vue: 'catalogue', [filter]: label });
    return link;
  }));
  container.hidden = !labels.length;
}

function renderDetails() {
  el('title').textContent = item.title || 'Vidéo';
  const topics = item.topics || [];
  const tags = (item.tag_labels || item.tags || []).filter(label => !topics.includes(label));
  renderFilterLinks(el('detailTopics'), topics, 'genre');
  renderFilterLinks(el('detailTags'), tags, 'tag');
  el('desc').textContent = item.description || (item.metadata_pending ? 'Chargement du synopsis…' : 'Aucune description fournie.');
  el('desc').setAttribute('aria-busy', String(Boolean(item.metadata_pending)));
  if (item.thumbnail && cover.getAttribute('src') !== item.thumbnail) {
    cover.classList.remove('ready');
    cover.src = item.thumbnail;
  }
  el('saveBtn').textContent = item.watchlisted ? '✓ Dans Ma liste' : '＋ Ma liste';
  updateAvailability();
}

async function init() {
  if (!id) throw Error('Fiche vidéo introuvable.');
  const url = '/api/details?id=' + encodeURIComponent(id);
  item = await request(url + '&preview=1');
  renderDetails();
  if (item.notice) status.textContent = item.notice;
  watch.disabled = restartDetail.disabled = false;
  if (detailParams.get('autoplay') === '1') {
    detailParams.delete('autoplay');
    history.replaceState(null, '', '/detail?' + detailParams);
    if (!watch.hidden) return launch();
  }
  if (!item.metadata_pending) return;

  try {
    const full = await request(url);
    for (const field of ['title', 'channel', 'description', 'duration', 'genre', 'tags', 'topics', 'tag_labels', 'thumbnail', 'youtube_state']) {
      if (Object.hasOwn(full, field)) item[field] = full[field];
    }
    if (full.notice && !status.textContent) status.textContent = full.notice;
  } catch (error) {
    if (!status.textContent) status.textContent = error.message;
  } finally {
    item.metadata_pending = false;
    renderDetails();
  }
}

function trackDownload() {
  const progress = el('downloadProgress');
  const controller = new AbortController();
  let timer;
  progress.hidden = false;
  progress.removeAttribute('value');

  const poll = async () => {
    try {
      const response = await fetch('/api/download/status?id=' + encodeURIComponent(id), { signal: controller.signal });
      const state = await response.json();
      if (controller.signal.aborted || !state.active) return;
      if (state.phase === 'processing') {
        status.textContent = 'Finalisation…';
        progress.value = 100;
      } else if (state.phase === 'downloading' && Number.isFinite(state.percent)) {
        status.textContent = 'Préparation de la vidéo · ' + Math.floor(state.percent) + ' %';
        progress.value = state.percent;
      } else {
        status.textContent = 'Préparation…';
        progress.removeAttribute('value');
      }
    } catch {}
    finally {
      if (!controller.signal.aborted) timer = setTimeout(poll, 1000);
    }
  };
  timer = setTimeout(poll, 400);
  return () => {
    controller.abort();
    clearTimeout(timer);
    progress.hidden = true;
  };
}

async function launch(start = item.progress?.current || 0) {
  if (watch.disabled || watch.hidden) return;
  const offline = item.local || item.downloaded;
  status.textContent = offline ? 'Ouverture de la vidéo…' : 'Préparation de la vidéo…';
  watch.disabled = restartDetail.disabled = keep.disabled = true;
  const stopTracking = offline ? null : trackDownload();
  try {
    const result = await request('/api/play', { id, start });
    if (!result.media_url) throw Error('Le fichier vidéo est indisponible.');
    const params = new URLSearchParams({
      play: result.media_url, path: result.path, id: result.id || id, detail: id, start,
      duration: result.duration || 0, title: item.title || ''
    });
    if (detailParams.get('playlist')) { params.set('playlist', detailParams.get('playlist')); params.set('position', detailParams.get('position') || '0'); }
    location.href = '/?' + params + returnHash;
  } catch (error) {
    status.textContent = error.message;
    if (error.code === 'youtube_auth_required') {
      item.youtube_state = 'auth_required';
      updateAvailability();
    }
    watch.disabled = restartDetail.disabled = keep.disabled = false;
    watch.textContent = 'Réessayer';
  } finally {
    stopTracking?.();
  }
}

async function keepOffline() {
  watch.disabled = restartDetail.disabled = keep.disabled = true;
  status.textContent = item.downloaded ? 'Enregistrement dans Hors ligne…' : 'Téléchargement pour Hors ligne…';
  const stopTracking = item.downloaded ? null : trackDownload();
  try {
    const result = await request('/api/download/keep', { id });
    item.kept = Boolean(result.kept);
    item.local = item.local || Boolean(result.local);
    item.downloaded = true;
    updateAvailability();
    status.textContent = 'Vidéo prête dans Hors ligne.';
  } catch (error) {
    status.textContent = error.message;
    if (error.code === 'youtube_auth_required') {
      item.youtube_state = 'auth_required';
      updateAvailability();
    }
  } finally {
    stopTracking?.();
    watch.disabled = restartDetail.disabled = keep.disabled = false;
  }
}

const removeDialog = el('removeDialog');
removeDialog.addEventListener('close', async () => {
  const confirmed = removeDialog.returnValue === 'remove';
  removeDialog.returnValue = '';
  if (!confirmed) return;
  const button = el('removeDownloadBtn');
  watch.disabled = restartDetail.disabled = keep.disabled = button.disabled = true;
  try {
    const result = await request('/api/download/remove', { id });
    if (!result.ok) throw Error('Impossible de retirer ce téléchargement.');
    item.downloaded = item.kept = false;
    updateAvailability();
    status.textContent = 'La copie hors ligne a été placée dans la Corbeille.';
    if (item.thumbnail?.startsWith('/api/thumb?')) {
      cover.classList.remove('ready');
      cover.removeAttribute('src');
    }
  } catch (error) {
    status.textContent = error.message;
  } finally {
    watch.disabled = restartDetail.disabled = keep.disabled = button.disabled = false;
  }
});

async function toggleWatchlist() {
  const button = el('saveBtn');
  if (!item.title) return;
  button.disabled = true;
  try {
    const { saved } = await request('/api/watchlist', {
      id, title: item.title, thumbnail: item.thumbnail,
      duration: item.duration, channel: item.channel, remove: Boolean(item.watchlisted)
    });
    item.watchlisted = saved;
    button.textContent = saved ? '✓ Dans Ma liste' : '＋ Ma liste';
  } catch (error) {
    status.textContent = error.message;
  } finally {
    button.disabled = false;
  }
}

function home() {
  if (document.referrer && new URL(document.referrer).origin === location.origin) history.back();
  else location.href = '/' + returnHash;
}
el('saveBtn').addEventListener('click', toggleWatchlist);
init().catch(error => { status.textContent = error.message; });
