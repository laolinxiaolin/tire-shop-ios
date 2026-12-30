import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { alreadyUploaded, archiveInfo, authenticationArgs, classifyUpload, verifyArchive } from './app-store.mjs';

test('use the Xcode account by default and require all three API key settings together', t => {
  assert.deepEqual(authenticationArgs({}), []);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'app-store-test-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const key = path.join(dir, 'Test Key.p8');
  fs.writeFileSync(key, '', { mode: 0o600 });
  const id = 'ABC123DE45';
  const issuer = '00000000-0000-4000-8000-000000000001';
  const env = { ASC_KEY_PATH: key, ASC_KEY_ID: id, ASC_ISSUER_ID: issuer };
  assert.deepEqual(authenticationArgs(env), [
    '-authenticationKeyPath', key, '-authenticationKeyID', id, '-authenticationKeyIssuerID', issuer,
  ]);
  for (const name of Object.keys(env)) {
    assert.throws(() => authenticationArgs({ ...env, [name]: undefined }), name);
  }
});

test('only a confirmed account failure before delivery qualifies for a retry', () => {
  const warning = 'Invalid credentials in keychain, missing Xcode-Username';
  const failed = 'error: exportArchive Failed to Use Accounts\n** EXPORT FAILED **';
  assert.equal(classifyUpload(70, failed), 'account');
  assert.equal(classifyUpload(70, warning + '\n' + failed), 'account');
  assert.equal(classifyUpload(70, warning), 'unknown');
  assert.equal(classifyUpload(70, 'error: exportArchive No signing certificate'), 'unknown');
  assert.equal(classifyUpload(70, 'Progress 30%: Uploading package…\n' + failed), 'unknown');
  assert.equal(classifyUpload(70, 'Upload succeeded.\n' + failed), 'unknown');
});

test('a successful local export does not confirm delivery to Apple', () => {
  const exported = '** EXPORT SUCCEEDED **';
  const uploaded = 'Progress 100%: Upload succeeded.\n' + exported;
  assert.equal(classifyUpload(0, exported), 'unknown');
  assert.equal(classifyUpload(0, uploaded), 'success');
  assert.equal(classifyUpload(70, uploaded), 'unknown');
});

test('archive identity, build and SDK must match the intended release', () => {
  const release = { version: '1.0.22', build: '2026122901' };
  const info = { ApplicationProperties: { Team: 'C8S3S8T2K2' } };
  const app = {
    CFBundleIdentifier: 'com.tireforceus.tireshop', CFBundleShortVersionString: release.version,
    CFBundleVersion: release.build, DTXcodeBuild: '27C47', DTSDKName: 'iphoneos27.3', DTSDKBuild: '24C60',
  };
  assert.doesNotThrow(() => verifyArchive(app, info, release));
  for (const field of Object.keys(app)) {
    assert.throws(() => verifyArchive({ ...app, [field]: 'wrong' }, info, release), field);
  }
  assert.throws(() => verifyArchive(app, { ApplicationProperties: { Team: 'other' } }, release));
});

test('successful uploads with warnings still prevent duplicate uploads of that build', () => {
  const build = '2026122801';
  const upload = {
    destination: 'upload', uploadedBuildNumber: build,
    uploadEvent: { state: 'success', warnings: ['Upload Symbols Failed'] },
  };
  const info = { Distributions: [{ destination: 'export' }, upload] };
  assert.equal(alreadyUploaded(info, build), true);
  assert.equal(alreadyUploaded(info, '2026122802'), false);
  assert.equal(alreadyUploaded({}, build), false);
  for (const change of [{ destination: 'export' }, { uploadEvent: { state: 'failure' } }]) {
    assert.equal(alreadyUploaded({ Distributions: [{ ...upload, ...change }] }, build), false);
  }
});

test('read Xcode archive dates and optional distribution history', { skip: process.platform !== 'darwin' }, t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TireShop Archive '));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const save = history => fs.writeFileSync(path.join(dir, 'Info.plist'), `<plist version="1.0"><dict>
    <key>CreationDate</key><date>2026-12-28T12:00:00Z</date>
    <key>ApplicationProperties</key><dict><key>Team</key><string>test-team</string></dict>
    ${history}</dict></plist>`);
  save('');
  assert.deepEqual(archiveInfo(dir), { ApplicationProperties: { Team: 'test-team' }, Distributions: [] });
  save(`<key>Distributions</key><array><dict>
    <key>destination</key><string>upload</string>
    <key>uploadedBuildNumber</key><string>42</string>
    <key>uploadEvent</key><dict><key>state</key><string>success</string></dict>
    </dict></array>`);
  assert.equal(alreadyUploaded(archiveInfo(dir), '42'), true);
});
