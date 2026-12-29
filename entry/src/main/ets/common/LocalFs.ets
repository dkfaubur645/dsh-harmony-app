/**
 * 手机本地文件（1.2.0，对齐安卓 1.1.15 本地文件 / 本地代码的文件系统部分）。
 *
 * 鸿蒙没有「持久授权任意目录」（安卓 OpenDocumentTree）的对应能力，这里只管 App 沙箱：
 *  - 本地工作区 filesDir/local（默认根，导入 / 从宿主下载的文件都放这里）
 *  - 应用文件 filesDir、应用缓存 cacheDir
 * 手机其它位置的文件经系统文件选择器（DocumentViewPicker）导入进来、或导出出去，不常驻授权。
 * 全部是同步 @ohos.file.fs 调用；搜索按文件数让出事件循环，不卡界面。
 */
import common from '@ohos.app.ability.common';
import fs from '@ohos.file.fs';
import { utf8Decode, utf8Encode } from './Bytes';
import {
  isProbablyTextName, LineHit, LOCAL_SEARCH_MAX_FILE_BYTES, LOCAL_SEARCH_MAX_FILES, LOCAL_SEARCH_MAX_RESULTS,
  LOCAL_SKIP_DIRS, looksBinary, searchLines
} from './Devtools';

export interface LocalNode {
  name: string;
  path: string;
  isDir: boolean;
  size: number;
  mtime: number;
}

export interface LocalRoot {
  labelKey: string;
  path: string;
}

export function localWorkspaceDir(ctx: common.Context): string {
  const dir: string = ctx.filesDir + '/local';
  try {
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
  } catch (e) {
    // 已存在等情况忽略
  }
  return dir;
}

export function localRoots(ctx: common.Context): LocalRoot[] {
  const a: LocalRoot = { labelKey: 'lf_root_local', path: localWorkspaceDir(ctx) };
  const b: LocalRoot = { labelKey: 'lf_root_files', path: ctx.filesDir };
  const c: LocalRoot = { labelKey: 'lf_root_cache', path: ctx.cacheDir };
  return [a, b, c];
}

export function joinPath(dir: string, name: string): string {
  return dir.endsWith('/') ? dir + name : dir + '/' + name;
}

export function parentOf(path: string): string {
  const at: number = path.lastIndexOf('/');
  return at > 0 ? path.substring(0, at) : '/';
}

/** 文件名合法性：非空、不含路径分隔、不是 . / ..。 */
export function validLocalName(name: string): boolean {
  const n: string = name.trim();
  return n.length > 0 && n !== '.' && n !== '..' && n.indexOf('/') < 0 && n.indexOf('\\') < 0 && n.indexOf('\u0000') < 0;
}

export function statNode(path: string, name: string): LocalNode {
  const st: fs.Stat = fs.statSync(path);
  const n: LocalNode = {
    name: name, path: path, isDir: st.isDirectory(), size: st.isDirectory() ? -1 : st.size, mtime: st.mtime * 1000
  };
  return n;
}

/** 列目录：文件夹在前，按名字排序；读不到的条目跳过。 */
export function listLocal(dir: string): LocalNode[] {
  const out: LocalNode[] = [];
  const names: string[] = fs.listFileSync(dir);
  for (const name of names) {
    try {
      out.push(statNode(joinPath(dir, name), name));
    } catch (e) {
      // 断链 / 无权限的条目跳过
    }
  }
  out.sort((a: LocalNode, b: LocalNode) => {
    if (a.isDir !== b.isDir) {
      return a.isDir ? -1 : 1;
    }
    return a.name.toLowerCase() < b.name.toLowerCase() ? -1 : (a.name.toLowerCase() > b.name.toLowerCase() ? 1 : 0);
  });
  return out;
}

export function readLocalBytes(path: string, maxBytes: number): Uint8Array {
  const st: fs.Stat = fs.statSync(path);
  const size: number = Math.min(st.size, maxBytes);
  const bytes: Uint8Array = new Uint8Array(size);
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    let off: number = 0;
    while (off < size) {
      // ReadOptions.offset 是文件位置（不是缓冲区偏移）：每段读进临时缓冲再拷过去
      const chunk: ArrayBuffer = new ArrayBuffer(Math.min(size - off, 1024 * 1024));
      const n: number = fs.readSync(file.fd, chunk, { offset: off, length: chunk.byteLength });
      if (n <= 0) {
        break;
      }
      bytes.set(new Uint8Array(chunk, 0, n), off);
      off += n;
    }
    return off === size ? bytes : bytes.subarray(0, off);
  } finally {
    fs.closeSync(file);
  }
}

/** 读文本：超限或像二进制回 null。 */
export function readLocalText(path: string, maxBytes: number): string | null {
  const st: fs.Stat = fs.statSync(path);
  if (st.size > maxBytes) {
    return null;
  }
  const bytes: Uint8Array = readLocalBytes(path, maxBytes);
  if (looksBinary(bytes)) {
    return null;
  }
  return utf8Decode(bytes);
}

export function writeLocalBytes(path: string, bytes: Uint8Array): void {
  const file: fs.File = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    fs.writeSync(file.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer);
  } finally {
    fs.closeSync(file);
  }
}

export function writeLocalText(path: string, text: string): void {
  writeLocalBytes(path, utf8Encode(text));
}

export function existsLocal(path: string): boolean {
  try {
    return fs.accessSync(path);
  } catch (e) {
    return false;
  }
}

export function mkdirLocal(path: string): void {
  fs.mkdirSync(path, true);
}

export function removeLocal(node: LocalNode): void {
  if (node.isDir) {
    fs.rmdirSync(node.path);
  } else {
    fs.unlinkSync(node.path);
  }
}

export function renameLocal(node: LocalNode, newName: string): string {
  const dest: string = joinPath(parentOf(node.path), newName.trim());
  fs.renameSync(node.path, dest);
  return dest;
}

/** 同名时加 (1)、(2)… 后缀，返回不冲突的路径。 */
export function uniqueLocalPath(dir: string, name: string): string {
  let p: string = joinPath(dir, name);
  if (!existsLocal(p)) {
    return p;
  }
  const dot: number = name.lastIndexOf('.');
  const base: string = dot > 0 ? name.substring(0, dot) : name;
  const ext: string = dot > 0 ? name.substring(dot) : '';
  for (let i = 1; i < 1000; i++) {
    p = joinPath(dir, `${base} (${i})${ext}`);
    if (!existsLocal(p)) {
      return p;
    }
  }
  return joinPath(dir, `${base}-${Date.now()}${ext}`);
}

export interface LocalHit {
  path: string;
  rel: string;
  line: number;
  text: string;
}

export interface LocalSearchResult {
  hits: LocalHit[];
  scanned: number;
  truncated: boolean;
}

function yieldLoop(): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(() => {
      resolve();
    }, 0);
  });
}

/**
 * 在本地目录里全文搜索：最多扫 2000 个文件、单文件 1MB、最多 200 条结果，跳过 .git / node_modules 等目录
 * （与安卓 LocalCodeScreen 同限额）。onProgress(已扫文件数)。
 */
export async function searchLocalTree(root: string, q: string, onProgress: (n: number) => void): Promise<LocalSearchResult> {
  const hits: LocalHit[] = [];
  let scanned: number = 0;
  let truncated: boolean = false;
  const stack: string[] = [root];
  while (stack.length > 0) {
    const dir: string = stack.pop() as string;
    let names: string[] = [];
    try {
      names = fs.listFileSync(dir);
    } catch (e) {
      continue;
    }
    for (const name of names) {
      const p: string = joinPath(dir, name);
      let st: fs.Stat;
      try {
        st = fs.statSync(p);
      } catch (e) {
        continue;
      }
      if (st.isDirectory()) {
        if (LOCAL_SKIP_DIRS.indexOf(name) < 0) {
          stack.push(p);
        }
        continue;
      }
      if (scanned >= LOCAL_SEARCH_MAX_FILES || hits.length >= LOCAL_SEARCH_MAX_RESULTS) {
        truncated = true;
        break;
      }
      scanned++;
      if (scanned % 50 === 0) {
        onProgress(scanned);
        await yieldLoop();
      }
      if (st.size > LOCAL_SEARCH_MAX_FILE_BYTES || st.size === 0) {
        continue;
      }
      if (!isProbablyTextName(name) && st.size > 256 * 1024) {
        continue;
      }
      let text: string | null = null;
      try {
        text = readLocalText(p, LOCAL_SEARCH_MAX_FILE_BYTES);
      } catch (e) {
        text = null;
      }
      if (text === null) {
        continue;
      }
      const found: LineHit[] = searchLines(text, q, LOCAL_SEARCH_MAX_RESULTS - hits.length);
      for (const h of found) {
        const rel: string = p.startsWith(root) ? p.substring(root.length).replace(new RegExp('^/+'), '') : p;
        const hit: LocalHit = { path: p, rel: rel, line: h.line, text: h.text };
        hits.push(hit);
      }
    }
    if (truncated) {
      break;
    }
  }
  onProgress(scanned);
  const res: LocalSearchResult = { hits: hits, scanned: scanned, truncated: truncated };
  return res;
}
