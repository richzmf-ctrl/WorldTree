// Node tests for the ThruLines engine. Run: node web/test/thrulines.test.js
// Every person here is synthetic. The fixture is generated so it can be 150 generations deep.
'use strict';
const assert = require('assert');
const path = require('path');
const WT = require(path.join(__dirname, '..', 'thrulines', 'engine.js'));

let passed = 0, failed = 0;
async function test(name, fn) {
  try { await fn(); passed++; console.log('  ok  ' + name); }
  catch (e) { failed++; console.log('  FAIL ' + name + '\n       ' + (e && e.stack || e)); }
}

// ------------------------------------------------------------ synthetic fixture
function fixture() {
  const L = ['0 HEAD', '1 GEDC', '2 VERS 5.5.1', '1 CHAR UTF-8'];
  const indi = (id, name, sex, extra) => { L.push(`0 @${id}@ INDI`, `1 NAME ${name}`, `1 SEX ${sex}`, ...(extra || [])); };
  const fam = (id, h, w, kids, extra) => {
    L.push(`0 @${id}@ FAM`);
    if (h) L.push(`1 HUSB @${h}@`);
    if (w) L.push(`1 WIFE @${w}@`);
    for (const k of kids) { L.push(`1 CHIL @${typeof k === 'string' ? k : k.id}@`); if (k.rel) L.push(`2 _FREL ${k.rel}`, `2 _MREL ${k.rel}`); }
    if (extra) L.push(...extra);
  };
  indi('ADAM', 'Adam // [SCRIPTURAL]', 'M', ['1 NOTE SCRIPTURAL TRADITION ONLY - test']);
  indi('EVE', 'Eve // [SCRIPTURAL]', 'F');
  indi('SETH', 'Seth // [SCRIPTURAL]', 'M');
  indi('CAIN', 'Cain // [SCRIPTURAL]', 'M');
  fam('F_AE', 'ADAM', 'EVE', ['SETH', 'CAIN']);
  // 146 generations from Seth down to the grandfather
  let prev = 'SETH';
  for (let i = 1; i <= 146; i++) {
    const id = 'X' + i;
    const extra = i === 70 ? ['1 NOTE LEGEND ONLY - synthetic legend link'] : i === 140 ? ['1 NOTE Synthetic: not proved the son of X139'] : [];
    indi(id, `Linea${i} /Synth/`, 'M', extra);
    fam('FX' + i, prev, null, [id]);
    prev = id;
  }
  indi('GP', 'Grand /Synth/', 'M', ['1 BIRT', '2 DATE 1930']);
  fam('FGP', prev, null, ['GP']);
  indi('GM', 'Granny /Synth/', 'F');
  indi('DAD', 'Dad /Synth/', 'M');
  indi('AUNT', 'Aunt /Synth/', 'F');
  indi('UNC', 'Uncle /Synth/', 'M'); // father's brother
  fam('FG', 'GP', 'GM', ['DAD', 'AUNT', 'UNC']);
  indi('MGP', 'Mgrand /Other/', 'M');
  indi('MGM', 'Mgranny /Other/', 'F');
  indi('MOM', 'Mom /Other/', 'F');
  indi('MSIS', 'Momsis /Other/', 'F');
  fam('FMG', 'MGP', 'MGM', ['MOM', 'MSIS']);
  indi('HOME', 'Home /Synth/', 'M', ['1 BIRT', '2 DATE 2000']);
  indi('SIS', 'Sis /Synth/', 'F');
  fam('FHOME', 'DAD', 'MOM', ['HOME', 'SIS']);
  indi('MOM2', 'Stepmom /Third/', 'F');
  indi('HALF', 'Halfbro /Synth/', 'M');
  fam('FDAD2', 'DAD', 'MOM2', ['HALF']);
  indi('OTHER', 'Otherman /Fourth/', 'M');
  indi('STEPSIB', 'Stepbro /Fourth/', 'M');
  fam('FMOM2', 'OTHER', 'MOM2', ['STEPSIB']);
  indi('AUNTH', 'Auntshusband /Fifth/', 'M');
  indi('COUS', 'Cousin /Fifth/', 'F');
  indi('ADOPT', 'Adoptee /Fifth/', 'M');
  fam('FAUNT', 'AUNTH', 'AUNT', ['COUS', { id: 'ADOPT', rel: 'Adopted' }]);
  indi('COUSKID', 'Cousinkid /Sixth/', 'M');
  fam('FCOUS', null, 'COUS', ['COUSKID']);
  indi('DBL', 'Double /Synth/', 'F');
  fam('FDBL', 'UNC', 'MSIS', ['DBL']);
  indi('BIL', 'Brotherinlaw /Seventh/', 'M');
  fam('FSIS', 'BIL', 'SIS', []);
  indi('WIFE', 'Wife /Eighth/', 'F');
  indi('FIL', 'Fatherinlaw /Eighth/', 'M');
  fam('FWIFEP', 'FIL', null, ['WIFE']);
  fam('FHOMEW', 'HOME', 'WIFE', []);
  // Cain's line: three generations down
  indi('C1', 'Enoch-of-Cain // [SCRIPTURAL]', 'M');
  indi('C2', 'Irad // [SCRIPTURAL]', 'M');
  indi('C3', 'Mehujael // [SCRIPTURAL]', 'M');
  fam('FC1', 'CAIN', null, ['C1']); fam('FC2', 'C1', null, ['C2']); fam('FC3', 'C2', null, ['C3']);
  L.push('0 TRLR');
  return L.join('\n');
}

(async () => {
  const tree = WT.parseGedcom(fixture());
  let g = WT.buildGraph(tree);
  const rel = (b, a) => WT.relate(g, a || 'HOME', b).label;
  console.log('ThruLines engine tests');

  await test('parses people, families and name tags', () => {
    assert.strictEqual(g.people.get('ADAM').name, 'Adam');
    assert.strictEqual(g.people.get('ADAM').layer, 'scriptural');
    assert.strictEqual(g.people.get('X70').layer, 'legend');
    assert.strictEqual(g.people.get('X140').layer, 'conditional');
    assert.strictEqual(g.people.get('HOME').layer, 'documented');
    assert.strictEqual(g.people.get('HOME').by, 2000);
  });

  await test('line to Adam: 150 generations, no limit', () => {
    assert.strictEqual(WT.ancestors(g, 'HOME').get('ADAM').gen, 150);
    assert.strictEqual(rel('ADAM'), '148th great-grandfather');
    assert.strictEqual(rel('EVE'), '148th great-grandmother');
    assert.strictEqual(rel('GP'), 'grandfather');
    assert.strictEqual(rel('X146'), 'great-grandfather');
    assert.strictEqual(rel('X145'), '2nd great-grandfather');
  });

  await test('siblings, half siblings, aunts, cousins and removals', () => {
    assert.strictEqual(rel('SIS'), 'sister');
    assert.strictEqual(rel('HALF'), 'half-brother');
    assert.strictEqual(rel('AUNT'), 'aunt');
    assert.strictEqual(rel('UNC'), 'uncle');
    assert.strictEqual(rel('COUS'), 'first cousin');
    assert.strictEqual(rel('COUSKID'), 'first cousin once removed');
    assert.strictEqual(rel('HOME', 'COUSKID'), 'first cousin once removed');
    assert.strictEqual(rel('HOME', 'AUNT'), 'nephew');
    assert.strictEqual(rel('HOME', 'GP'), 'grandson');
  });

  await test('double cousins report both lines', () => {
    const r = WT.relate(g, 'HOME', 'DBL');
    assert.strictEqual(r.blood.length, 2);
    assert.strictEqual(r.label, 'double first cousin');
  });

  await test('cousins at any distance: Cain line is 3rd cousin 146 times removed', () => {
    const r = WT.relate(g, 'HOME', 'C3');
    assert.strictEqual(r.label, 'third cousin 146 times removed');
    assert.deepStrictEqual(r.blood[0].ancestors.sort(), ['ADAM', 'EVE']);
    assert.ok(r.blood[0].layers.some(s => s.layer === 'legend'));
    assert.strictEqual(r.blood[0].weakest, 'legend');
    assert.strictEqual(rel('CAIN'), '148th great-uncle');
  });

  await test('step, adoptive and in-law relationships are never called blood', () => {
    assert.strictEqual(rel('MOM2'), 'stepmother');
    assert.strictEqual(rel('STEPSIB'), 'stepbrother');
    assert.strictEqual(rel('HOME', 'STEPSIB'), 'stepbrother');
    assert.strictEqual(WT.relate(g, 'HOME', 'STEPSIB').blood.length, 0);
    assert.strictEqual(rel('ADOPT'), 'adoptive first cousin');
    assert.strictEqual(WT.relate(g, 'HOME', 'ADOPT').blood.length, 0);
    assert.strictEqual(rel('BIL'), 'brother-in-law');
    assert.strictEqual(rel('FIL'), 'father-in-law');
    assert.strictEqual(rel('WIFE'), 'wife');
    assert.strictEqual(rel('AUNTH'), 'husband of your aunt');
  });

  await test('ThruLines lists every ancestor with relatives through them', () => {
    const tl = WT.thruLines(g, 'HOME');
    const byId = new Map(tl.map(e => [e.id, e]));
    assert.strictEqual(byId.get('ADAM').gen, 150);
    assert.strictEqual(byId.get('ADAM').line.length, 151);
    assert.ok(byId.get('ADAM').relatives.some(r => r.id === 'C3' && r.label === 'third cousin 146 times removed'));
    assert.ok(byId.get('GP').relatives.some(r => r.id === 'COUS'));
    assert.ok(byId.get('DAD').relatives.some(r => r.id === 'HALF' && r.half));
    assert.ok(!byId.get('GP').relatives.some(r => r.id === 'ADOPT'), 'adopted cousin is not a blood ThruLine');
    assert.strictEqual(byId.get('MGP').side, 'MOM');
    assert.strictEqual(byId.get('GP').side, 'DAD');
  });

  await test('descendants of Adam and Eve reach everyone in the blood tree', () => {
    const d = WT.descendants(g, 'ADAM');
    for (const id of ['HOME', 'SIS', 'HALF', 'COUS', 'COUSKID', 'DBL', 'C3']) assert.ok(d.has(id), id);
    for (const id of ['MOM', 'STEPSIB', 'ADOPT', 'WIFE']) assert.ok(!d.has(id), id);
    assert.strictEqual(d.get('HOME').gen, 150);
  });

  await test('search finds by name and year', () => {
    assert.strictEqual(WT.search(g, 'adam')[0].id, 'ADAM');
    assert.strictEqual(WT.search(g, 'grand 1930')[0].id, 'GP');
  });

  await test('GEDCOM export round-trips relationships and layers', () => {
    const t2 = WT.parseGedcom(WT.exportGedcom(g));
    const g2 = WT.buildGraph(t2);
    const find = n => [...g2.people.values()].find(p => p.name === n).id;
    const home = find('Home Synth');
    assert.strictEqual(WT.relate(g2, home, find('Adam')).label, '148th great-grandfather');
    assert.strictEqual(WT.relate(g2, home, find('Double Synth')).label, 'double first cousin');
    assert.strictEqual(WT.relate(g2, home, find('Adoptee Fifth')).label, 'adoptive first cousin');
    assert.strictEqual(WT.relate(g2, home, find('Stepmom Third')).label, 'stepmother');
    assert.strictEqual(g2.people.get(find('Adam')).layer, 'scriptural');
  });

  await test('Wikidata research connects a new person to the tree (fake Wikidata)', async () => {
    const ent = (id, label, father, cls, year) => ({
      id, labels: { en: { value: label } }, descriptions: { en: { value: 'synthetic' } },
      claims: Object.assign(
        { P31: [{ mainsnak: { datavalue: { value: { id: cls || 'Q5' } } } }] },
        father ? { P22: [{ mainsnak: { datavalue: { value: { id: father } } } }] } : {},
        year ? { P569: [{ mainsnak: { datavalue: { value: { time: '+' + year + '-00-00T00:00:00Z' } } } }] } : {}),
    });
    const db = { Q1: ent('Q1', 'Famous Person', 'Q2', 'Q5', 1700), Q2: ent('Q2', 'Famous Father', 'Q3'), Q3: ent('Q3', 'Seth', null, 'Q20643955') };
    const fetcher = async url => {
      const ids = decodeURIComponent(url.match(/ids=([^&]+)/)[1]).split('|');
      return { ok: true, status: 200, json: async () => ({ entities: Object.fromEntries(ids.map(i => [i, db[i] || { id: i, missing: '' }])) }) };
    };
    const anchors = [...WT.ancestors(g, 'HOME').keys()];
    const res = await WT.wdConnect(g, fetcher, 'Q1', anchors);
    assert.ok(res.found);
    assert.strictEqual(res.anchor, 'SETH');
    assert.strictEqual(res.people['wd:Q1'].layer, 'researched');
    g = WT.buildGraph(tree, { people: res.people, links: res.links });
    assert.strictEqual(WT.relate(g, 'HOME', 'wd:Q1').label, 'first cousin 147 times removed');
    assert.strictEqual(WT.relate(g, 'HOME', 'wd:Q1').blood[0].weakest, 'legend'); // the synthetic line passes a legend link
  });

  await test('very deep trees do not overflow the stack (20,000 generations)', () => {
    const L = ['0 HEAD'];
    for (let i = 0; i < 20000; i++) L.push(`0 @P${i}@ INDI`, `1 NAME P${i}`, '1 SEX M');
    for (let i = 1; i < 20000; i++) L.push(`0 @F${i}@ FAM`, `1 HUSB @P${i - 1}@`, `1 CHIL @P${i}@`);
    const deep = WT.buildGraph(WT.parseGedcom(L.join('\n')));
    assert.strictEqual(WT.relate(deep, 'P19999', 'P0').label, '19997th great-grandfather');
  });

  console.log(`\n${passed} passed, ${failed} failed`);
  process.exit(failed ? 1 : 0);
})();
