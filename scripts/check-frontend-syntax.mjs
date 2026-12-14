import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const files = ['index.htm', 'chat.js', 'sw.js'];
for (const file of files) {
  const source = readFileSync(file, 'utf8');
  if (file !== 'index.htm') {
    new vm.Script(source, { filename: file });
    console.log('Syntax OK:', file);
    continue;
  }

  const blocks = [...source.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)];
  let checked = 0;
  for (let i = 0; i < blocks.length; i++) {
    const attrs = blocks[i][1] || '';
    const code = blocks[i][2] || '';
    if (/\bsrc\s*=/i.test(attrs) || !code.trim()) continue;
    if (/type\s*=\s*["'](?:application\/json|application\/ld\+json)["']/i.test(attrs)) continue;
    new vm.Script(code, { filename: file + ':inline-' + (i + 1) });
    checked++;
  }
  if (!checked) throw new Error('No inline JavaScript blocks found in index.htm');
  console.log('Syntax OK:', file, '(' + checked + ' inline script blocks)');
}
