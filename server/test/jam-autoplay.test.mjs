// La riproduzione automatica di una stanza: finita la coda la musica continua coi consigliati, che sceglie il Mac di
// chi ospita e manda con `queue.autoplay`. Qui le regole del server: solo l'ospite, solo quando la coda sta finendo,
// mai due aggiunte insieme, mai doppioni, pochi per volta, e una stanza ferma in fondo che riparte.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { startWorker, track, sleep } from './worker.mjs';

let w;
before(async () => { w = await startWorker(); });
after(async () => { await w?.dispose(); });

const open = async (host, settings = {}) => (await w.call('POST', '/v1/jams', settings, host.token)).body;
const titles = (state) => state.queue.map((i) => i.track.title);
const lastId = (state) => state.queue.at(-1).id;
// Un brano consigliato: un'altra chiave e un altro artista, per non sembrare un doppione dei brani di prova.
const rec = (n, extra = {}) => track(n, { key: `dz:${n}`, title: `Consigliato ${n}`, artists: [{ name: `Artista ${n}` }], ...extra });

// Una stanza con l'ospite dentro, due brani in coda e il secondo (l'ultimo) in corso.
async function roomAtLastSong(name, extraPeople = []) {
  const host = await w.account(name, { display_name: name });
  const { code } = await open(host, { guests_can_add: true, guests_can_control: true });
  const a = await w.socket(code, host.token);
  await a.state();
  const others = [];
  for (const person of extraPeople) {
    const account = await w.account(person);
    const s = await w.socket(code, account.token);
    others.push({ account, s });
  }
  if (extraPeople.length) await a.state((s) => s.people.length === 1 + extraPeople.length);
  a.send({ t: 'queue.add', tracks: [track(1), track(2)] });
  const queued = await a.state((s) => s.queue.length === 2);
  a.send({ t: 'skip', to: queued.queue[1].id });
  const state = await a.state((s) => s.current?.item_id === queued.queue[1].id);
  return { host, code, a, others, state };
}

test('l’ospite aggiunge i consigliati in fondo, segnati come tali, e tutti li vedono', async () => {
  const { a, others, state } = await roomAtLastSong('radio', ['ascolta.radio']);
  const [{ s: b }] = others;
  a.send({ t: 'queue.autoplay', tracks: [rec(10), rec(11), rec(12)], after: lastId(state) });
  const seen = await b.state((s) => s.queue.length === 5);
  assert.deepEqual(titles(seen), ['Brano 1', 'Brano 2', 'Consigliato 10', 'Consigliato 11', 'Consigliato 12']);
  for (const item of seen.queue.slice(2)) {
    assert.deepEqual(Object.keys(item).sort(), ['added_at', 'added_by', 'autoplay', 'id', 'track']);
    assert.equal(item.autoplay, true);
    assert.equal(item.added_by, null, 'non li ha messi una persona');
  }
  assert.equal(seen.queue[0].autoplay, undefined, 'i brani messi a mano non hanno il segno');
  assert.equal(seen.current.item_id, state.current.item_id, 'aggiungere non cambia il brano in corso');
  assert.equal(seen.current.playing, true);
  a.close();
  b.close();
});

test('solo chi ospita: un invitato, anche se comanda e aggiunge, non può; chi eredita la stanza sì', async () => {
  const { a, others, state } = await roomAtLastSong('padrone.radio', ['invitato.radio']);
  const [{ s: b }] = others;
  b.send({ t: 'queue.autoplay', tracks: [rec(20)], after: lastId(state) });
  assert.equal((await b.next((m) => m.t === 'error')).code, 'autoplay_not_host');

  // L'ospite esce: la stanza passa all'invitato, e adesso è lui a continuare la musica.
  a.close();
  const passed = await b.state((s) => s.people.length === 1);
  assert.equal(passed.host_id, others[0].account.id);
  b.send({ t: 'queue.autoplay', tracks: [rec(21)], after: lastId(passed) });
  const added = await b.state((s) => s.queue.length === 3);
  assert.equal(added.queue[2].track.title, 'Consigliato 21');
  b.close();
});

test('due aggiunte con la stessa fine della coda: ne entra una sola (due dispositivi dello stesso ospite)', async () => {
  const { host, code, a, state } = await roomAtLastSong('due.mac');
  const second = await w.socket(code, host.token);
  await second.state();
  const after = lastId(state);
  // Partono insieme, un brano ciascuna (dopo la prima davanti ce n'è ancora uno solo, quindi la soglia da sola non
  // basterebbe): la stanza le legge una alla volta, e la seconda trova la coda già cambiata in fondo.
  a.send({ t: 'queue.autoplay', tracks: [rec(30)], after });
  second.send({ t: 'queue.autoplay', tracks: [rec(32)], after });
  await a.state((s) => s.queue.length === 3);
  await w.until(() => [...a.all, ...second.all].some((m) => m.t === 'error'));
  await sleep(200);
  const errors = [...a.all, ...second.all].filter((m) => m.t === 'error').map((m) => m.code);
  assert.deepEqual(errors, ['autoplay_stale'], 'una entra, l’altra trova la fine cambiata');
  const final = a.all.filter((m) => m.t === 'state').at(-1);
  assert.equal(final.queue.length, 3, 'due brani di prima più una sola aggiunta');
  assert.equal(final.queue.filter((i) => i.autoplay).length, 1);

  // Anche un brano messo a mano in fondo fa scadere la fine vista prima.
  const other = await roomAtLastSong('mano.in.fondo', ['aggiunge.in.fondo']);
  other.others[0].s.send({ t: 'queue.add', tracks: [track(3)] });
  await other.a.state((s) => s.queue.length === 3);
  other.a.send({ t: 'queue.autoplay', tracks: [rec(34)], after: lastId(other.state) });
  assert.equal((await other.a.next((m) => m.t === 'error')).code, 'autoplay_stale');
  other.a.close();
  other.others[0].s.close();
  a.close();
  second.close();
});

test('solo quando la coda sta finendo, mai più di 10 per volta, e solo da un brano in corso', async () => {
  const host = await w.account('soglia');
  const { code } = await open(host);
  const a = await w.socket(code, host.token);
  await a.state();
  a.send({ t: 'queue.add', tracks: [track(1), track(2), track(3)] });
  const queued = await a.state((s) => s.queue.length === 3);

  // Niente è ancora partito: non si continua da soli.
  a.send({ t: 'queue.autoplay', tracks: [rec(40)], after: lastId(queued) });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'autoplay_not_needed');

  // Il primo in corso e due davanti: non serve.
  a.send({ t: 'play' });
  await a.state((s) => s.current?.playing === true);
  a.send({ t: 'queue.autoplay', tracks: [rec(40)], after: lastId(queued) });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'autoplay_not_needed');

  // Il secondo in corso, uno solo davanti: adesso sì. Ma non 11, né brani rotti, né senza `after`.
  a.send({ t: 'skip', to: 'next' });
  await a.state((s) => s.current?.item_id === queued.queue[1].id);
  a.send({ t: 'queue.autoplay', tracks: Array.from({ length: 11 }, (_, n) => rec(50 + n)), after: lastId(queued) });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'autoplay_invalid');
  a.send({ t: 'queue.autoplay', tracks: [], after: lastId(queued) });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'autoplay_invalid');
  a.send({ t: 'queue.autoplay', tracks: [{ key: 'senza-titolo' }], after: lastId(queued) });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'autoplay_invalid');
  a.send({ t: 'queue.autoplay', tracks: [rec(40)] });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'autoplay_stale');
  a.send({ t: 'queue.autoplay', tracks: Array.from({ length: 10 }, (_, n) => rec(60 + n)), after: lastId(queued) });
  const added = await a.state((s) => s.queue.length === 13);
  assert.equal(added.queue.filter((i) => i.autoplay).length, 10);

  // Con tanti consigliati davanti la stanza non ne vuole altri.
  a.send({ t: 'queue.autoplay', tracks: [rec(80)], after: lastId(added) });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'autoplay_not_needed');
  a.close();
});

test('niente doppioni: né canzoni già in coda (anche in un’altra edizione) né brani senza durata', async () => {
  const { a, state } = await roomAtLastSong('doppioni');
  a.send({
    t: 'queue.autoplay',
    after: lastId(state),
    tracks: [
      track(1), // la stessa chiave di un brano in coda
      track(77, { key: 'yt:altra', title: 'Brano 2 (Remastered 2011)', artists: [{ name: 'artista di prova' }] }), // la stessa canzone
      rec(90, { duration_ms: undefined }), // senza durata non passerebbe mai al successivo
      rec(91),
      rec(91, { key: 'dz:91-bis' }), // due volte la stessa nello stesso invio
      rec(92),
    ],
  });
  const added = await a.state((s) => s.queue.length > 2);
  assert.deepEqual(titles(added).slice(2), ['Consigliato 91', 'Consigliato 92']);

  // Tutti doppioni: un rifiuto, e la coda resta com'è.
  a.send({ t: 'skip', to: lastId(added) });
  await a.state((s) => s.current?.item_id === lastId(added));
  a.send({ t: 'queue.autoplay', tracks: [rec(91), track(2), rec(92, { key: 'yt:92' })], after: lastId(added) });
  assert.equal((await a.next((m) => m.t === 'error')).code, 'autoplay_duplicates');
  assert.equal(a.all.filter((m) => m.t === 'state').at(-1).queue.length, 4);
  a.close();
});

test('un brano scelto a mano passa davanti ai consigliati che devono ancora suonare', async () => {
  const { a, others, state } = await roomAtLastSong('a.mano', ['propone.a.mano']);
  const [{ s: b }] = others;
  a.send({ t: 'queue.autoplay', tracks: [rec(100), rec(101), rec(102)], after: lastId(state) });
  await b.state((s) => s.queue.length === 5);
  b.send({ t: 'queue.add', tracks: [track(3)] });
  const added = await a.state((s) => s.queue.length === 6);
  assert.deepEqual(titles(added), ['Brano 1', 'Brano 2', 'Brano 3', 'Consigliato 100', 'Consigliato 101', 'Consigliato 102']);
  // `next` resta subito dopo il brano in corso.
  b.send({ t: 'queue.add', tracks: [track(4)], next: true });
  assert.deepEqual(titles(await a.state((s) => s.queue.length === 7)).slice(2, 4), ['Brano 4', 'Brano 3']);

  // Quando suona un consigliato, chi aggiunge entra dopo di lui ma prima degli altri consigliati.
  const now = a.all.filter((m) => m.t === 'state').at(-1);
  a.send({ t: 'skip', to: now.queue[4].id });
  await a.state((s) => s.current?.item_id === now.queue[4].id);
  b.send({ t: 'queue.add', tracks: [track(5)] });
  const later = await a.state((s) => s.queue.length === 8);
  assert.deepEqual(titles(later).slice(4), ['Consigliato 100', 'Brano 5', 'Consigliato 101', 'Consigliato 102']);
  a.close();
  b.close();
});

test('la stanza ferma in fondo all’ultimo brano riparte da sola col primo consigliato', async () => {
  const host = await w.account('riparte');
  const { code } = await open(host);
  const a = await w.socket(code, host.token);
  await a.state();
  a.send({ t: 'queue.add', tracks: [track(1, { duration_ms: 300 })] });
  const queued = await a.state((s) => s.queue.length === 1);
  a.send({ t: 'play' });
  const ended = (await a.state((s) => s.current?.playing === false, 5000)).current;
  assert.equal(ended.position_ms, 300, 'finita la coda la stanza si è fermata in fondo');

  const before = Date.now();
  a.send({ t: 'queue.autoplay', tracks: [rec(110), rec(111)], after: lastId(queued) });
  const resumed = await a.state((s) => s.queue.length === 3);
  assert.equal(resumed.current.item_id, resumed.queue[1].id);
  assert.equal(resumed.current.playing, true);
  assert.equal(resumed.current.position_ms, 0);
  assert.ok(resumed.current.at >= before - 50);

  // Una stanza messa in pausa a metà da una persona resta in pausa: i consigliati entrano e basta.
  a.send({ t: 'skip', to: resumed.queue[2].id });
  await a.state((s) => s.current?.item_id === resumed.queue[2].id && s.current.playing);
  a.send({ t: 'pause' });
  const paused = await a.state((s) => s.current?.playing === false);
  a.send({ t: 'queue.autoplay', tracks: [rec(112)], after: lastId(paused) });
  const still = await a.state((s) => s.queue.length === 4);
  assert.equal(still.current.item_id, paused.current.item_id);
  assert.equal(still.current.playing, false);
  a.close();
});

test('una stanza che va avanti per ore non si riempie: i brani suonati più vecchi lasciano il posto', async () => {
  const host = await w.account('ore');
  const { code } = await open(host);
  const a = await w.socket(code, host.token);
  await a.state();
  for (let i = 0; i < 3; i++) a.send({ t: 'queue.add', tracks: Array.from({ length: 50 }, (_, n) => track(1000 + i * 50 + n)) });
  const full = await a.state((s) => s.queue.length === 150);
  a.send({ t: 'skip', to: full.queue[149].id });
  await a.state((s) => s.current?.item_id === full.queue[149].id);

  a.send({ t: 'queue.autoplay', tracks: [rec(200), rec(201), rec(202)], after: lastId(full) });
  const trimmed = await a.state((s) => s.queue.some((i) => i.autoplay));
  assert.equal(trimmed.queue.length, 150, 'resta posto per chi aggiunge a mano');
  assert.equal(trimmed.queue[0].track.title, 'Brano 1003', 'via i tre più vecchi');
  assert.equal(trimmed.current.item_id, full.queue[149].id, 'il brano in corso non si tocca');

  // Una canzone tolta dalla testa della coda non torna fra i consigliati.
  a.send({ t: 'skip', to: trimmed.queue.at(-2).id });
  await a.state((s) => s.current?.item_id === trimmed.queue.at(-2).id);
  a.send({ t: 'queue.autoplay', tracks: [track(1000), rec(203)], after: lastId(trimmed) });
  const next = await a.state((s) => s.queue.some((i) => i.track.title === 'Consigliato 203'));
  assert.ok(!next.queue.some((i) => i.track.title === 'Brano 1000'));
  assert.equal(next.queue.length, 150);
  // Un brano umano trova sempre posto.
  a.send({ t: 'queue.add', tracks: Array.from({ length: 49 }, (_, n) => track(5000 + n)) });
  assert.equal((await a.state((s) => s.queue.length >= 199)).queue.length, 199);
  a.close();
});
