(() => {
  'use strict';

  const toggle = document.querySelector('.ambience-toggle');
  if (!toggle || !window.AudioContext) return;
  const player = document.querySelector('#player');
  const root = document.documentElement;

  // Each scene has a filtered background and a set of accent sounds in Hz.
  const scenes = {
    spring:    { air: 980, pulse: .19, notes: [1480, 1976, 1661], bird: true },
    summer:    { air: 410, pulse: .15, notes: [], swell: true },
    autumn:    { air: 560, pulse: .20, notes: [], rustle: 1560 },
    winter:    { air: 340, pulse: .12, notes: [392, 587, 784] },
    valentine: { air: 420, pulse: .16, notes: [349, 440, 523] },
    carnival:  { air: 850, pulse: .27, notes: [523, 659, 740, 880], rustle: 1700 },
    easter:    { air: 820, pulse: .17, notes: [554, 740, 932], bird: true },
    music:     { air: 450, pulse: .23, notes: [330, 392, 494, 587] },
    bastille:  { air: 570, pulse: .20, notes: [587, 784], rustle: 520 },
    halloween: { air: 290, pulse: .13, notes: [174, 247, 311], rustle: 920 },
    christmas: { air: 430, pulse: .16, notes: [523, 659, 1047], rustle: 1370 },
    newyear:   { air: 510, pulse: .23, notes: [784, 988, 1175], rustle: 730 },
    deco:      { air: 360, pulse: .16, notes: [294, 349, 523] },
    neon:      { air: 300, pulse: .24, notes: [220, 330, 440, 660] },
    starlight: { air: 310, pulse: .11, notes: [440, 587, 880] }
  };
  toggle.hidden = false;
  let audio;
  let noise;
  let scene;
  let timer;
  let enabled = false;
  let focused = true;

  function makeNoise() {
    const buffer = audio.createBuffer(1, Math.floor(audio.sampleRate * 3), audio.sampleRate);
    const samples = buffer.getChannelData(0);
    let state = 0;
    for (let i = 0; i < samples.length; i++) {
      state = (state + .085 * (Math.random() * 2 - 1)) * .932;
      samples[i] = state * 1.7;
    }
    return buffer;
  }

  function makeAir(frequency, type) {
    const source = audio.createBufferSource();
    source.buffer = noise;
    const filter = audio.createBiquadFilter();
    filter.type = type;
    filter.frequency.value = frequency;
    source.connect(filter);
    return { source, filter };
  }

  function fade() {
    clearTimeout(timer);
    if (!scene) return;
    const retired = scene;
    scene = undefined;
    const now = audio.currentTime;
    retired.output.gain.setTargetAtTime(0, now, .12);
    retired.air.stop(now + .7);
    retired.pulse.stop(now + .7);
    setTimeout(() => retired.output.disconnect(), 750);
  }

  function accent(tone, start, duration, bird, output) {
    const note = audio.createOscillator();
    const envelope = audio.createGain();
    note.type = bird ? 'sine' : 'triangle';
    note.frequency.setValueAtTime(tone * (bird ? .78 : 1), start);
    if (bird) note.frequency.exponentialRampToValueAtTime(tone, start + duration * .47);
    envelope.gain.setValueAtTime(.0001, start);
    envelope.gain.exponentialRampToValueAtTime(bird ? .037 : .088, start + .037);
    envelope.gain.exponentialRampToValueAtTime(.0001, start + duration);
    note.connect(envelope).connect(output);
    note.start(start);
    note.stop(start + duration);
  }

  function detail(owner) {
    if (scene !== owner) return;
    const { settings, output } = owner;
    const now = audio.currentTime;
    if (settings.rustle) {
      const { source, filter } = makeAir(settings.rustle, 'bandpass');
      const envelope = audio.createGain();
      filter.Q.value = .7;
      const duration = .4 + Math.random() * .55;
      envelope.gain.setValueAtTime(0, now);
      envelope.gain.linearRampToValueAtTime(.24, now + .19);
      envelope.gain.linearRampToValueAtTime(0, now + duration);
      filter.connect(envelope).connect(output);
      source.start(now, Math.random());
      source.stop(now + duration);
    }
    if (settings.notes.length) {
      const offset = Math.floor(Math.random() * settings.notes.length);
      const count = settings.bird ? 3 : 2;
      for (let i = 0; i < count; i++) {
        accent(settings.notes[(offset + i) % settings.notes.length], now + i * (settings.bird ? .12 : .4),
          settings.bird ? .16 : 1.55, settings.bird, output);
      }
    }
    timer = setTimeout(() => detail(owner), 3600 + Math.random() * 4300);
  }

  function sync() {
    const theme = root.dataset.appearance;
    if (!enabled || !focused || document.hidden || player?.classList.contains('open') || !scenes[theme]) {
      fade();
      return;
    }
    if (!audio || audio.state !== 'running' || scene?.theme === theme) return;
    fade();
    const settings = scenes[theme];
    const output = audio.createGain();
    output.gain.value = 0;
    output.connect(audio.destination);
    output.gain.setTargetAtTime(.34, audio.currentTime, .24);

    const { source, filter } = makeAir(settings.air, 'lowpass');
    source.loop = true;
    filter.Q.value = .5;
    const breath = audio.createGain();
    breath.gain.value = settings.swell ? .26 : .18;
    const pulse = audio.createOscillator();
    pulse.frequency.value = settings.pulse;
    const depth = audio.createGain();
    depth.gain.value = settings.swell ? .21 : .10;
    pulse.connect(depth).connect(breath.gain);
    filter.connect(breath).connect(output);
    source.start();
    pulse.start();
    const current = { theme, settings, output, air: source, pulse };
    scene = current;
    timer = setTimeout(() => detail(current), 1200);
  }

  toggle.addEventListener('click', async () => {
    enabled = !enabled;
    toggle.setAttribute('aria-pressed', String(enabled));
    if (enabled) {
      focused = true;
      try {
        if (!audio) {
          audio = new AudioContext();
          noise = makeNoise();
        }
        await audio.resume();
      } catch {
        enabled = false;
        toggle.setAttribute('aria-pressed', 'false');
      }
    }
    sync();
  });
  document.addEventListener('appearancechange', sync);
  document.addEventListener('visibilitychange', sync);
  window.addEventListener('focus', () => { focused = true; sync(); });
  window.addEventListener('blur', () => { focused = false; sync(); });
  window.addEventListener('pagehide', () => {
    enabled = false;
    toggle.setAttribute('aria-pressed', 'false');
    fade();
  });
  if (player) new MutationObserver(sync).observe(player, { attributes: true, attributeFilter: ['class'] });
})();
