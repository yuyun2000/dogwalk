'use strict';
const byID = id => document.getElementById(id);
const fields = ['accent', 'background', 'card', 'text'];
const presets = {
  mint:   ['海盐薄荷', '#14735F', '#EFF8F5', '#FFFFFF', '#163C32'],
  sakura: ['樱花', '#B03A5B', '#FFF5F7', '#FFFFFF', '#3A1F2B'],
  night:  ['赛博霓虹', '#00D9FF', '#070B14', '#111827', '#E6F1FF']
};
const buttons = document.querySelectorAll('[data-preset]');
function luminance(hex) {
  const values = hex.slice(1).match(/../g).map(pair => {
    const v = parseInt(pair, 16) / 255;
    return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
  });
  return .2126 * values[0] + .7152 * values[1] + .0722 * values[2];
}
function ratio(a, b) {
  const pair = [luminance(a), luminance(b)];
  return (Math.max(...pair) + .05) / (Math.min(...pair) + .05);
}
const designs = {
  light: {
    modules: [{kind: 'quickActions', style: 'minimal', shape: 'capsule'}],
    actions: ['startWalk', 'logWater'], tabs: ['walks', 'settings']
  },
  daily: {
    modules: [{kind: 'todayProgressHero', style: 'hero', shape: 'chamfered', hide: ['pottyPills']},
      {kind: 'quickActions', shape: 'capsule'},
      {kind: 'dogProfileMini', span: 1, shape: 'rounded'},
      {kind: 'footprintsMini', span: 1, shape: 'square'}],
    actions: ['startWalk', 'logPee', 'logWater'], tabs: ['walks', 'footprints', 'dogs', 'settings']
  },
  pack: {
    modules: [{card: 'bag', shape: 'rounded'}, {kind: 'quickActions', shape: 'chamfered'}],
    cards: [{id: 'bag', title: '出门清单', template: 'checklist',
      items: [{label:'牵引绳'}, {label:'便袋'}, {label:'饮用水'}]}],
    actions: ['startWalk', 'openDogs', 'openStats'], tabs: ['walks', 'dogs', 'settings']
  }
};
const layoutButtons = document.querySelectorAll('[data-layout]');
const actionNames = {startWalk: '开始遛狗', logWater: '记一次喝水', logPee: '随手记尿尿', openDogs: '狗狗档案', openStats: '统计'};
const tabNames = {walks: '遛狗', footprints: '足迹', dogs: '狗狗', settings: '设置'};
let design = 'daily';
function drawLayout() {
  const spec = designs[design];
  layoutButtons.forEach(button => button.setAttribute('aria-pressed', String(button.dataset.layout === design)));
  const body = byID('home-example');
  body.replaceChildren();
  function block(label, shape, classes = '') {
    const node = document.createElement('div');
    node.className = ['block', shape, classes].join(' ');
    node.textContent = label;
    body.append(node);
    return node;
  }
  for (const mod of spec.modules) {
    switch (mod.kind) {
    case 'todayProgressHero': {
      const progress = block('今日散步', mod.shape);
      const amount = document.createElement('strong');
      amount.textContent = '43 / 60 分钟';
      progress.append(amount, document.createElement('i'));
      break;
    }
    case 'quickActions':
      for (const action of spec.actions) {
        const classes = action === 'startWalk' ? 'main-action' : spec.actions.length > 2 ? 'half' : '';
        block(actionNames[action], mod.shape, 'mock-action ' + classes);
      }
      break;
    case 'dogProfileMini': block('狗狗成长\n体重 8.2 公斤', mod.shape, 'half'); break;
    case 'footprintsMini': block('足迹地图\n已探索 3 座城市', mod.shape, 'half'); break;
    default: {
      const card = spec.cards.find(c => c.id === mod.card);
      block([card.title, ...card.items.map(item => '○　' + item.label)].join('\n'), mod.shape);
    }
    }
  }
  byID('tab-example').textContent = spec.tabs.map(tab => tabNames[tab]).join('　');
  const colors = JSON.parse(byID('palette-json').textContent);
  byID('layout-json').textContent = JSON.stringify({...colors, ...spec}, null, 2);
}
layoutButtons.forEach(button => button.addEventListener('click', () => {
  design = button.dataset.layout;
  drawLayout();
}));
function draw(preset) {
  const choice = presets[preset];
  const palette = {name: choice ? choice[0] : '我的配色'};
  buttons.forEach(button => button.setAttribute('aria-pressed', String(button.dataset.preset === preset)));
  fields.forEach((field, index) => {
    if (choice) byID(field).value = choice[index + 1];
    palette[field] = byID(field).value.toUpperCase();
    byID('preview').style.setProperty('--color-' + field, palette[field]);
  });
  const onAccent = ratio(palette.accent, '#121212') > ratio(palette.accent, '#FFFFFF') ? '#121212' : '#FFFFFF';
  byID('preview').style.setProperty('--color-on-accent', onAccent);
  byID('sample-title').textContent = palette.name;
  byID('palette-json').textContent = JSON.stringify(palette);
  drawLayout();
  const minimum = Math.min(ratio(palette.text, palette.background), ratio(palette.text, palette.card));
  byID('contrast').textContent = '正文最低对比度 ' + minimum.toFixed(2) + '∶1' + (minimum < 4.5 ? '，建议加大明暗差异' : '');
  byID('contrast').dataset.warning = String(minimum < 4.5);
}
buttons.forEach(button => button.addEventListener('click', () => draw(button.dataset.preset)));
fields.forEach(id => byID(id).addEventListener('input', () => draw()));
draw('mint');
document.querySelectorAll('[data-copy]').forEach(button => {
  const label = button.textContent;
  button.addEventListener('click', async () => {
    const code = byID(button.dataset.copy);
    try {
      await navigator.clipboard.writeText(code.textContent);
      button.textContent = '已复制';
    } catch {
      const range = document.createRange();
      range.selectNodeContents(code);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      button.textContent = '请手动复制所选内容';
    }
    setTimeout(() => { button.textContent = label; }, 2200);
  });
});
