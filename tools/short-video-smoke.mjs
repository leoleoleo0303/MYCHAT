// Smoke test for the short-video API against a running server.
//   node tools/short-video-smoke.mjs <api-base> <video.mp4>
// Registers two throwaway users, uploads a clip, and walks every endpoint:
// feed, search, playback token, ranged media, like, save, follow, comments,
// watch milestones, recommendation order, and the saved/following feeds.
import { randomBytes, randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { basename } from 'node:path';

const [base = 'http://localhost:3000/api', videoPath] = process.argv.slice(2);
if (!videoPath) {
  console.error('usage: node tools/short-video-smoke.mjs <api-base> <video.mp4>');
  process.exit(2);
}
const run = Date.now().toString(36);
let failures = 0;

function check(label, ok, detail = '') {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${label}${detail ? `  (${detail})` : ''}`);
  if (!ok) failures += 1;
}

async function call(token, method, path, body) {
  const response = await fetch(`${base}${path}`, {
    method,
    headers: {
      ...(token ? { authorization: `Bearer ${token}` } : {}),
      ...(body && !(body instanceof FormData) ? { 'content-type': 'application/json' } : {}),
    },
    body: body instanceof FormData ? body : body ? JSON.stringify(body) : undefined,
  });
  const text = await response.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch { json = text; }
  return { status: response.status, json, headers: response.headers };
}

async function register(prefix) {
  const username = `${prefix}_${run}`;
  const result = await call(null, 'POST', '/auth/register', {
    username,
    displayName: `短视频测试 ${prefix}`,
    password: 'correct-horse-battery-staple',
    deviceName: 'smoke',
    platform: 'DESKTOP',
    encryptionPublicKey: randomBytes(32).toString('base64'),
    signingPublicKey: randomBytes(32).toString('base64'),
  });
  if (result.status !== 201) throw new Error(`register ${prefix}: ${result.status} ${JSON.stringify(result.json)}`);
  return { token: result.json.accessToken, id: result.json.user.id, username };
}

const bytes = await readFile(videoPath);
const author = await register('sva');
const viewer = await register('svb');
const tag = `smoke${run}`;

async function upload(caption, tags, data = bytes, name = basename(videoPath)) {
  const form = new FormData();
  const id = randomUUID();
  form.set('id', id);
  form.set('caption', caption);
  form.set('tags', tags);
  form.set('video', new Blob([data], { type: 'video/mp4' }), name);
  return { id, ...(await call(author.token, 'POST', '/short-videos', form)) };
}

const first = await upload(`冒烟测试 ${run}`, `#${tag}, 猫咪 风景`);
check('upload MP4', first.status === 201 && first.json?.id === first.id, `status ${first.status}`);
const second = await upload(`第二条 ${run}`, `other${run}`);
check('upload second clip', second.status === 201, `status ${second.status}`);

const junk = await upload('坏文件', 'x', Buffer.from('not a video at all'), 'junk.mp4');
check('reject non-MP4 bytes', junk.status === 400, `status ${junk.status}`);
const unauth = await call(null, 'GET', '/short-videos');
check('feed requires login', unauth.status === 401, `status ${unauth.status}`);

const search = await call(viewer.token, 'GET', `/short-videos?q=${encodeURIComponent(tag)}`);
const hit = search.json?.items?.find((item) => item.id === first.id);
check('search by tag finds the clip', search.status === 200 && !!hit, `items ${search.json?.items?.length}`);
check('tags normalised (no #, lower-case)', !!hit && hit.tags.includes(tag) && hit.tags.includes('猫咪'));
check('duration parsed from mp4', !!hit && hit.durationMs > 0 && hit.durationMs <= 180000, `${hit?.durationMs} ms`);

const playback = await call(viewer.token, 'GET', `/short-videos/${first.id}/playback`);
check('playback token issued', playback.status === 200 && typeof playback.json?.token === 'string');
const mediaUrl = `${base}/short-videos/${first.id}/media?token=${encodeURIComponent(playback.json.token)}`;
const ranged = await fetch(mediaUrl, { headers: { range: 'bytes=0-1023' } });
const head = Buffer.from(await ranged.arrayBuffer());
check('ranged media returns 206 + first KiB', ranged.status === 206 && head.length === 1024 && head.equals(bytes.subarray(0, 1024)),
  `${ranged.status} ${ranged.headers.get('content-range')}`);
const full = await fetch(mediaUrl);
const body = Buffer.from(await full.arrayBuffer());
check('full media matches upload byte-for-byte', full.status === 200 && body.equals(bytes), `${body.length}/${bytes.length}`);
const badToken = await fetch(`${base}/short-videos/${first.id}/media?token=invalid`);
check('media rejects a bad token', badToken.status === 401, `status ${badToken.status}`);
const otherVideo = await fetch(`${base}/short-videos/${second.id}/media?token=${encodeURIComponent(playback.json.token)}`);
check('token is bound to one video', otherVideo.status === 401, `status ${otherVideo.status}`);

check('like', (await call(viewer.token, 'PUT', `/short-videos/${first.id}/like`, { enabled: true })).status === 204);
check('save', (await call(viewer.token, 'PUT', `/short-videos/${first.id}/save`, { enabled: true })).status === 204);
check('follow author', (await call(viewer.token, 'PUT', `/short-videos/authors/${author.id}/follow`, { enabled: true })).status === 204);
const selfFollow = await call(author.token, 'PUT', `/short-videos/authors/${author.id}/follow`, { enabled: true });
check('cannot follow yourself', selfFollow.status === 400, `status ${selfFollow.status}`);
const comment = await call(viewer.token, 'POST', `/short-videos/${first.id}/comments`, { body: '拍得真好 👍' });
check('comment', comment.status === 201 && comment.json?.body === '拍得真好 👍', `status ${comment.status}`);
const comments = await call(author.token, 'GET', `/short-videos/${first.id}/comments`);
check('comments list', comments.status === 200 && comments.json?.items?.some((c) => c.id === comment.json?.id));
check('watch milestone 1', (await call(viewer.token, 'PUT', `/short-videos/${first.id}/watch`, { milestone: 1 })).status === 204);
check('watch milestone 2', (await call(viewer.token, 'PUT', `/short-videos/${first.id}/watch`, { milestone: 2 })).status === 204);
const badMilestone = await call(viewer.token, 'PUT', `/short-videos/${first.id}/watch`, { milestone: 7 });
check('reject unknown milestone', badMilestone.status === 400, `status ${badMilestone.status}`);

const after = await call(viewer.token, 'GET', `/short-videos?q=${encodeURIComponent(tag)}`);
const state = after.json?.items?.find((item) => item.id === first.id);
check('feed reflects like/save/follow/comment',
  !!state && state.liked && state.saved && state.following && state.likeCount === 1 && state.commentCount === 1,
  JSON.stringify(state && { liked: state.liked, saved: state.saved, following: state.following, likes: state.likeCount, comments: state.commentCount }));

const saved = await call(viewer.token, 'GET', '/short-videos?mode=saved');
check('saved feed', saved.status === 200 && saved.json.items.some((i) => i.id === first.id) && !saved.json.items.some((i) => i.id === second.id));
const following = await call(viewer.token, 'GET', '/short-videos?mode=following');
check('following feed', following.status === 200 && following.json.items.some((i) => i.id === second.id));

// A third clip sharing the watched tag must rank above an unrelated newer one.
const related = await upload(`相关推荐 ${run}`, `${tag}`);
const unrelated = await upload(`无关推荐 ${run}`, `zzz${run}`);
const recommended = await call(viewer.token, 'GET', '/short-videos?mode=recommended');
const ids = recommended.json?.items?.map((i) => i.id) ?? [];
const relatedRank = ids.indexOf(related.id);
const unrelatedRank = ids.indexOf(unrelated.id);
check('recommendation prefers watched interests', relatedRank >= 0 && (unrelatedRank < 0 || relatedRank < unrelatedRank),
  `related #${relatedRank}, unrelated #${unrelatedRank}`);

const unlike = await call(viewer.token, 'PUT', `/short-videos/${first.id}/like`, { enabled: false });
check('unlike', unlike.status === 204);

console.log(failures === 0 ? '\nALL SHORT-VIDEO CHECKS PASSED' : `\n${failures} CHECK(S) FAILED`);
process.exit(failures === 0 ? 0 : 1);
