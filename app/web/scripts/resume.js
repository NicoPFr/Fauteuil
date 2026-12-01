const resumeNotice = document.querySelector('#resumeNotice');
const resumeMessage = document.querySelector('#resumeMessage');
const undoResume = document.querySelector('#undoResume');
let lastHiddenTitle = null;

function renderResumeShelf(items) {
  const seen = new Set();
  const titles = items.filter(item => !item.resume_hidden && (item.progress?.current || 0) > 5)
    .sort((a, b) => b.progress.updated - a.progress.updated)
    .filter(item => {
      const key = contentKey(item);
      if (seen.has(key)) return false;
      seen.add(key);
      return true;
    });
  if (!titles.length) return '';
  return shelf('Reprendre la lecture', titles.map(item => `<div class="resume-tile">${card(item)}
      <button class="nav" type="button" data-hide-resume="${esc(contentKey(item))}"
        aria-label="Masquer ${esc(item.title)} de Reprendre la lecture">Masquer</button></div>`).join(''));
}

async function updateResumeShelf(id, hidden) {
  const response = await fetch('/api/playback/resume', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ id, hidden })
  });
  if (!response.ok || !(await response.json()).ok) throw Error('Impossible de modifier Reprendre la lecture.');
  for (const item of allItems) if (contentKey(item) === id) item.resume_hidden = hidden;
  render(allItems);
}

function showResumeNotice(message, canUndo = false) {
  resumeNotice.hidden = false;
  undoResume.hidden = !canUndo;
  resumeMessage.textContent = message;
}

catalogue.addEventListener('click', async event => {
  const button = event.target.closest('button[data-hide-resume]');
  if (!button) return;
  button.disabled = true;
  const id = button.dataset.hideResume;
  try {
    await updateResumeShelf(id, true);
    lastHiddenTitle = id;
    showResumeNotice('Vidéo masquée de Reprendre la lecture.', true);
    undoResume.focus({ preventScroll: true });
  } catch (error) {
    showResumeNotice(error.message);
  } finally {
    button.disabled = false;
  }
});

undoResume.addEventListener('click', async () => {
  if (!lastHiddenTitle) return;
  undoResume.disabled = true;
  try {
    await updateResumeShelf(lastHiddenTitle, false);
    lastHiddenTitle = null;
    showResumeNotice('Vidéo réaffichée.');
  } catch (error) {
    showResumeNotice(error.message, true);
  } finally {
    undoResume.disabled = false;
  }
});
