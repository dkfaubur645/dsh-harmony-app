/**
 * 明文 HTTP 策略（1.2.0，对齐安卓 1.1.11 core/CleartextPolicy.kt）。
 *
 * App 自己发起的宿主连接只允许：
 *  - https / wss：任意主机；
 *  - http / ws：仅局域网 / 本机 / 内网主机名，或配对二维码 / 已配对会话里登记的候选地址
 *    （用户扫码确认过的配对主机，如服务商提供的 http 线路；链路本身有 v2 端到端加密信封）。
 * 其它明文地址（公网 http）、非 http(s) 协议、地址里带账号密码的，一律不发请求。
 * 内置浏览器里用户自己输入的网址不受此限制。
 */

/** 主机是否为本机 / 私网 / 链路本地 / 内网主机名（纯字面判定，不做 DNS 解析）。 */
export function isPrivateOrLocalHost(rawHost: string): boolean {
  let host: string = rawHost.trim().toLowerCase();
  if (host.startsWith('[')) {
    host = host.substring(1);
  }
  if (host.endsWith(']')) {
    host = host.substring(0, host.length - 1);
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (!host) {
    return false;
  }
  if (host === 'localhost' || host.endsWith('.localhost')) {
    return true;
  }
  const suffixes: string[] = ['.local', '.lan', '.home', '.internal', '.intranet'];
  for (const s of suffixes) {
    if (host.endsWith(s)) {
      return true;
    }
  }
  if (host.indexOf('.') < 0 && host.indexOf(':') < 0) {
    return true;
  }
  const v4: number[] | null = ipv4(host);
  if (v4 !== null) {
    return isPrivateV4(v4);
  }
  if (host.indexOf(':') >= 0) {
    return isPrivateV6(host);
  }
  return false;
}

function ipv4(host: string): number[] | null {
  const parts: string[] = host.split('.');
  if (parts.length !== 4) {
    return null;
  }
  const out: number[] = [];
  for (const p of parts) {
    if (!new RegExp('^[0-9]{1,3}$').test(p)) {
      return null;
    }
    if (p.length > 1 && p.startsWith('0')) {
      return null;
    }
    const n: number = parseInt(p, 10);
    if (n < 0 || n > 255) {
      return null;
    }
    out.push(n);
  }
  return out;
}

function isPrivateV4(o: number[]): boolean {
  if (o[0] === 10 || o[0] === 127 || o[0] === 0) {
    return true;
  }
  if (o[0] === 172 && o[1] >= 16 && o[1] <= 31) {
    return true;
  }
  if (o[0] === 192 && o[1] === 168) {
    return true;
  }
  if (o[0] === 169 && o[1] === 254) {
    return true;
  }
  // CGNAT / Tailscale 100.64.0.0/10
  return o[0] === 100 && o[1] >= 64 && o[1] <= 127;
}

function isPrivateV6(host: string): boolean {
  const at: number = host.indexOf('%');
  const h: string = at >= 0 ? host.substring(0, at) : host;
  if (h === '::1' || h === '::') {
    return true;
  }
  const segs: string[] = h.split(':').filter((s: string) => s.length > 0);
  if (segs.length === 0 || !new RegExp('^[0-9a-f]{1,4}$').test(segs[0])) {
    return false;
  }
  const first: number = parseInt(segs[0], 16);
  return (first >= 0xfe80 && first <= 0xfebf) || (first >= 0xfc00 && first <= 0xfdff);
}

/** 简单拆 URL：协议、主机、是否带账号密码。拆不开回 null。 */
interface UrlParts {
  scheme: string;
  host: string;
  hasUserInfo: boolean;
}

function splitUrl(url: string): UrlParts | null {
  const u: string = url.trim();
  const m: RegExpMatchArray | null = u.match(new RegExp('^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]*)'));
  if (m === null || m.length < 3) {
    return null;
  }
  let auth: string = m[2];
  const at: number = auth.lastIndexOf('@');
  const hasUser: boolean = at >= 0;
  if (hasUser) {
    auth = auth.substring(at + 1);
  }
  let host: string = auth;
  if (auth.startsWith('[')) {
    const end: number = auth.indexOf(']');
    host = end > 0 ? auth.substring(0, end + 1) : auth;
  } else {
    const colon: number = auth.lastIndexOf(':');
    if (colon >= 0) {
      host = auth.substring(0, colon);
    }
  }
  if (!host || host.indexOf(' ') >= 0) {
    return null;
  }
  const p: UrlParts = { scheme: m[1].toLowerCase(), host: host, hasUserInfo: hasUser };
  return p;
}

/**
 * 宿主候选地址是否允许连接。pairedCandidate = 地址来自配对二维码或已配对会话的登记清单，
 * 此时明文 http 也放行（信封加密兜底）；否则明文只放私网 / 本机。
 */
export function isAllowedHostUrl(url: string, pairedCandidate: boolean): boolean {
  const p: UrlParts | null = splitUrl(url);
  if (p === null || p.hasUserInfo) {
    return false;
  }
  if (p.scheme === 'https' || p.scheme === 'wss') {
    return true;
  }
  if (p.scheme === 'http' || p.scheme === 'ws') {
    return pairedCandidate || isPrivateOrLocalHost(p.host);
  }
  return false;
}
