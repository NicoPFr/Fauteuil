(() => {
  'use strict';

  const size = 192;
  const root = document.documentElement;
  const bridge = window.webkit?.messageHandlers?.appearanceIcon;
  if (!bridge) return;

  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = size;
  const ctx = canvas.getContext('2d');
  if (!ctx) return;
  let logo;
  let change = 0;

  function loadLogo() {
    if (!logo) {
      logo = new Promise(resolve => {
        const image = new Image();
        image.onload = () => resolve(image);
        image.onerror = () => resolve(null);
        image.src = '/brand.png';
      });
    }
    return logo;
  }

  function roundedTile(inset, radius) {
    const end = size - inset;
    ctx.beginPath();
    ctx.moveTo(inset + radius, inset);
    ctx.arcTo(end, inset, end, end, radius);
    ctx.arcTo(end, end, inset, end, radius);
    ctx.arcTo(inset, end, inset, inset, radius);
    ctx.arcTo(inset, inset, end, inset, radius);
    ctx.closePath();
  }

  function medallion(mark, x, y, diameter, tint, ink) {
    ctx.fillStyle = ink;
    ctx.strokeStyle = tint;
    ctx.lineWidth = 2;
    ctx.beginPath();
    ctx.arc(x, y, diameter / 2, 0, Math.PI * 2);
    ctx.fill();
    ctx.stroke();
    ctx.fillStyle = tint;
    ctx.font = `${diameter * .59}px Georgia, "Apple Symbols", serif`;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(mark, x, y + 1);
  }

  async function drawIcon() {
    const request = ++change;
    const theme = root.dataset.appearance;
    if (!theme) return;
    const image = await loadLogo();
    if (request !== change) return;
    const css = getComputedStyle(root);
    const value = name => css.getPropertyValue(name).trim();
    const accent = value('--accent') || value('--coral') || '#efb784';
    const base = value('--glow') || value('--ink') || '#30242d';
    const mark = value('--vitrine-emblem').slice(1, -1) || '✦';

    ctx.clearRect(0, 0, size, size);
    ctx.save();
    roundedTile(9, 36);
    ctx.clip();
    const backdrop = ctx.createLinearGradient(22, 8, 165, 175);
    backdrop.addColorStop(0, accent);
    backdrop.addColorStop(.48, base);
    backdrop.addColorStop(1, '#11121d');
    ctx.fillStyle = backdrop;
    ctx.fillRect(0, 0, size, size);

    ctx.save();
    ctx.translate(96, 95);
    ctx.fillStyle = accent;
    ctx.globalAlpha = .26;
    for (let spoke = 0; spoke < 12; spoke++) {
      ctx.rotate(Math.PI / 6);
      ctx.beginPath();
      ctx.moveTo(0, 0);
      ctx.arc(0, 0, 150, 0, .12);
      ctx.fill();
    }
    ctx.restore();
    roundedTile(15, 31);
    ctx.lineWidth = 2;
    ctx.strokeStyle = '#fff9e3a8';
    ctx.stroke();
    roundedTile(21, 26);
    ctx.lineWidth = 1;
    ctx.strokeStyle = '#24172da9';
    ctx.stroke();

    if (image) {
      ctx.save();
      ctx.shadowBlur = 17;
      ctx.shadowColor = '#000b';
      ctx.shadowOffsetY = 6;
      ctx.drawImage(image, 37, 36, 113, 113);
      ctx.restore();
    } else {
      medallion(mark, 96, 96, 101, accent, base);
    }
    medallion(mark, 146, 145, 51, '#fff1c7', base);
    for (const [x, y] of [[33, 45], [151, 42], [41, 147], [129, 28]]) {
      ctx.fillStyle = '#fff0bd';
      ctx.beginPath();
      ctx.moveTo(x, y - 5);
      ctx.lineTo(x + 2, y - 1);
      ctx.lineTo(x + 5, y);
      ctx.lineTo(x + 2, y + 1);
      ctx.lineTo(x, y + 5);
      ctx.lineTo(x - 2, y + 1);
      ctx.lineTo(x - 5, y);
      ctx.lineTo(x - 2, y - 1);
      ctx.fill();
    }
    ctx.restore();
    bridge.postMessage(canvas.toDataURL('image/png').split(',')[1]);
  }

  document.addEventListener('appearancechange', drawIcon);
  drawIcon();
})();
