// MyWechat single-host deployment (Ubuntu + systemd + nginx + PostgreSQL),
// mounted under a path of an existing HTTPS site, e.g. https://deeprl.cn:18080/chat.
//
//   cd deploy && npm install
//   $env:MYWECHAT_SSH_PASSWORD = '<password>'   # or set identityFile in deploy.config.json
//   node deploy.mjs check      read-only: memory, ports, existing MyWechat state
//   node deploy.mjs setup      one-time: user, dirs, DB role/db/schema, secrets, systemd
//   node deploy.mjs site       mount <publicUrl> in the existing nginx server block
//   node deploy.mjs release    build server + web locally, upload, migrate, switch, health check
//   node deploy.mjs build      local only: produce the release tarball (no SSH)
//   node deploy.mjs status | logs | rollback
//   node deploy.mjs swap 2G    optional: add a swap file (shared host with little free RAM)
//
// Secrets (JWT, DB password) are generated on the server in /etc/mywechat/server.env
// and never leave it. The SSH password is read from the environment, never stored.
import { spawnSync } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client } from 'ssh2';

const here = dirname(fileURLToPath(import.meta.url));
const repo = resolve(here, '..');
const config = {
  ...JSON.parse(readFileSync(join(here, 'deploy.config.example.json'), 'utf8')),
  ...(existsSync(join(here, 'deploy.config.json'))
    ? JSON.parse(readFileSync(join(here, 'deploy.config.json'), 'utf8'))
    : {}),
};
const publicUrl = String(config.publicUrl).replace(/\/+$/, '');
const publicPath = new URL(publicUrl).pathname.replace(/\/+$/, '');
const apiBaseUrl = `${publicUrl}/api`;
const pinFile = join(here, '.known_host');
const [command = 'help', ...args] = process.argv.slice(2);
const remoteDir = '.mywechat-deploy';

function fail(message) {
  console.error(`\n✗ ${message}`);
  process.exit(1);
}

if (!/^https:\/\/[a-z0-9.-]+(:\d+)?\/[a-z0-9_-]+$/.test(publicUrl)) {
  fail(`publicUrl must look like https://host[:port]/path, got ${publicUrl}`);
}

function run(cmd, cmdArgs, options = {}) {
  console.log(`$ ${cmd} ${cmdArgs.join(' ')}`);
  const result = spawnSync(cmd, cmdArgs, { stdio: 'inherit', shell: process.platform === 'win32', ...options });
  if (result.status !== 0) fail(`${cmd} exited with ${result.status}`);
}

// ---------------------------------------------------------------- SSH helpers
function connect() {
  const auth = process.env.MYWECHAT_SSH_PASSWORD
    ? { password: process.env.MYWECHAT_SSH_PASSWORD }
    : config.identityFile
      ? { privateKey: readFileSync(config.identityFile.replace(/^~/, homedir())) }
      : fail('Set MYWECHAT_SSH_PASSWORD or identityFile in deploy/deploy.config.json');
  return new Promise((resolvePromise, reject) => {
    const conn = new Client();
    conn.on('ready', () => resolvePromise(conn)).on('error', reject).connect({
      host: config.host,
      port: config.port ?? 22,
      username: config.user,
      readyTimeout: 20000,
      keepaliveInterval: 15000,
      keepaliveCountMax: 4,
      ...auth,
      hostVerifier: (key) => {
        const fp = 'SHA256:' + createHash('sha256').update(key).digest('base64').replace(/=+$/, '');
        if (!existsSync(pinFile)) {
          writeFileSync(pinFile, fp + '\n');
          console.log(`[pinned server host key ${fp}]`);
          return true;
        }
        const pinned = readFileSync(pinFile, 'utf8').trim();
        if (pinned !== fp) console.error(`HOST KEY MISMATCH: pinned ${pinned}, server sent ${fp}`);
        return pinned === fp;
      },
    });
  });
}

function exec(conn, script, { quiet = false } = {}) {
  return new Promise((resolvePromise, reject) => {
    conn.exec(script, (err, stream) => {
      if (err) return reject(err);
      let out = '';
      stream.on('data', (d) => { out += d; if (!quiet) process.stdout.write(d); });
      stream.stderr.on('data', (d) => process.stderr.write(d));
      stream.on('close', (code) => resolvePromise({ code: code ?? 0, out }));
    });
  });
}

async function mustExec(conn, script) {
  const { code, out } = await exec(conn, script);
  if (code !== 0) fail(`remote command failed (exit ${code})`);
  return out;
}

function sftp(conn) {
  return new Promise((res, rej) => conn.sftp((err, s) => (err ? rej(err) : res(s))));
}

function put(sftpSession, local, remote) {
  return new Promise((res, rej) => {
    // Fewer parallel requests: large bursts have dropped the connection on
    // this network.
    sftpSession.fastPut(local, remote, { mode: 0o600, concurrency: 8, chunkSize: 32768 }, (err) =>
      err ? rej(err) : res(),
    );
  });
}

// Uploads the remote scripts, templates and SQL into a private directory.
async function uploadBundle(conn) {
  await mustExec(conn, `rm -rf ~/${remoteDir} && mkdir -m 700 -p ~/${remoteDir}/templates ~/${remoteDir}/sql/migrations`);
  const s = await sftp(conn);
  const home = (await exec(conn, 'printf %s "$HOME"', { quiet: true })).out;
  const files = [
    ...readdirSync(join(here, 'remote')).map((f) => [join(here, 'remote', f), f]),
    ...readdirSync(join(here, 'templates')).map((f) => [join(here, 'templates', f), `templates/${f}`]),
    [join(repo, 'infrastructure/postgres/init/001-schema.sql'), 'sql/001-schema.sql'],
    ...readdirSync(join(repo, 'infrastructure/postgres/migrations'))
      .filter((f) => f.endsWith('.sql'))
      .map((f) => [join(repo, 'infrastructure/postgres/migrations', f), `sql/migrations/${f}`]),
  ];
  const tmp = join(repo, '.cache', 'deploy-upload.tmp');
  mkdirSync(dirname(tmp), { recursive: true });
  for (const [local, rel] of files) {
    // Normalise line endings: these files are executed by bash/psql on Linux.
    writeFileSync(tmp, readFileSync(local, 'utf8').replace(/\r\n/g, '\n'));
    await put(s, tmp, `${home}/${remoteDir}/${rel}`);
  }
  rmSync(tmp, { force: true });
  s.end();
  return `${home}/${remoteDir}`;
}

// --------------------------------------------------------------- local build
function buildWeb() {
  const defines = [
    `--dart-define=API_BASE_URL=${apiBaseUrl}`,
    ...Object.entries(config.clientDefines ?? {}).map(([k, v]) => `--dart-define=${k}=${v}`),
  ];
  // CanvasKit is served from our own origin: www.gstatic.com is slow or
  // unreachable for some networks in mainland China.
  const flutterCmd = `flutter build web --release --no-wasm-dry-run --no-web-resources-cdn --base-href ${publicPath}/ ${defines.join(' ')}`;
  if (process.platform === 'win32') {
    run('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command',
      `". '${join(repo, 'tools/use-local-toolchain.ps1')}' | Out-Null; $ErrorActionPreference='Continue'; ${flutterCmd}; exit $LASTEXITCODE"`],
    { cwd: join(repo, 'apps/client') });
  } else {
    run('sh', ['-c', flutterCmd], { cwd: join(repo, 'apps/client') });
  }
}

function buildRelease(releaseId) {
  const stage = join(repo, '.cache', 'release', releaseId);
  rmSync(stage, { recursive: true, force: true });
  mkdirSync(join(stage, 'server', 'apps', 'server'), { recursive: true });

  if (!args.includes('--skip-server-build')) {
    run('npm', ['run', 'server:build'], { cwd: repo });
  }
  cpSync(join(repo, 'package.json'), join(stage, 'server', 'package.json'));
  cpSync(join(repo, 'package-lock.json'), join(stage, 'server', 'package-lock.json'));
  cpSync(join(repo, 'apps/server/package.json'), join(stage, 'server/apps/server/package.json'));
  cpSync(join(repo, 'apps/server/dist'), join(stage, 'server/apps/server/dist'), { recursive: true });
  // node_modules is not shipped: the server reuses the previous release's copy
  // when package-lock.json is unchanged, otherwise runs `npm ci` itself (so
  // native packages such as sharp match the server's platform).

  const webBuild = join(repo, 'apps/client/build/web');
  if (!args.includes('--skip-web')) buildWeb();
  const mainJs = readFileSync(join(webBuild, 'main.dart.js'), 'utf8');
  const indexHtml = readFileSync(join(webBuild, 'index.html'), 'utf8');
  if (!mainJs.includes(apiBaseUrl) || !indexHtml.includes(`<base href="${publicPath}/">`)) {
    fail(`build/web was not built for ${publicUrl} (remove --skip-web)`);
  }
  cpSync(webBuild, join(stage, 'web'), { recursive: true });
  cpSync(join(repo, 'infrastructure/postgres/migrations'), join(stage, 'sql/migrations'), { recursive: true });

  const tarball = join(repo, '.cache', 'release', `${releaseId}.tar.gz`);
  // bsdtar has hung on a busy Windows host (files held by a scanner); bound it
  // and retry once instead of waiting forever.
  for (let attempt = 1; ; attempt += 1) {
    console.log(`$ tar -czf ${tarball} (attempt ${attempt})`);
    const result = spawnSync('tar', ['-czf', tarball, '-C', stage, 'server', 'web', 'sql'], {
      stdio: 'inherit',
      timeout: 5 * 60 * 1000,
    });
    if (result.status === 0) break;
    rmSync(tarball, { force: true });
    if (attempt >= 2) fail(`tar failed (${result.error?.message ?? `exit ${result.status}`})`);
  }
  rmSync(stage, { recursive: true, force: true });
  return tarball;
}

// ------------------------------------------------------------------ commands
const commands = {
  async check(conn) {
    const script = `
set -u
echo "host: $(hostname)  $(. /etc/os-release; echo $PRETTY_NAME)"
free -m | awk 'NR==2{print "memory: "$7" MiB available of "$2" MiB"} NR==3{print "swap:   "$2" MiB"}'
df -h / | awk 'NR==2{print "disk:   "$4" free"}'
echo "node:   $(node -v 2>/dev/null || echo missing)"
echo "nginx:  $(nginx -v 2>&1 | cut -d/ -f2)"
echo "psql:   $(psql --version 2>/dev/null | awk '{print $3}')"
if ss -ltnH "sport = :${config.apiPort}" | grep -q .; then echo "api port ${config.apiPort}: IN USE"; else echo "api port ${config.apiPort}: free"; fi
if ss -ltnH "sport = :${config.nginxListenPort}" | grep -q nginx; then echo "nginx :${config.nginxListenPort}: listening"; else echo "nginx :${config.nginxListenPort}: $(ss -ltnpH "sport = :${config.nginxListenPort}" | head -1)"; fi
echo "nginx site: $(readlink -f ${config.nginxSite})  mywechat include: $(grep -c mywechat-include ${config.nginxSite} 2>/dev/null || echo 0)"
echo "mywechat user: $(id -u mywechat 2>/dev/null || echo none)"
echo "service: $(systemctl is-active mywechat-api 2>/dev/null)"
echo "current release: $(readlink /opt/mywechat/current 2>/dev/null || echo none)"
`;
    await mustExec(conn, script);
  },

  async setup(conn) {
    const dir = await uploadBundle(conn);
    await mustExec(conn, `sudo bash ${dir}/setup.sh '${publicUrl}' ${config.apiPort}`);
  },

  async site(conn) {
    const dir = await uploadBundle(conn);
    await mustExec(conn, `sudo bash ${dir}/site.sh '${publicUrl}' '${config.nginxSite}' ${config.nginxListenPort} ${config.apiPort}`);
  },

  async release(conn) {
    const releaseId = new Date().toISOString().replace(/[-:]/g, '').replace(/\..+/, '') + '-' + randomBytes(2).toString('hex');
    const tarball = buildRelease(releaseId);
    const dir = await uploadBundle(conn);
    console.log(`uploading ${tarball}`);
    const s = await sftp(conn);
    await put(s, tarball, `${dir}/release.tar.gz`);
    s.end();
    await mustExec(conn, `sudo bash ${dir}/release.sh ${dir}/release.tar.gz ${releaseId} ${config.apiPort}`);
    console.log(`\n✓ ${publicUrl}/  (release ${releaseId})`);
  },

  async status(conn) {
    await exec(conn, `systemctl status mywechat-api --no-pager -n 0; readlink /opt/mywechat/current; curl -fsS http://127.0.0.1:${config.apiPort}/api/health; echo; curl -ksS -o /dev/null -w "via nginx: %{http_code}\\n" --resolve ${new URL(publicUrl).hostname}:${config.nginxListenPort}:127.0.0.1 ${apiBaseUrl}/health || true`);
  },

  async logs(conn) {
    await exec(conn, 'sudo journalctl -u mywechat-api -n 100 --no-pager');
  },

  async rollback(conn) {
    await mustExec(conn, `
set -e
cur="$(readlink -f /opt/mywechat/current)"
prev="$(ls -1dt /opt/mywechat/releases/*/ | sed 's#/$##' | grep -vx "$cur" | head -1)"
[ -n "$prev" ] || { echo "no previous release" >&2; exit 1; }
sudo ln -sfn "$prev" /opt/mywechat/current.new && sudo mv -T /opt/mywechat/current.new /opt/mywechat/current
sudo systemctl restart mywechat-api
echo "rolled back to $(basename "$prev") (database migrations are not reverted)"`);
  },

  async swap(conn) {
    const size = args[0] ?? '2G';
    if (!/^\d+[MG]$/.test(size)) fail('usage: node deploy.mjs swap 2G');
    const dir = await uploadBundle(conn);
    await mustExec(conn, `sudo bash ${dir}/swap.sh ${size}`);
  },
};

if (command === 'build') {
  console.log(`\n✓ ${buildRelease('local-' + Date.now().toString(36))}`);
  process.exit(0);
}
if (!commands[command]) {
  console.log(readFileSync(fileURLToPath(import.meta.url), 'utf8').split('\n').slice(0, 15).join('\n'));
  process.exit(command === 'help' ? 0 : 1);
}
const conn = await connect().catch((e) => fail(`SSH: ${e.message}`));
// A dropped connection otherwise leaves pending SFTP/exec promises unsettled
// and the process exits silently with a half-finished deployment.
let finished = false;
conn.on('error', (e) => fail(`SSH connection error: ${e.message}`));
conn.on('close', () => {
  if (!finished) fail('SSH connection closed unexpectedly; nothing was switched unless the log says "is live"');
});
try {
  await commands[command](conn);
} finally {
  finished = true;
  conn.end();
}
