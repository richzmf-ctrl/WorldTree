// Builds one self-contained HTML file (engine inlined) for offline use and release downloads.
// Usage: node web/build-single.js out.html
'use strict';
const fs = require('fs'), path = require('path');
const dir = path.join(__dirname, 'thrulines');
const html = fs.readFileSync(path.join(dir, 'index.html'), 'utf8');
const engine = fs.readFileSync(path.join(dir, 'engine.js'), 'utf8').replace(/<\/script/gi, '<\\/script');
const tag = '<script src="engine.js"></script>';
if (!html.includes(tag)) throw new Error('engine script tag not found');
const out = html.replace(tag, () => '<script>\n' + engine + '\n</script>');
fs.writeFileSync(process.argv[2] || 'WorldTree-ThruLines.html', out);
console.log('wrote', process.argv[2] || 'WorldTree-ThruLines.html', out.length, 'bytes');
