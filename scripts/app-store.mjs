import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { createInterface } from 'node:readline/promises';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const developer = '/Applications/Xcode.app/Contents/Developer';
const options = path.join(root, 'scripts/AppStoreExportOptions.plist');
// Update together after checking Apple's shipping release and the installed iOS SDK.
const stable = { version: '27.3', build: '27C47', sdk: '27.3', sdkBuild: '24C60' };
const team = 'C8S3S8T2K2';
const bundle = 'com.tireforceus.tireshop';

function requireValue(label, actual, expected) {
    if (actual !== expected) throw new Error(`${label}: expected ${expected}, got ${actual}`);
}

function run(tool, ...args) {
    const result = spawnSync(tool, args, { encoding: 'utf8', cwd: root });
    if (result.error) throw result.error;
    if (result.status !== 0) throw new Error(result.stderr.trim() || `${tool} exited with ${result.status}`);
    return result.stdout.trim();
}

function plist(file) {
    return JSON.parse(run('/usr/bin/plutil', '-convert', 'json', '-o', '-', file));
}

// CreationDate is a plist date, so converting the entire archive plist to JSON fails.
export function archiveInfo(archive) {
    const file = path.join(archive, 'Info.plist');
    const field = key => JSON.parse(run('/usr/bin/plutil', '-extract', key, 'json', '-o', '-', file));
    const hasDistributions = run('/usr/bin/plutil', '-convert', 'xml1', '-o', '-', file).includes('<key>Distributions</key>');
    return { ApplicationProperties: field('ApplicationProperties'), Distributions: hasDistributions ? field('Distributions') : [] };
}

export function authenticationArgs(env) {
    const { ASC_KEY_PATH: key, ASC_KEY_ID: id, ASC_ISSUER_ID: issuer } = env;
    if (!key && !id && !issuer) return [];
    if (!key || !id || !issuer) throw new Error('Set ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID together or unset all three.');
    if (!path.isAbsolute(key) || !fs.statSync(key).isFile()) throw new Error('ASC_KEY_PATH must be an absolute file path.');
    fs.accessSync(key, fs.constants.R_OK);
    return ['-authenticationKeyPath', key, '-authenticationKeyID', id, '-authenticationKeyIssuerID', issuer];
}

function checkTools() {
    const version = run('/usr/bin/xcodebuild', '-version');
    requireValue('Stable Xcode', version, `Xcode ${stable.version}\nBuild version ${stable.build}`);
    run('/usr/bin/xcodebuild', '-checkFirstLaunchStatus');
    requireValue('iOS SDK', run('/usr/bin/xcrun', '--sdk', 'iphoneos', '--show-sdk-version'), stable.sdk);
    requireValue('iOS SDK build', run('/usr/bin/xcrun', '--sdk', 'iphoneos', '--show-sdk-build-version'), stable.sdkBuild);
    const config = plist(options);
    for (const [key, value] of Object.entries({
        method: 'app-store-connect', destination: 'upload', teamID: team, signingStyle: 'automatic',
        manageAppVersionAndBuildNumber: false, uploadSymbols: true,
    })) requireValue(key, config[key], value);
    console.log(`Xcode ${stable.version} (${stable.build}), iOS ${stable.sdk} (${stable.sdkBuild})`);
}

function projectRelease() {
    const spec = fs.readFileSync(path.join(root, 'project.yml'), 'utf8');
    const version = spec.match(/^\s*MARKETING_VERSION:\s*([\d.]+)\s*$/m)?.[1];
    const build = spec.match(/^\s*CURRENT_PROJECT_VERSION:\s*(\d+)\s*$/m)?.[1];
    if (!version || !build) throw new Error('Missing release version or build in project.yml');
    const directory = path.join(root, 'build/releases', version, build);
    return { version, build, directory, archive: path.join(directory, `TireShop-${version}-${build}.xcarchive`) };
}

export function verifyArchive(app, info, release) {
    requireValue('Signing team', info.ApplicationProperties?.Team, team);
    for (const [key, value] of Object.entries({
        CFBundleIdentifier: bundle, CFBundleShortVersionString: release.version, CFBundleVersion: release.build,
        DTXcodeBuild: stable.build, DTSDKName: `iphoneos${stable.sdk}`, DTSDKBuild: stable.sdkBuild,
    })) requireValue(key, app[key], value);
}

export function alreadyUploaded(info, build) {
    return (info.Distributions ?? []).some(entry => entry.destination === 'upload'
        && String(entry.uploadedBuildNumber) === build && entry.uploadEvent?.state === 'success');
}

function inspectArchive(archive, release) {
    const app = path.join(archive, 'Products/Applications/TireShop.app');
    const info = archiveInfo(archive);
    if (alreadyUploaded(info, release.build)) throw new Error('This archive was already uploaded to Apple.');
    verifyArchive(plist(path.join(app, 'Info.plist')), info, release);
    run('/usr/bin/codesign', '--verify', '--strict', '--deep', app);
}

// A signing warning alone does not prove an upload failed. Never retry a delivery in flight.
export function classifyUpload(status, log) {
    if (status === 0 && log.includes('** EXPORT SUCCEEDED **') && /Upload succeeded\./i.test(log)) return 'success';
    const delivery = /Progress\s+\d+%|upload(?:ing|ed| succeeded| complete)|delivery (?:id|uuid)|EXPORT SUCCEEDED/i;
    if (status > 0 && /error: exportArchive Failed to Use Accounts/i.test(log) && !delivery.test(log)) return 'account';
    return 'unknown';
}

function xcode(args, logFile) {
    const fd = fs.openSync(logFile, 'wx', 0o600);
    console.log(`Xcode log: ${logFile}`);
    try {
        const result = spawnSync('/usr/bin/xcodebuild', args, { cwd: root, stdio: ['ignore', fd, fd] });
        if (result.error) throw result.error;
        return result.status;
    } finally {
        fs.closeSync(fd);
    }
}

async function accountRecovery(log, apiKey, canRetry) {
    if (apiKey) throw new Error('Check the App Store Connect key, issuer, and team access before retrying.');
    if (/Operation not permitted|Failed to start fs event stream|CoreSimulatorService connection became invalid/i.test(log)) {
        console.error('The shell reports restricted access. Use a Mac terminal with access to your login Keychain and Apple services.');
    }
    console.error('In Xcode > Settings > Apple Accounts, verify the release team is listed. Sign in if needed.');
    if (!canRetry || !process.stdin.isTTY || !process.stdout.isTTY) return false;
    const prompt = createInterface({ input: process.stdin, output: process.stdout });
    try {
        return (await prompt.question('After restoring account access, type retry to upload this same archive once: ')).trim() === 'retry';
    } finally {
        prompt.close();
    }
}

async function upload(archive, release, auth) {
    const receipt = path.join(release.directory, 'uploaded.txt');
    for (let attempt = 0; attempt < 2; attempt++) {
        if (fs.existsSync(receipt)) throw new Error('This release already has a successful upload receipt.');
        inspectArchive(archive, release);
        const dir = fs.mkdtempSync(path.join(release.directory, 'upload-'));
        const file = path.join(dir, 'upload.log');
        const status = xcode(['-exportArchive', '-archivePath', archive, '-exportOptionsPlist', options,
            '-exportPath', path.join(dir, 'output'), '-allowProvisioningUpdates', ...auth], file);
        const log = fs.readFileSync(file, 'utf8');
        const result = classifyUpload(status, log);
        if (result === 'success') {
            fs.writeFileSync(receipt, `${new Date().toISOString()}\n${file}\n`, { flag: 'wx' });
            console.log(`Uploaded ${release.version} (${release.build}) to App Store Connect.`);
            if (/warning:|Upload Symbols Failed/i.test(log)) console.warn('Review the distribution warnings in the upload log.');
            return;
        }
        if (result !== 'account') throw new Error('No confirmed upload. Check the log and App Store Connect before trying again.');
        if (!await accountRecovery(log, auth.length > 0, attempt === 0)) {
            throw new Error('App Store account unavailable before delivery. Repeat the upload command after restoring access.');
        }
    }
}

async function main([command, file, ...extra]) {
    if (!['check', 'archive', 'upload'].includes(command) || extra.length || (command === 'archive' && file)) {
        throw new Error('Usage: node scripts/app-store.mjs check [archive.xcarchive] | archive | upload [archive.xcarchive]');
    }
    process.env.DEVELOPER_DIR = developer;
    checkTools();
    const release = projectRelease();
    const archive = file ? path.resolve(file) : release.archive;
    const auth = authenticationArgs(process.env);
    console.log(`TireShop ${release.version} (${release.build}), ${auth.length ? 'App Store Connect API key' : 'Xcode Apple Account'}`);
    if (command === 'check') {
        if (file) inspectArchive(archive, release);
        console.log('Local checks passed. Apple account authentication is only confirmed during upload.');
        return;
    }
    fs.mkdirSync(release.directory, { recursive: true });
    if (command === 'upload') return upload(archive, release, auth);
    if (fs.existsSync(archive)) throw new Error(`Archive already exists at ${archive}`);
    const log = path.join(release.directory, `archive-${Date.now()}.log`);
    const status = xcode(['-project', 'TireShop.xcodeproj', '-scheme', 'TireShop', '-configuration', 'Release',
        '-destination', 'generic/platform=iOS', '-archivePath', archive, '-onlyUsePackageVersionsFromResolvedFile',
        '-allowProvisioningUpdates', ...auth, 'archive'], log);
    if (status !== 0) throw new Error('Archive failed. Check the Xcode log before continuing.');
    inspectArchive(archive, release);
    console.log(`Verified ${archive}`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
    main(process.argv.slice(2)).catch(error => {
        console.error(error.message);
        process.exitCode = 1;
    });
}
