import { now, query, randomHex } from './runtime.mjs';

const registryIssuesApi = 'https://api.github.com/repos/superwfox/EastStar-Registry/issues';

async function registryIssueRequest(env, deadline, path, method, payload) {
  const body = payload === undefined ? undefined : JSON.stringify(payload);
  const response = await fetch(`${registryIssuesApi}${path}`, {
    method, body, redirect: 'manual', signal: AbortSignal.any([deadline, AbortSignal.timeout(4000)]),
    headers: {
      'Accept': 'application/vnd.github+json',
      'Authorization': `Bearer ${env.EASTSTAR_REGISTRY_ISSUES_TOKEN}`,
      'Content-Type': 'application/json',
      'User-Agent': 'EastStar-Registry-Notifications',
      'X-GitHub-Api-Version': '2026-03-10'
    }
  });
  if (!response.ok) {
    await response.body?.cancel();
    console.error(`Registry issue API ${method} returned ${response.status}`);
    throw new Error('GitHub Issues request failed');
  }
  return response.json();
}

async function findRegistryIssue(request, createdAt, title, body) {
  const since = new Date((createdAt - 1) * 1000).toISOString();
  // Look in the issue list on retries so an accepted POST with a lost response can be recovered.
  for (let page = 1; ; page++) {
    const params = new URLSearchParams({ state: 'all', since, per_page: '100', page: String(page) });
    const issues = await request(`?${params}`, 'GET');
    const existing = issues.find((issue) => !issue.pull_request && issue.title === title && issue.body === body);
    if (existing || issues.length < 100) return existing;
  }
}

async function deliverRegistryIssue(env, id) {
  const timestamp = now();
  const lease = randomHex(16);
  const job = await query(env.DB, `UPDATE registry_issue_notifications SET
    lease_token = ?, lease_until = ?, attempts = attempts + 1
    WHERE application_id = (
      SELECT notice.application_id FROM registry_issue_notifications AS notice
      LEFT JOIN server_applications AS app ON app.id = notice.application_id
      WHERE notice.delivered_status IS NOT COALESCE(app.status, 'withdrawn') AND notice.retry_at <= ? AND notice.lease_until <= ?
      AND (? IS NULL OR notice.application_id = ?)
      ORDER BY notice.retry_at, notice.created_at, notice.application_id LIMIT 1
    ) RETURNING application_id, issue_number, attempts, created_at`, lease, timestamp + 45, timestamp, timestamp, id, id).first();
  if (!job) return;

  const applicationId = job.application_id;
  let status;
  let retryAt = 0;
  try {
    const deadline = AbortSignal.timeout(18000);
    const request = (path, method, payload) => registryIssueRequest(env, deadline, path, method, payload);
    let issueNumber = job.issue_number;
    if (!issueNumber) {
      const title = `新开服申请 ${applicationId}`;
      const reviewUrl = new URL('/#host', env.EASTSTAR_SITE_ORIGIN);
      const body = `申请编号：${applicationId}\n\n[在官网登录并查看审核队列](${reviewUrl.href})`;
      const existing = job.attempts > 1 ? await findRegistryIssue(request, job.created_at, title, body) : null;
      const application = existing ? null : await query(env.DB, 'SELECT status FROM server_applications WHERE id = ?', applicationId).first();
      const issue = existing ?? (application && application.status !== 'withdrawn'
        ? await request('', 'POST', { title, body, assignees: ['superwfox'] })
        : null);
      if (issue) {
        issueNumber = issue.number;
        if (!Number.isSafeInteger(issueNumber) || issueNumber <= 0) throw new Error('Invalid GitHub issue number');
        await query(env.DB, `UPDATE registry_issue_notifications SET issue_number = ?
          WHERE application_id = ? AND lease_token = ?`, issueNumber, applicationId, lease).run();
      }
    }
    const current = await query(env.DB, 'SELECT status FROM server_applications WHERE id = ?', applicationId).first();
    status = current?.status ?? 'withdrawn';
    if (job.issue_number && status === 'pending') await request(`/${issueNumber}`, 'PATCH', { state: 'open' });
    if (issueNumber && status !== 'pending') await request(`/${issueNumber}`, 'PATCH', { state: 'closed' });
  } catch {
    status = null;
    retryAt = now() + 30 * 2 ** Math.min(job.attempts - 1, 4);
    console.error('Registry issue delivery failed');
  }
  if (status === 'withdrawn') {
    await query(env.DB, 'DELETE FROM registry_issue_notifications WHERE application_id = ? AND lease_token = ?', applicationId, lease).run();
    return;
  }
  const finished = await query(env.DB, `UPDATE registry_issue_notifications SET
    delivered_status = COALESCE(?, delivered_status), retry_at = ?, lease_token = NULL, lease_until = 0
    WHERE application_id = ? AND lease_token = ?
    RETURNING delivered_status IS NOT COALESCE((
      SELECT status FROM server_applications WHERE id = ?
    ), 'withdrawn') AS needs_sync`, status ?? null, retryAt, applicationId, lease, applicationId).first();
  // Review can finish while the creation task holds the lease.
  if (status === 'pending' && finished?.needs_sync) await deliverRegistryIssue(env, applicationId);
}

export function scheduleRegistryIssue(env, ctx, id = null) {
  if (!ctx?.waitUntil || !env.EASTSTAR_REGISTRY_ISSUES_TOKEN) return;
  ctx.waitUntil(deliverRegistryIssue(env, id).catch(() => console.error('Registry issue queue failed')));
}
