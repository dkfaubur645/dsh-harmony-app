/**
 * 独立扩展 dsh-mobile-devtools 的客户端与纯逻辑（1.2.0，对齐安卓 1.1.13–1.1.19 的 data/DevtoolsApi.kt +
 * WorkspacePicker.kt 里的小工具）。
 *
 * 与消息通道同口径：App 不直连扩展，经移动端插件现成的加密转发接口
 *   POST /api/mobile/v1/extension/data  { service: 'dsh-mobile-devtools', method, path, body: <JSON 文本> }
 *   → { ok, status, headers, body: <扩展回的 JSON 文本> }
 * GET 的查询参数直接拼进 path（值 URL 编码），body / contentType 不带；非 GET 的 body 是 JSON 文本。
 * 业务错误形状 { ok:false, error:{ code, message, …附加数据 } }，附加数据放进 ApiError.details
 * （克隆的 path / publicKey / settingsUrl）。通道错误（扩展没装 = service-unknown）在外层，ApiClient 直接抛。
 *
 * 用到它的页面：数据库、代码搜索、服务器浏览器开发面板、项目信息、依赖、项目记忆、子代理任务、远端构建、
 * Gitee、SSH 密钥；快照与 Git 拉取在移动插件没有补丁接口（404）时也回落到这里（安卓 1.1.19）。
 */
import { ApiClient } from './ApiClient';
import { ApiError, GitRepoInfo, SnapshotConfig, SnapshotDiff, SnapshotDiffFile, SnapshotItem,
  SnapshotList, SnapshotRestoreResult, GitPullResult, WorkspaceItem } from './Models';
import { jBool, jNum, jObj, jObjs, jStr, jStrs, parseObj } from './Companion';
import { T, TF } from './I18n';

export const DT_SERVICE: string = 'dsh-mobile-devtools';
export const DT_PREFIX: string = '/api/dsh-mobile-devtools';
export const DEVTOOLS_NAME: string = 'dsh-mobile-devtools';
/** 0.3.3 起有 SSH 密钥与仓库克隆；不要再推荐缺少这些路由的旧包（与安卓 Onboarding.DEVTOOLS_VERSION 同步）。 */
export const DEVTOOLS_VERSION: string = '0.3.3';

/** 安装命令：tgz 先放进持久目录 ~/.dsh/packages/，再装进 profile（同安卓 Onboarding.devtoolsInstall）。 */
export function devtoolsInstall(profile: string): string {
  const p: string = profile ? profile : 'web';
  return `mkdir -p ~/.dsh/packages  # dsh-mobile-devtools-${DEVTOOLS_VERSION}.tgz\n` +
    `dsh plugin --profile ${p} add ~/.dsh/packages/dsh-mobile-devtools-${DEVTOOLS_VERSION}.tgz`;
}

/** 宿主没装 devtools 扩展（或装了没重启 DSH）：界面降级提示，不当网络错误重试。 */
export function isDevtoolsMissing(e: Object | null | undefined): boolean {
  return e instanceof ApiError && (e as ApiError).code === 'service-unknown';
}

/** URL 编码（空格编码成 %20，与安卓 URLEncoder + replace 同口径）。 */
export function devEnc(s: string): string {
  return encodeURIComponent(s);
}

/** 拼 GET 路径：path?k=v&…（空值跳过）。 */
export function devtoolsQuery(path: string, pairs: Array<[string, string]>): string {
  const q: string[] = [];
  for (const p of pairs) {
    const v: string = p[1] ? p[1].trim() : '';
    if (v) {
      q.push(p[0] + '=' + devEnc(v));
    }
  }
  return q.length === 0 ? path : path + '?' + q.join('&');
}

/** 完整扩展路径：已带 / 开头的原样，否则加 DT_PREFIX。 */
export function devtoolsFullPath(path: string): string {
  return path.startsWith('/') ? path : DT_PREFIX + '/' + path;
}

/**
 * 解外层 { ok, status, body } 与扩展回的 { ok:false, error:{ code, message } }（纯函数，便于单测）。
 * status ≥ 400、内层 ok:false 或不是 JSON 都算失败；404 无 code 记 not-found，status 0 记 upstream-unreachable。
 */
export function devtoolsUnwrap(outer: Record<string, Object>, path: string): Record<string, Object> {
  if (outer['ok'] === false && outer['status'] === undefined) {
    const code0: string = jStr(outer, 'code');
    throw new ApiError(jNum(outer, 'httpStatus', 0), code0, jStr(outer, 'message') || code0);
  }
  const status: number = jNum(outer, 'status', 200);
  const text: string = jStr(outer, 'body').trim();
  const inner: Record<string, Object> | null = parseObj(text);
  if (status >= 400 || status === 0 || inner === null || inner['ok'] === false) {
    const eo: Record<string, Object> | null = jObj(inner, 'error');
    let code: string = jStr(eo, 'code') || jStr(inner, 'code');
    if (!code) {
      code = status === 404 ? 'not-found' : (status === 0 ? 'upstream-unreachable' : '');
    }
    let msg: string = jStr(eo, 'message') || jStr(inner, 'message');
    if (!msg) {
      msg = inner === null && text ? text.substring(0, 160) : TF('request_failed_http', status);
    }
    throw new ApiError(status, code, msg, eo);
  }
  return inner;
}

export class DevtoolsApi {
  private api: ApiClient;

  constructor(api: ApiClient) {
    this.api = api;
  }

  /** 发一条请求，返回扩展回的 JSON 对象；失败抛 ApiError。 */
  async call(method: string, path: string, body: Record<string, Object> | null): Promise<Record<string, Object>> {
    const full: string = devtoolsFullPath(path);
    const isGet: boolean = method === 'GET';
    const payload: string | null = isGet ? null : JSON.stringify(body !== null ? body : {});
    const outer: Record<string, Object> = await this.api.extensionData(DT_SERVICE, method, full, payload,
      isGet ? null : 'application/json');
    return devtoolsUnwrap(outer, path);
  }

  /** 带 workspaceId 的 GET。 */
  async getWs(path: string, workspaceId: string, extra: Array<[string, string]>): Promise<Record<string, Object>> {
    const pairs: Array<[string, string]> = [['workspaceId', workspaceId]];
    for (const p of extra) {
      pairs.push(p);
    }
    return await this.call('GET', devtoolsQuery(path, pairs), null);
  }

  /** 带 workspaceId 的 POST（body 里自动带 workspaceId）。 */
  async postWs(path: string, workspaceId: string, body: Record<string, Object>): Promise<Record<string, Object>> {
    if (workspaceId) {
      body['workspaceId'] = workspaceId;
    }
    return await this.call('POST', path, body);
  }

  /* ── 数据库 ── */

  async dbConnections(): Promise<Record<string, Object>> {
    return await this.call('GET', 'db/connections', null);
  }

  /** 新增连接：密码不经手机，只传 credentialRef（宿主凭据库里的引用名）。 */
  async dbConnectionCreate(spec: DbConnSpec): Promise<Record<string, Object>> {
    const b: Record<string, Object> = { 'name': spec.name, 'type': spec.type };
    if (spec.type === 'sqlite') {
      b['path'] = spec.path.trim();
    } else {
      b['host'] = spec.host.trim();
      if (spec.port > 0) {
        b['port'] = spec.port;
      }
      if (spec.database.trim()) {
        b['database'] = spec.database.trim();
      }
      if (spec.user.trim()) {
        b['user'] = spec.user.trim();
      }
      if (spec.credentialRef.trim()) {
        b['credentialRef'] = spec.credentialRef.trim();
      }
    }
    return await this.call('POST', 'db/connections', b);
  }

  async dbConnectionDelete(id: string): Promise<Record<string, Object>> {
    return await this.call('POST', 'db/connections/delete', { 'id': id });
  }

  async dbTables(connectionId: string): Promise<Record<string, Object>> {
    return await this.call('POST', 'db/tables', { 'connectionId': connectionId });
  }

  async dbSchema(connectionId: string, table: string): Promise<Record<string, Object>> {
    return await this.call('POST', 'db/schema', { 'connectionId': connectionId, 'table': table });
  }

  async dbQuery(connectionId: string, sql: string, limit: number): Promise<Record<string, Object>> {
    return await this.call('POST', 'db/query', { 'connectionId': connectionId, 'sql': sql, 'limit': limit });
  }

  async dbExport(connectionId: string, sql: string, limit: number): Promise<Record<string, Object>> {
    return await this.call('POST', 'db/export', { 'connectionId': connectionId, 'sql': sql, 'limit': limit });
  }

  /* ── 代码搜索 ── */

  async search(workspaceId: string, q: string, type: string, dir: string, limit: number): Promise<Record<string, Object>> {
    return await this.call('GET', devtoolsQuery('search', [['workspaceId', workspaceId], ['q', q], ['type', type],
      ['dir', dir], ['limit', String(limit)]]), null);
  }

  /* ── 服务器浏览器开发面板 ── */

  async browserEval(expression: string): Promise<Record<string, Object>> {
    return await this.call('POST', 'browser/eval', { 'expression': expression });
  }

  async browserConsole(): Promise<Record<string, Object>> {
    return await this.call('GET', 'browser/console', null);
  }

  async browserNetwork(): Promise<Record<string, Object>> {
    return await this.call('GET', 'browser/network', null);
  }

  async browserCookies(): Promise<Record<string, Object>> {
    return await this.call('GET', 'browser/cookies', null);
  }

  async browserCookieDelete(name: string, domain: string, path: string): Promise<Record<string, Object>> {
    return await this.call('POST', 'browser/cookies/delete', { 'name': name, 'domain': domain, 'path': path });
  }

  /* ── Gitee / GitHub 克隆 + SSH 密钥（扩展 0.3.3） ── */

  async giteeClone(owner: string, repo: string): Promise<Record<string, Object>> {
    return await this.call('POST', 'gitee/clone', { 'owner': owner, 'repo': repo });
  }

  async githubClone(owner: string, repo: string): Promise<Record<string, Object>> {
    return await this.call('POST', 'github/clone', { 'owner': owner, 'repo': repo });
  }

  async sshStatus(): Promise<Record<string, Object>> {
    return await this.call('GET', 'ssh/status', null);
  }

  async sshGenerate(platform: string): Promise<Record<string, Object>> {
    return await this.call('POST', 'ssh/generate', { 'platform': platform });
  }

  async sshTest(platform: string): Promise<Record<string, Object>> {
    return await this.call('POST', 'ssh/test', { 'platform': platform });
  }

  /* ── 快照 / Git 拉取回落（移动插件没有补丁接口时） ── */

  async snapshotList(ws: string): Promise<SnapshotList> {
    const j: Record<string, Object> = await this.call('GET', devtoolsQuery('snapshots/list', [['workspaceId', ws]]), null);
    const list: SnapshotList = { snapshots: jObjs(j, 'snapshots').map((o: Record<string, Object>) => snapOf(o)),
      config: snapConfigOf(jObj(j, 'config')) };
    return list;
  }

  async snapshotCreate(ws: string, label: string): Promise<SnapshotItem> {
    const b: Record<string, Object> = { 'workspaceId': ws };
    if (label.trim()) {
      b['label'] = label.trim();
    }
    const j: Record<string, Object> = await this.call('POST', 'snapshots/create', b);
    return snapOf(jObj(j, 'snapshot'));
  }

  async snapshotDiff(ws: string, id: string, path: string): Promise<SnapshotDiff> {
    const j: Record<string, Object> = await this.call('GET',
      devtoolsQuery('snapshots/diff', [['workspaceId', ws], ['id', id], ['path', path]]), null);
    const files: SnapshotDiffFile[] = jObjs(j, 'files').map((o: Record<string, Object>) => {
      const f: SnapshotDiffFile = { path: jStr(o, 'path'), status: jStr(o, 'status'),
        additions: jNum(o, 'additions', 0), deletions: jNum(o, 'deletions', 0) };
      return f;
    });
    const d: SnapshotDiff = { files: files, path: jStr(j, 'path'), diff: jStr(j, 'diff'), truncated: jBool(j, 'truncated') };
    return d;
  }

  async snapshotRestore(ws: string, id: string): Promise<SnapshotRestoreResult> {
    const j: Record<string, Object> = await this.call('POST', 'snapshots/restore', { 'workspaceId': ws, 'id': id });
    const r: SnapshotRestoreResult = { restored: snapOf(jObj(j, 'restored')), preRestore: snapOf(jObj(j, 'preRestore')) };
    return r;
  }

  async snapshotConfig(ws: string, autoSnapshot: boolean | null, retention: number | null): Promise<SnapshotConfig> {
    const b: Record<string, Object> = { 'workspaceId': ws };
    if (autoSnapshot !== null) {
      b['autoSnapshot'] = autoSnapshot;
    }
    if (retention !== null) {
      b['retention'] = retention;
    }
    const j: Record<string, Object> = await this.call('POST', 'snapshots/config', b);
    return snapConfigOf(jObj(j, 'config'));
  }

  async gitPull(ws: string, repo: string): Promise<GitPullResult> {
    const b: Record<string, Object> = { 'workspaceId': ws };
    if (repo) {
      b['repo'] = repo;
    }
    const j: Record<string, Object> = await this.call('POST', 'git/pull', b);
    const r: GitPullResult = { branch: jStr(j, 'branch'), before: jStr(j, 'before'), after: jStr(j, 'after'),
      changedFiles: jNum(j, 'changedFiles', 0) };
    return r;
  }
}

export interface DbConnSpec {
  name: string;
  type: string;
  path: string;
  host: string;
  port: number;
  database: string;
  user: string;
  credentialRef: string;
}

function snapOf(o: Record<string, Object> | null): SnapshotItem {
  const s: SnapshotItem = {
    id: jStr(o, 'id'),
    createdAt: jStr(o, 'createdAt'),
    label: jStr(o, 'label'),
    auto: jBool(o, 'auto'),
    fileCount: jNum(o, 'fileCount', 0)
  };
  return s;
}

function snapConfigOf(o: Record<string, Object> | null): SnapshotConfig {
  const c: SnapshotConfig = {
    autoSnapshot: o === null || o['autoSnapshot'] !== false,
    retention: jNum(o, 'retention', 20)
  };
  return c;
}

/**
 * 移动插件没有快照 / 拉取接口（404 且不是业务码）：应改走 devtools（安卓 1.1.19 降级链）。
 * NOT_FOUND（快照已被清理）/ NOT_A_REPO 是业务错误，不回落。
 */
export function shouldFallbackToDevtools(e: Object | null | undefined): boolean {
  if (!(e instanceof ApiError)) {
    return false;
  }
  const a: ApiError = e as ApiError;
  return a.httpStatus === 404 && a.code !== 'NOT_FOUND' && a.code !== 'NOT_A_REPO' && a.code !== 'service-unknown';
}

/** 本进程内记住：移动插件没有快照接口，直接走 devtools（安卓 1.1.19 降级链）。 */
let snapViaDevtools: boolean = false;

/** 单测用：清掉「已改走 devtools」的记忆。 */
export function resetSnapshotRoute(): void {
  snapViaDevtools = false;
}

/** 当前是否已记住改走 devtools。 */
export function snapshotRouteIsDevtools(): boolean {
  return snapViaDevtools;
}

/**
 * 快照调用降级链（对齐安卓 1.1.19）：先走移动插件 /snapshots/*；回 404（没打快照补丁）就改走
 * dsh-mobile-devtools 并记住。已记住走 devtools 但 devtools 回 service-unknown（换了宿主 / 扩展被卸）时，
 * 清掉记忆再试一次移动插件，避免换宿主后一直卡在降级路线。
 */
export async function snapshotCallVia<R>(c: ApiClient, viaPlugin: (c: ApiClient) => Promise<R>,
  viaDev: (dv: DevtoolsApi) => Promise<R>): Promise<R> {
  const remembered: boolean = snapViaDevtools;
  if (!remembered) {
    try {
      return await viaPlugin(c);
    } catch (e) {
      if (!shouldFallbackToDevtools(e as Object)) {
        throw e as Error;
      }
      snapViaDevtools = true;
    }
  }
  try {
    return await viaDev(new DevtoolsApi(c));
  } catch (e2) {
    if (remembered && isDevtoolsMissing(e2 as Object)) {
      snapViaDevtools = false;
      return await viaPlugin(c);
    }
    throw e2 as Error;
  }
}

/** 快照接口单独 401 而工作区接口正常：宿主快照补丁 / 权限被升级覆盖，不是设备失效（安卓 1.1.16）。 */
export function isSnapshotOnly401(e: Object | null | undefined, workspacesOk: boolean): boolean {
  return workspacesOk && e instanceof ApiError && (e as ApiError).httpStatus === 401;
}

/* ── 宽松取值 ── */

/** 宽松取清单：依次认几个常见键名，都没有回空。 */
export function devList(o: Record<string, Object> | null | undefined, keys: string[]): Record<string, Object>[] {
  for (const k of keys) {
    const v: Record<string, Object>[] = jObjs(o, k);
    if (v.length > 0) {
      return v;
    }
  }
  return [];
}

/** 任意 JSON 值转单行显示文本；null/undefined 回空串。 */
export function devCellText(v: Object | null | undefined): string {
  if (v === null || v === undefined) {
    return '';
  }
  let s: string = '';
  if (typeof v === 'string') {
    s = v as string;
  } else if (typeof v === 'number' || typeof v === 'boolean') {
    s = String(v);
  } else {
    try {
      s = JSON.stringify(v);
    } catch (e) {
      s = String(v);
    }
  }
  return s.split('\n').join(' ').split('\r').join(' ');
}

/** 宽松取时间：数字毫秒、数字秒或 ISO 字符串都认，认不出回 0。 */
export function devTimeMs(o: Record<string, Object> | null | undefined, key: string): number {
  if (!o) {
    return 0;
  }
  const v: Object | undefined = o[key];
  if (typeof v === 'number') {
    const n: number = v as number;
    if (n <= 0) {
      return 0;
    }
    return n < 100000000000 ? n * 1000 : n;
  }
  if (typeof v === 'string' && (v as string)) {
    const t: number = Date.parse(v as string);
    return isNaN(t) ? 0 : t;
  }
  return 0;
}

/** 耗时文案：45秒 / 3分12秒 / 1时5分。 */
export function formatDurationMs(ms: number): string {
  if (ms < 0) {
    return '';
  }
  const s: number = Math.floor(ms / 1000);
  if (s < 60) {
    return TF('dur_s', s);
  }
  if (s < 3600) {
    return TF('dur_ms', Math.floor(s / 60), s % 60);
  }
  return TF('dur_hm', Math.floor(s / 3600), Math.floor((s % 3600) / 60));
}

const ST_RUNNING: string[] = ['running', 'in-progress', 'in_progress', 'building', 'working'];
const ST_QUEUED: string[] = ['queued', 'pending', 'waiting', 'created'];
const ST_DONE: string[] = ['success', 'succeeded', 'done', 'completed', 'complete', 'finished', 'ok', 'passed'];
const ST_FAILED: string[] = ['failed', 'failure', 'error', 'errored'];
const ST_STOPPED: string[] = ['cancelled', 'canceled', 'stopped', 'aborted', 'interrupted'];

export interface DevStatusView {
  label: string;
  /** ok / bad / neutral（StatusChip 的 tone）。 */
  tone: string;
}

/** 任务 / 构建状态：常见英文状态翻成双语文案并给色调，认不出的原样显示。 */
export function devStatusView(status: string): DevStatusView {
  const s: string = status.trim().toLowerCase();
  let v: DevStatusView = { label: status, tone: 'neutral' };
  if (ST_RUNNING.indexOf(s) >= 0) {
    v = { label: T('dev_st_running'), tone: 'neutral' };
  } else if (ST_QUEUED.indexOf(s) >= 0) {
    v = { label: T('dev_st_queued'), tone: 'neutral' };
  } else if (ST_DONE.indexOf(s) >= 0) {
    v = { label: T('dev_st_done'), tone: 'ok' };
  } else if (ST_FAILED.indexOf(s) >= 0) {
    v = { label: T('dev_st_failed'), tone: 'bad' };
  } else if (ST_STOPPED.indexOf(s) >= 0) {
    v = { label: T('dev_st_stopped'), tone: 'bad' };
  } else if (s === '') {
    v = { label: T('dev_st_unknown'), tone: 'neutral' };
  }
  return v;
}

/** 是否终态（轮询停止条件）。 */
export function devIsTerminal(status: string): boolean {
  const s: string = status.trim().toLowerCase();
  return ST_DONE.indexOf(s) >= 0 || ST_FAILED.indexOf(s) >= 0 || ST_STOPPED.indexOf(s) >= 0;
}

/* ── 数据库 ── */

export function connectionDetail(c: Record<string, Object>): string {
  const path: string = jStr(c, 'path');
  if (path.trim()) {
    return path;
  }
  const host: string = jStr(c, 'host');
  const port: number = jNum(c, 'port', 0);
  const addr: string = [host, port > 0 ? String(port) : ''].filter((x: string) => x.length > 0).join(':');
  const user: string = jStr(c, 'user');
  const parts: string[] = [addr, jStr(c, 'database'), user ? '@' + user : ''].filter((x: string) => x.length > 0);
  return parts.length > 0 ? parts.join(' · ') : jStr(c, 'credentialRef');
}

/** 导出文件名：连接名去掉非安全字符 + -query.csv。 */
export function csvFileName(connName: string): string {
  const dashed: string = connName.trim().replace(new RegExp('[^A-Za-z0-9._-]+', 'g'), '-');
  const base: string = dashed.replace(new RegExp('^[-.]+|[-.]+$', 'g'), '');
  return (base ? base : 'query') + '-query.csv';
}

/** 结果表一行的界面形态：单元格全是字符串（ForEach 条目不带 null），nulls 标出哪些格原值是 NULL。 */
export class DbRow {
  key: string = '';
  cells: string[] = [];
  nulls: boolean[] = [];
}

/** 把 resultRows 的结果转成界面行（null → 'NULL' + 标记），key 带行号与内容。 */
export function toDbRows(rows: Array<Array<string | null>>): DbRow[] {
  const out: DbRow[] = [];
  for (let i = 0; i < rows.length; i++) {
    const r: DbRow = new DbRow();
    const parts: string[] = [];
    for (const c of rows[i]) {
      const isNull: boolean = c === null;
      const text: string = c === null ? 'NULL' : c;
      r.cells.push(text);
      r.nulls.push(isNull);
      parts.push(isNull ? '\u0000' : text);
    }
    r.key = i + ':' + parts.join('\u0001');
    out.push(r);
  }
  return out;
}

/** 新增连接的校验：返回错误文案键（空 = 通过）。 */
export function dbConnError(spec: DbConnSpec, portText: string): string {
  if (!spec.name.trim()) {
    return 'db_err_name';
  }
  if (spec.type === 'sqlite') {
    return spec.path.trim() ? '' : 'db_err_path';
  }
  if (!spec.host.trim()) {
    return 'db_err_host';
  }
  if (!spec.database.trim()) {
    return 'db_err_database';
  }
  const pt: string = portText.trim();
  if (pt) {
    const n: number = Number(pt);
    if (isNaN(n) || Math.floor(n) !== n || n < 1 || n > 65535) {
      return 'db_err_port';
    }
  }
  return '';
}

/** 查询结果的列名：字符串或 { name | column }。 */
export function resultColumns(r: Record<string, Object> | null): string[] {
  const out: string[] = [];
  if (!r) {
    return out;
  }
  const raw: Object | undefined = r['columns'];
  if (!Array.isArray(raw)) {
    return out;
  }
  for (const c of raw as Object[]) {
    if (typeof c === 'string') {
      out.push(c as string);
    } else if (c !== null && typeof c === 'object') {
      const o: Record<string, Object> = c as Record<string, Object>;
      out.push(jStr(o, 'name') || jStr(o, 'column'));
    }
  }
  return out;
}

/** 查询结果的行 → 单元格文本（数组行按下标、对象行按列名；NULL 用 null 表示）。 */
export function resultRows(r: Record<string, Object> | null, columns: string[]): Array<Array<string | null>> {
  const out: Array<Array<string | null>> = [];
  if (!r) {
    return out;
  }
  const raw: Object | undefined = r['rows'];
  if (!Array.isArray(raw)) {
    return out;
  }
  for (const row of raw as Object[]) {
    const cells: Array<string | null> = [];
    for (let i = 0; i < Math.max(columns.length, 1); i++) {
      let cell: Object | null | undefined = undefined;
      if (Array.isArray(row)) {
        const arr: Object[] = row as Object[];
        cell = i < arr.length ? arr[i] : undefined;
      } else if (row !== null && typeof row === 'object') {
        cell = (row as Record<string, Object>)[columns[i]];
      } else if (i === 0) {
        cell = row;
      }
      cells.push(cell === null || cell === undefined ? null : devCellText(cell));
    }
    out.push(cells);
  }
  return out;
}

/* ── 项目 / 依赖 / 记忆 / 子代理 / 构建 ── */

/** types 宽松解析：字符串数组、对象数组（name/kind/type）或单个 type 字符串都认。 */
export function projectTypes(info: Record<string, Object> | null): string[] {
  if (!info) {
    return [];
  }
  const strs: string[] = jStrs(info, 'types');
  if (strs.length > 0) {
    return strs;
  }
  const objs: string[] = jObjs(info, 'types').map((o: Record<string, Object>) =>
    jStr(o, 'name') || jStr(o, 'kind') || jStr(o, 'type')).filter((x: string) => x.length > 0);
  if (objs.length > 0) {
    return objs;
  }
  const out: string[] = [];
  for (const k of ['type', 'kind']) {
    const v: string = jStr(info, k);
    if (v && out.indexOf(v) < 0) {
      out.push(v);
    }
  }
  return out;
}

/** 包名形如 com.example.app（点分隔，每段字母开头）。 */
export function validPackageName(v: string): boolean {
  return new RegExp('^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+$').test(v);
}

/** 生态标识转显示名，认不出的原样显示。 */
export function ecosystemLabel(kind: string): string {
  const k: string = kind.trim().toLowerCase();
  if (['npm', 'node', 'nodejs', 'pnpm', 'yarn'].indexOf(k) >= 0) {
    return 'Node.js (npm)';
  }
  if (k === 'gradle') {
    return 'Gradle';
  }
  if (k === 'maven') {
    return 'Maven';
  }
  if (['pip', 'python', 'pypi'].indexOf(k) >= 0) {
    return 'Python (pip)';
  }
  if (['cargo', 'rust'].indexOf(k) >= 0) {
    return 'Rust (Cargo)';
  }
  if (['go', 'gomod', 'go-module'].indexOf(k) >= 0) {
    return 'Go modules';
  }
  if (['ohpm', 'harmony', 'harmonyos', 'arkts'].indexOf(k) >= 0) {
    return 'HarmonyOS (ohpm)';
  }
  if (['composer', 'php'].indexOf(k) >= 0) {
    return 'PHP (Composer)';
  }
  if (['bundler', 'gem', 'ruby'].indexOf(k) >= 0) {
    return 'Ruby (Bundler)';
  }
  if (['pub', 'dart', 'flutter'].indexOf(k) >= 0) {
    return 'Dart (pub)';
  }
  if (['nuget', 'dotnet'].indexOf(k) >= 0) {
    return '.NET (NuGet)';
  }
  if (k === '') {
    return T('dep_unknown_eco');
  }
  return kind;
}

export interface DepEcosystem {
  kind: string;
  lockExists: boolean;
  lockName: string;
  deps: DepItem[];
}

export interface DepItem {
  name: string;
  version: string;
  scope: string;
}

/** deps/list 宽松解析。 */
export function parseEcosystems(o: Record<string, Object> | null): DepEcosystem[] {
  return devList(o, ['ecosystems', 'items', 'groups']).map((eco: Record<string, Object>) => {
    const kind: string = jStr(eco, 'kind') || jStr(eco, 'name') || jStr(eco, 'ecosystem');
    const lockName: string = jStr(eco, 'lockFile') || jStr(eco, 'lock');
    let lockExists: boolean = lockName.length > 0;
    if (typeof eco['lockExists'] === 'boolean') {
      lockExists = eco['lockExists'] as boolean;
    } else if (typeof eco['lockfile'] === 'boolean') {
      lockExists = eco['lockfile'] as boolean;
    }
    let raw: Record<string, Object>[] = jObjs(eco, 'deps');
    if (raw.length === 0) {
      raw = jObjs(eco, 'dependencies');
    }
    const deps: DepItem[] = raw.map((d: Record<string, Object>) => {
      let scope: string = jStr(d, 'scope');
      if (!scope) {
        scope = jBool(d, 'dev') ? 'dev' : (jBool(d, 'optional') ? 'optional' : '');
      }
      const it: DepItem = { name: jStr(d, 'name'), version: jStr(d, 'version') || jStr(d, 'range') || jStr(d, 'required'),
        scope: scope };
      return it;
    });
    const e: DepEcosystem = { kind: kind, lockExists: lockExists, lockName: lockName, deps: deps };
    return e;
  });
}

/** tags 宽松解析：字符串数组或逗号分隔字符串都认。 */
export function memoryTags(m: Record<string, Object> | null): string[] {
  const arr: string[] = jStrs(m, 'tags');
  if (arr.length > 0) {
    return arr;
  }
  return splitTags(jStr(m, 'tags'));
}

/** 用户输入的标签：中英文逗号 / 分号分隔，去空去重。 */
export function splitTags(text: string): string[] {
  const out: string[] = [];
  for (const t of text.split(new RegExp('[,，;；]'))) {
    const v: string = t.trim();
    if (v && out.indexOf(v) < 0) {
      out.push(v);
    }
  }
  return out;
}

/** 本地再过滤一遍记忆（宿主忽略 q 时检索结果也对得上）。 */
export function memoryMatches(m: Record<string, Object>, q: string): boolean {
  const k: string = q.trim().toLowerCase();
  if (!k) {
    return true;
  }
  if (jStr(m, 'title').toLowerCase().indexOf(k) >= 0 || jStr(m, 'body').toLowerCase().indexOf(k) >= 0) {
    return true;
  }
  return memoryTags(m).some((t: string) => t.toLowerCase().indexOf(k) >= 0);
}

/** 技能列表的唯一键：同名技能可同时在宿主与工作区两处出现（安卓 1.1.16 修闪退）。 */
export function skillKey(s: Record<string, Object>, index: number): string {
  return `s-${index}-${jStr(s, 'source')}-${jStr(s, 'path')}-${jStr(s, 'name')}`;
}

export interface FlatTask {
  task: Record<string, Object>;
  depth: number;
  ancestors: string[];
}

/** 子代理任务树拍平（带深度与祖先链，折叠时隐藏后代）。 */
export function flattenTasks(tasks: Record<string, Object>[]): FlatTask[] {
  const out: FlatTask[] = [];
  const walk = (list: Record<string, Object>[], depth: number, ancestors: string[]): void => {
    for (const t of list) {
      const f: FlatTask = { task: t, depth: depth, ancestors: ancestors };
      out.push(f);
      const kids: Record<string, Object>[] = jObjs(t, 'children');
      if (kids.length > 0) {
        const next: string[] = ancestors.slice();
        next.push(jStr(t, 'id'));
        walk(kids, depth + 1, next);
      }
    }
  };
  walk(tasks, 0, []);
  return out;
}

export function taskHidden(f: FlatTask, collapsed: string[]): boolean {
  return f.ancestors.some((a: string) => a.length > 0 && collapsed.indexOf(a) >= 0);
}

/** 任务耗时：已结束用结束-开始；未结束用 now-开始。 */
export function taskDuration(t: Record<string, Object>, now: number): string {
  let started: number = devTimeMs(t, 'startedAt');
  if (started <= 0) {
    started = devTimeMs(t, 'createdAt');
  }
  let finished: number = devTimeMs(t, 'finishedAt');
  if (finished <= 0) {
    finished = devTimeMs(t, 'endedAt');
  }
  if (started <= 0) {
    return '';
  }
  if (finished > started) {
    return formatDurationMs(finished - started);
  }
  if (!devIsTerminal(jStr(t, 'status'))) {
    return formatDurationMs(now - started);
  }
  return '';
}

export interface BuildCheck {
  name: string;
  /** 'ok' | 'bad' | ''（未知） */
  result: string;
  detail: string;
}

function checkResult(o: Record<string, Object>): string {
  for (const k of ['ok', 'passed', 'pass']) {
    if (typeof o[k] === 'boolean') {
      return (o[k] as boolean) ? 'ok' : 'bad';
    }
  }
  const s: string = jStr(o, 'status').toLowerCase();
  if (['ok', 'pass', 'passed', 'success'].indexOf(s) >= 0) {
    return 'ok';
  }
  if (['fail', 'failed', 'error'].indexOf(s) >= 0) {
    return 'bad';
  }
  return '';
}

/** checks 宽松解析：对象数组 / 键值表 / 字符串数组都认。 */
export function buildChecks(status: Record<string, Object> | null): BuildCheck[] {
  if (!status) {
    return [];
  }
  const objs: Record<string, Object>[] = jObjs(status, 'checks');
  if (objs.length > 0) {
    return objs.map((c: Record<string, Object>) => {
      const b: BuildCheck = {
        name: jStr(c, 'name') || jStr(c, 'title') || jStr(c, 'check') || T('build_check'),
        result: checkResult(c),
        detail: jStr(c, 'message') || jStr(c, 'detail') || jStr(c, 'description')
      };
      return b;
    });
  }
  const strs: string[] = jStrs(status, 'checks');
  if (strs.length > 0) {
    return strs.map((s: string) => {
      const b: BuildCheck = { name: s, result: '', detail: '' };
      return b;
    });
  }
  const map: Record<string, Object> | null = jObj(status, 'checks');
  if (map !== null) {
    return Object.keys(map).map((k: string) => {
      const v: Object = map[k];
      let b: BuildCheck = { name: k, result: '', detail: '' };
      if (typeof v === 'boolean') {
        b = { name: k, result: (v as boolean) ? 'ok' : 'bad', detail: '' };
      } else if (v !== null && typeof v === 'object' && !Array.isArray(v)) {
        const o: Record<string, Object> = v as Record<string, Object>;
        b = { name: k, result: checkResult(o), detail: jStr(o, 'message') || jStr(o, 'detail') };
      } else {
        b = { name: k, result: '', detail: devCellText(v) };
      }
      return b;
    });
  }
  return [];
}

/** 产物路径定位：绝对路径原样用，相对路径拼工作区路径，拼不了回空串。 */
export function resolveArtifactPath(path: string, workspacePath: string): string {
  const p: string = path.trim();
  if (!p) {
    return '';
  }
  if (p.startsWith('/') || new RegExp('^[A-Za-z]:[\\\\/]').test(p)) {
    return p;
  }
  if (!workspacePath.trim()) {
    return '';
  }
  return workspacePath.replace(new RegExp('[/\\\\]+$'), '') + '/' + p.replace(new RegExp('^[/\\\\]+'), '');
}

/** 旧版扩展 build/status 无 jobId 回 400「需要 jobId」：等价于还没有构建记录（安卓 1.1.16）。 */
export function isNoJobError(e: Object | null | undefined): boolean {
  if (!(e instanceof ApiError)) {
    return false;
  }
  const a: ApiError = e as ApiError;
  return a.httpStatus === 400 && (a.code === 'BAD_REQUEST' || a.message.indexOf('jobId') >= 0);
}

/** 扩展只认白名单 kind；其余留空走 auto。 */
export const BUILD_KINDS: string[] = ['auto', 'android', 'harmony', 'maven', 'node'];

export function buildKindOf(text: string): string {
  const k: string = text.trim().toLowerCase();
  return BUILD_KINDS.indexOf(k) >= 0 ? k : '';
}

/* ── Gitee ── */

export interface RepoRef {
  owner: string;
  name: string;
  fullName: string;
}

/** 仓库对象 → owner / name（兼容 owner 是对象、fullName / full_name 两种写法）。 */
export function repoRef(r: Record<string, Object>): RepoRef {
  const full: string = jStr(r, 'fullName') || jStr(r, 'full_name');
  let owner: string = jStr(r, 'owner');
  if (!owner) {
    const oo: Record<string, Object> | null = jObj(r, 'owner');
    owner = jStr(oo, 'login') || jStr(oo, 'name');
  }
  let name: string = jStr(r, 'name');
  const slash: number = full.indexOf('/');
  if (!owner && slash > 0) {
    owner = full.substring(0, slash);
  }
  if (!name && slash > 0) {
    name = full.substring(slash + 1);
  }
  const ref: RepoRef = { owner: owner, name: name, fullName: full || (owner && name ? owner + '/' + name : name) };
  return ref;
}

/** 克隆错误的分类：already（已在宿主上，带 path）/ auth（私有仓，带公钥）/ other。 */
export interface CloneOutcome {
  kind: string;
  path: string;
  publicKey: string;
  settingsUrl: string;
}

export function cloneOutcomeOf(e: Object, defaultSettings: string): CloneOutcome {
  let r: CloneOutcome = { kind: 'other', path: '', publicKey: '', settingsUrl: '' };
  if (e instanceof ApiError) {
    const a: ApiError = e as ApiError;
    if (a.code === 'ALREADY_CLONED') {
      r = { kind: 'already', path: jStr(a.details, 'path'), publicKey: '', settingsUrl: '' };
    } else if (a.code === 'AUTH_FAILED' && jStr(a.details, 'publicKey')) {
      r = { kind: 'auth', path: '', publicKey: jStr(a.details, 'publicKey'),
        settingsUrl: jStr(a.details, 'settingsUrl') || defaultSettings };
    }
  }
  return r;
}

/* ── Git 推送预览（安卓 1.1.14） ── */

export interface PushPreview {
  /** 非空 = 推不了（游离 HEAD / 无上游），只给说明。 */
  blocked: string;
  message: string;
}

export function pushPreviewOf(info: GitRepoInfo): PushPreview {
  const branch: string = info.branch ? info.branch : '';
  const upstream: string = info.upstream ? info.upstream : '';
  if (info.detached === true || !branch) {
    const p: PushPreview = { blocked: T('push_blocked_detached'), message: '' };
    return p;
  }
  if (!upstream) {
    const p: PushPreview = { blocked: TF('push_blocked_no_upstream', branch), message: '' };
    return p;
  }
  const ahead: number = typeof info.ahead === 'number' ? info.ahead as number : 0;
  const behind: number = typeof info.behind === 'number' ? info.behind as number : 0;
  const dirty: number = typeof info.dirtyCount === 'number' ? info.dirtyCount as number : 0;
  let msg: string = TF('push_preview_head', branch, upstream, ahead);
  if (behind > 0) {
    msg += '\n' + TF('push_preview_behind', behind);
  }
  if (dirty > 0) {
    msg += '\n' + TF('push_preview_dirty', dirty);
  }
  msg += '\n' + T('push_preview_never_force');
  const p: PushPreview = { blocked: '', message: msg };
  return p;
}

/** 推送结果提示：pushedCommits=0 已是最新；有数给数；老宿主没给数就只报分支。 */
export function pushResultText(r: Record<string, Object>, fallbackUpstream: string): string {
  const branch: string = jStr(r, 'branch');
  const up: string = jStr(r, 'upstream') || fallbackUpstream;
  const v: Object | undefined = r['pushedCommits'];
  if (typeof v === 'number') {
    const n: number = v as number;
    return n === 0 ? TF('push_nothing', branch) : TF('push_done_n', n, branch, up);
  }
  return TF('push_done_branch', branch);
}

/* ── 编辑器主题（本机偏好，色板与安卓 EditorThemes 一致） ── */

export const SETTING_EDITOR_THEME: string = 'editor_theme';

export class EditorTheme {
  themeId: string = '';
  nameKey: string = '';
  dark: boolean = false;
  background: string = '';
  foreground: string = '';
  keyword: string = '';
  str: string = '';
  comment: string = '';
  num: string = '';
  lineNumber: string = '';

  constructor(themeId: string, nameKey: string, dark: boolean, colors: string[]) {
    this.themeId = themeId;
    this.nameKey = nameKey;
    this.dark = dark;
    this.background = colors[0];
    this.foreground = colors[1];
    this.keyword = colors[2];
    this.str = colors[3];
    this.comment = colors[4];
    this.num = colors[5];
    this.lineNumber = colors[6];
  }
}

export function editorThemes(): EditorTheme[] {
  return [
    new EditorTheme('midnight', 'et_midnight', true,
      ['#161A23', '#D6DEEB', '#C792EA', '#C3E88D', '#7F8C98', '#F78C6C', '#4B5563']),
    new EditorTheme('dracula', 'et_dracula', true,
      ['#282A36', '#F8F8F2', '#FF79C6', '#F1FA8C', '#6272A4', '#BD93F9', '#6272A4']),
    new EditorTheme('solarized-light', 'et_solarized_light', false,
      ['#FDF6E3', '#657B83', '#859900', '#2AA198', '#93A1A1', '#D33682', '#B9C4C2']),
    new EditorTheme('paper', 'et_paper', false,
      ['#FFFFFF', '#24292E', '#D73A49', '#032F62', '#6A737D', '#005CC5', '#C6CBD1'])
  ];
}

export function editorThemeById(id: string): EditorTheme {
  const all: EditorTheme[] = editorThemes();
  for (const t of all) {
    if (t.themeId === id) {
      return t;
    }
  }
  return all[0];
}

/* ── 本地代码搜索（纯逻辑；文件系统遍历在 LocalFs.ets） ── */

export const LOCAL_SEARCH_MAX_FILES: number = 2000;
export const LOCAL_SEARCH_MAX_FILE_BYTES: number = 1024 * 1024;
export const LOCAL_SEARCH_MAX_RESULTS: number = 200;
export const LOCAL_SKIP_DIRS: string[] = ['.git', 'node_modules', 'build', '.gradle', '.idea', 'dist', 'target',
  '__pycache__', 'oh_modules', '.hvigor'];

export interface LineHit {
  line: number;
  text: string;
}

/** 在一段文本里按行找关键字（不区分大小写），最多 max 条。 */
export function searchLines(text: string, q: string, max: number): LineHit[] {
  const out: LineHit[] = [];
  const k: string = q.trim().toLowerCase();
  if (!k || max <= 0) {
    return out;
  }
  const lines: string[] = text.split('\n');
  for (let i = 0; i < lines.length && out.length < max; i++) {
    if (lines[i].toLowerCase().indexOf(k) >= 0) {
      const h: LineHit = { line: i + 1, text: lines[i].replace(new RegExp('\\r$'), '').substring(0, 300) };
      out.push(h);
    }
  }
  return out;
}

/** 文件名像不像文本（决定能不能直接编辑 / 搜索）。 */
export function isProbablyTextName(name: string): boolean {
  const n: string = name.toLowerCase();
  const dot: number = n.lastIndexOf('.');
  if (dot < 0) {
    return ['readme', 'license', 'makefile', 'dockerfile', 'gemfile', 'procfile'].indexOf(n) >= 0 || n.startsWith('.');
  }
  const ext: string = n.substring(dot + 1);
  return ['txt', 'md', 'markdown', 'json', 'json5', 'yaml', 'yml', 'toml', 'ini', 'cfg', 'conf', 'xml', 'html', 'htm',
    'css', 'scss', 'less', 'js', 'mjs', 'cjs', 'ts', 'tsx', 'jsx', 'ets', 'kt', 'kts', 'java', 'gradle', 'py', 'rb',
    'go', 'rs', 'c', 'h', 'cc', 'cpp', 'hpp', 'cs', 'swift', 'm', 'sh', 'bash', 'zsh', 'ps1', 'bat', 'sql', 'csv',
    'tsv', 'log', 'env', 'properties', 'vue', 'svelte', 'php', 'lua', 'dart', 'r', 'scala', 'gitignore'].indexOf(ext) >= 0;
}

/** 字节是不是文本：含 NUL 或解码后替换字符过多视为二进制。 */
export function looksBinary(bytes: Uint8Array): boolean {
  const n: number = Math.min(bytes.length, 8192);
  for (let i = 0; i < n; i++) {
    if (bytes[i] === 0) {
      return true;
    }
  }
  return false;
}

/* ── 工作区选择（多页共用，同快照页口径） ── */

/** 工作区显示名：title，否则路径最后一段，否则 id。 */
export function wsLabel(w: WorkspaceItem): string {
  if (w.title) {
    return w.title;
  }
  if (w.path) {
    const parts: string[] = w.path.split('\\').join('/').split('/').filter((p: string) => p.length > 0);
    return parts.length > 0 ? parts[parts.length - 1] : w.path;
  }
  return w.workspaceId;
}

/** 选默认工作区：wanted 命中就用它，否则第一个；没有工作区回空串。 */
export function pickWorkspaceId(items: WorkspaceItem[], wanted: string): string {
  if (wanted) {
    for (const w of items) {
      if (w.workspaceId === wanted) {
        return wanted;
      }
    }
  }
  return items.length > 0 ? items[0].workspaceId : '';
}

export function workspacePathOf(items: WorkspaceItem[], id: string): string {
  for (const w of items) {
    if (w.workspaceId === id) {
      return w.path ? w.path : '';
    }
  }
  return '';
}

/** 页面统一的错误文案：未装扩展 / 浏览器调试端口不一致 / 其它。 */
export function devErrText(e: Object): string {
  if (isDevtoolsMissing(e)) {
    return T('dev_missing_title');
  }
  if (e instanceof ApiError) {
    return (e as ApiError).userText();
  }
  const m: string = (e as Error).message;
  return m ? m : T('operation_failed');
}

export function wsTitleOf(items: WorkspaceItem[], id: string, fallback: string): string {
  for (const w of items) {
    if (w.workspaceId === id) {
      return wsLabel(w);
    }
  }
  return fallback;
}

/** 把非空片段用 · 连起来（列表行的元信息）。 */
export function joinParts(parts: string[]): string {
  return parts.filter((x: string) => x.length > 0).join(' · ');
}
