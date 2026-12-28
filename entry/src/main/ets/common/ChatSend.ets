/**
 * 聊天发送的纯逻辑（对齐安卓 v1.1.18）：
 *  - 一次发送的不可变快照（正文、内容块、模式、模型选择、clientMessageId），
 *    首发 / 手动重试 / 离线回放共用同一份，绝不重新生成消息 ID 或丢图片。
 *  - 发送失败分类：只有网络类失败才进入自动离线排队，宿主明确拒绝只保留手动重试。
 *  - 全量快照重拉时保留尚未被宿主确认的本地乐观行，避免待重试的图文行被冲掉。
 *  - Companion 冷启动时连接刚建立就被中断的可重试分类（含中英文系统报错）。
 *
 * 本文件不依赖 UI 与 HarmonyOS Kit，可在 Node 下直接做逻辑回归。
 */
import { ApiError, ChatMessage, ContentBlock, ModelSelection, OutgoingImage } from './Models';

export type SendResult = 'sent' | 'offline' | 'failed';

/** 会话 ID 只在宿主和父会话内有效；旧草稿缺宿主信息时不允许自动发送。 */
export interface DraftTarget {
  instanceId: string;
  sessionId: string;
  parentSessionId?: string;
}

export interface ChatRequest {
  clientMessageId: string;
  text: string;
  blocks: ContentBlock[];
  mode: string;
  selection: ModelSelection | null;
  canQueue: boolean;
}

export function validTarget(t: DraftTarget): boolean {
  return t.instanceId.trim().length > 0 && t.sessionId.trim().length > 0 &&
    (t.parentSessionId === undefined || t.parentSessionId.trim().length > 0);
}

export function sameTarget(a: DraftTarget, b: DraftTarget): boolean {
  return a.instanceId === b.instanceId && a.sessionId === b.sessionId &&
    (a.parentSessionId ? a.parentSessionId : '') === (b.parentSessionId ? b.parentSessionId : '');
}

/** 由输入框与附件构造内容块，顺序与 ApiClient.sendContent 一致：图片块在前、文本块在后。 */
export function buildChatRequest(text: string, images: OutgoingImage[], mode: string,
  selection: ModelSelection | null, clientMessageId: string): ChatRequest {
  const body: string = text.trim();
  const blocks: ContentBlock[] = [];
  for (const img of images) {
    blocks.push({ type: 'image', mediaType: img.mediaType, data: img.data, name: img.name });
  }
  if (body.length > 0) {
    blocks.push({ type: 'text', text: body });
  }
  return {
    clientMessageId: clientMessageId,
    text: body,
    blocks: blocks,
    mode: mode,
    selection: selection,
    canQueue: images.length === 0
  };
}

/** 把内容块转成 /session/send 的 content 数组（不含宿主不认的本地字段）。 */
export function requestBlocksPayload(req: ChatRequest): Object[] {
  const out: Object[] = [];
  for (const b of req.blocks) {
    if (b.type === 'image') {
      out.push({ 'type': 'image', 'mediaType': b.mediaType ? b.mediaType : 'image/jpeg',
        'data': b.data ? b.data : '', 'name': b.name ? b.name : 'image.jpg' } as Record<string, Object>);
    } else if (b.type === 'text' && b.text !== undefined) {
      out.push({ 'type': 'text', 'text': b.text } as Record<string, Object>);
    }
  }
  return out;
}

/**
 * 从本地乐观行还原原始发送内容。
 * 旧缓存的图片行没有 localBlocks 时，必须能从内存 pendingImages 找到原始图片，
 * 否则返回 null（宁可提示重新选图，也不静默把图文消息发成纯文本）。
 */
export function requestFromMessage(m: ChatMessage, fallbackImages?: OutgoingImage[]): ChatRequest | null {
  const cmid: string = m.clientMessageId ? m.clientMessageId : '';
  if (!cmid) {
    return null;
  }
  const text: string = m.text ? m.text : '';
  let blocks: ContentBlock[] = [];
  if (m.localBlocks !== undefined && m.localBlocks.length > 0) {
    blocks = m.localBlocks.slice(0);
  } else if (m.images !== undefined && m.images.length > 0) {
    const imgs: OutgoingImage[] = fallbackImages !== undefined ? fallbackImages : [];
    if (imgs.length === 0) {
      return null;
    }
    for (const img of imgs) {
      blocks.push({ type: 'image', mediaType: img.mediaType, data: img.data, name: img.name });
    }
    if (text.trim()) {
      blocks.push({ type: 'text', text: text.trim() });
    }
  } else if (text.trim()) {
    blocks.push({ type: 'text', text: text.trim() });
  }
  if (blocks.length === 0) {
    return null;
  }
  return {
    clientMessageId: cmid,
    text: text,
    blocks: blocks,
    mode: m.localMode ? m.localMode : 'queue',
    selection: m.localSelection !== undefined ? m.localSelection : null,
    canQueue: m.canQueue !== undefined ? m.canQueue : true
  };
}

/** 是否网络 / 连接中断类失败：仅这类纯文本消息适合自动离线排队。 */
export function classifySendError(e: Object): SendResult {
  if (e instanceof ApiError) {
    const code: string = e.code ? e.code : '';
    if (e.httpStatus === 0 && (code === 'network' || code === 'preview-network' ||
      code === 'preview-eof' || code === 'preview-empty' || code === 'preview-incomplete')) {
      return 'offline';
    }
    return 'failed';
  }
  const msg: string = e instanceof Error ? (e as Error).message : '';
  if (!msg) {
    return 'failed';
  }
  const lower: string = msg.toLowerCase();
  if (lower.indexOf('etimedout') >= 0 || lower.indexOf('econnreset') >= 0 ||
    lower.indexOf('econnaborted') >= 0 || lower.indexOf('enotfound') >= 0 ||
    lower.indexOf('failed to fetch') >= 0 || lower.indexOf('network') >= 0 ||
    lower.indexOf('socket') >= 0 || lower.indexOf('timeout') >= 0 ||
    msg.indexOf('网络') >= 0 || msg.indexOf('连接') >= 0) {
    return 'offline';
  }
  return 'failed';
}

/**
 * 全量快照与当前本地行合并：宿主已用 clientMessageId 确认的行由宿主版本覆盖，
 * 尚未确认的乐观行（含待手动重试的图片）继续留在列表末尾。
 */
export function reconcileSnapshot(remote: ChatMessage[], current: ChatMessage[]): ChatMessage[] {
  const confirmed: Set<string> = new Set<string>();
  for (const m of remote) {
    if (m.clientMessageId) {
      confirmed.add(m.clientMessageId);
    }
  }
  const locals: ChatMessage[] = [];
  for (const m of current) {
    if (m.localState !== undefined && (!m.clientMessageId || !confirmed.has(m.clientMessageId))) {
      locals.push(m);
    }
  }
  return locals.length > 0 ? remote.concat(locals) : remote.slice(0);
}

/**
 * Companion 冷启动时连接刚建立就被关闭的可重试错误（对齐安卓 DshCompanion.retryable）。
 * 不把连接被拒、超时或主动关闭归入可重试 EOF。
 */
export function isRetryablePipeError(code: string, detail: string): boolean {
  const c: string = code ? code.toLowerCase() : '';
  if (c === 'preview-eof' || c === 'preview-empty' || c === 'preview-incomplete' ||
    c === 'preview-network' || c === 'preview-timeout') {
    return true;
  }
  if (c === 'preview-http-401' || c === 'preview-http-403' || c === 'preview-http-404' ||
    c === 'preview-http-426' || c === 'preview-http-500') {
    return false;
  }
  const m: string = detail ? detail.toLowerCase() : '';
  if (!m) {
    return false;
  }
  if (m.indexOf('unexpected end of stream') >= 0 || m.indexOf('eof') >= 0 ||
    m.indexOf('connection reset') >= 0 || m.indexOf('broken pipe') >= 0) {
    return true;
  }
  if (m.indexOf('econnaborted') >= 0 || m.indexOf('econnreset') >= 0 ||
    m.indexOf('software caused connection abort') >= 0 ||
    m.indexOf('aborted an established connection') >= 0 ||
    m.indexOf('forcibly closed by the remote host') >= 0 ||
    m.indexOf('中止了一个已建立的连接') >= 0 ||
    m.indexOf('远程主机强迫关闭了一个现有的连接') >= 0 ||
    m.indexOf('连接被重置') >= 0) {
    return true;
  }
  return false;
}
