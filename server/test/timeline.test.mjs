// Il tempo di una stanza, senza server: le funzioni che decidono dove è arrivata la riproduzione.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { durationOf, positionAt, endsAt, settle } from '../src/timeline.js';

const item = (id, duration_ms) => ({ id, track: { key: id, title: id, ...(duration_ms === undefined ? {} : { duration_ms }) } });
const T = 1_000_000;

test('durata: quella dell’istantanea, o niente se manca o non ha senso', () => {
  assert.equal(durationOf(item('a', 180_000)), 180_000);
  assert.equal(durationOf(item('a')), null);
  assert.equal(durationOf(item('a', 0)), null);
  assert.equal(durationOf(item('a', -5)), null);
  assert.equal(durationOf(item('a', 'lunga')), null);
  assert.equal(durationOf(null), null);
});

test('posizione: quella di allora più il tempo passato, solo se sta suonando, mai fuori dal brano', () => {
  const playing = { item_id: 'a', position_ms: 10_000, at: T, playing: true };
  assert.equal(positionAt(playing, 180_000, T), 10_000);
  assert.equal(positionAt(playing, 180_000, T + 2_500), 12_500);
  assert.equal(positionAt(playing, 180_000, T + 999_999), 180_000, 'non oltre la fine');
  assert.equal(positionAt(playing, null, T + 999_999), 1_009_999, 'senza durata non c’è una fine');
  assert.equal(positionAt(playing, 180_000, T - 60_000), 0, 'mai sotto zero');
  const paused = { ...playing, playing: false };
  assert.equal(positionAt(paused, 180_000, T + 60_000), 10_000, 'in pausa il tempo non scorre');
  assert.equal(positionAt(null, 180_000, T), 0);
});

test('fine del brano: l’istante in cui finisce, se sta suonando e la durata si sa', () => {
  assert.equal(endsAt({ item_id: 'a', position_ms: 10_000, at: T, playing: true }, 180_000), T + 170_000);
  assert.equal(endsAt({ item_id: 'a', position_ms: 10_000, at: T, playing: false }, 180_000), null);
  assert.equal(endsAt({ item_id: 'a', position_ms: 10_000, at: T, playing: true }, null), null);
  assert.equal(endsAt(null, 180_000), null);
});

test('mettere in pari: il brano finito lascia il posto al successivo, che parte quando è finito quello prima', () => {
  const queue = [item('a', 100_000), item('b', 50_000), item('c', 30_000)];
  const room = { current: { item_id: 'a', position_ms: 0, at: T, playing: true } };

  assert.equal(settle(room, queue, T + 99_999), false, 'non è ancora finito');
  assert.deepEqual(room.current, { item_id: 'a', position_ms: 0, at: T, playing: true });

  assert.equal(settle(room, queue, T + 100_000), true, 'finito in questo istante');
  assert.deepEqual(room.current, { item_id: 'b', position_ms: 0, at: T + 100_000, playing: true });

  // Passa tanto tempo senza che nessuno guardi: due brani di fila sono finiti, e poi la coda.
  const later = { current: { item_id: 'a', position_ms: 20_000, at: T, playing: true } };
  assert.equal(settle(later, queue, T + 80_000 + 50_000 + 10_000), true);
  assert.deepEqual(later.current, { item_id: 'c', position_ms: 0, at: T + 130_000, playing: true }, 'c è partito quando è finito b, non adesso');
  assert.equal(positionAt(later.current, 30_000, T + 140_000), 10_000);

  assert.equal(settle(later, queue, T + 999_999), true);
  assert.deepEqual(later.current, { item_id: 'c', position_ms: 30_000, at: T + 160_000, playing: false }, 'finita la coda si ferma in fondo all’ultimo');
  assert.equal(settle(later, queue, T + 9_999_999), false, 'e resta lì');
});

test('mettere in pari: in pausa, senza durata o senza brano non succede niente; un brano sparito azzera', () => {
  const queue = [item('a'), item('b', 50_000)];
  const noDuration = { current: { item_id: 'a', position_ms: 0, at: T, playing: true } };
  assert.equal(settle(noDuration, queue, T + 99_999_999), false, 'senza durata non avanza da solo');
  const paused = { current: { item_id: 'b', position_ms: 49_000, at: T, playing: false } };
  assert.equal(settle(paused, queue, T + 99_999_999), false);
  assert.equal(settle({ current: null }, queue, T), false);
  const gone = { current: { item_id: 'tolto', position_ms: 0, at: T, playing: true } };
  assert.equal(settle(gone, queue, T), true);
  assert.equal(gone.current, null);
});
