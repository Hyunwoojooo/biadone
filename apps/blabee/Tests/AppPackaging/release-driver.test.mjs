import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readdir, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import test from 'node:test';
import { releaseDMGTesting } from '../../scripts/build-release-dmg.mjs';
import { buildStepArguments, createReleaseTag, parseReleaseArguments, releaseContext, releaseTagName,
  runRelease } from '../../scripts/release/release.mjs';

test('release arguments require a known step and a build number', () => {
  assert.deepEqual(parseReleaseArguments(['inspect', '--build', '92']).build, 92);
  assert.throws(() => parseReleaseArguments(['publish', '--build', '92']), /Unknown step/);
  assert.throws(() => parseReleaseArguments(['build']), /--build/);
  assert.throws(() => parseReleaseArguments(['build', '--build', '92', '--surprise', 'x']), /Unknown or incomplete/);
});

for (const step of ['notarize', 'payload', 'build', 'finalize']) {
  test(`${step} refuses to run before the earlier steps have passed`, async t => {
    const output = await mkdtemp(join(tmpdir(), 'blabee-release-gate-'));
    t.after(() => rm(output, { recursive: true, force: true }));
    await assert.rejects(runRelease({ step, build: 9999, output, identity: 'x', teamID: 'VN7AMDG677' }),
      /has not run for r9999/);
    assert.deepEqual(await readdir(output), []);
  });
}

// Release folders in a temporary build directory. `builds` maps a build number to
// the evidence file that marks it finalized, or to null for a discarded build.
async function previousReleases(t, builds) {
  const buildRoot = await mkdtemp(join(tmpdir(), 'blabee-release-previous-'));
  t.after(() => rm(buildRoot, { recursive: true, force: true }));
  const apps = {};
  for (const [build, evidence] of Object.entries(builds)) {
    const folder = join(buildRoot, `release-public-20261101-r${build}`);
    apps[build] = join(folder, 'signed-app/Blabee.app');
    await mkdir(apps[build], { recursive: true });
    if (evidence) await writeFile(join(folder, evidence), '{}\n');
  }
  return { buildRoot, apps };
}
const r96 = (buildRoot, ...extra) => releaseContext(parseReleaseArguments(['build', '--build', '96', ...extra]), buildRoot);
// What the release DMG command line receives from the build step.
const passedPreviousApps = (ctx, preflight) =>
  releaseDMGTesting.parseCLIArguments(buildStepArguments(ctx, preflight).slice(1)).compatiblePreviousApps;

test('build passes the two most recently finalized previous apps', async t => {
  // r94 was discarded, r92 is older than the two that fit, r97 is not a previous build.
  const { buildRoot, apps } = await previousReleases(t, { 92: 'step-finalize.json', 93: 'notarized-artifact-validation.json',
    94: null, 95: 'step-finalize.json', 97: 'step-finalize.json' });
  const ctx = await r96(buildRoot);
  assert.equal(ctx.previousApp, apps[95]);
  assert.equal(ctx.nodeRuntime, join(buildRoot, 'release-public-20261101-r95/claude-runtime'));
  assert.deepEqual(passedPreviousApps(ctx, { previous_app: apps[95], second_previous_app: apps[93] }), [apps[95], apps[93]]);
});

test('build passes one previous app when only one finalized release exists', async t => {
  const { buildRoot, apps } = await previousReleases(t, { 94: null, 95: 'step-finalize.json' });
  const ctx = await r96(buildRoot);
  assert.equal(ctx.previousApp, apps[95]);
  assert.deepEqual(passedPreviousApps(ctx, { previous_app: apps[95], second_previous_app: null }), [apps[95]]);
});

const threeFinalized = { 93: 'step-finalize.json', 94: 'step-finalize.json', 95: 'step-finalize.json' };

test('an explicit --previous-app is listed first, ahead of the newest finalized app', async t => {
  const { buildRoot, apps } = await previousReleases(t, threeFinalized);
  const other = join(buildRoot, 'elsewhere/Blabee.app');
  const ctx = await r96(buildRoot, '--previous-app', other);
  assert.deepEqual(passedPreviousApps(ctx, { previous_app: other, second_previous_app: apps[95] }), [other, apps[95]]);
  assert.equal(ctx.nodeRuntime, join(buildRoot, 'release-public-20261101-r95/claude-runtime'));
});

test('an explicit --previous-app equal to the older finalized app lists the newest finalized app second', async t => {
  const { buildRoot, apps } = await previousReleases(t, threeFinalized);
  const ctx = await r96(buildRoot, '--previous-app', apps[94]);
  assert.deepEqual(passedPreviousApps(ctx, { previous_app: apps[94], second_previous_app: apps[95] }), [apps[94], apps[95]]);
  assert.equal(ctx.nodeRuntime, join(buildRoot, 'release-public-20261101-r95/claude-runtime'));
});

test('an explicit --second-previous-app replaces the older previous app', async t => {
  // r94 was finalized but never published: the build before r95 that users still run is r93.
  const { buildRoot, apps } = await previousReleases(t, threeFinalized);
  let ctx = await r96(buildRoot, '--second-previous-app', apps[93]);
  assert.equal(ctx.previousApp, apps[95]);
  assert.equal(ctx.nodeRuntime, join(buildRoot, 'release-public-20261101-r95/claude-runtime'));
  assert.deepEqual(passedPreviousApps(ctx, { previous_app: apps[95], second_previous_app: apps[93] }), [apps[95], apps[93]]);
  // Preflight ran without the option and recorded r94: the build refuses the switch.
  assert.throws(() => buildStepArguments(ctx, { previous_app: apps[95], second_previous_app: apps[94] }),
    /differ from the ones preflight recorded/);

  const other = join(buildRoot, 'elsewhere/Blabee.app');
  ctx = await r96(buildRoot, '--previous-app', other, '--second-previous-app', apps[93]);
  assert.deepEqual(passedPreviousApps(ctx, { previous_app: other, second_previous_app: apps[93] }), [other, apps[93]]);

  // Preflight checks that the explicit second app exists before it records anything.
  const output = join(buildRoot, 'output');
  await assert.rejects(async () => runRelease(parseReleaseArguments(['preflight', '--build', '9999', '--output', output,
    '--previous-app', apps[95], '--second-previous-app', join(buildRoot, 'missing/Blabee.app'),
    '--node-runtime', join(buildRoot, 'missing-runtime')])), /Second previous signed app not found/);
  assert.deepEqual(await readdir(output), []);
});

test('a --second-previous-app equal to the previous app is rejected', async t => {
  const { buildRoot, apps } = await previousReleases(t, { 94: 'step-finalize.json', 95: 'step-finalize.json' });
  const same = /--second-previous-app is the same app as the previous app/;
  await assert.rejects(async () => r96(buildRoot, '--second-previous-app', apps[95]), same);
  const other = join(buildRoot, 'elsewhere/Blabee.app');
  await assert.rejects(async () => r96(buildRoot, '--previous-app', other, '--second-previous-app', `${other}/`), same);
});

test('build refuses previous apps that differ from the ones preflight recorded', async t => {
  const { buildRoot, apps } = await previousReleases(t, { 94: 'step-finalize.json', 95: 'step-finalize.json' });
  const ctx = await r96(buildRoot);
  for (const preflight of [
    { previous_app: apps[95], second_previous_app: null },
    { previous_app: apps[95] }, // recorded before the second app was
    { previous_app: join(buildRoot, 'elsewhere/Blabee.app'), second_previous_app: apps[94] },
  ]) assert.throws(() => buildStepArguments(ctx, preflight), /differ from the ones preflight recorded/);
});

test('README release links move to the new build without touching other text', async () => {
  const { updateReadmeRelease } = await import('../../scripts/release/update-readme.mjs');
  const before = [
    '[![Release r85](https://img.shields.io/badge/release-r85-C4A64C)](https://x/releases/tag/blabee-v0.1.0%2Bbuild.85)',
    '**[Download](https://x/releases/download/blabee-v0.1.0%2Bbuild.85/Blabee-0.1.0-arm64-r85.dmg)**',
    'Download **[Blabee 0.1.0 r85](https://x)** and open it.',
    'The r85 app and DMG are signed. For r85 source reconstruction, see provenance.',
    'r85 앱과 DMG. r85 소스를 재구성하려면.',
    'The r63 development-Channel qualification and macOS 13 stay unchanged.',
  ].join('\n');
  const after = updateReadmeRelease(before, 92);
  assert.doesNotMatch(after, /r85|build\.85/);
  assert.equal((after.match(/r92|build\.92/g) ?? []).length, 10);
  assert.match(after, /r63 development-Channel qualification and macOS 13 stay unchanged/);
  assert.equal(updateReadmeRelease(after, 92), after);
  assert.throws(() => updateReadmeRelease(before, 0));
});

test('finalize tags the build commit and refuses a tag that points elsewhere', async () => {
  const commit = 'a'.repeat(40);
  const calls = [];
  const fakeGit = existing => async args => {
    calls.push(args);
    if (args[0] === 'rev-parse') {
      if (!existing) throw new Error('missing');
      return { stdout: `${existing}\n` };
    }
    return { stdout: '' };
  };
  assert.equal(releaseTagName(92), 'blabee-v0.1.0+build.92');
  assert.deepEqual(await createReleaseTag(92, commit, fakeGit(null)), { name: 'blabee-v0.1.0+build.92', commit, created: true });
  assert.deepEqual(calls.at(-1), ['tag', '-a', 'blabee-v0.1.0+build.92', commit, '-m', 'Blabee 0.1.0 r92']);
  calls.length = 0;
  assert.equal((await createReleaseTag(92, commit, fakeGit(commit))).created, false);
  assert.equal(calls.some(args => args[0] === 'tag'), false);
  await assert.rejects(createReleaseTag(92, commit, fakeGit('b'.repeat(40))), /already points at/);
  await assert.rejects(createReleaseTag(92, null, fakeGit(null)), /full commit id/);
});
