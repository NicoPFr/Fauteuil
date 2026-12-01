(() => {
  'use strict';

  const decorations = {
    spring: ['flower', '#ef88ad', '#ffdf72', '#d9a3f0', '#6e4930'],
    summer: ['sun', '#ffba3d', '#ff7548', '#fce785', '#885227'],
    autumn: ['leaf', '#ffbd4d', '#f76234', '#ae2723', '#803525'],
    winter: ['snow', '#f5ffff', '#9ae9ff', '#2999dd', '#51738e'],
    valentine: ['heart', '#ff749e', '#e93765', '#ffbbc9', '#862854'],
    carnival: ['ribbon', '#ffc645', '#ee62bc', '#89e9aa', '#7948ac'],
    easter: ['egg', '#f9b4d1', '#99dfbe', '#ffc767', '#8152a5'],
    music: ['note', '#fcab70', '#ee5792', '#ffdd8b', '#833352'],
    bastille: ['firework', '#6da4ff', '#fff0d7', '#ff6c72', '#4855a6'],
    halloween: ['pumpkin', '#ffad3b', '#fa6b27', '#ffc372', '#852f41'],
    christmas: ['bauble', '#eb465f', '#ffd274', '#72af70', '#436746'],
    newyear: ['firework', '#ffce69', '#fff3ba', '#d7a8ff', '#8660a5'],
    deco: ['fan', '#f3c673', '#c99143', '#ffeeae', '#765029'],
    neon: ['diamond', '#ff64c8', '#76fbea', '#b49aff', '#7347a0'],
    starlight: ['star', '#ffe48c', '#bda8ff', '#a6dcff', '#505387']
  };

  // Each piece uses a 100-point drawing so it can be reused at several scales.
  const leaf = new Path2D('M0 47C-5 24-13 26-40 16L-30 7-49-14-26-14-28-32-10-22 0-49 10-22 28-32 26-14 49-14 30 7 40 16C13 26 5 24 0 47Z');
  const leafVeins = new Path2D('M0 47V-38M0 7-25-12M0 7 25-12M0 23-18 10M0 23 18 10');
  const heart = new Path2D('M0 42C-88-10-34-68 0-23 34-68 88-10 0 42Z');
  const egg = new Path2D('M0-48C24-48 47-9 42 16 37 55-37 55-42 16-47-9-24-48 0-48Z');
  const ribbon = new Path2D('M-40-35C5-53 57-36 24-8 0 10-38 10-16 24-6 31 17 30 36 24L37 38C-8 55-46 43-36 21-28 2 34-15 11-26 0-32-18-29-37-20Z');
  const diamond = new Path2D('M0-48 47 0 0 48-47 0Z');
  const note = new Path2D('M-13 22V-34L44-46V9C44 30 9 38 9 19 9 9 22 3 34 6V-24L-3-16V31C-3 53-40 57-40 39-40 29-27 21-13 22Z');
  const star = new Path2D('M0-49 12-14 47-14 19 9 29 44 0 23-29 44-19 9-47-14-12-14Z');
  const petal = new Path2D('M-3 42C-35 10-31-30-11-42 9-53 31-36 26-15 23 4 10 30-3 42Z');
  const pumpkinFace = new Path2D('M-25 1-15-10-8 3ZM8 3 15-10 25 1ZM-23 13C-10 32 10 32 23 13L9 18 4 13-2 19-10 14Z');
  const shapes = { leaf, heart, egg, ribbon, diamond, note, star, petal };
  const embellishments = {
    spring: [
      [['M-19-3C-49-44-1-51 7-10C21-50 54-29 28-4Z', '#e1faff'],
       ['M-37 9C-35-17 37-25 40 6C40 41-39 42-37 9Z', '#ffc54a'],
       ['M-22-5Q-11 11-17 30M0-13Q12 7 4 32M25-12Q35 7 29 23M-29-4Q-47-21-48-12', null]],
      [['M-25 31Q-10 5 19-42M-10 12Q-46-12-28-24Q-9-23-10 12M5-8Q12-39 38-27Q35-4 5-8', '#8aba62'],
       ['M12-28C5-41 28-58 37-43C41-30 25-21 12-28Z', '#fbd1da']]
    ],
    summer: [[['M0 43C-70 10-43-43 0-45C43-43 70 10 0 43Z', '#ffb197'],
      ['M0 38L-38-12M0 38L-22-33M0 38V-41M0 38L22-33M0 38L38-12', null]]],
    autumn: [
      [['M-29-9C-29 15-14 43 1 48C20 40 32 12 29-12Z', '#de9147'],
       ['M-34-11C-37-36 28-45 35-17C32-4-33 1-34-11Z', '#88472a'],
       ['M-28-19L-15-34M-13-11L5-37M4-11L22-33M20-13L31-26M1-34Q-1-49 12-49', null]],
      [['M-9-5Q-9 17-24 35Q0 47 24 35Q10 19 10-6Z', '#ffedc4'],
       ['M-43-4C-36-55 39-55 45-7Q14 13-43-4Z', '#cb4035'],
       ['M-22-24a5 4 0 1 0 10 0a5 4 0 1 0-10 0M1-33a6 4 0 1 0 12 0a6 4 0 1 0-12 0M19-15a5 4 0 1 0 10 0a5 4 0 1 0-10 0', '#ffeccb']]
    ],
    winter: [[['M0-46L28-17 21 23 0 47-21 23-28-17Z', '#a5e8ff'],
      ['M0-46L-11-9 0 47 11-9ZM-28-17L-11-9 11-9 28-17M-21 23L0 32 21 23', '#e3f8fd']]],
    valentine: [[['M-43-27H43V28H-43Z', '#ffe0dc'],
      ['M-43-27L0 3 43-27M-43 28L-10 0M43 28L10 0', null],
      ['M0 17C-35-2-12-20 0-7C12-20 35-2 0 17Z', '#d53c5f']]],
    carnival: [[['M-45-17Q-15-35 0-11Q15-35 45-17L34 17Q18 28 0 9Q-18 28-34 17Z', '#df8bff'],
      ['M-34-7Q-20-11-13 4Q-24 7-34-7ZM34-7Q20-11 13 4Q24 7 34-7Z', '#fff0b7']]],
    easter: [[['M-11-19Q-1-28 18-15Q13 23-27 48Q-28 16-11-19Z', '#ff9d46'],
      ['M2-19Q-8-51 5-50Q19-45 8-17Q26-50 38-39Q43-26 13-15Z', '#91c264'],
      ['M-12-5L6 0M-16 12L-4 15', null]]],
    music: [[['M-42 0a42 42 0 1 0 84 0a42 42 0 1 0-84 0', '#322837'],
      ['M-31 0a31 31 0 1 0 62 0a31 31 0 1 0-62 0M-23 0a23 23 0 1 0 46 0a23 23 0 1 0-46 0', null],
      ['M-12 0a12 12 0 1 0 24 0a12 12 0 1 0-24 0', '#ff937c']]],
    bastille: [[['M-27-26V39M-25-23Q0-38 31-24V12Q0-1-25 13Z', '#ffeded'],
      ['M-25-23Q-15-27-6-28V6L-25 13Z', '#4b75da'],
      ['M13-29L31-24V12L13 7Z', '#ea5465']]],
    halloween: [[['M-51-25Q-30-40-11-7L-6-18 0-11 7-18 12-6Q29-41 51-25L39 4 25 0 17 21 0 12-17 21-25 0-39 4Z', '#472857'],
      ['M-6 0L-3 2M6 0L3 2', '#ffd89d']]],
    christmas: [[['M0-49L29-13H16L39 12H24L47 37H-47L-24 12H-39L-16-13H-29Z', '#68a86c'],
      ['M-7 38H7V48H-7Z', '#b0744c'],
      ['M-18 1Q0 12 17 0M-31 19Q-5 34 29 17', '#ffe1a1']]],
    newyear: [[['M-30 41L-16-27 29 18Z', '#ffbc5a'],
      ['M-20 16L5 31M-13-8L20 17M0-30Q1-51 17-42M21-22Q38-32 44-20M36 1L48-5', null]]],
    deco: [[['M0-47L36-18V19L0 46-36 19V-18Z', '#e9bc71'],
      ['M0-35L26-15V15L0 35-26 15V-15ZM-26-15L0 1 26-15M0 1V35M-36 19L0-4 36 19', null]]],
    neon: [[['M-44-28H44V28H-44Z', '#b1faff'],
      ['M-32-17H32V5H-32ZM-24 24L-18 11H18L24 24Z', '#f17bc5'],
      ['M-22-7a5 5 0 1 0 10 0a5 5 0 1 0-10 0M12-7a5 5 0 1 0 10 0a5 5 0 1 0-10 0', '#5c397b']]],
    starlight: [[['M-30 0a30 30 0 1 0 60 0a30 30 0 1 0-60 0', '#ad91ed'],
      ['M-27-13C-61-7-53 5-26 10C18 20 66 5 49-7C42-12 34-14 28-14M-13-18Q-4-27 8-20', null]]]
  };
  const accents = Object.fromEntries(Object.entries(embellishments).map(([theme, drawings]) => [
    theme, drawings.map(drawing => drawing.map(([path, color]) => [new Path2D(path), color]))
  ]));

  function tint(ctx, color, light) {
    const gradient = ctx.createLinearGradient(-32, -46, 35, 41);
    gradient.addColorStop(0, light);
    gradient.addColorStop(.6, color);
    gradient.addColorStop(1, color);
    return gradient;
  }

  function ellipse(ctx, x, y, width, height) {
    ctx.beginPath();
    ctx.ellipse(x, y, width, height, 0, 0, Math.PI * 2);
  }

  function spokes(ctx, count, from, to, detail) {
    ctx.save();
    for (let i = 0; i < count; i++) {
      ctx.rotate(2 * Math.PI / count);
      ctx.beginPath();
      ctx.moveTo(0, from);
      ctx.lineTo(0, to);
      if (detail) {
        ctx.moveTo(-8, to + 12);
        ctx.lineTo(0, to + 5);
        ctx.lineTo(8, to + 12);
      }
      ctx.stroke();
    }
    ctx.restore();
  }

  function piece(ctx, kind, x, y, size, angle, color, light, stem, tilt = 1) {
    ctx.save();
    ctx.translate(x, y);
    ctx.rotate(angle);
    ctx.scale(tilt * size / 100, size / 100);
    ctx.fillStyle = tint(ctx, color, light);
    ctx.strokeStyle = stem;
    ctx.lineWidth = 3;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    const shape = shapes[kind];
    if (shape) {
      ctx.fill(shape);
      ctx.stroke(shape);
      if (kind === 'leaf') {
        ctx.strokeStyle = '#632e1f97';
        ctx.lineWidth = 1.8;
        ctx.stroke(leafVeins);
      } else if (kind === 'egg' || kind === 'diamond') {
        ctx.save();
        ctx.clip(shape);
        ctx.strokeStyle = '#fff7ce';
        ctx.lineWidth = 4;
        for (const y of [-24, -4, 16, 36]) {
          ctx.beginPath();
          ctx.moveTo(-50, y);
          ctx.lineTo(-22, y - 8);
          ctx.lineTo(0, y);
          ctx.lineTo(22, y - 8);
          ctx.lineTo(50, y);
          ctx.stroke();
        }
        ctx.restore();
      }
    } else if (kind === 'flower') {
      for (let i = 0; i < 6; i++) {
        ctx.rotate(Math.PI / 3);
        ellipse(ctx, 0, -23, 15, 26);
        ctx.fill();
        ctx.stroke();
      }
      ellipse(ctx, 0, 0, 13, 13);
      ctx.fillStyle = '#ffd447';
      ctx.fill();
    } else if (kind === 'snow' || kind === 'firework') {
      ctx.strokeStyle = color;
      ctx.lineWidth = kind === 'snow' ? 5 : 4;
      spokes(ctx, kind === 'snow' ? 6 : 11, kind === 'snow' ? 0 : -17, -46, kind === 'snow');
      ellipse(ctx, 0, 0, 6, 6);
      ctx.fillStyle = light;
      ctx.fill();
    } else if (kind === 'sun') {
      ctx.strokeStyle = color;
      ctx.lineWidth = 5;
      spokes(ctx, 12, -36, -49, false);
      ellipse(ctx, 0, 0, 28, 28);
      ctx.fill();
      ctx.stroke();
    } else if (kind === 'pumpkin') {
      ctx.fillRect(-5, -40, 10, 16);
      for (const offset of [-20, 20, 0]) {
        ellipse(ctx, offset, 4, 27, 31);
        ctx.fill();
        ctx.stroke();
      }
      ctx.fillStyle = '#562319';
      ctx.fill(pumpkinFace);
    } else if (kind === 'bauble') {
      ctx.fillRect(-9, -47, 18, 14);
      ellipse(ctx, 0, 0, 36, 36);
      ctx.fill();
      ctx.stroke();
      ctx.fillStyle = '#fff4c591';
      ellipse(ctx, -12, -12, 7, 13);
      ctx.fill();
    } else if (kind === 'fan') {
      ctx.beginPath();
      ctx.moveTo(0, 34);
      ctx.arc(0, 34, 62, -2.5, -.64);
      ctx.closePath();
      ctx.fill();
      ctx.stroke();
      for (let angle = -2.37; angle < -.65; angle += .23) {
        ctx.beginPath();
        ctx.moveTo(0, 34);
        ctx.lineTo(Math.cos(angle) * 60, 34 + Math.sin(angle) * 60);
        ctx.stroke();
      }
    }
    ctx.restore();
  }

  function detail(ctx, drawing, x, y, size, angle, ink) {
    ctx.save();
    ctx.translate(x, y);
    ctx.rotate(angle);
    ctx.scale(size / 100, size / 100);
    ctx.strokeStyle = ink;
    ctx.lineWidth = 3.2;
    ctx.lineJoin = 'round';
    ctx.lineCap = 'round';
    for (const [path, fill] of drawing) {
      if (fill) {
        ctx.fillStyle = tint(ctx, fill, '#fff5cb');
        ctx.fill(path);
      }
      ctx.stroke(path);
    }
    ctx.restore();
  }

  const branches = [
    [.25, .32, .92, -.7], [.31, .75, 1.05, .55], [.42, .22, .9, -.78],
    [.48, .63, 1.2, .44], [.59, .34, 1.4, -.45], [.67, .78, 1.1, .7],
    [.76, .22, 1.45, -.67], [.83, .67, 1.4, .35], [.93, .32, 1.38, -.8],
    [1.01, .86, 1.1, .52]
  ];
  const edgeBranches = [
    [.89, .07, .85, -.8], [.51, .18, .89, -.42], [.88, .29, 1.18, .8],
    [.47, .41, 1.05, -.54], [.84, .54, .86, .73], [.52, .67, 1.23, -.6],
    [.9, .80, 1.1, .66], [.43, .91, .93, -.69]
  ];
  const themesWithBranches = new Set(['leaf', 'flower', 'bauble']);
  const movement = {
    petal: [.66, 43, .91, 1],
    leaf: [1.12, 35, 1.5, 1],
    snow: [.57, 13, .42, 1],
    sun: [.46, 31, .36, -1],
    ribbon: [1.3, 47, 1.43, 1],
    heart: [.65, 21, .43, -1],
    firework: [1.2, 22, .52, -1],
    star: [.42, 33, .41, -1],
    note: [.77, 29, 1.17, -1]
  };

  function drawFrame(stage) {
    const { still: ctx, width: w, height: h, size } = stage;
    const [kind, ...palette] = decorations[stage.theme];
    const branchColor = palette[3];
    const positions = stage.edge ? edgeBranches : branches;
    const details = accents[stage.theme];
    ctx.clearRect(0, 0, w, h);
    if (themesWithBranches.has(kind)) {
      ctx.lineCap = 'round';
      ctx.strokeStyle = branchColor;
      ctx.lineWidth = Math.max(3, size * .062);
      ctx.beginPath();
      if (stage.edge) {
        ctx.moveTo(w * .89, h * 1.05);
        ctx.bezierCurveTo(w * .52, h * .72, w * .88, h * .42, w * .79, h * -.05);
      } else {
        ctx.moveTo(w * .13, h * 1.03);
        ctx.bezierCurveTo(w * .46, h * .88, w * .56, h * .42, w * 1.04, h * .52);
      }
      ctx.stroke();
      ctx.lineWidth = Math.max(2, size * .031);
      for (const [x, y] of positions) {
        ctx.beginPath();
        if (stage.edge) {
          ctx.moveTo(w * .78, h * (y + .1));
          ctx.quadraticCurveTo(w * (x + .15), h * (y + .065), w * x, h * y);
        } else {
          ctx.moveTo(w * Math.min(1.06, x + .11), h * (.98 - x * .51));
          ctx.quadraticCurveTo(w * (x + .04), h * (y + .29), w * x, h * y);
        }
        ctx.stroke();
      }
    }
    for (const [i, [x, y, scale, angle]] of positions.entries()) {
      if (kind === 'flower') {
        piece(ctx, 'leaf', x * w - size * .27, y * h + size * .25, size * .67, -1.2, '#448653', '#a0c360', '#385738');
      }
      const color = palette[i % 3];
      const light = palette[(i + 1) % 3];
      piece(ctx, kind, x * w, y * h, scale * size, angle, color, light, branchColor);
    }
    for (const [i, [x, y]] of positions.entries()) {
      const detailX = (stage.edge ? x * .65 + .05 : x - .075) * w;
      const detailY = (y + (i % 2 ? -.21 : .29)) * h;
      const scale = size * (.46 + i % 4 * .13);
      detail(ctx, details[i % details.length], detailX, detailY, scale, (i % 2 ? -.3 : .28), branchColor);
    }
    const paint = window.paintSeasonalTableau;
    if (stage.edge) {
      const width = Math.min(w * .97, h * .34);
      paint?.(ctx, stage.theme, w * .57, h * .32, width, -.09);
      paint?.(ctx, stage.theme, w * .61, h * .77, width * .82, .12);
    } else if (stage.node.classList.contains('season-header')) {
      paint?.(ctx, stage.theme, w * .47, h * .51, Math.min(w * .34, h * 1.32), -.04);
    } else {
      paint?.(ctx, stage.theme, w * .26, h * .61, Math.min(w * .52, h * 1.16, 265), -.11);
    }
    ctx.save();
    ctx.globalAlpha = .73;
    for (let i = 0; i < (stage.edge ? 24 : 49); i++) {
      const x = w * (.15 + .85 * ((i * .61803) % 1));
      const y = h * ((i * .38197) % 1);
      ellipse(ctx, x, y, 1 + i % 3, .8 + i % 3 * .48);
      ctx.fillStyle = i % 3 ? palette[i % 3] : '#fff7cd';
      ctx.fill();
    }
    ctx.restore();
  }

  const stages = Array.from(document.querySelectorAll('.season-scene'), node => {
    const [still, moving] = node.querySelectorAll('canvas');
    return { node, still: still.getContext('2d'), moving: moving.getContext('2d'),
      edge: node.classList.contains('season-edge'), visible: false };
  }).filter(stage => stage.still && stage.moving);
  if (!stages.length) return;

  const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
  let animation = 0;
  let lastPaint = -100;

  function updateFrame(stage) {
    const theme = document.documentElement.dataset.appearance;
    const { width, height } = stage.node.getBoundingClientRect();
    if (!width || !height || !decorations[theme]) return;
    const ratio = Math.min(window.devicePixelRatio || 1, 1.5);
    for (const ctx of [stage.still, stage.moving]) {
      ctx.canvas.width = Math.ceil(width * ratio);
      ctx.canvas.height = Math.ceil(height * ratio);
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
    }
    const size = stage.edge ? Math.min(width * .92, height * .22, 112) : Math.min(width * .23, height * .67, 128);
    Object.assign(stage, { theme, width, height, size });
    drawFrame(stage);
  }

  function drift(stage, stamp) {
    const { moving: ctx, width: w, height: h, size } = stage;
    const [kind, ...palette] = decorations[stage.theme];
    const details = accents[stage.theme];
    const seconds = stamp / 1000;
    const driftingKind = kind === 'flower' ? 'petal' : kind;
    const [speed, sway, swing, direction] = movement[driftingKind] || [.9, 26, .81, 1];
    ctx.clearRect(0, 0, w, h);
    ctx.globalAlpha = .88;
    const count = stage.edge ? 5 : Math.min(14, Math.max(7, Math.ceil(w / 55)));
    for (let i = 0; i < count; i++) {
      const phase = i * 1.91;
      const x = w * (.2 + .78 * ((i * .38197) % 1)) + Math.sin(seconds * swing + phase) * sway;
      const travel = ((i * h * .63 + seconds * speed * (27 + (i % 5) * 9)) % (h + 88)) - 44;
      const y = direction === 1 ? travel : h - travel;
      const angle = phase + seconds * swing * (i % 2 ? .58 : -.48);
      if (i % 5 === 2) {
        detail(ctx, details[i % details.length], x, y, size * .6, angle * .64, palette[3]);
      } else {
        const tilt = kind === 'leaf' || kind === 'flower' ? .56 + .44 * Math.abs(Math.sin(seconds * 2 + phase)) : 1;
        piece(ctx, driftingKind, x, y, size * (.37 + (i % 4) * .095), angle,
          palette[(i + 1) % 3], palette[i % 3], palette[3], tilt);
      }
    }
    for (let i = 0; i < count; i++) {
      const glow = (1 + Math.sin(seconds * 1.7 + i * 2.399)) / 2;
      const x = w * (.16 + .8 * ((i * .61803) % 1)) + Math.sin(seconds + i) * 6;
      const y = (h * ((i * .38197) % 1) + seconds * 6) % h;
      ctx.globalAlpha = .2 + glow * .64;
      ctx.fillStyle = i % 3 ? '#fff2bd' : palette[0];
      ellipse(ctx, x, y, 1 + glow * 2.3, 1 + glow * 1.4);
      ctx.fill();
    }
    ctx.globalAlpha = 1;
  }

  function play(stamp) {
    if (stamp - lastPaint >= 40) {
      for (const stage of stages) if (stage.visible && stage.theme) drift(stage, stamp);
      lastPaint = stamp;
    }
    animation = requestAnimationFrame(play);
  }

  function syncMotion() {
    cancelAnimationFrame(animation);
    animation = 0;
    if (!reduced.matches && !document.hidden && stages.some(stage => stage.visible)) {
      animation = requestAnimationFrame(play);
    } else {
      for (const stage of stages) stage.moving.clearRect(0, 0, stage.width || 0, stage.height || 0);
    }
  }

  const resize = new ResizeObserver(entries => {
    for (const { target } of entries) updateFrame(stages.find(stage => stage.node === target));
  });
  const intersection = new IntersectionObserver(entries => {
    for (const entry of entries) stages.find(stage => stage.node === entry.target).visible = entry.isIntersecting;
    syncMotion();
  });
  for (const stage of stages) {
    updateFrame(stage);
    resize.observe(stage.node);
    intersection.observe(stage.node);
  }
  for (const stage of stages) {
    if (stage.edge) continue;
    const showcase = stage.node.parentElement;
    showcase.addEventListener('pointermove', event => {
      if (reduced.matches || event.pointerType === 'touch') return;
      const box = showcase.getBoundingClientRect();
      showcase.style.setProperty('--ambience-x', ((event.clientX - box.left) / box.width - .5) * 32 + 'px');
      showcase.style.setProperty('--ambience-y', ((event.clientY - box.top) / box.height - .5) * 12 + 'px');
    });
    showcase.addEventListener('pointerleave', () => {
      showcase.style.removeProperty('--ambience-x');
      showcase.style.removeProperty('--ambience-y');
    });
  }
  document.addEventListener('appearancechange', () => stages.forEach(updateFrame));
  document.addEventListener('visibilitychange', syncMotion);
  reduced.addEventListener('change', syncMotion);

  function decorateTitles() {
    const theme = document.documentElement.dataset.appearance;
    if (!window.paintSeasonalTableau || !decorations[theme] || theme === 'autumn') return;
    for (const heading of document.querySelectorAll('.rail h2')) {
      let illustration = heading.querySelector('.title-tableau');
      if (illustration?.dataset.theme === theme) continue;
      if (!illustration) {
        illustration = document.createElement('canvas');
        illustration.className = 'title-tableau';
        illustration.setAttribute('aria-hidden', 'true');
        illustration.width = 288;
        illustration.height = 66;
        heading.append(illustration);
      }
      const ctx = illustration.getContext('2d');
      if (!ctx) continue;
      ctx.clearRect(0, 0, 288, 66);
      window.paintSeasonalTableau(ctx, theme, 154, 39, 114, -.09);
      window.paintSeasonalTableau(ctx, theme, 230, 39, 130, .08);
      illustration.dataset.theme = theme;
    }
  }

  const catalogue = document.querySelector('#catalogue');
  if (catalogue) {
    new MutationObserver(decorateTitles).observe(catalogue.parentElement, { childList: true, subtree: true });
    document.addEventListener('appearancechange', decorateTitles);
    decorateTitles();
  }
})();
