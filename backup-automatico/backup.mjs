// Backup do Ativa HUB: copia todas as tabelas (CSV) e as fotos dos alunos.
// Roda no GitHub Actions. Precisa de SUPABASE_URL e SUPABASE_SERVICE_KEY.
import { mkdir, writeFile } from 'node:fs/promises';

const BASE = (process.env.SUPABASE_URL || '').replace(/\/+$/, '');
const KEY = process.env.SUPABASE_SERVICE_KEY || '';
if (!BASE || !KEY) { console.error('Faltam os segredos SUPABASE_URL e SUPABASE_SERVICE_KEY.'); process.exit(1); }

const H = { apikey: KEY };
if (!KEY.startsWith('sb_')) H.Authorization = `Bearer ${KEY}`; // chaves antigas (JWT)

const TABELAS = { equipe: 'email', exercises: 'id', students: 'id', weights: 'student_id,d', fichas: 'student_id,letter', hub: 'student_id' };
const PAG = 1000;

async function pedir(url, opts = {}) {
  const r = await fetch(url, { ...opts, headers: { ...H, ...(opts.headers || {}) } });
  if (!r.ok) throw new Error(`${r.status} em ${url.replace(BASE, '')}: ${(await r.text()).slice(0, 200)}`);
  return r;
}

await mkdir('backup/tabelas', { recursive: true });
await mkdir('backup/fotos', { recursive: true });
const resumo = [];

for (const [t, ordem] of Object.entries(TABELAS)) {
  const c = await pedir(`${BASE}/rest/v1/${t}?select=*&limit=1`, { headers: { Prefer: 'count=exact' } });
  const total = Number((c.headers.get('content-range') || '').split('/')[1]) || 0;
  let csv = '';
  for (let off = 0; off === 0 || off < total; off += PAG) {
    const r = await pedir(`${BASE}/rest/v1/${t}?select=*&order=${ordem}&limit=${PAG}&offset=${off}`, { headers: { Accept: 'text/csv' } });
    const txt = (await r.text()).replace(/\r?\n$/, '');
    if (off === 0) csv = txt; else { const i = txt.indexOf('\n'); if (i > 0) csv += '\n' + txt.slice(i + 1); }
  }
  await writeFile(`backup/tabelas/${t}.csv`, csv + '\n');
  resumo.push(`${t}: ${total} registro(s)`);
}

let fotos = 0;
for (let off = 0; ; off += 100) {
  const r = await pedir(`${BASE}/storage/v1/object/list/fotos`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ prefix: '', limit: 100, offset: off, sortBy: { column: 'name', order: 'asc' } })
  });
  const itens = (await r.json()).filter(x => x.id); // ignora pastas
  for (const it of itens) {
    const f = await pedir(`${BASE}/storage/v1/object/fotos/${encodeURIComponent(it.name)}`);
    await writeFile(`backup/fotos/${it.name.replace(/[\\/]/g, '_')}`, Buffer.from(await f.arrayBuffer()));
    fotos++;
  }
  if (itens.length < 100) break;
}
resumo.push(`fotos: ${fotos} arquivo(s)`);

const quando = new Date().toLocaleString('pt-BR', { timeZone: 'America/Sao_Paulo' });
await writeFile('backup/RESUMO.txt', `Backup Ativa HUB · ${quando}\n\n${resumo.join('\n')}\n`);
console.log(`Backup concluído (${quando})\n` + resumo.join('\n'));
