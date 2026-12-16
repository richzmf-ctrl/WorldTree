/* WorldTree ThruLines engine.
 * Pure JavaScript, no dependencies, no generation limit (every walk is iterative, never recursive).
 * Runs in a browser page, in the iPhone app's web view and in Node (tests).
 *
 *   const t = WT.parseGedcom(text);          // people + families
 *   const g = WT.buildGraph(t, additions);   // graph with research additions merged in
 *   WT.relate(g, a, b)                       // exact relationship(s) of b to a
 *   WT.thruLines(g, home)                    // every ancestor with the relatives who descend from them
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.WT = factory();
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  // ---------------------------------------------------------------- layers
  // Evidence layers, weakest last. A line is only as strong as its weakest link, so every
  // line reports every layer it passes through.
  const LAYERS = {
    documented:  { rank: 0, label: 'Documented' },
    conditional: { rank: 1, label: 'Unproved link' },
    researched:  { rank: 2, label: 'Researched, unverified' },
    scriptural:  { rank: 3, label: 'Scripture' },
    legend:      { rank: 4, label: 'Legend' },
    myth:        { rank: 5, label: 'Mythology' },
  };

  function classify(nameTags, notes) {
    const tags = nameTags.join(' ').toUpperCase();
    const text = notes.join(' ');
    if (/MYTH/.test(tags) || /\bmytholog/i.test(text)) return 'myth';
    if (/LEGEND/.test(tags) || /\bLEGEND ONLY\b/.test(text)) return 'legend';
    if (/SCRIPT|BIBL/.test(tags) || /SCRIPTURAL TRADITION/i.test(text)) return 'scriptural';
    if (/RESEARCH/.test(tags)) return 'researched';
    if (/not (?:been )?(?:proved|proven|established)|unproved|unproven|conditional|provisional|unresolved|hypothes|require[sd]? (?:review|verification)|candidate|contradicted/i.test(text)) return 'conditional';
    return 'documented';
  }

  // ---------------------------------------------------------------- GEDCOM
  function yearOf(date) {
    if (!date) return null;
    const d = String(date);
    const bc = /\b(B\.?C\.?|BCE)\b/i.test(d);
    // a 3–4 digit number is the year ("06 Jul 2006", "BET 893 AND 899", "abt 1666-72");
    // a shorter one only counts when nothing else is there ("33", "40 BC")
    const m = d.match(/\b(\d{3,4})\b/) || d.replace(/\b\d{1,2}\s+[A-Za-z]{3,}\b/g, ' ').match(/\b(\d{1,2})\b/);
    if (!m) return null;
    const y = parseInt(m[1], 10);
    return bc ? -y : y;
  }

  function cleanName(raw) {
    const tags = [];
    const s = String(raw || '').replace(/\[([^\]]*)\]/g, (_, t) => { tags.push(t); return ''; });
    const name = s.replace(/\//g, ' ').replace(/\s+/g, ' ').trim();
    return { name: name || 'Unknown', tags };
  }

  const xr = v => String(v).trim().replace(/@/g, '');

  /** Parses GEDCOM 5.5 / 5.5.1 / 7 text. Unknown tags are ignored, never fatal. */
  function parseGedcom(text) {
    const people = new Map(), fams = new Map();
    let rec = null, kind = null, path = [];
    const lines = String(text).replace(/^﻿/, '').split(/\r\n|\r|\n/);
    for (const line of lines) {
      const m = line.match(/^\s*(\d+)\s+(?:(@[^@]+@)\s+)?(\S+)(?:\s(.*))?$/);
      if (!m) continue;
      const lv = +m[1], xref = m[2] && m[2].replace(/@/g, ''), tag = m[3].toUpperCase(), val = m[4] || '';
      if (lv === 0) {
        path = [tag]; rec = null; kind = null;
        if (tag === 'INDI' && xref) {
          rec = { id: xref, name: 'Unknown', tags: [], sex: 'U', birth: {}, death: {}, notes: [], famc: [], fams: [], titles: [], urls: [], source: 'gedcom' };
          people.set(xref, rec); kind = 'I';
        } else if (tag === 'FAM' && xref) {
          rec = { id: xref, husb: null, wife: null, children: [], marr: {} };
          fams.set(xref, rec); kind = 'F';
        }
        continue;
      }
      path.length = lv; path[lv] = tag;
      if (!rec) continue;
      const p1 = path[1];
      if (kind === 'I') {
        if (lv === 1) {
          if (tag === 'NAME' && rec._named !== true) { const c = cleanName(val); rec.name = c.name; rec.tags = c.tags; rec._named = true; }
          else if (tag === 'SEX') rec.sex = /^[MF]/i.test(val) ? val[0].toUpperCase() : 'U';
          else if (tag === 'FAMC') rec.famc.push({ fam: xr(val), pedi: null });
          else if (tag === 'FAMS') rec.fams.push(xr(val));
          else if (tag === 'NOTE' && !/^@/.test(val)) rec.notes.push(val);
          else if (tag === 'TITL') rec.titles.push(val);
          else if (tag === '_URL' || tag === 'WWW') rec.urls.push(val);
        } else if (lv === 2) {
          if ((p1 === 'BIRT' || p1 === 'DEAT' || p1 === 'CHR' || p1 === 'BURI') && (tag === 'DATE' || tag === 'PLAC')) {
            const ev = p1 === 'BIRT' || p1 === 'CHR' ? rec.birth : rec.death;
            const key = tag === 'DATE' ? 'date' : 'place';
            // a real birth/death event wins over christening/burial, and the first one wins
            const primary = p1 === 'BIRT' || p1 === 'DEAT';
            if (primary ? !ev['_p' + key] : !ev[key]) { ev[key] = val; if (primary) ev['_p' + key] = true; }
          } else if (p1 === 'NOTE' && (tag === 'CONT' || tag === 'CONC') && rec.notes.length) {
            rec.notes[rec.notes.length - 1] += (tag === 'CONT' ? '\n' : '') + val;
          } else if (p1 === 'FAMC' && tag === 'PEDI' && rec.famc.length) {
            rec.famc[rec.famc.length - 1].pedi = val.trim().toLowerCase();
          }
        }
      } else if (kind === 'F') {
        if (lv === 1) {
          if (tag === 'HUSB') rec.husb = xr(val);
          else if (tag === 'WIFE') rec.wife = xr(val);
          else if (tag === 'CHIL') rec.children.push({ id: xr(val), frel: null, mrel: null });
        } else if (lv === 2) {
          if (p1 === 'CHIL' && (tag === '_FREL' || tag === '_MREL') && rec.children.length)
            rec.children[rec.children.length - 1][tag === '_FREL' ? 'frel' : 'mrel'] = val.trim().toLowerCase();
          else if (p1 === 'MARR' && tag === 'DATE') rec.marr.date = val;
          else if (p1 === 'MARR' && tag === 'PLAC') rec.marr.place = val;
        }
      }
    }
    for (const p of people.values()) {
      delete p._named;
      for (const ev of [p.birth, p.death]) { delete ev._pdate; delete ev._pplace; }
      p.layer = classify(p.tags, p.notes);
      p.by = yearOf(p.birth.date); p.dy = yearOf(p.death.date);
    }
    return { people, fams };
  }

  // Maps a pedigree word to a link kind. Anything not clearly non-biological stays biological.
  function linkKind(word) {
    if (!word) return 'bio';
    if (/adopt/.test(word)) return 'adopted';
    if (/step/.test(word)) return 'step';
    if (/foster/.test(word)) return 'foster';
    if (/guard/.test(word)) return 'guardian';
    return 'bio';
  }

  // ---------------------------------------------------------------- graph
  /**
   * additions = { people: {id: person}, links: [{child, parent, kind, source}], spouses: [[a,b]] }
   * Research additions never overwrite GEDCOM people; they only add people and links.
   */
  function buildGraph(tree, additions) {
    const people = new Map();
    const up = new Map(), down = new Map(), spouses = new Map();
    const ensure = (m, k) => { let v = m.get(k); if (!v) { v = []; m.set(k, v); } return v; };
    const addSpouse = (a, b) => {
      if (!a || !b || a === b) return;
      if (!spouses.has(a)) spouses.set(a, new Set());
      if (!spouses.has(b)) spouses.set(b, new Set());
      spouses.get(a).add(b); spouses.get(b).add(a);
    };
    const addLink = (child, parent, kind, source) => {
      if (!people.has(child) || !people.has(parent) || child === parent) return;
      const ups = ensure(up, child);
      if (ups.some(l => l.id === parent)) return;
      ups.push({ id: parent, kind, source });
      ensure(down, parent).push({ id: child, kind, source });
    };
    for (const p of tree.people.values()) people.set(p.id, p);
    const add = additions || {};
    for (const [id, p] of Object.entries(add.people || {})) if (!people.has(id)) people.set(id, Object.assign({ notes: [], tags: [], birth: {}, death: {}, sex: 'U', layer: 'researched' }, p, { id }));
    for (const f of tree.fams.values()) {
      addSpouse(f.husb, f.wife);
      for (const c of f.children) {
        const pedi = (tree.people.get(c.id)?.famc.find(x => x.fam === f.id) || {}).pedi;
        if (f.husb) addLink(c.id, f.husb, linkKind(c.frel || pedi), 'gedcom');
        if (f.wife) addLink(c.id, f.wife, linkKind(c.mrel || pedi), 'gedcom');
      }
    }
    for (const l of add.links || []) addLink(l.child, l.parent, l.kind || 'bio', l.source || 'research');
    for (const [a, b] of add.spouses || []) addSpouse(a, b);
    return { people, up, down, spouses, cache: new Map() };
  }

  const LINEAGE = { bio: new Set(['bio']), adoptive: new Set(['bio', 'adopted']) };
  const bioParents = (g, id, mode) => (g.up.get(id) || []).filter(l => LINEAGE[mode || 'bio'].has(l.kind)).map(l => l.id);
  const bioChildren = (g, id, mode) => (g.down.get(id) || []).filter(l => LINEAGE[mode || 'bio'].has(l.kind)).map(l => l.id);
  const spousesOf = (g, id) => [...(g.spouses.get(id) || [])];

  /** Every blood ancestor of id with the minimum generation distance and the next person
   *  toward id (for rebuilding the line). id itself is generation 0. No depth limit. */
  function ancestors(g, id, mode) {
    const key = 'anc:' + (mode || 'bio') + ':' + id;
    if (g.cache.has(key)) return g.cache.get(key);
    const seen = new Map([[id, { gen: 0, next: null }]]);
    let frontier = [id];
    while (frontier.length) {
      const nextFrontier = [];
      for (const cur of frontier) {
        const gen = seen.get(cur).gen;
        for (const p of bioParents(g, cur, mode)) {
          if (seen.has(p)) continue;
          seen.set(p, { gen: gen + 1, next: cur });
          nextFrontier.push(p);
        }
      }
      frontier = nextFrontier;
    }
    g.cache.set(key, seen);
    return seen;
  }

  /** Blood descendants of id (generation 1 = children). No depth limit. */
  function descendants(g, id) {
    const seen = new Map([[id, { gen: 0, prev: null }]]);
    let frontier = [id];
    while (frontier.length) {
      const nf = [];
      for (const cur of frontier) {
        const gen = seen.get(cur).gen;
        for (const c of bioChildren(g, cur)) {
          if (seen.has(c)) continue;
          seen.set(c, { gen: gen + 1, prev: cur });
          nf.push(c);
        }
      }
      frontier = nf;
    }
    seen.delete(id);
    return seen;
  }

  /** The line [start, parent, …, ancestor] following the minimum-distance pointers. */
  function lineUp(anc, start, ancestor) {
    const out = [];
    let x = ancestor;
    while (x != null) { out.push(x); x = anc.get(x).next; }
    return out.reverse();
  }

  // ---------------------------------------------------------------- kinship names
  const WORDS = ['zeroth', 'first', 'second', 'third', 'fourth', 'fifth', 'sixth', 'seventh', 'eighth', 'ninth', 'tenth', 'eleventh', 'twelfth'];
  const suffix = n => (n % 100 >= 11 && n % 100 <= 13) ? 'th' : ({ 1: 'st', 2: 'nd', 3: 'rd' }[n % 10] || 'th');
  const ordinal = n => (n >= 0 && n < WORDS.length) ? WORDS[n] : n + suffix(n);
  const shortOrd = n => n + suffix(n);
  const times = n => n === 1 ? 'once' : n === 2 ? 'twice' : n === 3 ? 'three times' : n + ' times';
  const sx = (s, m, f, n) => s === 'M' ? m : s === 'F' ? f : n;
  const greats = n => n <= 0 ? '' : n === 1 ? 'great-' : n === 2 ? '2nd great-' : shortOrd(n) + ' great-';

  function ancestorLabel(gen, s) {
    if (gen <= 0) return 'self';
    if (gen === 1) return sx(s, 'father', 'mother', 'parent');
    return greats(gen - 2) + sx(s, 'grandfather', 'grandmother', 'grandparent');
  }
  function descendantLabel(gen, s) {
    if (gen <= 0) return 'self';
    if (gen === 1) return sx(s, 'son', 'daughter', 'child');
    return greats(gen - 2) + sx(s, 'grandson', 'granddaughter', 'grandchild');
  }
  /** up = generations from the perspective person to the common ancestor, down = from it to the
   *  target. Answers "the target is the perspective person's ___". Same rules as the HQ engine. */
  function kinName(up, down, s, half) {
    if (up === 0 && down === 0) return 'self';
    if (up === 0) return descendantLabel(down, s);
    if (down === 0) return ancestorLabel(up, s);
    const h = half ? 'half-' : '';
    if (up === 1 && down === 1) return h + sx(s, 'brother', 'sister', 'sibling');
    if (up === 1) {
      const gr = down - 2, w = sx(s, 'nephew', 'niece', 'nibling');
      return h + (gr === 0 ? w : gr === 1 ? 'grand' + w : greats(gr - 1) + 'grand' + w);
    }
    if (down === 1) {
      const gr = up - 2, w = sx(s, 'uncle', 'aunt', 'aunt or uncle');
      return h + (gr === 0 ? w : greats(gr) + w);
    }
    const degree = Math.min(up, down) - 1, removed = Math.abs(up - down);
    return h + ordinal(degree) + ' cousin' + (removed ? ' ' + times(removed) + ' removed' : '');
  }

  // ---------------------------------------------------------------- relationships
  /** All blood lines between a and b: one entry per lowest common ancestor (or couple). */
  function bloodLines(g, a, b, mode) {
    const A = ancestors(g, a, mode), B = ancestors(g, b, mode);
    const common = [];
    for (const [id, info] of B) if (A.has(id)) common.push(id);
    if (!common.length) return [];
    const commonSet = new Set(common);
    // lowest: no child of it is also a common ancestor
    const lcas = common.filter(c => !bioChildren(g, c, mode).some(k => commonSet.has(k)));
    const used = new Set(), lines = [];
    for (const c of lcas) {
      if (used.has(c)) continue;
      const up = A.get(c).gen, down = B.get(c).gen;
      const unit = [c];
      for (const s of spousesOf(g, c)) if (lcas.includes(s) && !used.has(s) && A.get(s).gen === up && B.get(s).gen === down) unit.push(s);
      unit.forEach(u => used.add(u));
      const pathA = lineUp(A, a, c), pathB = lineUp(B, b, c);
      let half = false;
      if (unit.length === 1 && up > 0 && down > 0) {
        const kA = pathA[pathA.length - 2], kB = pathB[pathB.length - 2];
        const oA = bioParents(g, kA, mode).filter(x => x !== c), oB = bioParents(g, kB, mode).filter(x => x !== c);
        half = oA.length > 0 && oB.length > 0 && !oA.some(x => oB.includes(x));
      }
      lines.push({ ancestors: unit, up, down, half, pathA, pathB, label: kinName(up, down, g.people.get(b)?.sex, half) });
    }
    lines.sort((x, y) => (x.up + x.down) - (y.up + y.down) || x.up - y.up);
    return lines;
  }

  /** Layers along a line, in order, with each layer's generation count. */
  function lineLayers(g, ids) {
    const segs = [];
    for (const id of ids) {
      const l = g.people.get(id)?.layer || 'documented';
      if (segs.length && segs[segs.length - 1].layer === l) segs[segs.length - 1].count++;
      else segs.push({ layer: l, count: 1 });
    }
    return segs;
  }
  function weakest(g, ids) {
    let w = 'documented';
    for (const id of ids) { const l = g.people.get(id)?.layer || 'documented'; if (LAYERS[l].rank > LAYERS[w].rank) w = l; }
    return w;
  }

  function stepAndAffinal(g, a, b, blood) {
    const out = [];
    const s = g.people.get(b)?.sex;
    const aParents = bioParents(g, a), bParents = bioParents(g, b);
    const explicitUp = (g.up.get(a) || []).find(l => l.id === b && l.kind !== 'bio');
    const explicitDown = (g.up.get(b) || []).find(l => l.id === a && l.kind !== 'bio');
    if (spousesOf(g, a).includes(b)) out.push({ kind: 'spouse', label: sx(s, 'husband', 'wife', 'spouse') });
    if (explicitUp) out.push({ kind: explicitUp.kind, label: explicitUp.kind + ' ' + sx(s, 'father', 'mother', 'parent') });
    if (explicitDown) out.push({ kind: explicitDown.kind, label: explicitDown.kind + ' ' + sx(s, 'son', 'daughter', 'child') });
    const stepParents = new Set();
    for (const p of aParents) for (const sp of spousesOf(g, p)) if (!aParents.includes(sp)) stepParents.add(sp);
    for (const l of g.up.get(a) || []) if (l.kind === 'step') stepParents.add(l.id);
    if (!blood.length) {
      if (stepParents.has(b) && !explicitUp) out.push({ kind: 'step', label: 'step' + sx(s, 'father', 'mother', 'parent') });
      const bStep = new Set();
      for (const p of bParents) for (const sp of spousesOf(g, p)) if (!bParents.includes(sp)) bStep.add(sp);
      if (bStep.has(a)) out.push({ kind: 'step', label: 'step' + sx(s, 'son', 'daughter', 'child') });
      if ([...stepParents].some(sp => bParents.includes(sp)) || aParents.some(p => bStep.has(p)))
        out.push({ kind: 'step', label: 'step' + sx(s, 'brother', 'sister', 'sibling') });
      for (const sp of stepParents) if (bioParents(g, sp).includes(b)) out.push({ kind: 'step', label: 'step-' + sx(s, 'grandfather', 'grandmother', 'grandparent') });
      for (const p of aParents) for (const gp of bioParents(g, p)) for (const sg of spousesOf(g, gp))
        if (sg === b && !bioParents(g, p).includes(b)) out.push({ kind: 'step', label: 'step-' + sx(s, 'grandfather', 'grandmother', 'grandparent') });
    }
    if (!blood.length && !out.length) {
      // b is the spouse of a's blood relative
      let best = null;
      for (const sp of spousesOf(g, b)) {
        if (sp === a) continue;
        const l = bloodLines(g, a, sp)[0];
        if (l && (!best || l.up + l.down < best.l.up + best.l.down)) best = { sp, l };
      }
      if (best) {
        const { up, down } = best.l;
        let label;
        if (up === 0 && down === 1) label = sx(s, 'son-in-law', 'daughter-in-law', 'child-in-law');
        else if (up === 1 && down === 1) label = sx(s, 'brother-in-law', 'sister-in-law', 'sibling-in-law');
        else label = sx(s, 'husband', 'wife', 'spouse') + ' of your ' + best.l.label;
        out.push({ kind: 'in-law', label, via: best.sp });
      }
      // b is a blood relative of a's spouse
      for (const sp of spousesOf(g, a)) {
        const l = bloodLines(g, sp, b)[0];
        if (!l) continue;
        let label;
        if (l.up === 1 && l.down === 0) label = sx(s, 'father-in-law', 'mother-in-law', 'parent-in-law');
        else if (l.up === 1 && l.down === 1) label = sx(s, 'brother-in-law', 'sister-in-law', 'sibling-in-law');
        else if (l.up === 0 && l.down === 1) label = 'step' + sx(s, 'son', 'daughter', 'child');
        else label = l.label + ' of your spouse';
        out.push({ kind: l.up === 0 && l.down === 1 ? 'step' : 'in-law', label, via: sp });
        break;
      }
    }
    const seen = new Set();
    return out.filter(f => !seen.has(f.label) && seen.add(f.label));
  }

  /** Full answer for "what is b to a?". Blood lines first (all of them), then step/in-law. */
  function relate(g, a, b) {
    if (!g.people.has(a) || !g.people.has(b)) return { found: false, blood: [], other: [], label: 'Not in this tree' };
    if (a === b) return { found: true, blood: [], other: [], label: 'self' };
    const key = 'rel:' + a + '|' + b;
    if (g.cache.has(key)) return g.cache.get(key);
    const blood = bloodLines(g, a, b);
    // the perspective person's own evidence is not part of the line between them
    for (const l of blood) { const ids = [...l.pathA.slice(1), ...l.pathB.slice(0, -1).reverse()]; l.layers = lineLayers(g, ids); l.weakest = weakest(g, ids); }
    const other = [];
    if (!blood.length) {
      // adoptive lineage: only lines that actually pass through an adoption are reported
      for (const l of bloodLines(g, a, b, 'adoptive')) other.push({ kind: 'adoptive', label: 'adoptive ' + l.label, line: l });
    }
    other.push(...stepAndAffinal(g, a, b, blood).filter(f => !(f.kind === 'adopted' && other.length)));
    let label = blood.length ? blood[0].label : other.length ? other[0].label : 'No connection found yet';
    if (blood.length > 1 && blood[1].label === blood[0].label) label = 'double ' + label;
    const r = { found: blood.length > 0 || other.length > 0, blood, other, label };
    g.cache.set(key, r);
    return r;
  }

  /**
   * ThruLines: every ancestor of home (no limit) with the line home → ancestor and every blood
   * relative whose nearest common ancestor is that ancestor (or that ancestor's couple).
   */
  function thruLines(g, home) {
    const A = ancestors(g, home);
    const byAnc = new Map();
    for (const [id, info] of A) if (id !== home) byAnc.set(id, { id, gen: info.gen, line: lineUp(A, home, id), relatives: [] });
    for (const id of g.people.keys()) {
      if (id === home || A.has(id)) continue;
      const r = relate(g, home, id);
      for (const l of r.blood) for (const c of l.ancestors) {
        const e = byAnc.get(c);
        if (e) e.relatives.push({ id, label: l.label, up: l.up, down: l.down, half: l.half, weakest: l.weakest });
      }
    }
    for (const e of byAnc.values()) {
      e.layers = lineLayers(g, e.line.slice(1));
      e.weakest = weakest(g, e.line.slice(1));
      e.side = e.line.length > 1 ? e.line[1] : null; // which parent the line goes through
      e.relatives.sort((x, y) => x.down - y.down || (x.label < y.label ? -1 : 1));
    }
    return [...byAnc.values()].sort((x, y) => x.gen - y.gen || (g.people.get(x.id).name < g.people.get(y.id).name ? -1 : 1));
  }

  /** Every person connected to home, with the best label and kind (blood | step | in-law | spouse). */
  function allRelatives(g, home) {
    const out = [];
    for (const id of g.people.keys()) {
      if (id === home) continue;
      const r = relate(g, home, id);
      if (!r.found) continue;
      const b = r.blood[0];
      out.push({ id, label: r.label, kind: b ? 'blood' : r.other[0].kind, up: b ? b.up : null, down: b ? b.down : null, weakest: b ? b.weakest : null, lines: r.blood.length });
    }
    return out;
  }

  /** Finds people by name words, years ("Noah", "Edward 1312", "Sutton"). */
  function search(g, q, limit) {
    const words = String(q || '').toLowerCase().split(/\s+/).filter(Boolean);
    if (!words.length) return [];
    const res = [];
    for (const p of g.people.values()) {
      const hay = (p.name + ' ' + (p.by ?? '') + ' ' + (p.dy ?? '') + ' ' + (p.birth?.place || '') + ' ' + (p.titles || []).join(' ')).toLowerCase();
      if (words.every(w => hay.includes(w))) {
        const exact = p.name.toLowerCase() === words.join(' ') ? 0 : p.name.toLowerCase().startsWith(words[0]) ? 1 : 2;
        res.push({ p, exact });
      }
    }
    res.sort((x, y) => x.exact - y.exact || x.p.name.localeCompare(y.p.name));
    return res.slice(0, limit || 50).map(r => r.p);
  }

  /** Normalised name for matching research results to people already in the tree. */
  const norm = s => String(s || '').toLowerCase().normalize('NFKD').replace(/[̀-ͯ]/g, '')
    .replace(/\(.*?\)|\[.*?\]/g, ' ').replace(/[^a-z0-9 ]/g, ' ').replace(/\s+/g, ' ').trim();

  /** People in g that plausibly are the named person (same normalised name, compatible birth year). */
  function matchPerson(g, name, year, among) {
    const n = norm(name);
    if (!n) return [];
    const pool = among ? among.map(id => g.people.get(id)).filter(Boolean) : g.people.values();
    const out = [];
    for (const p of pool) {
      if (norm(p.name) !== n) continue;
      if (year != null && p.by != null && Math.abs(year - p.by) > 15) continue;
      out.push(p);
    }
    return out;
  }

  // ---------------------------------------------------------------- export
  function exportGedcom(g) {
    const ids = new Map(); let i = 0, f = 0;
    for (const id of g.people.keys()) ids.set(id, '@I' + (++i) + '@');
    const out = ['0 HEAD', '1 SOUR WORLDTREE_THRULINES', '2 NAME WorldTree ThruLines', '1 GEDC', '2 VERS 5.5.1', '2 FORM LINEAGE-LINKED', '1 CHAR UTF-8'];
    const famKey = new Map();
    const fam = (h, w) => {
      const k = (h || '') + '|' + (w || '');
      if (!famKey.has(k)) famKey.set(k, { id: '@F' + (++f) + '@', h, w, kids: [] });
      return famKey.get(k);
    };
    for (const id of g.people.keys()) {
      const ps = g.up.get(id) || [];
      const fa = ps.find(l => g.people.get(l.id)?.sex === 'M'), mo = ps.find(l => l !== fa);
      if (fa || mo) fam(fa?.id, mo?.id).kids.push({ id, fk: fa?.kind, mk: mo?.kind });
    }
    for (const [a, set] of g.spouses) for (const b of set) if (a < b) {
      const [h, w] = g.people.get(a)?.sex === 'F' ? [b, a] : [a, b];
      fam(h, w);
    }
    const famc = new Map(), fams = new Map();
    const push = (m, k, v) => { if (!k) return; if (!m.has(k)) m.set(k, []); m.get(k).push(v); };
    for (const F of famKey.values()) { push(fams, F.h, F.id); push(fams, F.w, F.id); for (const k of F.kids) push(famc, k.id, F.id); }
    const tagFor = l => ({ scriptural: ' [SCRIPTURAL]', legend: ' [LEGEND]', myth: ' [MYTH]', researched: ' [RESEARCH]' }[l] || '');
    const esc = s => String(s).replace(/\r?\n/g, ' ');
    for (const [id, p] of g.people) {
      const parts = p.name.split(' '), sur = parts.length > 1 && p.source === 'gedcom' ? parts.pop() : '';
      out.push('0 ' + ids.get(id) + ' INDI', '1 NAME ' + esc(parts.join(' ')) + (sur ? ' /' + esc(sur) + '/' : '') + tagFor(p.layer), '1 SEX ' + (p.sex || 'U'));
      if (p.birth?.date || p.birth?.place) { out.push('1 BIRT'); if (p.birth.date) out.push('2 DATE ' + esc(p.birth.date)); if (p.birth.place) out.push('2 PLAC ' + esc(p.birth.place)); }
      if (p.death?.date || p.death?.place) { out.push('1 DEAT'); if (p.death.date) out.push('2 DATE ' + esc(p.death.date)); if (p.death.place) out.push('2 PLAC ' + esc(p.death.place)); }
      for (const n of p.notes || []) { const ls = String(n).split('\n'); out.push('1 NOTE ' + ls[0]); for (const l of ls.slice(1)) out.push('2 CONT ' + l); }
      if (p.source && p.source !== 'gedcom') out.push('1 NOTE Added by WorldTree research: ' + esc(p.source) + (p.url ? ' ' + esc(p.url) : ''));
      for (const x of famc.get(id) || []) out.push('1 FAMC ' + x);
      for (const x of fams.get(id) || []) out.push('1 FAMS ' + x);
    }
    const rel = k => ({ adopted: 'Adopted', step: 'Step', foster: 'Foster', guardian: 'Guardian' }[k] || 'Natural');
    for (const F of famKey.values()) {
      out.push('0 ' + F.id + ' FAM');
      if (F.h) out.push('1 HUSB ' + ids.get(F.h));
      if (F.w) out.push('1 WIFE ' + ids.get(F.w));
      for (const k of F.kids) { out.push('1 CHIL ' + ids.get(k.id)); if (k.fk && k.fk !== 'bio') out.push('2 _FREL ' + rel(k.fk)); if (k.mk && k.mk !== 'bio') out.push('2 _MREL ' + rel(k.mk)); }
    }
    out.push('0 TRLR');
    return out.join('\n') + '\n';
  }

  // ---------------------------------------------------------------- Wikidata research
  // Wikidata is CC0 and allows anonymous CORS reads with origin=*. Used where the page may reach
  // the network (the iPhone app, a local copy). Results are always added as "researched" or the
  // layer Wikidata itself gives (biblical, mythological, legendary), never as documented.
  const WD = 'https://www.wikidata.org/w/api.php';
  const LAYER_BY_CLASS = {
    Q20643955: 'scriptural', Q16970: 'scriptural', Q1209157: 'scriptural', // human biblical figure, (old classes)
    Q4271324: 'myth', Q178885: 'myth', Q22988604: 'myth', Q24334685: 'myth', Q11688446: 'myth', // mythical character, deity, Greek myth figure, ...
    Q15632617: 'legend', Q95074: 'legend', Q3658341: 'legend', Q13002315: 'legend', // fictional human, fictional character, literary character, legendary figure
  };
  const claimIds = (e, p) => ((e.claims || {})[p] || []).map(c => c.mainsnak?.datavalue?.value?.id).filter(Boolean);
  const claimYear = (e, p) => {
    const t = ((e.claims || {})[p] || [])[0]?.mainsnak?.datavalue?.value?.time;
    if (!t) return null; const m = t.match(/^([+-])0*(\d+)/); return m ? (m[1] === '-' ? -m[2] : +m[2]) : null;
  };

  function wdPerson(e) {
    const classes = claimIds(e, 'P31');
    let layer = 'researched';
    for (const c of classes) if (LAYER_BY_CLASS[c]) { layer = LAYER_BY_CLASS[c]; break; }
    const sexId = claimIds(e, 'P21')[0];
    const by = claimYear(e, 'P569'), dy = claimYear(e, 'P570');
    return {
      id: 'wd:' + e.id, qid: e.id, name: e.labels?.en?.value || e.id, sex: sexId === 'Q6581097' ? 'M' : sexId === 'Q6581072' ? 'F' : 'U',
      by, dy, birth: by != null ? { date: by < 0 ? (-by) + ' BC' : String(by) } : {}, death: dy != null ? { date: dy < 0 ? (-dy) + ' BC' : String(dy) } : {},
      notes: [e.descriptions?.en?.value ? 'Wikidata: ' + e.descriptions.en.value : 'Wikidata ' + e.id], tags: [], layer,
      source: 'Wikidata ' + e.id, url: 'https://www.wikidata.org/wiki/' + e.id,
      fathers: claimIds(e, 'P22'), mothers: claimIds(e, 'P25'), children: claimIds(e, 'P40'), spouseIds: claimIds(e, 'P26'),
    };
  }

  async function wdGet(fetcher, ids) {
    const out = new Map();
    for (let i = 0; i < ids.length; i += 50) {
      const url = WD + '?action=wbgetentities&format=json&origin=*&props=labels|descriptions|claims&languages=en&ids=' + ids.slice(i, i + 50).join('|');
      const r = await fetcher(url);
      if (!r.ok) throw new Error('Wikidata answered ' + r.status);
      const j = await r.json();
      for (const e of Object.values(j.entities || {})) if (!e.missing) out.set(e.id, wdPerson(e));
    }
    return out;
  }

  async function wdSearch(fetcher, q) {
    const url = WD + '?action=wbsearchentities&format=json&origin=*&language=en&type=item&limit=8&search=' + encodeURIComponent(q);
    const r = await fetcher(url);
    if (!r.ok) throw new Error('Wikidata answered ' + r.status);
    const j = await r.json();
    return (j.search || []).map(s => ({ qid: s.id, label: s.label, description: s.description || '' }));
  }

  /**
   * Walks a Wikidata person's ancestry upward, breadth first, until it reaches someone already
   * in the tree (anchors = ids to match against; normally home's ancestors). Returns the new
   * people and links to add, or {found:false}. maxPeople bounds one run, not the depth.
   */
  async function wdConnect(g, fetcher, qid, anchors, opts) {
    const maxPeople = (opts && opts.maxPeople) || 4000;
    const onProgress = (opts && opts.onProgress) || (() => {});
    const anchorIds = anchors || [...g.people.keys()];
    const fetched = new Map(), child = new Map([[qid, null]]);
    let frontier = [qid], gen = 0;
    const tryMatch = p => {
      const existing = [...g.people.values()].find(x => x.qid === p.qid);
      if (existing) return existing;
      return matchPerson(g, p.name, p.by, anchorIds)[0] || null;
    };
    while (frontier.length && fetched.size < maxPeople) {
      const got = await wdGet(fetcher, frontier.filter(q => !fetched.has(q)));
      for (const [q, p] of got) fetched.set(q, p);
      onProgress({ generation: gen, people: fetched.size });
      for (const q of frontier) {
        const p = fetched.get(q); if (!p) continue;
        const hit = q === qid ? null : tryMatch(p);
        if (hit) {
          // rebuild the chain target → … → the person just below the match
          const chain = []; let x = child.get(q);
          while (x) { chain.push(fetched.get(x)); x = child.get(x); }
          chain.reverse(); // target first
          const people = {}, links = [];
          for (const c of chain) { const cp = Object.assign({}, c); delete cp.fathers; delete cp.mothers; delete cp.children; delete cp.spouseIds; people[c.id] = cp; }
          for (let i = 0; i < chain.length; i++) {
            const parentId = i + 1 < chain.length ? chain[i + 1].id : hit.id;
            links.push({ child: chain[i].id, parent: parentId, kind: 'bio', source: 'Wikidata' });
          }
          return { found: true, anchor: hit.id, people, links, generations: chain.length, searched: fetched.size };
        }
      }
      const next = [];
      for (const q of frontier) {
        const p = fetched.get(q); if (!p) continue;
        for (const par of [...p.fathers, ...p.mothers]) if (!child.has(par)) { child.set(par, q); next.push(par); }
      }
      frontier = next; gen++;
    }
    return { found: false, searched: fetched.size, generations: gen };
  }

  /** Adds a tree person's children from Wikidata (and theirs, down to `depth` generations). */
  async function wdGrowDown(g, fetcher, personId, qid, depth, opts) {
    const maxPeople = (opts && opts.maxPeople) || 500;
    const people = {}, links = [];
    let frontier = [[qid, personId]], added = 0;
    for (let d = 0; d < depth && frontier.length && added < maxPeople; d++) {
      const parents = await wdGet(fetcher, frontier.map(f => f[0]));
      const kidIds = [], parentOf = new Map();
      for (const [pq, pid] of frontier) for (const k of parents.get(pq)?.children || []) { kidIds.push(k); parentOf.set(k, pid); }
      const kids = await wdGet(fetcher, [...new Set(kidIds)].slice(0, maxPeople - added));
      const nf = [];
      for (const [kq, kp] of kids) {
        const exists = [...g.people.values()].find(x => x.qid === kq) || people['wd:' + kq];
        const kidId = exists ? exists.id : kp.id;
        if (!exists) { const cp = Object.assign({}, kp); delete cp.fathers; delete cp.mothers; delete cp.children; delete cp.spouseIds; people[kidId] = cp; added++; }
        links.push({ child: kidId, parent: parentOf.get(kq), kind: 'bio', source: 'Wikidata' });
        nf.push([kq, kidId]);
      }
      frontier = nf;
      if (opts && opts.onProgress) opts.onProgress({ generation: d + 1, people: added });
    }
    return { people, links, added };
  }

  return {
    LAYERS, classify, yearOf, cleanName, parseGedcom, buildGraph, bioParents, bioChildren, spousesOf,
    ancestors, descendants, lineUp, kinName, ancestorLabel, descendantLabel, bloodLines, lineLayers, weakest,
    relate, thruLines, allRelatives, search, norm, matchPerson, exportGedcom,
    wdSearch, wdGet, wdConnect, wdGrowDown, wdPerson,
  };
});
