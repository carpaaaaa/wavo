#!/usr/bin/env node
// Mette, sposta o toglie un brano in evidenza (src/featured.js). Scrive l'audio e la copertina in R2 e la riga in D1
// con wrangler: niente passa dalle app, niente finisce nel repo.
//
//   node scripts/brano-in-evidenza.mjs add --audio brano.m4a --title "Titolo" --artist "Artista" [--artist "Ospite"]
//        [--album "Disco"] [--cover copertina.jpg] [--rank 1] [--explicit] [--local]
//   node scripts/brano-in-evidenza.mjs list [--local]
//   node scripts/brano-in-evidenza.mjs rank <id> <numero|none> [--local]
//   node scripts/brano-in-evidenza.mjs cover <id> <immagine> [--local]
//   node scripts/brano-in-evidenza.mjs remove <id> [--local]
//
// Senza --local va sul server vero (wrangler.produzione.jsonc). L'audio deve essere AAC in .m4a o MP3: gli altri
// formati (Opus dentro un .m4a, per esempio) non li suonano tutti i lettori. Per convertire:
//   ffmpeg -i in.m4a -map 0:a:0 -map_metadata -1 -c:a aac -b:a 256k -ar 44100 -movflags +faststart out.m4a

import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const serverDir = join(dirname(fileURLToPath(import.meta.url)), '..');
const MAX_AUDIO = 50 * 1024 * 1024;
const MAX_COVER = 4 * 1024 * 1024;
const LONG_CACHE = 'public, max-age=31536000, immutable';

function fail(message) {
  console.error(message);
  process.exit(1);
}

function parseArgs(argv) {
  const out = { _: [], artist: [] };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (!arg.startsWith('--')) { out._.push(arg); continue; }
    const name = arg.slice(2);
    if (name === 'explicit' || name === 'local') { out[name] = true; continue; }
    const value = argv[i + 1];
    if (value === undefined) fail(`--${name} needs a value`);
    i += 1;
    if (name === 'artist') out.artist.push(value); else out[name] = value;
  }
  return out;
}

const args = parseArgs(process.argv.slice(2));
const local = Boolean(args.local);
const where = local ? ['--local', '--persist-to', '.wrangler/state'] : ['--remote', '--config', 'wrangler.produzione.jsonc'];
const bucket = local ? 'player-media-placeholder' : 'player-media';

function wrangler(...rest) {
  return execFileSync('npx', ['wrangler', ...rest], { cwd: serverDir, encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] });
}

/** Una chiave casuale nell'alfabeto delle immagini ([a-z2-7]). */
function randomKey(length) {
  const alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
  return [...randomBytes(length)].map((b) => alphabet[b % 32]).join('');
}

function sql(text) {
  const dir = mkdtempSync(join(tmpdir(), 'brano-'));
  const file = join(dir, 'q.sql');
  writeFileSync(file, text);
  try {
    return JSON.parse(wrangler('d1', 'execute', 'player', ...where, '--json', '--file', file));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const quote = (value) => (value == null ? 'NULL' : `'${String(value).replaceAll("'", "''")}'`);

function audioType(bytes) {
  const ascii = (from, to) => String.fromCharCode(...bytes.slice(from, to));
  if (ascii(4, 8) === 'ftyp') return 'audio/mp4';
  if (ascii(0, 3) === 'ID3' || (bytes[0] === 0xff && (bytes[1] & 0xe0) === 0xe0)) return 'audio/mpeg';
  return null;
}

function imageType(bytes) {
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return 'image/jpeg';
  if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) return 'image/png';
  if (String.fromCharCode(...bytes.slice(0, 4)) === 'RIFF' && String.fromCharCode(...bytes.slice(8, 12)) === 'WEBP') return 'image/webp';
  return null;
}

/** La durata in millisecondi letta da afinfo (macOS); 0 se il formato non lo capisce. */
function durationMs(file) {
  try {
    const info = execFileSync('afinfo', [file], { encoding: 'utf8' });
    if (/Data format:.*opus/i.test(info)) return 0;
    const seconds = Number(/estimated duration: ([\d.]+) sec/.exec(info)?.[1] ?? 0);
    return Math.round(seconds * 1000);
  } catch {
    return 0;
  }
}

function put(key, file, type) {
  wrangler('r2', 'object', 'put', `${bucket}/${key}`, '--file', file, '--content-type', type, '--cache-control', LONG_CACHE, ...where);
}

function remove(key) {
  wrangler('r2', 'object', 'delete', `${bucket}/${key}`, ...where);
}

const [command, ...rest] = args._;

if (command === 'add') {
  if (!args.audio || !args.title || args.artist.length === 0) fail('add needs --audio, --title and at least one --artist');
  const audio = readFileSync(args.audio);
  if (audio.length > MAX_AUDIO) fail('The audio is larger than 50 MB.');
  const type = audioType(audio);
  if (!type) fail('The audio must be AAC in .m4a or MP3.');
  const duration = Number(args['duration-ms'] ?? durationMs(args.audio));
  if (!duration) fail('Could not read the duration: convert to AAC first (see the top of this script), or pass --duration-ms.');
  let cover = null;
  if (args.cover) {
    const bytes = readFileSync(args.cover);
    if (bytes.length > MAX_COVER) fail('The cover is larger than 4 MB.');
    const coverType = imageType(bytes);
    if (!coverType) fail('The cover must be JPEG, PNG or WebP.');
    cover = { key: randomKey(32), type: coverType };
  }
  const rank = args.rank === undefined ? 1 : args.rank === 'none' ? null : Number(args.rank);
  const id = randomKey(16);
  const audioKey = randomKey(32);
  put(audioKey, args.audio, type);
  if (cover) put(cover.key, args.cover, cover.type);
  const artists = JSON.stringify(args.artist.map((name) => ({ name })));
  sql(`INSERT INTO featured_tracks (id, title, artists, album, duration_ms, explicit, audio_key, audio_type, cover_key, rank, created_at)
VALUES (${quote(id)}, ${quote(args.title)}, ${quote(artists)}, ${quote(args.album ?? null)}, ${duration}, ${args.explicit ? 1 : 0},
${quote(audioKey)}, ${quote(type)}, ${quote(cover?.key ?? null)}, ${rank == null ? 'NULL' : rank}, ${Date.now()});`);
  console.log(JSON.stringify({ id, key: `wv:${id}`, duration_ms: duration, audio: audioKey, cover: cover?.key ?? null, rank }, null, 2));
} else if (command === 'list') {
  const [result] = sql('SELECT id, title, artists, duration_ms, explicit, rank, created_at FROM featured_tracks ORDER BY rank IS NULL, rank, created_at;');
  console.table(result.results);
} else if (command === 'rank') {
  const [id, value] = rest;
  if (!id || value === undefined) fail('rank needs <id> <number|none>');
  sql(`UPDATE featured_tracks SET rank = ${value === 'none' ? 'NULL' : Number(value)} WHERE id = ${quote(id)};`);
  console.log('ok');
} else if (command === 'cover') {
  const [id, file] = rest;
  if (!id || !file) fail('cover needs <id> <image>');
  const bytes = readFileSync(file);
  if (bytes.length > MAX_COVER) fail('The cover is larger than 4 MB.');
  const coverType = imageType(bytes);
  if (!coverType) fail('The cover must be JPEG, PNG or WebP.');
  const [result] = sql(`SELECT cover_key FROM featured_tracks WHERE id = ${quote(id)};`);
  const row = result.results[0];
  if (!row) fail('No track with this id.');
  // una chiave nuova: la vecchia resta in cache per un anno nelle app, quindi l'immagine nuova deve avere un altro indirizzo
  const key = randomKey(32);
  put(key, file, coverType);
  sql(`UPDATE featured_tracks SET cover_key = ${quote(key)} WHERE id = ${quote(id)};`);
  if (row.cover_key) remove(row.cover_key);
  console.log(JSON.stringify({ id, cover: key }));
} else if (command === 'remove') {
  const [id] = rest;
  if (!id) fail('remove needs <id>');
  const [result] = sql(`SELECT audio_key, cover_key FROM featured_tracks WHERE id = ${quote(id)};`);
  const row = result.results[0];
  if (!row) fail('No track with this id.');
  sql(`DELETE FROM featured_tracks WHERE id = ${quote(id)};`);
  remove(row.audio_key);
  if (row.cover_key) remove(row.cover_key);
  console.log('removed');
} else {
  fail('Commands: add, list, rank, cover, remove (see the top of this file).');
}
