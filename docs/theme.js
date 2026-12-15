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
