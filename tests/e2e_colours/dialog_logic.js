// Tests the colour logic of the widget dialog in src/go/mixpad/internal/webd/static/index.html with stubs for the page.
// Run by tests/e2e_colours/run.py (and by hand: node tests/e2e_colours/dialog_logic.js).
const fs = require('fs');
const path = require('path');
const html = fs.readFileSync(path.join(__dirname, '..', '..', 'src', 'go', 'mixpad', 'internal', 'webd', 'static', 'index.html'), 'utf8');
const src = [...html.matchAll(/<script[^>]*>([\s\S]*?)<\/script>/g)].map(m => m[1]).sort((a, b) => b.length - a.length)[0];
function grab(startMarker, endMarker) {
  const a = src.indexOf(startMarker), b = src.indexOf(endMarker, a);
  if (a < 0 || b < 0) throw new Error('marker ' + startMarker);
  return src.slice(a, b);
}
const colours = grab('// ---- Colours: the icon and value', '// The slot as it would be saved');
const build = grab('function wdBuildSlot()', 'function wdSave()');
const stubs = `
  let wd; let renders = 0;
  const haEntityMap = {
    'sensor.pm': { entity_id: 'sensor.pm', state: '12' },
    'sensor.txt': { entity_id: 'sensor.txt', state: 'abc' },
    'sensor.mode': { entity_id: 'sensor.mode', state: 'idle', attributes: { options: ['charging', 'idle'] } },
    'climate.x': { entity_id: 'climate.x', state: '20' },
    'binary_sensor.door': { entity_id: 'binary_sensor.door', state: 'on', device_class: 'door' },
    'binary_sensor.plain': { entity_id: 'binary_sensor.plain', state: 'on' },
    'update.core': { entity_id: 'update.core', state: 'on' },
  };
  const UI_ACCENT_OPTIONS = [{value:'',label:'Auto',color:'#64748b'},{value:'amber',label:'Amber',color:'#ff9500'},{value:'rose',label:'Rose',color:'#fb7185'},{value:'emerald',label:'Emerald',color:'#34d399'}];
  const uiAccentColorHex = v => (/^#/.test(v||'') ? v : ((UI_ACCENT_OPTIONS.find(o=>o.value===v)||{}).color || '#64748b'));
  const escapeHtml = s => String(s);
  const uiDomainOf = id => id.split('.')[0];
  const uiIsDeviceWidget = w => w.widget_type === 'main_switch';
  const wdPage = () => ({ slots: [] });
  function renderWidgetDialog() { renders++; }
  function wdPreviewSchedule() {}
  const fetch = () => Promise.resolve({ json: () => Promise.resolve({}) });
`;
const catalogue = `
  wdCatalogue = {
    max_states: 16,
    binary_wording: { door: ['Open', 'Closed'] },
    domains: {
      sensor: { bands: true, free: true }, number: { bands: true }, air_quality: { bands: true },
      binary_sensor: { bands: false, states: [{key:'on',label:'On'},{key:'off',label:'Off'}] },
      lock: { bands: false, no_tint: true, states: [{key:'locked',label:'Locked'},{key:'jammed',label:'Jammed'}] },
      climate: { bands: false, no_tint: true, states: [{key:'heating',label:'Heating'}], readings: [{key:'current_temperature',label:'Current temperature'},{key:'temperature',label:'Target temperature'}] },
      geo_location: { bands: true, free: true },
      update: { bands: false, states: [{key:'on',label:'Update available'},{key:'off',label:'Up to date'},{key:'installing',label:'Installing'}] },
    },
  };`;
const test = `
  const eq = (a, b, m) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(m + ': ' + JSON.stringify(a) + ' != ' + JSON.stringify(b)); };
  wd = { kind: 'entity', entity_id: 'sensor.pm', colors: null, size: 'small', title: '', accent: '', scope: 'main', idx: null };
  eq(wdColourKinds(), null, 'nothing before the catalogue arrives');
  ${catalogue}
  // which entities offer what
  eq(wdColourKinds(), { bands: true, states: null, noTint: false, readings: [], stateIsNumber: true, addKey: false }, 'numeric sensor: bands');
  wd.entity_id = 'sensor.txt'; eq(wdColourKinds(), null, 'a text sensor with no options: nothing');
  wd.entity_id = 'sensor.mode'; eq(wdColourKinds().states, [{key:'charging',label:'charging'},{key:'idle',label:'idle'}], 'enum sensor: its options');
  eq(wdColourKinds().bands, false, 'enum sensor: no bands');
  wd.entity_id = 'todo.x'; eq(wdColourKinds(), null, 'a domain not coloured yet: nothing');
  wd.entity_id = 'binary_sensor.door'; eq(wdColourKinds().states, [{key:'on',label:'Open'},{key:'off',label:'Closed'}], 'door wording');
  wd.entity_id = 'binary_sensor.plain'; eq(wdColourKinds().states, [{key:'on',label:'On'},{key:'off',label:'Off'}], 'no device class: On and Off');
  wd.entity_id = 'lock.front'; eq(wdColourKinds().noTint, true, 'a card of its own has no tint');
  wd.colors = { bands: [], states: { locked: 'rose' }, tint: true };
  eq(wdBuildSlot().colors, { states: { locked: 'rose' } }, 'a card of its own never saves tint, even if it was on');
  wd.entity_id = 'binary_sensor.plain'; wd.colors = { bands: [], states: { on: 'rose' }, tint: true };
  eq(wdBuildSlot().colors, { states: { on: 'rose' }, tint: true }, 'the Sensor card keeps tint');
  wd.colors = null;
  wd.entity_id = 'climate.x'; eq(wdColourKinds().readings.map(r => r.key), ['current_temperature', 'temperature'], 'climate readings');
  eq(wdColourKinds().stateIsNumber, false, 'a climate state is not a number');
  eq(wdColourKinds().bands, true, 'a climate always offers bands on a reading');
  wd.colors = { bands: [{ color: 'sky' }, { at: 20, color: 'rose' }], states: {}, tint: false, source: 'temperature' };
  eq(wdBuildSlot().colors, { bands: [{ color: 'sky' }, { at: 20, color: 'rose' }], source: 'temperature' }, 'bands save the reading they follow');
  wd.entity_id = 'sensor.pm'; wd.colors = { bands: [{ color: 'sky' }], states: {}, tint: false, source: 'state' };
  eq(wdBuildSlot().colors, { bands: [{ color: 'sky' }] }, 'source state is not saved');
  wd.colors = null;
  wd.entity_id = 'geo_location.q'; wd.colors = { bands: [], states: { 'Watch': 'amber' }, tint: false, source: '' };
  eq(wdColourKinds().states, [{ key: 'Watch', label: 'Watch' }], 'a geo location lists the levels already set');
  eq(wdColourKinds().addKey, true, 'a geo location lets the person type a level');
  wd.colors = null;
  wd.entity_id = 'update.core'; eq(wdColourKinds().states.length, 3, 'update has three states');
  // a stale key of an enum sensor stays editable
  wd.entity_id = 'sensor.mode'; wd.colors = { bands: [], states: { gone: 'rose' }, tint: false };
  eq(wdColourKinds().states.map(s => s.key), ['charging', 'idle', 'gone'], 'a stale key is kept');
  wd.colors = null;

  // bands (kind A) as before
  wd.entity_id = 'sensor.pm';
  eq('colors' in wdBuildSlot(), false, 'no setting, no colors');
  wdColorsToggle(true);
  eq(wdBuildSlot().colors, { bands: [{ color: 'emerald' }, { at: 50, color: 'rose' }] }, 'toggle on');
  wdBandAdd(); eq(wd.colors.bands[2], { at: 60, color: 'rose' }, 'add band');
  wdBandAt(2, '20'); eq(wd.colors.bands.map(b => b.at), [undefined, 20, 50], 'sorted after edit');
  wdBandRemove(0); eq(wd.colors.bands.length, 3, 'band 0 cannot be removed');
  wdBandRemove(1); eq(wd.colors.bands.map(b => b.at), [undefined, 50], 'remove');
  wd.colors.tint = true; eq(wdBuildSlot().colors.tint, true, 'tint saved');
  wdColorsPreset('pm25'); eq(wd.colors.bands.length, 6, 'preset');
  wd.accent = 'sky'; eq(wdBuildSlot().accent, '', 'accent saved as Auto while colours are set');
  wdColorsToggle(false); eq('colors' in wdBuildSlot(), false, 'toggle off removes the setting'); eq(wdBuildSlot().accent, 'sky', 'the accent comes back');

  // states (kind B)
  wd.accent = ''; wd.entity_id = 'binary_sensor.door';
  wdColorsToggle(true);
  eq(wd.colors, { bands: [], states: {}, tint: false, source: '' }, 'a state table starts empty');
  eq('colors' in wdBuildSlot(), false, 'all Default saves nothing');
  eq(wdColoursActive(), false, 'all Default: the accent stays');
  wdStateColor('on', 'rose'); eq(wdBuildSlot().colors, { states: { on: 'rose' } }, 'one state saved');
  wdStateColor('off', 'emerald'); wd.colors.tint = true;
  eq(wdBuildSlot().colors, { states: { on: 'rose', off: 'emerald' }, tint: true }, 'both states and the tint');
  wdStateColor('on', ''); eq(wdBuildSlot().colors.states, { off: 'emerald' }, 'Default removes the entry');
  const html = wdColorsHtml('');
  for (const w of ['Closed', 'Open', 'Tint the card too', 'always grey']) if (!html.includes(w)) throw new Error('html lacks ' + w);

  // contrast warning
  if (wdContrast('#ffffff') < 15) throw new Error('white contrast');
  if (wdContrast('#161616') > 1.01) throw new Error('the card colour has no contrast with itself');
  if (!wdContrastWarning('#202020').includes('hard to read')) throw new Error('a near-black colour must warn');
  if (!wdContrastWarning('#0b1020').includes('hard to read')) throw new Error('a dark navy must warn');
  if (wdContrastWarning('rose') !== '') throw new Error('a good colour must not warn');
  if (wdContrastWarning('') !== '') throw new Error('Default must not warn');
  if (!wdColorsHtml('').length) throw new Error('html');

  // a bands setting on a state-only domain cannot be made, a light has none
  wd.kind = 'device'; wd.deviceType = 'main_switch'; eq('colors' in wdBuildSlot(), false, 'the light never has a setting');
  console.log('dialog colour logic ok');
`;
eval(stubs + colours + build + test);
