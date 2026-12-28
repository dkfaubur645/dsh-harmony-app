/**
 * 离线草稿队列（对齐安卓 v1.1.18 OfflineDraftQueue）：
 *  - 只持久化纯文本消息，按「电脑 instanceId + 会话 sessionId + 父会话」隔离；
 *    换电脑、切会话不会串发。
 *  - 每条草稿首发前就固定 clientMessageId；自动排队与手动重试复用同一个 ID，
 *    宿主按它去重，不会因为重试让模型跑两遍。
 *  - 网络失败的草稿联网后按序自动发送；宿主明确拒绝后停在队首，只允许手动重试。
 *  - 升级前没有宿主信息的旧草稿不会自动发送，只供用户核对后复制到输入框。
 *  - 解绑电脑时清理该电脑的全部草稿，避免残留凭据与消息泄漏。
 */
import preferences from '@ohos.data.preferences';
import common from '@ohos.app.ability.common';
import { DraftTarget, SendResult, sameTarget, validTarget } from './ChatSend';
import { ModelSelection } from './Models';

const STORE_NAME: string = 'dsh_offline_drafts';
const KEY_QUEUE: string = 'queue';
/** 进程内已打开的队列，解绑电脑时一并清理，避免页面里的内存副本残留。 */
const liveQueues: Set<OfflineDraftQueue> = new Set<OfflineDraftQueue>();

export interface OfflineDraft {
  id: string;
  target: DraftTarget;
  text: string;
  mode: string;
  clientMessageId: string;
  createdAt: number;
  modelSelection: ModelSelection | null;
  attempts: number;
  manualOnly: boolean;
}

/** 旧版草稿没有记录所属电脑，不允许猜归属、更不允许自动发送。 */
export function isLegacyDraft(d: OfflineDraft, dest: DraftTarget): boolean {
  return d.target.instanceId.trim().length === 0 && d.target.sessionId === dest.sessionId;
}

function strOf(o: Record<string, Object>, k: string): string {
  const v: Object | undefined = o[k];
  return typeof v === 'string' ? v as string : '';
}

function numOf(o: Record<string, Object>, k: string): number {
  const v: Object | undefined = o[k];
  return typeof v === 'number' ? v as number : 0;
}

function boolOf(o: Record<string, Object>, k: string): boolean {
  const v: Object | undefined = o[k];
  return typeof v === 'boolean' ? v as boolean : false;
}

function selectionOf(o: Record<string, Object>): ModelSelection | null {
  const v: Object | undefined = o['modelSelection'];
  if (!v || typeof v !== 'object') {
    return null;
  }
  const s: Record<string, Object> = v as Record<string, Object>;
  const provider: string = strOf(s, 'provider');
  const model: string = strOf(s, 'model');
  if (!provider || !model) {
    return null;
  }
  const effort: string = strOf(s, 'reasoningEffort');
  return effort ? { provider: provider, model: model, reasoningEffort: effort } : { provider: provider, model: model };
}

/** 反序列化时做兼容：没有 clientMessageId 的旧草稿视为未关联电脑。 */
export function parseDrafts(raw: string): OfflineDraft[] {
  if (!raw) {
    return [];
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return [];
  }
  if (!Array.isArray(parsed)) {
    return [];
  }
  const out: OfflineDraft[] = [];
  for (const el of parsed as Object[]) {
    if (!el || typeof el !== 'object') {
      continue;
    }
    const o: Record<string, Object> = el as Record<string, Object>;
    const id: string = strOf(o, 'id');
    const sessionId: string = strOf(o, 'sessionId');
    if (!id || !sessionId) {
      continue;
    }
    const cm: string = strOf(o, 'clientMessageId');
    const parent: string = strOf(o, 'parentSessionId');
    const target: DraftTarget = {
      instanceId: cm ? strOf(o, 'instanceId') : '',
      sessionId: sessionId,
      parentSessionId: parent ? parent : undefined
    };
    out.push({
      id: id,
      target: target,
      text: strOf(o, 'text'),
      mode: strOf(o, 'mode') || 'queue',
      clientMessageId: cm,
      createdAt: numOf(o, 'createdAt'),
      modelSelection: selectionOf(o),
      attempts: numOf(o, 'attempts'),
      manualOnly: boolOf(o, 'manualOnly')
    });
  }
  return out;
}

/** 落盘形状与安卓一致（扁平字段），旧草稿与新版互通。 */
export function serializeDrafts(items: OfflineDraft[]): string {
  const rows: Record<string, Object>[] = [];
  for (const d of items) {
    const row: Record<string, Object> = {
      'id': d.id,
      'instanceId': d.target.instanceId,
      'sessionId': d.target.sessionId,
      'text': d.text,
      'mode': d.mode,
      'clientMessageId': d.clientMessageId,
      'createdAt': d.createdAt,
      'attempts': d.attempts,
      'manualOnly': d.manualOnly
    };
    if (d.modelSelection !== null) {
      row['modelSelection'] = d.modelSelection;
    }
    if (d.target.parentSessionId) {
      row['parentSessionId'] = d.target.parentSessionId;
    }
    rows.push(row);
  }
  return JSON.stringify(rows);
}

export class OfflineDraftQueue {
  private prefs: preferences.Preferences;
  private items: OfflineDraft[];
  private writes: Promise<void> = Promise.resolve();
  private locks: Promise<void> = Promise.resolve();

  private constructor(prefs: preferences.Preferences, items: OfflineDraft[]) {
    this.prefs = prefs;
    this.items = items;
  }

  static async open(context: common.Context): Promise<OfflineDraftQueue> {
    const p: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    const raw: preferences.ValueType = await p.get(KEY_QUEUE, '');
    const q: OfflineDraftQueue = new OfflineDraftQueue(p, typeof raw === 'string' ? parseDrafts(raw as string) : []);
    liveQueues.add(q);
    return q;
  }

  /** 解绑 / 删除电脑时清掉该电脑的全部草稿（内存与磁盘都清）。 */
  static async clearHost(context: common.Context, instanceId: string): Promise<void> {
    if (!instanceId.trim()) {
      return;
    }
    for (const q of liveQueues) {
      q.clearHost(instanceId);
    }
    const p: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    const raw: preferences.ValueType = await p.get(KEY_QUEUE, '');
    const items: OfflineDraft[] = typeof raw === 'string' ? parseDrafts(raw as string) : [];
    const next: OfflineDraft[] = items.filter((d: OfflineDraft) => d.target.instanceId !== instanceId);
    if (next.length !== items.length) {
      await p.put(KEY_QUEUE, serializeDrafts(next));
      await p.flush();
    }
  }

  list(): OfflineDraft[] {
    return this.items.slice(0);
  }

  forTarget(target: DraftTarget): OfflineDraft[] {
    return this.items.filter((d: OfflineDraft) => sameTarget(d.target, target));
  }

  legacyFor(target: DraftTarget): OfflineDraft[] {
    return this.items.filter((d: OfflineDraft) => isLegacyDraft(d, target));
  }

  enqueue(target: DraftTarget, text: string, mode: string, clientMessageId: string,
    selection: ModelSelection | null): void {
    if (!validTarget(target) || !clientMessageId.trim() || !text.trim()) {
      return;
    }
    for (const d of this.items) {
      if (sameTarget(d.target, target) && d.clientMessageId === clientMessageId) {
        return;
      }
    }
    this.items = this.items.concat([{
      id: `draft-${Date.now()}-${this.items.length}`,
      target: { instanceId: target.instanceId, sessionId: target.sessionId,
        parentSessionId: target.parentSessionId ? target.parentSessionId : undefined },
      text: text,
      mode: mode || 'queue',
      clientMessageId: clientMessageId,
      createdAt: Date.now(),
      modelSelection: selection,
      attempts: 0,
      manualOnly: false
    }]);
    this.persist();
  }

  remove(id: string): void {
    const next: OfflineDraft[] = this.items.filter((d: OfflineDraft) => d.id !== id);
    if (next.length === this.items.length) {
      return;
    }
    this.items = next;
    this.persist();
  }

  clearHost(instanceId: string): void {
    if (!instanceId.trim()) {
      return;
    }
    const next: OfflineDraft[] = this.items.filter((d: OfflineDraft) => d.target.instanceId !== instanceId);
    if (next.length === this.items.length) {
      return;
    }
    this.items = next;
    this.persist();
  }

  private has(id: string): boolean {
    for (const d of this.items) {
      if (d.id === id) {
        return true;
      }
    }
    return false;
  }

  private markFailed(id: string, manualOnly: boolean): void {
    this.items = this.items.map((d: OfflineDraft) => {
      if (d.id !== id) {
        return d;
      }
      const next: OfflineDraft = {
        id: d.id, target: d.target, text: d.text, mode: d.mode,
        clientMessageId: d.clientMessageId, createdAt: d.createdAt,
        modelSelection: d.modelSelection, attempts: d.attempts + 1, manualOnly: manualOnly
      };
      return next;
    });
    this.persist();
  }

  /**
   * 按序发送队首草稿；失败即停，不跳过。
   * manual = false 时遇到宿主明确拒绝（manualOnly）的草稿直接停住，避免死循环。
   */
  async flush(target: DraftTarget, send: (d: OfflineDraft) => Promise<SendResult>,
    manual: boolean = false): Promise<number> {
    if (!validTarget(target)) {
      return 0;
    }
    const release: Promise<void> = this.locks;
    let unlock: () => void = () => {};
    this.locks = new Promise<void>((resolve: () => void) => {
      unlock = resolve;
    });
    await release;
    try {
      let sent: number = 0;
      const batch: OfflineDraft[] = this.forTarget(target);
      for (const draft of batch) {
        if (!this.has(draft.id)) {
          continue;
        }
        if (draft.manualOnly && !manual) {
          break;
        }
        let result: SendResult = 'failed';
        try {
          result = await send(draft);
        } catch (e) {
          result = 'failed';
        }
        if (result !== 'sent') {
          this.markFailed(draft.id, result === 'failed');
          break;
        }
        this.remove(draft.id);
        sent++;
      }
      return sent;
    } finally {
      unlock();
    }
  }

  private persist(): void {
    const snapshot: string = serializeDrafts(this.items);
    this.writes = this.writes.then(async (): Promise<void> => {
      await this.prefs.put(KEY_QUEUE, snapshot);
      await this.prefs.flush();
    }).catch((): void => {});
  }
}
