import { readFileSync } from 'node:fs';
import { before, after, beforeEach, test } from 'node:test';
import assert from 'node:assert/strict';
import {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} from '@firebase/rules-unit-testing';
import { doc, getDoc, setDoc, writeBatch, serverTimestamp } from 'firebase/firestore';

let environment;

before(async () => {
  environment = await initializeTestEnvironment({
    projectId: 'demo-tropicaguide',
    firestore: {
      host: '127.0.0.1',
      port: 8080,
      rules: readFileSync('firestore.rules', 'utf8'),
    },
  });
});

beforeEach(async () => environment.clearFirestore());
after(async () => environment?.cleanup());

function preferences(revision = 1, extra = {}) {
  return {
    interests: ['Culture'],
    dailyBudgetCents: 2500,
    requiresStepFree: false,
    sharePlanningPreferences: false,
    revision,
    updatedAt: serverTimestamp(),
    ...extra,
  };
}

function save(db, { uid = 'alice', revision = 1, name = 'Alice', extra = {} } = {}) {
  const batch = writeBatch(db);
  const profile = doc(db, 'users', uid);
  const values = {
    displayName: name,
    revision,
    updatedAt: serverTimestamp(),
  };
  if (revision === 1) {
    batch.set(profile, { ...values, createdAt: serverTimestamp() });
  } else {
    batch.update(profile, values);
  }
  batch.set(
    doc(db, 'users', uid, 'private', 'preferences'),
    preferences(revision, extra),
  );
  return batch.commit();
}

test('Owner can create, read and update a complete profile', async () => {
  const db = environment.authenticatedContext('alice').firestore();
  await assertSucceeds(save(db));
  await assertSucceeds(getDoc(doc(db, 'users', 'alice')));
  await assertSucceeds(getDoc(doc(db, 'users', 'alice', 'private', 'preferences')));
  await assertSucceeds(save(db, { revision: 2, name: 'Alice Updated' }));
});

test('Outsider cannot read private records or write another profile', async () => {
  const owner = environment.authenticatedContext('alice').firestore();
  const outsider = environment.authenticatedContext('bob').firestore();
  await save(owner);
  await assertFails(getDoc(doc(outsider, 'users', 'alice')));
  await assertFails(getDoc(doc(outsider, 'users', 'alice', 'private', 'preferences')));
  await assertFails(save(outsider, { revision: 2 }));
});

test('Unauthenticated reads and writes are denied', async () => {
  const db = environment.unauthenticatedContext().firestore();
  await assertFails(getDoc(doc(db, 'users', 'alice')));
  await assertFails(save(db));
});

test('Invalid name and negative budget are denied', async () => {
  const db = environment.authenticatedContext('alice').firestore();
  await assertFails(save(db, { name: 'A' }));
  await assertFails(save(db, { extra: { dailyBudgetCents: -1 } }));
});

test('Zero and unspecified budget are valid boundary inputs', async () => {
  const db = environment.authenticatedContext('alice').firestore();
  await assertSucceeds(save(db, { extra: { dailyBudgetCents: 0 } }));
  await assertSucceeds(save(db, {
    revision: 2,
    extra: { dailyBudgetCents: null },
  }));
});

test('Unknown and duplicate interests are denied', async () => {
  const db = environment.authenticatedContext('alice').firestore();
  await assertFails(save(db, { extra: { interests: ['Unknown'] } }));
  await assertFails(save(db, { extra: { interests: ['Culture', 'Culture'] } }));
});

test('Preferences cannot advance without an atomic profile update', async () => {
  const db = environment.authenticatedContext('alice').firestore();
  await save(db);
  await assertFails(
    setDoc(doc(db, 'users', 'alice', 'private', 'preferences'), preferences(2)),
  );
});

test('An already-used revision cannot overwrite a newer profile', async () => {
  const db = environment.authenticatedContext('alice').firestore();
  await save(db);
  await save(db, { revision: 2 });
  await assertFails(save(db, { revision: 2, name: 'Stale change' }));
});

test('Unexpected fields and client-written roles are denied', async () => {
  const db = environment.authenticatedContext('alice').firestore();
  await assertFails(save(db, { extra: { role: 'owner' } }));
});

test('Two simultaneous saves at one revision cannot overwrite each other', async () => {
  const first = environment.authenticatedContext('alice').firestore();
  const second = environment.authenticatedContext('alice').firestore();
  await save(first);
  const results = await Promise.allSettled([
    save(first, { revision: 2, name: 'First update' }),
    save(second, { revision: 2, name: 'Second update' }),
  ]);
  assert.equal(results.filter((result) => result.status === 'fulfilled').length, 1);
  assert.equal(results.filter((result) => result.status === 'rejected').length, 1);
  const profile = await getDoc(doc(first, 'users', 'alice'));
  const prefs = await getDoc(doc(first, 'users', 'alice', 'private', 'preferences'));
  assert.equal(profile.data().revision, 2);
  assert.equal(prefs.data().revision, 2);
});
