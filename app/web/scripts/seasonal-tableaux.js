(() => {
  'use strict';

  // Each little scene is drawn on the same 160×100 plate. Negative palette indices mark engraved lines.
  const artwork = {
    spring: ['#d4eece', '#78ab7c', '#255b56', '#fff0bd', '#fbb4c9', [
      [2, 'M0 88Q40 54 75 80Q119 55 160 76V100H0Z'],
      [3, 'M31 73V46L55 23H96L120 45V73Z'],
      [-2, 'M31 46H120M55 24V73M96 24V73M73 24V73M84 24V73M32 58H120M46 32V73M108 33V73'],
      [4, 'M15 73Q3 57 16 51Q29 57 15 73ZM143 74Q130 55 145 48Q156 58 143 74Z'],
      [-3, 'M0 87Q48 71 83 88T160 85M11 42q7-7 14 0q7-7 14 0M122 18q6-6 12 0q5-5 11 0']
    ]],
    summer: ['#f7b575', '#ee775c', '#184f66', '#ffe7a2', '#62c8bf', [
      [3, 'M124 36a17 17 0 1 0 34 0a17 17 0 1 0-34 0'],
      [4, 'M0 61Q43 50 80 61T160 58V100H0Z'],
      [2, 'M0 86Q25 72 54 79T112 85Q143 83 160 72V100H0Z'],
      [3, 'M38 78L45 37H55L64 78ZM43 32H58V40H43Z'],
      [1, 'M40 33L50 22L61 33ZM44 51H58L60 58H43Z'],
      [-3, 'M0 74Q25 65 50 74T100 76T160 69M11 88Q40 80 58 87M77 92Q111 82 142 90M92 28q6-6 12 0q6-6 12 0']
    ]],
    autumn: ['#f6b869', '#b55739', '#422e37', '#ffdf9b', '#de8358', [
      [3, 'M97 40a19 19 0 1 0 38 0a19 19 0 1 0-38 0'],
      [4, 'M0 62Q29 35 67 62Q104 38 160 64V100H0Z'],
      [1, 'M0 78Q39 54 71 71Q103 79 160 59V100H0Z'],
      [2, 'M0 89Q51 74 87 89T160 87V100H0ZM10 86L12 46L-1 60L4 47L19 25L33 49L27 49L38 64L24 56L23 87ZM127 90L129 52L120 64L123 44L139 23L154 53L146 50L159 65L145 59L145 91Z'],
      [3, 'M54 83V70L68 62L82 70V85ZM63 73V78H68V73ZM74 74V79H78V74Z'],
      [-2, 'M49 72L68 60L86 73M58 86L78 88M40 68l12-3M86 66l12-2M93 56l6-4M32 41q5-4 10 0q5-4 10 0'],
      [-3, 'M3 94l20-4m6 4l18-3m9 4l17-3m20 4l18-4m6 1l18-4']
    ]],
    winter: ['#9fb6e0', '#5d79ac', '#28415d', '#fff5d7', '#e5efff', [
      [4, 'M0 77L35 28L50 48L80 14L114 51L131 35L160 68V100H0Z'],
      [1, 'M35 28L51 49L39 46L25 47ZM80 14L114 51L96 44L83 34L73 40L64 35Z'],
      [2, 'M13 89L25 56L37 89ZM123 89L140 49L153 90ZM59 83V67L81 53L103 67V84Z'],
      [3, 'M64 70H73V77H64ZM89 69H98V77H89ZM77 72H84V85H77Z'],
      [-1, 'M2 88Q55 80 86 88T160 83M0 94Q35 88 72 93T160 92']
    ]],
    valentine: ['#f9b0b4', '#ae4a6e', '#593657', '#ffe8cd', '#f384a0', [
      [2, 'M0 74Q33 57 56 76Q98 60 160 67V100H0Z'],
      [3, 'M34 79V32H122V79Z'],
      [-1, 'M36 34L78 63L120 34M35 78L63 55M121 78L94 54'],
      [4, 'M78 68C54 53 69 45 78 52C87 45 102 53 78 68Z'],
      [-3, 'M11 23L16 29L27 19M132 48L141 44L148 49M52 16L58 21L66 14']
    ]],
    carnival: ['#be9df0', '#b45991', '#4a3c75', '#fff2ad', '#9ce3ba', [
      [-3, 'M0 31Q84 59 160 24M0 64Q72 93 160 62'],
      [4, 'M12 36L22 48L28 40ZM43 44L51 56L62 44ZM101 48L111 59L120 45ZM137 38L145 49L151 34Z'],
      [2, 'M31 68Q56 49 78 64Q112 44 139 64L124 78Q111 89 79 74Q54 88 43 81Z'],
      [3, 'M46 66Q56 57 68 72Q54 74 46 66ZM94 70Q107 56 120 65Q114 74 94 70Z'],
      [-3, 'M25 18l7 8m90-13l6 9M72 20l4 7m56 55l7 8']
    ]],
    easter: ['#efe4bb', '#9bd7b3', '#3b7463', '#ffedb9', '#e697b9', [
      [1, 'M0 75Q50 56 76 75Q127 56 160 75V100H0Z'],
      [4, 'M33 82C17 80 19 42 34 42C48 42 58 80 33 82ZM117 85C97 85 100 35 119 36C136 40 142 86 117 85Z'],
      [3, 'M55 82Q50 68 71 62Q60 49 69 42Q74 37 75 20Q85 17 84 39Q92 21 98 25Q103 36 88 48Q100 72 87 86Z'],
      [-2, 'M19 58L34 64L48 57M19 69L34 74L48 67M103 57L119 65L136 56M104 70L120 77L135 69M12 90Q27 76 34 89M125 93Q135 81 151 90']
    ]],
    music: ['#ee9c83', '#a64d69', '#3e344e', '#ffe3a8', '#fba986', [
      [2, 'M0 77V55H18V67H34V45H48V68H64V59H85V77H103V47H122V61H136V53H160V100H0Z'],
      [3, 'M61 34L76 25L93 43Q101 57 83 69Q61 80 56 58L66 55Q70 64 78 60Q88 55 83 46L74 35L66 40Z'],
      [-4, 'M67 81Q86 74 102 83M54 87Q88 76 115 88M109 34V18L128 13V35M48 33V23L59 18'],
      [4, 'M105 33a5 4 0 1 0 10 0a5 4 0 1 0-10 0M123 35a5 4 0 1 0 10 0a5 4 0 1 0-10 0']
    ]],
    bastille: ['#8199d8', '#586bb1', '#263757', '#fff0c2', '#f28d96', [
      [2, 'M0 86L9 69L20 75L28 59L45 74L62 66L73 75L87 61L101 75L116 65L136 72L145 56L160 75V100H0Z'],
      [-3, 'M41 35l-22 0m28-6l-10-14m16 12l3-17m3 21l17-11m-15 17l18 2m-24 3l5 13M112 41l-14-8m20 7l1-15m3 18l15-8m-17 14l15 7m-20-8l-9 9'],
      [4, 'M9 43L19 50L24 42ZM50 51L62 58L66 51ZM93 50L101 56L106 50ZM133 42L142 51L150 41Z'],
      [-3, 'M0 43Q87 64 160 40M5 88H155']
    ]],
    halloween: ['#aa7fbb', '#76518b', '#302539', '#ffdf82', '#b97265', [
      [3, 'M110 37a23 23 0 1 0 46 0a23 23 0 1 0-46 0'],
      [1, 'M0 76Q32 46 62 73Q96 55 160 70V100H0Z'],
      [2, 'M0 91L13 70L13 54L25 57L27 41L39 58L48 55L44 90L63 88L63 67L76 63L75 44L82 31L86 45L90 65L100 67L101 89L123 92L126 59L138 66L149 52L160 70V100H0Z'],
      [3, 'M19 64L24 65V71H18ZM33 65H38V72H32ZM79 60H83V65H79ZM71 77H76V84H71ZM88 75H92V82H87ZM145 73H150V82H145Z'],
      [-2, 'M43 29q7-7 14 0q5-7 13 0M90 22q4-5 8 0q4-5 8 0']
    ]],
    christmas: ['#87aba7', '#588675', '#244c47', '#fff2bd', '#d87976', [
      [3, 'M0 86L51 69L92 78L160 65V100H0Z'],
      [2, 'M10 87L25 43L41 87ZM111 87L129 39L148 87ZM136 91L150 58L164 91Z'],
      [4, 'M48 88V62L74 47L100 62V88Z'],
      [3, 'M54 66H65V76H54ZM82 65H95V75H82ZM70 73H80V88H70Z'],
      [-3, 'M16 67L33 72M17 76L35 79M116 67L142 75M0 32Q78 55 160 29M10 36V41M37 41V49M66 43V51M94 41V48M121 39V44M149 34V39']
    ]],
    newyear: ['#c3a4d5', '#8575b3', '#30274a', '#fff0b8', '#ed9fa2', [
      [2, 'M0 90V74H14V61H24V76H45V82H68V60H85V80H98V67H117V78H133V57H144V73H160V100H0Z'],
      [3, 'M51 44a17 17 0 1 0 34 0a17 17 0 1 0-34 0'],
      [-2, 'M68 44V31M68 44L65 35M68 30V33M68 55V58M54 44H57M79 44H82'],
      [-3, 'M17 31L9 23M21 26V17M25 29L33 20M111 30L100 19M115 26V12M119 28L129 17M120 34L132 38M142 48l7-9M29 83H42M73 83H81M134 81H142']
    ]],
    deco: ['#e8c87f', '#b08a58', '#2e3a35', '#fff1b7', '#ba7658', [
      [2, 'M8 92V64H19V49H38V40H49V31H65V20H95V31H111V40H122V49H141V64H152V92Z'],
      [3, 'M32 87V59H128V87ZM53 51V43H107V51Z'],
      [4, 'M40 65H120V74H40ZM61 76H99V89H61Z'],
      [-3, 'M19 63H30M130 63H141M35 34L57 54M126 34L105 54M58 20L69 39M102 20L91 39M80 15V36'],
      [-2, 'M49 65V74M58 65V74M67 65V74M76 65V74M85 65V74M94 65V74M103 65V74M112 65V74']
    ]],
    neon: ['#b66fc6', '#604c91', '#2a2550', '#90fff6', '#ff96da', [
      [-4, 'M0 83H160M0 93H160M80 70L32 100M80 70L124 100M80 70L146 100M80 70L12 100M66 79L51 100M94 79L109 100'],
      [2, 'M48 88L51 58L45 42L56 17H100L113 39L105 58L112 88Z'],
      [3, 'M58 30H99V52H58Z'],
      [4, 'M54 62H105L101 72H56ZM63 76H97V85H63Z'],
      [-2, 'M62 36H95M62 42H95M62 48H95M64 65H75M90 65H97'],
      [-3, 'M9 67L30 43L44 58M116 61L131 42L153 66']
    ]],
    starlight: ['#8183be', '#555b9b', '#272850', '#fff0ae', '#ace0fc', [
      [4, 'M30 36a15 15 0 1 0 30 0a15 15 0 1 0-30 0'],
      [-3, 'M17 33Q53 20 68 29Q75 41 42 44Q20 47 17 39M98 37l12-16 13 7 9-10 16 7M14 57l11 8 9-4'],
      [2, 'M15 89Q44 59 65 78Q93 66 144 89V100H15ZM68 86L80 59L72 50L80 44L106 57L102 65L92 60L95 90Z'],
      [3, 'M109 19h3v3h-3ZM122 26h3v3h-3ZM131 16h3v3h-3ZM147 23h3v3h-3Z']
    ]]
  };
  const scenes = Object.fromEntries(Object.entries(artwork).map(([theme, entry]) => {
    const [sky, earth, ink, light, shade, marks] = entry;
    return [theme, { colors: [sky, earth, ink, light, shade],
      marks: marks.map(([role, drawing]) => [role, new Path2D(drawing)]) }];
  }));
  const vignette = new Path2D('M4 90V36Q4 7 38 7H122Q156 7 156 36V90Z');

  window.paintSeasonalTableau = (ctx, theme, x, y, width, angle = 0) => {
    const scene = scenes[theme];
    if (!scene) return;
    const [sky, earth, ink, light] = scene.colors;
    ctx.save();
    ctx.translate(x, y);
    ctx.rotate(angle);
    ctx.scale(width / 160, width / 160);
    ctx.translate(-80, -49);
    ctx.save();
    ctx.clip(vignette);
    const dusk = ctx.createLinearGradient(0, 7, 0, 91);
    dusk.addColorStop(0, sky);
    dusk.addColorStop(.74, earth);
    dusk.addColorStop(1, ink);
    ctx.fillStyle = dusk;
    ctx.fillRect(4, 7, 152, 83);
    ctx.strokeStyle = '#fff4d360';
    ctx.lineWidth = .65;
    for (let row = 14; row < 86; row += 5) {
      ctx.beginPath();
      ctx.moveTo(9, row);
      ctx.lineTo(151, row);
      ctx.stroke();
    }
    for (const [role, path] of scene.marks) {
      if (role < 0) {
        ctx.strokeStyle = scene.colors[-role];
        ctx.lineWidth = 1.35;
        ctx.stroke(path);
      } else {
        ctx.fillStyle = scene.colors[role];
        ctx.fill(path);
        ctx.strokeStyle = ink;
        ctx.lineWidth = 1.6;
        ctx.stroke(path);
      }
    }
    ctx.restore();
    ctx.strokeStyle = ink;
    ctx.lineWidth = 5;
    ctx.stroke(vignette);
    ctx.strokeStyle = light;
    ctx.lineWidth = 1.7;
    ctx.stroke(vignette);
    ctx.fillStyle = ink;
    ctx.fillRect(7, 84, 146, 7);
    ctx.fillStyle = light;
    for (let punch = 13; punch < 150; punch += 11) ctx.fillRect(punch, 86, 5, 2);
    ctx.restore();
  };
})();
